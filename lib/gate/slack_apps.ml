type entry = {
  connection : Slack_gateway_state.connection_state;
  ready : Channel_gate_connector.ready_info option;
  workspace_id : string option;
  startup_error : string option;
  granted_scopes : string list option;
}

module App_map = Map.Make (Slack_app)
module Name_map = Map.Make (String)

(* A Keeper's app file as the table keeps it. A started app holds its bot
   token beside its state, so no started app is without one. *)
type slot =
  | Without_app of Slack_app.not_started
  | With_app of { state : Slack_app.keeper_app_state; bot_token : string }

(* One immutable value, so a [hello] compares app ids and opens its app in
   one update (RFC a-keeper-has-its-own-slack-app §3.3 step 6). *)
type folder_problem =
  | Folder_unread of string
  | Stray_file of string

(* Before discovery, a missing Keeper says nothing about its route. *)
type inventory = Loading | Loaded

type table = {
  apps : entry App_map.t;
  keepers : slot Name_map.t;
  inventory : inventory;
  folder_problems : folder_problem list;
  shared_app_id : string option;  (** The shared app's [hello] app id. *)
  shared_opened : bool;
      (** [true] once the shared app has opened on this server run (via
          {!claim_shared_hello} or reaching [Connected]). *)
}

let not_started =
  { connection = Slack_gateway_state.Disconnected
  ; ready = None
  ; workspace_id = None
  ; startup_error = None
  ; granted_scopes = None
  }

let table : table Atomic.t =
  Atomic.make
    { apps = App_map.empty
    ; keepers = Name_map.empty
    ; inventory = Loaded
    ; folder_problems = []
    ; shared_app_id = None
    ; shared_opened = false
    }

let entry_in apps app =
  match App_map.find_opt app apps with
  | Some entry -> entry
  | None -> not_started

let find app = entry_in (Atomic.get table).apps app

(* [f] runs again when another writer changed the table first, so every
   caller below passes a pure [f]. Returns the table [f] replaced. *)
let rec update f =
  let current = Atomic.get table in
  let next = f current in
  if Atomic.compare_and_set table current next then current else update f

let app_changed = Eio.Condition.create ()

let announce () =
  Eio.Condition.broadcast app_changed;
  Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack

(* {1 A Keeper's own app} *)

let apps_dirname = "apps"
let app_file_extension = ".toml"

let apps_dir ~base_path =
  Filename.concat (Common.connector_state_dir_of_base ~base_path Common.Connector_slack) apps_dirname

let app_file ~base_path ~keeper_name =
  Filename.concat (apps_dir ~base_path) (Common.safe_filename keeper_name ^ app_file_extension)

let entry_of_slot : slot -> Slack_app.keeper_app_entry = function
  | Without_app reason -> Slack_app.Not_started reason
  | With_app { state; _ } -> Slack_app.Started state

let keeper_app ~keeper_name =
  Option.map entry_of_slot (Name_map.find_opt keeper_name (Atomic.get table).keepers)

let is_discovery_pending current =
  match Env_config_slack.connector_state () with
  | Env_config_slack.Enabled -> (
    match (entry_in current.apps Slack_app.Shared).startup_error, current.inventory with
    | None, Loading -> true
    | Some _, (Loading | Loaded) | None, Loaded -> false)
  | Env_config_slack.Disabled | Env_config_slack.Invalid_configuration _ -> false

let keeper_route_in current ~keeper_name : Slack_app.keeper_route =
  match Name_map.find_opt keeper_name current.keepers with
  | Some (With_app _) -> Own_app
  | Some (Without_app _) | None -> Shared_rows

let keeper_route ~keeper_name = keeper_route_in (Atomic.get table) ~keeper_name

let discovery_pending () = is_discovery_pending (Atomic.get table)

type keeper_route_status =
  | Discovery_pending
  | Route of Slack_app.keeper_route

let keeper_route_status ~keeper_name =
  let current = Atomic.get table in
  if is_discovery_pending current then Discovery_pending
  else Route (keeper_route_in current ~keeper_name)

type keeper_start =
  | Not_starting of Slack_app.not_started
  | Starting of { bot_token : string }

let begin_keeper_app_load () =
  ignore
    (update (fun current ->
       let shared = entry_in current.apps Slack_app.Shared in
       { apps = App_map.singleton Slack_app.Shared { shared with startup_error = None }
       ; inventory = Loading
       ; folder_problems = []
       ; keepers = Name_map.empty
       ; shared_app_id = None
       ; shared_opened = false
       }) : table);
  announce ()

let reset_shared_app () =
  ignore
    (update (fun current ->
       let shared = entry_in current.apps Slack_app.Shared in
       let next_shared = { not_started with startup_error = shared.startup_error } in
       let apps =
         match next_shared.startup_error with
         | None -> App_map.remove Slack_app.Shared current.apps
         | Some _ -> App_map.add Slack_app.Shared next_shared current.apps
       in
       { current with apps; shared_app_id = None; shared_opened = false })
     : table);
  announce ()

let slot_of_start = function
  | Not_starting reason -> Without_app reason
  | Starting { bot_token } -> With_app { state = Slack_app.Verifying; bot_token }

let set_keeper_apps ~folder_problems starts =
  let keepers =
    List.fold_left
      (fun keepers (keeper_name, start) ->
         Name_map.add keeper_name (slot_of_start start) keepers)
      Name_map.empty starts
  in
  ignore (update (fun current -> { current with keepers; inventory = Loaded; folder_problems }) : table);
  announce ()

let upsert_keeper_app ~keeper_name start =
  let app = Slack_app.Keeper_app { keeper_name } in
  let slot = slot_of_start start in
  let app_filename = Common.safe_filename keeper_name ^ app_file_extension in
  ignore
    (update (fun current ->
       let folder_problems =
         List.filter
           (function
             | Stray_file name -> not (String.equal name app_filename)
             | Folder_unread _ -> true)
           current.folder_problems
       in
       { current with
         apps = App_map.remove app current.apps
       ; keepers = Name_map.add keeper_name slot current.keepers
       ; folder_problems
       })
     : table);
  announce ()

let remove_keeper_app ~keeper_name =
  let app = Slack_app.Keeper_app { keeper_name } in
  let previous =
    update (fun current ->
      { current with
        apps = App_map.remove app current.apps
      ; keepers = Name_map.remove keeper_name current.keepers
      })
  in
  if Name_map.mem keeper_name previous.keepers || App_map.mem app previous.apps then
    announce ()

let duplicate_bot_token_owner ?except_keeper ~bot_token () =
  let is_except keeper_name = Option.equal String.equal (Some keeper_name) except_keeper in
  Name_map.fold
    (fun keeper_name slot found ->
       match found with
       | Some _ -> found
       | None ->
         match slot with
         | With_app { state = _; bot_token = other_bot }
           when (not (is_except keeper_name)) && String.equal other_bot bot_token ->
           Some (Slack_app.Keeper_app { keeper_name })
         | With_app _ | Without_app _ -> None)
    (Atomic.get table).keepers None

let with_state keepers ~keeper_name ~bot_token state =
  Name_map.add keeper_name (With_app { state; bot_token }) keepers

let close_in keepers ~keeper_name reason =
  match Name_map.find_opt keeper_name keepers with
  | Some (With_app { state = Slack_app.Verifying | Slack_app.Open _; bot_token }) ->
    with_state keepers ~keeper_name ~bot_token (Slack_app.Closed reason)
  | Some (With_app { state = Slack_app.Closed _; _ } | Without_app _) | None -> keepers

(* Open Keeper apps, other than [except], whose verified app id is
   [app_id]. *)
let open_keepers_with_app_id ?except keepers ~app_id =
  let is_except keeper_name = Option.equal String.equal (Some keeper_name) except in
  Name_map.fold
    (fun keeper_name slot found ->
       match slot with
       | With_app { state = Slack_app.Open { bot; connected = _ }; _ }
         when String.equal bot.Slack_app.bot_app_id app_id && not (is_except keeper_name) ->
         keeper_name :: found
       | With_app { state = Slack_app.Open _ | Slack_app.Verifying | Slack_app.Closed _; _ }
       | Without_app _ ->
         found)
    keepers []

(* RFC §3.3 step 4–5, in order: no app id, the bot token's app differs, the
   same app is already open. Two Keeper apps on one app both close; a Keeper
   app on the shared app closes alone. *)
let keeper_hello_verdict current ~keeper_name ~(bot : Slack_app.bot_identity) ~app_id =
  match app_id with
  | None -> Error Slack_app.Hello_without_app_id, []
  | Some app_id when not (String.equal app_id bot.bot_app_id) -> Error Slack_app.App_id_mismatch, []
  | Some app_id -> (
    let same_keepers = open_keepers_with_app_id ~except:keeper_name current.keepers ~app_id in
    match current.shared_app_id, same_keepers with
    | Some shared, _ when String.equal shared app_id -> Error (Slack_app.Same_app_as Slack_app.Shared), []
    | (Some _ | None), other :: _ ->
      Error (Slack_app.Same_app_as (Slack_app.Keeper_app { keeper_name = other })), same_keepers
    | (Some _ | None), [] -> Ok (), [])

let claim_keeper_hello ~keeper_name ~bot ~app_id =
  let verdict = ref (Ok ()) in
  let previous =
    update (fun current ->
      match Name_map.find_opt keeper_name current.keepers with
      | Some (With_app { state = Slack_app.Closed (Slack_app.Identity rejection); _ }) ->
        verdict := Error rejection;
        current
      | Some (With_app { state = Slack_app.Closed (Slack_app.Rejected _ | Slack_app.Gateway_unavailable); _ } | Without_app _)
      | None ->
        verdict := Ok ();
        current
      | Some (With_app { state = Slack_app.Verifying | Slack_app.Open _; bot_token }) -> (
        match keeper_hello_verdict current ~keeper_name ~bot ~app_id with
        | Ok (), _ ->
          verdict := Ok ();
          let app = Slack_app.Keeper_app { keeper_name } in
          let apps =
            App_map.add app
              { (entry_in current.apps app) with connection = Slack_gateway_state.Connected }
              current.apps
          in
          { current with
            apps
          ; keepers =
              with_state current.keepers ~keeper_name ~bot_token
                (Slack_app.Open { bot; connected = true })
          }
        | Error rejection, also_closed ->
          verdict := Error rejection;
          let this = Slack_app.Keeper_app { keeper_name } in
          let fail_app_in apps ~keeper_name:k reason =
            let app = Slack_app.Keeper_app { keeper_name = k } in
            App_map.add app
              { (entry_in apps app) with connection = Slack_gateway_state.Failed reason }
              apps
          in
          let this_reason = Slack_app.Identity rejection in
          let other_reason = Slack_app.Identity (Slack_app.Same_app_as this) in
          let keepers =
            List.fold_left
              (fun keepers other -> close_in keepers ~keeper_name:other other_reason)
              (close_in current.keepers ~keeper_name this_reason)
              also_closed
          in
          let apps =
            List.fold_left
              (fun apps other -> fail_app_in apps ~keeper_name:other other_reason)
              (fail_app_in current.apps ~keeper_name this_reason)
              also_closed
          in
          { current with apps; keepers }))
  in
  if not (Atomic.get table == previous) then announce ();
  !verdict

let claim_shared_hello ~app_id =
  let previous =
    update (fun current ->
      let closed_keepers =
        match app_id with
        | None -> []
        | Some app_id -> open_keepers_with_app_id current.keepers ~app_id
      in
      let reason = Slack_app.Identity (Slack_app.Same_app_as Slack_app.Shared) in
      let keepers =
        List.fold_left
          (fun keepers keeper_name -> close_in keepers ~keeper_name reason)
          current.keepers closed_keepers
      in
      let apps =
        List.fold_left
          (fun apps keeper_name ->
             let app = Slack_app.Keeper_app { keeper_name } in
             App_map.add app
               { (entry_in apps app) with connection = Slack_gateway_state.Failed reason }
               apps)
          current.apps closed_keepers
      in
      { current with apps; keepers; shared_app_id = app_id; shared_opened = true })
  in
  if (not (previous.keepers == (Atomic.get table).keepers)) || (not previous.shared_opened)
  then announce ()

let closed_by_other : Slack_app.t -> Slack_app.identity_rejection option = function
  | Slack_app.Shared -> None
  | Slack_app.Keeper_app { keeper_name } -> (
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
      None)

let bot_of_another_app app ~user_id =
  let current = Atomic.get table in
  let shared_bot =
    match app with
    | Slack_app.Shared -> false
    | Slack_app.Keeper_app _ -> (
      match (entry_in current.apps Slack_app.Shared).ready with
      | Some ready -> String.equal ready.Channel_gate_connector.ready_bot_user_id user_id
      | None -> false)
  in
  let keeper_bot (keeper_name, slot) =
    match slot with
    | With_app { state = Slack_app.Open { bot; _ }; _ } ->
      let this_app =
        match app with
        | Slack_app.Keeper_app { keeper_name = own } -> String.equal own keeper_name
        | Slack_app.Shared -> false
      in
      (not this_app) && String.equal bot.Slack_app.bot_user_id user_id
    | With_app { state = Slack_app.Verifying | Slack_app.Closed _; _ } | Without_app _ -> false
  in
  shared_bot || List.exists keeper_bot (Name_map.bindings current.keepers)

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
  let current = Atomic.get table in
  match Name_map.find_opt keeper_name current.keepers with
  | Some (With_app { state = Slack_app.Open { connected; _ }; _ }) -> connected
  | Some (With_app { state = Slack_app.Verifying | Slack_app.Closed _; _ }) -> false
  | Some (Without_app _) | None ->
    socket_connected (entry_in current.apps Slack_app.Shared).connection

let folder_problem_to_string = function
  | Folder_unread detail -> "Slack app files unread, so no Keeper app starts: " ^ detail
  | Stray_file name -> "Slack app file " ^ name ^ " names no Keeper; it is not opened"

let problems_of_table current =
  List.map folder_problem_to_string current.folder_problems
  @ (Name_map.fold
    (fun keeper_name slot problems ->
       let problem reason = Printf.sprintf "Slack app of %s: %s" keeper_name reason in
       match slot with
       | Without_app reason -> problem (Slack_app.not_started_to_string reason) :: problems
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
  shared : entry;
  shared_opened : bool;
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
         let app_entry = entry_in current.apps (Slack_app.Keeper_app { keeper_name }) in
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
  { shared = entry_in current.apps Slack_app.Shared
  ; shared_opened = current.shared_opened
  ; keepers
  ; stray_files = List.sort String.compare stray_files
  ; folder_unread
  ; problems = problems_of_table current
  }

let any_keeper_app_connected () =
  let current = Atomic.get table in
  Name_map.exists
    (fun _keeper_name slot ->
       match slot with
       | With_app { state = Slack_app.Open { connected = true; _ }; _ } -> true
       | With_app { state = Slack_app.Open { connected = false; _ } | Slack_app.Verifying | Slack_app.Closed _; _ }
       | Without_app _ ->
         false)
    current.keepers

let route_token ~keeper_name : (Slack_app.keeper_route * string, Slack_app.token_error) result =
  match Env_config_slack.connector_state () with
  | Env_config_slack.Disabled -> Error Slack_app.Slack_disabled
  | Env_config_slack.Invalid_configuration detail -> Error (Slack_app.Slack_config_invalid detail)
  | Env_config_slack.Enabled -> (
    let current = Atomic.get table in
    match (entry_in current.apps Slack_app.Shared).startup_error, current.inventory with
    | Some _, (Loading | Loaded) ->
      Error (Slack_app.Slack_config_invalid "Slack gateway startup failed")
    | None, Loading -> Error (Slack_app.App_unreachable Slack_app.App_verifying)
    | None, Loaded -> (
      match Name_map.find_opt keeper_name current.keepers with
      | Some (With_app { state = Slack_app.Open _; bot_token }) -> Ok (Slack_app.Own_app, bot_token)
      | Some (With_app { state = Slack_app.Verifying; _ }) ->
        Error (Slack_app.App_unreachable Slack_app.App_verifying)
      | Some (With_app { state = Slack_app.Closed reason; _ }) ->
        Error (Slack_app.App_unreachable (Slack_app.App_closed reason))
      | Some (Without_app _) | None -> (
        match Env_config_slack.bot_token_opt () with
        | Some token -> Ok (Slack_app.Shared_rows, token)
        | None -> Error Slack_app.Shared_token_unset)))

type chosen_route_error =
  | Token_unavailable of Slack_app.token_error
  | Route_changed

let same_route chosen current =
  match chosen, current with
  | Slack_app.Own_app, Slack_app.Own_app | Slack_app.Shared_rows, Slack_app.Shared_rows -> true
  | Slack_app.Own_app, Slack_app.Shared_rows | Slack_app.Shared_rows, Slack_app.Own_app -> false

let token_for_chosen_route ~keeper_name ~chosen =
  match route_token ~keeper_name with
  | Error error -> Error (Token_unavailable error)
  | Ok (current, token) -> if same_route chosen current then Ok token else Error Route_changed

let chosen_route_error_to_string = function
  | Token_unavailable error -> Slack_app.token_error_to_string error
  | Route_changed ->
    "Slack route changed between target validation and token selection; refusing to use the \
     other app's bot token"

(* A check is for the named app, not the Keeper's current delivery route.
   Fetch both fields in one snapshot and never substitute the shared app. *)
let open_keeper_bot ~keeper_name =
  let current = Atomic.get table in
  match Env_config_slack.connector_state (), current.inventory,
        (entry_in current.apps Slack_app.Shared).startup_error with
  | Enabled, Loaded, None ->
      (match Name_map.find_opt keeper_name current.keepers with
       | Some (With_app { state = Slack_app.Open { bot; _ }; bot_token }) -> Some (bot, bot_token)
       | None | Some (Without_app _ | With_app { state = Slack_app.Verifying | Slack_app.Closed _; _ }) -> None)
  | (Disabled | Invalid_configuration _), _, _
  | Enabled, Loading, _ | Enabled, Loaded, Some _ -> None

let bot_token_for ~keeper_name = Result.map snd (route_token ~keeper_name)

(* Register before reading the snapshot. A hello concurrent with the read
   cannot be lost, and cancelling the operation also cancels the wait. *)
let await_delivery_token ~keeper_name ~shared_target =
  let settled =
    Eio.Condition.loop_no_mutex app_changed (fun () ->
      match route_token ~keeper_name with
      | Error (Slack_app.App_unreachable Slack_app.App_verifying) -> None
      | (Ok _ | Error (Slack_app.App_unreachable (Slack_app.App_closed _)
                      | Slack_app.Shared_token_unset | Slack_app.Slack_disabled
                      | Slack_app.Shared_route_missing | Slack_app.Shared_route_unreadable _
                      | Slack_app.Slack_config_invalid _)) as settled -> Some settled)
  in
  match settled with
  | Error _ as error -> error
  | Ok (Slack_app.Own_app, token) -> Ok token
  | Ok (Slack_app.Shared_rows, token) ->
    (* A missing or unread app file alone cannot authorize a shared reply.
       Check the row after waiting, even on a resumed operation. *)
    (match shared_target () with
     | Ok (Some target) when String.equal target keeper_name -> Ok token
     | Ok (Some _ | None) -> Error Slack_app.Shared_route_missing
     | Error error -> Error (Slack_app.Shared_route_unreadable error))

let keeper_app_problems () = problems_of_table (Atomic.get table)

let reaching_app ~keeper_name =
  match keeper_route ~keeper_name with
  | Slack_app.Own_app -> Slack_app.Keeper_app { keeper_name }
  | Slack_app.Shared_rows -> Slack_app.Shared

let workspace_id_for ~keeper_name = (find (reaching_app ~keeper_name)).workspace_id

let open_workspace_ids () =
  let current = Atomic.get table in
  let keeper_ids =
    Name_map.fold
      (fun keeper_name slot ids ->
         match slot with
         | With_app { state = Slack_app.Open _; _ } ->
           (entry_in current.apps (Slack_app.Keeper_app { keeper_name })).workspace_id :: ids
         | With_app { state = Slack_app.Verifying | Slack_app.Closed _; _ } | Without_app _ -> ids)
      current.keepers []
  in
  (entry_in current.apps Slack_app.Shared).workspace_id :: keeper_ids
  |> List.filter_map Fun.id
  |> List.sort_uniq String.compare

(* A Keeper app's entry follows its connection: a failed connection closes
   it, and an open app is [connected] only while the socket is. [Closed] is
   never overwritten. *)
let follow_connection keepers app (next : Slack_gateway_state.connection_state) =
  match app with
  | Slack_app.Shared -> keepers
  | Slack_app.Keeper_app { keeper_name } -> (
    match next with
    | Slack_gateway_state.Failed reason -> close_in keepers ~keeper_name reason
    | Slack_gateway_state.Connected | Slack_gateway_state.Disconnected
    | Slack_gateway_state.Awaiting_hello | Slack_gateway_state.Reconnect_pending _ -> (
      match Name_map.find_opt keeper_name keepers with
      | Some (With_app { state = Slack_app.Open { bot; connected }; bot_token })
        when not (Bool.equal connected (socket_connected next)) ->
        with_state keepers ~keeper_name ~bot_token
          (Slack_app.Open { bot; connected = socket_connected next })
      | Some (With_app { state = Slack_app.Open _ | Slack_app.Verifying | Slack_app.Closed _; _ })
      | Some (Without_app _)
      | None ->
        keepers))

let set_connection app next =
  let previous =
    update (fun current ->
      let shared_opened =
        match app, next with
        | Slack_app.Shared, Slack_gateway_state.Connected -> true
        | ( Slack_app.Shared
          , ( Slack_gateway_state.Disconnected
            | Slack_gateway_state.Awaiting_hello
            | Slack_gateway_state.Reconnect_pending _
            | Slack_gateway_state.Failed _ ) )
        | ( Slack_app.Keeper_app _
          , ( Slack_gateway_state.Connected
            | Slack_gateway_state.Disconnected
            | Slack_gateway_state.Awaiting_hello
            | Slack_gateway_state.Reconnect_pending _
            | Slack_gateway_state.Failed _ ) ) ->
          current.shared_opened
      in
      { current with
        apps = App_map.add app { (entry_in current.apps app) with connection = next } current.apps
      ; keepers = follow_connection current.keepers app next
      ; shared_opened
      })
  in
  let now = Atomic.get table in
  if
    (not (Slack_gateway_state.same_phase (entry_in previous.apps app).connection next))
    || not (previous.keepers == now.keepers)
    || not (Bool.equal previous.shared_opened now.shared_opened)
  then announce ()

let update_entry app f =
  let previous =
    update (fun current ->
      { current with apps = App_map.add app (f (entry_in current.apps app)) current.apps })
  in
  entry_in previous.apps app

let set_ready app ready =
  ignore (update_entry app (fun entry -> { entry with ready = Some ready }) : entry);
  announce ()

let set_workspace_id app next =
  let previous = update_entry app (fun entry -> { entry with workspace_id = next }) in
  if not (Option.equal String.equal previous.workspace_id next) then announce ()

let set_startup_error app next =
  let previous = update_entry app (fun entry -> { entry with startup_error = next }) in
  if not (Option.equal String.equal previous.startup_error next) then announce ()

let set_granted_scopes app next =
  let previous = update_entry app (fun entry -> { entry with granted_scopes = next }) in
  if not (Option.equal (List.equal String.equal) previous.granted_scopes next) then
    announce ()
