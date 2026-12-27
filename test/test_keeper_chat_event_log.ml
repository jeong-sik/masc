(* Canonical keeper chat event log: codec, journal, and
   golden replay tests. *)

module E = Masc.Keeper_chat_events
module L = Masc.Keeper_chat_event_log
module Blocks = Masc.Keeper_chat_blocks
module Surface = Masc.Keeper_surface_post
module Outcome = Masc.Keeper_turn_outcome
module Projection = Server_keeper_chat_agui_projection

(* The attachment whose digest repeats one hex digit. *)
let attachment digit =
  Result.get_ok (Attachment_store.parse_id (Attachment_store.id_prefix ^ String.make 64 digit))

let occurrence : E.tool_stream_occurrence =
  { stream_scope = 7; provider_message_id = Some "pm-1"; block_index = 2 }

let occurrence_anon : E.tool_stream_occurrence =
  { stream_scope = 0; provider_message_id = None; block_index = 0 }

let usage_full : Agent_core.Types.api_usage =
  { input_tokens = 10
  ; output_tokens = 4
  ; cache_creation_input_tokens = 1
  ; cache_read_input_tokens = 2
  ; cost_usd = Some 0.001
  }

let delta_usage_partial : Agent_core.Types.delta_usage =
  { input_tokens = Some 10
  ; output_tokens = None
  ; cache_creation_input_tokens = Some 1
  ; cache_read_input_tokens = None
  ; cost_usd = None
  ; reasoning_tokens = Some 42
  ; cache_write_lifetime = Some One_hour
  ; cache_snapshot = true
  ; gateway_spend = None
  ; cache_write_breakdown =
      Some
        { provider_default_input_tokens = 30
        ; one_hour_input_tokens = 60
        ; twelve_hour_input_tokens = 90
        ; rejected_fields = [ One_hour_bucket ]
        }
  }

let protocol_error_full : E.stream_protocol_error =
  { kind = E.Tool_args_without_start
  ; quarantined_occurrence = Some occurrence
  ; index = Some 2
  ; tool_call_id = Some "tc-1"
  ; event_type = Some "content_block_delta"
  ; reason = Some "args before start"
  ; raw_bytes = Some 128
  }

let protocol_error_sparse : E.stream_protocol_error =
  { kind = E.Sse_stream_incomplete
  ; quarantined_occurrence = None
  ; index = None
  ; tool_call_id = None
  ; event_type = None
  ; reason = None
  ; raw_bytes = None
  }

(* One instance per [keeper_chat_event] constructor, covering both
   population variants of every option field. *)
let all_events : E.keeper_chat_event list =
  let approval_id = Random_id.uuid_v7 () in
  [ E.Run_started { run_id = "run-1"; thread_id = "thread-1" }
  ; E.Batch_bound {
      operation_id = (match Masc.Keeper_owner.Chat_operation.Operation_id.of_string "batch-member" with Ok id -> id | Error detail -> Alcotest.fail detail);
      execution_id = (match Masc.Keeper_owner.Chat_operation.Operation_id.of_string "batch-owner" with Ok id -> id | Error detail -> Alcotest.fail detail) }
  ; E.Text_message_start { message_id = "msg-1"; role = E.User }
  ; E.Text_message_start { message_id = "msg-2"; role = E.Assistant }
  ; E.Text_delta {text="hello"; response=Server_text}
  ; E.Text_message_end
  ; E.External_effect_completed
      { target =
          Surface.Delivered_to_slack { channel_id = "C123"; thread_ts = Some "1700.5" }
      }
  ; E.External_effect_completed { target = Surface.Delivered_to_dashboard }
  ; E.Run_finished { run_id = "run-1" }
  ; E.event_error "boom"
  ; E.event_error ~issue:Masc.Keeper_chat_notice.interrupted "halted"
  ; E.Reply_details
      { terminal_stream_scope = Some 3; reply = "done"
      ; turn_outcome = Outcome.Visible_reply
      ; turn_ref = Ids.Turn_ref.make ~trace_id:"trace-1" ~absolute_turn:3
      }
  ; E.Continuation_checkpoint { message = "paused"; request_id = Some "req-9" }
  ; E.Continuation_checkpoint { message = "paused"; request_id = None }
  ; E.Agent_core_stream_connected
  ; E.Provider_retry_observed
      { attempt = {Runtime_native_tasks.routing_run_id="routing-retry";
          runtime_id="claude-fixture";lane_attempt_index=1};
        retry = {Runtime_claude_api_retry.observation_id="retry-fixture";
          attempt=1;max_retries=10;retry_delay_ms=615;error_status=None} }
  ; E.Agent_core_runtime_attempt_started { runtime_id = Some "claude-3-7-sonnet"; attempt_index = Some 1 }
  ; E.Agent_core_runtime_attempt_started { runtime_id = None; attempt_index = None }
  ; E.Agent_core_stream_message_start
      { content_generation=4; stream_scope = 0; provider_message_id = "pm-1"; model = "kimi-for-coding"; usage = Some usage_full }
  ; E.Agent_core_stream_message_start
      { content_generation=0; stream_scope = 0; provider_message_id = "pm-2"; model = "m"; usage = None }
  ; E.Agent_core_stream_message_delta
      {content_generation=4; stream_scope = 0; stop_reason = Some Agent_core.Types.EndTurn
      ; usage = Some delta_usage_partial
      }
  ; E.Agent_core_stream_message_delta {content_generation=0; stream_scope = 0; stop_reason = None; usage = None }
  ; E.Agent_core_stream_message_stop {response_generation=4; response_scope=0}
  ; E.Agent_core_stream_ping
  ; E.Agent_core_content_block_start
      { index = 0
      ; content_type = "tool_use"
      ; tool_call_id = Some "tc-1"
      ; tool_call_name = Some "read_file"
      }
  ; E.Agent_core_content_block_start
      { index = 1; content_type = "text"; tool_call_id = None; tool_call_name = None }
  ; E.Model_content_activity {content_generation=0; content_scope=0; content_index=0;
      content_provider_message_id=None; channel=E.Model_thinking; state=E.Content_observed}
  ; E.Model_content_activity {content_generation=0; content_scope=0; content_index=0;
      content_provider_message_id=None; channel=E.Model_thinking; state=E.Content_ended}
  ; E.Agent_core_content_block_stop { index = 0 }
  ; E.Agent_core_thinking_delta {response={response_generation=4;response_scope=0}; index = 3; delta = "pondering" }
  ; E.Agent_core_thinking_snapshot {response={response_generation=1;response_scope=7};index=3;snapshot="full reasoning"}
  ; E.Agent_core_thinking_signature_delta { index = 3; signature_bytes = 42 }
  ; E.Agent_core_media_delta
      { index = 4
      ; media_type = "image/png"
      ; source_type = Agent_core.Types.Base64_kind
      ; media_ref = "/api/v1/media/tok-1"
      ; response = {response_generation=3; response_scope=2}
      }
  ; E.Agent_core_stream_protocol_error protocol_error_full
  ; E.Agent_core_stream_protocol_error protocol_error_sparse
  ; E.Tool_call_start
      { occurrence; tool_call_id = Some "tc-1"; tool_call_name = "read_file" }
  ; E.Tool_call_admitted
      { occurrence; tool_call_id = Some "tc-1"; provider_tool_name = "read_file1"; tool_call_name = "read_file" }
  ; E.Tool_call_args
      { occurrence = occurrence_anon; tool_call_id = None; delta = "{\"path\":" }
  ; E.Tool_call_args_snapshot
      { occurrence; tool_call_id = None; snapshot = "{\"path\":\"/tmp\"}" }
  ; E.Tool_call_end { occurrence; tool_call_id = Some "tc-1" }
  ; E.Native_tool_start { occurrence; tool_call_id = Some "native-1"; tool_call_name = Some "Read" }
  ; E.Native_tool_end ({ occurrence; tool_call_id = Some "native-1"; tool_call_name = Some "Read" }, Runtime_native_tools.end_observed)
  ; E.Native_tool_start { occurrence = occurrence_anon; tool_call_id = None; tool_call_name = None }
  ; E.Native_tool_end ({ occurrence = occurrence_anon; tool_call_id = None; tool_call_name = None }, Runtime_native_tools.end_observed)
  ; E.Tool_approval_requested
      { occurrence = Some occurrence; tool_call_id = "tc-2"
      ; approval_id
      ; tool_call_name = "bash"
      ; args = "{\"cmd\":\"ls\"}"
      ; question = "allow?"
      ; because = "policy"
      }
  ; E.Tool_approval_settled { tool_call_id = "tc-2"; approval_id; outcome = E.Answered_approve }
  ; E.Tool_result_ready
      { occurrence
      ; tool_call_id = Some "tc-1"
      ; execution_id = Ids.Execution_id.of_string "exec-1"
      ; is_error = None
      }
  ; E.Tool_transcript_committed
      { delivery_key = (match Keeper_chat_delivery_identity.Request_id.of_string "operation-1" with Ok id -> Keeper_chat_delivery_identity.Operation id | Error detail -> failwith detail); execution_id = Ids.Execution_id.of_string "exec-1"; ordinal = 0 }
  ; E.Link_block
      { url = "https://example.com"
      ; title = "Example"
      ; description = Some "desc"
      ; image = None
      }
  ; E.Attachment_emitted
      { attachment_id = attachment 'a'
      ; role = E.Attachment_user
      ; tool_call_id = None
      ; caption = None
      }
  ; E.Attachment_emitted
      { attachment_id = attachment 'b'
      ; role = E.Attachment_tool (Some occurrence)
      ; tool_call_id = Some "tc-img-1"
      ; caption = Some "generated"
      }
  ; E.Attachment_emitted
      { attachment_id = attachment 'c'
      ; role = E.Attachment_assistant
      ; tool_call_id = None
      ; caption = None
      }
  ; E.Image_block { url = "https://example.com/i.png"; caption = Some "cap" }
  ; E.Image_block { url = "https://example.com/j.png"; caption = None }
  ; E.Status_block { kind = Blocks.Continuation_checkpoint }
  ; E.Status_block { kind = Blocks.Awaiting_gate_approval }
  ; E.Audio_block
      { token = "aud-1"
      ; mime = "audio/ogg"
      ; message_text = "hi"
      ; duration_sec = Some 1.5
      }
  ; E.Audio_block { token = "aud-2"; mime = "audio/mp3"; message_text = "yo"; duration_sec = None }
  ; E.Tool_context_block
      { tool_call_id = "tc-3"
      ; name = "grep"
      ; args_summary = "pat x"
      ; result_summary = Some "3 hits"
      }
  ]

(* [keeper_chat_event] has no [equal]; JSON-level round-trip is the equality
   oracle: decode(encode(e)) re-encoded must be byte-identical to encode(e). *)
let test_codec_round_trip_all_constructors () =
  List.iteri
    (fun i event ->
       let encoded = L.keeper_chat_event_to_json event in
       match L.keeper_chat_event_of_json encoded with
       | Error detail ->
         Alcotest.failf "constructor %d failed to decode: %s\njson: %s"
           i detail (Yojson.Safe.to_string encoded)
       | Ok decoded ->
         Alcotest.(check string)
           (Printf.sprintf "constructor %d round-trips" i)
           (Yojson.Safe.to_string encoded)
           (Yojson.Safe.to_string (L.keeper_chat_event_to_json decoded)))
    all_events;
  List.iter (fun charge ->
    let event = E.Agent_core_stream_message_delta
      {content_generation=0; stream_scope = 0;
        stop_reason = None;
        usage = Some { delta_usage_partial with cost_usd = Some charge } } in
    let encoded = L.keeper_chat_event_to_json event in
    let amount = Yojson.Safe.Util.(encoded |> member "usage" |> member "cost_usd" |> to_float) in
    Alcotest.(check (float 1e-9)) "live/durable delta encoder reports the charge" charge amount;
    match L.keeper_chat_event_of_json encoded with
    | Ok (E.Agent_core_stream_message_delta {usage=Some usage; _}) ->
        Alcotest.(check bool) "journal keeps the cache update scope" true usage.cache_snapshot;
        Alcotest.(check bool) "lifetime survives the journal" true
          (usage.cache_write_lifetime = delta_usage_partial.cache_write_lifetime);
        Alcotest.(check bool) "rejected buckets survive the journal" true
          (usage.cache_write_breakdown = delta_usage_partial.cache_write_breakdown);
        Alcotest.(check (option (float 1e-9))) "delta charge and authoritative zero round-trip"
          (Some charge) usage.cost_usd
    | Ok _ | Error _ -> Alcotest.fail "charged delta must decode") [0.001; 0.0];
  let approval_id = Random_id.uuid_v7 () in
  List.iter (fun event ->
    let encoded = L.keeper_chat_event_to_json event in
    Alcotest.(check string) "the approval identity is present in the serialized event"
      approval_id Yojson.Safe.Util.(encoded |> member "approval_id" |> to_string);
    Alcotest.(check bool) "the typed approval identity survives journal decoding" true
      (L.keeper_chat_event_of_json encoded = Ok event))
    [E.Tool_approval_requested {occurrence = None; tool_call_id = "identity-call"; approval_id;
        tool_call_name = "Edit"; args = "{}"; question = "edit?"; because = "policy"};
     E.Tool_approval_settled {tool_call_id = "identity-call"; approval_id; outcome = E.Answered_approve}]

let test_approval_codec_requires_one_nonblank_identity () =
  let approval_id = Random_id.uuid_v7 () in
  let invalid_identities =
    ["missing", []; "null", ["approval_id", `Null];
     "integer", ["approval_id", `Int 1]; "empty", ["approval_id", `String ""];
     "whitespace", ["approval_id", `String " \t\r\n"];
     "duplicate", ["approval_id", `String approval_id; "approval_id", `String approval_id]] in
  List.iter (fun (kind, event) ->
    let encoded = L.keeper_chat_event_to_json event in
    Alcotest.(check string) (kind ^ " encodes the exact approval ID")
      approval_id Yojson.Safe.Util.(encoded |> member "approval_id" |> to_string);
    Alcotest.(check bool) (kind ^ " restores the unchanged typed approval") true
      (L.keeper_chat_event_of_json encoded = Ok event);
    let other_fields = Yojson.Safe.Util.to_assoc encoded |> List.remove_assoc "approval_id" in
    List.iter (fun (invalid, identity_fields) ->
      Alcotest.(check bool) (kind ^ " rejects " ^ invalid ^ " approval ID") true
        (Result.is_error (L.keeper_chat_event_of_json
          (`Assoc (identity_fields @ other_fields))))) invalid_identities)
    ["requested", E.Tool_approval_requested
       {occurrence = None; tool_call_id = "identity-call"; approval_id; tool_call_name = "Edit";
        args = "{}"; question = "edit?"; because = "policy"};
     "settled", E.Tool_approval_settled
       {tool_call_id = "identity-call"; approval_id; outcome = E.Answered_approve}]

(* Native ends written before the writer kept a completion have none
   (11,865 rows in the live keeper_turn_events on 2026-10-10). Whether the
   provider reported a status is not known, so such a record reads as
   completion_unrecorded, never as an end seen with no status. A repeated
   completion is refused. *)
let test_native_tool_end_reads_an_omitted_completion_as_unrecorded () =
  let tool = { E.occurrence; tool_call_id = Some "native-1"; tool_call_name = Some "Read" } in
  let ended = E.Native_tool_end (tool, Runtime_native_tools.end_observed) in
  let fields = match L.keeper_chat_event_to_json ended with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "native end must encode as an object" in
  Alcotest.(check bool) "an omitted completion reads as completion_unrecorded" true
    (L.keeper_chat_event_of_json (`Assoc (List.remove_assoc "completion" fields))
     = Ok (E.Native_tool_end (tool, Runtime_native_tools.completion_unrecorded)));
  let unrecorded = E.Native_tool_end (tool, Runtime_native_tools.completion_unrecorded) in
  Alcotest.(check bool) "an unrecorded completion is written and read back as itself" true
    (L.keeper_chat_event_of_json (L.keeper_chat_event_to_json unrecorded) = Ok unrecorded);
  Alcotest.(check bool) "a repeated completion is refused" true
    (Result.is_error (L.keeper_chat_event_of_json
       (`Assoc (fields @ [ "completion", List.assoc "completion" fields ]))))

let test_envelope_round_trip () =
  let entry : L.journaled_event =
    { seq = 3; ts = 1_762_300_000.25; event = E.Text_delta {text="hi"; response=Server_text} }
  in
  let encoded = L.journaled_event_to_json entry in
  Alcotest.(check int) "writer names the persisted epoch" 2
    Yojson.Safe.Util.(encoded |> member "v" |> to_int);
  match L.journaled_event_of_json encoded with
  | Error detail -> Alcotest.failf "envelope decode failed: %s" (L.decode_failure_to_string detail)
  | Ok decoded ->
    Alcotest.(check int) "seq" 3 decoded.seq;
    Alcotest.(check (float 0.0)) "ts" 1_762_300_000.25 decoded.ts;
    Alcotest.(check string)
      "event"
      (Yojson.Safe.to_string (L.keeper_chat_event_to_json entry.event))
      (Yojson.Safe.to_string (L.keeper_chat_event_to_json decoded.event))

let test_envelope_rejects_unknown_version () =
  List.iter (fun actual ->
    (* Even an unrecognizable payload belongs to its explicit foreign epoch. *)
    let json = `Assoc ["v", `Int actual; "foreign_payload", `Null] in
    match L.journaled_event_of_json json with
    | Error (L.Unsupported_version { expected = 2; actual = observed }) ->
        Alcotest.(check int) "foreign epoch is retained" actual observed
    | Error (L.Unsupported_version _) | Error (L.Malformed _) | Ok _ ->
        Alcotest.fail "foreign codec must produce a typed version refusal") [1; 99];
  List.iter (fun json ->
    match L.journaled_event_of_json json with
    | Error (L.Malformed _) -> ()
    | Error (L.Unsupported_version _) | Ok _ ->
        Alcotest.fail "absent, malformed, or duplicate versions must not choose an epoch")
    [`Assoc []; `Assoc ["v", `Null]; `Assoc ["v", `String "2"];
     `Assoc ["v", `Int 1; "v", `Int 2]; `Assoc ["v", `Int 2; "v", `Int 1]]

let test_codec_rejects_unknown_tag () =
  match L.keeper_chat_event_of_json (`Assoc [ "type", `String "nope" ]) with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "unknown event tag must be rejected"

(* The stream bridge writes a response identity on every message start,
   delta, stop and thinking delta. A row without it is refused rather than
   read as a response nobody owns. *)
let test_codec_rejects_stream_rows_without_response_identity () =
  let owner : E.response_identity = {response_generation=4; response_scope=1} in
  let without key event =
    `Assoc (List.filter (fun (name, _) -> not (String.equal name key))
              (Yojson.Safe.Util.to_assoc (L.keeper_chat_event_to_json event))) in
  List.iter (fun (label, key, event) ->
      Alcotest.(check bool) (label ^ " decodes with its identity") true
        (Result.is_ok (L.keeper_chat_event_of_json (L.keeper_chat_event_to_json event)));
      Alcotest.(check bool) (label ^ " without " ^ key ^ " is refused") true
        (Result.is_error (L.keeper_chat_event_of_json (without key event))))
    [ "message start", "content_generation",
      E.Agent_core_stream_message_start
        {content_generation=4; stream_scope=1; provider_message_id="pm"; model="m"; usage=None}
    ; "message delta", "content_generation",
      E.Agent_core_stream_message_delta
        {content_generation=4; stream_scope=1; stop_reason=None; usage=None}
    ; "message stop", "response", E.Agent_core_stream_message_stop owner
    ; "thinking delta", "response", E.Agent_core_thinking_delta {index=0; delta="hmm"; response=owner} ]

(* An attachment row names a stored file by its id. *)
let test_codec_rejects_an_attachment_row_that_names_no_file () =
  let fields =
    E.Attachment_emitted
      { attachment_id = attachment 'a'; role = E.Attachment_user; tool_call_id = None; caption = None }
    |> L.keeper_chat_event_to_json |> Yojson.Safe.Util.to_assoc
  in
  List.iter
    (fun id ->
       let row = `Assoc (("attachment_id", `String id) :: List.remove_assoc "attachment_id" fields) in
       Alcotest.(check bool) (Printf.sprintf "%S is refused" id) true
         (Result.is_error (L.keeper_chat_event_of_json row)))
    [ ""; "att-img"; String.make 64 'a' ]

let append_event journal ~seq ~ts event = L.append_batch journal [ { L.seq; ts; event } ]

(* --- temp-dir idiom (same as test_keeper_chat_store_append_result.ml) --- *)

let temp_base_path prefix =
  Filename.concat
    (Filename.get_temp_dir_name ())
    (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.bits ()))

let read_ok = function
  | Ok entries -> entries
  | Error L.Journal_missing -> Alcotest.fail "journal missing"
  | Error (L.Journal_unreadable detail) -> Alcotest.fail ("journal unreadable: " ^ detail)
  | Error (L.Journal_corrupt detail) -> Alcotest.fail ("journal corrupt: " ^ detail)
  | Error (L.Journal_unsupported_version version) -> Alcotest.fail (L.version_mismatch_to_string version)

let test_persisted_epoch_is_preserved () =
  let base_dir = temp_base_path "keeper-chat-journal-epoch" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "legacy" and operation_id = "old-op" in
    let journal = L.open_journal ~base_dir ~keeper_name ~operation_id () in
    let path = L.journal_path ~base_dir ~keeper_name ~operation_id in
    let write bytes =
      let channel = open_out_bin path in
      Fun.protect ~finally:(fun () -> close_out channel)
        (fun () -> output_string channel bytes) in
    let bytes () =
      let channel = open_in_bin path in
      Fun.protect ~finally:(fun () -> close_in channel)
        (fun () -> really_input_string channel (in_channel_length channel)) in
    let check_version actual = function
      | Error (L.Journal_unsupported_version version) ->
          Alcotest.(check int) "expected epoch" 2 version.expected;
          Alcotest.(check int) "persisted epoch" actual version.actual
      | Ok _ | Error (L.Journal_missing | L.Journal_unreadable _ | L.Journal_corrupt _) ->
          Alcotest.fail "foreign persisted epoch must remain a typed refusal" in
    let check_page actual = function
      | Error (L.Page_unsupported_version version) ->
          Alcotest.(check int) "page retains epoch" actual version.actual
      | Ok _ | Error (L.Page_corrupt _ | L.Page_cursor_mismatch _
          | L.Page_limit_not_positive _ | L.Page_offset_inside_row _ | L.Page_offset_past_rows _) ->
          Alcotest.fail "foreign persisted page must remain a typed refusal" in
    List.iter (fun actual ->
      (* The historical message_start row lacks stream_scope. Epoch rejection
         precedes this field's current-schema validation. *)
      let complete = Printf.sprintf
        "{\"v\":%d,\"seq\":0,\"ts\":1791523291.997777,\"event\":{\"type\":\"agent_core_stream_message_start\",\"provider_message_id\":\"legacy-message\",\"model\":\"gpt-6-luna\"}}\n"
        actual in
      List.iter (fun tail ->
        let original = complete ^ tail in
        write original;
        check_version actual (L.read_journal_path_result path);
        check_version actual (L.next_sequence journal);
        check_version actual (L.next_sequence ~require_existing:true journal);
        check_page actual (L.page_of_rows ~path ~since_seq:L.Whole_turn
          ~start:L.first_row ~limit:10 complete);
        (match L.read_page_path ~path ~since_seq:L.Whole_turn ~start:L.first_row ~limit:10 with
         | Ok result -> check_page actual result
         | Error _ -> Alcotest.fail "window read did not retain its page failure");
        Alcotest.(check bool) "direct append refuses the old file" true
          (Result.is_error (L.append_result journal ~seq:1 ~ts:2. E.Agent_core_stream_ping));
        Alcotest.(check bool) "settlement cannot append into the old epoch" true
          (Result.is_error (L.record_terminal_error journal ~ts:2. ~message:"settled"));
        Alcotest.(check string) "reads and failed writes preserve every byte" original (bytes ()))
        [""; "{\"v\":1,\"seq\":1"];
      let current = L.journaled_event_to_string
        {seq=0;ts=1.;event=E.Agent_core_stream_ping} ^ "\n" in
      write (current ^ complete);
      check_version actual (L.read_journal_path_result path)) [1;99];
    List.iter (fun fragment ->
      write fragment;
      Alcotest.(check bool) "a first-row fragment cannot establish an epoch" true
        (Result.is_error (L.append_result journal ~seq:0 ~ts:1. E.Agent_core_stream_ping));
      Alcotest.(check bool) "settlement preserves an unidentifiable first row" true
        (Result.is_error (L.record_terminal_error journal ~ts:2. ~message:"settled"));
      Alcotest.(check string) "first-row fragment is never guessed or truncated" fragment (bytes ()))
      ["{\"v\":1"; "{\"v\":2"];
    (* A well-formed explicit current epoch still validates its payload. *)
    write "{\"v\":2,\"seq\":0,\"ts\":1,\"event\":{\"type\":\"agent_core_stream_message_start\"}}\n";
    (match L.read_journal_path_result path with
     | Error (L.Journal_corrupt _) -> ()
     | _ -> Alcotest.fail "malformed current payload is corruption"))
;;

let scripted_clock timestamps =
  let remaining = ref timestamps in
  fun () ->
    match !remaining with
    | ts :: rest ->
      remaining := rest;
      ts
    | [] -> failwith "scripted clock exhausted"

let test_journal_round_trip () =
  let base_dir = temp_base_path "keeper-chat-event-log" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let journal =
         L.open_journal ~base_dir ~keeper_name:"golden-keeper" ~operation_id:"op-1" ()
       in
       append_event journal ~seq:0 ~ts:1_762_300_000.0 (E.Text_delta {text="hello"; response=Server_text});
       append_event
         journal
         ~seq:1
         ~ts:1_762_300_000.25
         (E.Agent_core_thinking_delta
            {response={response_generation=0;response_scope=0}; index = 0; delta = "hmm" });
       let journaled = read_ok (L.read_journal journal) in
       Alcotest.(check int) "two lines" 2 (List.length journaled);
       List.iteri
         (fun i (entry : L.journaled_event) ->
            Alcotest.(check int) "seq" i entry.seq)
         journaled;
       Alcotest.(check (float 0.0))
         "ts of first line"
         1_762_300_000.0
         (List.nth journaled 0).ts;
       Alcotest.(check string)
         "event payload round-trips through the journal"
         (Yojson.Safe.to_string (L.keeper_chat_event_to_json (E.Text_delta {text="hello"; response=Server_text})))
         (Yojson.Safe.to_string
            (L.keeper_chat_event_to_json (List.nth journaled 0).event)))

let test_journal_append_is_fail_open () =
  let file_path = temp_base_path "keeper-chat-event-log-file" in
  Fun.protect
    ~finally:(fun () -> try Sys.remove file_path with _ -> ())
    (fun () ->
       let oc = open_out file_path in
       close_out oc;
       (* base_dir nested under a regular file: directory creation and the
          append both fail with ENOTDIR, and neither may raise. *)
       let journal =
         L.open_journal
           ~base_dir:(Filename.concat file_path "under-a-file")
           ~keeper_name:"k"
           ~operation_id:"op"
           ()
       in
       let since_seq = (Log.Ring.bounds ()).total - 1 in
       let dropped seq =
         { L.seq; ts = 1_762_300_000.0; event = E.Text_delta { text = "dropped"; response = Server_text } }
       in
       L.append_batch journal [ dropped 0; dropped 1 ];
       let errors =
         List.filter
           (fun (entry : Log.Ring.entry) ->
             entry.level = Log.Error
             && String.starts_with ~prefix:"keeper_chat_event_log: journal append failed "
                  entry.message)
           (Log.Ring.recent ~module_filter:"Keeper" ~since_seq ())
       in
       Alcotest.(check int) "the Keeper error log names every event the batch lost" 2
         (List.length errors))


let test_journal_skips_non_finite_floats () =
  let base_dir = temp_base_path "keeper-chat-event-log-nan" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let journal =
         L.open_journal ~base_dir ~keeper_name:"k" ~operation_id:"op" ()
       in
       (* Only the event a line cannot be written for is left out of the batch. *)
       L.append_batch
         journal
         [ { seq = 0; ts = Float.nan; event = E.Text_delta {text="nan ts"; response=Server_text} }
         ; { seq = 1
           ; ts = 1_762_300_000.0
           ; event =
               E.Agent_core_stream_message_start
                 { content_generation=0; stream_scope = 0; provider_message_id = "pm-1"
                 ; model = "m"
                 ; usage = Some { usage_full with Agent_core.Types.cost_usd = Some Float.nan }
                 }
           }
         ; { seq = 2
           ; ts = 1_762_300_000.25
           ; event = E.Text_delta {text="fine"; response=Server_text}
           }
         ; { seq = 3
           ; ts = 1_762_300_000.5
           ; event =
               E.Audio_block
                 { token = "aud-1"
                 ; mime = "audio/ogg"
                 ; message_text = "x"
                 ; duration_sec = Some Float.nan
                 }
           }
         ];
       List.iteri
         (fun i charge ->
            let event = E.Agent_core_stream_message_delta
                {content_generation=0; stream_scope = 0
                ; stop_reason = Some Agent_core.Types.EndTurn
                ; usage = Some { delta_usage_partial with cost_usd = Some charge } } in
            (match L.append_result journal ~seq:(4 + i) ~ts:1_762_300_001.0 event with
             | Error _ -> ()
             | Ok () -> Alcotest.fail "non-finite delta charge was journaled");
            (* The live projection bypasses the durable append guard. Its
               shared serializer must still produce valid JSON and retain
               the other reported counters. *)
            let _, projected = Projection.project ~seq:(4 + i) ~timestamp:1_762_300_001.0
                ~redact_text:Fun.id Projection.initial event in
            let json = match projected with
              | [ (_, event) ] -> Ag_ui.event_to_json event
              | _ -> Alcotest.fail "usage delta did not project to one frame" in
            let wire = Yojson.Safe.to_string json in
            let decoded = Yojson.Safe.from_string wire in
            let usage = Yojson.Safe.Util.(decoded |> member "value" |> member "usage") in
            Alcotest.(check int) "live counters retained" 10
              Yojson.Safe.Util.(usage |> member "input_tokens" |> to_int);
            Alcotest.(check bool) "invalid live charge omitted" true
              Yojson.Safe.Util.(usage |> member "cost_usd" = `Null))
         [ Float.nan; Float.infinity; Float.neg_infinity ];
       List.iter (fun charge ->
           let event = E.Agent_core_stream_message_delta
               {content_generation=0; stream_scope = 0
               ; stop_reason = None
               ; usage = Some { delta_usage_partial with cost_usd = Some charge } } in
           let _, projected = Projection.project ~seq:0 ~timestamp:1_762_300_001.0
               ~redact_text:Fun.id Projection.initial event in
           let json = match projected with
             | [ (_, event) ] -> Ag_ui.event_to_json event
             | _ -> Alcotest.fail "finite usage delta did not project to one frame" in
           let decoded = Yojson.Safe.from_string (Yojson.Safe.to_string json) in
           Alcotest.(check (float 0.0)) "finite live charge retained" charge
             Yojson.Safe.Util.(decoded |> member "value" |> member "usage"
               |> member "cost_usd" |> to_float)) [ 0.; 0.001 ];
       let journaled = read_ok (L.read_journal journal) in
       Alcotest.(check int) "only the valid line was journaled" 1 (List.length journaled);
       Alcotest.(check int) "seq of the surviving line" 2 (List.nth journaled 0).seq)

(* The writer's framing rule, applied by the reader: a final fragment with no
   newline is an append that never completed — not a row, not corruption. The
   complete rows before it are the journal. A bad complete row still is. *)
let test_journal_torn_tail_reads_complete_rows () =
  let base_dir = temp_base_path "keeper-chat-event-log-torn" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let keeper_name = "torn-keeper" in
       let operation_id = "op-torn" in
       let journal = L.open_journal ~base_dir ~keeper_name ~operation_id () in
       append_event journal ~seq:0 ~ts:1_762_300_000.0 (E.Text_delta {text="one"; response=Server_text});
       append_event journal ~seq:1 ~ts:1_762_300_000.25 (E.Text_delta {text="two"; response=Server_text});
       let path = L.journal_path ~base_dir ~keeper_name ~operation_id in
       let append_raw bytes =
         let oc = open_out_gen [ Open_append; Open_wronly; Open_binary ] 0o600 path in
         output_string oc bytes;
         close_out oc
       in
       let seqs entries = List.map (fun (entry : L.journaled_event) -> entry.seq) entries in
       (* The first bytes of a large envelope, cut before its newline. *)
       append_raw "{\"v\":2,\"seq\":2,\"ts\":1762300000.5,\"event\":{\"type\":\"text_del";
       (match L.read_journal_path_result path with
        | Ok entries ->
          Alcotest.(check (list int)) "the complete rows are the journal" [ 0; 1 ] (seqs entries)
        | Error L.Journal_missing -> Alcotest.fail "torn tail read as missing"
        | Error (L.Journal_unreadable detail) ->
          Alcotest.fail ("torn tail read as unreadable: " ^ detail)
        | Error (L.Journal_corrupt detail) ->
          Alcotest.fail ("torn tail read as corrupt: " ^ detail)
        | Error (L.Journal_unsupported_version version) ->
          Alcotest.fail (L.version_mismatch_to_string version));
       (* A page reads the same rows: the fragment is not one, and the offset
          it hands back is the end of the complete rows, not of the file. *)
       (match L.read_journal_rows_path path with
        | Error _ -> Alcotest.fail "the rows of a torn journal did not read"
        | Ok rows ->
          (match
             L.page_of_rows ~path ~since_seq:L.Whole_turn ~start:L.first_row
               ~limit:L.page_max_limit rows
           with
           | Error failure ->
             Alcotest.fail ("a page of a torn journal: " ^ L.page_failure_to_string failure)
           | Ok page ->
             Alcotest.(check (list int)) "a page serves the complete rows" [ 0; 1 ]
               (seqs page.events);
             Alcotest.(check bool) "and nothing follows them" false page.has_more;
             Alcotest.(check int) "the offset handed back ends the complete rows"
               (String.length rows) page.next_offset;
             Alcotest.(check bool) "which is before the fragment" true
               (page.next_offset < (Unix.stat path).Unix.st_size)));
       (* A file holding only a fragment has no row yet. *)
       let fragment_only = Filename.concat (Filename.dirname path) "op-fragment.jsonl" in
       let oc = open_out_bin fragment_only in
       output_string oc "{\"v\":2,\"seq\":0";
       close_out oc;
       (match L.read_journal_path_result fragment_only with
        | Ok [] -> ()
        | Ok entries ->
          Alcotest.failf "a fragment-only file yielded %d entries" (List.length entries)
        | Error _ -> Alcotest.fail "a fragment-only file must read as no rows");
       (* The newline arrives: the row is complete and joins the journal. *)
       append_raw "ta\",\"delta\":\"three\"}}\n";
       (match L.read_journal_path_result path with
        | Ok entries -> Alcotest.(check (list int)) "the completed row joins" [ 0; 1; 2 ] (seqs entries)
        | Error _ -> Alcotest.fail "a completed tail must read");
       (* A bad complete row in the middle is corruption, not a fragment. *)
       append_raw "this complete line is not an envelope\n";
       append_event journal ~seq:3 ~ts:1_762_300_001.0 (E.Text_delta {text="four"; response=Server_text});
       (match L.read_journal_path_result path with
        | Error (L.Journal_corrupt _) -> ()
        | Error (L.Journal_unsupported_version version) ->
          Alcotest.fail (L.version_mismatch_to_string version)
        | Error L.Journal_missing -> Alcotest.fail "corrupt read as missing"
        | Error (L.Journal_unreadable detail) ->
          Alcotest.fail ("corrupt read as unreadable: " ^ detail)
        | Ok _ -> Alcotest.fail "a bad complete row decoded"))

(* [read_page_path] reads windows of the file and [page_of_rows] the whole
   journal. Every cursor, seq and limit must get the same answer from both,
   errors included: the windows change what is read, never what a page says.
   The journals carry blank rows, rows long enough to cross the reader's
   chunk, a bad complete row, and torn tails. *)
let window_journals = 12

(* Zero and the largest int are limits no request can send; both functions
   must still answer them, and the same way. *)
let window_limits = [ 0; 1; 2; 7; L.page_max_limit; max_int ]

let test_read_page_path_matches_page_of_rows () =
  let base_dir = temp_base_path "keeper-chat-event-log-window" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let state = Random.State.make [| 43_416 |] in
       for case = 1 to window_journals do
         let keeper_name = "window-keeper" in
         let operation_id = Printf.sprintf "op-window-%d" case in
         let journal = L.open_journal ~base_dir ~keeper_name ~operation_id () in
         let path = L.journal_path ~base_dir ~keeper_name ~operation_id in
         let append_raw bytes =
           let oc =
             open_out_gen [ Open_append; Open_wronly; Open_binary; Open_creat ] 0o600 path
           in
           output_string oc bytes;
           close_out oc
         in
         let events = Random.State.int state 24 in
         for seq = 0 to events - 1 do
           (match Random.State.int state 8 with
            | 0 -> append_raw "\n"
            | 1 -> append_raw "  \t\n"
            | _ -> ());
           let text =
             String.make (if Random.State.int state 6 = 0 then 70_000 else 40) 'x'
           in
           append_event journal ~seq ~ts:(1_762_300_000.0 +. float_of_int seq)
             (E.Text_delta { text; response = Server_text })
         done;
         if Random.State.int state 5 = 0 then append_raw "this complete line is not an envelope\n";
         if Random.State.bool state then append_raw "{\"v\":2,\"seq\":999,\"ts\":1";
         let whole = L.read_journal_rows_path path in
         let row_ends =
           match whole with
           | Ok rows ->
             List.filter_map
               (fun index -> if Char.equal rows.[index] '\n' then Some (index + 1) else None)
               (List.init (String.length rows) Fun.id)
           | Error _ -> []
         in
         let starts =
           L.first_row
           :: List.filter_map
                (fun at -> L.page_start_of_wire (Some at))
                (List.concat_map (fun at -> [ at - 1; at; at + 1 ]) (0 :: row_ends)
                 |> List.filter (fun at -> at >= 0)
                 |> List.sort_uniq compare)
         in
         let seqs =
           L.Whole_turn
           :: List.filter_map
                (fun seq -> L.replay_position_of_wire (Some seq))
                [ 0; events / 2; events + 5 ]
         in
         List.iter (fun start ->
           List.iter (fun since_seq ->
             List.iter (fun limit ->
               let expected =
                 Result.map (L.page_of_rows ~path ~since_seq ~start ~limit) whole
               in
               let actual = L.read_page_path ~path ~since_seq ~start ~limit in
               if expected <> actual
               then
                 Alcotest.failf
                   "journal %d: start %d, since_seq %s, limit %d read differently"
                   case (L.page_start_offset start) (L.replay_position_to_string since_seq)
                   limit)
               window_limits)
             seqs)
           starts
       done)

(* The events routes read a page inside a pool job, and a pool worker is
   another domain with its own Eio loop, so the read takes its lock and file
   transaction from there. Walking a journal a page at a time in pool jobs
   must serve what the same walk on the calling fiber serves. The guard is
   enabled as the server enables it, so a guarded lock taken from the wrong
   context raises here as it would there. The blank rows make pages read a
   second window. *)
let pool_walk_events = 9

let test_read_page_path_in_a_pool_job () =
  let base_dir = temp_base_path "keeper-chat-event-log-pool" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let keeper_name = "pool-keeper" in
       let operation_id = "op-pool" in
       let journal = L.open_journal ~base_dir ~keeper_name ~operation_id () in
       let path = L.journal_path ~base_dir ~keeper_name ~operation_id in
       let append_raw bytes =
         let oc = open_out_gen [ Open_append; Open_wronly; Open_binary ] 0o600 path in
         output_string oc bytes;
         close_out oc
       in
       for seq = 0 to pool_walk_events - 1 do
         append_event journal ~seq ~ts:(1_762_300_000.0 +. float_of_int seq)
           (E.Text_delta { text = "row"; response = Server_text });
         if seq mod 3 = 0 then append_raw "\n"
       done;
       append_raw "{\"v\":2,\"seq\":999,\"ts\":1";
       (* Every answer of a walk from the first row that follows the cursors
          each page hands back. *)
       let walk read =
         let rec go ~since_seq ~start answers =
           if List.length answers > pool_walk_events
           then Alcotest.fail "the walk did not end"
           else (
             let answer = read ~since_seq ~start in
             let answers = answer :: answers in
             match answer with
             | Ok (Ok { L.has_more = true; events; next_offset }) ->
               let held =
                 match List.rev events with
                 | (last : L.journaled_event) :: _ -> L.replay_position_of_wire (Some last.seq)
                 | [] -> None
               in
               (match held, L.page_start_of_wire (Some next_offset) with
                | Some since_seq, Some start -> go ~since_seq ~start answers
                | None, _ | _, None -> Alcotest.fail "a page handed back no cursor")
             | Ok (Ok { L.has_more = false; _ }) | Ok (Error _) | Error _ ->
               List.rev answers)
         in
         go ~since_seq:L.Whole_turn ~start:L.first_row []
       in
       let read_page ~since_seq ~start = L.read_page_path ~path ~since_seq ~start ~limit:2 in
       Eio_main.run @@ fun env ->
       Eio_guard.enable ();
       Fun.protect ~finally:Eio_guard.disable @@ fun () ->
       let inline = walk read_page in
       Alcotest.(check (list int))
         "the walk on the fiber serves every row once, in order"
         (List.init pool_walk_events Fun.id)
         (List.concat_map
            (function
              | Ok (Ok (page : L.page)) ->
                List.map (fun (entry : L.journaled_event) -> entry.seq) page.events
              | Ok (Error failure) -> Alcotest.fail (L.page_failure_to_string failure)
              | Error _ -> Alcotest.fail "the journal did not read")
            inline);
       Eio.Switch.run @@ fun sw ->
       Domain_pool_ref.set
         (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
       Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
       let caller = (Domain.self () :> int) in
       let pooled =
         walk (fun ~since_seq ~start ->
           let worker, answer =
             Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
               (Domain.self () :> int), read_page ~since_seq ~start)
           in
           if worker = caller then Alcotest.fail "the page was read on the calling domain";
           answer)
       in
       Alcotest.(check bool) "pool jobs serve the pages the fiber serves" true (pooled = inline))

let test_journal_path_sanitizes_segments () =
  let path =
    L.journal_path ~base_dir:"/tmp/base" ~keeper_name:"keeper/x" ~operation_id:"op/../../escape"
  in
  let stem = Filename.remove_extension (Filename.basename path) in
  let keeper_segment = Filename.basename (Filename.dirname path) in
  Alcotest.(check bool)
    "operation segment is traversal-free"
    true
    (stem <> ".."
     && (not (String.contains stem '/'))
     && not (String.contains stem '.'));
  Alcotest.(check bool)
    "keeper segment is traversal-free"
    true
    (keeper_segment <> ".."
     && (not (String.contains keeper_segment '/'))
     && not (String.contains keeper_segment '.'));
  Alcotest.(check string)
    "journal root is <base>/.masc/keeper_chat_events"
    (Filename.concat
       (Common.masc_dir_from_base_path ~base_path:"/tmp/base")
       "keeper_chat_events")
    (Filename.dirname (Filename.dirname path))

(* Journals hold full reasoning text, so they age out with
   the shared JSONL prune: flat <operation_id>.jsonl under
   keeper_chat_events/<keeper>/, pruned by mtime like trajectories/. *)
let test_journal_files_age_out_with_shared_prune () =
  let base_dir = temp_base_path "keeper-chat-event-log-prune" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let masc_root = Common.masc_dir_from_base_path ~base_path:base_dir in
       let keeper_dir =
         Filename.concat (L.events_dir ~base_dir) "keeper-a"
       in
       Fs_compat.mkdir_p keeper_dir;
       let write path =
         let oc = open_out path in
         output_string oc "{\"v\":2}\n";
         close_out oc
       in
       let old_file = Filename.concat keeper_dir "old-op.jsonl" in
       let fresh_file = Filename.concat keeper_dir "fresh-op.jsonl" in
       write old_file;
       write fresh_file;
       let old_ts = Unix.gettimeofday () -. (40. *. 86400.) in
       Unix.utimes old_file old_ts old_ts;
       let n =
         Server_runtime_startup_maintenance.prune_shared_jsonl_stores
           ~days:30
           ~masc_root
       in
       Alcotest.(check bool) "old journal pruned" false (Sys.file_exists old_file);
       Alcotest.(check bool) "fresh journal kept" true (Sys.file_exists fresh_file);
       Alcotest.(check int) "prune count includes the old journal" 1 n)

(* A recorder that keeps its batches in memory, newest first. *)
let kept_batches () =
  let batches = ref [] in
  (fun batch -> batches := batch :: !batches), fun () -> List.rev !batches
;;

let seqs_of_batches batches =
  List.map (List.map (fun (published : E.published) -> published.seq)) batches
;;

let piece text = E.Text_delta { text; response = Server_text }

let test_recorder_receives_monotonic_seq () =
  Eio_main.run @@ fun _env ->
  let record, batches = kept_batches () in
  let bus =
    Eio.Switch.run @@ fun sw ->
    let bus = Masc.Keeper_chat_events.create ~recorder:{ sw; record } () in
    List.iter (Masc.Keeper_chat_events.publish bus) [ piece "a"; piece "b"; E.Text_message_end ];
    bus
  in
  Alcotest.(check (list int))
    "seq is 0-based and monotonic"
    [ 0; 1; 2 ]
    (List.concat (seqs_of_batches (batches ())));
  (* publish order == subscribe order, recorder or no recorder *)
  (match Masc.Keeper_chat_events.subscribe bus with
   | Masc.Keeper_chat_events.Next (E.Text_delta {text="a"; response=Server_text}) -> ()
   | _ -> Alcotest.fail "first subscribed event mismatch")

(* What a provider can send once per chunk: text, the output of a native tool
   that is running, the usage of a response that has not stopped. *)
let sent_once_per_chunk =
  [ piece "0"
  ; piece "1"
  ; E.Native_tool_progress
      ( { occurrence = { stream_scope = 0; provider_message_id = None; block_index = 1 }
        ; tool_call_id = Some "native-1"
        ; tool_call_name = Some "shell"
        }
      , Runtime_native_tools.Output_observed { byte_count = 64 } )
  ; E.Agent_core_stream_message_delta
      { content_generation = 0; stream_scope = 0; stop_reason = None; usage = None }
  ; piece "2"
  ]
;;

(* The publisher is the fiber that reads the provider's stream. A piece it
   publishes while the journal is still writing must not hold it, and the
   pieces that gather meanwhile are one append. *)
let test_pieces_do_not_wait_for_the_journal () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let keep, batches = kept_batches () in
  let disk_free, let_disk_go = Eio.Promise.create () in
  let record batch =
    Eio.Promise.await disk_free;
    keep batch
  in
  let bus = Masc.Keeper_chat_events.create ~recorder:{ sw; record } () in
  List.iter (Masc.Keeper_chat_events.publish bus) sent_once_per_chunk;
  Alcotest.(check (list (list int)))
    "every publish returned with the first append still running" []
    (seqs_of_batches (batches ()));
  Alcotest.(check bool)
    "the reader is shown nothing the journal does not hold" true
    (Option.is_none (Masc.Keeper_chat_events.take_nonblocking bus));
  Eio.Promise.resolve let_disk_go ();
  Masc.Keeper_chat_events.publish bus E.Text_message_end;
  Alcotest.(check (list (list int)))
    "a boundary returns once it and every piece before it are recorded"
    [ [ 0 ]; [ 1; 2; 3; 4; 5 ] ]
    (seqs_of_batches (batches ()));
  let rec read acc =
    match Masc.Keeper_chat_events.take_nonblocking bus with
    | Some event -> read (event :: acc)
    | None -> List.rev acc
  in
  Alcotest.(check bool) "the reader gets them in order" true
    (read [] = sent_once_per_chunk @ [ E.Text_message_end ])

(* An interrupt takes the turn's switch down while pieces are being recorded.
   The turn still publishes how it ended, and nothing published is missing
   from the journal. *)
let test_an_interrupted_turn_records_everything_it_published () =
  Eio_main.run @@ fun _env ->
  let keep, batches = kept_batches () in
  let disk_free, let_disk_go = Eio.Promise.create () in
  let record batch =
    Eio.Promise.await disk_free;
    keep batch
  in
  (match
     Eio.Switch.run (fun sw ->
       let bus = Masc.Keeper_chat_events.create ~recorder:{ sw; record } () in
       Masc.Keeper_chat_events.publish bus (piece "in the first batch");
       Masc.Keeper_chat_events.publish bus (piece "waiting behind it");
       Eio.Switch.fail sw Exit;
       Eio.Promise.resolve let_disk_go ();
       Eio.Cancel.protect (fun () ->
         Masc.Keeper_chat_events.publish bus (piece "after the interrupt");
         Masc.Keeper_chat_events.publish bus (E.event_error ~issue:Masc.Keeper_chat_notice.interrupted "interrupted");
         Masc.Keeper_chat_events.publish bus (piece "for the close to record");
         Masc.Keeper_chat_events.close bus))
   with
   | () -> Alcotest.fail "the switch reports the interrupt"
   | exception Exit -> ());
  Alcotest.(check (list int))
    "nothing is missing" [ 0; 1; 2; 3; 4 ]
    (List.concat (seqs_of_batches (batches ())))

(* A clock that raises is the caller's defect. The event it was for was never
   numbered, so the turn can still be closed. *)
let test_a_raising_clock_does_not_strand_close () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let record, batches = kept_batches () in
  let bus =
    Masc.Keeper_chat_events.create ~now:(scripted_clock [ 1.0 ]) ~recorder:{ sw; record } ()
  in
  Masc.Keeper_chat_events.publish bus (piece "stamped");
  (match Masc.Keeper_chat_events.publish bus (piece "unstamped") with
   | () -> Alcotest.fail "the clock's exception reaches the caller"
   | exception Failure _ -> ());
  Masc.Keeper_chat_events.close bus;
  Alcotest.(check (list int)) "only the stamped event" [ 0 ]
    (List.concat (seqs_of_batches (batches ())))

let test_subscribe_published_returns_seq_and_publish_ts () =
  let bus =
    Masc.Keeper_chat_events.create ~now:(scripted_clock [ 10.0; 10.5 ]) ()
  in
  Masc.Keeper_chat_events.publish
    bus
    (E.Run_started { run_id = "run-seq"; thread_id = "keeper:seq" });
  Masc.Keeper_chat_events.publish bus E.Text_message_end;
  let take () =
    match Masc.Keeper_chat_events.subscribe_published bus with
    | Masc.Keeper_chat_events.Next published -> published
    | Masc.Keeper_chat_events.Closed ->
      Alcotest.fail "bus closed before its events were read"
  in
  let p0 = take () in
  let p1 = take () in
  Alcotest.(check int) "first seq" 0 p0.seq;
  Alcotest.(check int) "second seq" 1 p1.seq;
  (* The clock is read once per publish, so the subscriber sees exactly the
     value the journal recorder was given. *)
  Alcotest.(check (float 0.0)) "first ts is the publish-time reading" 10.0 p0.ts;
  Alcotest.(check (float 0.0)) "second ts is the next reading" 10.5 p1.ts;
  (match p0.event with
   | E.Run_started { run_id = "run-seq"; _ } -> ()
   | _ -> Alcotest.fail "first event mismatch");
  (match p1.event with
   | E.Text_message_end -> ()
   | _ -> Alcotest.fail "second event mismatch")

let test_chat_frame_carries_its_position_as_sse_id () =
  let event =
    Ag_ui.custom
      ~timestamp:13.0
      ~thread_id:"keeper:fixture"
      ~run_id:"keeper-operation-run-fixture"
      ~name:Keeper_chat_wire.Keeper_chat_wire_t.Keeper_turn_finished (`Assoc [])
  in
  let frame = Ag_ui.chat_event_to_sse ~position:{ Chat_frame_position.seq = 3; index = 1 } event in
  Alcotest.(check bool)
    "frame carries its journal seq and frame index as its SSE id"
    true
    (Astring.String.is_infix ~affix:"id: 3:1\n" frame);
  Alcotest.(check bool)
    "data line still present"
    true
    (Astring.String.is_infix ~affix:"data: " frame)

let test_recorder_failure_does_not_break_publish () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let bus =
    Masc.Keeper_chat_events.create
      ~recorder:{ sw; record = (fun _ -> failwith "journal exploded") }
      ()
  in
  Masc.Keeper_chat_events.publish bus (piece "still delivered");
  match Masc.Keeper_chat_events.subscribe bus with
  | Masc.Keeper_chat_events.Next (E.Text_delta {text="still delivered"; response=Server_text}) -> ()
  | _ -> Alcotest.fail "event lost after recorder failure"

let test_close_ends_the_read_after_every_earlier_event () =
  let bus = Masc.Keeper_chat_events.create () in
  Masc.Keeper_chat_events.publish bus (E.Text_delta {text="a"; response=Server_text});
  Masc.Keeper_chat_events.close bus;
  (* A second close is the same declaration, not a second sentinel. *)
  Masc.Keeper_chat_events.close bus;
  (match Masc.Keeper_chat_events.subscribe bus with
   | Masc.Keeper_chat_events.Next (E.Text_delta {text="a"; response=Server_text}) -> ()
   | _ -> Alcotest.fail "the event published before close is read first");
  (match Masc.Keeper_chat_events.subscribe bus with
   | Masc.Keeper_chat_events.Closed -> ()
   | Masc.Keeper_chat_events.Next _ -> Alcotest.fail "close ends the read");
  (match Masc.Keeper_chat_events.subscribe_published bus with
   | Masc.Keeper_chat_events.Closed -> ()
   | Masc.Keeper_chat_events.Next _ ->
     Alcotest.fail "a closed bus stays closed for every later read");
  Alcotest.(check bool)
    "nothing is left to take"
    true
    (Option.is_none (Masc.Keeper_chat_events.take_nonblocking bus))

(* A close that is cancelled while the bus is full must leave the bus
   closable. The flag used to be set before the sentinel was added, so the
   cancelled attempt left [closed = true] with no sentinel: every later close
   was a no-op and a reader would park in [take] for good. *)
let test_close_cancelled_on_a_full_bus_is_retried () =
  Eio_main.run @@ fun _env ->
  let bus = Masc.Keeper_chat_events.create () in
  for _ = 1 to Masc.Keeper_chat_events.bus_capacity do
    Masc.Keeper_chat_events.publish bus (E.Text_delta {text="filler"; response=Server_text})
  done;
  (* The close suspends on the full bus; the sibling wins and cancels it. *)
  let attempt =
    Eio.Fiber.first
      (fun () ->
         Masc.Keeper_chat_events.close bus;
         `Delivered)
      (fun () ->
         Eio.Fiber.yield ();
         `Cancelled)
  in
  Alcotest.(check bool)
    "the first close was cancelled while the bus was full"
    true
    (attempt = `Cancelled);
  for _ = 1 to Masc.Keeper_chat_events.bus_capacity do
    ignore (Masc.Keeper_chat_events.take_nonblocking bus)
  done;
  Masc.Keeper_chat_events.close bus;
  let read =
    Eio.Fiber.first
      (fun () ->
         match Masc.Keeper_chat_events.subscribe bus with
         | Masc.Keeper_chat_events.Closed -> `Closed
         | Masc.Keeper_chat_events.Next _ -> `Event)
      (fun () ->
         Eio.Fiber.yield ();
         Eio.Fiber.yield ();
         `Parked)
  in
  Alcotest.(check bool)
    "the retried close delivers the sentinel and the read ends"
    true
    (read = `Closed)

(* A reader does not always leave on a terminal event. An operator interrupt
   cancels the adapter where it waits, and the turn still has to be able to
   finish: on 2026-09-13 it could not, and the turn parked in
   [Eio.Stream.add] once the window filled and never released the Owner's
   turn slot. Leaving is declared through the finaliser every adapter is
   forked with, which is what [reader_gone] models here. The turn runs as a
   daemon so a regression ends as a red assertion rather than a switch that
   never closes around it. *)
let test_an_interrupted_reader_does_not_strand_the_turn () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let bus = Masc.Keeper_chat_events.create () in
  let left_by_interrupt =
    match
      Eio.Cancel.sub (fun context ->
        Fun.protect
          ~finally:(fun () -> Masc.Keeper_chat_events.reader_gone bus)
          (fun () ->
             Eio.Cancel.cancel context (Failure "operator interrupt");
             (* The bus is idle, so this take waits — and a wait entered in a
                cancelled context raises instead (eio 1.3 waiters.ml
                [await_internal] reads the context error first). *)
             match Masc.Keeper_chat_events.subscribe bus with
             | Masc.Keeper_chat_events.Closed | Masc.Keeper_chat_events.Next _ -> ()))
    with
    | () -> false
    | exception Eio.Cancel.Cancelled _ -> true
  in
  Alcotest.(check bool)
    "the interrupt reached the reader where it waited"
    true
    left_by_interrupt;
  (* Twice the window: a bus that still held the publisher to a reader that
     is gone would park it here and never let it set the flag. *)
  let turn_finished = ref false in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    for _ = 1 to 2 * Masc.Keeper_chat_events.bus_capacity do
      Masc.Keeper_chat_events.publish bus (E.Text_delta {text="still streaming"; response=Server_text})
    done;
    Masc.Keeper_chat_events.close bus;
    turn_finished := true;
    `Stop_daemon);
  (* Nothing the turn does now suspends, so one yield carries it to its end. *)
  Eio.Fiber.yield ();
  Alcotest.(check bool)
    "the turn ran to its close with no reader left"
    true
    !turn_finished

(* The case above parks no writer at [reader_gone]: it leaves an idle bus and
   publishes afterwards, when publish's Gone arm is a no-op. The regression
   #36727 closed is the other arrangement — writers already parked in
   [Eio.Stream.add] on a full bus when the reader's finaliser runs
   [reader_gone]. A parked writer wakes only from a take, so the release has
   to keep draining until every one of them has landed, not just the one a
   single take happens to wake. Two turns publish past [bus_capacity] while
   the reading fiber holds one event and parks between takes, the way it does
   when the client behind it applies backpressure; cancelling that fiber runs
   the same finaliser every adapter is forked with. Both daemons finishing is
   the invariant: under a single-take release at least one turn stays parked
   on the bus for good and its flag never gets set. *)
let test_reader_gone_releases_every_parked_publisher () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let bus = Masc.Keeper_chat_events.create () in
  let reader_context = ref None in
  let backpressure, _never_resolved = Eio.Promise.create () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    (match
       Eio.Cancel.sub (fun context ->
         reader_context := Some context;
         Fun.protect
           ~finally:(fun () -> Masc.Keeper_chat_events.reader_gone bus)
           (fun () ->
             match Masc.Keeper_chat_events.subscribe bus with
             | Masc.Keeper_chat_events.Next _ ->
               (* Never resolved: the reading fiber stays between takes
                  until the cancel below reaches it. Swallowing the
                  cancellation here is the same wrap eio's own Fiber.any
               runs its child under: left alone it would fail the switch
               the whole test runs in, before any assertion. *)
               Eio.Promise.await backpressure
             | Masc.Keeper_chat_events.Closed -> ()))
     with
     | () -> ()
     | exception Eio.Cancel.Cancelled _ -> ());
    `Stop_daemon);
  let turn_finished = Array.make 2 false in
  List.iteri
    (fun index () ->
      Eio.Fiber.fork_daemon ~sw (fun () ->
        for _ = 1 to 2 * Masc.Keeper_chat_events.bus_capacity do
          Masc.Keeper_chat_events.publish bus (E.Text_delta {text="still streaming"; response=Server_text})
        done;
        turn_finished.(index) <- true;
        `Stop_daemon))
    [ (); () ];
  (* Every publish that can land without a take has landed; what is left of
     both turns is parked on the full bus. *)
  for _ = 1 to 8 do Eio.Fiber.yield () done;
  (match !reader_context with
   | Some context ->
     Eio.Cancel.cancel context (Failure "operator interrupt")
   | None -> Alcotest.failf "the reading fiber never entered its take");
  for _ = 1 to 8 do Eio.Fiber.yield () done;
  Array.iteri
    (fun index finished ->
      Alcotest.(check bool)
        (Printf.sprintf
           "parked publisher %d was released with the reader gone"
           index)
        true
        finished)
    turn_finished;
  Masc.Keeper_chat_events.close bus

let test_publish_after_close_is_a_publisher_defect () =
  let bus = Masc.Keeper_chat_events.create () in
  Masc.Keeper_chat_events.close bus;
  match Masc.Keeper_chat_events.publish bus (E.Text_delta {text="late"; response=Server_text}) with
  | () -> Alcotest.fail "publish after close must not succeed"
  | exception Invalid_argument _ -> ()

let test_a_full_bus_holds_only_recorded_events () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let record, batches = kept_batches () in
  let bus = Masc.Keeper_chat_events.create ~recorder:{ sw; record } () in
  let published = Masc.Keeper_chat_events.bus_capacity + 1 in
  (* No reader takes, so the hand-over of the last event suspends; publishing
     it does not. *)
  for _ = 1 to published do
    Masc.Keeper_chat_events.publish bus (piece "filler")
  done;
  for _ = 1 to 4 do Eio.Fiber.yield () done;
  Alcotest.(check int)
    "the event the full bus has no room for is already recorded"
    published
    (List.length (List.concat (batches ())));
  Masc.Keeper_chat_events.reader_gone bus;
  Masc.Keeper_chat_events.close bus

let test_bus_journal_integration_records_all_events () =
  let base_dir = temp_base_path "keeper-chat-event-log-bus" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let journal =
         L.open_journal ~base_dir ~keeper_name:"k" ~operation_id:"op-9" ()
       in
       (Eio_main.run @@ fun _env ->
        Eio.Switch.run @@ fun sw ->
        let bus =
          Masc.Keeper_chat_events.create ~recorder:{ sw; record = L.append_batch journal } ()
        in
        List.iter (Masc.Keeper_chat_events.publish bus) all_events);
       let journaled = read_ok (L.read_journal journal) in
       Alcotest.(check int)
         "every published event is journaled"
         (List.length all_events)
         (List.length journaled);
       List.iteri
         (fun i (entry : L.journaled_event) ->
            Alcotest.(check int) "seq" i entry.seq)
         journaled;
       (* The adapter-only block events are journaled even though they
          project to None on the AG-UI surface. [all_events] carries 8 such
          instances across the five kinds: 1 Link + 2 Image (caption
          populated/absent) + 2 Status + 2 Audio + 1 Tool_context. *)
       let adapter_blocks =
         List.filter
           (fun (entry : L.journaled_event) ->
              match entry.event with
              | E.Link_block _
              | E.Image_block _
              | E.Status_block _
              | E.Audio_block _
              | E.Tool_context_block _ -> true
              | _ -> false)
           journaled
       in
       Alcotest.(check int)
         "all adapter-only block instances are journaled"
         8
         (List.length adapter_blocks))

(* A well-formed turn exercising every constructor that produces SSE output
   plus the five adapter-only blocks (which must be journaled but project to
   [None]). [Event_error] is omitted: it is the alternative terminal, already
   covered by the codec round-trip. *)
let golden_events : E.keeper_chat_event list =
  let approval_id = Random_id.uuid_v7 () in
  [ E.Run_started { run_id = "run-golden"; thread_id = "keeper:golden" }
  ; E.Agent_core_stream_connected
  ; E.Agent_core_stream_message_start
      { content_generation=7; stream_scope = 0; provider_message_id = "pm-1"; model = "kimi-for-coding"; usage = Some usage_full }
  ; E.Agent_core_stream_ping
  ; E.Text_message_start { message_id = "msg-1"; role = E.Assistant }
  ; E.Agent_core_content_block_start
      { index = 0
      ; content_type = "thinking"
      ; tool_call_id = None
      ; tool_call_name = None
      }
  ; E.Agent_core_thinking_delta
      {response={response_generation=7;response_scope=0}; index = 0; delta = "let me think" }
  ; E.Agent_core_thinking_signature_delta { index = 0; signature_bytes = 128 }
  ; E.Agent_core_content_block_stop { index = 0 }
  ; E.Text_delta {text="Hello"; response=Server_text}
  ; E.Text_delta {text=", world"; response=Server_text}
  ; E.Agent_core_content_block_start
      { index = 1
      ; content_type = "tool_use"
      ; tool_call_id = Some "tc-1"
      ; tool_call_name = Some "read_file"
      }
  ; E.Tool_call_start
      { occurrence; tool_call_id = Some "tc-1"; tool_call_name = "read_file" }
  ; E.Tool_call_args { occurrence; tool_call_id = Some "tc-1"; delta = "{\"path\":" }
  ; E.Tool_call_args_snapshot
      { occurrence; tool_call_id = Some "tc-1"; snapshot = "{\"path\":\"/tmp/x\"}" }
  ; E.Tool_call_end { occurrence; tool_call_id = Some "tc-1" }
  ; E.Agent_core_content_block_stop { index = 1 }
  ; E.Tool_approval_requested
      { occurrence = None; tool_call_id = "tc-1"
      ; approval_id
      ; tool_call_name = "read_file"
      ; args = "{\"path\":\"/tmp/x\"}"
      ; question = "allow read?"
      ; because = "policy: fs read"
      }
  ; E.Tool_approval_settled { tool_call_id = "tc-1"; approval_id; outcome = E.Answered_approve }
  ; E.Tool_result_ready
      { occurrence
      ; tool_call_id = Some "tc-1"
      ; execution_id = Ids.Execution_id.of_string "exec-golden-1"
      ; is_error = None
      }
  ; E.Agent_core_media_delta
      { index = 2
      ; media_type = "image/png"
      ; source_type = Agent_core.Types.Url_kind
      ; media_ref = "/api/v1/media/tok-golden"
      ; response = {response_generation=0; response_scope=0}
      }
  ; E.Agent_core_stream_protocol_error protocol_error_full
  ; E.Agent_core_runtime_attempt_started { runtime_id = Some "claude-3-7-sonnet"; attempt_index = Some 1 }
  ; E.Agent_core_stream_message_delta
      {content_generation=7; stream_scope = 0; stop_reason = Some Agent_core.Types.EndTurn
      ; usage = Some delta_usage_partial
      }
  ; E.Agent_core_stream_message_stop {response_generation=7; response_scope=0}
  ; E.Text_message_end
  ; E.Link_block
      { url = "https://example.com"
      ; title = "Example"
      ; description = Some "desc"
      ; image = Some "https://example.com/i.png"
      }
  ; E.Attachment_emitted
      { attachment_id = attachment 'a'
      ; role = E.Attachment_user
      ; tool_call_id = None
      ; caption = None
      }
  ; E.Attachment_emitted
      { attachment_id = attachment 'b'
      ; role = E.Attachment_tool None
      ; tool_call_id = Some "tc-img-1"
      ; caption = Some "generated"
      }
  ; E.Attachment_emitted
      { attachment_id = attachment 'c'
      ; role = E.Attachment_assistant
      ; tool_call_id = None
      ; caption = None
      }
  ; E.Image_block { url = "https://example.com/i.png"; caption = Some "cap" }
  ; E.Status_block { kind = Blocks.Awaiting_gate_approval }
  ; E.Audio_block
      { token = "aud-1"
      ; mime = "audio/ogg"
      ; message_text = "voice"
      ; duration_sec = Some 1.5
      }
  ; E.Tool_context_block
      { tool_call_id = "tc-1"
      ; name = "read_file"
      ; args_summary = "path /tmp/x"
      ; result_summary = Some "42 bytes"
      }
  ; E.Continuation_checkpoint { message = "checkpoint"; request_id = Some "req-golden" }
  ; E.External_effect_completed
      { target =
          Surface.Delivered_to_slack { channel_id = "C123"; thread_ts = Some "1700.5" }
      }
  ; E.Reply_details
      { terminal_stream_scope = None; reply = "Hello, world"
      ; turn_outcome = Outcome.Visible_reply
      ; turn_ref = Ids.Turn_ref.make ~trace_id:"trace-golden" ~absolute_turn:1
      }
  ; E.Run_finished { run_id = "run-golden" }
  ]

(* The exact fold the live Dashboard adapter performs
   (server_keeper_chat_agui_projection.ml): project with a per-event
   injected timestamp, serialize projected events with Ag_ui.event_to_sse —
   the same serializer the Keeper chat stream writes its frames with — and
   skip None projections. *)
let projected_sse_bytes timed_events =
  let _, rev_bytes =
    List.fold_left
      (fun (projection, acc) (seq, ts, event) ->
         let projection, projected =
           Projection.project
             ~seq
             ~timestamp:ts
             ~redact_text:Fun.id

             projection
             event
         in
         ( projection
         , List.rev_append
             (List.map (fun (_, ag_event) -> Ag_ui.event_to_sse ag_event) projected)
             acc ))
      (Projection.initial, [])
      timed_events
  in
  String.concat "" (List.rev rev_bytes)

let test_golden_replay_matches_live_stream_bytes () =
  let base_dir = temp_base_path "keeper-chat-event-log-golden" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       (* Exact binary fractions: float -> JSON -> float is byte-exact for
          these values, and the per-line ts assert below catches drift. *)
       let timestamps =
         List.mapi (fun i _ -> 1_762_300_000.0 +. (float_of_int i *. 0.25)) golden_events
       in
       (* Live path: fold the in-memory events with scripted injected time. *)
       let live_bytes = projected_sse_bytes
           (* The bus numbers the events from 0, as the journal below records. *)
           (List.mapi (fun seq (ts, event) -> seq, ts, event)
              (List.combine timestamps golden_events)) in
       (* Journal the whole turn through the real bus with a scripted clock. *)
       let journal =
         L.open_journal ~base_dir ~keeper_name:"golden" ~operation_id:"op-golden" ()
       in
       (Eio_main.run @@ fun _env ->
        Eio.Switch.run @@ fun sw ->
        let bus =
          Masc.Keeper_chat_events.create
            ~now:(scripted_clock timestamps)
            ~recorder:{ sw; record = L.append_batch journal }
            ()
        in
        List.iter (Masc.Keeper_chat_events.publish bus) golden_events);
       (* Replay: decode the journal, re-fold from [initial] with the
          journaled ts. *)
       let journaled = read_ok (L.read_journal journal) in
       Alcotest.(check int)
         "journal holds the whole turn"
         (List.length golden_events)
         (List.length journaled);
       List.iter2
         (fun scripted_ts (entry : L.journaled_event) ->
            Alcotest.(check (float 0.0))
              "ts survives the journal"
              scripted_ts
              entry.ts)
         timestamps
         journaled;
       let replay_bytes =
         projected_sse_bytes
           (List.map (fun (entry : L.journaled_event) -> entry.seq, entry.ts, entry.event) journaled)
       in
       (* this check pins replay-consistency only: the journaled turn
          re-folded from [initial] must produce the same bytes as the live
          fold. drift in projection/serializer output is pinned by other
          tests, not this one. *)
       Alcotest.(check string)
         "replay reproduces the live SSE byte stream"
         live_bytes
         replay_bytes;
       (* The five adapter-only block events are invisible in the byte
          comparison (they project to None); pin their journal presence
          separately so the byte-equality green can never mask a journal
          gap. *)
       let adapter_blocks =
         List.filter
           (fun (entry : L.journaled_event) ->
              match entry.event with
              | E.Link_block _
              | E.Image_block _
              | E.Status_block _
              | E.Audio_block _
              | E.Tool_context_block _ -> true
              | _ -> false)
           journaled
       in
       Alcotest.(check int)
         "five adapter-only block events journaled"
         5
         (List.length adapter_blocks))

let test_continued_short_reply_uses_monotonic_journal_ids () =
  let base_dir = temp_base_path "keeper-chat-continued-seq" in
  Fun.protect ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ()) (fun () ->
    Eio_main.run @@ fun _env ->
    Eio.Switch.run @@ fun sw ->
    let journal = L.open_journal ~base_dir ~keeper_name:"k" ~operation_id:"continued" () in
    (match L.next_sequence ~require_existing:true journal with
     | Error L.Journal_missing -> () | _ -> Alcotest.fail "missing retained journal must not reset the cursor");
    let cursor () = match L.next_sequence journal with
      | Ok seq -> seq | Error _ -> Alcotest.fail "journal cursor unavailable" in
    let first = E.create ~first_seq:(cursor ()) ~recorder:{ sw; record = L.append_batch journal } () in
    let first_events = [E.Run_started {run_id="run"; thread_id="keeper:k"};
      E.Text_message_start {message_id="message"; role=E.Assistant}]
      @ List.init 20 (fun _ -> E.Text_delta {text="working"; response=Server_text})
      @ [E.Continuation_checkpoint {message=""; request_id=Some "continued"};
         E.Text_message_end; E.Run_finished {run_id="run"}] in
    let before_terminal = List.filter (function E.Run_finished _ -> false | _ -> true) first_events in
    List.iter (E.publish first) before_terminal;
    (match L.next_sequence ~require_existing:true journal with
     | Error (L.Journal_corrupt _) -> ()
     | _ -> Alcotest.fail "missing terminal append must not reuse a possibly delivered cursor");
    E.publish first (E.Run_finished {run_id="run"});
    let after = L.After_seq (cursor () - 1) in
    let live = ref [] in
    let resumed = E.create ~first_seq:(cursor ()) ~recorder:{ sw; record = (fun batch ->
      L.append_batch journal batch;
      live := List.rev_append batch !live) } () in
    let final_events = [E.Run_started {run_id="run"; thread_id="keeper:k"};
      E.Text_message_start {message_id="message"; role=E.Assistant};
      E.Text_delta {text="actual answer"; response=Server_text}; E.Text_message_end; E.Run_finished {run_id="run"}] in
    List.iter (E.publish resumed) final_events;
    E.close resumed;
    let rec read_closed_bus entries = match E.subscribe_published resumed with
      | E.Closed -> List.rev entries
      | E.Next {seq; ts; event} -> read_closed_bus ({L.seq; ts; event} :: entries) in
    let delivered = read_closed_bus [] in
    let replay = read_ok (L.read_journal journal)
      |> List.filter (fun (entry : L.journaled_event) -> L.seq_is_after after entry.seq) in
    Alcotest.(check int) "short final answer survives old cursor" (List.length final_events) (List.length replay);
    let frames entries =
      let _, frames = List.fold_left (fun (state, frames) (entry : L.journaled_event) ->
        let state, projected = Projection.project ~seq:entry.seq ~timestamp:entry.ts ~redact_text:Fun.id state entry.event in
        state, List.rev_append
          (List.map (fun (position, event) -> Ag_ui.chat_event_to_sse ~position event) projected)
          frames)
        (Projection.initial, []) entries in
      String.concat "" (List.rev frames) in
    Alcotest.(check string) "closed resumed bus delivers every journal-stamped frame"
      (frames (List.rev !live)) (frames delivered);
    Alcotest.(check string) "live and replay carry identical durable frame IDs"
      (frames (List.rev !live)) (frames replay))
;;

let test_native_activity_survives_bridge_journal_and_projection () =
  let module Bridge = Masc.Keeper_chat_agent_core_stream_bridge in
  let base_dir = temp_base_path "keeper-chat-native-activity" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    Eio_main.run @@ fun _env ->
    Eio.Switch.run @@ fun sw ->
    let journal = L.open_journal ~base_dir ~keeper_name:"k" ~operation_id:"native" () in
    let bus = E.create ~recorder:{ sw; record = L.append_batch journal } () in
    E.reader_gone bus;
    let state = ref (Bridge.empty_state ()) in
    let feed event =
      let translated = Bridge.translate ~redact_text:Fun.id ~base_dir
          ~stream_scope:4 !state event in
      state := translated.bridge_state;
      List.iter (E.publish bus) translated.chat_events
    in
    let start index tool_id tool_name =
      Agent_core.Types.ContentBlockStart
        { index; content_type = Runtime_native_tools.stream_content_type; tool_id; tool_name }
    in
    E.publish bus (E.Run_started {run_id="native-run"; thread_id="keeper:k"});
    feed (start 1 (Some "call-1") (Some "Read"));
    feed (start 1 (Some "call-1") (Some "Read"));
    feed (Agent_core.Types.ContentBlockStop { index = 1 });
    feed (Agent_core.Types.ContentBlockStop { index = 1 });
    (* Antigravity can expose only a provider step. Its missing call id is
       retained; the bridge's scoped block index identifies the visible row. *)
    feed (start 2 None (Some "search"));
    feed (Agent_core.Types.ContentBlockStop { index = 2 });
    (* A message closing around an unfinished native observation cannot turn
       that observation into a completed provider step. *)
    feed (start 3 None None);
    feed Agent_core.Types.MessageStop;
    E.publish bus (E.Run_finished {run_id="native-run"});
    E.close bus;
    let entries = read_ok (L.read_journal journal) in
    let native = List.filter_map (fun (entry : L.journaled_event) ->
      match entry.event with
      | E.Native_tool_start tool -> Some (true, tool)
      | E.Native_tool_end (tool, _) -> Some (false, tool)
      | _ -> None) entries in
    Alcotest.(check (list (pair bool int))) "one ordered observation per actual boundary"
      [true, 1; false, 1; true, 2; false, 2; true, 3]
      (List.map (fun (started, (tool : E.native_tool)) -> started, tool.occurrence.block_index) native);
    Alcotest.(check bool) "native activity never claims a MASC execution receipt" false
      (List.exists (fun (entry : L.journaled_event) -> match entry.event with
         | E.Tool_call_start _ | E.Tool_call_admitted _ | E.Tool_call_end _ | E.Tool_result_ready _ -> true
         | _ -> false) entries);
    let _, projected = List.fold_left (fun (projection, result) (entry : L.journaled_event) ->
      let projection, event = Projection.project ~seq:entry.seq ~timestamp:entry.ts ~redact_text:Fun.id
           projection entry.event in
      let result = match entry.event, event with
        | (E.Native_tool_start _ | E.Native_tool_end _), [ (_, event) ] -> Ag_ui.event_to_json event :: result
        | (E.Native_tool_start _ | E.Native_tool_end _), _ -> Alcotest.fail "native activity is not one frame on wire"
        | _ -> result in
      projection, result) (Projection.initial, []) entries in
    let open Yojson.Safe.Util in
    let projected = List.rev projected in
    Alcotest.(check (list string)) "native wire lifecycle remains separate from canonical tools"
      ["masc.KEEPER_NATIVE_TOOL_START"; "masc.KEEPER_NATIVE_TOOL_END"; "masc.KEEPER_NATIVE_TOOL_START";
       "masc.KEEPER_NATIVE_TOOL_END"; "masc.KEEPER_NATIVE_TOOL_START"]
      (List.map (fun json -> json |> member "name" |> to_string) projected);
    List.iter (fun json ->
      let value = json |> member "value" in
      Alcotest.(check int) "scope retained" 4 (value |> member "toolStreamScope" |> to_int);
      Alcotest.(check bool) "no invented execution identity" true (member "executionId" value = `Null);
      if to_int (member "toolCallBlockIndex" value) = 2 then
        Alcotest.(check bool) "provider step is not invented call id" true (member "toolCallId" value = `Null)) projected)
;;

let test_native_content_cannot_become_assistant_text () =
  let module Bridge = Masc.Keeper_chat_agent_core_stream_bridge in
  List.iter (fun ended ->
    List.iter (fun delta ->
      let translated = Bridge.translate ~redact_text:Fun.id ~base_dir:"." ~stream_scope:0
          (Bridge.empty_state ())
          (Agent_core.Types.ContentBlockStart
             {index=2; content_type=Runtime_native_tools.stream_content_type;
              tool_id=None; tool_name=Some "Read"}) in
      let state = if ended then
          (Bridge.translate ~redact_text:Fun.id ~base_dir:"." ~stream_scope:0 translated.bridge_state
             (Agent_core.Types.ContentBlockStop {index=2})).bridge_state
        else translated.bridge_state in
      let rejected = Bridge.translate ~redact_text:Fun.id ~base_dir:"." ~stream_scope:0 state
          (Agent_core.Types.ContentBlockDelta {index=2; delta}) in
      Alcotest.(check bool) "native index never becomes assistant text or reasoning" false
        (List.exists (function E.Text_delta _ | (E.Agent_core_thinking_delta _ | E.Agent_core_thinking_snapshot _) -> true | _ -> false) rejected.chat_events);
      Alcotest.(check bool) "native channel conflict is observable" true
        (List.exists (function E.Agent_core_stream_protocol_error {kind=E.Tool_delta_invalid_kind;_} -> true | _ -> false) rejected.chat_events))
      [Agent_core.Types.TextDelta "native output"; Agent_core.Types.ThinkingDelta "native output"])
    [false; true]
;;

(* A reader following a running turn waits on the turn's signal: an append
   wakes it, and closing the turn wakes it once more, after which the turn
   has no signal. *)
let test_autonomous_turn_journal_wakes_its_follower () =
  let module Stream = Masc.Keeper_autonomous_stream in
  let base_dir = temp_base_path "keeper-autonomous-follow" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    Eio_main.run (fun _ ->
      Eio.Switch.run @@ fun sw ->
      let turn_ref = Ids.Turn_ref.make ~trace_id:"follow-trace" ~absolute_turn:3 in
      let stream = Stream.create ~sw ~base_path:base_dir ~keeper_name:"k" ~turn_ref in
      let path = L.turn_journal_path ~base_dir ~keeper_name:"k" ~turn_ref in
      let rows () = List.length (read_ok (L.read_journal_path_result path)) in
      let grew =
        match Stream.journal_grew ~base_path:base_dir ~keeper_name:"k" ~turn_ref with
        | Some grew -> grew
        | None -> Alcotest.fail "a running turn has no journal signal" in
      Alcotest.(check bool) "another turn of the Keeper has no signal" true
        (Option.is_none (Stream.journal_grew ~base_path:base_dir ~keeper_name:"k"
           ~turn_ref:(Ids.Turn_ref.make ~trace_id:"follow-trace" ~absolute_turn:4)));
      let before = rows () in
      let woken = ref 0 in
      Eio.Fiber.both
        (fun () ->
          Eio.Condition.loop_no_mutex grew (fun () ->
            if rows () > before then (woken := rows (); Some ()) else None))
        (fun () ->
          Stream.on_event stream
            (Agent_core.Types.ContentBlockDelta {index=1; delta=ThinkingDelta "checking\n"}));
      Alcotest.(check bool) "an append wakes the follower" true (!woken > before);
      Eio.Fiber.both
        (fun () ->
          Eio.Condition.loop_no_mutex grew (fun () ->
            match Stream.current ~base_path:base_dir ~keeper_name:"k" with
            | None -> Some ()
            | Some _ -> None))
        (fun () -> Stream.finish stream Stream.Cancelled);
      Alcotest.(check bool) "a closed turn has no signal" true
        (Option.is_none (Stream.journal_grew ~base_path:base_dir ~keeper_name:"k" ~turn_ref))))
;;

let test_autonomous_turn_journal_is_live_and_replayable () =
  let module Stream = Masc.Keeper_autonomous_stream in
  let base_dir = temp_base_path "keeper-autonomous-stream" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    Eio_main.run (fun _ ->
      Eio.Switch.run @@ fun sw ->
      let turn_ref = Ids.Turn_ref.make ~trace_id:"autonomous-trace" ~absolute_turn:9 in
      let stream = Stream.create ~sw ~base_path:base_dir ~keeper_name:"k" ~turn_ref in
      Alcotest.(check bool) "cold-open discovers exact in-flight turn" true
        (match Stream.current ~base_path:base_dir ~keeper_name:"k" with
         | Some current -> Ids.Turn_ref.equal current turn_ref | None -> false);
      Stream.on_tool_stream_observation stream
        (Masc.Keeper_hooks_agent_core.Runtime_attempt_started
           {runtime_id="codex:test"; lane_attempt_index=1; checkpoint_owner=Runtime_execution.Official_client});
      Stream.on_event stream (Agent_core.Types.ContentBlockDelta {index=1; delta=ThinkingDelta "checking\n"});
      Stream.on_event stream (Agent_core.Types.ContentBlockStart
          {index=2; content_type=Runtime_native_tools.stream_content_type;tool_id=None;tool_name=Some "Read"});
      Stream.on_event stream (Agent_core.Types.ContentBlockStop {index=2});
      Stream.on_event stream (Agent_core.Types.ContentBlockDelta {index=0;delta=TextDelta "answer\n"});
      let path = L.turn_journal_path ~base_dir ~keeper_name:"k" ~turn_ref in
      let during = read_ok (L.read_journal_path_result path) in
      Alcotest.(check bool) "thinking is readable while turn runs" true
        (List.exists (fun (entry:L.journaled_event) -> match entry.event with (E.Agent_core_thinking_delta _ | E.Agent_core_thinking_snapshot _) -> true | _ -> false) during);
      Alcotest.(check bool) "native tool activity is readable while turn runs" true
        (List.exists (fun (entry:L.journaled_event) -> match entry.event with E.Native_tool_start _ -> true | _ -> false) during);
      Alcotest.(check bool) "active stream has no invented terminal" false
        (List.exists (fun (entry:L.journaled_event) -> match entry.event with E.Run_finished _ | E.Event_error _ -> true | _ -> false) during);
      Stream.finish stream (Stream.Completed {reply="answer";turn_outcome=Outcome.Visible_reply});
      Stream.finish stream Stream.Cancelled;
      let sealed = read_ok (L.read_journal_path_result path) in
      Stream.on_event stream (Agent_core.Types.ContentBlockDelta {index=0;delta=TextDelta "late"});
      Stream.on_tool_stream_observation stream
        (Masc.Keeper_hooks_agent_core.Runtime_attempt_started
           {runtime_id="codex:late"; lane_attempt_index=2; checkpoint_owner=Runtime_execution.Official_client});
      let late_report event = Masc.Keeper_hooks_agent_core.Client_reported
        {attempt={Runtime_native_tasks.routing_run_id="late-run"; runtime_id="codex:late"; lane_attempt_index=2};
         event} in
      Stream.on_tool_stream_observation stream
        (late_report (Native_tool_progress
           {block_index=2; tool_call_id=Some "late-call";
            progress=Runtime_native_tools.Heartbeat_reported {elapsed_seconds=30}}));
      Stream.on_tool_stream_observation stream
        (late_report (Native_tool_completion
           {block_index=2; tool_call_id=Some "late-call"; completion=Runtime_native_tools.end_observed}));
      let execution_id = Ids.Execution_id.of_string "late-execution" in
      Stream.on_tool_result_ready stream ~tool_call_id:"late-call" ~turn:9 ~planned_index:0 ~execution_id ~is_error:None;
      let delivery_key = match Keeper_chat_delivery_identity.Request_id.of_string "late-approval" with
        | Ok id -> Keeper_chat_delivery_identity.Approval_lifecycle id
        | Error detail -> Alcotest.fail detail in
      Stream.publish_committed_tool_ownerships stream
        [delivery_key, ({execution_id; ordinal=0} : Masc.Keeper_chat_store.tool_ownership)];
      Alcotest.(check bool) "late callbacks preserve sealed journal" true
        (sealed = read_ok (L.read_journal_path_result path));
      Alcotest.(check bool) "completed turn is no longer current" true
        (Stream.current ~base_path:base_dir ~keeper_name:"k" = None);
      let entries = read_ok (L.read_journal_path_result path) in
      Alcotest.(check int) "one authoritative terminal" 1
        (List.length (List.filter (fun (entry:L.journaled_event) -> match entry.event with E.Run_finished _ -> true | _ -> false) entries));
      List.iteri (fun seq (entry:L.journaled_event) -> Alcotest.(check int) "monotonic journal seq" seq entry.seq) entries;
      Alcotest.(check bool) "autonomous turn never creates a chat operation journal" false
        (Sys.file_exists (L.journal_path ~base_dir ~keeper_name:"k" ~operation_id:(Ids.Turn_ref.to_string turn_ref)));
      let page = {L.events=entries;has_more=false;next_offset=123} in
      let body = Server_dashboard_http_keeper_chat_operations.turn_events_page ~turn_ref
          ~turn_state:Server_dashboard_http_keeper_chat_operations.Turn_ended
          ~since_seq:L.Whole_turn ~redact_text:Fun.id page in
      Alcotest.(check string) "a closed turn's page says ended" "ended"
        Yojson.Safe.Util.(body |> member "turn_state" |> to_string);
      let open Yojson.Safe.Util in
      Alcotest.(check string) "typed autonomous wire schema" "masc.keeper_turn_events.v1"
        (body |> member "schema" |> to_string);
      Alcotest.(check string) "actual turn identity" (Ids.Turn_ref.to_string turn_ref)
        (body |> member "turn_ref" |> to_string);
      Alcotest.(check bool) "no operation identity on autonomous wire" true (member "operation_id" body = `Null)))
;;

(* A model call cut while the model was thinking goes out again. A reader of
   the running turn sees the second response as well. *)
let test_a_model_call_sent_again_is_readable () =
  let module Stream = Masc.Keeper_autonomous_stream in
  let base_dir = temp_base_path "keeper-autonomous-resent" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    Eio_main.run (fun _ ->
      Eio.Switch.run @@ fun sw ->
      let turn_ref = Ids.Turn_ref.make ~trace_id:"resent-trace" ~absolute_turn:1 in
      let stream = Stream.create ~sw ~base_path:base_dir ~keeper_name:"k" ~turn_ref in
      Stream.on_tool_stream_observation stream
        (Masc.Keeper_hooks_agent_core.Runtime_attempt_started
           {runtime_id="http:test"; lane_attempt_index=0; checkpoint_owner=Runtime_execution.Masc_agent_core});
      let message id = Agent_core.Types.MessageStart {id; model="m"; usage=None} in
      List.iter (Stream.on_event stream)
        [ Connected; message "cut"
        ; ContentBlockDelta {index=0; delta=ThinkingDelta "half a thought\n"}
        ; Connected; message "again"
        ; ContentBlockDelta {index=0; delta=TextDelta "answer\n"}
        ; ContentBlockStop {index=0} ];
      let entries = read_ok (L.read_journal_path_result
        (L.turn_journal_path ~base_dir ~keeper_name:"k" ~turn_ref)) in
      let shown = List.filter_map (fun (entry : L.journaled_event) ->
        match entry.event with
        | E.Agent_core_thinking_delta _ -> Some "thinking"
        | E.Model_content_activity {content_scope; state = E.Content_ended; _} ->
          Some (Printf.sprintf "%d ended" content_scope)
        | E.Text_delta {text; response = E.Observed_response {response_scope; _}} ->
          Some (Printf.sprintf "%d:%s" response_scope text)
        | _ -> None) entries in
      Stream.finish stream Stream.Cancelled;
      Alcotest.(check (list string)) "the cut thinking, then the second response"
        ["thinking"; "0 ended"; "1:answer\n"; "1 ended"] shown))
;;

let test_text_owner_codec () =
  List.iter (fun response ->
    let event = E.Text_delta {text="part"; response} in
    let wire = L.keeper_chat_event_to_json event |> Yojson.Safe.to_string |> Yojson.Safe.from_string in
    Alcotest.(check bool) "text identity roundtrips through stored bytes" true
      (L.keeper_chat_event_of_json wire = Ok event))
    [E.Server_text; Observed_response {response_generation=7; response_scope=2}];
  Alcotest.(check string) "server text names no owner"
    {|{"type":"text_delta","delta":"part"}|}
    (Yojson.Safe.to_string (L.keeper_chat_event_to_json (E.Text_delta {text="part"; response=Server_text})));
  let owner = `Assoc ["content_generation", `Int 7; "stream_scope", `Int 2] in
  (* Only the older format wrote a bare stream_scope, on model text. Reading
     it as server text would turn model text into the server's own. *)
  List.iter (fun fields ->
    let wire = `Assoc (["type", `String "text_delta"; "delta", `String "part"] @ fields) in
    Alcotest.(check bool) "a bare scope or a doubled owner rejects" true
      (Result.is_error (L.keeper_chat_event_of_json wire)))
    [["stream_scope", `Int 2]; ["stream_scope", `Int 0]; ["stream_scope", `Int (-1)];
     ["stream_scope", `String "2"]; ["stream_scope", `Float 2.]; ["stream_scope", `Null];
     ["stream_scope", `Int 2; "stream_scope", `Int 3];
     ["response", owner; "stream_scope", `Int 2];
     ["response", owner; "response", owner]]
;;

(* Journal rows of server text written before this codec carry the envelope
   and only "type" and "delta". They are read as server text. A row with a
   bare stream_scope is corruption: the journal refuses it. *)
let test_journaled_server_text_rows () =
  let base_dir = temp_base_path "keeper-chat-journal-server-text" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "server-text" and operation_id = "op-server-text" in
    let _journal = L.open_journal ~base_dir ~keeper_name ~operation_id () in
    let path = L.journal_path ~base_dir ~keeper_name ~operation_id in
    let write bytes =
      let channel = open_out_bin path in
      Fun.protect ~finally:(fun () -> close_out channel)
        (fun () -> output_string channel bytes) in
    let row seq event =
      Printf.sprintf {|{"v":2,"seq":%d,"ts":1791523291.5,"event":%s}|} seq event ^ "\n" in
    write
      (row 0 {|{"type":"text_delta","delta":"The run needs reconciliation."}|}
       ^ row 1 {|{"type":"text_delta","delta":" Try again."}|});
    (match L.read_journal_path_result path with
     | Ok [ { L.event = E.Text_delta { text = first; response = Server_text }; _ }
          ; { L.event = E.Text_delta { text = second; response = Server_text }; _ } ] ->
         Alcotest.(check string) "both rows keep their text"
           "The run needs reconciliation. Try again." (first ^ second)
     | Ok _ | Error _ -> Alcotest.fail "server text rows must read as server text");
    write (row 0 {|{"type":"text_delta","delta":"model text","stream_scope":3}|});
    (match L.read_journal_path_result path with
     | Error (L.Journal_corrupt _) -> ()
     | Ok _ | Error (L.Journal_missing | L.Journal_unreadable _ | L.Journal_unsupported_version _) ->
         Alcotest.fail "a bare stream_scope row is corruption, not server text"))
;;

let test_native_journal_rejects_ambiguous_identity () =
  let occurrence : E.tool_stream_occurrence =
    {stream_scope=0; block_index=1; provider_message_id=None} in
  let native : E.native_tool = {occurrence; tool_call_id=Some "call"; tool_call_name=Some "Read"} in
  let fields = match L.keeper_chat_event_to_json (E.Native_tool_start native) with
    | `Assoc fields -> fields | _ -> Alcotest.fail "expected event object" in
  let reject label json = Alcotest.(check bool) label true
      (Result.is_error (L.keeper_chat_event_of_json json)) in
  reject "duplicate discriminant is ambiguous"
    (`Assoc (("type",`String "native_tool_end")::fields));
  List.iter (fun value -> reject "present invalid identity is not absent"
    (`Assoc (("tool_call_id",value)::List.remove_assoc "tool_call_id" fields)))
    [`Null; `Int 1; `String " "];
  reject "unknown native fields cannot hide a conflicting completion"
    (`Assoc (("completion",Runtime_native_tools.completion_to_json Runtime_native_tools.end_observed)::fields));
  reject "negative occurrence has no matching live identity"
    (`Assoc (("occurrence",`Assoc ["stream_scope",`Int (-1); "block_index",`Int 1])
      ::List.remove_assoc "occurrence" fields));
  let valid = L.journaled_event_to_json {seq=0; ts=1.; event=E.Native_tool_start native} in
  let envelope = match valid with `Assoc fields -> fields | _ -> Alcotest.fail "expected envelope" in
  List.iter (fun invalid -> Alcotest.(check bool) "journal envelope is unambiguous" true
    (Result.is_error (L.journaled_event_of_json invalid)))
    [`Assoc (("seq",`Int 2)::envelope);
     `Assoc (("seq",`Int (-1))::List.remove_assoc "seq" envelope);
     `Assoc (("ts",`Float infinity)::List.remove_assoc "ts" envelope)]
;;

let () =
  Alcotest.run
    "keeper_chat_event_log"
    [ ( "codec"
      , [ Alcotest.test_case "text owner validates and roundtrips" `Quick test_text_owner_codec
        ; Alcotest.test_case "journaled server text rows read as server text" `Quick test_journaled_server_text_rows
        ; Alcotest.test_case "continued short reply keeps monotonic journal IDs" `Quick test_continued_short_reply_uses_monotonic_journal_ids
        ; Alcotest.test_case
            "round trip all constructors"
            `Quick
            test_codec_round_trip_all_constructors
        ; Alcotest.test_case "envelope round trip" `Quick test_envelope_round_trip
        ; Alcotest.test_case "native end reads an omitted completion as unrecorded" `Quick
            test_native_tool_end_reads_an_omitted_completion_as_unrecorded
        ; Alcotest.test_case
            "envelope rejects unknown version"
            `Quick
            test_envelope_rejects_unknown_version
        ; Alcotest.test_case
            "codec rejects unknown tag"
            `Quick
            test_codec_rejects_unknown_tag
        ; Alcotest.test_case "codec rejects stream rows without response identity" `Quick
            test_codec_rejects_stream_rows_without_response_identity
        ; Alcotest.test_case "codec rejects an attachment row that names no file" `Quick
            test_codec_rejects_an_attachment_row_that_names_no_file
        ; Alcotest.test_case "approval codec requires one nonblank identity" `Quick
            test_approval_codec_requires_one_nonblank_identity
        ] )
    ; ( "journal"
      , [ Alcotest.test_case "persisted codec epochs preserve old files" `Quick test_persisted_epoch_is_preserved
        ; Alcotest.test_case "round trip" `Quick test_journal_round_trip
        ; Alcotest.test_case
            "append is fail-open"
            `Quick
            test_journal_append_is_fail_open
        ; Alcotest.test_case
            "skips non-finite floats"
            `Quick
            test_journal_skips_non_finite_floats
        ; Alcotest.test_case
            "torn tail reads the complete rows"
            `Quick
            test_journal_torn_tail_reads_complete_rows
        ; Alcotest.test_case
            "a page read from windows matches the whole journal"
            `Quick
            test_read_page_path_matches_page_of_rows
        ; Alcotest.test_case
            "a pool job reads the pages the calling fiber reads"
            `Quick
            test_read_page_path_in_a_pool_job
        ; Alcotest.test_case
            "path sanitizes both segments"
            `Quick
            test_journal_path_sanitizes_segments
        ] )
    ; ( "retention"
      , [ Alcotest.test_case
            "journals age out with the shared prune"
            `Quick
            test_journal_files_age_out_with_shared_prune
        ] )
    ; ( "bus recorder"
      , [ Alcotest.test_case
            "recorder receives monotonic seq"
            `Quick
            test_recorder_receives_monotonic_seq
        ; Alcotest.test_case
            "pieces do not wait for the journal"
            `Quick
            test_pieces_do_not_wait_for_the_journal
        ; Alcotest.test_case
            "an interrupted turn records everything it published"
            `Quick
            test_an_interrupted_turn_records_everything_it_published
        ; Alcotest.test_case
            "a raising clock does not strand close"
            `Quick
            test_a_raising_clock_does_not_strand_close
        ; Alcotest.test_case
            "subscribe_published returns seq and publish ts"
            `Quick
            test_subscribe_published_returns_seq_and_publish_ts
        ; Alcotest.test_case
            "SSE frame carries its position as id"
            `Quick
            test_chat_frame_carries_its_position_as_sse_id
        ; Alcotest.test_case
            "recorder failure does not break publish"
            `Quick
            test_recorder_failure_does_not_break_publish
        ; Alcotest.test_case
            "a full bus holds only recorded events"
            `Quick
            test_a_full_bus_holds_only_recorded_events
        ; Alcotest.test_case
            "close ends the read after every earlier event"
            `Quick
            test_close_ends_the_read_after_every_earlier_event
        ; Alcotest.test_case
            "publish after close is a publisher defect"
            `Quick
            test_publish_after_close_is_a_publisher_defect
        ; Alcotest.test_case
            "a close cancelled on a full bus is retried"
            `Quick
            test_close_cancelled_on_a_full_bus_is_retried
        ; Alcotest.test_case
            "an interrupted reader does not strand the turn"
            `Quick
            test_an_interrupted_reader_does_not_strand_the_turn
        ; Alcotest.test_case
            "reader gone releases every parked publisher"
            `Quick
            test_reader_gone_releases_every_parked_publisher
        ] )
    ; ( "integration"
      , [ Alcotest.test_case "native journal rejects ambiguous identity" `Quick
            test_native_journal_rejects_ambiguous_identity
        ; Alcotest.test_case "native tool observations survive journal and wire" `Quick
            test_native_activity_survives_bridge_journal_and_projection
        ; Alcotest.test_case "native content cannot enter assistant channels" `Quick
            test_native_content_cannot_become_assistant_text
        ; Alcotest.test_case "autonomous turn stream is live and replayable" `Quick
            test_autonomous_turn_journal_is_live_and_replayable
        ; Alcotest.test_case "a model call sent again is readable" `Quick
            test_a_model_call_sent_again_is_readable
        ; Alcotest.test_case "autonomous turn journal wakes its follower" `Quick
            test_autonomous_turn_journal_wakes_its_follower
        ; Alcotest.test_case
            "bus journal records every published event"
            `Quick
            test_bus_journal_integration_records_all_events
        ] )
    ; ( "golden"
      , [ Alcotest.test_case
            "journal replay reproduces the live SSE byte stream"
            `Quick
            test_golden_replay_matches_live_stream_bytes
        ] )
    ]
