// SPDX-License-Identifier: GPL-2.0-or-later
#include "USBSerialProtocol.h"
#include <assert.h>
#include <initializer_list>
#include <string.h>

using namespace usbserial;

static void testDescriptors() {
    // Espressif 303a:1001 USB Serial/JTAG descriptor layout.
    uint8_t esp[] = {
        9, 2, 98, 0, 3, 1, 0, 0xc0, 250,           // configuration
        8, 11, 0, 2, 2, 2, 0, 0,                   // CDC association
        9, 4, 0, 0, 1, 2, 2, 0, 0,                 // ACM control
        5, 0x24, 0, 0x10, 1, 4, 0x24, 2, 2,        // CDC header, ACM capabilities
        5, 0x24, 6, 0, 1, 5, 0x24, 1, 3, 1,       // union, call management
        7, 5, 0x82, 3, 64, 0, 1,                   // interrupt IN
        9, 4, 1, 0, 2, 10, 2, 0, 0,                // CDC data
        7, 5, 0x01, 2, 64, 0, 1, 7, 5, 0x81, 2, 64, 0, 1,
        9, 4, 2, 0, 2, 0xff, 0xff, 1, 0,           // JTAG interface
        7, 5, 0x02, 2, 64, 0, 1, 7, 5, 0x83, 2, 64, 0, 1,
    };
    Port port{};
    assert(findPort(esp, sizeof(esp), 0, true, port));
    assert(port.control == 0 && port.data == 1 && port.input == 0x81 && port.output == 1);
    assert(port.packetSize == 64 && port.alternate == 0);
    const auto espFamily = family(0x303a, 0x1001, true);
    auto espCoding = coding(espFamily, port.control, 0, {9600, 8, 0, 0});
    assert(espCoding.count == 1 && espCoding.items[0].code == 0x20 && espCoding.items[0].index == 0);
    auto espModem = modem(espFamily, port.control, 3, 2);
    assert(espModem.type == 0x21 && espModem.code == 0x22 && espModem.index == 0 && espModem.value == 2);
    assert(findCDCDataPort(esp, sizeof(esp), 1, port));
    assert(!findCDCDataPort(esp, sizeof(esp), 2, port));
    assert(!findPort(esp, sizeof(esp), 2, true, port));
    assert(!findPort(esp, sizeof(esp) - 1, 0, true, port));

    // A nonadjacent data interface, with pipes only on its alternate setting.
    uint8_t cdc[] = {
        9, 2, 55, 0, 2, 1, 0, 0x80, 50,
        9, 4, 3, 0, 0, 2, 2, 1, 0,
        5, 0x24, 6, 3, 7,
        9, 4, 7, 0, 0, 10, 0, 0, 0,
        9, 4, 7, 1, 2, 10, 0, 0, 0,
        7, 5, 0x86, 2, 0, 2, 0, 7, 5, 0x04, 2, 0, 2, 0,
    };
    assert(findPort(cdc, sizeof(cdc), 3, true, port));
    assert(port.control == 3 && port.data == 7 && port.alternate == 1 && port.packetSize == 512);
    cdc[22] = 3; // A union pointing to the control interface is invalid.
    assert(!findPort(cdc, sizeof(cdc), 3, true, port));
    cdc[22] = 7;
    cdc[41] = 0; // Zero-length descriptor.
    assert(!findPort(cdc, sizeof(cdc), 3, true, port));
    cdc[41] = 7;
    cdc[48] = 8; // Descriptor extends beyond wTotalLength.
    assert(!findPort(cdc, sizeof(cdc), 3, true, port));

    // Two serial functions in the same configuration. Pair one by its IAD
    // and the other by its Call Management descriptor.
    const uint8_t composite[] = {
        9, 2, 86, 0, 4, 1, 0, 0x80, 50,
        8, 11, 0, 2, 2, 2, 0, 0,
        9, 4, 0, 0, 0, 2, 2, 0, 0,
        9, 4, 1, 0, 2, 10, 0, 0, 0,
        7, 5, 0x81, 2, 64, 0, 0, 7, 5, 1, 2, 64, 0, 0,
        9, 4, 2, 0, 0, 2, 2, 0, 0,
        5, 0x24, 1, 3, 3,
        9, 4, 3, 0, 2, 10, 0, 0, 0,
        7, 5, 0x82, 2, 64, 0, 0, 7, 5, 2, 2, 64, 0, 0,
    };
    assert(findPort(composite, sizeof(composite), 0, true, port));
    assert(port.data == 1 && port.input == 0x81);
    assert(findCDCDataPort(composite, sizeof(composite), 3, port));
    assert(port.control == 2 && port.input == 0x82);

    const uint8_t vendor[] = {
        9, 2, 32, 0, 1, 1, 0, 0x80, 50,
        9, 4, 0, 0, 2, 0xff, 0, 0, 0,
        7, 5, 0x81, 2, 64, 0, 0, 7, 5, 2, 2, 64, 0, 0,
    };
    assert(findPort(vendor, sizeof(vendor), -1, false, port));
    assert(port.control == 0 && port.output == 2);
}

static void testRequests() {
    const LineCoding line{115200, 7, 2, 2};
    assert(family(0x1a86, 0x55d4, true) == Family::ch9102);
    assert(family(0x303a, 0x1001, true) == Family::cdc);
    assert(family(0x303a, 0x1001, false) == Family::unsupported);
    assert(family(0x10c4, 0xea60, false) == Family::cp210x);
    assert(family(0x1a86, 0x7523, false) == Family::ch340);
    assert(family(0x0403, 0x6001, false) == Family::ftdi);
    assert(family(0x0403, 0x6015, false) == Family::ftdi);

    for (auto kind : {Family::cdc, Family::ch9102}) {
        auto requests = coding(kind, 3, 0, line);
        const uint8_t payload[] = {0x00, 0xc2, 0x01, 0, 2, 2, 7};
        assert(requests.count == 1);
        assert(requests.items[0].type == 0x21 && requests.items[0].code == 0x20);
        assert(requests.items[0].index == 3 && requests.items[0].length == sizeof(payload));
        assert(memcmp(requests.items[0].payload, payload, sizeof(payload)) == 0);
        auto state = modem(kind, 3, 2, 3);
        assert(state.code == 0x22 && state.index == 3 && state.value == 3);
    }

    auto enableUART = setup(Family::cp210x, 3).items[0];
    assert(enableUART.value == 1 && enableUART.index == 3);
    auto cp = coding(Family::cp210x, 0, 0, line);
    assert(cp.count == 2 && cp.items[0].code == 0x1e && cp.items[0].length == 4);
    assert(cp.items[0].payload[1] == 0xc2 && cp.items[0].payload[2] == 1);
    assert(cp.items[1].code == 3 && cp.items[1].value == 0x0722);
    assert(modem(Family::cp210x, 0, 1, 3).value == 0x0101);
    assert(modem(Family::cp210x, 0, 2, 1).value == 0x0200);

    auto init = setup(Family::ch340, 0);
    assert(init.count == 2 && init.items[0].code == 0x5f && init.items[1].code == 0xa1);
    auto ch = coding(Family::ch340, 0, 0x30, line);
    assert(ch.count == 2 && ch.items[0].value == 0x1312 && ch.items[0].index == 0xcc83);
    assert(ch.items[1].value == 0x2518 && ch.items[1].index == 0xde);
    assert(coding(Family::ch340, 0, 0x27, {9600, 8, 0, 0}).items[0].index == 0xb202);
    assert(modem(Family::ch340, 0, 1, 1).value == 0xffdf);
    assert(modem(Family::ch340, 0, 2, 3).value == 0xff9f);

    auto ft = coding(Family::ftdi, 0, 0, line);
    assert(ft.count == 2 && ft.items[0].code == 3 && ft.items[0].value == 0x001a);
    assert(ft.items[1].code == 4 && ft.items[1].value == 0x1207);
    assert(coding(Family::ftdi, 0, 0, {9600, 8, 0, 0}).items[0].value == 0x4138);
    assert(coding(Family::ftdi, 0, 0, {3000000, 8, 0, 0}).items[0].value == 0);
    assert(controlIndex(Family::ftdi, 0, 0x0400) == 0);
    // FT232R uses the low byte of wIndex for the high divisor bit.
    const auto rChannel = controlIndex(Family::ftdi, 0, 0x0600);
    assert(rChannel == 0);
    auto r = coding(Family::ftdi, rChannel, 0x0600, {470588, 8, 0, 0});
    assert(r.items[0].value == 6 && r.items[0].index == 1 && r.items[1].index == 0);

    // FT231X puts the high divisor bit above the channel in wIndex.
    const auto xChannel = controlIndex(Family::ftdi, 0, 0x1000);
    assert(xChannel == 1 && setup(Family::ftdi, xChannel).items[1].index == 1);
    auto x = coding(Family::ftdi, xChannel, 0x1000, {470588, 8, 0, 0});
    assert(x.items[0].value == 6 && x.items[0].index == 0x0101 && x.items[1].index == 1);
    assert(coding(Family::ftdi, xChannel, 0x1000, {460800, 8, 0, 0}).items[0].value == 0x4006);
    assert(coding(Family::ftdi, xChannel, 0x1000, {480000, 8, 0, 0}).items[0].value == 0x8006);
    assert(modem(Family::ftdi, xChannel, 1, 1).value == 0x0101);
    assert(modem(Family::ftdi, xChannel, 2, 1).index == 1);
    assert(coding(Family::ftdi, 0, 0x0200, {470588, 8, 0, 0}).items[0].value == 0x8006);
    assert(!coding(Family::ftdi, 0, 0, {0, 8, 0, 0}).count);
    assert(!coding(Family::cdc, 0, 0, {9600, 9, 0, 0}).count);
}

int main() {
    testDescriptors();
    testRequests();
    uint8_t packets[] = {0x01, 0x60, 'A', 'B', 0x01, 0x60, 'C', 'D', 0x01, 0x60, 'E'};
    assert(stripFTDIStatus(packets, sizeof(packets), 4) == 5);
    assert(memcmp(packets, "ABCDE", 5) == 0);
    uint8_t empty[] = {0x01, 0x60};
    assert(stripFTDIStatus(empty, sizeof(empty), 64) == 0);
}
