(** One Discord thread a Keeper starts from a message
    ([keeper_surface_start_thread]).

    The arguments are parsed once. The approved Gate input pins the channel,
    the message and the thread name, so a replay does exactly what was
    approved. *)

type request =
  { channel_id : string option
      (** [None] means the channel of the conversation in hand. *)
  ; message_id : Discord_rest_client.snowflake
  ; name : Discord_rest_client.thread_name
  }

val request_of_args : Yojson.Safe.t -> (request, string) result

type thread =
  { channel_id : Discord_rest_client.snowflake
  ; message_id : Discord_rest_client.snowflake
  ; name : Discord_rest_client.thread_name
  }

val gate_input : thread -> Yojson.Safe.t

val of_gate_input : Yojson.Safe.t -> (thread, string) result
(** Accepts exactly what {!gate_input} writes. *)

val call_summary : thread -> string
(** The one line an approval of this thread is about. *)

val result_json : thread -> thread_id:Discord_rest_client.snowflake -> string
(** The tool's answer once Discord created the thread. *)
