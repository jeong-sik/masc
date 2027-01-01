open Result.Syntax
open Json_decode_fields
open Wire_common

let match_workspace data (workspace : expected_workspace) =
  let* observed = required_object_field data "workspace" in
  let* () = require_string_value observed "base_path" workspace.base_path in
  require_string_value observed "masc_root" workspace.masc_root

let create ~creation_request_id ~title ~priority ~description ~goal_id ~workspace =
  Wire_mcp_write.decode ~tool:"masc_add_task" ~verify:(fun ~data ~metadata:_ ->
    let* () = require_write_ok data in
    let* () = match_workspace data workspace in
    let* () = require_string_value data "creation_request_id" creation_request_id in
    let* () = require_string_value data "title" (String.trim title) in
    let* actual = required_int_field data "priority" in
    let* detail = required_string_field data "description" in
    let* goal = required_nullable_string_field data "goal_id" in
    let* predecessor = required_nullable_string_field data "predecessor_task_id" in
    if actual <> priority || not (String.equal detail (String.trim (Option.value description ~default:"")))
       || not (Option.equal String.equal goal (Option.map String.trim goal_id))
       || Option.is_some predecessor
    then Error "The created Task does not match this request"
    else
      let* id = required_nonblank_string data "task_id" in
      let* () = require_string_value data "task_id" id in
      Ok id)

type transition = Changed | Unchanged

let transition ~task_id ~action ~workspace =
  Wire_mcp_write.decode ~tool:"masc_transition" ~verify:(fun ~data ~metadata ->
    let* receipt = required_object_field metadata "task_transition" in
    let* () = Wire_mcp_write.without_failure receipt in
    let* () = match_workspace receipt workspace in
    let* () = require_string_value receipt "task_id" task_id in
    let* () = require_string_value receipt "action" (Wire_tasks.task_transition_action_to_string action) in
    let* noop = required_bool_field receipt "noop" in
    let* () =
      match action, data with
      | Wire_tasks.Task_submit_for_verification, `Assoc _ ->
          let* _ = required_nonblank_string data "result" in
          let* capture = required_object_field data "evidence_capture" in
          let* () = require_string_value capture "task_id" task_id in
          let* _ = required_nonblank_string capture "verification_id" in
          Ok ()
      | (Wire_tasks.Task_claim | Task_start | Task_release), `String s
        when String.trim s <> "" -> Ok ()
      | Wire_tasks.Task_submit_for_verification, `String s when noop && String.trim s <> "" -> Ok ()
      | (Wire_tasks.Task_claim | Task_start | Task_release | Task_submit_for_verification),
        (`Assoc _ | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _) ->
          Error "Task transition result does not match this action"
    in
    Ok (if noop then Unchanged else Changed))
