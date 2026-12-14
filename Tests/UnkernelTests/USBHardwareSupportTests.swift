// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class USBHardwareSupportTests: XCTestCase {
    func testMSeriesIPads() {
        for machine in ["iPad13,4", "iPad13,11", "iPad13,16", "iPad14,3", "iPad14,11",
                        "iPad15,3", "iPad16,3", "iPad16,6", "iPad16,11", "iPad17,1", "iPad17,4"] {
            XCTAssertTrue(USBHardwareSupport.supportsDriverKit(machine: machine), machine)
        }
    }

    func testFutureIPadsAreNotRejected() {
        XCTAssertTrue(USBHardwareSupport.supportsDriverKit(machine: "iPad18,1"))
        XCTAssertTrue(USBHardwareSupport.supportsDriverKit(machine: "iPad24,9"))
    }

    func testASeriesIPads() {
        for machine in ["iPad8,1", "iPad11,6", "iPad12,1", "iPad13,1", "iPad13,18", "iPad14,1",
                        "iPad15,7", "iPad16,1", "iPad16,2", "iPad19,1", "iPad19,2"] {
            XCTAssertFalse(USBHardwareSupport.supportsDriverKit(machine: machine), machine)
        }
    }

    func testIPhonesAndUnrecognisedIdentifiers() {
        for machine in ["iPhone15,2", "iPhone17,1", "iPod9,1", "arm64", "", "iPad", "iPad,1", "iPadX,1"] {
            XCTAssertFalse(USBHardwareSupport.supportsDriverKit(machine: machine), machine)
        }
    }

    func testReasonSeparatesHardwareFromBuild() {
        XCTAssertEqual(USBHardwareSupport.unsupportedReason(machine: "iPhone17,1", driverIncluded: true), .requiresMSeries)
        XCTAssertEqual(USBHardwareSupport.unsupportedReason(machine: "iPad13,18", driverIncluded: false), .requiresMSeries)
        XCTAssertEqual(USBHardwareSupport.unsupportedReason(machine: "iPad16,3", driverIncluded: false), .driverNotIncluded)
        XCTAssertNil(USBHardwareSupport.unsupportedReason(machine: "iPad16,3", driverIncluded: true))
    }

    func testSimulatorUsesTheSimulatedModel() {
        let machine = FeedbackContext.machineIdentifier(environment: ["SIMULATOR_MODEL_IDENTIFIER": "iPad16,3"])
        XCTAssertTrue(USBHardwareSupport.supportsDriverKit(machine: machine))
    }
}
