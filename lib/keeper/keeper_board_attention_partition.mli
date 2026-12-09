(** Durable, capacity-agnostic Board-attention judgment partitions.

    Every currently-unassigned non-terminal candidate receives one singleton
    root. MASC owns candidate membership and this durable state machine. The
    shared walk ({!Exact_lane_walk}) chooses and calls the slots; this module
    persists the visits it binds and the moves it records, with only opaque
    attempt provenance for an HTTP visit. Runtime transitions append one
    cursor-fenced row. Only process-start recovery canonically compacts the
    history. *)

module Candidate = Keeper_board_attention_candidate
module Generation = Keeper_board_attention_partition_generation

module Worker_epoch : sig
  type t

  val generate : unit -> t
  val to_string : t -> string
  val equal : t -> t -> bool
end

type completed_item = Keeper_board_attention_partition_types.completed_item =
  { candidate_id : string
  ; judgment : Candidate.judgment
  }

type exact_provenance = Keeper_board_attention_partition_types.exact_provenance =
  { slot_id : string
  ; call_id : string
  ; plan_fingerprint : string
  ; request_body_sha256 : string
  }
(** Opaque AGENT_CORE attempt identity. MASC compares and persists these fields but
    never derives provider, model, tier, retry, or failover policy from them. *)

(** One slot the walk called, recorded before its request left (RFC
    exact-lane-walks-one-slot-list sections 3.3 and 3.8). *)
type visit = Keeper_board_attention_partition_types.visit =
  | Http_visit of exact_provenance
      (** The one attempt the HTTP slot's flow allocated, bound before
          dispatch. *)
  | Cli_visit of
      { runtime_id : string
      ; call_id : string
          (** Made by masc for this visit: the client run has no receipt. *)
      ; prompt_sha256 : string
      }
      (** One official client one-shot, bound before the client runs. *)

(** A slot the walk named before it was called. *)
type slot = Keeper_board_attention_partition_types.slot =
  | Http_slot of { slot_id : string }
  | Cli_slot of { runtime_id : string }

(** Where one walk is. Each slot is visited once per walk, so a bind always
    names a slot this walk has not bound before.

    - [Unbound]: claimed, and no slot called yet.
    - [Bound visit]: [visit]'s slot was called. Its request may have left.
    - [Advancing]: the last slot the walk reached failed, and the walk moves
      to [next]. [last_bound] is the last slot this walk called, or [None]
      when every slot it reached failed before a call. *)
type running_progress = Keeper_board_attention_partition_types.running_progress =
  | Unbound
  | Bound of visit
  | Advancing of
      { last_bound : visit option
      ; next : slot
      }

(** Each cause is its own constructor and carries the durable progress it
    had, so the cause is never overwritten by the progress and a reader
    tells the causes apart by constructor, not by [detail] text. *)
type blocked_reason =
  | Candidate_membership_conflict of string
  | Durable_partition_invariant of string
  | Exact_setup_unavailable of string
  | Exact_flow_replayed of running_progress option
      (** The exact flow for this partition had already started: a
          concurrent duplicate reached it. *)
  | Exact_lane_exhausted of
      { detail : string
      ; progress : running_progress option
      }
      (** The walk passed every slot, and not every slot it passed rested
          ({!Exact_lane_walk.Not_every_slot_resting}): at least one failure
          can be about the input. A walk whose every passed slot rested is
          not blocked; the worker returns it to [Ready] through [defer].
          [detail] names what the walk saw at each slot. *)
  | Exact_flow_bookkeeping_failed of
      { detail : string
      ; progress : running_progress option
      }
      (** The flow could not record its own run bookkeeping. *)
  | Exact_completion_failed of
      { detail : string
      ; progress : running_progress option
      }
      (** The judgment arrived but persisting the completion failed. *)
  | Domain_output_invalid of
      { detail : string
      ; progress : running_progress option
      }
  | Execution_provenance_mismatch of
      { detail : string
      ; progress : running_progress option
      }
  | Unexpected_worker_failure of
      { detail : string
      ; progress : running_progress option
      }
  | Exact_execution_quarantined of running_progress
  | Exact_execution_interrupted of running_progress
      (** A process restart cut a bound execution. [recover_for_process_start]
          returns a cut run to [Ready], so no new row takes this reason. Rows
          the ledger already holds keep it until the operator requeue moves
          them [Blocked -> Ready]. *)
  | Restored_candidate_quarantine of
      { failure_category : Candidate.quarantine_failure_category
      ; attempt_provenance : Candidate.attempt_provenance option
      }
      (** The candidate ledger proves that a Blocked partition was durably
          projected, but the partition row is now absent. Retain the exact
          category and call identity without inventing the missing detail. *)

type running_state =
  { worker_epoch : Worker_epoch.t
  ; started_at : float
  ; progress : running_progress
  }

type state =
  | Ready
  | Running of running_state
  | Completed of
      { item : completed_item
      ; completed_at : float
      }
  | Settled of { settled_at : float }
      (** Terminal: a judgment is on record. No transition leaves [Settled]. *)
  | Abandoned of { abandoned_at : float }
      (** Terminal for judgment purposes and never reached by [settle]: the
          root gave up its candidate without ever recording one (the worker
          giving up a [Blocked] root whose candidate a fully decoded ledger
          no longer holds, at process start or in the drain). [ensure_roots]
          reopens an [Abandoned] root back to [Ready] (same deterministic
          identity, next generation) when the matching candidate is still
          [Resumable_pending] — nothing was ever judged. A [Resumable_judged] or
          [Requeued_resumable] match leaves [Abandoned] alone, and
          [reconcile_quarantines] passes over an [Abandoned] root as well. *)
  | Blocked of
      { reason : blocked_reason
      ; blocked_at : float
      }

type t = private
  { partition_id : string
  ; keeper_name : string
  ; context_key : Candidate.Context_key.t
  ; candidate_id : string
  ; created_at : float
  ; generation : Generation.t
  ; state : state
  }
(** [generation] advances exactly once for each legal state transition.
    Cursor-fenced confirmation reappends of an unchanged state retain the same
    generation. Current-schema ledger decoding rejects non-successor transition
    generations. *)

type exact_write_outcome =
  | Fsync_completed
  | Visible_sync_unconfirmed of string

type exact_transition =
  { partition : t
  ; changed : bool
  ; write_outcome : exact_write_outcome
  }

type requeue_blocked_outcome =
  | Requeued of exact_transition
  | Cursor_conflict of string
  | Generation_conflict of string

val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result
val load : base_path:string -> keeper_name:string -> (t list, string) result

val directory : base_path:string -> string
(** The runtime-owned partition ledger directory. *)
val path : base_path:string -> keeper_name:string -> string
(** The runtime-owned path, including namespace sanitization. *)
val validate_serialized :
  base_path:string -> ledger_path:string -> string -> (unit, string) result
(** Strict framing, production wire decode, root/keeper identity and transition
    replay for preflight. The recorded Keeper identity must own [ledger_path]
    through [path]; a sanitized filename is not a Keeper name.
    Pure: no cache publication, file repair or recovery. *)

val ensure_roots :
  base_path:string ->
  keeper_name:string ->
  Candidate.candidate list ->
  (int, string) result
(** Persist one deterministic singleton root for each unassigned [Pending] or
    [Judged] candidate. Also restore a missing [Blocked] root from a candidate's
    durable quarantine at its recorded generation. The candidate is the proof
    of that prior Blocked commit; its category and call identity are retained,
    while unavailable detail is not fabricated. Existing live membership must
    remain one-to-one. *)

(** What a root restoration that rereads its candidates found. *)
type root_restoration =
  | Roots_ensured of int
      (** Every given candidate is still in the candidate ledger with
          exactly the observed value. The payload is the number of roots
          appended. *)
  | Candidates_changed
      (** A given candidate is gone from the candidate ledger or holds
          another value there. Nothing was appended. *)

(** Restore only candidates still present with exactly the observed value.
    The durable candidate read and root append share the partition mutation
    lock, so candidate-then-partition purge cannot be undone by an earlier
    recovery request's snapshot. The settled-receipt prune holds the same
    lock, so a candidate consumed after the caller observed it gets no new
    root once its receipt is dropped. *)
val ensure_current_roots :
  base_path:string -> keeper_name:string -> Candidate.candidate list ->
  (root_restoration, string) result

val recover_for_process_start :
  now:float -> base_path:string -> keeper_name:string -> (int, string) result
(** Canonically compact the append ledger. Every [Running] root returns to
    [Ready] at the next generation, whatever its progress: the judgment lane
    is a read-only model call and each claim starts a fresh walk,
    so a run a restart cut is dispatched again and spends tokens and nothing
    else. The return value is the number of Running roots released.
    Old schema rows and non-tail malformed JSON are rejected without migration.
    A torn final append is truncated under the ledger lock. *)

val prune_settled_receipts :
  base_path:string -> keeper_name:string -> (int, string) result
(** Drop the [Settled] receipts whose candidate is [Consumed] or gone from
    the candidate ledger, with the same gate as [recover_for_process_start]:
    an unreadable candidate ledger, or one holding rows the decoder refused,
    keeps every receipt. Other states are kept as they are; [Running] roots
    are not released. Returns the number of receipts dropped. The rewrite is
    fenced on the ledger cursor, so a concurrent append fails it and the next
    drain retries. *)

val claim_ready_exact :
  now:float ->
  worker_epoch:Worker_epoch.t ->
  base_path:string ->
  keeper_name:string ->
  partition_id:string ->
  generation:Generation.t ->
  (t option, string) result
(** Claim only the named [Ready] generation as [Running Unbound]. [None] means
    the observed target lost its readiness, changed generation, or the ledger
    cursor changed before the append; no sibling is claimed. [started_at] is
    observation only, never lease or retry authority. *)

val bind_visit :
  worker_epoch:Worker_epoch.t ->
  base_path:string ->
  partition:t ->
  visit ->
  (exact_transition, string) result
(** Cursor-fenced durable bind before the walk calls [visit]'s slot: before an
    HTTP slot's flow dispatches, or before a CLI slot's client runs. The call
    moves [Unbound -> Bound], or [Advancing -> Bound] when [visit] names the
    slot [Advancing.next] names, kind and id. A bound partition takes no
    other bind: the walk records its move first. An idempotent repeat retains
    the same binding, so only [Fsync_completed] authorizes the call. *)

val record_advance :
  worker_epoch:Worker_epoch.t ->
  base_path:string ->
  partition:t ->
  left:slot ->
  next:slot ->
  (exact_transition, string) result
(** Persist the walk's move from the slot it [left], which failed, to the
    slot it calls [next]. [left] must be the slot the durable progress names:
    the bound visit's slot, or [Advancing.next]; an [Unbound] partition left
    a slot it never bound. The walk chose [next]; this records it and makes
    no successor decision. Only [Fsync_completed] authorizes the move. *)

val complete :
  now:float ->
  worker_epoch:Worker_epoch.t ->
  base_path:string ->
  partition:t ->
  item:completed_item ->
  (exact_transition, string) result
(** Commit [Completed] from the visit that answered. An HTTP answer completes
    from [Bound (Http_visit p)] when all four opaque judgment provenance
    fields equal [p]. A CLI answer completes from [Bound (Cli_visit _)] of the
    runtime that answered. A vendor answer, asked before the walk, completes
    from [Unbound]. Only [Fsync_completed] confirms that the judgment can
    leave worker memory. *)

val complete_existing_judgment :
  now:float ->
  worker_epoch:Worker_epoch.t ->
  base_path:string ->
  partition:t ->
  item:completed_item ->
  (exact_transition, string) result
(** Atomically project a current-schema judgment already durable in the
    Candidate ledger from [Running Unbound] directly to [Completed]. This
    creates no dispatch binding; [Bound] is rejected. The
    caller must inspect the exact write outcome. *)

val confirm_completed :
  base_path:string -> partition:t -> (exact_transition, string) result
(** Cursor-fenced reappend of an unchanged durable [Completed] row. The current
    ledger item must exactly match the supplied partition item. This allows a
    caller to retry local fsync confirmation without repeating exact execution
    or domain delivery. *)

val block :
  now:float ->
  worker_epoch:Worker_epoch.t ->
  base_path:string ->
  partition:t ->
  blocked_reason ->
  (exact_transition, string) result

val defer :
  worker_epoch:Worker_epoch.t ->
  base_path:string ->
  partition:t ->
  (exact_transition, string) result
(** Return a [Running] root this worker epoch owns to [Ready] at the next
    generation, cursor-fenced like every exact transition. The worker calls it
    when every slot the walk passed rested, so the candidate stays Pending and
    a later claim judges it once a slot frees. The
    candidate is not quarantined. *)

val confirm_blocked :
  base_path:string -> partition:t -> (exact_transition, string) result

val requeue_blocked :
  base_path:string -> partition:t -> (requeue_blocked_outcome, string) result
(** Atomically move exactly the supplied [Blocked] generation to [Ready].
    A stale ledger cursor is returned as [Cursor_conflict] without being
    confused with a changed target. A different durable target generation is
    returned as [Generation_conflict]; persistence and validation failures
    remain errors. *)

val confirm_ready :
  base_path:string -> partition:t -> (exact_transition, string) result
(** Reappend an unchanged [Ready] snapshot for fsync confirmation. This never
    converts a later [Blocked] generation back to [Ready]. The same durable
    append records its confirmation time and runtime instance identity as an
    observation. Process-start compaction preserves these observations without
    treating them as state transitions; older rows have no inferred time. *)

val completed : base_path:string -> keeper_name:string -> (t list, string) result

val settle :
  now:float -> base_path:string -> partition:t -> (t, string) result
(** Idempotently mark one [Completed] or terminal [Blocked] root [Settled]
    after its domain obligation or operator disposition has been applied. *)

val abandon :
  now:float -> base_path:string -> partition:t -> (t, string) result
(** Idempotently mark one [Blocked] root [Abandoned]: its candidate is
    permanently absent from the Candidate ledger, so the root gives up
    without ever recording a judgment. Unlike [Settled], an [Abandoned] root
    still reopens through [ensure_roots] when the matching candidate turns
    out to be alive and [Resumable_pending]. A root that is already
    [Abandoned] is returned unchanged. *)

val ledger_path : base_path:string -> keeper_name:string -> string

(** Purge the ledger and its cached view under the existing mutation and
    stable-file locks. Lock identities remain available to queued writers. *)
val purge : base_path:string -> keeper_name:string -> (unit, string) result
(** The Keeper's partition ledger file. A Keeper purge removes it with the
    Keeper, so a later Keeper of the same name starts without its roots. *)

val heap_root : (Obj.t -> 'a) -> 'a
(** Run [walk] on this module's retained state, under the lock that guards
    it, for [Heap_roots.measure] to size with [Obj.reachable_words].
    Diagnostics only: the walk stalls the process for its duration. *)

val dirname : string
(** The directory {!directory} names below [<base>/.masc]. *)
