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
import Observation

/// The run state of a virtual machine instance.
enum VMRunState: Equatable {
	case stopped
	case starting
	case running
	case stopping
	case suspending
	case failed(String)
}

/// A running (or runnable) virtual machine, wrapping `VZVirtualMachine` for a single bundle.
@MainActor
@Observable
final class VMInstance {
	let listing: VMListing
	private(set) var state: VMRunState = .stopped {
		didSet {
			switch state {
			case .stopped, .failed: portForwarder.stop()
			default: break
			}
		}
	}
	private(set) var virtualMachine: VZVirtualMachine?

	/// Why the last suspend failed, for the runner window to report. The VM keeps running when a
	/// suspend fails, so this can't be carried by `state` the way a failed start is.
	var suspendFailure: String?

	/// The running VM's address, or nil while it's stopped or before it's known. On the shared
	/// network that's until the VM asks macOS for one; bridged, until the guest agent reports it.
	private(set) var guestAddress: GuestAddress?
	private var addressTask: Task<Void, Never>?

	/// What the guest agent in the running VM last reported, or nil if it hasn't reported: the VM is
	/// stopped, has no agent, or nobody is logged in to it yet.
	private(set) var guestInfo: GuestInfo?
	private var guestInfoChannel: GuestInfoChannel?

	/// Forwards the Mac's ports to the guest while the VM is up.
	let portForwarder = PortForwarder()

	private var delegate: Delegate?
	/// What the running machine was configured with, recorded so a suspend can save it.
	private var runningInfo: VMSavedState.Info?
	private let onSavedStateChange: () -> Void

	/// - Parameter onSavedStateChange: Called after the VM's saved state is written or consumed, so
	///   the library can pick up that the VM became, or stopped being, suspended.
	init(listing: VMListing, onSavedStateChange: @escaping () -> Void = {}) {
		self.listing = listing
		self.onSavedStateChange = onSavedStateChange
	}

	/// Builds the configuration, creates the VM, and starts it — resuming from the saved state if the
	/// VM is suspended.
	/// - Parameter inRecovery: Starts a macOS guest in macOS Recovery for this boot only. Ignored for
	///   a Linux guest and for a suspended VM, which resumes instead.
	func start(inRecovery: Bool = false) {
		guard canStart else { return }
		state = .starting
		do {
			let savedState = listing.bundle.loadSavedState()
			if let savedState, savedState.info == nil {
				throw VMError.resumeFailed("Its description of the saved state is missing or unreadable.")
			}
			let metadata = savedState?.info?.metadata ?? listing.metadata
			let macAddress = savedState?.info.flatMap { VZMACAddress(string: $0.macAddress) }
			let hasGuestInfoPort = metadata.guestOS == .macOS
				&& (savedState?.info.map { $0.guestInfoPort ?? false } ?? true)
			let guestInfoChannel = hasGuestInfoPort ? GuestInfoChannel() : nil
			let configuration = try makeConfiguration(metadata: metadata, macAddress: macAddress,
													  resuming: savedState != nil,
													  guestInfoChannel: guestInfoChannel)
			let machine = VZVirtualMachine(configuration: configuration)
			let delegate = Delegate(owner: self)
			machine.delegate = delegate
			self.delegate = delegate
			self.virtualMachine = machine
			runningInfo = (configuration.networkDevices.first as? VZVirtioNetworkDeviceConfiguration).map {
				VMSavedState.Info(macAddress: $0.macAddress.string, metadata: metadata,
								  guestInfoPort: hasGuestInfoPort)
			}

			self.guestInfoChannel?.stop()
			self.guestInfoChannel = guestInfoChannel
			guestInfo = nil
			guestInfoChannel?.start { [weak self] info in
				if self?.guestInfo != info { self?.guestInfo = info }
			}

			watchGuestAddress()
			portForwarder.start(listing.metadata.portForwards) { [weak self] in
				self?.guestAddress?.ipAddress
			}

			if let savedState {
				resume(machine, from: savedState)
				return
			}

			if inRecovery, metadata.guestOS == .macOS {
				let options = VZMacOSVirtualMachineStartOptions()
				options.startUpFromMacOSRecovery = true
				machine.start(options: options) { [weak self] error in
					guard let self else { return }
					self.state = error.map { .failed($0.localizedDescription) } ?? .running
				}
				return
			}

			machine.start { [weak self] result in
				guard let self else { return }
				switch result {
				case .success:
					self.state = .running
				case .failure(let error):
					self.state = .failed(error.localizedDescription)
				}
			}
		} catch {
			state = .failed(error.localizedDescription)
		}
	}

	private func resume(_ machine: VZVirtualMachine, from savedState: VMSavedState) {
		Task {
			do {
				try await machine.restoreMachineStateFrom(url: savedState.url)
				try await machine.resume()
			} catch {
				state = .failed(VMError.resumeFailed(error.localizedDescription).localizedDescription)
				return
			}
			// The guest is writing to its disk again, so the saved state no longer matches it.
			try? listing.bundle.discardSavedState()
			state = .running
			onSavedStateChange()
		}
	}

	/// Keeps `guestAddress` current for as long as the VM started by this call to `start()` is up.
	///
	/// The address is polled for because the guest asks for it some seconds after it boots, and
	/// nothing announces that it has.
	private func watchGuestAddress() {
		addressTask?.cancel()
		guestAddress = nil
		guard let runningInfo else { return }
		let macAddress = runningInfo.macAddress
		let isBridged = runningInfo.metadata.bridgedInterface != nil
		addressTask = Task { [weak self] in
			while !Task.isCancelled {
				guard let self else { return }
				switch self.state {
				case .stopped, .failed:
					self.guestAddress = nil
					self.guestInfo = nil
					return
				case .running:
					// A bridged VM's address comes from its network's DHCP server, not the Mac's, so only
					// the guest can say what it is. The Mac's ARP table would know it too, but reading
					// that needs the Local Network permission, whose prompt MokaRig avoids.
					let address = isBridged
						? self.guestInfo?.ipv4Addresses.first.map { GuestAddress(ipAddress: $0, hostName: nil) }
						: GuestAddress.lookUp(macAddress: macAddress)
					if address != self.guestAddress { self.guestAddress = address }
				default:
					break
				}
				try? await Task.sleep(for: .seconds(self.guestAddress == nil ? 2 : 10))
			}
		}
	}

	/// Saves the running VM's memory and device state into its bundle and stops it, so the next start
	/// resumes exactly where it left off. If the state can't be saved, the VM carries on running and
	/// `suspendFailure` says why.
	func suspend() {
		guard let (virtualMachine, runningInfo) = beginSuspend() else { return }
		Task { await finishSuspend(of: virtualMachine, saving: runningInfo) }
	}

	/// Suspends the VM as `suspend()` does, returning once it has stopped.
	/// - Returns: Whether the VM ended up suspended. False if it wasn't running to begin with.
	func suspendAndWait() async -> Bool {
		guard let (virtualMachine, runningInfo) = beginSuspend() else { return false }
		return await finishSuspend(of: virtualMachine, saving: runningInfo)
	}

	/// Moves a running VM into `.suspending`, or returns nil if it isn't in a state to suspend.
	private func beginSuspend() -> (VZVirtualMachine, VMSavedState.Info)? {
		guard state == .running, let runningInfo,
			  let virtualMachine, virtualMachine.state == .running else { return nil }
		state = .suspending
		return (virtualMachine, runningInfo)
	}

	private func finishSuspend(of virtualMachine: VZVirtualMachine, saving runningInfo: VMSavedState.Info) async -> Bool {
		do {
			try await virtualMachine.pause()
			try await listing.bundle.saveState(runningInfo) { url in
				try await virtualMachine.saveMachineStateTo(url: url)
			}
		} catch {
			if virtualMachine.state == .paused {
				try? await virtualMachine.resume()
			}
			state = virtualMachine.state == .running ? .running : .failed(error.localizedDescription)
			suspendFailure = VMError.suspendFailed(error.localizedDescription).localizedDescription
			return false
		}
		do {
			try await virtualMachine.stop()
			state = .stopped
		} catch {
			state = .failed(error.localizedDescription)
		}
		onSavedStateChange()
		return true
	}

	/// Asks the guest OS to shut down gracefully (like pressing the power button). The guest may
	/// ignore it; when it does stop, the `guestDidStop` delegate callback moves us to `.stopped`.
	func requestStop() {
		guard let virtualMachine, virtualMachine.state == .running else { return }
		state = .stopping
		do {
			try virtualMachine.requestStop()
		} catch {
			state = .failed(error.localizedDescription)
		}
	}

	/// Forces a power-off of the virtualized hardware (like pulling the plug).
	func forceStop() {
		// A suspend stops the VM itself once the state is saved; stopping it mid-save would leave
		// neither a running guest nor a saved one.
		guard state != .suspending else { return }
		guard let virtualMachine,
			  virtualMachine.state == .running || virtualMachine.state == .paused else { return }
		state = .stopping
		virtualMachine.stop { [weak self] error in
			guard let self else { return }
			// A forced stop reports completion here; the guest-initiated `guestDidStop` delegate
			// callback does NOT fire for it, so move to `.stopped` on success ourselves.
			if let error {
				self.state = .failed(error.localizedDescription)
			} else {
				self.state = .stopped
			}
		}
	}

	private var canStart: Bool {
		switch state {
		case .stopped, .failed: return true
		default: return false
		}
	}

	private func makeConfiguration(metadata: VMMetadata, macAddress: VZMACAddress?, resuming: Bool,
								   guestInfoChannel: GuestInfoChannel?) throws -> VZVirtualMachineConfiguration {
		switch metadata.guestOS {
		case .linux:
			return try LinuxVirtualMachineBuilder.makeConfiguration(bundle: listing.bundle, metadata: metadata,
																	macAddress: macAddress)
		case .macOS:
			return try MacVirtualMachineBuilder.makeConfiguration(bundle: listing.bundle, metadata: metadata,
																  macAddress: macAddress, resuming: resuming,
																  guestInfoChannel: guestInfoChannel)
		}
	}

	fileprivate func handleGuestStopped(error: Error?) {
		if let error {
			state = .failed(error.localizedDescription)
		} else {
			state = .stopped
		}
	}

	/// Bridges `VZVirtualMachineDelegate` callbacks back to the instance on the main actor.
	private final class Delegate: NSObject, VZVirtualMachineDelegate {
		weak var owner: VMInstance?
		init(owner: VMInstance) { self.owner = owner }

		nonisolated func guestDidStop(_ virtualMachine: VZVirtualMachine) {
			MainActor.assumeIsolated { owner?.handleGuestStopped(error: nil) }
		}

		nonisolated func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: any Error) {
			MainActor.assumeIsolated { owner?.handleGuestStopped(error: error) }
		}
	}
}
