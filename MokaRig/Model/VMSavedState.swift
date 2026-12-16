// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import Darwin
import Foundation

/// The state of a suspended virtual machine, stored in its bundle as `SavedState` (the machine's
/// memory and device state, written by Virtualization) and `SavedState.json` (what it was running
/// with).
struct VMSavedState: Sendable {
	/// What a suspended machine was running with. Virtualization restores a saved state only into a
	/// machine configured exactly as the one that saved it, so resuming rebuilds from this rather than
	/// from `Config.json`, which may have changed since.
	struct Info: Codable, Sendable {
		/// The network device's MAC address. Virtualization picks a random one for each new
		/// configuration, and a saved state doesn't restore under a different one.
		var macAddress: String
		var metadata: VMMetadata
		/// Whether a macOS machine had the port the guest agent reports on. Nil in a state saved
		/// before MokaRig had that port, which restores only into a machine without it.
		var guestInfoPort: Bool?
	}

	/// The file holding the machine's memory and device state.
	let url: URL
	/// Nil when `SavedState.json` is missing or unreadable, in which case the state can't be restored.
	let info: Info?
}

extension VMBundle {
	var savedStateURL: URL { url.appendingPathComponent("SavedState") }
	var savedStateInfoURL: URL { url.appendingPathComponent("SavedState.json") }
	/// The machine's own copy of the guest tools disk. Hidden, so snapshots leave it out.
	var guestToolsURL: URL { url.appendingPathComponent(".GuestTools.img") }

	/// Whether the machine is suspended: stopped, with its running state saved to resume from.
	var hasSavedState: Bool {
		FileManager.default.fileExists(atPath: savedStateURL.path)
	}

	/// The machine's saved state, or nil if it isn't suspended.
	func loadSavedState() -> VMSavedState? {
		guard hasSavedState else { return nil }
		let info = (try? Data(contentsOf: savedStateInfoURL))
			.flatMap { try? JSONDecoder().decode(VMSavedState.Info.self, from: $0) }
		return VMSavedState(url: savedStateURL, info: info)
	}

	/// Saves a paused machine's state into the bundle.
	/// - Parameters:
	///   - info: What the machine is running with.
	///   - write: Writes the machine's memory and device state to the URL it's given.
	func saveState(_ info: VMSavedState.Info, writingWith write: (URL) async throws -> Void) async throws {
		let fileManager = FileManager.default
		// Written under a hidden name and renamed once complete, so an interrupted save never leaves
		// a `SavedState` that looks resumable.
		let partialURL = url.appendingPathComponent(".SavedState.saving")
		try? fileManager.removeItem(at: partialURL)
		do {
			try await write(partialURL)
			let encoder = JSONEncoder()
			encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
			try encoder.encode(info).write(to: savedStateInfoURL, options: .atomic)
			guard Darwin.rename(partialURL.path, savedStateURL.path) == 0 else {
				throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
			}
		} catch {
			try? fileManager.removeItem(at: partialURL)
			try? fileManager.removeItem(at: savedStateInfoURL)
			throw error
		}
	}

	/// Deletes the saved state, if any, so the machine next starts with a normal boot.
	func discardSavedState() throws {
		let fileManager = FileManager.default
		for fileURL in [savedStateURL, savedStateInfoURL] where fileManager.fileExists(atPath: fileURL.path) {
			try fileManager.removeItem(at: fileURL)
		}
	}
}
