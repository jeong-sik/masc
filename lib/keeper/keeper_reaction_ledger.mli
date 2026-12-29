(** Durable keeper stimulus -> reaction ledger.

    Queue-visible stimuli and queue transition reactions are
    written to a replayable JSONL store under
    [.masc/keepers/<keeper>/reaction-ledger/<generation>/YYYY-MM/DD.jsonl].
    The generation namespace is a hard boundary: older stores are neither read
    nor written by this module. Ask {!store_dir} for the path rather than
    spelling the generation out. *)

type stimulus_kind =
  | Board_signal
  | Bootstrap
  | Schedule_due  (** Scheduled automation due wake for a specific keeper *)
  | Connector_attention
      (** Ambient connector message wake *)
  | Hitl_resolved
  | Ask_answered  (** HITL resolution delivered as an ordinary Keeper wake. *)
  | Completion_authority_rejected
      (** System completion authority rejected Keeper evidence. *)
  | Task_outcome
      (** The approval twin: a completion authority approved the Keeper's
          submitted evidence. Terminal — no repair, no resubmission. *)
  | Task_cancelled
      (** Another Keeper cancelled a Task this Keeper authored. *)
  | Workspace_message
      (** A committed workspace message named this Keeper. *)
  | Delegate_completed
  | Fork_completed
  | Check_run_finished
  | Tool_result_ready
  | Patchbay_event
      (** A patchbay cable delivered an event to this Keeper
          ({!Keeper_event_queue.Patchbay_event}). *)

type reaction_kind =
  | Turn_started
  | Turn_finished
      (** The turn the stimulus opened reached its boundary. Carries the turn's
          own {!Turn_disposition.t}; this ledger records what the turn
          boundary decided and never decides it. *)
  | Event_queue_ack
  | Event_queue_cancelled

type reaction_decode_error = Unknown_reaction_kind of string
type row_quarantine_reason

module Turn_disposition :
  module type of struct
    include Keeper_reaction_ledger_wire.Turn_disposition
  end

val install_state_change_observer :
  (base_path:string -> keeper_name:string -> stimulus_kind -> unit) -> unit
(** Install the process-wide non-yielding observer invoked after a direct
    stimulus, turn-start or turn-finish row append succeeds, with the
    workspace, Keeper and stimulus kind of the row. Observer failures are logged and
    never change the already persisted ledger result. Transition-outbox
    reactions are followed by event-queue retirement persistence, whose own
    observer reports them. *)

val digest_id : string -> string -> string
(** [digest_id prefix payload] is the durable event id: [prefix], a colon, and
    the SHA-256 of [payload] in full hex. Readers recompute and compare it, so
    a collision is a replay decision rather than a display artefact. *)

val schema : string
(** The schema string current rows carry. Readers reject any other value, so
    a test that spells the generation out is asserting against a literal the
    writer can move without it. *)

val location : base_path:string -> keeper_name:string -> Dated_jsonl.Store.location
(** The listed store for this keeper, generation included. An unstable
    owner path raises [Invalid_argument]. Read evidence with the checked
    iteration function below. *)

val iter_all_entries_result :
  base_path:string -> keeper_name:string -> (Dated_jsonl.recent_entry -> unit) ->
  (unit, Dated_jsonl.read_error) result
(** A misplaced ledger makes the observation unavailable. Otherwise use
    {!Dated_jsonl.iter_all_entries_result}, including its partial-read rules. *)

val store_dir : base_path:string -> keeper_name:string -> string
(** Where rows are written and read, generation included. A reader that
    rebuilds this path itself keeps looking at the old namespace after a
    generation bump and sees an empty store rather than an error. *)

val stimulus_kind_to_string : stimulus_kind -> string
val reaction_kind_to_string : reaction_kind -> string
val row_quarantine_reason_to_string : row_quarantine_reason -> string

val stimulus_kind_of_string : string -> stimulus_kind option
(** Inverse of {!stimulus_kind_to_string}.  Strings outside the closed sum
    (schema drift / corruption) map to [None].  Summary classification parses
    through this and matches the variant exhaustively, so adding a stimulus
    variant forces the classifier to be updated. *)

val stimulus_payload_preview : Keeper_event_queue.stimulus_payload -> string
(** One line that names what a queued stimulus is: its kind and the ids, or the
    first 256 bytes of a Board title, that identify it. A patchbay event's
    line is the first 256 bytes of its sentence and nothing else: the Keeper
    reads this line, and the event id is patchbay structure it does not need.
    The ledger stores the line as [payload_preview]; a running turn is shown
    the same line for a row that arrived while it ran
    ({!Keeper_arrived_stimuli}). *)

val reaction_kind_of_string : string -> (reaction_kind, reaction_decode_error) result
(** Closed inverse of {!reaction_kind_to_string}. Strings outside the current
    reaction algebra return a typed decoder error and can never become a
    current reaction. *)

val stimulus_id_of_event_queue : Keeper_event_queue.stimulus -> string
(** Stable id derived from the event queue stimulus payload. Scheduled wakes
    preserve the enclosing schedule occurrence [post_id] exactly. *)

val stimulus_kind_of_event_queue : Keeper_event_queue.stimulus -> stimulus_kind
(** Canonical typed source kind for exact one-shot delivery evidence. *)

val record_event_queue_stimulus :
  base_path:string -> keeper_name:string -> Keeper_event_queue.stimulus -> unit
(** Append a [record_kind="stimulus"] row for an enqueued stimulus. *)

val record_event_queue_turn_started :
  base_path:string -> keeper_name:string -> Keeper_event_queue.stimulus -> unit
(** Append a turn-entry reaction. The writer fixes the reaction kind so callers
    cannot manufacture transition evidence. *)

val record_event_queue_turn_finished :
  base_path:string ->
  keeper_name:string ->
  disposition:Turn_disposition.t ->
  Keeper_event_queue.stimulus ->
  unit
(** Append the closing half of {!record_event_queue_turn_started}. Without it a
    stimulus's evidence ends at "a turn started", and what the turn did is
    recovered by comparing that timestamp against the keeper's calls -- a
    reconstruction rather than a record. [disposition] is the turn boundary's
    own outcome; this writer does not classify. *)

val project_event_queue_transition_outbox_result :
  base_path:string ->
  keeper_name:string ->
  expected_transition_id:string ->
  (unit, string) result
(** Read the sole durable event-queue transition outbox, append every source in
    exact order, then retire that same transition. [expected_transition_id]
    binds the outbox read to the transfer whose target the recovery caller
    already projected; a newer transition remains authoritative. Callers
    supply no receipt, stimulus, source index, or outbox record, so transition
    evidence can only originate from the event-queue SSOT. Persistence failures
    remain explicit [Error]. Retries are logically idempotent through
    deterministic per-source event ids. *)

val schedule_occurrence_receipt_result :
  base_path:string ->
  keeper_name:string ->
  occurrence_id:string ->
  (Keeper_event_queue_state.projected_disposition_witness option, string) result
(** Read the exact durable receipt for a consumed scheduled occurrence after
    its queue witness has been retired. [None] means the file is absent;
    unreadable, malformed, and mismatched receipts are errors. The lookup
    checks the occurrence's hashed path under the canonical owner and
    refuses misplaced files under obsolete nested runtime directories. *)

type event_queue_reaction_evidence =
  { keeper_name : string
  ; stimulus_id : string
  ; stimulus_seen : bool
  ; turn_started_seen : bool
  ; turn_finished : Turn_disposition.t option
      (** The latest attempt's disposition by [recorded_at]; [None] when no
          turn the stimulus started has reached its boundary. *)
  ; event_queue_ack_seen : bool
  ; event_queue_cancelled_seen : bool
  ; turn_started_recorded_at : float option
  ; turn_finished_recorded_at : float option
  ; event_queue_ack_recorded_at : float option
  ; event_queue_cancelled_recorded_at : float option
  ; latest_recorded_at : float option
  ; matched_record_count : int
  ; quarantined_record_count : int
  }

type event_queue_reaction_evidence_outcome =
  | Evidence_complete of event_queue_reaction_evidence
  | Evidence_quarantined of
      { evidence : event_queue_reaction_evidence
      ; first_reason : row_quarantine_reason
      }

type event_queue_reaction_evidence_error =
  | Evidence_invalid_stimulus_id
  | Evidence_read_error of Dated_jsonl.read_error

val event_queue_reaction_evidence_error_to_string :
  event_queue_reaction_evidence_error -> string

val event_queue_reaction_evidence_result :
  base_path:string ->
  keeper_name:string ->
  stimulus_id:string ->
  (event_queue_reaction_evidence_outcome, event_queue_reaction_evidence_error) result
(** Exact-id delivery scan over the complete keeper-local ledger. Matching
    semantic-invalid rows produce {!Evidence_quarantined}. Syntax-invalid rows
    and parseable rows without the queried identity remain visible through the
    operator summary, but cannot be attributed to this occurrence and therefore
    do not become its negative evidence. Exact ACK and accepted-cancellation
    terminals remain distinct typed evidence. Empty query identities and
    storage failures remain typed errors. *)

val event_queue_reaction_evidence_batch_result :
  base_path:string ->
  keeper_name:string ->
  stimulus_ids:string list ->
  ( (string * event_queue_reaction_evidence_outcome) list
  , event_queue_reaction_evidence_error )
  result
(** Build exact evidence for every requested stimulus identity from the
    keeper-local ledger. Duplicate identities are collapsed while preserving
    first-request order. This is the request-level projection seam for bounded
    dashboards: rendering N rows for one Keeper performs one ledger read, not
    N. An empty identity rejects the whole batch with
    {!Evidence_invalid_stimulus_id}; an empty query list returns [Ok []].

    The read is incremental. A day file is append-only, so the accumulators
    and the per-file cursors are kept between calls and only what the ledger
    gained is folded in. A stimulus identity asked about for the first time
    cannot be answered from a partial read, so it restarts every tracked
    accumulator from a complete read - the same full scan as before, once per
    identity rather than once per call. Removed files, replaced identities,
    shrinkage and same-size metadata changes rebuild the Keeper's answer
    from a complete read. New files and appended bytes remain incremental.

    What is kept is one accumulator per identity the caller has asked about,
    never the ledger and never every identity in it. A read failure drops that
    Keeper's cache and returns {!Evidence_read_error}; callback exceptions
    also discard the partially updated cache and propagate unchanged.
    Native file reads and the cache mutex run in a system thread for Eio
    callers; non-Eio callers retain direct execution. The worker path uses
    the native incremental reader, without Eio filesystem operations. *)

type turn_attempt =
  { attempt : int
      (** Oldest [turn_started] first, numbered from 1. *)
  ; started_at : float
      (** [recorded_at] of this attempt's [turn_started] row. *)
  ; disposition : Turn_disposition.t option
      (** [None]: no [turn_finished] row paired with this attempt, so the
          attempt's outcome is not recorded. The reason is not inferred. *)
  ; finished_at : float option
      (** [recorded_at] of the paired [turn_finished] row; [None] exactly
          when [disposition] is. *) }

val turn_attempts_of_rows :
  not_before:float option ->
  started_at:float list ->
  finished_at:(float * Turn_disposition.t) list ->
  turn_attempt list
(** The pairing rule of {!event_queue_turn_attempts_result} as a pure
    function over the two [recorded_at] lists, each in ascending order.
    [not_before] drops starts at or after it before pairing; [None] drops
    nothing. Exposed so the rule is tested on exact timestamps, which the
    writers' own clock cannot be told to produce. *)

type turn_attempts_outcome =
  | Attempts_complete of turn_attempt list
  | Attempts_quarantined of
      { attempts : turn_attempt list
      ; quarantined_record_count : int
      ; first_reason : row_quarantine_reason
      }

val event_queue_turn_attempts_result :
  not_before:float option ->
  base_path:string ->
  keeper_name:string ->
  stimulus_id:string ->
  (turn_attempts_outcome, event_queue_reaction_evidence_error) result
(** Every turn attempt one stimulus opened, unfolded. The evidence projection
    above folds a stimulus's [turn_finished] rows into the latest disposition;
    a redelivered wake needs the opposite - each attempt with the boundary
    that closed it, or none - because every attempt appends under the same
    deterministic event id and only [recorded_at] tells them apart.

    Each [turn_finished] row pairs with the nearest earlier [turn_started] row
    that is still unpaired. An unpaired [turn_started] row is an attempt whose
    boundary was not reached ([disposition = None]). Rows are read in
    [recorded_at] order; nothing is collapsed.

    [not_before] leaves out the calling turn's own entry row: attempts whose
    [started_at] is at or after it are not returned. [None] excludes nothing,
    for a caller whose entry row is not written yet when it reads. Rows the
    decoder refuses are not this stimulus's evidence and produce
    {!Attempts_quarantined} rather than an error, as in the projection. A
    line that is not JSON cannot be attributed to any stimulus and is
    skipped. Empty identities and storage failures are typed errors. The
    read covers the whole ledger and writes nothing. The file read runs in
    a system thread for Eio callers. *)

val event_queue_delivery_seen_for_source_result :
  base_path:string ->
  keeper_name:string ->
  post_id:string ->
  stimulus_kind:stimulus_kind ->
  (bool, event_queue_reaction_evidence_error) result
(** Return [true] when the exact durable source has either started a turn or
    reached an accepted queue terminal (ACK, transfer, or cancellation).
    This is the restart fence for one-shot delivery producers: a terminally
    cancelled or transferred source must not be recreated on startup. Invalid
    matching rows do not become positive evidence; read failures remain
    explicit so callers can conservatively replay. *)

type incomplete_delivery_evidence =
  { malformed_row_count : int
  ; semantic_invalid_row_count : int
  ; first_reason : row_quarantine_reason
  }
(** The rows of a read window that could not be read as delivery evidence:
    lines that are not JSON, rows the current decoder refuses, and the reason
    of the first one in file order. *)

type strict_delivery_evidence_error =
  | Delivery_evidence_unavailable of event_queue_reaction_evidence_error
  | Evidence_incomplete of incomplete_delivery_evidence

val strict_delivery_evidence_error_to_string : strict_delivery_evidence_error -> string

type strict_source_delivery_snapshot

val strict_source_delivery_snapshot_result :
  base_path:string ->
  keeper_name:string ->
  since:float ->
  (strict_source_delivery_snapshot, strict_delivery_evidence_error) result
(** One owned canonical read for a batch of recovery identities, using the
    same append-validated file evidence and window as the single-source reader.
    Positive [since] uses UTC-day granularity through all later partitions;
    nonpositive [since] reads the whole store. Delivery cannot predate its
    answer, so earlier day partitions are outside a positive answer's window.
    The immutable snapshot retains exact typed positive sources and
    incomplete-row evidence; it never retains raw answer or reaction bodies.
    Reuse only within the owning recovery pass and identical Keeper/window.
    It is an observation, not permission to enqueue without the queue
    owner's fresh once-only check. *)

val strict_source_delivery_snapshot_rows : strict_source_delivery_snapshot -> int
(** Every row of the snapshot's window, readable or not. *)

val strict_source_delivery_snapshot_incomplete :
  strict_source_delivery_snapshot -> incomplete_delivery_evidence option
(** [None] when every row of the window was read as delivery evidence.
    Otherwise the rows {!source_delivery_seen_in_snapshot} reports as
    {!Evidence_incomplete} for each source the window does not prove. A check
    before a start reads it to refuse a ledger on which the strict readers
    would refuse every once-only wake they cannot prove delivered. *)

val source_delivery_seen_in_snapshot :
  strict_source_delivery_snapshot ->
  post_id:string ->
  stimulus_kind:stimulus_kind ->
  (bool, strict_delivery_evidence_error) result
(** Pure lookup: exact positive proof survives unrelated invalid rows; absence
    requires a snapshot whose own window was read completely valid. Later
    ledger writes do not change it. *)

val retained_board_result :
  base_path:string -> keeper_name:string ->
  Keeper_event_queue.stimulus -> (Keeper_event_queue_transition_laws.Retained.result, string) result
(** Look up source-bearing Board transitions retained by an older release.
    Only an exact, canonical receipt confirms the local handoff. *)

val retained_verdict_result :
  base_path:string -> keeper_name:string ->
  Keeper_event_queue.stimulus -> (Keeper_event_queue_persistence.retained_verdict, string) result
(** Match a displaced Task verdict against validated source-bearing
    transitions in this Keeper's retained ledger. Start-of-turn evidence
    cannot stand in for an exact terminal receipt. Incomplete negative
    evidence and two payloads for the same post both return errors. *)

val transfer_history :
  base_path:string -> keeper_name:string -> Keeper_event_queue_persistence.transfer_history
(** Read the destination's own archived evidence under its queue lock. *)

val event_queue_delivery_seen_for_source_strict_result :
  not_before:float ->
  base_path:string ->
  keeper_name:string ->
  post_id:string ->
  stimulus_kind:stimulus_kind ->
  (bool, strict_delivery_evidence_error) result
(** Scan owned current-generation rows through the canonical decoder. Exact
    valid turn-entry or accepted-terminal evidence returns [Ok true], even
    when unrelated rows are malformed or semantically invalid. Without
    positive evidence, any invalid row produces {!Evidence_incomplete}; only
    a complete valid scan can return [Ok false]. Empty identities and owned
    storage failures remain typed {!Delivery_evidence_unavailable} errors.
    This strict absence authority is for one-shot recovery; the permissive
    reader above and its existing callers retain their prior semantics.

    [not_before] is the request's submission time as a Unix timestamp. Only
    day partitions at or after its UTC calendar day are opened: a source's
    evidence cannot predate the request that produced it, so an older
    partition's torn write is not this source's evidence and must not turn its
    absence into an error. [0.] means no floor and scans the whole ledger.

    Reads from Eio fibers run on a system thread. The caller retains
    queue ownership and serializes access to the incremental cache. The
    read never queues behind a shared executor worker that may itself
    be waiting for the owner. Outside Eio the read runs inline. *)

val reaches_back_to_result :
  base_path:string -> keeper_name:string -> ts:float -> (bool, string) result
(** Whether the ledger still has a day file from the UTC day of [ts] or from an
    earlier one. Retention ([maintenance.jsonl_retention_days]) removes the
    oldest days, and a new storage generation starts without any. When the
    answer is [false], the proof of a delivery made around [ts] can be gone, so
    [Ok false] from {!event_queue_delivery_seen_for_source_strict_result} does
    not say that the delivery never happened. No day file is opened. *)

val summary_for_keeper :
  base_path:string -> keeper_name:string -> limit:int -> Yojson.Safe.t
(** Summarize the recent ledger rows for a keeper.  The summary is intentionally
    derived from the durable JSONL rows so an operator can see a stimulus that
    has not yet produced a turn or terminal reaction.
    ["latest_recorded_at_unix"] reports the maximum [recorded_at_unix] across
    all valid rows in the window (including repeated turn reactions on an
    existing stimulus), whereas ["latest_stimulus_id"] retains the stimulus
    identity of the last first-observed event in the window so duplicate replay
    rows cannot overwrite the stimulus watermark.

    [recent_row_limit] and [recent_start_row] bound activity and pending work.
    [quarantined_row_count] and [quarantine_reason_counts] cover all retained
    rows. [recent_quarantined_row_count] covers only the tail. A failed scan
    cannot establish that either count is zero. Removing a partition removes
    its evidence, without acknowledging a repair. *)

val fleet_summary_json :
  base_path:string ->
  keeper_names:string list ->
  owner_lifecycle:(keeper_name:string -> Keeper_event_queue_persistence.owner_lifecycle) ->
  limit_per_keeper:int ->
  Yojson.Safe.t
(** Summarize recent reaction-ledger state for a bounded keeper fleet. An
    unreacted scheduled occurrence is ordinary pending work when its ledger
    ID has exactly one observed durable scheduled entry, that entry matches,
    and the canonical owner lifecycle permits runnable or operator-retained
    work. A single entry's
    urgency may differ after reprioritization; two observed scheduled entries
    with the same ID are not an unambiguous witness. Other stimulus kinds still
    pending in the ledger fold remain actionable. Recoverable, fenced, unknown,
    unread, quarantined, or unmatched pending work still requires attention.
    The displayed ID cap is never used to decide the health verdict.
    A retained quarantine outside the activity window still degrades the
    fleet. The per-Keeper incidents name positions without exposing payloads.

    This is an occurrence-level, bounded, sequential observation. The existing
    ledger fold coalesces rows by stimulus ID and a reaction for an ID clears
    its pending state even if different sources share that ID; this summary
    cannot establish exact-entry identity or an atomic snapshot. Queue loading
    takes the owner lock and may compact an already-projected transition WAL;
    it does not logically change pending queue state. *)

val unavailable_fleet_summary_json : unit -> Yojson.Safe.t
(** Canonical empty fleet projection used when server state is unavailable.
    Kept here so schema and field ownership remain single-source. *)

module For_testing : sig
  val schedule_occurrence_receipt_path :
    base_path:string -> keeper_name:string -> occurrence_id:string -> string
end
