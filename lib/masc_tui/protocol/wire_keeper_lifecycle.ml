open Json_decode_fields
open Wire_common
open Result.Syntax

let keeper_purge_path = "/api/v1/dashboard/agents/purge"

type keeper_lifecycle_op =
  | Keeper_boot
  | Keeper_wakeup
  | Keeper_pause
  | Keeper_resume of { operator_operation_id : string }
  | Keeper_shutdown
  | Keeper_up
  | Keeper_clear of { reason : string; preserve_system_prompt : bool }
  | Keeper_reset

let keeper_lifecycle_path ~keeper = function
  | Keeper_boot -> Wire_keeper_control.keeper_boot_path ~keeper
  | Keeper_up -> Wire_keeper_control.keeper_up_path ~keeper
  | Keeper_wakeup | Keeper_pause | Keeper_resume _ -> Wire_keeper_control.keeper_directive_path ~keeper
  | Keeper_shutdown -> Wire_keeper_control.keeper_shutdown_path ~keeper
  | Keeper_reset -> Wire_keeper_control.keeper_reset_path ~keeper
  | Keeper_clear _ -> Wire_keeper_control.keeper_clear_path ~keeper

let encode_keeper_lifecycle_body ~expected_workspace op =
  let directive = Wire_keeper_control.encode_keeper_directive_body ~expected_workspace in
  match op with
  | Keeper_boot | Keeper_shutdown | Keeper_reset | Keeper_up ->
      Wire_keeper_control.encode_keeper_workspace_body ~expected_workspace
  | Keeper_clear { reason; preserve_system_prompt } ->
      Wire_keeper_control.encode_keeper_clear_body ~expected_workspace ~reason ~preserve_system_prompt
  | Keeper_wakeup -> directive Directive_wakeup
  | Keeper_pause -> directive Directive_pause
  | Keeper_resume { operator_operation_id } -> directive (Directive_resume { operator_operation_id })

let encode_keeper_purge ~agent_name ~expected_workspace =
  `Assoc
    [
      ("agent_name", `String (String.trim agent_name));
      ("expected_target_kind", `String "keeper");
      ("expected_workspace", Wire_common.encode_expected_workspace expected_workspace);
    ]

type purge_kind = Runtime_shutdown | Configuration_removal
type purge_receipt = { operation_id : string; kind : purge_kind }

let decode_keeper_purge ~keeper json =
  let* ok = required_bool_field json "ok" in
  let* accepted = required_bool_field json "accepted" in
  let* target = required_string_field json "target_kind" in
  let* name = required_string_field json "keeper_name" in
  let* operation_id = required_nonblank_string json "operation_id" in
  let* kind =
    if not (has_field json "operation_kind") then Ok Runtime_shutdown
    else
      let* kind = required_string_field json "operation_kind" in
      match kind with
      | "configuration_removal" -> Ok Configuration_removal
      | _ -> Error "Unknown Keeper deletion kind"
  in
  if ok && accepted && String.equal target "keeper" && String.equal name (String.trim keeper)
     && not (has_field json "error" || has_field json "error_code")
     && member "operation_id" json = `String operation_id
  then Ok { operation_id; kind }
  else Error "Keeper deletion was not confirmed for this request"

type keeper_lifecycle_reply =
  | Applied
  | Already_live
  | Already_absent
  | Shutdown_submitted of string
  | Shutdown_pending of string
  | Pause_committed of Keeper_state_machine_phase.phase option
  | Resume_committed of Keeper_state_machine_phase.phase
  | Projection_failed of string
  | Clear_history_unconfirmed
  | Clear_followup_failed
  | Clear_session_record_unreadable
  | Clear_pause_not_saved
  | Unreadable_checkpoint_removed
  | Rejected of string

let action_name = function
  | Keeper_boot -> "boot"
  | Keeper_up -> "up"
  | Keeper_clear _ -> "clear"
  | Keeper_wakeup -> "wakeup"
  | Keeper_shutdown -> "shutdown"
  | Keeper_reset -> "reset"
  | Keeper_pause -> "pause"
  | Keeper_resume _ -> "resume"

let absent body fields =
  if List.exists (has_field body) fields
  then Error "Conflicting Keeper control fields"
  else Ok ()

let positive body key =
  let* yes = required_bool_field body key in
  if yes then Ok () else Error ("Keeper control did not confirm " ^ key)

let check_resume body ~keeper ~operator_operation_id =
  let* () = require_string_value body "operation" "resume_owner" in
  let* status = required_string_field body "commit_status" in
  let* () = match status with
    | "committed" | "already_committed" -> Ok ()
    | _ -> Error "Unknown resume commitment"
  in
  let* receipt = required_object_field body "receipt" in
  let* () = require_string_value receipt "operation" "resume_owner" in
  let* () = require_string_value receipt "keeper_name" keeper in
  let* () = require_string_value receipt "operator_operation_id" operator_operation_id in
  let* _ = required_nonblank_string receipt "expected_trace_id" in
  let* _ = required_nonnegative_float receipt "requested_at" in
  Ok ()

let committed body ~ok ~resume =
  let* () = positive body "committed" in
  let* projection = required_string_field body "projection" in
  match ok, projection with
  | false, "committed_followup_failed" ->
      let* reason = required_nonblank_string body "error" in
      Ok (Projection_failed reason)
  | false, _ -> Error "Unconfirmed follow-up for a committed Keeper change"
  | true, "unregistered" when not resume -> Ok (Pause_committed None)
  | true, _ ->
    match Keeper_state_machine_phase.phase_of_string projection with
    | Some phase when resume && phase = Keeper_state_machine_phase.Paused -> Error "Resume receipt still reports a paused lane"
    | Some phase when not resume && phase = Keeper_state_machine_phase.Running -> Error "Pause receipt still reports a running lane"
    | Some phase -> Ok (if resume then Resume_committed phase else Pause_committed (Some phase))
    | None -> Error "Unknown Keeper phase"

let decode_up_failure ~keeper body =
  let* ok = required_bool_field body "ok" in
  let* () = if ok then Error "Unexpected success in an up refusal" else Ok () in
  let* () = require_string_value body "name" keeper in
  let* () = require_string_value body "action" (action_name Keeper_up) in
  let* () = absent body ["success"; "committed"; "projection"; "receipt"] in
  let* detail = required_nonblank_string body "error" in
  let* write = required_object_field body "keeper_config_write" in
  let* applied = required_bool_field write "applied" in
  let* revision = required_object_field write "revision" in
  let* _ = required_object_field revision "manifest" in
  let* _ = required_object_field revision "runtime_assignment" in
  let* _ = required_list_field write "warnings" in
  Ok (if applied then Projection_failed detail else Rejected detail)

let decode_clear_failure ~keeper ~status body =
  let* () = require_string_value body "name" keeper in
  let* () = require_string_value body "action" "clear" in
  let* () = absent body [ "success"; "committed"; "receipt"; "projection"; "keeper_config_write" ] in
  let* ok = required_bool_field body "ok" in
  let* _ = required_nonblank_string body "error" in
  let* disposition = required_string_field body "effect_disposition" in
  let* detail = required_object_field body "detail" in
  match status, ok, disposition with
  | 400, false, "proven_pre_effect" ->
      let* () = absent detail [ "official_client_session_cleared"; "official_client_session_clear";
                                "cleared_message_count"; "undecodable_checkpoint_removed"; "recovery" ] in
      let* () = if has_field detail "name" then require_string_value detail "name" keeper else Ok () in
      let* reason = required_nonblank_string body "error" in
      Ok (Rejected reason)
  | 500, false, ("proven_post_effect" | "effect_outcome_unknown") ->
      let* () = require_string_value detail "name" keeper in
      let* () = positive detail "official_client_session_cleared" in
      let* recovery = optional_nonblank_string detail "recovery" in
      Ok (if not (String.equal disposition "proven_post_effect") then Clear_history_unconfirmed
          else match recovery with
            | Some "restore_session_record" -> Clear_session_record_unreadable
            | Some "check_paused_state" -> Clear_pause_not_saved
            | Some _ | None -> Clear_followup_failed)
  | _ -> Error "No matching clear failure disposition"

let cleared ~keeper ~reason ~preserve_system_prompt body =
  let* detail = required_object_field body "detail" in
  let* () = absent detail [ "ok"; "success"; "status"; "error"; "error_code";
                            "effect_disposition"; "official_client_session_clear" ] in
  let* () = require_string_value detail "name" keeper in
  let* () = require_string_value detail "reason" (String.trim reason) in
  let* () = positive detail "official_client_session_cleared" in
  let* _ = required_list_field detail "writers_kept" in
  let* found = required_bool_field detail "checkpoint_found" in
  if has_field detail "undecodable_checkpoint_removed" then
    let* () = absent detail [ "cleared_message_count"; "preserve_system_prompt" ] in
    let* removed = required_object_field detail "undecodable_checkpoint_removed" in
    let* _ = required_nonblank_string removed "checkpoint_path" in
    let* _ = required_nonblank_string removed "decode_error" in
    if found then Ok Unreadable_checkpoint_removed
    else Error "An absent checkpoint could not have been removed"
  else
    let* kept = required_bool_field detail "preserve_system_prompt" in
    let* count = required_int_field detail "cleared_message_count" in
    if Bool.equal kept preserve_system_prompt && count >= 0 && (found || count = 0)
    then Ok Applied else Error "History clear does not match the request"

let decode_keeper_lifecycle_reply ~keeper ~op body =
  let* () = require_string_value body "name" keeper in
  let* () = require_string_value body "action" (action_name op) in
  let* ok = required_bool_field body "ok" in
  let* () = if ok then require_write_ok body else absent body ["success"] in
  let* () = absent body ["schema_version"; "keeper_config_write"; "effect_disposition"] in
  let wake = [ "signalled"; "already_live" ] in
  let shutdown = [ "operation_id"; "already_absent"; "shutdown_status" ] in
  let resume = [ "operation"; "commit_status"; "receipt" ] in
  let disposition = "committed" :: "projection" :: resume in
  if not ok && required_bool_field body "committed" = Ok false then
    let* () =
      match op with
      | Keeper_pause -> absent body ["operation"]
      | Keeper_resume _ -> require_string_value body "operation" "resume_owner"
      | Keeper_wakeup | Keeper_boot | Keeper_shutdown | Keeper_up | Keeper_reset | Keeper_clear _ ->
          Error "Unexpected Keeper commitment"
    in
    let* () = absent body ("projection" :: "receipt" :: "commit_status" :: wake @ shutdown) in
    let* reason = required_nonblank_string body "error" in
    Ok (Rejected reason)
  else match op with
  | Keeper_resume { operator_operation_id } ->
      let* () = absent body (wake @ shutdown) in
      let* () = check_resume body ~keeper ~operator_operation_id in
      committed body ~ok ~resume:true
  | Keeper_pause ->
      let* () = absent body (wake @ shutdown @ resume) in
      committed body ~ok ~resume:false
  | Keeper_wakeup | Keeper_boot | Keeper_shutdown | Keeper_up | Keeper_reset | Keeper_clear _ when not ok ->
      Error "Keeper action returned no confirmation"
  | Keeper_wakeup ->
      let* () = absent body ("already_live" :: disposition @ shutdown) in
      let* () = positive body "signalled" in
      Ok Applied
  | Keeper_boot ->
      let* () = absent body (disposition @ shutdown) in
      if has_field body "already_live" then
        let* () = positive body "already_live" in
        let* () = positive body "signalled" in
        Ok Already_live
      else
        let* () = absent body wake in
        let* _ = required_member body "detail" in
        Ok Applied
  | Keeper_shutdown ->
      let* () = absent body (wake @ disposition) in
      if has_field body "already_absent" then
        let* () = absent body ["operation_id"; "shutdown_status"] in
        let* () = positive body "already_absent" in
        Ok Already_absent
      else
        let* id = required_nonblank_string body "operation_id" in
        let* () = require_string_value body "operation_id" id in
        let* status = required_string_field body "shutdown_status" in
        (match status with
         | "submitted" -> Ok (Shutdown_submitted id)
         | "already_pending" -> Ok (Shutdown_pending id)
         | _ -> Error "Unknown shutdown operation status")
  | Keeper_clear { reason; preserve_system_prompt } ->
      let* () = absent body (wake @ disposition @ shutdown) in
      cleared ~keeper ~reason ~preserve_system_prompt body
  | Keeper_up ->
      let* () = absent body (wake @ disposition @ shutdown) in
      let* _ = required_member body "detail" in
      Ok Applied
  | Keeper_reset ->
      let* () = absent body (wake @ disposition @ shutdown) in
      Ok Applied
