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

(* A name the Discord connector has seen for this id; [null] when it has not.
   The id beside it stays the identity. *)
let seen_name ~base_path scope id =
  match
    Keeper_connector_names.recall
      ~base_dir:base_path
      ~connector:Channel_gate_discord_state.channel
      ~scope
      ~id
  with
  | Some name -> `String name
  | None -> `Null
;;

let fact_json ~base_path ((fact : Types.fact), (observation : Types.personal_observation)) =
  let (Connector_memory_scope.Discord { account; guild_id; channel_id }) =
    observation.scope
  in
  `Assoc
    [ "memory_id", `String (Types.memory_id fact)
    ; "account", Connector_account_ref.to_json account
    ; ( "account_name"
      , seen_name
          ~base_path
          Keeper_connector_names.Person
          (Connector_account_ref.discord_user_id account) )
    ; "conversation", Connector_memory_scope.destination_to_json observation.scope
    ; ( "server_name"
      , match guild_id with
        | Some id -> seen_name ~base_path Keeper_connector_names.Server id
        | None -> `Null )
    ; "channel_name", seen_name ~base_path Keeper_connector_names.Channel channel_id
    ; "claim", `String fact.claim
    ; "first_seen", `Float fact.first_seen
    ; "last_seen", `Float fact.last_seen
    ; ( "evidence_message_ids"
      , `List (List.map (fun id -> `String id) observation.message_ids) )
    ]
;;

let inventory_json ~base_path ~keeper = function
  | None -> `Assoc [ "keeper", `String keeper; "present", `Bool false ]
  | Some ({ snapshot_revision; personal_facts } : Current.personal_inventory) ->
    `Assoc
      [ "keeper", `String keeper
      ; "present", `Bool true
      ; "revision", `Int snapshot_revision
      ; "facts", `List (List.map (fact_json ~base_path) personal_facts)
      ]
;;

(* Written as bytes: the JSON responders add an ETag and [no-cache] to a
   successful GET, which would let a client keep these rows. *)
let respond reqd ~status json =
  Http.Response.bytes
    ~status
    ~headers:
      [ "cache-control", "no-store"
      ; "referrer-policy", "no-referrer"
      ; "x-content-type-options", "nosniff"
      ]
    ~content_type:"application/json; charset=utf-8"
    (Yojson.Safe.to_string json)
    reqd
;;

let handle_get state ~actor reqd keeper_name =
  if not (Keeper_config.validate_name keeper_name)
  then
    respond reqd ~status:`Bad_request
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
      respond reqd ~status:`OK
        (inventory_json ~base_path:config.Workspace.base_path ~keeper:keeper_name inventory)
    | Error detail ->
      respond reqd ~status:`Internal_server_error
        (`Assoc [ "keeper", `String keeper_name; "read_error", `String detail ])
;;
