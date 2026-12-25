let owner_rule_id = function
  | Masc_domain.Release -> "task_release_requires_current_owner"
  | Masc_domain.Submit_for_verification -> "task_submit_requires_current_owner"
  | Masc_domain.Done_action -> "task_done_requires_current_owner"
  | Masc_domain.Claim | Masc_domain.Start | Masc_domain.Cancel ->
    "task_transition_requires_current_owner"

let payload (rejection : Masc_domain.Task_error.transition_rejected) =
  let rule_id, recoverable, owner_fields =
    match rejection.reason with
    | Masc_domain.Task_error.Current_owner_required { current_assignee } ->
      owner_rule_id rejection.action, None,
      [ "current_assignee", `String current_assignee ]
    | Masc_domain.Task_error.Claim_required ->
      "task_submit_requires_claimed_or_started", Some true, []
    | Masc_domain.Task_error.Overtaken -> "task_submit_overtaken", Some true, []
  in
  Workflow_rejection_payload.payload
    ~rule_id ?recoverable
    ~extra_fields:
      ([ "task_id", `String rejection.task_id
       ; "task_status", `String (Masc_domain.task_status_to_string rejection.task_status)
       ; "action", `String (Masc_domain.task_action_to_string rejection.action)
       ; "requested_agent", `String rejection.requested_agent
       ; "valid_next_actions",
         `List
           (List.map
              (fun action -> `String (Masc_domain.task_action_to_string action))
              rejection.valid_next_actions)
       ] @ owner_fields)
    (Masc_domain.Task_error.transition_rejection_message rejection)

(* The backlog moved between the caller's read and this call. The two versions
   are fields, so a caller reads them without parsing the message. A call that
   names the backlog's present version may succeed, which is what [recoverable]
   says of a deterministic refusal. *)
let backlog_version_conflict_payload ~task_id ~action ~requested_agent ~expected ~actual =
  Workflow_rejection_payload.payload
    ~rule_id:"task_backlog_version_conflict"
    ~recoverable:true
    ~extra_fields:
      [ "task_id", `String task_id
      ; "action", `String action
      ; "requested_agent", `String requested_agent
      ; "expected_version", `Int expected
      ; "current_version", `Int actual
      ]
    (Printf.sprintf
       "Backlog version conflict: the call expected version %d and the backlog is at \
        version %d"
       expected
       actual)
;;
