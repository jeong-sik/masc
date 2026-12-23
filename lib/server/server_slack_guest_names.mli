(** Optional names for the Keeper's guest card. Stored with the connector
    names, under the grant, sending account and receiving installation.
    A failed name lookup cannot undo a grant. Cancellation propagates. *)

(** No lookup against Slack and no fallback to another app's directory. *)
val recall : base_path:string -> Slack_guest_routes.guest -> string option

(** Use the socket's own directory after a successful invitation. Verify the
    receiving installation and [authorize] again after an asynchronous call.
    For Slack Connect the guest's workspace can differ from [team_id]. *)
val learn
  :  base_path:string
  -> team_id:string
  -> bot_token:string
  -> authorize:(unit -> bool)
  -> directory:Slack_user_directory.t option
  -> Slack_guest_routes.guest
  -> unit
