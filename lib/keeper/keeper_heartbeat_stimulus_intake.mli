(** Event-Layer stimulus intake for the keeper heartbeat loop.

    Admits a bounded batch of ready Event Layer stimuli from one durable
    snapshot. Payload families share queue order except for explicit
    owner-lane manual durable stimulus admission at persisted turn boundaries, and
    Connector attention, which admits only the first ready conversation.
    Scheduled requests share a batch under the reply-route rules documented
    on [heartbeat_event_intake]. The first successfully read/admitted source
    begins the compatible scope; an unreadable source remains queued without
    excluding later independent readable work.
    An unready input remains queued without blocking later ready work. *)

open Keeper_meta_contract
open Keeper_types_profile

(** [pending_board_event_of_stimulus ~meta_after_triage stim] wraps a
    stimulus into a pending board event, threading the keeper meta's
    continuity summary. A permanently absent row yields no observation. A queued signal
    whose original audience is unknown remains pending. *)
val pending_board_event_of_stimulus
  :  base_path:string
  -> meta_after_triage:keeper_meta
  -> Keeper_event_queue.stimulus
  -> (Keeper_world_observation.pending_board_event option, Keeper_world_observation_board_signal.board_unavailable) result

(** Intake observation for an Event-Layer stimulus. An unread
    Connector store cannot become an empty successful rendering: it retains the
    exact pending queue selection for a later heartbeat. A missing referenced
    Connector item retains only its own selection, allowing readable siblings.
    An unread canonical Ask store retains its exact selection without
    admitting delivery evidence. A missing Ask log, an absent Ask id, or an
    Open/Withdrawn resolution is terminal — the Ask store is append-only, so
    no later state can resolve the pointer — and the heartbeat loop
    acknowledges the exact pending selection instead of retaining it.
    Completion rejection authority is checked at intake: obsolete relations
    retire only their exact selection; unread authority retains it for retry.
    A Board read that established absence yields an empty observation; an
    unavailable source retains its selection. *)
type stimulus_intake_result =
  | Stimulus_observed of Keeper_world_observation.pending_board_event list
  | Stimulus_board_unavailable of Keeper_world_observation_board_signal.board_unavailable
  | Stimulus_connector_retry_later of Keeper_external_attention.read_error
  | Stimulus_connector_missing of string (** Missing event ID. *)
  | Stimulus_owner_mention_withdrawn of string
      (** Event ID of a post that called the owner. No cable brings posts of
          its channel any more, so it opens no turn and is acknowledged. *)
  | Stimulus_owner_mention_cable_unread of string
      (** The patches could not say. The selection is retained. *)
  | Stimulus_ask_retry_later of Keeper_ask_store.read_error
  | Stimulus_ask_missing of string (** Missing Ask ID. *)
  | Stimulus_ask_not_answered of string (** Open or withdrawn Ask ID. *)
  | Stimulus_fork_unavailable of string * string
  | Stimulus_completion_rejection_obsolete
  | Stimulus_completion_rejection_retry_later of string
  | Stimulus_invalid_verdict of string

(** Pure boundary for one rendered Board event. An unavailable source is
    retained; established absence yields an empty observation. *)
val classify_pending_board_event_result
  :  (Keeper_world_observation.pending_board_event option, Keeper_world_observation_board_signal.board_unavailable) result
  -> stimulus_intake_result

(** [pending_board_events_of_stimulus_result ~config ~meta_after_triage stim]
    renders [stim] into zero-or-one pending board events, reading every store
    through the intake's own [config]. An unavailable posts source
    returns [Stimulus_board_unavailable]; established absence is logged,
    counted and returned as an empty observation. *)
val pending_board_events_of_stimulus_result
  :  config:Workspace_utils.config
  -> meta_after_triage:keeper_meta
  -> Keeper_event_queue.stimulus
  -> stimulus_intake_result

type event_queue_intake_error =
  | Pending_selection_failed of string
  | Board_unavailable of Keeper_world_observation_board_signal.board_unavailable
  | Connector_read_failed of Keeper_external_attention.read_error
  | Connector_item_missing of string (** Missing event ID, not a whole-store failure. *)
  | Owner_mention_cable_unread of string (** Event ID of the retained post. *)
  | Ask_read_failed of Keeper_ask_store.read_error
  | Fork_result_unavailable of string * string
  | Completion_rejection_read_failed of string
  | Invalid_verdict of string

(** Map one durable event-queue payload to its typed turn trigger. A payload
    with no dedicated trigger returns [None]; completion-authority rejection
    has its own trigger and turn reason. *)
val event_queue_trigger_of_stimulus :
  Keeper_event_queue.stimulus -> Keeper_world_observation.event_queue_trigger option

val event_queue_intake_error_to_string : event_queue_intake_error -> string
val event_queue_intake_error_reason_label : event_queue_intake_error -> string

(** Only durable selection corruption/read failures count as a crashed cycle.
    Connector, unread-Ask, job result and completion rejection authority reads
    retain their source for retry. An invalid legacy verdict requires
    source repair and cannot contribute an observation, trigger or turn ACK.
    An unknown Board audience remains pending
    without claiming automatic recovery. These conditions retain
    the exact source without advancing Keeper failure state. A missing or
    unanswered Ask source is not a retry: the heartbeat loop acknowledges it
    as terminal, so it never surfaces here. A Board read that answers no row
    is not: the source is consumed. Other admitted sources may still dispatch
    in the same turn. *)
val event_queue_intake_error_counts_as_cycle_failure :
  event_queue_intake_error -> bool

(** [record_event_queue_stimulus_turn_started ~ctx ~keeper_name stim] writes
    a generic [Turn_started] reaction for an event-queue stimulus after the
    heartbeat scheduler has admitted a real keeper turn. Logs and swallows
    errors except [Eio.Cancel.Cancelled]. *)
val record_event_queue_stimulus_turn_started
  :  ctx:_ context
  -> keeper_name:string
  -> Keeper_event_queue.stimulus
  -> unit

val record_event_queue_stimulus_turn_finished
  :  ctx:_ context
  -> keeper_name:string
  -> disposition:Keeper_reaction_ledger.Turn_disposition.t
  -> Keeper_event_queue.stimulus
  -> unit
(** The closing half of {!record_event_queue_stimulus_turn_started}. A
    persistence failure is logged and does not abort the turn, for the same
    reason its opening half does not: the ledger records what happened and does
    not decide whether the keeper may continue. *)

(** Result of one heartbeat intake — accumulated pending board events
    after dedup and the source selections observed at intake. *)
type heartbeat_event_intake = {
  pending_board_events : Keeper_world_observation.pending_board_event list;
  source_batch : Keeper_heartbeat_source_batch.t;
  diagnostic_selection : Keeper_event_queue_state.pending_selection option;
  event_queue_intake_error : event_queue_intake_error option;
  event_queue_triggers : Keeper_world_observation.event_queue_trigger list;
  waiting_for_slack : bool;
      (** This snapshot held work pending app verification. *)
}

(** [observe_single_heartbeat_stimulus ~ctx ~meta_after_triage stim]
    counts a successful intake read. The exact selection remains queued until its terminal ACK.

    [?connector_attention_items]: for a [Connector_attention]
    stimulus, a preloaded (event_id, item) association to resolve [stim]'s
    recorded item from, preserving a typed read failure instead of admitting
    an empty source. Otherwise it uses a fresh
    {!Keeper_external_attention.load_events_result} scan. The caller supplies this
    when reading a batch of Connector_attention stimuli (the primary plus
    same-conversation companions) so the whole batch costs one scan
    ({!Keeper_external_attention.recorded_items_by_event_ids}) rather than
    one scan per stimulus. Omitted (or [None]), this falls back to the
    original one-id-at-a-time lookup — unchanged for every non-batched
    call. Ignored for every other payload kind.

    [?ask_rows] is the batch's strict canonical Ask snapshot, including read
    failure or missing-log evidence. An omitted value loads a fresh snapshot.
    Only [Ask_answered] consumes this snapshot.

    A completion rejection is projected only after an authoritative intake-time
    check of its exact payload and this Keeper's current Task ownership.
    Obsolete rejections are retired by exact queue selection without a turn;
    unread authority retains the selection and does not block other sources.
    This check linearizes intake, not later provider rounds or Task mutations. *)
val observe_single_heartbeat_stimulus
  :  ctx:_ context
  -> meta_after_triage:keeper_meta
  -> ?connector_attention_items:((string * Keeper_external_attention.item) list, Keeper_external_attention.read_error) result
  -> ?ask_rows:(Keeper_ask_store.rows_snapshot, Keeper_ask_store.read_error) result
  -> Keeper_event_queue.stimulus
  -> stimulus_intake_result

val available_selections
  :  base_path:string
  -> keeper_name:string
  -> (Keeper_event_queue_state.pending_selection list * bool, string) result
(** A stable subsequence of the ranked delivery snapshot and whether Slack
    verification held any conversation. No queue entry is consumed. *)

(** [ready_hitl_resolution_peek ~base_path ~keeper_name] returns the first
    queued [Hitl_resolved] whose approval has left the pending map and is for a
    turn ({!Keeper_scheduling_laws.Decision_line.whose}), without
    consuming the queue entry (#28809). A turn woken by a different stimulus
    projects this durable resolution as cycle context so the host
    replay is not starved behind the queue position; the untouched entry is
    later retired by [reconcile_spent_selection] once its grant is spent. An
    approved resolution with no durable record behind it is not projected;
    its entry is retired when the queue reaches it. A resolution whose
    continuation slot is settled (recorded, or failed after the provider
    answered) is not projected either: the model has seen its outcome, and
    re-delivering it is the loop of #32956. *)
val ready_hitl_resolution_peek
  :  base_path:string
  -> keeper_name:string
  -> Keeper_event_queue.hitl_resolution option

type spent_selection_reconciliation =
  | Selection_actionable
  | Spent_grant_replay_acknowledged
      (** A queued decision left the queue without a turn: its continuation is
          settled, or a person called off the chat request that stopped for it. *)
  | Tool_result_hint_retired
      (** Retire just the hint when the receipt was ACKed, a fenced
          attempt disabled its wake, or the route cannot consume it.
          An unread result remains available to an eligible client. *)
  | Absent_grant_retired of
      { approval_id : string
      ; absence : Keeper_approval_queue_result.resolution_absence
      }
      (** the store has no resolution behind the queued approval; the entry
          was acknowledged without a turn *)

type tool_result_outbox_view

val tool_result_outbox_reader
  :  config:Workspace_utils.config
  -> keeper_name:string
  -> unit
  -> (tool_result_outbox_view, string) result
(** One read of the Keeper's meta and unowned tool-result outbox, taken on the
    first call and returned by every later call. Turn entry makes one reader
    and checks all its [Tool_result_ready] rows against it, instead of loading
    the whole outbox once per row. A receipt acknowledged after the read still
    counts as pending for that reader. *)

val reconcile_spent_selection_with
  :  tool_result_outbox:(unit -> (tool_result_outbox_view, string) result)
  -> config:Workspace_utils.config
  -> keeper_name:string
  -> behind:Keeper_event_queue_state.pending_selection list
  -> Keeper_event_queue_state.pending_selection
  -> ( spent_selection_reconciliation * Keeper_event_queue_state.pending_selection list
       , string )
       result
(** {!reconcile_spent_selection} with a [Tool_result_ready] row checked against
    [tool_result_outbox]. [behind] are the rows listed after this one, and the
    answer holds those of them that are still queued. [Tool_result_hint_retired]
    takes every [Tool_result_ready] row of [behind] that is spent too, in the
    same queue commit. Every other answer returns [behind] as it was. *)

val reconcile_spent_selection
  :  config:Workspace_utils.config
  -> keeper_name:string
  -> Keeper_event_queue_state.pending_selection
  -> (spent_selection_reconciliation, string) result
(** An approved Gate resolution is acknowledged once its one-shot grant is
    consumed, because the replay then authorizes nothing and a turn spent on it
    can only re-read the same entry. That path takes no lock: consumption is
    monotonic, so a consumed state cannot revert to usable. A read error leaves
    the selection actionable rather than discarding a possibly live grant. A
    store answer that says nothing stands behind the entry
    ([Keeper_approval_queue_result.resolution_absence]) retires it as
    [Absent_grant_retired]: reading again cannot change that answer, and a
    turn spent on it fails at the same replay lookup every cycle.

    A chat request that stopped for an approval reads the decision from the
    approval store. The row stays while that request can still take the
    decision. Once the request has received it, or a person called the request
    off, the row leaves without a turn. When the request ended in any other way
    before it received the decision, the decision is a turn's. [Error] when the
    approval or the stored run of that request cannot be read, or when that
    request can still take the decision: the row stays.

    Tool-result hints check the current route before reading the outbox. An
    unreadable Codex receipt retains its selection. A receipt ACKed elsewhere,
    a held wake, or an unsupported route retires just the hint without
    a model turn or receipt ACK; unsupported routes never read its body. *)

(** [heartbeat_event_intake ~ctx ~meta_after_triage] reads one exact durable queue snapshot in queue
    order, until the configured number of sources is admitted, a hard error
    occurs, or the snapshot ends. Retiring an absent Board source or a spent grant does not
    admit work into the turn, so it does not spend an admission slot either.
    The admission limit does not bound read attempts: when every eligible source
    is unavailable or retired, intake scans all of them. The Connector ID limit
    bounds requested IDs, not bytes read from the attention store.

    Connector attention keeps a routing boundary: only members of the first ready
    [Connector_attention] conversation are eligible, and only the selected
    batch is projected. Other connector conversations remain queued. Ready
    [Hitl_resolved] inputs share a turn only as an ordered cohort of fresh
    approvals with the same exact reply route, or an explicit no-reply
    partition: either nonterminal host replays, or reviewed calls that the
    Keeper makes itself. Rejections, recovery, terminal operations and other
    model-issued ones continue individually. The first incompatible ready
    HITL input fences later HITL inputs for this turn; unready inputs do not.
    Each member keeps its own exact grant and continuation receipt.
    A readable fork completion gets one turn on its exact original route.
    An unreadable fork remains pending and does not reserve the batch.
    Scheduled requests without result delivery share the unrouted general batch;
    they cannot remove another source's captured reply route. Requests
    with result delivery share a batch only with scheduled requests for the same
    exact reply route, preserving thread and reply-message coordinates.
    Admission follows durable queue order, including urgency ordering and
    checkpoint rotation, so batch composition is deterministic and can depend
    on that order. A Slack thread takes only its own inputs. Its approvals
    have a separate exact-route partition. When no existing turn authority
    can serve an exclusive Slack or fork turn, scheduled requests take
    precedence. At a periodic boundary this includes carry in queue order.
    A resumed runtime lane keeps the original order.
    General sources may join other connector attention under the
    existing continuation rule: a default reply route exists only when every
    admitted member has a routable channel in the same conversation. It uses
    the last member's route in intake order; a channel-less general source
    leaves that default unset. Every
    exact occurrence remains continuation input until the turn completes or it
    is withdrawn; batching does not retire a request based on its message text.
    [source_batch] carries all exact admitted selections. Payloads and counts
    are derived from that batch. [diagnostic_selection] retains a withdrawn
    or failed source separately; it is never an admitted batch member merely
    because it is attached to an intake error.

    The selected observations are merged using [same_board_event_identity]:
    comments preserve exact comment IDs and edits preserve content update times,
    so separate sources on one post remain visible. A
    [Hitl_resolved] stimulus remains queued until its exact approval id has
    left the pending map and the chat request that asked can no longer take the
    decision, while later ready stimuli can still be selected.
    A Connector read that fails keeps that exact source pending and sets
    [event_queue_intake_error]. It does not prevent other selections in the
    same snapshot from being admitted and dispatched. An unread Ask store
    behaves the same way. A missing Ask log, an absent Ask id, or an
    Open/Withdrawn resolution is terminal under the append-only Ask store:
    the exact pending selection is acknowledged (like a Board source with no
    remaining observation), sets no intake error, and does not spend an
    admission slot. A later recorded answer reaches the Keeper through answer
    recovery, which enqueues a fresh pointer. *)
val heartbeat_event_intake
  :  ctx:'a context
  -> meta_after_triage:keeper_meta
  -> heartbeat_event_intake

val intake_for_wake :
  wake:Keeper_world_observation.cycle_wake -> ctx:'a context ->
  meta_after_triage:keeper_meta ->
  heartbeat_event_intake
(** Use the actual authority of the current cycle. At a periodic boundary
    a carried row keeps its place relative to scheduled deliveries.
    [heartbeat_event_intake] above reads at the periodic boundary. *)

(** A [now] or [steer] cable may already have delivered before the Keeper's
    fiber started. This read is a wake hint only and admits no sources. A row
    that opens no turn of this Keeper ({!Keeper_person_wake}) is no hint. *)
val immediate_patchbay_pending : ctx:'a context -> keeper_name:string -> bool

(** During the proactive startup delay, take only currently ready immediate
    Patchbay deliveries. Re-read the durable queue on the Owner lane. Other
    rows retain their normal cadence and the Board cursor does not advance. *)
val warmup_intake : ctx:'a context -> meta_after_triage:keeper_meta -> heartbeat_event_intake

