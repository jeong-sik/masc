(** The tool calls of a response: its own, and the built-in ones of an official
    client.

    An index holds one block. A header or an argument that contradicts what it
    holds breaks the call there, and an exact repeat of a header says nothing. *)

val start :
  Keeper_chat_bridge_state.t ->
  scope:int ->
  index:int ->
  tool_id:string option ->
  tool_name:string option ->
  Keeper_chat_bridge_state.step
(** The header of a tool call. Without both names it breaks its index. *)

val non_tool_start :
  Keeper_chat_bridge_state.t ->
  scope:int ->
  index:int ->
  content_type:string ->
  tool_id:string option ->
  tool_name:string option ->
  Keeper_chat_bridge_state.step
(** Every other header: text, reasoning, media and native tools. *)

type arguments =
  | Fragment of string
  | Whole of string  (** Replaces the fragments before it. *)

val arguments :
  Keeper_chat_bridge_state.t ->
  redact_text:(string -> string) ->
  scope:int ->
  index:int ->
  arguments ->
  Keeper_chat_bridge_state.step

val progress :
  Keeper_chat_bridge_state.t ->
  redact_text:(string -> string) ->
  scope:int ->
  index:int ->
  tool_call_id:string option ->
  Runtime_native_tools.progress ->
  Keeper_chat_bridge_state.step
(** Progress cannot reopen a native tool or set an execution outcome. *)

val finish :
  Keeper_chat_bridge_state.t ->
  redact_text:(string -> string) ->
  scope:int ->
  index:int ->
  tool_call_id:string option ->
  Runtime_native_tools.completion ->
  Keeper_chat_bridge_state.step
(** The provider's report arrives on the same callback path before its generic
    block stop. Only the exact open native tool may own it: this must not turn a
    block of MASC arguments or a superseded response into a native result. *)
