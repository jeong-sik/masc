(** Admission to the selected ACP model, after authorizing its host. *)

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
