(** SSE broadcast helper for keeper chat persistence events.

    Pure side-effect wrapper — no chat store state read or written.
    Mirrors [Keeper_registry_broadcast] for lifecycle events. *)

(** Broadcast a [keeper_chat_appended] SSE event to [target] after a
    transcript-visible row is committed to its authoritative store. The two
    stores of an engine Keeper's transcript rows call it from their own
    writers, to [Sse.All]: {!Keeper_chat_store} for the chat JSONL and the
    TurnRecord writer for autonomous turns, so a row reaches an open
    transcript whichever caller stored it. A person's conversation rows go to
    [Sse.Account_observers] from the turn that writes them
    ([Server_preview_keeper_turn]), so only the account observer stream reads
    them and shows them to the Keeper's owner. The event says a row is in;
    readers fetch the transcript to see it.

    [connector] is the row's surface lane label, absent when the row has
    no surface. [server_name] and [channel_name] carry the sanitized
    connector location (guild/workspace/group title and channel name) when
    known, and are omitted when unknown or empty after control stripping.
    [audio] is the row's synthesized clip, present only when the row carries
    one. Known sensitive patterns are stripped from its message text.

    Exceptions from [Sse.broadcast_to] are counted on the
    [keeper_sse_broadcast_failures] counter (site [chat_appended]) and
    logged at WARN. {!Eio.Cancel.Cancelled} propagates. *)
val chat_appended :
  target:Sse.broadcast_target ->
  keeper_name:string ->
  ?connector:string ->
  ?server_name:string ->
  ?channel_name:string ->
  ?audio:Keeper_chat_types.audio_clip ->
  unit ->
  unit


val operation_event_to_json :
  keeper_name:string ->
  operation_id:string ->
  position:Chat_frame_position.t option ->
  event:Ag_ui.event ->
  Yojson.Safe.t
(** A [keeper_chat_operation_event] frame. A frame with a position carries
    it as [seq] and [frame_index] ({!Chat_frame_position.to_observer_fields});
    a frame without one carries neither. *)

(** Publish to the observers, including external transports and reconnect
    replay. *)
val operation_event :
  keeper_name:string ->
  operation_id:string ->
  position:Chat_frame_position.t option ->
  event:Ag_ui.event ->
  unit
