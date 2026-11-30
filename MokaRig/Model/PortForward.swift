// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import Foundation

/// A TCP port on the Mac whose connections are passed to a port in a virtual machine while it runs.
struct PortForward: Codable, Hashable, Identifiable, Sendable {
	var id = UUID()
	/// The port on the Mac, reachable at `localhost` only.
	var hostPort: Int
	var guestPort: Int

	/// The ports on the Mac that can be forwarded. macOS lets an unprivileged process take a port
	/// below 1024 only on every address at once, and a forward takes its port on the loopback
	/// address alone.
	static let hostPortRange = 1024...65535
	static let guestPortRange = 1...65535

	/// How the Mac's end is written in a URL or a proxy setting.
	var hostAddress: String { "localhost:\(hostPort)" }

	/// A forward for a port that isn't forwarded yet, to start a new row from.
	static func suggestion(avoiding forwards: [PortForward]) -> PortForward {
		let taken = Set(forwards.map(\.hostPort))
		let port = (8080...hostPortRange.upperBound).first { !taken.contains($0) } ?? 8080
		return PortForward(hostPort: port, guestPort: port)
	}

	/// What keeps a set of forwards from being saved, or nil if nothing does.
	static func problem(in forwards: [PortForward]) -> String? {
		var taken: Set<Int> = []
		for forward in forwards {
			guard hostPortRange.contains(forward.hostPort) else {
				return "A forwarded port on the Mac must be between \(hostPortRange.lowerBound) and \(hostPortRange.upperBound)."
			}
			guard guestPortRange.contains(forward.guestPort) else {
				return "A forwarded port in the guest must be between \(guestPortRange.lowerBound) and \(guestPortRange.upperBound)."
			}
			guard taken.insert(forward.hostPort).inserted else {
				return "Port \(forward.hostPort) on the Mac is forwarded more than once."
			}
		}
		return nil
	}
}
