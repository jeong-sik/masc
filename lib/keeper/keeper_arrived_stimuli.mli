(** Queue rows that reached a Keeper's queue while one of its turns was running.

    The queue is read when a turn starts. A row that arrives afterwards waits
    for the turn to end, and a turn that runs for hours keeps it waiting for
    hours. This module
    picks the rows a later provider round can show and renders them. It opens
    no file and writes nothing: the caller passes the reader, the queue stays
    the only authority, the row stays queued, and it starts its own turn after
    this one ends as before. *)

(** Inbound queue handling mode for a stimulus arriving while a turn runs.
    - [Steer]: an urgent human, connector, interrupt or explicitly routed add-on
      signal shown at the next tool boundary, ahead of non-steering rows.
      Queue priority alone does not confer steering authority: a patchbay row
      steers only when a [steer] cable delivered it (the [pe_cue] of
      {!Keeper_event_queue.patchbay_event}). A row an operator transfers to
      another Keeper keeps its cue.
    - [FollowUp]: own-async completion, due work or a channel message that is
      not urgent, queued to run immediately after the active turn finishes.
    - [Coalesce]: ambient/low-urgency stimulus batched into the next staggered
      tick or periodic boundary without interrupting the active turn. *)
type inbound_queue_mode =
  | Steer
  | FollowUp
  | Coalesce

val inbound_mode_of_stimulus : Keeper_event_queue.stimulus -> inbound_queue_mode

val usable_wake_input : Keeper_event_queue.stimulus -> bool
(** Whether the row can ask for a cycle: its times are finite
    ({!Keeper_event_queue_time.finite}) and a Task verdict row is well formed
    ({!Keeper_verdict_input.check}). A row that is not stays in the queue for
    inspection and asks for no cycle. *)

val follows_up_at_once : Keeper_event_queue.stimulus -> bool
(** Whether the row is {!usable_wake_input} and [Steer] or [FollowUp]. Once a
    cycle has acknowledged its batch, the heartbeat starts the next cycle for
    such a row without sleeping, if the row can open a turn
    ({!Keeper_person_wake.opens_a_turn}, {!Keeper_channel_row.opening}). *)

val wakes_at_tick : Keeper_event_queue.stimulus -> bool
(** Whether the row is {!usable_wake_input} and its wake is [Now] or
    [At_tick] ({!Keeper_stimulus_wake_policy.effective_urgency}): the
    heartbeat's sleep ends at the Keeper's next tick for it. A row that is
    neither this nor {!follows_up_at_once} waits for the periodic boundary,
    or for a wake signal. *)

val inbound_queue_mode_to_string : inbound_queue_mode -> string

type row =
  { arrival : int64
    (** The entry number the queue gave the row when it admitted it
        ([Keeper_event_queue_state.pending_selection.arrival]). It names the row
        for as long as the row is queued. *)
  ; urgency : Keeper_event_queue.urgency
  ; mode : inbound_queue_mode
    (** Typed queue mode classifying mid-turn steer vs post-turn follow-up vs
        coalesced batching. *)
  ; arrived_at : float
    (** In the running turn's preview, use the observed arrival of an active
        add-on cue when available. The patchbay pass that wrote the row may
        have begun before the run. *)
  ; preview : string
    (** The ledger description plus the output and evidence identifier of a
        verified add-on cue. The signed body stays in the evidence store. *)
  ; receipt_id : string option
    (** The identity of the retained tool result the row points at, for a
        [Tool_result_ready] row. [None] for every other row. *)
  }

val max_rows_per_round : int
(** How many rows one round lists. A round that finds more lists this many and
    leaves the rest for the next round; no row is dropped. *)

type round =
  { listed : row list  (** Oldest arrival first. *)
  ; later : int  (** Unseen rows this round did not list. *)
  }

val next_round :
  run_started_at:float ->
  shown:int64 list ->
  Keeper_event_queue_state.pending_selection list ->
  round
(** The rows of the queue that arrived after [run_started_at] and whose
    [arrival] is not in [shown]. Rows that arrived before the run began are not
    listed: the turn's first request already carried what the queue held. *)

val render :
  now:float ->
  ?receipt:(string -> Keeper_client_tool_outbox.Summary.t option) ->
  round ->
  string option
(** The block text, or [None] when nothing is listed. It states how many rows
    arrived and that they stay queued; it gives each row's urgency, age and
    description.

    For a routed Board comment with readable identities, the preview gives
    the post and comment arguments for [masc_board_post_get]. These name
    the queued comment, even when another comment has the same author and
    title. The caller filters rows by readership before projection. The
    preview does not copy the comment body, grant access or consume the row.

    A [Tool_result_ready] row points at its receipt by SHA-256, a number the
    model never held. [receipt] resolves that identity: when it answers, the
    row's line goes on with the receipt's [call_id], [tool] and [outcome], each
    a JSON string cut at [max_receipt_field_bytes], so what the producer wrote
    stays inside its quotes. A background run's [call_id] is the request id its
    start result named. Without [receipt], or when it answers [None], the line
    stays the description alone. [receipt] is asked for the rows that have a
    [receipt_id] only. *)

val max_receipt_field_bytes : int
(** How many bytes of a receipt's [call_id], [tool] or [outcome] a line keeps. *)

(** What one run has already listed. A row counts as listed only once the model
    has answered the request that carried it, so a request that failed before
    the model saw the block lists its rows again on the next round. The tracker
    lives in memory: a restart ends the run it belongs to, and the next run's
    first request already carries what the queue holds, so a lost tracker
    repeats nothing. *)
type tracker

val create_tracker : run_started_at:float -> tracker

val next : tracker -> Keeper_event_queue_state.pending_selection list -> round
(** The round to show now. The rows it lists wait for {!confirm}; asking again
    before then lists them again. *)

val confirm : tracker -> unit
(** The model answered the request that carried the last [next]. Its rows are
    listed for the rest of the run. *)

val block :
  ?receipt:(string -> Keeper_client_tool_outbox.Summary.t option) ->
  tracker ->
  now:float ->
  read:(unit -> (Keeper_event_queue_state.pending_selection list, string) result) ->
  on_unavailable:(string -> unit) ->
  string option
(** The text a round carries: [read] gives the queue's pending rows, [next]
    picks from them and [render] writes the block. A queue that cannot be read
    gives [None] and calls [on_unavailable] with the reason; the tracker is
    not touched, so the next round lists what this one could not. *)

(** One block for a reader whose blocks can overlap, such as the tool results
    of an official client that runs two tools side by side. {!block} counts the
    rows of its latest round when {!confirm} runs, so a second block asked for
    before that would take over the first one's rows. A claim keeps its own
    rows instead. *)
type claim =
  { round : round  (** The rows [text] lists and the count it leaves for later. *)
  ; text : string
  ; confirm : unit -> unit
    (** The block reached the model. Counts exactly the rows of [round], once
        the caller knows the text was written to the client. A claim that
        never confirms leaves its rows to the next one. *)
  }

val claim :
  ?receipt:(string -> Keeper_client_tool_outbox.Summary.t option) ->
  tracker ->
  now:float ->
  read:(unit -> (Keeper_event_queue_state.pending_selection list, string) result) ->
  on_unavailable:(string -> unit) ->
  claim option
(** Like {!block}, with the confirmation held by the claim. [None] when nothing
    new is listed or the queue cannot be read ([on_unavailable] is called for
    the second). The tracker's own {!confirm} does not count a claim's rows.
    Two claims asked for before either confirms list the same rows. The rows
    stay queued, so that is a repeated line and no row is lost. *)
