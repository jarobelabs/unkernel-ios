// SPDX-License-Identifier: GPL-2.0-or-later
#include "USBSerialProtocol.h"
#include <string.h>

namespace usbserial {

uint16_t little16(const uint8_t *bytes) {
    return bytes[0] | uint16_t(bytes[1]) << 8;
}

Family family(uint16_t vid, uint16_t pid, bool acm) {
    if (vid == 0x10c4 && pid == 0xea60) return Family::cp210x;
    if (vid == 0x1a86 && pid == 0x7523) return Family::ch340;
    if (vid == 0x0403 && (pid == 0x6001 || pid == 0x6015)) return Family::ftdi;
    if (!acm) return Family::unsupported;
    if (vid == 0x1a86 && pid == 0x55d4) return Family::ch9102;
    return Family::cdc;
}

bool findPort(const uint8_t *config, size_t length, int number, bool acm, Port &port) {
    if (!config || length < 9 || config[0] != 9 || config[1] != 2 ||
        little16(config + 2) != length || number < -1 || number > 255) return false;
    int data = -1, callData = -1, associationData = -1, current = -1;
    bool control = false;
    // Walk all descriptors before interpreting any pairing. Union takes
    // precedence over Call Management and a two-interface association.
    for (size_t offset = 9; offset < length;) {
        const uint8_t *d = config + offset;
        if (length - offset < 2 || d[0] < 2 || d[0] > length - offset) return false;
        switch (d[1]) {
        case 4:
            if (d[0] < 9) return false;
            current = d[2] == number && d[3] == 0 && d[5] == 2 && d[6] == 2 ? number : -1;
            if (current >= 0) control = true;
            break;
        case 5:
            if (d[0] < 7) return false;
            break;
        case 11:
            if (d[0] < 8) return false;
            if (d[2] == number && d[3] == 2 && d[4] == 2 && d[5] == 2 && number < 255)
                associationData = number + 1;
            break;
        case 0x24:
            if (d[0] < 3) return false;
            if (acm && current >= 0 && (d[2] == 6 || d[2] == 1)) {
                if (d[0] < 5) return false;
                if (d[2] == 6 && d[3] == number) data = d[4];
                if (d[2] == 1 && (d[3] & 2)) callData = d[4];
            }
            break;
        }
        offset += d[0];
    }
    if (acm) {
        if (!control) return false;
        if (data < 0) data = callData >= 0 ? callData : associationData;
        if (data < 0 || data == number) return false;
    }
    Port candidate{};
    bool eligible = false;
    bool found = false;
    for (size_t offset = 9; offset < length;) {
        const uint8_t *d = config + offset;
        if (d[1] == 4) {
            eligible = acm ? d[2] == data && d[5] == 0x0a :
                             (number < 0 || d[2] == number) && d[5] == 0xff;
            candidate = {uint8_t(acm ? number : d[2]), d[2], d[3], 0, 0, 0};
        } else if (eligible && d[1] == 5 && (d[3] & 3) == 2 && (d[2] & 0x0f)) {
            const auto packet = little16(d + 4) & 0x7ff;
            if (packet == 0 || packet > 1024) return false;
            if (d[2] & 0x80) {
                candidate.input = d[2];
                candidate.packetSize = packet;
            } else {
                candidate.output = d[2];
            }
        }
        if (eligible && candidate.input && candidate.output && (!found || port.alternate > candidate.alternate)) {
            port = candidate;
            found = true;
        }
        offset += d[0];
    }
    return found;
}

bool findCDCDataPort(const uint8_t *config, size_t length, uint8_t data, Port &port) {
    if (!config || length < 9 || config[0] != 9 || config[1] != 2 ||
        little16(config + 2) != length) return false;
    for (size_t offset = 9; offset < length;) {
        const uint8_t *d = config + offset;
        if (length - offset < 2 || d[0] < 2 || d[0] > length - offset) return false;
        if (d[1] == 4 && d[0] >= 9 && d[3] == 0 && d[5] == 2 && d[6] == 2) {
            Port candidate{};
            if (findPort(config, length, d[2], true, candidate) && candidate.data == data) {
                port = candidate;
                return true;
            }
        }
        offset += d[0];
    }
    return false;
}

size_t stripFTDIStatus(uint8_t *data, size_t length, size_t packetSize) {
    if (packetSize <= 2) return 0;
    size_t out = 0;
    for (size_t offset = 0; offset < length; offset += packetSize) {
        size_t packet = length - offset < packetSize ? length - offset : packetSize;
        if (packet <= 2) continue;
        memmove(data + out, data + offset + 2, packet - 2);
        out += packet - 2;
    }
    return out;
}

uint16_t controlIndex(Family kind, uint8_t interface, uint16_t deviceRelease) {
    // FT232AM/BM/R use index zero. FT-X uses channel A (1) on interface zero.
    if (kind == Family::ftdi) return deviceRelease == 0x1000 ? uint16_t(interface) + 1 : 0;
    return interface;
}

Requests setup(Family kind, uint16_t index) {
    switch (kind) {
    case Family::cp210x: return {{{0x41, 0x00, 1, index, 0, {}}}, 1};
    case Family::ch340: return {{{0xc0, 0x5f, 0, 0, 2, {}}, {0x40, 0xa1, 0, 0, 0, {}}}, 2};
    case Family::ftdi: return {{{0x40, 0, 0, index, 0, {}}, {0x40, 2, 0, index, 0, {}}}, 2};
    default: return {};
    }
}

static uint16_t ch340Divisor(uint32_t baud, uint8_t revision) {
    // 48 MHz / (2^(12 - 3*prescaler - fast) * divisor).
    for (int prescaler = 3; prescaler >= 0; --prescaler) {
        uint32_t clock = 48000000 >> (11 - 3 * prescaler);
        uint32_t divisor = clock / baud;
        if (divisor >= 512) continue;
        bool fast = divisor >= 9 && divisor <= 255;
        if (!fast) clock /= 2;
        divisor = (clock + baud / 2) / baud;
        if (fast && divisor % 2 == 0) {
            divisor /= 2;
            fast = false;
        }
        if (divisor < 2 || divisor > 256) continue;
        return (256 - divisor) << 8 | (revision > 0x27 ? 0x80 : 0) | (fast ? 4 : 0) | prescaler;
    }
    return 0;
}

Requests coding(Family kind, uint16_t index, uint16_t revision, LineCoding line) {
    const auto [baud, bits, parity, stop] = line;
    if (!baud || baud > 12000000 || bits < 5 || bits > 8 || parity > 4 || stop > 2) return {};
    Request speed{0x21, 0x20, 0, index, 7,
                  {uint8_t(baud), uint8_t(baud >> 8), uint8_t(baud >> 16), uint8_t(baud >> 24), stop, parity, bits}};
    switch (kind) {
    case Family::cdc:
    case Family::ch9102:
        return {{speed}, 1};
    case Family::cp210x: {
        if (baud > 2000000) return {};
        speed.type = 0x41;
        speed.code = 0x1e;
        speed.length = 4;
        const uint16_t format = bits << 8 | parity << 4 | stop;
        return {{speed, {0x41, 0x03, format, index, 0, {}}}, 2};
    }
    case Family::ftdi: {
        if (baud < 184 || baud > 3000000) return {};
        const bool ft232a = revision == 0x0200;
        uint32_t eighths = (24000000 + baud / 2) / baud;
        if (ft232a && eighths % 8 == 7) ++eighths;
        const uint8_t amFractions[] = {0, 3, 2, 2, 1, 1, 1, 0};
        const uint8_t bmFractions[] = {0, 3, 2, 4, 1, 5, 6, 7};
        const auto fractions = ft232a ? amFractions : bmFractions;
        uint32_t divisor = (eighths >> 3) | uint32_t(fractions[eighths & 7]) << 14;
        if (divisor == 1) divisor = 0;
        else if (!ft232a && divisor == 0x4001) divisor = 1;
        const uint16_t baudIndex = uint16_t(index ? (divisor >> 16) << 8 | index : divisor >> 16);
        const uint16_t format = bits | parity << 8 | stop << 11;
        return {{{0x40, 3, uint16_t(divisor), baudIndex, 0, {}},
                 {0x40, 4, format, index, 0, {}}}, 2};
    }
    case Family::ch340: {
        if (baud < 46 || baud > 3000000 || stop == 1) return {};
        const uint16_t divisor = ch340Divisor(baud, revision);
        if (!divisor) return {};
        const uint8_t parityBits[] = {0, 0x08, 0x18, 0x28, 0x38};
        const uint16_t format = 0xc0 | (bits - 5) | parityBits[parity] | (stop == 2 ? 4 : 0);
        if (revision < 0x30) {
            return {{{0x40, 0xa1, uint16_t(format << 8 | 0x9c), divisor, 0, {}}}, 1};
        }
        return {{{0x40, 0x9a, 0x1312, divisor, 0, {}}, {0x40, 0x9a, 0x2518, format, 0, {}}}, 2};
    }
    default: return {};
    }
}

Request modem(Family kind, uint16_t index, uint8_t mask, uint8_t lines) {
    switch (kind) {
    case Family::cp210x: return {0x41, 7, uint16_t(mask << 8 | (lines & mask)), index, 0, {}};
    case Family::ftdi: return {0x40, 1, uint16_t(mask << 8 | (lines & mask)), index, 0, {}};
    case Family::ch340: return {0x40, 0xa4, uint16_t(~(lines << 5)), 0, 0, {}};
    default: return {0x21, 0x22, lines, index, 0, {}};
    }
}

}
