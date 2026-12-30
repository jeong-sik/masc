(** Which inputs of one authorized inventory still have uninterrupted
    support while a curator request waits, runs or enters the ledger. *)

type t
type inputs

val empty : t

val capture :
  bases:Keeper_memory_commit_notifications.snapshot Set_util.StringMap.t ->
  Workspace_memory_ledger.reconciliation -> t
(** Index only the operator's projection, before admitting a request. *)

val install : during_read:t -> t -> t
(** A commit seen before the read was installed remains a withdrawal. *)

val observe :
  Keeper_memory_commit_notifications.event ->
  Keeper_memory_commit_notifications.rewrite option -> t -> t
(** Consume one distinct notice. No notice can add evidence. *)

val none : inputs
val required : ledger:Workspace_memory_ledger.t -> Workspace_memory_request.batch -> inputs
(** The subjects and evidence the request depends on, including the
    membership of any conflict it quotes. *)

(** What failed at one check. A change can affect several roles. A
    broken snapshot chain does not establish a change to a given row. *)
type loss =
  | Subject_affected
  | Neighbor_affected
  | Conflict_unconfirmed
  | Previous_claims_unconfirmed
  | Continuity_unconfirmed
  | Source_bound_committed

type losses = loss * loss list

val losses : t -> inputs -> losses option
(** [None] when all dependencies remain usable. Otherwise report each
    failed check once, without identifying a source or ordering writes. *)

val affected_subjects :
  t -> ledger:Workspace_memory_ledger.t -> Workspace_memory_request.batch ->
  Workspace_memory_ledger.fact_ref list
(** Subjects with a failed dependency in this read. Only for grouping a
    fresh request after withdrawal. Never accept part of an old answer. *)
