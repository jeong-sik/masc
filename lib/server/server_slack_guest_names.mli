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

(** The name of a channel that the Keeper's open app has seen. Never asks Slack. *)
val channel : keeper_name:string -> channel_id:string -> string option

(** Who Slack says these accounts are now, for accounts invited before their
    names were kept too. Apply it to [users_info] once: the names it reads are
    remembered for [slack_caches.user_info_ttl_sec]. An account Slack refused
    or did not describe is left out. So are the ones not asked about yet when
    Slack does not answer or refuses the app itself, and everyone when the
    Keeper has no open app or another app took its place during the calls. *)
val profiles
  :  users_info:(bot_token:string -> user_id:string -> Slack_user_directory.profile_result)
  -> keeper_name:string
  -> user_ids:string list
  -> Slack_guest_routes.profile list
