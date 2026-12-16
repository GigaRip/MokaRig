// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import Foundation
import Virtualization

/// Builds a `VZVirtualMachineConfiguration` for a macOS guest from a VM bundle.
enum MacVirtualMachineBuilder {
	/// Builds a configuration for a macOS VM whose platform data already exists in the bundle.
	/// - Parameters:
	///   - macAddress: The network device's MAC address, to match the one a saved state was taken
	///     with. Nil lets Virtualization pick a random one.
	///   - resuming: Whether the machine is about to be restored from a saved state, which needs
	///     the guest tools disk it was suspended with rather than the app's current one.
	///   - guestInfoChannel: Receives the guest agent's reports. Nil leaves out the port they
	///     arrive on.
	static func makeConfiguration(bundle: VMBundle, metadata: VMMetadata, macAddress: VZMACAddress? = nil,
								  resuming: Bool = false,
								  guestInfoChannel: GuestInfoChannel? = nil) throws -> VZVirtualMachineConfiguration {
		let platform = try makePlatform(bundle: bundle)
		return try makeConfiguration(bundle: bundle, metadata: metadata, platform: platform,
									 macAddress: macAddress, resuming: resuming, guestInfoChannel: guestInfoChannel)
	}

	/// Builds a configuration using an explicit platform (used during first-time installation).
	static func makeConfiguration(bundle: VMBundle, metadata: VMMetadata,
								  platform: VZMacPlatformConfiguration, macAddress: VZMACAddress? = nil,
								  resuming: Bool = false,
								  guestInfoChannel: GuestInfoChannel? = nil) throws -> VZVirtualMachineConfiguration {
		let configuration = VZVirtualMachineConfiguration()
		configuration.platform = platform
		configuration.bootLoader = VZMacOSBootLoader()
		configuration.cpuCount = clampedCPUCount(metadata.cpuCount)
		configuration.memorySize = clampedMemorySize(metadata.memorySizeInBytes)

		let graphics = VZMacGraphicsDeviceConfiguration()
		graphics.displays = [
			VZMacGraphicsDisplayConfiguration(
				widthInPixels: metadata.displayWidthInPixels,
				heightInPixels: metadata.displayHeightInPixels,
				pixelsPerInch: metadata.pixelsPerInch)
		]
		configuration.graphicsDevices = [graphics]

		let diskAttachment = try VZDiskImageStorageDeviceAttachment(url: bundle.diskImageURL, readOnly: false)
		configuration.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: diskAttachment)]

		let network = VZVirtioNetworkDeviceConfiguration()
		network.attachment = VZNATNetworkDeviceAttachment()
		if let macAddress {
			network.macAddress = macAddress
		}
		configuration.networkDevices = [network]

		// A Mac keyboard (not a generic USB one) so the guest gets Mac-specific key events — the
		// Globe/Fn key, media keys, and correct Apple key mapping. Requires a macOS 14+ host, which the
		// deployment target guarantees.
		configuration.keyboards = [VZMacKeyboardConfiguration()]
		// Always attach a Mac trackpad — it delivers real gestures (two-finger secondary click, pinch)
		// and is what Apple's own sample uses. A virtualized macOS guest never surfaces a Trackpad pane
		// in System Settings (the host interprets the gestures and passes them in), but the gestures
		// work regardless. A USB mouse is opt-in: it adds a plain pointer and a Mouse settings pane.
		var pointingDevices: [VZPointingDeviceConfiguration] = [VZMacTrackpadConfiguration()]
		if metadata.attachMouse {
			pointingDevices.append(VZUSBScreenCoordinatePointingDeviceConfiguration())
		}
		configuration.pointingDevices = pointingDevices

		let audio = VZVirtioSoundDeviceConfiguration()
		let outputStream = VZVirtioSoundDeviceOutputStreamConfiguration()
		outputStream.sink = VZHostAudioOutputStreamSink()
		audio.streams = [outputStream]
		configuration.audioDevices = [audio]

		// Apple documents this port for Linux guests only. It works on macOS 15+ guests running a
		// third-party SPICE agent, and earlier guests fail on a VirtIO driver bug. Left off during
		// installation, when no agent can be running yet.
		if metadata.shareClipboard && !metadata.needsInstall {
			let console = VZVirtioConsoleDeviceConfiguration.spiceAgent()
			if let guestInfoChannel {
				console.ports[1] = guestInfoChannel.makePort()
			}
			configuration.consoleDevices = [console]
			if metadata.attachGuestTools, let guestTools = makeGuestToolsDisk(bundle: bundle, resuming: resuming) {
				configuration.storageDevices.append(guestTools)
			}
		}

		// Left off during installation, like the clipboard port: nothing in the installer uses it.
		if !metadata.needsInstall,
		   let sharedFolders = VZVirtioFileSystemDeviceConfiguration.sharedFolders(metadata.sharedFolders, guestOS: .macOS) {
			configuration.directorySharingDevices = [sharedFolders]
		}

		do {
			try configuration.validate()
		} catch {
			throw VMError.configurationInvalid(error.localizedDescription)
		}
		return configuration
	}

	/// The disk holding the guest agent installer, or nil if it can't be attached, which shouldn't stop
	/// the VM from booting.
	///
	/// The machine gets its own copy of the app's image, refreshed on each normal boot and kept
	/// across a suspend. A saved state restores only if every disk is the size it was when the state
	/// was saved, and the app's image changes size from one version of MokaRig to the next.
	private static func makeGuestToolsDisk(bundle: VMBundle, resuming: Bool) -> VZVirtioBlockDeviceConfiguration? {
		guard let appImageURL = Bundle.main.url(forResource: "GuestTools", withExtension: "img") else { return nil }
		let fileManager = FileManager.default
		let copyURL = bundle.guestToolsURL
		var imageURL = copyURL
		if !resuming || !fileManager.fileExists(atPath: copyURL.path) {
			do {
				try? fileManager.removeItem(at: copyURL)
				try fileManager.copyItem(at: appImageURL, to: copyURL)
			} catch {
				// Every VM can share the app's image, which Virtualization allows when read-only.
				imageURL = appImageURL
			}
		}
		guard let attachment = try? VZDiskImageStorageDeviceAttachment(url: imageURL, readOnly: true) else {
			return nil
		}
		return VZVirtioBlockDeviceConfiguration(attachment: attachment)
	}

	/// Reconstructs the Mac platform configuration from the data saved in the bundle.
	static func makePlatform(bundle: VMBundle) throws -> VZMacPlatformConfiguration {
		guard FileManager.default.fileExists(atPath: bundle.hardwareModelURL.path),
			  let hardwareModelData = try? Data(contentsOf: bundle.hardwareModelURL),
			  let hardwareModel = VZMacHardwareModel(dataRepresentation: hardwareModelData) else {
			throw VMError.missingBundleFile("HardwareModel")
		}
		guard hardwareModel.isSupported else { throw VMError.unsupportedHardwareModel }

		guard let identifierData = try? Data(contentsOf: bundle.machineIdentifierURL),
			  let machineIdentifier = VZMacMachineIdentifier(dataRepresentation: identifierData) else {
			throw VMError.missingBundleFile("MachineIdentifier")
		}

		let platform = VZMacPlatformConfiguration()
		platform.hardwareModel = hardwareModel
		platform.machineIdentifier = machineIdentifier
		platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: bundle.auxiliaryStorageURL)
		return platform
	}

	static func clampedCPUCount(_ requested: Int) -> Int {
		min(max(requested, VZVirtualMachineConfiguration.minimumAllowedCPUCount),
			VZVirtualMachineConfiguration.maximumAllowedCPUCount)
	}

	static func clampedMemorySize(_ requested: UInt64) -> UInt64 {
		min(max(requested, VZVirtualMachineConfiguration.minimumAllowedMemorySize),
			VZVirtualMachineConfiguration.maximumAllowedMemorySize)
	}
}
