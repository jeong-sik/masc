open Masc

let member key json = Yojson.Safe.Util.member key json

let string_member key json =
  match member key json with
  | `String value -> Some value
  | _ -> None
;;

let bool_member key json =
  match member key json with
  | `Bool value -> Some value
  | _ -> None
;;

let test_tool_io_preview_fields_are_redacted () =
  let fields =
    Keeper_tools_agent_core_handler_telemetry.tool_io_preview_fields
      ~tool_name:"tool_execute"
      ~input:
        (`Assoc
           [ "cmd", `String "echo ok"
           ; "api_key", `String "sk-proj-abcdefghijklmnopqrstuvwxyz123456"
           ])
      ~output:"result token sk-proj-abcdefghijklmnopqrstuvwxyz123456"
      ()
  in
  let json = `Assoc fields in
  let args_preview = Option.get (string_member "tool_args_preview" json) in
  let output_preview = Option.get (string_member "tool_output_preview" json) in
  let tool_args = member "tool_args" json in
  let tool_result = member "tool_result" json in
  Alcotest.(check bool)
    "sensitive input redacted"
    true
    (String_util.contains_substring args_preview "[REDACTED]");
  Alcotest.(check bool)
    "sensitive output redacted"
    true
    (String_util.contains_substring output_preview "[REDACTED]");
  Alcotest.(check string)
    "structured input keeps safe field"
    "echo ok"
    (tool_args |> member "cmd" |> Yojson.Safe.Util.to_string);
  Alcotest.(check string)
    "structured input redacts sensitive field"
    "[REDACTED]"
    (tool_args |> member "api_key" |> Yojson.Safe.Util.to_string);
  Alcotest.(check string)
    "structured output redacts sensitive value"
    "result token [REDACTED]"
    (Yojson.Safe.Util.to_string tool_result)
;;

let test_command_secrets_are_masked () =
  let command =
    "AUTH=\"Bearer abc123fakefake\" tool --password fakepw99 --retry 3 && DB_PASSWORD=fakepw88 deploy"
  in
  List.iter
    (fun input ->
       let json =
         `Assoc
           (Keeper_tools_agent_core_handler_telemetry.tool_io_preview_fields
              ~tool_name:"tool_execute" ~input ())
       in
       List.iter
         (fun key ->
            let shown = Yojson.Safe.to_string (member key json) in
            List.iter
              (fun value ->
                 Alcotest.(check bool) (key ^ " hides " ^ value) false
                   (String_util.contains_substring shown value))
              [ "abc123fakefake"; "fakepw99"; "fakepw88" ];
            Alcotest.(check bool) (key ^ " keeps the rest of the command") true
              (String_util.contains_substring shown "deploy"))
         [ "tool_args"; "tool_args_preview" ])
    [ `Assoc [ "command", `String command ]
    ; `Assoc
        [ ( "argv"
          , `List
              (List.map (fun arg -> `String arg)
                 [ "tool"; "--password"; "fakepw99"; "--env=DB_PASSWORD=fakepw88"; "deploy" ]) )
        ]
    ]
;;

let test_sensitive_named_tool_preserves_redacted_io () =
  let fields =
    Keeper_tools_agent_core_handler_telemetry.tool_io_preview_fields
      ~tool_name:"keeper_auth_token"
      ~input:(`Assoc [ "token", `String "abcdefghijklmnopqrstuvwxyz123456" ])
      ~output:"abcdefghijklmnopqrstuvwxyz123456"
      ()
  in
  let json = `Assoc fields in
  Alcotest.(check bool)
    "input preview present"
    true
    (Option.is_some (string_member "tool_args_preview" json));
  Alcotest.(check bool)
    "output preview present"
    true
    (Option.is_some (string_member "tool_output_preview" json));
  Alcotest.(check bool)
    "structured input present"
    true
    (member "tool_args" json <> `Null);
  Alcotest.(check bool)
    "structured output present"
    true
    (member "tool_result" json <> `Null);
  Alcotest.(check string)
    "input secret redacted"
    "[REDACTED]"
    (member "tool_args" json |> member "token" |> Yojson.Safe.Util.to_string)
;;

let test_tool_call_event_uses_canonical_disposition () =
  let event =
    Keeper_tools_agent_core_handler_telemetry.keeper_tool_call_event_json
      ~keeper_name:"alpha"
      ~keeper_turn_id:(Some 2275)
      ~tool_name:"keeper_file_write"
      ~duration_ms:12
      ~disposition:(Tool_result.Deferred ())
      ~ts:1.0
      ()
  in
  Alcotest.(check (option string))
    "deferred disposition preserved"
    (Some "deferred")
    (string_member "disposition" event);
  Alcotest.(check (option bool))
    "legacy success bool absent"
    None
    (bool_member "success" event);
  Alcotest.(check (option int))
    "keeper turn the ledger files the call under"
    (Some 2275)
    (match member "keeper_turn_id" event with
     | `Int keeper_turn_id -> Some keeper_turn_id
     | _ -> None)
;;

let test_board_tool_sse_omits_private_io_and_error_text () =
  List.iter (fun tool ->
    let tool_name = Tool_name.Board_name.to_string tool in
    let io = Keeper_tools_agent_core_handler_telemetry.tool_io_preview_fields
      ~tool_name ~input:(`Assoc [ "content", `String "private-input" ])
      ~output:"private-output" () in
    let event = Keeper_tools_agent_core_handler_telemetry.keeper_tool_call_event_json
      ~keeper_name:"reader" ~keeper_turn_id:(Some 1) ~tool_name ~duration_ms:1
      ~disposition:(Tool_result.Completed ()) ~error_text:"private-error"
      ~extra_fields:(io @ [ "tool_args", `String "injected-private-args"
        ; "tool_result", `String "injected-private-result"
        ; "tool_use_id", `String "occurrence-1"; "turn", `Int 1 ])
      ~ts:1. () in
    Alcotest.(check (option bool)) "Board I/O is explicitly redacted" (Some true)
      (bool_member "tool_io_redacted" event);
    Alcotest.(check (option string)) "occurrence remains observable" (Some "occurrence-1")
      (string_member "tool_use_id" event);
    List.iter (fun key -> Alcotest.(check bool) (tool_name ^ " omits " ^ key) true
      (member key event = `Null))
      [ "tool_args"; "tool_result"; "tool_args_preview"; "tool_output_preview"; "error_text" ];
    Alcotest.(check bool) "no private text reaches the public event" false
      (String_util.contains_substring (Yojson.Safe.to_string event) "private-"))
    Tool_name.Board_name.all
;;

let test_agent_core_invocation_fields_preserve_exact_occurrence () =
  let invocation =
    Agent_core.Tool_contract.Invocation.create
      ~tool_use_id:""
      ~turn:11
      ~completion:Agent_core.Tool_contract.Continue_after_success
      ~schedule:
        { planned_index = 3
        ; batch_index = 2
        ; batch_size = 4
        ; execution_mode = Agent_core.Tool_contract.Concurrent
        }
  in
  let json =
    `Assoc
      (Keeper_tools_agent_core_handler_telemetry.agent_core_invocation_fields
         (Some invocation))
  in
  Alcotest.(check (option string))
    "blank provider id preserved"
    (Some "")
    (string_member "tool_use_id" json);
  Alcotest.(check int) "turn preserved" 11 Yojson.Safe.Util.(member "turn" json |> to_int);
  Alcotest.(check int)
    "planned index preserved"
    3
    Yojson.Safe.Util.(member "planned_index" json |> to_int);
  Alcotest.(check int)
    "batch index preserved"
    2
    Yojson.Safe.Util.(member "batch_index" json |> to_int);
  Alcotest.(check int)
    "batch size preserved"
    4
    Yojson.Safe.Util.(member "batch_size" json |> to_int);
  Alcotest.(check string)
    "execution mode preserved"
    "concurrent"
    Yojson.Safe.Util.(member "execution_mode" json |> to_string)
;;

let () =
  Alcotest.run
    "keeper_tool_call_sse_io_preview"
    [ ( "preview_fields"
      , [ Alcotest.test_case
            "redacts bounded previews"
            `Quick
            test_tool_io_preview_fields_are_redacted
        ; Alcotest.test_case
            "masks the secrets a command is given"
            `Quick
            test_command_secrets_are_masked
        ; Alcotest.test_case
            "preserves redacted sensitive-named tool io"
            `Quick
            test_sensitive_named_tool_preserves_redacted_io
        ; Alcotest.test_case
            "Board tools omit private io and error text"
            `Quick
            test_board_tool_sse_omits_private_io_and_error_text
        ; Alcotest.test_case
            "preserves canonical disposition"
            `Quick
            test_tool_call_event_uses_canonical_disposition
        ; Alcotest.test_case
            "preserves exact AGENT_CORE occurrence"
            `Quick
            test_agent_core_invocation_fields_preserve_exact_occurrence
        ] )
    ]
;;
