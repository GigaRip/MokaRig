// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import SwiftUI
import Virtualization

/// The window that runs a single virtual machine and displays its screen.
struct VMRunnerWindow: View {
	@Environment(VMLibrary.self) private var library
	@Environment(VMRunner.self) private var runner
	let bundleURL: URL?

	var body: some View {
		Group {
			if let bundleURL, let listing = resolvedListing(for: bundleURL) {
				VMRunnerContent(listing: listing)
			} else {
				ContentUnavailableView(
					"Virtual Machine Unavailable",
					systemImage: "exclamationmark.triangle",
					description: Text("This virtual machine could no longer be found."))
					.frame(minWidth: 640, minHeight: 400)
			}
		}
	}

	/// Prefers the library's current listing, but falls back to a still-running instance's captured
	/// listing — so a VM whose files were removed while it runs (e.g. deleted in Finder) keeps its
	/// window and Stop controls instead of becoming unstoppable.
	private func resolvedListing(for url: URL) -> VMListing? {
		library.listing(for: url) ?? runner.liveInstance(for: url)?.listing
	}
}

/// Hosts the running VM and its start/stop controls, sharing run state via `VMRunner`.
private struct VMRunnerContent: View {
	@Environment(VMRunner.self) private var runner
	@Environment(VMLibrary.self) private var library
	@Environment(\.dismiss) private var dismiss
	let listing: VMListing

	/// The current width of the VM display area, used to hide the centered spec chips when the
	/// window is too narrow for them (the VM name always lives in the window title).
	@State private var contentWidth: CGFloat = 0
	@State private var isConfirmingForceStop = false
	@State private var isConfirmingClose = false
	@State private var isConfirmingDiscardSavedState = false
	@State private var closeConfirmed = false
	/// Whether the guest currently holds keyboard focus (clicked into) versus the host (title bar).
	@State private var keyboardCaptured = false
	@State private var captureRequest: VirtualMachineHostView.CaptureRequest?
	/// The guest's live pixel resolution while in Fit to Window mode; `.zero` until first reported.
	@State private var guestPixelSize: CGSize = .zero
	/// Debounces writing the Fit-to-Window size back to the VM's config as the user drags to resize.
	@State private var persistSizeTask: Task<Void, Never>?
	private static let compactTitleWidth: CGFloat = 1000

	/// True when the window is too narrow for the centered spec chips.
	private var isCompact: Bool {
		contentWidth > 0 && contentWidth < Self.compactTitleWidth
	}

	/// The window's title drives the Window menu, so it's always the VM name to keep each runner
	/// window distinct from the others and from the main window.
	private var windowTitle: String {
		listing.name
	}

	/// The size chip: the guest's live resolution while Fit to Window tracks the window, otherwise the
	/// fixed configured size.
	private var sizeChipText: String {
		if listing.metadata.dynamicResolution, guestPixelSize.width >= 1 {
			return "\(Int(guestPixelSize.width)) × \(Int(guestPixelSize.height))"
		}
		return "\(listing.metadata.displayWidthInPixels) × \(listing.metadata.displayHeightInPixels)"
	}

	/// Tooltip for the keyboard-capture indicator, explaining which way input is currently routed.
	private var keyboardHelp: String {
		keyboardCaptured
			? "Keyboard input is going to the virtual machine. Click here or the title bar to return control to the host."
			: "Click here or inside the window to send keyboard input to the virtual machine."
	}

	var body: some View {
		let instance = runner.liveInstance(for: listing.id)
		let state = instance?.state ?? .stopped
		VirtualMachineHostView(
			virtualMachine: instance?.virtualMachine,
			aspectRatio: CGSize(width: listing.metadata.displayWidthInPixels,
								height: listing.metadata.displayHeightInPixels),
			reconfiguresDisplayOnResize: listing.metadata.dynamicResolution,
			shouldClose: {
				// Closing a running VM stops it, so veto the close and ask how first. The close
				// proceeds once the VM has stopped, or right away if it isn't running.
				if closeConfirmed || !runner.isActive(listing.id) { return true }
				if runner.liveInstance(for: listing.id)?.state == .suspending {
					closeConfirmed = true
				} else {
					isConfirmingClose = true
				}
				return false
			},
			keyboardCaptured: $keyboardCaptured,
			captureRequest: captureRequest,
			guestIsRunning: state == .running,
			onGuestPixelSizeChange: { guestPixelSize = $0 })
			.background(.black)
			.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
			.navigationTitle(windowTitle)
			.toolbar {
				// One principal item holding an explicit HStack of spec chips, so the gaps between
				// chips and the end margins are controlled here rather than by the toolbar.
				ToolbarItem(placement: .principal) {
					// Hiding the chips while the window is narrow keeps the toolbar from pushing
					// them (and the Stop button) into an overflow » menu.
					if !isCompact {
						HStack(spacing: 9) {
							specChip(listing.metadata.guestOS.displayName,
									 systemImage: listing.metadata.guestOS.symbolName)
							specChip(listing.metadata.cpuCount == 1 ? "1 Core" : "\(listing.metadata.cpuCount) Cores",
									 systemImage: "cpu")
							specChip(memoryDescription(listing.metadata.memorySizeInBytes), systemImage: "memorychip")
							specChip(listing.bundle.diskSizeDescription, systemImage: "internaldrive")
							specChip(sizeChipText, systemImage: "display")
							if listing.metadata.dynamicResolution {
								specChip("Fit to Window", systemImage: "arrow.up.left.and.arrow.down.right")
							}
							if state == .running {
								GuestNetworkButton(address: instance?.guestAddress, guestOS: listing.metadata.guestOS,
												   guestInfo: instance?.guestInfo,
												   canReportGuestInfo: listing.metadata.shareClipboard,
												   bridgedInterface: listing.metadata.bridgedInterface,
											   portForwards: listing.metadata.portForwards,
											   portForwardStatuses: instance?.portForwarder.statuses ?? [:],
												   showsAddress: true)
									.buttonStyle(.plain)
									.foregroundStyle(.secondary)
							}
							Button {
								captureRequest = .init(id: (captureRequest?.id ?? 0) + 1,
													   eventNumber: NSApp.currentEvent?.eventNumber)
							} label: {
								Image(systemName: keyboardCaptured ? "keyboard.fill" : "keyboard")
									.foregroundStyle(keyboardCaptured ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
							}
							.buttonStyle(.plain)
							.disabled(state != .running)
							.accessibilityLabel(keyboardCaptured ? "Return Keyboard to Mac" : "Send Keyboard to Virtual Machine")
							.help(keyboardHelp)
						}
						.padding(.horizontal, 16)
					}
				}
				ToolbarItemGroup(placement: .primaryAction) {
					switch state {
					case .stopped, .failed:
						// A suspended VM resumes when started, and one still installing has no
						// Recovery yet.
						if listing.metadata.guestOS == .macOS && !listing.metadata.needsInstall && !listing.isSuspended {
							Menu {
								Button("Start in Recovery") { runner.start(listing, inRecovery: true) }
							} label: {
								Label("Start", systemImage: "play.fill")
							} primaryAction: {
								runner.start(listing)
							}
							.help("Start, or click the arrow to start in macOS Recovery")
						} else {
							Button {
								runner.start(listing)
							} label: {
								Label(listing.isSuspended ? "Resume" : "Start", systemImage: "play.fill")
							}
						}
					default:
						// Suspend and graceful shutdown are only offered once the guest is fully up.
						if state == .running {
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
						.disabled(state == .suspending)
					}
				}
			}
			.overlay { statusOverlay(for: state) }
			.alert("Couldn’t Suspend “\(listing.name)”",
				   isPresented: Binding(get: { instance?.suspendFailure != nil },
										set: { if !$0 { instance?.suspendFailure = nil } })) {
				Button("OK", role: .cancel) { }
			} message: {
				Text(instance?.suspendFailure ?? "")
			}
			.onAppear {
				let instance = runner.makeInstance(for: listing)
				if instance.state == .stopped { instance.start() }
			}
			.onChange(of: state) { _, newState in
				// When the guest powers off, detect a completed install (the disk has grown) and
				// auto-eject the installer so future boots come from the disk.
				if newState == .stopped {
					library.ejectInstallerIfInstalled(listing)
					// Close only when the user powered off by closing the window (red X). A guest-
					// initiated shutdown or a toolbar Stop leaves the window open on the Powered Off
					// overlay so it can be restarted in place.
					if closeConfirmed { dismiss() }
				}
			}
			.onChange(of: instance?.suspendFailure) { _, failure in
				// The VM is still running, so the window stays open to show why.
				if failure != nil { closeConfirmed = false }
			}
			.onChange(of: guestPixelSize) { _, size in
				rememberFitToWindowSize(size)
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
				Button("Discard and Restart", role: .destructive) {
					guard (try? library.discardSavedState(listing)) != nil else { return }
					runner.start(listing)
				}
			} message: {
				Text("The virtual machine will restart with a normal boot instead of resuming. Unsaved work in the guest is lost — this is like pulling the plug at the moment it was suspended.")
			}
			.confirmationDialog("“\(listing.name)” is still running.",
								isPresented: $isConfirmingClose, titleVisibility: .visible) {
				if state == .running {
					Button("Suspend") {
						closeConfirmed = true
						runner.suspend(listing.id)
					}
					.keyboardShortcut(.defaultAction)
				}
				Button("Force Stop", role: .destructive) {
					closeConfirmed = true
					runner.forceStop(listing.id)
					dismiss()
				}
			} message: {
				Text(state == .running
					 ? "Closing this window stops the VM. Suspend it to pick up where you left off, or force it to power off, which may lose unsaved work in the guest."
					 : "Closing this window powers off the VM. Unsaved work in the guest may be lost.")
			}
	}

	/// Writes the current Fit-to-Window size back to the VM's display dimensions so a restart reopens at
	/// the last size. Debounced (a drag-resize fires continuously), and only while the guest is running
	/// in Fit to Window mode. The window is aspect-locked to the guest ratio, so this keeps that ratio.
	private func rememberFitToWindowSize(_ size: CGSize) {
		guard listing.metadata.dynamicResolution,
			  runner.liveInstance(for: listing.id)?.state == .running,
			  size.width >= 1, size.height >= 1 else { return }
		let width = Int(size.width.rounded())
		let height = Int(size.height.rounded())
		guard width != listing.metadata.displayWidthInPixels
			|| height != listing.metadata.displayHeightInPixels else { return }
		persistSizeTask?.cancel()
		let target = listing
		persistSizeTask = Task { @MainActor in
			try? await Task.sleep(for: .milliseconds(600))
			guard !Task.isCancelled else { return }
			var metadata = target.metadata
			metadata.displayWidthInPixels = width
			metadata.displayHeightInPixels = height
			_ = try? library.update(target, metadata: metadata)
		}
	}

	/// A titlebar spec chip: an SF Symbol snug against its value.
	private func specChip(_ value: String, systemImage: String) -> some View {
		HStack(spacing: 4) {
			Image(systemName: systemImage)
			Text(value)
		}
		.foregroundStyle(.secondary)
	}

	private func memoryDescription(_ bytes: UInt64) -> String {
		String(format: "%.0f GB", Double(bytes) / 1_073_741_824)
	}

	@ViewBuilder private func statusOverlay(for state: VMRunState) -> some View {
		switch state {
		case .stopped where listing.isSuspended:
			ContentUnavailableView {
				Label("Suspended", systemImage: "pause.circle")
			} description: {
				Text("This virtual machine is suspended.\n\nPress Resume \(Image(systemName: "play.circle")) in the toolbar to pick up where it left off.")
			}
			.fixedSize()
			.padding(.horizontal, 24)
			.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
		case .stopped:
			// The builder form plus fixedSize overrides ContentUnavailableView's narrow description
			// column, which would otherwise wrap this short sentence. fixedSize is applied to the whole
			// view (not just the Text) so its frame — and the material background — grows to fit the
			// one-line description instead of letting the text spill outside the card.
			ContentUnavailableView {
				Label("Powered Off", systemImage: "power")
			} description: {
				Text("This virtual machine isn’t running.\n\nPress Start \(Image(systemName: "play.circle")) in the toolbar to boot it.")
			}
			.fixedSize()
			.padding(.horizontal, 24)
			.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
		case .starting:
			ProgressView(listing.isSuspended ? "Resuming…" : "Starting…")
				.padding()
				.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
		case .suspending:
			ProgressView("Suspending…")
				.padding()
				.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
		case .failed(let message):
			ContentUnavailableView {
				Label("Virtual Machine Stopped", systemImage: "exclamationmark.triangle")
			} description: {
				Text(message)
			} actions: {
				// Still suspended after failing, so the failure was a resume: without this the only
				// thing the toolbar offers is to try the same resume again.
				if listing.isSuspended {
					Button("Discard Saved State and Restart…") {
						isConfirmingDiscardSavedState = true
					}
				}
			}
			.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
		default:
			EmptyView()
		}
	}
}
