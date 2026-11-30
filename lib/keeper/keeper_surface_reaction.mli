(** One emoji reaction a Keeper adds to a Discord message
    ([keeper_surface_react]).

    The arguments are parsed once. The approved Gate input pins the channel,
    the message and the emoji, so a replay does exactly what was approved. *)

type request =
  { channel_id : string option
      (** [None] means the channel of the conversation in hand. *)
  ; message_id : Discord_rest_client.snowflake
  ; emoji : Discord_rest_client.reaction_emoji
  }

val request_of_args : Yojson.Safe.t -> (request, string) result

type reaction =
  { channel_id : Discord_rest_client.snowflake
  ; message_id : Discord_rest_client.snowflake
  ; emoji : Discord_rest_client.reaction_emoji
  }

val gate_input : reaction -> Yojson.Safe.t

val of_gate_input : Yojson.Safe.t -> (reaction, string) result
(** Accepts exactly what {!gate_input} writes. *)

val call_summary : reaction -> string
(** The one line an approval of this reaction is about. *)

val result_json : reaction -> string
(** The tool's answer once Discord accepted the reaction. *)
