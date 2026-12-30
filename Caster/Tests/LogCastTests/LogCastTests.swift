//
//  LogCastTests.swift
//  LogCastTests
//
//  Purpose: SwiftPM test suite over the framework: configuration validation, header and
//  segmentation framing, both obfuscation directions, and the start/stop lifecycle.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

import Foundation
import XCTest
@testable import LogCast

final class LogCastTests: XCTestCase {
    func testConfigurationRejectsNonMulticastAddress() {
        XCTAssertThrowsError(
            try LCLogCastConfiguration(
                multicastGroup: "192.168.1.1",
                port: 2380,
                sourceIdentifier: "device-a",
                encryptionKey: nil,
                interfaceName: nil,
                maximumPayloadSize: 5000
            )
        ) { error in
            XCTAssertEqual((error as NSError).code, 1)
        }
    }

    func testPacketEncoderProducesLegacyLittleEndianPacket() {
        let packets = try? LCLogCastPacketEncoder.packets(
            forMessage: "abc",
            sourceIdentifier: "id",
            encryptionKey: nil,
            maximumPayloadSize: 5000
        )

        XCTAssertEqual(packets, [Data([0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0x00, 0x69, 0x64, 0x61, 0x62, 0x63])])
    }

    func testPacketEncoderAppliesFlippedObfuscation() {
        let packets = try? LCLogCastPacketEncoder.packets(
            forMessage: "ABCD",
            sourceIdentifier: "id",
            encryptionKey: "LogCast",
            maximumPayloadSize: 5000
        )

        XCTAssertEqual(packets, [Data([0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x69, 0x64, 0x63, 0x79, 0x60, 0x40])])
    }

    func testPacketEncoderMatchesFlippedReferenceAcrossByteWrapping() throws {
        let message = String(repeating: "0123456789abcdef", count: 40)
        let packets = try LCLogCastPacketEncoder.packets(
            forMessage: message,
            sourceIdentifier: "id",
            encryptionKey: "LogCast",
            maximumPayloadSize: 1_000
        )

        let packet = try XCTUnwrap(packets.first)
        let encodedPayload = packet.dropFirst(8 + Data("id".utf8).count)
        XCTAssertEqual(
            Data(encodedPayload),
            Self.flippedPayload(Data(message.utf8), key: Data("LogCast".utf8))
        )
    }

    func testPacketEncoderSegmentsAtConfiguredPayloadLimit() {
        let packets = try? LCLogCastPacketEncoder.packets(
            forMessage: "abcdef",
            sourceIdentifier: "id",
            encryptionKey: nil,
            maximumPayloadSize: 2
        )

        XCTAssertEqual(packets?.count, 3)
        XCTAssertEqual(packets?[0], Data([0x02, 0x00, 0x01, 0x00, 0x00, 0x00, 0x02, 0x00, 0x69, 0x64, 0x61, 0x62]))
        XCTAssertEqual(packets?[1], Data([0x02, 0x00, 0x01, 0x00, 0x01, 0x00, 0x02, 0x00, 0x69, 0x64, 0x63, 0x64]))
        XCTAssertEqual(packets?[2], Data([0x02, 0x00, 0x01, 0x00, 0x02, 0x00, 0x02, 0x00, 0x69, 0x64, 0x65, 0x66]))
    }

    func testSenderRequiresStartBeforeSending() {
        let configuration = try? LCLogCastConfiguration(
            multicastGroup: "238.2.3.8",
            port: 2380,
            sourceIdentifier: "device-a",
            encryptionKey: nil,
            interfaceName: nil,
            maximumPayloadSize: 5000
        )
        XCTAssertNotNil(configuration)

        let caster = try? LCLogCaster(configuration: configuration!)
        XCTAssertNotNil(caster)
        XCTAssertFalse(caster!.isRunning)

        XCTAssertThrowsError(try caster!.sendMessage("before-start")) { error in
            XCTAssertEqual((error as NSError).code, 5)
        }
    }

    func testSenderStartsAndStops() throws {
        let configuration = try LCLogCastConfiguration(
            multicastGroup: "238.2.3.8",
            port: 2380,
            sourceIdentifier: "device-a",
            encryptionKey: nil,
            interfaceName: nil,
            maximumPayloadSize: 5000
        )
        let caster = try LCLogCaster(configuration: configuration)

        XCTAssertFalse(caster.isRunning)
        try caster.start()
        XCTAssertTrue(caster.isRunning)
        caster.stop()
        XCTAssertFalse(caster.isRunning)
    }

    func testRandomIdentifierIsOpaqueAndFresh() {
        let first = LCLogCastConfiguration.randomSourceIdentifier()
        let second = LCLogCastConfiguration.randomSourceIdentifier()

        XCTAssertTrue(first.hasPrefix("lc-"))
        XCTAssertNotEqual(first, second)
    }

    func testEncoderRejectsMessageRequiringTooManySegments() {
        let message = String(repeating: "x", count: 65_537)

        XCTAssertThrowsError(
            try LCLogCastPacketEncoder.packets(
                forMessage: message,
                sourceIdentifier: "id",
                encryptionKey: nil,
                maximumPayloadSize: 1
            )
        ) { error in
            XCTAssertEqual((error as NSError).code, 10)
        }
    }

    func testEncoderFramesNonASCIISourceIdentifierInUTF8Bytes() throws {
        let sourceIdentifier = "设备"
        let packets = try LCLogCastPacketEncoder.packets(
            forMessage: "abc",
            sourceIdentifier: sourceIdentifier,
            encryptionKey: nil,
            maximumPayloadSize: 5_000
        )

        let packet = try XCTUnwrap(packets.first)
        let identifierLength = packet[0] | (packet[1] << 8)
        XCTAssertEqual(Int(identifierLength), Data(sourceIdentifier.utf8).count)
        XCTAssertEqual(packet.count, 8 + Int(identifierLength) + 3)
    }

    func testConfigurationRejectsPayloadLargerThanOneDatagram() {
        XCTAssertThrowsError(
            try LCLogCastConfiguration(
                multicastGroup: "238.2.3.8",
                port: 2380,
                sourceIdentifier: "device-a",
                encryptionKey: nil,
                interfaceName: nil,
                maximumPayloadSize: 65_507
            )
        ) { error in
            XCTAssertEqual((error as NSError).code, 4)
        }
    }

    func testSenderFailsWhenRequestedInterfaceIsUnavailable() throws {
        let configuration = try LCLogCastConfiguration(
            multicastGroup: "238.2.3.8",
            port: 2380,
            sourceIdentifier: "device-a",
            encryptionKey: nil,
            interfaceName: "logcast-no-such-interface",
            maximumPayloadSize: 5_000
        )
        let caster = try LCLogCaster(configuration: configuration)

        XCTAssertThrowsError(try caster.start()) { error in
            XCTAssertEqual((error as NSError).code, 7)
        }
        XCTAssertFalse(caster.isRunning)
    }

    func testConfigurationDefaultsToAHopLimitOfOne() throws {
        let configuration = try LCLogCastConfiguration(
            multicastGroup: "238.2.3.8",
            port: 2380,
            sourceIdentifier: "device-a",
            encryptionKey: nil,
            interfaceName: nil,
            maximumPayloadSize: 5_000
        )

        XCTAssertEqual(configuration.multicastTimeToLive, 1)
    }

    func testConfigurationCarriesAnExplicitHopLimitThroughACopy() throws {
        let configuration = try LCLogCastConfiguration(
            multicastGroup: "238.2.3.8",
            port: 2380,
            sourceIdentifier: "device-a",
            encryptionKey: nil,
            interfaceName: nil,
            multicastTimeToLive: 4,
            maximumPayloadSize: 5_000
        )

        XCTAssertEqual(configuration.multicastTimeToLive, 4)
        XCTAssertEqual((configuration.copy() as? LCLogCastConfiguration)?.multicastTimeToLive, 4)
    }

    func testConfigurationRejectsAHopLimitOutsideOneTo255() {
        for invalidHopLimit: UInt in [0, 256] {
            XCTAssertThrowsError(
                try LCLogCastConfiguration(
                    multicastGroup: "238.2.3.8",
                    port: 2380,
                    sourceIdentifier: "device-a",
                    encryptionKey: nil,
                    interfaceName: nil,
                    multicastTimeToLive: invalidHopLimit,
                    maximumPayloadSize: 5_000
                )
            ) { error in
                XCTAssertEqual((error as NSError).code, 13)
            }
        }
    }

    private static func flippedPayload(_ payload: Data, key: Data) -> Data {
        guard !payload.isEmpty, !key.isEmpty else {
            return payload
        }

        let source = [UInt8](payload)
        let keyBytes = [UInt8](key)
        var forward = [UInt8](repeating: 0, count: source.count)
        var keyStep: UInt8 = 0
        var lastByte = source[0]
        forward[0] = lastByte

        for index in 1..<source.count {
            let byte = source[index]
            keyStep &+= lastByte
            forward[index] = (byte &+ UInt8(truncatingIfNeeded: index))
                ^ lastByte
                ^ keyBytes[Int(keyStep) % keyBytes.count]
            lastByte = byte
        }

        var flipped = [UInt8](repeating: 0, count: source.count)
        keyStep = 0
        lastByte = forward[source.count - 1]
        flipped[0] = lastByte

        for index in 1..<source.count {
            let byte = forward[source.count - index - 1]
            keyStep &+= lastByte
            flipped[index] = (byte &+ UInt8(truncatingIfNeeded: index))
                ^ lastByte
                ^ keyBytes[Int(keyStep) % keyBytes.count]
            lastByte = byte
        }

        return Data(flipped)
    }
}
