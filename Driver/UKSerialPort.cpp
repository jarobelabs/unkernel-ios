// SPDX-License-Identifier: GPL-2.0-or-later

#include <string.h>

#include "UKLog.h"
#include "UKSerialPort.h"

namespace {

constexpr uint64_t kControlCapacity = 64;

kern_return_t makeBuffer(IOUSBHostInterface *interface, IOOptionBits direction, uint64_t capacity,
                         IOBufferMemoryDescriptor **buffer, uint8_t **bytes) {
    kern_return_t ret = interface->CreateIOBuffer(direction, capacity, buffer);
    if (ret != kIOReturnSuccess) return ret;
    IOAddressSegment range = {};
    ret = (*buffer)->GetAddressRange(&range);
    if (ret != kIOReturnSuccess) return ret;
    if (range.address == 0 || range.length < capacity) return kIOReturnNoMemory;
    *bytes = reinterpret_cast<uint8_t *>(range.address);
    return (*buffer)->SetLength(capacity);
}

} // namespace

kern_return_t UKSerialPort::attach(IOUSBHostInterface *control, IOUSBHostInterface *data, const uk::BulkPair &pipes,
                                   OSAction *readAction, OSAction *writeAction) {
    control_ = control;
    control_->retain();
    readAction_ = readAction;
    readAction_->retain();
    writeAction_ = writeAction;
    writeAction_->retain();
    // One packet per transfer: a longer one would sit on received bytes until
    // a short packet ended it (what Linux usb-serial does too).
    inTransferSize_ = pipes.inMaxPacket;

    ringStorage_ = IONewZero(uint8_t, kRingCapacity);
    readResult_ = IONewZero(UKReadResult, 1);
    if (ringStorage_ == nullptr || readResult_ == nullptr) return kIOReturnNoMemory;
    ring_.reset(ringStorage_, kRingCapacity);

    kern_return_t ret = data->CopyPipe(pipes.in, &inPipe_);
    if (ret != kIOReturnSuccess) return ret;
    ret = data->CopyPipe(pipes.out, &outPipe_);
    if (ret != kIOReturnSuccess) return ret;
    ret = makeBuffer(control_, kIOMemoryDirectionInOut, kControlCapacity, &controlBuffer_, &controlBytes_);
    if (ret != kIOReturnSuccess) return ret;
    ret = makeBuffer(data, kIOMemoryDirectionIn, inTransferSize_, &inBuffer_, &inBytes_);
    if (ret != kIOReturnSuccess) return ret;
    return makeBuffer(data, kIOMemoryDirectionOut, UK_MAX_WRITE, &outBuffer_, &outBytes_);
}

void UKSerialPort::release() {
    ring_.reset(nullptr, 0);
    if (ringStorage_ != nullptr) IOSafeDeleteNULL(ringStorage_, uint8_t, kRingCapacity);
    if (readResult_ != nullptr) IOSafeDeleteNULL(readResult_, UKReadResult, 1);
    if (configDescriptor != nullptr) IOSafeDeleteNULL(configDescriptor, uint8_t, info.configDescriptorLength);
    OSSafeReleaseNULL(inPipe_);
    OSSafeReleaseNULL(outPipe_);
    OSSafeReleaseNULL(controlBuffer_);
    OSSafeReleaseNULL(inBuffer_);
    OSSafeReleaseNULL(outBuffer_);
    OSSafeReleaseNULL(readAction_);
    OSSafeReleaseNULL(writeAction_);
    OSSafeReleaseNULL(control_);
}

// MARK: Pending calls

bool UKSerialPort::hold(uk::PendingSlot<Call> &slot, IOUserClient *client, OSAction *action) {
    if (!slot.put({client, action})) return false;
    client->retain();
    action->retain();
    return true;
}

void UKSerialPort::resolve(uk::PendingSlot<Call> &slot, IOReturn status, uint64_t count) {
    Call call = {};
    if (!slot.take(&call)) return;
    IOUserClientAsyncArgumentsArray arguments = {count};
    call.client->AsyncCompletion(call.action, status, arguments, 1);
    call.action->release();
    call.client->release();
}

// MARK: Control requests

kern_return_t UKSerialPort::send(const uk::ControlRequest &request, uint8_t *response) {
    if (control_ == nullptr || controlBytes_ == nullptr || request.wLength > sizeof(request.data)) {
        return kIOReturnNotReady;
    }
    const bool isIn = (request.bmRequestType & 0x80) != 0;
    if (!isIn) memcpy(controlBytes_, request.data, request.wLength);
    uint16_t transferred = 0;
    const kern_return_t ret = control_->DeviceRequest(
        request.bmRequestType, request.bRequest, request.wValue, request.wIndex, request.wLength,
        request.wLength > 0 ? controlBuffer_ : nullptr, &transferred, kControlTimeoutMs);
    if (ret != kIOReturnSuccess) {
        UKLogError("control request %{public}02x failed: %{public}#x", request.bRequest, ret);
        return ret;
    }
    if (isIn) {
        if (response == nullptr || transferred != request.wLength) return kIOReturnUnderrun;
        memcpy(response, controlBytes_, request.wLength);
    }
    return kIOReturnSuccess;
}

kern_return_t UKSerialPort::send(const uk::RequestList &list) {
    for (size_t i = 0; i < list.count; i++) {
        const kern_return_t ret = send(list.items[i]);
        if (ret != kIOReturnSuccess) return ret;
    }
    return kIOReturnSuccess;
}

kern_return_t UKSerialPort::applyLineCoding(const UKLineCoding &coding) {
    uk::RequestList list;
    if (!uk::lineCodingRequests(static_cast<UKChip>(info.chip), info.interfaceNumber, coding, chipVersion_, &list)) {
        return kIOReturnUnsupported;
    }
    return send(list);
}

kern_return_t UKSerialPort::applyControlLines(uint8_t mask, uint8_t value) {
    const uint8_t lines = uk::mergeControlLines(controlLines_, mask, value);
    uk::RequestList list;
    if (!uk::controlLineRequests(static_cast<UKChip>(info.chip), info.interfaceNumber, mask, lines, &list)) {
        return kIOReturnBadArgument;
    }
    const kern_return_t ret = send(list);
    if (ret == kIOReturnSuccess) controlLines_ = lines;
    return ret;
}

// MARK: Client calls

kern_return_t UKSerialPort::open(IOUserClient *client) {
    if (!state_.attached()) return kIOReturnNotAttached;
    if (!state_.open()) return kIOReturnExclusiveAccess;
    owner_ = client;
    ring_.clear();
    controlLines_ = 0;

    const UKChip chip = static_cast<UKChip>(info.chip);
    kern_return_t ret = kIOReturnSuccess;
    if (chip == UKChipCH34x) {
        uint8_t version[2] = {};
        ret = send(uk::ch34xVersionRequest(), version);
        chipVersion_ = version[0];
    }
    if (ret == kIOReturnSuccess) ret = send(uk::openRequests(chip, info.interfaceNumber));
    if (ret != kIOReturnSuccess) {
        state_.close();
        owner_ = nullptr;
        return ret;
    }
    // Defaults: 115200 8N1 with DTR and RTS asserted, as a tty open does on
    // Linux. Best effort, since some CDC devices implement neither request.
    (void)applyLineCoding({115200, 8, UKParityNone, UKStopBitsOne, 0});
    const uint8_t both = UKControlLineDTR | UKControlLineRTS;
    (void)applyControlLines(both, both);
    armRead();
    return kIOReturnSuccess;
}

kern_return_t UKSerialPort::close(IOUserClient *client) {
    // A second close, or one from a client that never opened the port.
    if (client == nullptr || client != owner_) return kIOReturnNotOpen;
    shutDown(kIOReturnAborted);
    return kIOReturnSuccess;
}

void UKSerialPort::shutDown(IOReturn reason) {
    owner_ = nullptr;
    if (!state_.close()) return;
    const uint8_t both = UKControlLineDTR | UKControlLineRTS;
    (void)applyControlLines(both, 0);
    (void)send(uk::closeRequests(static_cast<UKChip>(info.chip), info.interfaceNumber));
    ring_.clear();
    abortPipes();
    resolve(waiter_, reason);
    resolve(writer_, reason);
}

void UKSerialPort::detach() {
    owner_ = nullptr;
    state_.detach();
    ring_.clear();
    abortPipes();
    resolve(waiter_, kIOReturnNotAttached);
    resolve(writer_, kIOReturnNotAttached);
}

void UKSerialPort::abortPipes() {
    // Asynchronous: the completions arrive later on this queue.
    if (inPipe_ != nullptr && state_.readInFlight()) {
        (void)inPipe_->Abort(kIOUSBAbortAsynchronous, kIOReturnAborted, nullptr);
    }
    if (outPipe_ != nullptr && state_.writeInFlight()) {
        (void)outPipe_->Abort(kIOUSBAbortAsynchronous, kIOReturnAborted, nullptr);
    }
}

kern_return_t UKSerialPort::setLineCoding(IOUserClient *client, const UKLineCoding &coding) {
    if (!owns(client)) return kIOReturnNotOpen;
    return applyLineCoding(coding);
}

kern_return_t UKSerialPort::setControlLines(IOUserClient *client, uint8_t mask, uint8_t value) {
    if (!owns(client)) return kIOReturnNotOpen;
    return applyControlLines(mask, value);
}

kern_return_t UKSerialPort::read(IOUserClient *client, const UKReadResult **result) {
    if (!owns(client)) return kIOReturnNotOpen;
    readResult_->count = static_cast<uint32_t>(ring_.pop(readResult_->bytes, UK_MAX_READ));
    *result = readResult_;
    armRead(); // room again
    return kIOReturnSuccess;
}

kern_return_t UKSerialPort::waitForData(IOUserClient *client, OSAction *completion) {
    if (!owns(client)) return state_.failed() ? kIOReturnIOError : kIOReturnNotOpen;
    if (!hold(waiter_, client, completion)) return kIOReturnBusy;
    if (ring_.size() > 0) resolve(waiter_, kIOReturnSuccess);
    else armRead();
    return kIOReturnSuccess;
}

kern_return_t UKSerialPort::write(IOUserClient *client, OSAction *completion, const void *bytes, size_t length) {
    if (!owns(client)) return kIOReturnNotOpen;
    if (bytes == nullptr || length == 0 || length > UK_MAX_WRITE) return kIOReturnBadArgument;
    // Also busy while an aborted write still owns the buffer.
    if (!state_.canWrite() || writer_.occupied()) return kIOReturnBusy;
    memcpy(outBytes_, bytes, length);
    const kern_return_t ret = outPipe_->AsyncIO(outBuffer_, static_cast<uint32_t>(length), writeAction_,
                                                kWriteTimeoutMs);
    if (ret != kIOReturnSuccess) return ret;
    state_.writeSubmitted();
    writeLength_ = static_cast<uint32_t>(length);
    hold(writer_, client, completion); // checked empty above
    return kIOReturnSuccess;
}

// MARK: USB completions

void UKSerialPort::armRead() {
    if (inPipe_ == nullptr || !state_.shouldRead(ring_.freeSpace(), inTransferSize_)) return;
    const kern_return_t ret = inPipe_->AsyncIO(inBuffer_, inTransferSize_, readAction_, 0);
    if (ret == kIOReturnSuccess) {
        state_.readSubmitted();
    } else {
        UKLogError("bulk IN submit failed: %{public}#x", ret);
        resolve(waiter_, ret);
    }
}

void UKSerialPort::readComplete(IOReturn status, uint32_t count) {
    state_.readFinished();
    // Aborted by close or detach (their calls are already answered); if the
    // port has been reopened since, armRead() starts over.
    if (status == kIOReturnAborted || !state_.isOpen()) {
        armRead();
        return;
    }
    if (status != kIOReturnSuccess) {
        UKLogError("bulk IN failed: %{public}#x", status);
        (void)inPipe_->ClearStall(true);
        if (state_.readErrored()) {
            resolve(waiter_, status);
            return;
        }
        armRead();
        return;
    }
    state_.readSucceeded();
    size_t length = count <= inTransferSize_ ? count : inTransferSize_;
    if (info.chip == UKChipFTDI) length = uk::stripFTDIStatus(inBytes_, length, inTransferSize_);
    // shouldRead() reserved room for a whole transfer, so this always fits.
    if (length > 0 && ring_.push(inBytes_, length)) resolve(waiter_, kIOReturnSuccess);
    armRead();
}

void UKSerialPort::writeComplete(IOReturn status, uint32_t count) {
    state_.writeFinished();
    if (status != kIOReturnSuccess && status != kIOReturnAborted && state_.isOpen()) {
        UKLogError("bulk OUT failed: %{public}#x", status);
        (void)outPipe_->ClearStall(true);
    }
    if (status == kIOReturnSuccess && count != writeLength_) status = kIOReturnUnderrun;
    // Empty if close or detach already answered the call.
    resolve(writer_, status, count);
}
