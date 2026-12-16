// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import Foundation

/// A virtual machine's network address: the one macOS has leased to it on the shared (NAT) network,
/// or the one its guest agent reports on a network it's bridged to.
nonisolated struct GuestAddress: Equatable, Sendable {
	var ipAddress: String
	/// The host name the guest gave when it asked for the address, if any. It isn't necessarily a
	/// name the Mac can resolve: `<name>.local` only works when the guest announces it over mDNS.
	var hostName: String?

	/// Where macOS's DHCP server records the addresses it hands to virtual machines on the shared
	/// (NAT) network. Readable by every user.
	static let leasesURL = URL(fileURLWithPath: "/var/db/dhcpd_leases")

	/// The address currently leased to a network device, or nil if it hasn't asked for one yet.
	/// - Parameter macAddress: The device's MAC address, as colon-separated hex.
	static func lookUp(macAddress: String, leasesURL: URL = leasesURL) -> GuestAddress? {
		guard let text = try? String(contentsOf: leasesURL, encoding: .utf8) else { return nil }
		return lookUp(macAddress: macAddress, inLeases: text)
	}

	static func lookUp(macAddress: String, inLeases text: String) -> GuestAddress? {
		guard let wanted = octets(of: macAddress) else { return nil }
		var best: (address: GuestAddress, lease: UInt64)?
		for block in text.components(separatedBy: "}") {
			var fields: [String: String] = [:]
			for line in block.split(whereSeparator: \.isNewline) {
				let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
				if parts.count == 2 { fields[parts[0]] = parts[1] }
			}
			// The value is "<hardware type>,<address>", the type being 1 for Ethernet.
			guard let hardware = fields["hw_address"]?.split(separator: ",").last,
				  octets(of: String(hardware)) == wanted,
				  let ipAddress = fields["ip_address"], !ipAddress.isEmpty else { continue }
			let lease = fields["lease"].flatMap { UInt64($0.dropFirst(2), radix: 16) } ?? 0
			// A device that was given a new address keeps its old entry until that lease expires, so
			// the one expiring last is the current one.
			if best == nil || lease >= best!.lease {
				let name = fields["name"].flatMap { $0.isEmpty ? nil : $0 }
				best = (GuestAddress(ipAddress: ipAddress, hostName: name), lease)
			}
		}
		return best?.address
	}

	/// The name the guest would answer to on the local network if it announces itself over mDNS, or
	/// nil if it gave no host name.
	var localHostName: String? {
		// A guest may give a fully qualified name; only its first label is announced under ".local".
		guard let label = hostName?.split(separator: ".").first, !label.isEmpty else { return nil }
		return "\(label).local"
	}

	/// A MAC address as six numbers. The leases file drops leading zeros ("2:a:..." for "02:0a:..."),
	/// so addresses are compared by value rather than as text.
	private static func octets(of macAddress: String) -> [UInt8]? {
		let parts = macAddress.split(separator: ":").map { UInt8($0, radix: 16) }
		guard parts.count == 6, !parts.contains(nil) else { return nil }
		return parts.compactMap { $0 }
	}
}
