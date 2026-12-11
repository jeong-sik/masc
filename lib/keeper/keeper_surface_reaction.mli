(** One emoji reaction a Keeper adds to a Discord or Slack message
    ([keeper_surface_react]).

    The arguments are parsed once. The approved Gate input pins the connector,
    the channel, the message and the emoji, so a replay does exactly what was
    approved. *)

type request =
  | Discord_request of
      { channel_id : string option
          (** [None] means the channel of the conversation in hand. *)
      ; message_id : Discord_rest_client.snowflake
      ; emoji : Discord_rest_client.reaction_emoji
      }
  | Slack_request of
      { channel_id : string option
          (** [None] means the channel of the conversation in hand. *)
      ; message_ts : string  (** The message's Slack [ts]. *)
      ; emoji : Slack_rest_client.reaction_name
      }

val request_of_args : Yojson.Safe.t -> (request, string) result
(** [surface] names the connector: ["discord"] or ["slack"]. [message_id] is
    a Discord message id or a Slack message [ts]. *)

type reaction =
  | Discord of
      { channel_id : Discord_rest_client.snowflake
      ; message_id : Discord_rest_client.snowflake
      ; emoji : Discord_rest_client.reaction_emoji
      }
  | Slack of
      { channel_id : string
      ; message_ts : string
      ; emoji : Slack_rest_client.reaction_name
      }

val gate_input : reaction -> Yojson.Safe.t

val of_gate_input : Yojson.Safe.t -> (reaction, string) result
(** Accepts exactly what {!gate_input} writes. *)

val call_summary : reaction -> string
(** The one line an approval of this reaction is about. *)

val result_json : reaction -> string
(** The tool's answer once the connector holds the reaction. *)
