(** Tool_agent - Agent metrics and card handlers. *)

open Tool_args

type context = {
  config: Workspace.config;
  agent_name: string;
}

(* Typed result helpers.

   [json_ok]    : Yojson.Safe.t passes as [~data:json] first-class
                  (drops the [Yojson.Safe.to_string] round-trip).
   [text_ok]    : opaque text remains [`String body].
   A failure is [Tool_args.error_result_typed], which takes the class from
   the error code.
*)

let json_ok ~tool_name ~start_time (json : Yojson.Safe.t) : Tool_result.result =
  Tool_result.make_ok ~tool_name ~start_time ~data:json ()

open Result.Syntax

let metric_read_failure ~tool_name ~start_time error =
  let code, message =
    match error with
    | Metrics_store_eio.Invalid_agent_id _ | Invalid_window _ ->
        Validation_error, "Metric agent_name must be nonblank and days must be positive."
    | Source_unavailable _ | Invalid_record _ ->
        Log.Metrics.error "%s" (Metrics_store_eio.read_error_to_string error);
        Internal_error, "Metric source could not be read completely."
  in
  error_result_typed ~tool_name ~start_time ~code message

(** Defaults apply to omitted query fields only, never malformed values. *)
let metric_query args =
  match args with
  | `Assoc fields ->
      let* agent = match List.assoc_opt "agent_name" fields with
        | None -> Ok None
        | Some (`String name) when not (String.equal name "") -> Ok (Some name)
        | Some _ -> Error "agent_name must be a nonempty exact name"
      in
      let* days = match List.assoc_opt "days" fields with
        | None -> Ok 7
        | Some (`Int days) when days > 0 -> Ok days
        | Some _ -> Error "days must be a positive integer"
      in
      Ok (agent, days)
  | _ -> Error "metric arguments must be an object"

let find_agent_by_identity agents raw =
  let name = String.trim raw in
  List.find_opt
    (fun (agent : Masc_domain.agent) -> String.equal agent.name name)
    agents

(* Issue #8501: Variant SSOT for masc_agent_card.action.  Adding a
   new constructor forces compilation in [agent_card_action_to_string]
   AND extends [valid_agent_card_action_strings]; the schema in
   [tool_schemas_agent.ml] mirrors the SSOT (cycle-aware, sync test).
   The previous code used a string match with a wildcard `_ -> Get`
   branch which silently routed any unknown action to Get. *)
type agent_card_action =
  | Agent_card_get
  | Agent_card_refresh

let agent_card_action_to_string = function
  | Agent_card_get -> "get"
  | Agent_card_refresh -> "refresh"

let valid_agent_card_action_strings =
  [ Agent_card_get; Agent_card_refresh ] |> List.map agent_card_action_to_string

let agent_card_action_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "get" -> Some Agent_card_get
  | "refresh" -> Some Agent_card_refresh
  | _ -> None

(** Handle masc_get_metrics. No-data and failed source reads remain distinct. *)
let handle_get_metrics ?(tool_name = Tool_schemas_agent.tool_name Get_metrics) ~start_time ctx args
  : Tool_result.result =
  match metric_query args with
  | Error message -> error_result_typed ~tool_name ~start_time ~code:Validation_error message
  | Ok (None, _) ->
      error_result_typed ~tool_name ~start_time ~code:Validation_error "agent_name is required"
  | Ok (Some target, days) ->
      (match Metrics_store_eio.calculate_agent_metrics ctx.config ~agent_id:target ~days with
       | Error error -> metric_read_failure ~tool_name ~start_time error
       | Ok (Some metrics) ->
           json_ok ~tool_name ~start_time (Metrics_store_eio.agent_metrics_to_yojson metrics)
       | Ok None ->
           error_result_typed ~tool_name ~start_time ~code:Not_found
             (Tool_guidance.to_string (Tool_guidance.No_metrics_found_for_agent { agent = target })))

(** Handle masc_agent_card *)
let handle_agent_card ?(tool_name = Tool_schemas_agent.tool_name Agent_card) ~start_time ctx args

  : Tool_result.result
  =
  let action_raw = get_string args "action" "get" in
  match agent_card_action_of_string action_raw with
  | None ->
      error_result_typed
        ~tool_name
        ~start_time
        ~code:Validation_error
        (Tool_guidance.to_string
           (Tool_guidance.Invalid_agent_card_action
              { action_quoted = Printf.sprintf "%S" action_raw
              ; valid_actions = String.concat ", " valid_agent_card_action_strings
              }))
  | Some action ->
      let agents = Workspace.get_agents_raw ctx.config in
      let target = get_string_opt args "agent_name" in
      let target_agent = Option.bind target (find_agent_by_identity agents) in
      let json =
        `Assoc [
          ("schema", `String "masc.agent_card.v1");
          ("name", `String "MASC");
          ("description", `String "MASC multi-agent workspace MCP server");
          ("action", `String (agent_card_action_to_string action));
          ("requested_by", `String ctx.agent_name);
          ("base_path", `String ctx.config.base_path);
          ("workspace_path", `String ctx.config.workspace_path);
          ("agent_count", `Int (List.length agents));
          ( "agent",
            match target_agent with
            | Some agent -> Masc_domain.agent_to_yojson agent
            | None -> `Null );
        ]
      in
      json_ok ~tool_name ~start_time json

(** Dispatch handler. The wire name is parsed once and the operations are
    matched, so an operation added to [Tool_schemas_agent] is a compile error
    here. [None] means the name is not this surface's. *)
let dispatch ctx ~name ~args : Tool_result.result option =
  let start = Tool_timing.start () in
  match Tool_schemas_agent.operation_of_tool_name name with
  | None -> None
  | Some Tool_schemas_agent.Get_metrics ->
      Some (handle_get_metrics ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_agent.Agent_card ->
      Some (handle_agent_card ~tool_name:name ~start_time:start ctx args)

(* ================================================================ *)
(* Tool_spec registration                                           *)
(* ================================================================ *)

let is_read_only = function
  | Tool_schemas_agent.Agent_card -> true
  | Tool_schemas_agent.Get_metrics -> false

(* Registration walks the same list [dispatch] matches, so this surface cannot
   advertise a name it does not route. *)
let () =
  Tool_schemas_agent.operations
  |> List.iter (fun operation ->
       let schema = Tool_schemas_agent.schema operation in
       Tool_spec.register
         (Tool_spec.create
            ~name:(Tool_schemas_agent.tool_name operation)
            ~description:schema.description
            ~module_tag:Tool_dispatch.Mod_agent
            ~input_schema:schema.input_schema
            ~handler_binding:Tag_dispatch
            ~is_read_only:(is_read_only operation)
            ()))
