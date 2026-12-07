(** Durable Board-attention judgment boundary.

    A candidate is persisted before any model call. Its lifecycle is
    [Pending -> Judged -> Consumed]. A terminal exact-flow failure first
    projects to [Quarantine Quarantined]; an operator-owned recovery advances
    it through [Requeue_requested] to [Requeued] without losing the prior
    domain state. Relevant judgments cross the owner lane only when the owner durably applies and consumes the exact candidate judgment;
    delivery failures retain the latest failure evidence and never consume the
    candidate. Pending work has no wall-clock expiry: it remains durable until
    judgment and delivery succeed. *)

module Partition_generation = Keeper_board_attention_partition_generation

type delivery_failure_kind =
  | Durable_delivery_unavailable

type delivery_failure =
  { kind : delivery_failure_kind
  ; detail : string
  ; failed_at : float
  }

type system_one_provenance = Keeper_board_attention_candidate_wire.system_one_provenance =
  { destination_uri : string
  ; answering_model_id : string
  ; request_body_sha256 : string
  }
(** Identity of one completed System One request: the configured destination,
    the model named by the response, and the SHA-256 of the exact serialized
    request body sent there. *)

type judgment_source =
  | Exact_attempt of
      { call_id : string
      ; plan_fingerprint : string
      ; request_body_sha256 : string
      }
      (** An admitted catalog slot answered over HTTP. These three name the
          AGENT_CORE receipt of that attempt, and completion matches them
          against the durable pre-dispatch binding. *)
  | Cli_lane_slot
      (** A [cli_slots] official client answered as a one-shot after every
          catalog slot was exhausted. No
          AGENT_CORE attempt was allocated, so no receipt exists to name and
          none is invented: the slot id is the whole provenance. *)
  | Vendor_system_one of system_one_provenance
      (** TypeSafe AI System One answered before any catalog slot was tried.
          It is not a slot and no AGENT_CORE attempt was allocated, so there
          is no receipt. Its own provenance identifies the outbound request
          and the response that answered it. *)

type judgment =
  { verdict : Keeper_board_attention_judgment.t
  ; slot_id : string
  ; source : judgment_source
  ; judged_at : float
  }
(** [slot_id] names whichever slot answered; [source] says which kind of slot
    it was, because the two carry different evidence and only one of them has
    a receipt to bind a completion to. A [Vendor_system_one] answer has no
    slot: its [slot_id] holds the same string as its answering model id. *)

val system_one_provenance_to_yojson : system_one_provenance -> Yojson.Safe.t
(** The same wire object is used in the durable judgment source and terminal
    observation, so the two evidence surfaces cannot rename its fields. *)

type delivery =
  | Enqueued_to_keeper_lane
  | Not_relevant

type pending_state = { last_delivery_failure : delivery_failure option }
(** A pending candidate persists the current typed signal, not a historical
    Board thread snapshot. The optional failure is delivery evidence, not
    judgment input. *)

type judged_state =
  { judgment : judgment
  ; last_delivery_failure : delivery_failure option
  }

type consumed_state =
  { judgment : judgment
  ; delivery : delivery
  ; consumed_at : float
  }

type resumable_status =
  | Resumable_pending of pending_state
  | Resumable_judged of judged_state
  | Resumable_consumed of consumed_state

type quarantine_failure_category = Keeper_board_attention_candidate_wire.quarantine_failure_category =
  | Candidate_membership_conflict
  | Durable_partition_invariant
  | Exact_setup_unavailable
  | Exact_flow_replayed
  | Exact_lane_exhausted
      (** Every HTTP slot refused and the CLI tail had none to walk, or
          refused too. *)
  | Exact_flow_bookkeeping_failed
  | Exact_completion_failed
  | Domain_output_invalid
  | Execution_provenance_mismatch
  | Unexpected_worker_failure
  | Exact_execution_quarantined
  | Exact_execution_interrupted
      (** A process restart cut a bound execution. Requeueable: the judgment
          lane is a read-only model call, so redispatch spends tokens and
          nothing else. *)

type attempt_provenance = Keeper_board_attention_candidate_wire.attempt_provenance =
  { slot_id : string
  ; call_id : string
  ; plan_fingerprint : string
  ; request_body_sha256 : string
  }

type quarantine =
  { quarantine_id : string
  ; partition_id : string
  ; partition_generation : Partition_generation.t
  ; failure_category : quarantine_failure_category
  ; attempt_provenance : attempt_provenance option
  ; quarantined_at : float
  ; prior_status : resumable_status
  }

type quarantine_phase =
  | Quarantined
  | Requeue_requested of
      { requested_at : float
      ; requested_by : string
        (** The authenticated principal that asked for the requeue. *)
      }
  | Requeued of
      { requeued_at : float
      ; requested_by : string
        (** Carried from [Requeue_requested]: finishing the requeue does not
            change who asked for it. *)
      }

type quarantine_state =
  { quarantine : quarantine
  ; phase : quarantine_phase
  }

type status =
  | Pending of pending_state
  | Judged of judged_state
  | Consumed of consumed_state
  | Quarantine of quarantine_state

type status_view =
  | Direct_resumable of resumable_status
      (** A candidate that has never entered quarantine. *)
  | Requeued_resumable of
      { resumable : resumable_status
      ; quarantine : quarantine_state
      }
      (** A requeued candidate is operationally resumable while retaining the
          quarantine identity needed by reconciliation and audit. *)
  | Suspended_quarantine of quarantine_state
      (** A quarantined or requeue-requested candidate is not operationally
          resumable. *)

type candidate =
  { candidate_id : string
  ; keeper_name : string
  ; signal : Board_dispatch.board_signal
  ; audience : Board.audience
  ; keeper_context : Yojson.Safe.t
        (** Partition identity ([Context_key]), read for candidates in every
            status, so it does not ride on the pending state. *)
  ; recorded_at : float
  ; status : status
  }
(** Every durable write is validated against the same current schema accepted
    on load. All floats in the signal and lifecycle
    state must be finite. [Judged] and
    [Consumed] states additionally require a nonblank verdict rationale and
    nonblank judgment provenance. The [audience] is the event-time audience
    pinned at record. *)

module Context_key : sig
  type t

  val of_candidate : candidate -> (t, string) result
  val of_yojson : Yojson.Safe.t -> (t, string) result
  val to_yojson : t -> Yojson.Safe.t
  val to_canonical_string : t -> string
  val equal : t -> t -> bool
end
(** Exact persisted Keeper-context identity for immutable judgment
    partitions. Object field order is canonicalized, while duplicate object
    keys, missing context, or multiple [keeper_context] fields are rejected.
    Lists retain their original order. No prompt-size, token, time, or provider
    capacity estimate participates in this identity. *)

type record_result =
  | Recorded of candidate
  | Duplicate of candidate
  | Record_error of string

type persistence =
  | Candidate_recorded
  | Candidate_already_present

type wake_decision =
  | Judgment_worker_requested of Keeper_board_attention_worker_wake.wake_result
  | Wake_not_required

type record_acceptance =
  { candidate : candidate
  ; persistence : persistence
  ; wake : wake_decision
  }

exception Candidate_unavailable of string

(* The [delivery_failure], [delivery] and [quarantine_failure_category] codecs
   are not listed here. They serialize this module's own durable ledger and no
   caller outside it ever named one -- exporting them offered a second way to
   read and write the ledger's shape beside the operations that own it. The
   functions stay; only the interface stops advertising them.
   The [quarantine_failure_category] pair is the exception and is kept:
   [Keeper_board_attention_partition_wire] writes the category into a restored
   Blocked row and reads it back, and the worker names it in its log. *)

val judgment_to_yojson : judgment -> Yojson.Safe.t
val judgment_of_yojson : Yojson.Safe.t -> (judgment, string) result
val quarantine_failure_category_to_string : quarantine_failure_category -> string
val quarantine_failure_category_of_string : string -> quarantine_failure_category option
(** Inverse of {!quarantine_failure_category_to_string}; [None] for any other
    spelling. *)
val status_view : status -> status_view
(** Total classification of a durable status. Unlike the removed pair of
    optional projections, this preserves both operational resumability and
    quarantine provenance without forcing callers to inspect [status] again. *)
val signal_to_yojson : Board_dispatch.board_signal -> Yojson.Safe.t

val candidate_id_of_signal :
  keeper_name:string -> Board_dispatch.board_signal -> string
(** Typed event identity of a Board signal for one keeper. [Board_post_created]
    hashes (keeper, kind, post_id) only — volatile post fields (updated_at,
    content) must not participate, or the backlog scanner's re-synthesized
    signals mint a fresh candidate per post update (#28607).
    [Board_post_updated] includes the source-owned content update time, so a
    repeated edit converges while a later edit gets a new judgment.
    [Board_comment_added] hashes (keeper, kind, post_id, comment_id), so equal
    bodies on distinct comments remain distinct. Exported so test fixtures
    derive ids from this function instead of copying the formula. *)

val board_interests : candidate -> (string list, string) result
(** The Keeper's normalized Board interests from the validated
    [keeper_context], the same list [keeper_role] projects. *)

val judgment_request : candidate -> (Yojson.Safe.t, string) result
(** The judgment request as the run record carries it: the exact current
    [candidate_id] and [signal], plus a [keeper_role] projection containing
    only the Keeper name and normalized Board interests. *)

val singleton_judgment_request : candidate -> (Yojson.Safe.t, string) result
(** Build the one-item exact-flow input from the current candidate signal and
    projected Keeper role. [candidate_id] and [signal] come from the candidate,
    so they cannot disagree with durable identity. Post/comment history,
    instructions, runtime/task identity, and mention targets do not cross this
    boundary. *)

val of_board_signal :
  meta:Keeper_meta_contract.keeper_meta ->
  recorded_at:float ->
  Board_dispatch.addressed_board_signal ->
  candidate
(** Constructs a candidate from the producer-owned current typed signal
    and its event-time audience. It does not re-read or retain mutable Board
    thread history. *)

val candidate_to_json : candidate -> Yojson.Safe.t
val candidate_of_json : Yojson.Safe.t -> (candidate, string) result

(** {1 Structural decode helpers}

    Shared with {!Keeper_board_attention_partition}, which decodes the
    same candidate JSON. [context] prefixes the error message. *)

val assoc :
  context:string ->
  Yojson.Safe.t ->
  ((string * Yojson.Safe.t) list, string) result
(** [assoc ~context json] returns the fields of a [`Assoc], or an error
    saying [context] must be an object. *)

val exact_fields :
  context:string ->
  string list ->
  (string * Yojson.Safe.t) list ->
  (unit, string) result
(** [exact_fields ~context expected fields] returns [Ok ()] when the keys
    of [fields] are exactly [expected], counting duplicates.  The error
    lists both the expected and the actual keys. *)

val field :
  context:string ->
  string ->
  (string * Yojson.Safe.t) list ->
  (Yojson.Safe.t, string) result
(** [field ~context key fields] returns the value bound to [key], or an
    error naming the missing field. *)

val load_candidates :
  base_path:string -> keeper_name:string -> (candidate list, string) result

val recover_for_process_start :
  base_path:string -> keeper_name:string -> (unit, string) result
(** Process-start recovery of the candidate ledger. A torn final row left by a
    mid-append crash is cut to the last complete row and fsynced under the
    store's stable lock; every other failure is returned unchanged. Only the
    worker that owns process recovery for [keeper_name] calls it, before the
    partition ledger's recovery reads this ledger. *)

val load_candidates_with_rejections
  :  base_path:string
  -> keeper_name:string
  -> (candidate list * (int * string) list, string) result
(** Same read as {!load_candidates}, plus the rows it could not decode as
    [(line number, reason)]. Readable candidates remain usable. Rejected raw
    rows remain on disk across writes: an undecodable row can carry a pending
    obligation that the current decoder cannot reconstruct. Compaction resumes
    only after an explicit repair leaves a fully readable ledger. *)

(** Whether the ledger holds a candidate, for a caller that acts on its
    absence.

    [Not_in_ledger] is an answer only a fully decoded ledger gives. A row the
    decoder refused stays on disk and may be that candidate, carrying a
    judgment or a quarantine this build cannot read. With any such row the
    answer is [Behind_rejected_rows], and the caller does not treat the
    candidate as gone. *)
type ledger_lookup =
  | In_ledger of candidate
  | Not_in_ledger
  | Behind_rejected_rows of { rejected_rows : int }

val lookup
  :  base_path:string
  -> keeper_name:string
  -> candidate_id:string
  -> (ledger_lookup, string) result
(** One read of the cached ledger state under the ledger lock: the readable
    rows and the number of refused rows describe the same ledger revision.
    {!load_candidates_with_rejections} names the refused rows and reads the
    whole store. *)

val ledger_path : base_path:string -> keeper_name:string -> string

(** Purge the ledger and its cached view under the existing mutation and
    stable-file locks. Lock identities remain available to queued writers. *)
val purge : base_path:string -> keeper_name:string -> (unit, string) result
(** The Keeper's candidate ledger file. A Keeper purge removes it with the
    Keeper, so a later Keeper of the same name starts without its candidates
    or quarantines. *)

val record : base_path:string -> candidate -> record_result
(** Validate the complete current candidate invariant before changing the
    durable ledger. *)

(* [record_delivery_failure] is called from [consume_judged] in this module, on
   the branch where the event queue answers [Identity_conflict] or
   [Storage_error]. That is the only place a [delivery_failure] is constructed,
   so a caller outside holds none to record. *)

type judgment_record =
  | Judgment_on_record of candidate
      (** The candidate records this judgment: this call wrote it, or the
          same judgment was already there. *)
  | Judgment_refused of { recorded : judgment }
      (** The candidate already records [recorded], another judgment. Nothing
          was written. *)

val record_judgment :
  base_path:string -> candidate -> judgment -> (judgment_record, string) result
(** Record [judgment] on the candidate, or report the judgment it already
    keeps. The comparison runs under the ledger lock against the ledger's
    current row, so a judgment written since the caller read [candidate] is
    seen. A quarantined or missing candidate is an [Error]. *)

val quarantine :
  base_path:string ->
  candidate:candidate ->
  partition_id:string ->
  partition_generation:Partition_generation.t ->
  failure_category:quarantine_failure_category ->
  attempt_provenance:attempt_provenance option ->
  quarantined_at:float ->
  (candidate, string) result
(** Record the quarantine of one Blocked partition generation. Repeating the
    same quarantine changes nothing. A requeued quarantine, or one of the same
    partition at another generation, is replaced by the new [Quarantined] one,
    and the candidate keeps its prior domain status. A quarantine of another
    partition without a finished requeue is refused. *)

val request_quarantine_requeue :
  base_path:string ->
  candidate:candidate ->
  partition_id:string ->
  expected_quarantine_id:string ->
  requested_at:float ->
  requested_by:string ->
  (candidate, string) result

val finish_quarantine_requeue :
  base_path:string ->
  candidate:candidate ->
  partition_id:string ->
  expected_quarantine_id:string ->
  requeued_at:float ->
  (candidate, string) result

val normalize_requeued_consumed :
  base_path:string ->
  keeper_name:string ->
  candidate_id:string ->
  (candidate, string) result
(** Remove the recovery wrapper after owner settlement observes an already
    consumed resumable state. Direct [Consumed] is idempotent; every other
    state is rejected. *)

type comment_parent_visibility_filter =
  | Keep_discoverable_comment
  | Skip_non_discoverable_comment

val filter_comment_parent_visibility :
  Board.visibility -> comment_parent_visibility_filter
(** Closed parent-post visibility gate for unaddressed comment discovery:
    [Public] and [Internal] threads remain discoverable, while [Unlisted] and
    [Direct] threads are skipped. *)

val candidate_parent_visibility_filter :
  candidate -> (comment_parent_visibility_filter, string) result
(** Recheck every retained candidate against its authoritative parent before
    judgment or delivery. [Direct] posts never enter semantic discovery;
    their recorded targets use deterministic delivery. Comments on [Unlisted]
    posts are also skipped. An unreadable source retains the candidate as an
    error; a confirmed absent parent is skipped. *)

type judgment_delivery_outcome =
  | Delivered of candidate
  | Candidate_absent
      (** The named candidate is not in the live ledger — a retire moves the
          whole store aside as one directory and never leaves a tombstone, so
          this is indistinguishable from any other cause of absence and is
          treated the same: the delivery cannot succeed on a retry of the
          identical request, because there is no row left to update. Only a
          fully decoded ledger gives this answer. *)
  | Candidate_unreadable of { rejected_rows : int }
      (** The candidate is not among the readable rows, and the ledger holds
          [rejected_rows] rows the decoder refused. One of them may be this
          candidate, so its absence is not known. Nothing was written; a
          caller keeps the delivery pending until a repaired ledger answers
          the identical request. *)
  | Judgment_conflict of
      { recorded : judgment
      ; offered : judgment
      }
      (** The candidate already records [recorded], and [offered] is another
          judgment. Nothing was written: the candidate keeps [recorded] and
          no event was enqueued for [offered]. *)

val judgment_conflict_detail : candidate_id:string -> string
(** The sentence a caller logs or returns when it reports
    [Judgment_conflict] as a failure. *)

val candidate_unreadable_detail : candidate_id:string -> rejected_rows:int -> string
(** The sentence a caller logs or returns when it reports
    [Candidate_unreadable] as a failure. *)

val apply_judgment_and_deliver :
  base_path:string ->
  keeper_name:string ->
  candidate_id:string ->
  judgment:judgment ->
  (judgment_delivery_outcome, string) result
(** Idempotently apply one completed worker judgment and finish its durable
    event delivery. [Delivered] means the candidate is [Consumed].
    [Candidate_absent] is explicit rather than folded into [Error] so a caller
    can settle the partition without delivery instead of retrying an update
    that structurally cannot land. [Candidate_unreadable] is explicit so a
    caller holds that one delivery without settling it and without stopping
    the deliveries behind it. [Judgment_conflict] is explicit so every
    caller decides what one refused judgment does to the work behind it; a
    retry of the identical request returns it again. The comparison also runs
    under the ledger lock, so a judgment another writer commits between this
    function's read and its write is reported the same way. A non-terminal
    delivery result against a candidate that does exist remains an
    [Error]. *)

val record_and_wake :
  base_path:string -> candidate -> (record_acceptance, string) result
(** Persist the exact candidate, then request the per-Keeper judgment worker.
    The durable row is authoritative: an unregistered worker is a typed,
    successful deferral recovered by worker startup drain. A consumed duplicate
    needs no wake. This function never invokes the model judge. *)

val signal_cursor_token : Board_dispatch.board_signal -> (float * string) option
(** The place of a signal in a Keeper's Board cursor order, a pair compared
    with the cursor: the signal's [updated_at] and the post id for a post or a
    comment, the content time and the post id for an edit. A reaction or a vote
    has no place, since the replay path never mints them.

    The replay path stamps a comment with the comment's creation time. The live
    hook stamps it with the post's activity time at that write, which is never
    earlier. So the place of a live comment signal is at or after the place the
    replay path gives the same comment. *)

val prune_consumed_behind_cursor :
  base_path:string ->
  keeper_name:string ->
  open_partition_candidates:string list ->
  float * string option ->
  (int, string) result
(** Rewrite the ledger without the Consumed rows whose Board signal the
    keeper's Board cursor has already passed — the same token the replay gate
    compares (signal kind and creation coordinate), so a removed row can never
    be re-minted by replay. Consumed rows ahead of the cursor, rows without a
    replay coordinate (reactions, votes), and every other status stay. A
    Consumed row named in [open_partition_candidates] also stays: its
    partition is not yet Settled or Abandoned, and settling or blocking that
    partition reads the row. A ledger with rejected rows is never rewritten.
    Returns the number of removed rows, [0] when nothing changed. *)

val dirname : string
(** The directory candidates sit in below [<base>/.masc]. *)
