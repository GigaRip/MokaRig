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
import os
import Virtualization

/// What a guest reports about itself, sent by the MokaRig Guest Agent as lines of JSON.
nonisolated struct GuestInfo: Equatable, Sendable {
	/// The name the guest announces over mDNS, without the ".local" suffix.
	var localHostName: String?
	/// The guest's IPv4 addresses. Empty from an agent too old to report them.
	var ipv4Addresses: [String] = []

	/// Reads one report. The guest is untrusted, so a host name that isn't a plain one and anything
	/// that isn't an IPv4 address in dotted form are dropped.
	/// - Returns: Nil if the line isn't a report at all.
	static func parse(line: Data) -> GuestInfo? {
		struct Report: Decodable {
			var localHostName: String?
			var ipv4Addresses: [String]?
		}
		guard let report = try? JSONDecoder().decode(Report.self, from: line) else { return nil }
		let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
		let name = report.localHostName.flatMap { name in
			!name.isEmpty && name.count <= 63 && name.unicodeScalars.allSatisfy(allowed.contains) ? name : nil
		}
		let addresses = (report.ipv4Addresses ?? []).prefix(16).filter { address in
			var parsed = in_addr()
			return address.count <= 15 && inet_pton(AF_INET, address, &parsed) == 1
		}
		return GuestInfo(localHostName: name, ipv4Addresses: Array(addresses))
	}
}

/// The host end of the virtio console port the MokaRig Guest Agent reports on.
///
/// The port sits beside the clipboard's, which can't carry anything else: Virtualization owns the
/// host end of that one and MokaRig never sees its messages.
final class GuestInfoChannel {
	/// The guest sees the port as `/dev/tty.<name>` on macOS. The name is kept short because a
	/// longer one ("com.gigarip.mokarig.guest-info") got no device node in the guest at all.
	static let portName = "mokarig.guest-info"
	/// A line longer than this isn't a report, and is dropped rather than buffered without limit.
	private static let maximumLineLength = 4096

	private let logger = Logger(subsystem: "com.gigarip.mokarig", category: "guest-info")
	private let pipe = Pipe()
	private var lastLine = Data()
	private var buffer = Data()
	private var isDiscardingLine = false

	/// The port to add to the VM's console device.
	func makePort() -> VZVirtioConsolePortConfiguration {
		let port = VZVirtioConsolePortConfiguration()
		port.name = Self.portName
		port.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: nil,
														   fileHandleForWriting: pipe.fileHandleForWriting)
		return port
	}

	/// Starts delivering the guest's reports.
	/// - Parameter onReport: Called on the main actor for each report.
	func start(onReport: @escaping (GuestInfo) -> Void) {
		pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
			let data = handle.availableData
			// Dispatched rather than sent as tasks, which wouldn't keep the chunks in order.
			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					guard let self else { return }
					if data.isEmpty {
						self.stop()
					} else {
						self.receive(data, onReport: onReport)
					}
				}
			}
		}
	}

	func stop() {
		pipe.fileHandleForReading.readabilityHandler = nil
	}

	private func receive(_ data: Data, onReport: (GuestInfo) -> Void) {
		for byte in data {
			if byte == UInt8(ascii: "\n") {
				if !isDiscardingLine, let info = GuestInfo.parse(line: buffer) {
					// Logged when it changes: the report also carries the agent's own diagnostics,
					// which can't be read any other way from outside the guest.
					if buffer != lastLine {
						lastLine = buffer
						logger.notice("Guest reported: \(String(decoding: self.buffer, as: UTF8.self), privacy: .public)")
					}
					onReport(info)
				}
				buffer.removeAll(keepingCapacity: true)
				isDiscardingLine = false
			} else if !isDiscardingLine {
				buffer.append(byte)
				if buffer.count > Self.maximumLineLength {
					buffer.removeAll(keepingCapacity: true)
					isDiscardingLine = true
				}
			}
		}
	}
}
