(* See server_dashboard_http_keeper_memory_personal.mli. *)

module Http = Http_server_eio
module Current = Keeper_memory_os_current
module Types = Keeper_memory_os_types

let permission = Masc_domain.CanAdmin
let prefix = Server_dashboard_http_keeper_api_types.keeper_api_prefix

let route path =
  if not (String.starts_with ~prefix path)
  then None
  else
    match
      String.sub path (String.length prefix) (String.length path - String.length prefix)
      |> String.split_on_char '/'
    with
    | [ keeper_name; "memory"; "personal" ] when keeper_name <> "" -> Some keeper_name
    | _ -> None
;;

let fact_json ((fact : Types.fact), (observation : Types.personal_observation)) =
  let (Connector_memory_scope.Discord { account; guild_id = _; channel_id = _ }) =
    observation.scope
  in
  `Assoc
    [ "memory_id", `String (Types.memory_id fact)
    ; "account", Connector_account_ref.to_json account
    ; "conversation", Connector_memory_scope.destination_to_json observation.scope
    ; "claim", `String fact.claim
    ; "first_seen", `Float fact.first_seen
    ; "last_seen", `Float fact.last_seen
    ; ( "evidence_message_ids"
      , `List (List.map (fun id -> `String id) observation.message_ids) )
    ]
;;

let inventory_json ~keeper = function
  | None -> `Assoc [ "keeper", `String keeper; "present", `Bool false ]
  | Some ({ snapshot_revision; personal_facts } : Current.personal_inventory) ->
    `Assoc
      [ "keeper", `String keeper
      ; "present", `Bool true
      ; "revision", `Int snapshot_revision
      ; "facts", `List (List.map fact_json personal_facts)
      ]
;;

let respond request reqd ~status json =
  Http.Response.json_value
    ~status
    ~request
    ~extra_headers:[ "cache-control", "no-store" ]
    json
    reqd
;;

let handle_get state ~actor request reqd keeper_name =
  if not (Keeper_config.validate_name keeper_name)
  then
    respond request reqd ~status:`Bad_request
      (`Assoc [ "error", `String "invalid keeper name" ])
  else
    let config = Mcp_server.workspace_config state in
    let keepers_dir =
      Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.Workspace.base_path
    in
    match Current.read_personal_inventory ~keepers_dir ~keeper_id:keeper_name with
    | Ok inventory ->
      (* Who read whose personal rows. The rows themselves stay out of the log. *)
      Log.Keeper.info
        "admin personal Memory read keeper=%s actor=%s"
        keeper_name
        actor;
      respond request reqd ~status:`OK (inventory_json ~keeper:keeper_name inventory)
    | Error detail ->
      respond request reqd ~status:`Internal_server_error
        (`Assoc [ "keeper", `String keeper_name; "read_error", `String detail ])
;;
