// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import Foundation

/// Sizes and formats virtual disks.
///
/// Disk sizes are decimal (1 GB is 1,000,000,000 bytes), as in Finder, Disk Utility, and the disk
/// utilities of Linux desktops, so a disk shows the same size here as it does there. Memory is
/// binary throughout the app, as macOS reports it.
nonisolated enum DiskSize {
	static let bytesPerGigabyte: UInt64 = 1_000_000_000

	/// A size given in whole GB, as offered when choosing one: "256 GB", "1 TB".
	static func description(gigabytes: Int) -> String {
		gigabytes >= 1000 && gigabytes.isMultiple(of: 1000) ? "\(gigabytes / 1000) TB" : "\(gigabytes) GB"
	}

	/// A size in bytes: "256 GB", "17.3 GB", "1.1 TB". Sizes of 100 GB and up are rounded to a whole
	/// number, as a disk whose size isn't a round one would otherwise read "274.9 GB".
	static func description(bytes: UInt64) -> String {
		let gigabytes = Double(bytes) / Double(bytesPerGigabyte)
		if gigabytes >= 999.5 {
			return "\(trimmed(gigabytes / 1000)) TB"
		}
		return gigabytes >= 100 ? String(format: "%.0f GB", gigabytes) : "\(trimmed(gigabytes)) GB"
	}

	private static func trimmed(_ value: Double) -> String {
		let rounded = (value * 10).rounded() / 10
		return rounded == rounded.rounded() ? String(format: "%.0f", rounded) : String(format: "%.1f", rounded)
	}
}

extension VMBundle {
	/// The disk's size as the guest sees it, or a dash if it can't be read.
	var diskSizeDescription: String {
		diskImageSizeInBytes.map(DiskSize.description(bytes:)) ?? "—"
	}

	/// The disk's size followed by how much room it takes on the Mac, which is far less: a disk image
	/// only occupies the parts the guest has written to.
	var diskSizeAndUsageDescription: String {
		guard let allocated = diskImageAllocatedBytes, diskImageSizeInBytes != nil else { return diskSizeDescription }
		// A new disk occupies a few kilobytes, which would round to a misleading "0 GB".
		let used = allocated < DiskSize.bytesPerGigabyte / 10 ? "less than 0.1 GB" : DiskSize.description(bytes: allocated)
		return "\(diskSizeDescription) (\(used) used on this Mac)"
	}
}
