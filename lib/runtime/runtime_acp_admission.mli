(** Admission to the selected ACP model, after authorizing its host. *)

val reset_in :
  now:float ->
  usage:Runtime_provider_usage_window.scope_state ->
  Runtime_candidate_backpressure.candidate ->
  float option
(** Evaluate one captured usage reading, for a response that displays
    multiple candidates of the same scope. *)

val reset_at :
  now:float ->
  scope:Runtime_quota_window.scope ->
  Runtime_candidate_backpressure.candidate ->
  float option
(** The active reset stated for this candidate's model. No store lookup
    for candidates without a model pool. *)

val check_quota :
  now:float ->
  Runtime_instance.t ->
  (unit, Agent_core.Error.t) result
(** Use the materialized binding's model, host and quota scope together.
    Consult the last structured usage snapshot for that scope. A stated
    reset still ahead limits this candidate only. This does not start the
    host, read an account, inspect model text or mark an account exhausted.
    A wait is [Provider_paths_waiting] with the absolute reset. It is
    already accounted for by the report and adds no rate observation.
    Without a known model, group and active reset the call proceeds. *)
