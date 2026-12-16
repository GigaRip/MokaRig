// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import Foundation
import Observation

/// A shared registry of live VM instances so the detail view and the runner window
/// observe the same run state for a given virtual machine.
@MainActor
@Observable
final class VMRunner {
	private(set) var instances: [VMBundle.ID: VMInstance] = [:]

	/// Called after any VM's saved state is written or consumed. Set by the app to rescan the library.
	var onSavedStateChange: () -> Void = {}

	/// The live instance for a VM, if one has been created.
	func liveInstance(for id: VMBundle.ID) -> VMInstance? {
		instances[id]
	}

	/// Returns the instance for a listing, creating (but not starting) one if needed.
	/// Call from actions or lifecycle callbacks, not during view body evaluation.
	@discardableResult
	func makeInstance(for listing: VMListing) -> VMInstance {
		if let existing = instances[listing.id] { return existing }
		let instance = VMInstance(listing: listing) { [weak self] in self?.onSavedStateChange() }
		instances[listing.id] = instance
		return instance
	}

	/// Creates the instance if needed and starts the VM.
	/// - Parameter inRecovery: Starts a macOS guest in macOS Recovery for this boot only.
	func start(_ listing: VMListing, inRecovery: Bool = false) {
		makeInstance(for: listing).start(inRecovery: inRecovery)
	}

	/// Asks the guest to shut down gracefully, if it has a live instance.
	func requestStop(_ id: VMBundle.ID) {
		instances[id]?.requestStop()
	}

	/// Saves the VM's running state and stops it, if it has a live instance.
	func suspend(_ id: VMBundle.ID) {
		instances[id]?.suspend()
	}

	/// Forces the VM to power off, if it has a live instance.
	func forceStop(_ id: VMBundle.ID) {
		instances[id]?.forceStop()
	}

	/// The VMs that are doing anything other than sitting stopped or failed.
	var activeInstances: [VMInstance] {
		instances.values.filter { isActive($0.listing.id) }
	}

	/// Suspends every active VM, for quitting without losing what the guests are doing.
	/// - Returns: Whether every one of them ended up suspended.
	func suspendAll() async -> Bool {
		var allSuspended = true
		for instance in activeInstances {
			// A VM that is still booting or resuming can't be saved until it's up.
			while instance.state == .starting {
				try? await Task.sleep(for: .milliseconds(100))
			}
			switch instance.state {
			case .running:
				if await !instance.suspendAndWait() { allSuspended = false }
			case .suspending:
				while instance.state == .suspending {
					try? await Task.sleep(for: .milliseconds(100))
				}
				if instance.state != .stopped { allSuspended = false }
			case .stopped:
				break
			default:
				allSuspended = false
			}
		}
		return allSuspended
	}

	/// Drops the instance for a VM, e.g. after its bundle is renamed to a new identity.
	func forget(_ id: VMBundle.ID) {
		instances[id] = nil
	}

	/// Whether the VM is doing anything other than sitting stopped or failed.
	func isActive(_ id: VMBundle.ID) -> Bool {
		switch instances[id]?.state {
		case .none, .stopped, .failed: return false
		default: return true
		}
	}
}
