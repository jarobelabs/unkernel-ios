// SPDX-License-Identifier: GPL-2.0-or-later
//
// Buffering of bulk IN data between the USB pipe and the app.

#pragma once

#include <stddef.h>
#include <stdint.h>

namespace uk {

/// A byte FIFO over storage the caller owns. It never overwrites: a push that
/// does not fit is refused whole.
class ByteRing {
public:
    void reset(uint8_t *storage, size_t capacity) {
        storage_ = storage;
        capacity_ = storage ? capacity : 0;
        clear();
    }
    void clear() { head_ = 0; count_ = 0; }
    size_t size() const { return count_; }
    size_t freeSpace() const { return capacity_ - count_; }

    bool push(const uint8_t *data, size_t length) {
        if (length > freeSpace()) return false;
        for (size_t i = 0; i < length; i++) storage_[(head_ + count_ + i) % capacity_] = data[i];
        count_ += length;
        return true;
    }

    size_t pop(uint8_t *out, size_t maxLength) {
        const size_t n = maxLength < count_ ? maxLength : count_;
        for (size_t i = 0; i < n; i++) out[i] = storage_[(head_ + i) % capacity_];
        if (n > 0) head_ = (head_ + n) % capacity_;
        count_ -= n;
        return n;
    }

private:
    uint8_t *storage_ = nullptr;
    size_t capacity_ = 0;
    size_t head_ = 0;
    size_t count_ = 0;
};

/// FTDI chips start every bulk IN packet with two modem status bytes (Linux
/// ftdi_sio.c, ftdi_process_read_urb). Removes them in place and returns the
/// number of data bytes left at the front of `data`.
inline size_t stripFTDIStatus(uint8_t *data, size_t length, size_t maxPacketSize) {
    if (maxPacketSize <= 2) return 0;
    size_t out = 0;
    for (size_t start = 0; start < length; start += maxPacketSize) {
        const size_t remaining = length - start;
        const size_t packet = remaining < maxPacketSize ? remaining : maxPacketSize;
        for (size_t i = 2; i < packet; i++) data[out++] = data[start + i];
    }
    return out;
}

} // namespace uk
