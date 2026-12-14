// SPDX-License-Identifier: GPL-2.0-or-later
//
// Parsing of USB descriptors. The bytes come from the attached device, which is
// untrusted: every length is checked before anything is read.
//
// Layouts: USB 2.0 §9.6 (device, configuration, interface, endpoint, string)
// and CDC 1.2 §5.2.3 (functional descriptors). Which interface carries a CDC
// function's data follows Linux drivers/usb/class/cdc-acm.c, acm_probe():
// union descriptor, else call management descriptor.

#pragma once

#include <stddef.h>
#include <stdint.h>

#include "../Shared/UnkernelUSBABI.h"

namespace uk {

constexpr uint8_t kDescriptorConfiguration = 0x02;
constexpr uint8_t kDescriptorString = 0x03;
constexpr uint8_t kDescriptorInterface = 0x04;
constexpr uint8_t kDescriptorEndpoint = 0x05;
constexpr uint8_t kDescriptorCSInterface = 0x24;
constexpr uint8_t kCDCSubtypeCallManagement = 0x01;
constexpr uint8_t kCDCSubtypeUnion = 0x06;
constexpr uint8_t kClassCDCControl = 0x02;
constexpr uint8_t kSubclassACM = 0x02;
constexpr uint8_t kClassCDCData = 0x0A;
constexpr uint8_t kEndpointBulk = 0x02;

struct InterfaceInfo {
    uint8_t number;
    uint8_t interfaceClass;
    uint8_t interfaceSubClass;
    uint8_t interfaceProtocol;
};

struct BulkPair {
    uint8_t in;
    uint8_t out;
    uint16_t inMaxPacket;
    uint16_t outMaxPacket;
};

inline uint16_t readLE16(const uint8_t *p) {
    return static_cast<uint16_t>(p[0] | (p[1] << 8));
}

/// The usable length of a configuration descriptor (wTotalLength), or 0 if the
/// header is malformed or claims more bytes than were supplied.
inline size_t configurationLength(const uint8_t *config, size_t available) {
    if (config == nullptr || available < 9) return 0;
    if (config[0] < 9 || config[1] != kDescriptorConfiguration) return 0;
    const size_t total = readLE16(config + 2);
    if (total < config[0] || total > available) return 0;
    return total;
}

/// Calls visit(descriptor, length) for each descriptor after the configuration
/// header. Returns false if any descriptor is truncated or shorter than its
/// own header, in which case nothing parsed from it can be trusted.
template <typename Visit>
bool forEachDescriptor(const uint8_t *config, size_t available, Visit visit) {
    const size_t total = configurationLength(config, available);
    if (total == 0) return false;
    size_t offset = config[0];
    while (offset < total) {
        if (total - offset < 2) return false;
        const size_t length = config[offset];
        if (length < 2 || length > total - offset) return false;
        visit(config + offset, length);
        offset += length;
    }
    return true;
}

/// The default alternate setting of an interface.
inline bool findInterface(const uint8_t *config, size_t available, uint8_t number, InterfaceInfo *out) {
    bool found = false;
    const bool valid = forEachDescriptor(config, available, [&](const uint8_t *d, size_t length) {
        if (found || d[1] != kDescriptorInterface || length < 9) return;
        if (d[2] != number || d[3] != 0) return;
        *out = {d[2], d[5], d[6], d[7]};
        found = true;
    });
    return valid && found;
}

/// The first bulk IN and bulk OUT endpoints of an interface's default setting.
inline bool findBulkPair(const uint8_t *config, size_t available, uint8_t interfaceNumber, BulkPair *out) {
    BulkPair pair = {};
    bool inside = false;
    const bool valid = forEachDescriptor(config, available, [&](const uint8_t *d, size_t length) {
        if (d[1] == kDescriptorInterface) {
            inside = length >= 9 && d[2] == interfaceNumber && d[3] == 0;
            return;
        }
        if (!inside || d[1] != kDescriptorEndpoint || length < 7) return;
        if ((d[3] & 0x03) != kEndpointBulk) return;
        const uint16_t maxPacket = readLE16(d + 4) & 0x07FF;
        // 0 would divide by zero later; USB 3 tops out at 1024.
        if (maxPacket == 0 || maxPacket > 1024 || (d[2] & 0x0F) == 0) return;
        if (d[2] & 0x80) {
            if (pair.in == 0) { pair.in = d[2]; pair.inMaxPacket = maxPacket; }
        } else {
            if (pair.out == 0) { pair.out = d[2]; pair.outMaxPacket = maxPacket; }
        }
    });
    if (!valid || pair.in == 0 || pair.out == 0) return false;
    *out = pair;
    return true;
}

/// The data interface of the CDC function whose control interface is `control`.
inline bool findCDCDataInterface(const uint8_t *config, size_t available, uint8_t control, uint8_t *data) {
    // A device with all three endpoints on one interface.
    BulkPair pair;
    if (findBulkPair(config, available, control, &pair)) {
        *data = control;
        return true;
    }
    int unionData = -1;
    int callData = -1;
    bool inside = false;
    const bool valid = forEachDescriptor(config, available, [&](const uint8_t *d, size_t length) {
        if (d[1] == kDescriptorInterface) {
            inside = length >= 9 && d[2] == control && d[3] == 0;
            return;
        }
        if (!inside || d[1] != kDescriptorCSInterface || length < 5) return;
        if (d[2] == kCDCSubtypeUnion && d[3] == control) unionData = d[4];
        if (d[2] == kCDCSubtypeCallManagement) callData = d[4];
    });
    if (!valid) return false;
    const int candidate = unionData >= 0 ? unionData : callData;
    if (candidate < 0 || !findBulkPair(config, available, static_cast<uint8_t>(candidate), &pair)) return false;
    *data = static_cast<uint8_t>(candidate);
    return true;
}

/// Which request set an interface needs. CH9102 (1A86:55D4) and the Espressif
/// USB-Serial/JTAG unit are CDC-ACM devices: Linux lists 55d4 in cdc-acm.c,
/// not in ch341.c.
inline UKChip chipFor(uint16_t vendorID, uint16_t productID, uint8_t interfaceClass, uint8_t interfaceSubClass) {
    if (vendorID == 0x10C4 && productID == 0xEA60) return UKChipCP210x;
    if (vendorID == 0x1A86 && productID == 0x7523) return UKChipCH34x;
    if (vendorID == 0x0403 && (productID == 0x6001 || productID == 0x6015)) return UKChipFTDI;
    if (interfaceClass == kClassCDCControl && interfaceSubClass == kSubclassACM) return UKChipCDCACM;
    return UKChipUnknown;
}

/// Decodes a string descriptor (UTF-16LE) into NUL-terminated UTF-8. Returns
/// false, leaving `out` empty, for a malformed descriptor. A lone surrogate
/// becomes U+FFFD; the text stops at an embedded NUL or when `out` is full.
inline bool decodeStringDescriptor(const uint8_t *descriptor, size_t available, char *out, size_t capacity) {
    if (out == nullptr || capacity == 0) return false;
    out[0] = '\0';
    if (descriptor == nullptr || available < 2) return false;
    const size_t length = descriptor[0];
    if (length < 2 || length > available || (length % 2) != 0 || descriptor[1] != kDescriptorString) return false;

    size_t written = 0;
    for (size_t i = 2; i + 1 < length; i += 2) {
        uint32_t code = readLE16(descriptor + i);
        if (code == 0) break;
        if (code >= 0xD800 && code <= 0xDFFF) {
            const uint32_t low = (i + 3 < length) ? readLE16(descriptor + i + 2) : 0;
            if (code <= 0xDBFF && low >= 0xDC00 && low <= 0xDFFF) {
                code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
                i += 2;
            } else {
                code = 0xFFFD;
            }
        }
        uint8_t utf8[4];
        size_t n = 0;
        if (code < 0x80) {
            utf8[n++] = static_cast<uint8_t>(code);
        } else if (code < 0x800) {
            utf8[n++] = static_cast<uint8_t>(0xC0 | (code >> 6));
            utf8[n++] = static_cast<uint8_t>(0x80 | (code & 0x3F));
        } else if (code < 0x10000) {
            utf8[n++] = static_cast<uint8_t>(0xE0 | (code >> 12));
            utf8[n++] = static_cast<uint8_t>(0x80 | ((code >> 6) & 0x3F));
            utf8[n++] = static_cast<uint8_t>(0x80 | (code & 0x3F));
        } else {
            utf8[n++] = static_cast<uint8_t>(0xF0 | (code >> 18));
            utf8[n++] = static_cast<uint8_t>(0x80 | ((code >> 12) & 0x3F));
            utf8[n++] = static_cast<uint8_t>(0x80 | ((code >> 6) & 0x3F));
            utf8[n++] = static_cast<uint8_t>(0x80 | (code & 0x3F));
        }
        if (written + n + 1 > capacity) break;
        for (size_t j = 0; j < n; j++) out[written++] = static_cast<char>(utf8[j]);
    }
    out[written] = '\0';
    return true;
}

} // namespace uk
