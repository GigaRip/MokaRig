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
	/// What the guest agent has reported, for a macOS guest.
	var guestInfo: GuestInfo?
	/// Whether a macOS guest has the port its agent reports on, which comes with clipboard sharing.
	var canReportGuestInfo = false
	/// The Mac's interface the VM is bridged to, or nil on the shared network.
	var bridgedInterface: BridgedInterface?
	var portForwards: [PortForward] = []
	var portForwardStatuses: [PortForward.ID: PortForwarder.Status] = [:]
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
			GuestNetworkDetails(address: address, guestOS: guestOS, guestInfo: guestInfo,
								canReportGuestInfo: canReportGuestInfo, bridgedInterface: bridgedInterface,
								portForwards: portForwards, portForwardStatuses: portForwardStatuses)
		}
	}
}

private struct GuestNetworkDetails: View {
	let address: GuestAddress?
	let guestOS: GuestOS
	let guestInfo: GuestInfo?
	let canReportGuestInfo: Bool
	let bridgedInterface: BridgedInterface?
	let portForwards: [PortForward]
	let portForwardStatuses: [PortForward.ID: PortForwarder.Status]

	/// The name to reach the guest by. It's shown without checking that it resolves, because looking
	/// up a ".local" name makes macOS ask the user to let MokaRig find devices on the local network,
	/// and a refusal is indistinguishable from a guest that isn't announcing its name.
	///
	/// A Linux guest's is the name it asked for its address under. A macOS guest asks under a
	/// shortened name ("BriansVlMachine") that isn't the one it announces, so its agent reports the
	/// real one.
	private var hostName: String? {
		switch guestOS {
		case .linux: address?.localHostName
		case .macOS: guestInfo?.localHostName.map { "\($0).local" }
		}
	}

	private var caption: String? {
		switch guestOS {
		case .linux where hostName != nil:
			"The host name works once the guest announces it, which on Linux needs avahi-daemon installed and running."
		// A Mac announces its name only while it has something to share, and a new VM has every
		// sharing service off.
		case .macOS where hostName != nil:
			"The host name works once a sharing service, such as Remote Login, is turned on in the guest."
		case .macOS where canReportGuestInfo:
			"The host name appears once the MokaRig Guest Agent is installed in the guest and someone is logged in to it."
		default:
			nil
		}
	}

	/// Why a bridged VM's address isn't shown. The address comes from the bridged network's DHCP
	/// server, so the Mac learns it only from the guest agent.
	private var unknownBridgedAddressCaption: String {
		switch guestOS {
		case .macOS where canReportGuestInfo:
			"The IP address appears once the MokaRig Guest Agent is installed in the guest and someone is logged in to it."
		case .macOS:
			"The IP address comes from the bridged network, so only the guest knows it. Turn on Share Clipboard and install the MokaRig Guest Agent to have the guest report it."
		case .linux:
			"The IP address comes from the bridged network, so only the guest knows it. Find it in the guest, for example with ip address."
		}
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			Text("Network")
				.font(.headline)
			if let bridgedInterface {
				Text("Bridged to \(bridgedInterface.title)")
					.foregroundStyle(.secondary)
			}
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
			} else if bridgedInterface == nil {
				Text("Waiting for the virtual machine to get an address…")
					.foregroundStyle(.secondary)
			} else {
				Text(unknownBridgedAddressCaption)
					.foregroundStyle(.secondary)
					.textSelection(.enabled)
					.fixedSize(horizontal: false, vertical: true)
			}
			if !portForwards.isEmpty {
				Divider()
				Text("Forwarded Ports")
					.font(.headline)
				Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
					ForEach(portForwards) { forward in
						GridRow {
							Text(forward.hostAddress)
								.textSelection(.enabled)
							Text("Guest port \(String(forward.guestPort))")
								.foregroundStyle(.secondary)
							CopyButton(value: forward.hostAddress, title: "Copy Address")
						}
						if case .failed(let reason) = portForwardStatuses[forward.id] {
							Label(reason, systemImage: "exclamationmark.triangle")
								.font(.caption)
								.foregroundStyle(.red)
								.fixedSize(horizontal: false, vertical: true)
						}
					}
				}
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
