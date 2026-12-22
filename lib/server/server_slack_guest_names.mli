(** Optional names for the Keeper's guest card. Stored with the connector
    names, under the grant, sending account and receiving installation.
    A failed name lookup cannot undo a grant. Cancellation propagates. *)

type users_info =
  token:string
  -> user_id:string
  -> (Slack_rest_client.user_info_ok, Slack_rest_client.error) result

val ask_slack : users_info

(** No lookup against Slack and no fallback to another app's directory. *)
val recall : base_path:string -> Slack_guest_routes.guest -> string option

(** Best-effort lookup after a grant, using the Keeper's open app. *)
val learn : base_path:string -> users_info:users_info -> Slack_guest_routes.guest -> unit

(** Use the admitted sender's name or the socket's own directory. Verify the
    receiving installation and [authorize] again after an asynchronous call.
    For Slack Connect the guest's workspace can differ from [team_id]. *)
val from_socket
  :  base_path:string
  -> team_id:string
  -> bot_token:string
  -> authorize:(unit -> bool)
  -> directory:Slack_user_directory.t option
  -> name:string option
  -> Slack_guest_routes.guest
  -> string option
