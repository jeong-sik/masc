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

val redact_input :
  redact_text:(string -> string) -> Yojson.Safe.t -> Yojson.Safe.t
(** The input of a call as an operator may read it. [redact_text] sees each
    string as the call holds it, before JSON quotes it once more. Every value
    below a sensitive key is masked but a command, and in a command the value a
    secret flag or variable is given ({!Command_secret_mask}). *)

val mask_secret_keys : scoped_review:bool -> Yojson.Safe.t -> Yojson.Safe.t
(** Masks values by secret field name, including the encoded arguments of a
    scoped review. *)

val printed_input :
  redact_text:(string -> string) -> Yojson.Safe.t -> string
(** {!redact_input} as the one line of JSON an approval holds. Each string is
    masked before it is printed: in the printed line a line end is an escape, and
    a mask that stops at a line end would run on into the next command. Pass
    {!Keeper_secret_redaction.redact_approval_text}. *)

val question_for :
  redact_text:(string -> string) -> tool_name:string -> input:Yojson.Safe.t -> string
(** The question an operator is asked about a call. It names the call by one
    argument of {!redact_input}, shortened, and [redact_text] is applied before the
    shortening ({!Keeper_chat_tool_trail.tool_subject}). A line end in it shows as
    [\n], as it does in the printed arguments. *)
