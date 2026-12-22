(* See the interface. *)

module Names = Keeper_connector_names
module Guests = Slack_guest_routes

type users_info =
  token:string
  -> user_id:string
  -> (Slack_rest_client.user_info_ok, Slack_rest_client.error) result

let connector = Channel_gate_slack_state.channel

let ask_slack ~token ~user_id =
  Slack_rest_client.users_info ?clock:(Eio_context.get_clock_opt ()) ~token ~user_id ()
;;

(* A new invitation, another installation and an account of a different
   workspace must not inherit a name seen on a previous grant. *)
let key (guest : Guests.guest) (bot : Slack_app.bot_identity) =
  let fields =
    [ guest.keeper_name; bot.bot_app_id; bot.team_id; bot.bot_user_id
    ; Authz_types.Slack_guest_grant_id.to_string guest.grant_id
    ; guest.sender_team_id; guest.user_id ]
  in
  Yojson.Safe.to_string (`List (List.map (fun field -> `String field) fields))
;;

(* A name is optional even after authorization has committed. Transport errors
   and exceptions can carry request or response material. Keep it out of logs. *)
let warn (guest : Guests.guest) kind =
  Log.Server.warn ~keeper_name:guest.keeper_name "Slack guest name unavailable error=%s" kind
;;

let error_kind (error : Slack_rest_client.error) =
  match error with
  | Network (Request_failed (Timed_out _ | Idle_timed_out _)) -> "timeout"
  | Network (Pool_unavailable | Request_failed
      (Connect_failed _ | Connect_held_back _ | Body_limit_exceeded _
      | Exchange_failed _ | Invalid_request _)) -> "network"
  | Http_status { code; _ } -> Printf.sprintf "http_%d" code
  | Slack_api { error; _ } ->
    (match Slack_app.slack_api_error_of_string error with
     | Missing_scope -> "missing_scope"
     | Auth_rejected _ -> "auth_rejected"
     | Transient _ -> "transient"
     | Unknown _ -> "slack_api")
  | Other _ -> "other"
;;

let best_effort (guest : Guests.guest) f =
  try f () with
  | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn -> raise exn
  | _ ->
    warn guest "exception";
    None
;;

let seen ~base_path ~id =
  Option.bind
    (Names.recall ~base_dir:base_path ~connector ~scope:Names.Slack_guest ~id)
    Names.sanitize_display_name
;;

let recall ~base_path (guest : Guests.guest) =
  best_effort guest @@ fun () ->
  let installation () = Slack_apps.open_keeper_bot ~keeper_name:guest.keeper_name in
  Option.bind (installation ()) (fun (bot, _) ->
    let id = key guest bot in
    let name = seen ~base_path ~id in
    match installation () with
    | Some (live, _) when String.equal (key guest live) id -> name
    | Some _ | None -> None)
;;

let checked_name (guest : Guests.guest) = function
  | Ok (info : Slack_rest_client.user_info_ok)
    when String.equal info.user_id guest.user_id
         && Option.exists (String.equal guest.sender_team_id) info.team_id ->
    Slack_user_directory.label_of_user_info info
  | Ok _ -> None
  | Error error ->
    warn guest (error_kind error);
    None
;;

let observe ~base_path ~authorize ~resolve (guest : Guests.guest) =
  best_effort guest @@ fun () ->
  let installation () = Slack_apps.open_keeper_bot ~keeper_name:guest.keeper_name in
  Option.bind (installation ()) (fun (bot, token) ->
    let id = key guest bot in
    let current () =
      authorize ~team_id:bot.team_id ~token
      && match installation () with
         | Some (live, actual) -> String.equal token actual && String.equal id (key guest live)
         | None -> false
    in
    if not (current ()) then None
    else
      let name = Option.bind (resolve ~token) Names.sanitize_display_name in
      if not (current ()) then None
      else
        match name with
        | Some label ->
          Names.remember ~base_dir:base_path ~connector ~scope:Names.Slack_guest ~id ~name:label ();
          name
        | None -> seen ~base_path ~id)
;;

let learn ~base_path ~(users_info : users_info) (guest : Guests.guest) =
  let resolve ~token = checked_name guest (users_info ~token ~user_id:guest.user_id) in
  ignore (observe ~base_path ~authorize:(fun ~team_id:_ ~token:_ -> true) ~resolve guest)
;;

let from_socket ~base_path ~team_id ~bot_token ~authorize ~directory ~name (guest : Guests.guest) =
  let authorize ~team_id:workspace ~token =
    String.equal workspace team_id && String.equal token bot_token && authorize ()
  in
  let resolve ~token:_ =
    match name, directory with
    | Some _, _ | None, None -> name
    | None, Some directory ->
      Option.bind
        (Slack_user_directory.user_info_for_display directory ~user_id:guest.user_id)
        (checked_name guest)
  in
  observe ~base_path ~authorize ~resolve guest
;;
