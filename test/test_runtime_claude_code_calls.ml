open Alcotest
open Test_runtime_claude_code_fixture

(* A result-only aggregate is the turn's spend. No assistant frame reported
   usage, so no request's occupancy is known. *)
let test_result_usage_is_carried () =
  with_fixture [ Emit assistant; Emit result_with_usage ] (fun path ->
    match run_fixture path with
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok turn ->
      check bool "no request input without an assistant usage" true
        (Option.is_none turn.usage.latest_request_input);
      (match turn.usage.turn_total with
       | None -> fail "usage block was dropped"
       | Some usage ->
         (* turn_usage keeps the CLI's exclusive wire counts as-is; the
            inclusive normalization happens in the keeper's api_usage
            mapping. The frame's cache_read 42 must survive the parse and
            its absent cache_creation reads as 0 for accounting while
            reported_cache_* preserves wire presence. *)
         check int "input tokens" 123456 usage.input_tokens;
         check int "output tokens" 789 usage.output_tokens;
         check int "cache read carried" 42 usage.cache_read_input_tokens;
         check int "absent cache creation is 0" 0 usage.cache_creation_input_tokens;
         check (option int) "reported cache read carried" (Some 42)
           usage.reported_cache_read_input_tokens;
         check (option int) "absent reported cache creation stays None" None
           usage.reported_cache_creation_input_tokens))
;;

let test_latest_request_input_and_result_total_both_travel () =
  with_fixture
    [ Emit assistant_with_usage_a
    ; Emit assistant_with_usage_b
    ; Emit assistant
    ; Emit result_with_usage
    ]
    (fun path ->
      match run_fixture path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn ->
        (match turn.usage.latest_request_input with
         | Some input ->
           check int "latest counted input, not sum or result total" 200
             input.input_tokens;
           check int "latest cache read" 5 input.cache_read_input_tokens;
           check int "latest absent cache creation" 0
             input.cache_creation_input_tokens;
           check (option int) "latest reported cache read" (Some 5)
             input.reported_cache_read_input_tokens;
           check (option int) "latest absent reported cache creation stays None" None
             input.reported_cache_creation_input_tokens
         | None -> fail "a later uncounted assistant erased the latest request");
        (match turn.usage.turn_total with
         | Some total ->
           check int "spend output is the result frame's" 789 total.output_tokens
         | None -> fail "the counted assistant request replaced the result total"))
;;

let test_child_tool_preserves_root_metadata () =
  let events = ref [] in
  with_fixture
    [Emit parent_tool_assistant; Emit child_tool_assistant; Emit child_tool_result;
     Emit result_with_usage]
    (fun path ->
      match run_fixture ~on_stream_event:(fun event -> events := event :: !events) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn ->
          check string "child model cannot replace the root model" "claude-fixture" turn.model;
          (match turn.usage.latest_request_input with
           | Some input ->
               check int "root request input survives child metadata" 200 input.input_tokens;
               check int "root cache split survives child metadata" 5 input.cache_read_input_tokens
           | None -> fail "root request input was dropped");
          check bool "child native start survives metadata isolation" true
            (List.exists (function Runtime_claude_stream_event.Native_tool_started
                {identity=Some (Call_id "child-read"); _} -> true | _ -> false) !events);
          check bool "child native completion survives metadata isolation" true
            (List.exists (function Runtime_claude_stream_event.Native_tool_finished
                {observation={identity=Some (Call_id "child-read"); _}; _} -> true | _ -> false) !events);
          check bool "turn spend is still reported under the root model" true
            (List.exists (function Runtime_claude_stream_event.Usage_reported {model; usage; _} ->
                model="claude-fixture" && usage.output_tokens=789 | _ -> false) !events));
  let uncounted_root = match Yojson.Safe.from_string parent_tool_assistant with
    | `Assoc fields ->
        let message = match List.assoc "message" fields with
          | `Assoc fields -> `Assoc (List.remove_assoc "usage" fields)
          | _ -> fail "parent fixture has no message object" in
        Yojson.Safe.to_string (`Assoc (("message", message) :: List.remove_assoc "message" fields))
    | _ -> fail "parent fixture is not an object" in
  with_fixture [Emit uncounted_root; Emit child_tool_assistant; Emit child_tool_result; Emit result]
    (fun path -> match run_fixture path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn ->
          check bool "child usage cannot manufacture an unreported root occupancy" true
            (Option.is_none turn.usage.latest_request_input))
;;

let test_child_body_cannot_supply_root_reply () =
  List.iter (fun root_text ->
    List.iter (fun result_member ->
      let terminal = Yojson.Safe.to_string (`Assoc
        (["type", `String "result"; "subtype", `String "success";
          "is_error", `Bool false; "session_id", `String "__SESSION__";
          "uuid", `String "child-body-terminal"] @ result_member)) in
      let events = ref [] in
      let root = if root_text then
        {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-fixture-1","message":{"role":"assistant","model":"claude-fixture","content":[{"type":"redacted_thinking","data":"DO_NOT_EXPOSE_ROOT_REDACTION"},{"type":"text","text":"MASC_CLAUDE_OK"}]}}|}
        else empty_assistant in
      with_fixture
        [Emit parent_tool_assistant; Emit root; Emit child_body_assistant;
         Emit child_tool_result; Emit terminal]
        (fun path ->
          let outcome = run_fixture
            ~on_stream_event:(fun event -> events := event :: !events) path in
          (match outcome with
           | Ok _ when not root_text && result_member <> ["result", `String ""] ->
               fail "missing root result was completed from child content"
           | Ok turn ->
               check string "root text excludes child body"
                 (if root_text then "MASC_CLAUDE_OK" else "") turn.text;
               check string "root model survives child body" "claude-fixture" turn.model;
               (match turn.usage.latest_request_input with
                | Some input -> check int "root input survives child body" 200 input.input_tokens
                | None -> fail "child body erased root input")
           | Error (Runtime_claude_error.Protocol_error {stage="result message"; detail; _})
             when not root_text && result_member <> ["result", `String ""] ->
               check string "child body cannot satisfy missing root result"
                 "successful turn has no text" detail
           | Error error -> fail (Runtime_claude_error.error_to_string error));
          let child_bodies = List.filter_map (function
            | Runtime_claude_stream_event.Child_content_observed
                {invocation=_; observation_id=_; parent_tool_use_id; parent_occurrence; message_id; model; block; channel; text} ->
                check bool "no parent witness outside Native_full" true (Option.is_none parent_occurrence);
                check string "reported child model preserved" "child-model" model;
                Some (parent_tool_use_id, message_id, block, channel, text)
            | _ -> None) (List.rev !events) in
          (match child_bodies with
           | [(parent, message, Runtime_claude_stream_event.Assistant_block {uuid; ordinal=1},
               Runtime_claude_stream_event.Text_content, text);
              (thinking_parent, thinking_message,
               Runtime_claude_stream_event.Assistant_block {uuid=thinking_uuid; ordinal=2},
               Runtime_claude_stream_event.Thinking_content, thinking);
              (empty_parent, empty_message,
               Runtime_claude_stream_event.Assistant_block {uuid=empty_uuid; ordinal=4},
               Runtime_claude_stream_event.Text_content, "")] ->
               List.iter (fun parent -> check string "literal child owner" "parent-agent" parent)
                 [parent; thinking_parent; empty_parent];
               List.iter (fun message -> check (option string) "literal child message"
                   (Some "child-body-message") message) [message; thinking_message; empty_message];
               List.iter (fun uuid -> check string "literal child envelope" "child-body" uuid)
                 [uuid; thinking_uuid; empty_uuid];
               check string "supplied child text preserved" "CHILD_ONLY" text;
               check string "supplied child reasoning preserved" "CHILD_REASONING" thinking
           | _ -> fail "child body lost its supplied payload or exact occurrence");
          check bool "no child text leaks through root text event" true
            (List.for_all (function
              | Runtime_claude_stream_event.Text_delta
                  {text; block=Runtime_claude_stream_event.Assistant_block {uuid="assistant-fixture-1"; ordinal=1}; _} ->
                  text="MASC_CLAUDE_OK"
              | Runtime_claude_stream_event.Text_delta _ -> false
              | Runtime_claude_stream_event.Thinking_delta _ -> false
              | _ -> true) !events);
          check bool "child native start survives body isolation" true
            (List.exists (function Runtime_claude_stream_event.Native_tool_started
              {identity=Some (Runtime_native_tools.Call_id "child-read"); _} -> true
              | _ -> false) !events);
          check bool "child native completion survives body isolation" true
            (List.exists (function Runtime_claude_stream_event.Native_tool_finished
              {observation={identity=Some (Runtime_native_tools.Call_id "child-read"); _}; _} -> true
              | _ -> false) !events)))
      [["result", `String ""]; ["result", `Null]; []]) [false; true]
;;

let test_assistant_parent_provenance_is_required () =
  let fields = match Yojson.Safe.from_string parent_tool_assistant with
    | `Assoc fields -> List.remove_assoc "parent_tool_use_id" fields
    | _ -> fail "assistant fixture is not an object" in
  List.iter (fun parent_fields ->
    let frame = Yojson.Safe.to_string (`Assoc (parent_fields @ fields)) in
    with_fixture [Emit frame; Emit result] (fun path ->
      match run_fixture path with
      | Error (Runtime_claude_error.Protocol_error _) -> ()
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "unattributed or malformed assistant was accepted as root"))
    [[]; ["parent_tool_use_id", `String ""]; ["parent_tool_use_id", `String " "];
     ["parent_tool_use_id", `Bool false]; ["parent_tool_use_id", `Int 0];
     ["parent_tool_use_id", `Assoc []]; ["parent_tool_use_id", `List []];
     ["parent_tool_use_id", `Null; "parent_tool_use_id", `String "parent-agent"]]
;;

(* Recorded from Claude Code 2.1.280 on 2026-09-23: one client turn, two
   provider requests (a Bash round, then the answer). The session id is
   replaced by the fixture placeholder and the init frame keeps only its
   identity fields; every other frame is as the CLI wrote it.

   The assistant frames report output 3 and 2: snapshots taken while each
   response streamed. The result frame reports what the turn spent, 270
   output tokens. Before this, the turn was recorded with output 2. *)
let real_two_request_turn_frames () =
  In_channel.with_open_bin "fixtures/claude_code/cc-2.1.280-two-request-turn.jsonl"
    In_channel.input_all
  |> String.split_on_char '\n'
  |> List.filter (fun line -> String.trim line <> "")
  |> List.map (fun line -> Emit line)
;;

let test_real_two_request_turn_separates_spend_from_occupancy () =
  with_fixture (real_two_request_turn_frames ()) (fun path ->
    match run_fixture ~admission_timeout_s:window_outlasting_process_start_s path with
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok turn ->
      check string "text" "Done." turn.text;
      (match turn.usage.turn_total with
       | None -> fail "the result frame's total was dropped"
       | Some total ->
         check int "spend output is the result frame's 270, not a snapshot" 270
           total.output_tokens;
         check int "spend input" 18 total.input_tokens;
         check int "spend cache read" 40681 total.cache_read_input_tokens;
         check int "spend cache creation" 7734 total.cache_creation_input_tokens);
      (match turn.usage.latest_request_input with
       | None -> fail "the newest request's input was dropped"
       | Some input ->
         check int "occupancy is the second request's input" 8 input.input_tokens;
         check int "occupancy cache read" 22834 input.cache_read_input_tokens;
         check int "occupancy cache creation" 2747 input.cache_creation_input_tokens))
;;

(* The frames of one message with several MASC tool calls. Claude Code 2.1.354
   sends the read-only ones without waiting for the first answer. *)
let mcp_handshake =
  [ Emit_and_read mcp_initialize; Emit_and_read mcp_initialized_notification ]
;;

let mcp_call_as ~request_id ~call_id =
  Printf.sprintf
    {|{"type":"control_request","request_id":"%s","request":{"subtype":"mcp_message","server_name":"masc","message":{"jsonrpc":"2.0","id":"%s","method":"tools/call","params":{"name":"masc_probe","arguments":{}}}}}|}
    request_id
    call_id
;;

let first_call = mcp_call_as ~request_id:"request-1" ~call_id:"call-1"

let second_call = mcp_call_as ~request_id:"request-2" ~call_id:"call-2"

let probe_result : Runtime_claude_turn.dynamic_tool_result =
  { success = true; content = "MASC_TOOL_RESULT"; content_blocks = None; abort_turn = None
  ; on_response_sent = None }
;;

(* A tool does not start a call that was withdrawn. [refused] collects the ones it
   was asked for. *)
let probe_with ?(refused = ref []) execution_mode call : Runtime_claude_turn.dynamic_tool =
  { (probe_tool (ref 0)) with
    execution_mode = (fun _ -> execution_mode)
  ; call =
      (fun ~call_id _ ->
        match Runtime_tool_withdrawal.start (fun () -> call call_id) with
        | Some result -> result
        | None ->
          refused := call_id :: !refused;
          { probe_result with success = false; content = "did not start" })
  }
;;

(* Resolves when the host has read the assistant frame, and so every frame the
   client sent before it. *)
let when_the_assistant_frame_is_read () =
  let read, tell = Eio.Promise.create () in
  let on_stream_event = function
    | Runtime_claude_stream_event.Turn_started _ -> Eio.Promise.resolve tell ()
    | _ -> ()
  in
  read, on_stream_event
;;

(* Waits for what only a host that reads on while a call runs can bring. The
   wait has an end, so a host that stops reading fails the case and does not
   hang it. *)
let await_while_the_host_reads promise =
  Eio.Fiber.first
    (fun () -> Eio.Promise.await promise)
    (fun () ->
       Eio_unix.sleep window_outlasting_process_start_s;
       failwith "the host read nothing while the call ran")
;;

(* The first call ends only after the second has run. A host that answers one
   call before it reads the next request never gets there. *)
let test_calls_sent_together_run_together () =
  let second_ran, tell = Eio.Promise.create () in
  let tool =
    probe_with Agent_core.Tool_contract.Concurrent (fun call_id ->
      if String.equal call_id "call-1"
      then await_while_the_host_reads second_ran
      else Eio.Promise.resolve tell ();
      probe_result)
  in
  with_fixture ~before_initialize_response:mcp_handshake
    [ Emit first_call; Emit second_call; Expect_answer_to "request-2"
    ; Expect_answer_to "request-1"; Emit assistant; Emit result ]
    (fun path ->
       match run_fixture ~dynamic_tools:[ tool ] path with
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok turn -> check int "both calls are counted" 2 turn.dynamic_tool_calls)
;;

(* The call has started, so it finishes. Its answer is not written: the
   delivery mark that follows a write would let the host drop the copy it keeps
   for the next turn. *)
let test_a_withdrawn_running_call_is_not_marked_delivered () =
  let withdrawal_read, on_stream_event = when_the_assistant_frame_is_read () in
  let finished = ref 0 and delivered = ref 0 in
  let tool =
    probe_with Agent_core.Tool_contract.Serial (fun _ ->
      await_while_the_host_reads withdrawal_read;
      incr finished;
      { probe_result with on_response_sent = Some (fun () -> incr delivered) })
  in
  with_fixture ~before_initialize_response:mcp_handshake
    [ Emit first_call; Emit (control_cancel_request "request-1"); Emit assistant; Emit result ]
    (fun path ->
       match run_fixture ~dynamic_tools:[ tool ] ~on_stream_event path with
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok turn ->
         check int "the call finished" 1 !finished;
         check int "its result is not marked delivered" 0 !delivered;
         check int "it counts as a call of the turn" 1 turn.dynamic_tool_calls)
;;

(* A call that has started can still wait for something before its effect, such
   as a judge. The wait ends with the withdrawal. One that did not end would
   fail the handler, so the case ends in any event. *)
let test_a_withdrawn_running_call_stops_waiting () =
  let stopped_waiting = ref false in
  let tool =
    probe_with Agent_core.Tool_contract.Serial (fun _ ->
      let never, (_ : unit Eio.Promise.u) = Eio.Promise.create () in
      stopped_waiting
      := Option.is_none
           (Runtime_tool_withdrawal.wait (fun () -> await_while_the_host_reads never));
      probe_result)
  in
  with_fixture ~before_initialize_response:mcp_handshake
    [ Emit first_call; Emit (control_cancel_request "request-1"); Emit assistant; Emit result ]
    (fun path ->
       match run_fixture ~dynamic_tools:[ tool ] path with
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok _ -> check bool "the wait ended" true !stopped_waiting)
;;

let test_a_withdrawn_waiting_call_does_not_start () =
  let withdrawal_read, on_stream_event = when_the_assistant_frame_is_read () in
  let started = ref [] and refused = ref [] in
  let tool =
    probe_with ~refused Agent_core.Tool_contract.Serial (fun call_id ->
      started := call_id :: !started;
      await_while_the_host_reads withdrawal_read;
      probe_result)
  in
  with_fixture ~before_initialize_response:mcp_handshake
    [ Emit first_call; Emit second_call; Emit (control_cancel_request "request-2")
    ; Emit assistant; Expect_answer_to "request-1"; Emit result ]
    (fun path ->
       match run_fixture ~dynamic_tools:[ tool ] ~on_stream_event path with
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok turn ->
         check (list string) "only the call the client still waits for ran" [ "call-1" ] !started;
         check (list string) "the host hears of the other" [ "call-2" ] !refused;
         check int "only the first is counted" 1 turn.dynamic_tool_calls)
;;

(* The host tells of the start of a call and then makes the call. The client can
   take it back in between. *)
let test_a_call_withdrawn_while_its_start_is_told_is_not_counted () =
  let withdrawal_read, tell = Eio.Promise.create () in
  let on_stream_event = function
    | Runtime_claude_stream_event.Turn_started _ -> Eio.Promise.resolve tell ()
    | Runtime_claude_stream_event.Dynamic_tool_started _ ->
      await_while_the_host_reads withdrawal_read
    | _ -> ()
  in
  let refused = ref [] in
  let tool =
    probe_with ~refused Agent_core.Tool_contract.Serial (fun (_ : string) -> probe_result)
  in
  with_fixture ~before_initialize_response:mcp_handshake
    [ Emit first_call; Emit (control_cancel_request "request-1"); Emit assistant; Emit result ]
    (fun path ->
       match run_fixture ~dynamic_tools:[ tool ] ~on_stream_event path with
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok turn ->
         check (list string) "the host hears of the call" [ "call-1" ] !refused;
         check int "it did not run" 0 turn.dynamic_tool_calls)
;;

(* The client can end its answer while a call that it took back still waits. The
   host hears of that call all the same. *)
let test_a_call_withdrawn_before_the_answer_ended_is_refused () =
  let answer_ended, tell = Eio.Promise.create () in
  let started = ref [] and refused = ref [] in
  let tool =
    probe_with ~refused Agent_core.Tool_contract.Serial (fun call_id ->
      started := call_id :: !started;
      await_while_the_host_reads answer_ended;
      probe_result)
  in
  with_fixture ~before_initialize_response:mcp_handshake
    [ Emit first_call; Emit second_call; Emit (control_cancel_request "request-2")
    ; Emit assistant; Emit result ]
    (fun path ->
       match
         run_fixture ~dynamic_tools:[ tool ]
           ~on_terminal_received:(fun () -> Eio.Promise.resolve tell ()) path
       with
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok _ ->
         check (list string) "only the first call ran" [ "call-1" ] !started;
         check (list string) "the host hears of the other" [ "call-2" ] !refused)
;;

(* The other way to take a call back is the notification of MCP. It comes in a
   control request of its own, and the one that carried the call still waits for
   an answer. *)
let mcp_cancel ~request_id call_id =
  Printf.sprintf
    {|{"type":"control_request","request_id":"%s","request":{"subtype":"mcp_message","server_name":"masc","message":{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"%s"}}}}|}
    request_id
    call_id
;;

let test_calls_cancelled_over_mcp_are_answered () =
  let cancels_read, on_stream_event = when_the_assistant_frame_is_read () in
  let started = ref [] and delivered = ref 0 in
  let tool =
    probe_with Agent_core.Tool_contract.Serial (fun call_id ->
      started := call_id :: !started;
      await_while_the_host_reads cancels_read;
      { probe_result with on_response_sent = Some (fun () -> incr delivered) })
  in
  with_fixture ~before_initialize_response:mcp_handshake
    [ Emit first_call; Emit second_call
    ; Emit (mcp_cancel ~request_id:"cancel-1" "call-1")
    ; Emit (mcp_cancel ~request_id:"cancel-2" "call-2")
    ; Emit assistant
    ; Expect_answer_to "cancel-1"; Expect_answer_to "cancel-2"
    ; Expect_answer_to "request-1"; Expect_answer_to "request-2"
    ; Emit result ]
    (fun path ->
       match run_fixture ~dynamic_tools:[ tool ] ~on_stream_event path with
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok turn ->
         check (list string) "the call that waited did not start" [ "call-1" ] !started;
         check int "the result of the other is not marked delivered" 0 !delivered;
         check int "and only that one is counted" 1 turn.dynamic_tool_calls)
;;

let test_no_call_starts_after_the_host_stops_the_turn () =
  let both_read, on_stream_event = when_the_assistant_frame_is_read () in
  let stop : Runtime_claude_turn.host_stop =
    Terminal_tool_boundary { tool_name = "masc_probe"; outcome = Terminal_completed }
  in
  let started = ref [] and delivered = ref 0 in
  let tool =
    probe_with Agent_core.Tool_contract.Serial (fun call_id ->
      started := call_id :: !started;
      await_while_the_host_reads both_read;
      { probe_result with
        abort_turn = Some stop
      ; on_response_sent = Some (fun () -> incr delivered)
      })
  in
  with_fixture ~before_initialize_response:mcp_handshake
    [ Emit first_call; Emit second_call; Emit assistant; Expect_answer_to "request-1" ]
    (fun path ->
       match run_fixture ~dynamic_tools:[ tool ] ~on_stream_event path with
       | Error (Runtime_claude_error.Stopped_by_host actual) ->
         check bool "the stop the tool returned" true (actual.stop = stop);
         check (list string) "the waiting call never ran" [ "call-1" ] !started;
         check int "the stopping call was answered first" 1 !delivered
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok _ -> fail "a terminal tool did not stop the turn")
;;

(* The client leaves while a call runs. What the call does is under way, so the
   turn ends after it, not in the middle of it. *)
let test_a_client_exit_waits_for_a_running_call () =
  let finished = ref false in
  let tool =
    probe_with Agent_core.Tool_contract.Serial (fun _ ->
      Eio_unix.sleep 0.3;
      finished := true;
      probe_result)
  in
  with_fixture ~before_initialize_response:mcp_handshake [ Emit first_call; Exit ]
    (fun path ->
       match run_fixture ~dynamic_tools:[ tool ] path with
       | Error (Runtime_claude_error.Process_exited _ | Turn_transport_interrupted _) ->
         check bool "the call finished before the turn ended" true !finished
       | Error error -> fail (Runtime_claude_error.error_to_string error)
       | Ok _ -> fail "a client that left completed the turn")
;;

(* The call runs in a fiber of its own, beside one that waits for it. *)
let test_an_interrupt_inside_a_call_keeps_its_cause () =
  let tool =
    probe_with Agent_core.Tool_contract.Serial (fun _ ->
      raise Keeper_operator_interrupt.Operator_interrupt)
  in
  with_fixture ~before_initialize_response:mcp_handshake
    [ Emit first_call; Emit second_call; Emit assistant; Emit result ]
    (fun path ->
       match run_fixture ~dynamic_tools:[ tool ] path with
       | exception exn ->
         check bool "the turn ends with the operator's interrupt" true
           (Keeper_operator_interrupt.is_operator_interrupt exn)
       | Ok _ | Error _ -> fail "an interrupted call did not end the turn")
;;

(* Claude Code waits for each call of a tool that has no hint, and the hint
   says the tool changes nothing: a declaration that depends on the input does
   not say that. *)
let test_read_only_hint_follows_the_declaration () =
  let with_effect call_effect = { (probe_tool (ref 0)) with call_effect } in
  let annotations tool =
    match Runtime_claude_tool_calls.dynamic_tool_spec tool with
    | `Assoc fields -> List.assoc_opt "annotations" fields
    | _ -> None
  in
  let hint = `Assoc [ "readOnlyHint", `Bool true ] in
  let read_only = with_effect Agent_core.Tool.(Always Read_only) in
  let changing = with_effect Agent_core.Tool.(Always Effect_possible) in
  check bool "every call reads" true (annotations read_only = Some hint);
  check bool "a call can change something" true (annotations changing = None);
  check bool "it depends on the input" true
    (annotations (with_effect (Agent_core.Tool.By_input (fun _ -> Agent_core.Tool.Read_only)))
     = None);
  check int "the hint is counted in the surface size"
    (String.length (Yojson.Safe.to_string hint))
    (Runtime_claude_tool_calls.dynamic_tool_bytes [ read_only ]
     - Runtime_claude_tool_calls.dynamic_tool_bytes [ changing ])
;;

let test_dynamic_tool_abort_stops_the_provider_loop () =
  let response_writes = ref 0 in
  let tool : Runtime_claude_turn.dynamic_tool =
    { name = "masc_probe"
    ; description = "Abort the provider loop"
    ; input_schema = `Assoc [ "type", `String "object" ]
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id:_ _ ->
          { success = false
          ; content = "same deterministic failure"
          ; content_blocks = None
          ; on_response_sent = Some (fun () -> incr response_writes)
          ; abort_turn =
              Some
                (Terminal_tool_boundary
                   { tool_name = "masc_probe"; outcome = Terminal_completed })
          })
    }
  in
  with_fixture
    [ Emit_and_read mcp_initialize
    ; Emit_and_read mcp_initialized_notification
    ; Emit_and_read mcp_list
    ; Emit_and_read mcp_call
    ]
    (fun path ->
      match run_fixture ~dynamic_tools:[ tool ] path with
      | Error
          (Runtime_claude_error.Stopped_by_host
            { stop = Terminal_tool_boundary { tool_name; _ }; _ }) ->
        check int "host stop follows complete response write" 1 !response_writes;
        check string "tool" "masc_probe" tool_name
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ -> fail "dynamic tool abort did not stop the Claude turn")
;;

let test_dynamic_tool_callback ?worker_pool ?(content = "MASC_TOOL_RESULT")
    ?content_blocks ?(expected_writes = 1) ?(observer_raises = false) () =
  let response_writes = ref 0 in
  let observed_call_id = ref None in
  let observed_input = ref `Null in
  let tool : Runtime_claude_turn.dynamic_tool =
    { name = "masc_probe"
    ; description = "Return a fixture marker"
    ; input_schema =
        `Assoc
          [ "type", `String "object"
          ; "properties", `Assoc [ "marker", `Assoc [ "type", `String "string" ] ]
          ]
    ; loading = Runtime_official_client_tool.On_demand
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
        (fun ~call_id input ->
          observed_call_id := Some call_id;
          observed_input := input;
          { success = true; content; content_blocks; abort_turn = None;
            on_response_sent = Some (fun () ->
              incr response_writes;
              if observer_raises then invalid_arg "delivery fixture observer failure") })
    }
  in
  with_fixture
    [ Emit_and_read mcp_initialize
    ; Emit_and_read mcp_initialized_notification
    ; Emit_and_read mcp_list
    ; Emit_and_read mcp_call
    ; Emit assistant
    ; Emit result
    ]
    (fun path ->
      match run_fixture ?worker_pool ~dynamic_tools:[ tool ] path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn ->
        check int "only the exact projectable response records its complete write" expected_writes !response_writes;
        check int "measured calls" 1 turn.dynamic_tool_calls;
        check (option string) "call id" (Some "call-1") !observed_call_id;
        check string
          "arguments"
          {|{"marker":"from-claude"}|}
          (Yojson.Safe.to_string !observed_input))
;;

let test_response_observer_requires_original_projection () =
  let image = Llm_provider.Types.Image
    {media_type = "image/tiff"; source = Llm_provider.Types.Base64 "AAAA"} in
  List.iter (fun (content, content_blocks, expected_writes) ->
    test_dynamic_tool_callback ~content ~content_blocks ~expected_writes ())
    ["invalid\255", [Llm_provider.Types.Text "invalid\255"], 0;
     "unsupported image fallback", [image], 0;
     "unused fallback\255", [Llm_provider.Types.Text "authoritative original"], 1]
;;

(* An answer can hold megabytes of image. It is checked, printed and checked
   again for the observer on the pool, and it still reaches the client whole. *)
let test_a_tool_answer_is_prepared_on_the_pool () =
  let image =
    Llm_provider.Types.Image { media_type = "image/png"; source = Llm_provider.Types.Base64 "AAAA" }
  in
  let jobs suffix =
    let open Yojson.Safe.Util in
    let lanes = Pool_wait.to_json () in
    [ "read"; "background" ]
    |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
    |> List.filter (fun job -> String.ends_with ~suffix (job |> member "name" |> to_string))
    |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
  in
  let prepared = [ "project_content"; "encode"; "response_observer" ] in
  let before = List.map jobs prepared in
  test_dynamic_tool_callback ~worker_pool:true ~content_blocks:[ image ] ();
  List.iter2
    (fun name before -> check bool name true (jobs name > before))
    prepared before
;;

let test_distinct_native_calls_are_not_replay () =
  let second = match Yojson.Safe.from_string native_tool_assistant with
    | `Assoc fields ->
        let message = match List.assoc "message" fields with
          | `Assoc message ->
              let content = match List.assoc "content" message with
                | `List [`Assoc tool] -> `List [`Assoc (("id", `String "native-call-2") :: List.remove_assoc "id" tool)]
                | _ -> fail "native fixture content" in
              `Assoc (("content", content) :: List.remove_assoc "content" message)
          | _ -> fail "native fixture message" in
        Yojson.Safe.to_string (`Assoc (("uuid", `String "assistant-native-2") ::
          ("message", message) :: List.remove_assoc "uuid" (List.remove_assoc "message" fields)))
    | _ -> fail "native fixture envelope" in
  let seen = ref [] in
  with_fixture [Emit native_tool_assistant; Emit native_tool_assistant;
    Emit second; Emit second; Emit assistant; Emit result]
    (fun path -> match run_fixture ~on_stream_event:(fun event -> seen := event :: !seen) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok _ ->
          let calls = List.rev !seen |> List.filter_map (function
            | Runtime_claude_stream_event.Native_tool_started observation -> Runtime_native_tools.call_id observation
            | _ -> None) in
          check (list string) "equal tool/input with distinct occurrence emits both starts"
            ["native-call-1"; "native-call-2"] calls)
;;

let test_task_telemetry_identity_and_counter_validation () =
  let start = task_wire ~uuid:"valid-start" "task_started" task_start_payload in
  let progress = task_wire ~uuid:"valid-progress" "task_progress" (task_progress_payload (`Int 0)) in
  let duplicate_subtype subtype = match Yojson.Safe.from_string start with
    | `Assoc fields -> Yojson.Safe.to_string (`Assoc (("subtype",`String subtype)::fields))
    | _ -> fail "object fixture expected" in
  let blank_identities = List.concat_map (fun key ->
    List.map (fun blank -> replace_wire_field key (`String blank) start) ["";" \t\n"])
    ["task_id";"run_id";"uuid";"tool_use_id";"parent_task_id";"session_id"] in
  let check_frames frames expected =
    let events = ref [] in
    with_fixture (List.map (fun frame -> Emit frame) (frames @ [assistant;result])) (fun path ->
      match run_fixture ~native:Runtime_native_tools.Native_full
        ~on_stream_event:(fun event -> events := event :: !events) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn ->
          check string "malformed task does not fail root turn" "MASC_CLAUDE_OK" turn.text;
          check (list string) "only corrected telemetry publishes" expected
            (task_observations (List.rev !events) |> List.map
              (fun (o:Runtime_claude_native_work.native_task_observation) -> o.uuid))) in
  List.iter (fun malformed ->
    check_frames [parent_tool_assistant;malformed] [];
    check_frames [parent_tool_assistant;malformed;start] ["valid-start"])
    (duplicate_subtype "task_started" :: duplicate_subtype "task_progress" :: blank_identities);
  List.iter (fun value ->
    let malformed = replace_wire_field "awaited" value start in
    check_frames [parent_tool_assistant;malformed] [];
    check_frames [parent_tool_assistant;malformed;
      replace_wire_field "awaited" (`Bool true) start] ["valid-start"])
    [`Null;`String "true";`Int 1;`Assoc [];`List []];
  let ended timestamp = task_wire ~uuid:"valid-end" "task_updated"
    ["patch", `Assoc ["end_time", `Int timestamp]] in
  check_frames [parent_tool_assistant;start;ended (-1)] ["valid-start"];
  check_frames [parent_tool_assistant;start;ended (-1);ended 0]
    ["valid-start";"valid-end"];
  List.iter (fun key ->
    let counts = ["total_tokens",`Int 0;"tool_uses",`Int 0;"duration_ms",`Int 0] in
    let usage = `Assoc ((key,`Int (-1))::List.remove_assoc key counts) in
    let malformed_progress = replace_wire_field "usage" usage progress in
    let terminal = task_wire ~uuid:"valid-terminal" "task_notification"
      (("usage",`Assoc counts)::task_terminal_payload "completed") in
    let malformed_terminal = replace_wire_field "usage" usage terminal in
    check_frames [parent_tool_assistant;start;malformed_progress;malformed_terminal]
      ["valid-start"];
    check_frames [parent_tool_assistant;start;malformed_progress;progress;
      malformed_terminal;terminal] ["valid-start";"valid-progress";"valid-terminal"])
    ["total_tokens";"tool_uses"]
;;

let test_task_clock_values_and_replay () =
  let progress task_id uuid value = task_wire ~task_id ~uuid "task_progress"
    ["description",`String "clock observation";"usage",`Assoc
      ["total_tokens",`Int 3;"tool_uses",`Int 2;"duration_ms",value]] in
  let pause task_id uuid value = task_wire ~task_id ~uuid "task_updated"
    ["patch",`Assoc ["total_paused_ms",value]] in
  let terminal task_id uuid value = task_wire ~task_id ~uuid "task_notification"
    (("usage",`Assoc ["total_tokens",`Int 3;"tool_uses",`Int 2;"duration_ms",value])
      :: task_terminal_payload "completed") in
  let check_frames frames expected =
    let events = ref [] in
    with_fixture (List.map (fun frame -> Emit frame)
      (parent_tool_assistant :: agent_launch_result "parent-agent" :: frames
       @ [assistant;result_with_usage])) (fun path ->
      match run_fixture ~native:Runtime_native_tools.Native_full
        ~on_stream_event:(fun event -> events := event :: !events) path with
      | Error error -> fail (Runtime_claude_error.error_to_string error)
      | Ok turn ->
          check string "task clocks preserve root body" "MASC_CLAUDE_OK" turn.text;
          check string "task clocks preserve root model" "claude-fixture" turn.model;
          check (option int) "task clocks preserve root usage" (Some 123456)
            (Option.map (fun (u:Runtime_claude_turn.turn_usage) -> u.input_tokens) turn.usage.turn_total);
          let actual = task_observations (List.rev !events) |> List.map
            (fun (o:Runtime_claude_native_work.native_task_observation) ->
              check string "clock keeps original native owner" "parent-agent" o.owner.call_id;
              check string "clock keeps original envelope" "parent-assistant" o.owner.call_envelope_uuid;
              let value = match o.event with
                | Task_registered _ -> None
                | Task_patched {total_paused_ms;_} -> total_paused_ms
                | Task_progress_reported {usage;_}
                | Task_terminal_reported {usage=Some usage;_} ->
                    check int "clock does not replace token count" 3 usage.total_tokens;
                    check int "clock does not replace tool count" 2 usage.tool_uses;
                    Some usage.duration_ms
                | Task_terminal_reported {usage=None;_} -> fail "clock usage missing" in
              o.uuid,(value,o.boundary=Task_terminal_observed)) in
          check (list (pair string (pair (option int) bool)))
            "exact signed clock facts, replay and task boundary" expected actual;
          check int "tasks do not reopen or finish the native call" 1
            (List.length (List.filter (function Runtime_claude_stream_event.Native_tool_finished _ -> true | _ -> false) !events));
          check int "only root result finishes the turn" 1
            (List.length (List.filter (function Runtime_claude_stream_event.Turn_finished _ -> true | _ -> false) !events))) in
  let cases = [`Int (-1),-1;`Float (-1.),-1;`Int 0,0;`Int 17,17;
    `Int (-9_007_199_254_740_991),-9_007_199_254_740_991;
    `Float (-9_007_199_254_740_991.),-9_007_199_254_740_991;
    `Int 9_007_199_254_740_991,9_007_199_254_740_991] in
  let frames, expected = List.mapi (fun index (value,clock) ->
    let task = Printf.sprintf "signed-clock-%d" index in
    let start = task^"-start" and p = task^"-progress" and u = task^"-pause"
        and stop = task^"-terminal" in
    [task_wire ~task_id:task ~uuid:start "task_started" task_start_payload;
     progress task p value;progress task p value;progress task p (`Int 9);
     pause task u value;pause task u value;pause task u (`Int 9);
     terminal task stop value;terminal task stop value;terminal task stop (`Int 9);
     progress task (task^"-after-terminal") (`Int (-1))],
    [start,(None,false);p,(Some clock,false);u,(Some clock,false);stop,(Some clock,true)]) cases
    |> List.split in
  check_frames (List.concat frames) (List.concat expected);
  let malformed = [`Int (-9_007_199_254_740_992);`Int 9_007_199_254_740_992;
    `Float (-0.5);`Float 0.5;`String "-1";`Null] in
  let frames, expected = List.mapi (fun index invalid ->
    let task = Printf.sprintf "malformed-clock-%d" index in
    let start = task^"-start" and p = task^"-progress" and u = task^"-pause"
        and stop = task^"-terminal" in
    [task_wire ~task_id:task ~uuid:start "task_started" task_start_payload;
     progress task p invalid;pause task u invalid;terminal task stop invalid;
     progress task p (`Int (-1));pause task u (`Int (-1));terminal task stop (`Int (-1))],
    [start,(None,false);p,(Some (-1),false);u,(Some (-1),false);stop,(Some (-1),true)]) malformed
    |> List.split in
  check_frames (List.concat frames) (List.concat expected)
;;

let suites =
  [ ( "calls and usage"
    , [ test_case "calls sent together run together" `Quick
            test_calls_sent_together_run_together
      ; test_case "a withdrawn running call is not marked delivered" `Quick
            test_a_withdrawn_running_call_is_not_marked_delivered
      ; test_case "a withdrawn running call stops waiting" `Quick
            test_a_withdrawn_running_call_stops_waiting
      ; test_case "a withdrawn waiting call does not start" `Quick
            test_a_withdrawn_waiting_call_does_not_start
      ; test_case "a call withdrawn while its start is told is not counted" `Quick
            test_a_call_withdrawn_while_its_start_is_told_is_not_counted
      ; test_case "a call withdrawn before the answer ended is refused" `Quick
            test_a_call_withdrawn_before_the_answer_ended_is_refused
      ; test_case "calls cancelled over MCP are answered" `Quick
            test_calls_cancelled_over_mcp_are_answered
      ; test_case "no call starts after the host stops the turn" `Quick
            test_no_call_starts_after_the_host_stops_the_turn
      ; test_case "a client exit waits for a running call" `Quick
            test_a_client_exit_waits_for_a_running_call
      ; test_case "an interrupt inside a call keeps its cause" `Quick
            test_an_interrupt_inside_a_call_keeps_its_cause
      ; test_case "the read-only hint follows the declaration" `Quick
            test_read_only_hint_follows_the_declaration
      ; test_case "distinct native starts survive replay suppression" `Quick test_distinct_native_calls_are_not_replay
      ; test_case "task identities and counters reject malformed telemetry" `Quick
            test_task_telemetry_identity_and_counter_validation
      ; test_case "task signed clocks preserve values and UUID replay" `Quick
            test_task_clock_values_and_replay
      ; test_case "result usage is carried" `Quick test_result_usage_is_carried
      ; test_case "latest request input and result total both travel" `Quick
            test_latest_request_input_and_result_total_both_travel
      ; test_case "child tool preserves root model and request input" `Quick
            test_child_tool_preserves_root_metadata
      ; test_case "child body cannot supply root reply" `Quick
            test_child_body_cannot_supply_root_reply
      ; test_case "assistant parent provenance is required" `Quick
            test_assistant_parent_provenance_is_required
      ; test_case "real two-request turn separates spend from occupancy" `Quick
            test_real_two_request_turn_separates_spend_from_occupancy
      ] )
  ; ( "response delivery"
    , [ test_case "ordinary response writes once" `Quick
            (fun () -> test_dynamic_tool_callback ())
      ; test_case "a tool answer is prepared on the pool" `Quick
            test_a_tool_answer_is_prepared_on_the_pool
      ; test_case "projection substitution is not original delivery" `Quick
            test_response_observer_requires_original_projection
      ; test_case "observer failure does not undo a written response" `Quick
            (fun () -> test_dynamic_tool_callback ~observer_raises:true ())
      ; test_case "host stop follows response write" `Quick
            test_dynamic_tool_abort_stops_the_provider_loop
      ] )
  ]
