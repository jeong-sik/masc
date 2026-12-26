open Keeper_tool_filesystem_runtime_write_types
open Keeper_tool_filesystem_runtime_capability_failure
open Keeper_tool_filesystem_runtime_created_directory_report
open Keeper_tool_filesystem_runtime_append
open Keeper_tool_filesystem_runtime_publication
module Place = Keeper_host_write_place

let failed payload = Write_failed { payload; class_ = Tool_result.Runtime_failure }

let report_cancelled
      (place : Place.t)
      reason
      (cancellation : Fs_compat.capability_write_cancellation)
  =
  let keeper_name = Place.keeper_name place in
  let target = place.target in
  let json_or_null render = Option.fold ~none:`Null ~some:render in
  Log.Keeper.error
    ~keeper_name
    "WRITE_AUDIT: filesystem publication cancelled after observable state transition path=%s operation=%s target_effect=%s interrupted_primary=%s interrupted_recovery=%s cleanup_failures=%s reason=%s"
    target
    (Fs_compat.capability_write_operation_to_string cancellation.operation)
    (Fs_compat.capability_write_target_effect_to_string cancellation.target_effect)
    (Yojson.Safe.to_string
       (json_or_null
          capability_write_primary_failure_json
          cancellation.interrupted_primary_failure))
    (Yojson.Safe.to_string
       (json_or_null capability_recovery_failure_json cancellation.interrupted_recovery))
    (Yojson.Safe.to_string
       (`List
           (List.map capability_write_cleanup_failure_json cancellation.cleanup_failures)))
    (Printexc.to_string reason);
  Option.iter
    (observe_capability_write_primary_failure ~keeper_name ~target)
    cancellation.interrupted_primary_failure;
  Option.iter
    (observe_capability_recovery_failure ~keeper_name ~target)
    cancellation.interrupted_recovery;
  List.iter
    (observe_capability_write_cleanup_failure ~keeper_name ~target)
    cancellation.cleanup_failures
;;

let failure_of_error (place : Place.t) error =
  let keeper_name = Place.keeper_name place in
  let target = place.target in
  let shown = place.shown in
  match error with
  | Content_write_capability { error; created_parents } ->
    List.iter (observe_created_directory_commit ~keeper_name ~target) created_parents;
    observe_capability_write_error ~keeper_name ~target error;
    failed (capability_write_error_payload ~target:shown ~created_parents error)
  | Content_write_directory { failed_commit; created_parents } ->
    List.iter (observe_created_directory_commit ~keeper_name ~target) created_parents;
    observe_created_directory_commit ~keeper_name ~target failed_commit;
    failed (created_directory_commit_payload ~target:shown ~created_parents failed_commit)
  | Content_write_append outcome ->
    observe_append_write_outcome ~keeper_name ~target outcome;
    failed (append_write_outcome_payload ~target:shown outcome)
;;

let run (place : Place.t) write ~written =
  let finish = function
    | Ok () -> written ()
    | Error error -> failure_of_error place error
  in
  match write with
  | Recovery_independent operation -> finish (operation ())
  | Recovery_guarded operation ->
    (match
       Keeper_publication_recovery_availability.with_access
         place.caller.publication_recovery
         operation
     with
     | Ok outcome ->
       finish_recovery_guarded_write
         ~keeper_name:(Place.keeper_name place)
         ~target:place.target
         ~observe_result:content_write_observation
         ~finish
         outcome
     | Error unavailable -> publication_recovery_unavailable_attempt unavailable)
;;

let publish place write ~written =
  let failed message = failed (Place.error_payload place message) in
  try run place write ~written with
  | Eio.Cancel.Cancelled (Fs_compat.Capability_write_cancelled (reason, cancellation)) as exn
    ->
    report_cancelled place reason cancellation;
    raise exn
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Eio.Io _ as exn -> failed (Printexc.to_string exn)
  | Invalid_argument message | Sys_error message -> failed message
  | Unix.Unix_error (error, _, _) -> failed (Unix.error_message error)
;;
