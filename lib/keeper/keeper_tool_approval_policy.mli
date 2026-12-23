type verdict =
  | Ask of { because : string }
  | Run

val undescribed_effect :
  identity_tool_index:Keeper_identity_tool_index.t ->
  tool_name:string -> Outside_text_laws.effect_kind

val verdict_for
  :  identity_tool_index:Keeper_identity_tool_index.t
  -> tool_name:string
  -> input:Yojson.Safe.t
  -> verdict

val classifies
  :  identity_tool_index:Keeper_identity_tool_index.t
  -> tool_name:string
  -> bool

val question_for :
  redact_text:(string -> string) -> tool_name:string -> input:Yojson.Safe.t -> string
(** The question an operator is asked about a call. It names the call by one
    argument, shortened, and [redact_text] is applied before the shortening
    ({!Keeper_chat_tool_trail.tool_subject}). *)
