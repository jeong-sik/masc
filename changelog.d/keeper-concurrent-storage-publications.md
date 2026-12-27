### Fixed

- Two Keepers on the same server can send files to different folders of
  a shared drive at the same time. Transfers to registered local drives
  in one workspace wait their turn before checking the shared recovery
  records. A private folder moved during the wait receives no file.
  Different files sent to the same name still cannot overwrite each other.
