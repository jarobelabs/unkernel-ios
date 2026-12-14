// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

@MainActor
final class USBSerialManagerTests: XCTestCase {
    private let transport = FakeUSBTransport()
    private lazy var manager: USBSerialManager = {
        let manager = USBSerialManager(transport: transport)
        manager.start()
        return manager
    }()

    func testUnsupportedStates() async {
        for reason: USBUnsupportedReason in [.requiresMSeries, .driverNotIncluded] {
            let unsupported = UnsupportedUSBSerialTransport(reason: reason)
            let manager = USBSerialManager(transport: unsupported)
            manager.start()
            XCTAssertEqual(manager.status, .unsupported(reason))
            XCTAssertFalse(manager.status.offersDriverSettings)
            do {
                _ = try await unsupported.open(UUID())
                XCTFail("opened")
            } catch {
                XCTAssertEqual(error as? USBSerialError, .unsupported)
            }
        }
        XCTAssertNotEqual(USBSerialStatus.unsupported(.requiresMSeries).title,
                          USBSerialStatus.unsupported(.driverNotIncluded).title)
        XCTAssertEqual(USBSerialStatus.unsupported(.requiresMSeries).title,
                       "Not supported: requires an M-series iPad")
    }

    func testDisabledReadyAttachedAndBackToReady() {
        XCTAssertEqual(manager.status, .activationUnknown)
        transport.report(.disabled)
        XCTAssertEqual(manager.status, .driverDisabled)
        transport.report(.enabled)
        XCTAssertEqual(manager.status, .ready)
        let device = makeUSBDevice()
        transport.report(.enabled, [device])
        XCTAssertEqual(manager.status, .attached([device]))
        XCTAssertEqual(manager.devices, [device])
        transport.report(.enabled)
        XCTAssertEqual(manager.status, .ready)
        XCTAssertTrue(manager.devices.isEmpty)
    }

    /// The live transport can never say "disabled" or "enabled" without a device.
    func testActivationIsUnknownUntilADeviceHasBeenSeen() {
        XCTAssertEqual(manager.status, .activationUnknown)
        transport.report(.enabled, [makeUSBDevice()])
        transport.report(.unknown)
        XCTAssertEqual(manager.status, .ready)
        manager.forgetActivation()
        XCTAssertEqual(manager.status, .activationUnknown)
    }

    func testDisabledOverridesWhatWasSeen() {
        _ = manager
        transport.report(.enabled, [makeUSBDevice()])
        transport.report(.disabled)
        transport.report(.unknown)
        XCTAssertEqual(manager.status, .activationUnknown)
    }

    func testEventsStartWithAttachedDevicesAndFollowChanges() async {
        _ = manager
        let first = makeUSBDevice()
        let second = makeUSBDevice(product: nil)
        transport.report(.enabled, [first])
        var events = manager.events().makeAsyncIterator()
        transport.report(.enabled, [first, second])
        transport.report(.enabled, [second])
        let seen = [await events.next(), await events.next(), await events.next()]
        XCTAssertEqual(seen, [.attached(first), .attached(second), .detached(first.id)])
    }

    func testEveryStatusExplainsItselfDifferently() {
        let statuses: [USBSerialStatus] = [
            .unsupported(.requiresMSeries), .unsupported(.driverNotIncluded),
            .activationUnknown, .driverDisabled, .ready, .attached([makeUSBDevice()]),
        ]
        XCTAssertEqual(Set(statuses.map(\.title)).count, statuses.count)
        XCTAssertEqual(Set(statuses.map(\.detail)).count, statuses.count)
        XCTAssertFalse(statuses.contains { $0.title.isEmpty || $0.detail.isEmpty })
        XCTAssertEqual([USBChip.cdcACM, .cp210x, .ch34x, .ftdi].map(\.displayName),
                       ["CDC-ACM serial", "CP210x serial", "CH34x serial", "FTDI serial"])
    }

    func testDeviceDescriptions() {
        XCTAssertEqual(makeUSBDevice().name, "CP2102")
        XCTAssertEqual(makeUSBDevice(product: nil).name, "CP210x serial")
        XCTAssertEqual(makeUSBDevice().hardwareID, "10c4:ea60")
        XCTAssertEqual(USBSerialStatus.attached([makeUSBDevice()]).title, "1 device attached")
        XCTAssertEqual(USBSerialStatus.attached([makeUSBDevice(), makeUSBDevice()]).title, "2 devices attached")
        XCTAssertTrue(USBSerialStatus.activationUnknown.offersDriverSettings)
        XCTAssertTrue(USBSerialStatus.driverDisabled.offersDriverSettings)
        XCTAssertFalse(USBSerialStatus.ready.offersDriverSettings)
    }

    func testOpeningAnUnknownDeviceThrows() async {
        do {
            _ = try await manager.open(UUID())
            XCTFail("opened")
        } catch {
            XCTAssertEqual(error as? USBSerialError, .detached)
        }
        XCTAssertTrue(transport.channels.isEmpty)
    }

    func testUnplugDuringReadAndWriteResolvesBoth() async throws {
        _ = manager
        let device = makeUSBDevice()
        transport.report(.enabled, [device])
        let port = try await manager.open(device.id)
        let channel = try XCTUnwrap(transport.channels.first)
        let read = Task { try await port.read(maxLength: 16) }
        let write = Task { try await port.write(Data([1])) }
        await waitUntil { channel.isWaiting && channel.isWriting }

        transport.report(.enabled)

        for result in [await read.result.map { _ in }, await write.result] {
            XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as? USBSerialError, .detached) }
        }
        XCTAssertEqual(manager.status, .ready)
    }

    func testDeviceRemovedWhileOpening() async {
        _ = manager
        let device = makeUSBDevice()
        transport.report(.enabled, [device])
        transport.duringOpen = { [transport] in transport.report(.enabled) }
        do {
            _ = try await manager.open(device.id)
            XCTFail("opened")
        } catch {
            XCTAssertEqual(error as? USBSerialError, .detached)
        }
        XCTAssertEqual(transport.channels.first?.log, ["invalidate"])
    }
}
