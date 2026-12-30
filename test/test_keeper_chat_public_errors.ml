open Alcotest

module E = Masc.Keeper_chat_events
module L = Masc.Keeper_chat_event_log
module Notice = Masc.Keeper_chat_notice
module R = Masc.Keeper_secret_redaction
module Projection = Server_keeper_chat_agui_projection
module Replay = Server_keeper_chat_replay
module Autonomous = Masc.Keeper_autonomous_stream

(* The message and code a masc.KEEPER_TURN_FAILED frame carries, or None for
   every other frame. A journal Event_error is a turn's failure on the wire;
   the run's RUN_ERROR comes from the operation record. *)
let turn_failure_of (event : Ag_ui.event) =
  match (event :> Keeper_chat_wire.Keeper_chat_wire_t.frame) with
  | Custom { name = Keeper_turn_failed; value; _ } ->
    let open Yojson.Safe.Util in
    Some (value |> member "message" |> to_string, value |> member "code" |> to_string)
  | Custom _ | Run_started _ | Run_finished _ | Run_error _ | Text_message_start _
  | Text_message_content _ | Text_message_end _ | Reasoning_start _ | Reasoning_message_start _
  | Reasoning_message_content _ | Reasoning_message_end _ | Reasoning_end _
  | Tool_call_start _ | Tool_call_args _ | Tool_call_end _ | Messages_snapshot _ -> None

let private_secret = "orchid river seventy nine"
let private_path = "/private/example/.masc/keepers/alpha/events"
let private_detail = private_secret ^ " at " ^ private_path

let assert_private_absent wire =
  List.iter
    (fun value -> check bool "private diagnostic stays internal" false
       (Astring.String.is_infix ~affix:value wire))
    [private_secret; private_path]
;;

let started = E.Run_started {run_id="keeper-operation-run-public"; thread_id="keeper:public"}

let only_frame = function
  | [ frame ] -> frame
  | frames -> failf "expected one frame, got %d" (List.length frames)
;;

let entries ending : L.journaled_event list =
  [{seq=0;ts=10.;event=started}; {seq=1;ts=11.;event=ending}]
;;

let test_public_terminal_is_safe_and_matches_replay () =
  let ending = E.event_error private_detail in
  let state,_ = Projection.project ~seq:0 ~timestamp:10. ~redact_text:Fun.id Projection.initial started in
  let _,live = Projection.project ~seq:1 ~timestamp:11. ~redact_text:Fun.id state ending in
  let live_position, live = only_frame live in
  let replayed = Replay.replay ~redact_text:Fun.id ~resume:(Replay.From_seq 0) (entries ending) in
  (match replayed with
   | [ _; (position, event) ] -> check string "live and replay share exact safe bytes"
       (Ag_ui.chat_event_to_sse ~position:live_position live) (Ag_ui.chat_event_to_sse ~position event)
   | _ -> fail "replay lost the actual terminal");
  (match turn_failure_of live with
   | Some (message, code) ->
     check string "stable public code" E.public_error_code code;
     check string "fixed public message" E.public_error_message message
   | None -> fail "the live turn failure is not masc.KEEPER_TURN_FAILED");
  assert_private_absent (Ag_ui.event_to_sse live)
;;

let test_typed_failure_boundaries () =
  let open Keeper_request_failure in
  let timeout = Provider_timeout { provider = Some private_path; phase = None; detail = private_detail } in
  let gate activity =
    Gate_session_full
      { approval_id = private_secret; runtime_id = private_path; session_id = private_secret
      ; recovery_id = private_secret; activity }
  in
  let tool_effect effect_disposition =
    Keeper_internal_error.Terminal_effect_failed
      { failure_class = Tool_result.Runtime_failure; effect_disposition
      ; detail = Agent_core_terminal_effect { detail = private_detail } }
  in
  let fence cause =
    Masc (Provider_attempt_effect_fenced
            { runtime_id = private_path; effect_disposition = Observation_unavailable
            ; cause = Fenced_masc cause })
  in
  let cases =
    [ timeout, "timeout"
    ; Provider_network { provider = None; kind = Timeout; detail = private_secret }, "timeout"
    ; Context_overflow { limit = None }, "context_full"
    ; gate No_activity_observed, "context_full"
    ; gate Activity_observed, "check_effect"
    ; Input_capacity, "input_limit"
    ; Provider_rate_limited { provider = None; retry_after = Some 2.; detail = private_detail }, "busy"
    ; Operator_cancelled, "interrupted"
    ; Provider_key_refused { provider = private_path; detail = private_secret }, "unavailable"
    ; No_visible_reply, "no_answer"
    ; ( (of_core_error
           (Keeper_official_client_session_refusal.core_error
              Keeper_official_client_session_refusal.Gate_continuation_unresumable)).cause
      , "check_effect" )
    ; Raised { site = Stream_dispatch; exn = "context full: timeout" }, "event_error"
    ; Masc (tool_effect Effect_outcome_unknown), "check_effect"
    ; fence (tool_effect Proven_pre_effect), "check_effect"
    ; fence (tool_effect Proven_post_effect), "effect_committed" ]
  in
  List.iter (fun (cause, expected) ->
    let issue = Notice.of_request { cause } in
    check string "typed classification" expected (Notice.to_wire issue);
    let private_event = E.event_error ~issue private_detail in
    let public_event = E.public_content ~redact_text:Fun.id private_event in
    let encoded = L.keeper_chat_event_to_json public_event in
    assert_private_absent (Yojson.Safe.to_string encoded);
    check bool "public journal preserves classification" true
      (L.keeper_chat_event_of_json encoded = Ok public_event);
    let _, frames =
      Projection.project ~seq:1 ~timestamp:11. ~redact_text:Fun.id Projection.initial private_event
    in
    let _, frame = only_frame frames in
    check (option (pair string string)) "live error contains only the public cause"
      (Some (Notice.message issue, expected)) (turn_failure_of frame);
    assert_private_absent (Ag_ui.event_to_sse frame)) cases
;;

let test_legacy_terminal_has_no_inferred_cause () =
  let wire = `Assoc ["type", `String "event_error"; "message", `String "timeout"] in
  check bool "legacy text is never classified by content" true
    (L.keeper_chat_event_of_json wire = Ok (E.event_error "timeout"));
  check bool "unknown cause is rejected" true
    (Result.is_error
       (L.keeper_chat_event_of_json
          (`Assoc ["type", `String "event_error"; "message", `String ""; "issue", `String "other"])))
;;

let with_base f =
  let base = Filename.temp_file "keeper-public-errors-" "" in
  Unix.unlink base;
  Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () -> f base)
;;

let test_unanswered_turn_after_an_attempt () =
  let module Stream = Masc.Keeper_turn_stream in
  let module Hooks = Masc.Keeper_hooks_agent_core in
  with_base @@ fun base_path ->
  Eio_main.run @@ fun _env ->
  let create () =
    Stream.create ~base_path ~redaction:R.empty ~generation:1
      ~stored_attachments:(fun _ -> []) ~publish:(fun _ -> ())
  in
  let observe stream reading =
    match Stream.on_observation stream (Hooks.Attempt_effect reading) with
    | Ok () -> ()
    | Error detail -> fail detail
  in
  let notice stream =
    Notice.of_request ~effect_attempted:(Stream.effect_attempted stream)
      { cause = Keeper_request_failure.No_visible_reply }
  in
  let stream = create () in
  observe stream No_effect_observed;
  observe stream Observation_unavailable;
  check string "neither a read nor missing evidence claims execution"
    "no_answer" (Notice.to_wire (notice stream));
  observe stream Effect_attempted;
  observe stream No_effect_observed;
  ignore (Stream.close stream);
  let issue = notice stream in
  check string "another candidate cannot retract the risk" "check_effect" (Notice.to_wire issue);
  let public = E.public_content ~redact_text:Fun.id (E.event_error ~issue private_detail) in
  let encoded = L.keeper_chat_event_to_json public in
  assert_private_absent (Yojson.Safe.to_string encoded);
  check bool "public journal keeps the warning" true (L.keeper_chat_event_of_json encoded = Ok public);
  let fresh = create () in
  ignore (Stream.close fresh);
  observe fresh Effect_attempted;
  check string "another turn and late reports do not inherit the warning"
    "no_answer" (Notice.to_wire (notice fresh))
;;

let read_journal path =
  match L.read_journal_path_result path with
  | Ok entries -> entries
  | Error L.Journal_missing -> fail "actual journal was not written"
  | Error (Journal_unreadable detail | Journal_corrupt detail) -> fail detail
  | Error (Journal_unsupported_version version) -> fail (L.version_mismatch_to_string version)
;;

let test_public_journal_copy_redacts_captured_exact_secret () =
  with_base @@ fun base_path ->
  let secret_file = Filename.concat base_path "captured-secret.txt" in
  let channel = open_out_bin secret_file in
  output_string channel (private_secret ^ "\n");
  close_out channel;
  let redaction = R.snapshot_with_additional_secret_files
      ~redact_identity_scalars:true ~additional_secret_files:[secret_file]
      ~base_path ~keeper_name:"public" in
  let redact_text = R.redact_text redaction in
  check string "non-prefix exact secret is actually captured" "[REDACTED]" (redact_text private_secret);
  let journal = L.open_journal ~base_dir:base_path ~keeper_name:"public" ~operation_id:"public-operation" () in
  Eio_main.run @@ fun _ ->
  Eio.Switch.run @@ fun sw ->
  let bus = E.create ~recorder:{ sw; record = (fun batch ->
      L.append_batch journal
        (List.map (fun (row : E.published) ->
           { row with event = E.public_content ~redact_text row.event }) batch)) } () in
  List.iter (E.publish bus)
    [started; E.Text_delta {text="answer " ^ private_secret;response=Server_text};
     E.event_error private_detail];
  let path = L.journal_path ~base_dir:base_path ~keeper_name:"public" ~operation_id:"public-operation" in
  let persisted = read_journal path in
  check int "actual journal retains all event facts" 3 (List.length persisted);
  List.iter (fun row -> assert_private_absent (Yojson.Safe.to_string (L.journaled_event_to_json row))) persisted;
  let first = E.subscribe bus in
  let second = E.subscribe bus in
  let third = E.subscribe bus in
  (match first,second,third with
   | E.Next _,E.Next _,E.Next (E.Event_error { message; _ }) ->
     check string "internal bus still carries its original diagnostic" private_detail message
   | _ -> fail "internal event order or diagnostic changed");
  let frames = Replay.replay ~redact_text ~resume:Replay.Whole_turn persisted in
  (* The turn's start, the message's start and content, the end the error
     closes it with, the turn's failure. *)
  check int "safe journal remains replayable" 5 (List.length frames);
  List.iter (fun (position,event) -> assert_private_absent (Ag_ui.chat_event_to_sse ~position event)) frames
;;

let test_approval_masks_a_value_that_holds_the_scheme () =
  with_base @@ fun base_path ->
  let secret_file = Filename.concat base_path "captured-secret.txt" in
  let secret = "Bearer abc123def" in
  Out_channel.with_open_bin secret_file (fun channel -> output_string channel secret);
  let redaction = R.snapshot_with_additional_secret_files
      ~redact_identity_scalars:true ~additional_secret_files:[secret_file]
      ~base_path ~keeper_name:"public" in
  let command = "run with " ^ secret ^ "; make deploy" in
  let request = E.Tool_approval_requested
      { occurrence = None; tool_call_id = "call"; approval_id = "approval"; tool_call_name = "Execute"
      ; args = Yojson.Safe.to_string (`Assoc [ "command", `String command ])
      ; question = command; because = command } in
  match E.mask_approval_values redaction request
        |> E.public_content ~redact_text:(R.redact_text redaction) with
  | E.Tool_approval_requested { args; question; because; _ } ->
    let shown = "run with [REDACTED]; make deploy" in
    check string "arguments" (Yojson.Safe.to_string (`Assoc [ "command", `String shown ])) args;
    check string "question" shown question;
    check string "reason" shown because
  | _ -> fail "the approval became another event"
;;

let test_legacy_empty_error_has_safe_public_terminal () =
  with_base @@ fun base_path ->
  let journal = L.open_journal ~base_dir:base_path ~keeper_name:"public" ~operation_id:"legacy-operation" () in
  L.append_batch journal (entries (E.event_error ""));
  let persisted = read_journal (L.journal_path ~base_dir:base_path ~keeper_name:"public" ~operation_id:"legacy-operation") in
  (match Replay.replay ~redact_text:Fun.id ~resume:(Replay.From_seq 0) persisted with
   | [ _; (_, event) ] ->
     (match turn_failure_of event with
      | Some (message, _) ->
        check string "empty private diagnostic maps to safe message"
          E.public_error_message message
      | None -> fail "actual turn failure is not masc.KEEPER_TURN_FAILED")
   | _ -> fail "empty diagnostic lost its valid terminal fact");
  check bool "malformed journal schema remains rejected" true
    (Result.is_error (L.journaled_event_of_json (`Assoc ["v",`Int 2;"seq",`Int 0])))
;;

let test_public_protocol_error_keeps_kind_without_diagnostic () =
  let error : E.stream_protocol_error =
    {kind=Media_persist_failed;quarantined_occurrence=None;index=Some 3;
     tool_call_id=Some "call-public";event_type=Some private_path;
     reason=Some private_detail;raw_bytes=Some 64} in
  let original = E.Agent_core_stream_protocol_error error in
  let public = E.public_content ~redact_text:Fun.id original in
  (match public with
   | E.Agent_core_stream_protocol_error safe ->
     check bool "closed protocol kind remains authoritative" true (safe.kind=error.kind);
     check (option string) "actual tool correlation remains" error.tool_call_id safe.tool_call_id;
     check (option string) "public protocol message is fixed"
       (Some E.public_protocol_error_message) safe.reason;
     check (option string) "provider diagnostic event text stays internal" None safe.event_type
   | _ -> fail "public projection changed the event kind");
  let _,projected = Projection.project ~seq:0 ~timestamp:11. ~redact_text:Fun.id Projection.initial original in
  assert_private_absent (Ag_ui.event_to_sse (snd (only_frame projected)))
;;

let test_whole_arguments_hide_the_secrets_of_a_command () =
  let occurrence : E.tool_stream_occurrence =
    { stream_scope = 0; provider_message_id = None; block_index = 0 } in
  let text = Yojson.Safe.to_string (`Assoc [ "command", `String "tool --password fakepw99 && DB_PASSWORD=fakepw88 deploy" ]) in
  let start =
    E.Tool_call_start { occurrence; tool_call_id = Some "call-1"; tool_call_name = "Execute" } in
  let original =
    E.Tool_call_args_snapshot { occurrence; tool_call_id = Some "call-1"; snapshot = text } in
  let hides label text =
    List.iter
      (fun value -> check bool (label ^ " hides " ^ value) false (Astring.String.is_infix ~affix:value text))
      [ "fakepw99"; "fakepw88" ];
    check bool (label ^ " keeps the command") true (Astring.String.is_infix ~affix:"deploy" text)
  in
  hides "journal"
    (Yojson.Safe.to_string (L.keeper_chat_event_to_json (E.public_content ~redact_text:Fun.id original)));
  let project state event = Projection.project ~seq:0 ~timestamp:11. ~redact_text:Fun.id state event in
  let state, _ = project Projection.initial (E.Run_started { run_id = "run-1"; thread_id = "keeper:one" }) in
  let state, _ = project state start in
  let _, frames = project state original in
  hides "wire" (String.concat "" (List.map (fun (_, frame) -> Ag_ui.event_to_sse frame) frames))
;;

let test_public_protocol_error_uses_kind_specific_safe_messages () =
  let check_kind kind ~expected_distinct_from_default =
    let error : E.stream_protocol_error =
      { kind; quarantined_occurrence = None; index = Some 0
      ; tool_call_id = Some "call-timeout"; event_type = Some private_path
      ; reason = Some private_detail; raw_bytes = None } in
    let original = E.Agent_core_stream_protocol_error error in
    let expected = E.public_protocol_error_message_of_kind kind in
    check bool "safe message is non-empty" true (String.trim expected <> "");
    if expected_distinct_from_default then
      check bool "timeout/incomplete message is distinct from generic unusable-event message"
        false (String.equal expected E.public_protocol_error_message);
    (match E.public_content ~redact_text:Fun.id original with
     | E.Agent_core_stream_protocol_error safe ->
       check bool "kind preserved" true (safe.kind = kind);
       check (option string) "kind-specific public message" (Some expected) safe.reason;
       check (option string) "internal event_type omitted" None safe.event_type
     | _ -> fail "public projection changed the event kind");
    let _, projected = Projection.project ~seq:0 ~timestamp:11. ~redact_text:Fun.id Projection.initial original in
    let wire = Ag_ui.event_to_sse (snd (only_frame projected)) in
    assert_private_absent wire;
    check bool "wire carries kind-specific safe message" true
      (Astring.String.is_infix ~affix:expected wire)
  in
  check_kind E.Sse_timeout ~expected_distinct_from_default:true;
  check_kind E.Sse_stream_incomplete ~expected_distinct_from_default:true;
  check_kind E.Tool_call_incomplete ~expected_distinct_from_default:true;
  check bool "a partial call and a partial response have different messages" false
    (String.equal
       (E.public_protocol_error_message_of_kind E.Tool_call_incomplete)
       (E.public_protocol_error_message_of_kind E.Sse_stream_incomplete));
  check_kind E.Sse_undeclared_reasoning_member ~expected_distinct_from_default:true;
  List.iter
    (fun kind ->
       let msg = E.public_protocol_error_message_of_kind kind in
       check bool "every closed kind has a non-empty safe public message" true
         (String.trim msg <> ""))
    E.all_of_stream_protocol_error_kind
;;

let rec ensure_dir path =
  if not (Sys.file_exists path) then begin
    ensure_dir (Filename.dirname path);
    Unix.mkdir path 0o700
  end
;;

let write_secret path value =
  ensure_dir (Filename.dirname path);
  let channel = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out channel)
    (fun () -> output_string channel (value ^ "\n"))
;;

let turn_error_logs since =
  Log.Ring.recent ~since_seq:since ()
  |> List.filter (fun (entry : Log.Ring.entry) ->
      Astring.String.is_infix ~affix:"keeper_turn_error incident_id=" entry.message)
;;

let test_autonomous_failure_redacts_log_with_captured_snapshot () =
  Eio_main.run @@ fun _ ->
  Eio.Switch.run @@ fun sw ->
  with_base @@ fun base_path ->
  let keeper_name = "autonomous-public" in
  let turn_ref = Ids.Turn_ref.make ~trace_id:"public-autonomous-trace" ~absolute_turn:3 in
  let secret_file = R.ssh_remote_token_file ~base_path ~keeper_name in
  write_secret secret_file private_secret;
  let stream = Autonomous.create ~sw ~base_path ~keeper_name ~turn_ref in
  (* Rotation after admission cannot remove a secret from this turn's snapshot. *)
  write_secret secret_file "replacement credential thirty seven";
  let before = (Log.Ring.bounds ()).total - 1 in
  Autonomous.finish stream (Autonomous.Failed ("provider rejected " ^ private_secret));
  let logs = turn_error_logs before in
  check int "one real autonomous diagnostic" 1 (List.length logs);
  let diagnostic = (List.hd logs).Log.Ring.message in
  check bool "captured exact secret stays out of operator log" false
    (Astring.String.is_infix ~affix:private_secret diagnostic);
  check bool "useful diagnostic survives" true
    (Astring.String.is_infix ~affix:"provider rejected [REDACTED]" diagnostic);
  check bool "actual turn correlates the diagnostic" true
    (Astring.String.is_infix ~affix:(Ids.Turn_ref.to_string turn_ref) diagnostic);
  let persisted = read_journal
      (L.turn_journal_path ~base_dir:base_path ~keeper_name ~turn_ref) in
  check bool "actual journal retains the safe terminal" true
    (List.exists (fun (row : L.journaled_event) -> match row.event with
      | E.Event_error { message; _ } -> String.equal message E.public_error_message
      | _ -> false) persisted);
  check bool "a turn that failed with no stream open records no stream error" false
    (List.exists (fun (row : L.journaled_event) -> match row.event with
      | E.Agent_core_stream_protocol_error _ -> true
      | _ -> false) persisted);
  List.iter (fun row -> assert_private_absent
    (Yojson.Safe.to_string (L.journaled_event_to_json row))) persisted;
  check bool "finished autonomous identity released" true
    (Option.is_none (Autonomous.current ~base_path ~keeper_name));
  Autonomous.finish stream (Autonomous.Failed "late duplicate");
  check int "closed producer cannot log a second failure" 1
    (List.length (turn_error_logs before))
;;

let test_autonomous_cancel_has_no_failure_diagnostic () =
  Eio_main.run @@ fun _ ->
  Eio.Switch.run @@ fun sw ->
  with_base @@ fun base_path ->
  let keeper_name = "autonomous-cancel" in
  let turn_ref = Ids.Turn_ref.make ~trace_id:"public-autonomous-cancel" ~absolute_turn:4 in
  let stream = Autonomous.create ~sw ~base_path ~keeper_name ~turn_ref in
  let before = (Log.Ring.bounds ()).total - 1 in
  Autonomous.finish stream Autonomous.Cancelled;
  check int "cancellation invents no failed-turn diagnostic" 0
    (List.length (turn_error_logs before));
  check bool "cancelled autonomous identity released" true
    (Option.is_none (Autonomous.current ~base_path ~keeper_name));
  let persisted = read_journal
      (L.turn_journal_path ~base_dir:base_path ~keeper_name ~turn_ref) in
  check bool "cancelled producer retains its terminal fact" true
    (List.exists (fun (row : L.journaled_event) -> match row.event with
      | E.Event_error _ -> true
      | _ -> false) persisted)
;;

let () =
  run "Keeper public error boundaries"
    ["public copies",[
      test_case "closed terminal classes and effects" `Quick test_typed_failure_boundaries;
      test_case "a missing reply after a possible effect warns before a repeat" `Quick
        test_unanswered_turn_after_an_attempt;
      test_case "journal errors keep unknown text opaque" `Quick test_legacy_terminal_has_no_inferred_cause;
      test_case "terminal live/replay bytes are safe and identical" `Quick test_public_terminal_is_safe_and_matches_replay;
      test_case "real journal captures exact-secret public copies" `Quick test_public_journal_copy_redacts_captured_exact_secret;
      test_case "approval masks a value that holds the scheme" `Quick test_approval_masks_a_value_that_holds_the_scheme;
      test_case "legacy empty error preserves a safe terminal fact" `Quick test_legacy_empty_error_has_safe_public_terminal;
      test_case "protocol error retains typed kind and safe message" `Quick test_public_protocol_error_keeps_kind_without_diagnostic;
      test_case "whole arguments hide the secrets of a command" `Quick test_whole_arguments_hide_the_secrets_of_a_command;
      test_case "timeout and incomplete protocol errors use kind-specific safe messages" `Quick test_public_protocol_error_uses_kind_specific_safe_messages;
      test_case "autonomous failure log keeps captured exact secrets private" `Quick test_autonomous_failure_redacts_log_with_captured_snapshot;
      test_case "autonomous cancellation has no failed-turn diagnostic" `Quick test_autonomous_cancel_has_no_failure_diagnostic]]
