// SPDX-License-Identifier: GPL-2.0-or-later

/// The transport for this build on this device. Only a UK_DRIVERKIT device
/// build contains the live one.
@MainActor
enum USBSerialTransportFactory {
    static func make() -> any USBSerialTransport {
        let machine = FeedbackContext.machineIdentifier()
        #if UK_DRIVERKIT && !targetEnvironment(simulator)
        if let reason = USBHardwareSupport.unsupportedReason(machine: machine, driverIncluded: true) {
            return UnsupportedUSBSerialTransport(reason: reason)
        }
        return IOKitUSBSerialTransport()
        #else
        let reason = USBHardwareSupport.unsupportedReason(machine: machine, driverIncluded: false)
        return UnsupportedUSBSerialTransport(reason: reason ?? .driverNotIncluded)
        #endif
    }
}
