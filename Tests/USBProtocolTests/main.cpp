// SPDX-License-Identifier: GPL-2.0-or-later
//
// Tests for the protocol logic the driver extension is built from
// (Driver/Protocol). Run with Scripts/test-usb-protocol.sh; CI does.
//
// Expected bytes do not come from the code under test. Requests follow the
// Linux drivers (cp210x.c, ch341.c, ftdi_sio.c/.h, cdc-acm.c) and USB CDC
// PSTN 1.2; divisor values are what ch341_get_divisor() and
// ftdi_232bm_baud_base_to_divisor() return for those rates.

#include <stdio.h>
#include <string.h>

#include "UKByteRing.hpp"
#include "UKChipRequests.hpp"
#include "UKDescriptors.hpp"
#include "UKPortState.hpp"

static int failures = 0;
static int checks = 0;

#define CHECK(condition) do { \
    checks++; \
    if (!(condition)) { failures++; printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #condition); } \
} while (0)

using namespace uk;

static bool isRequest(const ControlRequest &r, uint8_t type, uint8_t request, uint16_t value, uint16_t index) {
    const bool ok = r.bmRequestType == type && r.bRequest == request && r.wValue == value && r.wIndex == index;
    if (!ok) printf("  got %02X %02X %04X %04X\n", r.bmRequestType, r.bRequest, r.wValue, r.wIndex);
    return ok;
}

static bool hasData(const ControlRequest &r, const uint8_t *bytes, size_t length) {
    return r.wLength == length && memcmp(r.data, bytes, length) == 0;
}

static UKLineCoding coding(uint32_t baud, uint8_t bits = 8, uint8_t parity = UKParityNone,
                           uint8_t stop = UKStopBitsOne) {
    return {baud, bits, parity, stop, 0};
}

// MARK: Descriptors

// A single-interface vendor adapter (FT232R shape): 9 + 9 + 7 + 7 = 32 bytes.
static const uint8_t vendorConfig[] = {
    9, 0x02, 32, 0, 1, 1, 0, 0xA0, 45,
    9, 0x04, 0, 0, 2, 0xFF, 0xFF, 0xFF, 2,
    7, 0x05, 0x81, 0x02, 64, 0, 0,
    7, 0x05, 0x02, 0x02, 64, 0, 0,
};

// A composite CDC-ACM + vendor device (the Espressif 303A:1001 shape):
// IAD, control interface 0 with functional descriptors and an interrupt
// endpoint, data interface 1, and a vendor interface 2.
static const uint8_t cdcConfig[] = {
    9, 0x02, 84, 0, 3, 1, 0, 0xC0, 250,
    8, 0x0B, 0, 2, 0x02, 0x02, 0x00, 0,
    9, 0x04, 0, 0, 1, 0x02, 0x02, 0x00, 0,
    5, 0x24, 0x00, 0x10, 0x01,
    5, 0x24, 0x01, 0x03, 0x01,
    4, 0x24, 0x02, 0x02,
    5, 0x24, 0x06, 0x00, 0x01,
    7, 0x05, 0x82, 0x03, 8, 0, 16,
    9, 0x04, 1, 0, 2, 0x0A, 0x02, 0x00, 0,
    7, 0x05, 0x81, 0x02, 64, 0, 0,
    7, 0x05, 0x01, 0x02, 64, 0, 0,
    9, 0x04, 2, 0, 0, 0xFF, 0xFF, 0x01, 0,
};

static void testDescriptors() {
    CHECK(configurationLength(vendorConfig, sizeof(vendorConfig)) == 32);
    CHECK(configurationLength(cdcConfig, sizeof(cdcConfig)) == sizeof(cdcConfig));

    InterfaceInfo info;
    CHECK(findInterface(cdcConfig, sizeof(cdcConfig), 0, &info));
    CHECK(info.interfaceClass == 0x02 && info.interfaceSubClass == 0x02);
    CHECK(findInterface(cdcConfig, sizeof(cdcConfig), 1, &info));
    CHECK(info.interfaceClass == 0x0A);
    CHECK(!findInterface(cdcConfig, sizeof(cdcConfig), 9, &info));

    BulkPair pair;
    CHECK(findBulkPair(vendorConfig, sizeof(vendorConfig), 0, &pair));
    CHECK(pair.in == 0x81 && pair.out == 0x02 && pair.inMaxPacket == 64 && pair.outMaxPacket == 64);
    CHECK(findBulkPair(cdcConfig, sizeof(cdcConfig), 1, &pair));
    CHECK(pair.in == 0x81 && pair.out == 0x01);
    // The control interface has only an interrupt endpoint.
    CHECK(!findBulkPair(cdcConfig, sizeof(cdcConfig), 0, &pair));
    CHECK(!findBulkPair(cdcConfig, sizeof(cdcConfig), 2, &pair));

    uint8_t data = 0xFF;
    CHECK(findCDCDataInterface(cdcConfig, sizeof(cdcConfig), 0, &data));
    CHECK(data == 1);
    CHECK(!findCDCDataInterface(cdcConfig, sizeof(cdcConfig), 2, &data));

    // No union descriptor: fall back to call management (bDataInterface).
    uint8_t noUnion[sizeof(cdcConfig)];
    memcpy(noUnion, cdcConfig, sizeof(cdcConfig));
    noUnion[42] = 0x0F; // the union's subtype byte becomes an unrelated one
    CHECK(noUnion[40] == 5 && noUnion[41] == 0x24);
    data = 0xFF;
    CHECK(findCDCDataInterface(noUnion, sizeof(noUnion), 0, &data));
    CHECK(data == 1);
    // A union naming an interface with no bulk endpoints is not usable.
    uint8_t badUnion[sizeof(cdcConfig)];
    memcpy(badUnion, cdcConfig, sizeof(cdcConfig));
    badUnion[44] = 2;
    CHECK(!findCDCDataInterface(badUnion, sizeof(badUnion), 0, &data));

    // A collapsed function: bulk endpoints on the control interface itself.
    data = 0xFF;
    CHECK(findCDCDataInterface(vendorConfig, sizeof(vendorConfig), 0, &data));
    CHECK(data == 0);
}

static void testMalformedDescriptors() {
    BulkPair pair;
    CHECK(configurationLength(nullptr, 100) == 0);
    CHECK(configurationLength(vendorConfig, 8) == 0);   // shorter than a header
    CHECK(configurationLength(vendorConfig, 31) == 0);  // wTotalLength past the buffer
    CHECK(!findBulkPair(vendorConfig, 31, 0, &pair));

    uint8_t bad[sizeof(vendorConfig)];
    auto reset = [&] { memcpy(bad, vendorConfig, sizeof(vendorConfig)); };

    reset(); bad[1] = 0x01;  CHECK(configurationLength(bad, sizeof(bad)) == 0); // wrong type
    reset(); bad[0] = 4;     CHECK(configurationLength(bad, sizeof(bad)) == 0); // short header
    reset(); bad[2] = 4;     CHECK(configurationLength(bad, sizeof(bad)) == 0); // total < header
    reset(); bad[9] = 0;     CHECK(!findBulkPair(bad, sizeof(bad), 0, &pair));  // would loop forever
    reset(); bad[9] = 1;     CHECK(!findBulkPair(bad, sizeof(bad), 0, &pair));
    reset(); bad[25] = 200;  CHECK(!findBulkPair(bad, sizeof(bad), 0, &pair));  // overruns the end
    reset(); bad[2] = 26;    CHECK(!findBulkPair(bad, sizeof(bad), 0, &pair));  // one stray byte
    reset(); bad[9] = 8;     CHECK(!findBulkPair(bad, sizeof(bad), 0, &pair));  // short interface
    reset(); bad[22] = 0; bad[23] = 0;       CHECK(!findBulkPair(bad, sizeof(bad), 0, &pair)); // maxPacket 0
    reset(); bad[22] = 0xFF; bad[23] = 0x07; CHECK(!findBulkPair(bad, sizeof(bad), 0, &pair)); // maxPacket 2047
    reset(); bad[20] = 0x80; CHECK(!findBulkPair(bad, sizeof(bad), 0, &pair));  // endpoint number 0

    // An exactly sized heap copy, so AddressSanitizer sees any overread.
    for (size_t length = 0; length <= sizeof(cdcConfig); length++) {
        uint8_t *copy = new uint8_t[length];
        memcpy(copy, cdcConfig, length);
        uint8_t data;
        CHECK(findCDCDataInterface(copy, length, 0, &data) == (length == sizeof(cdcConfig)));
        delete[] copy;
    }
    // Every single-byte corruption must be survived without an overread.
    for (size_t i = 0; i < sizeof(cdcConfig); i++) {
        for (int value = 0; value < 256; value++) {
            uint8_t *copy = new uint8_t[sizeof(cdcConfig)];
            memcpy(copy, cdcConfig, sizeof(cdcConfig));
            copy[i] = static_cast<uint8_t>(value);
            uint8_t data;
            (void)findCDCDataInterface(copy, sizeof(cdcConfig), 0, &data);
            delete[] copy;
        }
    }
}

static void testStrings() {
    char out[32];
    const uint8_t ascii[] = {10, 0x03, 'F', 0, 'T', 0, 'D', 0, 'I', 0};
    CHECK(decodeStringDescriptor(ascii, sizeof(ascii), out, sizeof(out)));
    CHECK(strcmp(out, "FTDI") == 0);
    // U+00E9, U+20AC, U+1F600 (surrogate pair), lone high surrogate.
    const uint8_t wide[] = {12, 0x03, 0xE9, 0, 0xAC, 0x20, 0x3D, 0xD8, 0x00, 0xDE, 0x3D, 0xD8};
    CHECK(decodeStringDescriptor(wide, sizeof(wide), out, sizeof(out)));
    CHECK(strcmp(out, "\xC3\xA9\xE2\x82\xAC\xF0\x9F\x98\x80\xEF\xBF\xBD") == 0);
    // Truncated to whole characters.
    char tiny[4];
    CHECK(decodeStringDescriptor(wide, sizeof(wide), tiny, sizeof(tiny)));
    CHECK(strcmp(tiny, "\xC3\xA9") == 0);
    const uint8_t nul[] = {8, 0x03, 'A', 0, 0, 0, 'B', 0};
    CHECK(decodeStringDescriptor(nul, sizeof(nul), out, sizeof(out)) && strcmp(out, "A") == 0);

    CHECK(!decodeStringDescriptor(ascii, 9, out, sizeof(out)));       // truncated
    const uint8_t odd[] = {3, 0x03, 'A'};
    CHECK(!decodeStringDescriptor(odd, sizeof(odd), out, sizeof(out)));
    const uint8_t wrongType[] = {4, 0x02, 'A', 0};
    CHECK(!decodeStringDescriptor(wrongType, sizeof(wrongType), out, sizeof(out)));
    CHECK(!decodeStringDescriptor(nullptr, 0, out, sizeof(out)));
    CHECK(out[0] == '\0');
    CHECK(!decodeStringDescriptor(ascii, sizeof(ascii), out, 0));
}

static void testChipIdentification() {
    CHECK(chipFor(0x10C4, 0xEA60, 0xFF, 0x00) == UKChipCP210x);
    CHECK(chipFor(0x1A86, 0x7523, 0xFF, 0x01) == UKChipCH34x);
    CHECK(chipFor(0x1A86, 0x55D4, 0x02, 0x02) == UKChipCDCACM);
    CHECK(chipFor(0x303A, 0x1001, 0x02, 0x02) == UKChipCDCACM);
    CHECK(chipFor(0x0403, 0x6001, 0xFF, 0xFF) == UKChipFTDI);
    CHECK(chipFor(0x0403, 0x6015, 0xFF, 0xFF) == UKChipFTDI);
    CHECK(chipFor(0x2341, 0x0043, 0x02, 0x02) == UKChipCDCACM);
    CHECK(chipFor(0x0403, 0x6010, 0xFF, 0xFF) == UKChipUnknown);
    CHECK(chipFor(0x303A, 0x1001, 0xFF, 0xFF) == UKChipUnknown); // the JTAG interface
}

// MARK: Requests

static void testCDC() {
    RequestList list;
    // 115200 = 0x0001C200, little-endian; 8N1.
    CHECK(lineCodingRequests(UKChipCDCACM, 3, coding(115200), 0, &list) && list.count == 1);
    CHECK(isRequest(list.items[0], 0x21, 0x20, 0, 3));
    const uint8_t data8N1[] = {0x00, 0xC2, 0x01, 0x00, 0, 0, 8};
    CHECK(hasData(list.items[0], data8N1, 7));
    // 9600 7E2.
    CHECK(lineCodingRequests(UKChipCDCACM, 0, coding(9600, 7, UKParityEven, UKStopBitsTwo), 0, &list));
    const uint8_t data7E2[] = {0x80, 0x25, 0x00, 0x00, 2, 2, 7};
    CHECK(hasData(list.items[0], data7E2, 7));
    CHECK(!lineCodingRequests(UKChipCDCACM, 0, coding(9600, 9), 0, &list));
    CHECK(!lineCodingRequests(UKChipCDCACM, 0, coding(0), 0, &list));
    CHECK(!lineCodingRequests(UKChipCDCACM, 0, coding(9600, 8, 5), 0, &list));
    CHECK(!lineCodingRequests(UKChipCDCACM, 0, coding(9600, 8, 0, 3), 0, &list));

    CHECK(openRequests(UKChipCDCACM, 0).count == 0);
    CHECK(closeRequests(UKChipCDCACM, 0).count == 0);
}

static void testCP210x() {
    RequestList open = openRequests(UKChipCP210x, 1);
    CHECK(open.count == 1 && isRequest(open.items[0], 0x41, 0x00, 1, 1));
    RequestList close = closeRequests(UKChipCP210x, 1);
    CHECK(close.count == 2 && isRequest(close.items[0], 0x41, 0x12, 0x000F, 1));
    CHECK(isRequest(close.items[1], 0x41, 0x00, 0, 1));

    RequestList list;
    CHECK(lineCodingRequests(UKChipCP210x, 0, coding(921600), 0, &list) && list.count == 2);
    CHECK(isRequest(list.items[0], 0x41, 0x1E, 0, 0));
    const uint8_t baud[] = {0x00, 0x10, 0x0E, 0x00}; // 0x000E1000
    CHECK(hasData(list.items[0], baud, 4));
    CHECK(isRequest(list.items[1], 0x41, 0x03, 0x0800, 0)); // BITS_DATA_8, none, 1 stop
    CHECK(lineCodingRequests(UKChipCP210x, 0, coding(9600, 7, UKParityOdd, UKStopBitsTwo), 0, &list));
    CHECK(isRequest(list.items[1], 0x41, 0x03, 0x0712, 0));
    CHECK(!lineCodingRequests(UKChipCP210x, 0, coding(9600, 16), 0, &list));
    CHECK(!lineCodingRequests(UKChipCP210x, 0, coding(299), 0, &list));
    CHECK(!lineCodingRequests(UKChipCP210x, 0, coding(3000001), 0, &list));
}

static void testCH34x() {
    CHECK(isRequest(ch34xVersionRequest(), 0xC0, 0x5F, 0, 0) && ch34xVersionRequest().wLength == 2);
    RequestList open = openRequests(UKChipCH34x, 0);
    CHECK(open.count == 1 && isRequest(open.items[0], 0x40, 0xA1, 0, 0));
    CHECK(closeRequests(UKChipCH34x, 0).count == 0);

    // {rate, ch341_get_divisor() in Linux}
    const uint32_t rates[][2] = {
        {300, 0xD900}, {600, 0x6401}, {1200, 0xB201}, {2400, 0xD901}, {4800, 0x6402},
        {9600, 0xB202}, {19200, 0xD902}, {38400, 0x6403}, {57600, 0x9803}, {74880, 0xB003},
        {115200, 0xCC03}, {230400, 0xE603}, {460800, 0xF303}, {921600, 0xF307},
        {1000000, 0xFA03}, {1500000, 0xFC03}, {2000000, 0xFD03}, {3000000, 0xFE03},
    };
    for (const auto &rate : rates) {
        uint16_t reg = 0;
        CHECK(ch34xDivisor(rate[0], &reg) && reg == rate[1]);
    }
    uint16_t reg = 0;
    CHECK(!ch34xDivisor(45, &reg));
    CHECK(!ch34xDivisor(3000001, &reg));
    CHECK(!ch34xDivisor(2500000, &reg)); // nearest is 20% off

    RequestList list;
    // Version 0x31: divisor with bit 7, then LCR (RX | TX | CS8).
    CHECK(lineCodingRequests(UKChipCH34x, 0, coding(115200), 0x31, &list) && list.count == 2);
    CHECK(isRequest(list.items[0], 0x40, 0x9A, 0x1312, 0xCC83));
    CHECK(isRequest(list.items[1], 0x40, 0x9A, 0x2518, 0x00C3));
    CHECK(lineCodingRequests(UKChipCH34x, 0, coding(9600, 7, UKParityEven, UKStopBitsTwo), 0x30, &list));
    CHECK(isRequest(list.items[1], 0x40, 0x9A, 0x2518, 0x00DE));
    CHECK(lineCodingRequests(UKChipCH34x, 0, coding(9600, 8, UKParityOdd), 0x30, &list));
    CHECK(isRequest(list.items[1], 0x40, 0x9A, 0x2518, 0x00CB));
    CHECK(lineCodingRequests(UKChipCH34x, 0, coding(9600, 5, UKParityMark), 0x30, &list));
    CHECK(isRequest(list.items[1], 0x40, 0x9A, 0x2518, 0x00E8));
    CHECK(lineCodingRequests(UKChipCH34x, 0, coding(9600, 6, UKParitySpace), 0x30, &list));
    CHECK(isRequest(list.items[1], 0x40, 0x9A, 0x2518, 0x00F9));
    // Version 0x27: no bit 7, no LCR write, 8N1 only.
    CHECK(lineCodingRequests(UKChipCH34x, 0, coding(115200), 0x27, &list) && list.count == 1);
    CHECK(isRequest(list.items[0], 0x40, 0x9A, 0x1312, 0xCC03));
    CHECK(!lineCodingRequests(UKChipCH34x, 0, coding(115200, 7), 0x27, &list));
    CHECK(!lineCodingRequests(UKChipCH34x, 0, coding(115200, 8, 0, UKStopBitsOnePointFive), 0x31, &list));
    CHECK(!lineCodingRequests(UKChipCH34x, 0, coding(115200, 16), 0x31, &list));
    CHECK(!lineCodingRequests(UKChipCH34x, 0, coding(2500000), 0x31, &list));
}

static void testFTDI() {
    RequestList open = openRequests(UKChipFTDI, 0);
    CHECK(open.count == 2 && isRequest(open.items[0], 0x40, 0, 0, 0) && isRequest(open.items[1], 0x40, 2, 0, 0));
    CHECK(closeRequests(UKChipFTDI, 0).count == 0);

    // {rate, ftdi_232bm_baud_base_to_divisor(rate, 48000000) in Linux}
    const uint32_t rates[][2] = {
        {300, 0x2710}, {600, 0x1388}, {1200, 0x09C4}, {2400, 0x04E2}, {4800, 0x0271},
        {9600, 0x4138}, {19200, 0x809C}, {38400, 0xC04E}, {57600, 0xC034}, {74880, 0xC028},
        {115200, 0x001A}, {230400, 0x000D}, {460800, 0x4006}, {921600, 0x8003},
        {1000000, 0x0003}, {1500000, 0x0002}, {2000000, 0x0001}, {3000000, 0x0000},
    };
    for (const auto &rate : rates) {
        uint32_t divisor = 0xFFFFFFFF;
        CHECK(ftdiDivisor(rate[0], &divisor) && divisor == rate[1]);
    }
    uint32_t divisor = 0;
    CHECK(!ftdiDivisor(0, &divisor));
    CHECK(!ftdiDivisor(100, &divisor));     // divisor too large for 14 bits
    CHECK(!ftdiDivisor(2400000, &divisor)); // 1.25 does not exist
    CHECK(!ftdiDivisor(3000001, &divisor));

    RequestList list;
    CHECK(lineCodingRequests(UKChipFTDI, 0, coding(115200), 0, &list) && list.count == 2);
    CHECK(isRequest(list.items[0], 0x40, 3, 0x001A, 0));
    CHECK(isRequest(list.items[1], 0x40, 4, 0x0008, 0));
    CHECK(lineCodingRequests(UKChipFTDI, 0, coding(9600, 7, UKParityEven, UKStopBitsTwo), 0, &list));
    CHECK(isRequest(list.items[0], 0x40, 3, 0x4138, 0));
    CHECK(isRequest(list.items[1], 0x40, 4, 0x1207, 0)); // 7 | EVEN (2 << 8) | STOP_2 (2 << 11)
    // 38524 baud is 623 eighths: 77 + 7/8, code 7, so bit 16 goes in wIndex.
    CHECK(lineCodingRequests(UKChipFTDI, 0, coding(38524), 0, &list));
    CHECK(isRequest(list.items[0], 0x40, 3, 0xC04D, 0x0001));
    CHECK(!lineCodingRequests(UKChipFTDI, 0, coding(9600, 5), 0, &list));
    CHECK(!lineCodingRequests(UKChipFTDI, 0, coding(9600, 8, 0, UKStopBitsOnePointFive), 0, &list));
    CHECK(!lineCodingRequests(UKChipFTDI, 0, coding(2400000), 0, &list));
    CHECK(!lineCodingRequests(UKChipUnknown, 0, coding(9600), 0, &list));
}

static void testControlLines() {
    const uint8_t dtr = UKControlLineDTR, rts = UKControlLineRTS, both = dtr | rts;
    CHECK(mergeControlLines(0, dtr, dtr) == dtr);
    CHECK(mergeControlLines(dtr, rts, rts) == both);
    CHECK(mergeControlLines(both, dtr, 0) == rts);
    CHECK(mergeControlLines(rts, 0, 0xFF) == rts);
    CHECK(mergeControlLines(0, 0xFF, 0xFF) == both);

    RequestList list;
    // CDC sends the whole state.
    CHECK(controlLineRequests(UKChipCDCACM, 2, dtr, both, &list));
    CHECK(isRequest(list.items[0], 0x21, 0x22, 3, 2));
    CHECK(controlLineRequests(UKChipCDCACM, 0, rts, dtr, &list));
    CHECK(isRequest(list.items[0], 0x21, 0x22, 1, 0));
    // CP210x SET_MHS: CONTROL_WRITE_DTR 0x0100, CONTROL_WRITE_RTS 0x0200.
    CHECK(controlLineRequests(UKChipCP210x, 1, dtr, both, &list));
    CHECK(isRequest(list.items[0], 0x41, 0x07, 0x0101, 1));
    CHECK(controlLineRequests(UKChipCP210x, 0, rts, dtr, &list));
    CHECK(isRequest(list.items[0], 0x41, 0x07, 0x0200, 0));
    CHECK(controlLineRequests(UKChipCP210x, 0, both, both, &list));
    CHECK(isRequest(list.items[0], 0x41, 0x07, 0x0303, 0));
    // CH34x: ~(DTR 0x20 | RTS 0x40).
    CHECK(controlLineRequests(UKChipCH34x, 0, both, both, &list));
    CHECK(isRequest(list.items[0], 0x40, 0xA4, 0xFF9F, 0));
    CHECK(controlLineRequests(UKChipCH34x, 0, dtr, dtr, &list));
    CHECK(isRequest(list.items[0], 0x40, 0xA4, 0xFFDF, 0));
    CHECK(controlLineRequests(UKChipCH34x, 0, both, 0, &list));
    CHECK(isRequest(list.items[0], 0x40, 0xA4, 0xFFFF, 0));
    // FTDI_SIO_SET_DTR_HIGH 0x0101, DTR_LOW 0x0100, RTS_HIGH 0x0202, RTS_LOW 0x0200.
    CHECK(controlLineRequests(UKChipFTDI, 0, dtr, dtr, &list));
    CHECK(isRequest(list.items[0], 0x40, 1, 0x0101, 0));
    CHECK(controlLineRequests(UKChipFTDI, 0, dtr, rts, &list));
    CHECK(isRequest(list.items[0], 0x40, 1, 0x0100, 0));
    CHECK(controlLineRequests(UKChipFTDI, 0, rts, rts, &list));
    CHECK(isRequest(list.items[0], 0x40, 1, 0x0202, 0));
    CHECK(controlLineRequests(UKChipFTDI, 0, rts, dtr, &list));
    CHECK(isRequest(list.items[0], 0x40, 1, 0x0200, 0));

    CHECK(!controlLineRequests(UKChipFTDI, 0, 0, 0, &list));
    CHECK(!controlLineRequests(UKChipFTDI, 0, 0x04, 0x04, &list));
    CHECK(!controlLineRequests(UKChipUnknown, 0, dtr, dtr, &list));
}

// MARK: Buffering and port state

static void testByteRing() {
    uint8_t storage[8];
    ByteRing ring;
    ring.reset(storage, sizeof(storage));
    const uint8_t in[] = {1, 2, 3, 4, 5, 6};
    uint8_t out[8] = {};
    CHECK(ring.push(in, 6) && ring.size() == 6 && ring.freeSpace() == 2);
    CHECK(!ring.push(in, 3) && ring.size() == 6); // refused whole
    CHECK(ring.pop(out, 4) == 4 && out[0] == 1 && out[3] == 4);
    CHECK(ring.push(in, 6) && ring.freeSpace() == 0); // wraps
    CHECK(ring.pop(out, sizeof(out)) == 8);
    const uint8_t expected[] = {5, 6, 1, 2, 3, 4, 5, 6};
    CHECK(memcmp(out, expected, 8) == 0);
    CHECK(ring.pop(out, 8) == 0);
    ring.push(in, 2);
    ring.clear();
    CHECK(ring.size() == 0);
    ring.reset(nullptr, 16);
    CHECK(ring.freeSpace() == 0 && !ring.push(in, 1) && ring.pop(out, 1) == 0);
}

static void testFTDIStatus() {
    // Two packets of 6 bytes and a status-only one.
    uint8_t data[] = {0x01, 0x60, 'a', 'b', 'c', 'd', 0x01, 0x60, 'e', 'f', 'g', 'h', 0x01, 0x60};
    CHECK(stripFTDIStatus(data, sizeof(data), 6) == 8);
    CHECK(memcmp(data, "abcdefgh", 8) == 0);
    uint8_t status[] = {0x01, 0x60};
    CHECK(stripFTDIStatus(status, 2, 64) == 0);
    uint8_t malformed[] = {0x01};
    CHECK(stripFTDIStatus(malformed, 1, 64) == 0);
    CHECK(stripFTDIStatus(data, 4, 2) == 0);
    CHECK(stripFTDIStatus(data, 0, 64) == 0);
}

static void testPendingSlot() {
    PendingSlot<int> slot;
    int value = 0;
    CHECK(!slot.take(&value));
    CHECK(slot.put(7) && slot.occupied());
    CHECK(!slot.put(8));                      // one call at a time
    CHECK(slot.take(&value) && value == 7);   // resolved once
    CHECK(!slot.take(&value));                // and never again
    CHECK(slot.put(9) && slot.take(&value) && value == 9);
}

static void testPortState() {
    PortState port;
    CHECK(port.attached() && !port.isOpen() && !port.canWrite() && !port.shouldRead(4096, 512));
    CHECK(port.open() && !port.open()); // exclusive
    CHECK(port.canWrite());
    CHECK(port.shouldRead(512, 512) && !port.shouldRead(511, 512)); // back-pressure
    port.readSubmitted();
    CHECK(port.readInFlight() && !port.shouldRead(4096, 512));
    port.writeSubmitted();
    CHECK(port.writeInFlight() && !port.canWrite());
    // Closing does not return the buffers: the transfers are still out.
    CHECK(port.close() && !port.close());
    CHECK(port.open());
    CHECK(!port.canWrite() && !port.shouldRead(4096, 512));
    port.writeFinished();
    port.readFinished();
    CHECK(port.canWrite() && port.shouldRead(4096, 512));

    // Three errors are tolerated, the fourth fails the port.
    CHECK(!port.readErrored() && !port.readErrored() && !port.readErrored());
    port.readSucceeded();
    CHECK(!port.readErrored() && !port.readErrored() && !port.readErrored() && port.readErrored());
    CHECK(port.readErrored() && port.failed() && !port.canWrite() && !port.shouldRead(4096, 512));
    CHECK(port.close() && port.open() && !port.failed()); // reopening starts afresh

    port.detach();
    CHECK(!port.attached() && !port.isOpen() && !port.usable() && !port.open() && !port.close());
}

int main() {
    testDescriptors();
    testMalformedDescriptors();
    testStrings();
    testChipIdentification();
    testCDC();
    testCP210x();
    testCH34x();
    testFTDI();
    testControlLines();
    testByteRing();
    testFTDIStatus();
    testPendingSlot();
    testPortState();
    printf("USB protocol tests: %d checks, %d failures\n", checks, failures);
    return failures == 0 ? 0 : 1;
}
