module U = Yojson.Safe.Util
module Store = Channel_gate_binding_store
module Discord_binding = Channel_gate_discord_binding
module Guild_registry = Channel_gate_discord_guild_registry

type binding = Store.binding = {
  channel_id : string;
  keeper_name : string;
}

let connector_id = Gate_connector_announce.discord
let display_name = "Discord"
let channel = "discord"


let discord_path ~filename () =
  Filename.concat
    (Common.connector_state_dir_of_base
       ~base_path:(Env_config_core.base_path ()) Common.Connector_discord)
    filename

let binding_store_path = discord_path ~filename:Common.connector_bindings_filename
let binding_audit_path = discord_path ~filename:Common.connector_binding_audit_filename

(* Discord writes its own rows and audit lines ([Channel_gate_discord_binding]):
   every audit line has a [guild_id], filled for a server row and empty for a
   channel row, which is the [Include_empty] shape the dashboard reads. *)
let binding_store =
  Store.create ~connector_id ~binding_store_path ~binding_store_read_path:binding_store_path
    ~binding_audit_path ~binding_audit_read_path:binding_audit_path
    ~guild_id_field:Store.Include_empty

let read_rows_result () = Discord_binding.read binding_store

(* The shared channel view the status JSON, the directory refresh and presence
   read; a server row names no channel. *)
let read_bindings_result () =
  read_rows_result () |> Result.map Discord_binding.channel_bindings
let read_recent_audit ~limit = Store.read_recent_audit binding_store ~limit

type binding_lookup_error =
  | Binding_store_read_failed of Store.binding_store_error
  | Workspace_read_failed of Unix.error

let pp_binding_lookup_error formatter = function
  | Workspace_read_failed code ->
    Format.fprintf formatter "Discord workspace lookup failed: %s" (Unix.error_message code)
  | Binding_store_read_failed detail ->
    Format.fprintf
      formatter
      "Discord binding store read failed: %s"
      (Store.binding_store_error_to_string detail)

let binding_lookup_error_to_string error =
  Format.asprintf "%a" pp_binding_lookup_error error

let read_bindings_lookup_result () =
  read_bindings_result ()
  |> Result.map_error (fun detail -> Binding_store_read_failed detail)

let read_rows_lookup_result () =
  read_rows_result ()
  |> Result.map_error (fun detail -> Binding_store_read_failed detail)

let configured_channel_ids_result () =
  read_bindings_lookup_result ()
  |> Result.map (List.map (fun (binding : binding) -> binding.channel_id))

(* ── Thread registry ──────────────────────────────────────────────
   Thread→parent mapping populated from THREAD_CREATE gateway events.
   Used by [resolve_keeper_for_channel_result] to resolve bindings for thread
   messages whose channel_id is the thread's snowflake, not the parent
   channel's. Module-level mutable state (same pattern as [last_ready]). *)

let thread_parent_table : (string, string) Hashtbl.t =
  Hashtbl.create 16

let thread_parent_table_mu = Eio.Mutex.create ()

let register_thread ~thread_id ~parent_channel_id =
  let tid = String.trim thread_id in
  let pid = String.trim parent_channel_id in
  if tid <> "" && pid <> "" then
    Eio.Mutex.use_rw ~protect:true thread_parent_table_mu
    @@ fun () -> Hashtbl.replace thread_parent_table tid pid

let parent_channel_of_thread ~channel_id : string option =
  let cid = String.trim channel_id in
  if cid = "" then None
  else Eio.Mutex.use_ro thread_parent_table_mu
    @@ fun () -> Hashtbl.find_opt thread_parent_table cid

let is_known_thread ~channel_id =
  let cid = String.trim channel_id in
  cid <> ""
  && Eio.Mutex.use_ro thread_parent_table_mu
    @@ fun () -> Hashtbl.mem thread_parent_table cid

let registered_thread_count () =
  Eio.Mutex.use_ro thread_parent_table_mu
  @@ fun () -> Hashtbl.length thread_parent_table

let unregister_thread ~thread_id =
  let tid = String.trim thread_id in
  if tid <> "" then
    Eio.Mutex.use_rw ~protect:true thread_parent_table_mu
    @@ fun () -> Hashtbl.remove thread_parent_table tid

(* Channel→guild registry. A server row covers the channels of its guild, and
   Discord names a channel's guild only on the messages and channel lists it
   sends, so the relation is kept from those: a message seen at ingress and a
   guild's channel list read by the directory refresh. The registry is a cache
   file beside the binding store that a restart reads back; a channel Discord
   never named stays uncovered. *)
let guild_registry_path () =
  Filename.concat (Filename.dirname (binding_store_path ())) Guild_registry.filename

let guild_registry = Guild_registry.create ~path:guild_registry_path

let register_channel_guild ~channel_id ~guild_id =
  Guild_registry.register guild_registry ~channel_id ~guild_id

let register_guild_channels ~guild_id ~channel_ids =
  Guild_registry.register_guild guild_registry ~guild_id ~channel_ids

let guild_of_channel ~channel_id = Guild_registry.find guild_registry ~channel_id

(* A thread is in its parent's guild when no message named it yet. *)
let known_guild ~channel_id ~parent_channel_id =
  match guild_of_channel ~channel_id with
  | Some _ as known -> known
  | None -> Option.bind parent_channel_id (fun channel_id -> guild_of_channel ~channel_id)

let server_covers ~servers ~channel_id =
  match known_guild ~channel_id ~parent_channel_id:(parent_channel_of_thread ~channel_id) with
  | Some guild -> List.exists (String.equal guild) servers
  | None -> false

let bot_token_opt () = Env_config_discord.bot_token_opt ()

let gateway_state_of = function
  | Discord_gateway_state.Disconnected -> Channel_gate_connector.Gateway_disconnected
  | Awaiting_hello -> Gateway_awaiting_hello
  | Identifying -> Gateway_identifying
  | Resuming -> Gateway_resuming
  | Connected _ -> Gateway_connected
  | Reconnect_pending _ -> Gateway_reconnect_pending
  | Failed _ -> Gateway_failed

(* The in-process gateway is the only Discord transport; its run
   loop publishes the typed connection state. *)
let gateway_connected = function
  | Discord_gateway_state.Connected _ -> true
  | Disconnected | Awaiting_hello | Identifying | Resuming
  | Reconnect_pending _ | Failed _ ->
      false

(* Bot identity captured from the gateway's READY dispatch; the in-process
   gateway keeps it in memory. *)
type ready_info = Channel_gate_connector.ready_info

let last_ready : ready_info option Atomic.t = Atomic.make None
let last_bot_user_name : string option Atomic.t = Atomic.make None
let current_guild_ids_ref : string list Atomic.t = Atomic.make []
let startup_error_ref : string option Atomic.t = Atomic.make None

let publish_startup_error next =
  let previous = Atomic.exchange startup_error_ref next in
  if not (Option.equal String.equal previous next) then
    Gate_connector_announce.changed ~connector_id

let record_startup_error message = publish_startup_error (Some message)
let clear_startup_error () = publish_startup_error None

let record_ready ~bot_user_id ~bot_user_name ~guild_ids =
  Atomic.set last_ready
    (Some
       {
         ready_bot_user_id = bot_user_id;
         (* NDT-OK: READY wall-clock is operator-facing telemetry only
            (status_json last_ready_at); no control flow reads it. *)
         ready_at = Gate_time_util.iso8601_of_unix (Unix.gettimeofday ());
       });
  Atomic.set last_bot_user_name bot_user_name;
  Atomic.set current_guild_ids_ref guild_ids;
  (* A Keeper's channels tab draws the bot and its guilds (RFC-0480 §3.4). *)
  Gate_connector_announce.changed ~connector_id

let current_guild_ids () = Atomic.get current_guild_ids_ref

let current_bot_user_id () =
  Option.map
    (fun (ready : ready_info) -> ready.Channel_gate_connector.ready_bot_user_id)
    (Atomic.get last_ready)

type directory_observation = {
  phase : Channel_gate_connector.directory_phase;
  server_count : int;
  channel_count : int;
  person_count : int;
  authentication_failed : string list;
  permission_denied : string list;
  errors : string list;
  updated_at : string option;
}

let empty_directory_observation : directory_observation =
  { phase = Channel_gate_connector.Directory_not_started
  ; server_count = 0
  ; channel_count = 0
  ; person_count = 0
  ; authentication_failed = []
  ; permission_denied = []
  ; errors = []
  ; updated_at = None
  }

let directory_observation : directory_observation Atomic.t =
  Atomic.make empty_directory_observation

let clear_identity () =
  Atomic.set last_ready None;
  Atomic.set last_bot_user_name None;
  Atomic.set current_guild_ids_ref [];
  Atomic.set directory_observation empty_directory_observation;
  Gate_connector_announce.changed ~connector_id

(* A Keeper's channels tab draws the directory phase, its counts and its
   errors, so each refresh announces when it starts and when it ends. *)
let record_directory_refresh_started () =
  let previous = Atomic.get directory_observation in
  Atomic.set directory_observation { previous with phase = Channel_gate_connector.Directory_refreshing };
  Gate_connector_announce.changed ~connector_id

let record_directory_refresh_finished ~server_count ~channel_count ~person_count
    ~authentication_failed ~permission_denied ~errors =
  let authentication_failed =
    List.sort_uniq String.compare authentication_failed
  in
  let permission_denied = List.sort_uniq String.compare permission_denied in
  let errors = List.sort_uniq String.compare errors in
  Atomic.set directory_observation
    { phase =
        (if authentication_failed = [] && permission_denied = [] && errors = []
         then Channel_gate_connector.Directory_complete
         else Channel_gate_connector.Directory_partial)
    ; server_count
    ; channel_count
    ; person_count
    ; authentication_failed
    ; permission_denied
    ; errors
    ; updated_at = Some (Gate_time_util.iso8601_of_unix (Unix.gettimeofday ()))
    };
  Gate_connector_announce.changed ~connector_id

(* One reading of the connector, rendered by [status_json] and
   [connector_json] alike so the two views cannot disagree. Values computed
   from other fields ([connected] from [gateway_state], [pid] from
   [available]) are computed at render time, not stored beside their source. *)
type status = {
  available : bool;
  error : string;
  token_present : bool;
  enabled : bool;
  config_state : Channel_gate_connector.config_state;
  credential_source : Env_config_discord.credential_source;
  gateway_state : Discord_gateway_state.connection_state;
  binding_store_path : string;
  audit_path : string;
  updated_at : string;
  directory : directory_observation;
  binding_rows : (Discord_binding.row list, string) result;
  binding_read : (binding list, string) result;
  recent_audit : Yojson.Safe.t list;
  trigger_policy : Discord_gateway_state.trigger_policy;
  last_ready : ready_info option;
  bot_user_name : string option;
  guild_count : int;
}

let read_status ~audit_limit =
  let binding_store_path = binding_store_path () in
  let audit_path = binding_audit_path () in
  (* One read feeds both views, so the channel list and the target list of
     one status cannot disagree. *)
  let binding_rows =
    read_rows_lookup_result () |> Result.map_error binding_lookup_error_to_string
  in
  let binding_read = Result.map Discord_binding.channel_bindings binding_rows in
  let binding_error =
    match binding_read with Ok _ -> None | Error error -> Some error
  in
  let recent_audit = read_recent_audit ~limit:audit_limit in
  let gateway_state = Discord_gateway_client.connection_state () in
  let startup_error = Atomic.get startup_error_ref in
  let startup_ok = Option.is_none startup_error in
  let connector_state = Env_config_discord.connector_state () in
  let enabled =
    match connector_state with
    | Env_config_discord.Enabled -> true
    | Env_config_discord.Disabled | Env_config_discord.Invalid_configuration _ -> false
  in
  let config_state =
    match startup_error, connector_state with
    | Some detail, _ -> Channel_gate_connector.Config_invalid detail
    | None, Env_config_discord.Invalid_configuration detail ->
      Channel_gate_connector.Config_invalid detail
    | None, Env_config_discord.Disabled -> Channel_gate_connector.Config_disabled
    | None, Env_config_discord.Enabled -> Channel_gate_connector.Config_enabled
  in
  let unavailable_reason = Env_config_discord.unavailable_reason () in
  let credential_source = Env_config_discord.credential_source () in
  let token_present = Option.is_some (bot_token_opt ()) in
  let transport_available =
    match gateway_state with
    | Disconnected -> token_present
    | Awaiting_hello | Identifying | Resuming | Connected _
    | Reconnect_pending _ | Failed _ -> true
  in
  let available = enabled && startup_ok && transport_available && Result.is_ok binding_read in
  (* NDT-OK: status_json is a dashboard observation boundary; this timestamp
     only reports gateway freshness and is not used for control flow. *)
  let updated_at = Gate_time_util.iso8601_of_unix (Unix.gettimeofday ()) in
  let gateway_error =
    match unavailable_reason with
    | Some reason -> reason
    | None ->
      (match gateway_state with
       | Disconnected ->
         if token_present then "" else "DISCORD_BOT_TOKEN is unset or empty"
       | Failed msg -> msg
       | Awaiting_hello | Identifying | Resuming | Connected _
       | Reconnect_pending _ -> "")
  in
  let registry_error =
    Option.map Guild_registry.error_to_string (Guild_registry.fault guild_registry)
  in
  let error =
    match startup_error with
    | Some message -> message
    | None ->
      [ (if String.equal gateway_error "" then None else Some gateway_error)
      ; binding_error
      ; registry_error
      ]
      |> List.filter_map Fun.id
      |> String.concat "; "
  in
  {
    available;
    error;
    token_present;
    enabled;
    config_state;
    credential_source;
    gateway_state;
    binding_store_path;
    audit_path;
    updated_at;
    directory = Atomic.get directory_observation;
    binding_rows;
    binding_read;
    recent_audit;
    trigger_policy = Runtime_params.get Connector_trigger_params.discord;
    last_ready = Atomic.get last_ready;
    bot_user_name = Atomic.get last_bot_user_name;
    guild_count = List.length (current_guild_ids ());
  }

let status_connected status = status.enabled && gateway_connected status.gateway_state

let last_ready_at status =
  (* The READY timestamp survives reconnect_pending/resuming dips, so
     operators can tell "was up, recovering" from "never came up" — current
     liveness is gateway_state. *)
  Option.map (fun (ready : ready_info) -> ready.ready_at) status.last_ready

let bot_user_id status =
  match status.last_ready with
  | Some { ready_bot_user_id; _ } -> ready_bot_user_id
  | None -> ""

let gate_healthy_json status = if status_connected status then `Bool true else `Null

let gate_health_checked_at status = if status_connected status then status.updated_at else ""

(* NDT-OK: pid is process identity telemetry for operators; availability and
   connection status come from the gateway state. *)
let pid status = if status.available then Unix.getpid () else 0

(* Every row, channel and server, with its stance. [configured_bindings]
   stays the channel-only list every connector shares. A store that cannot be
   read shows an empty list; [error] says why. *)
let target_of_row (row : Discord_binding.row) : Channel_gate_connector.stanced_target =
  { row_kind =
      (match row.target with
       | Discord_binding.Channel _ -> Channel_gate_connector.Channel_target
       | Server _ -> Server_target)
  ; row_id = Discord_binding.target_id row.target
  ; row_keeper_name = row.keeper_name
  ; row_stance =
      { trigger =
          Option.map Discord_gateway_state.trigger_policy_to_string row.stance.trigger
      ; unmentioned =
          (match row.stance.unmentioned with
           | Discord_binding.Ignore -> Channel_gate_connector.Unmentioned_ignore
           | Passive -> Unmentioned_passive
           | Wake -> Unmentioned_wake)
      }
  }

let targets_of_rows = function
  | Ok rows -> List.map target_of_row rows
  | Error _ -> []

let credential_source_of :
    Env_config_discord.credential_source -> Channel_gate_connector.credential_source =
  function
  | `File -> Credential_file
  | `Env -> Credential_env
  | `None -> Credential_none

let rows_of_status (status : status) : Channel_gate_connector.rows =
  { binding_read = status.binding_read
  ; target_rows = Channel_gate_connector.Stanced_rows (targets_of_rows status.binding_rows)
  ; binding_store_path = status.binding_store_path
  ; audit_path = status.audit_path
  ; recent_audit = status.recent_audit
  }

let snapshot_of_status (status : status) : Channel_gate_connector.snapshot =
  { available = status.available
  ; connected = status_connected status
  ; stale = false
  ; error = status.error
  ; updated_at = status.updated_at
  ; bot_token_present = Some status.token_present
  ; credential_source = Some (credential_source_of status.credential_source)
  ; imessage = None
  ; imessage_config = None
  ; runtime =
      Channel_gate_connector.Gateway
        { state = gateway_state_of status.gateway_state
        ; enabled = status.enabled
        ; config_state = status.config_state
        ; trigger_policy =
            Discord_gateway_state.trigger_policy_to_string status.trigger_policy
        ; sockets =
            Channel_gate_connector.Bot_socket
              { bot_token_present = status.token_present
              ; last_ready_at = last_ready_at status
              ; directory =
                  Some
                    { phase = status.directory.phase
                    ; bot_user_name = status.bot_user_name
                    ; guild_count = status.guild_count
                    ; server_count = status.directory.server_count
                    ; channel_count = status.directory.channel_count
                    ; person_count = status.directory.person_count
                    ; authentication_failed = status.directory.authentication_failed
                    ; permission_denied = status.directory.permission_denied
                    ; errors = status.directory.errors
                    ; updated_at = status.directory.updated_at
                    }
              }
        }
  ; details =
      [ "status_source", `String "in_process_gateway"
      ; "bot_user_id", `String (bot_user_id status)
      ; "gate_base_url", `String "in-process"
      ; "gate_healthy", gate_healthy_json status
      ; "gate_health_checked_at", `String (gate_health_checked_at status)
      ; "pid", `Int (pid status)
      ]
  ; descriptor_details = [ "capabilities", Channel_gate_connector_capability.all_json ]
  }

let read ?(audit_limit = 10) () =
  let status = read_status ~audit_limit in
  snapshot_of_status status, rows_of_status status

let snapshot () = fst (read ())

let status_json () =
  let snapshot, rows = read () in
  Channel_gate_connector.snapshot_status_json ~channel ~rows snapshot

let connector_json () =
  let snapshot, rows = read () in
  Channel_gate_connector.snapshot_connector_json ~connector_id ~display_name ~channel ~rows
    snapshot

let bind_target ~target ~keeper_name ~stance ~actor_name =
  Discord_binding.bind binding_store ~target ~keeper_name ~stance ~actor_name
  |> Result.map_error Store.mutation_error_to_string
  |> Result.map (fun () -> status_json ())

let bind ~channel_id ~keeper_name ~actor_name =
  bind_target
    ~target:(Discord_binding.Channel channel_id)
    ~keeper_name
    ~stance:Discord_binding.default_stance
    ~actor_name

let unbind_target ?expected_keeper_name ~target ~actor_name () =
  Discord_binding.unbind binding_store ?expected_keeper_name ~target ~actor_name ()
  |> Result.map_error Store.mutation_error_to_string
  |> Result.map (fun () -> status_json ())

let unbind ~channel_id ~actor_name =
  unbind_target ~target:(Discord_binding.Channel channel_id) ~actor_name ()

let unbind_if_keeper ~channel_id ~expected_keeper_name ~actor_name =
  unbind_target
    ~expected_keeper_name
    ~target:(Discord_binding.Channel channel_id)
    ~actor_name
    ()

(* ---------------------------------------------------------------- *)
(* In-process gateway support                                       *)
(* ---------------------------------------------------------------- *)

type keeper_binding_resolution = {
  keeper_name : string;
  incoming_channel_id : string;
  bound : Discord_binding.target;
  matched_by : Discord_binding.matched_by;
  stance : Discord_binding.stance;
  parent_channel_id : string option;
}

let current_thread_parent ~channel_id =
  match parent_channel_of_thread ~channel_id with
  | Some parent when not (String.equal parent channel_id) -> Some parent
  | Some _ | None -> None

let resolve_keeper_binding ~channel_id ~parent_channel_id ~guild_id =
  if String.equal channel_id "" then Ok None
  else
    read_rows_lookup_result ()
    |> Result.map (fun rows ->
         Discord_binding.resolve rows ~channel_id ~parent_channel_id ~guild_id
         |> Option.map (fun ((row : Discord_binding.row), matched_by) ->
              { keeper_name = row.keeper_name
              ; incoming_channel_id = channel_id
              ; bound = row.target
              ; matched_by
              ; stance = row.stance
              ; parent_channel_id
              }))

let resolve_keeper_for_channel_result ~channel_id ~guild_id =
  let channel_id = String.trim channel_id in
  resolve_keeper_binding
    ~channel_id
    ~parent_channel_id:(current_thread_parent ~channel_id)
    ~guild_id

let resolve_keeper_for_recorded_channel_result ~channel_id ~parent_channel_id ~guild_id =
  match current_thread_parent ~channel_id with
  | Some live_parent when parent_channel_id <> Some live_parent -> Ok None
  | Some _ | None -> resolve_keeper_binding ~channel_id ~parent_channel_id ~guild_id

let same_workspace ~base_path =
  try Ok (String.equal (Unix.realpath base_path) (Unix.realpath (Env_config_core.base_path ())))
  with Unix.Unix_error (code, _, _) -> Error (Workspace_read_failed code)

let current_token token = Option.equal String.equal (bot_token_opt ()) (Some token)

let current_installation ~base_path ~token =
  same_workspace ~base_path = Ok true && current_token token

let current_binding ~base_path ~channel_id ~parent_channel_id ~guild_id =
  match same_workspace ~base_path with
  | Ok true -> resolve_keeper_for_recorded_channel_result ~channel_id ~parent_channel_id ~guild_id
  | Ok false -> Ok None
  | Error _ as failure -> failure

let check_recipient ~base_path ~keeper_name ~channel_id ~parent_channel_id ~guild_id =
  match current_binding ~base_path ~channel_id ~parent_channel_id ~guild_id with
  | Ok (Some binding) -> Discord_rest_client.permission (String.equal binding.keeper_name keeper_name)
  | Ok None -> Error Discord_rest_client.Withdrawn
  | Error error ->
    Log.Gate.warn "Discord recipient check: %s" (binding_lookup_error_to_string error);
    Error Discord_rest_client.Unverifiable

let current_recipient ~base_path ~keeper_name ~channel_id ~parent_channel_id ~guild_id =
  Result.is_ok (check_recipient ~base_path ~keeper_name ~channel_id ~parent_channel_id ~guild_id)

type post_location = {
  guild_id : string option;
  parent_channel_id : string option;
}

let check_post_location ~base_path ~keeper_name ~channel_id =
  let parent_channel_id = current_thread_parent ~channel_id in
  let guild_id = known_guild ~channel_id ~parent_channel_id in
  check_recipient ~base_path ~keeper_name ~channel_id ~parent_channel_id ~guild_id
  |> Result.map (fun () -> { guild_id; parent_channel_id })

let current_post_location ~base_path ~keeper_name ~channel_id =
  Result.to_option (check_post_location ~base_path ~keeper_name ~channel_id)

let current_post_target ~base_path ~keeper_name ~channel_id =
  Option.is_some (current_post_location ~base_path ~keeper_name ~channel_id)

let keeper_for_channel_result ~channel_id =
  resolve_keeper_for_channel_result ~channel_id ~guild_id:None
  |> Result.map
       (Option.map (fun resolution -> resolution.keeper_name))

(* Presence surface. Both recomputed per call — no cached
   presence state. *)

let bound_channels ~keeper_name =
  let keeper_name = String.trim keeper_name in
  if String.equal keeper_name "" then Ok []
  else
    read_bindings_result ()
    |> Result.map
         (List.filter_map (fun (binding : binding) ->
            if String.equal binding.keeper_name keeper_name
            then Some binding.channel_id
            else None))

let bound_channels_result ~keeper_name =
  bound_channels ~keeper_name
  |> Result.map_error (fun error -> Binding_store_read_failed error)

type bound_targets =
  { channels : string list
  ; servers : string list
  }

let bound_targets ~keeper_name =
  let keeper_name = String.trim keeper_name in
  if String.equal keeper_name "" then Ok { channels = []; servers = [] }
  else
    read_rows_result ()
    |> Result.map (fun rows ->
         let owned =
           List.filter
             (fun (row : Discord_binding.row) ->
                String.equal row.keeper_name keeper_name)
             rows
         in
         let ids kind =
           List.filter_map
             (fun (row : Discord_binding.row) ->
                match row.target, kind with
                | Discord_binding.Channel id, `Channel
                | Discord_binding.Server id, `Server -> Some id
                | Discord_binding.Channel _, `Server
                | Discord_binding.Server _, `Channel -> None)
             owned
         in
         { channels = ids `Channel; servers = ids `Server })

let bound_targets_result ~keeper_name =
  bound_targets ~keeper_name
  |> Result.map_error (fun error -> Binding_store_read_failed error)

let connected () =
  Env_config_discord.is_enabled () && gateway_connected (Discord_gateway_client.connection_state ())

type send_error =
  | Missing_token
  | Rest_error of Discord_rest_client.error
  | Partially_posted of
      { posted : string * string list
      ; error : Discord_rest_client.error
      }

let pp_send_error fmt = function
  | Missing_token ->
    Format.fprintf fmt "DISCORD_BOT_TOKEN is unset or empty"
  | Rest_error e ->
    Format.fprintf fmt "discord rest error: %a" Discord_rest_client.pp_error e
  | Partially_posted { posted = first, rest; error } ->
    Format.fprintf
      fmt
      "part of the text was posted (message ids %s), then discord rest error: %a"
      (String.concat ", " (first :: rest))
      Discord_rest_client.pp_error
      error

(* [posted] is the message ids, newest first. Once a chunk is in the channel,
   a later failure must name it, or a retry posts it twice. *)
let after_posted posted error =
  match List.rev posted, error with
  | first :: rest, Rest_error error -> Partially_posted { posted = first, rest; error }
  | [], (Missing_token | Rest_error _ | Partially_posted _)
  | _ :: _, (Missing_token | Partially_posted _) -> error

type outbound_message =
  { content : string
  ; allowed_user_mentions : string list
  }

let text_chunks ~limit content =
  match List.of_seq (Discord_rest_client.chunks content ~limit) with
  | [] -> [ "" ]
  | chunks -> chunks
;;

let mention_messages ~limit mention_user_ids =
  let flush content ids acc =
    if ids = [] then acc
    else
      { content; allowed_user_mentions = List.rev ids } :: acc
  in
  let rec group content ids acc = function
    | [] -> List.rev (flush content ids acc)
    | id :: rest ->
      let token = Printf.sprintf "<@%s>" id in
      let candidate = if ids = [] then token else content ^ " " ^ token in
      if String.length candidate <= limit
      then group candidate (id :: ids) acc rest
      else
        group token [ id ] (flush content ids acc) rest
  in
  group "" [] [] mention_user_ids

let message_chunks_with_mentions ~limit ~content ~mention_user_ids =
  match mention_user_ids with
  | [] ->
    text_chunks ~limit content
    |> List.map (fun content -> { content; allowed_user_mentions = [] })
  | user_ids ->
    let combined = Discord_components.with_mentions ~user_ids content in
    if String_util.utf8_length combined <= limit
    then [ { content = combined; allowed_user_mentions = user_ids } ]
    else
      mention_messages ~limit user_ids
      @ (text_chunks ~limit content
         |> List.map (fun content -> { content; allowed_user_mentions = [] }))

(* A route or approval lookup may wait. Test the token after that wait. *)
let check_post token authorize () =
  Result.bind (authorize ()) (fun () -> Discord_rest_client.permission (current_token token))

let rest_chunk ~authorize ?clock ~token ~channel_id ?reply_to_message_id
    (message : outbound_message) =
  Discord_rest_client.with_rate_limit_wait ~authorize:(check_post token authorize) ?clock (fun () ->
    Discord_rest_client.send_message ?clock ~token ~channel_id
      ~content:message.content ?reply_to_message_id
      ~allowed_user_mentions:message.allowed_user_mentions ())
  |> Result.map_error (fun e -> Rest_error e)

let no_chunk_error () =
  Rest_error
    (Discord_rest_client.Request_refused "Discord message chunker produced no output")

let send_question ~authorize ~clock ~channel_id ?reply_to_message_id question =
  match bot_token_opt () with
  | None -> Error Missing_token
  | Some token ->
    Discord_rest_client.post_question ~authorize:(check_post token authorize)
      ~clock ~token ~channel_id ?reply_to_message_id question
    |> Result.map_error (fun error -> Rest_error error)
;;

let send_document ?on_file_post ~authorize ~clock document =
  match bot_token_opt () with
  | None -> Error Missing_token
  | Some token ->
    Discord_rest_client.post_document ?on_post:on_file_post ~authorize:(check_post token authorize) ~clock ~token document
    |> Result.map_error (fun error -> Rest_error error)
;;

let send_message ~authorize ?clock ~channel_id ~content ?reply_to_message_id
    ?(mention_user_ids = []) ?(on_posted = ignore) () =
  match bot_token_opt () with
  | None -> Error Missing_token
  | Some token ->
    let limit = Discord_rest_client.message_content_limit in
    let messages =
      message_chunks_with_mentions ~limit ~content ~mention_user_ids
    in
    let rec send_chunks first posted = function
      | [] ->
        (match posted with
         | newest :: _ -> Ok newest
         | [] -> Error (no_chunk_error ()))
      | (message : outbound_message) :: rest ->
        let ref_id = if first then reply_to_message_id else None in
        (match
           rest_chunk ~authorize ?clock ~token ~channel_id ?reply_to_message_id:ref_id message
         with
         | Ok message_id ->
           on_posted message.content;
           send_chunks false (message_id :: posted) rest
         | Error error -> Error (after_posted posted error))
    in
    send_chunks true [] messages

(* Validate the whole caption before splitting it. A malformed byte can
   occur in an earlier text chunk or after an otherwise valid prefix. *)
let validate_caption content =
  if String.is_valid_utf_8 content then Ok ()
  else Error "Discord content must be valid UTF-8"
;;

(* Only the final chunk carries uploads. Prepare that request before
   dispatching any prefix so known validation failures leave no partial
   message. A multi-part reply references the original on its first part. *)
let file_parts ~content ~reply_to_message_id ~mention_user_ids finish =
  let open Result.Syntax in
  let* () = validate_caption content in
  let limit = Discord_rest_client.message_content_limit in
  match List.rev (message_chunks_with_mentions ~limit ~content ~mention_user_ids) with
  | [] -> Error "missing Discord file message"
  | last :: prior ->
    let content = if last.content = "" then None else Some last.content in
    let reference = match prior with [] -> reply_to_message_id | _ :: _ -> None in
    finish ~content ~reference ~mentions:last.allowed_user_mentions
    |> Result.map (fun request -> List.rev prior, request)
;;

let preflight_files ~content ?reply_to_message_id ~mention_user_ids ~files () =
  file_parts ~content ~reply_to_message_id ~mention_user_ids
    (fun ~content ~reference ~mentions ->
      Discord_rest_client.preflight_files ?content ?reply_to_message_id:reference
        ~allowed_user_mentions:mentions ~files ())
  |> Result.map snd
;;

let send_files ?on_file_post ~authorize ~clock ~channel_id ~content ?reply_to_message_id
    ?(mention_user_ids = []) ?(on_posted = ignore) ~files () =
  let module R = Discord_rest_client in
  match bot_token_opt () with
  | None -> Error Missing_token
  | Some token ->
    let plan = file_parts ~content ~reply_to_message_id ~mention_user_ids
      (fun ~content ~reference ~mentions ->
        R.prepare_files ~channel_id ?content ?reply_to_message_id:reference
          ~allowed_user_mentions:mentions ~files ()) in
    match plan with
    | Error reason -> Error (Rest_error (R.Request_refused reason))
    | Ok (prior, request) ->
      let rec send posted = function
        | [] ->
          R.post_document ?on_post:on_file_post ~authorize:(check_post token authorize) ~clock ~token request
          |> Result.map_error (fun e -> after_posted posted (Rest_error e))
        | message :: rest ->
          (match rest_chunk ~authorize ~clock ~token ~channel_id
             ?reply_to_message_id:(if posted = [] then reply_to_message_id else None) message
           with
           | Ok id ->
             on_posted message.content;
             send (id :: posted) rest
           | Error error -> Error (after_posted posted error))
      in
      send [] prior
;;

type post_error =
  | Send_failed of send_error
  | Voice_failed_after_text of
      { text_message_id : string
      ; error : send_error
      }

let pp_post_error fmt = function
  | Send_failed error -> pp_send_error fmt error
  | Voice_failed_after_text { text_message_id; error } ->
    Format.fprintf fmt
      "the text was posted as message %s, but the voice message failed: %a"
      text_message_id pp_send_error error

(* The text chunks in order, then the voice message. Discord returns a
   message's id only once the message exists, so the last text id proves the
   text is in the channel when the voice message fails after it. *)
let post_text_then_voice ~on_posted ~send_text ~send_voice chunks =
  let rec post_text ~first posted = function
    | [] -> Ok (match posted with newest :: _ -> Some newest | [] -> None)
    | (message : outbound_message) :: rest ->
      (match send_text ~first message with
       | Ok message_id ->
         on_posted message.content;
         post_text ~first:false (message_id :: posted) rest
       | Error error -> Error (Send_failed (after_posted posted error)))
  in
  match post_text ~first:true [] chunks with
  | Error error -> Error error
  | Ok last_text_id ->
    (match send_voice (), last_text_id with
     | Ok voice_message_id, (Some _ | None) -> Ok voice_message_id
     | Error error, None -> Error (Send_failed error)
     | Error error, Some text_message_id ->
       Error (Voice_failed_after_text { text_message_id; error }))

let send_voice_message ?on_file_post ~authorize ~clock ~channel_id ~content ?reply_to_message_id
    ?(mention_user_ids = []) ?(on_posted = ignore) ~clip () =
  match bot_token_opt () with
  | None -> Error (Send_failed Missing_token)
  | Some token ->
    let module R = Discord_rest_client in
    let open Result.Syntax in
    let* () = validate_caption content
      |> Result.map_error (fun detail -> Send_failed (Rest_error (R.Request_refused detail))) in
    let chunks =
      if String.equal content "" && mention_user_ids = [] then []
      else message_chunks_with_mentions ~limit:R.message_content_limit ~content ~mention_user_ids
    in
    let reference = if chunks = [] then reply_to_message_id else None in
    match R.prepare_voice_message ~channel_id ?reply_to_message_id:reference clip with
    | Error detail -> Error (Send_failed (Rest_error (R.Request_refused detail)))
    | Ok request ->
      let send_text ~first message =
        rest_chunk ~authorize ~clock ~token ~channel_id
          ?reply_to_message_id:(if first then reply_to_message_id else None) message
      in
      let send_voice () =
        R.post_document ?on_post:on_file_post ~authorize:(check_post token authorize) ~clock ~token request
        |> Result.map_error (fun e -> Rest_error e)
      in
      post_text_then_voice ~on_posted ~send_text ~send_voice chunks

module For_testing = struct
  type nonrec outbound_message = outbound_message =
    { content : string
    ; allowed_user_mentions : string list
    }

  let message_chunks_with_mentions = message_chunks_with_mentions
  let post_text_then_voice = post_text_then_voice
end

type post_attachments =
  | Uploads of Discord_rest_client.upload * Discord_rest_client.upload list
  | Voice of Discord_rest_client.voice_clip

let start_thread ~authorize ?clock ~channel_id ~message_id ~name () =
  match bot_token_opt () with
  | None -> Error Missing_token
  | Some token ->
    Discord_rest_client.with_rate_limit_wait ~authorize:(check_post token authorize) ?clock (fun () ->
      Discord_rest_client.start_thread_from_message ?clock ~token ~channel_id
        ~message_id ~name ())
    |> Result.map_error (fun error -> Rest_error error)
    |> Result.map (fun thread_id ->
      (* The gateway reports the new thread too; registering it here lets the
         next post address it without waiting for that event. *)
      register_thread
        ~thread_id:(Discord_rest_client.snowflake_to_string thread_id)
        ~parent_channel_id:(Discord_rest_client.snowflake_to_string channel_id);
      thread_id)

let add_reaction ~authorize ?clock ~channel_id ~message_id ~emoji () =
  match bot_token_opt () with
  | None -> Error Missing_token
  | Some token ->
    Discord_rest_client.with_rate_limit_wait ~authorize:(check_post token authorize) ?clock (fun () ->
      Discord_rest_client.create_reaction ?clock ~token ~channel_id ~message_id ~emoji ())
    |> Result.map_error (fun error -> Rest_error error)

let edit_message ~channel_id ~message_id ~content () =
  match bot_token_opt () with
  | None -> Error Missing_token
  | Some token ->
      (match
         Discord_rest_client.edit_message ~token ~channel_id ~message_id
           ~content ()
       with
       | Ok () -> Ok ()
       | Error e -> Error (Rest_error e))

let trigger_typing ~channel_id () =
  match bot_token_opt () with
  | None -> Error Missing_token
  | Some token ->
      (match Discord_rest_client.trigger_typing ~token ~channel_id () with
       | Ok () -> Ok ()
       | Error e -> Error (Rest_error e))
