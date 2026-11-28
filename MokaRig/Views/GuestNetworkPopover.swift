// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import SwiftUI

/// A button that shows how to reach a running virtual machine over the network: its host name and its
/// IP address.
struct GuestNetworkButton: View {
	let address: GuestAddress?
	let guestOS: GuestOS
	var systemImage = "network"
	/// Whether the button shows the IP address beside its icon, once the VM has one.
	var showsAddress = false
	@State private var isShowingDetails = false

	var body: some View {
		Button {
			isShowingDetails = true
		} label: {
			if showsAddress, let address {
				HStack(spacing: 4) {
					Image(systemName: systemImage)
					Text(address.ipAddress)
				}
			} else {
				Label("Network Details", systemImage: systemImage)
					.labelStyle(.iconOnly)
			}
		}
		.help("Show Network Details")
		.popover(isPresented: $isShowingDetails, arrowEdge: .bottom) {
			GuestNetworkDetails(address: address, guestOS: guestOS)
		}
	}
}

private struct GuestNetworkDetails: View {
	let address: GuestAddress?
	let guestOS: GuestOS
	/// The name to reach the guest by, for a Linux guest: the name it asked for its address under.
	/// It's shown without checking that it resolves, because looking up a ".local" name makes macOS
	/// ask the user to let MokaRig find devices on the local network, and a refusal is
	/// indistinguishable from a guest that isn't announcing its name.
	///
	/// A macOS guest gets no host name. It asks for its address under a shortened name
	/// ("BriansVlMachine"), and the real one its agent reports ("Brians-Virtual-Machine") didn't
	/// resolve from the host when tested, so neither is offered as something to connect to.
	private var hostName: String? {
		guestOS == .linux ? address?.localHostName : nil
	}

	private var caption: String? {
		hostName == nil ? nil
			: "The host name works once the guest announces it, which on Linux needs avahi-daemon installed and running."
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			Text("Network")
				.font(.headline)
			if let address {
				Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
					if let hostName {
						GridRow {
							Text("Host Name")
								.foregroundStyle(.secondary)
							Text(hostName)
								.textSelection(.enabled)
							CopyButton(value: hostName, title: "Copy Host Name")
						}
					}
					GridRow {
						Text("IP Address")
							.foregroundStyle(.secondary)
						Text(address.ipAddress)
							.textSelection(.enabled)
						CopyButton(value: address.ipAddress, title: "Copy IP Address")
					}
				}
				if let caption {
					Text(caption)
						.font(.caption)
						.foregroundStyle(.secondary)
						.textSelection(.enabled)
						.fixedSize(horizontal: false, vertical: true)
				}
			} else {
				Text("Waiting for the virtual machine to get an address…")
					.foregroundStyle(.secondary)
			}
		}
		.padding(16)
		.frame(width: 320, alignment: .leading)
	}
}

/// Copies a value to the clipboard, showing a checkmark briefly to confirm it.
private struct CopyButton: View {
	let value: String
	let title: String
	@State private var justCopied = false

	var body: some View {
		Button {
			NSPasteboard.general.clearContents()
			NSPasteboard.general.setString(value, forType: .string)
			justCopied = true
			Task {
				try? await Task.sleep(for: .seconds(1.5))
				justCopied = false
			}
		} label: {
			// Both symbols are always laid out, so swapping them doesn't change the button's size
			// and with it the popover's.
			ZStack {
				Image(systemName: "doc.on.doc")
					.opacity(justCopied ? 0 : 1)
				Image(systemName: "checkmark")
					.opacity(justCopied ? 1 : 0)
			}
			.accessibilityLabel(title)
		}
		.buttonStyle(.borderless)
		.help(title)
	}
}
