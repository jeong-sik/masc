(** Approval delivery obligations committed with the Task verdict. *)
val pending :
  Workspace_utils_backend_setup.config ->
  (Masc_domain.pending_completion_approval list, string) result

type 'a publication = Published of 'a | Superseded

val deliver_if_pending :
  Workspace_utils_backend_setup.config ->
  item:Masc_domain.pending_completion_approval ->
  deliver:(unit -> ('a, string) result) -> ('a publication, string) result
(** With a Keeper intake token already held, re-read the primary under the
    backlog lock and lease, then call [deliver] only for the exact pending
    approval of a completed Task. Prefer a live row over the archive.
    Retired obligations give [Superseded]. Conflicting evidence is an error.
    Only write the queue here. Run notifications and wakeups after returning
    from the intake fence. *)

(** Acknowledges only the exact verification identity. A stale acknowledgement
    cannot retire a newer approval for the same task. *)
val acknowledge :
  Workspace_utils_backend_setup.config ->
  task_id:string -> verification_id:string -> (unit, string) result
