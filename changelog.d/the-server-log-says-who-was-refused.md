### Added

- Authentication gates log credential refusals with a fixed route label, HTTP status and error category. Resource-specific denials after the gate, such as attachment or queued-message ownership checks, are outside this log. Unsuccessful GitHub and Google sign-ins with an active login transaction also leave a classified entry.
