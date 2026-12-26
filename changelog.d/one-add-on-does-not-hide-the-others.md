### Fixed

- `masc_lane_slice` without an instance keeps the evidence of every Add-on that
  can answer. One Add-on with too small a `[resources] max_reply_bytes`, or one
  damaged saved record, ended the whole answer with an error. What cannot be
  read is now a `coverage` line with `complete: false` and the reason. A call
  that names such an instance is still refused; for a limit that is too small,
  the refusal now says to raise it in the package's manifest.
