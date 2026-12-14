// SPDX-License-Identifier: GPL-2.0-or-later
//
// The contract between the app and the UnkernelUSB driver extension: user
// client selectors and the structures that cross it. Plain C, so the driver
// (C++), the app (Swift, through a bridging header) and the tests share one
// definition. No system headers beyond <stdint.h>.

#ifndef UNKERNEL_USB_ABI_H
#define UNKERNEL_USB_ABI_H

#include <stdint.h>

#define UK_ABI_VERSION 1

/// A USB string descriptor holds at most 126 UTF-16 units, at most 378 bytes
/// of UTF-8, plus the terminating NUL.
#define UK_STRING_CAPACITY 384
#define UK_DEVICE_DESCRIPTOR_LENGTH 18
/// A serial adapter's configuration descriptor is under 200 bytes. A device
/// with a longer one than this is not exposed.
#define UK_MAX_CONFIG_DESCRIPTOR 4096
/// Largest bulk OUT per call, and the largest bulk IN payload per call. Both
/// stay within IOKit's 4096-byte inline structure limit.
#define UK_MAX_WRITE 4096
#define UK_MAX_READ 4092

/// Every structure or scalar list below is checked by the driver for exactly
/// this shape; anything else is rejected.
enum UKSelector {
    /// out: UKDeviceInfo
    UKSelectorGetInfo = 0,
    /// out: the raw configuration descriptor (UKDeviceInfo.configDescriptorLength bytes)
    UKSelectorGetConfigDescriptor = 1,
    UKSelectorOpen = 2,
    UKSelectorClose = 3,
    /// in: UKLineCoding
    UKSelectorSetLineCoding = 4,
    /// scalar in: {mask, value}, each a UKControlLine combination
    UKSelectorSetControlLines = 5,
    /// out: UKReadResult; never blocks, count may be 0
    UKSelectorRead = 6,
    /// async: completes once, when data is buffered or the port fails or closes
    UKSelectorWaitForData = 7,
    /// async, in: the bytes (1...UK_MAX_WRITE); async argument 0 = bytes written
    UKSelectorWrite = 8,
    UKSelectorCount = 9,
};

enum UKChip {
    UKChipUnknown = 0,
    UKChipCDCACM = 1,
    UKChipCP210x = 2,
    UKChipCH34x = 3,
    UKChipFTDI = 4,
};

/// Values match CDC PSTN 1.2 bParityType.
enum UKParity {
    UKParityNone = 0,
    UKParityOdd = 1,
    UKParityEven = 2,
    UKParityMark = 3,
    UKParitySpace = 4,
};

/// Values match CDC PSTN 1.2 bCharFormat.
enum UKStopBits {
    UKStopBitsOne = 0,
    UKStopBitsOnePointFive = 1,
    UKStopBitsTwo = 2,
};

enum UKControlLine {
    UKControlLineDTR = 1,
    UKControlLineRTS = 2,
};

typedef struct {
    uint32_t baudRate;
    uint8_t dataBits;
    uint8_t parity;
    uint8_t stopBits;
    uint8_t reserved;
} UKLineCoding;

typedef struct {
    uint32_t abiVersion;
    uint16_t vendorID;
    uint16_t productID;
    uint8_t chip;
    uint8_t busNumber;
    uint8_t address;
    uint8_t interfaceNumber;
    uint16_t configDescriptorLength;
    uint8_t deviceDescriptor[UK_DEVICE_DESCRIPTOR_LENGTH];
    char manufacturer[UK_STRING_CAPACITY];
    char product[UK_STRING_CAPACITY];
    char serialNumber[UK_STRING_CAPACITY];
} UKDeviceInfo;

typedef struct {
    uint32_t count;
    uint8_t bytes[UK_MAX_READ];
} UKReadResult;

#endif
