open Runtime_claude_error.Shared_json
open Result.Syntax
module Stderr = Runtime_official_client_json.Stderr
module Input_attribution = Runtime_claude_input_attribution

let stderr_chunk_bytes = 4096
let stderr_tail_bytes = 4096
let max_wire_line_bytes = 8 * 1024 * 1024

(* The launch names every server it wants ([--strict-mcp-config]), so one the
   client reports as signed out or failed is a declared tool set the model does
   not have this turn. The sign-in lives in the account home, so a lane that
   moves to another account can lose it. *)
let warn_unconnected_mcp_servers fields =
  let report = function
    | `Assoc server ->
      (match List.assoc_opt "name" server, List.assoc_opt "status" server with
       | Some (`String name), Some (`String (("failed" | "needs-auth") as status)) ->
         Log.Runtime_agent.warn
           "Claude Code reports MCP server %s as %s; its tools are absent this turn"
           name
           status
       | _ -> ())
    | _ -> ()
  in
  match List.assoc_opt "mcp_servers" fields with
  | Some (`List servers) -> List.iter report servers
  | Some _ | None -> ()
;;

(* Only admission has a window. Once the user message is written the turn
   ends on the client's terminal result, its exit, the owner's cancel or a
   protocol error: the client owns its provider stream and its retries. *)
let window_for_phase config ~turn_admitted =
  if turn_admitted
  then None
  else Some config.Runtime_claude_command.admission_timeout_s
;;

(* Claude Code can end its start-up with a result frame before it answers
   initialize: fourteen turns ended there on 2026-11-13 while another turn of
   the same lane read "Can't reach the API server" in its result (#51901).
   The frame goes through the decoder a turn's result does, so the failure
   keeps its status and sentence. No turn input has been sent, and no
   response or diagnostic envelope is accepted before the control response,
   so the frame reports no tool effect, no response and no diagnostic cause;
   rate-limit evidence starts empty, as it does once the turn is admitted.
   A result that reports success is not part of the start-up. *)
let rec await_initialize io ~mcp_session ~tools ~session_mode ~session_id ~request_id =
  let* json = io.Runtime_claude_tool_calls.receive () in
  let* kind, fields = Runtime_claude_frame.wire_fields json in
  let out_of_phase () =
    Runtime_claude_error.protocol_error
      "initialize"
      (Printf.sprintf
         "unexpected message type %S before control response"
         (Runtime_claude_frame.frame_kind_to_tag kind))
  in
  match kind with
  | Runtime_claude_frame.Frame_control_response ->
    Runtime_claude_frame.parse_control_response ~expected_request_id:request_id fields
  | Runtime_claude_frame.Frame_control_request ->
    let* () =
      Runtime_claude_tool_calls.handle_control_request
        io
        ~session_id
        ~control_phase:Runtime_claude_tool_calls.Before_turn_admission
        ~mcp_session
        ~tools
        fields
    in
    await_initialize io ~mcp_session ~tools ~session_mode ~session_id ~request_id
  | Runtime_claude_frame.Frame_control_cancel_request ->
    let* () =
      Runtime_claude_tool_calls.observe_control_cancel_request ~control_phase:Runtime_claude_tool_calls.Before_turn_admission fields
    in
    await_initialize io ~mcp_session ~tools ~session_mode ~session_id ~request_id
  | Runtime_claude_frame.Frame_system | Runtime_claude_frame.Frame_rate_limit_event | Runtime_claude_frame.Frame_command_lifecycle ->
    (* Informational frames before the control response. The admission
       deadline bounds a client that never answers; a count of these frames
       does not change what
       the client is doing. *)
    await_initialize io ~mcp_session ~tools ~session_mode ~session_id ~request_id
  | Runtime_claude_frame.Frame_result ->
    let* turn_id, header =
      Runtime_claude_result.startup_result_identity ~session_mode ~expected_session_id:session_id fields
    in
    (match
       Runtime_claude_result.parse_result_body
         ~phase:Runtime_claude_result.Pre_initialize
         ~header
         ~rate_limits:Runtime_claude_result.Turn_rate_limits.empty
         ~api_error_cause:None
         ~tool_effect_attempted:false
         ~response_emitted:false
         ~turn_id
         ~usage:(Runtime_claude_frame.turn_usage_of_fields fields)
         fields
     with
     | Error failure -> Error failure
     | Ok (_turn_id, _result, _usage) -> out_of_phase ())
  | Runtime_claude_frame.Frame_stream_event | Runtime_claude_frame.Frame_assistant | Runtime_claude_frame.Frame_user | Runtime_claude_frame.Frame_tool_progress | Runtime_claude_frame.Frame_other _ ->
    out_of_phase ()
;;

let rec await_terminal io ~mcp_session ~tools ~turn_tools ~assistant_usage
    ~expected_session_id
    ~subscription ~resumed ~rate_limits ~api_error_cause ~assistant_model ~assistant_texts
    ~native_tool_calls ~native_tool_attempted ~on_terminal_received ~on_turn_started ~on_stream_event
    ~input_observer ~partial_stream ~stream_started ~response_emitted =
  let* json = io.Runtime_claude_tool_calls.receive () in
  let* kind, fields = Runtime_claude_frame.wire_fields json in
  match kind with
  | Runtime_claude_frame.Frame_control_request ->
    let* () =
      Runtime_claude_tool_calls.handle_control_request
        io
        ~session_id:expected_session_id
        ~control_phase:(Runtime_claude_tool_calls.Turn_admitted turn_tools)
        ~mcp_session
        ~tools
        fields
    in
    await_terminal
      io ~mcp_session ~tools ~turn_tools ~assistant_usage ~expected_session_id
      ~subscription ~resumed
      ~rate_limits ~api_error_cause ~assistant_model ~assistant_texts ~on_terminal_received ~on_turn_started
      ~native_tool_calls ~native_tool_attempted ~on_stream_event ~input_observer ~partial_stream ~stream_started
      ~response_emitted
  | Runtime_claude_frame.Frame_control_cancel_request ->
    let* () =
      Runtime_claude_tool_calls.observe_control_cancel_request ~control_phase:(Runtime_claude_tool_calls.Turn_admitted turn_tools) fields
    in
    await_terminal
      io ~mcp_session ~tools ~turn_tools ~assistant_usage ~expected_session_id
      ~subscription ~resumed
      ~rate_limits ~api_error_cause ~assistant_model ~assistant_texts ~on_terminal_received ~on_turn_started
      ~native_tool_calls ~native_tool_attempted ~on_stream_event ~input_observer ~partial_stream ~stream_started
      ~response_emitted
  | Runtime_claude_frame.Frame_control_response ->
    Runtime_claude_error.protocol_error "turn" "received an unsolicited control response"
  | Runtime_claude_frame.Frame_stream_event ->
    let* scope = Runtime_claude_partial_stream.partial_stream_scope fields in
    let* () = match scope with
      | Runtime_claude_frame.Root_response ->
          Runtime_claude_partial_stream.partial_stream_event ~expected_session_id ~stream_started ~response_emitted
            ~on_stream_event partial_stream fields
      | Runtime_claude_frame.Child_response _ -> Runtime_claude_partial_stream.child_partial_stream_event ~expected_session_id fields in
    Runtime_claude_partial_stream.observe_partial_input input_observer ~session_id:expected_session_id fields;
    await_terminal io ~mcp_session ~tools ~turn_tools ~assistant_usage
      ~expected_session_id ~subscription ~resumed ~rate_limits ~api_error_cause ~assistant_model
      ~assistant_texts ~native_tool_calls ~native_tool_attempted ~on_terminal_received ~on_turn_started
      ~on_stream_event ~input_observer ~partial_stream ~stream_started ~response_emitted
  | Runtime_claude_frame.Frame_assistant ->
    let* scope, origin, uuid, model, blocks, message_id, usage =
      Runtime_claude_frame.parse_assistant ~expected_session_id ~tools fields
    in
    (match scope with
     | Runtime_claude_frame.Root_response -> Runtime_claude_partial_stream.observe_input input_observer ~session_id:expected_session_id
         ~frame:(Input_attribution.Assistant {uuid=Some uuid;message_id}) fields
     | Runtime_claude_frame.Child_response _ -> ());
    (* The result frame is read with the cause of the root diagnostic
       envelope that ended the turn. A model response after a diagnostic
       means the client went on, so the earlier cause no longer describes
       how the turn ended. A child's envelope is that child's request, and
       the root's result frame does not answer for it. *)
    let api_error_cause =
      match scope, origin with
      | Runtime_claude_frame.Root_response, Runtime_claude_frame.Api_error_diagnostic cause -> cause
      | Runtime_claude_frame.Root_response, Runtime_claude_frame.Model_response -> None
      | Runtime_claude_frame.Child_response _, (Runtime_claude_frame.Model_response | Runtime_claude_frame.Api_error_diagnostic _) -> api_error_cause
    in
    let assistant_model =
      match scope, origin with
      | (Runtime_claude_frame.Root_response | Runtime_claude_frame.Child_response _), Runtime_claude_frame.Api_error_diagnostic _
      | Runtime_claude_frame.Child_response _, Runtime_claude_frame.Model_response -> assistant_model
      | Runtime_claude_frame.Root_response, Runtime_claude_frame.Model_response ->
        Runtime_claude_frame.observe_assistant_usage assistant_usage ~message_id usage;
        if not !stream_started
        then (
          stream_started := true;
          Runtime_claude_stream_event.emit_stream_event on_stream_event (Runtime_claude_stream_event.Turn_started { turn_id = uuid; model }));
        Some model
    in
    let content_scope = match scope, origin with
      | (Runtime_claude_frame.Root_response | Runtime_claude_frame.Child_response _), Runtime_claude_frame.Api_error_diagnostic _ -> Runtime_claude_stream_event.Diagnostic_content
      | Runtime_claude_frame.Root_response, Runtime_claude_frame.Model_response -> Runtime_claude_stream_event.Root_model_content
      | Runtime_claude_frame.Child_response parent_tool_use_id, Runtime_claude_frame.Model_response ->
          Runtime_claude_stream_event.Child_model_content {parent_tool_use_id; observation_id=Random_id.hex ~bytes:16} in
    let texts_rev = ref [] in
    let* () = List.fold_left (fun result (ordinal, block) ->
      let* () = result in
      match block with
      | Runtime_claude_frame.Assistant_text text ->
          (match content_scope with
           | Runtime_claude_stream_event.Diagnostic_content -> Ok ()
           | Runtime_claude_stream_event.Root_model_content ->
               texts_rev := text :: !texts_rev;
               Runtime_claude_partial_stream.complete_partial_text partial_stream ~on_stream_event ~response_emitted
                 ~channel:Runtime_claude_stream_event.Text_content ~message_id ~uuid ~ordinal text
           | Runtime_claude_stream_event.Child_model_content {parent_tool_use_id; observation_id} ->
               let parent_occurrence = Runtime_claude_native_work.root_native_agent_parent native_tool_calls
                 ~call_id:parent_tool_use_id in
               Runtime_claude_stream_event.emit_stream_event on_stream_event
                 (Runtime_claude_stream_event.Child_content_observed {Runtime_claude_stream_event.invocation=native_tool_calls.Runtime_claude_native_work.invocation; observation_id; parent_tool_use_id; parent_occurrence; message_id; model;
                   block=Runtime_claude_stream_event.Assistant_block {uuid; ordinal}; channel=Runtime_claude_stream_event.Text_content; text});
               Ok ())
      | Runtime_claude_frame.Assistant_thinking text ->
          (match content_scope with
           | Runtime_claude_stream_event.Diagnostic_content -> Ok ()
           | Runtime_claude_stream_event.Root_model_content ->
               Runtime_claude_partial_stream.complete_partial_text partial_stream ~on_stream_event ~response_emitted
                 ~channel:Runtime_claude_stream_event.Thinking_content ~message_id ~uuid ~ordinal text
           | Runtime_claude_stream_event.Child_model_content {parent_tool_use_id; observation_id} ->
               let parent_occurrence = Runtime_claude_native_work.root_native_agent_parent native_tool_calls
                 ~call_id:parent_tool_use_id in
               Runtime_claude_stream_event.emit_stream_event on_stream_event
                 (Runtime_claude_stream_event.Child_content_observed {Runtime_claude_stream_event.invocation=native_tool_calls.Runtime_claude_native_work.invocation; observation_id; parent_tool_use_id; parent_occurrence; message_id; model;
                   block=Runtime_claude_stream_event.Assistant_block {uuid; ordinal}; channel=Runtime_claude_stream_event.Thinking_content; text});
               Ok ())
      | Runtime_claude_frame.Assistant_native_tool observation ->
          native_tool_attempted := true;
          (match Runtime_claude_native_work.observe_native_start native_tool_calls ~scope ~uuid ~ordinal observation with
           | Runtime_claude_native_work.Native_start_new ->
               Runtime_claude_stream_event.emit_stream_event on_stream_event (Runtime_claude_stream_event.Native_tool_started observation)
           | Runtime_claude_native_work.Native_start_active_replay | Runtime_claude_native_work.Native_start_closed_replay | Runtime_claude_native_work.Native_start_conflict -> ());
          Ok ()) (Ok ()) blocks in
    let texts = List.rev !texts_rev in
    if List.exists (fun text -> String.length text > 0) texts then response_emitted := true;
    await_terminal
      io ~mcp_session ~tools ~turn_tools ~assistant_usage ~expected_session_id
      ~subscription ~resumed
      ~rate_limits ~api_error_cause ~assistant_model
      ~assistant_texts:(assistant_texts @ texts)
      ~native_tool_calls ~native_tool_attempted ~on_terminal_received ~on_turn_started ~on_stream_event
      ~input_observer ~partial_stream ~stream_started ~response_emitted
  | Runtime_claude_frame.Frame_rate_limit_event ->
    let* rate_limit = Runtime_claude_frame.parse_rate_limit ~expected_session_id fields in
    (* The usage windows ride the same event. They are an observation of the
       account: a shape this client cannot read is logged and the turn goes
       on, with [rate_limit] above still counted in [rate_limits]. *)
    (match Runtime_provider_usage_window.decode_claude_rate_limit_event json with
     | Ok { Runtime_provider_usage_window.windows = []; _ } -> ()
     | Ok report -> Runtime_claude_stream_event.emit_stream_event on_stream_event (Runtime_claude_stream_event.Usage_windows_reported report)
     | Error error ->
       Log.Runtime_agent.warn
         "Claude Code rate_limit_event usage windows not read: %s"
         (Runtime_provider_usage_window.decode_error_to_string error));
    await_terminal
      io ~mcp_session ~tools ~turn_tools ~assistant_usage ~expected_session_id
      ~subscription ~resumed
      ~rate_limits:(Runtime_claude_result.Turn_rate_limits.note_rate_limit rate_limit rate_limits) ~api_error_cause ~assistant_model ~assistant_texts
      ~native_tool_calls ~native_tool_attempted ~on_terminal_received ~on_turn_started ~on_stream_event
      ~input_observer ~partial_stream ~stream_started ~response_emitted
  | Runtime_claude_frame.Frame_result ->
    (* The result frame is the only place the turn's spend is reported, and
       it arrives on failures too (a quota refusal, a provider error after
       tool calls). Once the frame is known to be this session's turn, the
       spend is reported, before the frame decides whether the turn
       succeeded, so a failed turn still reports it. The model is the one the
       turn's responses were measured on; a frame with non-zero usage and no
       measured model response has no model to attribute it to and is logged,
       whereas a pre-model refusal carrying all-zero usage spent nothing. *)
    let* turn_id = Runtime_claude_result.result_turn_id ~expected_session_id fields in
    on_terminal_received ();
    (* The client can end its turn while a call it withdrew still runs. *)
    turn_tools.Runtime_claude_tool_calls.client_listening <- false;
    let* () = Runtime_claude_tool_calls.settle_turn_tools io turn_tools ~assistant_usage in
    let usage = Runtime_claude_frame.turn_usage_of_fields fields in
    let has_nonzero_usage (u : Runtime_claude_turn.turn_usage) =
      u.Runtime_claude_turn.input_tokens > 0
      || u.Runtime_claude_turn.output_tokens > 0
      || u.Runtime_claude_turn.cache_creation_input_tokens > 0
      || u.Runtime_claude_turn.cache_read_input_tokens > 0
    in
    (match assistant_model, usage with
     | Some model, Some usage ->
       Runtime_claude_stream_event.emit_stream_event
         on_stream_event
         (Runtime_claude_stream_event.Usage_reported { session_id = expected_session_id; turn_id; model; usage })
     | None, Some usage when has_nonzero_usage usage ->
       Log.Runtime_agent.warn
         "Claude Code result %s reported usage (input=%d output=%d cache_creation=%d \
          cache_read=%d) with no measured model response; it is not attributed to a model"
         turn_id
         usage.Runtime_claude_turn.input_tokens
         usage.Runtime_claude_turn.output_tokens
         usage.Runtime_claude_turn.cache_creation_input_tokens
         usage.Runtime_claude_turn.cache_read_input_tokens
     | None, Some _ -> ()
     | (Some _ | None), None -> ());
    let parsed_result =
      let* header = Runtime_claude_result.parse_result_header fields in
      Runtime_claude_result.parse_result_body
        ~phase:Runtime_claude_result.Post_initialize
        ~header
        ~rate_limits
        ~api_error_cause
        ~tool_effect_attempted:(turn_tools.Runtime_claude_tool_calls.returned > 0 || !native_tool_attempted)
        ~response_emitted:!response_emitted
        ~turn_id
        ~usage
        fields
    in
    let outcome = match parsed_result with
      | Ok _ -> Some Input_attribution.Provider_success
      | Error (Runtime_claude_error.Quota_blocked _ | Runtime_claude_error.Context_window_exceeded _
          | Runtime_claude_error.Turn_failed _ | Runtime_claude_error.Turn_failed_with_observation _) -> Some Input_attribution.Provider_error
      | Error (Runtime_claude_error.Invalid_config _) | Error (Runtime_claude_error.Spawn_refused _) | Error (Runtime_claude_error.Protocol_error _)
      | Error (Runtime_claude_error.Subscription_required _) | Error (Runtime_claude_error.Unsupported_control_request _)
      | Error (Runtime_claude_error.Turn_transport_interrupted _) | Error (Runtime_claude_error.Startup_refused _)
      | Error (Runtime_claude_error.Stopped_by_host _) | Error (Runtime_claude_error.Process_exited _)
      | Error (Runtime_claude_error.Unhandled_exception _) | Error (Runtime_claude_error.Timeout _) -> None in
    Runtime_claude_partial_stream.observe_input input_observer ~session_id:expected_session_id
      ~frame:(Input_attribution.Result {uuid=Some turn_id;outcome}) fields;
    let* turn_id, result, usage =
      match parsed_result with
      | Error
          (Runtime_claude_error.Context_window_exceeded
             { tool_effect_attempted = false; response_emitted = false; _ } as error) ->
        if !stream_started
        then Runtime_claude_stream_event.emit_stream_event on_stream_event (Runtime_claude_stream_event.Turn_finished { text = "" });
        Error error
      | (Error (Runtime_claude_error.Context_window_exceeded { tool_effect_attempted = false; response_emitted = true;_}) | Error (Runtime_claude_error.Context_window_exceeded { tool_effect_attempted = true; response_emitted = _;_}) | Error (Runtime_claude_error.Invalid_config _ | (Runtime_claude_error.Spawn_refused _ | (Runtime_claude_error.Protocol_error _ | (Runtime_claude_error.Subscription_required _ | (Runtime_claude_error.Unsupported_control_request _ | (Runtime_claude_error.Turn_transport_interrupted _ | (Runtime_claude_error.Turn_failed _ | (Runtime_claude_error.Turn_failed_with_observation _ | (Runtime_claude_error.Startup_refused _ | (Runtime_claude_error.Stopped_by_host _ | (Runtime_claude_error.Quota_blocked _ | (Runtime_claude_error.Process_exited _ | (Runtime_claude_error.Unhandled_exception _ | Runtime_claude_error.Timeout _))))))))))))) | Ok _) as result -> result
    in
    let* () =
      invoke_state_callback ~stage:"turn started callback" (fun () ->
        on_turn_started ~session_id:expected_session_id ~turn_id)
    in
    let* model =
      match assistant_model with
      | Some model -> Ok model
      | None -> Runtime_claude_error.protocol_error "result message" "no measured assistant model"
    in
    let text =
      match result with
      | Some text when String.trim text <> "" -> Some text
      | None | Some _ ->
        assistant_texts
        |> String.concat "\n"
        |> String.trim
        |> fun value -> if value = "" then None else Some value
    in
    let* text =
      match text with
      | Some text -> Ok text
      | None when Option.is_some result ->
          (* A measured successful result with an explicit blank is valid
             protocol, and Keeper accepts an end of turn with blank or no
             text (Keeper_tooling.Response), so the turn finishes empty. *)
          Ok ""
      | None -> Runtime_claude_error.protocol_error "result message" "successful turn has no text"
    in
    Runtime_claude_stream_event.emit_stream_event on_stream_event (Runtime_claude_stream_event.Turn_finished { text });
    (* Both facts travel: the newest request's input is the context it
       occupied, the result frame's total is what the turn spent. *)
    let usage =
      { Runtime_claude_turn.latest_request_input = assistant_usage.Runtime_claude_turn.newest_input
      ; turn_total = usage
      }
    in
    Ok
      { Runtime_claude_turn.session_id = expected_session_id
      ; turn_id
      ; model
      ; text
      ; dynamic_tool_calls = turn_tools.Runtime_claude_tool_calls.returned
      ; subscription
      ; resumed
      ; usage
      }
  | Runtime_claude_frame.Frame_user ->
    let* finished = Runtime_claude_frame.native_tool_results ~expected_session_id fields in
    let scope = Result.to_option (Runtime_claude_frame.assistant_scope ~stage:"native result scope" fields) in
    List.iter (fun (call_id, completion) ->
      Option.iter (fun observation ->
        Runtime_claude_stream_event.emit_stream_event on_stream_event (Runtime_claude_stream_event.Native_tool_finished {observation; completion}))
        (Runtime_claude_native_work.finish_native_call native_tool_calls ~scope call_id)) finished;
    await_terminal
      io ~mcp_session ~tools ~turn_tools ~assistant_usage ~expected_session_id
      ~subscription ~resumed
      ~rate_limits ~api_error_cause ~assistant_model ~assistant_texts ~native_tool_calls
      ~native_tool_attempted ~on_terminal_received ~on_turn_started ~on_stream_event ~input_observer ~partial_stream ~stream_started
      ~response_emitted
  | Runtime_claude_frame.Frame_system ->
    (* [compact_boundary] is the client's own record that it summarised the
       conversation: what the session held as sent before it is now a
       summary. Exact task edge kinds have their own observation registry;
       other system frames remain informational. *)
    let* subtype = optional_string "system message" "subtype" fields in
    (match subtype with
     | Some "init" -> warn_unconnected_mcp_servers fields
     | Some "compact_boundary" -> Runtime_claude_stream_event.emit_stream_event on_stream_event Runtime_claude_stream_event.Conversation_compacted
     | Some "api_retry" ->
         (match Runtime_claude_api_retry.decode ~expected_session_id (`Assoc fields) with
          | Ok (Some retry) -> Runtime_claude_stream_event.emit_stream_event on_stream_event (Runtime_claude_stream_event.Provider_retry_observed retry)
          | Ok None | Error _ -> ())
     | Some value when Option.is_some (Runtime_claude_frame.task_kind value) ->
         Option.iter (fun observation ->
           Runtime_claude_stream_event.emit_stream_event on_stream_event (Runtime_claude_stream_event.Native_task_observed observation))
           (Runtime_claude_native_work.project_native_task native_tool_calls ~expected_session_id fields)
     | Some _ | None -> ());
    await_terminal
      io ~mcp_session ~tools ~turn_tools ~assistant_usage ~expected_session_id
      ~subscription ~resumed
      ~rate_limits ~api_error_cause ~assistant_model ~assistant_texts ~on_terminal_received ~on_turn_started
      ~native_tool_calls ~native_tool_attempted ~on_stream_event ~input_observer ~partial_stream ~stream_started
      ~response_emitted
  | Runtime_claude_frame.Frame_tool_progress ->
    (* An observation cannot fail a healthy turn. Only the exact open root
       call owns this heartbeat; the progress id is opaque, not a call id. *)
    (match Runtime_claude_native_work.project_native_heartbeat native_tool_calls ~expected_session_id fields with
     | Runtime_claude_native_work.Heartbeat_observed (identity, elapsed_seconds) ->
       Runtime_claude_stream_event.emit_stream_event on_stream_event (Runtime_claude_stream_event.Native_tool_progress
         {identity; progress=Runtime_native_tools.Heartbeat_reported {elapsed_seconds}})
     | Runtime_claude_native_work.Heartbeat_ignored (Runtime_claude_native_work.Not_heartbeat | Runtime_claude_native_work.Malformed_heartbeat | Runtime_claude_native_work.Other_session
         | Runtime_claude_native_work.Replayed_heartbeat | Runtime_claude_native_work.Conflicting_heartbeat | Runtime_claude_native_work.No_active_root_call) -> ());
    (match Runtime_claude_native_work.project_agent_retry native_tool_calls ~expected_session_id fields with
     | Runtime_claude_native_work.Retry_observed (identity, retry) ->
         Runtime_claude_stream_event.emit_stream_event on_stream_event (Runtime_claude_stream_event.Native_tool_progress
           {identity;progress=Runtime_native_tools.Retry_observed retry})
     | Runtime_claude_native_work.Retry_ignored -> ());
    await_terminal
      io ~mcp_session ~tools ~turn_tools ~assistant_usage ~expected_session_id
      ~subscription ~resumed
      ~rate_limits ~api_error_cause ~assistant_model ~assistant_texts ~on_terminal_received ~on_turn_started
      ~native_tool_calls ~native_tool_attempted ~on_stream_event ~input_observer ~partial_stream ~stream_started
      ~response_emitted
  | Runtime_claude_frame.Frame_command_lifecycle ->
    (* Claude Code reports the fate of a queued inbound command
       (queued/started/completed/cancelled/discarded/refused). The frame also
       names commands this client never sent, and [completed] can arrive
       after the result frame, so no decision here may depend on it: the
       turn still ends with its own result frame. *)
    await_terminal
      io ~mcp_session ~tools ~turn_tools ~assistant_usage ~expected_session_id
      ~subscription ~resumed
      ~rate_limits ~api_error_cause ~assistant_model ~assistant_texts ~on_terminal_received ~on_turn_started
      ~native_tool_calls ~native_tool_attempted ~on_stream_event ~input_observer ~partial_stream ~stream_started
      ~response_emitted
  | Runtime_claude_frame.Frame_other tag ->
    Runtime_claude_error.protocol_error
      "turn"
      (Printf.sprintf "unsupported stream message type %S" tag)
;;

let drain_stderr flow tail =
  let chunk = Cstruct.create stderr_chunk_bytes in
  try
    while true do
      let count = Eio.Flow.single_read flow chunk in
      let text = Cstruct.to_string (Cstruct.sub chunk 0 count) in
      Stderr.append tail text
    done
  with
  | End_of_file -> ()
  | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Runtime_agent.debug
      "Claude Code stderr drain failed: %s"
      (Printexc.to_string exn)
;;

(* The host is asked to stop and given the shared grace to exit before it is
   killed. A cancelled owner only asks: the switch's release hook kills and
   reaps the host, and [Eio.Process.await] cannot finish once the switch that
   owns the host is cancelled. *)
let terminate_spawned_process ~sw ~clock proc stdin_w =
  let owning_switch_cancelled = Eio.Fiber.is_cancelled () in
  Eio.Cancel.protect (fun () ->
    (try Process_eio.close_stdin stdin_w with
     | exn -> (* cancel-guard-ok: the whole process-termination body runs under Eio.Cancel.protect, so the ambient cancellation cannot fire inside it even where Eio.Process.await suspends. *)
       Log.Runtime_agent.debug
         "Claude Code stdin close failed: %s"
         (Printexc.to_string exn));
    if owning_switch_cancelled
    then (
      try Eio.Process.signal proc Sys.sigterm with
      | exn -> (* cancel-guard-ok: the whole process-termination body runs under Eio.Cancel.protect, so the ambient cancellation cannot fire inside it even where Eio.Process.await suspends. *)
        Log.Runtime_agent.debug
          "Claude Code termination signal failed: %s"
          (Printexc.to_string exn))
    else
      Eio_process_capture.reap_proc_with_clock
        ~sw
        (clock :> float Eio.Time.clock_ty Eio.Resource.t)
        proc)
;;

let run_protocol io ~native_posture ~dynamic_tools ~subscription ~session_mode ~session_id
    ~prompt ~images ~on_session_ready ~on_turn_starting ~on_terminal_received ~on_turn_started ~on_prompt_sent
    ~on_stream_event ~on_input_observation ~turn_admitted =
  let mcp_session = Runtime_official_client_mcp.create_session () in
  let initialize_id = Random_id.prefixed ~prefix:"masc-init-" ~bytes:12 in
  io.Runtime_claude_tool_calls.send (Runtime_claude_frame.initialize_request initialize_id);
  let* () =
    await_initialize
      io
      ~mcp_session
      ~tools:dynamic_tools
      ~session_mode
      ~session_id
      ~request_id:initialize_id
  in
  let* () =
    invoke_state_callback ~stage:"session ready callback" (fun () ->
      on_session_ready ~session_id)
  in
  let* () =
    invoke_state_callback ~stage:"turn starting callback" (fun () ->
      on_turn_starting ~session_id)
  in
  let input_observer =
    { Runtime_claude_partial_stream.input_state = Input_attribution.create
        ~receiver_generation:(Random_id.uuid_v7 ()) ~session_id
        ~client_uuid:(Random_id.uuid_v7 ())
    ; on_input_observation } in
  Runtime_claude_partial_stream.emit_input_observation input_observer (Input_attribution.prepared input_observer.Runtime_claude_partial_stream.input_state);
  let writing = ref false in
  let failed_write exn =
    (* Encoding and the final authorization can be interrupted without
       touching the pipe. After a write starts its delivery is unknown. *)
    if !writing then
      Runtime_claude_partial_stream.emit_input_observation input_observer (Input_attribution.write_unknown input_observer.Runtime_claude_partial_stream.input_state);
    raise exn in
  let* () =
    try
      let* () =
        try io.Runtime_claude_tool_calls.send_context ~on_write_start:(fun () -> writing := true)
            (Input_attribution.user_message input_observer.Runtime_claude_partial_stream.input_state
               ~content:(List.map Runtime_claude_frame.image_block images @
                 [`Assoc ["type", `String "text"; "text", `String prompt]]))
        with exn -> failed_write exn
      in
      turn_admitted := true;
      Ok ()
    with
    | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Idle_timeout _ as exn -> raise exn
    | Eio.Time.Timeout as exn -> raise exn
    | exn ->
      Error
        (Runtime_claude_error.Turn_transport_interrupted
           { stage = "user message write"
           ; tool_effect_attempted = false
           ; detail = Printexc.to_string exn
           })
  in
  let prompt_written_at_ms = Time_compat.now_ms () in
  Runtime_claude_partial_stream.emit_input_observation input_observer (Input_attribution.written input_observer.Runtime_claude_partial_stream.input_state);
  let* () = invoke_state_callback ~stage:"prompt sent callback" (fun () ->
    on_prompt_sent (); Ok ()) in
  Runtime_claude_tool_calls.log_prompt_written
    ~session_id
    ~written_at_ms:prompt_written_at_ms
    ~reading_from_ms:(Time_compat.now_ms ());
  let assistant_usage = Runtime_claude_frame.new_assistant_usage () in
  Runtime_claude_tool_calls.with_turn_tools io ~assistant_usage ~on_stream_event (fun io turn_tools ->
    await_terminal
      io
      ~mcp_session
      ~tools:dynamic_tools
      ~turn_tools
      ~assistant_usage
      ~expected_session_id:session_id
      ~subscription
      ~resumed:
        (match session_mode with
         | Runtime_claude_turn.Start | Runtime_claude_turn.Start_unsaved -> false
         | Runtime_claude_turn.Resume _ -> true)
      ~rate_limits:Runtime_claude_result.Turn_rate_limits.empty
      ~api_error_cause:None
      ~assistant_model:None
      ~assistant_texts:[]
      ~native_tool_calls:{Runtime_claude_native_work.invocation=Input_attribution.ticket input_observer.Runtime_claude_partial_stream.input_state;
        calls=Hashtbl.create 8;progress_uuids=Hashtbl.create 8;
        retry_bindings=Hashtbl.create 8;task_runs=Hashtbl.create 8;native_posture}
      ~native_tool_attempted:(ref false)
      ~on_terminal_received
      ~on_turn_started
      ~on_stream_event
      ~input_observer
      ~partial_stream:{Runtime_claude_partial_stream.message_id=None; blocks=[]; completed_envelopes=Hashtbl.create 8}
      ~stream_started:(ref false)
      ~response_emitted:(ref false))
;;

(* Both system prompt flags support files in print mode. Keep complete
   projected context off argv (Linux limits each argument independently), and
   keep the private file alive until the child and its scoped fibers exit. *)
let remove_system_prompt_file path =
  try Sys.remove path with Sys_error detail ->
    Log.Runtime_agent.warn "Claude system context file cleanup failed: %s" detail
;;

let write_system_prompt_file contents =
  let path, output = Filename.open_temp_file ~perms:0o600 ~mode:[Open_binary]
    (Printf.sprintf "masc-claude-system-%d-" (Unix.getpid ())) ".txt" in
  match output_string output contents; close_out output with
  | () -> path
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    close_out_noerr output;
    remove_system_prompt_file path;
    Printexc.raise_with_backtrace exn backtrace
;;

(* The pool writes the file. A cancelled submit raises once a job that had
   begun is over, and its answer is lost, so the job also leaves the path
   where the file can still be removed. *)
let write_system_prompt_file_on_pool contents =
  let written = Atomic.make None in
  match
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      let path = write_system_prompt_file contents in
      Atomic.set written (Some path);
      path)
  with
  | path -> path
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    let backtrace = Printexc.get_raw_backtrace () in
    Option.iter remove_system_prompt_file (Atomic.get written);
    Printexc.raise_with_backtrace exn backtrace
;;

let with_system_prompt_file ~with_admission_timeout prompt use = match prompt with
  | None -> use None
  | Some contents ->
    let path = with_admission_timeout (fun () -> write_system_prompt_file_on_pool contents) in
    Fun.protect
      ~finally:(fun () -> remove_system_prompt_file path)
      (fun () ->
        let absolute_path = if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path in
        use (Some absolute_path))
;;

let run_spawned ~on_protocol_result ?on_spawned ~authorize_input ~mgr ~clock ~cwd ~account config ~dynamic_tools
    ~reasoning_effort ~session_mode ~session_id ~subscription ~prompt ~images
    ~on_session_ready ~on_turn_starting ~on_terminal_received ~on_turn_started ~on_prompt_sent
    ~on_stream_event ~on_input_observation =
  let turn_admitted = ref false in
  let with_admission_timeout callback =
    with_idle_timeout clock config.Runtime_claude_command.admission_timeout_s callback
  in
  try
    let contents =
      Option.map
        (function
          | Runtime_claude_command.Replace_for_session text
          | Runtime_claude_command.Append_for_turn text -> text)
        config.Runtime_claude_command.system_prompt
    in
    with_system_prompt_file ~with_admission_timeout contents (fun system_prompt_file ->
    (* One job: the notations walk .masc/accounts, and the arguments carry the
       output schema and the server set as JSON. *)
    let* argv, environment =
      with_admission_timeout @@ fun () ->
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        let prompt_notations =
          Runtime_claude_command.prompt_notations account config.Runtime_claude_command.native
        in
        let* argv =
          Runtime_claude_command.command ~system_prompt_file ~prompt_notations config ~dynamic_tools ~reasoning_effort
            ~session_mode ~session_id
        in
        let environment =
          Runtime_child_environment.set
            (config.Runtime_claude_command.git_author_environment
             @ Runtime_claude_command.prompt_notation_environment prompt_notations
             @ Runtime_claude_command.mcp_startup_environment config)
            (Runtime_claude_command.client_environment account)
        in
        Ok (argv, environment))
    in
    Eio.Switch.run (fun sw ->
    let admit () = match authorize_input with
      | None -> Ok ()
      | Some check ->
        let* () = invoke_state_callback ~stage:"client input admission" check in
        Eio.Fiber.check ();
        Ok () in
    let* () = admit () in
    let stderr_tail = Stderr.create ~limit:stderr_tail_bytes in
    let { Process_eio.process = proc; to_stdin = stdin_w; from_stdout = stdout_r; from_stderr = stderr_r } =
      match Process_eio.spawn_streaming_child ~sw mgr ~cwd ~env:environment argv with
      | Ok child -> child
      | Error refusal -> raise (Runtime_claude_error.Runtime_error (Runtime_claude_error.Spawn_refused refusal))
    in
    Option.iter (fun callback -> callback ()) on_spawned;
    (* Diagnostics only, so a daemon: the switch cancels it once the body
       returns. A grandchild the CLI leaves behind (an MCP server orphaned
       when the CLI is reaped) inherits this pipe's write end, so EOF may
       never come, and a joined fiber would hold the switch open after the
       turn was served. *)
    Eio.Fiber.fork_daemon ~sw (fun () ->
      drain_stderr stderr_r stderr_tail;
      `Stop_daemon);
    let reader = Eio.Buf_read.of_flow ~max_size:max_wire_line_bytes stdout_r in
    let current_window () =
      window_for_phase config ~turn_admitted:!turn_admitted
    in
    (* Encoding shares the write's window and runs off the scheduler
       domain: a prompt or a tool answer with images is megabytes of base64. *)
    let encode json =
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        Yojson.Safe.to_string json)
    in
    let send json =
      with_optional_idle_timeout clock (current_window ()) (fun () ->
        Process_eio.write_line stdin_w (encode json))
    in
    let send_context ~on_write_start json =
      with_optional_idle_timeout clock (current_window ()) (fun () ->
        let payload = encode json in
        let* () = admit () in
        on_write_start ();
        Process_eio.write_line stdin_w payload;
        Ok ())
    in
    let receive () =
      let window = current_window () in
      try
        with_optional_idle_timeout clock window (fun () ->
          Eio.Buf_read.line reader)
        |> Runtime_official_client_json.decode_line ~name:__FUNCTION__ Runtime_claude_frame.parse_wire_line
      with
      | End_of_file ->
        let detail = String.trim (Stderr.contents stderr_tail) in
        (* A client that dies before the turn is admitted submitted nothing,
           so another candidate may still be tried. [turn_admitted] is the
           same fact the control responses above already read. *)
        Error
          (Runtime_claude_error.Process_exited
             { detail = (if detail = "" then "stdout closed" else detail)
             ; turn_admitted = !turn_admitted
             })
      | Idle_timeout seconds -> Error (Runtime_claude_error.Timeout (Runtime_timeout_payload.of_seconds seconds))
      | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | Eio.Time.Timeout as exn -> raise exn
      | exn -> Runtime_claude_error.protocol_error "stdout read" (Printexc.to_string exn)
    in
    Fun.protect
      ~finally:(fun () -> terminate_spawned_process ~sw ~clock proc stdin_w)
      (fun () ->
        run_protocol
          { Runtime_claude_tool_calls.send; send_context; receive }
          ~native_posture:config.Runtime_claude_command.native
          ~dynamic_tools
          ~subscription
          ~session_mode
          ~session_id
          ~prompt
          ~images
          ~on_session_ready:(fun ~session_id ->
            with_admission_timeout (fun () -> on_session_ready ~session_id))
          ~on_turn_starting:(fun ~session_id ->
            with_admission_timeout (fun () -> on_turn_starting ~session_id))
          ~on_terminal_received
          ~on_turn_started:(fun ~session_id ~turn_id ->
            with_admission_timeout (fun () -> on_turn_started ~session_id ~turn_id))
          ~on_prompt_sent
          ~on_stream_event
          ~on_input_observation
          ~turn_admitted
        |> fun result ->
          on_protocol_result result;
          result)))
  with
  | Idle_timeout seconds -> Error (Runtime_claude_error.Timeout (Runtime_timeout_payload.of_seconds seconds))
  | Eio.Time.Timeout as exn -> raise exn
;;

let validate_prompt config ~session_mode ~prompt =
  let* () = Runtime_claude_command.validate_process_config config in
  if String.trim prompt = ""
  then Error (Runtime_claude_error.Invalid_config "prompt must not be empty")
  else
    match session_mode with
    | Runtime_claude_turn.Resume { session_id } when String.trim session_id = "" ->
      Error (Runtime_claude_error.Invalid_config "resume session_id must not be empty")
    | Runtime_claude_turn.Start | Runtime_claude_turn.Start_unsaved | Runtime_claude_turn.Resume _ -> Ok ()
;;

(* A turn declares a few hundred tools, and this runs before the account is
   asked and again before the client starts. *)
let validate_dynamic_tools tools =
  let seen = Hashtbl.create (List.length tools) in
  let valid_tool_character = function
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> true
    | _ -> false
  in
  let rec loop = function
    | [] -> Ok ()
    | (tool : Runtime_claude_turn.dynamic_tool) :: rest ->
      let name = String.trim tool.Runtime_claude_turn.name in
      if name = ""
      then Error (Runtime_claude_error.Invalid_config "dynamic tool name must not be empty")
      else if Hashtbl.mem seen name
      then
        Error
          (Runtime_claude_error.Invalid_config (Printf.sprintf "duplicate dynamic tool name %S" name))
      else if not (String.for_all valid_tool_character name)
      then
        Error
          (Runtime_claude_error.Invalid_config
             (Printf.sprintf
                "dynamic tool name %S contains a character unsupported by Claude Code allowedTools"
                name))
      else (
        Hashtbl.add seen name ();
        loop rest)
  in
  loop tools
;;

let validate_turn_inputs ~dynamic_tools ~images =
  let* () =
    Runtime_official_client_tool.validate_image_inputs images
    |> Result.map_error (fun detail -> Runtime_claude_error.Invalid_config detail)
  in
  validate_dynamic_tools dynamic_tools
;;

let validate_turn ?(dynamic_tools = []) ?(session_mode = Runtime_claude_turn.Start_unsaved) config ~prompt ~images =
  let* () = validate_prompt config ~session_mode ~prompt in
  validate_turn_inputs ~dynamic_tools ~images
;;

let purge_project ~mgr ~clock ~cwd ~account ~cli_path ~timeout_s ~project =
  match
    with_idle_timeout clock timeout_s (fun () ->
      Runtime_claude_command.find_program ~command:cli_path)
  with
  | exception Idle_timeout seconds ->
    Runtime_claude_project_purge.Project_not_purged
      (Printf.sprintf "no worker looked for claude within the %.0f s budget" seconds)
  | Ok cli_path ->
    Runtime_claude_project_purge.purge_project_with_program ~mgr ~clock ~cwd ~account ~cli_path ~timeout_s ~project
  | Error error ->
    Runtime_claude_project_purge.Project_not_purged (Runtime_official_cli_install.path_error_message error)
;;

(* The windows belong to the account the turn runs on, whoever asked for the
   turn. *)
let recording_usage ~account on_stream_event =
  let scope =
    Runtime_account_access.claude_quota_scope
      (Runtime_account_access.seal (Runtime_account_access.account account))
  in
  Some
    (fun event ->
      (match event with
       | Runtime_claude_stream_event.Usage_windows_reported report ->
         Runtime_provider_usage_window.record ~scope ~observed_at:(Time_compat.now ()) report
       | Turn_started _ | Text_delta _ | Thinking_delta _ | Child_content_observed _
       | Content_block_stopped _ | Dynamic_tool_started _ | Dynamic_tool_finished _
       | Native_tool_started _ | Native_tool_finished _ | Native_tool_progress _
       | Native_task_observed _ | Provider_retry_observed _ | Conversation_compacted
       | Usage_reported _ | Turn_finished _ -> ());
      Option.iter (fun observe -> observe event) on_stream_event)
;;

let run_turn ?(on_protocol_result = ignore) ?(dynamic_tools = []) ?reasoning_effort
    ?(session_mode = Runtime_claude_turn.Start_unsaved) ?admitted_subscription ?on_spawned
    ?(on_prompt_sent = fun () -> ()) ~mgr ~clock ~cwd
    ?(on_session_ready = fun ~session_id:_ -> Ok ())
    ?(on_turn_starting = fun ~session_id:_ -> Ok ()) ?authorize_input
    ?(on_turn_started = fun ~session_id:_ ~turn_id:_ -> Ok ())
    ?(on_terminal_received = fun () -> ()) ?on_stream_event ?on_input_observation ~account config
    ~prompt ~images =
  let on_stream_event = recording_usage ~account on_stream_event in
  let result =
    (* The native tools of a turn reach what the user of
       the server process can read, and a multi-account process allows none
       (plan D3c). Judged before anything starts. The look for a person's
       folder waits for a free worker, so it has the admission bound, which
       the checks of the input found usable. *)
    let* () = validate_turn ~dynamic_tools ~session_mode config ~prompt ~images in
    let* () =
      match
        with_idle_timeout clock config.Runtime_claude_command.admission_timeout_s (fun () ->
          Runtime_account_access.authorize_native_for_account account config.Runtime_claude_command.native)
      with
      | exception Idle_timeout seconds ->
        Error (Runtime_claude_error.Timeout (Runtime_timeout_payload.of_seconds seconds))
      | Ok () -> Ok ()
      | Error refusal ->
        Error (Runtime_claude_error.Invalid_config (Runtime_account_access.native_refusal_to_string refusal))
    in
    let* _ = Runtime_claude_command.reasoning_args reasoning_effort in
    let* config = Runtime_claude_command.with_program ~clock config in
    let* subscription =
      match admitted_subscription with
      | Some subscription -> Ok subscription
      | None -> Runtime_claude_auth_status.probe_subscription ~mgr ~clock ~cwd ~account config
    in
    let session_id =
      match session_mode with
      | Runtime_claude_turn.Start | Runtime_claude_turn.Start_unsaved -> Random_id.uuid_v7 ()
      | Runtime_claude_turn.Resume { session_id } -> session_id
    in
    Log.Runtime_agent.info
      "Claude Code turn starting (authentication=%s)"
      (Runtime_claude_account.authentication_to_string subscription.Runtime_claude_account.authentication);
    try
      run_spawned
        ~on_protocol_result
        ?on_spawned
        ~authorize_input
        ~mgr
        ~clock
        ~cwd
        ~account
        config
        ~dynamic_tools
        ~reasoning_effort
        ~session_mode
        ~session_id
        ~subscription
        ~prompt
        ~images
        ~on_session_ready
        ~on_turn_starting
        ~on_terminal_received
        ~on_turn_started
        ~on_prompt_sent
        ~on_stream_event
        ~on_input_observation
    with
    | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Idle_timeout seconds -> Error (Runtime_claude_error.Timeout (Runtime_timeout_payload.of_seconds seconds))
    | Eio.Time.Timeout as exn -> raise exn
    | Runtime_claude_error.Runtime_error error -> Error error
    | exn ->
      (* Read before anything else runs: the backtrace belongs to this raise.
         Nothing else records where the exception came from -- the typed error
         and the turn-failed line below carry only its text. *)
      let backtrace = Printexc.get_backtrace () in
      Llm_provider.Reserved_exn.reraise_if_reserved exn;
      Log.Runtime_agent.error
        "Claude Code runtime raised outside the protocol: %s\nBacktrace: %s"
        (Printexc.to_string exn)
        backtrace;
      Error (Runtime_claude_error.Unhandled_exception (Printexc.to_string exn))
  in
  (match result with
   | Ok turn ->
     Log.Runtime_agent.info
       "Claude Code turn completed (session_id=%s turn_id=%s model=%s)"
       turn.Runtime_claude_turn.session_id
       turn.Runtime_claude_turn.turn_id
       turn.Runtime_claude_turn.model
   | Error (Runtime_claude_error.Stopped_by_host { stop; _ } as stopped)
     when not (Runtime_official_client_tool.host_stop_failed stop) ->
     (* The host ended the turn on purpose, at a terminal tool boundary or
        after a repeated tool call, and the keeper settles it as a completed
        or yielded turn. Fifty of these read as failures on 2026-09-02. A
        terminal tool that failed falls through to the warning below. *)
     Log.Runtime_agent.info
       "Claude Code turn stopped by host: %s"
       (Runtime_claude_error.error_to_string stopped)
   | Error
       (( Runtime_claude_error.Invalid_config _ | Runtime_claude_error.Spawn_refused _ | Runtime_claude_error.Protocol_error _ | Runtime_claude_error.Subscription_required _
        | Runtime_claude_error.Unsupported_control_request _ | Runtime_claude_error.Turn_transport_interrupted _
        | Runtime_claude_error.Context_window_exceeded _ | Runtime_claude_error.Turn_failed _ | Runtime_claude_error.Turn_failed_with_observation _
        | Runtime_claude_error.Startup_refused _ | Runtime_claude_error.Stopped_by_host _ | Runtime_claude_error.Quota_blocked _ | Runtime_claude_error.Process_exited _
        | Runtime_claude_error.Unhandled_exception _ | Runtime_claude_error.Timeout _ ) as error) ->
     (* The sibling branches above pass [error_to_string]; this one passed only
        the kind, so every failure that does not stop at a host boundary landed
        in the log as a bare "kind=turn_failed". [Turn_failed] carries its
        detail, so the reason existed and was dropped at the call rather than
        never produced -- a turn that ran 184s before failing on 2026-09-12
        17:08:06 KST could not be told from an instant one afterwards. *)
     Log.Runtime_agent.warn
       "Claude Code turn failed (kind=%s): %s"
       (Runtime_claude_error.error_kind error)
       (Runtime_claude_error.error_to_string error));
  result
;;
