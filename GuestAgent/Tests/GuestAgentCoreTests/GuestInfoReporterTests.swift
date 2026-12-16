// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import Darwin
import Foundation
import Testing
@testable import GuestAgentCore

/// The far end of a pseudo-terminal, standing in for the host side of the virtio port.
private final class PseudoTerminal {
	let controller: Int32
	let subordinate: Int32
	let path: String

	init() throws {
		var controller: Int32 = -1
		var subordinate: Int32 = -1
		try #require(openpty(&controller, &subordinate, nil, nil, nil) == 0)
		self.controller = controller
		self.subordinate = subordinate
		path = String(cString: ptsname(controller))
		_ = fcntl(controller, F_SETFL, O_NONBLOCK)
	}

	deinit {
		close(subordinate)
		close(controller)
	}

	/// Reads whatever arrives within a few seconds, up to and including the first newline.
	func receiveLine() async -> String {
		var received = [UInt8]()
		for _ in 0..<500 where !received.contains(0x0a) {
			var buffer = [UInt8](repeating: 0, count: 4096)
			let count = read(controller, &buffer, buffer.count)
			if count > 0 {
				received += buffer[..<count]
			} else {
				try? await Task.sleep(for: .milliseconds(10))
			}
		}
		return String(decoding: received, as: UTF8.self)
	}
}

@Suite(.serialized) struct GuestInfoReporterTests {
	@Test func aReportIsOneLineOfJSON() throws {
		let line = GuestInfo(localHostName: "Brians-Virtual-Machine").line
		#expect(String(decoding: line, as: UTF8.self) == "{\"localHostName\":\"Brians-Virtual-Machine\"}\n")
		#expect(try JSONDecoder().decode(GuestInfo.self, from: line.dropLast()) == GuestInfo(localHostName: "Brians-Virtual-Machine"))
	}

	@Test func aGuestWithoutAHostNameStillReports() {
		#expect(String(decoding: GuestInfo(localHostName: nil).line, as: UTF8.self) == "{}\n")
	}

	@Test func theCurrentReportHasThisMachinesHostName() {
		#expect(GuestInfo.current.localHostName?.isEmpty == false)
	}

	@Test func aReportCarriesItsAddresses() {
		var info = GuestInfo(localHostName: "guest")
		info.ipv4Addresses = ["192.168.1.20", "10.0.0.5"]
		#expect(String(decoding: info.line, as: UTF8.self)
			== "{\"ipv4Addresses\":[\"192.168.1.20\",\"10.0.0.5\"],\"localHostName\":\"guest\"}\n")
	}

	@Test func theCurrentAddressesLeaveOutLoopbackAndLinkLocal() {
		for address in GuestInfo.currentIPv4Addresses() {
			#expect(!address.hasPrefix("127."))
			#expect(!address.hasPrefix("169.254."))
			#expect(address.split(separator: ".").count == 4)
		}
	}

	@Test func writesTheLineUnalteredToThePort() async throws {
		let terminal = try PseudoTerminal()
		GuestInfoReporter.write(GuestInfo(localHostName: "guest").line, toPortAt: terminal.path)
		// A tty left in its default mode would deliver "\r\n".
		#expect(await terminal.receiveLine() == "{\"localHostName\":\"guest\"}\n")
	}

	@Test func ignoresAMissingPort() {
		GuestInfoReporter.write(GuestInfo(localHostName: "guest").line, toPortAt: "/dev/tty.mokarig-no-such-port")
	}

	@Test func reportsAtOnceAndThenRepeatedly() async throws {
		let terminal = try PseudoTerminal()
		let reporter = GuestInfoReporter(portPath: terminal.path, interval: .milliseconds(50)) {
			GuestInfo(localHostName: "guest")
		}
		reporter.run()
		#expect(await terminal.receiveLine() == "{\"localHostName\":\"guest\"}\n")
		#expect(await terminal.receiveLine() == "{\"localHostName\":\"guest\"}\n")
	}
}
