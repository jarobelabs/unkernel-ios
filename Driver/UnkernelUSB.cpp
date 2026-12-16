// SPDX-License-Identifier: GPL-2.0-or-later
#include "UnkernelUSB.h"
#include "USBSerialUserClient.h"
#include "USBSerialABI.h"
#include "USBSerialProtocol.h"
#include <DriverKit/IODispatchQueue.h>
#include <DriverKit/IOLib.h>
#include <DriverKit/OSData.h>
#include <DriverKit/OSDictionary.h>
#include <DriverKit/OSNumber.h>
#include <USBDriverKit/IOUSBHostDevice.h>
#include <USBDriverKit/IOUSBHostInterface.h>
#include <USBDriverKit/IOUSBHostPipe.h>
#include <atomic>

using namespace usbserial;

struct UnkernelUSB_IVars {
    IOLock *lock;
    IOUSBHostDevice *device;
    IOUSBHostInterface *control;
    IOUSBHostInterface *data;
    IOUSBHostPipe *input, *output;
    UnkernelUSB *deviceClient;
    bool controlOpen, dataOpen, online;
    std::atomic<bool> stopping;
    const IOUSBConfigurationDescriptor *configuration;
    UKUSBPortMetadata metadata;
    Port port;
    Family family;
    IOUserClient *owner;
    uint16_t requestIndex, revision;
    uint8_t lines;
    uint8_t pending[1024];
    uint32_t pendingLength;
};

struct USBSerialUserClient_IVars { UnkernelUSB *driver; };

namespace {

class Lock {
    IOLock *lock;
public:
    explicit Lock(IOLock *value) : lock(value) { IOLockLock(lock); }
    ~Lock() { IOLockUnlock(lock); }
};

void releaseUSB(UnkernelUSB *driver, UnkernelUSB_IVars *s) {
    OSSafeReleaseNULL(s->input);
    OSSafeReleaseNULL(s->output);
    if (s->dataOpen) s->data->Close(driver, 0);
    if (s->controlOpen) s->control->Close(driver, 0);
    if (s->deviceClient) s->device->Close(s->deviceClient, 0);
    s->deviceClient = nullptr;
    s->dataOpen = s->controlOpen = false;
    OSSafeReleaseNULL(s->data);
    OSSafeReleaseNULL(s->control);
    OSSafeReleaseNULL(s->device);
    if (s->configuration) {
        IOFree(const_cast<IOUSBConfigurationDescriptor *>(s->configuration), s->metadata.configurationLength);
        s->configuration = nullptr;
    }
}

void copyString(UnkernelUSB_IVars *s, uint8_t index, uint8_t *out) {
    if (!index) return;
    auto string = s->control ? s->control->CopyStringDescriptor(index) :
                               s->device->CopyStringDescriptor(index);
    if (!string) return;
    const auto bytes = reinterpret_cast<const uint8_t *>(string);
    const auto length = bytes[0];
    if (length >= 2 && length % 2 == 0 && bytes[1] == 3) memcpy(out, bytes, length);
    IOFree(const_cast<uint8_t *>(bytes), length);
}

kern_return_t prepareUSB(UnkernelUSB *driver, UnkernelUSB_IVars *s, IOService *provider) {
    auto device = OSDynamicCast(IOUSBHostDevice, provider);
    auto providerInterface = OSDynamicCast(IOUSBHostInterface, provider);
    if (device) {
        device->retain();
        s->device = device;
        auto status = device->Open(driver, 0, 0);
        if (status != kIOReturnSuccess) return status;
        s->deviceClient = driver;
        s->configuration = device->CopyConfigurationDescriptor(uint8_t(0));
    } else if (providerInterface) {
        auto status = providerInterface->CopyDevice(&s->device);
        if (status != kIOReturnSuccess) return status;
        device = s->device;
        s->configuration = providerInterface->CopyConfigurationDescriptor();
    } else {
        return kIOReturnUnsupported;
    }
    if (!s->configuration) return kIOReturnNotFound;
    const auto config = reinterpret_cast<const uint8_t *>(s->configuration);
    s->metadata.configurationLength = little16(config + 2);
    auto interface = providerInterface ? providerInterface->GetInterfaceDescriptor(s->configuration) : nullptr;
    if (providerInterface && !interface) return kIOReturnNotFound;
    const bool found = interface && interface->bInterfaceClass == 0x0a
        ? findCDCDataPort(config, s->metadata.configurationLength, interface->bInterfaceNumber, s->port)
        : findPort(config, s->metadata.configurationLength,
                   interface ? interface->bInterfaceNumber : -1, interface != nullptr, s->port);
    if (!found) return kIOReturnUnsupported;
    const auto descriptor = device->CopyDeviceDescriptor();
    if (!descriptor) return kIOReturnNotFound;
    memcpy(s->metadata.deviceDescriptor, descriptor, sizeof(s->metadata.deviceDescriptor));
    IOFree(const_cast<IOUSBDeviceDescriptor *>(descriptor), sizeof(*descriptor));
    const auto bytes = s->metadata.deviceDescriptor;
    s->family = family(little16(bytes + 8), little16(bytes + 10), interface != nullptr);
    if (s->family == Family::unsupported) return kIOReturnUnsupported;
    const auto deviceRelease = little16(bytes + 12);
    s->requestIndex = controlIndex(s->family, s->port.control, deviceRelease);
    if (s->family == Family::ftdi) s->revision = deviceRelease;
    if (!interface) {
        // A device personality owns this configuration and its serial interface.
        auto status = device->SetConfiguration(config[5], false);
        if (status != kIOReturnSuccess) return status;
    }

    uintptr_t iterator = 0;
    auto status = device->CreateInterfaceIterator(&iterator);
    if (status != kIOReturnSuccess) return status;
    IOUSBHostInterface *candidate = nullptr;
    while (device->CopyInterface(iterator, &candidate) == kIOReturnSuccess && candidate) {
        auto current = candidate->GetInterfaceDescriptor(s->configuration);
        if (current && current->bInterfaceNumber == s->port.data && !s->data) {
            s->data = candidate;
        } else if (interface && current && current->bInterfaceNumber == s->port.control && !s->control) {
            s->control = candidate;
        } else {
            candidate->release();
        }
        candidate = nullptr;
    }
    device->DestroyInterfaceIterator(iterator);
    if (!s->data || (interface && !s->control)) return kIOReturnNotFound;
    // Both CDC personalities claim the control interface first. Its exclusive
    // session ensures only one of them can publish this serial function.
    if (s->control) {
        status = s->control->Open(driver, 0, nullptr);
        if (status != kIOReturnSuccess) return status;
        s->controlOpen = true;
    }
    status = s->data->Open(driver, 0, nullptr);
    if (status != kIOReturnSuccess) return status;
    s->dataOpen = true;
    if (s->port.alternate) {
        status = s->data->SelectAlternateSetting(s->port.alternate);
        if (status != kIOReturnSuccess) return status;
    }
    status = s->data->CopyPipe(s->port.input, &s->input);
    if (status != kIOReturnSuccess) return status;
    status = s->data->CopyPipe(s->port.output, &s->output);
    if (status != kIOReturnSuccess) return status;

    device->GetAddress(&s->metadata.address);
    OSDictionary *properties = nullptr;
    if (device->CopyProperties(&properties) == kIOReturnSuccess && properties) {
        if (auto location = OSDynamicCast(OSNumber, properties->getObject("locationID")))
            s->metadata.location = location->unsigned32BitValue();
        properties->release();
    }
    s->metadata.interfaceNumber = s->port.control;
    copyString(s, bytes[14], s->metadata.manufacturer);
    copyString(s, bytes[15], s->metadata.product);
    copyString(s, bytes[16], s->metadata.serial);
    return kIOReturnSuccess;
}

kern_return_t buffer(IOUSBHostInterface *interface, bool input, uint32_t length,
                     IOBufferMemoryDescriptor **memory, uint8_t **bytes) {
    auto status = interface->CreateIOBuffer(input ? kIOMemoryDirectionIn : kIOMemoryDirectionOut, length, memory);
    if (status != kIOReturnSuccess) return status;
    IOAddressSegment range{};
    status = (*memory)->SetLength(length);
    if (status == kIOReturnSuccess) status = (*memory)->GetAddressRange(&range);
    if (status == kIOReturnSuccess && range.length < length) status = kIOReturnNoMemory;
    if (status == kIOReturnSuccess) *bytes = reinterpret_cast<uint8_t *>(range.address);
    else OSSafeReleaseNULL(*memory);
    return status;
}

kern_return_t request(UnkernelUSB_IVars *s, const Request &r, uint8_t *response = nullptr) {
    auto interface = s->control ? s->control : s->data;
    IOBufferMemoryDescriptor *memory = nullptr;
    uint8_t *bytes = nullptr;
    if (s->stopping.load()) return kIOReturnNoDevice;
    const bool input = r.type & 0x80;
    if (r.length) {
        auto status = buffer(interface, input, r.length, &memory, &bytes);
        if (status != kIOReturnSuccess) return status;
        if (!input) memcpy(bytes, r.payload, r.length);
    }
    uint16_t actual = 0;
    // Device-recipient vendor requests use the session on the USB device.
    auto status = s->deviceClient && (r.type & 0x1f) == 0
        ? s->device->DeviceRequest(s->deviceClient, r.type, r.code, r.value, r.index, r.length, memory, &actual, 250)
        : interface->DeviceRequest(r.type, r.code, r.value, r.index, r.length, memory, &actual, 250);
    if (s->stopping.load()) status = kIOReturnNoDevice;
    if (status == kIOReturnSuccess && actual != r.length) status = kIOReturnUnderrun;
    if (status == kIOReturnSuccess && input && response) memcpy(response, bytes, actual);
    OSSafeReleaseNULL(memory);
    return status;
}

kern_return_t applyCoding(UnkernelUSB_IVars *s, LineCoding line) {
    auto requests = coding(s->family, s->requestIndex, s->revision, line);
    if (!requests.count) return kIOReturnBadArgument;
    for (size_t i = 0; i < requests.count; ++i) {
        auto status = request(s, requests.items[i]);
        if (status != kIOReturnSuccess) return status;
    }
    return kIOReturnSuccess;
}

void closePort(UnkernelUSB_IVars *s, IOUserClient *client) {
    if (s->owner != client) return;
    if (s->online && !s->stopping.load()) {
        request(s, modem(s->family, s->requestIndex, 3, 0));
        if (s->family == Family::cp210x) request(s, {0x41, 0, 0, s->requestIndex, 0, {}});
    }
    s->owner = nullptr;
    s->pendingLength = 0;
}

kern_return_t openPort(UnkernelUSB_IVars *s, IOUserClient *client) {
    if (s->owner) return kIOReturnExclusiveAccess;
    auto requests = setup(s->family, s->requestIndex);
    kern_return_t status = kIOReturnSuccess;
    for (size_t i = 0; i < requests.count && status == kIOReturnSuccess; ++i) {
        uint8_t response[7]{};
        const auto &r = requests.items[i];
        status = request(s, r, response);
        if (r.type & 0x80) s->revision = response[0];
    }
    s->owner = client;
    s->lines = 0;
    if (status == kIOReturnSuccess) status = applyCoding(s, {9600, 8, 0, 0});
    if (status == kIOReturnSuccess) status = request(s, modem(s->family, s->requestIndex, 3, 0));
    if (status != kIOReturnSuccess) closePort(s, client);
    return status;
}

kern_return_t structure(IOUserClientMethodArguments *args, const void *bytes, size_t count) {
    if (count > args->structureOutputMaximumSize) return kIOReturnNoSpace;
    args->structureOutput = OSData::withBytes(bytes, uint32_t(count));
    return args->structureOutput ? kIOReturnSuccess : kIOReturnNoMemory;
}

kern_return_t transfer(UnkernelUSB_IVars *s, IOUserClientMethodArguments *args, bool read) {
    const auto timeout = args->scalarInput[1];
    const auto length = read ? args->structureOutputMaximumSize :
                        args->structureInput ? args->structureInput->getLength() : 0;
    if (!length || length > UKUSBMaxTransfer || !timeout || timeout > UKUSBMaxTimeout)
        return kIOReturnBadArgument;
    if (read && s->pendingLength) {
        const auto count = length < s->pendingLength ? length : s->pendingLength;
        auto status = structure(args, s->pending, count);
        if (status == kIOReturnSuccess) {
            s->pendingLength -= count;
            memmove(s->pending, s->pending + count, s->pendingLength);
        }
        return status;
    }
    const bool ftdi = read && s->family == Family::ftdi;
    uint32_t transferLength = uint32_t(length);
    if (read) {
        const uint32_t packet = s->port.packetSize;
        if (ftdi && packet <= 2) return kIOReturnUnsupported;
        const uint32_t payload = packet - (ftdi ? 2 : 0);
        uint32_t packets = (transferLength + payload - 1) / payload;
        if (packets > UKUSBMaxTransfer / packet) packets = UKUSBMaxTransfer / packet;
        transferLength = packets * packet;
    }
    IOBufferMemoryDescriptor *memory = nullptr;
    uint8_t *bytes = nullptr;
    auto status = buffer(s->data, read, transferLength, &memory, &bytes);
    if (status != kIOReturnSuccess) return status;
    if (!read) memcpy(bytes, args->structureInput->getBytesNoCopy(), transferLength);
    uint32_t actual = 0;
    status = s->stopping.load() ? kIOReturnNoDevice :
        (read ? s->input : s->output)->IO(memory, transferLength, &actual, uint32_t(timeout));
    if (s->stopping.load()) status = kIOReturnNoDevice;
    if (actual > transferLength) status = kIOReturnOverrun;
    if (status == kIOReturnTimeout && (read || actual)) status = kIOReturnSuccess;
    if (status == kIOReturnSuccess) {
        if (ftdi) actual = uint32_t(stripFTDIStatus(bytes, actual, s->port.packetSize));
        if (read) {
            const auto count = actual < length ? actual : length;
            s->pendingLength = uint32_t(actual - count);
            if (s->pendingLength) memcpy(s->pending, bytes + count, s->pendingLength);
            status = structure(args, bytes, count);
        } else {
            args->scalarOutput[0] = actual;
        }
    }
    memory->release();
    return status;
}

}

bool UnkernelUSB::init() {
    if (!super::init()) return false;
    ivars = IONewZero(UnkernelUSB_IVars, 1);
    if (!ivars) return false;
    std::atomic_init(&ivars->stopping, false);
    ivars->lock = IOLockAlloc();
    return ivars->lock != nullptr;
}

void UnkernelUSB::free() {
    if (ivars) {
        IOLockFreeZero(ivars->lock);
        IOSafeDeleteNULL(ivars, UnkernelUSB_IVars, 1);
    }
    super::free();
}

kern_return_t IMPL(UnkernelUSB, Start) {
    auto status = Start(provider, SUPERDISPATCH);
    if (status != kIOReturnSuccess) return status;
    status = prepareUSB(this, ivars, provider);
    if (status == kIOReturnSuccess) {
        ivars->online = true;
        status = RegisterService();
    }
    if (status != kIOReturnSuccess) {
        ivars->online = false;
        releaseUSB(this, ivars);
    }
    return status;
}

kern_return_t IMPL(UnkernelUSB, Stop) {
    ivars->stopping.store(true);
    // The pipes stay retained until the in-flight user-client call leaves its lock.
    if (ivars->input) ivars->input->Abort(0, kIOReturnAborted, nullptr);
    if (ivars->output) ivars->output->Abort(0, kIOReturnAborted, nullptr);
    auto control = ivars->control ? ivars->control : ivars->data;
    if (ivars->deviceClient) ivars->device->AbortDeviceRequests(this, 0, kIOReturnAborted);
    if (control) control->AbortDeviceRequests(0, kIOReturnAborted);
    {
        Lock guard(ivars->lock);
        ivars->online = false;
        ivars->owner = nullptr;
        releaseUSB(this, ivars);
    }
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t IMPL(UnkernelUSB, NewUserClient) {
    if (type != 0) return kIOReturnUnsupported;
    IOService *service = nullptr;
    auto status = Create(this, "UserClientProperties", &service);
    if (status != kIOReturnSuccess) return status;
    *client = OSDynamicCast(IOUserClient, service);
    if (*client) return kIOReturnSuccess;
    OSSafeReleaseNULL(service);
    return kIOReturnUnsupported;
}

void UnkernelUSB::ClosePort(IOUserClient *client) {
    Lock guard(ivars->lock);
    closePort(ivars, client);
}

kern_return_t UnkernelUSB::Handle(IOUserClient *client, uint64_t selector, IOUserClientMethodArguments *args) {
    if (!args || args->completion || args->structureInputDescriptor || args->structureOutputDescriptor)
        return kIOReturnBadArgument;
    static constexpr uint8_t scalarCounts[] = {1, 2, 1, 1, 5, 3, 2, 2};
    if (selector >= sizeof(scalarCounts) || args->scalarInputCount != scalarCounts[selector] ||
        !args->scalarInput || args->scalarInput[0] != UKUSBVersion ||
        args->scalarOutputCount != (selector == UKUSBWrite ? 1u : 0u) ||
        (selector == UKUSBWrite && !args->scalarOutput)) return kIOReturnBadArgument;
    const auto in = args->scalarInput;
    Lock guard(ivars->lock);
    if (!ivars->online || ivars->stopping.load()) return kIOReturnNoDevice;
    switch (selector) {
    case UKUSBMetadata:
        return structure(args, &ivars->metadata, sizeof(ivars->metadata));
    case UKUSBConfiguration: {
        auto length = ivars->metadata.configurationLength;
        if (in[1] >= length) return kIOReturnBadArgument;
        auto count = length - in[1];
        if (count > UKUSBMaxTransfer) count = UKUSBMaxTransfer;
        return structure(args, reinterpret_cast<const uint8_t *>(ivars->configuration) + in[1], count);
    }
    case UKUSBOpen:
        return openPort(ivars, client);
    }
    if (ivars->owner != client) return kIOReturnNotOpen;
    switch (selector) {
    case UKUSBClose:
        closePort(ivars, client);
        return kIOReturnSuccess;
    case UKUSBLineCoding:
        if (in[1] > UINT32_MAX || in[2] > 8 || in[3] > 4 || in[4] > 2) return kIOReturnBadArgument;
        return applyCoding(ivars, {uint32_t(in[1]), uint8_t(in[2]), uint8_t(in[3]), uint8_t(in[4])});
    case UKUSBModem: {
        if (!in[1] || in[1] > 3 || in[2] > 3) return kIOReturnBadArgument;
        const uint8_t lines = (ivars->lines & ~in[1]) | (in[2] & in[1]);
        auto status = request(ivars, modem(ivars->family, ivars->requestIndex, uint8_t(in[1]), lines));
        if (status == kIOReturnSuccess) ivars->lines = lines;
        return status;
    }
    case UKUSBRead:
    case UKUSBWrite:
        return transfer(ivars, args, selector == UKUSBRead);
    default:
        return kIOReturnUnsupported;
    }
}

bool USBSerialUserClient::init() {
    if (!super::init()) return false;
    ivars = IONewZero(USBSerialUserClient_IVars, 1);
    if (!ivars) return false;
    // Stop can run on the service queue while a synchronous RPC is in flight.
    IODispatchQueue *queue = nullptr;
    auto status = IODispatchQueue::Create("USBSerialRPC", 0, 0, &queue);
    if (status != kIOReturnSuccess) return false;
    status = SetDispatchQueue(kIOUserClientQueueNameExternalMethod, queue);
    queue->release();
    return status == kIOReturnSuccess;
}

void USBSerialUserClient::free() {
    if (ivars) IOSafeDeleteNULL(ivars, USBSerialUserClient_IVars, 1);
    super::free();
}

kern_return_t IMPL(USBSerialUserClient, Start) {
    auto status = Start(provider, SUPERDISPATCH);
    if (status == kIOReturnSuccess) ivars->driver = OSDynamicCast(UnkernelUSB, provider);
    return ivars->driver ? status : kIOReturnUnsupported;
}

kern_return_t IMPL(USBSerialUserClient, Stop) {
    if (ivars->driver) ivars->driver->ClosePort(this);
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t USBSerialUserClient::ExternalMethod(uint64_t selector, IOUserClientMethodArguments *args,
                                                 const IOUserClientMethodDispatch *, OSObject *, void *) {
    return ivars->driver ? ivars->driver->Handle(this, selector, args) : kIOReturnNotReady;
}
