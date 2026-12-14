// SPDX-License-Identifier: GPL-2.0-or-later
//
// The bookkeeping of one serial port: whether it is open, which USB transfers
// are in flight, and which client calls still await an answer. The driver runs
// on one serial dispatch queue, so there is no locking here.

#pragma once

#include <stddef.h>
#include <stdint.h>

namespace uk {

/// Holds at most one pending client call. take() hands it out exactly once, so
/// whichever of completion, close and detach gets there first answers the call
/// and the others find nothing.
template <typename T>
class PendingSlot {
public:
    bool occupied() const { return occupied_; }
    bool put(const T &value) {
        if (occupied_) return false;
        value_ = value;
        occupied_ = true;
        return true;
    }
    bool take(T *out) {
        if (!occupied_) return false;
        occupied_ = false;
        *out = value_;
        value_ = T{};
        return true;
    }

private:
    T value_{};
    bool occupied_ = false;
};

/// A transfer stays "in flight" from submission until the USB stack calls back,
/// even if the port was closed in between: its buffer must not be reused until
/// then.
class PortState {
public:
    static constexpr uint32_t kMaxReadErrors = 3;

    bool attached() const { return attached_; }
    bool isOpen() const { return open_; }
    bool failed() const { return readErrors_ > kMaxReadErrors; }
    bool readInFlight() const { return readInFlight_; }
    bool writeInFlight() const { return writeInFlight_; }

    bool open() {
        if (!attached_ || open_) return false;
        open_ = true;
        readErrors_ = 0;
        return true;
    }
    /// True if the port was open, so there is something to shut down.
    bool close() {
        const bool was = open_;
        open_ = false;
        return was;
    }
    void detach() {
        attached_ = false;
        open_ = false;
    }

    bool usable() const { return attached_ && open_ && !failed(); }

    /// Whether to submit a bulk IN now: only with room for a whole transfer,
    /// so nothing received is ever dropped (the chip holds it until then).
    bool shouldRead(size_t freeSpace, size_t transferSize) const {
        return usable() && !readInFlight_ && freeSpace >= transferSize;
    }
    void readSubmitted() { readInFlight_ = true; }
    void readFinished() { readInFlight_ = false; }
    void readSucceeded() { readErrors_ = 0; }
    /// True once the errors in a row are too many to carry on.
    bool readErrored() {
        if (readErrors_ <= kMaxReadErrors) readErrors_++;
        return failed();
    }

    bool canWrite() const { return usable() && !writeInFlight_; }
    void writeSubmitted() { writeInFlight_ = true; }
    void writeFinished() { writeInFlight_ = false; }

private:
    bool attached_ = true;
    bool open_ = false;
    bool readInFlight_ = false;
    bool writeInFlight_ = false;
    uint32_t readErrors_ = 0;
};

} // namespace uk
