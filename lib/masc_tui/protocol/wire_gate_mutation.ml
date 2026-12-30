open Json_decode_fields
open Wire_common
open Result.Syntax

type recovery =
  | Recovery_not_requested
  | Recovery_progress of { started : int; queued : int; failed : int; blockers : int }
  | Recovery_failed
  | Recovery_unconfirmed

type mutation_receipt =
  | Retry_requested
  | Mode_changed of { recovery : recovery; replaced_unreadable : bool }
  | Audited_change of Wire_gate.audit_result
  | Late_uncertain_remaining of int
  | Journal_restored of { uncertain : int; skipped : int }

let consistent json =
  let positive key =
    not (has_field json key) || required_bool_field json key = Ok true
  in
  positive "ok" && positive "success" && not (has_field json "error" || has_field json "error_code")

let check_success json =
  if has_field json "ok" && consistent json then Ok ()
  else Error "Gate operation not confirmed"

let expect json key expected =
  let* received = required_string_field json key in
  if String.equal received expected && not (String.equal (String.trim expected) "") then Ok ()
  else Error ("Gate response does not confirm " ^ key)

let decode_retry ~id json =
  let* () = check_success json in
  let* () = expect json "id" id in
  Ok Retry_requested

let decode_rule_deletion ~id json =
  let* () = check_success json in
  let* () = expect json "id" (String.trim id) in
  let receipt = member "audit" json in
  let audit =
    match expect receipt "event" "rule_deleted" with
    | Ok () -> Wire_gate.audit_receipt receipt
    | Error _ -> Wire_gate.Audit_unconfirmed
  in
  Ok (Audited_change audit)

(* A successful Keeper mode change names the Keeper and mode. This route
   omits the ok flag and adds audit_error only when appending failed. *)
let decode_keeper_mode_change ~keeper ~mode json =
  let* () = expect json "keeper" (String.trim keeper) in
  let* () = expect json "mode" (Wire_gate.keeper_tool_approval_mode_to_string mode) in
  if not (consistent json)
  then Error "Keeper mode not confirmed"
  else
    let audit =
      if not (has_field json "audit_error") then Wire_gate.No_audit_issue
      else
        match required_nonblank_string json "audit_error" with
        | Ok _ -> Wire_gate.Audit_write_failed
        | Error _ -> Wire_gate.Audit_unconfirmed
    in
    Ok (Audited_change audit)

let decode_ack_uncertain ~keeper ~consume_id json =
  let* () = check_success json in
  let* () = expect json "action" "ack_uncertain" in
  let* () = expect json "keeper_name" (String.trim keeper) in
  let* () = expect json "approval_id" (String.trim consume_id) in
  let* () = expect json "consume_id" (String.trim consume_id) in
  let* acked = required_bool_field json "acked" in
  let* remaining = required_nonnegative_int_field json "late_uncertain" in
  if acked then Ok (Late_uncertain_remaining remaining)
  else Error "Late approval acknowledgement not confirmed"

let decode_late_restore json =
  let* () = check_success json in
  let* restored = required_bool_field json "restored" in
  let* uncertain = required_nonnegative_int_field json "late_uncertain" in
  let* skipped = required_nonnegative_int_field json "skipped_rows" in
  if restored then Ok (Journal_restored { uncertain; skipped })
  else Error "Journal restore not confirmed"

let failure row =
  let* _ = required_nonblank_string row "keeper_name" in
  let* _ = required_nullable_nonblank_string_field row "approval_id" in
  let* _ = required_nonblank_string row "operator_detail" in
  Ok ()

let blocker row =
  let* _ = required_nonblank_string row "keeper_name" in
  let* kind = required_string_field row "kind" in
  let* ids = required_string_list row "approval_ids" in
  let* reason = required_nullable_nonblank_string_field row "reason" in
  if List.exists (fun id -> String.equal (String.trim id) "") ids then
    Error "Empty blocked request id"
  else
    match kind, reason with
    | "start_failed", Some _
    | ("owner_at_capacity" | "entry_changed" | "entry_missing" | "mode_manual"
      | "mode_always_allow"), None -> Ok ()
    | _, _ -> Error "Unknown recovery blocker"

let recovery_result mode json =
  let* status = required_string_field json "recovery_status" in
  let* error = required_nullable_nonblank_string_field json "recovery_error" in
  let* started = required_nonnegative_int_field json "started" in
  let* queued = required_nonnegative_int_field json "queued" in
  let* failed = required_nonnegative_int_field json "recovery_failure_count" in
  let* failures = required_list_field json "recovery_failures" in
  let* failures = decode_list "recovery_failures" failure failures in
  let* blockers = required_list_field json "recovery_blockers" in
  let* blockers = decode_list "recovery_blockers" blocker blockers in
  let blockers = List.length blockers in
  let empty = started = 0 && queued = 0 && failed = 0 && blockers = 0 in
  if not (Int.equal failed (List.length failures)) then Error "Inconsistent recovery count"
  else
    match mode, status, error with
    | Wire_gate.Gate_manual, "not_requested", None when empty -> Ok Recovery_not_requested
    | (Gate_auto_judge | Gate_always_allow), "failed", Some _ when empty -> Ok Recovery_failed
    | (Gate_auto_judge | Gate_always_allow), "completed", None when failed = 0 ->
        Ok (Recovery_progress { started; queued; failed; blockers })
    | (Gate_auto_judge | Gate_always_allow), "partial", None when failed > 0 ->
        Ok (Recovery_progress { started; queued; failed; blockers })
    | (Gate_manual | Gate_auto_judge | Gate_always_allow), _, _ ->
        Error "Inconsistent recovery status"

let decode_mode_change ~mode json =
  let* () = check_success json in
  let* () = expect json "mode" (Wire_gate.gate_mode_to_string mode) in
  let* _ = required_nonblank_string json "actor" in
  let* _ = required_nonblank_string json "changed_at" in
  let* previous = required_nullable_nonblank_string_field json "previous_mode" in
  if Option.exists (fun raw -> Option.is_none (Wire_gate.gate_mode_of_string raw)) previous
  then Error "Invalid previous mode"
  else
    let recovery = Result.value ~default:Recovery_unconfirmed (recovery_result mode json) in
    let replaced_unreadable = has_field json "replaced_read_error" in
    Ok (Mode_changed { recovery; replaced_unreadable })
