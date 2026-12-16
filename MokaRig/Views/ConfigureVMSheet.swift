// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import SwiftUI
import UniformTypeIdentifiers

/// A sheet for configuring an existing virtual machine. Offered only while the VM is stopped.
struct ConfigureVMSheet: View {
	@Environment(VMLibrary.self) private var library
	@Environment(VMRunner.self) private var runner
	@Environment(\.dismiss) private var dismiss
	let listing: VMListing
	/// The sidebar selection, updated when a rename gives the VM a new bundle identity.
	@Binding var selection: VMBundle.ID?

	@State private var name: String
	@State private var cpuCount: Int
	@State private var memoryGB: Int
	/// The size in GB to grow the disk to, or nil to leave it as it is.
	@State private var newDiskGB: Int?
	@State private var resolution: DisplayResolution
	@State private var dynamicResolution: Bool
	@State private var retina: Bool
	@State private var attachMouse: Bool
	@State private var shareClipboard: Bool
	@State private var attachGuestTools: Bool
	@State private var sharedFolders: [SharedFolder]
	@State private var bridgedInterface: BridgedInterface?
	@State private var portForwards: [PortForward]
	@State private var portForwardPurpose: PortForwardSheet.Purpose?
	@State private var isChoosingSharedFolder = false
	@State private var errorMessage: String?

	init(listing: VMListing, selection: Binding<VMBundle.ID?>) {
		self.listing = listing
		self._selection = selection
		let metadata = listing.metadata
		_name = State(initialValue: listing.name)
		_cpuCount = State(initialValue: metadata.cpuCount)
		_memoryGB = State(initialValue: max(1, Int(metadata.memorySizeInBytes / 1_073_741_824)))
		// Match the stored resolution to a preset, or synthesize a one-off entry so the picker
		// always has a selection that reflects the VM's current display size.
		let preset = DisplayResolution.presets.first {
			$0.widthInPixels == metadata.displayWidthInPixels && $0.heightInPixels == metadata.displayHeightInPixels
		}
		_resolution = State(initialValue: preset ?? DisplayResolution(
			widthInPixels: metadata.displayWidthInPixels,
			heightInPixels: metadata.displayHeightInPixels,
			pixelsPerInch: metadata.pixelsPerInch,
			label: "Custom"))
		_dynamicResolution = State(initialValue: metadata.dynamicResolution)
		_retina = State(initialValue: VMMetadata.isRetina(pixelsPerInch: metadata.pixelsPerInch))
		_attachMouse = State(initialValue: metadata.attachMouse)
		_shareClipboard = State(initialValue: metadata.shareClipboard)
		_attachGuestTools = State(initialValue: metadata.attachGuestTools)
		_sharedFolders = State(initialValue: metadata.sharedFolders)
		_bridgedInterface = State(initialValue: metadata.bridgedInterface)
		_portForwards = State(initialValue: metadata.portForwards)
	}

	/// Processor counts offered, always including the VM's current value.
	private var cpuOptions: [Int] {
		Array(Set(NewVMSheet.cpuOptions + [cpuCount])).sorted()
	}

	/// Memory sizes (GB) offered, always including the VM's current value. macOS drops the tiny sizes
	/// (1–4 GB), but the current value is always kept so an existing VM's setting stays selectable.
	private var memoryOptions: [Int] {
		let base = listing.metadata.guestOS == .macOS
			? NewVMSheet.memoryOptionsGB.filter { $0 >= NewVMSheet.minMacMemoryGB }
			: NewVMSheet.memoryOptionsGB
		return Array(Set(base + [memoryGB])).sorted()
	}

	/// The sizes (GB) the disk can grow to: the presets larger than it is now.
	private var largerDiskOptions: [Int] {
		guard let currentBytes = listing.bundle.diskImageSizeInBytes else { return [] }
		return NewVMSheet.storageOptionsGB.filter { UInt64($0) * DiskSize.bytesPerGigabyte > currentBytes }
	}

	/// Display presets offered, always including the VM's current resolution.
	private var resolutionOptions: [DisplayResolution] {
		var options = DisplayResolution.presets
		if !options.contains(resolution) { options.append(resolution) }
		return options
	}

	var body: some View {
		NavigationStack {
			// The header sits above the form instead of inset into it so scrolled rows never
			// paint through the title.
			VStack(spacing: 0) {
				header
				Form {
					Section {
						LabeledContent {
							Text(listing.metadata.guestOS.displayName)
								.foregroundStyle(.secondary)
						} label: {
							Label("Guest OS", systemImage: listing.metadata.guestOS.symbolName)
						}

						LabeledContent {
							TextField(text: $name, prompt: Text(listing.name)) {
								Text("Name")
							}
							.labelsHidden()
							.onChange(of: name) { _, newValue in
								let sanitized = VMMetadata.sanitizedInput(newValue)
								if sanitized != newValue { name = sanitized }
							}
						} label: {
							Label("Name", systemImage: "tag")
						}
					}

					Section("Resources") {
						Picker(selection: $cpuCount) {
							ForEach(cpuOptions, id: \.self) { count in
								Text(count == 1 ? "1 Core" : "\(count) Cores").tag(count)
							}
						} label: {
							Label("Compute", systemImage: "cpu")
						}
						Picker(selection: $memoryGB) {
							ForEach(memoryOptions, id: \.self) { gb in
								Text("\(gb) GB").tag(gb)
							}
						} label: {
							Label("Memory", systemImage: "memorychip")
						}
						// A macOS guest keeps its recovery partition at the end of the disk, where it blocks
						// the main volume from growing into added space, so only Linux disks are resizable.
						if listing.metadata.guestOS == .linux, !largerDiskOptions.isEmpty {
							Picker(selection: $newDiskGB) {
								Text(listing.bundle.diskSizeDescription).tag(Int?.none)
								ForEach(largerDiskOptions, id: \.self) { gb in
									Text(DiskSize.description(gigabytes: gb)).tag(Optional(gb))
								}
							} label: {
								VStack(alignment: .leading, spacing: 2) {
									Label("Storage", systemImage: "internaldrive")
									Text(newDiskGB != nil
										 ? "The disk can't be made smaller again. Afterwards, extend the partition and file system inside the guest, for example with growpart, then resize2fs or btrfs filesystem resize."
										 : "A disk can be made larger, not smaller.")
										.font(.caption)
										.foregroundStyle(.secondary)
								}
							}
						} else {
							LabeledContent {
								Text(listing.bundle.diskSizeDescription)
									.foregroundStyle(.secondary)
							} label: {
								Label("Storage", systemImage: "internaldrive")
							}
						}
						// The trackpad is always attached; the mouse is the opt-in pointer.
						if listing.metadata.guestOS == .macOS {
							Toggle(isOn: $attachMouse) {
								VStack(alignment: .leading, spacing: 2) {
									Label("Attach Mouse", systemImage: "computermouse")
									Text("A trackpad is always attached; add a mouse for a plain pointer and a Mouse settings pane.")
										.font(.caption)
										.foregroundStyle(.secondary)
								}
							}
							Toggle(isOn: $shareClipboard) {
								VStack(alignment: .leading, spacing: 2) {
									Label("Share Clipboard", systemImage: "clipboard")
									Text("Requires macOS 15 or later in the guest and the MokaRig Guest Agent, which installs from the Guest Tools disk.")
										.font(.caption)
										.foregroundStyle(.secondary)
								}
							}
							if shareClipboard {
								Toggle(isOn: $attachGuestTools) {
									VStack(alignment: .leading, spacing: 2) {
										Label("Attach Guest Tools", systemImage: "externaldrive")
										Text("Adds a disk to the guest with the agent installer. Turn this off once the agent is installed.")
											.font(.caption)
											.foregroundStyle(.secondary)
									}
								}
							}
						}
					}

					Section("Display") {
						// One control instead of a resolution picker plus a toggle that silently overrides it:
						// Fixed Size keeps the chosen resolution; Fit to Window lets the guest track the window.
						Picker(selection: $dynamicResolution) {
							Text("Fixed Size").tag(false)
							Text("Fit to Window").tag(true)
						} label: {
							VStack(alignment: .leading, spacing: 2) {
								Label("Mode", systemImage: "arrow.up.left.and.arrow.down.right")
								if dynamicResolution {
									Text(resolutionCaption)
										.font(.caption)
										.foregroundStyle(.secondary)
								}
							}
						}
						if !dynamicResolution {
							Picker(selection: $resolution) {
								ForEach(resolutionOptions) { preset in
									Text(preset.menuTitle).tag(preset)
								}
							} label: {
								Label("Screen Size", systemImage: "display")
							}
						}
						// Pixel density (Retina vs standard) only affects macOS guests; Linux ignores it.
						if listing.metadata.guestOS == .macOS {
							Toggle(isOn: $retina) {
								VStack(alignment: .leading, spacing: 2) {
									Label("Retina", systemImage: "sparkles")
									Text("Renders the display at HiDPI for sharp text.")
										.font(.caption)
										.foregroundStyle(.secondary)
								}
							}
						}
					}

					Section {
						ForEach($sharedFolders) { $folder in
							LabeledContent {
								HStack(spacing: 12) {
									Toggle("Read Only", isOn: $folder.readOnly)
										.toggleStyle(.checkbox)
									Button(role: .destructive) {
										sharedFolders.removeAll { $0.id == folder.id }
									} label: {
										Label("Stop Sharing", systemImage: "minus.circle")
											.labelStyle(.iconOnly)
									}
									// An explicit style so the button takes its own clicks; with the
									// default style a grouped form row treats the whole row as a button.
									.buttonStyle(.borderless)
									.help("Stop Sharing")
								}
							} label: {
								Label {
									VStack(alignment: .leading, spacing: 2) {
										Text(folder.url.lastPathComponent)
										Text(folder.url.deletingLastPathComponent().path)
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
						Button {
							isChoosingSharedFolder = true
						} label: {
							Label("Add Folder…", systemImage: "plus")
						}
					} header: {
						Text("Shared Folders")
					} footer: {
						Text(sharedFoldersCaption)
							.font(.caption)
							.foregroundStyle(.secondary)
							.frame(maxWidth: .infinity, alignment: .leading)
					}

					Section {
						NetworkPicker(selection: $bridgedInterface)
					}

					Section {
						ForEach(portForwards) { forward in
							LabeledContent {
								HStack(spacing: 12) {
									Text("Guest port \(String(forward.guestPort))")
										.foregroundStyle(.secondary)
									Button("Edit…") {
										portForwardPurpose = .edit(forward)
									}
									.buttonStyle(.bordered)
									Button(role: .destructive) {
										portForwards.removeAll { $0.id == forward.id }
									} label: {
										Label("Stop Forwarding", systemImage: "minus.circle")
											.labelStyle(.iconOnly)
									}
									.buttonStyle(.borderless)
									.help("Stop Forwarding")
								}
							} label: {
								Label(forward.hostAddress, systemImage: "arrow.left.arrow.right")
							}
						}
						Button {
							portForwardPurpose = .add
						} label: {
							Label("Add Port…", systemImage: "plus")
						}
					} header: {
						Text("Port Forwarding")
					} footer: {
						Text("While the virtual machine runs, connections to localhost on the Mac's port go to the guest's port. Only this Mac can connect. The service in the guest must accept connections from the network, not just from the guest itself.")
							.font(.caption)
							.foregroundStyle(.secondary)
							.frame(maxWidth: .infinity, alignment: .leading)
					}

					if let errorMessage {
						Section {
							Label(errorMessage, systemImage: "exclamationmark.triangle")
								.foregroundStyle(.red)
						}
					}
				}
				.formStyle(.grouped)
				.toolbar {
					ToolbarItem(placement: .cancellationAction) {
						Button("Cancel") { dismiss() }
					}
					ToolbarItem(placement: .confirmationAction) {
						Button("Save") { save() }
					}
				}
			}
		}
		.frame(minWidth: 460)
		.presentationSizing(.fitted)
		.sheet(item: $portForwardPurpose) { purpose in
			PortForwardSheet(purpose: purpose, forwards: portForwards) { forward in
				if let index = portForwards.firstIndex(where: { $0.id == forward.id }) {
					portForwards[index] = forward
				} else {
					portForwards.append(forward)
				}
			}
		}
		.fileImporter(isPresented: $isChoosingSharedFolder, allowedContentTypes: [.folder],
					  allowsMultipleSelection: true) { result in
			guard case .success(let urls) = result else { return }
			for url in urls where !sharedFolders.contains(where: { $0.path == url.path }) {
				sharedFolders.append(SharedFolder(path: url.path, readOnly: false))
			}
		}
	}

	/// A leading-aligned title matching the New Virtual Machine sheet.
	private var header: some View {
		HStack(spacing: 10) {
			Image(systemName: "gearshape")
				.font(.title2)
				.foregroundStyle(.tint)
			Text("Configure Virtual Machine")
				.font(.title3.weight(.semibold))
			Spacer()
		}
		.padding(.leading, 18)
		.padding(.trailing, 20)
		.padding(.top, 20)
		.padding(.bottom, 12)
	}

	// MARK: - Derived state

	private var resolvedName: String {
		let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
		return trimmed.isEmpty ? listing.name : trimmed
	}

	/// Caption shown when Fit to Window is selected: macOS resizes natively, Linux needs a guest agent.
	private var resolutionCaption: String {
		listing.metadata.guestOS == .linux
			? "The guest display resizes to match the window. Requires a guest agent (e.g. spice-vdagent)."
			: "The guest display resizes to match the window."
	}

	private var sharedFoldersCaption: String {
		listing.metadata.guestOS == .macOS
			? "Shared folders appear in the guest at \(SharedFolder.macGuestLocation). Requires macOS 13 or later in the guest."
			: "Mount shared folders in the guest with: sudo mount -t virtiofs \(SharedFolder.linuxMountTag) /mnt"
	}

	/// The display density to store: the Retina toggle drives it for macOS; Linux keeps the preset's
	/// value, which it ignores.
	private var displayPixelsPerInch: Int {
		listing.metadata.guestOS == .macOS
			? (retina ? VMMetadata.retinaPixelsPerInch : VMMetadata.standardPixelsPerInch)
			: resolution.pixelsPerInch
	}

	// MARK: - Actions

	private func save() {
		if let problem = PortForward.problem(in: portForwards) {
			errorMessage = problem
			return
		}
		var metadata = listing.metadata
		metadata.cpuCount = cpuCount
		metadata.memorySizeInBytes = UInt64(memoryGB) * 1_073_741_824
		metadata.displayWidthInPixels = resolution.widthInPixels
		metadata.displayHeightInPixels = resolution.heightInPixels
		metadata.pixelsPerInch = displayPixelsPerInch
		metadata.dynamicResolution = dynamicResolution
		metadata.attachMouse = attachMouse
		metadata.shareClipboard = shareClipboard
		metadata.attachGuestTools = attachGuestTools
		metadata.sharedFolders = sharedFolders
		metadata.bridgedInterface = bridgedInterface
		metadata.portForwards = portForwards
		do {
			// Rename first: it's the only step that can fail on a name collision, and doing it before
			// writing config leaves nothing to unwind if it throws. A no-op rename returns `listing`.
			let renamed = try library.rename(listing, to: resolvedName)
			if let newDiskGB {
				try library.growDisk(of: renamed, toSizeInBytes: UInt64(newDiskGB) * DiskSize.bytesPerGigabyte)
			}
			try library.update(renamed, metadata: metadata)
			// Drop any cached instance so the next launch rebuilds from the edited config (e.g.
			// adding/removing the pointing device). Safe because editing only happens while stopped.
			runner.forget(listing.id)
			// A rename changes the bundle URL — the VM's identity — so follow it in the sidebar.
			if renamed.id != listing.id {
				selection = renamed.id
			}
			dismiss()
		} catch {
			errorMessage = error.localizedDescription
		}
	}
}
