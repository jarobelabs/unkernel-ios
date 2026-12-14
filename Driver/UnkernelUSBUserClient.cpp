// SPDX-License-Identifier: GPL-2.0-or-later
//
// The external methods of Shared/UnkernelUSBABI.h. The dispatch table makes
// IOUserClient check each call's shape (scalar counts, structure sizes,
// completion present) before a handler runs; handlers check the values.

#include <DriverKit/DriverKit.h>

#include "UKSerialPort.h"
#include "UnkernelUSBDriver.h"
#include "UnkernelUSBUserClient.h"

struct UnkernelUSBUserClient_IVars {
    UnkernelUSBDriver *driver = nullptr;
    IODispatchQueue *queue = nullptr;
};

namespace {

UnkernelUSBUserClient *clientFor(OSObject *target) {
    return OSDynamicCast(UnkernelUSBUserClient, target);
}

kern_return_t reply(IOUserClientMethodArguments *arguments, const void *bytes, size_t length) {
    if (arguments->structureOutputDescriptor != nullptr || length > arguments->structureOutputMaximumSize) {
        return kIOReturnNoSpace;
    }
    arguments->structureOutput = OSData::withBytes(bytes, length);
    return arguments->structureOutput != nullptr ? kIOReturnSuccess : kIOReturnNoMemory;
}

kern_return_t getInfo(OSObject *target, void *, IOUserClientMethodArguments *arguments) {
    UKSerialPort *port = clientFor(target)->Port();
    if (port == nullptr) return kIOReturnNotAttached;
    return reply(arguments, &port->info, sizeof(port->info));
}

kern_return_t getConfigDescriptor(OSObject *target, void *, IOUserClientMethodArguments *arguments) {
    UKSerialPort *port = clientFor(target)->Port();
    if (port == nullptr || port->configDescriptor == nullptr) return kIOReturnNotAttached;
    return reply(arguments, port->configDescriptor, port->info.configDescriptorLength);
}

kern_return_t openPort(OSObject *target, void *, IOUserClientMethodArguments *) {
    UnkernelUSBUserClient *client = clientFor(target);
    UKSerialPort *port = client->Port();
    return port ? port->open(client) : kIOReturnNotAttached;
}

kern_return_t closePort(OSObject *target, void *, IOUserClientMethodArguments *) {
    UnkernelUSBUserClient *client = clientFor(target);
    UKSerialPort *port = client->Port();
    return port ? port->close(client) : kIOReturnNotAttached;
}

kern_return_t setLineCoding(OSObject *target, void *, IOUserClientMethodArguments *arguments) {
    UnkernelUSBUserClient *client = clientFor(target);
    UKSerialPort *port = client->Port();
    if (port == nullptr) return kIOReturnNotAttached;
    OSData *input = arguments->structureInput;
    if (input == nullptr || input->getLength() != sizeof(UKLineCoding)) return kIOReturnBadArgument;
    UKLineCoding coding = {};
    memcpy(&coding, input->getBytesNoCopy(), sizeof(coding));
    return port->setLineCoding(client, coding);
}

kern_return_t setControlLines(OSObject *target, void *, IOUserClientMethodArguments *arguments) {
    UnkernelUSBUserClient *client = clientFor(target);
    UKSerialPort *port = client->Port();
    if (port == nullptr) return kIOReturnNotAttached;
    const uint64_t all = UKControlLineDTR | UKControlLineRTS;
    const uint64_t mask = arguments->scalarInput[0];
    const uint64_t value = arguments->scalarInput[1];
    if (mask == 0 || (mask & ~all) != 0 || (value & ~all) != 0) return kIOReturnBadArgument;
    return port->setControlLines(client, static_cast<uint8_t>(mask), static_cast<uint8_t>(value));
}

kern_return_t readData(OSObject *target, void *, IOUserClientMethodArguments *arguments) {
    UnkernelUSBUserClient *client = clientFor(target);
    UKSerialPort *port = client->Port();
    if (port == nullptr) return kIOReturnNotAttached;
    // Check before draining the buffer, so a bad call cannot lose data.
    if (arguments->structureOutputDescriptor != nullptr
            || arguments->structureOutputMaximumSize < sizeof(UKReadResult)) {
        return kIOReturnNoSpace;
    }
    const UKReadResult *result = nullptr;
    const kern_return_t ret = port->read(client, &result);
    if (ret != kIOReturnSuccess) return ret;
    return reply(arguments, result, sizeof(*result));
}

kern_return_t waitForData(OSObject *target, void *, IOUserClientMethodArguments *arguments) {
    UnkernelUSBUserClient *client = clientFor(target);
    UKSerialPort *port = client->Port();
    if (port == nullptr) return kIOReturnNotAttached;
    if (arguments->completion == nullptr) return kIOReturnBadArgument;
    return port->waitForData(client, arguments->completion);
}

kern_return_t writeData(OSObject *target, void *, IOUserClientMethodArguments *arguments) {
    UnkernelUSBUserClient *client = clientFor(target);
    UKSerialPort *port = client->Port();
    if (port == nullptr) return kIOReturnNotAttached;
    OSData *input = arguments->structureInput;
    // Anything over 4096 bytes arrives as a descriptor, which is refused.
    if (arguments->completion == nullptr || input == nullptr) return kIOReturnBadArgument;
    return port->write(client, arguments->completion, input->getBytesNoCopy(), input->getLength());
}

constexpr uint32_t kAny = kIOUserClientVariableStructureSize;

// Indexed by UKSelector. Fields: function, completion required, scalar inputs,
// structure input size, scalar outputs, structure output size.
const IOUserClientMethodDispatch kDispatch[UKSelectorCount] = {
    {getInfo, false, 0, 0, 0, sizeof(UKDeviceInfo)},
    {getConfigDescriptor, false, 0, 0, 0, kAny},
    {openPort, false, 0, 0, 0, 0},
    {closePort, false, 0, 0, 0, 0},
    {setLineCoding, false, 0, sizeof(UKLineCoding), 0, 0},
    {setControlLines, false, 2, 0, 0, 0},
    {readData, false, 0, 0, 0, sizeof(UKReadResult)},
    {waitForData, true, 0, 0, 0, 0},
    {writeData, true, 0, kAny, 0, 0},
};

} // namespace

bool UnkernelUSBUserClient::init() {
    if (!super::init()) return false;
    ivars = IONewZero(UnkernelUSBUserClient_IVars, 1);
    return ivars != nullptr;
}

void UnkernelUSBUserClient::free() {
    if (ivars != nullptr) {
        OSSafeReleaseNULL(ivars->driver);
        OSSafeReleaseNULL(ivars->queue);
        IOSafeDeleteNULL(ivars, UnkernelUSBUserClient_IVars, 1);
    }
    super::free();
}

UKSerialPort *UnkernelUSBUserClient::Port() {
    return ivars->driver ? ivars->driver->Port() : nullptr;
}

kern_return_t IMPL(UnkernelUSBUserClient, Start) {
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) return ret;

    UnkernelUSBDriver *driver = OSDynamicCast(UnkernelUSBDriver, provider);
    ret = driver ? driver->CopyDispatchQueue(kIOServiceDefaultQueueName, &ivars->queue) : kIOReturnUnsupported;
    // Calls from the app must not run beside USB completions: the port has no
    // locks, so this client shares the driver's queue. Set here, after
    // super::Start and before any external method can arrive.
    if (ret == kIOReturnSuccess) ret = SetDispatchQueue(kIOServiceDefaultQueueName, ivars->queue);
    if (ret == kIOReturnSuccess) ret = SetDispatchQueue(kIOUserClientQueueNameExternalMethod, ivars->queue);
    if (ret != kIOReturnSuccess) {
        (void)Stop(provider, SUPERDISPATCH);
        return ret;
    }
    ivars->driver = driver;
    ivars->driver->retain();
    return kIOReturnSuccess;
}

// Runs when the app closes the connection, exits or crashes.
kern_return_t IMPL(UnkernelUSBUserClient, Stop) {
    if (UKSerialPort *port = Port()) (void)port->close(this);
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t UnkernelUSBUserClient::ExternalMethod(uint64_t selector,
                                                    IOUserClientMethodArguments *arguments,
                                                    const IOUserClientMethodDispatch *,
                                                    OSObject *, void *) {
    if (selector >= UKSelectorCount || arguments == nullptr) return kIOReturnBadArgument;
    return super::ExternalMethod(selector, arguments, &kDispatch[selector], this, nullptr);
}
