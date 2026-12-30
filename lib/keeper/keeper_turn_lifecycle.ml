(** Keeper lifecycle tools submit durable, non-blocking shutdown operations. *)

open Tool_args
open Keeper_types_profile

type tool_result = Keeper_types_profile.tool_result

let register_remove_pending_confirms_by_target =
  Keeper_shutdown_finalize.register_remove_pending_confirms_by_target
;;

let accepted_field = "accepted"
let already_absent_field = "already_absent"

let operation_json ~accepted operation =
  match Keeper_shutdown_store.to_json operation with
  | `Assoc fields ->
    `Assoc ((accepted_field, `Bool accepted) :: fields)
  | json -> json
;;

let active_operation ~config keeper_name =
  match Keeper_shutdown_store.list_for_keeper ~config ~keeper_name with
  | Error error -> Error (Keeper_shutdown_store.error_to_string error)
  | Ok operations ->
    let active =
      List.filter
        Keeper_shutdown_types.requires_admission_fence
        operations
    in
    (match active with
     | [] -> Ok None
     | [ operation ] -> Ok (Some operation)
     | _ -> Error "multiple non-terminal shutdown operations exist for one Keeper")
;;

let handle_keeper_down ?judged_keeper (ctx : _ context) args : tool_result =
  let parsed_name =
    match judged_keeper with
    | Some k -> Ok (Keeper_id.Keeper_name.to_string k)
    | None ->
      let raw = get_string args "name" "" in
      Keeper_id.Keeper_name.of_string raw
      |> Result.map Keeper_id.Keeper_name.to_string
      |> Result.map_error (fun (_ : string) -> invalid_name_error raw)
  in
  match parsed_name with
  | Error msg -> tool_result_error ~class_:Tool_result.Policy_rejection msg
  | Ok requested_name ->
    let request : Keeper_shutdown_prepare_join.request =
      { actor = ctx.agent_name
      ; cleanup_intent =
          { reason =
              (if get_bool args "remove_meta" false
               then Keeper_shutdown_types.Operator_stop_remove_meta
               else Keeper_shutdown_types.Operator_stop_retain_meta)
          ; remove_session = get_bool args "remove_session" false
          }
      }
    in
    match Keeper_registry.get ~base_path:ctx.config.base_path requested_name with
    | None ->
      (match active_operation ~config:ctx.config requested_name with
       | Error detail ->
         Log.Keeper.error
           "Keeper shutdown inventory failed: keeper=%s error=%s"
           requested_name
           detail;
         tool_result_error ~class_:Tool_result.Runtime_failure detail
       | Ok (Some operation) when
           not (Keeper_shutdown_types.cleanup_intent_equal request.cleanup_intent operation.cleanup_intent) ->
         tool_result_error ~class_:Tool_result.Workflow_rejection
           (Keeper_shutdown_runtime.submit_error_to_string (Existing_operation_intent_mismatch operation))
       | Ok (Some operation) ->
         Log.Keeper.info
           "Keeper shutdown operation observed: keeper=%s operation=%s"
           requested_name
           (Keeper_shutdown_types.Operation_id.to_string operation.operation_id);
         tool_result_ok_data (operation_json ~accepted:false operation)
       | Ok None ->
         (match Keeper_meta_store.read_meta_resolved ctx.config requested_name with
          | Error detail -> tool_result_error ~class_:Tool_result.Runtime_failure detail
          | Ok None ->
            Log.Keeper.info "Keeper shutdown found already absent: keeper=%s" requested_name;
            tool_result_ok_data
              (`Assoc
                 [ "name", `String requested_name
                 ; already_absent_field, `Bool true
                 ])
          | Ok (Some _) ->
            Log.Keeper.error
              "Keeper shutdown refused metadata-only identity: keeper=%s"
              requested_name;
            tool_result_error ~class_:Tool_result.Workflow_rejection
              "Keeper metadata exists without a live lane; refusing untracked cleanup"))
    | Some entry ->
      (match
         Keeper_shutdown_runtime.submit
           ~config:ctx.config
           ~entry
           ~request
       with
       | Error error ->
         Log.Keeper.error
           "Keeper shutdown submission failed: keeper=%s error=%s"
           requested_name
           (Keeper_shutdown_runtime.submit_error_to_string error);
         tool_result_error ~class_:Tool_result.Runtime_failure (Keeper_shutdown_runtime.submit_error_to_string error)
       | Ok submitted ->
         let accepted, operation = match submitted with
           | Keeper_shutdown_runtime.New_operation operation -> true, operation
           | Keeper_shutdown_runtime.Existing_operation operation -> false, operation
         in
         Log.Keeper.info
           "Keeper shutdown operation: keeper=%s operation=%s new=%b"
           requested_name
           (Keeper_shutdown_types.Operation_id.to_string operation.operation_id)
           accepted;
         tool_result_ok_data (operation_json ~accepted operation))
;;

module For_testing = struct
  let remove_pending_confirms_by_target =
    Keeper_shutdown_finalize.For_testing.remove_pending_confirms_by_target
  ;;

  let reset_remove_pending_confirms_by_target =
    Keeper_shutdown_finalize.For_testing.reset_remove_pending_confirms_by_target
  ;;
end
