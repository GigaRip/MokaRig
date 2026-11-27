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

/// A saved point-in-time copy of a stopped virtual machine, stored inside its bundle as
/// `Snapshots/<id>/`: clones of the machine's files plus a `Snapshot.json` describing it.
struct VMSnapshot: Identifiable, Hashable, Sendable {
	/// The user-visible description of a snapshot, stored as `Snapshot.json`.
	struct Info: Codable, Hashable, Sendable {
		var name: String
		var createdAt: Date
		/// The snapshot's position in the order its machine's snapshots were taken; each new snapshot
		/// gets one more than the highest so far. Snapshots are ordered by this rather than by
		/// `createdAt`, which is wall-clock time: it can tie, and it runs backwards when the clock is
		/// set back.
		var sequence: Int
	}

	/// The snapshot's directory. Also serves as its identity.
	let url: URL
	let info: Info

	var id: URL { url }
	var name: String { info.name }
	var createdAt: Date { info.createdAt }

	static let infoFileName = "Snapshot.json"

	/// The maximum snapshot name length. Longer than a VM name's so a name that quotes another
	/// snapshot's ("Before restoring to …") fits.
	static let maxNameLength = 80

	/// The name offered for a new snapshot when the user doesn't type one.
	static func defaultName(at date: Date = Date()) -> String {
		"Snapshot \(date.formatted(date: .abbreviated, time: .shortened))"
	}
}

extension VMBundle {
	var snapshotsURL: URL { url.appendingPathComponent("Snapshots", isDirectory: true) }

	/// The bundle's snapshots, newest first. A snapshot directory without a readable `Snapshot.json`
	/// is skipped.
	func loadSnapshots() -> [VMSnapshot] {
		let directories = (try? FileManager.default.contentsOfDirectory(
			at: snapshotsURL,
			includingPropertiesForKeys: nil,
			options: .skipsHiddenFiles)) ?? []
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .custom { decoder in
			try Date(decoder.singleValueContainer().decode(String.self), strategy: Self.snapshotDateStyle)
		}
		return directories
			.compactMap { directory -> VMSnapshot? in
				let infoURL = directory.appendingPathComponent(VMSnapshot.infoFileName)
				guard let data = try? Data(contentsOf: infoURL),
					  let info = try? decoder.decode(VMSnapshot.Info.self, from: data) else { return nil }
				return VMSnapshot(url: directory, info: info)
			}
			.sorted { $0.info.sequence > $1.info.sequence }
	}

	/// Saves the machine's current files as a new snapshot.
	///
	/// Each file is an APFS copy-on-write clone, so a snapshot is near-instant and uses no extra disk
	/// until the machine diverges from it. The machine must be stopped so its disk image is captured
	/// in a consistent state.
	/// - Throws: `VMError.snapshotFailed` if a file can't be cloned.
	@discardableResult
	func takeSnapshot(named name: String, at date: Date = Date()) throws -> VMSnapshot {
		let fileManager = FileManager.default
		let nextSequence = (loadSnapshots().map(\.info.sequence).max() ?? 0) + 1
		let info = VMSnapshot.Info(name: Self.resolvedSnapshotName(name, at: date), createdAt: date,
								   sequence: nextSequence)
		let directory = snapshotsURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
		do {
			try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
			for fileName in try Self.fileNames(in: url) {
				try Self.cloneFile(at: url.appendingPathComponent(fileName),
								   to: directory.appendingPathComponent(fileName))
			}
			// Written last: `loadSnapshots` ignores a directory without it, so a snapshot that failed
			// partway never appears as restorable.
			try Self.write(info, to: directory)
		} catch {
			try? fileManager.removeItem(at: directory)
			throw VMError.snapshotFailed(error.localizedDescription)
		}
		return VMSnapshot(url: directory, info: info)
	}

	/// Replaces the machine's files with the ones saved in a snapshot, leaving the snapshot in place.
	///
	/// Everything is restored, `Config.json` and the machine identifier included, so the machine comes
	/// back exactly as it was — with the guest identity, and therefore the clone lineage, it had then.
	/// The machine must be stopped.
	/// - Throws: `VMError.snapshotFailed` if the snapshot can't be read or a file can't be replaced.
	func restore(_ snapshot: VMSnapshot) throws {
		let fileManager = FileManager.default
		let staging = snapshotsURL.appendingPathComponent(".restoring-\(UUID().uuidString)", isDirectory: true)
		defer { try? fileManager.removeItem(at: staging) }
		do {
			let savedNames = try Self.fileNames(in: snapshot.url).filter { $0 != VMSnapshot.infoFileName }
			guard savedNames.contains(configURL.lastPathComponent) else {
				throw VMError.missingBundleFile(configURL.lastPathComponent)
			}
			// Clone into a staging directory before touching the machine, so a failed clone leaves it
			// intact and all that remains is same-volume renames.
			try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
			for fileName in savedNames {
				try Self.cloneFile(at: snapshot.url.appendingPathComponent(fileName),
								   to: staging.appendingPathComponent(fileName))
			}
			// A file the machine gained after the snapshot (a Linux guest's NVRAM and machine
			// identifier are created on first boot) isn't part of the saved state.
			for fileName in try Self.fileNames(in: url) where !savedNames.contains(fileName) {
				try fileManager.removeItem(at: url.appendingPathComponent(fileName))
			}
			for fileName in savedNames {
				let source = staging.appendingPathComponent(fileName)
				let destination = url.appendingPathComponent(fileName)
				guard Darwin.rename(source.path, destination.path) == 0 else {
					throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
				}
			}
		} catch {
			throw VMError.snapshotFailed(error.localizedDescription)
		}
	}

	/// Changes a snapshot's name. An empty name gets the default for the snapshot's date.
	/// - Throws: `VMError.snapshotFailed` if the snapshot's description can't be rewritten.
	func rename(_ snapshot: VMSnapshot, to newName: String) throws {
		var info = snapshot.info
		info.name = Self.resolvedSnapshotName(newName, at: snapshot.createdAt)
		do {
			try Self.write(info, to: snapshot.url)
		} catch {
			throw VMError.snapshotFailed(error.localizedDescription)
		}
	}

	/// Permanently deletes a snapshot.
	func delete(_ snapshot: VMSnapshot) throws {
		try FileManager.default.removeItem(at: snapshot.url)
	}

	/// ISO 8601 with milliseconds.
	private static let snapshotDateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

	private static func resolvedSnapshotName(_ raw: String, at date: Date) -> String {
		let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
		return trimmed.isEmpty ? VMSnapshot.defaultName(at: date) : String(trimmed.prefix(VMSnapshot.maxNameLength))
	}

	private static func write(_ info: VMSnapshot.Info, to directory: URL) throws {
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
		encoder.dateEncodingStrategy = .custom { date, encoder in
			var container = encoder.singleValueContainer()
			try container.encode(date.formatted(snapshotDateStyle))
		}
		try encoder.encode(info).write(to: directory.appendingPathComponent(VMSnapshot.infoFileName),
									   options: .atomic)
	}

	/// The names of the regular, visible files directly inside a directory — for a bundle, the files
	/// that make up the machine (the `Snapshots` directory is skipped).
	private static func fileNames(in directory: URL) throws -> [String] {
		try FileManager.default.contentsOfDirectory(
			at: directory,
			includingPropertiesForKeys: [.isRegularFileKey],
			options: .skipsHiddenFiles)
			.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
			.map(\.lastPathComponent)
	}

	/// Copies a file as an APFS copy-on-write clone, falling back to a byte copy where cloning isn't
	/// available. The destination must not exist.
	private static func cloneFile(at source: URL, to destination: URL) throws {
		guard copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_CLONE)) == 0 else {
			throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
		}
	}
}
