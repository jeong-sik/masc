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

val current : t -> inputs -> bool
