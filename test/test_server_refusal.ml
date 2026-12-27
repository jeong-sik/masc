(** Unit tests for the closed typed {!Server_refusal} catalog and constructors:
    - Exhaustive {!Server_refusal.Code.all} uniqueness, lowercase snake_case,
      and valid HTTP error default statuses
    - JSON wire shape for {!Server_refusal.make}, {!Server_refusal.message_only},
      {!Server_refusal.to_json}, {!Server_refusal.to_status_and_json}, and
      {!Server_refusal.json}
    - Exhaustive {!Server_refusal.of_masc_error} mapping (including L3
      [StructuredValidation] and [StorageUnavailable])
    - Exhaustive {!Server_refusal.of_decode_error} mapping (all 8
      {!Json_decode_fields.decode_error} constructors, with and without override)
    - {!Server_refusal.expected_workspace} and backward-compatible
      {!Server_refusal.expected_workspace_error} parity
    - Pre-registered #56359 draft codes and cross-surface SSOT parity *)

open Alcotest

module R = Server_refusal
module C = Server_refusal.Code
module Jdf = Json_decode_fields

let json_testable = testable Yojson.Safe.pp Yojson.Safe.equal

let is_lowercase_snake_case s =
  let len = String.length s in
  if len = 0 then
    false
  else
    let is_lower c = c >= 'a' && c <= 'z' in
    let is_alnum c = is_lower c || (c >= '0' && c <= '9') in
    let rec check_chars i prev_underscore =
      if i >= len then
        true
      else
        match s.[i] with
        | '_' ->
          if prev_underscore then false else check_chars (i + 1) true
        | c when is_alnum c -> check_chars (i + 1) false
        | _ -> false
    in
    is_lower s.[0] && is_alnum s.[len - 1] && check_chars 1 false
;;

let test_code_catalog_invariants () =
  let all = C.all in
  check bool "Code.all is non-empty" true (List.length all > 0);
  let seen = Hashtbl.create (List.length all) in
  List.iter
    (fun code ->
       let wire = C.to_string code in
       check
         bool
         (Printf.sprintf "%S must be non-empty lowercase snake_case" wire)
         true
         (is_lowercase_snake_case wire);
       check
         bool
         (Printf.sprintf "duplicate wire code %S in Code.all" wire)
         false
         (Hashtbl.mem seen wire);
       Hashtbl.add seen wire code;
       let status = C.default_status code in
       check
         bool
         (Printf.sprintf "default_status for %S must be 4xx/5xx" wire)
         true
         (Httpun.Status.is_error status))
    all;
  check
    int
    "all wire strings unique"
    (List.length all)
    (Hashtbl.length seen)
;;

let test_preregistered_draft_and_ssot_codes () =
  let expected_draft_codes =
    [ C.Invalid_draft_open, "invalid_draft_open", `Bad_request
    ; C.Invalid_draft_read, "invalid_draft_read", `Bad_request
    ; C.Invalid_draft_save, "invalid_draft_save", `Bad_request
    ; C.Invalid_draft_discussion, "invalid_draft_discussion", `Bad_request
    ; C.Invalid_draft_publish, "invalid_draft_publish", `Bad_request
    ; C.Invalid_draft_export, "invalid_draft_export", `Bad_request
    ; C.Invalid_draft_import, "invalid_draft_import", `Bad_request
    ; C.Html_publication, "html_publication", `Code 422
    ; C.Publication_moved, "publication_moved", `Conflict
    ; C.Unsupported_markdown, "unsupported_markdown", `Code 422
    ; C.Invalid_markdown_body, "invalid_markdown_body", `Code 422
    ; C.Draft_not_found, "draft_not_found", `Not_found
    ; C.Draft_route_not_found, "draft_route_not_found", `Not_found
    ; C.Draft_generation_changed, "draft_generation_changed", `Conflict
    ; C.Draft_discussion_conflict, "draft_discussion_conflict", `Conflict
    ; C.Draft_anchor_unavailable, "draft_anchor_unavailable", `Conflict
    ; C.Draft_unavailable, "draft_unavailable", `Service_unavailable
    ; C.Draft_journal_undecodable, "draft_journal_undecodable", `Service_unavailable
    ; C.Draft_commit_uncertain, "draft_commit_uncertain", `Service_unavailable
    ; C.Base_uncertain, "base_uncertain", `Service_unavailable
    ; C.No_table, "no_table", `Code 422
    ; C.Unsupported_hwpx_export, "unsupported_hwpx_export", `Code 422
    ; C.Unsupported_import_format, "unsupported_import_format", `Code 422
    ; C.Attachment_not_found, "attachment_not_found", `Not_found
    ; C.Empty_document, "empty_document", `Code 422
    ; C.Document_refused, "document_refused", `Code 422
    ; C.Image_missing, "image_missing", `Service_unavailable
    ; C.Renderer_unavailable, "renderer_unavailable", `Service_unavailable
    ]
  in
  List.iter
    (fun (draft_code, wire, expected_status) ->
       let code = C.Draft draft_code in
       check string ("draft code " ^ wire) wire (C.to_string code);
       check
         int
         ("draft default_status " ^ wire)
         (Httpun.Status.to_code expected_status)
         (Httpun.Status.to_code (C.default_status code));
       check bool ("draft code in Code.all: " ^ wire) true (List.mem code C.all))
    expected_draft_codes;
  let draft_in_all =
    List.filter
      (function
        | C.Draft _ -> true
        | C.Invalid_request
        | C.Invalid_json
        | C.Not_found
        | C.Conflict
        | C.Revision_conflict
        | C.Not_ready
        | C.Validation_error
        | C.Service_unavailable
        | C.Internal_error
        | C.Keeper_boot_phase_conflict
        | C.Auth _
        | C.Workspace _
        | C.Artifact _
        | C.Play _
        | C.Repository _
        | C.Lane_addon _
        | C.Ide _
        | C.Attachment _
        | C.Hitl _
        | C.Memory_cleanup _
        | C.Memory_act _
        | C.Key_account _
        | C.Preview_keeper _
        | C.Keeper_read _
        | C.Observer _
        | C.Runtime_config _
        | C.Diagnostics _
        | C.Skill_editor _ -> false)
      C.all
  in
  check
    int
    "every Code.draft variant checked for wire string and default_status"
    (List.length draft_in_all)
    (List.length expected_draft_codes);
  check
    string
    "keeper_boot_phase_conflict wire string"
    "keeper_boot_phase_conflict"
    (C.to_string C.Keeper_boot_phase_conflict);
  let auth_codes =
    Masc_domain.Auth_error_code.
      [ Invalid_token
      ; Token_expired
      ; Same_origin_blocked
      ; Insufficient_role
      ; Actor_mismatch
      ; Missing_token
      ; Unknown
      ]
  in
  List.iter
    (fun auth ->
       let code = C.Auth auth in
       check
         string
         "Auth wire parity"
         (Masc_domain.Auth_error_code.to_string auth)
         (C.to_string code);
       check bool "Auth in Code.all" true (List.mem code C.all))
    auth_codes;
  let preview_conversation_failures =
    [ Server_keeper_conversation.Not_signed_in, C.Not_signed_in, 409
    ; Server_keeper_conversation.Key_refused, C.Key_refused, 409
    ; Server_keeper_conversation.No_quota, C.No_quota, 429
    ; Server_keeper_conversation.Silent, C.Silent, 504
    ; Server_keeper_conversation.Not_started, C.Not_started, 503
    ; Server_keeper_conversation.Configuration_refused, C.Configuration_refused, 500
    ; Server_keeper_conversation.No_answer, C.No_answer, 502
    ]
  in
  List.iter
    (fun (failure, preview_code, expected_http) ->
       let code = C.Preview_keeper preview_code in
       let wire = Server_keeper_conversation.failure_to_string failure in
       check string ("preview failure wire parity: " ^ wire) wire (C.to_string code);
       check
         int
         ("preview failure default_status: " ^ wire)
         expected_http
         (Httpun.Status.to_code (C.default_status code));
       check bool ("preview failure in Code.all: " ^ wire) true (List.mem code C.all))
    preview_conversation_failures;
  let swept_spot_checks =
    [ C.Revision_conflict, "revision_conflict", 409
    ; C.Attachment C.Forbidden_mime, "forbidden_mime", 415
    ; C.Hitl C.Journal_corrupt, "journal_corrupt", 503
    ; C.Hitl C.Tool_approval_reviewer_unauthorized, "tool_approval_reviewer_unauthorized", 403
    ; C.Hitl C.Tool_approval_review_pending, "tool_approval_review_pending", 503
    ; C.Memory_cleanup C.Memory_claim_rests_on_fact, "memory_claim_rests_on_fact", 409
    ; C.Memory_cleanup C.Memory_fact_not_current, "memory_fact_not_current", 409
    ; C.Memory_cleanup C.Memory_unwritable, "memory_unwritable", 503
    ; C.Memory_cleanup C.Snapshot_conflict, "snapshot_conflict", 409
    ; C.Memory_act C.Turn_log_stopped_on_line, "turn_log_stopped_on_line", 409
    ; C.Memory_act C.No_writer_in_process, "no_writer_in_process", 503
    ; C.Key_account C.Account_not_removed, "account_not_removed", 503
    ; C.Key_account C.Key_missing, "key_missing", 409
    ; C.Key_account C.Key_unreadable, "key_unreadable", 409
    ; C.Keeper_read C.Tool_call_store_unavailable, "tool_call_store_unavailable", 503
    ; C.Keeper_read C.Turn_record_not_found, "turn_record_not_found", 404
    ; C.Keeper_read C.Keeper_event_queue_audit_unavailable
    , "keeper_event_queue_audit_unavailable"
    , 503
    ; C.Keeper_read C.Invalid_activity_window, "invalid_activity_window", 400
    ; C.Keeper_read C.Activity_summary_rows_invalid, "activity_summary_rows_invalid", 500
    ; C.Keeper_read C.Tool_call_row_unreadable, "tool_call_row_unreadable", 500
    ; C.Keeper_read C.Turn_log_unavailable, "turn_log_unavailable", 503
    ; C.Keeper_read C.Turn_log_line_undecodable, "turn_log_line_undecodable", 500
    ; C.Observer C.Observer_instance_required, "observer_instance_required", 400
    ; C.Observer C.Observer_instance_changed, "observer_instance_changed", 409
    ; C.Runtime_config C.Model_settings_refused, "model_settings_refused", 400
    ; C.Runtime_config C.Runtime_account_changed, "runtime_account_changed", 409
    ; C.Diagnostics C.Invalid_memprof_query, "invalid_memprof_query", 400
    ; C.Diagnostics C.Memprof_unknown_site, "memprof_unknown_site", 404
    ; C.Skill_editor C.Source_read_only, "source_read_only", 403
    ; C.Skill_editor C.Source_too_large, "source_too_large", 413
    ; C.Skill_editor C.Previous_body_not_saved, "previous_body_not_saved", 500
    ; C.Skill_editor C.Recovery_required, "recovery_required", 409
    ]
  in
  List.iter
    (fun (code, wire, expected_http) ->
       check string ("swept code " ^ wire) wire (C.to_string code);
       check
         int
         ("swept default_status " ^ wire)
         expected_http
         (Httpun.Status.to_code (C.default_status code));
       check bool ("swept code in Code.all: " ^ wire) true (List.mem code C.all))
    swept_spot_checks
;;

let test_json_wire_shapes () =
  let coded =
    R.make
      ~fields:[ "saves_name", `String "sam3" ]
      (C.Play C.No_layout)
      "no pad layout for sam3"
  in
  let status, body = R.to_status_and_json coded in
  check int "default status for No_layout" 404 (Httpun.Status.to_code status);
  check
    json_testable
    "coded refusal JSON shape"
    (`Assoc
       [ "error", `String "no pad layout for sam3"
       ; "code", `String "no_layout"
       ; "saves_name", `String "sam3"
       ])
    body;
  let overridden =
    R.make ~status:`Conflict C.Not_ready "transport.http_base_url is not set"
  in
  check int "status override honored" 409 (Httpun.Status.to_code overridden.status);
  check
    json_testable
    "overridden refusal JSON"
    (`Assoc
       [ "error", `String "transport.http_base_url is not set"
       ; "code", `String "not_ready"
       ])
    (R.to_json overridden);
  let msg_only =
    R.message_only
      ~status:`Bad_request
      ~fields:[ "ok", `Bool false ]
      "Missing path parameter"
  in
  let status_m, body_m = R.to_status_and_json msg_only in
  check int "message_only status" 400 (Httpun.Status.to_code status_m);
  check bool "message_only code is None" true (Option.is_none msg_only.code);
  check
    json_testable
    "message_only omits code key"
    (`Assoc [ "error", `String "Missing path parameter"; "ok", `Bool false ])
    body_m;
  check
    json_testable
    "json without code"
    (`Assoc [ "error", `String "plain refusal" ])
    (R.json "plain refusal");
  check
    json_testable
    "json with code"
    (`Assoc
       [ "error", `String "bad body"
       ; "code", `String "invalid_request"
       ])
    (R.json ~code:C.Invalid_request "bad body");
  check
    json_testable
    "code_field helper"
    (`Assoc [ "ok", `Bool false; "code", `String "revision_conflict" ])
    (`Assoc [ "ok", `Bool false; R.code_field C.Revision_conflict ])
;;

let test_of_masc_error () =
  let rejection : Masc_domain.Task_error.transition_rejected =
    { task_id = "task-1"
    ; requested_agent = "alice"
    ; task_status = Types_core.Claimed { assignee = "bob"; claimed_at = "2026-01-01T00:00:00Z" }
    ; action = Types_core.Start
    ; reason = Masc_domain.Task_error.Current_owner_required { current_assignee = "bob" }
    ; valid_next_actions = []
    }
  in
  let cases =
    [ ( "auth invalid_token"
      , Masc_domain.Auth (Masc_domain.Auth_error.InvalidToken "bad sig")
      , 401
      , C.Auth Masc_domain.Auth_error_code.Invalid_token
      , [] )
    ; ( "auth token_expired"
      , Masc_domain.Auth (Masc_domain.Auth_error.TokenExpired "alice")
      , 401
      , C.Auth Masc_domain.Auth_error_code.Token_expired
      , [] )
    ; ( "auth same_origin_blocked"
      , Masc_domain.Auth Masc_domain.Auth_error.SameOriginBlocked
      , 403
      , C.Auth Masc_domain.Auth_error_code.Same_origin_blocked
      , [] )
    ; ( "auth insufficient_role"
      , Masc_domain.Auth (Masc_domain.Auth_error.Forbidden { agent = "a"; action = "CanAdmin" })
      , 403
      , C.Auth Masc_domain.Auth_error_code.Insufficient_role
      , [] )
    ; ( "auth actor_mismatch"
      , Masc_domain.Auth
          (Masc_domain.Auth_error.Unauthorized
             { reason = Masc_domain.Auth_error.Actor_mismatch; message = "mismatch" })
      , 401
      , C.Auth Masc_domain.Auth_error_code.Actor_mismatch
      , [] )
    ; ( "auth missing_token"
      , Masc_domain.Auth
          (Masc_domain.Auth_error.Unauthorized
             { reason = Masc_domain.Auth_error.Missing_token; message = "missing" })
      , 401
      , C.Auth Masc_domain.Auth_error_code.Missing_token
      , [] )
    ; ( "auth generic"
      , Masc_domain.Auth
          (Masc_domain.Auth_error.Unauthorized
             { reason = Masc_domain.Auth_error.Generic; message = "denied" })
      , 401
      , C.Auth Masc_domain.Auth_error_code.Unknown
      , [] )
    ; ( "task not_found"
      , Masc_domain.Task (Masc_domain.Task_error.NotFound "task-9")
      , 404
      , C.Not_found
      , [] )
    ; ( "task verification_superseded"
      , Masc_domain.Task
          (Masc_domain.Task_error.VerificationSuperseded
             { task_id = "task-9"; requested = "v1"; current = "v2" })
      , 409
      , C.Conflict
      , [] )
    ; ( "task already_claimed"
      , Masc_domain.Task
          (Masc_domain.Task_error.AlreadyClaimed { task_id = "task-9"; by = "bob" })
      , 400
      , C.Conflict
      , [] )
    ; ( "task backlog_version_conflict"
      , Masc_domain.Task
          (Masc_domain.Task_error.BacklogVersionConflict { expected = 2; actual = 3 })
      , 400
      , C.Conflict
      , [] )
    ; ( "task invalid_state"
      , Masc_domain.Task (Masc_domain.Task_error.InvalidState "bad")
      , 400
      , C.Validation_error
      , [] )
    ; ( "task invalid_id"
      , Masc_domain.Task (Masc_domain.Task_error.InvalidId "bad id")
      , 400
      , C.Validation_error
      , [] )
    ; ( "task transition_rejected"
      , Masc_domain.Task (Masc_domain.Task_error.TransitionRejected rejection)
      , 400
      , C.Validation_error
      , [] )
    ; ( "agent not_found"
      , Masc_domain.Agent (Masc_domain.Agent_error.NotFound "ghost")
      , 404
      , C.Not_found
      , [] )
    ; ( "agent invalid_name"
      , Masc_domain.Agent (Masc_domain.Agent_error.InvalidName "bad!")
      , 400
      , C.Validation_error
      , [] )
    ; ( "system not_initialized"
      , Masc_domain.System Masc_domain.System_error.NotInitialized
      , 400
      , C.Not_ready
      , [] )
    ; ( "system validation_error"
      , Masc_domain.System (Masc_domain.System_error.ValidationError "invalid")
      , 400
      , C.Validation_error
      , [] )
    ; ( "system structured_validation named"
      , Masc_domain.System
          (Masc_domain.System_error.StructuredValidation
             { field = Some "priority"; reason = "must be 1..5" })
      , 400
      , C.Validation_error
      , [ "field", `String "priority" ] )
    ; ( "system structured_validation unnamed"
      , Masc_domain.System
          (Masc_domain.System_error.StructuredValidation
             { field = None; reason = "invalid payload" })
      , 400
      , C.Validation_error
      , [] )
    ; ( "system io_error"
      , Masc_domain.System (Masc_domain.System_error.IoError "EIO")
      , 503
      , C.Service_unavailable
      , [] )
    ; ( "system lock_contention"
      , Masc_domain.System
          (Masc_domain.System_error.LockContention
             { key = "backlog"
             ; refusal = Masc_domain.System_error.Attempts_spent { attempts = 12 }
             })
      , 503
      , C.Service_unavailable
      , [ "key", `String "backlog"; "attempts", `Int 12 ] )
    ; ( "system lock_contention in a circular wait"
      , Masc_domain.System
          (Masc_domain.System_error.LockContention
             { key = "backlog"; refusal = Masc_domain.System_error.Circular_wait })
      , 503
      , C.Service_unavailable
      , [ "key", `String "backlog" ] )
    ; ( "system storage_unavailable"
      , Masc_domain.System
          (Masc_domain.System_error.StorageUnavailable
             { store = "backlog"; detail = "ENOSPC" })
      , 503
      , C.Service_unavailable
      , [ "store", `String "backlog" ] )
    ]
  in
  List.iter
    (fun (label, err, expected_status, expected_code, expected_fields) ->
       let refusal = R.of_masc_error err in
       check int (label ^ " status") expected_status (Httpun.Status.to_code refusal.status);
       check
         int
         (label ^ " status is the one an auth route answers")
         (Httpun.Status.to_code (Server_auth.http_status_of_auth_error err :> Httpun.Status.t))
         (Httpun.Status.to_code refusal.status);
       check
         (option string)
         (label ^ " code")
         (Some (C.to_string expected_code))
         (Option.map C.to_string refusal.code);
       check string (label ^ " message") (Masc_domain.masc_error_to_string err) refusal.message;
       let expected_json =
         `Assoc
           (("error", `String (Masc_domain.masc_error_to_string err))
            :: ("code", `String (C.to_string expected_code))
            :: expected_fields)
       in
       check json_testable (label ^ " json") expected_json (R.to_json refusal))
    cases
;;

let test_of_decode_error () =
  let cases =
    [ ( "syntax"
      , Jdf.Invalid_json_syntax { detail = "Line 1, bytes 0-1" }
      , C.Invalid_json
      , [] )
    ; ( "expected_object"
      , Jdf.Expected_object { context = Some "body"; actual = "array" }
      , C.Invalid_request
      , [ "actual", `String "array" ] )
    ; ( "missing_field"
      , Jdf.Missing_field { field = "name" }
      , C.Invalid_request
      , [ "field", `String "name" ] )
    ; ( "object_mismatch"
      , Jdf.Object_mismatch
          { context = "body"; unknown = [ "extra" ]; repeated = []; missing = [ "a"; "b" ] }
      , C.Invalid_request
      , [ "missing", `List [ `String "a"; `String "b" ]
        ; "unknown", `List [ `String "extra" ]
        ] )
    ; ( "field_type_mismatch"
      , Jdf.Field_type_mismatch { field = "hours"; expected = "an int"; actual = "string" }
      , C.Invalid_request
      , [ "field", `String "hours"
        ; "expected", `String "an int"
        ; "actual", `String "string"
        ] )
    ; ( "invalid_field_value"
      , Jdf.Invalid_field_value { field = "hours"; reason = "must be positive" }
      , C.Invalid_request
      , [ "field", `String "hours" ] )
    ; ( "element_error"
      , Jdf.Element_error
          { context = "items"
          ; index = 2
          ; cause = Jdf.Missing_field { field = "id" }
          }
      , C.Invalid_request
      , [ "index", `Int 2 ] )
    ]
  in
  List.iter
    (fun (label, err, expected_code, expected_fields) ->
       let refusal = R.of_decode_error err in
       check int (label ^ " status") 400 (Httpun.Status.to_code refusal.status);
       check
         (option string)
         (label ^ " default code")
         (Some (C.to_string expected_code))
         (Option.map C.to_string refusal.code);
       let expected_msg = Jdf.decode_error_to_string err in
       check string (label ^ " message") expected_msg refusal.message;
       check
         json_testable
         (label ^ " json")
         (`Assoc
            (("error", `String expected_msg)
             :: ("code", `String (C.to_string expected_code))
             :: expected_fields))
         (R.to_json refusal))
    cases;
  let custom =
    R.of_decode_error ~code:(C.Draft C.Invalid_draft_save) (Jdf.Missing_field { field = "body" })
  in
  check
    (option string)
    "explicit code override"
    (Some "invalid_draft_save")
    (Option.map C.to_string custom.code);
  check int "override keeps 400 status" 400 (Httpun.Status.to_code custom.status)
;;

let test_expected_workspace () =
  let check_pair label err expected_status expected_code =
    let structured = R.expected_workspace err in
    let s_status, s_json = R.to_status_and_json structured in
    let compat_status, compat_json = R.expected_workspace_error err in
    check int (label ^ " structured status") expected_status (Httpun.Status.to_code s_status);
    check
      int
      (label ^ " compat status")
      expected_status
      (Httpun.Status.to_code compat_status);
    let expected_json =
      `Assoc
        [ "error", `String (Masc.Workspace.expected_workspace_error_message err)
        ; "code", `String expected_code
        ]
    in
    check json_testable (label ^ " structured json") expected_json s_json;
    check json_testable (label ^ " compat json") expected_json compat_json
  in
  check_pair
    "invalid precondition"
    Masc.Workspace.Invalid_workspace_precondition
    400
    "invalid_workspace_precondition";
  check_pair
    "precondition failed"
    Masc.Workspace.Workspace_precondition_failed
    409
    "workspace_precondition_failed"
;;

(* [Refusal_sentence.of_body] reads what [json] writes: one string member,
   escaped for a terminal row; anything else is no sentence. *)
let test_sentence_of_body () =
  let sentence body = Masc.Refusal_sentence.of_body body in
  check (option string) "written by json" (Some "no such keeper")
    (sentence (Yojson.Safe.to_string (Server_refusal.json "no such keeper")));
  check (option string) "with a code" (Some "busy")
    (sentence
       (Yojson.Safe.to_string
          (Server_refusal.json ~code:Server_refusal.Code.Not_ready "busy")));
  check (option string) "control characters escaped"
    (Some (Masc.Tui_terminal_text.sanitize_terminal_text "red\027[31m"))
    (sentence {|{"error":"red\u001b[31m"}|});
  check (option string) "two error members" None (sentence {|{"error":"a","error":"b"}|});
  check (option string) "not a string" None (sentence {|{"error":3}|});
  check (option string) "no member" None (sentence {|{"code":"x"}|});
  check (option string) "not an object" None (sentence {|"error"|});
  check (option string) "not JSON" None (sentence "<html>")
;;

let () =
  run
    "server_refusal"
    [ ( "code_catalog"
      , [ test_case "all codes unique snake_case with error status" `Quick test_code_catalog_invariants
        ; test_case "preregistered #56359 draft and SSOT codes" `Quick test_preregistered_draft_and_ssot_codes
        ] )
    ; ( "wire_and_projections"
      , [ test_case "json and refusal wire shapes" `Quick test_json_wire_shapes
        ; test_case "of_masc_error exhaustive mapping" `Quick test_of_masc_error
        ; test_case "of_decode_error exhaustive mapping" `Quick test_of_decode_error
        ; test_case "expected_workspace and compat helper" `Quick test_expected_workspace
        ; test_case "Refusal_sentence reads one string member" `Quick test_sentence_of_body
        ] )
    ]
;;
