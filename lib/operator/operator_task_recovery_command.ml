let result_schema = "workspace.task.operator_recovery.result.v1"

let verification_reconciliation_result_schema =
  "workspace.task.operator_verification_reconciliation.result.v1"
;;

type mode =
  | Recover_owned_to_todo
  | Reconcile_verification of { expected_verification_id : string }

type t =
  { task_id : string
  ; expected_assignee : string
  ; expected_version : int
  ; reason : string
  ; mode : mode
  }

type execution_result =
  | Recovered_to_todo of Workspace.operator_task_recovery_result
  | Reconciled_verification of Completion_authority_agent.operator_reconciliation_result

type input_error =
  | Object_required of string
  | Duplicate_fields of string list
  | Unsupported_fields of string list
  | Missing_fields of string list
  | Invalid_field of
      { field : string
      ; expectation : string
      }

let input_error_to_string = function
  | Object_required observed_kind ->
    Printf.sprintf "operator task recovery command must be an object (received %s)" observed_kind
  | Duplicate_fields fields ->
    Printf.sprintf
      "operator task recovery command contains duplicate field(s): %s"
      (String.concat ", " fields)
  | Unsupported_fields fields ->
    Printf.sprintf
      "operator task recovery command contains unsupported field(s): %s"
      (String.concat ", " fields)
  | Missing_fields fields ->
    Printf.sprintf
      "operator task recovery command is missing required field(s): %s"
      (String.concat ", " fields)
  | Invalid_field { field; expectation } -> Printf.sprintf "%s %s" field expectation
;;

let input_error_to_json error =
  let kind, details =
    match error with
    | Object_required observed_kind ->
      "object_required", [ "observed_kind", `String observed_kind ]
    | Duplicate_fields fields ->
      ( "duplicate_fields"
      , [ "fields", `List (List.map (fun field -> `String field) fields) ] )
    | Unsupported_fields fields ->
      ( "unsupported_fields"
      , [ "fields", `List (List.map (fun field -> `String field) fields) ] )
    | Missing_fields fields ->
      ( "missing_fields"
      , [ "fields", `List (List.map (fun field -> `String field) fields) ] )
    | Invalid_field { field; expectation } ->
      "invalid_field", [ "field", `String field; "expectation", `String expectation ]
  in
  `Assoc
    ([ "error", `String "operator_task_recovery_invalid_input"
     ; "kind", `String kind
     ; "message", `String (input_error_to_string error)
     ]
     @ details)
;;

let validate_exact_fields fields =
  Json_decode_fields.Typed.object_members
    ~context:"operator task recovery command"
    ~required:[ "task_id"; "expected_assignee"; "expected_version"; "reason" ]
    ~optional:[ "expected_verification_id" ]
    fields
  |> Result.map_error (function
    | Json_decode_fields.Object_mismatch { repeated = _ :: _ as repeated; _ } ->
      Duplicate_fields repeated
    | Json_decode_fields.Object_mismatch { unknown = _ :: _ as unknown; _ } ->
      Unsupported_fields unknown
    | Json_decode_fields.Object_mismatch { missing; _ } -> Missing_fields missing
    | ( Json_decode_fields.Invalid_json_syntax _
      | Json_decode_fields.Expected_object _
      | Json_decode_fields.Missing_field _
      | Json_decode_fields.Field_type_mismatch _
      | Json_decode_fields.Invalid_field_value _
      | Json_decode_fields.Element_error _ ) as error ->
      Invalid_field
        { field = "operator task recovery command"
        ; expectation = Json_decode_fields.decode_error_to_string error
        })
;;

let required field fields =
  match List.assoc_opt field fields with
  | Some value -> Ok value
  | None -> Error (Missing_fields [ field ])
;;

let exact_nonblank_string ~field = function
  | `String value
    when not (String.equal value "") && String.equal value (String.trim value) ->
    Ok value
  | `String _ ->
    Error
      (Invalid_field
         { field; expectation = "must be non-empty without surrounding whitespace" })
  | value ->
    Error
      (Invalid_field
         { field
         ; expectation =
             Printf.sprintf "must be a string (received %s)" (Json_util.kind_name value)
         })
;;

let nonnegative_int ~field = function
  | `Int value when value >= 0 -> Ok value
  | `Int _ ->
    Error (Invalid_field { field; expectation = "must be a non-negative integer" })
  | value ->
    Error
      (Invalid_field
         { field
         ; expectation =
             Printf.sprintf "must be an integer (received %s)" (Json_util.kind_name value)
         })
;;

let parse_tool_command = function
  | `Assoc fields ->
    let open Result.Syntax in
    let* () = validate_exact_fields fields in
    let* task_id_json = required "task_id" fields in
    let* task_id = exact_nonblank_string ~field:"task_id" task_id_json in
    let* expected_assignee_json = required "expected_assignee" fields in
    let* expected_assignee =
      exact_nonblank_string ~field:"expected_assignee" expected_assignee_json
    in
    let* expected_version_json = required "expected_version" fields in
    let* expected_version =
      nonnegative_int ~field:"expected_version" expected_version_json
    in
    let* reason_json = required "reason" fields in
    let* reason = exact_nonblank_string ~field:"reason" reason_json in
    let* mode =
      match List.assoc_opt "expected_verification_id" fields with
      | None -> Ok Recover_owned_to_todo
      | Some verification_id_json ->
        let+ expected_verification_id =
          exact_nonblank_string
            ~field:"expected_verification_id"
            verification_id_json
        in
        Reconcile_verification { expected_verification_id }
    in
    Ok { task_id; expected_assignee; expected_version; reason; mode }
  | value -> Error (Object_required (Json_util.kind_name value))
;;

let execute config ~actor command =
  match command.mode with
  | Recover_owned_to_todo ->
    Workspace.recover_owned_task_to_todo_r
      config
      ~operator_actor:actor
      ~task_id:command.task_id
      ~expected_assignee:command.expected_assignee
      ~expected_version:command.expected_version
      ~reason:command.reason
      ()
    |> Result.map (fun result -> Recovered_to_todo result)
  | Reconcile_verification { expected_verification_id } ->
    Completion_authority_agent.reconcile_verification_original_r
      config
      ~operator_actor:actor
      ~task_id:command.task_id
      ~expected_assignee:command.expected_assignee
      ~expected_version:command.expected_version
      ~expected_verification_id
      ~reason:command.reason
      ()
    |> Result.map (fun result -> Reconciled_verification result)
;;

let audit config ~actor command ~outcome =
  try
    let action, extra_details =
      match command.mode with
      | Recover_owned_to_todo -> Audit_log.Custom "operator_task_recovery", []
      | Reconcile_verification { expected_verification_id } ->
        ( Audit_log.Custom "operator_verification_reconciliation"
        , [ "expected_verification_id", `String expected_verification_id ] )
    in
    Audit_log.log_action
      config
      ~agent_id:actor
      ~action
      ~details:
        (`Assoc
          ([ "task_id", `String command.task_id
           ; "expected_assignee", `String command.expected_assignee
           ; "expected_version", `Int command.expected_version
           ; "reason", `String command.reason
           ]
           @ extra_details))
      ~outcome
      ();
    Ok ()
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Printexc.to_string exn)
;;

let audit_json = Audit_log.write_result_to_json

let success_json ~audit ~post_commit_errors command = function
  | Recovered_to_todo (result : Workspace.operator_task_recovery_result) ->
    `Assoc
      [ "schema", `String result_schema
      ; "task_id", `String result.task_id
      ; "expected_assignee", `String command.expected_assignee
      ; "previous_assignee", `String result.previous_assignee
      ; ( "previous_status"
        , `String (Masc_domain.task_status_to_string result.previous_status) )
      ; "status", `String "todo"
      ; "backlog_version", `Int result.backlog_version
      ; ( "post_commit_errors"
        , `List
            (List.map
               (fun detail -> `String detail)
               (result.post_commit_errors @ post_commit_errors)) )
      ; "audit", audit
      ]
  | Reconciled_verification
      (result : Completion_authority_agent.operator_reconciliation_result) ->
    `Assoc
      [ "schema", `String verification_reconciliation_result_schema
      ; "task_id", `String result.task_id
      ; "verification_id", `String result.verification_id
      ; "expected_assignee", `String command.expected_assignee
      ; "assignee", `String result.assignee
      ; "status", `String "awaiting_verification"
      ; "backlog_version", `Int result.backlog_version
      ; "reconciled_attempt", `Int result.reconciled_attempt
      ; "repair_detail", `String result.repair_detail
      ; "review_scheduled", `Bool result.review_scheduled
      ; ( "post_commit_errors"
        , `List (List.map (fun detail -> `String detail) post_commit_errors) )
      ; "audit", audit
      ]
;;

let mutation_error_json ~audit error =
  `Assoc
    [ "error", `String "operator_task_recovery_failed"
    ; "message", `String (Masc_domain.masc_error_to_string error)
    ; "masc_error", Masc_error.to_yojson error
    ; "audit", audit
    ]
;;
