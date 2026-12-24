(** Unit tests for composable typed error architectures:
    - [Json_decode_fields.Typed] structured [decode_error] diagnostics
    - [Masc_error.System_error] structured validation / storage unavailable variants
    - Inner-error preservation in [Workspace_task_create], [Browser_goal_space],
      and [Candle_status] *)

open Alcotest

module Jdf = Json_decode_fields

let test_typed_json_parse_and_object_fields () =
  (match Jdf.Typed.parse_json_string "{not valid json" with
   | Error (Jdf.Invalid_json_syntax { detail }) ->
     check bool "detail non-empty" true (String.length detail > 0);
     check bool "rendered prefix" true
       (String.starts_with ~prefix:"invalid JSON: "
          (Jdf.decode_error_to_string (Jdf.Invalid_json_syntax { detail })))
   | Ok _ | Error _ -> fail "expected Invalid_json_syntax");
  (match Jdf.Typed.parse_json_string "{\"ok\":true}" with
   | Ok (`Assoc [ ("ok", `Bool true) ]) -> ()
   | Ok _ | Error _ -> fail "expected parsed JSON object");
  let read ?optional json =
    Jdf.Typed.object_fields ~context:"payload" ~required:[ "a" ] ?optional json
  in
  (match read (`List []) with
   | Error (Jdf.Expected_object { context = Some "payload"; actual = "array" }) -> ()
   | Ok _ | Error _ -> fail "expected Expected_object for non-object");
  (match read ~optional:[ "b" ] (`Assoc [ ("a", `Int 1) ]) with
   | Ok [ ("a", `Int 1) ] -> ()
   | Ok _ | Error _ -> fail "an optional name may be absent");
  (* One refusal names everything that is wrong. *)
  (match
     read ~optional:[ "b"; "c" ]
       (`Assoc [ ("b", `Int 1); ("extra", `Null); ("b", `Int 2) ])
   with
   | Error
       (Jdf.Object_mismatch
          { context = "payload"
          ; unknown = [ "extra" ]
          ; repeated = [ "b" ]
          ; missing = [ "a" ]
          } as err) ->
     check string "sentence"
       "payload fields mismatch (missing=[a], unknown=[extra], repeated=[b])"
       (Jdf.decode_error_to_string err)
   | Ok _ | Error _ -> fail "expected every wrong name in one refusal");
  (* The refused text cannot break the line, drive a terminal, or fill the row. *)
  let sentence unknown =
    Jdf.decode_error_to_string
      (Jdf.Object_mismatch { context = "payload"; unknown; repeated = []; missing = [] })
  in
  check string "control characters are escaped, other text is kept"
    {|payload fields mismatch (unknown=[a\nb, \027[2J, 이름])|}
    (sentence [ "a\nb"; "\027[2J"; "이름" ]);
  check string "a long name is cut"
    ("payload fields mismatch (unknown=[" ^ String.make 80 'x' ^ "...])")
    (sentence [ String.make 200 'x' ]);
  check string "a long list is counted"
    "payload fields mismatch (unknown=[k, k, k, k, k, k, k, k and 2 more])"
    (sentence (List.init 10 (fun _ -> "k")))
;;

let test_typed_json_field_readers () =
  let obj =
    `Assoc
      [ ("name", `String "alice")
      ; ("count", `Int 7)
      ; ("big", `Intlit "42")
      ; ("overflow", `Intlit "999999999999999999999999999999999")
      ; ("enabled", `Bool true)
      ; ("nullable", `Null)
      ; ("blank", `String "   \t\n")
      ; ("bad_utf8", `String "\xff\xfe")
      ; ("valid_utf8", `String " hello ")
      ]
  in
  (match Jdf.Typed.required_member (`String "nope") "name" with
   | Error (Jdf.Expected_object { context = None; actual = "string" }) -> ()
   | Ok _ | Error _ -> fail "expected Expected_object with context=None");
  (match Jdf.Typed.required_member obj "nullable" with
   | Ok `Null -> ()
   | Ok _ | Error _ -> fail "present null must stay Ok `Null for required_member");
  (match Jdf.Typed.required_member obj "absent" with
   | Error (Jdf.Missing_field { field = "absent" }) -> ()
   | Ok _ | Error _ -> fail "expected Missing_field");
  check (result string reject) "required_string_field ok" (Ok "alice")
    (Jdf.Typed.required_string_field obj "name");
  (match Jdf.Typed.required_string_field obj "nullable" with
   | Error (Jdf.Field_type_mismatch { field = "nullable"; expected = "a string"; actual = "null" }) -> ()
   | Ok _ | Error _ -> fail "present null on required string must be Field_type_mismatch");
  (match Jdf.Typed.required_string_field obj "count" with
   | Error (Jdf.Field_type_mismatch { field = "count"; expected = "a string"; actual = "int" }) -> ()
   | Ok _ | Error _ -> fail "expected Field_type_mismatch");
  check (result (option string) reject) "optional_string absent" (Ok None)
    (Jdf.Typed.optional_string_field obj "absent");
  check (result (option string) reject) "optional_string null" (Ok None)
    (Jdf.Typed.optional_string_field obj "nullable");
  check (result (option string) reject) "optional_string value" (Ok (Some "alice"))
    (Jdf.Typed.optional_string_field obj "name");
  (match Jdf.Typed.optional_string_field obj "enabled" with
   | Error (Jdf.Field_type_mismatch { field = "enabled"; expected = "a string or null"; actual = "bool" }) -> ()
   | Ok _ | Error _ -> fail "expected Field_type_mismatch on optional_string_field");
  check (result (option string) reject) "nonblank_utf8 absent" (Ok None)
    (Jdf.Typed.optional_nonblank_utf8_field obj "absent");
  check (result (option string) reject) "nonblank_utf8 null" (Ok None)
    (Jdf.Typed.optional_nonblank_utf8_field obj "nullable");
  check (result (option string) reject) "nonblank_utf8 valid" (Ok (Some " hello "))
    (Jdf.Typed.optional_nonblank_utf8_field obj "valid_utf8");
  (match Jdf.Typed.optional_nonblank_utf8_field obj "blank" with
   | Error (Jdf.Invalid_field_value { field = "blank"; reason = "must not be blank" }) -> ()
   | Ok _ | Error _ -> fail "expected Invalid_field_value for blank string");
  (match Jdf.Typed.optional_nonblank_utf8_field obj "bad_utf8" with
   | Error (Jdf.Invalid_field_value { field = "bad_utf8"; reason = "must be valid UTF-8" }) -> ()
   | Ok _ | Error _ -> fail "expected Invalid_field_value for invalid UTF-8");
  check (result int reject) "required_int_field int" (Ok 7)
    (Jdf.Typed.required_int_field obj "count");
  check (result int reject) "required_int_field intlit" (Ok 42)
    (Jdf.Typed.required_int_field obj "big");
  (match Jdf.Typed.required_int_field obj "overflow" with
   | Error (Jdf.Invalid_field_value { field = "overflow"; _ }) -> ()
   | Ok _ | Error _ -> fail "expected Invalid_field_value for intlit overflow");
  check (result int reject) "required_int_range_field in range" (Ok 7)
    (Jdf.Typed.required_int_range_field obj "count" ~min:1 ~max:10);
  (match Jdf.Typed.required_int_range_field obj "count" ~min:10 ~max:20 with
   | Error (Jdf.Invalid_field_value { field = "count"; _ }) -> ()
   | Ok _ | Error _ -> fail "expected Invalid_field_value for out-of-range int");
  check (result (option int) reject) "optional_int_range_field absent" (Ok None)
    (Jdf.Typed.optional_int_range_field obj "absent" ~min:1 ~max:10);
  check (result (option int) reject) "optional_int_range_field null" (Ok None)
    (Jdf.Typed.optional_int_range_field obj "nullable" ~min:1 ~max:10);
  check (result (option int) reject) "optional_int_range_field valid" (Ok (Some 7))
    (Jdf.Typed.optional_int_range_field obj "count" ~min:1 ~max:10);
  (match Jdf.Typed.optional_int_range_field obj "count" ~min:8 ~max:10 with
   | Error (Jdf.Invalid_field_value { field = "count"; _ }) -> ()
   | Ok _ | Error _ -> fail "expected Invalid_field_value for optional_int_range_field");
  check (result bool reject) "required_bool_field ok" (Ok true)
    (Jdf.Typed.required_bool_field obj "enabled");
  (match Jdf.Typed.required_bool_field obj "name" with
   | Error (Jdf.Field_type_mismatch { field = "name"; expected = "a bool"; actual = "string" }) -> ()
   | Ok _ | Error _ -> fail "expected Field_type_mismatch for required_bool_field")
;;

let test_typed_json_decode_list_and_string_compat () =
  let items =
    [ `Assoc [ ("id", `String "ok-0") ]
    ; `Assoc [ ("id", `Int 99) ]
    ; `Assoc [ ("id", `String "ok-2") ]
    ]
  in
  (match
     Jdf.Typed.decode_list ~context:"items"
       (fun item -> Jdf.Typed.required_string_field item "id")
       items
   with
   | Error
       (Jdf.Element_error
          { context = "items"
          ; index = 1
          ; cause =
              Jdf.Field_type_mismatch
                { field = "id"; expected = "a string"; actual = "int" }
          } as err) ->
     check string "rendered Element_error matches legacy shape"
       "items[1]: field 'id' must be a string (received int)"
       (Jdf.decode_error_to_string err)
   | Ok _ | Error _ -> fail "expected Element_error at index 1");
  (* Existing top-level string-returning API remains unchanged. *)
  check (result string string) "legacy required_string_field"
    (Error "missing required field 'missing'")
    (Jdf.required_string_field (`Assoc []) "missing")
;;

let test_masc_error_structured_system_variants () =
  let sv_named =
    Masc_error.System
      (Masc_error.System_error.StructuredValidation
         { field = Some "priority"; reason = "must be between 1 and 5" })
  in
  let sv_unnamed =
    Masc_error.System
      (Masc_error.System_error.StructuredValidation
         { field = None; reason = "invalid request" })
  in
  let su =
    Masc_error.System
      (Masc_error.System_error.StorageUnavailable
         { store = "backlog"; detail = "ENOSPC" })
  in
  check int "StructuredValidation code" 400 (Masc_error.code sv_named);
  check int "StructuredValidation unnamed code" 400 (Masc_error.code sv_unnamed);
  check int "StorageUnavailable code" 503 (Masc_error.code su);
  check bool "StructuredValidation not retryable" false (Masc_error.is_retryable sv_named);
  check bool "StorageUnavailable retryable" true (Masc_error.is_retryable su);
  check bool "StructuredValidation not task_not_found" false
    (Masc_error.is_task_not_found sv_named);
  check bool "StorageUnavailable not task_not_found" false
    (Masc_error.is_task_not_found su);
  check bool "StructuredValidation auth_error_code Unknown" true
    (Masc_error.auth_error_code_of_error sv_named = Masc_error.Auth_error_code.Unknown);
  check bool "StorageUnavailable auth_error_code Unknown" true
    (Masc_error.auth_error_code_of_error su = Masc_error.Auth_error_code.Unknown);
  check string "StructuredValidation named string"
    "[SystemError] Validation error (priority): must be between 1 and 5"
    (Masc_error.to_string sv_named);
  check string "StructuredValidation unnamed string"
    "[SystemError] Validation error: invalid request"
    (Masc_error.to_string sv_unnamed);
  check string "StorageUnavailable string"
    "[SystemError] Storage unavailable (backlog): ENOSPC"
    (Masc_error.to_string su)
;;

let test_workspace_task_create_inner_error_preservation () =
  let lock_err =
    Masc_domain.System
      (Masc_domain.System_error.LockContention { key = "backlog"; attempts = 50 })
  in
  let backlog_lock_err =
    Workspace_task_create.Backlog_read_failed
      (Workspace_task_create.Backlog_lock_failed lock_err)
  in
  let backlog_unreadable_err =
    Workspace_task_create.Backlog_read_failed
      (Workspace_task_create.Backlog_unreadable "corrupt json")
  in
  let backlog_uninit_err =
    Workspace_task_create.Backlog_read_failed
      Workspace_task_create.Workspace_not_initialized
  in
  let goal_lock_err = Workspace_task_create.Goal_lock_failed lock_err in
  let batch_backlog_lock_err =
    Workspace_task_create.Batch_backlog_read_failed
      (Workspace_task_create.Backlog_lock_failed lock_err)
  in
  let batch_backlog_unreadable_err =
    Workspace_task_create.Batch_backlog_read_failed
      (Workspace_task_create.Backlog_unreadable "corrupt json")
  in
  let batch_backlog_uninit_err =
    Workspace_task_create.Batch_backlog_read_failed
      Workspace_task_create.Workspace_not_initialized
  in
  let batch_goal_lock_err = Workspace_task_create.Batch_goal_lock_failed lock_err in
  (match backlog_lock_err with
   | Workspace_task_create.Backlog_read_failed
       (Workspace_task_create.Backlog_lock_failed
          (Masc_domain.System
             (Masc_domain.System_error.LockContention { key = "backlog"; attempts = 50 }))) ->
     ()
   | _ -> fail "Backlog_read_failed (Backlog_lock_failed _) must preserve typed inner Masc_domain.masc_error");
  (match goal_lock_err with
   | Workspace_task_create.Goal_lock_failed
       (Masc_domain.System
          (Masc_domain.System_error.LockContention { key = "backlog"; attempts = 50 })) ->
     ()
   | _ -> fail "Goal_lock_failed must preserve typed inner Masc_domain.masc_error");
  check string "add_task Backlog_read_failed Workspace_not_initialized string rendering"
    "Error: workspace is not initialized"
    (Workspace_task_create.add_task_error_to_string backlog_uninit_err);
  check string "add_task Backlog_read_failed Backlog_unreadable string rendering"
    "Error: corrupt json"
    (Workspace_task_create.add_task_error_to_string backlog_unreadable_err);
  check string "add_task Backlog_read_failed Backlog_lock_failed string rendering"
    ("Error: " ^ Masc_domain.masc_error_to_string lock_err)
    (Workspace_task_create.add_task_error_to_string backlog_lock_err);
  check string "add_task Goal_lock_failed string rendering"
    ("Goal store lock failed: " ^ Masc_domain.masc_error_to_string lock_err)
    (Workspace_task_create.add_task_error_to_string goal_lock_err);
  check string "batch Backlog_read_failed Backlog_unreadable string rendering"
    "Error adding batch tasks: corrupt json"
    (Workspace_task_create.batch_add_tasks_error_to_string batch_backlog_unreadable_err);
  check string "batch Backlog_read_failed Workspace_not_initialized string rendering"
    "Error adding batch tasks: workspace is not initialized"
    (Workspace_task_create.batch_add_tasks_error_to_string batch_backlog_uninit_err);
  check string "batch Backlog_read_failed Backlog_lock_failed string rendering"
    ("Error adding batch tasks: " ^ Masc_domain.masc_error_to_string lock_err)
    (Workspace_task_create.batch_add_tasks_error_to_string batch_backlog_lock_err);
  check string "batch Goal_lock_failed string rendering"
    ("Goal store lock failed: " ^ Masc_domain.masc_error_to_string lock_err)
    (Workspace_task_create.batch_add_tasks_error_to_string batch_goal_lock_err)
;;

let test_browser_goal_space_inner_error_preservation () =
  let doc_cause = Masc.Workspace.Json_doc_unparsable "unexpected EOF" in
  let lock_cause =
    Masc_domain.System
      (Masc_domain.System_error.LockContention
         { key = "browser_goal_spaces"; attempts = 50 })
  in
  let doc_err = Masc.Browser_goal_space.Doc_error doc_cause in
  let lock_err = Masc.Browser_goal_space.Lock_failed lock_cause in
  (match doc_err with
   | Masc.Browser_goal_space.Doc_error (Masc.Workspace.Json_doc_unparsable "unexpected EOF") -> ()
   | _ -> fail "Doc_error must preserve typed Workspace.json_doc_error");
  (match lock_err with
   | Masc.Browser_goal_space.Lock_failed
       (Masc_domain.System
          (Masc_domain.System_error.LockContention { key = "browser_goal_spaces"; attempts = 50 })) ->
     ()
   | _ -> fail "Lock_failed must preserve typed Masc_domain.masc_error");
  check string "Doc_error rendered via json_doc_error_to_string"
    (Masc.Workspace.json_doc_error_to_string doc_cause)
    (Masc.Browser_goal_space.error_message doc_err);
  check string "Lock_failed rendered via masc_error_to_string"
    (Masc_domain.masc_error_to_string lock_cause)
    (Masc.Browser_goal_space.error_message lock_err)
;;

let test_candle_status_inner_error_preservation () =
  let read_cause = Candle_ledger.Locked { path = "/synthetic/candle-ledger.jsonl" } in
  let update_cause =
    Candle_ledger.Read_failed
      (Candle_ledger.Row_rejected
         { path = "/synthetic/candle-ledger.jsonl"
         ; line_number = 4
         ; detail = "malformed row"
         })
  in
  let read_err = Candle_status.Ledger_read_failed read_cause in
  let update_err = Candle_status.Policy_update_failed update_cause in
  (match read_err with
   | Candle_status.Ledger_read_failed (Candle_ledger.Locked { path = "/synthetic/candle-ledger.jsonl" }) -> ()
   | _ -> fail "Ledger_read_failed must preserve typed Candle_ledger.read_error");
  (match update_err with
   | Candle_status.Policy_update_failed
       (Candle_ledger.Read_failed
          (Candle_ledger.Row_rejected { line_number = 4; detail = "malformed row"; _ })) ->
     ()
   | _ -> fail "Policy_update_failed must preserve typed Candle_ledger.update_error");
  check string "Ledger_read_failed rendered via read_error_to_string"
    (Candle_ledger.read_error_to_string read_cause)
    (Candle_status.error_to_string read_err);
  check string "Policy_update_failed rendered via update_error_to_string"
    (Candle_ledger.update_error_to_string Candle_status.error_to_string update_cause)
    (Candle_status.error_to_string update_err)
;;

let () =
  run "composable_errors"
    [ ( "json_decode_fields_typed"
      , [ test_case "parse_json_string and object_fields" `Quick
            test_typed_json_parse_and_object_fields
        ; test_case "typed field readers and validators" `Quick
            test_typed_json_field_readers
        ; test_case "decode_list index wrapping and string API compat" `Quick
            test_typed_json_decode_list_and_string_compat
        ] )
    ; ( "masc_error"
      , [ test_case "StructuredValidation and StorageUnavailable contracts" `Quick
            test_masc_error_structured_system_variants
        ] )
    ; ( "domain_wrappers"
      , [ test_case "Workspace_task_create preserves Masc_domain.masc_error" `Quick
            test_workspace_task_create_inner_error_preservation
        ; test_case "Browser_goal_space preserves json_doc_error and masc_error" `Quick
            test_browser_goal_space_inner_error_preservation
        ; test_case "Candle_status preserves Candle_ledger read/update errors" `Quick
            test_candle_status_inner_error_preservation
        ] )
    ]
