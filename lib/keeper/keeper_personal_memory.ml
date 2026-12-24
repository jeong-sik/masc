module Types = Keeper_memory_os_types
module Current = Keeper_memory_os_current

type fact =
  { fact : Types.fact
  ; observation : Types.personal_observation
  ; account_name : string option
  ; server_name : string option
  ; channel_name : string option
  }

type inventory =
  { revision : int
  ; facts : fact list
  }

let named ~base_path ((fact : Types.fact), (observation : Types.personal_observation)) =
  let (Connector_memory_scope.Discord { account; guild_id; channel_id }) = observation.scope in
  let seen scope id =
    Keeper_connector_names.recall
      ~base_dir:base_path
      ~connector:Channel_gate_discord_state.channel
      ~scope
      ~id
  in
  { fact
  ; observation
  ; account_name =
      seen Keeper_connector_names.Person (Connector_account_ref.discord_user_id account)
  ; server_name = Option.bind guild_id (seen Keeper_connector_names.Server)
  ; channel_name = seen Keeper_connector_names.Channel channel_id
  }
;;

let read ~(config : Workspace.config) ~keeper ~actor =
  let base_path = config.base_path in
  let keepers_dir = (Keeper_memory_writers.binding ~base_path).keepers_dir in
  let inventory =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Current.read_personal_inventory ~keepers_dir ~keeper_id:keeper
      |> Result.map
           (Option.map
              (fun ({ snapshot_revision; personal_facts } : Current.personal_inventory) ->
                 { revision = snapshot_revision
                 ; facts = List.map (named ~base_path) personal_facts
                 })))
  in
  if Result.is_ok inventory
  then Log.Keeper.info "admin personal Memory read keeper=%s actor=%s" keeper actor;
  inventory
;;

let fact_json { fact; observation; account_name; server_name; channel_name } =
  let (Connector_memory_scope.Discord { account; _ }) = observation.scope in
  `Assoc
    [ "memory_id", `String (Types.memory_id fact)
    ; "account", Connector_account_ref.to_json account
    ; "account_name", Json_util.string_opt_to_json account_name
    ; "conversation", Connector_memory_scope.destination_to_json observation.scope
    ; "server_name", Json_util.string_opt_to_json server_name
    ; "channel_name", Json_util.string_opt_to_json channel_name
    ; "claim", `String fact.claim
    ; "first_seen", `Float fact.first_seen
    ; "last_seen", `Float fact.last_seen
    ; ( "evidence_message_ids"
      , `List (List.map (fun id -> `String id) observation.message_ids) )
    ]
;;

let to_json ~keeper = function
  | None -> `Assoc [ "keeper", `String keeper; "present", `Bool false ]
  | Some { revision; facts } ->
    `Assoc
      [ "keeper", `String keeper
      ; "present", `Bool true
      ; "revision", `Int revision
      ; "facts", `List (List.map fact_json facts)
      ]
;;
