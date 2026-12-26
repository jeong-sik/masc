(** Media that a model generates in its answer. *)

val delta :
  Keeper_chat_bridge_state.t ->
  scope:int ->
  index:int ->
  media_type:string ->
  Llm_provider.Types.media_source ->
  Keeper_chat_bridge_state.step
(** Collect the source carried by [MediaDelta]. Only the completed block
    can yield a stored reference for the chat history. *)

val store :
  redact_text:(string -> string) ->
  base_dir:string ->
  index:int ->
  response:Keeper_chat_events.response_identity ->
  Keeper_chat_bridge_state.media ->
  Keeper_chat_events.keeper_chat_event
(** Keep the whole media in {!Keeper_chat_media_store}, and say where a reader
    gets it, or why it could not be kept. *)
