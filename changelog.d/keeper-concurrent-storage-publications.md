### Fixed

- Two Keepers on the same server can send files to different folders of
  a shared drive at the same time. A transfer waits for the previous one
  to finish before checking its recovery records. Different files sent
  to the same name still cannot overwrite each other.
