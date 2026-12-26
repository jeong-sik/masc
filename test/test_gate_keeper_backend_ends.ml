open Alcotest
open Masc
open Test_gate_keeper_backend_fixture

module K = Keeper_chat_store

let json_string_field key = function
  | Some (`Assoc fields) ->
    (match List.assoc_opt key fields with
     | Some (`String value) -> value
     | _ -> "")
  | Some _ | None -> ""

let test_stream_protocol_error_summary_includes_diagnostics () =
  let error : Keeper_chat_events.stream_protocol_error =
    { kind = Keeper_chat_events.Tool_args_without_start
    ; quarantined_occurrence =
        Some
          { stream_scope = 3
          ; provider_message_id = None
          ; block_index = 2
          }
    ; index = Some 2
    ; tool_call_id = Some "tc-1"
    ; event_type = Some "response.future"
    ; reason = Some "tool argument delta arrived before tool start"
    ; raw_bytes = Some 7
    }
  in
  let summary = Keeper_chat_events.stream_protocol_error_summary error in
  check bool "kind" true (string_contains summary "tool_args_without_start");
  check bool "quarantined occurrence" true
    (string_contains summary "quarantined_occurrence=3/2");
  check bool "index" true (string_contains summary "index=2");
  check bool "tool id" true (string_contains summary "tool_call_id=tc-1");
  check bool "event type" true
    (string_contains summary "event_type=response.future");
  check bool "reason" true
    (string_contains summary "tool argument delta arrived before tool start");
  check bool "raw bytes" true (string_contains summary "raw_bytes=7");
  match Keeper_chat_events.stream_protocol_error_to_json error with
  | `Assoc fields ->
    (match List.assoc_opt "quarantined_occurrence" fields with
     | Some (`Assoc occurrence) ->
       check (option int) "wire scope" (Some 3)
         (match List.assoc_opt "toolStreamScope" occurrence with
          | Some (`Int value) -> Some value
          | Some _ | None -> None);
       check (option int) "wire block" (Some 2)
         (match List.assoc_opt "toolCallBlockIndex" occurrence with
          | Some (`Int value) -> Some value
          | Some _ | None -> None)
     | Some _ | None -> fail "typed quarantine was missing from protocol JSON")
  | _ -> fail "stream protocol error JSON is not an object"

let test_keeper_stream_bridge_surfaces_unknown_and_incomplete_events () =
  let open Agent_core.Types in
  let unknown_then_incomplete =
    translate_agent_core_stream_events
      [
        SSEUnknownEventType { event_type = "response.future"; raw = "{\"x\":1}" };
        StreamIncomplete { reason = "max_output_tokens" };
      ]
  in
  (match unknown_then_incomplete with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind = unknown_kind; event_type = Some event_type; _ } ] ->
      check string "unknown kind" "sse_unknown_event_type"
        (Keeper_chat_events.stream_protocol_error_kind_to_string unknown_kind);
      check string "unknown event type" "response.future" event_type
  | _ -> fail "expected the first unknown provider event to freeze its stream");
  let incomplete =
    translate_agent_core_stream_events
      [ StreamIncomplete { reason = "max_output_tokens" } ]
  in
  match incomplete with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind = incomplete_kind; reason = Some reason; _ } ] ->
      check string "incomplete kind" "sse_stream_incomplete"
        (Keeper_chat_events.stream_protocol_error_kind_to_string incomplete_kind);
      check string "incomplete reason stays visible" "max_output_tokens" reason
  | _ -> fail "expected one typed protocol error for an incomplete provider stream"

let test_keeper_stream_bridge_attempt_failures_are_not_turn_terminals () =
  let open Agent_core.Types in
  let provider_kind = Agent_core.Llm_provider.Provider_kind.Gemini in
  let failures =
    [ ( "sse_error"
      , SSEError
          { message = "no credits"
          ; error_type = Some "insufficient_quota"
          ; provider_status = None
          ; report = Provider_stated
          ; raw = "{}"
          } )
    ; "ndjson_error", NDJSONError { message = "rejected"; error_type = None; raw = "{}" }
    ; "sse_parse_failed", SSEParseFailed { raw = "garbage"; reason = "not json" }
    ; ( "sse_undeclared_reasoning_member"
      , SSEUndeclaredReasoningMember
          { declared = "reasoning_content"; member = "reasoning"; raw = "{}" } )
    ; "ndjson_parse_failed", NDJSONParseFailed { raw = "garbage"; reason = "not json" }
    ; "sse_unknown_event_type", SSEUnknownEventType { event_type = "response.future"; raw = "{}" }
    ; "sse_unsupported_part", SSEUnsupportedPart { provider_kind; part = "inline_data"; raw = "{}" }
    ; "sse_unsupported_response", SSEUnsupportedResponse { provider_kind; response = "prompt_feedback"; raw = "{}" }
    ; "sse_stream_incomplete", StreamIncomplete { reason = "max_output_tokens" }
    ; "sse_timeout", Timeout "idle timeout after 120.0s"
    ]
  in
  List.iter
    (fun (label, failure) ->
       let events = translate_agent_core_stream_events [ failure ] in
       (* The turn driver may move to the next lane candidate after any of
          these; only the turn's Completion path may end the turn. A terminal
          here ended the Dashboard adapter mid-turn and, 512 events later,
          wedged the publisher (msx-retro-mania, 2026-09-13). *)
       check bool (label ^ " publishes no turn terminal") false
         (List.exists
            (function
              | Keeper_chat_events.Event_error _ | Keeper_chat_events.Run_finished _ -> true
              | _ -> false)
            events);
       let kinds = stream_protocol_error_kinds events in
       check bool (label ^ " stays visible as its own typed protocol error") true
         (kinds <> [] && List.for_all (String.equal label) kinds))
    failures

(* An incomplete stream is the provider's own failure report. When
   that attempt was the last one, the Completion path's [fail_stream] finds the
   scope already cut and adds nothing: one kind on the wire, not that kind plus
   a second [sse_stream_incomplete]. An open tool block is quarantined once,
   under the failure's own kind, ahead of the bare diagnosis. The scope may
   still close normally afterwards (the OpenAI Responses parser reports
   [response.incomplete] and then the terminal), so the terminal events of a
   cut scope are still projected and add no diagnosis. *)
type cut_stream_shape =
  | Without_tool
  | With_open_tool

let test_keeper_stream_bridge_cut_stream_is_diagnosed_once () =
  let open Agent_core.Types in
  let diagnoses events =
    List.filter
      (function
        | Keeper_chat_events.Agent_core_stream_protocol_error _ -> true
        | _ -> false)
      events
  in
  let terminal =
    [ MessageDelta { stop_reason = Some MaxTokens; usage = None }; MessageStop ]
  in
  List.iter
    (fun (label, kind, failure) ->
       let tool_call_id = "tc-" ^ label in
       let open_tool =
         [ ContentBlockStart
             { index = 0
             ; content_type = "tool_use"
             ; tool_id = Some tool_call_id
             ; tool_name = Some "keeper_memory_search"
             }
         ; ContentBlockDelta { index = 0; delta = InputJsonDelta "{\"q\":" }
         ]
       in
       List.iter
         (fun (shape, prefix) ->
            let shape_name =
              match shape with
              | Without_tool -> label ^ " without a tool"
              | With_open_tool -> label ^ " with an open tool"
            in
            let events, state =
              translate_agent_core_stream (prefix @ [ failure ] @ terminal)
            in
            (match shape, diagnoses events with
             | ( Without_tool
               , [ Keeper_chat_events.Agent_core_stream_protocol_error
                     { kind = reported; quarantined_occurrence = None; _ }
                 ] )
               when reported = kind -> ()
             | ( With_open_tool
               , [ Keeper_chat_events.Agent_core_stream_protocol_error
                     { kind = first
                     ; tool_call_id = Some quarantined
                     ; quarantined_occurrence = Some _
                     ; _
                     }
                 ; Keeper_chat_events.Agent_core_stream_protocol_error
                     { kind = second; quarantined_occurrence = None; _ }
                 ] )
               when first = kind && second = kind
                    && String.equal quarantined tool_call_id -> ()
             | (Without_tool | With_open_tool), _ ->
               fail (shape_name ^ ": not diagnosed exactly once under its own kind"));
            check bool (shape_name ^ ": the cut scope still delivers its terminal") true
              (List.exists
                 (function
                   | Keeper_chat_events.Agent_core_stream_message_delta _ -> true
                   | _ -> false)
                 events
               && List.exists
                    (function
                      | Keeper_chat_events.Agent_core_stream_message_stop _ -> true
                      | _ -> false)
                    events);
            let after_terminal =
              Keeper_chat_agent_core_stream_bridge.fail_stream state
                ~reason:"stream ended before completion"
            in
            check (list string)
              (shape_name ^ ": fail_stream adds nothing after the cut") []
              (stream_protocol_error_kinds
                 after_terminal.Keeper_chat_agent_core_stream_bridge.chat_events))
         [ Without_tool, []; With_open_tool, open_tool ])
    [ ( "sse_stream_incomplete"
      , Keeper_chat_events.Sse_stream_incomplete
      , StreamIncomplete { reason = "max_output_tokens" } )
    ]

let test_keeper_stream_bridge_surfaces_unsupported_provider_shapes () =
  let open Agent_core.Types in
  let provider_kind = Agent_core.Llm_provider.Provider_kind.Gemini in
  let part_raw = "{\"inlineData\":{}}" in
  let response_raw = "{\"promptFeedback\":{}}" in
  let part_events =
    translate_agent_core_stream_events
      [ SSEUnsupportedPart
          { provider_kind; part = "inline_data"; raw = part_raw }
      ]
  in
  (match part_events with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind = part_kind
        ; event_type = Some "inline_data"
        ; reason = Some "gemini.part.inline_data"
        ; raw_bytes = Some part_bytes
        ; _
        }
    ] ->
      check string "unsupported part kind" "sse_unsupported_part"
        (Keeper_chat_events.stream_protocol_error_kind_to_string part_kind);
      check int "unsupported part raw bytes" (String.length part_raw) part_bytes
  | _ -> fail "expected one typed unsupported provider part");
  let response_events =
    translate_agent_core_stream_events
      [ SSEUnsupportedResponse
          { provider_kind; response = "prompt_feedback"; raw = response_raw }
      ]
  in
  match response_events with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind = response_kind
        ; event_type = Some "prompt_feedback"
        ; reason = Some "gemini.response.prompt_feedback"
        ; raw_bytes = Some response_bytes
        ; _
        }
    ] ->
      check string "unsupported response kind" "sse_unsupported_response"
        (Keeper_chat_events.stream_protocol_error_kind_to_string response_kind);
      check int "unsupported response raw bytes" (String.length response_raw)
        response_bytes
  | _ -> fail "expected one typed unsupported provider response"

let test_keeper_stream_bridge_preserves_ndjson_parse_failure () =
  let open Agent_core.Types in
  let raw = "not-json" in
  let reason = "ollama_ndjson_chunk_parse_failure" in
  let events =
    translate_agent_core_stream_events [ NDJSONParseFailed { raw; reason } ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind; reason = Some actual_reason; raw_bytes = Some actual_bytes; _ } ] ->
      check string "NDJSON kind" "ndjson_parse_failed"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check string "NDJSON reason" reason actual_reason;
      check int "NDJSON raw bytes" (String.length raw) actual_bytes
  | _ -> fail "expected NDJSON parse failure to remain one typed protocol error"

let test_keeper_stream_bridge_preserves_ndjson_provider_error () =
  let open Agent_core.Types in
  let message = "request rejected" in
  let raw = "{\"error\":\"request rejected\"}" in
  let events =
    translate_agent_core_stream_events
      [ NDJSONError
          { message; error_type = Some "rate_limit_exceeded"; raw } ]
  in
  match events with
  | [ Keeper_chat_events.Agent_core_stream_protocol_error
        { kind
        ; event_type = Some actual_error_type
        ; reason = Some actual_reason
        ; raw_bytes = Some actual_bytes
        ; _
        } ] ->
      check string "NDJSON provider error kind" "ndjson_error"
        (Keeper_chat_events.stream_protocol_error_kind_to_string kind);
      check string "NDJSON provider error type" "rate_limit_exceeded"
        actual_error_type;
      check string "NDJSON provider error reason" message actual_reason;
      check int "NDJSON provider error raw bytes" (String.length raw) actual_bytes
  | _ -> fail "expected NDJSON provider error to remain one typed protocol error"

let check_attachment_payload_reference ~base_dir ~raw_bytes (att : K.attachment) =
  match Attachment_store.parse_id att.K.id with
  | Ok sha256 ->
      check string "persisted attachment data is canonical URL"
        (Attachment_store.url_of_id att.K.id) att.K.data;
      check int "attachment retains raw byte count"
        (String.length raw_bytes) att.K.size;
      let store = Attachment_store.create ~base_path:base_dir in
      (match Attachment_store.get_bytes_by_sha256 store ~sha256 with
       | Ok (Some stored) ->
           check string "Attachment_store retrieves exact raw bytes" raw_bytes stored
       | Ok None -> fail "persisted attachment bytes missing from Attachment_store"
       | Error err -> fail (Attachment_store.get_error_to_string err))
  | Error detail ->
      failf "persisted attachment has non-canonical Attachment_store id %S: %s"
        att.K.id detail

let test_keeper_chat_history_persists_attachment_refs_not_raw_media () =
  let base_dir = temp_base_path "gate-keeper-media-history" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "multimodal-history-keeper" in
      let raw_bytes = "\x89PNG\r\n\x1a\nSECRET_RAW_MEDIA" in
      let raw_media = "data:image/png;base64," ^ Base64.encode_string raw_bytes in
      K.append_turn ~base_dir ~keeper_name
        ~user_content:"describe this"
        ~user_attachments:
          [
            {
              K.id = "att-img";
              att_type = Attachment_store.Image;
              name = "screen.png";
              size = String.length raw_bytes;
              mime_type = "image/png";
              data = raw_media;
            width = None;
        height = None;
      };
          ]
        ~assistant_content:"looks like a dashboard"
        ();
      let path =
        Filename.concat
          (Filename.concat
             (Common.masc_dir_from_base_path ~base_path:base_dir)
             "keeper_chat")
          (keeper_name ^ ".jsonl")
      in
      let persisted = read_file path in
      check bool "raw media omitted from jsonl" false
        (string_contains persisted raw_media);
      match K.load ~base_dir ~keeper_name with
      | user :: _ -> (
          match user.K.attachments with
          | Some [ att ] ->
              check_attachment_payload_reference ~base_dir ~raw_bytes att
          | _ -> fail "expected one persisted attachment")
      | [] -> fail "expected persisted chat messages")

let test_keeper_chat_user_only_persists_attachment_refs_not_raw_media () =
  let base_dir = temp_base_path "gate-keeper-media-user-only-history" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "multimodal-user-only-history-keeper" in
      let raw_bytes = "\x89PNG\r\n\x1a\nSECRET_RAW_MEDIA" in
      let raw_media = "data:image/png;base64," ^ Base64.encode_string raw_bytes in
      K.append_user_message ~base_dir ~keeper_name
        ~content:"inspect this"
        ~attachments:
          [
            {
              K.id = "att-img";
              att_type = Attachment_store.Image;
              name = "screen.png";
              size = String.length raw_bytes;
              mime_type = "image/png";
              data = raw_media;
            width = None;
        height = None;
      };
          ]
        ();
      let path =
        Filename.concat
          (Filename.concat
             (Common.masc_dir_from_base_path ~base_path:base_dir)
             "keeper_chat")
          (keeper_name ^ ".jsonl")
      in
      let persisted = read_file path in
      check bool "raw media omitted from user-only jsonl" false
        (string_contains persisted raw_media);
      match K.load ~base_dir ~keeper_name with
      | [ user ] -> (
          match user.K.attachments with
          | Some [ att ] ->
              check_attachment_payload_reference ~base_dir ~raw_bytes att
          | _ -> fail "expected one persisted user-only attachment")
      | _ -> fail "expected one persisted user message")

let test_continuation_preserves_completed_delivery_without_completing_operation () =
  let turn_ref = Ids.Turn_ref.make ~trace_id:"continuation-with-delivery" ~absolute_turn:2 in
  let reply =
    Server_keeper_chat_reply.public_reply ~redact_text:Fun.id
      { text = "Progress posted; remaining work is saved."
      ; turn_outcome = Keeper_turn_outcome.Continuation_checkpoint
      ; turn_ref
      ; delivered_to = Some Keeper_surface_post.Delivered_to_dashboard
      ; reply_capture = None
      }
  in
  check bool "continuation remains a valid direct reply" false
    (Server_keeper_chat_rows.shows_nothing ~reply:reply.visible_reply
       ~turn_outcome:reply.turn_outcome None);
  let checkpoint : Keeper_semantic_execution.official_client_checkpoint =
    { client_kind = Codex; runtime_id = "codex.test"; session_id = "original-thread";
      turn_id = "yielded-turn"; tool_surface_sha256 = Agent_core_sha256.digest_string "original tools";
      frame = Keeper_repetition_snapshot.empty } in
  let execution = Server_keeper_chat_operation_runner.operation_execution_of_outcome
      ~operation_state:(fun () -> Ok Keeper_chat_operation.Queued)
      ~pending_continuation:(fun () -> Ok (Some
        (Keeper_direct_gate_continuation.Bound_official_client checkpoint)))
      ~outcome:(Server_keeper_chat_turn.Delivered {outcome_ref=Ids.Turn_ref.to_string turn_ref})
      ~delivery:(Ok ()) in
  match execution with
  | Keeper_operation_runner.Operation_deferred -> ()
  | Keeper_operation_runner.Operation_succeeded _ | Keeper_operation_runner.Operation_handed_over _ ->
    fail "surface delivery completed unfinished operation"
  | Keeper_operation_runner.Operation_failed _ -> fail "valid continuation delivery became failure"

(* The stored wait of a handed-over request stands until this settlement, so it
   must not turn the end into a deferral. *)
let test_a_handed_over_turn_ends_its_running_operation () =
  let checkpoint : Keeper_semantic_execution.official_client_checkpoint =
    { client_kind = Codex; runtime_id = "codex.test"; session_id = "original-thread";
      turn_id = "yielded-turn"; tool_surface_sha256 = Agent_core_sha256.digest_string "original tools";
      frame = Keeper_repetition_snapshot.empty } in
  let settled delivery =
    Server_keeper_chat_operation_runner.operation_execution_of_outcome
      ~operation_state:(fun () -> Ok (Keeper_chat_operation.Running { started_at = 1. }))
      ~pending_continuation:(fun () -> Ok (Some
        (Keeper_direct_gate_continuation.Bound_official_client checkpoint)))
      ~outcome:(Server_keeper_chat_turn.Handed_over { outcome_ref = "handed-over#3" })
      ~delivery in
  (match settled (Ok ()) with
   | Keeper_operation_runner.Operation_handed_over { outcome_ref } ->
     check string "the operation keeps its turn" "handed-over#3" outcome_ref
   | Keeper_operation_runner.Operation_deferred | Keeper_operation_runner.Operation_succeeded _
   | Keeper_operation_runner.Operation_failed _ -> fail "the request was not handed over");
  match settled (Error "the channel is not configured") with
  | Keeper_operation_runner.Operation_failed { kind = Keeper_chat_operation.Delivery_failed; outcome_ref; _ } ->
    check (option string) "the failure keeps the turn" (Some "handed-over#3") outcome_ref
  | Keeper_operation_runner.Operation_failed _ | Keeper_operation_runner.Operation_deferred
  | Keeper_operation_runner.Operation_succeeded _ | Keeper_operation_runner.Operation_handed_over _ ->
    fail "a channel that failed was not reported"

let test_public_reply_hides_secrets_and_keeps_whitespace () =
  let redact_text = function
    | "    api_key=secret Done.  \n\n" -> "    api_key=[redacted] Done.  \n\n"
    | text -> text
  in
  let reply =
    Server_keeper_chat_reply.public_reply ~redact_text
      { text = "    api_key=secret Done.  \n\n"
      ; turn_outcome = Keeper_turn_outcome.Visible_reply
      ; turn_ref = Ids.Turn_ref.make ~trace_id:"public-reply" ~absolute_turn:9
      ; delivered_to = None
      ; reply_capture = None
      }
  in
  check string "the secret is hidden and the whitespace stays"
    "    api_key=[redacted] Done.  \n\n" reply.visible_reply;
  check string "stream chunk reassembly keeps the same redacted text" reply.visible_reply
    (String.concat ""
       (Server_keeper_chat_reply.split_keeper_reply_chunks reply.visible_reply))

let test_keeper_tool_failure_log_details_include_preview_and_class () =
  let error_body = String.make 260 'x' in
  let details =
    Server_routes_http_keeper_stream.For_testing.keeper_tool_failure_log_details
      ~tool_name:"masc_keeper_msg"
      ~agent_name:"agent-1"
      ~duration_ms:123
      ~streaming:true
      ~error_body
      ~failure_class:Tool_result.Policy_rejection
  in
  check string "event_family" "tool_call_failure"
    (json_string_field "event_family" (Some details));
  check string "failure_class" "policy_rejection"
    (json_string_field "failure_class" (Some details));
  check string "error_body_preview" (String.make 197 'x' ^ "...")
    (json_string_field "error_body_preview" (Some details));
  check string "tool_name" "masc_keeper_msg"
    (json_string_field "tool_name" (Some details));
  check string "agent_name" "agent-1"
    (json_string_field "agent_name" (Some details));
  match details with
  | `Assoc fields ->
      (match List.assoc_opt "streaming" fields with
      | Some (`Bool true) -> ()
      | _ -> fail "expected streaming=true");
      (match List.assoc_opt "error_body_truncated" fields with
       | Some (`Bool true) -> ()
       | _ -> fail "expected error_body_truncated=true");
      (match List.assoc_opt "error_body_bytes" fields with
       | Some (`Int 260) -> ()
       | _ -> fail "expected error_body_bytes=260");
      Alcotest.(check bool)
        "full error body omitted from log details"
        false
        (List.mem_assoc "error_body" fields)
  | _ -> fail "expected Assoc"

let suites =
  [ ( "stream ends and history"
    , [ test_case "stream protocol error summary includes diagnostics" `Quick
            test_stream_protocol_error_summary_includes_diagnostics
      ; test_case "stream bridge surfaces unknown and incomplete events" `Quick
            test_keeper_stream_bridge_surfaces_unknown_and_incomplete_events
      ; test_case "stream bridge attempt failures are not turn terminals" `Quick
            test_keeper_stream_bridge_attempt_failures_are_not_turn_terminals
      ; test_case "cut stream is diagnosed once" `Quick
            test_keeper_stream_bridge_cut_stream_is_diagnosed_once
      ; test_case "stream bridge surfaces unsupported provider shapes" `Quick
            test_keeper_stream_bridge_surfaces_unsupported_provider_shapes
      ; test_case "stream bridge preserves NDJSON parse failure" `Quick
            test_keeper_stream_bridge_preserves_ndjson_parse_failure
      ; test_case "stream bridge preserves NDJSON provider error" `Quick
            test_keeper_stream_bridge_preserves_ndjson_provider_error
      ; test_case "chat history persists attachment refs not raw media" `Quick
            test_keeper_chat_history_persists_attachment_refs_not_raw_media
      ; test_case "user-only chat history persists attachment refs not raw media" `Quick
            test_keeper_chat_user_only_persists_attachment_refs_not_raw_media
      ; test_case "continuation retains completed delivery without operation success" `Quick
            test_continuation_preserves_completed_delivery_without_completing_operation
      ; test_case "a handed-over turn ends its running operation" `Quick
            test_a_handed_over_turn_ends_its_running_operation
      ; test_case "a public reply hides secrets and keeps whitespace" `Quick
            test_public_reply_hides_secrets_and_keeps_whitespace
      ; test_case "tool failure log details include error body and failure_class"
            `Quick test_keeper_tool_failure_log_details_include_preview_and_class
      ] )
  ]
