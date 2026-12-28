### Removed

- The receipt disposition reason `runtime_exhausted` is gone from the GraphQL enum `KeeperReceiptDispositionReason`, together with the status labels `runtime_exhausted` and `runtime_attempts_exhausted`. No code path produced them. A turn that finds every runtime waiting still reports `provider_paths_waiting`.
- The metric `masc_keeper_fsm_edge_transitions_total` is gone, since its only source was that path. On `masc_keeper_agent_core_execution_errors_total` the phase `terminal_non_exhaustion` is now `turn_failed`.
