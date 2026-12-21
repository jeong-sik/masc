(** Admission to the selected ACP model, after authorizing its host. *)

val check_quota :
  now:float ->
  scope:Runtime_quota_window.scope ->
  Runtime_execution.acp_client ->
  (unit, Agent_core.Error.t) result
(** Consult the last structured usage snapshot for this binding. A stated
    reset still ahead limits this candidate only. This does not start the
    host, read an account, inspect model text or mark an account exhausted.
    Without a known model, group and active reset the call proceeds. *)
