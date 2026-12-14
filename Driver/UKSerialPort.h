// SPDX-License-Identifier: GPL-2.0-or-later
//
// One serial function: its pipes, buffers and pending client calls. The driver
// and its user clients share one dispatch queue, so nothing here is locked.

#pragma once

#include <DriverKit/DriverKit.h>
#include <USBDriverKit/USBDriverKit.h>

#include "Protocol/UKByteRing.hpp"
#include "Protocol/UKChipRequests.hpp"
#include "Protocol/UKDescriptors.hpp"
#include "Protocol/UKPortState.hpp"

class UKSerialPort {
public:
    static constexpr size_t kRingCapacity = 64 * 1024;
    static constexpr uint32_t kControlTimeoutMs = 1000;
    static constexpr uint32_t kWriteTimeoutMs = 5000;

    /// Takes a reference on the pipes and actions and allocates buffers. On
    /// failure the caller still calls release().
    kern_return_t attach(IOUSBHostInterface *control, IOUSBHostInterface *data, const uk::BulkPair &pipes,
                         OSAction *readAction, OSAction *writeAction);
    /// Frees everything attach() took. Call only after detach() and after the
    /// actions have been cancelled.
    void release();

    UKDeviceInfo info = {};
    uint8_t *configDescriptor = nullptr;

    kern_return_t open(IOUserClient *client);
    kern_return_t close(IOUserClient *client);
    kern_return_t setLineCoding(IOUserClient *client, const UKLineCoding &coding);
    kern_return_t setControlLines(IOUserClient *client, uint8_t mask, uint8_t value);
    kern_return_t read(IOUserClient *client, const UKReadResult **result);
    kern_return_t waitForData(IOUserClient *client, OSAction *completion);
    kern_return_t write(IOUserClient *client, OSAction *completion, const void *bytes, size_t length);

    void readComplete(IOReturn status, uint32_t count);
    void writeComplete(IOReturn status, uint32_t count);

    /// The device is gone: fail every pending call and abort the pipes.
    void detach();

private:
    struct Call {
        IOUserClient *client;
        OSAction *action;
    };

    bool owns(IOUserClient *client) const { return client != nullptr && client == owner_ && state_.usable(); }
    kern_return_t send(const uk::ControlRequest &request, uint8_t *response = nullptr);
    kern_return_t send(const uk::RequestList &list);
    kern_return_t applyLineCoding(const UKLineCoding &coding);
    kern_return_t applyControlLines(uint8_t mask, uint8_t value);
    void armRead();
    void shutDown(IOReturn reason);
    void abortPipes();
    static bool hold(uk::PendingSlot<Call> &slot, IOUserClient *client, OSAction *action);
    static void resolve(uk::PendingSlot<Call> &slot, IOReturn status, uint64_t count = 0);

    uk::PortState state_;
    uk::PendingSlot<Call> waiter_;
    uk::PendingSlot<Call> writer_;
    uk::ByteRing ring_;
    IOUserClient *owner_ = nullptr; // not retained; cleared by close()

    IOUSBHostInterface *control_ = nullptr;
    IOUSBHostPipe *inPipe_ = nullptr;
    IOUSBHostPipe *outPipe_ = nullptr;
    IOBufferMemoryDescriptor *controlBuffer_ = nullptr;
    IOBufferMemoryDescriptor *inBuffer_ = nullptr;
    IOBufferMemoryDescriptor *outBuffer_ = nullptr;
    uint8_t *controlBytes_ = nullptr;
    uint8_t *inBytes_ = nullptr;
    uint8_t *outBytes_ = nullptr;
    uint8_t *ringStorage_ = nullptr;
    UKReadResult *readResult_ = nullptr;
    OSAction *readAction_ = nullptr;
    OSAction *writeAction_ = nullptr;

    uint32_t inTransferSize_ = 0;
    uint32_t writeLength_ = 0;
    uint8_t controlLines_ = 0;
    uint8_t chipVersion_ = 0;
};
