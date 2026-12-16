// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import AppKit

/// Asks what to do with running virtual machines before the app quits, since quitting powers them
/// off.
final class AppDelegate: NSObject, NSApplicationDelegate {
	/// The registry of live VMs, set by the app at launch. The delegate is created by SwiftUI, so it
	/// can't be handed one through an initializer.
	static var runner: VMRunner?

	func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
		guard let runner = Self.runner else { return .terminateNow }
		let active = runner.activeInstances
		guard !active.isEmpty else { return .terminateNow }

		let alert = NSAlert()
		alert.messageText = active.count == 1
			? "“\(active[0].listing.name)” is still running."
			: "\(active.count) virtual machines are still running."
		alert.informativeText = "Quitting MokaRig stops \(active.count == 1 ? "it" : "them"). Suspend to pick up where you left off, or force a power off, which may lose unsaved work in the guest."
		alert.addButton(withTitle: "Suspend and Quit")
		alert.addButton(withTitle: "Cancel")
		alert.addButton(withTitle: "Force Stop and Quit").hasDestructiveAction = true

		switch alert.runModal() {
		case .alertFirstButtonReturn:
			Task {
				// A VM that couldn't be suspended is still running and its window says why, so the
				// quit is called off rather than powering it off.
				sender.reply(toApplicationShouldTerminate: await runner.suspendAll())
			}
			return .terminateLater
		case .alertThirdButtonReturn:
			return .terminateNow
		default:
			return .terminateCancel
		}
	}
}
