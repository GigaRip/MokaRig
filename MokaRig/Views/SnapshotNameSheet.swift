// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import SwiftUI

/// A sheet that prompts for a snapshot's name, either to take a new snapshot or to rename an
/// existing one. Both use this one sheet so the name field and buttons look the same in each.
struct SnapshotNameSheet: View {
	/// What the sheet does with the name the user enters.
	enum Purpose: Identifiable {
		case take
		case rename(VMSnapshot)

		var id: String {
			switch self {
			case .take: return "take"
			case .rename(let snapshot): return snapshot.url.path
			}
		}
	}

	@Environment(VMLibrary.self) private var library
	@Environment(\.dismiss) private var dismiss
	let listing: VMListing
	let purpose: Purpose

	@State private var name: String
	@State private var errorMessage: String?
	@FocusState private var isNameFocused: Bool

	/// The name an empty field resolves to, shown as the field's placeholder.
	private let defaultName: String

	init(listing: VMListing, purpose: Purpose) {
		self.listing = listing
		self.purpose = purpose
		switch purpose {
		case .take:
			defaultName = VMSnapshot.defaultName()
			_name = State(initialValue: defaultName)
		case .rename(let snapshot):
			defaultName = VMSnapshot.defaultName(at: snapshot.createdAt)
			_name = State(initialValue: snapshot.name)
		}
	}

	var body: some View {
		NavigationStack {
			// A plain VStack (not a Form) so the sheet can size itself to its content: Form/List are
			// scroll containers with no intrinsic height, which .presentationSizing(.fitted) can't
			// measure.
			VStack(alignment: .leading, spacing: 0) {
				HStack(spacing: 10) {
					Image(systemName: symbolName)
						.font(.title2)
						.foregroundStyle(.tint)
					Text(title)
						.font(.title3.weight(.semibold))
					Spacer()
				}
				.padding(.horizontal, 20)
				.padding(.top, 20)

				VStack(alignment: .leading, spacing: 16) {
					if case .take = purpose {
						Text("A snapshot saves “\(listing.name)” exactly as it is now, so you can return to it later.")
							.font(.callout)
							.foregroundStyle(.secondary)
							.fixedSize(horizontal: false, vertical: true)
					}

					GroupBox {
						HStack(spacing: 12) {
							Label("Name", systemImage: "tag")
							TextField(defaultName, text: $name)
								.textFieldStyle(.roundedBorder)
								.focused($isNameFocused)
								.onSubmit(confirm)
								.onChange(of: name) { _, newValue in
									if newValue.count > VMSnapshot.maxNameLength {
										name = String(newValue.prefix(VMSnapshot.maxNameLength))
									}
								}
						}
						.padding(10)
					}

					if let errorMessage {
						Label(errorMessage, systemImage: "exclamationmark.triangle")
							.font(.callout)
							.foregroundStyle(.red)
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
		.frame(width: 460)
		.presentationSizing(.fitted)
		.onAppear { isNameFocused = true }
	}

	private var title: String {
		switch purpose {
		case .take: return "Take Snapshot"
		case .rename: return "Rename Snapshot"
		}
	}

	private var symbolName: String {
		switch purpose {
		case .take: return "camera"
		case .rename: return "pencil"
		}
	}

	private var confirmTitle: String {
		switch purpose {
		case .take: return "Take Snapshot"
		case .rename: return "Rename"
		}
	}

	private func confirm() {
		do {
			switch purpose {
			case .take:
				try library.takeSnapshot(of: listing, named: name)
			case .rename(let snapshot):
				try library.renameSnapshot(snapshot, of: listing, to: name)
			}
			dismiss()
		} catch {
			errorMessage = error.localizedDescription
		}
	}
}
