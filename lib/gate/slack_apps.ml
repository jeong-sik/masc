type entry = {
  connection : Slack_gateway_state.connection_state;
  ready : Channel_gate_connector.ready_info option;
  workspace_id : string option;
  startup_error : string option;
}

module App_map = Map.Make (Slack_app)
module Name_map = Map.Make (String)

(* One immutable value, so a [hello] compares app ids and opens its app in
   one update (RFC a-keeper-has-its-own-slack-app §3.3 step 6). *)
type table = {
  apps : entry App_map.t;
  keepers : Slack_app.keeper_app_entry Name_map.t;
  shared_app_id : string option;  (** The shared app's [hello] app id. *)
}

let not_started =
  { connection = Slack_gateway_state.Disconnected
  ; ready = None
  ; workspace_id = None
  ; startup_error = None
  }

let table : table Atomic.t =
  Atomic.make { apps = App_map.empty; keepers = Name_map.empty; shared_app_id = None }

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

let announce () = Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack

(* {1 A Keeper's own app} *)

let apps_dirname = "apps"
let app_file_extension = ".toml"

let apps_dir ~base_path =
  Filename.concat (Common.connector_state_dir_of_base ~base_path Common.Connector_slack) apps_dirname

let app_file ~base_path ~keeper_name =
  Filename.concat (apps_dir ~base_path) (Common.safe_filename keeper_name ^ app_file_extension)

let keeper_app ~keeper_name = Name_map.find_opt keeper_name (Atomic.get table).keepers

let keeper_route ~keeper_name : Slack_app.keeper_route =
  match keeper_app ~keeper_name with
  | Some (Slack_app.Started _) -> Own_app
  | Some (Slack_app.Not_started _) | None -> Shared_rows

let set_keeper_apps entries =
  let keepers =
    List.fold_left
      (fun keepers (keeper_name, entry) -> Name_map.add keeper_name entry keepers)
      Name_map.empty entries
  in
  ignore (update (fun current -> { current with keepers }) : table);
  announce ()

let close_in keepers ~keeper_name reason =
  match Name_map.find_opt keeper_name keepers with
  | Some (Slack_app.Started (Slack_app.Verifying | Slack_app.Open _)) ->
    Name_map.add keeper_name (Slack_app.Started (Slack_app.Closed reason)) keepers
  | Some (Slack_app.Started (Slack_app.Closed _) | Slack_app.Not_started _) | None -> keepers

(* Open Keeper apps, other than [except], whose verified app id is
   [app_id]. *)
let open_keepers_with_app_id ?except keepers ~app_id =
  let is_except keeper_name = Option.equal String.equal (Some keeper_name) except in
  Name_map.fold
    (fun keeper_name entry found ->
       match entry with
       | Slack_app.Started (Slack_app.Open { bot; connected = _ })
         when String.equal bot.Slack_app.bot_app_id app_id && not (is_except keeper_name) ->
         keeper_name :: found
       | Slack_app.Started (Slack_app.Open _ | Slack_app.Verifying | Slack_app.Closed _)
       | Slack_app.Not_started _ ->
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
      | Some (Slack_app.Started (Slack_app.Closed (Slack_app.Identity rejection))) ->
        verdict := Error rejection;
        current
      | Some (Slack_app.Started (Slack_app.Closed (Slack_app.Rejected _)) | Slack_app.Not_started _)
      | None ->
        verdict := Ok ();
        current
      | Some (Slack_app.Started (Slack_app.Verifying | Slack_app.Open _)) -> (
        match keeper_hello_verdict current ~keeper_name ~bot ~app_id with
        | Ok (), _ ->
          verdict := Ok ();
          { current with
            keepers =
              Name_map.add keeper_name
                (Slack_app.Started (Slack_app.Open { bot; connected = true }))
                current.keepers
          }
        | Error rejection, also_closed ->
          verdict := Error rejection;
          let this = Slack_app.Keeper_app { keeper_name } in
          let keepers =
            List.fold_left
              (fun keepers other ->
                 close_in keepers ~keeper_name:other
                   (Slack_app.Identity (Slack_app.Same_app_as this)))
              (close_in current.keepers ~keeper_name (Slack_app.Identity rejection))
              also_closed
          in
          { current with keepers }))
  in
  if not (Atomic.get table == previous) then announce ();
  !verdict

let claim_shared_hello ~app_id =
  let previous =
    update (fun current ->
      let keepers =
        match app_id with
        | None -> current.keepers
        | Some app_id ->
          List.fold_left
            (fun keepers keeper_name ->
               close_in keepers ~keeper_name
                 (Slack_app.Identity (Slack_app.Same_app_as Slack_app.Shared)))
            current.keepers
            (open_keepers_with_app_id current.keepers ~app_id)
      in
      { current with keepers; shared_app_id = app_id })
  in
  if not (previous.keepers == (Atomic.get table).keepers) then announce ()

let closed_by_other : Slack_app.t -> Slack_app.identity_rejection option = function
  | Slack_app.Shared -> None
  | Slack_app.Keeper_app { keeper_name } -> (
    match keeper_app ~keeper_name with
    | Some (Slack_app.Started (Slack_app.Closed (Slack_app.Identity rejection))) -> Some rejection
    | Some
        (Slack_app.Started (Slack_app.Closed (Slack_app.Rejected _) | Slack_app.Verifying | Slack_app.Open _)
        | Slack_app.Not_started _)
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
  let keeper_bot (keeper_name, (entry : Slack_app.keeper_app_entry)) =
    match entry with
    | Slack_app.Started (Slack_app.Open { bot; _ }) ->
      let this_app =
        match app with
        | Slack_app.Keeper_app { keeper_name = own } -> String.equal own keeper_name
        | Slack_app.Shared -> false
      in
      (not this_app) && String.equal bot.Slack_app.bot_user_id user_id
    | Slack_app.Started (Slack_app.Verifying | Slack_app.Closed _) | Slack_app.Not_started _ ->
      false
  in
  shared_bot || List.exists keeper_bot (Name_map.bindings current.keepers)

let socket_connected : Slack_gateway_state.connection_state -> bool = function
  | Slack_gateway_state.Connected -> true
  | Slack_gateway_state.Disconnected | Slack_gateway_state.Awaiting_hello
  | Slack_gateway_state.Reconnect_pending _ | Slack_gateway_state.Failed _ ->
    false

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
      | Some (Slack_app.Started (Slack_app.Open { bot; connected }))
        when not (Bool.equal connected (socket_connected next)) ->
        Name_map.add keeper_name
          (Slack_app.Started (Slack_app.Open { bot; connected = socket_connected next }))
          keepers
      | Some (Slack_app.Started (Slack_app.Open _ | Slack_app.Verifying | Slack_app.Closed _))
      | Some (Slack_app.Not_started _)
      | None ->
        keepers))

let set_connection app next =
  let previous =
    update (fun current ->
      { current with
        apps = App_map.add app { (entry_in current.apps app) with connection = next } current.apps
      ; keepers = follow_connection current.keepers app next
      })
  in
  let now = Atomic.get table in
  if
    (not (Slack_gateway_state.same_phase (entry_in previous.apps app).connection next))
    || not (previous.keepers == now.keepers)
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
