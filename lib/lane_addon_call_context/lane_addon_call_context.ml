type principal = Keeper of string | Authenticated_agent of string | Host_actor of string | Operator | Anonymous
type host_refusal = Rejected of string | Unavailable of string
  | Activity_disabled of string | Activity_unobserved of string
type dispatch_check = unit -> (unit, host_refusal) result

type admission =
  | Controller of Machine_controller_contract.admission
  | Webhook_recipient of string
  | Checked_webhook_recipient of {event_id:string; recheck:dispatch_check}

let stored_file_marker = "x-io.github.jeong-sik/masc.stored-file"
let stored_file_mark ~max_bytes = stored_file_marker, `Assoc ["max_bytes", `Int max_bytes]

type file = { mime_type : string; bytes : string }
type sent_files = (string * Yojson.Safe.t) list
let no_files = []
let files_to_send files =
  List.map (fun (reference, { mime_type; bytes }) ->
    reference, `Assoc ["mime_type", `String mime_type; "data", `String (Base64.encode_string bytes)]) files

type t = { tool : string; arguments : Yojson.Safe.t; principal : principal;
  controller : Machine_controller_contract.admission option;
  webhook_event_id : string option;
  files : (string * file) list;
  model : string option }
let webhook_input_schema = function
  | `Assoc fields ->
      let marker = "x-io.github.jeong-sik/masc.webhook-recipient" in
      (match List.filter (fun (key, _) -> String.equal key marker) fields with
       | [] -> Ok None
       | [_, `Bool true] -> Ok (Some (`Assoc (List.remove_assoc marker fields)))
       | _ :: _ -> Error "invalid or duplicate webhook recipient marker")
  | _ -> Ok None

let tool_name = "lane_call"
let operator_tool = "lane_operator"
let principal_to_json = function
  | Keeper name -> `Assoc ["kind", `String "keeper"; "name", `String name]
  | Authenticated_agent name -> `Assoc ["kind", `String "agent"; "name", `String name]
  | Host_actor name -> `Assoc ["kind", `String "host_actor"; "name", `String name]
  | Operator -> `Assoc ["kind", `String "operator"]
  | Anonymous -> `Assoc ["kind", `String "anonymous"]
let to_json_with_admission ~admission ~files ~model ~tool ~arguments ~principal =
  let private_fields = match admission with
    | None -> []
    | Some (Controller value) -> ["controller", Machine_controller_contract.admission_to_json value]
    | Some (Webhook_recipient event_id | Checked_webhook_recipient {event_id;_}) -> ["webhook_event_id", `String event_id] in
  (* A worker that marks no argument may not know this field. *)
  let files = match files with [] -> [] | _ :: _ -> ["files", `Assoc files] in
  let model = match model with None -> [] | Some model -> ["model", `String model] in
  `Assoc (["tool", `String tool; "arguments", arguments; "caller", principal_to_json principal]
    @ private_fields @ files @ model)
let to_json_with_controller ~controller =
  to_json_with_admission ~admission:(Option.map (fun c -> Controller c) controller) ~files:no_files ~model:None
let to_json = to_json_with_controller ~controller:None
open Result.Syntax
let file_of_json (reference, value) =
  let* fields = Json_decode_fields.object_fields ~context:"Lane call file"
    ~required:["mime_type";"data"] value in
  match List.assoc "mime_type" fields, List.assoc "data" fields with
  | `String mime_type, `String data ->
      Base64.decode data
      |> Result.map (fun bytes -> reference, { mime_type; bytes })
      |> Result.map_error (fun (`Msg detail) -> "Lane call file data: " ^ detail)
  | _ -> Error "a Lane call file requires its kind and its data as text"
let of_json json =
  let* fields = Json_decode_fields.object_fields ~context:"Lane call context"
    ~required:["tool";"arguments";"caller"] ~optional:["controller"; "webhook_event_id"; "files"; "model"] json in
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
        let* caller = Json_decode_fields.object_fields ~context:"Lane call principal"
          ~required:["kind";"name"] value in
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
  let* files = match List.assoc_opt "files" fields with
    | None -> Ok []
    | Some (`Assoc given) -> Json_decode_fields.decode_list "files" file_of_json given
    | Some _ -> Error "Lane call files must be an object" in
  let* model = match List.assoc_opt "model" fields with
    | None -> Ok None
    | Some (`String model) -> Ok (Some model)
    | Some _ -> Error "the model of a Lane call must be text" in
  Ok {tool;arguments;principal;controller;webhook_event_id;files;model}

let input_schema = `Assoc [
  "type", `String "object"; "additionalProperties", `Bool false;
  "required", `List (List.map (fun s -> `String s) ["tool";"arguments";"caller"]);
  "properties", `Assoc [
    "tool", `Assoc ["type", `String "string"];
    "arguments", `Assoc ["type", `String "object"];
    "caller", `Assoc ["type", `String "object"];
    "webhook_event_id", `Assoc ["type", `String "string"];
    "files", `Assoc ["type", `String "object"];
    "model", `Assoc ["type", `String "string"];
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
let first_version marker = marker, `Assoc ["version", `Int 1]
let effects_input_schema = `Assoc ["type", `String "object";
  "additionalProperties", `Bool false; first_version effects_marker]
let has_first_version marker = function
  | `Assoc fields ->
      (match List.filter (fun (key, _) -> String.equal key marker) fields with
       | [(_, `Assoc ["version", `Int 1])] -> true
       | _ -> false)
  | _ -> false
let supports_effects_tool = has_first_version effects_marker
let caller_model_marker = "x-io.github.jeong-sik/masc.caller-model"
let asks_for_caller_model = has_first_version caller_model_marker
let observation_effect_to_json = function
  | Reads_only -> `String "reads_only"
  | May_change -> `String "may_change"
let observation_effect_of_json = function
  | `String "reads_only" -> Ok Reads_only
  | `String "may_change" -> Ok May_change
  | _ -> Error "unknown observation effect"

(* An operator port multiplexes reads and mutations. Its worker, never
   the caller's input, declares the effect of this particular reply. *)
let operator_effect_key = "io.github.jeong-sik/masc.observation-effect"
let operator_effect observation = operator_effect_key, observation_effect_to_json observation

let inspect_operator_reply reply =
  let marked (key, _) = String.equal key operator_effect_key in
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

let explain_tool = "lane_explain"
let explain_marker = "x-io.github.jeong-sik/masc.explained-calls"
let explain_input_schema = `Assoc ["type", `String "object"; "additionalProperties", `Bool false;
  "required", `List (List.map (fun s -> `String s) ["tool";"arguments";"caller"]);
  "properties", `Assoc [
    "tool", `Assoc ["type", `String "string"];
    "arguments", `Assoc ["type", `String "object"];
    "caller", `Assoc ["type", `String "object"]];
  first_version explain_marker]
let supports_explain_tool = has_first_version explain_marker

type window = { app : string; title : string }
type explained = { in_words : Yojson.Safe.t; window : window option }
let explained_to_json { in_words; window } =
  `Assoc (("arguments", in_words) :: match window with
    | None -> []
    | Some { app; title } -> ["window", `Assoc ["app", `String app; "title", `String title]])
let explained_of_json json =
  let* fields = Json_decode_fields.object_fields ~context:"explained Lane call"
    ~required:["arguments"] ~optional:["window"] json in
  let* window = match List.assoc_opt "window" fields with
    | None -> Ok None
    | Some value ->
        let* fields = Json_decode_fields.object_fields ~context:"window of an explained Lane call"
          ~required:["app";"title"] value in
        (match List.assoc "app" fields, List.assoc "title" fields with
         | `String app, `String title -> Ok (Some { app; title })
         | _ -> Error "a window requires its app and its title as text") in
  match List.assoc "arguments" fields with
  | `Assoc _ as in_words -> Ok { in_words; window }
  | _ -> Error "the arguments of an explained Lane call must be an object"

let wait_tool = "lane_wait"
let wait_marker = "x-io.github.jeong-sik/masc.unfinished-calls"
let wait_input_schema = `Assoc ["type", `String "object"; "additionalProperties", `Bool false;
  "required", `List [`String "ticket"];
  "properties", `Assoc ["ticket", `Assoc ["type", `String "integer"]];
  first_version wait_marker]
let supports_wait_tool = has_first_version wait_marker
let wait_arguments ticket = `Assoc ["ticket", `Int ticket]
let ticket_of_arguments = function
  | Some (`Assoc ["ticket", `Int ticket]) -> Ok ticket
  | Some _ | None -> Error "takes the ticket of a call that is not finished"

let ticket_key = "io.github.jeong-sik/masc.unfinished-call"
let unfinished ticket : Mcp_protocol.Mcp_types.tool_result =
  {content=[]; structured_content=None; is_error=Some false; _meta=Some (`Assoc [ticket_key, `Int ticket])}
let ticket_of_reply (reply : Mcp_protocol.Mcp_types.tool_result) = match reply._meta with
  | Some (`Assoc fields) ->
      (match List.filter (fun (key, _) -> String.equal key ticket_key) fields with
       | [] -> Ok None
       | [_, `Int ticket] -> Ok (Some ticket)
       | _ -> Error "invalid ticket of a call that is not finished")
  | Some _ | None -> Ok None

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
