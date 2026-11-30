(** Pure projection from the channel-neutral Keeper chat event stream to the
    AG-UI wire event consumed by Dashboard clients. *)

type t

val initial : t

(** [project] advances the immutable stream identity carried by lifecycle
    events and returns the AG-UI frames of the source event that the
    Dashboard surface shows, each with its position: [seq] and the frame's
    index among the event's frames ({!Chat_frame_position}). Every event
    has at most one frame for now, at index 0. Connector-only rich blocks
    have none. Protocol keys, enums and correlation identities are preserved;
    human content leaves are passed to [redact_text]. Terminal diagnostics
    project to the fixed public message/code; the actual run identity joins
    operator diagnostics.

    [seq] is the event's journal seq. The projection keeps a [Run_started]'s
    seq as its turn, which a tool call's [toolCallId] names
    ({!Ag_ui.tool_call_id}). Live, replay and observer frames pass the same
    seq, so they carry the same id.

    A turn opens at its [Run_started] and closes at [Run_finished] or
    [Event_error].

    A [Tool_call_*] event outside an open turn has no frame and leaves
    the state unchanged: the stream bridge emits tool events only inside a
    turn, and a closed turn's seq would name another call. Dropping the one
    frame keeps replay and the live adapter going; raising here would take
    the whole replay with it when a continuation turn's [Run_started]
    missed the journal. *)
val project :
  ?base_path:string ->
  seq:int ->
  timestamp:float ->
  redact_text:(string -> string) ->
  t ->
  Keeper_chat_events.keeper_chat_event ->
  t * (Chat_frame_position.t * Ag_ui.event) list
