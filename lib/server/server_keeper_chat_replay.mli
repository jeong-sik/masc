(** Replay a journaled keeper chat turn through the AG-UI
    projection for a reconnecting SSE client. *)

(** Where a reconnecting chat stream resumes: the whole turn, or the event at
    a journal seq with that event included. The client holds the position of
    the last frame it read ({!Chat_frame_position}) and sends its seq. One
    event can produce several frames, so a client cut off inside an event
    holds only some of them; the replay sends that event's frames again and
    the client drops the ones at or before its position. A journal page read
    keeps its exclusive cursor ({!Keeper_chat_event_log.replay_position}). *)
type resume =
  | Whole_turn
  | From_seq of int  (** A seq [>= 0]. *)

val resume_of_wire : int option -> resume option
(** The chat stream body's [since_seq]: absent is [Whole_turn], [n >= 0] is
    [From_seq n], a negative integer is [None]. *)

val resume_to_string : resume -> string
(** For log lines: ["whole_turn"], or the seq. *)

val replay :
  ?base_path:string ->
  redact_text:(string -> string) ->
  resume:resume ->
  Keeper_chat_event_log.journaled_event list ->
  (Chat_frame_position.t * Ag_ui.event) list
(** [replay ~resume entries] folds every entry from
    {!Server_keeper_chat_agui_projection.initial} and returns the frames of
    the entries from [resume] on: every entry for [Whole_turn], those with
    [seq >= n] for [From_seq n]. Each frame carries the position the
    projection gave it. The fold always starts at the beginning
    because projection state is cumulative: a text delta after the cut
    carries the message and run identity established before it. Entries
    with no frame (connector-only blocks) leave gaps in the returned
    seqs, so a seq is a journal position, not a frame count. Each
    entry's own [ts] feeds the projection; the bus stamped that ts once and
    the live adapter projected with the same value
    ({!Keeper_chat_events.published}), so the output is byte-identical to the
    frames the live adapter wrote under the same redaction. The caller passes
    the redaction it has now: a secret registered for the keeper after the
    turn is redacted here and was not on the live wire. *)

val projection_before :
  redact_text:(string -> string) ->
  seq:int ->
  Keeper_chat_event_log.journaled_event list ->
  Server_keeper_chat_agui_projection.t
(** The projection after every entry before [seq]: what a live projection
    whose next event is [seq] continues from, so its frames are the ones a
    replay of the whole journal gives that event. A turn a restart cut stays
    open in it, and the next [Run_started] closes its items
    (RFC-agui-1-0-conformance D2 「끊긴 item」). Entries at or after [seq]
    are left out, so a journal read after the next turn began appending
    gives the same state. The state holds no attachment meta, so the store
    is not read. *)

val open_item_ends :
  ?base_path:string ->
  redact_text:(string -> string) ->
  timestamp:float ->
  Keeper_chat_event_log.journaled_event list ->
  Ag_ui.event list
(** The ends of the items the projection of every entry leaves open, stamped
    [timestamp], in the order a turn's end closes them. A turn that wrote no
    end -- its process stopped and a restart requeued it -- leaves its items
    open; they close before the run's end (RFC-agui-1-0-conformance D2
    「끊긴 item」). [[]] when every item closed. *)
