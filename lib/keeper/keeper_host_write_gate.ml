open Keeper_tool_shared_runtime
open Keeper_tool_filesystem_runtime_write_types
module Place = Keeper_host_write_place

let unavailable (place : Place.t) reason =
  Not_written
    { payload =
        error_json
          ~fields:
            [ "path", `String place.shown
            ; "error", `String "gate_unavailable"
            ; "gate_reason", `String (Keeper_gate.unavailable_reason_to_string reason)
            ]
          (Keeper_tool_filesystem_guidance.text Gate_record_unavailable)
    ; class_ = Tool_result.Dependency_unavailable
    }
;;

let in_own_folder (place : Place.t) write =
  let caller = place.caller in
  match
    Keeper_gate.start_exempt
      ?cycle_grant:caller.gate_grant
      ~base_path:caller.config.base_path
      ()
  with
  | Error reason -> unavailable place reason
  | Ok () ->
    Log.Keeper.info
      ~keeper_name:(Place.keeper_name place)
      "internal playground write authorized by confined capability path=%s"
      place.target;
    write ()
;;

let by_decision (place : Place.t) ~input write =
  let caller = place.caller in
  match
    Keeper_tool_filesystem_runtime_write_gate.decide_file_write
      ~config:caller.config
      ~meta:caller.meta
      ?continuation_channel:caller.continuation_channel
      ?gate_context:caller.gate_context
      ?gate_grant:caller.gate_grant
      ~requested_target:place.target
      ~input
      ()
  with
  | Keeper_gate.Deferred { approval_id; reason; audit_receipts } ->
    Write_deferred
      (Keeper_gate_deferred_payload.create
         ~operation:Keeper_tool_filesystem_runtime_write_gate.gate_operation
         ~approval_id
         ~reason
         ~audit_receipts
         ~context:(`Assoc [ "path", `String place.shown ])
         ())
  | Keeper_gate.Refused refusal ->
    Not_written
      { payload =
          error_json
            ~fields:(("path", `String place.shown) :: Keeper_gate_refusal.fields refusal)
            (Keeper_gate_refusal.message refusal)
      ; class_ = Keeper_gate_refusal.failure_class refusal
      }
  | Keeper_gate.Unavailable reason -> unavailable place reason
  | Keeper_gate.Allow authorization ->
    Log.Keeper.info
      ~keeper_name:(Place.keeper_name place)
      "external effect authorized operation=filesystem_write source=%s"
      (Keeper_gate.authorization_source_to_string authorization.source);
    Write_authorized (authorization, write ())
;;

let when_allowed (place : Place.t) ~input write =
  Option.iter
    (fun hook -> hook ())
    (Eio.Fiber.get Keeper_tool_filesystem_runtime_test_seams.before_write_authorization_key);
  if
    Keeper_tool_filesystem_remote_write.confined_is_keeper_playground
      ~config:place.caller.config
      ~meta:place.caller.meta
      place.confined
  then in_own_folder place write
  else by_decision place ~input write
;;
