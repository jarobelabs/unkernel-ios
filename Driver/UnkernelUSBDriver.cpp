// SPDX-License-Identifier: GPL-2.0-or-later
//
// Claims a serial interface, reads what identifies the device and hands the
// pipes to a UKSerialPort. Everything here and in the user client runs on this
// service's default dispatch queue.

#include <string.h>

#include <DriverKit/DriverKit.h>
#include <DriverKit/IOKitKeys.h>
#include <USBDriverKit/USBDriverKit.h>

#include "UKLog.h"
#include "UKSerialPort.h"
#include "UnkernelUSBDriver.h"

struct UnkernelUSBDriver_IVars {
    IOUSBHostInterface *control = nullptr; // the matched provider
    IOUSBHostInterface *data = nullptr;    // the same, or a CDC function's data interface
    IOUSBHostDevice *device = nullptr;
    OSAction *readAction = nullptr;
    OSAction *writeAction = nullptr;
    bool controlOpen = false;
    bool dataOpen = false;
    UKSerialPort port;
};

namespace {

void copyString(IOUSBHostDevice *device, uint8_t index, char *out) {
    out[0] = '\0';
    if (index == 0) return;
    const IOUSBStringDescriptor *descriptor = device->CopyStringDescriptor(index);
    if (descriptor == nullptr) return;
    const uint8_t *bytes = reinterpret_cast<const uint8_t *>(descriptor);
    (void)uk::decodeStringDescriptor(bytes, bytes[0], out, UK_STRING_CAPACITY);
    IOUSBHostFreeDescriptor(descriptor);
}

/// The bus number is the top byte of the registry's locationID.
uint8_t busNumber(IOService *service) {
    OSContainer *property = nullptr;
    if (service->SearchProperty("locationID", kIOServicePlane, kIOServiceSearchPropertyParents, &property)
            != kIOReturnSuccess) {
        return 0;
    }
    OSNumber *number = OSDynamicCast(OSNumber, property);
    const uint8_t bus = number ? static_cast<uint8_t>(number->unsigned32BitValue() >> 24) : 0;
    OSSafeReleaseNULL(property);
    return bus;
}

/// The other interface of the same device with this number, retained.
IOUSBHostInterface *copySibling(IOUSBHostDevice *device, uint8_t number) {
    uintptr_t iterator = 0;
    if (device->CreateInterfaceIterator(&iterator) != kIOReturnSuccess) return nullptr;
    IOUSBHostInterface *found = nullptr;
    IOUSBHostInterface *candidate = nullptr;
    while (found == nullptr && device->CopyInterface(iterator, &candidate) == kIOReturnSuccess
           && candidate != nullptr) {
        const IOUSBConfigurationDescriptor *config = candidate->CopyConfigurationDescriptor();
        if (config != nullptr) {
            const IOUSBInterfaceDescriptor *descriptor = candidate->GetInterfaceDescriptor(config);
            if (descriptor != nullptr && descriptor->bInterfaceNumber == number) {
                found = candidate;
                candidate = nullptr;
            }
            IOUSBHostFreeDescriptor(config);
        }
        OSSafeReleaseNULL(candidate);
    }
    device->DestroyInterfaceIterator(iterator);
    return found;
}

/// Fills the port's description and finds the pipes. `*dataNumber` is the
/// interface that carries the bytes.
kern_return_t describe(IOUSBHostInterface *interface, IOUSBHostDevice *device, UKSerialPort &port,
                       uint8_t *dataNumber, uk::BulkPair *pipes) {
    const IOUSBDeviceDescriptor *deviceDescriptor = device->CopyDeviceDescriptor();
    const IOUSBConfigurationDescriptor *config = interface->CopyConfigurationDescriptor();
    kern_return_t ret = kIOReturnUnsupported;

    const IOUSBInterfaceDescriptor *self = config ? interface->GetInterfaceDescriptor(config) : nullptr;
    if (deviceDescriptor != nullptr && self != nullptr) {
        const uint8_t *bytes = reinterpret_cast<const uint8_t *>(config);
        // IOUSBHostFamily sizes the copy by wTotalLength.
        const size_t length = uk::configurationLength(bytes, config->wTotalLength);
        const uint16_t vendor = deviceDescriptor->idVendor;
        const uint16_t product = deviceDescriptor->idProduct;
        const UKChip chip = uk::chipFor(vendor, product, self->bInterfaceClass, self->bInterfaceSubClass);
        const uint8_t number = self->bInterfaceNumber;

        bool found = chip != UKChipUnknown && length > 0 && length <= UK_MAX_CONFIG_DESCRIPTOR;
        if (found) {
            *dataNumber = number;
            if (chip == UKChipCDCACM) found = uk::findCDCDataInterface(bytes, length, number, dataNumber);
            found = found && uk::findBulkPair(bytes, length, *dataNumber, pipes);
        }
        if (found) {
            uint8_t *copy = IONewZero(uint8_t, length);
            if (copy == nullptr) {
                ret = kIOReturnNoMemory;
            } else {
                memcpy(copy, bytes, length);
                port.configDescriptor = copy;
                port.info.abiVersion = UK_ABI_VERSION;
                port.info.vendorID = vendor;
                port.info.productID = product;
                port.info.chip = chip;
                port.info.interfaceNumber = number;
                port.info.configDescriptorLength = static_cast<uint16_t>(length);
                memcpy(port.info.deviceDescriptor, deviceDescriptor, UK_DEVICE_DESCRIPTOR_LENGTH);
                copyString(device, deviceDescriptor->iManufacturer, port.info.manufacturer);
                copyString(device, deviceDescriptor->iProduct, port.info.product);
                copyString(device, deviceDescriptor->iSerialNumber, port.info.serialNumber);
                (void)device->GetAddress(&port.info.address);
                port.info.busNumber = busNumber(device);
                ret = kIOReturnSuccess;
            }
        }
    }
    if (config != nullptr) IOUSBHostFreeDescriptor(config);
    if (deviceDescriptor != nullptr) IOUSBHostFreeDescriptor(deviceDescriptor);
    return ret;
}

/// Frees what Start took. Safe after a partial Start.
void tearDown(UnkernelUSBDriver *driver, UnkernelUSBDriver_IVars *ivars) {
    ivars->port.release();
    OSSafeReleaseNULL(ivars->readAction);
    OSSafeReleaseNULL(ivars->writeAction);
    if (ivars->dataOpen) (void)ivars->data->Close(driver, 0);
    if (ivars->controlOpen) (void)ivars->control->Close(driver, 0);
    ivars->dataOpen = false;
    ivars->controlOpen = false;
    OSSafeReleaseNULL(ivars->data);
    OSSafeReleaseNULL(ivars->control);
    OSSafeReleaseNULL(ivars->device);
}

} // namespace

bool UnkernelUSBDriver::init() {
    if (!super::init()) return false;
    ivars = IONewZero(UnkernelUSBDriver_IVars, 1);
    return ivars != nullptr;
}

void UnkernelUSBDriver::free() {
    if (ivars != nullptr) IOSafeDeleteNULL(ivars, UnkernelUSBDriver_IVars, 1);
    super::free();
}

UKSerialPort *UnkernelUSBDriver::Port() {
    return &ivars->port;
}

kern_return_t IMPL(UnkernelUSBDriver, Start) {
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) return ret;

    uint8_t dataNumber = 0;
    uk::BulkPair pipes = {};
    ivars->control = OSDynamicCast(IOUSBHostInterface, provider);
    if (ivars->control == nullptr) {
        ret = kIOReturnUnsupported;
        goto fail;
    }
    ivars->control->retain();

    ret = ivars->control->Open(this, 0, nullptr);
    if (ret != kIOReturnSuccess) goto fail;
    ivars->controlOpen = true;

    ret = ivars->control->CopyDevice(&ivars->device);
    if (ret != kIOReturnSuccess || ivars->device == nullptr) {
        ret = kIOReturnNoDevice;
        goto fail;
    }

    ret = describe(ivars->control, ivars->device, ivars->port, &dataNumber, &pipes);
    if (ret != kIOReturnSuccess) goto fail;

    if (dataNumber == ivars->port.info.interfaceNumber) {
        ivars->data = ivars->control;
        ivars->data->retain();
    } else {
        ivars->data = copySibling(ivars->device, dataNumber);
        if (ivars->data == nullptr) {
            ret = kIOReturnNotFound;
            goto fail;
        }
        ret = ivars->data->Open(this, 0, nullptr);
        if (ret != kIOReturnSuccess) goto fail;
        ivars->dataOpen = true;
    }

    ret = CreateActionReadComplete(0, &ivars->readAction);
    if (ret != kIOReturnSuccess) goto fail;
    ret = CreateActionWriteComplete(0, &ivars->writeAction);
    if (ret != kIOReturnSuccess) goto fail;

    ret = ivars->port.attach(ivars->control, ivars->data, pipes, ivars->readAction, ivars->writeAction);
    if (ret != kIOReturnSuccess) goto fail;

    ret = RegisterService();
    if (ret != kIOReturnSuccess) goto fail;

    UKLog("started %{public}04x:%{public}04x", ivars->port.info.vendorID, ivars->port.info.productID);
    return kIOReturnSuccess;

fail:
    UKLogError("start failed: %{public}#x", ret);
    tearDown(this, ivars);
    (void)Stop(provider, SUPERDISPATCH);
    return ret;
}

kern_return_t IMPL(UnkernelUSBDriver, Stop) {
    UKLog("stopping");
    // Answers every pending client call now, before anything is torn down.
    ivars->port.detach();

    // Completion actions must finish cancelling before the last super::Stop.
    this->retain();
    provider->retain();
    __block uint32_t pending = (ivars->readAction ? 1 : 0) + (ivars->writeAction ? 1 : 0);
    void (^finish)(void) = ^{
        tearDown(this, ivars);
        (void)Stop(provider, SUPERDISPATCH);
        provider->release();
        this->release();
    };
    if (pending == 0) {
        finish();
        return kIOReturnSuccess;
    }
    void (^cancelled)(void) = ^{
        if (--pending == 0) finish();
    };
    if (ivars->readAction) ivars->readAction->Cancel(cancelled);
    if (ivars->writeAction) ivars->writeAction->Cancel(cancelled);
    return kIOReturnSuccess;
}

kern_return_t IMPL(UnkernelUSBDriver, NewUserClient) {
    IOService *client = nullptr;
    const kern_return_t ret = Create(this, "UserClientProperties", &client);
    if (ret != kIOReturnSuccess) return ret;
    *userClient = OSDynamicCast(IOUserClient, client);
    if (*userClient == nullptr) {
        OSSafeReleaseNULL(client);
        return kIOReturnError;
    }
    return kIOReturnSuccess;
}

void IMPL(UnkernelUSBDriver, ReadComplete) {
    ivars->port.readComplete(status, actualByteCount);
}

void IMPL(UnkernelUSBDriver, WriteComplete) {
    ivars->port.writeComplete(status, actualByteCount);
}
