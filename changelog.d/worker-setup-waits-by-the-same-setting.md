### Fixed

- Setup, updates and the status of the Firecracker worker on a Mac no longer
  end on fixed limits of 4 to 900 seconds. A slow machine may take as long as
  it needs, and work ends when the worker stops answering for
  `[sandbox] answer_timeout_sec`. A download ends when nothing arrives for that
  long.
- The Sandboxes page shows every running VM while one of them is starting. It
  showed none of them.
- An update whose new service keeps failing to start goes back to the old one as
  soon as the worker gives that service up. It waited 30 seconds first. A
  service that takes long to fail is given up after
  `[sandbox] answer_timeout_sec`.
