(* The RunAgentInput path's input table (RFC-agui-1-0-conformance D3
   「입력 해석」): one test per row, plus the request CopilotKit 1.90.2 sent
   (Q6), recorded with its ids fixed. *)

open Agui_json_schema
module R = Ag_ui_run_input

let keeper = "fixture"
let thread = Ag_ui.keeper_thread_id keeper
let fixture_path = "../../apps/fixtures/agui-1.0/run_agent_input/copilotkit-1.90.2.json"
let schema_path = "../../apps/fixtures/agui-1.0/schema.json"
let read path = In_channel.with_open_bin path In_channel.input_all
let interpret body = R.interpret ~keeper_name:keeper body

let body ?(thread_id = thread) ?protocol ?resume messages =
  `Assoc
    ([ "threadId", `String thread_id; "runId", `String "run-1"; "messages", `List messages ]
     @ (match protocol with None -> [] | Some version -> [ "protocolVersion", version ])
     @ match resume with None -> [] | Some resume -> [ "resume", resume ])
  |> Yojson.Safe.to_string
;;

let message ?content id role =
  `Assoc
    ([ "id", `String id; "role", `String role ]
     @ match content with None -> [] | Some content -> [ "content", content ])
;;

let user id text = message id "user" ~content:(`String text)
let text_part text = `Assoc [ "type", `String "text"; "text", `String text ]

let part part_type =
  `Assoc
    [ "type", `String part_type
    ; "source", `Assoc [ "type", `String "url"; "value", `String "https://example.com/a" ]
    ]
;;

let image_part = part "image"


let kind_name : R.part_kind -> string = function
  | Image -> "image"
  | Audio -> "audio"
  | Video -> "video"
  | Document -> "document"
  | Unknown_part part_type -> "unknown " ^ part_type
;;

let skipped_of parts = List.map (fun ({ index; kind } : R.skipped_part) -> index, kind_name kind) parts
let skipped_testable = Alcotest.(list (pair int string))

let expect_ok = function
  | Ok (input : R.t) -> input
  | Error rejection -> Alcotest.fail (R.rejection_message rejection)
;;

let expect_turn ~message_id ~text ?(skipped = []) result =
  match (expect_ok result).request with
  | Turn turn ->
    Alcotest.(check string) "message id" message_id turn.message_id;
    Alcotest.(check string) "text" text turn.text;
    Alcotest.check skipped_testable "skipped" skipped (skipped_of turn.skipped)
  | No_user_message -> Alcotest.fail "expected a turn, got no user message"
  | No_text _ -> Alcotest.fail "expected a turn, got no text"
;;

let expect_rejection what matches result =
  match result with
  | Ok _ -> Alcotest.failf "expected a 400 for %s" what
  | Error rejection ->
    if not (matches rejection)
    then Alcotest.failf "%s: wrong rejection: %s" what (R.rejection_message rejection)
;;

let not_run_agent_input = function
  | R.Not_run_agent_input _ -> true
  | Thread_mismatch _ | Other_major _ | Resume_present -> false
;;

let with_keeper_thread json =
  match Yojson.Safe.from_string json with
  | `Assoc fields ->
    `Assoc (List.map (fun (key, value) -> if key = "threadId" then key, `String thread else key, value) fields)
    |> Yojson.Safe.to_string
  | _ -> Alcotest.fail "the fixture is not an object"
;;

let test_the_recorded_request_is_a_run_agent_input () =
  let parse text =
    match Json_value.parse text with
    | Ok value -> value
    | Error error -> Alcotest.fail (Json_value.parse_error_to_string error)
  in
  let schema =
    match Json_schema.compile (parse (read schema_path)) with
    | Ok schema -> schema
    | Error error -> Alcotest.fail (Json_schema.compile_error_to_string error)
  in
  let def =
    match Json_schema.find_def schema "RunAgentInput" with
    | Some def -> def
    | None -> Alcotest.fail "the schema copy has no RunAgentInput"
  in
  let violations = Json_schema.validate_def def (parse (read fixture_path)) in
  Alcotest.(check (list string))
    "violations"
    []
    (List.map (fun (violation : Json_schema.violation) -> violation.at) violations)
;;

let test_the_default_thread_id_is_refused () =
  expect_rejection
    "CopilotKit's per-agent UUID"
    (function
      | R.Thread_mismatch { expected; received } ->
        expected = thread && received = "6f1c2a9e-0000-4000-8000-000000000001"
      | Not_run_agent_input _ | Other_major _ | Resume_present -> false)
    (interpret (read fixture_path))
;;

let test_the_last_user_message_is_the_turn () =
  let result = interpret (with_keeper_thread (read fixture_path)) in
  let input = expect_ok result in
  Alcotest.(check string) "runId is echoed" "6f1c2a9e-0000-4000-8000-000000000002" input.run_id;
  (match input.protocol with
   | Exact -> ()
   | Unstated | Other_minor _ | Unreadable _ -> Alcotest.fail "expected protocol 1.0");
  expect_turn ~message_id:"6f1c2a9e-0000-4000-8000-000000000004" ~text:"second" result
;;

let test_messages_after_the_last_user_message_are_ignored () =
  interpret
    (body
       [ user "u-1" "earlier"
       ; user "u-2" "asked"
       ; message "a-1" "assistant" ~content:(`String "partial answer")
       ; message "r-1" "reasoning" ~content:(`String "thinking")
       ; message "t-1" "tool" ~content:(`String "result")
       ])
  |> expect_turn ~message_id:"u-2" ~text:"asked"
;;

let test_no_user_message_closes_without_a_turn () =
  List.iter
    (fun messages ->
      match (expect_ok (interpret (body messages))).request with
      | No_user_message -> ()
      | Turn _ | No_text _ -> Alcotest.fail "expected no user message")
    [ []; [ message "a-1" "assistant" ~content:(`String "hello") ] ]
;;

let test_text_parts_are_joined_and_others_skipped () =
  interpret
    (body [ message "u-1" "user" ~content:(`List [ text_part "a"; image_part; text_part "b" ]) ])
  |> expect_turn ~message_id:"u-1" ~text:"ab" ~skipped:[ 1, "image" ]
;;

let test_every_other_part_kind_is_skipped () =
  interpret
    (body
       [ message "u-1" "user"
           ~content:
             (`List
                [ part "audio"; text_part "a"; part "video"; part "document"; part "file"
                ; part "image" ])
       ])
  |> expect_turn ~message_id:"u-1" ~text:"a"
       ~skipped:[ 0, "audio"; 2, "video"; 3, "document"; 4, "unknown file"; 5, "image" ]
;;

let expect_no_text ~skipped content =
  match (expect_ok (interpret (body [ message "u-1" "user" ~content ]))).request with
  | No_text { message_id; skipped = actual } ->
    Alcotest.(check string) "message id" "u-1" message_id;
    Alcotest.check skipped_testable "skipped" skipped (skipped_of actual)
  | Turn { text; _ } -> Alcotest.failf "expected no text, got a turn with %S" text
  | No_user_message -> Alcotest.fail "expected no text, got no user message"
;;

let test_a_message_without_text_has_no_turn () =
  expect_no_text ~skipped:[ 0, "image" ] (`List [ image_part ]);
  expect_no_text ~skipped:[] (`String "");
  expect_no_text ~skipped:[] (`String " \n\t");
  expect_no_text ~skipped:[ 1, "image" ] (`List [ text_part ""; image_part; text_part "  " ])
;;

(* JSON.parse keeps a repeated key's last value, and so does this reader. *)
let test_a_repeated_key_keeps_its_last_value () =
  interpret
    (body
       [ message "u-1" "user"
           ~content:
             (`List [ `Assoc [ "type", `String "image"; "type", `String "text"; "text", `String "x" ] ])
       ])
  |> expect_turn ~message_id:"u-1" ~text:"x"
;;

let test_protocol_versions () =
  let protocol_of version =
    (expect_ok (interpret (body ?protocol:version [ user "u-1" "hi" ]))).protocol
  in
  let name : R.protocol -> string = function
    | Exact -> "exact"
    | Unstated -> "unstated"
    | Other_minor raw -> "other minor " ^ raw
    | Unreadable raw -> "unreadable " ^ raw
  in
  List.iter
    (fun (version, expected) ->
      Alcotest.(check string)
        (match version with None -> "absent" | Some json -> Yojson.Safe.to_string json)
        expected
        (name (protocol_of version)))
    [ None, "unstated"
    ; Some `Null, "unstated"
    ; Some (`String "1.0"), "exact"
    ; Some (`String "1.3"), "other minor 1.3"
    ; Some (`String "1"), "other minor 1"
    ; Some (`String "01.0"), "other minor 01.0"
    ; Some (`String "x.y"), "unreadable x.y"
    ; Some (`String "0x1"), "unreadable 0x1"
    ; Some (`String ""), "unreadable "
    ; Some (`String " 1.0"), "unreadable  1.0"
    ];
  let other_major raw =
    expect_rejection
      ("major of " ^ raw)
      (function
        | R.Other_major received -> String.equal received raw
        | Not_run_agent_input _ | Thread_mismatch _ | Resume_present -> false)
      (interpret (body ~protocol:(`String raw) [ user "u-1" "hi" ]))
  in
  List.iter other_major [ "2.0"; "0.9"; "99999999999999999999.0"; "99999999999999999999" ];
  expect_rejection "a number" not_run_agent_input
    (interpret (body ~protocol:(`Int 1) [ user "u-1" "hi" ]))
;;

(* A body of another major is refused as one, whatever its shape. *)
let test_the_version_is_judged_before_the_shape () =
  expect_rejection
    "a 2.0 body with a role 1.0 does not name"
    (function
      | R.Other_major "2.0" -> true
      | Other_major _ | Not_run_agent_input _ | Thread_mismatch _ | Resume_present -> false)
    (interpret
       (body ~protocol:(`String "2.0") [ message "m-1" "agent" ~content:(`String "hi") ]))
;;

let test_resume () =
  expect_turn ~message_id:"u-1" ~text:"hi" (interpret (body ~resume:(`List []) [ user "u-1" "hi" ]));
  expect_turn ~message_id:"u-1" ~text:"hi" (interpret (body ~resume:`Null [ user "u-1" "hi" ]));
  expect_rejection
    "a resume entry"
    (function
      | R.Resume_present -> true
      | Not_run_agent_input _ | Thread_mismatch _ | Other_major _ -> false)
    (interpret
       (body ~resume:(`List [ `Assoc [ "interruptId", `String "i-1" ] ]) [ user "u-1" "hi" ]));
  expect_rejection "a resume object" not_run_agent_input
    (interpret (body ~resume:(`Assoc []) [ user "u-1" "hi" ]))
;;

let test_bodies_that_are_not_a_run_agent_input () =
  List.iter
    (fun (what, text) -> expect_rejection what not_run_agent_input (interpret text))
    [ "not JSON", "{"
    ; "a JSON array", "[]"
    ; "text after the object", body [ user "u-1" "hi" ] ^ " trailing"
    ; "a second object", body [ user "u-1" "hi" ] ^ {|{"x":1}|}
    ; "no messages", {|{"threadId": "keeper:fixture", "runId": "r"}|}
    ; "an unknown role", body [ message "m-1" "robot" ~content:(`String "beep") ]
    ; "user content of another type", body [ message "u-1" "user" ~content:(`Int 3) ]
    ; ( "a part in atdgen's array form"
      , body
          [ message "u-1" "user"
              ~content:(`List [ `List [ `String "text"; `Assoc [ "text", `String "hi" ] ] ])
          ] )
    ; ( "a part without a type"
      , body [ message "u-1" "user" ~content:(`List [ `Assoc [ "text", `String "hi" ] ]) ] )
    ; ( "a text part without text"
      , body [ message "u-1" "user" ~content:(`List [ `Assoc [ "type", `String "text" ] ]) ] )
    ]
;;

let test_the_operation_id () =
  let id ~submitted_by ~message_id =
    match R.operation_id ~submitted_by ~keeper_name:keeper ~message_id with
    | Ok id -> Keeper_operation_id.to_string id
    | Error error -> Alcotest.fail error
  in
  let first = id ~submitted_by:"client-a" ~message_id:"u-1" in
  (* sha256 of ["client-a","fixture","u-1"] as JSON, first 32 hex digits. *)
  Alcotest.(check string) "the value" "agui-3980faf1614c11842a40c24a35c9f1ca" first;
  Alcotest.(check string) "the same message names the same operation" first
    (id ~submitted_by:"client-a" ~message_id:"u-1");
  Alcotest.(check bool) "another Keeper names another" true
    (first
     <> (match R.operation_id ~submitted_by:"client-a" ~keeper_name:"other" ~message_id:"u-1" with
         | Ok id -> Keeper_operation_id.to_string id
         | Error error -> Alcotest.fail error));
  Alcotest.(check bool) "another sender names another" true
    (first <> id ~submitted_by:"client-b" ~message_id:"u-1");
  Alcotest.(check bool) "another message names another" true
    (first <> id ~submitted_by:"client-a" ~message_id:"u-2");
  Alcotest.(check int) "agui- and 32 hex digits" 37 (String.length first);
  Alcotest.(check string) "prefix" "agui-" (String.sub first 0 5)
;;

let () =
  Alcotest.run
    "ag_ui_run_input"
    [ ( "input table"
      , [ Alcotest.test_case "the recorded CopilotKit request is a RunAgentInput" `Quick
            test_the_recorded_request_is_a_run_agent_input
        ; Alcotest.test_case "CopilotKit's default threadId is refused" `Quick
            test_the_default_thread_id_is_refused
        ; Alcotest.test_case "the last user message is the turn" `Quick
            test_the_last_user_message_is_the_turn
        ; Alcotest.test_case "messages after the last user message are ignored" `Quick
            test_messages_after_the_last_user_message_are_ignored
        ; Alcotest.test_case "no user message closes without a turn" `Quick
            test_no_user_message_closes_without_a_turn
        ; Alcotest.test_case "text parts are joined and others skipped" `Quick
            test_text_parts_are_joined_and_others_skipped
        ; Alcotest.test_case "every other part kind is skipped" `Quick
            test_every_other_part_kind_is_skipped
        ; Alcotest.test_case "a message without text has no turn" `Quick
            test_a_message_without_text_has_no_turn
        ; Alcotest.test_case "a repeated key keeps its last value" `Quick
            test_a_repeated_key_keeps_its_last_value
        ; Alcotest.test_case "protocol versions" `Quick test_protocol_versions
        ; Alcotest.test_case "the version is judged before the shape" `Quick
            test_the_version_is_judged_before_the_shape
        ; Alcotest.test_case "resume" `Quick test_resume
        ; Alcotest.test_case "bodies that are not a RunAgentInput" `Quick
            test_bodies_that_are_not_a_run_agent_input
        ; Alcotest.test_case "the operation id" `Quick test_the_operation_id
        ] )
    ]
;;
