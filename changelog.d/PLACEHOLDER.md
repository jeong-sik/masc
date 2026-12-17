### Fixed

- Linux release builds compile again: the pinned Eio fork's `eio_linux` now keeps the `uring < 2.14.0` bound that the released `eio_linux` 1.3 carries, so a fresh build no longer picks `uring` 2.15 and fails in `sched.ml`.
