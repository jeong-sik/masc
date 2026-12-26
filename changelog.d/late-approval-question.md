### Fixed

- A late approval can settle a retry after a restart only if it answered
  the original timed-out question with the same tool, scope and inputs.
  A second answer to a closed question or a Slack answer missing its
  reviewer stops recovery of the damaged approval journal. The server
  preserves the file and reports the error. A delivery or acknowledgement
  still closes only its own attempt.
