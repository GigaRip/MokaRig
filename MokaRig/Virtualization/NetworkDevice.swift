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

extension BridgedInterface {
	/// The Mac's interfaces a virtual machine can be bridged to right now. Empty when the app isn't
	/// signed with the `com.apple.vm.networking` entitlement.
	static var available: [BridgedInterface] {
		VZBridgedNetworkInterface.networkInterfaces.map {
			BridgedInterface(identifier: $0.identifier, displayName: $0.localizedDisplayName ?? "")
		}
	}
}

extension VZVirtioNetworkDeviceConfiguration {
	/// The guest's network device, attached to the network its metadata chooses.
	/// - Parameter macAddress: The device's MAC address, to match the one a saved state was taken
	///   with. Nil lets Virtualization pick a random one.
	/// - Throws: `VMError.bridgedInterfaceUnavailable` if the VM is bridged to an interface the Mac
	///   can't bridge now. It isn't quietly put on the shared network instead, where it would come up
	///   with a different address that nothing outside the Mac can reach.
	static func make(for metadata: VMMetadata, macAddress: VZMACAddress?) throws -> VZVirtioNetworkDeviceConfiguration {
		let device = VZVirtioNetworkDeviceConfiguration()
		if let bridged = metadata.bridgedInterface {
			guard let interface = VZBridgedNetworkInterface.networkInterfaces.first(where: { $0.identifier == bridged.identifier }) else {
				throw VMError.bridgedInterfaceUnavailable(bridged.title)
			}
			device.attachment = VZBridgedNetworkDeviceAttachment(interface: interface)
		} else {
			device.attachment = VZNATNetworkDeviceAttachment()
		}
		if let macAddress {
			device.macAddress = macAddress
		}
		return device
	}
}
