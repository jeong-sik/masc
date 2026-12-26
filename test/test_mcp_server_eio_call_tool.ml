module Types = Masc_domain

open Alcotest

let () = Mirage_crypto_rng_unix.use_default ()

(* [Masc.Keeper_tool_call_log.read_recent] answers [Error Index_unavailable]
   when the read index cannot be read (audit F397); here the rows are the
   subject, so that failure fails the case. *)
let tool_call_rows ?keeper_name ?n () =
  match Masc.Keeper_tool_call_log.read_recent ?keeper_name ?n () with
  | Ok rows -> rows
  | Error (Masc.Keeper_tool_call_log.Index_unavailable detail) -> Alcotest.fail detail

module U = Yojson.Safe.Util
let yojson = testable Yojson.Safe.pp Yojson.Safe.equal
let stateless_protocol =
  Mcp_transport_protocol.Stateless_protocol
    Mcp_transport_protocol.protocol_version_2026_07_28

let temp_dir () =
  let dir = Filename.temp_file "test_mcp_server_eio_call_tool_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with _ -> ()

let make_keeper_meta ?current_task_id name =
  let fields =
    [
      ("name", `String name);
      ("trace_id", `String ("trace-test-" ^ name));
    ]
    @
    (match current_task_id with
     | Some task_id -> [ ("current_task_id", `String task_id) ]
     | None -> [])
  in
  match Masc_test_deps.meta_of_json_fixture (`Assoc fields) with
  | Ok meta -> meta
  | Error err -> fail ("make_keeper_meta failed: " ^ err)

let empty_contract : Masc_domain.task_contract =
  {
    completion_contract = [];
    required_evidence = [];
    inspect_gate_evidence = [];
    verify_gate_evidence = [];
  }

let extract_json_from_text text =
  try
    let idx = String.index text '{' in
    Yojson.Safe.from_string (String.sub text idx (String.length text - idx))
  with Not_found ->
    failf "expected JSON payload in text: %s" text

let rec check_json_strings_valid_utf8 label = function
  | `String value ->
      check bool (label ^ " string is valid UTF-8") true
        (String.is_valid_utf_8 value)
  | `Assoc fields ->
      List.iter
        (fun (key, value) -> check_json_strings_valid_utf8 (label ^ "." ^ key) value)
        fields
  | `List values ->
      List.iteri
        (fun idx value ->
           check_json_strings_valid_utf8
             (Printf.sprintf "%s[%d]" label idx)
             value)
        values
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ -> ()

let with_call_tool_state f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Masc.Workspace.default_config base_path in
      ignore (Masc.Workspace.init config ~agent_name:(Some "projection-test"));
      let state = Masc.Mcp_server_eio.For_testing.create_state ~base_path () in
      f env sw state)
;;

let admit_call params =
  match Masc.Mcp_server_eio_call_request.decode (Some params) with
  | Ok request -> request
  | Error error ->
    fail
      ("test supplied invalid tools/call params: "
       ^ Masc.Mcp_server_eio_call_request.error_message error)
;;

let test_call_request_decodes_current_shape_once () =
  let module Call = Masc.Mcp_server_eio_call_request in
  let arguments = `Assoc [ "query", `String "status" ] in
  (match
     Call.decode
       (Some
          (`Assoc
            [ "name", `String "masc_status"; "arguments", arguments ]))
   with
   | Ok request ->
     check string "typed name" "masc_status" (Call.requested_name request);
     check yojson "typed arguments" arguments (Call.arguments request)
   | Error error -> fail (Call.error_message error));
  (match Call.decode (Some (`Assoc [ "name", `String "masc_status" ])) with
   | Ok request -> check yojson "absent arguments mean empty object" (`Assoc []) (Call.arguments request)
   | Error error -> fail (Call.error_message error))
;;

let test_call_request_rejects_noncanonical_shapes () =
  let module Call = Masc.Mcp_server_eio_call_request in
  let rejected expected params =
    match Call.decode params with
    | Error error -> check string expected expected (Call.error_message error)
    | Ok _ -> fail ("accepted invalid tools/call params: " ^ expected)
  in
  rejected "Missing params" None;
  rejected "Invalid params: expected object" (Some (`List []));
  rejected "Invalid params: name must be a string" (Some (`Assoc []));
  rejected
    "Invalid params: name must be a non-empty string"
    (Some (`Assoc [ "name", `String "  " ]));
  rejected
    "Invalid params: name must not contain surrounding whitespace"
    (Some (`Assoc [ "name", `String " masc_status" ]));
  rejected
    "Invalid params: arguments must be an object"
    (Some
       (`Assoc
         [ "name", `String "masc_status"; "arguments", `Null ]));
  rejected
    "Invalid params: duplicate name field"
    (Some
       (`Assoc
         [ "name", `String "masc_status"; "name", `String "masc_status" ]));
  rejected
    "Invalid params: duplicate arguments field"
    (Some
       (`Assoc
         [ "name", `String "masc_status"
         ; "arguments", `Assoc []
         ; "arguments", `Assoc []
         ]))
;;

let test_invalid_call_params_do_not_reach_dispatch_handler () =
  with_call_tool_state (fun env sw state ->
    let handler_calls = ref 0 in
    let handle_call_tool_eio
          ~sw:_
          ~clock:_
          ~profile:_
          ~protocol:_
          ?mcp_session_id:_
          ~bearer:_
          _state
          _id
          _request
      =
      incr handler_calls;
      `Assoc []
    in
    let request params =
      Mcp_request_body.Json
        (`Assoc
          [ "jsonrpc", `String "2.0"
          ; "id", `Int 1
          ; "method", `String "tools/call"
          ; "params", params
          ])
    in
    List.iter
      (fun params ->
         let response =
           Masc.Mcp_server_eio_protocol.handle_request ~sender:Masc_test_deps.operator_principal
             ~handle_call_tool_eio
             ~handle_read_resource_eio:(fun ~sender:_ _state _id _params -> `Assoc [])
             ~clock:(Eio.Stdenv.clock env)
             ~sw
             state
             (request params)
         in
         check
           int
           "wire error is Invalid_params"
           (Masc.Mcp_error_code.to_wire_code Masc.Mcp_error_code.Invalid_params)
           U.(response |> member "error" |> member "code" |> to_int))
      [ `Assoc [ "name", `String "masc_status"; "arguments", `Null ]
      ; `Assoc [ "name", `String " " ]
      ; `Assoc [ "name", `String "masc_status"; "name", `String "masc_status" ]
      ];
    check int "invalid calls never reach dispatch" 0 !handler_calls;
    let meta = `Assoc
      [ Mcp_transport_protocol.protocol_version_meta_key, `String "2026-07-28"
      ; Mcp_transport_protocol.client_capabilities_meta_key, `Assoc [] ] in
    List.iter
      (fun (key, value) ->
         let response =
           Masc.Mcp_server_eio_protocol.handle_request ~sender:Masc_test_deps.operator_principal
             ~handle_call_tool_eio
             ~handle_read_resource_eio:(fun ~sender:_ _state _id _params -> `Assoc [])
             ~clock:(Eio.Stdenv.clock env) ~sw state
             (request (`Assoc
                 [ "_meta", meta; "name", `String "masc_status"; key, value ]))
         in
         check int "unissued modern continuation rejected" (-32602)
           U.(response |> member "error" |> member "code" |> to_int);
         check int "continuation preserves ID" 1 U.(response |> member "id" |> to_int))
      [ "requestState", `String "opaque"; "inputResponses", `Assoc [] ];
    check int "modern continuations never reach dispatch" 0 !handler_calls;
    List.iter
      (fun (key, value) ->
         ignore (Masc.Mcp_server_eio_protocol.handle_request ~sender:Masc_test_deps.operator_principal
           ~handle_call_tool_eio
           ~handle_read_resource_eio:(fun ~sender:_ _state _id _params -> `Assoc [])
           ~clock:(Eio.Stdenv.clock env) ~sw state
           (request (`Assoc [ "name", `String "masc_status"; key, value ]))))
      [ "requestState", `String "legacy-extension"; "inputResponses", `Assoc [] ];
    check int "legacy extensions still reach dispatch" 2 !handler_calls)
;;

(* The injected call parks until [release] is called, so the test decides how
   long it takes. *)
let with_parked_call f =
  Masc_test_deps.with_file_owned_values
    [ Env_config_runtime.Transport.mcp_task_after_store_name, "0.01" ]
  @@ fun () ->
  with_call_tool_state (fun env sw state ->
    let clock = Eio.Stdenv.clock env in
    Eio.Time.with_timeout_exn clock 10. @@ fun () ->
    let released, set_released = Eio.Promise.create () in
    let calls = ref 0 in
    let handle_call_tool_eio ~sw:_ ~clock:_ ~profile:_ ~protocol:_ ?mcp_session_id:_
          ~bearer:_ _state id _request =
      incr calls;
      Eio.Promise.await released;
      Mcp_transport_protocol.make_response ~id
        (`Assoc [ "content", `List []; "isError", `Bool false ])
    in
    let rpc ?(sender = Masc_test_deps.operator_principal) ?(profile = Masc.Mcp_server_eio.Full)
          ?(extension = true) ?(elicitation = false) method_ fields =
      let capabilities =
        (if extension
         then [ "extensions", `Assoc [ Masc.Mcp_task_methods.extension_id, `Assoc [] ] ]
         else [])
        @ if elicitation then [ "elicitation", `Assoc [ "form", `Assoc [] ] ] else []
      in
      let meta =
        `Assoc
          [ Mcp_transport_protocol.protocol_version_meta_key, `String "2026-07-28"
          ; Mcp_transport_protocol.client_capabilities_meta_key, `Assoc capabilities ]
      in
      Masc.Mcp_server_eio_protocol.handle_request ~sender
        ~handle_call_tool_eio
        ~handle_read_resource_eio:(fun ~sender:_ _state _id _params -> `Assoc [])
        ~clock ~sw ~profile state
        (Mcp_request_body.Json
           (`Assoc
             [ "jsonrpc", `String "2.0"; "id", `Int 1; "method", `String method_
             ; "params", `Assoc (("_meta", meta) :: fields) ]))
    in
    f ~clock ~sw ~calls ~release:(fun () -> Eio.Promise.resolve set_released ()) ~rpc)
;;

let result_field name response = U.(response |> member "result" |> member name)

let rec poll_until_done ~clock ~get task_id =
  let task = get task_id in
  if result_field "status" task = `String "working"
  then (
    Eio.Time.sleep clock 0.005;
    poll_until_done ~clock ~get task_id)
  else task
;;

let test_a_slow_call_gets_a_task_id () =
  with_parked_call (fun ~clock ~sw:_ ~calls ~release ~rpc ->
    let get task_id = rpc "tasks/get" [ "taskId", task_id ] in
    let handed = rpc "tools/call" [ "name", `String "masc_status" ] in
    check yojson "the answer is a task" (`String "task") (result_field "resultType" handed);
    let task_id = result_field "taskId" handed in
    check yojson "still working" (`String "working") (result_field "status" (get task_id));
    release ();
    let task = poll_until_done ~clock ~get task_id in
    check yojson "completed" (`String "completed") (result_field "status" task);
    check yojson "with the call's result" (`Bool false)
      (U.member "isError" (result_field "result" task));
    check int "ran once" 1 !calls)
;;

let test_a_confirmed_call_gets_its_task_id_after_the_answer () =
  with_parked_call (fun ~clock ~sw:_ ~calls ~release ~rpc ->
    let delete extra =
      rpc ~elicitation:true "tools/call"
        ([ "name", `String "masc_board_delete"
         ; "arguments", `Assoc [ "post_id", `String "p-none" ] ]
         @ extra)
    in
    let ask_then_answer action =
      let asked = delete [] in
      check yojson "asks first" (`String "input_required") (result_field "resultType" asked);
      check yojson "no task while asking" `Null (result_field "taskId" asked);
      match result_field "inputRequests" asked with
      | `Assoc [ (key, _) ] ->
        delete
          [ "requestState", result_field "requestState" asked
          ; "inputResponses", `Assoc [ key, `Assoc [ "action", `String action ] ] ]
      | other -> failf "expected one question, got %s" (Yojson.Safe.to_string other)
    in
    let declined = ask_then_answer "decline" in
    check yojson "a refusal is a plain result" (`String "complete")
      (result_field "resultType" declined);
    check int "and nothing ran" 0 !calls;
    let accepted = ask_then_answer "accept" in
    check yojson "the accepted call is a task" (`String "task")
      (result_field "resultType" accepted);
    release ();
    let get task_id = rpc "tasks/get" [ "taskId", task_id ] in
    check yojson "and completes" (`String "completed")
      (result_field "status" (poll_until_done ~clock ~get (result_field "taskId" accepted)));
    check int "ran once" 1 !calls)
;;

let test_another_credential_cannot_answer_the_question () =
  with_parked_call (fun ~clock:_ ~sw:_ ~calls ~release ~rpc ->
    release ();
    let sender binding_id =
      Masc_test_deps.gate_principal ~role:Masc_domain.Admin ~binding_id "test-operator"
    in
    let delete binding_id extra =
      rpc ~sender:(sender binding_id) ~extension:false ~elicitation:true "tools/call"
        ([ "name", `String "masc_board_delete"
         ; "arguments", `Assoc [ "post_id", `String "p-none" ] ]
         @ extra)
    in
    let asked = delete "asked" [] in
    let accept =
      match result_field "inputRequests" asked with
      | `Assoc [ (key, _) ] ->
        [ "requestState", result_field "requestState" asked
        ; "inputResponses", `Assoc [ key, `Assoc [ "action", `String "accept" ] ] ]
      | other -> failf "expected one question, got %s" (Yojson.Safe.to_string other)
    in
    check yojson "the account's other credential is refused" (`Bool true)
      (result_field "isError" (delete "other" accept));
    check int "and nothing ran" 0 !calls;
    check yojson "the question still waits for the credential it was asked of" (`Bool false)
      (result_field "isError" (delete "asked" accept));
    check int "whose answer runs the call once" 1 !calls;
    let repeated = delete "asked" accept in
    check yojson "the same answer again is refused" (`Bool true)
      (result_field "isError" repeated);
    check bool "and does not deny that the call ran" true
      (String_util.contains_substring (Yojson.Safe.to_string repeated) "may already have run");
    check int "nor runs it again" 1 !calls)
;;

let test_only_a_permitted_caller_is_asked_to_confirm () =
  with_parked_call (fun ~clock:_ ~sw:_ ~calls ~release:_ ~rpc ->
    let worker = Masc_test_deps.gate_principal "test-worker" in
    let admin_pat =
      Masc_test_deps.gate_principal ~role:Masc_domain.Admin
        ~pat_binding:
          (Authz_types.Pat_binding.Pat
             { Authz_types.Pat_scope.scope = Authz_types.Delegate_policy.neutral_direct
             ; expires_at = None
             })
        "test-pat"
    in
    let post = [ "post_id", `String "p-none" ] in
    let board = [ "sub_board_id", `String "sb-none" ] in
    let sweep = [ "dry_run", `Bool false ] in
    let keeper = [ "name", `String "none" ] in
    List.iter
      (fun (label, sender, name, arguments, permitted) ->
         let label = label ^ ", " ^ name in
         let response =
           rpc ~sender ~elicitation:true "tools/call"
             [ "name", `String name; "arguments", `Assoc arguments ]
         in
         if permitted
         then
           check yojson (label ^ " is asked") (`String "input_required")
             (result_field "resultType" response)
         else (
           check yojson (label ^ " is not asked") (`String "complete")
             (result_field "resultType" response);
           check yojson (label ^ " is refused") (`Bool true) (result_field "isError" response);
           check yojson (label ^ " learns why") (`String "insufficient_role")
             (U.member "auth_error_code" (result_field "structuredContent" response))))
      [ "worker", worker, "masc_board_delete", post, false
      ; "worker", worker, "masc_board_cleanup", sweep, false
      ; "worker", worker, "masc_keeper_clear", keeper, false
      ; "worker", worker, "masc_board_sub_board_delete", board, true
      ; "admin's PAT", admin_pat, "masc_board_delete", post, false
      ; "admin", Masc_test_deps.operator_principal, "masc_board_delete", post, true
      ; "admin", Masc_test_deps.operator_principal, "masc_board_cleanup", sweep, true
      ; "admin", Masc_test_deps.operator_principal, "masc_keeper_clear", keeper, true
      ; "admin", Masc_test_deps.operator_principal, "masc_board_sub_board_delete", board, true
      ];
    check int "and nothing ran" 0 !calls)
;;

let test_a_client_that_cannot_poll_waits_for_the_result () =
  List.iter
    (fun (label, profile, extension, name) ->
      with_parked_call (fun ~clock ~sw ~calls ~release ~rpc ->
        let answered =
          Eio.Fiber.fork_promise ~sw (fun () ->
            rpc ~profile ~extension "tools/call" [ "name", `String name ])
        in
        Eio.Time.sleep clock 0.1;
        check bool (label ^ ": no answer yet") false (Eio.Promise.is_resolved answered);
        release ();
        let response = Eio.Promise.await_exn answered in
        check yojson (label ^ ": the result itself") (`String "complete")
          (result_field "resultType" response);
        check yojson (label ^ ": no task id") `Null (result_field "taskId" response);
        check int (label ^ ": ran once") 1 !calls))
    [ "extension not declared", Masc.Mcp_server_eio.Full, false, "masc_status"
    ; "the seat cannot poll", Masc.Mcp_server_eio.Seat, true, "masc_play_room"
    ]
;;

let call_with_result ?mcp_session_id ?observe_invocation ?protocol ?wire_result ~env ~sw state result =
  Masc.Mcp_server_eio_call_tool.handle_call_tool_eio
    ~execute_tool_eio:
      (fun
        ~sw:_
        ~clock:_
        ~workspace_scope:_
        ?profile:_
        ?mcp_session_id:_
        ?invocation_ref
        ~bearer:_
        ?on_caller_resolved:_
        _state
        ~name:_
        ~arguments:_ ->
        Option.iter (fun observe -> observe invocation_ref) observe_invocation;
        result)
    ~maybe_emit_resource_notifications:(fun ~success:_ ~tool_name:_ -> ())
    ~broadcast_tools_list_changed:(fun () -> ()) ?protocol ?wire_result
    ~bearer:Masc_test_deps.operator_principal ~sw
    ~clock:(Eio.Stdenv.clock env)
    ?mcp_session_id
    state
    (`Int 1)
    (admit_call
       (`Assoc
         [ "name", `String "masc_status"
         ; "arguments", `Assoc [ "_agent_name", `String "projection-test" ]
         ]))
;;

let test_threads_exact_mcp_invocation_identity () =
  with_call_tool_state (fun env sw state ->
    let observed = ref None in
    let result =
      Tool_result.make_ok
        ~tool_name:"masc_status"
        ~start_time:(Tool_timing.start ())
        ~data:(`String "ok")
        ()
    in
    ignore
      (call_with_result
         ~mcp_session_id:"typed-session"
         ~observe_invocation:(fun invocation -> observed := invocation)
         ~env ~sw state result);
    let request_id =
      Mcp_transport_protocol.request_id_of_yojson (`Int 1) |> Result.get_ok
    in
    let expected =
      Tool_invocation_ref.external_mcp
        ~request_id
        ~session_id:"typed-session"
      |> Result.get_ok
    in
    match !observed with
    | Some actual ->
      check bool "exact invocation identity" true
        (Tool_invocation_ref.equal expected actual)
    | None -> fail "execute callback did not receive invocation identity")

let result_fields response = response |> U.member "result"
(* The envelope and the call's telemetry both sit under this server's own
   [_meta] key: [CallToolResult] defines no member for either. *)
let call_meta response =
  result_fields response
  |> U.member "_meta"
  |> U.member Masc.Mcp_server.tool_call_meta_key

let result_envelope response = call_meta response |> U.member "envelope"

let has_field key = function
  | `Assoc fields -> List.mem_assoc key fields
  | _ -> false
;;

let test_free_form_failure_text_does_not_control_response () =
  with_call_tool_state (fun env sw state ->
    List.iter
      (fun message ->
         let producer_data = `Assoc [ "producer", `String "typed" ] in
         let result =
           Tool_result.make_err
             ~tool_name:"masc_status"
             ~class_:Tool_result.Runtime_failure
             ~start_time:(Tool_timing.start ())
             ~data:producer_data
             message
         in
         let response = call_with_result ~env ~sw state result in
         let envelope = result_envelope response in
         check string "generic error status" "error"
           (envelope |> U.member "status" |> U.to_string);
         check string "producer message is unchanged" message
           (envelope |> U.member "summary" |> U.to_string);
         check yojson "typed producer data is structured content" producer_data
           (result_fields response |> U.member "structuredContent");
         check bool "required_follow_up is not fabricated" false
           (has_field "required_follow_up" envelope);
         check bool "quality is not fabricated" false (has_field "quality" envelope);
         check bool "telemetry trace is outside model envelope" false
           (has_field "trace_id" envelope);
         check string "typed failure class is telemetry metadata" "runtime_failure"
           (call_meta response |> U.member "failure_class" |> U.to_string);
         check string "model text is producer text only" message
           (result_fields response
            |> U.member "content"
            |> U.to_list
            |> List.hd
            |> U.member "text"
            |> U.to_string))
      [ "input required: this is only prose"
      ; "authentication required: this is only prose"
      ; "operation timed out: this is only prose"
      ])
;;

let test_typed_outcome_alone_controls_projection () =
  with_call_tool_state (fun env sw state ->
    let success =
      Tool_result.make_ok
        ~tool_name:"masc_status"
        ~start_time:(Tool_timing.start ())
        ~data:(`String "authentication required and timed out")
        ()
    in
    let success_response = call_with_result ~env ~sw state success in
    check string "success remains ok despite prose" "ok"
      (result_envelope success_response |> U.member "status" |> U.to_string);
    check bool "success has no failure metadata" false
      (has_field "failure_class" (call_meta success_response));
    let json_looking_text = {|{"producer":"text-only"}|} in
    let text_success =
      Tool_result.ok
        ~tool_name:"masc_status"
        ~start_time:(Tool_timing.start ())
        json_looking_text
    in
    let text_response = call_with_result ~protocol:stateless_protocol ~env ~sw state text_success in
    check yojson "modern text is also valid structured JSON"
      (`String json_looking_text)
      (result_fields text_response |> U.member "structuredContent");
    check string "JSON-looking text is unchanged" json_looking_text
      (result_fields text_response
       |> U.member "content"
       |> U.to_list
       |> List.hd
       |> U.member "text"
       |> U.to_string);
    let list_success =
      Tool_result.make_ok
        ~tool_name:"masc_status"
        ~start_time:(Tool_timing.start ())
        ~data:(`List [ `String "producer-item" ])
        ()
    in
    let list_response = call_with_result ~protocol:stateless_protocol ~env ~sw state list_success in
    check yojson "list data remains structured content"
      (`List [ `String "producer-item" ])
      (result_fields list_response |> U.member "structuredContent");
    let transient =
      Tool_result.make_err
        ~tool_name:"masc_status"
        ~class_:Tool_result.Dependency_unavailable
        ~start_time:(Tool_timing.start ())
        "ordinary producer failure"
    in
    let transient_response = call_with_result ~env ~sw state transient in
    check string "typed transient class is preserved" "dependency_unavailable"
      (call_meta transient_response |> U.member "failure_class" |> U.to_string))
;;

let test_explicit_json_values_keep_structured_content () =
  with_call_tool_state (fun env sw state ->
    let values =
      [ `Assoc [ "kind", `String "object" ]
      ; `List [ `String "array" ]
      ; `String "explicit string"
      ; `Bool true
      ; `Int 7
      ; `Float 1.25
      ; `Null
      ]
    in
    List.iteri
      (fun index data ->
        let result =
          Tool_result.make_ok
            ~tool_name:"masc_status"
            ~start_time:(Tool_timing.start ())
            ~data
            ()
        in
        let response = call_with_result ~protocol:stateless_protocol ~env ~sw state result in
        check yojson
          (Printf.sprintf "explicit JSON value %d stays structured" index)
          data
          (result_fields response |> U.member "structuredContent"))
      values;
    let without_data =
      Tool_result.make_ok
        ~tool_name:"masc_status"
        ~start_time:(Tool_timing.start ())
        ()
    in
    let response = call_with_result ~protocol:stateless_protocol ~env ~sw state without_data in
    check bool "modern null data has explicit structured content" true
      (has_field "structuredContent" (result_fields response));
    check yojson "modern null data stays null" `Null
      (result_fields response |> U.member "structuredContent"))
;;

let test_modern_failure_text_and_explicit_data_stay_structured () =
  with_call_tool_state (fun env sw state ->
    let message = "the failure text is also explicit JSON" in
    let explicit =
      Tool_result.make_err
        ~tool_name:"masc_status"
        ~class_:Tool_result.Workflow_rejection
        ~start_time:(Tool_timing.start ())
        ~data:(`String message)
        message
    in
    let explicit_response = call_with_result ~protocol:stateless_protocol ~env ~sw state explicit in
    check yojson "explicit failure string stays structured" (`String message)
      (result_fields explicit_response |> U.member "structuredContent");
    let message_only =
      Tool_result.error
        ~failure_class:Tool_result.Workflow_rejection
        ~tool_name:"masc_status"
        ~start_time:(Tool_timing.start ())
        message
    in
    let message_response = call_with_result ~protocol:stateless_protocol ~env ~sw state message_only in
    check bool "modern failure message has structured content" true
      (has_field "structuredContent" (result_fields message_response));
    check yojson "modern failure message stays structured" (`String message)
      (result_fields message_response |> U.member "structuredContent"))
;;

let test_direct_default_keeps_legacy_projection () =
  with_call_tool_state (fun env sw state ->
    let result =
      Tool_result.make_ok
        ~tool_name:"masc_status"
        ~start_time:(Tool_timing.start ())
        ~data:(`List [ `String "legacy" ])
        ()
    in
    let response = call_with_result ~env ~sw state result in
    check bool "direct default keeps legacy array omission" false
      (has_field "structuredContent" (result_fields response)))
;;

let test_addon_null_projection_follows_protocol () =
  with_call_tool_state (fun env sw state ->
    let addon_result : Mcp_protocol.Mcp_types.tool_result =
      { content = []
      ; is_error = Some false
      ; structured_content = Some `Null
      ; _meta = None
      }
    in
    let result =
      Tool_result.make_ok ~tool_name:"masc_status" ~start_time:(Tool_timing.start ()) ()
    in
    let call ?protocol wire =
      call_with_result ?protocol ~wire_result:(fun () -> Some wire) ~env ~sw state result
    in
    let modern = call ~protocol:stateless_protocol addon_result in
    check bool "modern add-on null is present" true
      (has_field "structuredContent" (result_fields modern));
    check yojson "modern add-on null is preserved" `Null
      (result_fields modern |> U.member "structuredContent");
    let legacy = call addon_result in
    check bool "legacy add-on null remains omitted" false
      (has_field "structuredContent" (result_fields legacy));
    let legacy_array =
      call { addon_result with structured_content = Some (`List [ `Int 1 ]) }
    in
    check yojson "legacy add-on arrays remain unchanged" (`List [ `Int 1 ])
      (result_fields legacy_array |> U.member "structuredContent"))
;;

let test_admitted_protocol_selects_structured_content () =
  with_call_tool_state (fun env sw state ->
    let handle_call_tool_eio ~sw ~clock ~profile ~protocol ?mcp_session_id ~bearer state id call =
      Masc.Mcp_server_eio_call_tool.handle_call_tool_eio
        ~execute_tool_eio:
          (fun
            ~sw:_
            ~clock:_
            ~workspace_scope:_
            ?profile:_
            ?mcp_session_id:_
            ?invocation_ref:_
            ~bearer:_
            ?on_caller_resolved:_
            _state
            ~name
            ~arguments:_ ->
          Tool_result.make_ok
            ~tool_name:name
            ~start_time:(Tool_timing.start ())
            ~data:(`List [ `String "row" ])
            ())
        ~maybe_emit_resource_notifications:(fun ~success:_ ~tool_name:_ -> ())
        ~broadcast_tools_list_changed:(fun () -> ())
        ~protocol
        ~sw
        ~clock
        ~profile
        ?mcp_session_id
        ~bearer
        state
        id
        call
    in
    let call ?meta id =
      let params =
        `Assoc
          ([ "name", `String "masc_status"; "arguments", `Assoc [] ]
           @ match meta with
             | None -> []
             | Some value -> [ "_meta", value ])
      in
      Masc.Mcp_server_eio_protocol.handle_request
        ~sender:Masc_test_deps.operator_principal
        ~handle_call_tool_eio
        ~handle_read_resource_eio:(fun ~sender:_ _state _id _params -> `Assoc [])
        ~clock:(Eio.Stdenv.clock env)
        ~sw
        state
        (Mcp_request_body.Json
           (`Assoc
             [ "jsonrpc", `String "2.0"
             ; "id", `Int id
             ; "method", `String "tools/call"
             ; "params", params
             ]))
    in
    let modern_meta =
      `Assoc
        [ Mcp_transport_protocol.protocol_version_meta_key, `String "2026-07-28"
        ; Mcp_transport_protocol.client_capabilities_meta_key, `Assoc []
        ]
    in
    let modern = call ~meta:modern_meta 1 in
    check yojson "stateless request preserves an array"
      (`List [ `String "row" ])
      (result_fields modern |> U.member "structuredContent");
    let legacy = call 2 in
    check bool "legacy request keeps object-only projection" false
      (has_field "structuredContent" (result_fields legacy)))
;;

let test_handle_call_executes_transient_failure_once () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Masc.Workspace.default_config base_path in
      ignore (Masc.Workspace.init config ~agent_name:(Some "single-call-test"));
      let state = Masc.Mcp_server_eio.For_testing.create_state ~base_path () in
      let calls = ref 0 in
      let response =
        Masc.Mcp_server_eio_call_tool.handle_call_tool_eio
          ~execute_tool_eio:
            (fun
              ~sw:_
              ~clock:_
              ~workspace_scope:_
              ?profile:_
              ?mcp_session_id:_
              ?invocation_ref:_
              ~bearer:_
              ?on_caller_resolved:_
              _state
              ~name
              ~arguments:_
            ->
              incr calls;
              Tool_result.make_err
                ~tool_name:name
                ~class_:Tool_result.Dependency_unavailable
                ~start_time:(Tool_timing.start ())
                "transient failure")
          ~maybe_emit_resource_notifications:(fun ~success:_ ~tool_name:_ -> ())
          ~broadcast_tools_list_changed:(fun () -> ()) ~bearer:Masc_test_deps.operator_principal
          ~sw
          ~clock:(Eio.Stdenv.clock env)
          state
          (`Int 1)
          (admit_call
             (`Assoc
               [ "name", `String "masc_status"
               ; "arguments", `Assoc [ "_agent_name", `String "single-call-test" ]
               ]))
      in
      check int "transient tool invoked once" 1 !calls;
      check int
        "response records one attempt"
        1
        (call_meta response |> U.member "attempts" |> U.to_int))

let test_call_captures_admission_scope_across_workspace_switch () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let root = temp_dir () in
  let destination_workspace = Filename.concat root "destination-workspace" in
  Unix.mkdir destination_workspace 0o755;
  Fun.protect
    ~finally:(fun () -> cleanup_dir root)
    (fun () ->
      let source_config = Masc.Workspace.default_config root in
      let destination_config =
        { source_config with workspace_path = destination_workspace }
      in
      ignore
        (Masc.Workspace.init
           source_config
           ~agent_name:(Some "scope-admission-test"));
      let state =
        Masc.Mcp_server_eio.For_testing.create_state ~base_path:root ()
      in
      let admission_scope = Masc.Mcp_server.workspace_scope state in
      let executed_scope = ref None in
      let response =
        Masc.Mcp_server_eio_call_tool.handle_call_tool_eio
          ~execute_tool_eio:
            (fun
              ~sw:_
              ~clock:_
              ~workspace_scope
              ?profile:_
              ?mcp_session_id:_
              ?invocation_ref:_
              ~bearer:_
              ?on_caller_resolved:_
              callback_state
              ~name
              ~arguments:_
            ->
              executed_scope := Some workspace_scope;
              (match
                 Masc.Mcp_server.set_workspace_config
                   callback_state
                   destination_config
               with
               | Ok () -> ()
               | Error error ->
                 fail
                   (Masc.Mcp_server.workspace_switch_error_to_string error));
              Tool_result.make_ok
                ~tool_name:name
                ~start_time:(Tool_timing.start ())
                ~data:(`String "workspace switched")
                ())
          ~maybe_emit_resource_notifications:(fun ~success:_ ~tool_name:_ -> ())
          ~broadcast_tools_list_changed:(fun () -> ()) ~bearer:Masc_test_deps.operator_principal
          ~sw
          ~clock:(Eio.Stdenv.clock env)
          state
          (`Int 41)
          (admit_call
             (`Assoc
               [ "name", `String "masc_status"
               ; ( "arguments"
                 , `Assoc [ "_agent_name", `String "scope-admission-test" ] )
               ]))
      in
      check string "tool call succeeds" "ok"
        (result_envelope response |> U.member "status" |> U.to_string);
      let callback_scope =
        match !executed_scope with
        | Some scope -> scope
        | None -> fail "execute callback did not receive workspace scope"
      in
      check bool "execute receives exact admission scope object" true
        (callback_scope == admission_scope);
      check string "server process root stays fixed"
        source_config.base_path
        (Masc.Mcp_server.workspace_config state).base_path;
      check string "server current workspace projection moved"
        destination_workspace
        (Masc.Mcp_server.workspace_config state).workspace_path)
;;

(* Every signed-in reader of the activity feed is given the row of a call,
   whoever the call was meant for. *)
let test_the_activity_row_of_a_call_has_none_of_its_words () =
  with_call_tool_state (fun env sw state ->
    let words = "meant for one Keeper" in
    let call request_id ~task_id =
      ignore
        (Masc.Mcp_server_eio_call_tool.handle_call_tool_eio
           ~execute_tool_eio:
             (fun
               ~sw:_
               ~clock:_
               ~workspace_scope:_
               ?profile:_
               ?mcp_session_id:_
               ?invocation_ref:_
               ~bearer:_
               ?on_caller_resolved:_
               _state
               ~name
               ~arguments:_ ->
               Tool_result.make_err
                 ~tool_name:name
                 ~class_:Tool_result.Dependency_unavailable
                 ~start_time:(Tool_timing.start ())
                 ("not delivered: " ^ words))
           ~maybe_emit_resource_notifications:(fun ~success:_ ~tool_name:_ -> ())
           ~broadcast_tools_list_changed:(fun () -> ())
           ~bearer:Masc_test_deps.operator_principal
           ~sw
           ~clock:(Eio.Stdenv.clock env)
           state
           (`Int request_id)
           (admit_call
              (`Assoc
                [ "name", `String "masc_keeper_msg"
                ; ( "arguments"
                  , `Assoc
                      [ "message", `String words
                      ; "title", `String words
                      ; "cmd", `String words
                      ; "path", `String words
                      ; "task_id", `String task_id
                      ] )
                ]))
         : Yojson.Safe.t)
    in
    call 1 ~task_id:"task-007";
    call 2 ~task_id:words;
    let called = Activity_event_kind.(to_string (Tool_execution External_tool_called)) in
    let rows =
      match Public_activity_window.read (Masc.Mcp_server.workspace_config state) with
      | Ok window ->
        List.filter
          (fun (row : Activity_graph.event) -> String.equal row.kind called)
          window.events
      | Error error -> fail (Dated_jsonl.read_error_to_string error)
    in
    check
      (list (triple string bool (option string)))
      "each call is shown with its tool, its outcome and its task"
      [ "masc_keeper_msg", false, Some "task-007"; "masc_keeper_msg", false, None ]
      (List.map
         (fun (row : Activity_graph.event) ->
            ( U.(row.payload |> member "tool_name" |> to_string)
            , U.(row.payload |> member "success" |> to_bool)
            , U.(row.payload |> member "task_id" |> to_string_option) ))
         rows);
    List.iter
      (fun row ->
         check bool "and with none of its words" false
           (String_util.contains_substring
              (Yojson.Safe.to_string (Activity_graph.event_to_yojson row))
              words))
      rows)
;;

let test_failure_observation_uses_typed_failed_payload () =
  let failed : Tool_result.result =
    Tool_result.Failed
      { effect_disposition = Tool_result.Effect_outcome_unknown
      ; class_ = Tool_result.Policy_rejection
      ; message = "operator denied"
      ; data_source = Tool_result.Explicit_data `Null
      ; metadata = None
      ; tool_name = "restricted-tool"
      ; duration_ms = 0.0
      }
  in
  let completed : Tool_result.result =
    Tool_result.Completed
      { retained_artifacts = []; content_blocks = None; data = `Null
      ; metadata = None
      ; tool_name = "completed-tool"
      ; duration_ms = 0.0
      }
  in
  check
    (option (pair (testable Tool_result.pp_tool_failure_class ( = )) string))
    "failed payload is the sole class/detail source"
    (Some (Tool_result.Policy_rejection, "duration_ms=42|detail=operator denied"))
    (Masc.Mcp_server_eio_call_tool.For_testing.failure_observation
       ~duration_ms:42 failed);
  check
    (option (pair (testable Tool_result.pp_tool_failure_class ( = )) string))
    "completed result has no failure observation"
    None
    (Masc.Mcp_server_eio_call_tool.For_testing.failure_observation
       ~duration_ms:42 completed)

let test_records_mcp_server_operation_duration_metric () =
  let context =
    { Otel_dispatch_hook.jsonrpc_request_id = Some "metric-request-otel"
    ; mcp_session_id = Some "metric-session-otel"
    ; mcp_protocol_version = Some "2025-06-18"
    ; transport =
        Some
          (Otel_dispatch_hook.http_transport_context ~protocol_version:"2")
    }
  in
  let result : Tool_result.result =
    Tool_result.Completed
      { retained_artifacts = []; content_blocks = None; Tool_result.data = `String "ok"
      ; metadata = None
      ; tool_name = "get-weather"
      ; duration_ms = 123.0
      }
  in
  let labels =
    [ Otel_genai.Mcp_attr_key.mcp_method_name
    , Otel_genai.Mcp_value.tools_call_method
    ; Otel_genai.Attr_key.gen_ai_operation_name, "execute_tool"
    ; Otel_genai.Attr_key.gen_ai_tool_name, "get-weather"
    ; Otel_genai.Mcp_attr_key.mcp_protocol_version, "2025-06-18"
    ; Otel_genai.Mcp_attr_key.network_protocol_name, "http"
    ; Otel_genai.Mcp_attr_key.network_protocol_version, "2"
    ; Otel_genai.Mcp_attr_key.network_transport, "tcp"
    ]
  in
  let metric_name = Otel_genai.Mcp_metric_name.server_operation_duration in
  let before_value =
    Masc.Otel_metric_store.metric_value_or_zero metric_name ~labels ()
  in
  let before_count =
    Masc.Otel_metric_store.metric_value_or_zero (metric_name ^ "_count") ~labels ()
  in
  Eio_main.run (fun _env ->
    Otel_dispatch_hook.with_request_context context (fun () ->
      Masc.Mcp_server_eio_call_tool.For_testing.record_mcp_server_operation_duration
        result
        ~duration_ms:250));
  check (float 0.0001) "duration seconds delta" 0.250
    (Masc.Otel_metric_store.metric_value_or_zero metric_name ~labels ()
     -. before_value);
  check (float 0.0001) "duration count delta" 1.0
    (Masc.Otel_metric_store.metric_value_or_zero (metric_name ^ "_count") ~labels ()
     -. before_count)

(* Per-caller wrapper timeout was removed on 2026-06-08 (PR cleanup,
   spirit: "tool 자체가 알아서 타임아웃으로 튕기든 해야지 그걸 왜 되나 안
   되나 우리가 관찰하고 있나?").  The previous test_block asserted caller
   timeout policy (default/board-write/min-max clamps) — that domain is
   gone, so the tests are deleted rather than rewritten to assert "no
   timeout".  The tool itself owns hang protection. *)

let test_runtime_mcp_keeper_log_context_uses_keeper_trace_and_current_turn () =
  let base_path = temp_dir () in
  let keeper_name = "alpha-context" in
  let meta =
    make_keeper_meta
      ~current_task_id:"task-123"
      keeper_name
  in
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_registry.For_testing.unregister ~base_path keeper_name;
      cleanup_dir base_path)
    (fun () ->
      ignore
        (Masc.Keeper_registry.register_offline ~base_path keeper_name meta);
      Masc.Keeper_registry.mark_turn_started ~turn_id:1 ~observation_token:(Masc.Keeper_turn_observation_token.fresh ()) ~base_path
        ~wake:Masc.Keeper_registry.Proactive_tick keeper_name;
      let entry =
        match Masc.Keeper_registry.get ~base_path keeper_name with
        | Some entry -> entry
        | None -> fail "expected registered keeper entry"
      in
      let ctx =
        Masc.Mcp_server_eio_call_tool.runtime_mcp_keeper_log_context_of_entry
          ~mcp_session_id:"mcp-session-1"
          entry
          ~arguments:(`Assoc [ ("session_id", `String "session-explicit") ])
      in
      check (option string) "trace_id"
        (Some ("trace-test-" ^ keeper_name))
        ctx.trace_id;
      check (option string) "agent_name"
        (Some keeper_name)
        ctx.agent_name;
      check (option string) "session_id"
        (Some "session-explicit")
        ctx.session_id;
      check (option int) "turn" (Some 1) ctx.turn;
      check (option int) "keeper_turn_id" (Some 1) ctx.keeper_turn_id;
      check (option string) "task_id" (Some "task-123") ctx.task_id;
      check bool "model populated" true (String.trim ctx.model <> "");
      check bool "sandbox profile present" true (Option.is_some ctx.sandbox_profile);
      check bool "sandbox root present" true (Option.is_some ctx.sandbox_root);
      check bool "sandbox roots present" true (Option.is_some ctx.sandbox_roots);
      check bool "network mode present" true (Option.is_some ctx.network_mode))

(* The log of a tool call names the Runtime its Keeper runs on. A person's
   Keeper has none before its owner assigns one, and never the operator's
   default. *)
let test_runtime_mcp_keeper_log_context_names_only_an_assigned_runtime () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  let keeper_name = "persons-keeper" in
  let loaded_before = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore loaded_before;
      Masc.Keeper_registry.For_testing.unregister ~base_path keeper_name;
      cleanup_dir base_path)
    (fun () ->
      let config_path = Filename.concat base_path "runtime.toml" in
      Fs_compat.save_file config_path
        {|[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test_model" }]

[runtime.services.test_provider.models.test_model]
max-context = 8192
tools-support = true
streaming = true
|};
      (match Runtime.init_default ~config_path with
       | Ok () -> ()
       | Error detail -> fail detail);
      Masc_test_rbac_fixture.with_fixture
      @@ fun (people : Masc_test_rbac_fixture.t) ->
      let owner = people.worker_user_id and keeper_id = keeper_name in
      Masc_test_rbac_fixture.create_person_keeper people ~owner ~keeper_id
        ~engine_name:keeper_name;
      let entry =
        Masc.Keeper_registry.register_offline ~base_path keeper_name
          (make_keeper_meta keeper_name)
      in
      let runtime_profile () =
        (Masc.Mcp_server_eio_call_tool.runtime_mcp_keeper_log_context_of_entry entry
           ~arguments:(`Assoc []))
          .runtime_profile
      in
      check (option string) "no Runtime before the assignment" None (runtime_profile ());
      let runtime_id = "account-person.claude-sonnet-5" in
      Masc_test_rbac_fixture.assign_runtime people ~owner ~keeper_id ~runtime_id;
      check (option string) "the Runtime its owner gave" (Some runtime_id)
        (runtime_profile ()))

let test_runtime_mcp_keeper_log_context_loads_current_task_contract () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  let keeper_name = "alpha-task-contract" in
  let config = Masc.Workspace.default_config base_path in
  ignore (Masc.Workspace.init config ~agent_name:(Some keeper_name));
  let contract = empty_contract in
  ignore
    (Masc_test_deps.add_task
       ~contract
       config
       ~title:"Needs execution tools"
       ~priority:1
       ~description:"exercise runtime MCP tool logging");
  let meta =
    make_keeper_meta
      ~current_task_id:"task-001"
      keeper_name
  in
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_registry.For_testing.unregister ~base_path keeper_name;
      cleanup_dir base_path)
    (fun () ->
      ignore
        (Masc.Keeper_registry.register_offline ~base_path keeper_name meta);
      let entry =
        match Masc.Keeper_registry.get ~base_path keeper_name with
        | Some entry -> entry
        | None -> fail "expected registered keeper entry"
      in
      let ctx =
        Masc.Mcp_server_eio_call_tool.runtime_mcp_keeper_log_context_of_entry
          entry
          ~arguments:(`Assoc [])
      in
      check bool "runtime mcp keeps task contract out of log context" true
        (Option.is_some ctx.task_id))

let test_record_runtime_mcp_keeper_tool_trace_logs_and_broadcasts () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  let keeper_name = "alpha-runtime-mcp" in
  let meta =
    make_keeper_meta
      ~current_task_id:"task-456"
      keeper_name
  in
  let subscriber_id = "test-runtime-mcp-tool-trace" in
  let received_sse = ref None in
  Masc.Keeper_tool_call_log.reset_for_testing ();
  Masc.Keeper_tool_call_log.init ~base_path ();
  Fun.protect
    ~finally:(fun () ->
      Masc.Sse.unsubscribe_external subscriber_id;
      Masc.Keeper_registry.For_testing.unregister ~base_path keeper_name;
      Masc.Keeper_tool_call_log.reset_for_testing ();
      cleanup_dir base_path)
    (fun () ->
      ignore
        (Masc.Keeper_registry.register_offline ~base_path keeper_name meta);
      Masc.Keeper_registry.mark_turn_started ~turn_id:1 ~observation_token:(Masc.Keeper_turn_observation_token.fresh ()) ~base_path
        ~wake:Masc.Keeper_registry.Proactive_tick keeper_name;
      let entry =
        match Masc.Keeper_registry.get ~base_path keeper_name with
        | Some entry -> entry
        | None -> fail "expected registered keeper entry"
      in
      Masc.Sse.subscribe_external ~may_read:(fun _ -> true)
        ~id:subscriber_id
        ~callback:(fun (ev : Masc.Sse.external_event) ->
          received_sse := Some ev.Masc.Sse.ext_frame)
        ();
      Masc.Mcp_server_eio_call_tool.record_runtime_mcp_keeper_tool_trace
        ~mcp_session_id:"mcp-session-9"
        entry
        ~tool_name:"tool_execute"
        ~arguments:
          (`Assoc
            [
              ("cmd", `String "false --password fakepw1; run1");
              ("session_id", `String "session-explicit");
            ])
        ~message:"command exited 1"
        ~disposition:(Tool_result.Failed Tool_result.Runtime_failure)
        ~execution_id:(Ids.Execution_id.generate ())
        ~duration_ms:87;
      let rows =
        tool_call_rows ~keeper_name ~n:1 ()
      in
      check int "logged row count" 1 (List.length rows);
      let row = List.hd rows in
      check string "tool" "tool_execute" (row |> U.member "tool" |> U.to_string);
      check string "wire outcome" "error"
        (row |> U.member "wire_outcome" |> U.to_string);
      check string "output" "command exited 1"
        (row |> U.member "output" |> U.to_string);
      check string "lane" "runtime_mcp"
        (row |> U.member "lane" |> U.to_string);
      check string "trace id" ("trace-test-" ^ keeper_name)
        (row |> U.member "trace_id" |> U.to_string);
      check string "session id" "session-explicit"
        (row |> U.member "session_id" |> U.to_string);
      check int "turn" 1 (row |> U.member "turn" |> U.to_int);
      check int "keeper turn id" 1
        (row |> U.member "keeper_turn_id" |> U.to_int);
      check string "task id" "task-456"
        (row |> U.member "task_id" |> U.to_string);
      let runtime_contract = row |> U.member "runtime_contract" in
      check string "runtime contract keeper"
        keeper_name
        (runtime_contract |> U.member "keeper_name" |> U.to_string);
      check string "runtime contract sandbox profile"
        (row |> U.member "sandbox_profile" |> U.to_string)
        (runtime_contract |> U.member "sandbox_profile" |> U.to_string);
      let omits_field name =
        match runtime_contract with
        | `Assoc fields -> not (List.mem_assoc name fields)
        | _ -> false
      in
      check bool "runtime contract omits legacy required_tools" true
        (omits_field "required_tools");
      check bool "runtime contract omits legacy missing_required_tools" true
        (omits_field "missing_required_tools");
      check bool "runtime contract has runtime_profile field" true
        (match runtime_contract |> U.member "runtime_profile" with
         | `String _ | `Null -> true
         | _ -> false);
      let masc_root =
        Filename.concat base_path Common.masc_dirname
      in
      let trace_id = "trace-test-" ^ keeper_name in
      let trajectory_entry =
        match Trajectory.read_recent_lines ~masc_root ~keeper_name ~trace_id with
        | [ Trajectory.Tool_call entry ] -> entry
        | lines -> failf "expected one trajectory call, got %d lines" (List.length lines)
      in
      check string "trajectory tool" "tool_execute"
        trajectory_entry.Trajectory.tool_name;
      check int "trajectory turn" 1
        trajectory_entry.Trajectory.turn;
      let trajectory_json =
        let path =
          Trajectory.trajectory_path masc_root keeper_name trace_id
        in
        let ic = open_in path in
        let content =
          Fun.protect
            ~finally:(fun () -> close_in_noerr ic)
            (fun () -> really_input_string ic (in_channel_length ic))
        in
        content
        |> String.split_on_char '\n'
        |> List.find (fun line -> String.trim line <> "")
        |> Yojson.Safe.from_string
      in
      check string "trajectory runtime keeper" keeper_name
        (trajectory_json |> U.member "runtime_contract" |> U.member "keeper_name"
         |> U.to_string);
      check bool "trajectory runtime has runtime_profile field" true
        (match trajectory_json |> U.member "runtime_contract"
               |> U.member "runtime_profile" with
         | `String _ | `Null -> true
         | _ -> false);
      let masked = "false --password [REDACTED]; run1" in
      check string "the log row masks what the command is given" masked
        (row |> U.member "input" |> U.member "cmd" |> U.to_string);
      check string "so does the trajectory" masked
        (trajectory_entry.Trajectory.args |> U.member "cmd" |> U.to_string);
      List.iter
        (fun (what, json) ->
           check bool (what ^ " holds no password") false
             (String_util.contains_substring (Yojson.Safe.to_string json) "fakepw1"))
        [ "the log row", row; "the trajectory row", trajectory_json ];
      check string "trajectory action tool" "tool_execute"
        (trajectory_json |> U.member "action_radius" |> U.member "tool_name"
         |> U.to_string);
      let sse_payload =
        match !received_sse with
        | Some payload -> extract_json_from_text payload
        | None -> fail "expected runtime MCP SSE payload"
      in
      check string "sse type" "keeper_tool_call"
        (sse_payload |> U.member "type" |> U.to_string);
      check string "sse keeper name" keeper_name
        (sse_payload |> U.member "name" |> U.to_string);
      check int "sse keeper turn id, the ledger row's" 1
        (sse_payload |> U.member "keeper_turn_id" |> U.to_int);
      check string "sse tool name" "tool_execute"
        (sse_payload |> U.member "tool_name" |> U.to_string);
      check string "sse disposition" "failed"
        (sse_payload |> U.member "disposition" |> U.to_string);
      check bool "sse omits legacy success bool" true
        (sse_payload |> U.member "success" = `Null);
      check string "sse error text" "command exited 1"
        (sse_payload |> U.member "error_text" |> U.to_string);
      check string "sse args structured input" masked
        (sse_payload |> U.member "tool_args" |> U.member "cmd" |> U.to_string);
      check string "sse result structured text" "command exited 1"
        (sse_payload |> U.member "tool_result" |> U.to_string);
      check string "sse args preview includes input"
        (Printf.sprintf {|{"cmd":"%s","session_id":"session-explicit"}|} masked)
        (sse_payload |> U.member "tool_args_preview" |> U.to_string);
      check string "sse output preview includes result" "command exited 1"
        (sse_payload |> U.member "tool_output_preview" |> U.to_string);
      let reference = Tool_blob_store.put_durable
          (Tool_blob_store.create ~base_path) ~bytes:"retained native observation"
          ~mime:"application/vnd.masc.browser-scene+json" in
      Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id:subscriber_id
        ~callback:(fun _ -> failwith "post-commit subscriber unavailable") ();
      let observed = Tool_result.make_ok ~tool_name:"BrowserRead" ~start_time:(Tool_timing.start ())
          ~data:(`Assoc ["url",`String "https://example.org/page"]) ()
          |> Tool_result.with_retained_artifacts [reference] in
      Eio.Switch.run (fun sw ->
      Masc.Keeper_tool_call_log.start_flush_fiber ~sw ~clock:(Eio.Stdenv.clock env);
      Masc.Mcp_server_eio_call_tool.record_runtime_mcp_keeper_tool_trace
        ~typed_result:observed entry ~tool_name:"BrowserRead"
        ~arguments:(`Assoc ["mode",`String "scene"])
        ~message:(Tool_result.message observed) ~disposition:(Tool_result.Completed ())
        ~execution_id:(Ids.Execution_id.generate ()) ~duration_ms:1;
      check int "native observation root bypasses the lossy async queue" 0
        (Masc.Keeper_tool_call_log.queued_count_for_testing ());
      let observed_row = tool_call_rows ~keeper_name ~n:1 () |> List.hd in
      let roots = Tool_output.normalized_artifact_refs_in_json (observed_row |> U.member "artifact_refs") in
      check bool "native MCP logger retains the producer observation" true
        (List.exists (fun (root : Tool_output.artifact_ref) -> root.sha256=reference.sha256) roots);
      check string "native row keeps inline body" (Tool_result.message observed)
        (observed_row |> U.member "output" |> U.to_string));
      Masc.Keeper_tool_call_log.reset_for_testing ();
      let failed = try
        Masc.Mcp_server_eio_call_tool.record_runtime_mcp_keeper_tool_trace
          ~typed_result:observed entry ~tool_name:"BrowserRead" ~arguments:(`Assoc [])
          ~message:(Tool_result.message observed) ~disposition:(Tool_result.Completed ())
          ~execution_id:(Ids.Execution_id.generate ()) ~duration_ms:1;
        false
      with Eio.Cancel.Cancelled _ as error -> raise error | _ -> true in
      check bool "native retained receipt requires successful log commit" true failed)

type board_trace_fault =
  | Trace_available
  | Trace_store_unavailable
  | Trace_append_skipped
  | Trace_post_commit_failure

exception Board_trace_post_commit_failure of string

let with_runtime_mcp_board_call
      ?(attributed = true)
      ?(requested_name = "masc_board_comment")
      ?(project_result = Fun.id)
      fault check_response
  =
  let module Call_log = Masc.Keeper_tool_call_log in
  with_call_tool_state (fun env sw state ->
    let config = Masc.Mcp_server.workspace_config state in
    let base_path = config.base_path in
    let keeper_name = "board-recording-keeper" in
    let meta = make_keeper_meta keeper_name in
    Masc.Board_dispatch.reset_for_test ();
    Masc.Board.reset_global_for_test ();
    Call_log.reset_for_testing ();
    Fun.protect ~finally:(fun () ->
      Dated_jsonl.set_append_guard (fun run -> run ());
      Masc.Keeper_registry.For_testing.unregister ~base_path keeper_name;
      Call_log.reset_for_testing ();
      Masc.Board_dispatch.reset_for_test ();
      Masc.Board.reset_global_for_test ()) @@ fun () ->
    Result.get_ok (Masc.Board_dispatch.init_jsonl ~base_path
      ~recipient_lookup:Masc_board_handlers.Recipient_lookup.none_declared ());
    ignore (Masc.Keeper_registry.register_offline ~base_path keeper_name meta);
    Masc.Keeper_registry.mark_turn_started ~turn_id:1
      ~observation_token:(Masc.Keeper_turn_observation_token.fresh ()) ~base_path
      ~wake:Masc.Keeper_registry.Proactive_tick keeper_name;
    (match fault with
     | Trace_store_unavailable -> ()
     | Trace_available | Trace_append_skipped | Trace_post_commit_failure ->
       Call_log.init ~base_path ());
    let post = Board_tool.handle_tool ~reader:Masc_board_handlers.Board_access.Operator
        ~result_boundary:Tool_output.Sent_to_client "masc_board_post"
        (`Assoc ["author", `String keeper_name; "content", `String "Recording target"]) in
    check bool "real Board target created" true (Tool_result.is_success post);
    let post_id = U.(Tool_result.data post |> member "id" |> to_string) in
    let arguments = `Assoc ["post_id", `String post_id; "content", `String "Committed once"] in
    let dispatches = ref 0 and caller_notifications = ref 0 and guard_calls = ref 0 in
    let produced = ref None in
    let response = Masc.Mcp_server_eio_call_tool.handle_call_tool_eio
      ~execute_tool_eio:(fun ~sw:_ ~clock:_ ~workspace_scope:_ ?profile:_
        ?mcp_session_id:_ ?invocation_ref:_ ~bearer:_
        ?on_caller_resolved state ~name:_ ~arguments ->
        if attributed then
          Option.iter (fun notify ->
            incr caller_notifications;
            notify { Masc.Mcp_server_eio_caller_identity.agent_name = keeper_name
                   ; agent_name_is_ephemeral = false; bearer = Masc_test_deps.operator_principal
                   ; has_explicit_agent_name = true
                   ; owner_keeper_identity = Some (keeper_name, None); mode_gate_error = None })
            on_caller_resolved;
        incr dispatches;
        let result = match Masc.Mcp_tool_runtime_board.dispatch
            ~reader:Masc_board_handlers.Board_access.Operator ~config ~state
            ~agent_name:keeper_name ~name:"masc_board_comment" ~arguments with
          | Some result -> project_result result
          | None -> fail "the actual MCP Board comment route is missing" in
        produced := Some result;
        (* Fault only the trace append after the Board writer has returned.
           Restore the wrapper before later request-audit/activity appends. *)
        (match fault with
         | Trace_available | Trace_store_unavailable -> ()
         | Trace_append_skipped ->
           Dated_jsonl.set_append_guard (fun _run ->
             incr guard_calls;
             Dated_jsonl.set_append_guard (fun run -> run ()))
         | Trace_post_commit_failure ->
           Dated_jsonl.set_append_guard (fun run ->
             incr guard_calls;
             Dated_jsonl.set_append_guard (fun run -> run ());
             run ();
             raise (Board_trace_post_commit_failure "/private/recording-fixture/secret")));
        result)
      ~maybe_emit_resource_notifications:(fun ~success:_ ~tool_name:_ -> ())
      ~broadcast_tools_list_changed:(fun () -> ()) ~bearer:Masc_test_deps.operator_principal
      ~sw ~clock:(Eio.Stdenv.clock env) state (`Int 7)
      (admit_call (`Assoc ["name", `String requested_name; "arguments", arguments])) in
    let original = match !produced with
      | Some value -> value | None -> fail "the actual MCP Board writer never ran" in
    check int "MCP dispatches the Board mutation once" 1 !dispatches;
    check int "the fixture actually reports resolved Keeper ownership"
      (if attributed then 1 else 0) !caller_notifications;
    (match Masc.Board_dispatch.get_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
     | Ok [comment] -> check string "one committed Board comment remains" "Committed once" comment.content
     | Ok _ -> fail "the Board effect was omitted or retried"
     | Error error -> fail (Masc.Board.show_board_error error));
    check bool "recording uncertainty does not turn the Board effect into a failed Tool" false
      U.(result_fields response |> member "isError" |> to_bool);
    check string "original Board response content is preserved" (Tool_result.message original)
      U.(result_fields response |> member "content" |> index 0 |> member "text" |> to_string);
    check yojson "original Board result data is preserved" (Tool_result.data original)
      U.(result_fields response |> member "structuredContent");
    let expected_metadata = match Tool_result.metadata original with
      | Some value -> value | None -> `Null in
    check yojson "original producer metadata is preserved" expected_metadata
      U.(call_meta response |> member "metadata");
    check bool "private recording exception details never reach the response" false
      (String_util.contains_substring (Yojson.Safe.to_string response) "/private/recording-fixture/secret");
    check_response ~response ~original ~keeper_name ~guard_calls:!guard_calls)
;;

let test_runtime_mcp_board_recording_confirmation fault () =
  with_runtime_mcp_board_call fault
    (fun ~response ~original ~keeper_name ~guard_calls ->
      let recording = U.(call_meta response |> member "board_action_recording") in
      let execution_id = U.(recording |> member "execution_id" |> to_string) in
      check bool "confirmation carries the actual minted execution identity" true
        (String.trim execution_id <> "");
      let fact = match Board_tool_evidence.of_metadata (Tool_result.metadata original) with
        | Some (Ok fact) -> Board_tool_evidence.to_yojson fact
        | Some (Error detail) -> fail detail
        | None -> fail "the real comment producer supplied no Board fact" in
      let caller_fact = Board_tool_evidence.of_metadata
          (Some U.(call_meta response |> member "metadata")) in
      check yojson "the caller retains the same committed Board fact" fact
        (match caller_fact with
         | Some (Ok fact) -> Board_tool_evidence.to_yojson fact
         | Some (Error detail) -> fail detail
         | None -> fail "the caller lost the Board fact");
      let expected = match fault with
        | Trace_available ->
          `Assoc ["status", `String "confirmed"; "execution_id", `String execution_id]
        | Trace_store_unavailable | Trace_append_skipped | Trace_post_commit_failure ->
          `Assoc ["status", `String "unconfirmed"; "execution_id", `String execution_id
                 ; "reason", `String "recording_confirmation_unavailable"] in
      check yojson "recording status has only the owned closed fields" expected recording;
      (match fault with
       | Trace_available | Trace_post_commit_failure ->
         let rows = tool_call_rows ~keeper_name () in
         let row = match rows with
           | [row] -> row | _ -> fail "expected the one canonical Board execution row" in
         check string "the response and durable row share the same execution ID" execution_id
           U.(row |> member "execution_id" |> to_string);
         check yojson "the same producer fact reached the durable row" fact
           U.(row |> member "board_action_evidence")
       | Trace_store_unavailable -> ()
       | Trace_append_skipped ->
         check int "the declined trace append was actually skipped" 0
           (List.length (tool_call_rows ~keeper_name ())));
      check int "only the selected trace append receives the injected fault"
        (match fault with Trace_available | Trace_store_unavailable -> 0
         | Trace_append_skipped | Trace_post_commit_failure -> 1) guard_calls)
;;

let test_runtime_mcp_board_confirmation_requires_reserved_keeper_fact () =
  let absent ~response ~original:_ ~keeper_name:_ ~guard_calls:_ =
    check bool "non-authoritative metadata receives no recording confirmation" false
      (has_field "board_action_recording" (call_meta response)) in
  with_runtime_mcp_board_call ~attributed:false Trace_available absent;
  with_runtime_mcp_board_call ~requested_name:"addon_board_comment" Trace_available absent;
  with_runtime_mcp_board_call ~requested_name:"masc_board_reaction" Trace_available absent;
  with_runtime_mcp_board_call ~requested_name:"masc_status" Trace_available absent;
  with_runtime_mcp_board_call
    ~project_result:(Tool_result.with_metadata (`Assoc [])) Trace_available absent;
  with_runtime_mcp_board_call
    ~project_result:(Tool_result.with_metadata
      (`Assoc ["masc.board_action_evidence", `Assoc ["schema", `String Board_tool_evidence.schema;
        "kind", `String "invalid"]])) Trace_available absent
;;

(* A result's media reaches an MCP client after its text, through the same
   projection the official-client bridge uses; media MCP cannot carry is named
   as not sent, never dropped quietly. *)
let content_types response =
  U.(response |> member "result" |> member "content" |> to_list)
  |> List.map U.(fun item -> item |> member "type" |> to_string)

let is_error response = U.(response |> member "result" |> member "isError" |> to_bool)

let png_1x1 =
  "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90wS\xde"

let result_with_blocks ?(message = "observed") blocks =
  Tool_result.make_ok ~tool_name:"masc_status" ~start_time:(Tool_timing.start ())
    ~data:(`String message) ~content_blocks:blocks ()

let test_media_blocks_become_mcp_items () =
  with_call_tool_state (fun env sw state ->
    let response =
      call_with_result ~env ~sw state
        (result_with_blocks
           [ Llm_provider.Types.Text "observed"
           ; Llm_provider.Types.image_block ~media_type:"image/png"
               ~source:(Llm_provider.Types.Base64 (Base64.encode_exn png_1x1))
           ])
    in
    check (list string) "text then image" [ "text"; "image" ] (content_types response);
    check bool "not an error" false (is_error response);
    check string "the image keeps its media type" "image/png"
      U.(response |> member "result" |> member "content" |> index 1 |> member "mimeType" |> to_string))

let test_media_mcp_cannot_carry_is_named () =
  with_call_tool_state (fun env sw state ->
    (* A tool may have completed with non-UTF8 process output. Rejecting its
       media must not bypass the text sanitization used by the normal MCP
       projection, or the client loses the explanatory fallback as well. *)
    let raw_message = "observed\xff frame \xed\x95\x9c" in
    check bool "fixture message contains invalid UTF-8" false
      (String.is_valid_utf_8 raw_message);
    let response =
      call_with_result ~env ~sw state
        (result_with_blocks ~message:raw_message
           [ Llm_provider.Types.image_block ~media_type:"image/png"
               ~source:(Llm_provider.Types.Url "https://example.invalid/frame.png")
           ])
    in
    check (list string) "what was not sent, then the message" [ "text"; "text" ]
      (content_types response);
    check bool "the call reads as failed" true (is_error response);
    let content = U.(response |> member "result" |> member "content") in
    check_json_strings_valid_utf8 "unsupported media content" content;
    check string "the second item preserves the sanitized observation"
      (Llm_provider.Utf8_sanitize.sanitize raw_message)
      U.(content |> index 1 |> member "text" |> to_string);
    let envelope = result_envelope response in
    check_json_strings_valid_utf8 "unsupported media envelope" envelope;
    check string "envelope summary preserves the same sanitized observation"
      (Llm_provider.Utf8_sanitize.sanitize raw_message)
      U.(envelope |> member "summary" |> to_string);
    check bool "valid non-ASCII text survives the fallback" true
      (String_util.contains_substring
         U.(content |> index 1 |> member "text" |> to_string) "\xed\x95\x9c");
    check bool "the first item names the media" true
      (String_util.contains_substring
         U.(content |> index 0 |> member "text" |> to_string)
         "cannot deliver URL image content"))

let () =
  run "mcp_server_eio_call_tool"
    [
      ( "typed projection",
        [
          test_case "free-form text does not control response" `Quick
            test_free_form_failure_text_does_not_control_response;
          test_case "call request decodes current shape once" `Quick
            test_call_request_decodes_current_shape_once;
          test_case "call request rejects noncanonical shapes" `Quick
            test_call_request_rejects_noncanonical_shapes;
          test_case "invalid call params stop before dispatch" `Quick
            test_invalid_call_params_do_not_reach_dispatch_handler;
          test_case "a slow call gets a task id" `Quick test_a_slow_call_gets_a_task_id;
          test_case "a confirmed call gets its task id after the answer" `Quick
            test_a_confirmed_call_gets_its_task_id_after_the_answer;
          test_case "only a permitted caller is asked to confirm" `Quick
            test_only_a_permitted_caller_is_asked_to_confirm;
          test_case "another credential of the account cannot answer" `Quick
            test_another_credential_cannot_answer_the_question;
          test_case "a client that cannot poll waits for the result" `Quick
            test_a_client_that_cannot_poll_waits_for_the_result;
          test_case "typed outcome alone controls projection" `Quick
            test_typed_outcome_alone_controls_projection;
          test_case "explicit JSON values keep structured content" `Quick
            test_explicit_json_values_keep_structured_content;
          test_case "modern failure text stays structured" `Quick
            test_modern_failure_text_and_explicit_data_stay_structured;
          test_case "direct default keeps legacy projection" `Quick
            test_direct_default_keeps_legacy_projection;
          test_case "add-on null projection follows protocol" `Quick
            test_addon_null_projection_follows_protocol;
          test_case "admitted protocol selects structured content" `Quick
            test_admitted_protocol_selects_structured_content;
          test_case "transient failure executes once" `Quick
            test_handle_call_executes_transient_failure_once;
          test_case "captures admission scope across workspace switch" `Quick
            test_call_captures_admission_scope_across_workspace_switch;
          test_case "threads exact MCP invocation identity" `Quick
            test_threads_exact_mcp_invocation_identity;
          test_case "media blocks become MCP items" `Quick test_media_blocks_become_mcp_items;
          test_case "media MCP cannot carry is named" `Quick test_media_mcp_cannot_carry_is_named;
          test_case "the activity row of a call has none of its words" `Quick
            test_the_activity_row_of_a_call_has_none_of_its_words;
          test_case "failure observation follows typed failed payload" `Quick
            test_failure_observation_uses_typed_failed_payload;
          test_case "records MCP server operation duration metric" `Quick
            test_records_mcp_server_operation_duration_metric;
          test_case "runtime MCP log context uses keeper trace/current turn" `Quick
            test_runtime_mcp_keeper_log_context_uses_keeper_trace_and_current_turn;
          test_case "runtime MCP log context names only an assigned Runtime" `Quick
            test_runtime_mcp_keeper_log_context_names_only_an_assigned_runtime;
          test_case "runtime MCP log context loads current task contract" `Quick
            test_runtime_mcp_keeper_log_context_loads_current_task_contract;
          test_case "runtime MCP trace logs and broadcasts" `Quick
            test_record_runtime_mcp_keeper_tool_trace_logs_and_broadcasts;
          test_case "actual MCP confirms the exact committed Board row" `Quick
            (test_runtime_mcp_board_recording_confirmation Trace_available);
          test_case "actual MCP preserves Board success with unavailable recording" `Quick
            (test_runtime_mcp_board_recording_confirmation Trace_store_unavailable);
          test_case "actual MCP distinguishes declined recording from Board success" `Quick
            (test_runtime_mcp_board_recording_confirmation Trace_append_skipped);
          test_case "actual MCP reports unconfirmed recording even after append" `Quick
            (test_runtime_mcp_board_recording_confirmation Trace_post_commit_failure);
          test_case "actual MCP recording confirmation requires reserved Keeper fact" `Quick
            test_runtime_mcp_board_confirmation_requires_reserved_keeper_fact;
        ] );
    ]
