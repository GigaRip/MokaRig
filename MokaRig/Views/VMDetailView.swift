// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import SwiftUI

/// Shows the configuration of the selected VM and lets the user run, edit, or delete it.
struct VMDetailView: View {
	@Environment(VMLibrary.self) private var library
	@Environment(VMRunner.self) private var runner
	@Environment(\.openWindow) private var openWindow
	let listing: VMListing
	/// The sidebar selection, so a rename can follow the VM to its new bundle identity.
	@Binding var selection: VMBundle.ID?

	@State private var isConfirmingDelete = false
	@State private var isConfirmingPermanentDelete = false
	@State private var isConfirmingEject = false
	@State private var isConfirmingForceStop = false
	@State private var isPresentingEdit = false
	@State private var isPresentingDuplicate = false
	@State private var isConfirmingIndependent = false
	@State private var isConfirmingDiscardSavedState = false
	@State private var isBlockedBySibling = false
	@State private var blockingSiblingName = ""
	@State private var snapshotNamePurpose: SnapshotNameSheet.Purpose?
	@State private var snapshotToRestore: VMSnapshot?
	@State private var snapshotToDelete: VMSnapshot?
	@State private var snapshotErrorMessage: String?

	var body: some View {
		let metadata = listing.metadata
		let isActive = runner.isActive(listing.id)
		Form {
			Section {
				detailRow("Name", value: listing.name, systemImage: "tag")
				detailRow("Guest OS", value: metadata.guestOS.displayName, systemImage: metadata.guestOS.symbolName)
			}
			Section("Resources") {
				detailRow("Compute", value: metadata.cpuCount == 1 ? "1 Core" : "\(metadata.cpuCount) Cores",
						  systemImage: "cpu")
				detailRow("Memory", value: memoryDescription(metadata.memorySizeInBytes), systemImage: "memorychip")
				detailRow("Storage", value: listing.bundle.diskSizeAndUsageDescription, systemImage: "internaldrive")
				detailRow("Network", value: metadata.bridgedInterface.map { "Bridged to \($0.title)" } ?? "Shared (NAT)",
						  systemImage: "network")
				if metadata.guestOS == .macOS {
					detailRow("Pointer", value: metadata.attachMouse ? "Trackpad & Mouse" : "Trackpad",
							  systemImage: "cursorarrow")
					detailRow("Clipboard", value: metadata.shareClipboard ? "Shared" : "Off",
							  systemImage: "clipboard")
					if metadata.shareClipboard {
						detailRow("Guest Tools", value: metadata.attachGuestTools ? "Attached" : "Off",
								  systemImage: "externaldrive")
					}
				}
			}
			Section("Display") {
				detailRow("Mode", value: metadata.dynamicResolution ? "Fit to Window" : "Fixed Size",
						  systemImage: "arrow.up.left.and.arrow.down.right")
				if !metadata.dynamicResolution {
					detailRow("Screen Size",
							  value: "\(metadata.displayWidthInPixels) × \(metadata.displayHeightInPixels)",
							  systemImage: "display")
				}
				if metadata.guestOS == .macOS {
					detailRow("Retina",
							  value: VMMetadata.isRetina(pixelsPerInch: metadata.pixelsPerInch) ? "On" : "Off",
							  systemImage: "sparkles")
				}
			}
			if !metadata.sharedFolders.isEmpty {
				Section {
					let guestNames = SharedFolder.canonicalGuestNames(for: metadata.sharedFolders)
					ForEach(Array(zip(metadata.sharedFolders, guestNames)), id: \.0.id) { folder, guestName in
						LabeledContent {
							Text(folder.exists ? (folder.readOnly ? "Read Only" : "Read & Write") : "Not Found")
								.foregroundStyle(folder.exists ? .secondary : Color.red)
						} label: {
							Label {
								VStack(alignment: .leading, spacing: 2) {
									Text(guestName)
									Text(folder.path)
										.font(.caption)
										.foregroundStyle(.secondary)
										.lineLimit(1)
										.truncationMode(.middle)
								}
							} icon: {
								Image(systemName: "folder")
							}
						}
					}
				} header: {
					Text("Shared Folders")
				} footer: {
					Text(sharedFoldersCaption)
						.font(.caption)
						.foregroundStyle(.secondary)
						.textSelection(.enabled)
						.frame(maxWidth: .infinity, alignment: .leading)
				}
			}
			if !metadata.portForwards.isEmpty {
				Section("Port Forwarding") {
					let statuses = runner.liveInstance(for: listing.id)?.portForwarder.statuses ?? [:]
					ForEach(metadata.portForwards) { forward in
						LabeledContent {
							Text("Guest port \(String(forward.guestPort))")
								.foregroundStyle(.secondary)
						} label: {
							Label {
								VStack(alignment: .leading, spacing: 2) {
									Text(forward.hostAddress)
										.textSelection(.enabled)
									if case .failed(let reason) = statuses[forward.id] {
										Text(reason)
											.font(.caption)
											.foregroundStyle(.red)
									}
								}
							} icon: {
								Image(systemName: "arrow.left.arrow.right")
							}
						}
					}
				}
			}
			Section("Status") {
				detailRow("State", value: runStateDescription, systemImage: runStateSymbol)
				if runState == .running {
					addressRow
				}
				if listing.isSuspended && !isActive {
					Button {
						isConfirmingDiscardSavedState = true
					} label: {
						Label("Discard Saved State…", systemImage: "xmark.circle")
					}
				}
			}
			Section("Snapshots") {
				ForEach(listing.snapshots) { snapshot in
					LabeledContent {
						HStack(spacing: 12) {
							Button("Restore…") {
								snapshotToRestore = snapshot
							}
							Button("Rename…") {
								snapshotNamePurpose = .rename(snapshot)
							}
							Button(role: .destructive) {
								snapshotToDelete = snapshot
							} label: {
								Label("Delete Snapshot", systemImage: "trash")
									.labelStyle(.iconOnly)
							}
							.help("Delete Snapshot")
						}
						// An explicit style so each button takes its own clicks; with the default style a
						// grouped form row treats the whole row as a single button.
						.buttonStyle(.bordered)
						.disabled(isActive)
					} label: {
						Label {
							VStack(alignment: .leading, spacing: 2) {
								Text(snapshot.name)
								Text(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened))
									.font(.caption)
									.foregroundStyle(.secondary)
							}
						} icon: {
							Image(systemName: "clock.arrow.circlepath")
						}
					}
				}
				// A snapshot captures the disk image, which is only consistent while stopped.
				Button {
					snapshotNamePurpose = .take
				} label: {
					Label("Take Snapshot…", systemImage: "camera")
				}
				.disabled(isActive)
			}
			// Shown only while the VM still has clone siblings: explains the shared-identity guard
			// and how to lift it. Keyed on siblings, not just the group ID, so a lone leftover group
			// (e.g. after every copy was made independent) doesn't linger in the UI. Placed above the
			// installer since it's the more actionable state (the installer manages itself).
			if !library.cloneSiblings(of: listing).isEmpty {
				Section("Shared Identity") {
					Label {
						VStack(alignment: .leading, spacing: 10) {
							Text("This virtual machine shares its guest OS identity with another virtual machine. MokaRig won't run both at the same time until one of them is made independent.")
							Text("Give this virtual machine its own identity from inside the guest OS, then make it independent.")
						}
						.font(.callout)
						.foregroundStyle(.secondary)
					} icon: {
						Image(systemName: "person.2")
					}
					Button {
						isConfirmingIndependent = true
					} label: {
						Label("Make Independent…", systemImage: "person.crop.circle.badge.checkmark")
					}
					// Making a VM independent changes its machine identifier, which its saved state
					// can't be restored under.
					.disabled(listing.isSuspended)
				}
			}
			// Installer controls for a Linux VM: eject the attached installer, or re-attach it if it
			// was ejected. Hidden once the media file is gone — there's nothing to show or reattach.
			// The installer file itself is never touched. (It also auto-ejects on power-off once the
			// disk shows a guest OS was installed.)
			if metadata.guestOS == .linux, let mediaPath = metadata.installerMediaPath,
			   FileManager.default.fileExists(atPath: mediaPath) {
				Section("Installer") {
					detailRow("Media", value: URL(fileURLWithPath: mediaPath).lastPathComponent,
							  systemImage: "opticaldisc")
					// Attaching/ejecting is a boot-time change, so only allow it while stopped.
					if metadata.needsInstall {
						Button {
							isConfirmingEject = true
						} label: {
							Label("Eject Installer", systemImage: "eject")
						}
						.disabled(isActive)
					} else {
						Button {
							try? library.reattachInstaller(listing)
						} label: {
							Label("Reattach Installer", systemImage: "opticaldisc")
						}
						.disabled(isActive)
					}
				}
			}
		}
		.formStyle(.grouped)
		.navigationTitle("MokaRig")
		.toolbar {
			// Run/Stop is a distinct primary action, so it stands on its own pill.
			ToolbarItemGroup(placement: .primaryAction) {
				if isActive {
					// Suspend and graceful shutdown are only offered once the guest is fully up.
					if runState == .running {
						Button {
							runner.suspend(listing.id)
						} label: {
							Label("Suspend", systemImage: "pause.fill")
						}
						Button {
							runner.requestStop(listing.id)
						} label: {
							Label("Shut Down", systemImage: "stop.fill")
						}
					}
					Button(role: .destructive) {
						isConfirmingForceStop = true
					} label: {
						Label("Force Stop", systemImage: "power")
					}
					.disabled(runState == .suspending)
				} else {
					if canStartInRecovery {
						Menu {
							Button("Start in Recovery") { start(inRecovery: true) }
						} label: {
							Label("Run", systemImage: "play.fill")
						} primaryAction: {
							start()
						}
						.help("Run, or click the arrow to start in macOS Recovery")
					} else {
						Button {
							start()
						} label: {
							Label(listing.isSuspended ? "Resume" : "Run", systemImage: "play.fill")
						}
					}
				}
			}

			ToolbarSpacer(.fixed, placement: .primaryAction)

			// Edit and Delete manage the VM and disable together while it runs, so they
			// share one capsule — the group renders a hairline separator between them.
			ToolbarItemGroup(placement: .primaryAction) {
				Button {
					isPresentingEdit = true
				} label: {
					Label("Configure", systemImage: "gearshape")
				}
				// A suspended VM resumes with the settings it was suspended with, so there's nothing
				// to configure until it's running normally again.
				.disabled(isActive || listing.isSuspended)

				Button {
					isPresentingDuplicate = true
				} label: {
					Label("Duplicate", systemImage: "plus.square.on.square")
				}
				.disabled(isActive)

				Button(role: .destructive) {
					isConfirmingDelete = true
				} label: {
					Label("Delete", systemImage: "trash")
				}
				.disabled(isActive)
			}
		}
		.sheet(isPresented: $isPresentingEdit) {
			ConfigureVMSheet(listing: listing, selection: $selection)
		}
		.confirmationDialog("Move “\(listing.name)” to the Trash?",
							isPresented: $isConfirmingDelete, titleVisibility: .visible) {
			Button("Move to Trash", role: .destructive) {
				do {
					try library.moveToTrash(listing)
				} catch {
					// The volume has no Trash — offer a permanent delete instead. Defer so the
					// first dialog finishes dismissing before the fallback appears.
					Task { @MainActor in isConfirmingPermanentDelete = true }
				}
			}
		} message: {
			Text("The virtual machine and its disk image move to the Trash. You can restore them until you empty it.")
		}
		.confirmationDialog("“\(listing.name)” can't be moved to the Trash.",
							isPresented: $isConfirmingPermanentDelete, titleVisibility: .visible) {
			Button("Delete Permanently", role: .destructive) {
				library.permanentlyDelete(listing)
			}
		} message: {
			Text("This volume doesn't support the Trash. Permanently deleting the virtual machine and its disk image can't be undone.")
		}
		.confirmationDialog("Eject installer media?",
							isPresented: $isConfirmingEject, titleVisibility: .visible) {
			Button("Eject Installer") {
				try? library.ejectInstaller(listing)
			}
		} message: {
			Text("The VM will boot from its disk from now on. Your installer file is not deleted.")
		}
		.confirmationDialog("Do you want to force “\(listing.name)” to power off?",
							isPresented: $isConfirmingForceStop, titleVisibility: .visible) {
			Button("Force Stop", role: .destructive) {
				runner.forceStop(listing.id)
			}
		} message: {
			Text("Unsaved work in the guest may be lost — this is like pulling the plug.")
		}
		.confirmationDialog("Discard the saved state of “\(listing.name)”?",
							isPresented: $isConfirmingDiscardSavedState, titleVisibility: .visible) {
			Button("Discard Saved State", role: .destructive) {
				try? library.discardSavedState(listing)
			}
		} message: {
			Text("The virtual machine will start with a normal boot instead of resuming. Unsaved work in the guest is lost — this is like pulling the plug at the moment it was suspended.")
		}
		.sheet(isPresented: $isPresentingDuplicate) {
			DuplicateVMSheet(listing: listing, selection: $selection)
		}
		.confirmationDialog("Make “\(listing.name)” independent?",
							isPresented: $isConfirmingIndependent, titleVisibility: .visible) {
			Button("Make Independent") {
				try? library.makeIndependent(listing)
			}
		} message: {
			Text("Do this only after giving the guest OS its own identity. MokaRig will then let it run at the same time as the other virtual machine.")
		}
		.cannotStartCloneAlert(isPresented: $isBlockedBySibling,
							   vmName: listing.name, runningSiblingName: blockingSiblingName)
		.sheet(item: $snapshotNamePurpose) { purpose in
			SnapshotNameSheet(listing: listing, purpose: purpose)
		}
		.confirmationDialog("Restore “\(listing.name)” to “\(snapshotToRestore?.name ?? "")”?",
							isPresented: isPresenting($snapshotToRestore), titleVisibility: .visible,
							presenting: snapshotToRestore) { snapshot in
			Button("Save Current State, Then Restore") {
				performSnapshotAction {
					try library.restoreSnapshot(snapshot, of: listing,
												savingCurrentStateAs: "Before restoring to “\(snapshot.name)”")
				}
			}
			Button("Restore", role: .destructive) {
				performSnapshotAction { try library.restoreSnapshot(snapshot, of: listing) }
			}
		} message: { _ in
			Text("The virtual machine's disk and settings return to how they were when the snapshot was taken. Changes made since then are lost unless you save the current state first.")
		}
		.confirmationDialog("Delete the snapshot “\(snapshotToDelete?.name ?? "")”?",
							isPresented: isPresenting($snapshotToDelete), titleVisibility: .visible,
							presenting: snapshotToDelete) { snapshot in
			Button("Delete Snapshot", role: .destructive) {
				performSnapshotAction { try library.deleteSnapshot(snapshot, of: listing) }
			}
		} message: { _ in
			Text("The virtual machine itself isn't changed. Deleting a snapshot can't be undone.")
		}
		.alert("Snapshot Failed", isPresented: isPresenting($snapshotErrorMessage),
			   presenting: snapshotErrorMessage) { _ in
			Button("OK", role: .cancel) { }
		} message: { message in
			Text(message)
		}
	}

	// MARK: - Rows

	/// A form row with a leading icon, matching the New Virtual Machine sheet.
	private func detailRow(_ title: String, value: String, systemImage: String) -> some View {
		LabeledContent {
			Text(value)
		} label: {
			Label(title, systemImage: systemImage)
		}
	}

	/// The running VM's address on the Mac's virtual network, with a button to copy it.
	/// Whether the VM can boot into macOS Recovery: a suspended one resumes when started, and one
	/// still installing has no Recovery yet.
	private var canStartInRecovery: Bool {
		listing.metadata.guestOS == .macOS && !listing.metadata.needsInstall && !listing.isSuspended
	}

	/// Starts the VM and opens its window, unless a copy sharing its identity is already running.
	private func start(inRecovery: Bool = false) {
		if let running = library.cloneSiblings(of: listing).first(where: { runner.isActive($0.id) }) {
			blockingSiblingName = running.name
			isBlockedBySibling = true
		} else {
			runner.start(listing, inRecovery: inRecovery)
			openWindow(id: MokaRigApp.runnerWindowID, value: listing.bundle.url)
		}
	}

	private var addressRow: some View {
		let address = runner.liveInstance(for: listing.id)?.guestAddress
		return LabeledContent {
			if let address {
				HStack(spacing: 8) {
					Text(address.ipAddress)
						.textSelection(.enabled)
					Button {
						NSPasteboard.general.clearContents()
						NSPasteboard.general.setString(address.ipAddress, forType: .string)
					} label: {
						Label("Copy Address", systemImage: "doc.on.doc")
							.labelStyle(.iconOnly)
					}
					.buttonStyle(.borderless)
					.help("Copy Address")
					GuestNetworkButton(address: address, guestOS: listing.metadata.guestOS,
									   guestInfo: runner.liveInstance(for: listing.id)?.guestInfo,
									   canReportGuestInfo: listing.metadata.shareClipboard,
									   bridgedInterface: listing.metadata.bridgedInterface,
								   portForwards: listing.metadata.portForwards,
								   portForwardStatuses: runner.liveInstance(for: listing.id)?.portForwarder.statuses ?? [:],
									   systemImage: "info.circle")
						.buttonStyle(.borderless)
				}
			} else if let bridgedInterface = listing.metadata.bridgedInterface {
				HStack(spacing: 8) {
					Text("Unknown")
						.foregroundStyle(.secondary)
					GuestNetworkButton(address: nil, guestOS: listing.metadata.guestOS,
									   guestInfo: runner.liveInstance(for: listing.id)?.guestInfo,
									   canReportGuestInfo: listing.metadata.shareClipboard,
									   bridgedInterface: bridgedInterface,
									   portForwards: listing.metadata.portForwards,
									   portForwardStatuses: runner.liveInstance(for: listing.id)?.portForwarder.statuses ?? [:],
									   systemImage: "info.circle")
						.buttonStyle(.borderless)
				}
			} else {
				Text("Waiting for address…")
					.foregroundStyle(.secondary)
			}
		} label: {
			Label("Address", systemImage: "network")
		}
	}

	// MARK: - Shared folders

	private var sharedFoldersCaption: String {
		listing.metadata.guestOS == .macOS
			? "Shared folders appear in the guest at \(SharedFolder.macGuestLocation). Requires macOS 13 or later in the guest."
			: "Mount shared folders in the guest with: sudo mount -t virtiofs \(SharedFolder.linuxMountTag) /mnt"
	}

	// MARK: - Snapshots

	private func performSnapshotAction(_ action: () throws -> Void) {
		do {
			try action()
			// A restore can change the config, so drop any cached instance and let the next launch
			// rebuild from what's on disk. Safe because snapshot actions only happen while stopped.
			runner.forget(listing.id)
		} catch {
			// Deferred so the dialog that triggered the action finishes dismissing first.
			let message = error.localizedDescription
			Task { @MainActor in snapshotErrorMessage = message }
		}
	}

	/// A presentation binding that is true while an optional item is set, and clears it on dismissal.
	private func isPresenting<Item>(_ item: Binding<Item?>) -> Binding<Bool> {
		Binding(get: { item.wrappedValue != nil },
				set: { if !$0 { item.wrappedValue = nil } })
	}

	// MARK: - Run state

	private var runState: VMRunState {
		runner.liveInstance(for: listing.id)?.state ?? .stopped
	}

	private var runStateDescription: String {
		switch runState {
		case .stopped: return listing.isSuspended ? "Suspended" : "Stopped"
		case .starting: return listing.isSuspended ? "Resuming…" : "Starting…"
		case .running: return "Running"
		case .stopping: return "Stopping…"
		case .suspending: return "Suspending…"
		case .failed: return listing.isSuspended ? "Suspended (failed to resume)" : "Stopped (failed to start)"
		}
	}

	private var runStateSymbol: String {
		switch runState {
		case .running: return "play.circle"
		case .starting, .stopping, .suspending: return "clock"
		case .failed: return "exclamationmark.triangle"
		case .stopped: return listing.isSuspended ? "pause.circle" : "stop.circle"
		}
	}

	// MARK: - Formatting

	private func memoryDescription(_ bytes: UInt64) -> String {
		let gigabytes = Double(bytes) / 1_073_741_824
		return String(format: "%.0f GB", gigabytes)
	}
}
