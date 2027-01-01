(** Keeper and claim identities belong only in the log entries. Counts are
    grouped by the kind and stage the applied batch records for each fact. *)
type t

val empty : t
val add : t -> t -> t
val confirmed : t -> int
val join_support_gains : t -> int
(** Sum of locked membership gains, distinct within each claim and batch. *)
val to_json : t -> Yojson.Safe.t

val entries :
  Workspace_memory_ledger.applied_batch ->
  t * (string * string * Yojson.Safe.t) list
(** The caller can publish the counts only after committing these entries. *)
