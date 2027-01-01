# Listen to an audio input

In the arrangement editor, use `:inputs` to discover audio input and monitor output
UIDs. Select `:input AUDIO_INPUT_UID`, then `:monitor AUDIO_OUTPUT_UID` to listen
through that output. `:monitor off` stops it. Monitoring can run while backing is
stopped or playing; it does not add a take or create recording files.

`:record` transfers input ownership after the standalone monitor closes. The
recorder opens its selected output inside the same AVAudioEngine that captures
WAV, so an additional input reader is unnecessary. After finalization/import,
standalone monitoring resumes. These close/open transitions can have a gap.
Changing the monitor output first finalizes a recording; changing the input during
recording selects the next input, leaving the admitted recording unchanged.
Closing the view waits for recording and monitor children to close.

The native owner acknowledges active monitoring once, after engine start and
route validation. The editor checks the selected input and output, capture
format and timing. A monitored recording keeps the same acknowledgement in
the final event and in `session.json`.

- On macOS, `monitoring.latency` has `kind: device-reported` and
  `source: coreaudio`. The editor shows the sum of the input and output
  presentation latencies reported by CoreAudio.
- On Linux, `monitoring.buffers` has `kind: alsa`. The editor divides
  `inputPeriodFrames` by the capture `sampleRate` and `outputBufferFrames` by
  `outputSampleRate`. It shows the input period and output buffer duration
  separately. Neither size measures the [ALSA delay](https://www.alsa-project.org/alsa-doc/alsa-lib/group___p_c_m.html).

These values leave recorded timestamps and project placement unchanged.
Update the editor and native program together. Older Linux programs also
labelled their buffer sizes as device reports. The editor refuses ambiguous
live reports. Existing takes remain readable.

On macOS, different input/output devices use a process-private, nonpersistent CoreAudio
[Aggregate Device](https://support.apple.com/en-ie/HT202000). The selected output
supplies its clock; input drift correction is enabled. Channel maps select only
the requested input and output device channels. System defaults are untouched.
The owner validates engine identity, channel maps and device availability, and
destroys its private route on stop or failed start. A removed/changed route stops
monitoring with an error; the editor does not silently choose another output.

Linux has no aggregate devices. There the monitor measures both devices for half
a second, then plays, and reads the input up to 0.5 % faster or slower to follow
the clock of the output.

When the input or output has more than two channels, input channel N plays on
output channel N. Input channels beyond the output's channel count are not heard.
Mono and stereo inputs on mono or stereo outputs keep the system mixer's mapping.

Use the intended monitor output for your instrument/interface. An audio interface
may also provide hardware direct monitoring; choose the route appropriate to your
setup to avoid hearing both paths. Software monitoring here is audio only.
MIDI input-to-instrument routing, measured roundtrip calibration/compensation,
count-in and gapless punch-in/out remain separate unfinished parts of the active
sequencer goal. See [Ableton's monitoring guide](https://help.ableton.com/hc/en-us/articles/360006569179-Monitoring-in-Ableton-Live-FAQ)
for the distinction between software and interface direct monitoring.
