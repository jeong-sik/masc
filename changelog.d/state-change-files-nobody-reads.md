### Removed

- The files that kept every turn state change, finished turn and turn decision
  of each Keeper (`.masc/transition-audit/` and `.masc/decision_audit/`). No
  screen, route or command read them, apart from a Keeper's status right after a
  restart, which seldom found a row there. The status still shows the changes
  since the server started. To keep every change in one file, start the server
  with `MASC_KEEPER_TRANSITION_LOG` set to its path. The folders an earlier
  version left are not pruned any more, and you can delete them.
- The metrics `masc_keeper_transition_audit_queue_depth` and
  `masc_keeper_decision_audit_ring_overflows_total`, and the sizes that
  `masc_store_bytes` and `masc_store_files` gave for `transition-audit`.
