// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI

/// The "USB Serial" section of Settings: whether adapters can be used, how to
/// turn the driver on, and what is plugged in.
struct USBSettingsSection: View {
    @Environment(USBSerialManager.self) private var usb
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Text(usb.status.title)
                .accessibilityIdentifier("usb-status")
            ForEach(usb.devices) { device in
                LabeledContent(device.name, value: device.hardwareID)
            }
            if usb.status.offersDriverSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Unkernel Settings") { openURL(url) }
            }
        } header: {
            Text("USB Serial")
        } footer: {
            Text(usb.status.detail)
        }
    }
}
