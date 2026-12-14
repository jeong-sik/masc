(** Approval delivery obligations committed with the Task verdict. *)
val pending :
  Workspace_utils_backend_setup.config ->
  (Masc_domain.pending_completion_approval list, string) result

val is_retired :
  Workspace_utils_backend_setup.config -> item:Masc_domain.pending_completion_approval -> bool
(** A fresh authoritative snapshot positively retires this submission.
    An unreadable or conflicting source never suppresses a retry. *)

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

type delivery =
  | Queued
  | Unroutable of { still_unroutable : unit -> (bool, string) result }

type acknowledgement = Acknowledged | Already_retired

val acknowledge :
  Workspace_utils_backend_setup.config ->
  item:Masc_domain.pending_completion_approval ->
  delivery:delivery -> (acknowledgement, string) result
(** Revalidate the whole approval and its completed Task before retiring it.
    Supply [Queued] only after durable queue commit. For [Unroutable], recheck
    the route under the backlog lock. A new or unreadable route is retryable.
    Only [Acknowledged] counts towards delivery or absent-route totals. *)
