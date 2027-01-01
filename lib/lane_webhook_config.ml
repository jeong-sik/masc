open Result.Syntax

type protocol = Webhook_protocol.t =
  | Masc_v1
  | Standard_v1
  | Github_v1
  | Stripe_v1
  | Slack_v1
  | Discord_v1
  | Linear_v1
  | Hmac_sha256_v1
  | Vercel_v1
  | Bearer_v1
  | Cloudevents_v1
  | Cloudevents_hmac_v1

let protocol_to_string = Webhook_protocol.to_string

let inbound_only = function
  | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 -> true
  | Masc_v1 | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1
  | Linear_v1 | Hmac_sha256_v1 | Bearer_v1 -> false

let protocol_of_string = Webhook_protocol.of_string

let is_dynamic_port_package id =
  Option.fold ~none:false ~some:Lane_addon_carried.has_dynamic_ports
    (Lane_addon_carried.of_name id)
type identity = Keeper of string | Installation
type direction = Inbound of { output_id : string }
  | Outbound of { action_id : string; destination : string }
type fork = Radio_panel of { guest : string }

let supports_fork ~identity ~protocol =
  match identity with
  | Keeper _ -> false
  | Installation ->
    match protocol with
    | Masc_v1 -> true
    | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1
    | Linear_v1 | Hmac_sha256_v1 | Vercel_v1 | Bearer_v1
    | Cloudevents_v1 | Cloudevents_hmac_v1 -> false

type t = { id : string; identity : identity; direction : direction; secret_name : string; protocol : protocol; timestamp_tolerance_seconds : int option;
  fork : fork option;
  deliver_when : Lane_webhook_condition.t; turn_context : Lane_webhook_turn_context.t option;
  event_key : Lane_webhook_event_key.t option }

let string pairs name = match List.assoc_opt name pairs with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | Some (`String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) | None ->
      Error ("webhook " ^ name ^ " requires a nonempty string")
let component value =
  if value="." || value=".." || value="" || not (String.for_all (function
      | 'a'..'z' | 'A'..'Z' | '0'..'9' | '-' | '_' | '.' -> true | _ -> false) value)
  then Error "webhook identifier is not a safe path component" else Ok value
let is_one_segment = Webhook_protocol.is_one_segment
let endpoint_prefix = Webhook_protocol.endpoint_prefix
let endpoint_path = Webhook_protocol.endpoint_path
let identity_of_json json =
  let* f = Json_decode_fields.object_fields ~context:"webhook identity" ~required:["kind"] ~optional:["keeper"] json in
  let* kind = string f "kind" in
  match kind with
  | "keeper" -> let* name = string f "keeper" in let+ name = component name in Keeper name
  | "installation" when not (List.mem_assoc "keeper" f) -> Ok Installation
  | _ -> Error "unknown or inconsistent webhook identity"
let identity_to_json = function
  | Keeper keeper -> `Assoc ["kind",`String "keeper";"keeper",`String keeper]
  | Installation -> `Assoc ["kind",`String "installation"]

let fork_of_json json =
  let* f = Json_decode_fields.object_fields ~context:"webhook fork" ~required:["kind"; "guest"] json in
  match List.assoc_opt "kind" f with
  | Some (`String "radio_panel") ->
    let* guest = string f "guest" in
    let+ guest = component guest in
    Radio_panel {guest}
  | _ -> Error "unknown webhook fork kind"

let fork_to_json = function
  | Radio_panel {guest} -> `Assoc ["kind",`String "radio_panel"; "guest",`String guest]

let destination value =
  match Url_text.read value with
  | None -> Error "invalid webhook destination"
  | Some uri ->
    match Uri.scheme uri,Uri.host uri,Uri.userinfo uri,Uri.fragment uri with
    | Some "https",Some host,None,None when host<>"" ->
        (* The HTTP client that delivers takes no other address. *)
        if Option.is_some (Url_text.read_as_written value) then Ok value
        else Error ("webhook destination: " ^ Url_text.readable_server)
    | _ -> Error "webhook destination must be HTTPS without userinfo or fragment"
let parse_one json =
  let* f = Json_decode_fields.object_fields ~context:"webhook" ~required:["id";"identity";"direction";"secret_name";"protocol"]
    ~optional:["output_id";"action_id";"destination";"timestamp_tolerance_seconds";"deliver_when";"event_key";"turn_context";"fork"] json in
  let* id = string f "id" in let* id = component id in
  let* secret_name = string f "secret_name" in let* secret_name = component secret_name in
  let* identity = identity_of_json (List.assoc "identity" f) in
  let* raw_direction = string f "direction" in
  let* direction = match raw_direction with
    | "inbound" when not (List.mem_assoc "action_id" f || List.mem_assoc "destination" f) ->
        let* output_id = string f "output_id" in let+ output_id = component output_id in Inbound {output_id}
    | "outbound" when not (List.mem_assoc "output_id" f) ->
        let* action_id = string f "action_id" in let* action_id = component action_id in
        let* url = string f "destination" in let+ destination = destination url in Outbound {action_id;destination}
    | _ -> Error "unknown or inconsistent webhook direction" in
  let* raw_protocol = string f "protocol" in
  let* protocol = protocol_of_string raw_protocol in
  let* fork = match List.assoc_opt "fork" f with
    | None -> Ok None
    | Some raw ->
      match direction with
      | Inbound _ when supports_fork ~identity ~protocol ->
          Result.map Option.some (fork_of_json raw)
      | Inbound _ | Outbound _ ->
          Error "webhook fork requires an installation-owned inbound masc_v1 connection" in
  let tolerance = List.assoc_opt "timestamp_tolerance_seconds" f in
  let* timestamp_tolerance_seconds = match protocol,direction with
    | _, Outbound _ when inbound_only protocol ->
        Error (protocol_to_string protocol ^ " is inbound-only")
    | Discord_v1, Inbound _ ->
        Error "discord_v1 is outbound-only; choose another protocol for inbound webhooks"
    | (Standard_v1 | Stripe_v1 | Slack_v1), Inbound _ ->
        (match tolerance with
         | Some (`Int seconds) when seconds>0 -> Ok (Some seconds)
         | None | Some (`Int _ | `Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _) ->
             Error (protocol_to_string protocol ^ " inbound requires a positive timestamp tolerance"))
    | Linear_v1, Inbound _ ->
        (match tolerance with
         | None -> Ok None
         | Some (`Int seconds) when seconds>0 -> Ok (Some seconds)
         | Some (`Int _ | `Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _) ->
             Error "linear_v1 inbound timestamp tolerance must be a positive integer")
    | (Masc_v1 | Github_v1 | Hmac_sha256_v1 | Vercel_v1 | Bearer_v1 | Cloudevents_v1 | Cloudevents_hmac_v1), Inbound _
    | _, Outbound _ ->
        (match tolerance with None -> Ok None | Some _ -> Error "this webhook connection forbids timestamp tolerance") in
  let* deliver_when = match List.assoc_opt "deliver_when" f, direction with
    | None, (Inbound _ | Outbound _) -> Ok Lane_webhook_condition.always
    | Some raw, Inbound _ -> Lane_webhook_condition.parse raw
    | Some _, Outbound _ -> Error "webhook deliver_when is only for inbound connections" in
  let* event_key = match List.assoc_opt "event_key" f, direction with
    | None, (Inbound _ | Outbound _) -> Ok None
    | Some raw, Inbound _ -> Lane_webhook_event_key.parse ~protocol ~deliver_when raw |> Result.map Option.some
    | Some _, Outbound _ -> Error "webhook event_key is only for inbound connections" in
  let* turn_context = match List.assoc_opt "turn_context" f, direction with
    | None, (Inbound _ | Outbound _) -> Ok None
    | Some _, Outbound _ -> Error "webhook turn_context is only for inbound connections"
    | Some raw, Inbound _ ->
        let installation = match identity with Installation -> true | Keeper _ -> false in
        Lane_webhook_turn_context.parse ~protocol ~installation ~deliver_when raw
        |> Result.map Option.some in
  Ok {id;identity;direction;secret_name;protocol;timestamp_tolerance_seconds;deliver_when;event_key;turn_context;fork}
let keeper_owner items =
  match List.sort_uniq Stdlib.compare (List.map (fun item -> item.identity) items) with
  | [] | [Installation] -> Ok None
  | [Keeper name] -> Ok (Some name)
  | _::_::_ -> Error "one webhook installation must use one identity"
let parse = function
  | `List rows ->
      let rec loop ids actions acc = function
        | [] -> let items = List.rev acc in let+ _ = keeper_owner items in items
        | row::rest ->
          let* item = parse_one row in
          if List.mem item.id ids then Error "duplicate webhook connection id" else
          let* actions = match item.direction with
            | Inbound _ -> Ok actions
            | Outbound {action_id;_} -> if List.mem action_id actions then Error "duplicate webhook action" else Ok (action_id::actions) in
          loop (item.id::ids) actions (item::acc) rest in
      loop [] [] [] rows
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> Error "webhooks requires an array"
let to_json t =
  let route = match t.direction with
    | Inbound {output_id} -> ["direction",`String "inbound";"output_id",`String output_id]
    | Outbound {action_id;destination} -> ["direction",`String "outbound";"action_id",`String action_id;"destination",`String destination] in
  let protocol = protocol_to_string t.protocol in
  let tolerance = Option.fold ~none:[] ~some:(fun seconds -> ["timestamp_tolerance_seconds",`Int seconds]) t.timestamp_tolerance_seconds in
  let condition = if Lane_webhook_condition.is_always t.deliver_when then []
    else ["deliver_when",Lane_webhook_condition.to_json t.deliver_when] in
  let event_key = Option.fold ~none:[] ~some:(fun key -> ["event_key",Lane_webhook_event_key.to_json key]) t.event_key in
  let turn_context = Option.fold ~none:[] ~some:(fun v -> ["turn_context",Lane_webhook_turn_context.to_json v]) t.turn_context in
  let fork = Option.fold ~none:[] ~some:(fun v -> ["fork",fork_to_json v]) t.fork in
  `Assoc (["protocol",`String protocol;"id",`String t.id;"identity",identity_to_json t.identity;"secret_name",`String t.secret_name] @ route @ tolerance @ condition @ event_key @ turn_context @ fork)
let validate_ports ?(allow_dynamic_ports = false) ~run_id ~installation_id ~outputs ~action_ids items =
  let module Jack = Patchbay_first_class in
  let owner = Jack.Mod_addon {run_id;installation_id} in
  let error item reason = Printf.sprintf "webhook %S: %s" item.id reason in
  let* () = match items with
    | item :: _ when not (is_one_segment installation_id) ->
        Error (error item (Printf.sprintf
          "the installation id '%s' is a segment of its address: it cannot be . or .., or hold /, \\ or NUL"
          installation_id))
    | [] | _ :: _ -> Ok () in
  let check_jack item result = Result.map_error (fun reasons ->
    error item (String.concat ", " (List.map Jack.jack_error_to_string reasons))) result in
  let check result item =
    let* () = result in
    match item.direction with
      | Inbound {output_id} ->
          if allow_dynamic_ports || List.mem_assoc output_id outputs then
            check_jack item (Jack.validate_out_jack {owner;port=Out_addon_output output_id})
          else Error "webhook output is not declared by the package"
      | Outbound {action_id;_} ->
          if allow_dynamic_ports || List.mem action_id action_ids then
            check_jack item (Jack.validate_in_jack {target=owner;port=In_addon_act action_id})
          else Error "webhook action is not declared by the package" in
  List.fold_left check (Ok ()) items

let outbound_action_ids items =
  List.filter_map (fun item -> match item.direction with
    | Inbound _ -> None | Outbound {action_id;_} -> Some action_id) items
  |> List.sort_uniq String.compare

let inbound_output_ids items =
  List.filter_map (fun item -> match item.direction with
    | Inbound {output_id} -> Some output_id | Outbound _ -> None) items
  |> List.sort_uniq String.compare
