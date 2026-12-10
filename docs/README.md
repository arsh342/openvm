# openVM documentation

| Document | What it covers |
| --- | --- |
| [Architecture](architecture.md) | How the parts fit together, and how one request flows through them |
| [Guest protocol](guest-protocol.md) | OVMC: the frames and messages between the daemon and a guest agent |
| [Daemon protocol](daemon-protocol.md) | The operations `openvmctl` sends to `openvmd` |
| [VM records](vm-records.md) | The `vms.json` schema, and the Virtualization.framework APIs in use |
| [Windows guests](windows-guests.md) | What Windows guests depend on, and known faults |
| [Testing](testing.md) | Every test suite, what it proves, and how to run it |
| [Threat model](threat-model.md) | What a guest or another program could try, what stops it, and the test that proves it |
| [App notes](gui-notes.md) | How the app's windows, clipboard, file transfer and restarts behave, with what was measured |
| [Manual checks](manual-checks.md) | What needs a person at the Mac, as a checklist |
