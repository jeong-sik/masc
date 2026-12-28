(* One app's socket observation, beside its app file's slot. *)
type entry = {
  connection : Slack_gateway_state.connection_state;
  workspace_id : string option;
  granted_scopes : string list option;
}

module Name_map = Map.Make (String)

(* A saved ID reserves a name during discovery. Only this boot's fresh
   identification can supply the identity used for opening a socket. *)
type registration =
  | Unidentified
  | Reserved of string
  | Provisional of Slack_app.bot_identity  (* legacy file with no saved ID, before hello *)
  | Verified of Slack_app.bot_identity

let holds_id app_id = function
  | Unidentified -> false
  | Reserved held | Provisional { bot_app_id = held; _ } | Verified { bot_app_id = held; _ } ->
    String.equal held app_id

(* A Keeper's app file as the table keeps it. A started app holds its bot
   token beside its state, so no started app is without one. *)
type slot =
  | Without_app of Slack_app.refusal
  | With_app of
      { state : Slack_app.keeper_app_state
      ; bot_token : string
      ; registration : registration
      }

type folder_problem =
  | Folder_unread of string
  | Stray_file of string

(* Before discovery, a missing Keeper says nothing about its app. *)
type inventory = Loading | Loaded

(* One immutable value, so a [hello] compares app ids and opens its app in
   one update (RFC a-keeper-has-its-own-slack-app §3.3 step 6). *)
type table = {
  apps : entry Name_map.t;
  keepers : slot Name_map.t;
  installation_revision : int;
  inventory : inventory;
  folder_problems : folder_problem list;
  startup_error : string option;
}

let not_started = { connection = Slack_gateway_state.Disconnected; workspace_id = None; granted_scopes = None }

let table : table Atomic.t =
  Atomic.make
    { apps = Name_map.empty
    ; keepers = Name_map.empty
    ; installation_revision = 0
    ; inventory = Loaded
    ; folder_problems = []
    ; startup_error = None
    }

let entry_in apps keeper_name =
  match Name_map.find_opt keeper_name apps with
  | Some entry -> entry
  | None -> not_started

let open_bot = function
  | With_app { state = Slack_app.Open { bot; _ }; bot_token; _ } -> Some (bot, bot_token)
  | Without_app _ | With_app { state = Slack_app.Verifying | Slack_app.Closed _; _ } -> None

(* A socket reconnect, workspace label or scope update does not move the
   Keeper's verified app to another workspace. *)
let same_app (a : Slack_app.bot_identity) (b : Slack_app.bot_identity) =
  Connector_laws.same_installation
    (String.equal a.bot_app_id b.bot_app_id) (String.equal a.team_id b.team_id)

let same_installation left right =
  left == right ||
  match open_bot left, open_bot right with
  | Some (a, _), Some (b, _) -> same_app a b
  | None, None -> true
  | None, Some _ | Some _, None -> false

(* A failed CAS retries a pure transition. Only the result belonging to the
   committed snapshot is returned, even if several sockets claim at once.
   Count changes in the snapshot so a close followed immediately by a new
   hello for the same app still wakes a reader that saw the closed state. *)
let rec transition f =
  let current = Atomic.get table in
  let next, result = f current in
  let next =
    if current.inventory <> next.inventory
       || Option.is_some current.startup_error <> Option.is_some next.startup_error
       || (current.keepers != next.keepers
           && not (Name_map.equal same_installation current.keepers next.keepers))
    then { next with installation_revision = current.installation_revision + 1 }
    else next
  in
  if Atomic.compare_and_set table current next then result else transition f

let update f = transition (fun current -> f current, current)

let app_changed = Eio.Condition.create ()

let announce () =
  Eio.Condition.broadcast app_changed;
  Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack

let watch_installations changed =
  let rec watch previous =
    let next =
      Eio.Condition.loop_no_mutex app_changed (fun () ->
        let revision = (Atomic.get table).installation_revision in
        if revision = previous then None else Some revision)
    in
    changed ();
    watch next
  in
  watch (Atomic.get table).installation_revision

(* {1 A Keeper's own app} *)

let apps_dirname = "apps"
let app_file_extension = ".toml"

let apps_dir ~base_path =
  Filename.concat (Common.connector_state_dir_of_base ~base_path Common.Connector_slack) apps_dirname

let app_file ~base_path ~keeper_name =
  Filename.concat (apps_dir ~base_path) (Common.safe_filename keeper_name ^ app_file_extension)

let entry_of_slot : slot -> Slack_app.keeper_app_entry = function
  | Without_app refusal -> Slack_app.Not_started refusal
  | With_app { state; _ } -> Slack_app.Started state

let keeper_app ~keeper_name =
  Option.map entry_of_slot (Name_map.find_opt keeper_name (Atomic.get table).keepers)

let startup_error () = (Atomic.get table).startup_error

let is_discovery_pending current =
  match Env_config_slack.connector_state () with
  | Env_config_slack.Enabled -> (
    match current.startup_error, current.inventory with
    | None, Loading -> true
    | Some _, (Loading | Loaded) | None, Loaded -> false)
  | Env_config_slack.Disabled | Env_config_slack.Invalid_configuration _ -> false

let discovery_pending () = is_discovery_pending (Atomic.get table)

type keeper_start =
  | Not_starting of Slack_app.refusal
  | Starting of { bot_token : string }
  | Bot_checked of { bot_token : string; bot : Slack_app.bot_identity }

let begin_keeper_app_load () =
  ignore
    (update (fun current ->
       { current with
         apps = Name_map.empty
       ; keepers = Name_map.empty
       ; inventory = Loading
       ; folder_problems = []
       ; startup_error = None
       })
     : table);
  announce ()

let slot_of_start ?reservation = function
  | Not_starting refusal -> Without_app refusal
  | Starting { bot_token } ->
    let registration = match reservation with None -> Unidentified | Some id -> Reserved id in
    With_app { state = Slack_app.Verifying; bot_token; registration }
  | Bot_checked { bot_token; bot } ->
    With_app { state = Slack_app.Verifying; bot_token; registration = Verified bot }

let set_keeper_apps ?(reservations = []) ~folder_problems starts =
  let reservations = Name_map.of_list reservations in
  let keepers =
    List.fold_left
      (fun keepers (keeper_name, start) ->
         let reservation = Name_map.find_opt keeper_name reservations in
         Name_map.add keeper_name (slot_of_start ?reservation start) keepers)
      Name_map.empty starts
  in
  ignore (update (fun current -> { current with keepers; inventory = Loaded; folder_problems }) : table);
  announce ()

let clear_stray_file ~keeper_name problems =
  let app_filename = Common.safe_filename keeper_name ^ app_file_extension in
  List.filter
    (function
      | Stray_file name -> not (String.equal name app_filename)
      | Folder_unread _ -> true)
    problems

let upsert_keeper_app ~keeper_name start =
  let slot = slot_of_start start in
  ignore
    (update (fun current ->
       { current with
         apps = Name_map.remove keeper_name current.apps
       ; keepers = Name_map.add keeper_name slot current.keepers
       ; folder_problems = clear_stray_file ~keeper_name current.folder_problems
       })
     : table);
  announce ()

let remove_keeper_app ~keeper_name =
  let changed =
    transition (fun current ->
      let apps = Name_map.remove keeper_name current.apps in
      let keepers = Name_map.remove keeper_name current.keepers in
      let folder_problems = clear_stray_file ~keeper_name current.folder_problems in
      { current with apps; keepers; folder_problems },
      (apps != current.apps || keepers != current.keepers
       || List.length folder_problems <> List.length current.folder_problems))
  in
  if changed then announce ()

let duplicate_bot_token_owner ?except_keeper ~bot_token () =
  let is_except keeper_name = Option.equal String.equal (Some keeper_name) except_keeper in
  Name_map.fold
    (fun keeper_name slot found ->
       match found with
       | Some _ -> found
       | None ->
         match slot with
         | With_app { bot_token = other_bot; _ }
           when (not (is_except keeper_name)) && String.equal other_bot bot_token ->
           Some keeper_name
         | With_app _ | Without_app _ -> None)
    (Atomic.get table).keepers None

let set_phase apps keeper_name connection =
  Name_map.add keeper_name { (entry_in apps keeper_name) with connection } apps

let verify_file_bot ~keeper_name ~bot_token ~identify =
  match Name_map.find_opt keeper_name (Atomic.get table).keepers with
  | Some (With_app { state = Slack_app.Verifying; bot_token = token
                   ; registration = (Unidentified | Reserved _) as registration } as slot)
    when String.equal token bot_token ->
    (* The network calls can outlive a reload, even one with the same bot
       token. Only the original slot may receive either observation. *)
    let current_slot current =
      Option.exists (fun live -> live == slot) (Name_map.find_opt keeper_name current.keepers)
    in
    let publish f =
      (* Capture the grants in the same transition that reserves this
         installation. A later reload might even use the same token. *)
      let published =
        transition (fun current ->
          if current_slot current then
            let next = f current in
            next, Some (entry_in next.apps keeper_name)
          else current, None)
      in
      if Option.is_some published then announce ();
      published
    in
    let on_scopes granted_scopes =
      ignore (publish (fun current ->
        let entry = { (entry_in current.apps keeper_name) with granted_scopes } in
        { current with apps = Name_map.add keeper_name entry current.apps }))
    in
    (match identify ~bot_token ~on_scopes with
     | Error _ as error -> if current_slot (Atomic.get table) then Some error else None
     | Ok (bot : Slack_app.bot_identity)
       when (match registration with
             | Reserved saved -> not (String.equal saved bot.bot_app_id)
             | Unidentified | Provisional _ | Verified _ -> false) ->
       let reason = Slack_app.Identity Slack_app.App_id_mismatch in
       let closed = With_app { state = Slack_app.Closed reason; bot_token; registration } in
       let closed_current =
         publish (fun current ->
           { current with
             apps = set_phase current.apps keeper_name (Slack_gateway_state.Failed reason)
           ; keepers = Name_map.add keeper_name closed current.keepers })
       in
       if Option.is_some closed_current then
         Log.Slack.warn "Slack app of keeper=%s closed before opening: saved App ID mismatch"
           keeper_name;
       None
     | Ok bot ->
       let registration =
         match registration with
         | Unidentified -> Provisional bot
         | Reserved _ | Provisional _ | Verified _ -> Verified bot
       in
       let verified = With_app { state = Slack_app.Verifying; bot_token; registration } in
       publish (fun current ->
         { current with keepers = Name_map.add keeper_name verified current.keepers })
       |> Option.map (fun entry -> Ok (bot, entry.granted_scopes)))
  | Some (With_app { state = Slack_app.Verifying | Slack_app.Open _ | Slack_app.Closed _
                   ; registration = Unidentified | Reserved _ | Provisional _ | Verified _; _ }
          | Without_app _) | None -> None

let with_open_bot keepers ~keeper_name ~bot_token ~bot ~connected =
  let state = Slack_app.Open { bot; connected } in
  Name_map.add keeper_name (With_app { state; bot_token; registration = Verified bot }) keepers

let same_bot (a : Slack_app.bot_identity) (b : Slack_app.bot_identity) =
  same_app a b && String.equal a.bot_user_id b.bot_user_id

(* Only a first hello that disproves the pending bot's own token pair
   releases that tentative ID. A stale socket cannot release its replacement.
   An established app and a confirmed conflict both keep their claims. *)
let close_in ?failed_hello keepers ~keeper_name reason =
  match Name_map.find_opt keeper_name keepers with
  | Some (With_app ({ state = Slack_app.Verifying | Slack_app.Open _; _ } as app)) ->
    let registration =
      match app.registration, failed_hello with
      | Provisional checked, Some presented when same_bot checked presented -> Unidentified
      | (Unidentified | Reserved _ | Provisional _ | Verified _), _ -> app.registration
    in
    Name_map.add keeper_name (With_app { app with state = Slack_app.Closed reason; registration }) keepers
  | Some (With_app { state = Slack_app.Closed _; _ } | Without_app _) | None -> keepers

(* Preserve a verified ID on a conflict until the slot is explicitly
   replaced or removed. Closing the sockets must not release that ID. *)
let other_claim keepers ~except ~app_id ~include_checked =
  let open Connector_laws in
  Name_map.fold
    (fun name slot found ->
       if String.equal name except then found
       else
         match slot with
         | With_app { state = Slack_app.Open { bot; _ }; _ }
           when String.equal bot.Slack_app.bot_app_id app_id -> Open_peer name
         | With_app { registration; _ } when include_checked && holds_id app_id registration ->
           (match found with
            | Free_app -> Conflicting_peer name
            | Open_peer _ | Conflicting_peer _ -> found)
         | With_app { state = Slack_app.Closed reason; _ } ->
           (match reason with
            | Slack_app.Identity (Slack_app.Same_app_as { app_id = held; _ }) ->
              (match found with
               | Open_peer _ | Conflicting_peer _ -> found
               | Free_app -> if String.equal held app_id then Conflicting_peer name else found)
            | Slack_app.Identity (Slack_app.Hello_without_app_id | Slack_app.App_id_mismatch)
            | Slack_app.Gateway_unavailable | Slack_app.Rejected _ -> found)
         | With_app { state = Slack_app.Verifying | Slack_app.Open _; _ }
         | Without_app _ -> found)
    keepers Free_app

(* An HTTP save can wait for a duplicate file to be removed. A live hello
   can only close sockets with a verified pair of tokens. *)
let claimant keepers ~except_keeper ~app_id =
  match other_claim keepers ~except:except_keeper ~app_id ~include_checked:true with
  | Connector_laws.Free_app -> None
  | Open_peer keeper | Conflicting_peer keeper -> Some keeper

let app_claimant ~except_keeper ~app_id =
  claimant (Atomic.get table).keepers ~except_keeper ~app_id

type assignment = Available | Assigned of string | Identification_pending

let check_assignment ~keeper_name ~bot_token ~app_id =
  let keepers = (Atomic.get table).keepers in
  match claimant keepers ~except_keeper:keeper_name ~app_id with
  | Some owner -> Assigned owner
  | None ->
    let rotation =
      match Name_map.find_opt keeper_name keepers with
      | Some (With_app { registration = (Provisional _ | Verified _ | Reserved _) as held; _ }) ->
        holds_id app_id held
      | Some (With_app { registration = Unidentified; bot_token = old; _ }) ->
        String.equal old bot_token
      | Some (Without_app _) | None -> false
    in
    let pending other = function
      | With_app { state = Slack_app.Verifying; registration = Unidentified; _ } ->
        not (String.equal other keeper_name)
      | With_app { state = Slack_app.Verifying; registration = Reserved _ | Provisional _ | Verified _; _ }
      | With_app { state = Slack_app.Open _ | Slack_app.Closed _; _ } | Without_app _ -> false
    in
    if not rotation && Name_map.exists pending keepers then Identification_pending
    else Available

let keeper_hello_verdict current ~keeper_name ~previous ~(bot : Slack_app.bot_identity) ~app_id =
  let open Connector_laws in
  match app_id with
  | None | Some "" -> settle_hello No_socket_app Free_app
  | Some id when not (String.equal id bot.bot_app_id)
                 || Option.exists (fun old -> not (same_bot old bot)) previous ->
    settle_hello Wrong_socket_app Free_app
  | Some id ->
    settle_hello Verified_socket_app (other_claim current.keepers ~except:keeper_name ~app_id:id ~include_checked:false)

let refuse_identity ?failed_hello current ~keeper_name rejection =
  let reason = Slack_app.Identity rejection in
  { current with
    apps = set_phase current.apps keeper_name (Slack_gateway_state.Failed reason)
  ; keepers = close_in ?failed_hello current.keepers ~keeper_name reason
  }

let claim_keeper_hello ~keeper_name ~bot ~app_id =
  let claim current ~previous ~bot_token =
    let refuse ?failed_hello current reason =
      refuse_identity ?failed_hello current ~keeper_name reason, Error reason
    in
    match keeper_hello_verdict current ~keeper_name ~previous ~bot ~app_id with
    | Connector_laws.Reject_absent -> refuse ~failed_hello:bot current Slack_app.Hello_without_app_id
    | Reject_wrong -> refuse ~failed_hello:bot current Slack_app.App_id_mismatch
    | Open_here ->
      { current with
        apps = set_phase current.apps keeper_name Slack_gateway_state.Connected
      ; keepers =
          with_open_bot current.keepers ~keeper_name ~bot_token ~bot ~connected:true
      }, Ok ()
    | Close_both other ->
      let conflict keeper_name = Slack_app.Same_app_as { keeper_name; app_id = bot.bot_app_id } in
      let both = refuse_identity current ~keeper_name:other (conflict keeper_name) in
      refuse both (conflict other)
    | Stay_closed other ->
      refuse current (Slack_app.Same_app_as { keeper_name = other; app_id = bot.bot_app_id })
  in
  let changed, result =
    transition (fun current ->
      let next, result =
        match Name_map.find_opt keeper_name current.keepers with
        | Some (With_app { state = Slack_app.Closed (Slack_app.Identity reason); _ }) ->
          current, Error reason
        | Some (With_app { state = Slack_app.Closed (Slack_app.Rejected _ | Slack_app.Gateway_unavailable); _ }
               | Without_app _) | None -> current, Ok ()
        | Some (With_app { state = Slack_app.Verifying | Slack_app.Open _; bot_token; registration }) ->
          (match registration with
           | Reserved _ ->
             let reason = Slack_app.App_id_mismatch in
             refuse_identity current ~keeper_name reason, Error reason
           | Unidentified -> claim current ~previous:None ~bot_token
           | Provisional bot | Verified bot -> claim current ~previous:(Some bot) ~bot_token)
      in
      next, (current != next, result))
  in
  if changed then announce ();
  result

let closed_by_other ~keeper_name =
  match Name_map.find_opt keeper_name (Atomic.get table).keepers with
  | Some (With_app { state = Slack_app.Closed (Slack_app.Identity rejection); _ }) -> Some rejection
  | Some
      ( With_app
          { state = Slack_app.Closed (Slack_app.Rejected _ | Slack_app.Gateway_unavailable)
                    | Slack_app.Verifying | Slack_app.Open _
          ; _
          }
      | Without_app _ )
  | None ->
    None

let bot_of_another_app ~keeper_name ~user_id =
  Name_map.exists
    (fun other slot ->
       match slot with
       | With_app { state = Slack_app.Open { bot; _ }; _ } ->
         (not (String.equal other keeper_name)) && String.equal bot.Slack_app.bot_user_id user_id
       | With_app { state = Slack_app.Verifying | Slack_app.Closed _; _ } | Without_app _ -> false)
    (Atomic.get table).keepers

let keeper_name_of_bot_user_id ~user_id =
  let current = Atomic.get table in
  Name_map.fold
    (fun keeper_name slot found ->
       match found with
       | Some _ -> found
       | None ->
         match slot with
         | With_app { state = Slack_app.Open { bot; _ }; _ }
           when String.equal bot.Slack_app.bot_user_id user_id ->
           Some keeper_name
         | With_app { state = Slack_app.Open _ | Slack_app.Verifying | Slack_app.Closed _; _ }
         | Without_app _ ->
           None)
    current.keepers None

let socket_connected : Slack_gateway_state.connection_state -> bool = function
  | Slack_gateway_state.Connected -> true
  | Slack_gateway_state.Disconnected | Slack_gateway_state.Awaiting_hello
  | Slack_gateway_state.Reconnect_pending _ | Slack_gateway_state.Failed _ ->
    false

let connected_for_keeper ~keeper_name =
  match Name_map.find_opt keeper_name (Atomic.get table).keepers with
  | Some (With_app { state = Slack_app.Open { connected; _ }; _ }) -> connected
  | Some (With_app { state = Slack_app.Verifying | Slack_app.Closed _; _ } | Without_app _) | None ->
    false

let folder_problem_to_string = function
  | Folder_unread detail -> "Slack app files unread, so no Keeper app starts: " ^ detail
  | Stray_file name -> "Slack app file " ^ name ^ " names no Keeper; it is not opened"

let problems_of_table current =
  List.map folder_problem_to_string current.folder_problems
  @ (Name_map.fold
    (fun keeper_name slot problems ->
       let problem reason = Printf.sprintf "Slack app of %s: %s" keeper_name reason in
       match slot with
       | Without_app refusal -> problem (Slack_app.refusal_to_string refusal) :: problems
       | With_app { state = Slack_app.Closed reason; _ } ->
         problem ("closed: " ^ Slack_app.close_reason_to_string reason) :: problems
       | With_app { state = Slack_app.Verifying | Slack_app.Open _; _ } -> problems)
    current.keepers []
  |> List.rev)

type keeper_app_snapshot = {
  keeper_name : string;
  entry : Slack_app.keeper_app_entry;
  gateway_state : Slack_gateway_state.connection_state;
  workspace_id : string option;
  granted_scopes : string list option;
}

type apps_snapshot = {
  startup_error : string option;
  keepers : keeper_app_snapshot list;
  stray_files : string list;
  folder_unread : string option;
  problems : string list;
}

let snapshot () =
  let current = Atomic.get table in
  let keepers =
    Name_map.bindings current.keepers
    |> List.map (fun (keeper_name, slot) ->
         let app_entry = entry_in current.apps keeper_name in
         { keeper_name
         ; entry = entry_of_slot slot
         ; gateway_state = app_entry.connection
         ; workspace_id = app_entry.workspace_id
         ; granted_scopes = app_entry.granted_scopes
         })
  in
  let stray_files, folder_unread =
    List.fold_left
      (fun (strays, unread) problem ->
         match problem with
         | Stray_file name -> name :: strays, unread
         | Folder_unread detail -> strays, Some detail)
      ([], None) current.folder_problems
  in
  { startup_error = current.startup_error
  ; keepers
  ; stray_files = List.sort String.compare stray_files
  ; folder_unread
  ; problems = problems_of_table current
  }

let any_keeper_app_connected () =
  Name_map.exists
    (fun _keeper_name slot ->
       match slot with
       | With_app { state = Slack_app.Open { connected = true; _ }; _ } -> true
       | With_app { state = Slack_app.Open { connected = false; _ } | Slack_app.Verifying | Slack_app.Closed _; _ }
       | Without_app _ ->
         false)
    (Atomic.get table).keepers

let keeper_bot_for ~keeper_name : (Slack_app.bot_identity * string, Slack_app.token_error) result =
  match Env_config_slack.connector_state () with
  | Env_config_slack.Disabled -> Error Slack_app.Slack_disabled
  | Env_config_slack.Invalid_configuration detail -> Error (Slack_app.Slack_config_invalid detail)
  | Env_config_slack.Enabled -> (
    let current = Atomic.get table in
    match current.startup_error, current.inventory with
    | Some _, (Loading | Loaded) ->
      Error (Slack_app.Slack_config_invalid "Slack gateway startup failed")
    | None, Loading -> Error (Slack_app.App_unreachable Slack_app.App_verifying)
    | None, Loaded -> (
      match Name_map.find_opt keeper_name current.keepers with
      | Some (With_app { state = Slack_app.Open { bot; _ }; bot_token; _ }) ->
        Ok (bot, bot_token)
      | Some (With_app { state = Slack_app.Verifying; _ }) ->
        Error (Slack_app.App_unreachable Slack_app.App_verifying)
      | Some (With_app { state = Slack_app.Closed reason; _ }) ->
        Error (Slack_app.App_unreachable (Slack_app.App_closed reason))
      | Some (Without_app refusal) ->
        Error (Slack_app.App_unreachable (Slack_app.App_not_started refusal))
      | None -> Error (Slack_app.App_unreachable Slack_app.No_app_file)))

(* A check is for the named app alone. Fetch both fields in one snapshot. *)
let active_slot ~keeper_name =
  let current = Atomic.get table in
  match Env_config_slack.connector_state (), current.inventory, current.startup_error with
  | Enabled, Loaded, None -> Name_map.find_opt keeper_name current.keepers
  | (Disabled | Invalid_configuration _), _, _
  | Enabled, Loading, _ | Enabled, Loaded, Some _ -> None

let bot_token_for ~keeper_name = Result.map snd (keeper_bot_for ~keeper_name)

let open_keeper_bot ~keeper_name = Result.to_option (keeper_bot_for ~keeper_name)

let installation_is_current ~keeper_name bot =
  match open_keeper_bot ~keeper_name with
  | Some (live, _) -> same_app bot live
  | None -> false

type socket_status = Current | Rechecking | Displaced

let socket_status ~keeper_name ~token ~team_id =
  match active_slot ~keeper_name with
  | Some (With_app { bot_token; state; registration }) when String.equal token bot_token ->
    (match state with
     | Slack_app.Open { bot; _ } ->
       if String.equal bot.team_id team_id then Current else Displaced
     | Slack_app.Verifying ->
       (match registration with
        | Verified bot | Provisional bot ->
          if String.equal bot.team_id team_id then Rechecking else Displaced
        | Unidentified | Reserved _ -> Rechecking)
     | Slack_app.Closed _ -> Displaced)
  | Some (With_app _ | Without_app _) | None -> Displaced

let permits_delivery ~keeper_name ~token check =
  match open_keeper_bot ~keeper_name with
  | Some (bot, live) when String.equal token live -> check ~app_workspace:bot.team_id
  | Some _ | None -> false

let verification_pending ~keeper_name =
  match bot_token_for ~keeper_name with
  | Error (Slack_app.App_unreachable Slack_app.App_verifying) -> true
  | Ok _ | Error (Slack_app.Slack_disabled | Slack_app.Slack_config_invalid _
                 | Slack_app.App_unreachable (No_app_file | App_not_started _ | App_closed _)) ->
    false
;;

(* Register before reading the snapshot. A hello concurrent with the read
   cannot be lost, and cancelling the operation also cancels the wait. *)
let await_verification ~keeper_name =
  Eio.Condition.loop_no_mutex app_changed (fun () ->
    match bot_token_for ~keeper_name with
    | Error (Slack_app.App_unreachable Slack_app.App_verifying) -> None
    | ( Ok _
      | Error
          ( Slack_app.App_unreachable
              (Slack_app.App_closed _ | Slack_app.App_not_started _ | Slack_app.No_app_file)
          | Slack_app.Slack_disabled | Slack_app.Slack_config_invalid _ ) ) as settled ->
      Some settled)

(* A Keeper must be able to take the next request if the gateway never
   returns. A shorter caller budget still wins. A live token is always
   usable without waiting, even at an exhausted deadline. *)
let await_token ~keeper_name ~clock ~timeout_sec =
  match bot_token_for ~keeper_name with
  | Error (Slack_app.App_unreachable Slack_app.App_verifying) as pending ->
    let limit = Slack_rest_client.default_http_timeout_sec in
    let seconds = Option.fold ~none:limit ~some:(Float.min limit) timeout_sec in
    if seconds <= 0. then pending
    else
      Watched_work.run
        ~watcher:(fun () -> Eio.Time.sleep clock seconds; pending)
        (fun () -> await_verification ~keeper_name)
  | (Ok _ | Error (Slack_app.Slack_disabled | Slack_app.Slack_config_invalid _
                  | Slack_app.App_unreachable (No_app_file | App_not_started _ | App_closed _))) as result ->
    result
;;

let await_delivery_token ~keeper_name ~clock =
  await_token ~keeper_name ~clock ~timeout_sec:None
;;

type verification = App_ready | App_unavailable | Verification_timed_out

let await_verified_app ~keeper_name ~clock ~timeout_sec =
  match await_token ~keeper_name ~clock ~timeout_sec with
  | Ok _ -> App_ready
  | Error (Slack_app.App_unreachable Slack_app.App_verifying) -> Verification_timed_out
  | Error (Slack_app.Slack_disabled | Slack_app.Slack_config_invalid _
          | Slack_app.App_unreachable (No_app_file | App_not_started _ | App_closed _)) ->
    App_unavailable
;;

let keeper_app_problems () = problems_of_table (Atomic.get table)

(* A Keeper app's entry follows its connection: a failed connection closes
   it, and an open app is [connected] only while the socket is. [Closed] is
   never overwritten. *)
let follow_connection keepers ~keeper_name (next : Slack_gateway_state.connection_state) =
  match next with
  | Slack_gateway_state.Failed reason -> close_in keepers ~keeper_name reason
  | Slack_gateway_state.Connected | Slack_gateway_state.Disconnected
  | Slack_gateway_state.Awaiting_hello | Slack_gateway_state.Reconnect_pending _ -> (
    match Name_map.find_opt keeper_name keepers with
    | Some (With_app { state = Slack_app.Open { bot; connected }; bot_token; _ })
      when not (Bool.equal connected (socket_connected next)) ->
      with_open_bot keepers ~keeper_name ~bot_token ~bot ~connected:(socket_connected next)
    | Some (With_app { state = Slack_app.Open _ | Slack_app.Verifying | Slack_app.Closed _; _ })
    | Some (Without_app _)
    | None ->
      keepers)

let set_connection ~keeper_name next =
  let changed =
    transition (fun current ->
      (* A socket may publish its own observations after another socket has
         closed it. Neither the public snapshot nor the slot may reopen. *)
      match Name_map.find_opt keeper_name current.keepers with
      | Some (With_app { state = Slack_app.Closed _; _ }) -> current, false
      | Some (With_app { state = Slack_app.Verifying | Slack_app.Open _; _ } | Without_app _)
      | None ->
        let keepers = follow_connection current.keepers ~keeper_name next in
        let changed =
          keepers != current.keepers
          || not (Slack_gateway_state.same_phase (entry_in current.apps keeper_name).connection next)
        in
        { current with apps = set_phase current.apps keeper_name next; keepers }, changed)
  in
  if changed then announce ()

let update_entry ~keeper_name f =
  let previous =
    update (fun current ->
      { current with
        apps = Name_map.add keeper_name (f (entry_in current.apps keeper_name)) current.apps
      })
  in
  entry_in previous.apps keeper_name

let set_workspace_id ~keeper_name next =
  let previous = update_entry ~keeper_name (fun entry -> { entry with workspace_id = next }) in
  if not (Option.equal String.equal previous.workspace_id next) then announce ()

let set_granted_scopes ~keeper_name next =
  let previous = update_entry ~keeper_name (fun entry -> { entry with granted_scopes = next }) in
  if not (Option.equal (List.equal String.equal) previous.granted_scopes next) then
    announce ()

let set_startup_error next =
  let previous = update (fun current -> { current with startup_error = next }) in
  if not (Option.equal String.equal previous.startup_error next) then announce ()
