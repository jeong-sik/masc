(** Run Tool Handlers

    Extracted from mcp_server_eio.ml for testability.
    4 tools: run_init, run_plan, run_get, run_list
*)

(** Tool handler context *)
type context = {
  config: Workspace.config;
  agent_name: string option;
}

open Tool_args

(** {1 Individual Handlers} *)

let task_id_required ~tool_name ~start_time : Tool_result.result =
  Tool_result.make_err
    ~tool_name
    ~class_:Tool_result.Workflow_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect
    ~start_time
    "task_id is required"

let validated_task_id ~tool_name ~start_time args : (string, Tool_result.result) result =
  let task_id = get_string args "task_id" "" in
  if String.equal task_id "" then
    Error (task_id_required ~tool_name ~start_time)
  else
    match Validation.Task_id.validate task_id with
    | Ok validated -> Ok (Validation.Task_id.to_string validated)
    | Error detail ->
      Error
        (Tool_result.make_err
           ~tool_name
           ~class_:Tool_result.Workflow_rejection
           ~effect_disposition:Tool_result.Proven_pre_effect
           ~start_time
           (Printf.sprintf "Invalid task_id: %s" detail))

let invalid_input ~tool_name ~start_time detail =
  Tool_result.make_err ~tool_name ~start_time ~class_:Tool_result.Workflow_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect detail

let run_error ~tool_name ~start_time ~operation error =
  let detail = Run_eio.error_to_string error in
  let class_, effect_disposition, message =
    match error with
    | Run_eio.Invalid_task_id _ | Run_eio.Invalid_text _ | Run_eio.Missing_revision _ ->
      Tool_result.Workflow_rejection, Tool_result.Proven_pre_effect, detail
    | Run_eio.Missing_run _ ->
      Tool_result.Workflow_rejection, Tool_result.Proven_pre_effect,
      detail ^ " Call masc_run_init for this task before setting its plan."
    | Run_eio.Invalid_run _ | Run_eio.Unreadable_run _ | Run_eio.Publication_refused _ ->
      Tool_result.Runtime_failure, Tool_result.Proven_pre_effect, detail
    | Run_eio.Storage_failure _ ->
      Tool_result.Runtime_failure, Tool_result.Effect_outcome_unknown, detail
  in
  Tool_result.make_err ~tool_name ~class_ ~effect_disposition ~start_time
    (Printf.sprintf "Failed to %s: %s" operation message)

let handle_run_init ~tool_name ~start_time ctx args : Tool_result.result =
  match validated_task_id ~tool_name ~start_time args with
  | Error err -> err
  | Ok task_id ->
    let agent_name = get_string_opt args "agent_name" in
    match Run_eio.init ctx.config ~task_id ~agent_name with
    | Ok run -> Tool_result.make_ok ~tool_name ~start_time ~data:(Run_eio.run_record_to_json run) ()
    | Error error -> run_error ~tool_name ~start_time ~operation:"init run" error

let handle_run_plan ~tool_name ~start_time ctx args : Tool_result.result =
  match validated_task_id ~tool_name ~start_time args with
  | Error err -> err
  | Ok task_id ->
    match Json_util.assoc_member_opt "plan" args with
    | Some (`String content) ->
      (match Run_eio.update_plan ctx.config ~task_id ~revise:(Fun.const content) with
       | Ok run -> Tool_result.make_ok ~tool_name ~start_time ~data:(Run_eio.run_record_to_json run) ()
       | Error error -> run_error ~tool_name ~start_time ~operation:"update run plan" error)
    | Some (`Int _ | `Intlit _ | `Float _ | `Bool _ | `Assoc _ | `List _ | `Null) | None ->
      invalid_input ~tool_name ~start_time "plan must be a string"

let handle_run_get ~tool_name ~start_time ctx args : Tool_result.result =
  match validated_task_id ~tool_name ~start_time args with
  | Error err -> err
  | Ok task_id ->
    let read revision =
      match Run_eio.get ?agent_name:ctx.agent_name ?revision ctx.config ~task_id with
      | Ok data -> Tool_result.make_ok ~tool_name ~start_time ~data ()
      | Error error -> run_error ~tool_name ~start_time ~operation:"get run" error in
    match Json_util.assoc_member_opt "revision" args with
    | None -> read None
    | Some (`Int n) when n >= 0 -> read (Some n)
    | Some _ -> invalid_input ~tool_name ~start_time "revision must be a non-negative integer"

(* The tool schema sets the allowed range and default. The listing test
   checks both boundaries and does not request the body of each revision. *)
let list_limit = Tool_defaults.Masc_run_list.limit
let max_list_limit = 100

let handle_run_list ~tool_name ~start_time ctx args : Tool_result.result =
  match
    validate_int_range args list_limit.key ~min_v:1 ~max_v:max_list_limit ~default:list_limit.default
  with
  | Error error -> validation_error_result ~tool_name ~start_time [ error ]
  | Ok limit ->
    match Run_eio.list ctx.config ~limit with
    | Ok listing ->
        Tool_result.make_ok ~tool_name ~start_time ~data:(Run_eio.run_listing_to_json listing) ()
    | Error error -> run_error ~tool_name ~start_time ~operation:"list runs" error

(** {1 Dispatcher} *)

(* Boundary projection lives here. Handlers above are typed; external
   callers (mcp_server_eio_execute, keeper_tag_dispatch,
   keeper_tool_in_process_runtime) consume Tool_result.result option. *)
(* The wire name is parsed once and the operations are matched, so an operation
   added to [Tool_schemas_run] is a compile error here. *)
let dispatch ctx ~name ~args : Tool_result.result option =
  let start = Tool_timing.start () in
  let lift r = Some r in
  match Tool_schemas_run.operation_of_tool_name name with
  | None -> None
  | Some Tool_schemas_run.Run_init ->
    lift (handle_run_init ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_run.Run_plan ->
    lift (handle_run_plan ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_run.Run_get ->
    lift (handle_run_get ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_run.Run_list ->
    lift (handle_run_list ~tool_name:name ~start_time:start ctx args)

let schemas : Masc_domain.tool_schema list = Tool_schemas_run.schemas

let () =
  List.iter
    (fun (s : Masc_domain.tool_schema) ->
      Tool_spec.register
        (Tool_spec.of_catalog
           ~name:s.name
           ~description:s.description
           ~module_tag:Tool_dispatch.Mod_run
           ~input_schema:s.input_schema
           ~handler_binding:Tag_dispatch))
    schemas
