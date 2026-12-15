type principal = Keeper of string | Authenticated_agent of string | Host_actor of string | Operator | Anonymous
type host_refusal = Rejected of string | Unavailable of string
  | Activity_disabled of string | Activity_unobserved of string
type dispatch_check = unit -> (unit, host_refusal) result

type admission =
  | Controller of Machine_controller_contract.admission
  | Webhook_recipient of string
  | Checked_webhook_recipient of {event_id:string; recheck:dispatch_check}

type t = { tool : string; arguments : Yojson.Safe.t; principal : principal;
  controller : Machine_controller_contract.admission option;
  webhook_event_id : string option }
let webhook_input_schema = function
  | `Assoc fields ->
      let marker = "x-io.github.jeong-sik/masc.webhook-recipient" in
      (match List.filter (fun (key, _) -> String.equal key marker) fields with
       | [] -> Ok None
       | [_, `Bool true] -> Ok (Some (`Assoc (List.remove_assoc marker fields)))
       | _ :: _ -> Error "invalid or duplicate webhook recipient marker")
  | _ -> Ok None

let tool_name = "lane_call"
let principal_to_json = function
  | Keeper name -> `Assoc ["kind", `String "keeper"; "name", `String name]
  | Authenticated_agent name -> `Assoc ["kind", `String "agent"; "name", `String name]
  | Host_actor name -> `Assoc ["kind", `String "host_actor"; "name", `String name]
  | Operator -> `Assoc ["kind", `String "operator"]
  | Anonymous -> `Assoc ["kind", `String "anonymous"]
let to_json_with_admission ~admission ~tool ~arguments ~principal =
  let private_fields = match admission with
    | None -> []
    | Some (Controller value) -> ["controller", Machine_controller_contract.admission_to_json value]
    | Some (Webhook_recipient event_id | Checked_webhook_recipient {event_id;_}) -> ["webhook_event_id", `String event_id] in
  `Assoc (["tool", `String tool; "arguments", arguments; "caller", principal_to_json principal]
    @ private_fields)
let to_json_with_controller ~controller =
  to_json_with_admission ~admission:(Option.map (fun c -> Controller c) controller)
let to_json = to_json_with_controller ~controller:None
let object_fields expected = function
  | `Assoc fields when List.sort String.compare (List.map fst fields)
      = List.sort String.compare expected -> Ok fields
  | _ -> Error "invalid or duplicate Lane call context fields"
open Result.Syntax
let of_json json =
  let expected = ["tool";"arguments";"caller"] @ (match json with
    | `Assoc fields -> List.filter (fun key -> List.mem_assoc key fields) ["controller"; "webhook_event_id"]
    | _ -> []) in
  let* fields = object_fields expected json in
  let* controller = match List.assoc_opt "controller" fields with
    | None -> Ok None
    | Some value -> Result.map Option.some (Machine_controller_contract.admission_of_json value) in
  let* tool = match List.assoc "tool" fields with
    | `String name when name <> "" && String.equal name (String.trim name) -> Ok name
    | _ -> Error "Lane call context requires a tool name" in
  let* arguments = match List.assoc "arguments" fields with
    | `Assoc _ as value -> Ok value
    | _ -> Error "Lane tool arguments must be an object" in
  let* principal = match List.assoc "caller" fields with
    | `Assoc [("kind", `String "operator")] -> Ok Operator
    | `Assoc [("kind", `String "anonymous")] -> Ok Anonymous
    | value ->
        let* caller = object_fields ["kind";"name"] value in
        match List.assoc "kind" caller, List.assoc "name" caller with
        | `String "keeper", `String name when name <> "" && String.equal name (String.trim name) -> Ok (Keeper name)
        | `String "agent", `String name when name <> "" && String.equal name (String.trim name) -> Ok (Authenticated_agent name)
        | `String "host_actor", `String name when name <> "" && String.equal name (String.trim name) -> Ok (Host_actor name)
        | _ -> Error "invalid Lane call principal" in
  let* webhook_event_id = match List.assoc_opt "webhook_event_id" fields with
    | None -> Ok None
    | Some (`String id) when id <> "" && Option.is_none controller ->
        (match principal with
         | Keeper _ -> Ok (Some id)
         | Authenticated_agent _ | Host_actor _ | Operator | Anonymous ->
             Error "a webhook delivery requires a Keeper")
    | Some _ -> Error "invalid webhook delivery admission" in
  Ok {tool;arguments;principal;controller;webhook_event_id}

let input_schema = `Assoc [
  "type", `String "object"; "additionalProperties", `Bool false;
  "required", `List (List.map (fun s -> `String s) ["tool";"arguments";"caller"]);
  "properties", `Assoc [
    "tool", `Assoc ["type", `String "string"];
    "arguments", `Assoc ["type", `String "object"];
    "caller", `Assoc ["type", `String "object"];
    "webhook_event_id", `Assoc ["type", `String "string"];
    "controller", Machine_controller_contract.admission_schema]]

let actor_label = function
  | Keeper name -> "keeper/" ^ name
  | Authenticated_agent name -> "agent/" ^ name
  | Host_actor name -> "actor/" ^ name
  | Operator -> "operator"
  | Anonymous -> "anonymous"

type observation_effect = Reads_only | May_change
let effects_tool = "lane_tool_effects"
let effects_marker = "x-io.github.jeong-sik/masc.observation-effects"
let effects_input_schema = `Assoc ["type", `String "object";
  "additionalProperties", `Bool false; effects_marker, `Assoc ["version", `Int 1]]
let supports_effects_tool = function
  | `Assoc fields ->
      (match List.filter (fun (key, _) -> key = effects_marker) fields with
       | [(_, `Assoc ["version", `Int 1])] -> true
       | _ -> false)
  | _ -> false
let observation_effect_to_json = function
  | Reads_only -> `String "reads_only"
  | May_change -> `String "may_change"
let observation_effect_of_json = function
  | `String "reads_only" -> Ok Reads_only
  | `String "may_change" -> Ok May_change
  | _ -> Error "unknown observation effect"

(* An operator port multiplexes reads and mutations. Its worker, never
   the caller's input, declares the effect of this particular reply. *)
let inspect_operator_reply reply =
  let marked (key, _) = String.equal key "io.github.jeong-sik/masc.observation-effect" in
  match reply with
  | `Assoc fields ->
      (match List.filter marked fields with
       | [_, value] -> Result.to_option (observation_effect_of_json value), reply
       | [] -> None, reply
       (* A JSON client might otherwise treat the last duplicate as authoritative. *)
       | _ :: _ :: _ -> None, `Assoc (List.filter (fun field -> not (marked field)) fields))
  | _ -> None, reply

let effects_to_json declared =
  `Assoc ["tools", `Assoc (List.map (fun (name, declared) ->
    name, observation_effect_to_json declared) declared)]
module Effect_names = Set.Make (String)
let effects_of_json ~listed = function
  | `Assoc ["tools", `Assoc declared] ->
      let listed = List.fold_left (fun names name -> Effect_names.add name names)
        Effect_names.empty listed in
      let rec read seen parsed = function
        | [] -> Ok (List.rev parsed)
        | (name, value) :: rest ->
            if Effect_names.mem name seen then
              Error "an observation effect declaration names a tool twice"
            else if not (Effect_names.mem name listed) then
              Error "an observation effect declaration names an unlisted tool"
            else
              let* declared_effect = observation_effect_of_json value in
              read (Effect_names.add name seen) ((name, declared_effect) :: parsed) rest in
      read Effect_names.empty [] declared
  | _ -> Error "invalid observation effect declaration"

type invocation_error = Host_refusal of host_refusal | Transport_error of string

(** Host mediation obtains credential admission before any worker RPC mutex.
    Each RPC is serialized independently. Keep admission through [invoke]; the
    worker rechecks the observed holder atomically before effects. A failed
    snapshot is never an empty controller. Lifecycle callers may use
    [release_controller] under a Play seat lock they already hold. *)
type mediation =
  release_controller:(holder:string -> reason:Machine_controller_contract.holder_departure ->
    (Mcp_protocol.Mcp_types.tool_result, invocation_error) result) ->
  snapshot:(unit -> (string option, string) result) ->
  invoke:(admission option -> (Mcp_protocol.Mcp_types.tool_result, invocation_error) result) ->
  (Mcp_protocol.Mcp_types.tool_result, invocation_error) result
