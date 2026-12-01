(** Pure projection from the channel-neutral Keeper chat event stream to the
    AG-UI wire event consumed by Dashboard clients. *)

type t

val initial : t

(** [project] advances the immutable stream identity carried by lifecycle
    events and returns the AG-UI frames of the source event that the
    Dashboard surface shows, each with its position: [seq] and the frame's
    index among the event's frames ({!Chat_frame_position}). Connector-only
    rich blocks have none. Protocol keys, enums and correlation identities
    are preserved; human content leaves are passed to [redact_text]. Terminal diagnostics
    project to the fixed public message/code; the actual run identity joins
    operator diagnostics.

    [seq] is the event's journal seq. The projection keeps a [Run_started]'s
    seq as its turn, which a tool call's [toolCallId] names
    ({!Ag_ui.tool_call_id}). Live, replay and observer frames pass the same
    seq, so they carry the same id.

    A turn opens at its [Run_started] and closes at [Run_finished] or
    [Event_error]. They project to [masc.KEEPER_TURN_STARTED],
    [masc.KEEPER_TURN_FINISHED] and [masc.KEEPER_TURN_FAILED]: the run is the
    operation, and its [RUN_STARTED] and end come from the operation record,
    not from the journal.

    One provider response is one text message ({!Ag_ui.text_message_id}) and
    one thinking block one reasoning ({!Ag_ui.reasoning_id}). The event that
    starts one adds its start frames before its content frame, and closes the
    message or reasoning of another response first. The projection holds the
    open message, reasoning and tool calls, and closes them all before the
    turn's end or failure, before a provider retry, and before the next
    turn's start when a turn's end missed the journal; a content
    block stop closes the reasoning of that block. The journal's
    per-turn [Text_message_start] has no frame.

    A [Tool_call_*], text or thinking event outside an open turn has no frame
    and leaves the state unchanged. The stream bridge and the route emit them
    only inside a turn, and a closed turn's seq would name another item.
    Dropping the one frame keeps replay and the live adapter going; raising
    here would take the whole replay with it when a continuation turn's
    [Run_started] missed the journal. A thinking delta without a response,
    which only old journal lines hold, names no block and has no frame
    either. *)
val project :
  ?base_path:string ->
  seq:int ->
  timestamp:float ->
  redact_text:(string -> string) ->
  t ->
  Keeper_chat_events.keeper_chat_event ->
  t * (Chat_frame_position.t * Ag_ui.event) list

val close_open_items : timestamp:float -> t -> t * Ag_ui.event list
(** The ends of every item [t] holds open, in the order a turn's end closes
    them: reasoning, the message, then tool calls in the order they started.
    The frames have no position: they are not any journal event's. *)
