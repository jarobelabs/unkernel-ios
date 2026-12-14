// SPDX-License-Identifier: GPL-2.0-or-later
//
// The control requests each chip needs. Encoding only: the driver sends them.
//
// Sources: Linux drivers/usb/serial/cp210x.c, ch341.c and ftdi_sio.c(.h),
// drivers/usb/class/cdc-acm.c, and USB CDC PSTN subclass 1.2 §6.3.

#pragma once

#include <stddef.h>
#include <stdint.h>

#include "../Shared/UnkernelUSBABI.h"
#include "UKBaud.hpp"

namespace uk {

constexpr uint8_t kRequestOutVendorDevice = 0x40;
constexpr uint8_t kRequestInVendorDevice = 0xC0;
constexpr uint8_t kRequestOutVendorInterface = 0x41;
constexpr uint8_t kRequestOutClassInterface = 0x21;

struct ControlRequest {
    uint8_t bmRequestType;
    uint8_t bRequest;
    uint16_t wValue;
    uint16_t wIndex;
    uint16_t wLength;
    uint8_t data[7];
};

/// A short, fixed list of requests to send in order.
struct RequestList {
    static constexpr size_t capacity = 4;
    ControlRequest items[capacity];
    size_t count = 0;

    void add(uint8_t type, uint8_t request, uint16_t value, uint16_t index) {
        if (count < capacity) items[count++] = {type, request, value, index, 0, {}};
    }
    void addData(uint8_t type, uint8_t request, uint16_t index, const uint8_t *data, uint8_t length) {
        if (count >= capacity || length > sizeof(items[0].data)) return;
        ControlRequest r = {type, request, 0, index, length, {}};
        for (uint8_t i = 0; i < length; i++) r.data[i] = data[i];
        items[count++] = r;
    }
};

/// CH34x only: read the chip version, which changes how line coding is set.
/// Two bytes come back; the first is the version (ch341_configure).
inline ControlRequest ch34xVersionRequest() {
    return {kRequestInVendorDevice, 0x5F, 0, 0, 2, {}};
}

/// What to send when a port is opened, before line coding and control lines.
inline RequestList openRequests(UKChip chip, uint8_t interfaceNumber) {
    RequestList list;
    switch (chip) {
    case UKChipCP210x: // IFC_ENABLE, UART_ENABLE
        list.add(kRequestOutVendorInterface, 0x00, 0x0001, interfaceNumber);
        break;
    case UKChipCH34x: // SERIAL_INIT
        list.add(kRequestOutVendorDevice, 0xA1, 0, 0);
        break;
    case UKChipFTDI: // reset, then flow control off
        list.add(kRequestOutVendorDevice, 0, 0, 0);
        list.add(kRequestOutVendorDevice, 2, 0, 0);
        break;
    default:
        break;
    }
    return list;
}

/// What to send when a port is closed, after the control lines are dropped.
inline RequestList closeRequests(UKChip chip, uint8_t interfaceNumber) {
    RequestList list;
    if (chip == UKChipCP210x) { // PURGE all queues, then IFC_ENABLE off
        list.add(kRequestOutVendorInterface, 0x12, 0x000F, interfaceNumber);
        list.add(kRequestOutVendorInterface, 0x00, 0x0000, interfaceNumber);
    }
    return list;
}

/// Fills `list` with the requests that set `coding`. False if the chip cannot
/// do it. `chipVersion` matters only for CH34x.
inline bool lineCodingRequests(UKChip chip, uint8_t interfaceNumber, const UKLineCoding &coding,
                               uint8_t chipVersion, RequestList *list) {
    const uint32_t baud = coding.baudRate;
    const uint8_t bits = coding.dataBits;
    const uint8_t parity = coding.parity;
    const uint8_t stop = coding.stopBits;
    if (baud == 0 || parity > UKParitySpace || stop > UKStopBitsTwo) return false;
    *list = RequestList{};

    switch (chip) {
    case UKChipCDCACM: { // SET_LINE_CODING (PSTN 1.2 §6.3.10, table 17)
        if (!(bits == 5 || bits == 6 || bits == 7 || bits == 8 || bits == 16)) return false;
        const uint8_t data[7] = {
            static_cast<uint8_t>(baud), static_cast<uint8_t>(baud >> 8),
            static_cast<uint8_t>(baud >> 16), static_cast<uint8_t>(baud >> 24),
            stop, parity, bits,
        };
        list->addData(kRequestOutClassInterface, 0x20, interfaceNumber, data, 7);
        return true;
    }
    case UKChipCP210x: { // SET_BAUDRATE (u32 LE), SET_LINE_CTL
        if (bits < 5 || bits > 8 || baud < 300 || baud > 3000000) return false;
        const uint8_t data[4] = {
            static_cast<uint8_t>(baud), static_cast<uint8_t>(baud >> 8),
            static_cast<uint8_t>(baud >> 16), static_cast<uint8_t>(baud >> 24),
        };
        list->addData(kRequestOutVendorInterface, 0x1E, interfaceNumber, data, 4);
        const uint16_t control = static_cast<uint16_t>(bits << 8 | parity << 4 | stop);
        list->add(kRequestOutVendorInterface, 0x03, control, interfaceNumber);
        return true;
    }
    case UKChipCH34x: {
        if (bits < 5 || bits > 8 || stop == UKStopBitsOnePointFive) return false;
        uint16_t divisor = 0;
        if (!ch34xDivisor(baud, &divisor)) return false;
        // Bit 7: send received bytes at once instead of in full packets
        // (ch341_set_baudrate_lcr).
        if (chipVersion > 0x27) divisor |= 0x80;
        // Chips before 0x30 have no writable LCR, so only 8N1 is possible.
        if (chipVersion < 0x30 && !(bits == 8 && parity == UKParityNone && stop == UKStopBitsOne)) return false;
        list->add(kRequestOutVendorDevice, 0x9A, 0x1312, divisor); // WRITE_REG divisor, prescaler
        if (chipVersion >= 0x30) {
            uint8_t lcr = 0xC0 | static_cast<uint8_t>(bits - 5); // enable RX, TX
            if (parity != UKParityNone) lcr |= 0x08;
            if (parity == UKParityEven || parity == UKParitySpace) lcr |= 0x10;
            if (parity == UKParityMark || parity == UKParitySpace) lcr |= 0x20;
            if (stop == UKStopBitsTwo) lcr |= 0x04;
            list->add(kRequestOutVendorDevice, 0x9A, 0x2518, lcr); // WRITE_REG LCR2, LCR
        }
        return true;
    }
    case UKChipFTDI: { // SET_BAUDRATE, SET_DATA
        if ((bits != 7 && bits != 8) || stop == UKStopBitsOnePointFive) return false;
        uint32_t divisor = 0;
        if (!ftdiDivisor(baud, &divisor)) return false;
        list->add(kRequestOutVendorDevice, 3, static_cast<uint16_t>(divisor), static_cast<uint16_t>(divisor >> 16));
        const uint16_t value = static_cast<uint16_t>(bits | parity << 8 | stop << 11);
        list->add(kRequestOutVendorDevice, 4, value, 0);
        return true;
    }
    default:
        return false;
    }
}

/// The new control-line state after changing the lines in `mask` to `value`.
inline uint8_t mergeControlLines(uint8_t current, uint8_t mask, uint8_t value) {
    const uint8_t all = UKControlLineDTR | UKControlLineRTS;
    return static_cast<uint8_t>(((current & ~mask) | (value & mask)) & all);
}

/// The request that changes the lines in `mask`. `lines` is the full state
/// after the change (mergeControlLines): CDC and CH34x always send both lines,
/// CP210x and FTDI send only the ones being changed. DTR and RTS in one
/// request change together, which esptool's auto-reset relies on.
inline bool controlLineRequests(UKChip chip, uint8_t interfaceNumber, uint8_t mask, uint8_t lines, RequestList *list) {
    mask &= UKControlLineDTR | UKControlLineRTS;
    if (mask == 0) return false;
    *list = RequestList{};
    switch (chip) {
    case UKChipCDCACM: // SET_CONTROL_LINE_STATE (PSTN 1.2 §6.3.12): D0 DTR, D1 RTS
        list->add(kRequestOutClassInterface, 0x22, lines, interfaceNumber);
        return true;
    case UKChipCP210x: // SET_MHS: low byte state, high byte which lines to write
        list->add(kRequestOutVendorInterface, 0x07,
                  static_cast<uint16_t>(mask << 8 | (lines & mask)), interfaceNumber);
        return true;
    case UKChipCH34x: { // MODEM_CTRL: inverted; DTR is bit 5, RTS bit 6
        const uint16_t bits = static_cast<uint16_t>(((lines & UKControlLineDTR) ? 0x20 : 0)
                                                  | ((lines & UKControlLineRTS) ? 0x40 : 0));
        list->add(kRequestOutVendorDevice, 0xA4, static_cast<uint16_t>(~bits), 0);
        return true;
    }
    case UKChipFTDI: // MODEM_CTRL: high byte which lines, low byte state
        list->add(kRequestOutVendorDevice, 1, static_cast<uint16_t>(mask << 8 | (lines & mask)), 0);
        return true;
    default:
        return false;
    }
}

} // namespace uk
