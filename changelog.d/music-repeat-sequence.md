### Changed

- Moving the loop, seeking or changing speed during playback in Music Studio reuses the parsed MIDI while the file stays byte-for-byte identical. The player releases it at the end of playback.
