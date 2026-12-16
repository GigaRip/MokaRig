// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import Dispatch
import Foundation
import IOKit
import os

/// Notices when the virtual machine this guest runs in is restored from a saved state.
///
/// A guest isn't told that it was suspended and resumed, but the virtual real-time clock sends its
/// clients a message as soon as the machine is restored, well before the corrected time arrives.
/// UTM's guest agent watches the same message for the same purpose (utmapp/UTM#7717). This is written
/// from that description and shares no code with it.
@MainActor
final class RestoreWatcher {
	private static let clockServiceClass = "AppleVirtualPlatformRTC"

	/// What the watcher has seen, for the report the agent sends the host. Whether a restore was
	/// noticed can't otherwise be told from outside the guest.
	struct Diagnostics: Sendable {
		var isWatching = false
		var messageCount = 0
		var lastMessageType: UInt32?
	}

	nonisolated static let diagnostics = OSAllocatedUnfairLock(initialState: Diagnostics())

	private let onRestore: () -> Void
	private var notificationPort: IONotificationPortRef?
	private var notification: io_object_t = 0

	/// - Parameter onRestore: Called on the main actor each time the clock sends a message.
	init(onRestore: @escaping () -> Void) {
		self.onRestore = onRestore
	}

	/// Starts watching.
	/// - Returns: False if there is no virtual clock, as on a real Mac, or it can't be watched.
	@discardableResult
	func start() -> Bool {
		guard notificationPort == nil else { return true }
		let clock = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(Self.clockServiceClass))
		guard clock != 0 else { return false }
		defer { IOObjectRelease(clock) }

		guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return false }
		IONotificationPortSetDispatchQueue(port, .global())
		let context = Unmanaged.passUnretained(self).toOpaque()
		let result = IOServiceAddInterestNotification(port, clock, kIOGeneralInterest, { context, _, messageType, _ in
			RestoreWatcher.diagnostics.withLock {
				$0.messageCount += 1
				$0.lastMessageType = messageType
			}
			guard let context else { return }
			// The address crosses to the main actor as a number, since a raw pointer isn't Sendable.
			let address = UInt(bitPattern: context)
			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					guard let context = UnsafeRawPointer(bitPattern: address) else { return }
					Unmanaged<RestoreWatcher>.fromOpaque(context).takeUnretainedValue().onRestore()
				}
			}
		}, context, &notification)
		guard result == KERN_SUCCESS else {
			IONotificationPortDestroy(port)
			return false
		}
		notificationPort = port
		Self.diagnostics.withLock { $0.isWatching = true }
		return true
	}

	/// Stops watching. The watcher must be stopped before it is released.
	func stop() {
		if notification != 0 {
			IOObjectRelease(notification)
			notification = 0
		}
		if let notificationPort {
			IONotificationPortDestroy(notificationPort)
		}
		notificationPort = nil
	}
}
