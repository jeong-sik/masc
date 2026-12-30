(* See the interface. *)

module Names = Keeper_connector_names
module Guests = Slack_guest_routes

let connector = Channel_gate_slack_state.channel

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
let warn ~keeper_name kind =
  Log.Server.warn ~keeper_name "Slack guest name unavailable error=%s" kind
;;

let error_kind (error : Slack_rest_client.error) =
  match error with
  | Delivery_withdrawn -> "delivery_withdrawn"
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

let best_effort ~keeper_name ~fallback f =
  try f () with
  | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn -> raise exn
  | _ ->
    warn ~keeper_name "exception";
    fallback
;;

let seen ~base_path ~id =
  Option.bind
    (Names.recall ~base_dir:base_path ~connector ~scope:Names.Slack_guest ~id)
    Names.sanitize_display_name
;;

let recall ~base_path (guest : Guests.guest) =
  best_effort ~keeper_name:guest.keeper_name ~fallback:None @@ fun () ->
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
    warn ~keeper_name:guest.keeper_name (error_kind error);
    None
;;

let learn ~base_path ~team_id ~bot_token ~authorize ~directory (guest : Guests.guest) =
  best_effort ~keeper_name:guest.keeper_name ~fallback:() @@ fun () ->
  let installation () =
    match Slack_apps.open_keeper_bot ~keeper_name:guest.keeper_name with
    | Some (bot, token) when String.equal team_id bot.team_id && String.equal token bot_token ->
      Some (key guest bot)
    | Some _ | None -> None
  in
  match directory, installation () with
  | Some directory, Some id when authorize () ->
    let answer = Slack_user_directory.user_info_for_display directory ~user_id:guest.user_id in
    let label = Option.bind answer (checked_name guest) in
    (match Option.bind label Names.sanitize_display_name with
     | Some name when authorize () && Option.exists (String.equal id) (installation ()) ->
       Names.remember ~base_dir:base_path ~connector ~scope:Names.Slack_guest ~id ~name ()
     | Some _ | None -> ())
  | (Some _ | None), _ -> ()
;;

(* Only what this app's bot sees: another Keeper's bot may be in a private
   channel that this one is not in. *)
let channel ~keeper_name ~channel_id =
  let open Option.Syntax in
  let* (bot : Slack_app.bot_identity), (_ : string) = Slack_apps.open_keeper_bot ~keeper_name in
  let* channels = Keeper_slack_channel_names.for_app ~keeper_name ~team_id:bot.team_id in
  Keeper_slack_channel_names.lookup channels ~channel_id
;;

let profile_of (info : Slack_rest_client.user_info_ok) =
  let shown name = Option.bind name Names.sanitize_display_name in
  { Guests.user_id = info.user_id
  ; team_id = info.team_id
  ; display_name = shown info.display_name
  ; real_name = shown info.real_name
  ; handle = shown info.name
  ; bot = Option.exists Fun.id info.is_bot
  }
;;

module By_keeper = Map.Make (String)

(* [users.info] calls of one answer that wait on Slack together. *)
let reads_at_once = 8

(* Whether Slack answered about the one account. Any other failure is of the
   app or of the way to Slack, and the next account would meet it too. *)
let is_about_the_account (error : Slack_rest_client.error) =
  match error with
  | Slack_api { error; _ } ->
    (match Slack_app.slack_api_error_of_string error with
     | Unknown _ -> true
     | Missing_scope | Auth_rejected _ | Transient _ -> false)
  | Other _ -> true
  | Delivery_withdrawn | Network _ | Http_status _ -> false
;;

let profiles ~users_info =
  (* A directory is kept while its bot token stays. A card opened again
     within the lifetime of the names asks Slack nothing. *)
  let directories = Atomic.make By_keeper.empty in
  let rec directory ~keeper_name ~bot_token =
    let known = Atomic.get directories in
    match By_keeper.find_opt keeper_name known with
    | Some (token, users) when String.equal token bot_token -> users
    | Some _ | None ->
      let users =
        Slack_user_directory.create
          ~success_ttl_sec:(Env_config_slack.user_info_ttl_sec ())
          ~failure_ttl_sec:(Env_config_slack.user_info_failure_ttl_sec ())
          ~fetch:(fun ~user_id -> users_info ~bot_token ~user_id)
          ~now:Unix.gettimeofday (* NDT-OK: cache-expiry clock only *)
          ()
      in
      if Atomic.compare_and_set directories known
           (By_keeper.add keeper_name (bot_token, users) known)
      then users
      else directory ~keeper_name ~bot_token
  in
  fun ~keeper_name ~user_ids ->
    match Slack_apps.open_keeper_bot ~keeper_name with
    | None -> []
    | Some (bot, bot_token) ->
      let users = directory ~keeper_name ~bot_token in
      (* A card of many accounts would otherwise wait out one timeout after
         another and show no name at all. *)
      let stopped = Atomic.make false in
      let read user_id =
        if Atomic.get stopped then None else
        best_effort ~keeper_name ~fallback:None @@ fun () ->
        match Slack_user_directory.user_info_for_display users ~user_id with
        | Some (Ok info) -> Some (profile_of info)
        | Some (Error error) ->
          if not (is_about_the_account error) then Atomic.set stopped true;
          warn ~keeper_name (error_kind error);
          None
        | None -> None
      in
      let found = Eio.Fiber.List.filter_map ~max_fibers:reads_at_once read user_ids in
      (* An app put in this one's place during the calls names other accounts. *)
      if Slack_apps.installation_is_current ~keeper_name bot then found else []
;;
