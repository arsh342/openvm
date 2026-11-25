# Microphone in a Linux guest (M5 spike S1, Linux part), 2026-11-25

**Question:** does Virtualization.framework's virtio-sound capture stream, fed by `VZHostAudioInputStreamSource`,
give a stock Linux guest a working microphone?

**Answer:** yes. The guest sees a capture device and records the Mac's microphone; the owner heard their own voice
played back. Two things are open: the first recording timed out for a reason not found, and recordings were not
checked for dropouts with a measurement.

## Setup

* Host: MacBook Air (`Mac16,12`), macOS 27, the built-in microphone as the default input (1 channel, 48 kHz).
* openVM: the `spike-s1-mic` branch on top of `m5-security` (not merged). `GuestLinuxISO.configuration` added a
  `VZVirtioSoundDeviceInputStreamConfiguration` with `source = VZHostAudioInputStreamSource()` beside the output
  stream. The app bundle had `NSMicrophoneUsageDescription` and the `com.apple.security.device.audio-input`
  entitlement, and was signed with the stable development identity (docs/testing.md), designated requirement
  `identifier "dev.openvm.app" and certificate leaf = H"7675ce87…"`.
* Guest: `linux-vm`, Ubuntu 26.04.1 desktop for arm64, installer removed, started by that build at 12:53 UTC.

## What was measured

| Check | Result |
| --- | --- |
| `arecord -l` | `card 0: SoundCard [VirtIO SoundCard], device 1: virtio-snd [VirtIO PCM 1]`; `/proc/asound/card0/pcm1c` is `CAPTURE`, `pcm0p` is `PLAYBACK` |
| PipeWire (`wpctl status`) | the card and one sink; **no source**. Ubuntu's Sound settings showed no input device |
| First `arecord -D plughw:0,1 -f S16_LE -r 48000 -c 1 -d 6` | started, then `read error: Connection timed out`; no audio reached the guest |
| The same command, run again later | recorded 6 s; the level meter moved (`##########  | 13%`); the owner heard their voice on playback |
| macOS permission prompt | none seen at VM start or at any recording; System Settings ▸ Privacy & Security ▸ Microphone already listed openVM, switched on |
| Orange microphone indicator | on only while the guest recorded, not while the VM ran idle |
| `aplay /usr/share/sounds/alsa/Front_Center.wav` | clear |

## Ticks on playback: the Mac's left speaker

The owner heard ticks when recordings played. The same ticks then came from the Mac's own sounds, with openVM
closed, after restarting `coreaudiod`, and after restarting the Mac; only above about 60% volume, and only from the
left speaker. Software reaches both channels of mono audio alike, so this is the left speaker's hardware, not
openVM and not the recording. Both devices ran at 48 kHz, so there was no rate mismatch.

## Open

* **Why the first recording timed out.** Permission was already on, the Mac has a microphone, and the identical
  command worked minutes later. The unified log could not be read from the session that ran the test, so what the
  framework did is not known. Inferred, not measured: the input stream needed time to start on first use, or a
  permission granted to an earlier build of openVM was being matched to this one.
* **Dropouts were not counted.** A checker that counts runs of 1 ms or more of exact zeros (`gaps.py`, in the
  session) was written but not run, because the ticks were traced to the speaker first.
* **PipeWire makes no input.** The device exists in ALSA, but Ubuntu's sound system offers no source, so desktop
  apps cannot use the microphone yet. Phase C must find out why (a WirePlumber rule, a profile, or period sizes)
  and ship the guest-side setting.
* **Latency** was not measured. Sound output measured 115 to 137 ms end to end (`linux-iso-sound-2026-11-11.md`).
* **Windows** is the other half of S1 and needs a Windows VM first.
