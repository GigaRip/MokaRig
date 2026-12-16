// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import Foundation

/// A network interface on the Mac that a virtual machine is bridged to, so the guest joins that
/// interface's network directly instead of sharing the Mac's connection.
nonisolated struct BridgedInterface: Codable, Hashable, Sendable {
	/// The interface's BSD name, such as "en0", which is how Virtualization identifies it.
	var identifier: String
	/// The name macOS shows for the interface, such as "Wi-Fi", recorded so a VM bridged to an
	/// interface that has since gone away can still say which one it was.
	var displayName: String

	/// The interface's name for menus and details, such as "Wi-Fi (en0)".
	var title: String {
		displayName.isEmpty || displayName == identifier ? identifier : "\(displayName) (\(identifier))"
	}
}
