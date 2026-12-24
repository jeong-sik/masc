(** Operator-initiated checks. No message, subscription, tool execution, or
    credential write. Provider responses are reduced to a closed verdict. *)

type target
val parse : string -> target option
(** Only a connector name and, for Slack, the Keeper whose own app to check. *)

type clients = {
  discord : token:string -> (Yojson.Safe.t, Discord_rest_client.error) result;
  slack : token:string -> (Slack_rest_client.auth_test_ok, Slack_rest_client.error) result;
  telegram : Telegram_rest_client.t -> (Telegram_rest_client.user, Telegram_rest_client.error) result;
  imessage : db_path:string -> (unit, Imessage_chat_db.error) result;
}

val check : clients -> target -> Yojson.Safe.t
(** Resolve the current installation's exact target. Results contain the target,
    check time and verdict only. A withdrawn Slack check reports [unavailable].
    Verification is independent of socket liveness and delivery. *)

val add_routes :
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t -> Http_server_eio.Router.t
