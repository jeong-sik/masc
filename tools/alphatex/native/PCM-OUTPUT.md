# Device-clocked live PCM output

`music-pcm-output [--output DEVICE_UID]` is the macOS15+/Swift6 output layer for
continuous synthesis. It pins the selected CoreAudio device without changing
the system default. Without an explicit UID, it resolves the default once and
then retains that identity. A removed/changed route fails; it does not switch
devices. The node consumes stereo Float32 audio at the output's actual sample
rate. The main mixer performs the selected device's channel conversion.

Startup emits NDJSON:

```json
{"kind":"ready","schemaVersion":3,"device":{"id":"UID","name":"Output"},"sampleRate":48000,"blockFrames":512,"prefillFrames":1024}
{"kind":"need","id":"1","frames":512,"startFrame":"0"}
```

The hardware buffer frame size determines each block. Two blocks prefill the
queue before starting the engine, providing double buffering. Queue storage
also accommodates the audio unit's maximum render quantum. The producer sends:

```json
{"kind":"block","id":"1","pcm":"base64 interleaved left/right little-endian Float32 bytes"}
```

The exact requested ID, canonical base64, complete stereo block and finite
samples are required. The control thread validates the entire block before
publishing it. IDs and cumulative frame positions are decimal strings, avoiding
JSON lifetime integer precision loss. The native UInt64 bound remains explicit.

One `AVAudioSourceNode` callback reads preallocated storage. It does no synthesis,
IPC, logging, allocation or locking. Single-producer/single-consumer release/acquire
indices publish/retire the samples. A dispatch data notification wakes the main
control lifecycle after consumption. That lifecycle requests the next block only
when capacity is available, with at most one outstanding demand. The output
device drives consumption; no JavaScript timer approximates its clock.

After prefill, `{"kind":"playing"}` confirms engine startup. Underrun fills
the missing callback frames with silence, records the fault and stops on the
control lifecycle with an explicit error. It does not silently stretch late
audio or accumulate an unbounded queue. Device UID, liveness, sample rate,
channel count, hardware quantum and engine state remain pinned and checked.
Configuration notifications and property listeners terminate a changed route.
Full hardware validation runs at startup, after engine start, on those
notifications (including UID changes) and after retiring audio at normal stop.
The final stop acknowledgement retains that device validation. Per-block demand
and receipt check engine state and atomic render faults without synchronous
CoreAudio device-property queries.

After the first successful callback with a valid nonzero host timestamp, the
control thread emits one source-render clock observation:

```json
{"kind":"clock","schemaVersion":1,"device":{"id":"UID","name":"Output"},"sampleRate":48000,"clock":{"kind":"mach-host-time","numer":125,"denom":3},"anchor":{"frame":"0","hostTime":"9007199254740997"}}
```

The example shows Darwin host ticks. Linux emits
`{"kind":"linux-monotonic","numer":1,"denom":1}` for ALSA frame anchors,
MIDI, and recording timestamps. The timestamps are local to the running
host. A clock kind alone cannot establish that two files were captured on
the same machine or during the same boot.

Older Linux recordings labeled their nanoseconds as `mach-host-time`.
Read those files using their stored units. Do not infer a platform from a
1:1 ratio or join an old clock to a new live Linux anchor. Upgrade the
native programs and the JS reader together.

The values above are illustrative. `anchor.frame` is the consumed PCM offset at
the start of that callback; an earlier callback without a valid host timestamp
can make it nonzero. `anchor.hostTime` comes from the callback's `AudioTimeStamp`,
not engine startup or IPC arrival. A single audio-thread writer publishes an
immutable atomic pair with release/acquire ordering; only the control lifecycle
serializes it. Invalid/zero timestamps never become invented anchors.
If stop overtakes the callback's control notification, retirement flushes the
already-published pair after stopping the engine, provided playing was acknowledged.

`openPcmOutput.clock` resolves that observation; it rejects on failure or closure
without one. Clock availability is separate from playing and normal completion.
The owner rejects duplicate clocks, another device/rate, invalid timebases and
frame positions outside admitted PCM. Diagnostics retain a detached clock after
retirement. The monitor worker relays the observation and exposes its own clock
promise without adding per-block terminal traffic.

`nominalMidiFrame(hostTime, midiClock, renderClock)` preserves large host ticks
and returns a signed exact frame fraction at the declared nominal sample rate.
Pre-anchor packets are not clamped, and sub-frame positions are not rounded.
The input/output Mach timebases must agree. This is the basis for timed MIDI
recording; it does not measure physical I/O latency or compensate indefinite
hardware rate drift. Original packet timestamps remain authoritative.

`{"kind":"stop"}` retires the queue and stops the engine immediately. This is
live monitoring: queued future audio is discarded, rather than played after
stop. A final `stopped` event reports boolean `success`, and `admittedFrames`,
`renderedFrames`, `discardedFrames`, and `underrunFrames` as decimal strings.
Its `fault` is `none`, `underrun` or `render-format`; `faultFrames` is the size of
the first failed render callback (zero without a render fault). First-fault
identity is retained even if a later callback has a different failure.
`demand` retains decimal-string `completedBlocks`, `playingBlocks`,
`lastResponseNanoseconds`, `maxResponseNanoseconds`,
`maxPlayingResponseNanoseconds`, and nullable `pendingNanoseconds`.
Response durations use the native monotonic clock, from demand emission through
validated block admission; the playing maximum excludes startup prefill.
Pending duration is the age of an unanswered request at teardown. These include
IPC, producer and control scheduling delay; they are not isolated VST CPU time,
hardware presentation latency or proof of a particular stall cause.
Rendered means consumed by the source callback; it does not prove physical
speaker output or measure presentation latency. At a clean stop, rendered plus
discarded equals admitted, and underrun is zero. EOF without stop, signals,
bad input, route loss and underrun fail with a nonzero exit. Engine, listeners
and notification sources are retired before the final receipt.

`openPcmOutput` in `pcm-output.mjs` owns the native child and one asynchronous
`provideBlock({id,startFrame,frames,sampleRate,signal})` operation per demand. The
producer returns a Buffer. Ready metadata is copied so observer mutation cannot
retarget validation. Stop aborts the producer and discards late PCM. Failure
normalizes any cancellation reason while retaining its cause. Completion joins
both actual process closure and producer settlement, even when the producer
finishes after native closure. A successful final reply alone is insufficient.
Producers must observe their signal or otherwise settle their owned work.
The JS owner still consumes and validates the final receipt after an `error`;
failure remains failure. `diagnostics()` returns a detached snapshot of selected
device/format, sent frames, first native error, validated final counters, protocol
receipt errors and native/producer settlement. A failed native receipt can admit
fewer frames than the JS sent before failure, but rendered plus discarded must
equal native admitted. No valid receipt means `final: null`, never invented
success. Protocol-v3 readiness must match the companion shipped in the same
immutable runtime.

The immutable alphaTex installer fingerprints both native sources and the JS
owner and builds the companion separately from Dune. Live VST callers combine
this layer with `openVstStream`, using the requested device sample rate.
`openStepInput` shares one source with step editing and monitoring; the piano roll
exports the active/last monitor report with `:step-diagnostics PATH`, without
overwriting a file or exporting captured vendor preset bytes.

Checks: compile/run `AudioFailure.swift` and `PcmRing.swift` with `test-pcm-ring.swift` for wrap, overflow,
finite transaction validation, underrun, concurrent stereo ordering and retirement.
`test/pcm-output.test.mjs` checks actual child protocol/producer ownership. Native
device and continuous VST probes are recorded separately from these checks.

Reference: [Apple AVAudioSourceNode callback contract](https://developer.apple.com/documentation/avfaudio/avaudiosourcenode/init(renderblock:)).

Timestamp references: [source render callback HAL time](https://developer.apple.com/documentation/avfaudio/avaudiosourcenoderenderblock), [timestamp validity flags](https://developer.apple.com/documentation/coreaudiotypes/audiotimestampflags), [host-clock representations](https://developer.apple.com/documentation/avfaudio/avaudiotime).
