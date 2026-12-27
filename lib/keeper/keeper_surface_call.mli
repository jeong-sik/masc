(** The arguments of a surface tool call, and how a Discord error reads to the
    Keeper that made it. *)

val strict_string_opt : string -> Yojson.Safe.t -> (string option, string) result
(** [Ok None] when the call leaves the argument out. *)

val strict_int_opt : string -> Yojson.Safe.t -> (int option, string) result

val optional_text :
  (string * Yojson.Safe.t) list -> string -> (string option, string) result
(** A text argument, trimmed. [Ok None] when it is left out, null or blank. *)

val required_text : (string * Yojson.Safe.t) list -> string -> (string, string) result
(** {!optional_text} for an argument the call may not leave out. *)

val discord_validate_unique_fields :
  context:string -> (string * Yojson.Safe.t) list -> (unit, string) result

val discord_validate_unique_object : context:string -> Yojson.Safe.t -> (unit, string) result

val discord_token : unit -> (string, string) result

val discord_snowflake :
  field:string -> string -> (Discord_rest_client.snowflake, string) result
(** The error names [field]. *)

val discord_optional_snowflake :
  field:string -> string option -> (Discord_rest_client.snowflake option, string) result

val discord_tool_error : code:Tool_args.error_code -> string -> Keeper_tool_execution.t

val discord_rest_error : Discord_rest_client.error -> Keeper_tool_execution.t
(** Preserve the typed Discord REST cause in the error code and failed
    disposition. *)

val discord_single_request_disposition :
  Channel_gate_discord_state.send_error -> Tool_result.failure_effect_disposition
