// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import Darwin
import Dispatch
import Foundation
import SystemConfiguration

/// What the guest tells the host about itself, sent as one line of JSON.
public struct GuestInfo: Codable, Equatable, Sendable {
	/// The name the guest announces over mDNS, without the ".local" suffix.
	public var localHostName: String?
	/// The guest's IPv4 addresses, leaving out loopback and link-local ones. The host can't learn
	/// the address of a guest bridged to one of its interfaces any other way, because the address
	/// comes from that network's DHCP server rather than the host's.
	public var ipv4Addresses: [String]?
	/// Whether the agent is watching for the VM being restored from a saved state.
	public var watchesForRestore: Bool?
	/// How many messages the virtual clock has sent the agent, and the type of the last one. One
	/// arrives each time the VM is restored.
	public var clockMessageCount: Int?
	public var lastClockMessageType: UInt32?

	/// Creates a report.
	public init(localHostName: String?) {
		self.localHostName = localHostName
	}

	/// The guest's current details.
	public static var current: GuestInfo {
		var info = GuestInfo(localHostName: SCDynamicStoreCopyLocalHostName(nil) as String?)
		info.ipv4Addresses = currentIPv4Addresses()
		let diagnostics = RestoreWatcher.diagnostics.withLock { $0 }
		info.watchesForRestore = diagnostics.isWatching
		info.clockMessageCount = diagnostics.messageCount
		info.lastClockMessageType = diagnostics.lastMessageType
		return info
	}

	/// The IPv4 addresses of the interfaces that are up, in the order the system lists them.
	static func currentIPv4Addresses() -> [String] {
		var first: UnsafeMutablePointer<ifaddrs>?
		guard getifaddrs(&first) == 0 else { return [] }
		defer { freeifaddrs(first) }
		var addresses: [String] = []
		for entry in sequence(first: first, next: { $0?.pointee.ifa_next }) {
			guard let entry, let address = entry.pointee.ifa_addr,
				  address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
			let flags = Int32(entry.pointee.ifa_flags)
			guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0 else { continue }
			var inet = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
			// 169.254.0.0/16 is what an interface picks for itself when no DHCP server answers.
			if UInt32(bigEndian: inet.s_addr) >> 16 == 0xA9FE { continue }
			var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
			guard inet_ntop(AF_INET, &inet, &text, socklen_t(text.count)) != nil else { continue }
			let string = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
			if !addresses.contains(string) { addresses.append(string) }
		}
		return addresses
	}

	/// The report as the host reads it: JSON followed by a newline.
	public var line: Data {
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.sortedKeys]
		return ((try? encoder.encode(self)) ?? Data("{}".utf8)) + Data("\n".utf8)
	}
}

/// Tells the host about the guest over a virtio console port of its own, beside the clipboard's.
///
/// Each report opens the port, writes one line, and closes it again. Nothing is held open between
/// reports, so there is no connection to go stale when the VM is suspended and resumed, and a host
/// that starts listening late hears within one interval.
public final class GuestInfoReporter: Sendable {
	/// The device node for the port MokaRig names `mokarig.guest-info`. It exists only
	/// when the host is a version of MokaRig that listens on it.
	public static let defaultPortPath = "/dev/tty.mokarig.guest-info"

	private let portPath: String
	private let interval: DispatchTimeInterval
	private let info: @Sendable () -> GuestInfo
	// Reports are written off the main thread: closing a tty waits for its output to drain, and the
	// clipboard is served from the main thread.
	private let queue = DispatchQueue(label: "com.gigarip.mokarig.guest-agent.guest-info")
	private let timer: any DispatchSourceTimer

	/// Creates a reporter.
	/// - Parameters:
	///   - portPath: The device node to write to.
	///   - interval: How often to report.
	///   - info: Supplies the details to report.
	public init(portPath: String = GuestInfoReporter.defaultPortPath,
				interval: DispatchTimeInterval = .seconds(10),
				info: @escaping @Sendable () -> GuestInfo = { .current }) {
		self.portPath = portPath
		self.interval = interval
		self.info = info
		timer = DispatchSource.makeTimerSource(queue: queue)
	}

	deinit {
		timer.cancel()
	}

	/// Starts reporting, at once and then at each interval.
	public func run() {
		timer.schedule(deadline: .now(), repeating: interval)
		timer.setEventHandler { [portPath, info] in
			Self.write(info().line, toPortAt: portPath)
		}
		timer.resume()
	}

	/// Writes one report. A missing port is expected, on a host that doesn't listen, and is ignored.
	static func write(_ line: Data, toPortAt path: String) {
		// O_NONBLOCK keeps a /dev/tty.* open from waiting for a carrier signal that a virtio port
		// never raises.
		let descriptor = open(path, O_WRONLY | O_NOCTTY | O_NONBLOCK)
		guard descriptor >= 0 else { return }
		defer { close(descriptor) }

		// The port is a tty on macOS, and its output processing would rewrite the newline.
		var attributes = termios()
		if tcgetattr(descriptor, &attributes) == 0 {
			cfmakeraw(&attributes)
			attributes.c_cflag |= tcflag_t(CLOCAL)
			tcsetattr(descriptor, TCSANOW, &attributes)
		}

		// Back to blocking, so a line longer than the port's buffer isn't cut short.
		_ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) & ~O_NONBLOCK)
		var offset = 0
		while offset < line.count {
			let count = line.withUnsafeBytes { bytes in
				Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
			}
			if count > 0 {
				offset += count
			} else if errno != EINTR {
				return
			}
		}
	}
}
