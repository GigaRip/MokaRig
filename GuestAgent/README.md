# MokaRig Guest Agent

Runs inside a macOS guest and shares its clipboard with the host. It is the guest half of the
Share Clipboard setting, which attaches a SPICE agent port to the VM. The agent speaks the SPICE
agent protocol over that port, so it does what `spice-vdagent` and `spice-vdagentd` do on Linux.

It also tells the host the guest's host name. A macOS guest asks for its network address under a
shortened name, so the host can't learn the real one any other way without a local network lookup,
and that makes macOS prompt the user. MokaRig shows the name in a running VM's network details.

A Mac announces its name only while it has something to share. Until a sharing service such as
Remote Login is turned on in the guest, the name the agent reports is correct but doesn't resolve,
from the host or from the guest itself.

It reports the guest's IPv4 addresses as well, leaving out loopback and link-local ones. A VM
bridged to one of the host's network interfaces gets its address from that network's DHCP server,
not the host's, so the agent's report is the only way MokaRig learns it without reading the host's
ARP table, which also needs the local network permission.

## Design

- **One process, no root daemon.** Serial device nodes are world-accessible on macOS, so a per-user
	LaunchAgent can open the port directly.
- **Only the console user is connected.** One agent runs per logged-in user, and each holds the port
	only while its session is active. A background user's clipboard never reaches the host.
- **Guest contents are read only on request.** A copy in the guest sends the host a list of formats,
	taken from pasteboard type names. Contents are read when the host pastes.
- **Host contents are fetched on copy.** The agent requests the data as soon as the host offers it,
	so everything copied on the host enters the guest even if it's never pasted. A lazy pasteboard
	provider would avoid that, but it runs on the main thread and would have to block it on the port.
- **The host name travels on a port of its own.** Virtualization owns the host end of the SPICE port,
	so MokaRig never sees what crosses it. MokaRig adds a second port, `mokarig.guest-info`,
	and the agent writes one line of JSON to it every ten seconds. Each report opens the port, writes,
	and closes it, so nothing is left open to go stale across a suspend and resume.
- **Private items stay in the guest.** Pasteboard items marked with the nspasteboard.org concealed or
	transient types are never offered.

Text, PNG, and TIFF are supported in both directions. TIFF-only guest content is also offered as PNG.
Files are not supported.

The protocol constants come from `vd_agent.h` in spice-protocol. No code is taken from the GPL
`vd_agent` or from `tart-guest-agent`.

## Build and test

```bash
swift test
```

```bash
Packaging/build-pkg.sh 0.1.0
```

The second command writes `.build/pkg/MokaRigGuestAgent-0.1.0.pkg`. Without signing identities the
package is ad-hoc signed, which is enough for testing. `build-pkg.sh` documents the signing variables.

`Packaging/build-guest-tools.sh` wraps that package in `GuestTools.img`, a raw APFS disk image. The
MokaRig app target runs it through a build phase and ships the image in its resources.

`Tests/EndToEnd/fake-host.py` plays the host against a built binary over a pseudo-terminal, using a
named pasteboard. It is written independently of the Swift code, so it also checks the wire format:

```bash
python3 Tests/EndToEnd/fake-host.py "$(swift build -c release --show-bin-path)/mokarig-guest-agent"
```

Pseudo-terminals ignore `TIOCEXCL`, so exclusive port access can't be covered by these tests. It needs
a real serial node or a guest.

## Install in a guest

Requires macOS 15 or later in the guest, with Share Clipboard turned on for the VM. MokaRig attaches
the MokaRig Guest Tools disk to the VM at startup. In the guest, open that disk in Finder and
double-click Install MokaRig Guest Agent. From a terminal, the same install is:

```bash
sudo installer -pkg "/Volumes/MokaRig Guest Tools/Install MokaRig Guest Agent.pkg" -target /
```

The agent starts immediately. macOS may report a new background item, and it may ask for permission
the first time the host pastes guest contents.

Once the agent is installed, turn off Attach Guest Tools in the VM's configuration to remove the disk.
Each VM attaches its own read-only copy of the image, so running VMs can't affect each other through it.

## Troubleshooting

Watch the agent's log in the guest:

```bash
log stream --level info --predicate 'subsystem == "com.gigarip.mokarig.guest-agent"'
```

"Can't open /dev/tty.com.redhat.spice.0" means the port isn't there, so check that Share Clipboard is
on and the VM has restarted since it was turned on. The agent retries every five seconds.

The agent's reports reach MokaRig only while someone is logged in to the guest, because the agent
runs per user. MokaRig writes each changed report to the host's log, under the subsystem
`com.gigarip.mokarig` and the category `guest-info`. "/dev/tty.mokarig.guest-info" is absent in a
guest resumed from a state saved by MokaRig 0.3.2 or earlier, until the guest is next restarted.

## Uninstall

Run these in the guest:

```bash
launchctl bootout "gui/$(id -u)/com.gigarip.mokarig.guest-agent"
```

```bash
sudo rm "/Library/LaunchAgents/com.gigarip.mokarig.guest-agent.plist"
```

```bash
sudo rm -rf "/Library/Application Support/MokaRig/MokaRig Guest Agent.app"
```

```bash
sudo pkgutil --forget com.gigarip.mokarig.guest-agent
```

## Known limits

- **Suspend and resume.** Clipboard sharing can stop when a suspended VM resumes, and comes back
	when the guest restarts. Virtualization.framework doesn't restore the SPICE port's open state, so
	the host drops what the guest writes (utmapp/UTM#7717). UTM's agent, a root daemon, reopens the
	port when the virtual clock (`AppleVirtualPlatformRTC`) sends its restore message. This agent
	watches for the same message, but as a per-user agent it has never received one: its reports
	show `clockMessageCount` still at 0 after a resume. The clipboard nonetheless survived four
	resumes in a row with the watcher in place, after failing three times without it, and that is
	unexplained. Restarting the agent after the clipboard has stopped doesn't revive it. From the
	host, detaching and reattaching the port's attachment doesn't either, and giving the port a new
	`VZSpiceAgentPortAttachment` crashes inside the framework (macOS 27.2).
