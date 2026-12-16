// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import SwiftUI

/// Chooses whether a virtual machine shares the Mac's connection or is bridged to one of its
/// network interfaces.
struct NetworkPicker: View {
	/// The interface to bridge to, or nil for the shared network.
	@Binding var selection: BridgedInterface?

	/// Read once, when the sheet opens, rather than on every redraw: listing the interfaces asks the
	/// system each time.
	@State private var interfaces = BridgedInterface.available

	/// The interfaces offered: the Mac's, plus the selected one if the Mac can't bridge to it now, so
	/// a VM's setting always shows.
	private var options: [BridgedInterface] {
		guard let selection, !isAvailable(selection) else { return interfaces }
		return interfaces + [selection]
	}

	var body: some View {
		// Tagged by identifier, so an interface whose display name has changed still matches.
		Picker(selection: Binding(
			get: { selection?.identifier },
			set: { identifier in selection = options.first { $0.identifier == identifier } }
		)) {
			Text("Shared with the Mac (NAT)").tag(String?.none)
			if !options.isEmpty {
				Divider()
				ForEach(options, id: \.identifier) { interface in
					Text(isAvailable(interface) ? "Bridged to \(interface.title)" : "Bridged to \(interface.title) — Not Available")
						.tag(Optional(interface.identifier))
				}
			}
		} label: {
			VStack(alignment: .leading, spacing: 2) {
				Label("Network", systemImage: "network")
				Text(caption)
					.font(.caption)
					.foregroundStyle(selection.map(isAvailable) == false ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
			}
		}
	}

	private var caption: String {
		guard let selection else {
			return interfaces.isEmpty
				? "The guest shares the Mac's connection, and only this Mac can reach it. This Mac has no interfaces that can be bridged."
				: "The guest shares the Mac's connection, and only this Mac can reach it."
		}
		guard isAvailable(selection) else {
			return "This Mac can't bridge to \(selection.title) now, so the virtual machine won't start until you choose another network."
		}
		return "The guest joins the network that \(selection.displayName.isEmpty ? selection.identifier : selection.displayName) is on and gets its own address there, so other devices on that network can reach it."
	}

	private func isAvailable(_ interface: BridgedInterface) -> Bool {
		interfaces.contains { $0.identifier == interface.identifier }
	}
}
