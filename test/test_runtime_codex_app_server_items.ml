open Alcotest
open Masc
open Test_runtime_codex_app_server_fixture

let test_prompt_char_count () =
  let count = Runtime_codex_turn.prompt_char_count in
  List.iter (fun (label, input, expected) ->
    match count input with
    | Ok actual -> check int label expected actual
    | Error detail -> fail detail)
    [ "empty", "", 0
    ; "ASCII", "hello", 5
    ; "Korean and astral are one scalar each", "한😀", 2
    ; "combining sequence is two scalars", "e\xcc\x81", 2
    ; "precomposed scalar is one", "é", 1
    ; "literal JSON special characters", "\"\\\n", 3
    ; "NUL remains one scalar", "\000", 1
    ; "largest Unicode scalar", "\xf4\x8f\xbf\xbf", 1
    ; "full submitted prompt includes suffix", "한\n\n{}", 5 ];
  List.iter (fun malformed ->
    match count malformed with
    | Error _ -> ()
    | Ok _ -> fail "malformed UTF-8 cannot supply a capacity measurement")
    [ "\x80"; "\xc0\xaf"; "\xed\xa0\x80"; "\xf4\x90\x80\x80";
      "\xe2\x82"; "valid prefix\xff" ];
  let measured prompt = match count prompt with
    | Ok count -> count | Error detail -> fail detail in
  let server_limit = 2 in
  check bool "equal to the server limit fits" true
    (measured "한😀" <= server_limit);
  check bool "one scalar beyond the server limit does not fit" false
    (measured "한😀a" <= server_limit)
;;

let test_rpc_input_capacity_data () =
  let fields = ["input_error_code", `String "input_too_large";
    "max_chars", `Int 17; "actual_chars", `Int 23] in
  let cases =
    [ "structured", Some (`Assoc fields), true
    ; "absent", None, false
    ; "null", Some `Null, false
    ; "generic invalid params", Some (`Assoc ["reason", `String "invalid input"]), false
    ; "string count", Some (`Assoc (("actual_chars", `String "23") :: List.remove_assoc "actual_chars" fields)), false
    ; "negative limit", Some (`Assoc (("max_chars", `Int (-1)) :: List.remove_assoc "max_chars" fields)), false
    ; "not exceeded", Some (`Assoc (("actual_chars", `Int 17) :: List.remove_assoc "actual_chars" fields)), false ] in
  List.iter (fun (label, data, expected) ->
    let message = "Input exceeds the maximum length of 1048576 characters." in
    let error_fields = ["code", `Int (-32602); "message", `String message]
      @ (match data with None -> [] | Some data -> ["data", data]) in
    let wire = Yojson.Safe.to_string (`Assoc ["id", `Int 4; "error", `Assoc error_fields]) in
    with_fixture [init_result; account_chatgpt; thread_result; wire] (fun path ->
      match run_fixture path with
      | Error (Runtime_codex_error.Rpc_error {method_; code; message = actual_message; data = actual_data} as error) ->
        check string (label ^ " method") "turn/start" method_;
        check (option int) (label ^ " code") (Some (-32602)) code;
        check string (label ^ " message") message actual_message;
        check (option string) (label ^ " data preserved")
          (Option.map Yojson.Safe.to_string data) (Option.map Yojson.Safe.to_string actual_data);
        check bool (label ^ " typed capacity") expected (Option.is_some (Runtime_codex_error.input_capacity_refusal error));
        if expected then (
          let capacity = Option.get (Runtime_codex_error.input_capacity_refusal error) in
          check int "server actual count" 23 capacity.actual_chars;
          check int "server limit, not a baked-in cap" 17 capacity.max_chars;
          List.iter (fun (method_, code) ->
            check bool "other RPC failures do not authorize narrowing" false
              (Option.is_some (Runtime_codex_error.input_capacity_refusal
                (Runtime_codex_error.Rpc_error {method_; code; message; data}))))
            ["thread/start", Some (-32602); "turn/start", Some (-32603);
             "turn/start", None])
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail (label ^ " unexpectedly completed"))) cases;
  let data = `Assoc (("input_error_code", `String "input_too_large") :: fields) in
  let message = "Input exceeds the maximum length of 1048576 characters." in
  check bool "duplicate discriminator cannot authorize narrowing" false
    (Option.is_some (Runtime_codex_error.input_capacity_refusal
      (Runtime_codex_error.Rpc_error {method_ = "turn/start"; code = Some (-32602); message;
                    data = Some data})));
  let wire = Yojson.Safe.to_string (`Assoc ["id", `Int 4; "error", `Assoc
    ["code", `Int (-32602); "message", `String message; "data", data]]) in
  with_fixture [init_result; account_chatgpt; thread_result; wire] (fun path ->
    match run_fixture path with
    | Error (Runtime_codex_error.Protocol_error _ as error) ->
      check bool "duplicate wire keys are rejected before RPC classification" false
        (Option.is_some (Runtime_codex_error.input_capacity_refusal error))
    | Error error -> fail (Runtime_codex_error.error_to_string error)
    | Ok _ -> fail "duplicate wire keys unexpectedly accepted")
;;

(* The image has to land in the turn/start input list as an inline data URL --
   the app-server README rejects remote HTTP(S) urls, so the encoding is part of
   the contract, not a detail. Reading the captured request means a projection
   that drops the image fails here instead of passing on a fixture reply that
   never depended on it. *)
let test_image_reaches_the_turn_input () =
  let capture_path = Filename.temp_file "masc-codex-image-" ".jsonl" in
  Fun.protect
    ~finally:(fun () -> try Sys.remove capture_path with _ -> ())
    (fun () ->
      with_fixture
        ~capture_path
        [ init_result
        ; account_chatgpt
        ; thread_result
        ; turn_result
        ; item_completed
        ; turn_completed
        ]
        (fun path ->
          let image =
            { Runtime_codex_turn.media_type = "image/png"
            ; base64_data = "aGVsbG8="
            }
          in
          match run_fixture ~images:[ image ] path with
          | Error error -> fail (Runtime_codex_error.error_to_string error)
          | Ok _ ->
            let input =
              Masc_test_deps.read_file capture_path
              |> String.split_on_char '\n'
              |> List.filter (fun line -> String.trim line <> "")
              |> List.map Yojson.Safe.from_string
              |> List.find (fun json ->
                   Yojson.Safe.Util.member "method" json = `String "turn/start")
              |> Yojson.Safe.Util.member "params"
              |> Yojson.Safe.Util.member "input"
              |> Yojson.Safe.Util.to_list
            in
            (match
               List.find_opt
                 (fun item -> Yojson.Safe.Util.member "type" item = `String "image")
                 input
             with
             | None -> fail "turn/start input carried no image item"
             | Some item ->
               check
                 string
                 "inline data url"
                 "data:image/png;base64,aGVsbG8="
                 (Yojson.Safe.Util.to_string (Yojson.Safe.Util.member "url" item)))))
;;

let user_message ?(thread = "thread-1") ?(text = "ask") method_ urls =
  let images = List.map (fun url ->
    `Assoc [ "type", `String "image"; "url", `String url ]) urls in
  let content = images @ [ `Assoc [ "type", `String "text"; "text", `String text; "text_elements", `List [] ] ] in
  let item =
    `Assoc [ "type", `String "userMessage"; "id", `String "u"; "clientId", `Null; "content", `List content ]
  in
  let params =
    `Assoc [ "threadId", `String thread; "turnId", `String "turn-1"; "item", item ]
  in
  Yojson.Safe.to_string (`Assoc [ "method", `String method_; "params", params ])
;;

let test_large_image_echo_reaches_answer () =
  (* Each image fits by itself. Together their Base64 alone fills the old
     reader before the end of the item. Keep the large data off argv. *)
  let image c =
    { Runtime_codex_turn.media_type = "image/png"
    ; base64_data = String.make (4 * 1024 * 1024) c
    }
  in
  let images = [ image 'A'; image 'B' ] in
  let urls = List.map (fun i -> "data:image/png;base64," ^ i.Runtime_codex_turn.base64_data) images in
  with_fixture ~await_dynamic_tools:false
    [ init_result; account_chatgpt; thread_result; turn_result
    ; user_message "item/started" urls; user_message "item/completed" urls
    ; item_completed; turn_completed ]
    (fun path ->
      let sent = ref 0 in
      match run_fixture ~images ~prompt:"ask" ~admission_timeout_s:45.
              ~on_prompt_sent:(fun () -> incr sent) path with
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok result ->
        check int "one request" 1 !sent;
        check string "the answer following both echoes" "MASC_SUBSCRIPTION_OK" result.text;
        check int "no generated image" 0 (List.length result.media_outputs))
;;

let test_image_echo_bounds () =
  let module Reader = Runtime_codex_wire.Reader in
  let a = "data:image/png;base64," ^ String.make 400 'A' in
  let b = "data:image/png;base64," ^ String.make 400 'B' in
  let urls = [a; b] in
  let echo = user_message "item/completed" urls in
  let read reader = Reader.decode (Reader.next reader) in
  let before input = Reader.of_flow ~max_size:512 (Eio.Flow.string_source input) in
  let after input =
    Reader.after_turn_start (before input) ~thread_id:"thread-1" ~image_urls:urls
  in
  let refused reason reader =
    match read reader with
    | exception Eio.Buf_read.Buffer_limit_exceeded -> ()
    | Error (Runtime_codex_error.Protocol_error _) -> ()
    | Error error -> fail (Runtime_codex_error.error_to_string error)
    | Ok _ -> fail reason
  in
  refused "before dispatch" (before (echo ^ "\n"));
  refused "turn without images"
    (Reader.after_turn_start (before (echo ^ "\n")) ~thread_id:"thread-1" ~image_urls:[]);
  refused "wrong thread" (after (user_message ~thread:"thread-2" "item/completed" urls ^ "\n"));
  refused "changed bytes" (after (user_message "item/completed" [a; a] ^ "\n"));
  refused "no credit for an omitted image" (after (user_message "item/completed" [a] ^ "\n"));
  refused "wrong notification" (after (user_message "other" urls ^ "\n"));
  let request = user_message "item/tool/call" urls in
  refused "server tool request with the same images"
    (after ({|{"id":5,|} ^ String.sub request 1 (String.length request - 1) ^ "\n"));
  refused "duplicate JSON keys in an echo"
    (after ({|{"method":"item/completed",|} ^ String.sub echo 1 (String.length echo - 1) ^ "\n"));
  refused "text outside the ordinary limit"
    (after (user_message ~text:(String.make 512 'x') "item/started" urls ^ "\n"));
  refused "oversized reply" (after ({|{"id":4,"result":"|} ^ String.make 512 'x' ^ "\"}\n"));
  let initial = before (thread_result ^ "\n" ^ echo ^ "\r\n" ^ item_completed ^ "\n") in
  (match read initial with
   | Ok (Runtime_codex_wire.Response { id = 3; _ }) -> ()
   | _ -> fail "first response");
  let reader = Reader.after_turn_start initial ~thread_id:"thread-1" ~image_urls:urls in
  let take () =
    match read reader with
    | Ok (Runtime_codex_wire.Notification { method_ = "item/completed"; params }) ->
      Yojson.Safe.Util.(params |> member "item" |> member "type" |> to_string)
    | _ -> fail "lost or refused a buffered notification"
  in
  check string "buffered image" "userMessage" (take ());
  check string "following notification" "agentMessage" (take ())
;;

(* A media type the item cannot carry is rejected before the process boundary,
   so the caller learns which image is wrong instead of reading a turn rejection
   attributed to the thread. *)
let test_unsupported_image_media_type_is_rejected ?(media_type="image/tiff") ?(base64_data="AAAA") ?(expected="image/tiff") () =
  Eio_main.run (fun env ->
    let config =
      { (Runtime_codex_config.default_config ()) with cli_path = "/bin/true" }
    in
    let image =
      { Runtime_codex_turn.media_type; base64_data }
    in
    match
      Runtime_codex_app_server.validate_turn
        ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
        ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
        config
        ~prompt:"x"
        ~images:[ image ]
    with
    | Ok () -> fail "an unsupported media type must not validate"
    | Error (Runtime_codex_error.Invalid_config detail) ->
      check bool "names the media type" true
        (String_util.contains_substring detail expected)
    | Error other -> fail (Runtime_codex_error.error_to_string other))
;;

(* A call that comes back names its tool, so two tools of one name could not
   be told apart. *)
let test_two_dynamic_tools_of_one_name_are_refused () =
  Eio_main.run (fun env ->
    let tool name =
      { (dispatch_tool
           ~execution_mode:(fun _ -> Agent_core.Tool_contract.Serial)
           ~call_effect:Agent_core.Tool.(Always Effect_possible)
           (fun ~call_id:_ _ -> tool_response "unused"))
        with name
      }
    in
    let validate names =
      Runtime_codex_app_server.validate_turn
        ~dynamic_tools:(List.map tool names)
        ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
        ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
        { (Runtime_codex_config.default_config ()) with cli_path = "/bin/true" }
        ~prompt:"x"
        ~images:[]
    in
    (match validate [ "read"; "write"; "search" ] with
     | Ok () -> ()
     | Error error -> fail (Runtime_codex_error.error_to_string error));
    match validate [ "read"; "write"; "read" ] with
    | Error (Runtime_codex_error.Invalid_config _) -> ()
    | Error other -> fail (Runtime_codex_error.error_to_string other)
    | Ok () -> fail "two tools of one name were admitted")
;;

let test_keeper_reprojects_fork_after_actual_codex_capacity_refusal () =
  let base_path = temp_workspace "codex-memory-capacity-" in
  let capture_path = Filename.concat base_path "requests.jsonl" in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
    let hooks, reduce = Fork_history_retry_fixture.create () in
    let refusals = ref [] in
    let on_memory_capacity_refusal ~refusal =
      refusals := refusal :: !refusals;
      reduce ~refusal in
    let overflow =
      {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"context is full","codexErrorInfo":"contextWindowExceeded"}}}}|} in
    with_fixture_sequence ~capture_path
      [init_result;account_chatgpt;thread_result;turn_result;overflow]
      [init_result;account_chatgpt;thread_result;turn_result;item_completed;turn_completed]
      (fun cli_path ->
        match run_keeper_turn ~base_path ~initial_messages:[] ~hooks
            ~on_memory_capacity_refusal ~keeper_name:"codex-memory-capacity"
            ~cli_path ~model:"gpt-fixture" () with
        | Error error -> fail (Agent_core.Error.to_string error)
        | Ok result -> check string "actual retry settles the response"
            "MASC_SUBSCRIPTION_OK" (keeper_response_text result));
    (match !refusals with
     | [Agent_core.Error.Api (ContextOverflow _)] -> ()
     | _ -> fail "actual provider window refusal did not reach the memory callback once");
    let original = Fork_history_retry_fixture.original in
    let reduced = Fork_history_retry_fixture.reduced in
    let encoded_context text =
      { (Agent_core.Types.system_msg text) with origin = Llm_provider.Types.System_context;
        metadata = [] }
      |> Keeper_official_client_host.encode_history_message in
    let requests = In_channel.with_open_bin capture_path In_channel.input_lines
      |> List.map Yojson.Safe.from_string in
    let requests_for method_ = List.filter (fun request ->
      Yojson.Safe.Util.member "method" request = `String method_) requests in
    check int "history is already at its empty floor on both attempts" 0
      (List.length (requests_for "thread/inject_items"));
    check int "exactly two real turn requests reached the child" 2
      (List.length (requests_for "turn/start"));
    let instructions = requests_for "thread/start" |> List.map (fun request ->
      Yojson.Safe.Util.(member "params" request |> member "developerInstructions" |> to_string)) in
    (match instructions with
     | [first;retry] ->
       check bool "first actual wire carries the previous proposal" true
         (String_util.contains_substring first (encoded_context original));
       check bool "second actual wire carries the reference and current proposal" true
         (String_util.contains_substring retry (encoded_context reduced));
       check bool "actual developer-instruction bytes decrease" true
         (String.length retry < String.length first);
       check bool "withheld source body does not survive on retry" false
         (String_util.contains_substring retry Fork_history_retry_fixture.previous)
     | values -> failf "expected two fresh instruction wires, got %d" (List.length values));
    let turn_inputs = requests_for "turn/start" |> List.map (fun request ->
      Yojson.Safe.Util.(member "params" request |> member "input")) in
    (match turn_inputs with
     | [first;retry] -> check bool "fork retry preserves the user input" true (first = retry)
     | _ -> fail "missing actual turn input"))
;;

(* [itemId] stays optional on an agentMessage delta (#28010): a frame that
   omits it or sends it blank still streams, and names no item. *)
let test_keeper_preserves_codex_reasoning_and_tool_order () =
  let completed =
    {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"type":"reasoning","id":"reasoning-1","summary":["Inspect the state"],"content":["Trace the event"]}}}|} in
  List.iter (fun partial ->
    let events = ref [] in
    let deltas = if partial then
      [ {|{"method":"item/reasoning/summaryTextDelta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"reasoning-1","summaryIndex":0,"delta":"Inspect "}}|}
      ; {|{"method":"item/reasoning/textDelta","params":{"threadId":"thread-1","turnId":"turn-1","itemId":"reasoning-1","contentIndex":0,"delta":"Trace "}}|}
      ] else [] in
    with_fixture
      ([init_result; account_chatgpt; thread_result; turn_result] @ deltas
       @ [completed; completed; native_command_started; native_command_started; native_command_completed;
          item_completed; turn_completed])
      (fun cli_path ->
        match run_keeper_turn ~cli_path ~model:"gpt-fixture"
            ~on_event:(fun event -> events := event :: !events) () with
        | Error error -> fail (Agent_core.Error.to_string error)
        | Ok result ->
            let observed = List.rev !events |> List.filter_map (function
              | Agent_core.Types.ContentBlockDelta {index; delta=ThinkingDelta text} ->
                  Some (index, text)
              | _ -> None) in
            check (list (pair int string)) "reasoning parts keep separate indices and no duplicate completion"
              (if partial then [1, "Inspect "; 2, "Trace "; 1, "the state"; 2, "the event"]
               else [1, "Inspect the state"; 2, "Trace the event"]) observed;
            check bool "native tool follows reasoning using a distinct block" true
              (List.exists (function
                 | Agent_core.Types.ContentBlockStart
                     {index=3; content_type="native_tool_use"; tool_id=Some "native-command-1"; _} -> true
                 | _ -> false) !events);
            let native_indices = List.rev !events |> List.filter_map (function
              | Agent_core.Types.ContentBlockStart {index; content_type="native_tool_use"; _} -> Some index
              | _ -> None) in
            let stopped = List.rev !events |> List.filter_map (function
              | Agent_core.Types.ContentBlockStop {index} -> Some index | _ -> None) in
            check (list int) "repeated native start retains its block" [3; 3] native_indices;
            check (list int) "each model part and native occurrence closes once" [1; 2; 3; 0] stopped;
            check string "reasoning is not the assistant answer" "MASC_SUBSCRIPTION_OK"
              (keeper_response_text result))) [false; true]
;;

(* Provider item completion closes its own content, even while another item
   or a background command is open. No newline is needed to observe the end. *)
let test_keeper_codex_content_boundaries () =
  let delta id text = Yojson.Safe.to_string (`Assoc ["method", `String "item/agentMessage/delta";
    "params", `Assoc ["threadId", `String "thread-1"; "turnId", `String "turn-1";
      "itemId", `String id; "delta", `String text]]) in
  let complete id text = Yojson.Safe.to_string (`Assoc ["method", `String "item/completed";
    "params", `Assoc ["threadId", `String "thread-1"; "turnId", `String "turn-1";
      "item", `Assoc ["type", `String "agentMessage"; "id", `String id;
        "text", `String text; "phase", `String "commentary"]]]) in
  let events = ref [] in
  with_fixture [init_result; account_chatgpt; thread_result; turn_result;
      commentary_delta; commentary_completed;
      native_command_started; delta "message-1" "MASC_";
      native_command_completed; delta "message-1" "SUBSCRIPTION_OK";
      item_completed;
      {|{"method":"item/agentMessage/delta","params":{"threadId":"thread-1","turnId":"turn-1","delta":"later"}}|};
      item_completed;
      complete "other" "later"; turn_completed]
    (fun cli_path -> match run_keeper_turn ~cli_path ~model:"gpt-fixture"
        ~on_event:(fun event -> events := event :: !events) () with
      | Error error -> fail (Agent_core.Error.to_string error)
      | Ok _ ->
          let observed = List.rev !events |> List.filter_map (function
            | Agent_core.Types.ContentBlockDelta {index; delta=TextDelta text} -> Some (`Text (index,text))
            | ContentBlockStart {index; content_type="native_tool_use"; _} -> Some (`Tool index)
            | ContentBlockStop {index} -> Some (`Stop index)
            | _ -> None) in
          check bool "exact content and native boundaries preserve producer order" true
            (observed = [`Text (0,"확인할게요."); `Stop 0; `Tool 1;
              `Text (2,"\n\nMASC_"); `Stop 1; `Text (2,"SUBSCRIPTION_OK"); `Stop 2;
              `Text (3,"later"); `Stop 3]))
;;

let test_codex_content_delta_after_completion_is_rejected () =
  with_fixture [init_result; account_chatgpt; thread_result; turn_result;
      item_completed; agent_message_delta; turn_completed]
    (fun path -> match run_fixture path with
      | Error (Runtime_codex_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "a closed provider item accepted a late delta")
;;

let test_native_completion_reaches_tui () =
  let open Runtime_native_tools in
  List.iter (fun (status, exit_code, outcome) ->
    let completion = {outcome; exit_code} in
    let completed = `Assoc ["method", `String "item/completed"; "params", `Assoc
      ["threadId", `String "thread-1"; "turnId", `String "turn-1";
       "item", `Assoc (["type", `String "commandExecution";
         "id", `String "native-command-1"]
         @ Option.to_list (Option.map (fun s -> "status", `String s) status)
         @ Option.to_list (Option.map (fun n -> "exitCode", `Int n) exit_code))]]
      |> Yojson.Safe.to_string in
    let fixture = Native_tool_outcome_fixture.create () in
    with_fixture
      [init_result; account_chatgpt; thread_result; turn_result;
       native_command_started; native_command_started; completed; item_completed; turn_completed]
      (fun cli_path ->
        match run_keeper_turn ~cli_path ~model:"gpt-fixture"
          ~on_event:(Native_tool_outcome_fixture.on_event fixture)
          ~on_client_event:(fun ~attempt:_ -> Native_tool_outcome_fixture.on_client_event fixture) () with
        | Error error -> fail (Agent_core.Error.to_string error)
        | Ok _ -> Native_tool_outcome_fixture.check fixture ~expected:[completion]))
    [Some "completed", None, Completion_reported;
     Some "completed", Some 0, Completion_reported;
     Some "completed", Some 17, Completion_reported;
     Some "failed", Some 2, Error_reported;
     Some "declined", None, Decline_reported;
     Some "interrupted", None, Error_reported;
     Some "future-status", None, Unrecognized_status "future-status";
     None, None, End_observed]
;;

(* An item type this runtime does not model is still shown as a native tool,
   so the status the provider reports for it reaches the same report. *)
let test_unclassified_native_item_keeps_its_reported_status () =
  let open Runtime_native_tools in
  let item method_ kind status = `Assoc ["method", `String method_; "params", `Assoc
    ["threadId", `String "thread-1"; "turnId", `String "turn-1";
     "item", `Assoc (["type", `String kind; "id", `String "native-item-1"]
       @ Option.to_list (Option.map (fun s -> "status", `String s) status))]]
    |> Yojson.Safe.to_string in
  List.iter (fun kind ->
    List.iter (fun (status, outcome) ->
      let fixture = Native_tool_outcome_fixture.create () in
      with_fixture
        [init_result; account_chatgpt; thread_result; turn_result;
         item "item/started" kind (Some "inProgress"); item "item/completed" kind status;
         item_completed; turn_completed]
        (fun cli_path ->
          match run_keeper_turn ~cli_path ~model:"gpt-fixture"
            ~on_event:(Native_tool_outcome_fixture.on_event fixture)
            ~on_client_event:(fun ~attempt:_ -> Native_tool_outcome_fixture.on_client_event fixture) () with
          | Error error -> fail (Agent_core.Error.to_string error)
          | Ok _ ->
            Native_tool_outcome_fixture.check fixture ~expected:[{outcome; exit_code = None}]))
      [Some "completed", Completion_reported;
       Some "failed", Error_reported;
       Some "declined", Decline_reported;
       Some "interrupted", Error_reported;
       Some "future-status", Unrecognized_status "future-status";
       None, End_observed])
    ["collabAgentToolCall"; "imageGeneration"; "futureToolItem"]
;;

let codex_progress_frame ?(thread_id="thread-1") ?(turn_id="turn-1")
    ~method_ ~item_id ~field payload =
  `Assoc ["method", `String method_; "params", `Assoc
    (["threadId", `String thread_id; "turnId", `String turn_id; field,payload]
     @ Option.to_list (Option.map (fun id -> "itemId", `String id) item_id))]
  |> Yojson.Safe.to_string
;;

let test_content_completion_activity_reaches_tui () =
  let module F = Native_tool_outcome_fixture in
  let module E = Masc.Keeper_chat_events in
  let module J = Masc.Keeper_chat_event_log in
  let fixture = F.create () in
  let before_response_stop = ref 0 and failures = ref [] in
  let on_event event =
    F.on_event fixture event;
    match event with
    | Agent_core.Types.ContentBlockStop {index=1} ->
        (* Commentary index 0 has ended, native index 1 just ended, and the
           official turn is still open. *)
        incr before_response_stop;
        (try
          let lines, frames = F.snapshots fixture in
          let evs = List.map (fun (line : J.journaled_event) -> line.event) lines in
          check bool "actual provider content stop recorded" true
            (List.exists (function E.Agent_core_content_block_stop _ -> true | _ -> false) evs);
          check bool "official turn is still open" false
            (List.exists Masc.Keeper_chat_run_signal.is_terminal evs);
          check bool "native completion was kept" true
            (List.exists (function E.Native_tool_end _ -> true | _ -> false) evs);
          check bool "SSE emitted native tool end" true
            (List.exists (fun frame ->
              let open Yojson.Safe.Util in
              frame |> member "type" |> to_string = "CUSTOM"
              && frame |> member "name" |> to_string = "masc.KEEPER_NATIVE_TOOL_END") frames)
         with
         | Eio.Cancel.Cancelled _ as exn -> raise exn
         | exn -> failures := exn :: !failures)
    | _ -> () in
  with_fixture [init_result;account_chatgpt;thread_result;turn_result;
    commentary_delta;commentary_completed;native_command_started;native_command_completed;
    item_completed;turn_completed]
    (fun cli_path -> match run_keeper_turn ~cli_path ~model:"gpt-fixture"
      ~on_event ~on_client_event:(fun ~attempt:_ -> F.on_client_event fixture) () with
      | Error error -> fail (Agent_core.Error.to_string error)
      | Ok _ ->
          List.iter raise (List.rev !failures);
          check int "mid-turn activity assertion actually ran" 1 !before_response_stop)
;;

let test_native_progress_reaches_tui () =
  let module F = Native_tool_outcome_fixture in
  let base_path = temp_workspace "codex-progress-" in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    let secret = "fixture-native-progress-private-token" in
    let secret_file = Filename.concat base_path "progress-secret" in
    let channel = open_out_bin secret_file in
    output_string channel secret; close_out channel;
    let redaction = Keeper_secret_redaction.snapshot_with_additional_secret_files
      ~redact_identity_scalars:false ~additional_secret_files:[secret_file] ~base_path
      ~keeper_name:"codex-fixture" in
    let redact_text = Keeper_secret_redaction.redact_text redaction in
    let message = "waiting " ^ secret ^ "\027[31m" in
    let safe_message = redact_text message in
    check bool "fixture exercises real secret redaction" false (message=safe_message);
    let fixture = F.create ~redaction () in
    let output ?(id=Some "native-command-1") delta = codex_progress_frame
      ~method_:"item/commandExecution/outputDelta" ~item_id:id ~field:"delta" (`String delta) in
    let mcp ?(id=Some "native-mcp-1") message = codex_progress_frame
      ~method_:"item/mcpToolCall/progress" ~item_id:id ~field:"message" (`String message) in
    let snapshots = ref 0 in
    let callback_failures = ref [] in
    let on_client_event ~attempt:_ event =
      F.on_client_event fixture event;
      match event with
      | Masc.Keeper_client_event.Native_tool_progress
          {progress=Message_reported {message=received}; _} when received=message ->
          incr snapshots;
          (try F.check_progress fixture ~running:true ~expected_text:"MASC_"
             ~expected:["native-command-1",Some 9,None; "native-mcp-1",None,Some safe_message]
           with
           | Eio.Cancel.Cancelled _ as exn -> raise exn
           | exn -> callback_failures := exn :: !callback_failures)
      | Native_tool_progress _ | Native_tool_completion _ | Provider_retry _
      | Tool_result _ -> () in
    with_fixture
      [init_result; account_chatgpt; thread_result; turn_result;
       output "before-start"; mcp "before-start";
       native_command_started; native_command_started; native_mcp_call_started;
       output "가"; output "가"; output "  "; output "";
       output ~id:None "unbound"; output ~id:(Some "") "unbound";
       mcp ~id:None "unbound"; mcp ~id:(Some "") "unbound";
       output ~id:(Some "native-mcp-1") "wrong-kind";
       mcp ~id:(Some "native-command-1") "wrong-kind";
       agent_message_delta; output "Z"; mcp message;
       native_command_completed; output "after-end";
       native_mcp_call_completed; mcp "after-end";
       item_completed; turn_completed]
      (fun cli_path -> match run_keeper_turn ~base_path ~cli_path ~model:"gpt-fixture"
        ~on_event:(F.on_event fixture) ~on_client_event () with
        | Error error -> fail (Agent_core.Error.to_string error)
        | Ok _ ->
            (* Runtime callbacks isolate observer failures; do not let a failed
               mid-turn assertion be mistaken for a passing provider fixture. *)
            List.iter raise (List.rev !callback_failures);
            check int "active native progress reaches the pane during the turn" 1 !snapshots;
            F.check_progress fixture ~running:false ~expected_text:"MASC_SUBSCRIPTION_OK"
              ~expected:["native-command-1",Some 9,None; "native-mcp-1",None,Some safe_message];
            let observed = F.events fixture |> List.filter_map (function
              | Keeper_chat_events.Native_tool_progress (tool, progress) -> Some (tool.tool_call_id, progress)
              | _ -> None) in
            check int "empty, unbound, wrong kind, and late events never attach" 5 (List.length observed);
            let journal = F.events fixture |> List.map Keeper_chat_event_log.keeper_chat_event_to_json
              |> fun events -> Yojson.Safe.to_string (`List events) in
            check bool "no secret crosses the journal boundary" false
              (Astring.String.is_infix ~affix:secret journal);
            check bool "command output content is not stored as speech or progress text" false
              (Astring.String.is_infix ~affix:"가" journal)))
;;

let test_native_progress_rejects_wrong_turn_and_malformed_message () =
  List.iter (fun (thread_id,turn_id,payload) ->
    let progress = codex_progress_frame ~thread_id ~turn_id
      ~method_:"item/mcpToolCall/progress" ~item_id:(Some "native-mcp-1") ~field:"message" payload in
    with_fixture [init_result;account_chatgpt;thread_result;turn_result;
      native_mcp_call_started;progress;native_mcp_call_completed;item_completed;turn_completed]
      (fun path -> match run_fixture path with
       | Error (Runtime_codex_error.Protocol_error _) -> ()
       | Error error -> fail (Runtime_codex_error.error_to_string error)
       | Ok _ -> fail "foreign or malformed MCP progress was accepted"))
    ["other-thread","turn-1",`String "message";
     "thread-1","other-turn",`String "message";
     "thread-1","turn-1",`Int 3]
;;

let test_codex_reasoning_rejects_wrong_turn () =
  with_fixture
    [init_result; account_chatgpt; thread_result; turn_result;
     {|{"method":"item/reasoning/summaryTextDelta","params":{"threadId":"thread-1","turnId":"other-turn","itemId":"reasoning-1","summaryIndex":0,"delta":"foreign"}}|};
     item_completed; turn_completed]
    (fun path -> match run_fixture path with
      | Error (Runtime_codex_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ -> fail "reasoning from another turn entered the active stream")
;;

let test_completed_message_streams_without_delta () =
  let events = ref [] in
  with_fixture [init_result; account_chatgpt; thread_result; turn_result;
      item_completed; turn_completed] (fun path ->
    match run_fixture ~on_stream_event:(fun event -> events := event :: !events) path with
    | Error error -> fail (Runtime_codex_error.error_to_string error)
    | Ok _ ->
      match List.rev !events with
      | [Runtime_codex_turn.Turn_started _;
         Text_delta {item_id=Some "message-1"; delta="MASC_SUBSCRIPTION_OK"};
         Text_completed {item_id=Some "message-1"; source=Item_content};
         Turn_finished {text="MASC_SUBSCRIPTION_OK"}] -> ()
      | _ -> fail "completed assistant item must reach live output before the turn ends")
;;

let test_mixed_item_identity_keeps_delta_order () =
  let delta item_id text =
    Yojson.Safe.to_string (`Assoc ["method", `String "item/agentMessage/delta";
      "params", `Assoc (["threadId", `String "thread-1"; "turnId", `String "turn-1";
        "delta", `String text] @ match item_id with None -> [] | Some id -> ["itemId", `String id])]) in
  List.iter (fun (first, second) ->
    let events = ref [] in
    with_fixture [init_result; account_chatgpt; thread_result; turn_result;
        delta first "MASC_"; delta second "SUBSCRIPTION_OK"; item_completed;
        delta (Some "message-next") "NEXT";
        {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"type":"agentMessage","id":"message-next","text":"NEXT","phase":"commentary"}}}|};
        turn_completed] (fun path ->
      match run_fixture ~on_stream_event:(fun event -> events := event :: !events) path with
      | Error error -> fail (Runtime_codex_error.error_to_string error)
      | Ok _ ->
        let text = List.rev !events |> List.filter_map (function
          | Runtime_codex_turn.Text_delta {delta; _} -> Some delta | _ -> None)
          |> String.concat "" in
        check string "mixed identity neither repeats nor poisons the next item"
          "MASC_SUBSCRIPTION_OKNEXT" text))
    [None, Some "message-1"; Some "message-1", None]
;;

let test_anonymous_completion_closes_current_item () =
  let delta item_id text = Yojson.Safe.to_string (`Assoc [
      "method", `String "item/agentMessage/delta";
      "params", `Assoc (["threadId", `String "thread-1"; "turnId", `String "turn-1";
        "delta", `String text] @ match item_id with None -> [] | Some id -> ["itemId", `String id])]) in
  let complete text phase = Yojson.Safe.to_string (`Assoc [
      "method", `String "item/completed";
      "params", `Assoc ["threadId", `String "thread-1"; "turnId", `String "turn-1";
        "item", `Assoc ["type", `String "agentMessage"; "text", `String text; "phase", `String phase]]]) in
  List.iter (fun first_id ->
    let events = ref [] in
    with_fixture [init_result; account_chatgpt; thread_result; turn_result;
        delta first_id "A"; complete "A" "commentary";
        delta None "B"; complete "B" "final_answer"; turn_completed]
      (fun path ->
        match run_fixture ~on_stream_event:(fun event -> events := event :: !events) path with
        | Error error -> fail (Runtime_codex_error.error_to_string error)
        | Ok _ ->
            let text = List.rev !events |> List.filter_map (function
              | Runtime_codex_turn.Text_delta {delta; _} -> Some delta | _ -> None)
              |> String.concat "" in
            check string "anonymous completion consumes the current item once" "AB" text))
    [None; Some "first-item"]
;;

let test_blank_completion_closes_identity_across_four_messages () =
  let delta item_id text = Yojson.Safe.to_string (`Assoc [
      "method", `String "item/agentMessage/delta";
      "params", `Assoc (["threadId", `String "thread-1"; "turnId", `String "turn-1";
        "delta", `String text] @ match item_id with None -> [] | Some id -> ["itemId", `String id])]) in
  let complete item_id text phase = Yojson.Safe.to_string (`Assoc [
      "method", `String "item/completed";
      "params", `Assoc ["threadId", `String "thread-1"; "turnId", `String "turn-1";
        "item", `Assoc (["type", `String "agentMessage"; "text", `String text;
          "phase", `String phase] @ match item_id with None -> [] | Some id -> ["id", `String id])]]) in
  let terminal =
    {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[],"status":"completed"}}}|} in
  List.iter (fun blank ->
    List.iter (fun first_id ->
      List.iter (fun first_completion_id ->
        List.iter (fun second_completion_id ->
          let events = ref [] in
          with_fixture [init_result; account_chatgpt; thread_result; turn_result;
              delta first_id blank; complete first_completion_id blank "commentary";
              delta None "B"; complete second_completion_id "B" "commentary";
              delta (Some "n+2") "C"; complete (Some "n+2") "C" "commentary";
              delta (Some "n+3") "D"; complete (Some "n+3") "D" "final_answer";
              terminal] (fun path ->
            match run_fixture ~on_stream_event:(fun event -> events := event :: !events) path with
            | Error error -> fail (Runtime_codex_error.error_to_string error)
            | Ok result ->
                let text = List.rev !events |> List.filter_map (function
                  | Runtime_codex_turn.Text_delta {delta; _} -> Some delta | _ -> None)
                  |> String.concat "" in
                check string "blank completion cannot poison or repeat the next messages"
                  (blank ^ "BCD") text;
                check string "last named message remains the final answer" "D" result.text))
          [None; Some "n+1"])
        [None; Some "n"])
      [None; Some "n"])
    [""; "\n"]
;;

(* The turn's reply is read from the agentMessage [phase]
   (codex-cli 0.163.0 MessagePhase). Commentary is narration: it streams, but
   it is never the reply, so a turn whose only messages are commentary ends
   with no reply text. A message without a phase, with a null one, with
   [partial_answer] or with a phase this client does not know keeps the
   newest-message reading, and so does text streamed for a message that never
   completed. *)
module Phase_frames = struct
  let message ?phase id text = `Assoc
      (["type", `String "agentMessage"; "id", `String id; "text", `String text]
       @ match phase with None -> [] | Some phase -> ["phase", phase])

  let delta id text = Yojson.Safe.to_string (`Assoc [
      "method", `String "item/agentMessage/delta";
      "params", `Assoc ["threadId", `String "thread-1"; "turnId", `String "turn-1";
        "itemId", `String id; "delta", `String text]])

  let item method_ item = Yojson.Safe.to_string (`Assoc [
      "method", `String method_;
      "params", `Assoc ["threadId", `String "thread-1"; "turnId", `String "turn-1";
        "item", item]])

  let started = item "item/started"
  let completed = item "item/completed"

  let terminal items = Yojson.Safe.to_string (`Assoc [
      "method", `String "turn/completed";
      "params", `Assoc ["threadId", `String "thread-1";
        "turn", `Assoc ["id", `String "turn-1"; "items", `List items;
          "status", `String "completed"]]])

  (* The turn's reply, or the error it ended with, for each named frame list. *)
  let check_replies cases =
    let handshake = [init_result; account_chatgpt; thread_result; turn_result] in
    let reply (name, frames, _) =
      with_fixture (handshake @ frames) (fun path ->
        match run_fixture path with
        | Ok turn -> name, Ok turn.text
        | Error error -> name, Error (Runtime_codex_error.error_to_string error))
    in
    check (list (pair string (result string string))) "reply of each turn"
      (List.map (fun (name, _, expected) -> name, Ok expected) cases)
      (List.map reply cases)
end

let run_item_frames frames =
  let events = ref [] in
  let on_stream_event event = events := event :: !events in
  let handshake = [init_result; account_chatgpt; thread_result; turn_result] in
  let result = with_fixture (handshake @ frames) (fun path -> run_fixture ~on_stream_event path) in
  result, List.rev !events
;;

let image_item fields payload =
  `Assoc (["type", `String "imageGeneration"; "result", `String payload] @ fields)
;;

let test_images_without_ids_are_numbered_in_the_turn () =
  let open Phase_frames in
  let first = image_item [] "b25l" and second = image_item [] "dHdv" in
  let named = image_item ["id", `String "provider"] "bWlk" in
  let output (image : Runtime_codex_turn.media_output) = image.item_id, image.data_bytes in
  let expected = ["image_generation_0", "one"; "provider", "mid"; "image_generation_1", "two"] in
  let check_images label images =
    check (list (pair string string)) label expected (List.map output images)
  in
  List.iter (fun listed ->
    let result, events =
      run_item_frames
        [completed first; started named; completed named; completed second; terminal listed]
    in
    (match result with
     | Ok turn -> check_images "the final list does not replay the live outputs" turn.media_outputs
     | Error error -> fail (Runtime_codex_error.error_to_string error));
    match events with
    | [Runtime_codex_turn.Turn_started _; Media_output a; Native_tool_started _;
       Media_output b; Native_tool_finished _; Media_output c; Turn_finished _] ->
      check_images "both unnamed images arrive and the named tool keeps its identity" [a; b; c]
    | _ -> fail "incorrect image or native tool events")
    [[]; [first; named; second]];
  match run_item_frames [completed first; completed second; turn_failed] with
  | Error _, [Runtime_codex_turn.Turn_started _; Media_output a; Media_output b] ->
    check (list (pair string string)) "a failed turn already delivered both images"
      ["image_generation_0", "one"; "image_generation_1", "two"] [output a; output b]
  | _ -> fail "a later failure must not lose either live image"
;;

let test_rejected_items_do_not_stream_a_prefix () =
  let open Phase_frames in
  let broken_parts =
    `Assoc ["type", `String "reasoning"; "id", `String "r";
            "summary", `List [`String "valid"]; "content", `List [`Int 1]]
  in
  let broken_message = `Assoc ["type", `String "agentMessage"; "text", `Int 1] in
  List.iter (fun frame ->
    match run_item_frames [frame] with
    | Error (Runtime_codex_error.Protocol_error _), [Runtime_codex_turn.Turn_started _] -> ()
    | Error error, _ -> fail (Runtime_codex_error.error_to_string error)
    | Ok _, _ -> fail "a malformed frame was accepted")
    [completed broken_parts;
     completed (image_item ["status", `Int 1] "b25l");
     completed (image_item ["id", `Int 1] "b25l");
     terminal [image_item [] "b25l"; message "valid" "prefix"; broken_message]]
;;

let test_reply_is_read_from_message_phase () =
  let open Phase_frames in
  let narration_text = "Running the suite now." in
  let narration = message ~phase:(`String "commentary") "c-1" narration_text in
  let later_narration = message ~phase:(`String "commentary") "c-2" "Checking once more." in
  let answer_text = "All suites pass." in
  let answer = message ~phase:(`String "final_answer") "f-1" answer_text in
  let unphased phase = message ?phase "m-1" answer_text in
  let tool_round = [native_command_started; native_command_completed] in
  let cases =
    [ "commentary, a tool, then no final answer",
      [delta "c-1" narration_text; completed narration] @ tool_round @ [terminal [narration]],
      ""
    ; "streamed commentary and a terminal frame without items",
      [delta "c-1" narration_text; completed narration] @ tool_round @ [terminal []],
      ""
    ; "commentary then the final answer",
      [completed narration] @ tool_round @ [completed answer; terminal [narration; answer]],
      answer_text
    ; "the final answer then commentary",
      [completed answer; completed later_narration; terminal [answer; later_narration]],
      answer_text
    ; "no phase", [completed (unphased None); terminal [unphased None]], answer_text
    ; "null phase", [completed (unphased (Some `Null)); terminal [unphased (Some `Null)]],
      answer_text
    ; "partial answer",
      [completed (unphased (Some (`String "partial_answer")));
       terminal [unphased (Some (`String "partial_answer"))]],
      answer_text
    ; "unknown phase",
      [completed (unphased (Some (`String "fixture_unknown_phase")));
       terminal [unphased (Some (`String "fixture_unknown_phase"))]],
      answer_text
    ; "commentary after a message without a phase",
      [completed (unphased None); completed later_narration;
       terminal [unphased None; later_narration]],
      answer_text
    ; "a streamed message that never completed",
      [delta "m-1" answer_text; terminal []],
      answer_text
    ; "streamed commentary, then a message that never completed",
      [delta "c-1" narration_text; completed narration; delta "m-1" answer_text; terminal []],
      answer_text
    ]
  in
  check_replies cases
;;

(* A message that streams and never gets [item/completed]. Its phase comes
   from [item/started], and a terminal list that names it completes it. A
   message that completes ends the ones streamed before it. Otherwise the
   newest message that is not commentary and not blank is the reply, whether
   it completed or not, and two messages are never joined. *)
let test_reply_from_messages_that_never_complete () =
  let open Phase_frames in
  let narration_text = "Running the suite now." in
  let narration = message ~phase:(`String "commentary") "c-1" narration_text in
  let answer_text = "All suites pass." in
  let plan = message "m-1" "Here is the plan." in
  let tool_round = [native_command_started; native_command_completed] in
  check_replies
    [ "streamed commentary the terminal list names",
      [delta "c-1" narration_text] @ tool_round @ [terminal [narration]],
      ""
    ; "streamed commentary item/started declared",
      [started (message ~phase:(`String "commentary") "c-1" "");
       delta "c-1" narration_text] @ tool_round @ [terminal []],
      ""
    ; "the newer of two unfinished messages",
      [delta "m-1" "Here is the plan."; delta "m-2" answer_text; terminal []],
      answer_text
    ; "a blank unfinished message after an answer",
      [delta "m-1" answer_text; delta "m-2" ""; terminal []],
      answer_text
    ; "an unfinished message a later commentary completion ends",
      [delta "x" "All su"; completed (message ~phase:(`String "commentary") "y" narration_text);
       terminal []],
      ""
    ; "an unfinished message after a completed one",
      [completed plan; delta "m-2" answer_text; terminal []],
      answer_text
    ; "an unfinished message after a completed one the terminal list repeats",
      [completed plan; delta "m-2" answer_text; terminal [plan]],
      answer_text
    ; "a terminal message no notification completed",
      [delta "x" "All su"; terminal [message "y" answer_text]],
      answer_text
    ; "a final answer before an unfinished message",
      [completed (message ~phase:(`String "final_answer") "f-1" answer_text);
       delta "m-2" "One more thing"; terminal []],
      answer_text
    ]
;;

let suites =
  [ ( "reasoning"
    , [ test_case "Keeper retains reasoning before native tools and answer" `Quick
            test_keeper_preserves_codex_reasoning_and_tool_order
      ; test_case "native completion through adapter, journal, SSE and TUI" `Quick test_native_completion_reaches_tui
      ; test_case "unclassified native item keeps its reported status" `Quick
            test_unclassified_native_item_keeps_its_reported_status
      ; test_case "content completion activity through provider and TUI" `Quick test_content_completion_activity_reaches_tui
      ; test_case "native progress through provider, adapter and TUI" `Quick test_native_progress_reaches_tui
      ; test_case "native progress validates active turn and payload" `Quick test_native_progress_rejects_wrong_turn_and_malformed_message
      ; test_case "reasoning belongs to the active turn" `Quick test_codex_reasoning_rejects_wrong_turn
      ; test_case "unnamed images keep their order across live and final items" `Quick
            test_images_without_ids_are_numbered_in_the_turn
      ; test_case "a rejected item or final list streams no prefix" `Quick
            test_rejected_items_do_not_stream_a_prefix
      ] )
  ; ( "RPC capacity"
    , [ test_case "blank completion closes identity across four messages" `Quick
            test_blank_completion_closes_identity_across_four_messages
      ; test_case "reply is read from the message phase" `Quick
            test_reply_is_read_from_message_phase
      ; test_case "reply from messages that never complete" `Quick
            test_reply_from_messages_that_never_complete
      ; test_case "anonymous completion closes current item" `Quick
            test_anonymous_completion_closes_current_item
      ; test_case "mixed optional item identities preserve order" `Quick
            test_mixed_item_identity_keeps_delta_order
      ; test_case "completed text streams even without token deltas" `Quick
            test_completed_message_streams_without_delta
      ; test_case "structured refusal survives protocol decoding" `Quick test_rpc_input_capacity_data
      ; test_case "prompt uses exact Unicode scalar count" `Quick test_prompt_char_count
      ] )
  ; ( "last projection"
    , [ test_case "a capacity refusal retains only the fork reference on the Codex wire" `Quick test_keeper_reprojects_fork_after_actual_codex_capacity_refusal
      ; test_case "keeper exact content boundaries" `Quick test_keeper_codex_content_boundaries
      ; test_case "late content delta is rejected" `Quick test_codex_content_delta_after_completion_is_rejected
      ] )
  ; ( "tool names"
    , [ test_case "two tools of one name are refused" `Quick
            test_two_dynamic_tools_of_one_name_are_refused
      ] )
  ; ( "images"
    , [ test_case "image reaches the turn input" `Quick
            test_image_reaches_the_turn_input
      ; test_case "two large user images leave the next answer intact" `Quick
            test_large_image_echo_reaches_answer
      ; test_case "only the submitted user images extend the line limit" `Quick
            test_image_echo_bounds
      ; test_case "unsupported media type is rejected" `Quick
            (fun () -> test_unsupported_image_media_type_is_rejected ())
      ; test_case "malformed Base64 image is rejected before client dispatch" `Quick
            (fun () -> test_unsupported_image_media_type_is_rejected
              ~media_type:"image/png" ~base64_data:"%%%" ~expected:"valid Base64" ())
      ] )
  ]
