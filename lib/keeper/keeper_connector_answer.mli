(** Every answer a Keeper gives in a channel conversation meets that
    conversation's answer cable here (RFC connector-requests-and-human-approval
    §3.5): the reply of the chat adapter, a text one of the Keeper's tools puts
    there ({!Keeper_tool_effect.landing} says which), and the reply of a channel
    fork. *)

val selection :
  chat_writer:Keeper_chat_writer.t ->
  route:Keeper_continuation_channel.t ->
  (Outside_text_laws.standing * bool) option
(** As whom a connector cable knows whoever wrote, and whether their requests
    and answers always need one. [None] for a writer no cable can be for.
    Account and channel admission remain the callers' responsibility. *)

val shut_detail : what:string -> jack:string -> Patchbay_connector_gate.connector_path_shut -> string
(** For the operator's log: [what] was held because the path of [jack] is shut,
    with what to turn on, or the patch and why. *)

val access :
  keeper_name:string ->
  chat_writer:Keeper_chat_writer.t ->
  Keeper_continuation_channel.t ->
  Patch_walk_laws.writer_access
(** Whether the route's writer may hear the Keeper now, in the role
    [chat_writer] was admitted in. *)

val release_draft :
  ground:(unit -> (Patchbay_walk_host.ground, string) result) ->
  config:Workspace.config ->
  keeper_name:string ->
  chat_writer:Keeper_chat_writer.t ->
  operation_id:string ->
  message:string ->
  route:Keeper_continuation_channel.t ->
  (draft:string -> (unit, string) result) option
(** For a chat adapter, asked before the first channel-visible effect of the
    turn [operation_id]. [None] when the reply goes as it is written.
    Otherwise the adapter holds the whole reply and sends it only after
    [Ok ()], and [Error] says why it stays. [message] is the request the
    reviewer reads the draft against. *)

val release_post :
  ground:(unit -> (Patchbay_walk_host.ground, string) result) ->
  config:Workspace.config ->
  keeper_name:string ->
  operation_id:string ->
  message:string ->
  Keeper_chat_writer.release_post
(** The same for a text that is written whole and has no adapter: a tool's
    text, and a fork's reply. The writer is read when the text is about to
    go, since a turn can run long after it was admitted or be woken without a
    message. [operation_id] names the turn in the cable's passage record. *)
