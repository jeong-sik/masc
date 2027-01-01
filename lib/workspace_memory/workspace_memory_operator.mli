(** Keeper authority of a workspace job that serves the operator across
    sessions. An individual administrator's private Keepers are not included. *)

type t

val same_readers : t -> t -> bool
(** Exact equality of the two inventories' operator access decisions,
    including every hidden owner. Does not replace {!confirm}. *)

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
