(** Which inputs of one authorized inventory still have uninterrupted
    support while a curator request waits, runs or enters the ledger. *)

type t
type inputs
type captured

val empty : t
(** Start collecting notices for a new read. *)

val capture :
  bases:Workspace_memory_context.ordinary_basis Set_util.StringMap.t ->
  Workspace_memory_ledger.reconciliation -> captured
(** Index only the operator's projection, before admitting a request.
    For a visible previous claim retain the chain from each contributing
    original to the current subject. A sibling branch need not contribute.
    A snapshot alone preserves only present facts across a rewrite. *)

val install : during_read:t -> captured -> t
(** Install once before requesting a model. Only a connected sequence
    containing the writer-confirmed revision and digest can preserve
    inputs. Forget the sequence before waiting for a slot. *)

val observe :
  Keeper_memory_commit_notifications.event ->
  Keeper_memory_commit_notifications.rewrite option -> t -> t
(** Consume one distinct notice. No notice can add evidence. *)

val search_image :
  t -> Workspace_memory_ledger.fact_ref -> Keeper_memory_commit_notifications.snapshot option
(** The latest writer-confirmed image still containing this ordinary
    subject throughout the read. [None] for an interrupted chain, an
    unverified snapshot, unavailable departures, a withdrawn subject or a
    file-bound source. *)

val none : inputs
val required : ledger:Workspace_memory_ledger.t -> Workspace_memory_request.batch -> inputs
(** The subjects and evidence the request depends on, including the
    membership of any conflict it quotes. *)

(** First failed retention check per ordinary store. Subsequent writes
    cannot repair it or change what failed. No store identity survives
    in the set of failed checks. *)
type interruption =
  | Read_unverified
  | Notice_without_proof
  | Disconnected_notices
  | Read_outside_chain
  | Predecessor_mismatch

(** What failed at one check. A change can affect several roles. A
    broken snapshot chain does not establish a change to a given row. *)
type loss =
  | Subject_affected
  | Neighbor_affected
  | Conflict_unconfirmed
  | Previous_claims_unconfirmed
  | Continuity_unconfirmed of interruption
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
