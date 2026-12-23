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
(** {!Candidate.exact_provenance}. *)

(** {!Candidate.visit}: one slot the walk called, recorded before its request
    left (RFC exact-lane-walks-one-slot-list sections 3.3 and 3.8). *)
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

(** Why masc stopped a walk on its own record. Each cause is its own
    constructor and carries the durable progress it had, so the cause is
    never overwritten by the progress and a reader tells the causes apart by
    constructor, not by [detail] text. A walk that ends on a failure that can
    be about the input is not blocked: it is [Failed]. *)
type blocked_reason =
  | Candidate_membership_conflict of string
  | Durable_partition_invariant of string
  | Exact_flow_replayed of running_progress option
      (** The exact flow for this partition had already started: a
          concurrent duplicate reached it. *)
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
  | Unexpected_worker_failure of
      { detail : string
      ; progress : running_progress option
      }
  | Exact_execution_quarantined of running_progress
      (** The bind or the move the walk asked for is visible and its fsync
          is not confirmed. *)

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
  | Failed of
      { last_visit : visit option
      ; failed_at : float
      }
      (** The walk passed every slot and not every slot it passed rested
          ({!Exact_lane_walk.Not_every_slot_resting}): at least one failure
          can be about the input. [last_visit] is the last slot the walk
          called, as the durable progress named it. The candidate records
          the same failure ({!Candidate.Judgment_failed}) and is never walked
          again. Only {!settle_failed} leaves [Failed], once the candidate
          consumed the failure. *)
  | Settled of { settled_at : float }
      (** Terminal: a judgment or a judgment failure was delivered. No
          transition leaves [Settled]. *)
  | Blocked of
      { reason : blocked_reason
      ; blocked_at : float
      }
      (** masc stopped on its own record. The candidate keeps its status.
          Only {!recover_for_process_start} leaves [Blocked], back to
          [Ready]: nothing walks the candidate again before the Keeper's
          worker next starts, and no operator command requeues it. *)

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

val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result

val blocked_reason_to_yojson : blocked_reason -> Yojson.Safe.t
(** The reason as the ledger row writes it. *)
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
    [Judged] candidate. A failed or consumed candidate gets no root. A
    candidate whose root is not [Settled] keeps that root: a [Failed] root
    holds its candidate until the failure is delivered, and a [Blocked] root
    holds it until the Keeper's worker next starts. Existing live membership
    must remain one-to-one. *)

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
(** Canonically compact the append ledger. The Keeper's worker calls it each
    time it starts: at a server start, and when the Keeper's lane restarts in
    the same process. Every [Running] root, whatever its progress, and every
    [Blocked] root, whatever its reason, returns to [Ready] at the next
    generation: the judgment lane is a read-only model call and each claim
    starts a fresh walk, so a run a restart cut, or one whose record masc
    could not write, is dispatched again and spends tokens and nothing else.
    The return value is the number of roots released. An [Ok] recovery leaves
    one log line for each released [Blocked] root, with the reason and time
    the rewritten ledger no longer holds. An [Error] after the rewrite is
    visible leaves none.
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

val prune_settled_and_consumed_behind_cursor :
  base_path:string ->
  keeper_name:string ->
  float * string option ->
  (int * (int, string) result, string) result
(** Run the settled-receipt prune and {!Candidate.prune_consumed_behind_cursor}
    together under the partition mutation lock (lock order: partition then
    candidate). [Settled] receipts are dropped first; every surviving
    partition row (including any unpruned [Settled] receipt) protects its
    candidate row from pruning, preventing a late {!Candidate.record} from
    re-inserting [Pending] behind a lingering [Settled] receipt. Also releases
    a [Settled] receipt whose matching [(keeper_name, context_key, candidate_id)]
    candidate is already [Pending] on a fully decoded ledger so pre-existing
    mutual pins recover without losing an undelivered obligation. Returns
    [(receipts_removed, candidate_prune_result)]; an [Error] means the
    partition prune failed and the candidate prune did not run. *)

type claim_error =
  | Claim_not_written of string
    (** The claim failed before its append, or the append never took the
        ledger's lock. The root is as it was. *)
  | Claim_may_be_written of string
    (** The append itself failed. The root may already be [Running]. *)

val claim_error_to_string : claim_error -> string

val claim_ready_exact :
  now:float ->
  worker_epoch:Worker_epoch.t ->
  base_path:string ->
  keeper_name:string ->
  partition_id:string ->
  generation:Generation.t ->
  (t option, claim_error) result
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

val fail :
  now:float ->
  worker_epoch:Worker_epoch.t ->
  base_path:string ->
  partition:t ->
  (exact_transition, string) result
(** Move a [Running] root this worker epoch owns to [Failed], naming the last
    visit its durable progress holds. The worker calls it when the walk
    passed every slot and not every slot it passed rested. Only
    [Fsync_completed] lets the candidate record the failure. *)

val defer :
  worker_epoch:Worker_epoch.t ->
  base_path:string ->
  partition:t ->
  (exact_transition, string) result
(** Return a [Running] root this worker epoch owns to [Ready] at the next
    generation, cursor-fenced like every exact transition. The worker calls it
    when every slot the walk passed rested, so the candidate stays Pending and
    a later claim judges it once a slot frees. *)

val confirm_blocked :
  base_path:string -> partition:t -> (exact_transition, string) result

val confirm_failed :
  base_path:string -> partition:t -> (exact_transition, string) result
(** Reappend an unchanged [Failed] row for fsync confirmation. *)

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
(** Idempotently mark one [Completed] root [Settled] after its candidate
    applied the judgment. *)

val settle_failed :
  now:float ->
  base_path:string ->
  partition:t ->
  Candidate.candidate ->
  (t, string) result
(** Idempotently mark one [Failed] root [Settled]. The candidate is the
    proof: it is this root's member, [Consumed (Failed_and_delivered _)],
    and its failure names this root and the generation the durable row
    failed with. Any other candidate or state is an [Error] and nothing is
    written. *)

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
