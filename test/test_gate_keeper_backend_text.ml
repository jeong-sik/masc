open Alcotest
open Masc
open Test_gate_keeper_backend_fixture

let test_keeper_stream_bridge_projects_reasoning_details_delta () =
  let open Agent_core.Types in
  let detail : reasoning_detail =
    { raw = `Assoc [ "text", `String "detail thinking" ]
    ; text = Some "detail thinking"
    }
  in
  let events =
    translate_agent_core_stream_events
      [ ContentBlockDelta
          { index = 0
          ; delta =
              ReasoningDetailsDelta
                { reasoning_content = None; details = [ detail ] }
          }
      ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_thinking_delta {response=_; index; delta };
      Keeper_chat_events.Model_content_activity
        {content_index=0; channel=Model_thinking; state=Content_observed; _} ] ->
      check int "reasoning details index" 0 index;
      check string "reasoning details thinking" "detail thinking" delta
  | _ ->
      failf "unexpected reasoning details events: %s"
        (String.concat ", "
           (List.map
              (function
                | (Keeper_chat_events.Agent_core_thinking_delta _ | Keeper_chat_events.Agent_core_thinking_snapshot _) -> "agent_core_thinking"
                | Keeper_chat_events.Text_delta _ -> "text"
                | Keeper_chat_events.Event_error _ -> "error"
                | _ -> "other")
              events))

(* The activity line is the unseen-to-active transition of a content block, so
   the later deltas of that block add none. An empty first delta does not
   start the block, and a stop ends it once. *)
let test_keeper_stream_bridge_observes_a_content_block_once () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [ ContentBlockDelta { index = 0; delta = ThinkingDelta "think A" }
      ; ContentBlockDelta { index = 0; delta = ThinkingDelta "think B" }
      ; ContentBlockDelta { index = 0; delta = ThinkingDelta "think C" }
      ; ContentBlockStop { index = 0 }
      ; ContentBlockDelta { index = 1; delta = TextDelta "" }
      ; ContentBlockDelta { index = 1; delta = TextDelta "text A" }
      ; ContentBlockDelta { index = 1; delta = TextDelta "text B" }
      ]
  in
  let activity =
    List.filter_map
      (function
        | Keeper_chat_events.Model_content_activity { content_index; channel; state; _ } ->
          Some
            (Printf.sprintf "%d:%s:%s" content_index
               (match channel with
                | Keeper_chat_events.Model_text -> "text"
                | Keeper_chat_events.Model_thinking -> "thinking")
               (match state with
                | Keeper_chat_events.Content_observed -> "observed"
                | Keeper_chat_events.Content_ended -> "ended"))
        | _ -> None)
      events
  in
  check (list string) "one observed per block, one ended per stop"
    [ "0:thinking:observed"; "0:thinking:ended"; "1:text:observed" ]
    activity;
  check (list string) "every text delta is still forwarded"
    [ ""; "text A"; "text B" ]
    (List.filter_map
       (function Keeper_chat_events.Text_delta { text; _ } -> Some text | _ -> None)
       events);
  check int "every thinking delta is still forwarded" 3
    (List.length
       (List.filter
          (function Keeper_chat_events.Agent_core_thinking_delta _ -> true | _ -> false)
          events))

let resolve_canonical_agent_core_stream_events events =
  let acc = Agent_core.Llm_provider.Complete_stream_acc.create_stream_acc () in
  let canonical =
    List.filter_map
      (fun event ->
         match Agent_core.Llm_provider.Complete_stream_acc.resolve_event acc event with
         | Agent_core.Types.Stream_event_accepted event -> Some event
         | Agent_core.Types.Stream_event_suppressed -> None
         | Agent_core.Types.Stream_event_rejected _ ->
           fail "text fixture was rejected by canonical stream state")
      events
  in
  acc, canonical

let translate_canonical_agent_core_stream_events events =
  let _, canonical = resolve_canonical_agent_core_stream_events events in
  translate_agent_core_stream_events canonical

let test_keeper_stream_bridge_text_delta_passthrough_incremental () =
  let open Agent_core.Types in
  let events =
    translate_canonical_agent_core_stream_events
      [
        ContentBlockStart
          { index = 0; content_type = "text"; tool_id = None; tool_name = None };
        ContentBlockDelta { index = 0; delta = TextDelta "Hello" };
        ContentBlockDelta { index = 0; delta = TextDelta "" };
        ContentBlockDelta { index = 0; delta = TextDelta " world" };
        ContentBlockStart
          { index = 1; content_type = "text"; tool_id = None; tool_name = None };
        ContentBlockDelta { index = 1; delta = TextDelta "second block" };
      ]
  in
  check (list string) "incremental deltas pass through in order"
    [ "Hello"; ""; " world"; "second block" ]
    (stream_text_deltas events);
  check (list (option int)) "bridge stamps its allocated scope on every text chunk"
    [Some 0; Some 0; Some 0; Some 0]
    (List.filter_map (function Keeper_chat_events.Text_delta {response; _} ->
       Some (match response with Observed_response owner -> Some owner.response_scope | Server_text -> None) | _ -> None) events)

let test_keeper_stream_pipeline_reconciles_cumulative_snapshot_once () =
  let open Agent_core.Types in
  (* Canonical normalization happens before the bridge. The repeated suffix
     value intentionally equals the first accepted delta ("ha") so a second
     normalization would incorrectly drop it. *)
  let acc, canonical =
    resolve_canonical_agent_core_stream_events
      [ ContentBlockStart
          { index = 0; content_type = "text"; tool_id = None; tool_name = None }
      ; ContentBlockDelta { index = 0; delta = TextDelta "ha" }
      ; ContentBlockDelta { index = 0; delta = TextSnapshot "haha" }
      ]
  in
  let events = translate_agent_core_stream_events canonical in
  check (list string) "cumulative snapshots forward only the new suffix"
    [ "ha"; "ha" ]
    (stream_text_deltas events);
  Agent_core.Llm_provider.Complete_stream_acc.accumulate_event acc
    (MessageDelta { stop_reason = Some EndTurn; usage = None });
  (match Agent_core.Llm_provider.Complete_stream_acc.finalize_stream_acc acc with
   | Ok { content = [ Text "haha" ]; _ } -> ()
   | Ok _ -> fail "canonical final response did not retain both accepted suffixes"
   | Error _ -> fail "canonical cumulative stream failed to finalize")

let test_keeper_stream_pipeline_drops_text_retransmission () =
  let open Agent_core.Types in
  (* A producer explicitly labels reconnect snapshots. Older/equal snapshots
     are safe to suppress; ordinary repeated TextDelta values still append. *)
  let events =
    translate_canonical_agent_core_stream_events
      [
        ContentBlockStart
          { index = 0; content_type = "text"; tool_id = None; tool_name = None };
        ContentBlockDelta { index = 0; delta = TextDelta "Hello" };
        ContentBlockDelta { index = 0; delta = TextDelta " world" };
        ContentBlockDelta { index = 0; delta = TextSnapshot "Hello" };
        ContentBlockDelta { index = 0; delta = TextSnapshot "Hello world" };
        ContentBlockDelta { index = 0; delta = TextDelta " again" };
      ]
  in
  check (list string) "retransmitted prefixes drop, new text still flows"
    [ "Hello"; " world"; " again" ]
    (stream_text_deltas events)

let test_keeper_stream_text_normalization_resets_per_response () =
  let open Agent_core.Types in
  (* Every provider response owns a fresh canonical accumulator. Reusing block
     index 0 in the next response cannot alias the first response's text. *)
  let events =
    translate_canonical_agent_core_stream_events
      [ ContentBlockStart
          { index = 0; content_type = "text"; tool_id = None; tool_name = None }
      ; ContentBlockDelta { index = 0; delta = TextDelta "abcdef" }
      ]
    @ translate_canonical_agent_core_stream_events
        [ ContentBlockStart
            { index = 0; content_type = "text"; tool_id = None; tool_name = None }
        ; ContentBlockDelta { index = 0; delta = TextDelta "abc" }
        ]
  in
  check (list string) "normalization state is response-scoped"
    [ "abcdef"; "abc" ]
    (stream_text_deltas events)

let test_keeper_stream_bridge_text_delta_appends_unrelated_overlap () =
  let open Agent_core.Types in
  (* A delta that shares neither an exact-prefix relation with the accumulated
     text is new content by the deterministic rule and passes through — the
     canonical state never guesses at partial overlaps. *)
  let events =
    translate_canonical_agent_core_stream_events
      [
        ContentBlockStart
          { index = 0; content_type = "text"; tool_id = None; tool_name = None };
        ContentBlockDelta { index = 0; delta = TextDelta "abc" };
        ContentBlockDelta { index = 0; delta = TextDelta "bcd" };
      ]
  in
  check (list string) "non-prefix delta appends verbatim"
    [ "abc"; "bcd" ]
    (stream_text_deltas events)

let rec make_dirs path =
  if not (Sys.file_exists path) then begin
    make_dirs (Filename.dirname path);
    Sys.mkdir path 0o755
  end

(* Two Codex [item/agentMessage/delta] chunks, each carrying half of a
   secret. The turn's stream publishes them onto a bus whose hook appends to
   the operation journal, as a chat request does. What the journal stores and
   what the bus publishes are both redacted, and the text around the secret
   arrives whole. *)
let test_keeper_stream_journal_and_bus_redact_a_secret_split_across_deltas () =
  let open Agent_core.Types in
  let base_dir = temp_base_path "gate-keeper-split-secret" in
  Fun.protect ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ()) (fun () ->
    Eio_main.run @@ fun _env ->
    Eio.Switch.run @@ fun sw ->
    let keeper_name = "split-secret-keeper" in
    let secret = "split-across-codex-deltas-4821" in
    let secret_file = Filename.concat base_dir "secret.txt" in
    make_dirs base_dir;
    Out_channel.with_open_bin secret_file (fun oc -> output_string oc (secret ^ "\n"));
    let redaction =
      Keeper_secret_redaction.snapshot_with_additional_secret_files
        ~redact_identity_scalars:true ~additional_secret_files:[ secret_file ]
        ~base_path:base_dir ~keeper_name
    in
    let first = "Use split-across-" and second = "codex-deltas-4821 for the push." in
    check string "the second half alone passes per-delta redaction" second
      (Keeper_secret_redaction.redact_text redaction second);
    let journal =
      Keeper_chat_event_log.open_journal ~base_dir ~keeper_name
        ~operation_id:"kmsg-split-secret" ()
    in
    let bus =
      Keeper_chat_events.create
        ~recorder:{ sw; record = Keeper_chat_event_log.append_batch journal }
        ()
    in
    let stream =
      turn_stream ~base_dir ~keeper_name ~redaction ~publish:(Keeper_chat_events.publish bus) ()
    in
    feed stream
      [ MessageStart { id = "turn-1"; model = "codex"; usage = None }
      ; ContentBlockDelta { index = 0; delta = TextDelta first }
      ; ContentBlockDelta { index = 0; delta = TextDelta second }
      ; MessageDelta { stop_reason = Some EndTurn; usage = None }
      ; MessageStop
      ];
    let (_ : Keeper_chat_agent_core_stream_bridge.state) = Keeper_turn_stream.close stream in
    Keeper_chat_events.close bus;
    let rec published acc =
      match Keeper_chat_events.subscribe bus with
      | Keeper_chat_events.Next event -> published (event :: acc)
      | Keeper_chat_events.Closed -> List.rev acc
    in
    let journaled =
      match Keeper_chat_event_log.read_journal journal with
      | Ok entries ->
        List.map (fun (entry : Keeper_chat_event_log.journaled_event) -> entry.event) entries
      | Error _ -> fail "the operation journal could not be read back"
    in
    let expected = "Use [REDACTED] for the push." in
    check string "the bus publishes the text redacted" expected
      (String.concat "" (stream_text_deltas (published [])));
    check string "the journal stores the text redacted" expected
      (String.concat "" (stream_text_deltas journaled));
    let journal_bytes =
      read_file
        (Keeper_chat_event_log.journal_path ~base_dir ~keeper_name
           ~operation_id:"kmsg-split-secret")
    in
    check bool "no byte of the journal file holds the secret's second half" false
      (string_contains journal_bytes "codex-deltas-4821"))

let test_keeper_stream_bridge_surfaces_agent_core_message_metadata () =
  let open Agent_core.Types in
  let usage_start =
    { input_tokens = 10;
      output_tokens = 1;
      cache_creation_input_tokens = 3;
      cache_read_input_tokens = 4;
      cost_usd = None }
  in
  let usage_delta =
    { usage_start with output_tokens = 2; cost_usd = Some 0.125 }
  in
  let events =
    translate_agent_core_stream_events
      [
        MessageStart
          { id = "msg-agent_core-1"; model = "gpt-5.5"; usage = Some usage_start };
        MessageDelta
          { stop_reason = Some EndTurn
          ; usage = Some (Agent_core.Types.delta_usage_of_api_usage usage_delta)
          };
        MessageStop;
        Ping;
      ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_stream_message_start
        { content_generation=0; stream_scope = 0; provider_message_id; model; usage = Some start_usage };
      Keeper_chat_events.Agent_core_stream_message_delta
        {content_generation=0; stream_scope = 0; stop_reason = Some stop_reason; usage = Some delta_usage };
      Keeper_chat_events.Agent_core_stream_message_stop {response_generation=0; response_scope=0};
      Keeper_chat_events.Agent_core_stream_ping ] ->
      check string "provider message id" "msg-agent_core-1" provider_message_id;
      check string "model" "gpt-5.5" model;
      check int "start input tokens" 10 start_usage.input_tokens;
      check int "start total tokens" 11
        (Agent_core.Types.total_tokens start_usage);
      check int "cache creation tokens" 3
        start_usage.cache_creation_input_tokens;
      check string "stop reason" "end_turn"
        (Agent_core.Types.stop_reason_to_string stop_reason);
      check (option int) "delta output tokens" (Some 2) delta_usage.output_tokens;
      check (option int) "delta input tokens" (Some 10) delta_usage.input_tokens;
      check (option int) "delta cache read tokens" (Some 4)
        delta_usage.cache_read_input_tokens
  | _ -> fail "expected AGENT_CORE message lifecycle metadata events"

let test_keeper_stream_bridge_terminal_text_state_is_message_scoped () =
  let open Agent_core.Types in
  let message_start id =
    MessageStart { id; model = "provider-model"; usage = None }
  in
  let text_start =
    ContentBlockStart
      { index = 0; content_type = "text"; tool_id = None; tool_name = None }
  in
  let terminal = MessageDelta { stop_reason = Some EndTurn; usage = None } in
  let translate_scoped scoped_events =
    let base_dir = temp_base_path "gate-keeper-terminal-text-scope" in
    Fun.protect ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
      (fun () ->
         List.fold_left
           (fun state (stream_scope, event) ->
              (Keeper_chat_agent_core_stream_bridge.translate ~redact_text:Fun.id
                 ~base_dir ~stream_scope state event).bridge_state)
           (Keeper_chat_agent_core_stream_bridge.empty_state ())
           scoped_events)
  in
  let no_final_text =
    translate_scoped
      [ 0, message_start "intermediate"
      ; 0, text_start
      ; 0, ContentBlockDelta { index = 0; delta = TextDelta "working" }
      ; 0, terminal
      ; 0, MessageStop
      ; 1, message_start "terminal"
      ; 1, terminal
      ; 1, MessageStop
      ]
  in
  check bool "intermediate narration is not terminal text" false
    (Keeper_chat_agent_core_stream_bridge.terminal_message_had_text no_final_text);
  check (option int) "no terminal text has no identified scope" None
    (Keeper_chat_agent_core_stream_bridge.terminal_text_scope no_final_text);
  let _, open_final_text =
    translate_agent_core_stream
      [ message_start "terminal-open"
      ; text_start
      ; ContentBlockDelta { index = 0; delta = TextDelta "approved" }
      ]
  in
  check bool "open terminal message text is observable" true
    (Keeper_chat_agent_core_stream_bridge.terminal_message_had_text open_final_text);
  check (option int) "the open terminal text carries its scope" (Some 0)
    (Keeper_chat_agent_core_stream_bridge.terminal_text_scope open_final_text);
  let open_final_without_text =
    translate_scoped
      [ 0, message_start "intermediate"
      ; 0, text_start
      ; 0, ContentBlockDelta { index = 0; delta = TextDelta "working" }
      ; 0, terminal
      ; 0, MessageStop
      ; 1, message_start "terminal-open-empty"
      ]
  in
  check bool "new open message resets prior text state" false
    (Keeper_chat_agent_core_stream_bridge.terminal_message_had_text
       open_final_without_text);
  let final_text =
    translate_scoped
      [ 0, message_start "reused-provider-id"
      ; 0, text_start
      ; 0, ContentBlockDelta { index = 0; delta = TextDelta "working" }
      ; 0, terminal
      ; 0, MessageStop
      ; 1, message_start "reused-provider-id"
      ; 1, text_start
      ; 1, ContentBlockDelta { index = 0; delta = TextDelta "approved" }
      ; 1, terminal
      ; 1, MessageStop
      ]
  in
  check bool "terminal message text suppresses terminal resend" true
    (Keeper_chat_agent_core_stream_bridge.terminal_message_had_text final_text);
  check (option int) "a reused provider ID does not reuse the terminal stream scope" (Some 1)
    (Keeper_chat_agent_core_stream_bridge.terminal_text_scope final_text)

let test_keeper_stream_bridge_preserves_non_tool_block_lifecycle () =
  let open Agent_core.Types in
  let events =
    translate_agent_core_stream_events
      [
        ContentBlockStart
          { index = 4;
            content_type = "text";
            tool_id = None;
            tool_name = None };
        ContentBlockStop { index = 4 };
      ]
  in
  check bool "no protocol error for non-tool block stop" false
    (has_stream_protocol_error events);
  match events with
  | [ Keeper_chat_events.Agent_core_content_block_start
        { index = start_index; content_type; tool_call_id; tool_call_name };
      Keeper_chat_events.Agent_core_content_block_stop { index = stop_index } ] ->
      check int "start index" 4 start_index;
      check string "content type" "text" content_type;
      check (option string) "tool id" None tool_call_id;
      check (option string) "tool name" None tool_call_name;
      check int "stop index" 4 stop_index
  | _ -> fail "expected non-tool AGENT_CORE block start and stop events"

let test_keeper_stream_bridge_rejects_reasoning_as_public_text () =
  let open Agent_core.Types in
  List.iter (fun content_type ->
    let events = translate_agent_core_stream_events
      [ ContentBlockStart {index=0; content_type; tool_id=None; tool_name=None};
        ContentBlockDelta {index=0; delta=TextDelta "PRIVATE_REASONING_MARKER"} ] in
    check bool "mismatched reasoning never becomes public text" false
      (List.exists (function Keeper_chat_events.Text_delta _ -> true | _ -> false) events);
    check bool "typed protocol failure retained" true
      (List.exists (function Keeper_chat_events.Agent_core_stream_protocol_error _ -> true | _ -> false) events))
    ["thinking"; "reasoning_details"];
  let valid = translate_agent_core_stream_events
    [ ContentBlockStart {index=0; content_type="thinking"; tool_id=None; tool_name=None};
      ContentBlockDelta {index=0; delta=ThinkingDelta "PRIVATE_REASONING_MARKER"};
      ContentBlockDelta {index=0; delta=ThinkingSignatureDelta "signature"};
      ContentBlockStop {index=0};
      ContentBlockStart {index=1; content_type="text"; tool_id=None; tool_name=None};
      ContentBlockDelta {index=1; delta=TextDelta "PUBLIC_ANSWER"} ] in
  check (list string) "valid signature preserves separate answer" ["PUBLIC_ANSWER"]
    (List.filter_map (function Keeper_chat_events.Text_delta {text=text; _} -> Some text | _ -> None) valid);
  check bool "valid reasoning has no protocol error" false
    (List.exists (function Keeper_chat_events.Agent_core_stream_protocol_error _ -> true | _ -> false) valid)

let suites =
  [ ( "streamed text and reasoning"
    , [ test_case "stream bridge projects reasoning details delta" `Quick
            test_keeper_stream_bridge_projects_reasoning_details_delta
      ; test_case "stream bridge observes a content block once" `Quick
            test_keeper_stream_bridge_observes_a_content_block_once
      ; test_case "stream bridge passes through incremental text deltas" `Quick
            test_keeper_stream_bridge_text_delta_passthrough_incremental
      ; test_case "stream pipeline normalizes cumulative text once" `Quick
            test_keeper_stream_pipeline_reconciles_cumulative_snapshot_once
      ; test_case "stream pipeline drops retransmitted text" `Quick
            test_keeper_stream_pipeline_drops_text_retransmission
      ; test_case "stream text normalization resets per response" `Quick
            test_keeper_stream_text_normalization_resets_per_response
      ; test_case "stream bridge appends non-prefix text deltas verbatim" `Quick
            test_keeper_stream_bridge_text_delta_appends_unrelated_overlap
      ; test_case "stream journal and bus redact a secret split across deltas" `Quick
            test_keeper_stream_journal_and_bus_redact_a_secret_split_across_deltas
      ; test_case "stream bridge surfaces AGENT_CORE message metadata" `Quick
            test_keeper_stream_bridge_surfaces_agent_core_message_metadata
      ; test_case "stream bridge scopes terminal text to final message" `Quick
            test_keeper_stream_bridge_terminal_text_state_is_message_scoped
      ; test_case "stream bridge rejects reasoning as public text" `Quick
            test_keeper_stream_bridge_rejects_reasoning_as_public_text
      ; test_case "stream bridge preserves non-tool block lifecycle" `Quick
            test_keeper_stream_bridge_preserves_non_tool_block_lifecycle
      ] )
  ]
