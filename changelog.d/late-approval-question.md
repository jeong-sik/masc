### Fixed

- A late approval can settle a retry after a restart only if it answered
  the original timed-out question in time with the same tool, scope and inputs.
  The retry has its own time limit starting when the answer arrived.
  A time mismatch closes just that question without granting a retry.
  A second answer to a closed question or a Slack answer missing its
  reviewer stops recovery of the damaged approval journal. The server
  preserves the file and reports the error. A delivery or acknowledgement
  still closes only its own attempt.
