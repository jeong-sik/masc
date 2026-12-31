open Masc_tui_core
open Masc_tui_net
open Masc_tui_store
open Masc_tui_app

let test_server_starting_retry_wakes_idle_app () =
  let seen_ns = 5_000_000_000L in
  let retry_ns = Int64.add seen_ns 1_000_000_000L in
  let probing =
    Model.initial
      ~auth_session:(Rbac.Probing_identity { auth_methods = Rbac.default_auth_methods })
      ()
  in
  let refusal_json =
    `Assoc [ "error", `String "server is starting"; "code", `String "server_booting" ]
  in
  let api_error =
    match Masc_tui_protocol.Wire_common.decode_api_error refusal_json with
    | Ok error -> error
    | Error detail -> Alcotest.fail detail
  in
  let refusal =
    Msg.Http_error
      { status = 503; body = Yojson.Safe.to_string refusal_json; api_error = Some api_error }
  in
  let waiting, _ =
    Update.step ~now:(Clock.Mono.of_ns seen_ns) probing
      (Msg.Http_reply
         { epoch = probing.epoch
         ; reply = Msg.Reply_auth_whoami (Error (Msg.startup_probe_error refusal))
         })
  in
  let tick_at now_ns =
    App.model_tick ~now_ns ~last_voice_tick_ns:0L ~voice_recording:false
  in
  let tick_result = Alcotest.(pair bool (option int64)) in
  Alcotest.check tick_result "startup itself schedules a retry" (false, Some retry_ns)
    (tick_at seen_ns waiting);
  let early = Int64.pred retry_ns in
  let emit, next = tick_at early waiting in
  Alcotest.check tick_result "the retry remains scheduled without its toast"
    (false, Some retry_ns) (emit, next);
  let scheduler =
    Frame_scheduler.create ()
    |> Frame_scheduler.record_rendered ~now_ns:seen_ns ~render_us:0 ~diff_us:0
         ~dirty_cells:0 ~bytes_emitted:0
    |> Frame_scheduler.set_extra_deadline next
  in
  let (Frame_scheduler.Next_deadline_ns wake) =
    Frame_scheduler.next_deadline ~now_ns:early ~output_behind:false scheduler
  in
  Alcotest.(check (option int64)) "idle frame loop wakes at the retry deadline"
    (Some retry_ns) wake;
  Alcotest.check tick_result "the wake emits a tick" (true, None) (tick_at retry_ns waiting);
  let dispatched, commands =
    Update.step ~now:(Clock.Mono.of_ns retry_ns) waiting (Msg.Tick { wall_unix = 1.0 })
  in
  let health_requests =
    List.filter_map
      (function Cmd.Http_get { epoch; req = Cmd.Get_health } -> Some epoch | _ -> None)
      commands
  in
  Alcotest.(check bool) "one health retry uses the current epoch" true
    (List.equal Epoch.equal health_requests [ waiting.epoch ]);
  Alcotest.check tick_result "the consumed retry leaves the loop idle" (false, None)
    (tick_at retry_ns dispatched);
  Alcotest.check tick_result "another session does not inherit the old deadline" (false, None)
    (tick_at early { waiting with auth_session = Rbac.admin_session })

let test_app_ctrl_c_and_voice_tick_gate () =
  (* P1-3: Kitty CSI u Ctrl+C (\x1b[99;5u) is recognized as Ctrl+C. *)
  let dec = Masc_tui_term.Input_decoder.create () in
  let events = Masc_tui_term.Input_decoder.feed_string dec "\x1b[99;5u" in
  let saw_ctrl_c =
    List.exists
      (function
        | Masc_tui_term.Input_decoder.Key kev -> App.is_ctrl_c kev
        | Masc_tui_term.Input_decoder.Paste _
        | Masc_tui_term.Input_decoder.Mouse _
        | Masc_tui_term.Input_decoder.Reply _
        | Masc_tui_term.Input_decoder.Focus_in
        | Masc_tui_term.Input_decoder.Focus_out
        | Masc_tui_term.Input_decoder.Unknown_escape
        | Masc_tui_term.Input_decoder.Invalid_utf8 ->
            false)
      events
  in
  Alcotest.(check bool) "Kitty CSI u Ctrl+C detected" true saw_ctrl_c;
  Alcotest.(check bool) "plain c is not Ctrl+C" false
    (App.is_ctrl_c
       {
         key = Masc_tui_term.Input_decoder.Char "c";
         mods = Masc_tui_term.Input_decoder.no_mods;
       });
  Alcotest.(check bool) "Ctrl+Shift+C is not Ctrl+C" false
    (App.is_ctrl_c
       {
         key = Masc_tui_term.Input_decoder.Char "c";
         mods = { ctrl = true; alt = false; shift = true };
       });

  (* P1-5: Voice recording ticks strictly at 100ms cadence; idle stays 0 Hz. *)
  let t0 = 1_000_000_000L in
  let emit_idle, dl_idle =
    App.should_emit_tick ~server_read_deadline_ns:None ~now_ns:t0
      ~last_voice_tick_ns:0L ~toast_expires_ns:None ~arm_expires_ns:None
      ~voice_recording:false
  in
  Alcotest.(check bool) "idle emits no tick" false emit_idle;
  Alcotest.(check (option int64)) "idle has no deadline (0 Hz)" None dl_idle;
  let t_33ms = Int64.add t0 33_333_333L in
  let emit_33, dl_33 =
    App.should_emit_tick ~server_read_deadline_ns:None ~now_ns:t_33ms
      ~last_voice_tick_ns:t0 ~toast_expires_ns:None ~arm_expires_ns:None
      ~voice_recording:true
  in
  Alcotest.(check bool) "no voice tick at +33ms" false emit_33;
  Alcotest.(check (option int64)) "next voice deadline at +100ms"
    (Some (Int64.add t0 App.voice_tick_interval_ns))
    dl_33;
  let t_100ms = Int64.add t0 App.voice_tick_interval_ns in
  let emit_100, dl_100 =
    App.should_emit_tick ~server_read_deadline_ns:None ~now_ns:t_100ms
      ~last_voice_tick_ns:t0 ~toast_expires_ns:None ~arm_expires_ns:None
      ~voice_recording:true
  in
  Alcotest.(check bool) "voice tick fires at +100ms" true emit_100;
  Alcotest.(check (option int64)) "subsequent deadline at +200ms"
    (Some (Int64.add t_100ms App.voice_tick_interval_ns))
    dl_100;

  (* Keeper stop & quit arm expiry deadlines wake promptly even if toast replaced *)
  let m_unarmed = Model.initial ~auth_session:Rbac.admin_session () in
  Alcotest.(check (option int64)) "unarmed model has no arm deadline" None
    (App.armed_expiry_deadline_ns m_unarmed);
  let arm_at = Clock.Mono.of_ns t0 in
  let m_stop_armed =
    { m_unarmed with keeper_stop_armed = Some ("alpha", arm_at) }
  in
  let expected_stop_dl =
    Clock.Mono.to_ns
      (Clock.Mono.after_s arm_at Armed_actions.keeper_stop_arm_window_s)
  in
  Alcotest.(check (option int64)) "armed [D] schedules exact +2.5s deadline"
    (Some expected_stop_dl)
    (App.armed_expiry_deadline_ns m_stop_armed);
  let longer_toast = Int64.add t0 7_000_000_000L in
  let emit_arm_before, dl_arm_before =
    App.should_emit_tick ~server_read_deadline_ns:None ~now_ns:t_100ms
      ~last_voice_tick_ns:0L ~toast_expires_ns:(Some longer_toast)
      ~arm_expires_ns:(Some expected_stop_dl) ~voice_recording:false
  in
  Alcotest.(check bool) "no tick before arm deadline" false emit_arm_before;
  Alcotest.(check (option int64))
    "arm deadline wins over later 7s toast deadline" (Some expected_stop_dl)
    dl_arm_before;
  let emit_arm_at, dl_arm_at =
    App.should_emit_tick ~server_read_deadline_ns:None ~now_ns:expected_stop_dl
      ~last_voice_tick_ns:0L ~toast_expires_ns:(Some longer_toast)
      ~arm_expires_ns:(Some expected_stop_dl) ~voice_recording:false
  in
  Alcotest.(check bool) "tick fires at exact arm deadline" true emit_arm_at;
  Alcotest.(check (option int64)) "remaining deadline falls back to toast"
    (Some longer_toast) dl_arm_at;

  (* R2-P1-2: 1-minute wall-clock boundary scheduler preserves 0 Hz idle sleep *)
  let wall_sec12 = 1_795_252_092.0 in
  let cur_min = App.clock_minute_of_unix wall_sec12 in
  Alcotest.(check int64) "clock_minute_of_unix exact floor division"
    29_920_868L cur_min;
  let fire_same, min_same, dl_same =
    App.next_minute_tick ~now_ns:t0 ~wall_unix:wall_sec12 ~last_minute:cur_min
  in
  Alcotest.(check bool) "same minute emits no tick (0 Hz)" false fire_same;
  Alcotest.(check int64) "same minute keeps cur_min" cur_min min_same;
  let wait_same_ns = Int64.sub dl_same t0 in
  Alcotest.(check bool) "same minute sleeps ~48s until next :00 boundary" true
    (wait_same_ns >= 47_000_000_000L && wait_same_ns <= 49_000_000_000L);
  let wall_next_min = 1_795_252_140.1 in
  let fire_cross, min_cross, dl_cross =
    App.next_minute_tick ~now_ns:t0 ~wall_unix:wall_next_min
      ~last_minute:cur_min
  in
  Alcotest.(check bool) "crossing minute boundary fires wall-clock tick" true
    fire_cross;
  Alcotest.(check int64) "minute advances by 1" (Int64.succ cur_min) min_cross;
  let wait_cross_ns = Int64.sub dl_cross t0 in
  Alcotest.(check bool) "post-cross deadline sleeps ~60s until following :00" true
    (wait_cross_ns >= 59_000_000_000L && wait_cross_ns <= 61_000_000_000L)

let test_exit_line_fd_and_local_tz_offset () =
  let safe_close fd =
    match Unix.close fd with () -> () | exception Unix.Unix_error _ -> ()
  in
  let rd, wr = Unix.pipe () in
  Fun.protect
    ~finally:(fun () ->
      safe_close rd;
      safe_close wr)
    (fun () ->
      Unix.set_nonblock wr;
      App.write_exit_line_fd wr Exit_reason.Quit_key;
      safe_close wr;
      let buf = Bytes.create 128 in
      let n = Unix.read rd buf 0 (Bytes.length buf) in
      let got = Bytes.sub_string buf 0 n in
      Alcotest.(check string) "exit line written to caller stderr fd"
        "[masc-tui] exit: normal (quit key)\n" got);
  (* Broken pipe (closed reader) MUST NOT raise or terminate via SIGPIPE *)
  let rd_closed, wr_broken = Unix.pipe () in
  Fun.protect
    ~finally:(fun () ->
      safe_close rd_closed;
      safe_close wr_broken)
    (fun () ->
      safe_close rd_closed;
      App.write_exit_line_fd wr_broken Exit_reason.Quit_key);
  (* The planning read says which of its two calls failed. *)
  let sample_goal : Masc_tui_protocol.Wire_goals.goal =
    {
      id = "g-1";
      node_id = "node-g-1";
      title = "Goal";
      phase = Masc_tui_protocol.Wire_goals.Executing;
      priority = 1;
      due_date = None;
      measure = "3 stack";
      procedure = "test";
      criterion_revision = Some "r1";
      measurement = Masc_tui_protocol.Wire_goals.Measurement_not_recorded;
      criterion_verdict = Masc_tui_protocol.Wire_goals.Criterion_valid;
      last_review_note = None;
      last_review_at = None;
      proof = Masc_tui_protocol.Wire_goals.Proof_idle;
      created_at = None;
      updated_at = None;
    }
  in
  let mismatch_err =
    Msg.Workspace_mismatch
      {
        expected_instance = Some "srv-a";
        observed_instance = Some "srv-b";
        observed_workspace_sha256 = None;
        message = "changed";
      }
  in
  (match
     Planning_reads.fetch_planning_with_tasks
       ~fetch_goals:(fun () -> Ok [ sample_goal ])
       ~fetch_tasks:(fun () -> Error mismatch_err)
   with
  | Error (Msg.Planning_tasks_failed
             (Msg.Workspace_mismatch { observed_instance = Some "srv-b"; _ })) -> ()
  | Ok _ | Error _ ->
      Alcotest.fail "expected Workspace_mismatch propagated from execution tasks");
  (match
     Planning_reads.fetch_planning_with_tasks
       ~fetch_goals:(fun () -> Ok [ sample_goal ])
       ~fetch_tasks:(fun () -> Error (Msg.Decode_error "drift"))
   with
  | Error (Msg.Planning_tasks_failed (Msg.Decode_error "drift")) -> ()
  | Ok _ | Error _ ->
      Alcotest.fail "expected Decode_error propagated from execution tasks");
  let task_1 : Masc_tui_protocol.Wire_tasks.task =
    {
      id = "t-1";
      title = "Task 1";
      description = None;
      priority = 1;
      status = Masc_tui_protocol.Wire_tasks.Todo;
      goal_link = Masc_tui_protocol.Wire_tasks.Linked "g-1";
      contract = None;
      created_at = None;
      updated_at = None;
      unanswered_rejection = None;
    }
  in
  let linked_counts : Masc_tui_protocol.Wire_tasks.linked_counts =
    Ok (Masc_tui_protocol.Wire_tasks.String_map.singleton "g-1"
          { Masc_tui_protocol.Wire_tasks.total = 7; done_count = 6 })
  in
  (match
     Planning_reads.fetch_planning_with_tasks
       ~fetch_goals:(fun () -> Ok [ sample_goal ])
       ~fetch_tasks:(fun () -> Ok { Masc_tui_protocol.Wire_tasks.tasks = [ task_1 ]; linked_counts })
   with
  | Ok snap ->
      Alcotest.(check int) "the Goals of the first read" 1 (List.length snap.goals);
      Alcotest.(check int) "the Tasks of the second" 1 (List.length snap.tasks);
      Alcotest.(check bool) "the counts are the server's, not the number of rows" true
        (match snap.linked_counts with
         | Ok counts ->
             (match Masc_tui_protocol.Wire_tasks.String_map.find_opt "g-1" counts with
              | Some { total; done_count } -> total = 7 && done_count = 6
              | None -> false)
         | Error _ -> false)
  | Error _ -> Alcotest.fail "expected a planning snapshot");
  let fetch_tasks_called = ref false in
  (match
     Planning_reads.fetch_planning_with_tasks
       ~fetch_goals:(fun () -> Error (Msg.Decode_error "drift"))
       ~fetch_tasks:(fun () ->
         fetch_tasks_called := true;
         Ok { Masc_tui_protocol.Wire_tasks.tasks = []; linked_counts })
   with
  | Error (Msg.Planning_goals_failed (Msg.Decode_error "drift")) ->
      Alcotest.(check bool) "no Tasks call follows a failed Goals read" false
        !fetch_tasks_called
  | Ok _ | Error _ -> Alcotest.fail "expected the Goals failure");
  let tz = App.local_tz_offset_sec ~at:1795208760.0 () in
  Alcotest.(check bool) "tz_offset_sec within valid UTC range [-12h..+14h]" true
    (tz >= -43200 && tz <= 50400);
  Alcotest.(check int) "tz_offset_sec is whole minutes" 0 (tz mod 60)

let test_p2_voice_runner_ffmpeg_and_mouse_capture () =
  (* 1. Recorder resolution order: rec -> sox -> ffmpeg *)
  let find_only target name =
    if String.equal name target then Some ("/usr/local/bin/" ^ name) else None
  in
  (match Voice_runner.resolve_recorder_from ~find:(find_only "ffmpeg") with
  | Some (Voice_runner.Recorder_ffmpeg, "/usr/local/bin/ffmpeg") -> ()
  | _ -> Alcotest.fail "expected ffmpeg fallback when rec/sox absent");
  (match Voice_runner.resolve_recorder_from ~find:(find_only "rec") with
  | Some (Voice_runner.Recorder_rec, "/usr/local/bin/rec") -> ()
  | _ -> Alcotest.fail "expected rec when present");
  (match Voice_runner.resolve_recorder_from ~find:(fun _ -> None) with
  | None -> ()
  | Some _ -> Alcotest.fail "expected None when no recorder on PATH");

  (* 2. ffmpeg recording command args match avfoundation 16kHz mono wav *)
  let argv_default =
    Voice_runner.build_record_argv ~kind:Voice_runner.Recorder_ffmpeg
      ~bin_path:"/opt/homebrew/bin/ffmpeg" ~device:None ~out_path:"/tmp/ptt.wav"
  in
  Alcotest.(check (array string)) "ffmpeg default avfoundation argv"
    [|
      "/opt/homebrew/bin/ffmpeg";
      "-y";
      "-loglevel";
      "error";
      "-f";
      "avfoundation";
      "-i";
      ":default";
      "-ar";
      "16000";
      "-ac";
      "1";
      "-f";
      "wav";
      "/tmp/ptt.wav";
    |]
    argv_default;
  let argv_dev =
    Voice_runner.build_record_argv ~kind:Voice_runner.Recorder_ffmpeg
      ~bin_path:"/opt/homebrew/bin/ffmpeg" ~device:(Some ":1")
      ~out_path:"/tmp/ptt2.wav"
  in
  Alcotest.(check string) "ffmpeg honors explicit device" ":1" argv_dev.(7);

  (* 3. P1-13 / P2-7d: Mouse capture OFF by default for native drag-select,
     ON adds ?1002h drag tracking for app-internal drag-select, guarded [m]. *)
  Alcotest.(check bool) "mouse capture defaults OFF for native drag-select" false
    App.default_mouse_capture;
  Alcotest.(check string) "mouse ON enables ?1000h?1002h?1006h drag-select"
    "\x1b[?1000h\x1b[?1002h\x1b[?1006h" (App.mouse_capture_seq true);
  Alcotest.(check string) "mouse OFF disables ?1000l?1002l?1006l"
    "\x1b[?1000l\x1b[?1002l\x1b[?1006l" (App.mouse_capture_seq false);
  let bare_m : Masc_tui_term.Input_decoder.key_event =
    {
      key = Masc_tui_term.Input_decoder.Char "m";
      mods = Masc_tui_term.Input_decoder.no_mods;
    }
  in
  let m_norm = Masc_tui_store.Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  Alcotest.(check bool) "[m] toggles mouse on normal unfocused view" true
    (App.should_toggle_mouse_capture m_norm bare_m);
  let m_tiny = Masc_tui_store.Model.initial ~auth_session:Rbac.admin_session ~cols:30 ~rows:10 () in
  Alcotest.(check bool) "[m] blocked on too-small viewport" false
    (App.should_toggle_mouse_capture m_tiny bare_m);
  let m_ov =
    {
      m_norm with
      nav = { m_norm.nav with overlay = Some Masc_tui_core.Nav.Palette };
    }
  in
  Alcotest.(check bool) "[m] blocked while overlay active" false
    (App.should_toggle_mouse_capture m_ov bare_m);
  let m_comp =
    {
      m_norm with
      drafts = Masc_tui_store.Drafts.set_focus true m_norm.drafts;
    }
  in
  Alcotest.(check bool) "[m] blocked while composer focused" false
    (App.should_toggle_mouse_capture m_comp bare_m);

  (* Korean 2-bulsik IME replay for bare 'm' ('ㅡ' U+3161 and NFD U+1173). *)
  let dec_ime = Masc_tui_term.Input_decoder.create () in
  let bare_eu =
    match Masc_tui_term.Input_decoder.feed_string dec_ime "ㅡ" with
    | [ Masc_tui_term.Input_decoder.Key kev ] -> kev
    | _ -> Alcotest.fail "expected single Key event for Korean ㅡ"
  in
  let bare_eu_nfd : Masc_tui_term.Input_decoder.key_event =
    {
      key = Masc_tui_term.Input_decoder.Char "\xe1\x85\xb3";
      mods = Masc_tui_term.Input_decoder.no_mods;
    }
  in
  let shift_eu : Masc_tui_term.Input_decoder.key_event =
    {
      key = Masc_tui_term.Input_decoder.Char "ㅡ";
      mods = { ctrl = false; alt = false; shift = true };
    }
  in
  let syllable_meu : Masc_tui_term.Input_decoder.key_event =
    {
      key = Masc_tui_term.Input_decoder.Char "므";
      mods = Masc_tui_term.Input_decoder.no_mods;
    }
  in
  let jamo_giyeok : Masc_tui_term.Input_decoder.key_event =
    {
      key = Masc_tui_term.Input_decoder.Char "ㄱ";
      mods = Masc_tui_term.Input_decoder.no_mods;
    }
  in
  let m_filter =
    { m_norm with nav = { m_norm.nav with filter_focused = true } }
  in
  let m_settings =
    {
      m_norm with
      nav = { m_norm.nav with overlay = Some (Masc_tui_core.Nav.Settings Masc_tui_core.Nav.Settings_general_ui) };
    }
  in
  let m_inline =
    {
      m_norm with
      nav = { m_norm.nav with overlay = Some (Masc_tui_core.Nav.Inline_action Masc_tui_core.Nav.Btw_query) };
    }
  in
  Alcotest.(check bool) "[ㅡ] toggles mouse on normal unfocused view" true
    (App.should_toggle_mouse_capture m_norm bare_eu);
  Alcotest.(check bool) "[U+1173] NFD toggles mouse on normal unfocused view" true
    (App.should_toggle_mouse_capture m_norm bare_eu_nfd);
  Alcotest.(check bool) "[Shift+ㅡ] does not toggle mouse" false
    (App.should_toggle_mouse_capture m_norm shift_eu);
  Alcotest.(check bool) "composed [므] does not toggle mouse" false
    (App.should_toggle_mouse_capture m_norm syllable_meu);
  Alcotest.(check bool) "unrelated [ㄱ] does not toggle mouse" false
    (App.should_toggle_mouse_capture m_norm jamo_giyeok);
  Alcotest.(check bool) "[ㅡ] blocked on too-small viewport" false
    (App.should_toggle_mouse_capture m_tiny bare_eu);
  Alcotest.(check bool) "[ㅡ] blocked while Palette overlay active" false
    (App.should_toggle_mouse_capture m_ov bare_eu);
  Alcotest.(check bool) "[ㅡ] blocked while Settings overlay active" false
    (App.should_toggle_mouse_capture m_settings bare_eu);
  Alcotest.(check bool) "[ㅡ] blocked while Inline_action overlay active" false
    (App.should_toggle_mouse_capture m_inline bare_eu);
  Alcotest.(check bool) "[ㅡ] blocked while composer focused" false
    (App.should_toggle_mouse_capture m_comp bare_eu);
  Alcotest.(check bool) "[ㅡ] blocked while filter focused" false
    (App.should_toggle_mouse_capture m_filter bare_eu);

  (* Layer 1 #9: Micro, sidebar focus, Knowledge>Memory, and Korean jamo in Keeper_chat *)
  let m_micro = Masc_tui_store.Model.initial ~auth_session:Rbac.admin_session ~cols:60 ~rows:20 () in
  Alcotest.(check bool) "[m] blocked on Micro viewport" false
    (App.should_toggle_mouse_capture m_micro bare_m);
  let m_sidebar =
    { m_norm with nav = { m_norm.nav with sidebar_focused = true } }
  in
  Alcotest.(check bool) "[m] blocked while sidebar focused" false
    (App.should_toggle_mouse_capture m_sidebar bare_m);
  let m_know_mem =
    {
      m_norm with
      nav = { m_norm.nav with workspace = Masc_tui_core.Nav.Knowledge };
      knowledge =
        Masc_tui_store.Knowledge_store.set_tab Masc_tui_core.Nav.Knowledge_memory
          m_norm.knowledge;
    }
  in
  Alcotest.(check bool) "[m] yielded to Toggle_memory_scope on Knowledge > Memory"
    false (App.should_toggle_mouse_capture m_know_mem bare_m);
  Alcotest.(check bool) "[ㅡ] yielded on Knowledge > Memory" false
    (App.should_toggle_mouse_capture m_know_mem bare_eu);
  let m_chat_dive =
    {
      m_norm with
      fleet =
        m_norm.fleet
        |> Masc_tui_store.Fleet_roster.select_keeper "alpha"
        |> Masc_tui_store.Fleet_roster.set_keeper_dive_tab
             Masc_tui_core.Nav.Keeper_chat;
      nav =
        {
          m_norm.nav with
          workspace = Masc_tui_core.Nav.Keepers;
          zoomed = true;
        };
    }
  in
  Alcotest.(check bool) "ASCII [m] still toggles mouse in unfocused Keeper_chat dive"
    true (App.should_toggle_mouse_capture m_chat_dive bare_m);
  Alcotest.(check bool) "Korean [ㅡ] yields to Pillar 3 auto-focus in Keeper_chat dive"
    false (App.should_toggle_mouse_capture m_chat_dive bare_eu);
  Alcotest.(check bool) "Korean NFD [U+1173] yields in Keeper_chat dive"
    false (App.should_toggle_mouse_capture m_chat_dive bare_eu_nfd)

let suites =
  [ ( "app"
    , [ Alcotest.test_case "server starting retry wakes the idle app"
            `Quick test_server_starting_retry_wakes_idle_app
      ; Alcotest.test_case "Kitty Ctrl+C detection & 100ms voice tick gating"
            `Quick test_app_ctrl_c_and_voice_tick_gate
      ; Alcotest.test_case "caller stderr exit line & local tz offset" `Quick
            test_exit_line_fd_and_local_tz_offset
      ; Alcotest.test_case "P2-1 Voice_runner ffmpeg avfoundation argv & mouse capture toggle"
            `Quick test_p2_voice_runner_ffmpeg_and_mouse_capture
      ] )
  ]
