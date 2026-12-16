// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stddef.h>
#include <stdint.h>

namespace usbserial {

enum class Family { unsupported, cp210x, ch340, ftdi, cdc, ch9102 };
Family family(uint16_t vendor, uint16_t product, bool acm);

struct Port {
    uint8_t control, data, alternate, input, output;
    uint16_t packetSize;
};

// For ACM, number names the control interface. For vendor devices -1 selects
// the first vendor interface with a bulk pair.
bool findPort(const uint8_t *config, size_t length, int number, bool acm, Port &port);
bool findCDCDataPort(const uint8_t *config, size_t length, uint8_t data, Port &port);
uint16_t little16(const uint8_t *bytes);
size_t stripFTDIStatus(uint8_t *data, size_t length, size_t packetSize);

struct Request {
    uint8_t type, code;
    uint16_t value, index;
    uint8_t length;
    uint8_t payload[7];
};

struct Requests {
    Request items[3];
    size_t count;
};

struct LineCoding {
    uint32_t baud;
    uint8_t bits, parity, stop;
};

uint16_t controlIndex(Family family, uint8_t interface, uint16_t deviceRelease);
Requests setup(Family family, uint16_t index);
Requests coding(Family family, uint16_t index, uint16_t revision, LineCoding line);
Request modem(Family family, uint16_t index, uint8_t mask, uint8_t lines);

}
