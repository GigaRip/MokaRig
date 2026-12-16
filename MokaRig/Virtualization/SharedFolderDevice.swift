// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import Virtualization

extension SharedFolder {
	/// The name each folder appears under in the guest, adjusted to what a multiple-directory share
	/// accepts as a name.
	static func canonicalGuestNames(for folders: [SharedFolder]) -> [String] {
		guestNames(for: folders) { VZMultipleDirectoryShare.canonicalizedName(from: $0) ?? "Shared" }
	}
}

extension VZVirtioFileSystemDeviceConfiguration {
	/// A file system device sharing a VM's folders with its guest, each as a subdirectory of one
	/// share, or nil when none of the folders is present on the Mac.
	///
	/// A macOS guest (macOS 13 or later) mounts the share by itself at `SharedFolder.macGuestLocation`.
	/// A Linux guest mounts it by hand with the tag `SharedFolder.linuxMountTag`.
	static func sharedFolders(_ folders: [SharedFolder], guestOS: GuestOS) -> VZVirtioFileSystemDeviceConfiguration? {
		let names = SharedFolder.canonicalGuestNames(for: folders)
		var directories: [String: VZSharedDirectory] = [:]
		for (folder, name) in zip(folders, names) where folder.exists {
			directories[name] = VZSharedDirectory(url: folder.url, readOnly: folder.readOnly)
		}
		guard !directories.isEmpty else { return nil }

		let tag: String
		switch guestOS {
		case .linux: tag = SharedFolder.linuxMountTag
		case .macOS: tag = VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag
		}
		let device = VZVirtioFileSystemDeviceConfiguration(tag: tag)
		device.share = VZMultipleDirectoryShare(directories: directories)
		return device
	}
}
