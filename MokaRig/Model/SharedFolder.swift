// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import Foundation

/// A folder on the Mac that a virtual machine can read and, unless it's read-only, write.
struct SharedFolder: Codable, Hashable, Identifiable, Sendable {
	/// The folder's path on the Mac.
	var path: String
	var readOnly: Bool

	var id: String { path }
	var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

	/// Whether the folder is currently present on the Mac. A missing folder is left out of the share
	/// rather than keeping the virtual machine from starting.
	var exists: Bool {
		var isDirectory: ObjCBool = false
		return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
	}

	/// The name of the share as a Linux guest mounts it: `mount -t virtiofs <tag> <mount point>`.
	static let linuxMountTag = "mokarig"

	/// Where a macOS guest shows the shared folders.
	static let macGuestLocation = "/Volumes/My Shared Files"

	/// The name each folder appears under in the guest, in the same order as `folders`.
	///
	/// Every folder is a subdirectory of one share, so the names must be unique: a folder whose name
	/// is already taken gets a numeric suffix.
	/// - Parameter canonicalize: Maps a folder's name to one the share accepts.
	static func guestNames(for folders: [SharedFolder], canonicalize: (String) -> String = { $0 }) -> [String] {
		var taken: Set<String> = []
		return folders.map { folder in
			let lastComponent = folder.url.lastPathComponent
			let base = canonicalize(lastComponent.isEmpty || lastComponent == "/" ? "Shared" : lastComponent)
			var candidate = base
			var index = 2
			while taken.contains(candidate.lowercased()) {
				candidate = "\(base) \(index)"
				index += 1
			}
			taken.insert(candidate.lowercased())
			return candidate
		}
	}
}
