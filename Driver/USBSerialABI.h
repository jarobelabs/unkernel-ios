// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <stdint.h>

enum {
    UKUSBVersion = 1,
    UKUSBMaxTransfer = 4096,
    UKUSBMaxTimeout = 500,
    UKUSBMetadata = 0,
    UKUSBConfiguration = 1,
    UKUSBOpen = 2,
    UKUSBClose = 3,
    UKUSBLineCoding = 4,
    UKUSBModem = 5,
    UKUSBRead = 6,
    UKUSBWrite = 7
};

// Every call takes the ABI version as its first scalar. Configuration takes
// a byte offset and returns a chunk. Bulk calls take a timeout in milliseconds.
typedef struct {
    uint32_t location;
    uint16_t configurationLength;
    uint8_t address;
    uint8_t interfaceNumber;
    uint8_t deviceDescriptor[18];
    // Raw USB string descriptors (length, type, UTF-16LE). Zero if unavailable.
    uint8_t manufacturer[256];
    uint8_t product[256];
    uint8_t serial[256];
    uint8_t reserved[2];
} UKUSBPortMetadata;

#ifdef __cplusplus
static_assert(sizeof(UKUSBPortMetadata) == 796, "Unexpected metadata ABI layout");
#endif
