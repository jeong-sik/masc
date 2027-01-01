(** Keeper authority of a workspace job that serves the operator across
    sessions. An individual administrator's private Keepers are not included. *)

type t

val capture :
  Workspace_memory_ledger.reconciliation ->
  (t * Workspace_memory_ledger.reconciliation, string) result
(** Project model input only, after durable reconciliation. Remove hidden
    owners and withhold groups with a hidden member, including references
    carried by a revision. The projection is never saved to disk. *)

val ledger : t -> Workspace_memory_ledger.t -> Workspace_memory_ledger.t
(** Project the updated ledger for the next ask in this pass. *)

type readership = Unchanged | Changed

val confirm : t -> (readership, string) result
(** Recheck this inventory's reader decisions before dispatch and admission.
    A changed decision withdraws the request. Only an unavailable authority
    is a read failure. A notification alone cannot authorize reuse. *)

val keep_revalidated_search :
  previous:t -> current:t ->
  Workspace_memory_search_plan.t option ->
  (Workspace_memory_search_plan.t option, string) result
(** After the input check, withhold the restored terms if a previous
    read decision changed. Where the inventory changed owners this also
    rechecks those no longer represented. An unavailable authority is a
    read failure. The caller must still confirm [current] for the request.
    With no matching terms there is no previous decision to read. *)
