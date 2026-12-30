type t = Succeeded | Failed | Unsettled

let of_command : Keeper_command_result.t -> t = function
  | Process (Unix.WEXITED 0) -> Succeeded
  | Process (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) | Timed_out _ -> Failed
  | Started _ | Effect_unknown | Unknown -> Unsettled
;;

let of_result : Tool_result.result -> t = function
  | Tool_result.Completed { tool_name; metadata; _ } ->
    let evidence = Keeper_tool_outcome_metadata.execution_evidence_of_metadata metadata in
    (match Keeper_command_result.of_evidence ~tool:tool_name evidence with
     | None -> Succeeded
     | Some observation -> of_command observation)
  | Tool_result.Deferred _ -> Unsettled
  | Tool_result.Failed { tool_name; effect_disposition; _ } ->
    (match effect_disposition with
     | Effect_outcome_unknown ->
       if Keeper_command_result.is_command tool_name then Unsettled else Failed
     | Proven_pre_effect | Proven_post_effect -> Failed)
;;
