(** Durable Board-attention judgment boundary.

    A candidate is persisted before any model call. Its lifecycle is
    [Pending -> Judged -> Consumed]. A walk of the judgment lane that ends on
    a failure that can be about the input leaves it [Judgment_failed], with
    the last slot visit the walk bound, and the failure then goes to the
    owner lane once in place of a judgment: [Judgment_failed -> Consumed].
    Nothing moves a failed candidate back to [Pending]: the server never
    judges it again and no operator command requeues it. A walk whose every
    passed slot rested leaves it [Pending]; masc's own record failure leaves
    it [Pending] under a [Blocked] partition, which returns to [Ready] when
    the Keeper's worker next starts. A judgment or a judgment failure crosses
    the owner lane only when the owner durably applies and consumes it;
    delivery failures retain the latest failure evidence and never consume
    the candidate. Pending work has no wall-clock expiry: it remains durable
    until judgment, or the failure, is delivered. *)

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
(** Identity of one completed System One request: the observed destination,
    answering model and SHA-256 of the HTTP body or the prompt submitted to
    an official client. *)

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
      (** A CLI slot (an official client) the walk called answered as a
          one-shot. No AGENT_CORE attempt was allocated, so no receipt exists
          to name and none is invented: the slot id is the whole
          provenance. *)
  | Vendor_system_one of system_one_provenance
      (** System One answered before any full Board review slot was tried.
          The decision server or model order has its own provenance. It
          cannot supply a receipt for a slot of the full Board lane. *)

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

val system_one_provenance_to_yojson : requested_model:string -> system_one_provenance -> Yojson.Safe.t
(** The log uses the durable field names. A model differing from the one
    requested is null in the log and retained in the judgment source. *)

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

type author = Keeper_world_observation_board_signal.author =
  | Keeper_author
  | Human_author
(** Who wrote the Board event, decided once when the candidate is made
    ({!author_of_signal}). *)

type exact_provenance =
  { slot_id : string
  ; call_id : string
  ; plan_fingerprint : string
  ; request_body_sha256 : string
  }
(** Opaque AGENT_CORE attempt identity. MASC compares and persists these fields but
    never derives provider, model, tier, retry, or failover policy from them. *)

(** One slot the walk called, recorded before its request left (RFC
    exact-lane-walks-one-slot-list sections 3.3 and 3.8). *)
type visit =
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

type judgment_failure =
  { last_visit : visit option
      (** The last slot the walk called; [None] when every slot it reached
          failed before a call. What each slot answered stays in the exact
          lane run record. *)
  ; partition_id : string
  ; partition_generation : Partition_generation.t
      (** The [Failed] partition generation this failure projects. *)
  ; failed_at : float
  }

type failed_state =
  { failure : judgment_failure
  ; last_delivery_failure : delivery_failure option
      (** The owner queue refused the failure fact; the next drain puts it
          in again. *)
  }

(** How a judgment failure left the candidate (RFC D1, R4). *)
type failure_delivery =
  | Failure_enqueued_to_keeper_lane
      (** The fact is in the owner's queue under the candidate id. *)
  | Parent_not_discoverable
      (** The parent post is Unlisted or Direct, or gone: no event. *)
  | Keeper_authored_not_forwarded
      (** A Keeper wrote the event: no event, so a failing lane cannot turn
          Keeper replies into more failures. *)

type consumed_resolution =
  | Judged_and_delivered of
      { judgment : judgment
      ; delivery : delivery
      }
  | Failed_and_delivered of
      { failure : judgment_failure
      ; delivery : failure_delivery
      }

type consumed_state =
  { resolution : consumed_resolution
  ; consumed_at : float
  }

type status =
  | Pending of pending_state
  | Judged of judged_state
  | Judgment_failed of failed_state
      (** The walk passed every slot and not every slot it passed rested
          ({!Exact_lane_walk.Not_every_slot_resting}). *)
  | Consumed of consumed_state

type candidate =
  { candidate_id : string
  ; keeper_name : string
  ; signal : Board_dispatch.board_signal
  ; audience : Board.audience
  ; author : author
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

(* The [delivery_failure] and [delivery] codecs are not listed here. They
   serialize this module's own durable ledger and no caller outside it ever
   named one -- exporting them offered a second way to read and write the
   ledger's shape beside the operations that own it. *)

val judgment_to_yojson : judgment -> Yojson.Safe.t
val judgment_of_yojson : Yojson.Safe.t -> (judgment, string) result

val visit_to_yojson : visit -> Yojson.Safe.t
val visit_of_yojson : Yojson.Safe.t -> (visit, string) result
(** The one wire shape of a visit. The partition ledger's progress and a
    failed candidate's [last_visit] both use it. *)

val validate_visit : context:string -> visit -> (unit, string) result
(** Every string of a visit is nonblank. [context] prefixes the error. *)

val signal_to_yojson : Board_dispatch.board_signal -> Yojson.Safe.t
(** The stored signal. Its identity and wire format are independent of the
    Keeper that reads it. *)

val judgment_signal : candidate -> Yojson.Safe.t
(** The current signal as both judges see it. A [Thread_participants]
    reply reaches discovery only after the direct routes for the post and
    parent authors were handled. Expose that relation without looking up or
    sending the earlier comment or its author. *)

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
    [candidate_id] and {!judgment_signal}, plus a [keeper_role] projection containing
    only the Keeper name and normalized Board interests. *)

val singleton_judgment_request : candidate -> (Yojson.Safe.t, string) result
(** Build the one-item exact-flow input from the current candidate signal and
    projected Keeper role. [candidate_id] and [signal] come from the candidate,
    so they cannot disagree with durable identity. Post/comment history,
    instructions, runtime/task identity, and mention targets do not cross this
    boundary. *)

val of_board_signal :
  meta:Keeper_meta_contract.keeper_meta ->
  author:author ->
  recorded_at:float ->
  Board_dispatch.addressed_board_signal ->
  candidate
(** Call after [Keeper_board_audience.route_for_keeper] returns
    [Judge_discoverable] for this Keeper and signal. For [Thread_participants]
    replies, that route establishes that the Keeper did not write the parent
    comment. This constructor uses the recorded audience and signal without
    re-reading or retaining mutable Board thread history. *)

val author_of_signal :
  base_path:string -> Board_dispatch.board_signal -> (author, string) result
(** Who wrote [signal], read from this workspace's Keeper registry and stored
    Keeper metadata ({!Keeper_world_observation_board_signal.author_of_name}).
    Stored metadata that cannot be listed is an [Error]: an unknown author is
    not taken for a human. *)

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

val field :
  context:string ->
  string ->
  (string * Yojson.Safe.t) list ->
  (Yojson.Safe.t, string) result
(** [field ~context key fields] returns the value bound to [key], or an
    error naming the missing field. *)

val nonempty_string_json : context:string -> Yojson.Safe.t -> (string, string) result
(** A string that is not empty. *)

val finite_float_json : context:string -> Yojson.Safe.t -> (float, string) result
(** A finite number, written as a float or an integer. *)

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
    judgment or a judgment failure this build cannot read. With any such row the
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
    Keeper, so a later Keeper of the same name starts without its
    candidates. *)

val record : base_path:string -> candidate -> record_result
(** Validate the complete current candidate invariant before changing the
    durable ledger. *)

(* [record_delivery_failure] is called from [consume_judged] and
   [consume_failed] in this module, on the branch where the event queue
   answers [Identity_conflict] or [Storage_error]. Those are the only places a
   [delivery_failure] is constructed, so a caller outside holds none to
   record. *)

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
    seen. A candidate whose judgment failed, or a missing one, is an
    [Error]. *)

val record_judgment_failure :
  base_path:string ->
  candidate:candidate ->
  judgment_failure ->
  (candidate, string) result
(** Record the failure of the walk that judged a [Pending] candidate.
    Repeating the same failure changes nothing, also after it was consumed.
    Another failure, a judged candidate, or a missing one is an [Error]: a
    failed candidate is never walked again, and no transition leaves
    [Judgment_failed] for [Pending]. *)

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
  | Delivery_held of delivery_failure
      (** The candidate's private receipt is unavailable or conflicts.
          The judgment keeps its failure evidence. Other candidates can
          still be delivered. *)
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
    function's read and its write is reported the same way. A shared queue
    or candidate store failure remains an [Error]. *)

type failure_consumption =
  | Failure_consumed of
      { candidate : candidate
      ; wake : Keeper_stimulus_wake_policy.stimulus_wake_policy option
          (** The laws' timing for the event put in the owner's queue
              ([Board_attention_ambient] from [System_sender]); [None] when
              no event was put in. The caller applies it. *)
      }
      (** The candidate is [Consumed (Failed_and_delivered _)]. *)
  | Failure_delivery_failed of delivery_failure
      (** The owner queue refused the event. The candidate stays
          [Judgment_failed] and records this as its [last_delivery_failure]. *)
  | Failure_parent_unreadable of string
      (** The parent post could not be read. Nothing was written. *)

val consume_failed :
  base_path:string -> candidate -> failed_state -> (failure_consumption, string) result
(** Deliver a judgment failure in place of a judgment (RFC R4). A
    Keeper-written event is consumed as [Keeper_authored_not_forwarded]
    before the parent post is read; a parent no Keeper may discover is
    consumed as [Parent_not_discoverable]. Otherwise a Board-attention event
    with [Judgment_failed] admission goes to the owner's queue under the
    candidate id, at the urgency the laws give, and the candidate is
    consumed after it. This function never requests an owner wake. An
    [Error] is a candidate-ledger failure. *)

val record_and_wake :
  base_path:string -> candidate -> (record_acceptance, string) result
(** Persist the exact candidate, then request the per-Keeper judgment worker.
    The durable row is authoritative: an unregistered worker is a typed,
    successful deferral recovered by worker startup drain. A failed or
    consumed duplicate needs no wake. This function never invokes the model judge. *)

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
    Consumed row named in [open_partition_candidates] also stays: callers
    include every surviving partition row (open or not-yet-pruned [Settled]),
    because settling or blocking reads the row and removing a [Consumed] row
    while its [Settled] receipt remains lets a late [record] re-insert
    [Pending] into a mutual pin. A ledger with rejected rows is never rewritten.
    Returns the number of removed rows, [0] when nothing changed. *)

val dirname : string
(** The directory candidates sit in below [<base>/.masc]. *)
