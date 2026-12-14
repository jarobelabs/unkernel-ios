// SPDX-License-Identifier: GPL-2.0-or-later
//
// Baud rate divisors for the two chip families that take one. CP210x and
// CDC-ACM take the rate itself.
//
// Both are written from the chips' divisor formulas as documented in the Linux
// drivers, not copied from them (Linux is GPL-2.0-only). The tests hold the
// register values those drivers compute.

#pragma once

#include <stdint.h>

namespace uk {

/// CH340/CH341 (Linux drivers/usb/serial/ch341.c, comment above
/// ch341_get_divisor):
///
///     baud = 48000000 / (2^(12 - 3*ps - fact) * div)
///     0 <= ps <= 3, fact 0 or 1, div 2...256 (fact 0) or 9...255 (fact 1)
///
/// The register value is (0x100 - div) << 8 | fact << 2 | ps. This takes the
/// closest rate, preferring fact 0 (a more tolerant receiver) and then the
/// faster base clock. Rates more than 2% away are rejected.
inline bool ch34xDivisor(uint32_t baud, uint16_t *reg) {
    constexpr uint64_t clock = 48000000;
    if (baud < 46 || baud > 3000000) return false;

    bool found = false;
    uint64_t bestError = 0;
    uint64_t bestScale = 1;
    uint16_t bestReg = 0;
    for (uint32_t fact = 0; fact <= 1; fact++) {
        for (int ps = 3; ps >= 0; ps--) {
            const uint32_t prescale = 1u << (12 - 3 * ps - static_cast<int>(fact));
            const uint32_t minDiv = fact ? 9 : 2;
            const uint32_t maxDiv = fact ? 255 : 256;
            const uint64_t ideal = clock / (static_cast<uint64_t>(prescale) * baud);
            // The nearest divisors are the one below the ideal and the one above.
            for (uint64_t candidate = ideal; candidate <= ideal + 1; candidate++) {
                const uint64_t div = candidate < minDiv ? minDiv : candidate > maxDiv ? maxDiv : candidate;
                const uint64_t scale = prescale * div;
                const uint64_t wanted = scale * baud;
                const uint64_t error = wanted > clock ? wanted - clock : clock - wanted;
                // error / scale < bestError / bestScale, without division.
                if (!found || error * bestScale < bestError * scale) {
                    found = true;
                    bestError = error;
                    bestScale = scale;
                    bestReg = static_cast<uint16_t>(((0x100 - div) & 0xFF) << 8 | fact << 2 | static_cast<uint32_t>(ps));
                }
            }
        }
    }
    if (!found || bestError * 50 > bestScale * baud) return false;
    *reg = bestReg;
    return true;
}

/// FT232R and FT-X (Linux drivers/usb/serial/ftdi_sio.c,
/// ftdi_232bm_baud_base_to_divisor): a 3 MHz base divided in steps of 1/8. The
/// integer part is in bits 0-13 and a code for the fraction in bits 14-16.
/// Divisors 1 and 1.5 are encoded as 0 and 1; nothing else below 2 exists.
inline bool ftdiDivisor(uint32_t baud, uint32_t *encoded) {
    constexpr uint8_t fractionCode[8] = {0, 3, 2, 4, 1, 5, 6, 7};
    if (baud == 0 || baud > 3000000) return false;
    const uint32_t eighths = (48000000u + baud) / (2 * baud);
    const uint32_t integer = eighths >> 3;
    if (integer > 0x3FFF) return false;
    if (eighths < 16) {
        if (eighths == 8) { *encoded = 0; return true; }
        if (eighths == 12) { *encoded = 1; return true; }
        return false;
    }
    *encoded = integer | static_cast<uint32_t>(fractionCode[eighths & 7]) << 14;
    return true;
}

} // namespace uk
