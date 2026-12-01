(** Plan Tool Handlers

    3 tools: plan_set_task, plan_get_task, plan_clear_task. Each reads or
    writes the caller's current Task selection ([Planning_eio]).
*)

module Planning_eio = Task.Planning_eio

(** Plan action outcome — closed sum for the [status] field. *)
module Plan_action_outcome = struct
  type t =
    | Set
    | Cleared

  let to_label = function
    | Set -> "set"
    | Cleared -> "cleared"
  ;;

  let status_field outcome : string * Yojson.Safe.t =
    ("status", `String (to_label outcome))
  ;;
end

(** Tool handler context *)
type context = {
  config: Workspace.config;
  agent_name: string;
}

open Tool_args

(* Handlers in this module return typed
   [Tool_result.result]. Dispatch returns [Tool_result.result option].

   Failure class assignments:
   - "task_id is required" → Workflow_rejection (caller input; the same
     args won't succeed on retry).
   - [Planning_eio.set_current_task] returning [Error] → Runtime_failure.
     The selection store could not persist the caller's input. *)

(** {1 Individual Handlers} *)

let handle_plan_set_task ~tool_name ~start_time ctx args : Tool_result.result =
  let task_id = get_string args "task_id" "" in
  if String.equal task_id "" then
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      "task_id is required"
  else match Planning_eio.set_current_task ctx.config ~agent_name:ctx.agent_name ~task_id with
  | Error e ->
      Tool_result.make_err
        ~tool_name
        ~class_:Tool_result.Runtime_failure
        ~start_time
        e
  | Ok () ->
    let response = `Assoc [
      Plan_action_outcome.(status_field Set);
      ("current_task", `String task_id);
    ] in
    Tool_result.make_ok ~tool_name ~start_time ~data:response ()

let handle_plan_get_task ~tool_name ~start_time ctx _args : Tool_result.result =
  match Planning_eio.get_current_task ctx.config ~agent_name:ctx.agent_name with
  | Some task_id ->
      let response = `Assoc [
        ("current_task", `String task_id);
      ] in
      Tool_result.make_ok ~tool_name ~start_time ~data:response ()
  | None ->
      let response = `Assoc [ ("current_task", `Null) ] in
      Tool_result.make_ok ~tool_name ~start_time ~data:response ()

let handle_plan_clear_task ~tool_name ~start_time ctx _args : Tool_result.result =
  Planning_eio.clear_current_task ctx.config ~agent_name:ctx.agent_name;
  let response = `Assoc [
    Plan_action_outcome.(status_field Cleared);
    ("message", `String "Current task cleared");
  ] in
  Tool_result.make_ok ~tool_name ~start_time ~data:response ()

(** {1 Dispatcher} *)

(* The wire name is parsed once and the operations are matched, so an operation
   added to [Tool_schemas_misc.plan_operation] is a compile error here. *)
let dispatch ctx ~name ~args : Tool_result.result option =
  let start = Tool_timing.start () in
  let lift r = Some r in
  match Tool_schemas_misc.plan_operation_of_tool_name name with
  | None -> None
  | Some Tool_schemas_misc.Plan_set_task ->
    lift (handle_plan_set_task ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Plan_get_task ->
    lift (handle_plan_get_task ~tool_name:name ~start_time:start ctx args)
  | Some Tool_schemas_misc.Plan_clear_task ->
    lift (handle_plan_clear_task ~tool_name:name ~start_time:start ctx args)

(* ================================================================ *)
(* Tool_spec registration                                           *)
(* ================================================================ *)

let is_read_only = function
  | Tool_schemas_misc.Plan_get_task -> true
  | Tool_schemas_misc.Plan_clear_task | Tool_schemas_misc.Plan_set_task -> false

(* Registration walks the same list [dispatch] matches. It used to scan the
   whole misc schema list through an [is_plan] string filter, so the filter,
   the dispatcher and the read-only list were three copies of one vocabulary. *)
let () =
  Tool_schemas_misc.plan_operations
  |> List.iter (fun operation ->
       let schema = Tool_schemas_misc.plan_schema operation in
       Tool_spec.register
         (Tool_spec.create
            ~name:(Tool_schemas_misc.plan_tool_name operation)
            ~description:schema.description
            ~module_tag:Tool_dispatch.Mod_plan
            ~input_schema:schema.input_schema
            ~handler_binding:Tag_dispatch
            ~is_read_only:(is_read_only operation)
            ()))
