open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_net
open Test_protocol_net_fixture

(* 9. Ui_bus: keyed latest-wins coalescing + 512-cap exact Stream_gap overflow *)
let test_ui_bus () =
  let wakes = Atomic.make 0 in
  let bus =
    Ui_bus.create ~stream_capacity:Ui_bus.default_stream_capacity
      ~key_equal:String.equal ~key_hash:Hashtbl.hash
      ~on_wake:(fun () -> Atomic.incr wakes)
      ()
  in
  for i = 1 to 5 do
    Ui_bus.publish_snapshot bus ~key:"fleet" i
  done;
  Ui_bus.publish_snapshot bus ~key:"work" 99;
  Alcotest.(check int) "coalesced wake count" 1 (Atomic.get wakes);
  for i = 0 to 519 do
    Ui_bus.publish_stream bus i
  done;
  let items = Ui_bus.drain bus in
  Alcotest.(check int) "total drained items" 515 (List.length items);
  (match items with
  | Ui_bus.Snapshot ("fleet", 5)
    :: Ui_bus.Snapshot ("work", 99)
    :: Ui_bus.Stream_gap 8
    :: Ui_bus.Stream_event 8
    :: _ ->
      ()
  | _ -> Alcotest.fail "unexpected Ui_bus drain ordering or values");
  Alcotest.(check bool) "bus empty after drain" true (Ui_bus.is_empty bus)

let test_ui_bus_preserves_ordered_receipts () =
  let bus =
    Ui_bus.create ~stream_capacity:2 ~key_equal:String.equal ~key_hash:Hashtbl.hash ()
  in
  Ui_bus.publish_stream bus "lost delta";
  Ui_bus.publish_stream_receipt bus "interrupt acknowledged";
  Ui_bus.publish_stream_receipt bus "chat ended";
  Ui_bus.publish_stream bus "next turn started";
  Ui_bus.publish_stream bus "next turn delta";
  (match Ui_bus.drain_up_to ~max_items:2 bus with
  | [ Ui_bus.Stream_gap 1; Ui_bus.Stream_event "interrupt acknowledged" ] -> ()
  | _ -> Alcotest.fail "a displaced receipt is delivered after the real gap");
  match Ui_bus.drain bus with
  | [
      Ui_bus.Stream_event "chat ended";
      Ui_bus.Stream_event "next turn started";
      Ui_bus.Stream_event "next turn delta";
    ] ->
      ()
  | _ -> Alcotest.fail "a displaced completion must precede the next turn"

(* 10. Sse_hub (GET-only streams, backoff reset) + Http_client (CTL header sanitization, 409 sha256) *)
let test_sse_hub_and_http_client () =
  let ok_desired =
    [
      Sse_hub.Stream_spec.default_observer;
      Sse_hub.Stream_spec.default_fleet;
      Sse_hub.Stream_spec.model_metrics;
    ]
  in
  let validated = expect_ok "2 persistent + 1 view" (Sse_hub.validate_desired ok_desired) in
  Alcotest.(check int) "3 streams accepted" 3 (List.length validated);
  ignore
    (expect_err "reject >1 view-scoped stream"
       (Sse_hub.validate_desired (ok_desired @ [ Sse_hub.Stream_spec.logs () ]))
      : string);
  let next_desired =
    [
      Sse_hub.Stream_spec.default_observer;
      Sse_hub.Stream_spec.default_fleet;
      Sse_hub.Stream_spec.logs ~since_seq:50 ();
    ]
  in
  let diff = Sse_hub.diff_streams ~active:ok_desired ~desired:next_desired in
  Alcotest.(check int) "2 kept" 2 (List.length diff.kept);
  Alcotest.(check int) "1 to_stop" 1 (List.length diff.to_stop);
  Alcotest.(check int) "1 to_start" 1 (List.length diff.to_start);
  (* Backoff reset after healthy live session *)
  Alcotest.(check int) "live resets attempt to 1" 1
    (Sse_hub.next_reconnect_attempt ~prev_attempt:8 ~reached_live:true);
  Alcotest.(check int) "non-live increments attempt" 9
    (Sse_hub.next_reconnect_attempt ~prev_attempt:8 ~reached_live:false);
  (* Retry policy: transient 408/429/5xx reconnect; permanent 4xx stop *)
  List.iter
    (fun status ->
      Alcotest.(check bool)
        (Printf.sprintf "permanent HTTP %d is not retryable" status)
        false
        (Sse_hub.is_retryable_http_status status))
    [ 400; 401; 403; 404; 405; 409; 410; 422 ];
  List.iter
    (fun status ->
      Alcotest.(check bool)
        (Printf.sprintf "transient HTTP %d is retryable" status)
        true
        (Sse_hub.is_retryable_http_status status))
    [ 408; 429; 500; 502; 503; 504 ];
  (* Http_client header name & value CTL/NUL sanitization *)
  let ep =
    Http_client.make_endpoint ~host:Host_address.(url_host_of_string loopback_peer) ~port:8935
      ~bearer_token:"tok\x00-secret\x7f"
      ~guard:
        {
          expected_instance = Some "srv-84bc6b04\r\n\x00Injected: bad";
          expected_workspace = Some "sha256-ws-99";
        }
      ()
  in
  let headers =
    Http_client.build_headers
      ~extra:[ ("Bad\r\nName", "val"); ("X-Clean", "ok\x00\x07!") ]
      ep
  in
  Alcotest.(check (option string)) "drop invalid CTL header name" None
    (List.assoc_opt "Bad\r\nName" headers);
  Alcotest.(check (option string)) "strip NUL & BEL from header value" (Some "ok!")
    (List.assoc_opt "X-Clean" headers);
  Alcotest.(check (option string)) "strip NUL & DEL from bearer" (Some "Bearer tok-secret")
    (List.assoc_opt "Authorization" headers);
  Alcotest.(check (option string)) "sanitize instance header"
    (Some "srv-84bc6b04  Injected: bad")
    (List.assoc_opt Http_client.expected_instance_header headers);
  (* RFC the-registry-knows-who-reads-each-field §3.4: every request names
     the TUI; the version is the binary's source identity, or absent. *)
  Alcotest.(check (option string)) "client name" (Some "masc-tui")
    (List.assoc_opt "x-graphql-client-name" headers);
  Alcotest.(check (option string)) "client version is the source identity"
    (Option.map Source_identity.to_string Source_identity.current)
    (List.assoc_opt "x-graphql-client-version" headers);
  (* 409 Conflict preserves observed_workspace_sha256 *)
  let body_409 =
    {|{
      "error": "workspace_mismatch",
      "code": "workspace_mismatch",
      "message": "server restarted",
      "expected_instance": "srv-old",
      "observed_instance": "srv-new",
      "observed_workspace_sha256": "sha-new-ws"
    }|}
  in
  let check_refused ~status ~body expected =
    match Http_client.classify_response ep ~status ~body with
    | Error (Http_client.Http_error { status = actual; api_error = Some api_error; _ })
      when actual = status && api_error.code = expected -> ()
    | Error
        (Http_client.Workspace_mismatch _ | Http_client.Transport _
        | Http_client.Http_error _ | Http_client.Decode_error _)
    | Ok _ -> Alcotest.fail "expected a structured refusal of the requesting source"
  in
  check_refused ~status:409
    ~body:{|{"error_code":"workspace_precondition_failed","error":"workspace precondition failed","code":"workspace_precondition_failed"}|}
    Wire_common.Workspace_precondition_failed;
  let boot_body = {|{"error":"server is starting","code":"server_booting"}|} in
  check_refused ~status:503 ~body:boot_body Wire_common.Server_booting;
  let accounts_body =
    {|{"error":"The server cannot read its accounts right now.","code":"authorization_zone_uncertain"}|}
  in
  check_refused ~status:503 ~body:accounts_body Wire_common.Authorization_zone_uncertain;
  List.iter
    (fun (status, code_str, expected) ->
       let body = Printf.sprintf {|{"error":"refused","code":%S}|} code_str in
       check_refused ~status ~body expected;
       Alcotest.(check string) ("roundtrip " ^ code_str) code_str
         (Wire_common.api_error_code_to_string expected);
       Alcotest.(check bool) ("equal_api_error_code " ^ code_str) true
         (Wire_common.equal_api_error_code expected expected);
       Alcotest.(check bool) ("typed differs from Other_code " ^ code_str) false
         (Wire_common.equal_api_error_code expected (Wire_common.Other_code code_str)))
    [ (403, "turn_refused", Wire_common.Turn_refused)
    ; (403, "native_tools_refused", Wire_common.Native_tools_refused)
    ; (409, "conversation_changed", Wire_common.Conversation_changed)
    ; (503, "answer_unrecorded", Wire_common.Answer_unrecorded)
    ; (503, "conversation_not_deleted", Wire_common.Conversation_not_deleted)
    ; (403, "deletion_refused", Wire_common.Deletion_refused)
    ; (409, "runtime_account_changed", Wire_common.Runtime_account_changed)
    ];
  Alcotest.(check bool) "distinct typed codes compare false" false
    (Wire_common.equal_api_error_code Wire_common.Turn_refused Wire_common.Deletion_refused);
  Alcotest.(check bool) "distinct Other_code values compare false" false
    (Wire_common.equal_api_error_code (Wire_common.Other_code "a") (Wire_common.Other_code "b"));
  let check_header label headers expected =
    Alcotest.(check (option (float 0.0))) label expected
      (Http_client.retry_after_of_headers ~now:784111677.0 headers)
  in
  check_header "delay-seconds" [ "Retry-After", " 4 " ] (Some 4.0);
  check_header "zero delay-seconds" [ "Retry-After", "0" ] (Some 0.0);
  check_header "HTTP-date" [ "rEtRy-AfTeR", "Sun, 06 Nov 1994 08:49:37 GMT" ] (Some 100.0);
  check_header "past HTTP-date" [ "Retry-After", "Sun, 06 Nov 1994 08:47:56 GMT" ] (Some 0.0);
  check_header "duplicate header" [ "Retry-After", "4"; "retry-after", "5" ] None;
  check_header "invalid value" [ "Retry-After", "-1" ] None;
  let check_retry status body expected =
    match Http_client.classify_response ~retry_after_s:4.0 ep ~status ~body with
    | Error (Http_client.Http_error { retry_after_s; _ }) ->
        Alcotest.(check (option (float 0.0))) "retains only startup retry hints" expected retry_after_s
    | Error (Http_client.Transport _ | Http_client.Workspace_mismatch _ | Http_client.Decode_error _)
    | Ok _ -> Alcotest.fail "expected an HTTP error"
  in
  check_retry 503 boot_body (Some 4.0);
  check_retry 429 "" (Some 4.0);
  check_retry 503 accounts_body None;
  match Http_client.classify_response ep ~status:409 ~body:body_409 with
  | Error
      (Http_client.Workspace_mismatch
        {
          expected_instance = Some "srv-old";
          observed_instance = Some "srv-new";
          observed_workspace_sha256 = Some "sha-new-ws";
          _;
        }) ->
      ()
  | Error
      ( Http_client.Workspace_mismatch _
      | Http_client.Transport _
      | Http_client.Http_error _
      | Http_client.Decode_error _ )
  | Ok _ ->
      Alcotest.fail "expected Workspace_mismatch with observed_workspace_sha256"

(* 11. Io_domain stream exception isolation + shutdown queue drain *)
let test_io_domain_isolation_and_shutdown () =
  Eio_main.run @@ fun env ->
  (* Part A: failing stream MUST NOT tear down sibling stream or Io_domain.run *)
  Eio.Switch.run (fun sw ->
      let io = Io_domain.start ~sw ~env in
      let captured_exn = Atomic.make false in
      let sibling_alive = Atomic.make false in
      let sibling_ready, set_sibling_ready = Eio.Promise.create () in
      let sibling_done, set_sibling_done = Eio.Promise.create () in
      let sibling =
        Io_domain.spawn_stream io (fun ~sw:_ ->
            Eio.Promise.resolve set_sibling_ready ();
            Eio.Promise.await sibling_done;
            Atomic.set sibling_alive true)
      in
      Eio.Promise.await sibling_ready;
      (* [on_error] lingers before recording, so a stop published before
         [on_error] returns is caught here every time rather than only when
         the IO domain happens to lose the race. *)
      let clock = Eio.Stdenv.clock env in
      let bad =
        Io_domain.spawn_stream
          ~on_error:(fun _ ->
            Eio.Time.sleep clock 0.05;
            Atomic.set captured_exn true)
          io
          (fun ~sw:_ -> raise (Invalid_argument "boom"))
      in
      Io_domain.await_stream_stopped bad;
      Alcotest.(check bool) "on_error invoked" true (Atomic.get captured_exn);
      Alcotest.(check bool) "sibling still running" false
        (Io_domain.is_stream_stopped sibling);
      let v = Io_domain.run io (fun () -> 99) in
      Alcotest.(check int) "Io_domain.run still healthy" 99 v;
      Eio.Promise.resolve set_sibling_done ();
      Io_domain.await_stream_stopped sibling;
      Alcotest.(check bool) "sibling finished cleanly" true (Atomic.get sibling_alive));
  (* Part B: closing Io_domain resolves pending run with Io_domain.Closed *)
  let io_ref = ref None in
  Eio.Switch.run (fun io_sw ->
      io_ref := Some (Io_domain.start ~sw:io_sw ~env));
  let closed_io = Option.get !io_ref in
  let got_closed =
    match Io_domain.run closed_io (fun () -> 1) with
    | _ -> false
    | exception Io_domain.Closed -> true
  in
  Alcotest.(check bool) "closed Io_domain raises Closed" true got_closed;
  let h = Io_domain.spawn_stream closed_io (fun ~sw:_ -> ()) in
  Io_domain.await_stream_stopped h;
  Alcotest.(check bool) "closed Io_domain stream immediately stopped" true
    (Io_domain.is_stream_stopped h)

(* 12. Worker_pool + Voice_runner: non-blocking flow, config decode, Cancel_ptt/Start_ptt session-ID race *)
let test_worker_and_voice_runner () =
  (* Pure voice config decoder *)
  let caps =
    expect_ok "voice config"
      (Voice_runner.decode_voice_config ~recorder_cmd:(Some "/usr/bin/rec")
         (parse_json
            {|{
              "ok": true,
              "tts": { "default_model": "m1", "active_endpoint": { "configured": true, "enabled": true } },
              "stt": { "default_model": "s1", "active_endpoint": { "configured": true, "enabled": false }, "send_on_stop": true }
            }|}))
  in
  Alcotest.(check bool) "stt_available" false caps.stt_available;
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let worker = Worker_pool.create ~sw (Eio.Stdenv.domain_mgr env) in
  let worker_domains = Worker_pool.domain_count worker in
  Alcotest.(check bool) "worker domain_count in 2..4" true
    (worker_domains >= 2 && worker_domains <= 4);
  let p =
    Worker_pool.submit_result_async worker ~sw ~name:"test_sum" (fun () -> Ok (21 + 21))
  in
  Alcotest.(check (result int string)) "worker sum" (Ok 42) (Eio.Promise.await p);
  (* Voice_runner Cancel_ptt -> immediate Start_ptt race: old session must NOT clobber new session *)
  let first_gate, release_first = Eio.Promise.create () in
  let cleaned_paths = ref [] in
  let session_counter = Atomic.make 0 in
  let transcript_p, resolve_transcript = Eio.Promise.create () in
  let events = ref [] in
  let backend : Voice_runner.backend =
    {
      probe =
        (fun () ->
          Ok
            {
              recorder_available = true;
              recorder_cmd = Some "rec";
              stt_available = true;
            });
      record_until_stopped =
        (fun ~device:_ ~stop_signal ~on_level ->
          let n = Atomic.fetch_and_add session_counter 1 + 1 in
          on_level (-18.0);
          Eio.Promise.await stop_signal;
          if n = 1 then Eio.Promise.await first_gate;
          Ok (Printf.sprintf "ptt_%d.wav" n));
      transcribe = (fun ~audio_path -> Ok ("heard:" ^ audio_path));
      cleanup_audio = (fun ~audio_path -> cleaned_paths := audio_path :: !cleaned_paths);
    }
  in
  let runner =
    Voice_runner.create ~sw ~backend ~on_event:(fun event ->
        events := event :: !events;
        match event with
        | Voice_runner.Transcript_ready text ->
            ignore (Eio.Promise.try_resolve resolve_transcript text : bool)
        | Voice_runner.Phase_changed _ | Voice_runner.Level_meter _
        | Voice_runner.Capabilities _ | Voice_runner.Voice_error _ ->
            ())
  in
  (* Start #1, cancel #1 while #1 is blocked in shutdown, immediately start #2 *)
  Voice_runner.dispatch runner (Voice_runner.Start_ptt { device = None });
  Eio.Fiber.yield ();
  Voice_runner.dispatch runner Voice_runner.Cancel_ptt;
  Voice_runner.dispatch runner (Voice_runner.Start_ptt { device = None });
  Eio.Fiber.yield ();
  (* Now release #1 so its fiber finishes AFTER #2 has started *)
  Eio.Promise.resolve release_first ();
  Eio.Fiber.yield ();
  (* #2 MUST still be in Voice_recording (not clobbered to Voice_idle by #1) *)
  (match Voice_runner.phase runner with
  | Voice_runner.Voice_recording _ -> ()
  | Voice_runner.Voice_idle | Voice_runner.Voice_transcribing
  | Voice_runner.Voice_failed _ ->
      Alcotest.fail "stale cancelled session clobbered active second session");
  Alcotest.(check (list string)) "cancelled audio cleaned up" [ "ptt_1.wav" ] !cleaned_paths;
  Voice_runner.dispatch runner Voice_runner.Stop_ptt;
  let heard = Eio.Promise.await transcript_p in
  Alcotest.(check string) "second session transcript" "heard:ptt_2.wav" heard;
  (* The transcript alone ends the recording: an idle event ahead of it would
     make the receiver forget whose words these are. *)
  (match !events with
  | Voice_runner.Transcript_ready _
    :: Voice_runner.Phase_changed Voice_runner.Voice_transcribing
    :: _ ->
      ()
  | [] | _ :: _ ->
      Alcotest.fail "an event came between transcribing and the transcript, or after it");
  (match Voice_runner.phase runner with
  | Voice_runner.Voice_idle -> ()
  | Voice_runner.Voice_recording _ | Voice_runner.Voice_transcribing
  | Voice_runner.Voice_failed _ ->
      Alcotest.fail "the transcript left the recording open");
  (* Cancel_ptt during Voice_transcribing must cancel in-flight transcribe,
     reset phase to Voice_idle, block concurrent Start_ptt during transcribe,
     and suppress stale Transcript_ready / Voice_error. *)
  let transcribing_entered, mark_transcribing = Eio.Promise.create () in
  let transcribe_gate, release_transcribe = Eio.Promise.create () in
  let late_transcripts = ref [] in
  let started_recordings = Atomic.make 0 in
  let cleaned_transcribe = ref [] in
  let backend2 : Voice_runner.backend =
    {
      probe =
        (fun () ->
          Ok
            {
              recorder_available = true;
              recorder_cmd = Some "rec";
              stt_available = true;
            });
      record_until_stopped =
        (fun ~device:_ ~stop_signal ~on_level:_ ->
          ignore (Atomic.fetch_and_add started_recordings 1 : int);
          Eio.Promise.await stop_signal;
          Ok "ptt_transcribe.wav");
      transcribe =
        (fun ~audio_path ->
          ignore (Eio.Promise.try_resolve mark_transcribing () : bool);
          Eio.Promise.await transcribe_gate;
          Ok ("late:" ^ audio_path));
      cleanup_audio =
        (fun ~audio_path -> cleaned_transcribe := audio_path :: !cleaned_transcribe);
    }
  in
  let runner2 =
    Voice_runner.create ~sw ~backend:backend2 ~on_event:(function
      | Voice_runner.Transcript_ready text ->
          late_transcripts := text :: !late_transcripts
      | Voice_runner.Phase_changed _ | Voice_runner.Level_meter _
      | Voice_runner.Capabilities _ | Voice_runner.Voice_error _ ->
          ())
  in
  Voice_runner.dispatch runner2 (Voice_runner.Start_ptt { device = None });
  Eio.Fiber.yield ();
  Voice_runner.dispatch runner2 Voice_runner.Stop_ptt;
  Eio.Promise.await transcribing_entered;
  (* Concurrent Start_ptt while Voice_transcribing must be ignored *)
  Voice_runner.dispatch runner2 (Voice_runner.Start_ptt { device = None });
  Eio.Fiber.yield ();
  Alcotest.(check int) "concurrent Start_ptt ignored during transcribing" 1
    (Atomic.get started_recordings);
  (* Cancel_ptt during Voice_transcribing transitions to Voice_idle immediately *)
  Voice_runner.dispatch runner2 Voice_runner.Cancel_ptt;
  (match Voice_runner.phase runner2 with
  | Voice_runner.Voice_idle -> ()
  | Voice_runner.Voice_recording _ | Voice_runner.Voice_transcribing
  | Voice_runner.Voice_failed _ ->
      Alcotest.fail "Cancel_ptt during Voice_transcribing left non-idle phase");
  ignore (Eio.Promise.try_resolve release_transcribe () : bool);
  Eio.Fiber.yield ();
  Alcotest.(check (list string)) "cancelled transcription drops stale transcript"
    [] !late_transcripts;
  Alcotest.(check bool) "cancelled transcription cleaned audio" true
    (List.mem "ptt_transcribe.wav" !cleaned_transcribe)

let test_ui_bus_concurrent_no_lost_wakeup () =
  (* P0-1 regression: cross-domain publish_stream/publish_snapshot + drain_up_to
     must NEVER leave wake_pending = true with an empty bus. *)
  let bell = Atomic.make false in
  let wake_count = Atomic.make 0 in
  let bus =
    Ui_bus.create ~stream_capacity:64 ~key_equal:String.equal
      ~key_hash:Hashtbl.hash
      ~on_wake:(fun () ->
        Atomic.set bell true;
        Atomic.incr wake_count)
      ()
  in
  (* 1. Deterministic partial-drain re-arming & empty-drain wake_pending reset *)
  Ui_bus.publish_stream bus 1;
  Ui_bus.publish_stream bus 2;
  Alcotest.(check bool) "initial publish rings bell" true (Atomic.get bell);
  Atomic.set bell false;
  let first = Ui_bus.drain_up_to ~max_items:1 bus in
  Alcotest.(check int) "partial drain takes 1 item" 1 (List.length first);
  Alcotest.(check bool) "partial drain with more items re-rings bell" true
    (Atomic.get bell);
  Atomic.set bell false;
  let second = Ui_bus.drain_up_to ~max_items:4 bus in
  Alcotest.(check int) "second drain takes remaining 1 item" 1
    (List.length second);
  Alcotest.(check bool) "bus empty after full drain" true (Ui_bus.is_empty bus);
  Alcotest.(check bool) "full drain does not spuriously ring bell" false
    (Atomic.get bell);
  Ui_bus.publish_snapshot bus ~key:"k" 42;
  Alcotest.(check bool) "next publish after full drain rings bell" true
    (Atomic.get bell);
  ignore (Ui_bus.drain bus : (string, int, int) Ui_bus.item list);
  Atomic.set bell false;

  (* 2. Cross-domain stress interleaving publish_* (Domain 2) vs drain_up_to
     (Domain 1), simulating app.ml's Wake_bell.drain_mask + drain_bus loop. *)
  let producer_done = Atomic.make false in
  let producer =
    Domain.spawn (fun () ->
        for i = 1 to 4000 do
          if i mod 3 = 0 then Ui_bus.publish_snapshot bus ~key:"snap" i
          else Ui_bus.publish_stream bus i;
          if i mod 17 = 0 then Domain.cpu_relax ()
        done;
        Atomic.set producer_done true)
  in
  let drained_total = ref 0 in
  let rec consume () =
    Atomic.set bell false;
    let batch = Ui_bus.drain_up_to ~max_items:8 bus in
    drained_total := !drained_total + List.length batch;
    if Atomic.get producer_done && Ui_bus.is_empty bus then begin
      (* One final drain_up_to guarantees wake_pending = false under t.mu. *)
      let tail = Ui_bus.drain_up_to ~max_items:32 bus in
      drained_total := !drained_total + List.length tail
    end
    else begin
      if batch = [] then Domain.cpu_relax ();
      consume ()
    end
  in
  consume ();
  Domain.join producer;
  Alcotest.(check bool) "drained items across domains" true (!drained_total > 0);
  Alcotest.(check bool) "bus is empty at quiescence" true (Ui_bus.is_empty bus);
  (* Critical P0-1 assertion: if wake_pending were stuck true while bus is empty,
     this fresh publish would NOT fire on_wake! *)
  Atomic.set bell false;
  Ui_bus.publish_stream bus 999_999;
  Alcotest.(check bool) "fresh stream publish after concurrent drain wakes UI"
    true (Atomic.get bell);
  ignore (Ui_bus.drain_up_to ~max_items:32 bus : (string, int, int) Ui_bus.item list);
  Atomic.set bell false;
  Ui_bus.publish_snapshot bus ~key:"after" 1;
  Alcotest.(check bool) "fresh snapshot publish after concurrent drain wakes UI"
    true (Atomic.get bell);
  ignore (Ui_bus.drain bus : (string, int, int) Ui_bus.item list)

let test_revalidated_get () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 8.0 @@ fun () ->
  try Eio.Switch.run @@ fun sw ->
    let listener = Eio.Net.listen ~sw ~backlog:4 env#net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
    let port = match Eio.Net.listening_addr listener with
      | `Tcp (_, port) -> port | `Unix _ -> Alcotest.fail "expected loopback" in
    let old = {|W/"first"|} and fresh = {|W/"second"|} in
    let serve ?(before_reply = fun () -> ()) (expected, status, tag, cache_control, body) = Eio.Switch.run @@ fun conn ->
      let rec accept_request () =
        let flow, _ = Eio.Net.accept ~sw:conn listener in
        let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
        match Eio.Buf_read.line reader with
        | _request_line -> flow, reader
        | exception End_of_file ->
          (* The HTTP pool may probe TCP reachability before its first GET. *)
          Eio.Flow.close flow;
          accept_request () in
      let flow, reader = accept_request () in
      let rec conditional found =
        match String.trim (Eio.Buf_read.line reader) with
        | "" -> found
        | line ->
          match String.split_on_char ':' line with
          | [name; value] when String.lowercase_ascii name = "if-none-match" ->
            conditional (Some (String.trim value))
          | _ -> conditional found in
      Alcotest.(check (option string)) "sent validator" expected (conditional None);
      before_reply ();
      Eio.Flow.copy_string (Printf.sprintf
        "HTTP/1.1 %s\r\nETag: %s\r\nCache-Control: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
        status tag cache_control (String.length body) body) flow in
    let modified = "200 OK" and unchanged = "304 Not Modified" in
    let no_store = "private, no-store" and unavailable = "503 Service Unavailable" in
    let late, mark_late = Eio.Promise.create () and release, resume = Eio.Promise.create () in
    let retrying, mark_retrying = Eio.Promise.create () and filled, resume_retry = Eio.Promise.create () in
    let slow, mark_slow = Eio.Promise.create () in
    let timed_retry, mark_timed_retry = Eio.Promise.create () in
    let timeout = 0.6 in
    Eio.Fiber.fork ~sw (fun () ->
      List.iter serve [ None, modified, old, "no-cache", "first";
        Some old, unchanged, old, "no-cache", "";
        Some old, unchanged, fresh, "no-cache", "";
        None, modified, fresh, "no-cache", "second";
        Some fresh, "401 Unauthorized", fresh, "no-cache", "{}";
        Some fresh, modified, fresh, no_store, "private";
        None, modified, "*", "no-cache", "unvalidated";
        None, modified, old, "no-cache", "old";
        Some old, unchanged, old, no_store, "";
        None, unavailable, old, "no-cache", "{}";
        None, modified, old, "no-cache", "recovered" ];
      Eio.Fiber.fork ~sw (fun () -> serve (Some old, unchanged, old, no_store, "")
        ~before_reply:(fun () -> Eio.Promise.resolve mark_late (); Eio.Promise.await release));
      Eio.Promise.await late;
      List.iter serve [ Some old, modified, fresh, "no-cache", "replacement";
        None, unavailable, old, "no-cache", "{}";
        Some fresh, unchanged, fresh, "no-cache", "";
        Some fresh, unchanged, old, "no-cache", "" ];
      Eio.Fiber.fork ~sw (fun () -> serve (None, modified, fresh, "no-cache", "late body")
        ~before_reply:(fun () -> Eio.Promise.resolve mark_retrying (); Eio.Promise.await filled));
      Eio.Promise.await retrying;
      List.iter serve [ None, modified, old, "no-cache", "concurrent";
        Some old, modified, old, no_store, "uncacheable";
        None, modified, fresh, "no-cache", "latest" ];
      Eio.Fiber.fork ~sw (fun () -> serve (None, modified, old, "no-cache", "")
        ~before_reply:(fun () -> Eio.Promise.resolve mark_slow (); Eio.Fiber.await_cancel ()));
      Eio.Promise.await slow;
      let delay () = Eio.Time.sleep env#clock (timeout *. 0.65) in
      serve ~before_reply:delay (Some fresh, unchanged, old, "no-cache", "");
      serve ~before_reply:(fun () -> Eio.Promise.resolve mark_timed_retry (); delay ())
        (None, modified, old, "no-cache", "late"));
    let io = Io_domain.start ~sw ~env in
    let ep = Http_client.make_endpoint ~host:Host_address.(url_host_of_string loopback_peer) ~port () in
    let slot = Http_client.revalidation_slot () in
    let get ?(slot = slot) ?(timeout_sec = 3.) () =
      Http_client.get_revalidated ~io ~clock:env#clock ~timeout_sec ~slot ep ~path:"/tasks" in
    let stored expected = function
      | Ok (Http_client.Body (body, remember)) ->
        Alcotest.(check string) "fresh body" expected body;
        remember (Some body)
      | _ -> Alcotest.fail "expected a fresh response" in
    let unchanged_body expected = function
      | Ok (Http_client.Unchanged body) -> Alcotest.(check string) "validated body" expected body
      | _ -> Alcotest.fail "expected the validated value" in
    let http_error status = function
      | Error (Http_client.Http_error error) -> Alcotest.(check int) "HTTP error" status error.status
      | _ -> Alcotest.fail "expected an HTTP error" in
    stored "first" (get ());
    unchanged_body "first" (get ());
    stored "second" (get ());
    http_error 401 (get ());
    stored "private" (get ());
    stored "unvalidated" (get ());
    stored "old" (get ());
    http_error 503 (get ());
    stored "recovered" (get ());
    (* The pending 304 belongs to the pre-replacement value. *)
    let earlier = Eio.Fiber.fork_promise ~sw (fun () -> get ()) in
    Eio.Promise.await late;
    stored "replacement" (get ());
    Eio.Promise.resolve resume ();
    http_error 503 (Eio.Promise.await_exn earlier);
    unchanged_body "replacement" (get ());
    (* While the unconditional request is out, a separate read fills and
       empties the slot. The late body is for its caller alone. *)
    let earlier_body = Eio.Fiber.fork_promise ~sw (fun () -> get ()) in
    Eio.Promise.await retrying;
    stored "concurrent" (get ());
    stored "uncacheable" (get ());
    Eio.Promise.resolve resume_retry ();
    stored "late body" (Eio.Promise.await_exn earlier_body);
    stored "latest" (get ());
    let response_timeout = function
      | Error (Http_client.Transport (Timeout_detail
          { phase = Timeout_response; after_sec = Some seconds; path = Some "/tasks" })) -> seconds
      | _ -> Alcotest.fail "expected a response timeout for the Tasks path" in
    let first_timeout = 0.15 in
    Alcotest.(check (float 0.000001)) "first GET keeps its timeout diagnostic" first_timeout
      (response_timeout (get ~slot:(Http_client.revalidation_slot ()) ~timeout_sec:first_timeout ()));
    ignore (response_timeout (get ~timeout_sec:timeout ()) : float);
    Alcotest.(check bool) "the fallback GET exhausted the shared timeout" true
      (Eio.Promise.is_resolved timed_retry);
    Eio.Switch.fail sw Exit
  with Exit -> ()

let gzip_compress_fixture data =
  let length = String.length data in
  let input = De.bigstring_create De.io_buffer_size in
  let output = De.bigstring_create De.io_buffer_size in
  let window = De.Lz77.make_window ~bits:15 in
  let queue = De.Queue.create 0x1000 in
  let encoded = Buffer.create (max 64 (length / 4)) in
  let consumed = ref 0 in
  let refill buffer =
    let take = min (Bigstringaf.length buffer) (length - !consumed) in
    Bigstringaf.blit_from_string data ~src_off:!consumed buffer ~dst_off:0 ~len:take;
    consumed := !consumed + take;
    take
  in
  let flush buffer written =
    Buffer.add_string encoded (Bigstringaf.substring buffer ~off:0 ~len:written)
  in
  Gz.Higher.compress ~level:4 ~w:window ~q:queue ~refill ~flush ()
    (Gz.Higher.configuration Gz.Unix (fun () -> 0l))
    input output;
  Buffer.contents encoded

let test_get_raw_etag_and_gzip () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 8.0 @@ fun () ->
  try Eio.Switch.run @@ fun sw ->
    let listener =
      Eio.Net.listen ~sw ~backlog:8 env#net
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
    in
    let port =
      match Eio.Net.listening_addr listener with
      | `Tcp (_, port) -> port
      | `Unix _ -> Alcotest.fail "expected loopback"
    in
    let plain_patchbay =
      {|{"data":{"patchbay":{"items":["a","b","c","d","e","f","g","h","i","j"]}}}|}
    in
    let gz_patchbay = gzip_compress_fixture plain_patchbay in
    let plain_goals_v1 = {|{"data":{"goals":[{"id":"g1","rev":1}]}}|} in
    let plain_goals_v2 = {|{"data":{"goals":[{"id":"g1","rev":2}]}}|} in
    let gz_goals_v2 = gzip_compress_fixture plain_goals_v2 in
    let plain_goals_ws2 = {|{"data":{"goals":[{"id":"ws2"}]}}|} in
    let plain_goals_tok2 = {|{"data":{"goals":[{"id":"tok2"}]}}|} in
    let png_bytes = "\x89PNG\r\n\x1a\nfake-binary-attachment" in
    let tag_p1 = {|W/"pb-1"|} in
    let tag_g1 = {|W/"g-1"|} in
    let tag_g2 = {|W/"g-2"|} in
    let tag_stale = {|W/"g-stale"|} in
    let pre_started, mark_pre_started = Eio.Promise.create () in
    let pre_release, release_pre = Eio.Promise.create () in
    let serve ?(before_reply = fun () -> ()) ~expected_path ~expected_inm
        ~expected_accept_gzip ~status ?etag ?(cache_control = "private, no-cache")
        ?(gzip_header = false) body =
      Eio.Switch.run @@ fun conn ->
      let rec accept_request () =
        let flow, _ = Eio.Net.accept ~sw:conn listener in
        let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
        match Eio.Buf_read.line reader with
        | request_line -> flow, reader, request_line
        | exception End_of_file ->
            Eio.Flow.close flow;
            accept_request ()
      in
      let flow, reader, request_line = accept_request () in
      let observed_path =
        match String.split_on_char ' ' request_line with
        | _ :: req_path :: _ -> req_path
        | [] | [_] -> ""
      in
      Alcotest.(check string) "request path" expected_path observed_path;
      let rec read_headers inm has_gzip content_length =
        match String.trim (Eio.Buf_read.line reader) with
        | "" -> inm, has_gzip, content_length
        | line -> (
            match String.index_opt line ':' with
            | None -> read_headers inm has_gzip content_length
            | Some idx ->
                let name =
                  String.lowercase_ascii (String.trim (String.sub line 0 idx))
                in
                let value =
                  String.trim
                    (String.sub line (idx + 1) (String.length line - idx - 1))
                in
                let inm =
                  if String.equal name "if-none-match" then Some value else inm
                in
                let has_gzip =
                  has_gzip
                  || (String.equal name "accept-encoding"
                      && String.equal (String.lowercase_ascii value) "gzip")
                in
                let content_length =
                  if String.equal name "content-length" then
                    Option.value ~default:content_length (int_of_string_opt value)
                  else content_length
                in
                read_headers inm has_gzip content_length)
      in
      let inm, has_gzip, content_length = read_headers None false 0 in
      if content_length > 0 then
        ignore (Eio.Buf_read.take content_length reader : string);
      Alcotest.(check (option string)) ("If-None-Match on " ^ expected_path)
        expected_inm inm;
      Alcotest.(check bool) ("Accept-Encoding: gzip on " ^ expected_path)
        expected_accept_gzip has_gzip;
      before_reply ();
      let etag_line =
        match etag with
        | None -> ""
        | Some t -> Printf.sprintf "ETag: %s\r\n" t
      in
      let enc_line =
        if gzip_header then "Content-Encoding: gzip\r\n" else ""
      in
      let len_line =
        if String.starts_with ~prefix:"304" status then ""
        else Printf.sprintf "Content-Length: %d\r\n" (String.length body)
      in
      Eio.Flow.copy_string
        (Printf.sprintf
           "HTTP/1.1 %s\r\n%s%sCache-Control: %s\r\n%sConnection: close\r\n\r\n%s"
           status etag_line enc_line cache_control len_line body)
        flow
    in
    Eio.Fiber.fork ~sw (fun () ->
      (* 1. Initial gzipped GET /graphql?op=patchbay -> cached under tag_p1 *)
      serve ~expected_path:"/graphql?op=patchbay" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_p1
        ~gzip_header:true gz_patchbay;
      (* 2. Repeat GET /graphql?op=patchbay -> sends If-None-Match, gets 304 (even with Content-Encoding: gzip) *)
      serve ~expected_path:"/graphql?op=patchbay" ~expected_inm:(Some tag_p1)
        ~expected_accept_gzip:true ~status:"304 Not Modified" ~etag:tag_p1
        ~gzip_header:true "";
      (* 3. Initial GET /graphql?op=goals -> cached under tag_g1 *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_g1
        plain_goals_v1;
      (* 4. In-flight pre-mutation GET /graphql?op=goals stalls while POST runs *)
      Eio.Fiber.fork ~sw (fun () ->
        serve
          ~before_reply:(fun () ->
            Eio.Promise.resolve mark_pre_started ();
            Eio.Promise.await pre_release)
          ~expected_path:"/graphql?op=goals" ~expected_inm:(Some tag_g1)
          ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_stale
          plain_goals_v1);
      Eio.Promise.await pre_started;
      (* 5. POST /api/v1/goals/mutate advances mutation_gen without clearing ETags *)
      serve ~expected_path:"/api/v1/goals/mutate" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" {|{"ok":true}|};
      (* 6. Unrelated /graphql?op=patchbay still sends tag_p1 and hits 304 *)
      serve ~expected_path:"/graphql?op=patchbay" ~expected_inm:(Some tag_p1)
        ~expected_accept_gzip:true ~status:"304 Not Modified" ~etag:tag_p1 "";
      (* 7. Mutated /graphql?op=goals sends tag_g1, gets gzipped 200 + tag_g2 *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:(Some tag_g1)
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_g2
        ~gzip_header:true gz_goals_v2;
      (* 8. After late pre-mutation GET settles with tag_stale, next GET MUST send tag_g2 *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:(Some tag_g2)
        ~expected_accept_gzip:true ~status:"304 Not Modified" ~etag:tag_g2 "";
      (* 9. Caller with tighter max_body_bytes bypasses oversized cached body *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" plain_goals_v2;
      (* 10. Workspace guard change clears ETag cache immediately *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_g2
        plain_goals_ws2;
      (* 11. Credential change clears ETag cache immediately *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_g2
        plain_goals_tok2;
      (* 12. Explicit If-None-Match header bypasses cache *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:(Some {|W/"manual"|})
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_g2
        plain_goals_tok2;
      (* 13. Mismatched 304 falls back to unconditional GET *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:(Some tag_g2)
        ~expected_accept_gzip:true ~status:"304 Not Modified" ~etag:tag_g1 "";
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_g1
        plain_goals_v1;
      (* 14. Binary get_attachment_bytes sends NO Accept-Encoding: gzip and bypasses ETag cache *)
      serve ~expected_path:"/api/v1/attachments/att-1" ~expected_inm:None
        ~expected_accept_gzip:false ~status:"200 OK" ~etag:tag_p1 png_bytes;
      serve ~expected_path:"/api/v1/attachments/att-1" ~expected_inm:None
        ~expected_accept_gzip:false ~status:"200 OK" ~etag:tag_p1 png_bytes);
    let io = Io_domain.start ~sw ~env in
    let guard_ws1 =
      { Http_client.expected_instance = Some "inst-1"
      ; expected_workspace = Some "ws-1" }
    in
    let guard_ws2 =
      { Http_client.expected_instance = Some "inst-1"
      ; expected_workspace = Some "ws-2" }
    in
    let ep_a =
      Http_client.make_endpoint ~host:Host_address.(url_host_of_string loopback_peer) ~port
        ~bearer_token:"tok-a" ~guard:guard_ws1 ()
    in
    let ep_ws2 = Http_client.with_guard ep_a guard_ws2 in
    let ep_b =
      Http_client.with_credential ep_ws2 (Http_client.Bearer_token "tok-b")
    in
    let expect_ok label expected = function
      | Ok body -> Alcotest.(check string) label expected body
      | Error err ->
          Alcotest.failf "%s failed: %s" label (Http_client.http_error_to_string err)
    in
    expect_ok "gzipped patchbay 200" plain_patchbay
      (Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=patchbay");
    expect_ok "patchbay 304 reuse" plain_patchbay
      (Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=patchbay");
    expect_ok "goals v1 200" plain_goals_v1
      (Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=goals");
    let pre_flight =
      Eio.Fiber.fork_promise ~sw (fun () ->
        Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=goals")
    in
    Eio.Promise.await pre_started;
    expect_ok "POST mutation" {|{"ok":true}|}
      (Http_client.post_raw ~io ~clock:env#clock ~content_type:"application/json"
         ~body:"{}" ep_a ~path:"/api/v1/goals/mutate");
    expect_ok "unrelated patchbay stays 304 after POST" plain_patchbay
      (Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=patchbay");
    expect_ok "mutated goals refreshes via gzipped 200" plain_goals_v2
      (Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=goals");
    Eio.Promise.resolve release_pre ();
    expect_ok "late pre-mutation flight returns its own body" plain_goals_v1
      (Eio.Promise.await_exn pre_flight);
    expect_ok "late pre-mutation flight did not poison ETag cache" plain_goals_v2
      (Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=goals");
    (match
       Http_client.get_raw ~io ~clock:env#clock ~max_body_bytes:8 ep_a
         ~path:"/graphql?op=goals"
     with
     | Error (Http_client.Transport (Health.Protocol_error _)) -> ()
     | Ok body -> Alcotest.failf "expected max_body_bytes refusal, got %s" body
     | Error err ->
         Alcotest.failf "expected Protocol_error for max_body_bytes, got %s"
           (Http_client.http_error_to_string err));
    expect_ok "workspace switch clears ETag cache" plain_goals_ws2
      (Http_client.get_raw ~io ~clock:env#clock ep_ws2 ~path:"/graphql?op=goals");
    expect_ok "credential switch clears ETag cache" plain_goals_tok2
      (Http_client.get_raw ~io ~clock:env#clock ep_b ~path:"/graphql?op=goals");
    expect_ok "explicit If-None-Match bypasses cache" plain_goals_tok2
      (Http_client.get_raw ~io ~clock:env#clock
         ~extra_headers:[ "If-None-Match", {|W/"manual"|} ] ep_b
         ~path:"/graphql?op=goals");
    expect_ok "mismatched 304 falls back to unconditional GET" plain_goals_v1
      (Http_client.get_raw ~io ~clock:env#clock ep_b ~path:"/graphql?op=goals");
    expect_ok "attachment read 1" png_bytes
      (Http_client.get_attachment_bytes ~io ~clock:env#clock ep_b
         ~path:"/api/v1/attachments/att-1");
    expect_ok "attachment read 2 stays unconditional & uncompressed" png_bytes
      (Http_client.get_attachment_bytes ~io ~clock:env#clock ep_b
         ~path:"/api/v1/attachments/att-1");
    Eio.Switch.fail sw Exit
  with Exit -> ()

let test_timeout_diagnostics_and_sanitization () =
  (* 1. sanitize_timeout_path strips query strings & fragments cleanly *)
  Alcotest.(check string) "strip query string"
    "/api/v1/dashboard/tools"
    (Http_client.sanitize_timeout_path
       "/api/v1/dashboard/tools?token=secret&limit=20");
  Alcotest.(check string) "strip fragment"
    "/api/v1/dashboard/tools"
    (Http_client.sanitize_timeout_path "/api/v1/dashboard/tools#frag");
  Alcotest.(check string) "strip query + fragment"
    "/api/v1/keepers/alpha/chat/stream"
    (Http_client.sanitize_timeout_path
       "  /api/v1/keepers/alpha/chat/stream?token=secret&limit=20#frag  ");
  Alcotest.(check string) "strip fragment before query"
    "/api/v1/board"
    (Http_client.sanitize_timeout_path "/api/v1/board#sec?token=secret");
  Alcotest.(check string) "preserve clean path"
    "/api/v1/infra/sandboxes"
    (Http_client.sanitize_timeout_path "/api/v1/infra/sandboxes");
  Alcotest.(check string) "query-only becomes empty"
    ""
    (Http_client.sanitize_timeout_path "?token=secret");
  Alcotest.(check string) "fragment-only becomes empty"
    ""
    (Http_client.sanitize_timeout_path "#frag");
  Alcotest.(check string) "empty and whitespace become empty"
    ""
    (Http_client.sanitize_timeout_path "   \t\r\n  ");
  Alcotest.(check string) "full http URL strips host and query"
    "/api/v1/tools"
    (Http_client.sanitize_timeout_path "http://host:8935/api/v1/tools?token=abc");
  Alcotest.(check string) "https URL with userinfo strips credentials, query and fragment"
    "/api/v1/tools"
    (Http_client.sanitize_timeout_path
       "https://user:s3cr3t@host:8443/api/v1/tools?token=abc#frag");
  Alcotest.(check string) "pathless URL with userinfo returns empty (zero credential leak)"
    ""
    (Http_client.sanitize_timeout_path
       "https://user:s3cr3t@host:8443?token=abc");
  Alcotest.(check string) "root-only URL with userinfo returns slash"
    "/"
    (Http_client.sanitize_timeout_path "https://user:s3cr3t@host:8443/?token=abc");
  Alcotest.(check string) "protocol-relative URL strips userinfo and host"
    "/api/v1/tools"
    (Http_client.sanitize_timeout_path "//user:s3cr3t@host/api/v1/tools");
  Alcotest.(check string) "pathless protocol-relative URL returns empty"
    ""
    (Http_client.sanitize_timeout_path "//user:s3cr3t@host?token=abc");
  Alcotest.(check string) "custom RFC 3986 scheme strips authority"
    "/api/v1/tools"
    (Http_client.sanitize_timeout_path "masc+http-1.0://user:pass@host/api/v1/tools#f");
  Alcotest.(check string) "ASCII control bytes stripped from path and URL"
    "/api/v1/tools/clean"
    (Http_client.sanitize_timeout_path
       "https://user\r\n:pass@host/api/v1/\x1btools\x00/clean\r\n\x7f?token=abc");

  (* 2. Health.is_timeout, equal_timeout_phase, equal_transport_error *)
  Alcotest.(check bool) "Health.Timeout is_timeout" true
    (Health.is_timeout Health.Timeout);
  let all_phases =
    [
      Health.Timeout_connect;
      Health.Timeout_connect_cooldown;
      Health.Timeout_response;
      Health.Timeout_stream_header;
      Health.Timeout_stream_idle;
    ]
  in
  List.iter
    (fun phase ->
      let err =
        Health.Timeout_detail
          { phase; after_sec = Some 5.0; path = Some "/api/v1/test" }
      in
      Alcotest.(check bool) "Timeout_detail is_timeout" true
        (Health.is_timeout err);
      Alcotest.(check bool) "equal_timeout_phase reflexive" true
        (Health.equal_timeout_phase phase phase);
      Alcotest.(check bool) "equal_transport_error reflexive" true
        (Health.equal_transport_error err err);
      Alcotest.(check bool) "Timeout_detail distinct from legacy Timeout" false
        (Health.equal_transport_error err Health.Timeout))
    all_phases;
  Alcotest.(check bool) "Connect_refused not timeout" false
    (Health.is_timeout Health.Connect_refused);
  Alcotest.(check bool) "Http_status 504 not transport timeout" false
    (Health.is_timeout (Health.Http_status 504));
  Alcotest.(check bool) "Stream_eof not timeout" false
    (Health.is_timeout Health.Stream_eof);
  Alcotest.(check bool) "Other_io not timeout" false
    (Health.is_timeout (Health.Other_io "timeout"));
  Alcotest.(check bool) "distinct phases not equal" false
    (Health.equal_timeout_phase Health.Timeout_connect Health.Timeout_response);

  (* 3. All 5 Pool failure variants map accurately & sanitize paths *)
  let origin : Masc_http_client.Pool.origin =
    { scheme = "http"; host = "127.0.0.1"; port = 8935 }
  in
  let check_te label expected actual =
    Alcotest.(check bool) label true
      (Health.equal_transport_error expected actual)
  in
  let te_connect =
    Http_client.transport_error_of_failure
      ~path:"/api/v1/dashboard/tools?token=secret&limit=20#frag"
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Connect_failed
            {
              origin;
              failure = Masc_http_client.Pool.Establishment_timeout;
              retry = Masc_http_client.Pool.Retry_in 5.0;
            }))
  in
  check_te "Connect_failed Establishment_timeout"
    (Health.Timeout_detail
       {
         phase = Health.Timeout_connect;
         after_sec = Some 5.0;
         path = Some "/api/v1/dashboard/tools";
       })
    te_connect;

  let te_cooldown =
    Http_client.transport_error_of_failure
      ~path:"/api/v1/infra/sandboxes?token=secret"
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Connect_held_back
            {
              origin;
              failure = Masc_http_client.Pool.Establishment_timeout;
              retry_in_seconds = 5.0;
            }))
  in
  check_te "Connect_held_back Establishment_timeout (5.0s)"
    (Health.Timeout_detail
       {
         phase = Health.Timeout_connect_cooldown;
         after_sec = Some 5.0;
         path = Some "/api/v1/infra/sandboxes";
       })
    te_cooldown;

  let te_cooldown_rem =
    Http_client.transport_error_of_failure ~path:"/api/v1/infra/sandboxes"
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Connect_held_back
            {
              origin;
              failure = Masc_http_client.Pool.Establishment_timeout;
              retry_in_seconds = 2.4;
            }))
  in
  check_te "Connect_held_back preserves remaining retry_in_seconds"
    (Health.Timeout_detail
       {
         phase = Health.Timeout_connect_cooldown;
         after_sec = Some 2.4;
         path = Some "/api/v1/infra/sandboxes";
       })
    te_cooldown_rem;

  let te_response =
    Http_client.transport_error_of_failure ~streaming:false
      ~path:"/api/v1/dashboard/tools?keeper=alpha"
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Timed_out { after_seconds = 30.0 }))
  in
  check_te "Timed_out non-streaming -> Timeout_response"
    (Health.Timeout_detail
       {
         phase = Health.Timeout_response;
         after_sec = Some 30.0;
         path = Some "/api/v1/dashboard/tools";
       })
    te_response;

  let te_stream_hdr =
    Http_client.transport_error_of_failure ~streaming:true
      ~path:"/api/v1/keepers/chat/stream?token=secret"
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Timed_out { after_seconds = 45.0 }))
  in
  check_te "Timed_out streaming -> Timeout_stream_header"
    (Health.Timeout_detail
       {
         phase = Health.Timeout_stream_header;
         after_sec = Some 45.0;
         path = Some "/api/v1/keepers/chat/stream";
       })
    te_stream_hdr;

  let te_stream_idle =
    Http_client.transport_error_of_failure ~streaming:true
      ~path:"/mcp?sse_kind=observer&token=secret#frag"
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Idle_timed_out { after_seconds = 120.0 }))
  in
  check_te "Idle_timed_out -> Timeout_stream_idle"
    (Health.Timeout_detail
       {
         phase = Health.Timeout_stream_idle;
         after_sec = Some 120.0;
         path = Some "/mcp";
       })
    te_stream_idle;

  (* Non-timeout connect failures stay Connect_refused *)
  check_te "Connect_held_back Tcp_failure stays Connect_refused"
    Health.Connect_refused
    (Http_client.transport_error_of_failure ~path:"/health"
       (Masc_http_client.Request_failed
          (Masc_http_client.Pool.Connect_held_back
             {
               origin;
               failure = Masc_http_client.Pool.Tcp_failure (Failure "refused");
               retry_in_seconds = 3.0;
             })));

  (* 5. End-to-end loopback timeout test on real Io_domain + Pool:
     proves send_raw -> Timeout_response and post_stream ?header_timeout_sec ->
     Timeout_stream_header with sanitized path (no leaked query/fragment). *)
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 5.0 @@ fun () ->
  try
    Eio.Switch.run @@ fun sw ->
    let clock = Eio.Stdenv.clock env in
    let listener =
      Eio.Net.listen ~sw ~backlog:4 env#net
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
    in
    let port =
      match Eio.Net.listening_addr listener with
      | `Tcp (_, p) -> p
      | `Unix _ -> Alcotest.fail "expected TCP listener"
    in
    Eio.Fiber.fork_daemon ~sw (fun () ->
        let rec accept_loop () =
          let flow, _ = Eio.Net.accept ~sw listener in
          Eio.Fiber.fork ~sw (fun () ->
              try
                let br = Eio.Buf_read.of_flow flow ~max_size:4096 in
                ignore (Eio.Buf_read.line br : string);
                Eio.Time.sleep clock 4.0;
                Eio.Flow.close flow
              with
              | Eio.Cancel.Cancelled _ as ex -> raise ex
              | _ -> ());
          accept_loop ()
        in
        accept_loop ());
    let io = Io_domain.start ~sw ~env in
    let ep = Http_client.make_endpoint ~host:Host_address.(url_host_of_string loopback_peer) ~port () in
    (match
       Http_client.get_raw ~io ~clock ~timeout_sec:0.08 ep
         ~path:"/api/v1/dashboard/tools?token=secret#frag"
     with
    | Error
        (Http_client.Transport
           (Health.Timeout_detail
              {
                phase = Health.Timeout_response;
                after_sec = Some s;
                path = Some p;
              })) ->
        Alcotest.(check (float 0.01)) "response timeout sec" 0.08 s;
        Alcotest.(check string) "sanitized response path"
          "/api/v1/dashboard/tools" p
    | Error err ->
        Alcotest.failf "expected Timeout_response, got %s"
          (Http_client.http_error_to_string err)
    | Ok _ -> Alcotest.fail "expected response timeout error");
    let t_start = Clock.Mono.now () in
    (match
       Http_client.post_stream ~io ~clock ~idle_timeout_sec:5.0
         ~header_timeout_sec:0.08 ~content_type:"application/json" ~body:"{}"
         ~on_response:(fun ~status:_ ~headers:_ -> ())
         ~on_chunk:(fun _ -> ())
         ep ~path:"/api/v1/keepers/chat/stream?token=secret#frag"
     with
    | Error
        (Http_client.Transport
           (Health.Timeout_detail
              {
                phase = Health.Timeout_stream_header;
                after_sec = Some s;
                path = Some p;
              })) ->
        let elapsed = Clock.Mono.seconds_since (Clock.Mono.now ()) ~since:t_start in
        Alcotest.(check (float 0.01)) "stream header timeout sec" 0.08 s;
        Alcotest.(check string) "sanitized stream path"
          "/api/v1/keepers/chat/stream" p;
        Alcotest.(check bool)
          (Printf.sprintf "header_timeout_sec enforced quickly (%.3fs < 1.5s)"
             elapsed)
          true (elapsed < 1.5)
    | Error err ->
        Alcotest.failf "expected Timeout_stream_header, got %s"
          (Http_client.http_error_to_string err)
    | Ok () -> Alcotest.fail "expected stream header timeout error");
    Eio.Switch.fail sw Exit
  with Exit -> ()

let suites =
  [ ( "net"
    , [ Alcotest.test_case "ui_bus_coalesce_and_512_gap" `Quick test_ui_bus
      ; Alcotest.test_case "ui_bus retains final receipts through overflow" `Quick
            test_ui_bus_preserves_ordered_receipts
      ; Alcotest.test_case "ui_bus_concurrent_no_lost_wakeup" `Quick
            test_ui_bus_concurrent_no_lost_wakeup
      ; Alcotest.test_case "sse_hub_diff_and_http_409" `Quick
            test_sse_hub_and_http_client
      ; Alcotest.test_case "timeout_diagnostics_and_sanitization" `Quick
            test_timeout_diagnostics_and_sanitization
      ; Alcotest.test_case "conditional GET revalidates the stored response" `Quick test_revalidated_get
      ; Alcotest.test_case "get_raw ETag 304, gzip decode, mutation & scope isolation" `Quick
            test_get_raw_etag_and_gzip
      ; Alcotest.test_case "io_domain_isolation_and_shutdown" `Quick
            test_io_domain_isolation_and_shutdown
      ; Alcotest.test_case "worker_pool_and_voice_runner" `Quick
            test_worker_and_voice_runner
      ] )
  ]
