// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import SwiftUI

/// A sheet that prompts for the two ports of a port forward, either to add a new one or to edit an
/// existing one.
struct PortForwardSheet: View {
	/// What the sheet does with the ports the user enters.
	enum Purpose: Identifiable {
		case add
		case edit(PortForward)

		var id: String {
			switch self {
			case .add: return "add"
			case .edit(let forward): return forward.id.uuidString
			}
		}
	}

	@Environment(\.dismiss) private var dismiss
	let purpose: Purpose
	/// The VM's other forwards, which the new one's port on the Mac must not repeat.
	let others: [PortForward]
	let onConfirm: (PortForward) -> Void

	private let id: UUID
	@State private var hostPort: String
	@State private var guestPort: String
	@State private var errorMessage: String?
	@FocusState private var isHostPortFocused: Bool

	/// - Parameters:
	///   - forwards: Every forward the VM has now, including the one being edited.
	///   - onConfirm: Called with the forward to add, or to put in place of the one being edited.
	init(purpose: Purpose, forwards: [PortForward], onConfirm: @escaping (PortForward) -> Void) {
		self.purpose = purpose
		self.onConfirm = onConfirm
		let forward: PortForward
		switch purpose {
		case .add:
			forward = .suggestion(avoiding: forwards)
		case .edit(let existing):
			forward = existing
		}
		id = forward.id
		others = forwards.filter { $0.id != forward.id }
		_hostPort = State(initialValue: String(forward.hostPort))
		_guestPort = State(initialValue: String(forward.guestPort))
	}

	var body: some View {
		NavigationStack {
			// A plain VStack (not a Form) so the sheet can size itself to its content: Form/List are
			// scroll containers with no intrinsic height, which .presentationSizing(.fitted) can't
			// measure.
			VStack(alignment: .leading, spacing: 0) {
				HStack(spacing: 10) {
					Image(systemName: "arrow.left.arrow.right")
						.font(.title2)
						.foregroundStyle(.tint)
					Text(title)
						.font(.title3.weight(.semibold))
					Spacer()
				}
				.padding(.horizontal, 20)
				.padding(.top, 20)

				VStack(alignment: .leading, spacing: 16) {
					Text("Connections to localhost on the Mac's port go to the guest's port while the virtual machine runs.")
						.font(.callout)
						.foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)

					GroupBox {
						Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
							GridRow {
								Label("Port on the Mac", systemImage: "desktopcomputer")
								portField("Port on the Mac", text: $hostPort)
									.focused($isHostPortFocused)
							}
							GridRow {
								Label("Port in the Guest", systemImage: "shippingbox")
								portField("Port in the Guest", text: $guestPort)
							}
						}
						.padding(10)
						.frame(maxWidth: .infinity, alignment: .leading)
					}

					if let errorMessage {
						Label(errorMessage, systemImage: "exclamationmark.triangle")
							.font(.callout)
							.foregroundStyle(.red)
							.fixedSize(horizontal: false, vertical: true)
					}
				}
				.padding(20)
			}
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Cancel") { dismiss() }
				}
				ToolbarItem(placement: .confirmationAction) {
					Button(confirmTitle, action: confirm)
				}
			}
		}
		.frame(width: 400)
		.presentationSizing(.fitted)
		.onAppear { isHostPortFocused = true }
	}

	private func portField(_ title: String, text: Binding<String>) -> some View {
		TextField(title, text: text)
			.labelsHidden()
			.textFieldStyle(.roundedBorder)
			.frame(width: 90)
			.onSubmit(confirm)
			.onChange(of: text.wrappedValue) { _, newValue in
				let digits = String(newValue.filter(\.isWholeNumber).prefix(5))
				if digits != newValue { text.wrappedValue = digits }
			}
	}

	private var title: String {
		switch purpose {
		case .add: return "Add Port"
		case .edit: return "Edit Port"
		}
	}

	private var confirmTitle: String {
		switch purpose {
		case .add: return "Add"
		case .edit: return "Done"
		}
	}

	private func confirm() {
		// An empty or unreadable field becomes 0, which is outside both ranges and reported as such.
		let forward = PortForward(id: id, hostPort: Int(hostPort) ?? 0, guestPort: Int(guestPort) ?? 0)
		if let problem = PortForward.problem(in: others + [forward]) {
			errorMessage = problem
			return
		}
		onConfirm(forward)
		dismiss()
	}
}
