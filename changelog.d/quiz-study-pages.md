### Fixed

- A long quiz history can exceed a single reply without blocking new questions, grading or review. The worker publishes a summary and serves the current round or full history through private operator reads.

### Added

- Search past answers by topic, explanation or source in the Dashboard. Filter to questions that still need practice or a grade.

### Upgrade notes

- Update the Dashboard, TUI and operator quiz worker together to read paged histories. Patchbay and downstream Add-ons see only the summary when the full observation exceeds the reply limit. Log export still requires the whole backup and receipt to fit in one reply.
