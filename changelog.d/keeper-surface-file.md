### Added

- `keeper_surface_read` can read a past upload with `mode="file"`. In Slack
  the message must be from the verified principal. In Discord it must be
  from the requesting user in the current channel. Other authors' files
  return metadata only. Images, documents and audio use the existing
  readers. Video results identify the stored reference.
