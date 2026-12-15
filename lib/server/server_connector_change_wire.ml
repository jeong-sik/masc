open Result.Syntax
module Protocol = Mcp_transport_protocol
module Account = Keeper_oauth_account
module Listen = Mcp_client_listen

type request = {
  keeper : string;
  provider : string;
  account : Account.t;
  revision : string;
  discovered_at : float;
  resources : string list;
}

let limits =
  `Assoc [ "max_resources", `Int Protocol.max_subscriptions_per_session
         ; "max_uri_bytes", `Int Protocol.max_subscription_uri_bytes ]

let parse_resources fields =
  let rec collect acc = function
    | [] -> Ok (List.rev acc)
    | `String uri :: rest
      when String.length uri <= Protocol.max_subscription_uri_bytes
           && Keeper_mcp_uri.valid uri && not (List.mem uri acc) ->
      collect (uri :: acc) rest
    | _ :: _ -> Error "invalid or repeated resource URI"
  in
  match List.assoc_opt "resources" fields with
  | None -> Ok []
  | Some (`List items)
    when List.compare_length_with items Protocol.max_subscriptions_per_session <= 0 ->
    collect [] items
  | Some _ -> Error "invalid resource list"

let parse fields =
  let surface = "connector-changes" in
  let* () = Json_util.reject_unknown_fields ~surface
      ~allowed:["keeper"; "provider"; "account"; "revision"; "discovered_at"; "resources"]
      fields in
  let require key = Json_util.require_field_string ~surface key fields in
  let* keeper = require "keeper" in
  let* provider = require "provider" in
  let* name = require "account" in
  let* account = Account.of_string name in
  let* revision = require "revision" in
  let* discovered_at = Json_util.require_field_float ~surface "discovered_at" fields in
  let* resources = parse_resources fields in
  if Float.is_finite discovered_at && discovered_at > 0. && Keeper_config.validate_name keeper
  then Ok { keeper; provider; account; revision; discovered_at; resources }
  else Error "invalid catalog selection"

let setup_failure = function
  | Keeper_identity_tools.Watch_unavailable -> "unavailable"
  | Watch_changed -> "selection_changed"
  | Watch_login_required -> "login_required"
  | Watch_delegated -> "delegated"
  | Watch_refused -> "refused"
  | Watch_discovery_failed -> "discovery_failed"

let ending = function
  | Keeper_catalog_watch.Opening_timeout -> "opening_timeout"
  | Access_changed -> "access_changed"
  | Viewer_closed -> "stopped"
  | Setup_failed error -> setup_failure error
  | Remote Unsupported -> "unsupported"
  | Remote (Refused 401) -> "login_required"
  | Remote (Refused _) -> "refused"
  | Remote Invalid_stream -> "invalid_stream"
  | Remote Frame_too_large -> "frame_too_large"
  | Remote Disconnected -> "disconnected"
  | Remote Cancelled -> "cancelled"
  | Remote Completed -> "completed"
  | Remote Stopped -> "stopped"

let project request ~now =
  let seq = ref 0 in
  let slot uri = List.find_index (String.equal uri) request.resources in
  let change kind fields =
    incr seq;
    Some ("change", `Assoc (["seq", `Int !seq; "at", `Float (now ()); "kind", `String kind] @ fields))
  in
  function
  | Listen.Acknowledged agreed ->
    let slots = List.filter_map slot agreed.resource_subscriptions in
    if List.length slots <> List.length agreed.resource_subscriptions then None else
    Some ("ready", `Assoc [
        "keeper", `String request.keeper; "provider", `String request.provider;
        "account", `String (Account.to_string request.account);
        "revision", `String request.revision;
        "tools", `Bool agreed.tools_list_changed;
        "prompts", `Bool agreed.prompts_list_changed;
        "resources", `Bool agreed.resources_list_changed;
        "slots", `List (List.map (fun i -> `Int i) slots) ])
  | Tools_changed -> change "tools" []
  | Prompts_changed -> change "prompts" []
  | Resources_changed -> change "resources" []
  | Resource_updated uri ->
    match slot uri with
    | None -> None
    | Some index -> change "resource" ["slot", `Int index]
