// -----------------------------------------------------------------------------
// Copyright © 2026 GigaRip LLC.
//
// Licensed under the MIT License or the Apache License, Version 2.0, at your
// option. See LICENSE-MIT and LICENSE-APACHE in the repository root.
//
// SPDX-License-Identifier: MIT OR Apache-2.0
// -----------------------------------------------------------------------------

import Foundation
import Network
import Observation

/// Listens on the Mac's loopback ports for one running virtual machine and passes each connection
/// to the guest.
@MainActor
@Observable
final class PortForwarder {
	/// Whether a forward's port on the Mac is being listened on.
	enum Status: Equatable {
		case listening
		case failed(String)
	}

	/// Each forward's status since the last `start`. A forward missing from it is still opening.
	private(set) var statuses: [PortForward.ID: Status] = [:]

	@ObservationIgnored private var listeners: [NWListener] = []
	@ObservationIgnored private var relays: [ObjectIdentifier: PortRelay] = [:]
	@ObservationIgnored private let relayQueue = DispatchQueue(label: "com.gigarip.mokarig.port-forwarding")

	/// Starts listening for every forward, replacing whatever was being forwarded before.
	/// - Parameter guestHost: Returns the guest's current address, or nil while it has none.
	///   Connections made while it has none are closed.
	func start(_ forwards: [PortForward], guestHost: @escaping () -> String?) {
		stop()
		for forward in forwards {
			guard let hostPort = NWEndpoint.Port(rawValue: UInt16(clamping: forward.hostPort)),
				  let guestPort = NWEndpoint.Port(rawValue: UInt16(clamping: forward.guestPort)) else {
				statuses[forward.id] = .failed("Not a valid port.")
				continue
			}
			let parameters = NWParameters.tcp
			// Covers both 127.0.0.1 and ::1, either of which "localhost" may resolve to.
			parameters.requiredInterfaceType = .loopback
			let listener: NWListener
			do {
				listener = try NWListener(using: parameters, on: hostPort)
			} catch {
				statuses[forward.id] = .failed(error.localizedDescription)
				continue
			}
			let id = forward.id
			listener.stateUpdateHandler = { [weak self, weak listener] state in
				MainActor.assumeIsolated {
					guard let self, let listener, self.listeners.contains(where: { $0 === listener }) else { return }
					switch state {
					case .ready:
						self.statuses[id] = .listening
					case .failed(let error), .waiting(let error):
						self.statuses[id] = .failed(Self.describe(error, port: forward.hostPort))
						// A listener left waiting takes the port whenever it frees up, which would
						// leave the status shown here out of date.
						listener.cancel()
					default:
						break
					}
				}
			}
			listener.newConnectionHandler = { [weak self] connection in
				MainActor.assumeIsolated {
					guard let self, let host = guestHost() else {
						connection.cancel()
						return
					}
					self.relay(connection, to: .hostPort(host: NWEndpoint.Host(host), port: guestPort))
				}
			}
			listeners.append(listener)
			listener.start(queue: .main)
		}
	}

	/// Stops listening and closes every connection being forwarded.
	func stop() {
		for listener in listeners { listener.cancel() }
		listeners = []
		for relay in relays.values { relay.cancel() }
		relays = [:]
		statuses = [:]
	}

	private func relay(_ connection: NWConnection, to guest: NWEndpoint) {
		let relay = PortRelay(inbound: connection, guest: guest, queue: relayQueue) { [weak self] relay in
			Task { @MainActor [weak self] in self?.relays[ObjectIdentifier(relay)] = nil }
		}
		relays[ObjectIdentifier(relay)] = relay
		relay.start()
	}

	private static func describe(_ error: NWError, port: Int) -> String {
		if case .posix(.EADDRINUSE) = error {
			return "Port \(port) on the Mac is already in use."
		}
		return error.localizedDescription
	}
}

/// One forwarded connection: the bytes arriving on each of its two ends are sent out of the other.
nonisolated private final class PortRelay: @unchecked Sendable {
	private let inbound: NWConnection
	private let outbound: NWConnection
	/// Everything below is touched only on this queue.
	private let queue: DispatchQueue
	private let onFinish: @Sendable (PortRelay) -> Void
	private var isRelaying = false
	private var isFinished = false
	private var openDirections = 2

	init(inbound: NWConnection, guest: NWEndpoint, queue: DispatchQueue,
		 onFinish: @escaping @Sendable (PortRelay) -> Void) {
		self.inbound = inbound
		let tcp = NWProtocolTCP.Options()
		tcp.connectionTimeout = 10
		tcp.noDelay = true
		self.outbound = NWConnection(to: guest, using: NWParameters(tls: nil, tcp: tcp))
		self.queue = queue
		self.onFinish = onFinish
	}

	func start() {
		inbound.stateUpdateHandler = { [weak self] state in
			switch state {
			case .failed, .cancelled: self?.finish()
			default: break
			}
		}
		outbound.stateUpdateHandler = { [weak self] state in
			guard let self else { return }
			switch state {
			case .ready:
				guard !self.isRelaying else { return }
				self.isRelaying = true
				self.pump(from: self.inbound, to: self.outbound)
				self.pump(from: self.outbound, to: self.inbound)
			// A connection the guest refuses waits to be retried, which would leave the Mac's end
			// hanging instead of refused too.
			case .waiting, .failed, .cancelled:
				self.finish()
			default:
				break
			}
		}
		inbound.start(queue: queue)
		outbound.start(queue: queue)
	}

	func cancel() {
		queue.async { self.finish() }
	}

	/// Passes along what `source` receives. The next read waits for the write to complete, so a slow
	/// reader holds its sender back instead of the data piling up in memory.
	private func pump(from source: NWConnection, to destination: NWConnection) {
		source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
			guard let self, !self.isFinished else { return }
			let ended = isComplete || error != nil
			guard let data, !data.isEmpty else {
				if ended {
					self.close(destination, afterError: error != nil)
				} else {
					self.pump(from: source, to: destination)
				}
				return
			}
			destination.send(content: data, completion: .contentProcessed { [weak self] sendError in
				guard let self, !self.isFinished else { return }
				if sendError != nil {
					self.finish()
				} else if ended {
					self.close(destination, afterError: error != nil)
				} else {
					self.pump(from: source, to: destination)
				}
			})
		}
	}

	/// Ends one direction once its source has. The other direction stays open, as a client that has
	/// finished sending its request is still owed the reply.
	private func close(_ destination: NWConnection, afterError: Bool) {
		guard !afterError else {
			finish()
			return
		}
		destination.send(content: nil, contentContext: .finalMessage, isComplete: true,
						 completion: .contentProcessed { [weak self] _ in
			guard let self else { return }
			self.openDirections -= 1
			if self.openDirections == 0 { self.finish() }
		})
	}

	private func finish() {
		guard !isFinished else { return }
		isFinished = true
		inbound.cancel()
		outbound.cancel()
		onFinish(self)
	}
}
