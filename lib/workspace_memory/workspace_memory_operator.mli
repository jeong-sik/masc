(** Keeper authority of a workspace job that serves the operator across
    sessions. An individual administrator's private Keepers are not included. *)

val reader : unit -> (string -> bool, string) result
(** One synchronous read of the published authorization state. An uncertain
    zone is an error, not evidence that any source disappeared. *)

type t

val capture :
  Workspace_memory_ledger.reconciliation ->
  (t * Workspace_memory_ledger.reconciliation, string) result
(** Project model input only, after durable reconciliation. Remove hidden
    owners and withhold groups with a hidden member, including references
    carried by a revision. The projection is never saved to disk. *)

val ledger : t -> Workspace_memory_ledger.t -> Workspace_memory_ledger.t
(** Project the updated ledger for the next ask in this pass. *)

val confirm : t -> (unit, string) result
(** Recheck this inventory's reader decisions before dispatch and admission.
    A signal to reread cannot authorize reuse of an old model request. *)
