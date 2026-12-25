open Masc_tui_core
open Masc_tui_net
open Masc_tui_store
open Masc_tui_app

let contains_substring ~needle haystack =
  let n_len = String.length needle in
  let h_len = String.length haystack in
  if n_len = 0 then true
  else if n_len > h_len then false
  else
    let limit = h_len - n_len in
    let rec scan i =
      if i > limit then false
      else if String.equal (String.sub haystack i n_len) needle then true
      else scan (i + 1)
    in
    scan 0

(* -------------------------------------------------------------------------- *)
(* 1. Cli_args                                                                *)
(* -------------------------------------------------------------------------- *)

let empty_env _ = None

let test_cli_info_flags () =
  (match
     Cli_args.parse ~version:"1.2.3" ~build_commit:(Some "deadbeef1234")
       ~env:empty_env ~cwd:"/tmp/ws" [ "--version" ]
   with
  | Cli_args.Info (Cli_args.Print_version v) ->
      Alcotest.(check string) "version with embedded commit"
        "1.2.3 (deadbeef)" v
  | Cli_args.Run _ | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected Print_version");
  (match
     Cli_args.parse ~version:"1.2.3" ~build_commit:(Some "abc")
       ~env:empty_env ~cwd:"/tmp/ws" [ "--version" ]
   with
  | Cli_args.Info (Cli_args.Print_version v) ->
      Alcotest.(check string) "version with short commit" "1.2.3 (abc)" v
  | Cli_args.Run _ | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected Print_version for short commit");
  (match
     Cli_args.parse ~version:"1.2.3" ~build_commit:None ~env:empty_env
       ~cwd:"/tmp/ws" [ "--version" ]
   with
  | Cli_args.Info (Cli_args.Print_version v) ->
      Alcotest.(check string) "bare version without commit" "1.2.3" v
  | Cli_args.Run _ | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected bare Print_version when build_commit = None");
  (match
     Cli_args.parse ~version:"1.2.3" ~build_commit:(Some "   ") ~env:empty_env
       ~cwd:"/tmp/ws" [ "--version" ]
   with
  | Cli_args.Info (Cli_args.Print_version v) ->
      Alcotest.(check string) "bare version on blank commit" "1.2.3" v
  | Cli_args.Run _ | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected bare Print_version when build_commit is blank");
  (match
     Cli_args.parse ~version:"1.2.3"
       ~build_commit:(Some "0123456789abcdef0123456789abcdef01234567")
       ~env:empty_env ~cwd:"/tmp/ws" [ "--build-commit" ]
   with
  | Cli_args.Info (Cli_args.Print_build_commit (Some sha)) ->
      Alcotest.(check string) "commit sha"
        "0123456789abcdef0123456789abcdef01234567" sha
  | Cli_args.Run _ | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected Print_build_commit");
  List.iter
    (fun flag ->
      match Cli_args.parse ~env:empty_env ~cwd:"/tmp/ws" [ flag ] with
      | Cli_args.Info (Cli_args.Print_help text) ->
          List.iter
            (fun required ->
              Alcotest.(check bool)
                ("help contains " ^ required)
                true
                (contains_substring ~needle:required text))
            [
              "--port";
              "--base-path";
              "--url";
              "--theme";
              "--themes-dir";
              "muted_graphite";
              "solarized_dark";
              "catppuccin_mocha";
              "--lang";
              "--no-auto-start";
              "--version";
              "--build-commit";
            ]
      | Cli_args.Run _ | Cli_args.Info _ | Cli_args.Parse_error _ ->
          Alcotest.fail ("expected Print_help for " ^ flag))
    [ "--help"; "-h" ]

(* A configured cwd beats any recorded default inherited by this test. *)
let test_cli_workspace_ignores_the_environment () =
  let env = function
    | "HOME" | "MASC_HOST" | "MASC_HTTP_PORT" -> None
    | _ -> Some "/decoy/from-the-environment"
  in
  let cwd = Filename.temp_dir "tui-session-" "" |> Unix.realpath in
  let state = Filename.concat cwd ".masc" in
  let config = Filename.concat state "config" in
  Unix.mkdir state 0o700;
  Unix.mkdir config 0o700;
  let connection = Filename.concat config "connection.toml" in
  Out_channel.with_open_bin connection (fun oc ->
      output_string oc "[server]\nhttp_port = 9000\n");
  Fun.protect
    ~finally:(fun () ->
      Sys.remove connection; Unix.rmdir config; Unix.rmdir state; Unix.rmdir cwd)
    (fun () ->
       match Cli_args.parse ~env ~cwd [] with
       | Cli_args.Run cfg ->
         Alcotest.(check string) "the current workspace names the session" cwd cfg.base_path;
         Alcotest.(check int) "the port saved for the workspace" 9000 cfg.port;
         Alcotest.(check string) "workspace" (Filename.basename cwd) cfg.workspace
       | Cli_args.Info _ | Cli_args.Parse_error _ ->
         Alcotest.fail "expected valid Run config")

let test_cli_named_workspace_root () =
  let cwd = Unix.realpath (Filename.get_temp_dir_name ()) in
  match Cli_args.parse ~env:empty_env ~cwd [ "--base-path"; "./.masc" ] with
  | Cli_args.Run cfg ->
      Alcotest.(check string) "workspace root above .masc" cwd cfg.base_path;
      Alcotest.(check bool) "named workspace" true cfg.base_path_explicit
  | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected valid Run config"

let test_cli_flags_and_urls () =
  let env = function
    | "HOME" -> Some "/tmp/fake-home"
    | _ -> None
  in
  (match
     Cli_args.parse ~env ~cwd:"/tmp/cwd"
       [
         "--port";
         "9123";
         "--base-path";
         "~/my-workspace";
         "--theme";
         "arcade";
         "--lang";
         "en";
         "--no-auto-start";
       ]
   with
  | Cli_args.Run cfg ->
      Alcotest.(check string) "scheme" "http" cfg.scheme;
      Alcotest.(check string) "host" "127.0.0.1" cfg.host;
      Alcotest.(check int) "port" 9123 cfg.port;
      Alcotest.(check string) "base_path" "/tmp/fake-home/my-workspace"
        cfg.base_path;
      Alcotest.(check string) "workspace" "my-workspace" cfg.workspace;
      Alcotest.(check bool) "theme" true
        (Theme.equal_preset cfg.theme Theme.Arcade_hi);
      Alcotest.(check bool) "lang" true (Say.equal_lang cfg.lang Say.Lang_en);
      Alcotest.(check bool) "theme_explicit set" true cfg.theme_explicit;
      Alcotest.(check bool) "lang_explicit set" true cfg.lang_explicit;
      Alcotest.(check bool) "auto_start disabled" false cfg.auto_start
  | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected valid Run config");
  (match
     Cli_args.parse ~env:empty_env ~cwd:"/tmp/cwd"
       [ "--url=https://masc.example.internal:8443"; "--theme=paper"; "--lang=ko" ]
   with
  | Cli_args.Run cfg ->
      Alcotest.(check string) "https scheme" "https" cfg.scheme;
      Alcotest.(check string) "url host" "masc.example.internal" cfg.host;
      Alcotest.(check int) "url port" 8443 cfg.port;
      Alcotest.(check bool) "paper theme" true
        (Theme.equal_preset cfg.theme Theme.Paper_light);
      Alcotest.(check bool) "ko lang" true (Say.equal_lang cfg.lang Say.Lang_ko);
      Alcotest.(check bool) "auto_start default true" true cfg.auto_start
  | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected valid URL Run config");
  List.iter
    (fun preset ->
      let name = Theme.preset_name preset in
      match Cli_args.parse ~env:empty_env ~cwd:"/tmp/cwd" [ "--theme"; name ] with
      | Cli_args.Run cfg ->
          Alcotest.(check bool) ("--theme " ^ name) true
            (Theme.equal_preset cfg.theme preset);
          Alcotest.(check bool) ("--theme " ^ name ^ " sets theme_explicit") true
            cfg.theme_explicit
      | Cli_args.Info _ | Cli_args.Parse_error _ ->
          Alcotest.fail ("expected valid Run config for --theme " ^ name))
    Theme.all_presets;
  (match
     Cli_args.parse ~env:empty_env ~cwd:"/tmp/cwd"
       [ "--url"; "https://masc.example.internal" ]
   with
  | Cli_args.Run cfg ->
      Alcotest.(check int) "https default port" 443 cfg.port;
      Alcotest.(check bool) "theme_explicit false when omitted" false
        cfg.theme_explicit;
      Alcotest.(check bool) "lang_explicit false when omitted" false
        cfg.lang_explicit
  | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected https default port 443")

let test_cli_rejects_invalid_inputs () =
  let bad_cases =
    [
      [ "--port"; "0" ];
      [ "--port"; "-5" ];
      [ "--port"; "65536" ];
      [ "--port"; "not-a-number" ];
      [ "--port" ];
      [ "--theme"; "neon-cyber" ];
      [ "--lang"; "fr" ];
      [ "--url"; "ftp://127.0.0.1:8935" ];
      [ "--url"; "http://127.0.0.1:8935/extra/path" ];
      [ "--unknown-flag" ];
    ]
  in
  List.iter
    (fun argv ->
      match Cli_args.parse ~env:empty_env ~cwd:"/tmp/cwd" argv with
      | Cli_args.Parse_error _ -> ()
      | Cli_args.Run _ | Cli_args.Info _ ->
          Alcotest.fail
            ("expected Parse_error for: " ^ String.concat " " argv))
    bad_cases

let test_cli_non_tty_detection () =
  (match
     Cli_args.check_tty_pure ~stdin_is_tty:false ~stdout_is_tty:true
       ~term_env:(Some "xterm-256color")
   with
  | Cli_args.Non_tty { exit_code; reason } ->
      Alcotest.(check int) "non-tty stdin exit 2" 2 exit_code;
      Alcotest.(check bool) "non-empty reason" true (String.length reason > 0)
  | Cli_args.Tty_ok -> Alcotest.fail "expected Non_tty for non-tty stdin");
  (match
     Cli_args.check_tty_pure ~stdin_is_tty:true ~stdout_is_tty:false
       ~term_env:(Some "xterm-256color")
   with
  | Cli_args.Non_tty { exit_code; _ } ->
      Alcotest.(check int) "non-tty stdout exit 2" 2 exit_code
  | Cli_args.Tty_ok -> Alcotest.fail "expected Non_tty for non-tty stdout");
  (match
     Cli_args.check_tty_pure ~stdin_is_tty:true ~stdout_is_tty:true
       ~term_env:(Some "dumb")
   with
  | Cli_args.Non_tty { exit_code; _ } ->
      Alcotest.(check int) "TERM=dumb exit 2" 2 exit_code
  | Cli_args.Tty_ok -> Alcotest.fail "expected Non_tty for TERM=dumb");
  match
    Cli_args.check_tty_pure ~stdin_is_tty:true ~stdout_is_tty:true
      ~term_env:(Some "xterm-256color")
  with
  | Cli_args.Tty_ok -> ()
  | Cli_args.Non_tty _ -> Alcotest.fail "expected Tty_ok for interactive TTY"

(* -------------------------------------------------------------------------- *)
(* 2. Frame_scheduler                                                         *)
(* -------------------------------------------------------------------------- *)

let test_scheduler_60fps_burst_and_0hz_idle () =
  let t0 = 1_000_000_000L in
  let s0 = Frame_scheduler.create () in
  (* First frame renders immediately. *)
  (match Frame_scheduler.decide ~now_ns:t0 ~output_behind:false s0 with
  | Frame_scheduler.Render_now -> ()
  | Frame_scheduler.Skip_backpressure _
  | Frame_scheduler.Wait_until _
  | Frame_scheduler.Sleep_idle ->
      Alcotest.fail "expected Render_now for initial frame");
  let s1 =
    Frame_scheduler.record_rendered ~now_ns:t0 ~render_us:800 ~diff_us:150
      ~dirty_cells:42 ~bytes_emitted:512 s0
  in
  (* Clean + no extra deadline => 0 Hz pure sleep (Next_deadline_ns None). *)
  Alcotest.(check bool) "clean after render" false (Frame_scheduler.is_dirty s1);
  (match Frame_scheduler.decide ~now_ns:t0 ~output_behind:false s1 with
  | Frame_scheduler.Sleep_idle -> ()
  | Frame_scheduler.Render_now
  | Frame_scheduler.Skip_backpressure _
  | Frame_scheduler.Wait_until _ ->
      Alcotest.fail "expected Sleep_idle when clean");
  (match Frame_scheduler.next_deadline ~now_ns:t0 ~output_behind:false s1 with
  | Frame_scheduler.Next_deadline_ns None -> ()
  | Frame_scheduler.Next_deadline_ns (Some _) ->
      Alcotest.fail "expected Next_deadline_ns None for 0 Hz pure sleep");

  (* Mark dirty with interactive 60 FPS pace immediately after t0. *)
  let s2 =
    Frame_scheduler.mark_dirty ~pace:Frame_scheduler.Pace_interactive s1
    |> Frame_scheduler.mark_dirty ~pace:Frame_scheduler.Pace_animation
  in
  (* Interactive pace is preserved over animation within the same burst. *)
  let t_mid = Int64.add t0 5_000_000L in
  (match Frame_scheduler.decide ~now_ns:t_mid ~output_behind:false s2 with
  | Frame_scheduler.Wait_until { deadline_ns } ->
      Alcotest.(check int64) "60 FPS slot"
        (Int64.add t0 Frame_scheduler.frame_interval_60fps_ns)
        deadline_ns
  | Frame_scheduler.Render_now
  | Frame_scheduler.Skip_backpressure _
  | Frame_scheduler.Sleep_idle ->
      Alcotest.fail "expected Wait_until for 60 FPS burst");
  let t_due = Int64.add t0 Frame_scheduler.frame_interval_60fps_ns in
  (match Frame_scheduler.decide ~now_ns:t_due ~output_behind:false s2 with
  | Frame_scheduler.Render_now -> ()
  | Frame_scheduler.Skip_backpressure _
  | Frame_scheduler.Wait_until _
  | Frame_scheduler.Sleep_idle ->
      Alcotest.fail "expected Render_now at 16.67ms boundary");
  let s3 =
    Frame_scheduler.record_rendered ~now_ns:t_due ~render_us:1200 ~diff_us:250
      ~dirty_cells:80 ~bytes_emitted:900 s2
  in
  let tel = Frame_scheduler.telemetry s3 in
  Alcotest.(check int) "frames_rendered" 2 tel.frames_rendered;
  Alcotest.(check int) "last_render_us" 1200 tel.last_render_us;
  Alcotest.(check int) "last_diff_us" 250 tel.last_diff_us;
  Alcotest.(check int) "last_dirty_cells" 80 tel.last_dirty_cells;
  Alcotest.(check int) "avg_render_us" 1000 tel.avg_render_us;
  Alcotest.(check int) "avg_diff_us" 200 tel.avg_diff_us;
  Alcotest.(check int) "max_render_us" 1200 tel.max_render_us;
  (* Rolling window eviction keeps exact running average over capacity. *)
  let sw =
    Frame_scheduler.create ~window_capacity:2 ()
    |> Frame_scheduler.record_rendered ~now_ns:1L ~render_us:100 ~diff_us:10
         ~dirty_cells:1 ~bytes_emitted:10
    |> Frame_scheduler.record_rendered ~now_ns:2L ~render_us:200 ~diff_us:20
         ~dirty_cells:1 ~bytes_emitted:10
    |> Frame_scheduler.record_rendered ~now_ns:3L ~render_us:300 ~diff_us:30
         ~dirty_cells:1 ~bytes_emitted:10
    |> Frame_scheduler.record_rendered ~now_ns:4L ~render_us:500 ~diff_us:50
         ~dirty_cells:1 ~bytes_emitted:10
  in
  let tel_w = Frame_scheduler.telemetry sw in
  Alcotest.(check int) "evicted window_samples" 2 tel_w.window_samples;
  Alcotest.(check int) "evicted avg_render_us" 400 tel_w.avg_render_us;
  Alcotest.(check int) "evicted avg_diff_us" 40 tel_w.avg_diff_us;
  Alcotest.(check int) "evicted max_render_us" 500 tel_w.max_render_us

let test_scheduler_backpressure_and_animation () =
  let t0 = 5_000_000_000L in
  let s =
    Frame_scheduler.create ()
    |> Frame_scheduler.record_rendered ~now_ns:t0 ~render_us:500 ~diff_us:100
         ~dirty_cells:10 ~bytes_emitted:100
    |> Frame_scheduler.mark_dirty ~pace:Frame_scheduler.Pace_animation
  in
  let t1 = Int64.add t0 20_000_000L in
  (* Animation pace is 33.33ms, so at +20ms we still wait. *)
  (match Frame_scheduler.decide ~now_ns:t1 ~output_behind:false s with
  | Frame_scheduler.Wait_until { deadline_ns } ->
      Alcotest.(check int64) "30 FPS animation slot"
        (Int64.add t0 Frame_scheduler.frame_interval_30fps_ns)
        deadline_ns
  | Frame_scheduler.Render_now
  | Frame_scheduler.Skip_backpressure _
  | Frame_scheduler.Sleep_idle ->
      Alcotest.fail "expected 30 FPS animation wait");

  (* When stdout is backed up, skip frame and keep dirty armed. *)
  let t2 = Int64.add t0 40_000_000L in
  (match Frame_scheduler.decide ~now_ns:t2 ~output_behind:true s with
  | Frame_scheduler.Skip_backpressure { retry_at_ns } ->
      Alcotest.(check int64) "backpressure retry"
        (Int64.add t2 Frame_scheduler.backpressure_retry_ns)
        retry_at_ns
  | Frame_scheduler.Render_now
  | Frame_scheduler.Wait_until _
  | Frame_scheduler.Sleep_idle ->
      Alcotest.fail "expected Skip_backpressure when output_behind=true");
  let s_skipped = Frame_scheduler.record_skipped_backpressure ~now_ns:t2 s in
  Alcotest.(check bool) "still dirty after backpressure skip" true
    (Frame_scheduler.is_dirty s_skipped);
  Alcotest.(check int) "frames_skipped_backpressure" 1
    (Frame_scheduler.telemetry s_skipped).frames_skipped_backpressure

let check_late_task_frame_loss ~now ~input (model, selection, frame) =
  let open Masc_tui_term in
  let presenter = Presenter.create ~cols:3 ~rows:1 ~capabilities:Presenter.default_capabilities in
  let present write = Presenter.present_back presenter ~cursor:Presenter.hidden_cursor ~write in
  let scheduler = ref frame and work_selection = ref selection in
  let drawer_action : Chat_submit.queue_run_next =
    { keeper = "worker"; request_id = "queued"; body = "next"; interrupt_token = None } in
  let presented_run_next = ref (Some (model.Model.epoch, drawer_action)) in
  let output_behind = App.poll_frame_output ~presenter ~work_selection ~presented_run_next ~scheduler in
  let read_fd, write_fd = Unix.pipe ~cloexec:true () in
  let with_stdout fd f =
    let saved = Unix.dup ~cloexec:true Unix.stdout in
    Fun.protect ~finally:(fun () -> Unix.dup2 saved Unix.stdout; Unix.close saved)
      (fun () -> Unix.dup2 fd Unix.stdout; f ()) in
  let drain () = Terminal_out.drain ~within_s:Terminal_out.handoff_limit_s in
  Fun.protect ~finally:(fun () -> Unix.close read_fd; Unix.close write_fd) (fun () ->
    (* Hold the wake until after the key so the queued frame fails during this input batch. *)
    ignore (present Terminal_out.write : Presenter.diff_stats);
    let queued = output_behind () in
    let next, _ = Update.step ~now model input in
    work_selection := App.Work_task_presentation.update ~before:model ~after:next input !work_selection;
    scheduler := App.mark_updated_frame ~before:model ~after:next input !scheduler;
    let input_ready () = App.Work_task_presentation.ready next !work_selection in
    let requested = input_ready () in
    let failed_write = with_stdout read_fd drain in
    let behind = output_behind () in
    Alcotest.(check bool) "the selected Task was pending while the writer held the previous frame"
      true (queued && requested);
    Alcotest.(check bool) "the failed stdout write has left the writer" true
      (failed_write = Terminal_out.Drained && not behind);
    Alcotest.(check bool) "loss invalidates the input and drawer receipts" true
      (not (input_ready ()) && Option.is_none !presented_run_next);
    let open Frame_scheduler in
    let (Next_deadline_ns due) = next_deadline ~input_ready ~now_ns:1L ~output_behind:behind !scheduler in
    Alcotest.(check (option int64)) "loss schedules a normally paced repaint"
      (Some frame_interval_60fps_ns) due;
    let ready = decide ~input_ready ~now_ns:frame_interval_60fps_ns ~output_behind:behind !scheduler in
    Alcotest.(check bool) "the recovery frame is due" true (ready = Render_now);
    let stats, drained = with_stdout write_fd (fun () ->
      let stats = present Terminal_out.write_and_flush in
      stats, drain ()) in
    Alcotest.(check bool) "the repaired output receives a full frame" true
      (stats.full_repaint && stats.bytes_emitted > 0 && drained = Terminal_out.Drained);
    Unix.set_nonblock read_fd;
    let bytes = Bytes.create stats.bytes_emitted in
    Alcotest.(check int) "the complete recovery frame reached the pipe" stats.bytes_emitted
      (Unix.read read_fd bytes 0 (Bytes.length bytes)))

let test_scheduler_work_task_selection () =
  let open Frame_scheduler in
  let open Masc_tui_protocol.Wire_planning in let open Masc_tui_protocol.Wire_tasks in
  let module Selection = App.Work_task_presentation in
  let now = Clock.Mono.of_ns 1L in
  let task id = { id; title = id; description = None; priority = 1; status = Todo;
    goal_link = Unlinked; created_at = None; updated_at = None;
    unanswered_rejection = None } in
  let rows = [task "first"; task "second"] in
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let work = Work_store.apply_planning ~observed_at:(Clock.Mono.of_ns 0L)
      { goals = []; tasks = rows } m.work in
  let first = { m with nav = { m.nav with workspace = Nav.Work; pane_index = 0 };
    work = { work with active_tab = Nav.Work_tasks } } in
  let key k = Msg.Key_event { key = k; mods = Masc_tui_term.Input_decoder.no_mods } in
  let record s = record_rendered ~now_ns:0L ~render_us:0 ~diff_us:0
      ~dirty_cells:1 ~bytes_emitted:8 s in
  let displayed m id = m, Selection.presented m ~task_id:id, record (create ()) in
  let transition (before, selection, frame) msg after =
    after, Selection.update ~before ~after msg selection,
    App.mark_updated_frame ~before ~after msg frame in
  let step ((before, _, _) as state) msg =
    let after, _ = Update.step ~now before msg in
    transition state msg after in
  let check ?(behind = false) label (m, selection, frame) expected =
    let input_ready () = Selection.ready m selection in
    let decided = decide ~input_ready ~now_ns:1L ~output_behind:behind frame in
    let wake = match decided with
      | Render_now -> Some 1L | Skip_backpressure {retry_at_ns} -> Some retry_at_ns
      | Wait_until {deadline_ns} -> Some deadline_ns | Sleep_idle -> None in
    let (Next_deadline_ns sleep) = next_deadline ~input_ready ~now_ns:1L ~output_behind:behind frame in
    Alcotest.(check (option int64)) (label ^ " decision") expected wake;
    Alcotest.(check (option int64)) (label ^ " wake") expected sleep in
  let normal = Some frame_interval_60fps_ns in
  let shown = displayed first (Some "first") in
  let down = key Down and up = key Up in
  check_late_task_frame_loss ~now ~input:down shown;
  let ((second, requested, frame) as moved) = step shown down in
  let unnecessary () = Alcotest.fail "selection inspected for an ordinary due or blocked frame" in
  ignore (decide ~input_ready:unnecessary ~now_ns:frame_interval_60fps_ns ~output_behind:false frame);
  ignore (next_deadline ~input_ready:unnecessary ~now_ns:1L ~output_behind:true frame);
  check "a real key selects a different Task" moved (Some 1L);
  check "input eligibility cannot wake a clean renderer" (second, requested, record frame) None;
  check "an accompanying observation leaves the real selection eligible"
    (second, requested, mark_observation frame) (Some 1L);
  check "an unpresented Work screen has no selection baseline" (step (displayed first None) down) normal;
  check "returning to the displayed Task in the same batch" (step moved up) normal;
  check ~behind:true "a busy writer still skips" moved (Some (Int64.succ backpressure_retry_ns));
  let skipped = second, requested, record_skipped_backpressure ~now_ns:1L frame in
  check "a still-selected Task can present after the writer drains" skipped (Some 1L);
  check "a later batch returns to the last painted row" (step skipped up) normal;
  let second_shown = displayed second (Some "second") in
  check "presentation returns to idle" second_shown None;
  check "a clamped down key keeps normal cadence" (step second_shown down) normal;
  let filtered, filter_selection, filter_frame = step second_shown (key (Char "v")) in
  Alcotest.(check bool) "the Active filter contains neither Todo" true
    (Option.is_none (Work_store.selected_task filtered.work));
  check "an index reset with no Task" (filtered, filter_selection, filter_frame) normal;
  let with_tasks tasks =
    {first with work = Work_store.apply_planning ~observed_at:now {goals = []; tasks} first.work} in
  let repeated = with_tasks [task "first"; task "first"] in
  check "two positions with the same Task identity" (step (displayed repeated (Some "first")) down) normal;
  let active = { (task "second") with status = InProgress {assignee = "worker"; started_at = ""} } in
  let mixed = with_tasks [task "first"; active] in
  let ((at_second, _, _) as pending) = step (displayed mixed (Some "first")) down in
  Alcotest.(check int) "Down selects the second Task" 1 at_second.work.selected_index;
  List.iter (fun filter_key ->
    let ((filtered, _, _) as reindexed) = step pending (key (Char filter_key)) in
    Alcotest.(check int) "the Active filter moves its selected Task to index zero"
      0 filtered.work.selected_index;
    check "reindexing the requested Task preserves the key's pending frame" reindexed (Some 1L))
    ["v"; " "];
  check "filtering out the pending Task clears the request" (step moved (key (Char "v"))) normal;
  check "a key really selects another Task at the same filtered index"
    (step (displayed mixed (Some "first")) (key (Char "v"))) (Some 1L);
  let tick = Msg.Tick { wall_unix = 0. } in
  let invalidations =
    [ "workspace", {second with nav = {second.nav with workspace = Nav.Pulse}};
      "tab", {second with work = {second.work with active_tab = Nav.Work_pipeline}};
      "epoch", {second with epoch = Epoch.next second.epoch};
      "overlay", {second with nav = {second.nav with overlay = Some Nav.Help}};
      "inspector", {second with nav = {second.nav with inspector = Some (Nav.Verification_inspector "v")}} ] in
  List.iter (fun (label, model) ->
    check (label ^ " at decide") (model, requested, frame) normal;
    let invalid = transition skipped tick model in
    check (label ^ " cannot revive old input on return") (transition invalid tick second) normal)
    invalidations;
  let reply model tasks = Msg.Http_reply { epoch = model.Model.epoch;
    reply = Msg.Reply_planning (Ok {goals = []; tasks}) } in
  let three = with_tasks (rows @ [task "third"]) in
  let ((third, _, _) as at_third) = step (step (displayed three (Some "first")) down) down in
  let shrunk, _, _ = step at_third (reply third rows) in
  Alcotest.(check int) "a shorter reply retains the old Task index" 2 shrunk.work.selected_index;
  Alcotest.(check bool) "the out-of-range index still has no command target" true
    (Option.is_none (Work_store.selected_task shrunk.work));
  let clamped = displayed shrunk (Some "second") in
  check "Home moves from the displayed last Task after a list shrinks" (step clamped (key Home)) (Some 1L);
  check "End repairs the index but keeps the displayed Task" (step clamped (key End)) normal;
  let http_selected = step shown (reply first [active]) in
  check "a filter that keeps an HTTP-selected Task creates no keyboard request"
    (step http_selected (key (Char "v"))) normal;
  let changed = step skipped (reply second [task "first"; task "replacement"]) in
  let replaced, _, _ = changed in
  Alcotest.(check (option string)) "HTTP actually replaced the selected Task" (Some "replacement")
    (Option.map (fun (row : task) -> row.id) (Work_store.selected_task replaced.work));
  check "HTTP replacement at the same index" changed normal;
  check "HTTP restoring the id does not recreate a keyboard request"
    (step changed (reply replaced rows)) normal;
  check "an HTTP-only replacement uses animation cadence"
    (step shown (reply first [task "replacement"])) (Some frame_interval_30fps_ns);
  let held = {first with typing_guard = Typing_guard.Holding {quiet_since = now}} in
  let letter = key (Char "j") in
  Alcotest.(check bool) "the typing guard holds the key" true (Update.holds_input ~now held letter);
  check "a held key cannot request a Task" (step (displayed held (Some "first")) letter) normal;
  check "an ordinary observation still uses its settlement clock"
    (second, Selection.presented second ~task_id:(Some "second"), mark_observation (record frame))
    (Some frame_interval_30fps_ns)

let test_scheduler_empty_diff_before_settlement () =
  let open Frame_scheduler in
  let record ~at ~bytes =
    record_rendered ~now_ns:at ~render_us:0 ~diff_us:0 ~dirty_cells:0
      ~bytes_emitted:bytes
  in
  let next ~at state =
    let (Next_deadline_ns due) =
      next_deadline ~now_ns:at ~output_behind:false state
    in
    due
  in
  let update = mark_dirty ~pace:Pace_animation in
  let deadline = Alcotest.(check (option int64)) in
  let now = Int64.mul 2L frame_interval_30fps_ns in
  let settled = Int64.succ now in
  (* Even a cursor-only write is visible output. *)
  let displayed = record ~at:0L ~bytes:8 (create ()) in
  let interactive = mark_dirty ~pace:Pace_interactive displayed |> mark_observation in
  deadline "an interactive update keeps its faster cadence"
    (Some frame_interval_60fps_ns) (next ~at:1L interactive);
  let empty = record ~at:now ~bytes:0 (update displayed) in
  deadline "empty diff sleeps until something changes" None (next ~at:now empty);
  deadline "ordinary invalidation keeps its existing cadence"
    (Some (Int64.add now frame_interval_30fps_ns)) (next ~at:settled (update empty));
  deadline "the arriving row can present immediately" (Some settled)
    (next ~at:settled (mark_observation empty));
  let next_slot = Some (Int64.add settled frame_interval_30fps_ns) in
  List.iter (fun bytes ->
    let frame = record ~at:settled ~bytes (mark_observation empty) in
    deadline "a visible or empty row result paces later observations" next_slot
      (next ~at:settled (mark_observation frame));
    deadline "a row result also paces ordinary invalidations" next_slot
      (next ~at:settled (update frame))) [16; 0];
  let unchanged = record ~at:settled ~bytes:0 (mark_observation empty) in
  let later = Int64.add settled frame_interval_30fps_ns in
  let still_empty = record ~at:later ~bytes:0 (update unchanged) in
  deadline "repeated invisible observations share the ordinary cadence"
    (Some (Int64.add later frame_interval_30fps_ns))
    (next ~at:later (mark_observation still_empty));
  let pending = record_skipped_backpressure ~now_ns:settled (mark_observation empty) in
  (match decide ~now_ns:settled ~output_behind:true pending with
   | Skip_backpressure _ -> ()
   | Render_now | Sleep_idle | Wait_until _ -> Alcotest.fail "output is still backed up");
  deadline "an initially empty screen follows the normal cadence" next_slot
    (next ~at:settled (mark_observation (record ~at:settled ~bytes:0 (create ()))));
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let before = { initial with epoch = Epoch.next initial.epoch;
    nav = { initial.nav with workspace = Nav.Keepers } } in
  let at = Clock.Mono.of_ns settled in
  let reply = Msg.Reply_keeper_row { keeper = "alpha"; started_at = at;
    observer_instance_id = "previous"; result = Ok (Masc_tui_protocol.Wire_keepers_roster.Not_listed, None) } in
  let message = Msg.Http_reply { epoch = initial.epoch; reply } in
  let after, _ = Update.step ~now:at before message in
  let frame = App.mark_updated_frame ~before ~after message empty in
  deadline "an ignored HTTP success cannot spend the settled row's slot"
    (Some (Int64.add now frame_interval_30fps_ns)) (next ~at:settled frame)

(* -------------------------------------------------------------------------- *)
(* 3. Wake_bell & Signals                                                     *)
(* -------------------------------------------------------------------------- *)

let test_wake_bell_coalesce_and_drain () =
  let bell = Wake_bell.create () in
  Alcotest.(check bool) "initially not rung" false (Wake_bell.is_rung bell);
  Alcotest.(check int) "initial mask 0" 0 (Wake_bell.peek_mask bell);
  Wake_bell.ring bell Wake_bell.Ui_bus;
  Wake_bell.ring bell Wake_bell.Ui_bus;
  Wake_bell.ring_from_signal bell Wake_bell.Resize;
  Wake_bell.ring_from_signal bell Wake_bell.Terminate;
  Alcotest.(check bool) "is rung" true (Wake_bell.is_rung bell);
  let expected_mask =
    Wake_bell.mask_of_source Wake_bell.Ui_bus
    lor Wake_bell.mask_of_source Wake_bell.Resize
    lor Wake_bell.mask_of_source Wake_bell.Terminate
  in
  Alcotest.(check int) "coalesced mask" expected_mask (Wake_bell.peek_mask bell);
  let drained = Wake_bell.drain bell in
  Alcotest.(check int) "3 coalesced sources" 3 (List.length drained);
  Alcotest.(check bool) "ordered Ui_bus first" true
    (Wake_bell.equal_source (List.nth drained 0) Wake_bell.Ui_bus);
  Alcotest.(check bool) "ordered Resize second" true
    (Wake_bell.equal_source (List.nth drained 1) Wake_bell.Resize);
  Alcotest.(check bool) "ordered Terminate third" true
    (Wake_bell.equal_source (List.nth drained 2) Wake_bell.Terminate);
  Alcotest.(check bool) "cleared after drain" false (Wake_bell.is_rung bell);
  Alcotest.(check int) "second drain empty" 0 (List.length (Wake_bell.drain bell))

let test_wake_bell_signal_pipe_and_timeout () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let bell = Wake_bell.create () in
  Wake_bell.attach_signal_pipe ~sw bell;
  (* Pure 0 Hz sleep woken via signal-safe self-pipe. *)
  Eio.Fiber.fork ~sw (fun () ->
      Eio.Time.sleep clock 0.01;
      Wake_bell.ring_from_signal bell Wake_bell.Resize);
  let res =
    Wake_bell.await_until_ns ~clock ~now_ns:0L ~deadline_ns:None bell
  in
  Alcotest.(check bool) "woken by signal pipe" true (res = `Woken);
  let drained = Wake_bell.drain bell in
  Alcotest.(check int) "drained Resize" 1 (List.length drained);
  (* Timed wait expires cleanly with `Timeout when silent. *)
  let now_ns = 1_000_000_000L in
  let res_timeout =
    Wake_bell.await_until_ns ~clock ~now_ns
      ~deadline_ns:(Some (Int64.add now_ns 15_000_000L))
      bell
  in
  Alcotest.(check bool) "timed wait returns Timeout" true
    (res_timeout = `Timeout)

let test_signals_state_machine_and_restore () =
  let bell = Wake_bell.create () in
  let sigs = Signals.create ~bell in
  Alcotest.(check bool) "initial Continue" true
    (Signals.equal_exit_verdict (Signals.poll_exit sigs) Signals.Continue);
  Signals.record_resize sigs;
  Alcotest.(check int) "resize gen 1" 1 (Signals.resize_generation sigs);
  Alcotest.(check int) "resume gen stays 0 on resize" 0
    (Signals.resume_generation sigs);
  Signals.record_resume sigs;
  Alcotest.(check int) "resume gen 1" 1 (Signals.resume_generation sigs);
  Alcotest.(check int) "resize gen stays 1 on resume" 1
    (Signals.resize_generation sigs);
  (* First SIGINT arms; withdraw disarms; two consecutive SIGINT confirm. *)
  Signals.record_interrupt sigs;
  Alcotest.(check bool) "first SIGINT armed" true
    (Signals.equal_exit_verdict (Signals.poll_exit sigs) Signals.Interrupt_armed);
  Signals.withdraw_interrupt sigs;
  Signals.record_interrupt sigs;
  Alcotest.(check bool) "re-armed after withdraw" true
    (Signals.equal_exit_verdict (Signals.poll_exit sigs) Signals.Interrupt_armed);
  Signals.record_interrupt sigs;
  let v_conf = Signals.poll_exit sigs in
  Alcotest.(check bool) "second SIGINT confirmed" true
    (Signals.equal_exit_verdict v_conf Signals.Interrupt_confirmed);
  (match Signals.exit_reason_of_verdict v_conf with
  | Some Exit_reason.Interrupt -> ()
  | Some _ | None -> Alcotest.fail "expected Exit_reason.Interrupt");
  Signals.record_terminate sigs ~signal:"SIGTERM";
  let v_term = Signals.poll_exit sigs in
  Alcotest.(check bool) "SIGTERM Terminate" true
    (Signals.equal_exit_verdict v_term (Signals.Terminate "SIGTERM"));
  (* clear_interrupts disarms SIGINT without erasing SIGTERM. *)
  Signals.record_interrupt sigs;
  Signals.clear_interrupts sigs;
  Alcotest.(check (option string)) "SIGTERM preserved after clear_interrupts"
    (Some "SIGTERM")
    (Signals.terminate_signal sigs);
  (match Signals.exit_reason_of_verdict v_term with
  | Some reason ->
      Alcotest.(check string) "exit wire line"
        "[masc-tui] exit: normal (signal SIGTERM)"
        (Exit_reason.wire_line reason)
  | None -> Alcotest.fail "expected Terminate exit reason");
  (* Switch install/restore roundtrip including SIGTSTP guard suspend/resume
     for $EDITOR handoff. *)
  let sentinel_hits = ref 0 in
  let orig_sigtstp =
    Sys.signal Sys.sigtstp (Sys.Signal_handle (fun _ -> incr sentinel_hits))
  in
  Fun.protect
    ~finally:(fun () -> Sys.set_signal Sys.sigtstp orig_sigtstp)
    (fun () ->
      Eio_main.run @@ fun _env ->
      Eio.Switch.run (fun sw ->
          let bell2 = Wake_bell.create () in
          let sigs2 = Signals.create ~bell:bell2 in
          Signals.install ~sw sigs2;
          Alcotest.(check bool) "SIGTSTP guarded after install" true
            (Signals.is_sigtstp_guarded sigs2);
          (* Sending SIGTSTP while guarded must NOT stop or invoke prior handler. *)
          Unix.kill (Unix.getpid ()) Sys.sigtstp;
          Alcotest.(check int) "prior SIGTSTP handler suppressed while guarded"
            0 !sentinel_hits;
          (* $EDITOR pause_terminal suspends guard, restoring prior disposition. *)
          Signals.suspend_sigtstp_guard sigs2;
          Alcotest.(check bool) "SIGTSTP unguarded while suspended" false
            (Signals.is_sigtstp_guarded sigs2);
          Unix.kill (Unix.getpid ()) Sys.sigtstp;
          Alcotest.(check int) "prior SIGTSTP handler active while suspended"
            1 !sentinel_hits;
          (* $EDITOR resume_terminal re-installs guard before raw mode resumes. *)
          Signals.resume_sigtstp_guard sigs2;
          Alcotest.(check bool) "SIGTSTP guarded again after resume" true
            (Signals.is_sigtstp_guarded sigs2);
          Unix.kill (Unix.getpid ()) Sys.sigtstp;
          Alcotest.(check int) "prior SIGTSTP handler suppressed again after resume"
            1 !sentinel_hits);
      (* Switch release restores prior SIGTSTP disposition. *)
      Unix.kill (Unix.getpid ()) Sys.sigtstp;
      Alcotest.(check int) "prior SIGTSTP handler restored on switch release"
        2 !sentinel_hits)

let test_ctrl_c_arm_expire_and_withdraw_on_paste_mouse () =
  let t0 = Clock.Mono.of_ns 10_000_000_000L in
  let bell = Wake_bell.create () in
  let sigs = Signals.create ~bell in
  let queue : Msg.t Eio.Stream.t = Eio.Stream.create max_int in
  let ctrl_c_ev =
    Masc_tui_term.Input_decoder.Key
      {
        key = Masc_tui_term.Input_decoder.Char "c";
        mods = { ctrl = true; alt = false; shift = false };
      }
  in

  (* 1. First Ctrl+C arms for 3s; confirm inside window succeeds. *)
  App.dispatch_decoded_events ~signals:sigs ~bell ~input_queue:queue [ ctrl_c_ev ];
  Alcotest.(check bool) "first Ctrl+C arms" true
    (Signals.equal_exit_verdict (Signals.poll_exit ~now:t0 sigs) Signals.Interrupt_armed);
  Alcotest.(check bool) "armed at t0" true (Signals.is_interrupt_armed ~now:t0 sigs);
  let t_before = Clock.Mono.after_s t0 2.9 in
  Alcotest.(check bool) "does not expire at +2.9s" false
    (Signals.expire_interrupt ~now:t_before sigs);
  App.dispatch_decoded_events ~signals:sigs ~bell ~input_queue:queue [ ctrl_c_ev ];
  Alcotest.(check bool) "second Ctrl+C at +2.9s confirms exit" true
    (Signals.equal_exit_verdict
       (Signals.poll_exit ~now:t_before sigs)
       Signals.Interrupt_confirmed);
  Alcotest.(check bool) "disarmed after confirm" false
    (Signals.is_interrupt_armed ~now:t_before sigs);

  (* 2. Auto-expiry after 3s toast window (explicit expire_interrupt on Tick). *)
  App.dispatch_decoded_events ~signals:sigs ~bell ~input_queue:queue [ ctrl_c_ev ];
  Alcotest.(check bool) "re-armed at t0" true
    (Signals.equal_exit_verdict (Signals.poll_exit ~now:t0 sigs) Signals.Interrupt_armed);
  let t_expired = Clock.Mono.after_s t0 Signals.interrupt_arm_window_s in
  Alcotest.(check bool) "expire_interrupt fires at +3.0s" true
    (Signals.expire_interrupt ~now:t_expired sigs);
  Alcotest.(check bool) "disarmed after +3.0s" false
    (Signals.is_interrupt_armed ~now:t_expired sigs);
  Alcotest.(check bool) "armed deadline cleared" true
    (Option.is_none (Signals.interrupt_armed_deadline sigs));
  App.dispatch_decoded_events ~signals:sigs ~bell ~input_queue:queue [ ctrl_c_ev ];
  Alcotest.(check bool) "stray Ctrl+C after expiry re-arms instead of quitting" true
    (Signals.equal_exit_verdict
       (Signals.poll_exit ~now:t_expired sigs)
       Signals.Interrupt_armed);

  (* 3. Auto-expiry directly on next poll_exit minutes later even without intermediate Tick. *)
  let t_minutes_later = Clock.Mono.after_s t_expired 300.0 in
  App.dispatch_decoded_events ~signals:sigs ~bell ~input_queue:queue [ ctrl_c_ev ];
  Alcotest.(check bool) "Ctrl+C 5 minutes later re-arms instead of quitting" true
    (Signals.equal_exit_verdict
       (Signals.poll_exit ~now:t_minutes_later sigs)
       Signals.Interrupt_armed);

  (* 4. Bracketed Paste withdraws armed interrupt. *)
  App.dispatch_decoded_events ~signals:sigs ~bell ~input_queue:queue
    [ Masc_tui_term.Input_decoder.Paste { text = "hello paste"; dropped_bytes = 0 } ];
  Alcotest.(check bool) "Paste disarms interrupt" false
    (Signals.is_interrupt_armed ~now:t_minutes_later sigs);
  (match Eio.Stream.take_nonblocking queue with
  | Some (Msg.Paste_text "hello paste") -> ()
  | Some _ | None -> Alcotest.fail "expected Paste_text queued");
  let t_soon = Clock.Mono.after_s t_minutes_later 0.5 in
  App.dispatch_decoded_events ~signals:sigs ~bell ~input_queue:queue [ ctrl_c_ev ];
  Alcotest.(check bool) "Ctrl+C after Paste re-arms instead of quitting" true
    (Signals.equal_exit_verdict
       (Signals.poll_exit ~now:t_soon sigs)
       Signals.Interrupt_armed);

  (* 5. Mouse events (Wheel and Left_press) withdraw armed interrupt. *)
  App.dispatch_decoded_events ~signals:sigs ~bell ~input_queue:queue
    [
      Masc_tui_term.Input_decoder.Mouse
        (Masc_tui_term.Input_decoder.Wheel
           { dir = Masc_tui_term.Input_decoder.Wheel_down; col = 4; row = 8 });
    ];
  Alcotest.(check bool) "Mouse wheel disarms interrupt" false
    (Signals.is_interrupt_armed ~now:t_soon sigs);
  (match Eio.Stream.take_nonblocking queue with
  | Some (Msg.Mouse_event (Masc_tui_term.Input_decoder.Wheel _)) -> ()
  | Some _ | None -> Alcotest.fail "expected Mouse_event queued");
  App.dispatch_decoded_events ~signals:sigs ~bell ~input_queue:queue [ ctrl_c_ev ];
  Alcotest.(check bool) "re-armed before Left_press" true
    (Signals.equal_exit_verdict
       (Signals.poll_exit ~now:t_soon sigs)
       Signals.Interrupt_armed);
  App.dispatch_decoded_events ~signals:sigs ~bell ~input_queue:queue
    [
      Masc_tui_term.Input_decoder.Mouse
        (Masc_tui_term.Input_decoder.Left_press { col = 2; row = 3 });
    ];
  Alcotest.(check bool) "Mouse press disarms interrupt" false
    (Signals.is_interrupt_armed ~now:t_soon sigs);
  (match Eio.Stream.take_nonblocking queue with
  | Some (Msg.Mouse_event (Masc_tui_term.Input_decoder.Left_press _)) -> ()
  | Some _ | None -> Alcotest.fail "expected Left_press queued");

  (* 6. Noise events (Unknown_escape / Invalid_utf8) do NOT withdraw armed interrupt. *)
  App.dispatch_decoded_events ~signals:sigs ~bell ~input_queue:queue [ ctrl_c_ev ];
  Alcotest.(check bool) "re-armed before noise" true
    (Signals.equal_exit_verdict
       (Signals.poll_exit ~now:t_soon sigs)
       Signals.Interrupt_armed);
  App.dispatch_decoded_events ~signals:sigs ~bell ~input_queue:queue
    [
      Masc_tui_term.Input_decoder.Unknown_escape;
      Masc_tui_term.Input_decoder.Invalid_utf8;
    ];
  Alcotest.(check bool) "noise preserves armed state" true
    (Signals.is_interrupt_armed ~now:t_soon sigs)

(* -------------------------------------------------------------------------- *)
(* 4. Cmd_executor                                                            *)
(* -------------------------------------------------------------------------- *)

let make_temp_dir () =
  let base = Filename.temp_file "masc_tui_app_test_" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  base

let rec rm_rf path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR ->
      Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
  | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
      Unix.unlink path
  | exception Unix.Unix_error _ -> ()

let credential_testable : Http_client.credential Alcotest.testable =
  let pp fmt = function
    | Http_client.No_credential -> Format.pp_print_string fmt "No_credential"
    | Http_client.Bearer_token s -> Format.fprintf fmt "Bearer_token(%S)" s
    | Http_client.Session_cookie { raw_value; csrf_token } ->
        Format.fprintf fmt "Session_cookie(%S, csrf=%S)" raw_value csrf_token
  in
  Alcotest.testable pp Http_client.equal_credential

let make_test_cookie_raw ~id ~fill =
  id ^ "." ^ String.make 64 fill

let test_cmd_executor_auth_and_headers () =
  let tmp = make_temp_dir () in
  Fun.protect
    ~finally:(fun () -> rm_rf tmp)
    (fun () ->
      let session_path = Local_operator_login.local_operator_session_path ~base_path:tmp in
      let pat_path = Local_operator_login.local_operator_pat_path ~base_path:tmp in
      Alcotest.(check bool) "session path uses Common.masc_dirname" true
        (contains_substring ~needle:Common.masc_dirname session_path);
      Alcotest.(check credential_testable) "missing files return No_credential"
        Http_client.No_credential
        (Local_operator_login.load_local_credential ~getenv:empty_env ~base_path:tmp ());
      Fs_compat.mkdir_p (Filename.dirname session_path);
      (* Fallback local-operator.pat loads as Bearer_token when session is absent *)
      Out_channel.with_open_text pat_path (fun oc ->
          Out_channel.output_string oc "  local-pat-fallback-1 \n");
      Alcotest.(check credential_testable) "loads local-operator.pat fallback"
        (Http_client.Bearer_token "local-pat-fallback-1")
        (Local_operator_login.load_local_credential ~getenv:empty_env ~base_path:tmp ());
      (* Valid local-operator.session takes precedence over local-operator.pat *)
      let raw_cookie = make_test_cookie_raw ~id:"sess-local-1" ~fill:'a' in
      let expected_csrf =
        match Http_client.csrf_token_of_session_cookie raw_cookie with
        | Some c -> c
        | None -> Alcotest.fail "expected valid CSRF token for test cookie"
      in
      let expected_session =
        Http_client.Session_cookie
          { raw_value = raw_cookie; csrf_token = expected_csrf }
      in
      Out_channel.with_open_text session_path (fun oc ->
          Out_channel.output_string oc ("  " ^ raw_cookie ^ " \n"));
      Alcotest.(check credential_testable) "loads local-operator.session"
        expected_session
        (Local_operator_login.load_local_credential ~getenv:empty_env ~base_path:tmp ());
      (* $MASC_TOKEN overrides disk session *)
      let env_override = function
        | "MASC_TOKEN" -> Some "env-override-tok"
        | _ -> None
      in
      Alcotest.(check credential_testable) "MASC_TOKEN overrides local session"
        (Http_client.Bearer_token "env-override-tok")
        (Local_operator_login.load_local_credential ~getenv:env_override ~base_path:tmp ());
      (* --token overrides $MASC_TOKEN and disk session, emits Bearer without Cookie *)
      (match
         Cli_args.parse ~env:empty_env [ "--token"; "cli-pat-token-123" ]
       with
      | Cli_args.Run cfg ->
          Alcotest.(check (option string)) "--token parsed into config"
            (Some "cli-pat-token-123") cfg.token;
          let ep_tok = Local_operator_login.endpoint_of_cli cfg in
          let hdrs_tok = Http_client.build_headers ep_tok in
          Alcotest.(check (option string)) "--token injects Bearer header"
            (Some "Bearer cli-pat-token-123")
            (List.assoc_opt "Authorization" hdrs_tok);
          Alcotest.(check (option string)) "--token omits Cookie header" None
            (List.assoc_opt "Cookie" hdrs_tok)
      | Cli_args.Info _ ->
          Alcotest.fail "expected Run for --token"
      | Cli_args.Parse_error msg ->
          Alcotest.fail ("unexpected --token error: " ^ msg));
      (match
         Cli_args.parse ~env:empty_env [ "--token"; "bad token with space" ]
       with
      | Cli_args.Parse_error _ -> ()
      | Cli_args.Run _ | Cli_args.Info _ ->
          Alcotest.fail "expected --token with whitespace to be rejected");
      (match
         Cli_args.parse ~env:empty_env [ "--token"; "   " ]
       with
      | Cli_args.Parse_error _ -> ()
      | Cli_args.Run _ | Cli_args.Info _ ->
          Alcotest.fail "expected blank --token to be rejected");

      let cli : Cli_args.config =
        {
          scheme = "http";
          host = "127.0.0.1";
          port = 8935;
          base_path = tmp;
          workspace = "test";
          theme = Theme.Midnight;
          themes_dir = None;
          lang = Say.Lang_en;
          theme_explicit = false;
          lang_explicit = false;
          url_explicit = false;
          base_path_explicit = false;
          auto_start = false;
          token = None;
        }
      in
      let ep =
        Local_operator_login.endpoint_of_cli ~getenv:empty_env cli
        |> fun e ->
        Http_client.with_guard e
          {
            expected_instance = Some "inst-99";
            expected_workspace = Some "sha-abc";
          }
      in
      let safe_headers = Http_client.build_headers ep in
      let find_safe k = List.assoc_opt k safe_headers in
      Alcotest.(check (option string)) "Session_cookie GET injects Cookie header"
        (Some (Http_client.session_cookie_name ^ "=" ^ raw_cookie))
        (find_safe "Cookie");
      Alcotest.(check (option string)) "Session_cookie GET injects Origin header"
        (Some "http://127.0.0.1:8935")
        (find_safe "Origin");
      Alcotest.(check (option string)) "Session_cookie GET omits Authorization" None
        (find_safe "Authorization");
      Alcotest.(check (option string)) "Session_cookie GET omits CSRF header" None
        (find_safe Http_client.csrf_header_name);
      Alcotest.(check (option string)) "Instance guard header"
        (Some "inst-99")
        (find_safe Http_client.expected_instance_header);
      Alcotest.(check (option string)) "Workspace guard header"
        (Some "sha-abc")
        (find_safe Http_client.expected_workspace_header);
      let unsafe_headers = Http_client.build_headers ~unsafe:true ep in
      Alcotest.(check (option string)) "Session_cookie POST injects Cookie"
        (Some (Http_client.session_cookie_name ^ "=" ^ raw_cookie))
        (List.assoc_opt "Cookie" unsafe_headers);
      Alcotest.(check (option string)) "Session_cookie POST injects Origin"
        (Some "http://127.0.0.1:8935")
        (List.assoc_opt "Origin" unsafe_headers);
      Alcotest.(check (option string)) "Session_cookie POST injects CSRF header"
        (Some expected_csrf)
        (List.assoc_opt Http_client.csrf_header_name unsafe_headers);
      Alcotest.(check (option string)) "Session_cookie POST never injects Authorization"
        None
        (List.assoc_opt "Authorization" unsafe_headers);
      (* Defense-in-depth: never emit Cookie + Authorization together *)
      let conflict_headers =
        Http_client.build_headers
          ~extra:[ ("Authorization", "Bearer external-tok") ]
          ~unsafe:true ep
      in
      Alcotest.(check (option string)) "no Cookie added when Authorization present"
        None
        (List.assoc_opt "Cookie" conflict_headers);
      (* Set-Cookie extraction *)
      let fresh_cookie = make_test_cookie_raw ~id:"sess-local-2" ~fill:'c' in
      let parsed_cookie =
        Http_client.parse_set_session_cookie
          [
            ("Set-Cookie", "other=val; Path=/");
            ( "set-cookie"
            , Printf.sprintf
                "%s=%s; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=604800"
                Http_client.session_cookie_name fresh_cookie );
          ]
      in
      Alcotest.(check (option string)) "parses __Host-masc_session from Set-Cookie"
        (Some fresh_cookie) parsed_cookie;
      Alcotest.(check (option string)) "clearing Set-Cookie returns None" None
        (Http_client.parse_set_session_cookie
           [
             ( "Set-Cookie"
             , Http_client.session_cookie_name ^ "=" ^ fresh_cookie ^ "; Path=/" );
             ( "Set-Cookie"
             , Http_client.session_cookie_name ^ "=; Path=/; Max-Age=0" );
           ]);
      Alcotest.(check (option string)) "negative Max-Age Set-Cookie clears cookie"
        None
        (Http_client.parse_set_session_cookie
           [
             ( "Set-Cookie"
             , Http_client.session_cookie_name ^ "=" ^ fresh_cookie ^ "; Path=/" );
             ( "Set-Cookie"
             , Http_client.session_cookie_name ^ "=" ^ fresh_cookie
               ^ "; Path=/; Max-Age=-1" );
           ]);
      (* Relative base_path resolves local-operator.session cleanly *)
      let saved_cwd = Sys.getcwd () in
      Fun.protect
        ~finally:(fun () -> Sys.chdir saved_cwd)
        (fun () ->
          Sys.chdir (Filename.dirname tmp);
          let rel_base = Filename.basename tmp in
          Alcotest.(check credential_testable)
            "relative base_path loads local-operator.session"
            expected_session
            (Local_operator_login.load_local_credential ~getenv:empty_env
               ~base_path:rel_base ());
          Sys.chdir tmp;
          Alcotest.(check credential_testable)
            "'.' base_path loads local-operator.session"
            expected_session
            (Local_operator_login.load_local_credential ~getenv:empty_env
               ~base_path:"." ()));
      (* Hard-linked local-operator.session (st_nlink > 1) is rejected *)
      let hardlink_path = Filename.concat tmp "session-hardlink" in
      Unix.link session_path hardlink_path;
      Fun.protect
        ~finally:(fun () ->
          try Unix.unlink hardlink_path with Unix.Unix_error _ -> ())
        (fun () ->
          Alcotest.(check credential_testable)
            "hard-linked local-operator.session falls back past rejected session"
            (Http_client.Bearer_token "local-pat-fallback-1")
            (Local_operator_login.load_local_credential ~getenv:empty_env ~base_path:tmp ()));
      Alcotest.(check string) "observer_stream_path is /api/v1/auth/events"
        "/api/v1/auth/events"
        Masc_tui_protocol.Wire_observer.observer_stream_path;
      Alcotest.(check string) "Sse_hub Observer path is /api/v1/auth/events"
        "/api/v1/auth/events"
        (Sse_hub.Stream_spec.path Sse_hub.Stream_spec.Observer);
      Alcotest.(check string) "endpoint URL"
        "http://127.0.0.1:8935/health"
        (Http_client.build_url ep ~path:"/health"))

let test_cmd_executor_mappings_and_url_safety () =
  let ids =
    [
      Subscriptions.Stream_observer;
      Subscriptions.Stream_fleet;
      Subscriptions.Stream_model_metrics;
      Subscriptions.Stream_tool_metrics_series;
      Subscriptions.Stream_logs { since_seq = Some 12 };
    ]
  in
  List.iter
    (fun id ->
      let spec = Hub_messages.stream_spec_of_id id in
      let roundtrip = Hub_messages.stream_id_of_kind spec.kind in
      Alcotest.(check bool) "stream id roundtrip" true
        (Subscriptions.equal_stream_id id roundtrip))
    ids;
  Alcotest.(check bool) "https url allowed" true
    (Desktop_handoff.is_safe_external_url "https://github.com/jeong-sik/masc");
  Alcotest.(check bool) "http url allowed" true
    (Desktop_handoff.is_safe_external_url "http://127.0.0.1:8935/health");
  Alcotest.(check bool) "file url rejected" false
    (Desktop_handoff.is_safe_external_url "file:///etc/passwd");
  Alcotest.(check bool) "newline url rejected" false
    (Desktop_handoff.is_safe_external_url "https://example.com/\nrm -rf /");
  Alcotest.(check (option string)) "runtime editor has no local target" None
    (Terminal_handoff.editor_file_path ~base_path:"/tmp/base" Cmd.Edit_runtime_toml);
  Alcotest.(check (option string)) "wiki target has no local file path" None
    (Terminal_handoff.editor_file_path ~base_path:"/tmp/base"
       (Cmd.Edit_wiki_page "arch"))

let test_cmd_executor_dispatch_and_cancellation () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let io = Io_domain.start ~sw ~env in
  let worker = Worker_pool.create ~sw (Eio.Stdenv.domain_mgr env) in
  let woken = Atomic.make 0 in
  let bus =
    Executor_bus.create_bus ~on_wake:(fun () -> Atomic.incr woken) ()
  in
  let quit_seen = ref None in
  let restart_seen = ref false in
  let probe_caps : Voice_runner.capabilities =
    {
      recorder_available = true;
      recorder_cmd = Some "rec";
      stt_available = true;
    }
  in
  let fake_voice : Voice_runner.backend =
    {
      probe = (fun () -> Ok probe_caps);
      record_until_stopped =
        (fun ~device:_ ~stop_signal ~on_level:_ ->
          Eio.Promise.await stop_signal;
          Error "stopped");
      transcribe = (fun ~audio_path:_ -> Ok "hello");
      cleanup_audio = (fun ~audio_path:_ -> ());
    }
  in
  let cli : Cli_args.config =
    {
      scheme = "http";
      host = "127.0.0.1";
      port = 8935;
      base_path = "/tmp";
      workspace = "test";
      theme = Theme.Midnight;
      themes_dir = None;
      lang = Say.Lang_en;
      theme_explicit = false;
      lang_explicit = false;
      url_explicit = false;
      base_path_explicit = false;
      auto_start = false;
      token = None;
    }
  in
  (* Run executor inside a nested switch to verify clean cancellation teardown. *)
  (match
     Eio.Switch.run (fun exec_sw ->
         let exec =
           Executor_state.create ~sw:exec_sw ~io ~worker ~clock ~cli ~bus
             ~bearer_token:(Some "tok-1") ~voice_backend:fake_voice
             ~on_quit:(fun r -> quit_seen := Some r)
             ~on_restart:(fun () -> restart_seen := true)
             ()
         in
         Cmd_executor.execute_all exec
           [
             Cmd.Update_workspace_guard
               { instance_id = Some "inst-1"; workspace_sha256 = Some "ws-1" };
             Cmd.Start_local_server;
             Cmd.Voice_cmd Cmd.Probe_capabilities;
             Cmd.Restart_tui;
             Cmd.Quit Exit_reason.Quit_key;
           ];
         let ep = Executor_state.current_endpoint exec in
         Alcotest.(check (option string)) "guard instance updated"
           (Some "inst-1") ep.guard.expected_instance;
         Alcotest.(check (option string)) "guard workspace updated"
           (Some "ws-1") ep.guard.expected_workspace;
         (* Runtime Set_bearer_token updates endpoint synchronously and clears cleanly *)
         Cmd_executor.execute exec (Cmd.Set_bearer_token (Some "  pat-runtime-42  "));
         Alcotest.(check credential_testable) "Set_bearer_token updates credential"
           (Http_client.Bearer_token "pat-runtime-42")
           (Executor_state.current_endpoint exec).credential;
         Cmd_executor.execute exec (Cmd.Set_bearer_token None);
         Alcotest.(check credential_testable) "Set_bearer_token None clears credential"
           Http_client.No_credential
           (Executor_state.current_endpoint exec).credential;
         Alcotest.(check bool) "restart callback fired" true !restart_seen;
         (match !quit_seen with
         | Some Exit_reason.Quit_key -> ()
         | Some _ | None -> Alcotest.fail "expected Quit_key callback");
         (* Allow forked voice probe fiber to publish onto Ui_bus. *)
         Eio.Time.sleep clock 0.02;
         let items = Ui_bus.drain bus in
         let saw_start_err = ref false in
         let saw_voice_caps = ref false in
         List.iter
           (fun item ->
             match item with
             | Ui_bus.Stream_event msg -> (
                 match msg with
                 | Msg.Server_start_result (Error _) -> saw_start_err := true
                 | Msg.Voice_event
                     (Msg.Voice_capabilities { stt_available = true; _ }) ->
                     saw_voice_caps := true
                 | Msg.Server_start_result (Ok _)
                 | Msg.Voice_event
                     ( Msg.Voice_capabilities { stt_available = false; _ }
                     | Msg.Voice_started
                     | Msg.Voice_level _
                     | Msg.Voice_transcribing
                     | Msg.Voice_idle
                     | Msg.Voice_transcript _
                     | Msg.Voice_failed _ )
                 | Msg.Boot
                 | Msg.Key_event _
                 | Msg.Paste_text _
                 | Msg.Mouse_event _
                 | Msg.Terminal_focus _
                 | Msg.Resize _
                 | Msg.Tick _
                 | Msg.Server_health_result _
                 | Msg.Http_reply _
                 | Msg.Sse_event _
                 | Msg.Sse_freshness _
                 | Msg.Chat_stream_chunk _
                 | Msg.Chat_stream_done _
                 | Msg.Chat_stream_decode_warning _
                 | Msg.Memory_diagram_progressed _
                 | Msg.Memory_diagram_rendered _
                 | Msg.Github_login_chunk _
                 | Msg.Github_login_done _
                 | Msg.Setup_login_output _
                 | Msg.Setup_login_input_ready _
                 | Msg.Models_told _
  | Msg.Attachment_uploaded _
  | Msg.Inspector_image_fetched _
                 | Msg.Stream_gap _ ->
                     ())
             | Ui_bus.Snapshot _ | Ui_bus.Stream_gap _ -> ())
           items;
         Alcotest.(check bool) "auto-start disabled error delivered" true
           !saw_start_err;
         Alcotest.(check bool) "voice capabilities delivered" true
           !saw_voice_caps;
         Alcotest.(check bool) "wake callback triggered" true
           (Atomic.get woken > 0);
         (* Start an active PTT recording fiber, then cancel exec_sw to verify
            cancellation propagates cleanly without deadlock or swallowed Cancelled. *)
         Cmd_executor.execute exec
           (Cmd.Voice_cmd (Cmd.Start_ptt { device = None }));
         Eio.Fiber.yield ();
         Cmd_executor.shutdown exec;
         Eio.Switch.fail exec_sw Exit)
   with
  | () -> Alcotest.fail "expected switch cancellation with Exit"
  | exception Exit -> ())

let test_health_anon_fallback_and_explicit_token_override () =
  let module W = Masc_tui_protocol.Wire_common in
  let rec ensure_dir dir =
    if Sys.file_exists dir then ()
    else begin
      ensure_dir (Filename.dirname dir);
      Unix.mkdir dir 0o700
    end
  in
  let base_ep : Http_client.endpoint =
    {
      scheme = "http";
      host = "127.0.0.1";
      port = 8935;
      credential = Http_client.Bearer_token "tok-initial";
      guard = Http_client.no_guard;
    }
  in
  let public_health : W.server_health =
    {
      ok = true;
      live = Some true;
      ready = Some true;
      phase = Some "ready";
      status = "ok";
      version = "0.99.0";
      binary_commit = None;
      uptime_display = None;
      uptime_sec = None;
      scope = W.Public_health;
      gc = None;
      active_keepers = None;
      auth_methods = Rbac.default_auth_methods;
    }
  in
  let full_health : W.server_health =
    {
      public_health with
      scope =
        W.Full_health
          {
            instance_id = Some "inst-1";
            base_path = "/tmp";
            masc_root = "/tmp/.masc";
            workspace_sha256 = Some "sha-1";
          };
    }
  in
  (* 1. Pure fetch_health_with_anon_fallback: 401 & 403 with credential retry ONCE anonymously *)
  let session_cred =
    match
      Http_client.session_cookie_of_raw_value
        (make_test_cookie_raw ~id:"sess-fallback" ~fill:'d')
    with
    | Some c -> c
    | None -> Alcotest.fail "expected test session cookie"
  in
  List.iter
    (fun (cred_lbl, cred) ->
      let ep_with_cred = Http_client.with_credential base_ep cred in
      List.iter
        (fun status ->
          let seen_creds = ref [] in
          let res =
            Executor_credential.fetch_health_with_anon_fallback ep_with_cred
              ~fetch:(fun ep ->
                seen_creds := ep.credential :: !seen_creds;
                match ep.credential with
                | Http_client.Bearer_token _ | Http_client.Session_cookie _ ->
                    Error
                      (Msg.startup_probe_error
                         (Msg.Http_error { status; body = "denied"; api_error = None }))
                | Http_client.No_credential -> Ok public_health)
          in
          let lbl = Printf.sprintf "HTTP %d with %s" status cred_lbl in
          Alcotest.(check (list credential_testable))
            (lbl ^ " retries once anonymously")
            [ cred; Http_client.No_credential ]
            (List.rev !seen_creds);
          Alcotest.(check bool) (lbl ^ " resolves Ok Public_health") true
            (match res with
            | Ok { scope = W.Public_health; _ } -> true
            | Ok { scope = W.Full_health _; _ } | Error _ -> false))
        [ 401; 403 ])
    [
      ("Bearer_token", Http_client.Bearer_token "tok-initial");
      ("Session_cookie", session_cred);
    ];
  (* 2. Valid token returning Full_health does NOT retry anonymously *)
  let valid_calls = ref 0 in
  let res_full =
    Executor_credential.fetch_health_with_anon_fallback base_ep ~fetch:(fun _ ->
        incr valid_calls;
        Ok full_health)
  in
  Alcotest.(check int) "Full_health calls fetch once" 1 !valid_calls;
  Alcotest.(check bool) "Full_health preserved" true
    (match res_full with
    | Ok { scope = W.Full_health _; _ } -> true
    | Ok { scope = W.Public_health; _ } | Error _ -> false);
  (* 3. 401/403 with No_credential does NOT retry *)
  let anon_calls = ref 0 in
  let res_anon_401 =
    Executor_credential.fetch_health_with_anon_fallback
      (Http_client.with_credential base_ep Http_client.No_credential)
      ~fetch:(fun _ ->
        incr anon_calls;
        Error
          (Msg.startup_probe_error
             (Msg.Http_error { status = 401; body = "unauth"; api_error = None })))
  in
  Alcotest.(check int) "anon 401 calls fetch once (no loop)" 1 !anon_calls;
  Alcotest.(check bool) "anon 401 returns Error" true (Result.is_error res_anon_401);
  (* 4. 500 & Transport errors with token do NOT fall back anonymously *)
  let err500_calls = ref 0 in
  ignore
    (Executor_credential.fetch_health_with_anon_fallback base_ep ~fetch:(fun _ ->
         incr err500_calls;
         Error
           (Msg.startup_probe_error
              (Msg.Http_error { status = 500; body = "oops"; api_error = None }))));
  Alcotest.(check int) "HTTP 500 calls fetch once" 1 !err500_calls;
  let transport_calls = ref 0 in
  ignore
    (Executor_credential.fetch_health_with_anon_fallback base_ep ~fetch:(fun _ ->
         incr transport_calls;
         Error (Msg.startup_probe_error (Msg.Transport Health.Timeout))));
  Alcotest.(check int) "Transport error calls fetch once" 1 !transport_calls;

  (* 5. Live loopback Cmd_executor:
     - 403 on authenticated GET /health falls back anonymously WITHOUT mutating stored credential
     - Explicit Set_bearer_token None prevents Get_health from reloading disk local-operator.session
     - Reset_bearer_token_to_default reloads local-operator.session and sends Cookie (no Authorization) *)
  let tmp = make_temp_dir () in
  Fun.protect
    ~finally:(fun () -> rm_rf tmp)
    (fun () ->
      let disk_raw_cookie = make_test_cookie_raw ~id:"sess-disk-99" ~fill:'e' in
      let disk_cred =
        match Http_client.session_cookie_of_raw_value disk_raw_cookie with
        | Some c -> c
        | None -> Alcotest.fail "expected valid disk session cookie"
      in
      let session_path =
        Local_operator_login.local_operator_session_path ~base_path:tmp
      in
      ensure_dir (Filename.dirname session_path);
      Out_channel.with_open_bin session_path (fun oc ->
          Out_channel.output_string oc (disk_raw_cookie ^ "\n"));
      Eio_main.run @@ fun env ->
      Eio.Time.with_timeout_exn env#clock 5. @@ fun () ->
      Eio.Switch.run @@ fun sw ->
      let seen_headers = ref [] in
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
          let rec accept () =
            Eio.Net.accept_fork ~sw listener
              ~on_error:(function End_of_file -> () | exn -> raise exn)
              (fun flow _ ->
                let reader = Eio.Buf_read.of_flow flow ~max_size:4096 in
                let _request = Eio.Buf_read.line reader in
                let headers =
                  Eio.Buf_read.lines reader
                  |> Seq.take_while (fun s -> s <> "")
                  |> List.of_seq
                in
                let find_hdr target =
                  List.find_map
                    (fun h ->
                      match String.index_opt h ':' with
                      | None -> None
                      | Some idx ->
                          let k =
                            String.lowercase_ascii
                              (String.trim (String.sub h 0 idx))
                          in
                          if String.equal k target then
                            Some
                              (String.trim
                                 (String.sub h (idx + 1)
                                    (String.length h - idx - 1)))
                          else None)
                    headers
                in
                let auth_hdr = find_hdr "authorization" in
                let cookie_hdr = find_hdr "cookie" in
                seen_headers := (auth_hdr, cookie_hdr) :: !seen_headers;
                let status, raw =
                  match auth_hdr, cookie_hdr with
                  | Some _, _ | _, Some _ ->
                      ( 403
                      , {|{"error":"credential lacks CanReadState"}|} )
                  | None, None ->
                      ( 200
                      , {|{"ok":true,"live":true,"ready":true,"status":"ok","version":"0.99.0","account_mode":"Multi_account","auth_methods":{"google":false,"github":false}}|}
                      )
                in
                Eio.Flow.copy_string
                  (Printf.sprintf
                     "HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
                     status
                     (if status = 200 then "OK" else "Forbidden")
                     (String.length raw) raw)
                  flow);
            accept ()
          in
          accept ());
      let cli =
        match
          Cli_args.parse ~env:empty_env ~cwd:tmp
            [
              "--port";
              string_of_int port;
              "--base-path";
              tmp;
              "--no-auto-start";
            ]
        with
        | Cli_args.Run cli -> cli
        | Cli_args.Info _ | Cli_args.Parse_error _ ->
            Alcotest.fail "expected valid Cli_args.Run"
      in
      let io = Io_domain.start ~sw ~env in
      let worker = Worker_pool.create ~sw env#domain_mgr in
      let bus = Executor_bus.create_bus () in
      let exec =
        Executor_state.create ~sw ~io ~worker ~clock:env#clock ~cli ~bus
          ~bearer_token:(Some "su-player-tok") ~on_quit:ignore ~on_restart:ignore
          ()
      in
      let await_health () =
        let rec loop () =
          match
            Ui_bus.drain bus
            |> List.find_map (function
                 | Ui_bus.Snapshot (_, Msg.Server_health_result { result; _ })
                 | Ui_bus.Stream_event (Msg.Server_health_result { result; _ }) ->
                     Some result
                 | _ -> None)
          with
          | Some r -> r
          | None ->
              Eio.Time.sleep env#clock 0.002;
              loop ()
        in
        loop ()
      in
      Fun.protect
        ~finally:(fun () -> Cmd_executor.shutdown exec)
        (fun () ->
          (* First: runtime Set_bearer_token pins explicit override; Get_health gets 403 then retries anon *)
          Cmd_executor.execute exec (Cmd.Set_bearer_token (Some "su-player-tok"));
          Cmd_executor.execute exec
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_health });
          let res1 = await_health () in
          Alcotest.(check bool) "live 403 /health settles to Ok Public_health"
            true
            (match res1 with
            | Ok { scope = W.Public_health; _ } -> true
            | Ok { scope = W.Full_health _; _ } | Error _ -> false);
          Alcotest.(check credential_testable)
            "anon /health fallback does NOT clear stored credential"
            (Http_client.Bearer_token "su-player-tok")
            (Executor_state.current_endpoint exec).credential;
          Alcotest.(check (list (pair (option string) (option string))))
            "server saw Bearer then anonymous retry"
            [ (Some "Bearer su-player-tok", None); (None, None) ]
            (List.rev !seen_headers);
          (* Second: Set_bearer_token None + Get_health must NOT reload disk local-operator.session *)
          seen_headers := [];
          Cmd_executor.execute exec (Cmd.Set_bearer_token None);
          Cmd_executor.execute exec
            (Cmd.Http_get { epoch = Epoch.next Epoch.initial; req = Cmd.Get_health });
          let res2 = await_health () in
          Alcotest.(check bool) "cleared token Get_health succeeds anonymously"
            true (Result.is_ok res2);
          Alcotest.(check credential_testable)
            "Set_bearer_token None not clobbered by disk session on Get_health"
            Http_client.No_credential
            (Executor_state.current_endpoint exec).credential;
          Alcotest.(check (list (pair (option string) (option string))))
            "cleared token sends single anonymous /health request" [ (None, None) ]
            (List.rev !seen_headers);
          (* Third: Reset_bearer_token_to_default clears override & reloads disk local-operator.session *)
          seen_headers := [];
          Cmd_executor.execute exec Cmd.Reset_bearer_token_to_default;
          Alcotest.(check credential_testable)
            "Reset_bearer_token_to_default reloads disk local-operator.session"
            disk_cred
            (Executor_state.current_endpoint exec).credential;
          Cmd_executor.execute exec
            (Cmd.Http_get
               { epoch = Epoch.next (Epoch.next Epoch.initial); req = Cmd.Get_health });
          let res3 = await_health () in
          Alcotest.(check bool) "reverted Get_health settles via anon fallback after sending disk cookie"
            true (Result.is_ok res3);
          Alcotest.(check (list (pair (option string) (option string))))
            "server saw Cookie (no Authorization) then anonymous retry after Reset_bearer_token_to_default"
            [
              (None, Some (Http_client.session_cookie_name ^ "=" ^ disk_raw_cookie));
              (None, None);
            ]
            (List.rev !seen_headers)))

let test_account_credentials () =
  let module Machine = Masc_tui_protocol.Wire_machine_stream in
  let tmp = make_temp_dir () in
  Fun.protect
    ~finally:(fun () -> rm_rf tmp)
    (fun () ->
      let rec mkdir_p p =
        if not (Sys.file_exists p) then (
          mkdir_p (Filename.dirname p);
          Unix.mkdir p 0o700)
      in
      let expired_raw_cookie = make_test_cookie_raw ~id:"sess-expired" ~fill:'1' in
      let fresh_raw_cookie = make_test_cookie_raw ~id:"sess-fresh" ~fill:'2' in
      let local_key = String.make 64 'f' in
      let fresh_cred =
        match Http_client.session_cookie_of_raw_value fresh_raw_cookie with
        | Some c -> c
        | None -> Alcotest.fail "expected valid fresh session cookie"
      in
      let fresh_csrf =
        match Http_client.csrf_token_of_session_cookie fresh_raw_cookie with
        | Some c -> c
        | None -> Alcotest.fail "expected valid fresh CSRF token"
      in
      let session_path =
        Local_operator_login.local_operator_session_path ~base_path:tmp
      in
      let key_path = Local_operator_login.local_operator_key_path ~base_path:tmp in
      mkdir_p (Filename.dirname session_path);
      Out_channel.with_open_bin session_path (fun oc ->
          Out_channel.output_string oc (expired_raw_cookie ^ "\n"));
      Out_channel.with_open_bin key_path (fun oc ->
          Out_channel.output_string oc (local_key ^ "\n"));
      let parse_ok argv =
        match Cli_args.parse ~env:empty_env ~cwd:tmp argv with
        | Cli_args.Run cfg -> cfg
        | Cli_args.Info _ | Cli_args.Parse_error _ ->
            Alcotest.fail "expected valid Cli_args.Run"
      in
      (* 1. Foreign --url without --base-path must NOT auto-load local-operator.session *)
      let foreign_loopback =
        parse_ok [ "--url"; "http://127.0.0.1:43935"; "--no-auto-start" ]
      in
      Alcotest.(check bool) "foreign loopback --url sets url_explicit=true, base_path_explicit=false"
        true
        (foreign_loopback.url_explicit && not foreign_loopback.base_path_explicit);
      Alcotest.(check bool) "foreign loopback --url disallows local credential discovery"
        false
        (Local_operator_login.allow_local_credential_discovery foreign_loopback);
      Alcotest.(check credential_testable)
        "foreign loopback --url endpoint has NO auto-loaded local session"
        Http_client.No_credential
        (Local_operator_login.endpoint_of_cli ~getenv:empty_env foreign_loopback).credential;

      (* 2. Remote --url (even with --base-path) and non-loopback --host must NEVER load local session *)
      let remote_url =
        parse_ok
          [ "--url"; "https://remote.example:8935"; "--base-path"; tmp; "--no-auto-start" ]
      in
      let remote_host =
        parse_ok [ "--host"; "10.0.0.5"; "--port"; "8935"; "--base-path"; tmp ]
      in
      Alcotest.(check bool) "remote --url disallows local credential discovery" false
        (Local_operator_login.allow_local_credential_discovery remote_url);
      Alcotest.(check credential_testable) "remote --url has NO auto-loaded local session"
        Http_client.No_credential
        (Local_operator_login.endpoint_of_cli ~getenv:empty_env remote_url).credential;
      Alcotest.(check bool) "non-loopback --host disallows local credential discovery" false
        (Local_operator_login.allow_local_credential_discovery remote_host);
      Alcotest.(check credential_testable) "non-loopback --host has NO auto-loaded local session"
        Http_client.No_credential
        (Local_operator_login.endpoint_of_cli ~getenv:empty_env remote_host).credential;

      (* 3. Explicit --token and $MASC_TOKEN ARE still sent on foreign/remote --url *)
      let foreign_with_pat =
        parse_ok
          [ "--url"; "http://127.0.0.1:43935"; "--token"; "explicit-pat-1" ]
      in
      Alcotest.(check credential_testable) "explicit --token still attached to foreign --url"
        (Http_client.Bearer_token "explicit-pat-1")
        (Local_operator_login.endpoint_of_cli ~getenv:empty_env foreign_with_pat).credential;
      let env_with_pat = function "MASC_TOKEN" -> Some "env-pat-2" | _ -> None in
      Alcotest.(check credential_testable) "explicit MASC_TOKEN still attached to remote --url"
        (Http_client.Bearer_token "env-pat-2")
        (Local_operator_login.endpoint_of_cli ~getenv:env_with_pat remote_url).credential;

      (* 4. Live loopback server:
         - Foreign --url sends ZERO Cookie/Authorization and never calls local-login
         - Local --port + --base-path refreshes expired local-operator.session via
           POST /api/v1/auth/local-login (parsing HttpOnly Set-Cookie, persisting 0600 file),
           then authenticates /api/v1/auth/whoami and GET /api/v1/auth/events with Cookie+Origin
           and validates Sse_wire observer response headers
         - Explicit runtime Set_bearer_token (PAT) is preserved across /health (no Cookie) *)
      Eio_main.run @@ fun env ->
      Eio.Time.with_timeout_exn env#clock 5. @@ fun () ->
      Eio.Switch.run @@ fun sw ->
      let seen_requests = ref [] in
      let observer_stream_seen = ref None in
      let machine_stream_seen = ref None in
      let machine_available = ref true in
      let local_operator_advertised = ref false in
      let listener =
        Eio.Net.listen ~sw ~backlog:8 env#net
          (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
      in
      let port =
        match Eio.Net.listening_addr listener with
        | `Tcp (_, p) -> p
        | `Unix _ -> Alcotest.fail "expected TCP listener"
      in
      let expected_origin = Printf.sprintf "http://127.0.0.1:%d" port in
      let expected_fresh_cookie_hdr =
        Http_client.session_cookie_name ^ "=" ^ fresh_raw_cookie
      in
      let expected_expired_cookie_hdr =
        Http_client.session_cookie_name ^ "=" ^ expired_raw_cookie
      in
      Eio.Fiber.fork_daemon ~sw (fun () ->
          let rec accept () =
            Eio.Net.accept_fork ~sw listener
              ~on_error:(function End_of_file -> () | exn -> raise exn)
              (fun flow _ ->
                let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
                let req_line = Eio.Buf_read.line reader in
                let meth, path =
                  match String.split_on_char ' ' req_line with
                  | m :: p :: _ -> (m, p)
                  | _ -> ("GET", req_line)
                in
                let headers =
                  Eio.Buf_read.lines reader
                  |> Seq.take_while (fun s -> s <> "")
                  |> List.of_seq
                in
                let find_hdr target =
                  List.find_map
                    (fun h ->
                      match String.index_opt h ':' with
                      | None -> None
                      | Some idx ->
                          let k =
                            String.lowercase_ascii
                              (String.trim (String.sub h 0 idx))
                          in
                          if String.equal k target then
                            Some
                              (String.trim
                                 (String.sub h (idx + 1)
                                    (String.length h - idx - 1)))
                          else None)
                    headers
                in
                let content_len =
                  match Option.bind (find_hdr "content-length") int_of_string_opt with
                  | Some n when n > 0 -> n
                  | Some _ | None -> 0
                in
                let body =
                  if content_len > 0 then Eio.Buf_read.take content_len reader
                  else ""
                in
                let auth_hdr = find_hdr "authorization" in
                let cookie_hdr = find_hdr "cookie" in
                let origin_hdr = find_hdr "origin" in
                seen_requests := (meth, path, auth_hdr, cookie_hdr) :: !seen_requests;
                let machine = String.equal path (Machine.path Machine.Dos) in
                if String.equal path "/api/v1/auth/events" || machine then begin
                  if machine then machine_stream_seen := Some (auth_hdr, cookie_hdr)
                  else observer_stream_seen := Some (auth_hdr, cookie_hdr, origin_hdr);
                  let sse_hdrs =
                    Sse_wire.observer_response_headers
                      { instance_id =
                          (if machine then "machine-inst-1" else "obs-inst-1");
                        replay = Sse_wire.Fresh }
                    |> List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v)
                    |> String.concat ""
                  in
                  let frame =
                    if not machine then
                      Sse_wire.format_event ~id:1 {|{"type":"board_changed"}|}
                    else if !machine_available then
                      Sse_wire.format_event ~event_type:"machine_frame"
                        {|{"source_kind":"dos_capture","state":"no_machine"}|}
                    else Sse_wire.format_event ~event_type:"unavailable" "{}"
                  in
                  Eio.Flow.copy_string
                    (Printf.sprintf
                       "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n%sConnection: close\r\n\r\n%s"
                       sse_hdrs frame)
                    flow
                end
                else
                  let status, extra_hdrs, raw =
                    if String.equal path "/health" then
                      match cookie_hdr with
                      | Some c when String.equal c expected_expired_cookie_hdr ->
                          (401, "", {|{"error":"session expired"}|})
                      | Some _ | None ->
                          ( 200
                          , ""
                          , Printf.sprintf
                              {|{"ok":true,"live":true,"ready":true,"status":"ok","version":"0.99.0","account_mode":"Multi_account","auth_methods":{"local_operator":%b}}|}
                              !local_operator_advertised
                          )
                    else if String.equal meth "POST" && String.equal path "/api/v1/auth/local-login" then
                      let key_ok =
                        match Yojson.Safe.from_string body with
                        | `Assoc fields -> (
                            match List.assoc_opt "key" fields with
                            | Some (`String k) -> String.equal k local_key
                            | Some _ | None -> false)
                        | _ -> false
                        | exception Yojson.Json_error _ -> false
                      in
                      let guard_inst_hdr =
                        find_hdr
                          (String.lowercase_ascii
                             Http_client.expected_instance_header)
                      in
                      let guard_ws_hdr =
                        find_hdr
                          (String.lowercase_ascii
                             Http_client.expected_workspace_header)
                      in
                      if
                        key_ok
                        && Option.is_none auth_hdr
                        && Option.is_none cookie_hdr
                        && Option.is_none guard_inst_hdr
                        && Option.is_none guard_ws_hdr
                        && Option.equal String.equal origin_hdr (Some expected_origin)
                      then
                        ( 200
                        , Printf.sprintf
                            "Set-Cookie: %s=%s; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=604800\r\n"
                            Http_client.session_cookie_name fresh_raw_cookie
                        , Printf.sprintf
                            {|{"user_id":"local-op","expires_at_ms":9999999999,"csrf_token":%S}|}
                            fresh_csrf )
                      else (401, "", {|{"error":"invalid local-login request"}|})
                    else if String.equal path "/api/v1/auth/whoami" then
                      match auth_hdr, cookie_hdr with
                      | Some _, Some _ ->
                          (401, "", {|{"error":"both session cookie and bearer sent"}|})
                      | None, Some c when String.equal c expected_fresh_cookie_hdr ->
                          ( 200
                          , ""
                          , {|{"principal":{"kind":"human","id":"local-op"},"role":"admin","binding":{"kind":"session","id":"sess-fresh"}}|}
                          )
                      | Some "Bearer pat-real-99", None ->
                          ( 200
                          , ""
                          , {|{"principal":{"kind":"human","id":"member-bob"},"role":"worker","binding":{"kind":"pat","id":"pat-99"}}|}
                          )
                      | _, _ -> (401, "", {|{"error":"sign in required"}|})
                    else (404, "", {|{"error":"not found"}|})
                  in
                  Eio.Flow.copy_string
                    (Printf.sprintf
                       "HTTP/1.1 %d %s\r\nContent-Type: application/json\r\n%sContent-Length: %d\r\nConnection: close\r\n\r\n%s"
                       status
                       (if status = 200 then "OK" else "Unauthorized")
                       extra_hdrs (String.length raw) raw)
                    flow);
            accept ()
          in
          accept ());
      let io = Io_domain.start ~sw ~env in
      let worker = Worker_pool.create ~sw env#domain_mgr in
      (* try_local_login_refresh refuses non-loopback endpoints *)
      let remote_ep =
        Http_client.make_endpoint ~scheme:"https" ~host:"remote.example" ~port:443 ()
      in
      Alcotest.(check bool) "try_local_login_refresh refuses non-loopback host" true
        (Result.is_error
           (Local_operator_login.try_local_login_refresh ~io ~clock:env#clock
              ~base_path:tmp remote_ep));
      let await_msg bus pred =
        let rec loop () =
          match Ui_bus.drain bus |> List.find_map pred with
          | Some v -> v
          | None ->
              Eio.Time.sleep env#clock 0.002;
              loop ()
        in
        loop ()
      in
      let health_pred = function
        | Ui_bus.Snapshot (_, Msg.Server_health_result { result; _ })
        | Ui_bus.Stream_event (Msg.Server_health_result { result; _ }) ->
            Some result
        | _ -> None
      in
      let whoami_pred = function
        | Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_auth_whoami r; _ })
        | Ui_bus.Stream_event (Msg.Http_reply { reply = Msg.Reply_auth_whoami r; _ }) ->
            Some r
        | _ -> None
      in
      (* 4a. Foreign --url http://127.0.0.1:<port> without --base-path sends ZERO auth headers *)
      let cli_foreign =
        parse_ok
          [ "--url"; Printf.sprintf "http://127.0.0.1:%d" port; "--no-auto-start" ]
      in
      let bus_a = Executor_bus.create_bus () in
      let exec_a =
        Executor_state.create ~sw ~io ~worker ~clock:env#clock ~cli:cli_foreign
          ~bus:bus_a ~on_quit:ignore ~on_restart:ignore ()
      in
      Fun.protect
        ~finally:(fun () -> Cmd_executor.shutdown exec_a)
        (fun () ->
          seen_requests := [];
          Cmd_executor.execute exec_a
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_health });
          let h_res = await_msg bus_a health_pred in
          Alcotest.(check bool) "foreign --url /health succeeds cleanly" true
            (Result.is_ok h_res);
          Cmd_executor.execute exec_a
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_auth_whoami });
          let _ = await_msg bus_a whoami_pred in
          Alcotest.(check bool) "foreign --url sent zero Cookie/Authorization and never called local-login"
            true
            (List.for_all
               (fun (_, p, a, c) ->
                 (not (String.equal p "/api/v1/auth/local-login"))
                 && Option.is_none a && Option.is_none c)
               !seen_requests));

      (* 4b. Local --port + --base-path refreshes expired session via POST /api/v1/auth/local-login *)
      let cli_local =
        parse_ok
          [ "--port"; string_of_int port; "--base-path"; tmp; "--no-auto-start" ]
      in
      let bus_b = Executor_bus.create_bus () in
      let exec_b =
        Executor_state.create ~sw ~io ~worker ~clock:env#clock ~cli:cli_local
          ~bus:bus_b ~on_quit:ignore ~on_restart:ignore ()
      in
      Fun.protect
        ~finally:(fun () -> Cmd_executor.shutdown exec_b)
        (fun () ->
          (* A local key can outlive the server configuration that enabled it. *)
          seen_requests := [];
          Cmd_executor.execute exec_b
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_health });
          let unavailable_health = await_msg bus_b health_pred in
          Alcotest.(check bool) "read account health without local-login" true
            (Result.is_ok unavailable_health);
          Cmd_executor.execute exec_b
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_auth_whoami });
          let signed_out = await_msg bus_b whoami_pred in
          Alcotest.(check bool) "expired account stays signed out" true
            (match signed_out with
             | Error { error = Msg.Http_error { status = 401; _ }; _ } -> true
             | Ok _ | Error _ -> false);
          Alcotest.(check bool) "neither probe exchanges the local key" false
            (List.exists (fun (_, path, _, _) -> path = "/api/v1/auth/local-login") !seen_requests);
          local_operator_advertised := true;
          (* Seed a stale workspace guard to verify POST /api/v1/auth/local-login omits guard headers *)
          Executor_credential.update_workspace_guard exec_b
            ~instance_id:(Some "stale-inst-old")
            ~workspace_sha256:(Some "stale-ws-old");
          seen_requests := [];
          Cmd_executor.execute exec_b
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_health });
          let h_res = await_msg bus_b health_pred in
          Alcotest.(check bool) "local /health succeeds after anon fallback" true
            (Result.is_ok h_res);
          Alcotest.(check credential_testable)
            "expired local session refreshed via POST /api/v1/auth/local-login"
            fresh_cred
            (Executor_state.current_endpoint exec_b).credential;
          (* Persisted local-operator.session has 0600 permissions and fresh cookie *)
          let st = Unix.lstat session_path in
          Alcotest.(check int) "persisted local-operator.session mode is 0600"
            0o600 (st.Unix.st_perm land 0o777);
          Alcotest.(check credential_testable)
            "persisted local-operator.session reloads as fresh Session_cookie"
            fresh_cred
            (Local_operator_login.load_local_credential ~getenv:empty_env ~base_path:tmp ());
          (* /whoami now authenticates via fresh Cookie without Authorization *)
          Cmd_executor.execute exec_b
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_auth_whoami });
          let w_res = await_msg bus_b whoami_pred in
          Alcotest.(check bool) "whoami succeeds as Admin with refreshed session cookie"
            true (Result.is_ok w_res);
          (* Observer SSE stream connects to /api/v1/auth/events with Cookie + Origin and validates Sse_wire *)
          let hub =
            Sse_hub.create ~io ~clock:env#clock
              ~endpoint:(Executor_state.current_endpoint exec_b)
          in
          let handshake_ok = ref false in
          Fun.protect
            ~finally:(fun () -> Sse_hub.shutdown hub)
            (fun () ->
              ignore
                (Sse_hub.sync_streams hub
                   ~on_event:(function
                     | Sse_hub.Observer_handshake res
                       when String.equal res.handshake.instance_id "obs-inst-1" ->
                         handshake_ok := true
                     | Sse_hub.Observer_handshake _
                     | Sse_hub.Freshness _
                     | Sse_hub.Observer_delivery _
                     | Sse_hub.Fleet_event _
                     | Sse_hub.Raw_frame _ ->
                         ())
                   [ Sse_hub.Stream_spec.default_observer ]
                  : (Sse_hub.sync_diff, string) result);
              let rec wait_hs attempts =
                if !handshake_ok || attempts <= 0 then ()
                else (
                  Eio.Time.sleep env#clock 0.01;
                  wait_hs (attempts - 1))
              in
              wait_hs 100);
          Alcotest.(check bool) "Sse_hub Observer handshake validated on /api/v1/auth/events"
            true !handshake_ok;
          Alcotest.(check (option (triple (option string) (option string) (option string))))
            "Observer SSE sent Cookie + Origin and zero Authorization"
            (Some (None, Some expected_fresh_cookie_hdr, Some expected_origin))
            !observer_stream_seen;
          (* Explicit runtime PAT is preserved across subsequent /health without Cookie *)
          Cmd_executor.execute exec_b (Cmd.Set_bearer_token (Some "pat-real-99"));
          Cmd_executor.execute exec_b
            (Cmd.Http_get
               { epoch = Epoch.next Epoch.initial; req = Cmd.Get_health });
          let _ = await_msg bus_b health_pred in
          Alcotest.(check credential_testable)
            "explicit PAT preserved across /health"
            (Http_client.Bearer_token "pat-real-99")
            (Executor_state.current_endpoint exec_b).credential;
          Cmd_executor.execute exec_b
            (Cmd.Http_get
               { epoch = Epoch.next Epoch.initial; req = Cmd.Get_auth_whoami });
          let w_pat_res = await_msg bus_b whoami_pred in
          Alcotest.(check bool) "whoami succeeds with preserved PAT" true
            (Result.is_ok w_pat_res);

          (* The machine stream carries the account credential: the server
             grants [CanPlayMachine] to the caller it admits. *)
          let epoch = Epoch.next (Epoch.next Epoch.initial) in
          Cmd_executor.execute exec_b Cmd.Reset_bearer_token_to_default;
          let machine = { Machine.source = Machine.Dos; id = 1 } in
          Cmd_executor.execute exec_b
            (Cmd.Sync_streams { epoch; streams = [Subscriptions.Stream_machine machine] });
          await_msg bus_b (function
            | Ui_bus.Snapshot
                (_, Msg.Sse_event { event = Msg.Sse_machine_publication (source, Machine.No_machine); _ })
              when Machine.equal_subscription machine source -> Some ()
            | _ -> None);
          Alcotest.(check (option (pair (option string) (option string))))
            "machine stream receives the account cookie"
            (Some (None, Some expected_fresh_cookie_hdr)) !machine_stream_seen))

let test_ma_personal_keepers_loopback_http () =
  (* Loopback HTTP roundtrip for the personal Keeper routes via Cmd_executor: the
     list is GraphQL (Query.personalKeepers), the other 6 are
     /api/v1/auth/keepers REST routes *)
  let module Wpk = Masc_tui_protocol.Wire_personal_keepers in
  Alcotest.(check bool) "Post_auth_keeper_turn waits until the server answers" true
    (match
       Cmd.wait_for_post
         (Cmd.Post_auth_keeper_turn
            { keeper_id = "alpha"; message = "hi"; expected_conversation_id = None })
     with
     | Cmd.Until_answer -> true
     | Cmd.Within _ -> false);
  let tmp = make_temp_dir () in
  Fun.protect
    ~finally:(fun () -> rm_rf tmp)
    (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Time.with_timeout_exn env#clock 5. @@ fun () ->
      Eio.Switch.run @@ fun sw ->
      let seen_assign_body = ref None in
      let seen_turn_body = ref None in
      let seen_requests = ref [] in
      let listener =
        Eio.Net.listen ~sw ~backlog:8 env#net
          (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
      in
      let port =
        match Eio.Net.listening_addr listener with
        | `Tcp (_, p) -> p
        | `Unix _ -> Alcotest.fail "expected TCP listener"
      in
      Eio.Fiber.fork_daemon ~sw (fun () ->
          let rec accept () =
            Eio.Net.accept_fork ~sw listener
              ~on_error:(function End_of_file -> () | exn -> raise exn)
              (fun flow _ ->
                let reader = Eio.Buf_read.of_flow flow ~max_size:16384 in
                let req_line = Eio.Buf_read.line reader in
                let headers =
                  Eio.Buf_read.lines reader
                  |> Seq.take_while (fun s -> s <> "")
                  |> List.of_seq
                in
                let content_len =
                  List.find_map
                    (fun h ->
                      match String.index_opt h ':' with
                      | None -> None
                      | Some idx ->
                          let k =
                            String.lowercase_ascii
                              (String.trim (String.sub h 0 idx))
                          in
                          if String.equal k "content-length" then
                            int_of_string_opt
                              (String.trim
                                 (String.sub h (idx + 1)
                                    (String.length h - idx - 1)))
                          else None)
                    headers
                  |> Option.value ~default:0
                in
                let req_body =
                  if content_len > 0 then Eio.Buf_read.take content_len reader
                  else ""
                in
                let parts = String.split_on_char ' ' req_line in
                let meth, target =
                  match parts with
                  | m :: t :: _ -> (m, t)
                  | _ -> ("", "")
                in
                seen_requests := (meth, target) :: !seen_requests;
                let status, reason, raw =
                  match (meth, target) with
                  | "GET", target
                    when String.equal target
                           Masc_tui_protocol.Wire_personal_keepers.keepers_list_path ->
                      ( 200
                      , "OK"
                      , {|{"data":{"personalKeepers":[{"keeperId":"alpha","runtimeId":"rt-1"}]}}|} )
                  | "POST", "/api/v1/auth/keepers" ->
                      (200, "OK", {|{"keeper_id":"alpha","record":"made"}|})
                  | "POST", "/api/v1/auth/keepers/assign" ->
                      seen_assign_body := Some req_body;
                      ( 200
                      , "OK"
                      , {|{"keeper_id":"alpha","runtime_id":"rt-1","record":"assigned"}|}
                      )
                  | "GET", "/api/v1/auth/keepers/conversation?keeper_id=alpha" ->
                      ( 200
                      , "OK"
                      , {|{"keeper_id":"alpha","current_conversation_id":"conv-1","conversations":[{"conversation_id":"conv-1","provider_account_id":"pa-1","started_at_ms":100}],"conversation_id":"conv-1","turns":[]}|}
                      )
                  | "POST", "/api/v1/auth/keepers/conversation" ->
                      ( 200
                      , "OK"
                      , {|{"keeper_id":"alpha","conversation_id":"conv-2"}|} )
                  | "POST", "/api/v1/auth/keepers/turn" ->
                      seen_turn_body := Some req_body;
                      ( 200
                      , "OK"
                      , {|{"keeper_id":"alpha","runtime_id":"rt-1","model":"claude-sonnet-4-6","text":"pong","conversation_id":"conv-2","continued":false}|}
                      )
                  | "DELETE", "/api/v1/auth/keepers/conversation/conv-1" ->
                      ( 200
                      , "OK"
                      , {|{"conversation_id":"conv-1","vendor_copy":"may_remain"}|}
                      )
                  | "DELETE", "/api/v1/auth/keepers/conversation/conv-fail" ->
                      ( 503
                      , "Service Unavailable"
                      , {|{"error":"could not delete","code":"conversation_not_deleted"}|}
                      )
                  | _ ->
                      ( 404
                      , "Not Found"
                      , Printf.sprintf {|{"error":"unexpected %s %s"}|} meth target )
                in
                Eio.Flow.copy_string
                  (Printf.sprintf
                     "HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
                     status reason (String.length raw) raw)
                  flow);
            accept ()
          in
          accept ());
      let cli =
        match
          Cli_args.parse ~env:empty_env ~cwd:tmp
            [
              "--port";
              string_of_int port;
              "--base-path";
              tmp;
              "--no-auto-start";
            ]
        with
        | Cli_args.Run cli -> cli
        | Cli_args.Info _ | Cli_args.Parse_error _ ->
            Alcotest.fail "expected valid Cli_args.Run"
      in
      let io = Io_domain.start ~sw ~env in
      let worker = Worker_pool.create ~sw env#domain_mgr in
      let bus = Executor_bus.create_bus () in
      let exec =
        Executor_state.create ~sw ~io ~worker ~clock:env#clock ~cli ~bus
          ~bearer_token:(Some "pat-worker-1") ~on_quit:ignore ~on_restart:ignore
          ()
      in
      let await_reply () =
        let rec loop () =
          match
            Ui_bus.drain bus
            |> List.find_map (function
                 | Ui_bus.Snapshot (_, Msg.Http_reply { reply; _ })
                 | Ui_bus.Stream_event (Msg.Http_reply { reply; _ }) ->
                     Some reply
                 | _ -> None)
          with
          | Some r -> r
          | None ->
              Eio.Time.sleep env#clock 0.002;
              loop ()
        in
        loop ()
      in
      Fun.protect
        ~finally:(fun () -> Cmd_executor.shutdown exec)
        (fun () ->
          let ep = Epoch.initial in
          Cmd_executor.execute exec
            (Cmd.Http_get { epoch = ep; req = Cmd.Get_auth_keepers });
          Alcotest.(check bool) "GET personal keepers (GraphQL) ok" true
            (match await_reply () with
            | Msg.Reply_auth_keepers (Ok [ { keeper_id = "alpha"; runtime_id = Some "rt-1" } ]) ->
                true
            | _ -> false);
          Cmd_executor.execute exec
            (Cmd.Http_post
               { epoch = ep; req = Cmd.Post_auth_keeper_create { keeper_id = "alpha" } });
          Alcotest.(check bool) "POST /api/v1/auth/keepers ok" true
            (match await_reply () with
            | Msg.Reply_auth_keeper_create { result = Ok { keeper_id = "alpha"; record = Wpk.Record_made }; _ } ->
                true
            | _ -> false);
          Cmd_executor.execute exec
            (Cmd.Http_post
               {
                 epoch = ep;
                 req =
                   Cmd.Post_auth_keeper_assign
                     { keeper_id = "alpha"; runtime_id = "rt-1" };
               });
          Alcotest.(check bool) "POST /api/v1/auth/keepers/assign ok" true
            (match await_reply () with
            | Msg.Reply_auth_keeper_assign { result = Ok { runtime_id = "rt-1"; _ }; _ } ->
                true
            | _ -> false);
          Alcotest.(check (option string))
            "assign raw wire JSON has exact key order keeper_id then runtime_id"
            (Some {|{"keeper_id":"alpha","runtime_id":"rt-1"}|})
            !seen_assign_body;
          Cmd_executor.execute exec
            (Cmd.Http_get
               {
                 epoch = ep;
                 req =
                   Cmd.Get_auth_keeper_conversation
                     { keeper_id = "alpha"; conversation_id = None };
               });
          Alcotest.(check bool) "GET /api/v1/auth/keepers/conversation ok" true
            (match await_reply () with
            | Msg.Reply_auth_keeper_conversation
                { result = Ok { current_conversation_id = Some "conv-1"; _ }; _ } ->
                true
            | _ -> false);
          Cmd_executor.execute exec
            (Cmd.Http_post
               {
                 epoch = ep;
                 req =
                   Cmd.Post_auth_keeper_conversation_start { keeper_id = "alpha" };
               });
          Alcotest.(check bool) "POST /api/v1/auth/keepers/conversation ok" true
            (match await_reply () with
            | Msg.Reply_auth_keeper_conversation_start
                { result = Ok { conversation_id = "conv-2"; _ }; _ } ->
                true
            | _ -> false);
          Cmd_executor.execute exec
            (Cmd.Http_post
               {
                 epoch = ep;
                 req =
                   Cmd.Post_auth_keeper_turn
                     { keeper_id = "alpha"; message = "ping";
                       expected_conversation_id = Some (Some "conv-2") };
               });
          Alcotest.(check bool) "POST /api/v1/auth/keepers/turn ok" true
            (match await_reply () with
            | Msg.Reply_auth_keeper_turn
                {
                  result =
                    Ok
                      {
                        text = "pong";
                        recording =
                          Wpk.Turn_recorded
                            { conversation_id = "conv-2"; continued = false };
                        _;
                      };
                  _;
                } ->
                true
            | _ -> false);
          Alcotest.(check (option string)) "turn carries the displayed conversation over HTTP"
            (Some {|{"keeper_id":"alpha","message":"ping","expected_conversation_id":"conv-2"}|})
            !seen_turn_body;
          Cmd_executor.execute exec
            (Cmd.Http_delete
               {
                 epoch = ep;
                 req =
                   Cmd.Delete_auth_keeper_conversation
                     { keeper_id = "alpha"; conversation_id = "conv-1" };
               });
          Alcotest.(check bool) "DELETE /conversation/conv-1 decodes vendor_copy=may_remain"
            true
            (match await_reply () with
            | Msg.Reply_auth_keeper_conversation_delete
                {
                  result =
                    Ok
                      {
                        conversation_id = "conv-1";
                        vendor_copy = Wpk.Vendor_copy_may_remain;
                      };
                  _;
                } ->
                true
            | _ -> false);
          Cmd_executor.execute exec
            (Cmd.Http_delete
               {
                 epoch = ep;
                 req =
                   Cmd.Delete_auth_keeper_conversation
                     { keeper_id = "alpha"; conversation_id = "conv-fail" };
               });
          Alcotest.(check bool) "delete_timeout_sec exceeds server 60s vendor timeout"
            true (Wpk.delete_timeout_sec > 60.0);
          Alcotest.(check bool) "DELETE /conversation/conv-fail surfaces 503 conversation_not_deleted"
            true
            (match await_reply () with
            | Msg.Reply_auth_keeper_conversation_delete
                {
                  result =
                    Error
                      (Msg.Http_error
                         {
                           status = 503;
                           api_error =
                             Some
                               {
                                 Masc_tui_protocol.Wire_common.code =
                                   Masc_tui_protocol.Wire_common.Conversation_not_deleted;
                                 _;
                               };
                           _;
                         });
                  _;
                } ->
                true
            | _ -> false)))

let test_remote_editor_escape_hatch_blocked () =
  (* 1. Pure loopback host check. *)
  List.iter
    (fun h ->
      Alcotest.(check bool) ("local host " ^ h) true
        (Local_operator_login.is_local_host h))
    [ "127.0.0.1"; "localhost"; "LOCALHOST"; "::1"; "[::1]"; "  127.0.0.1  " ];
  List.iter
    (fun h ->
      Alcotest.(check bool) ("remote host " ^ h) false
        (Local_operator_login.is_local_host h))
    [ "remote.example"; "10.0.0.5"; "192.168.1.20"; ""; "127.0.0.2" ];

  (* 2. Remote --url refuses a local Keeper file edit before terminal handoff. *)
  let tmp = make_temp_dir () in
  Fun.protect
    ~finally:(fun () -> rm_rf tmp)
    (fun () ->
      let remote_cli =
        match
          Cli_args.parse ~env:empty_env ~cwd:tmp
            [
              "--url";
              "https://remote.example:8935";
              "--base-path";
              tmp;
              "--lang";
              "en";
              "--no-auto-start";
            ]
        with
        | Cli_args.Run cfg -> cfg
        | Cli_args.Info _ | Cli_args.Parse_error _ ->
            Alcotest.fail "expected valid remote Cli_args.Run config"
      in
      let pause_calls = ref 0 in
      let resume_calls = ref 0 in
      let handoff : Executor_state.editor_handoff =
        {
          pause_terminal = (fun () -> incr pause_calls);
          resume_terminal = (fun () -> incr resume_calls);
        }
      in
      let fake_voice : Voice_runner.backend =
        {
          probe =
            (fun () ->
              Ok
                {
                  recorder_available = false;
                  recorder_cmd = None;
                  stt_available = false;
                });
          record_until_stopped =
            (fun ~device:_ ~stop_signal ~on_level:_ ->
              Eio.Promise.await stop_signal;
              Error "stopped");
          transcribe = (fun ~audio_path:_ -> Error "unused");
          cleanup_audio = (fun ~audio_path:_ -> ());
        }
      in
      let drained =
        Eio_main.run @@ fun env ->
        Eio.Switch.run @@ fun sw ->
        let clock = Eio.Stdenv.clock env in
        let io = Io_domain.start ~sw ~env in
        let worker = Worker_pool.create ~sw (Eio.Stdenv.domain_mgr env) in
        let bus = Executor_bus.create_bus () in
        let exec =
          Executor_state.create ~sw ~io ~worker ~clock ~cli:remote_cli ~bus
            ~bearer_token:None ~voice_backend:fake_voice ~editor_handoff:handoff
            ~on_quit:(fun _ -> ()) ~on_restart:(fun () -> ()) ()
        in
        Cmd_executor.execute exec
          (Cmd.Open_editor_escape_hatch (Cmd.Edit_keeper_toml "alpha"));
        let items = Ui_bus.drain bus in
        Cmd_executor.shutdown exec;
        items
      in
      Alcotest.(check int) "editor pause_terminal never called" 0 !pause_calls;
      Alcotest.(check int) "editor resume_terminal never called" 0 !resume_calls;
      let keeper_path =
        Option.get
          (Terminal_handoff.editor_file_path ~base_path:tmp
             (Cmd.Edit_keeper_toml "alpha"))
      in
      Alcotest.(check bool) "local keeper toml not created" false
        (Sys.file_exists keeper_path);
      let io_refusals =
        List.filter_map
          (function
            | Ui_bus.Stream_event msg -> (
                match msg with
                | Msg.Http_reply { reply; _ } -> (
                    match[@warning "-4"] reply with
                    | Msg.Reply_action_ack
                        {
                          label;
                          ack_scope = _;
                          for_modal = None;
                          result = Error (Msg.Transport (Health.Other_io detail));
                        } ->
                        Some (label, detail, msg)
                    | _ -> None)
                | Msg.Boot
                | Msg.Key_event _
                | Msg.Paste_text _
                | Msg.Mouse_event _
                | Msg.Terminal_focus _
                | Msg.Resize _
                | Msg.Tick _
                | Msg.Server_health_result _
                | Msg.Server_start_result _
                | Msg.Sse_event _
                | Msg.Sse_freshness _
                | Msg.Chat_stream_chunk _
                | Msg.Chat_stream_done _
                | Msg.Chat_stream_decode_warning _
                | Msg.Memory_diagram_progressed _
                | Msg.Memory_diagram_rendered _
                | Msg.Github_login_chunk _
                | Msg.Github_login_done _
                | Msg.Setup_login_output _
                | Msg.Setup_login_input_ready _
                | Msg.Models_told _
  | Msg.Attachment_uploaded _
  | Msg.Inspector_image_fetched _
                | Msg.Voice_event _
                | Msg.Stream_gap _ ->
                    None)
            | Ui_bus.Snapshot _ | Ui_bus.Stream_gap _ -> None)
      in
      let blocked_msgs = io_refusals drained in
      Alcotest.(check int) "Keeper TOML target emitted blocked ack" 1
        (List.length blocked_msgs);
      List.iter
        (fun (_label, _detail, msg) ->
          let m0 = Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en () in
          let m1, _ = Update.step ~now:Clock.Mono.zero m0 msg in
          match m1.toast with
          | Some _ -> ()
          | None -> Alcotest.fail "expected error toast on blocked remote $EDITOR")
        blocked_msgs;
      (* A link to itself fails to open for every user, root included. *)
      Fs_compat.mkdir_p (Filename.dirname keeper_path);
      Unix.symlink keeper_path keeper_path;
      let open_local_keeper_toml () =
        Eio_main.run @@ fun env ->
        Eio.Switch.run @@ fun sw ->
        let clock = Eio.Stdenv.clock env in
        let io = Io_domain.start ~sw ~env in
        let worker = Worker_pool.create ~sw (Eio.Stdenv.domain_mgr env) in
        let bus = Executor_bus.create_bus () in
        let exec =
          Executor_state.create ~sw ~io ~worker ~clock
            ~cli:{ remote_cli with Cli_args.scheme = "http"; host = "127.0.0.1" } ~bus
            ~bearer_token:None ~voice_backend:fake_voice ~editor_handoff:handoff
            ~on_quit:(fun _ -> ()) ~on_restart:(fun () -> ()) ()
        in
        Cmd_executor.execute exec
          (Cmd.Open_editor_escape_hatch (Cmd.Edit_keeper_toml "alpha"));
        let items = Ui_bus.drain bus in
        Cmd_executor.shutdown exec;
        io_refusals items
      in
      let unreadable = open_local_keeper_toml () in
      Alcotest.(check int) "an unreadable Keeper TOML is reported" 1
        (List.length unreadable);
      Alcotest.(check int) "and no empty editor opens over it" 0 !pause_calls;
      Alcotest.(check bool) "and the path is left as it was" true
        ((Unix.lstat keeper_path).Unix.st_kind = Unix.S_LNK);
      (* A link whose target is gone opens as "no file", yet something is there. *)
      let gone = keeper_path ^ ".gone" in
      Unix.unlink keeper_path;
      Unix.symlink gone keeper_path;
      let dangling = open_local_keeper_toml () in
      Alcotest.(check int) "a link to a missing file is reported" 1
        (List.length dangling);
      Alcotest.(check int) "and no empty editor opens over the link" 0 !pause_calls;
      Alcotest.(check string) "and the link still points where it did" gone
        (Unix.readlink keeper_path);
      (* No file at all is not a failed read: the editor starts empty and
         saving creates the file. The command line ends with the form's path. *)
      Unix.unlink keeper_path;
      let editor = Option.value (Sys.getenv_opt "EDITOR") ~default:"" in
      Unix.putenv "EDITOR" "printf 'written in the editor' >";
      Fun.protect
        ~finally:(fun () -> Unix.putenv "EDITOR" editor)
        (fun () -> ignore (open_local_keeper_toml ()));
      Alcotest.(check int) "a missing Keeper TOML opens the editor" 1 !pause_calls;
      Alcotest.(check string) "and saving creates the file" "written in the editor"
        (In_channel.with_open_bin keeper_path In_channel.input_all));

  (* 3. Settings Target_keeper_create + Open_external refuses cleanly with a
     toast instead of falling back to Edit_runtime_toml. *)
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en () in
  let m_settings =
    {
      m0 with
      nav = { m0.nav with overlay = Some (Nav.Settings Nav.Settings_keepers_companies) };
      config =
        Config_store.set_target Masc_tui_protocol.Wire_config.Target_keeper_create
          m0.config;
    }
  in
  let m_after, cmds =
    Update.execute_action ~now:Clock.Mono.zero m_settings
      Masc_tui_keymap.Keymap.Open_external
  in
  Alcotest.(check int) "no editor command emitted for Target_keeper_create" 0
    (List.length cmds);
  match m_after.toast with
  | Some _ -> ()
  | None ->
      Alcotest.fail
        "expected warning toast when Open_external pressed on Target_keeper_create"

let with_loopback_executor ?stream_capacity ~respond run =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 5. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let listener = Eio.Net.listen ~sw ~backlog:4 env#net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let port = match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port | `Unix _ -> Alcotest.fail "expected TCP listener" in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec accept () =
      Eio.Net.accept_fork ~sw listener
        ~on_error:(function End_of_file -> () | exn -> raise exn) (fun flow _ ->
        let reader = Eio.Buf_read.of_flow flow ~max_size:4096 in
        let request = Eio.Buf_read.line reader in
        let headers = Eio.Buf_read.lines reader |> Seq.take_while (fun s -> s <> "") |> List.of_seq in
        let length = headers |> List.find_map (fun header ->
          match String.split_on_char ':' (String.lowercase_ascii header) with
          | ["content-length"; n] -> int_of_string_opt (String.trim n) | _ -> None) in
        Option.iter (fun n -> ignore (Eio.Buf_read.take n reader : string)) length;
        let status, body = match String.split_on_char ' ' request with
          | [meth; path; _] -> respond ~meth ~path
          | _ -> Alcotest.failf "unexpected HTTP request %s" request in
        let raw = Yojson.Safe.to_string body in
        Eio.Flow.copy_string (Printf.sprintf
          "HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
          status (if status = 200 then "OK" else "Unavailable") (String.length raw) raw) flow);
      accept () in
    accept ());
  let cli = match Cli_args.parse ~env:empty_env ~cwd:"/tmp" ["--port"; string_of_int port; "--no-auto-start"] with
    | Cli_args.Run cli -> cli | _ -> Alcotest.fail "expected fixture endpoint" in
  let io = Io_domain.start ~sw ~env in
  let worker = Worker_pool.create ~sw env#domain_mgr in
  let bus = Executor_bus.create_bus ?stream_capacity () in
  let exec = Executor_state.create ~sw ~io ~worker ~clock:env#clock ~cli ~bus ~bearer_token:None
    ~on_quit:ignore ~on_restart:ignore () in
  Fun.protect ~finally:(fun () -> Cmd_executor.shutdown exec) (fun () -> run env#clock bus exec)

let test_rocq_refresh_keeps_the_request_generation () =
  let module Wire_verification = Masc_tui_protocol.Wire_verification in
  let first, started = Eio.Promise.create () in
  let wait, release = Eio.Promise.create () in
  let followup, next = Eio.Promise.create () in
  let waiting, finish = Eio.Promise.create () in
  let sent = ref false in
  let respond ~meth ~path =
    Alcotest.(check string) "verification request" "GET" meth;
    Alcotest.(check string) "query from the protocol" Wire_verification.verification_rocq_path path;
    (if !sent then (Eio.Promise.resolve next (); Eio.Promise.await waiting)
     else (sent := true; Eio.Promise.resolve started (); Eio.Promise.await wait));
    200, Yojson.Safe.from_string
      {|{"data":{"verificationRocq":{"generatedAt":"2026-12-01T00:00:00Z",
        "status":"UNAVAILABLE","problem":"NO_REGISTRY","suites":[],
        "verifiedAt":null,"prover":null,"ocaml":null,"inputsSha256":null}}}|}
  in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let epoch = (Model.initial ~auth_session:Rbac.admin_session ()).epoch in
  let fetch generation =
    Cmd_executor.execute exec
      (Cmd.Http_get { epoch; req = Cmd.Get_verification_rocq { generation } })
  in
  let rec received () =
    match Ui_bus.drain bus with
    | [] -> Eio.Time.sleep clock 0.001; received ()
    | [ Ui_bus.Snapshot (_, Msg.Http_reply {
          reply = Msg.Reply_verification_rocq { generation; result = Ok {
            rocq = Wire_verification.Rocq.Unavailable NO_REGISTRY; _ } }; _ }) ] -> generation
    | _ -> Alcotest.fail "expected one typed verification observation"
  in
  fetch 1;
  Eio.Promise.await first;
  fetch 2;
  Eio.Promise.resolve release ();
  Eio.Promise.await followup;
  Alcotest.(check int) "first response keeps its original generation" 1 (received ());
  Eio.Promise.resolve finish ();
  Alcotest.(check int) "queued refresh carries its own generation" 2 (received ())

let test_artifact_store_outages_are_retryable () =
  let answer = ref (`Null : Yojson.Safe.t) in
  with_loopback_executor ~respond:(fun ~meth:_ ~path:_ -> 200, !answer)
  @@ fun clock bus exec ->
  let rec next_error () =
    match Ui_bus.drain bus with
    | [] -> Eio.Time.sleep clock 0.001; next_error ()
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_artifacts { result = Error e; _ }; _ }) ]
    | [ Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_artifact_detail { result = Error e; _ }; _ }) ] ->
        e
    | _ -> Alcotest.fail "expected an artifact read error"
  in
  let check label req body retry =
    answer := Yojson.Safe.from_string body;
    Cmd_executor.execute exec (Cmd.Http_get { epoch = Epoch.initial; req });
    Alcotest.(check bool) label retry (Msg.http_error_retryable (next_error ()))
  in
  let list = Cmd.Get_artifacts { generation = 0 } in
  let detail = Cmd.Get_artifact_detail { id = "report"; revision = Some 1 } in
  check "unavailable list" list
    {|{"data":{"publishedArtifacts":{"__typename":"PublishedArtifactsUnavailable","message":"busy"}}}|} true;
  check "unavailable detail" detail
    {|{"data":{"publishedArtifact":{"__typename":"PublishedArtifactUnavailable","message":"busy"}}}|} true;
  check "missing revision" detail
    {|{"data":{"publishedArtifact":{"__typename":"PublishedArtifactNotFound","artifactId":"report"}}}|} false;
  check "malformed list" list
    {|{"data":{"publishedArtifacts":{"__typename":"PublishedArtifactsUnavailable"}}}|} false;
  check "forbidden" detail
    {|{"errors":[{"message":"denied","extensions":{"code":"FORBIDDEN"}}]}|} false

let test_artifact_list_respects_invalidation_during_read () =
  let module Wire_artifacts = Masc_tui_protocol.Wire_artifacts in
  let first, first_started = Eio.Promise.create () in
  let release_first, finish_first = Eio.Promise.create () in
  let second, second_started = Eio.Promise.create () in
  let release_second, finish_second = Eio.Promise.create () in
  let calls = ref 0 in
  let respond ~meth ~path =
    Alcotest.(check string) "artifact GET" "GET" meth;
    Alcotest.(check string) "artifact list endpoint" Wire_artifacts.published_artifacts_path path;
    incr calls;
    let revision = !calls in
    (match revision with
    | 1 -> Eio.Promise.resolve first_started (); Eio.Promise.await release_first
    | 2 -> Eio.Promise.resolve second_started (); Eio.Promise.await release_second
    | _ -> Alcotest.fail "unexpected additional artifact list read");
    200, Yojson.Safe.from_string (Printf.sprintf
      {|{"data":{"publishedArtifacts":{"__typename":"PublishedArtifactsListing",
         "publishedArtifacts":[{"artifactId":"report","latestRevision":{"revision":%d,"title":"Report","summary":"Draft",
         "author":"test","createdAt":"1970-01-01T00:00:01Z",
         "body":{"sha256":"abc","bytes":3,"mime":"text/plain"}}}]}}}|}
      revision)
  in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let reads cmds =
    List.filter (function
      | Cmd.Http_get { req; _ } -> String.equal (Cmd.get_request_path req) Wire_artifacts.published_artifacts_path
      | _ -> false) (Cmd.flatten cmds)
  in
  let dispatch cmds =
    match reads cmds with
    | [ cmd ] -> Cmd_executor.execute exec cmd
    | _ -> Alcotest.fail "expected one artifact list read"
  in
  let rec next_reply () =
    match Ui_bus.drain bus with
    | [] -> Eio.Time.sleep clock 0.001; next_reply ()
    | [ Ui_bus.Snapshot (_, (Msg.Http_reply { reply = Msg.Reply_artifacts _; _ } as msg)) ] -> msg
    | _ -> Alcotest.fail "expected one artifact list reply"
  in
  let now = Clock.Mono.zero in
  let switch m ws = Update.execute_action ~now m (Masc_tui_keymap.Keymap.Switch_workspace ws) in
  let changed (m : Model.t) =
    let change = Masc_tui_protocol.Wire_observer.Observation_changed
      { topic = `Published_artifacts; scope = `Workspace } in
    let event = Msg.Sse_observer_delivery
      { cursor = None; decoded = Masc_tui_protocol.Wire_observer.Event change } in
    Update.step ~now m (Msg.Sse_event { epoch = m.epoch; event })
  in
  let list_state (m : Model.t) =
    match m.knowledge.artifacts with
    | Observed.Value { data = [ (row : Wire_artifacts.artifact_entry) ]; _ } as obs ->
        Some (row.revision, Observed.is_stale obs)
    | _ -> None
  in
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let initial = { initial with
    knowledge = Knowledge_store.set_tab Nav.Knowledge_artifacts initial.knowledge } in
  let visible, cmd = switch initial Nav.Knowledge in
  dispatch cmd;
  Eio.Promise.await first;
  let away, _ = switch visible Nav.Work in
  let away, idle = changed away in
  let visible, corrective = changed visible in
  dispatch corrective;
  Eio.Promise.resolve finish_first ();
  let prior = next_reply () in
  let visible, _ = Update.step ~now visible prior in
  let away, _ = Update.step ~now away prior in
  let reopened, reopen = switch away Nav.Knowledge in
  Eio.Promise.await second;
  Eio.Promise.resolve finish_second ();
  let current = next_reply () in
  let fresh, _ = Update.step ~now reopened current in
  let late, _ = Update.step ~now fresh prior in
  let next_workspace, _ = Update.step ~now initial (Msg.Server_start_result (Ok ())) in
  let fenced, _ = Update.step ~now next_workspace current in
  Alcotest.(check int) "off-view change does not fetch" 0 (List.length (reads idle));
  Alcotest.(check int) "reopening requests the invalidated list" 1 (List.length (reads reopen));
  let check = Alcotest.(check (option (pair int bool))) in
  check "pre-change reply stays stale on screen" (Some (1, true)) (list_state visible);
  check "pre-change reply stays stale off screen" (Some (1, true)) (list_state away);
  check "post-change read settles fresh" (Some (2, false)) (list_state fresh);
  check "late prior reply preserves the fresh list" (Some (2, false)) (list_state late);
  check "a workspace change rejects the entire old read" None (list_state fenced)

(* The transport decodes the percent-escapes that may travel raw in a request
   target, so the wire form of a GraphQL GET differs from
   [Cmd.get_request_path]. Compare request targets after decoding. *)
let percent_decoded s =
  let len = String.length s in
  let buf = Buffer.create len in
  let hex c =
    match c with
    | '0' .. '9' -> Some (Char.code c - Char.code '0')
    | 'a' .. 'f' -> Some (10 + Char.code c - Char.code 'a')
    | 'A' .. 'F' -> Some (10 + Char.code c - Char.code 'A')
    | _ -> None
  in
  let rec loop i =
    if i >= len then Buffer.contents buf
    else if i + 2 < len && s.[i] = '%' then (
      match hex s.[i + 1], hex s.[i + 2] with
      | Some hi, Some lo ->
        Buffer.add_char buf (Char.chr ((hi lsl 4) lor lo));
        loop (i + 3)
      | _ ->
        Buffer.add_char buf s.[i];
        loop (i + 1))
    else (
      Buffer.add_char buf s.[i];
      loop (i + 1))
  in
  loop 0

let test_tool_series_receipts_share_stream_order () =
  let daily = Cmd.Get_tool_series Tool_usage.daily in
  let weekly = Tool_usage.cycle Tool_usage.empty in
  let named = Option.get (Tool_usage.for_tool weekly "tool_execute") in
  let summary = Cmd.Get_tool_series named in
  let day_path = Cmd.get_request_path daily and summary_path = Cmd.get_request_path summary in
  let decoded_day_path = percent_decoded day_path
  and decoded_summary_path = percent_decoded summary_path in
  Alcotest.(check string) "Pulse and the daily aggregate issue the same GET"
    day_path (Cmd.get_request_path (Cmd.Get_tool_series (Tool_usage.selected Tool_usage.empty)));
  Alcotest.(check string) "the inspected tool and period reach the query"
    (Masc_tui_protocol.Wire_tool_series.path ~bucket:`Day ~since_hours:168 ~tool:"tool_execute" ())
    summary_path;
  let first, first_arrived = Eio.Promise.create () and second, second_arrived = Eio.Promise.create () in
  let release_daily, finish_daily = Eio.Promise.create () and release_summary, finish_summary = Eio.Promise.create () in
  let calls = ref 0 in
  let respond ~meth ~path:received =
    Alcotest.(check string) "GET" "GET" meth;
    incr calls;
    let generation = !calls in
    (match generation with
     | 1 -> Eio.Promise.resolve first_arrived (); Eio.Promise.await release_daily
     | 2 -> Eio.Promise.resolve second_arrived (); Eio.Promise.await release_summary
     | _ -> ());
    let generated_at = `Float (Float.of_int generation) in
    let decoded_received = percent_decoded received in
    if String.equal decoded_received decoded_day_path
       || String.equal decoded_received decoded_summary_path then
      (200, `Assoc [ "data", `Assoc [ "toolSeries", `Assoc [
        "generatedAt", generated_at;
        "total", `Assoc [
          "callCount", `Int 0;
          "failureCount", `Int 0;
          "failureClasses", `Assoc [
            "dependencyUnavailable", `Int 0;
            "policyRejection", `Int 0;
            "runtimeFailure", `Int 0;
            "workflowRejection", `Int 0;
            "operatorCancelled", `Int 0;
          ];
          "failureUnclassifiedCount", `Int 0;
          "deferredCount", `Int 0;
          "p50Ms", `Null;
          "p95Ms", `Null;
        ];
        "buckets", `List [`Assoc [ "start", `Float 0.; "callCount", `Int 0; "failureCount", `Int 0;
                                   "deferredCount", `Int 0; "p95Ms", `Null ]] ] ] ])
    else Alcotest.failf "unexpected request %s" received in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let get req = Cmd_executor.execute exec (Cmd.Http_get {epoch = Epoch.initial; req}) in
  let rec wait_for_publications n =
    let stats = Ui_bus.stats bus in
    if stats.queued_stream_events + stats.queued_snapshots + stats.total_coalesced_snapshots < n then
      (Eio.Time.sleep clock 0.001; wait_for_publications n) in
  get daily; Eio.Promise.await first;
  get summary; Eio.Promise.await second;
  List.iter get [daily; daily; summary; summary];
  Eio.Promise.resolve finish_daily (); wait_for_publications 2;
  Eio.Promise.resolve finish_summary (); wait_for_publications 4;
  Alcotest.(check int) "one original and one follow-up per query" 4 !calls;
  let replies = Ui_bus.drain bus |> List.filter_map (function
    | Ui_bus.Stream_event (Msg.Http_reply {reply = Msg.Reply_tool_series {result = Ok s; _}; _}) ->
      Some (Option.value ~default:"all" s.tool_filter, s.series.generated_at_unix)
    | _ -> None) in
  Alcotest.(check (list (pair string (float 0.)))) "deliver originals and follow-ups in order before one UI drain"
    ["all", 1.; "all", 3.; "tool_execute", 2.; "tool_execute", 4.] replies

let test_planning_retains_completed_tasks_across_refresh () =
  let module Wire_tasks = Masc_tui_protocol.Wire_tasks in
  let module Wire_goals = Masc_tui_protocol.Wire_goals in
  let first_started, start_first = Eio.Promise.create () in
  let first_released, release_first = Eio.Promise.create () in
  let second_started, start_second = Eio.Promise.create () in
  let second_released, release_second = Eio.Promise.create () in
  let planning_calls = ref 0 in
  let execution_calls = ref 0 in
  let respond ~meth ~path =
    Alcotest.(check string) "request method" "GET" meth;
    if String.equal path (Cmd.get_request_path Cmd.Get_planning) then begin
      incr planning_calls;
      let id = Printf.sprintf "g-%d" !planning_calls in
      let module Pg_t = Masc_tui_protocol.Planning_graphql_t in
      let module Pg_j = Masc_tui_protocol.Planning_graphql_j in
      let module Pg_norm = Masc_tui_protocol.Planning_graphql_normalize in
      let root : Pg_t.query_root =
        {
          Pg_t.planning =
            Pg_t.PlanningSnapshot
              {
                Pg_t.goals =
                  [
                    {
                      Pg_t.goal_id = id;
                      criterion_revision = "rev-1";
                      title = "Goal";
                      measure =
                        Pg_t.GoalDoneWhenMeasure
                          { Pg_t.condition = "One task" };
                      procedure = "Read the task";
                      due_date = None;
                      priority = 1;
                      phase = { Pg_t.kind = Pg_t.EXECUTING; resume_phase = None };
                      last_review_note = None;
                      last_review_at = None;
                      created_at = "2026-11-20T00:00:00Z";
                      updated_at = "2026-11-20T00:00:00Z";
                      criterion_review =
                        Pg_t.GoalCriterionReviewUnchecked
                          { Pg_t.unchecked = true };
                    };
                  ];
                task_backlog =
                  {
                    Pg_t.todo = 1;
                    claimed = 0;
                    in_progress = 0;
                    awaiting_verification = 0;
                    done_count = 0;
                    cancelled = 0;
                  };
              };
        }
      in
      ( 200
      , Pg_j.string_of_query_root root
        |> Yojson.Safe.from_string
        |> Pg_norm.wrap_graphql_data )
    end
    else if String.equal path Wire_tasks.execution_tasks_path then begin
      incr execution_calls;
      if !execution_calls = 1 then begin
        Eio.Promise.resolve start_first ();
        Eio.Promise.await first_released;
        let module Tg_t = Masc_tui_protocol.Tasks_graphql_t in
        let module Tg_j = Masc_tui_protocol.Tasks_graphql_j in
        let module Tg_norm = Masc_tui_protocol.Planning_graphql_normalize in
        let root : Tg_t.query_root =
          {
            Tg_t.tasks =
              Tg_t.TasksSnapshot
                {
                  Tg_t.current_tasks =
                    [
                      {
                        Tg_t.task_id = "t-1";
                        title = "Task";
                        description = "";
                        priority = 1;
                        created_at = "2026-11-20T00:00:00Z";
                        last_transition_at = "2026-11-20T00:00:00Z";
                        goal_id = Some "g-1";
                        lifecycle = Tg_t.TaskTodo { Tg_t.todo = true };
                        unanswered_rejection = None;
                      };
                    ];
                };
          }
        in
        ( 200
        , Tg_j.string_of_query_root root
          |> Yojson.Safe.from_string
          |> Tg_norm.wrap_graphql_data )
      end
      else begin
        Eio.Promise.resolve start_second ();
        Eio.Promise.await second_released;
        503, Yojson.Safe.from_string {|{"error":"Execution unavailable"}|}
      end
    end
    else Alcotest.failf "unexpected read %s" path
  in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let model = ref (Model.initial ~auth_session:Rbac.admin_session ()) in
  let terminal_reads = ref 0 in
  let get () =
    Cmd_executor.execute exec (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_planning })
  in
  let drain () =
    let apply msg = model := fst (Update.step ~now:(Clock.Mono.now ()) !model msg) in
    Ui_bus.drain bus
    |> List.iter (function
           | Ui_bus.Snapshot (_, msg) | Ui_bus.Stream_event msg ->
               (match msg with
               | Msg.Http_reply { reply = Msg.Reply_planning _; _ } ->
                   incr terminal_reads
               | _ -> ()) [@warning "-4"];
               apply msg
           | Ui_bus.Stream_gap _ -> ())
  in
  let goals () =
    Work_store.goals (!model).work |> List.map (fun (goal : Wire_goals.goal) -> goal.id)
  in
  let tasks () =
    Work_store.tasks (!model).work |> List.map (fun (task : Wire_tasks.task) -> task.id)
  in
  get ();
  Eio.Promise.await first_started;
  drain ();
  Alcotest.(check (list string)) "Goals arrive before the delayed Execution" ["g-1"] (goals ());
  get ();
  Eio.Promise.resolve release_first ();
  Eio.Promise.await second_started;
  drain ();
  Alcotest.(check (list string)) "the next Goals read survives the same drain" ["g-2"] (goals ());
  Alcotest.(check (list string)) "the previous terminal Task success survives" ["t-1"] (tasks ());
  (* RFC #55665 3.2: a re-read with no notice keeps the answer's freshness
     and records the call that is out. *)
  Alcotest.(check bool) "the previous Task stays as it was while the next Tasks call is out" true
    (match (!model).work.planning with
     | Observed.Value
         { freshness = Observed.Fresh; reading = Observed.Reading _; data = _; observed_at = _ } ->
         true
     | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported
     | Observed.Failed _ ->
         false);
  Eio.Promise.resolve release_second ();
  let rec await_failure () =
    drain ();
    if !terminal_reads < 2 then begin
      Eio.Time.sleep clock 0.001;
      await_failure ()
    end
  in
  await_failure ();
  Alcotest.(check (list string)) "failed refresh retains the last Task read" ["t-1"] (tasks ());
  Alcotest.(check bool) "the failed refresh marks the Task stale and keeps the failure" true
    (match (!model).work.planning with
     | Observed.Value
         { freshness = Observed.Stale; reading = Observed.Read_failed _; data = _; observed_at = _ } ->
         true
     | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported
     | Observed.Failed _ ->
         false);
  Alcotest.(check (list string)) "failed Execution leaves latest Goals intact" ["g-2"] (goals ())

let settle_sandbox_after_late_reply ~req ~current_response (model : Model.t) =
  let first, started = Eio.Promise.create () in
  let release, finish = Eio.Promise.create () in
  let calls = ref 0 in
  let respond ~meth ~path =
    Alcotest.(check string) "sandbox GET" "GET" meth;
    Alcotest.(check string) "sandbox path" (Cmd.get_request_path req) path;
    incr calls;
    if !calls = 1 then begin
      Eio.Promise.resolve started ();
      Eio.Promise.await release;
      503, `Assoc ["error", `String "old workspace"]
    end else current_response
  in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let old = Epoch.initial and current = Epoch.next Epoch.initial in
  let get epoch = Cmd_executor.execute exec (Cmd.Http_get { epoch; req }) in
  let rec published n =
    let stats = Ui_bus.stats bus in
    if stats.queued_snapshots + stats.total_coalesced_snapshots < n then
      (Eio.Time.sleep clock 0.001; published n)
  in
  get old;
  Eio.Promise.await first;
  get current;
  published 1;
  Eio.Promise.resolve finish ();
  published 2;
  List.fold_left (fun m -> function
    | Ui_bus.Snapshot (_, msg) -> fst (Update.step ~now:Clock.Mono.zero m msg)
    | Ui_bus.Stream_event _ | Ui_bus.Stream_gap _ -> m)
    { model with epoch = current } (Ui_bus.drain bus)

let sandbox_outcome ~requested ~returned typename =
  let model = Model.initial ~auth_session:Rbac.admin_session () in
  let now = Clock.Mono.zero in
  let infra = Infra_store.request_keeper_sandbox ~now ~keeper:requested model.infra in
  let body =
    `Assoc [
      "data", `Assoc [
        "keeperSandbox", `Assoc [
          "__typename", `String typename;
          "keeper", `String returned;
          "message", `String "fixture";
        ];
      ];
    ]
  in
  let settled =
    settle_sandbox_after_late_reply ~req:(Cmd.Get_keeper_sandbox { keeper = requested })
      ~current_response:(200, body) { model with infra }
  in
  let read = Infra_store.keeper_sandbox_read_for ~keeper:requested settled.infra in
  Alcotest.(check bool) "request settled" true (Option.is_none read.pending);
  read.observation

let test_keeper_sandbox_typed_outcomes () =
  let read = sandbox_outcome ~requested:"alpha" ~returned:"alpha" in
  Alcotest.(check bool) "Pending leaves the first observation open for a retry"
    true (read "KeeperSandboxPending" = Observed.unreported);
  Alcotest.(check bool) "NotFound confirms absence until invalidated"
    true (read "KeeperSandboxNotFound" = Observed.absent);
  List.iter
    (fun (typename, retryable) ->
      match read typename with
      | Observed.Failed failure ->
          Alcotest.(check bool) typename retryable failure.retryable
      | Observed.Value _ | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
          Alcotest.failf "%s did not report its failure" typename)
    [ "KeeperSandboxInvalidName", false; "KeeperSandboxUnavailable", true ];
  List.iter
    (fun typename ->
      match sandbox_outcome ~requested:"alpha" ~returned:"beta" typename with
      | Observed.Failed _ -> ()
      | Observed.Value _ | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
          Alcotest.failf "%s settled another Keeper's observation" typename)
    [ "KeeperSandboxPending"; "KeeperSandboxNotFound" ]

let test_keeper_sandbox_current_epoch_survives_late_reply () =
  let keeper = "alpha" and model = Model.initial ~auth_session:Rbac.admin_session () in
  let pending = { model with infra = Infra_store.request_keeper_sandbox ~now:Clock.Mono.zero ~keeper model.infra } in
  let zero_metrics =
    `Assoc
      [ "__typename", `String "SandboxToolMeasurement"; "coverage", `String "ALL_RECORDED"
      ; "stats", `Assoc
          [ "callCount", `Int 0; "failureCount", `Int 0; "deferredCount", `Int 0
          ; "failureUnclassifiedCount", `Int 0
          ; "p50Ms", `Null; "p95Ms", `Null; "maxMs", `Null
          ; ( "failureClasses"
            , `Assoc
                [ "dependencyUnavailable", `Int 0; "runtimeFailure", `Int 0
                ; "policyRejection", `Int 0; "workflowRejection", `Int 0
                ; "operatorCancelled", `Int 0 ] )
          ]
      ]
  in
  let body =
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "keeperSandbox"
              , `Assoc
                  [ "__typename", `String "KeeperSandboxFound"
                  ; "keeper", `String keeper
                  ; "probeState", `Null
                  ; ( "sandbox"
                    , `Assoc
                        [ "__typename", `String "SandboxSshUnboundKeeper"
                        ; "keeper", `String keeper
                        ; "backend", `String "remote_ssh"
                        ; "bindingState", `String "UNBOUND"
                        ; "remoteEndpoint", `Null
                        ; "toolMetrics24h", zero_metrics
                        ] )
                  ] )
            ] )
      ]
  in
  let settled = settle_sandbox_after_late_reply ~req:(Cmd.Get_keeper_sandbox { keeper }) ~current_response:(200, body) pending in
  let read = Infra_store.keeper_sandbox_read_for ~keeper settled.infra in
  Alcotest.(check bool) "the late old failure cannot strand the new read" true
    (Option.is_none read.pending
     && Option.exists (fun (detail : Masc_tui_protocol.Wire_infra.keeper_sandbox_response) ->
         String.equal detail.keeper keeper) (Observed.to_option read.observation))

let test_fleet_sandbox_current_denial_survives_late_reply () =
  let model = Model.initial ~auth_session:Rbac.admin_session () in
  let now = Clock.Mono.zero in
  let infra = Infra_store.apply_sandboxes ~observed_at:now
      (Tui_sandbox_fixture.fleet ["previous"]) model.infra in
  Alcotest.(check (option int)) "previous fleet row is present" (Some 1)
    (Option.map (fun (snapshot : Masc_tui_protocol.Wire_infra.sandboxes_snapshot) ->
         snapshot.docker_keepers_count) (Infra_store.sandbox_snapshot infra));
  let settled = settle_sandbox_after_late_reply ~req:Cmd.Get_sandboxes
      ~current_response:(403, `Assoc ["error", `String "current access denied"]) { model with infra } in
  Alcotest.(check bool) "current fleet denial clears the last inspected rows" true
    (match settled.infra.sandboxes with
     | Observed.Failed { retryable; _ } -> not retryable
     | Observed.Loading _ | Observed.Value _ | Observed.Absent | Observed.Unreported -> false)

let test_roster_replies_survive_an_older_epoch_finishing_last () =
  let older_read, accept_older = Eio.Promise.create () in
  let finish_older, release_older = Eio.Promise.create () in
  let calls = ref 0 in
  let req = Cmd.Get_keepers_roster in
  let respond ~meth ~path =
    Alcotest.(check string) "method" "GET" meth;
    Alcotest.(check string) "roster path" (Cmd.get_request_path req) path;
    incr calls;
    let total = !calls in
    if total = 1 then begin
      Eio.Promise.resolve accept_older ();
      Eio.Promise.await finish_older
    end;
    200,
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "keepers"
              , `Assoc
                  [ "observerInstanceId", `String "obs-1"
                  ; "members", `List []
                  ; "total", `Int total
                  ; "truncated", `Bool false
                  ; "name", `Null
                  ; "candle", `Null
                  ] )
            ] )
      ]
  in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let older = Epoch.initial in
  let current = Epoch.next older in
  let read epoch = Cmd_executor.execute exec (Cmd.Http_get { epoch; req }) in
  let rec wait_for_publications n =
    let stats = Ui_bus.stats bus in
    if stats.queued_snapshots + stats.total_coalesced_snapshots < n then begin
      Eio.Time.sleep clock 0.001;
      wait_for_publications n
    end
  in
  read older;
  Eio.Promise.await older_read;
  read current;
  wait_for_publications 1;
  Eio.Promise.resolve release_older ();
  wait_for_publications 2;
  let replies = Ui_bus.drain bus |> List.filter_map (function
    | Ui_bus.Snapshot (_, Msg.Http_reply { epoch;
        reply = Msg.Reply_keepers_roster { result = Ok (_, Some extras, _); _ } }) ->
        Some (Epoch.to_int epoch, extras.roster_total)
    | _ -> None) in
  Alcotest.(check (list (pair int (option int)))) "roster and extras keep their epoch"
    [ Epoch.to_int older, Some 1; Epoch.to_int current, Some 2 ]
    (List.sort Stdlib.compare replies)

let test_observer_reconnect_after_session_change () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 10. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let listener = Eio.Net.listen ~sw ~backlog:2 env#net
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let port = match Eio.Net.listening_addr listener with
    | `Tcp (_, p) -> p | `Unix _ -> Alcotest.fail "expected TCP" in
  let endpoint label =
    let raw_value = label ^ "." ^ String.make 64 'a' in
    let credential = Http_client.Session_cookie { raw_value; csrf_token = "fixture" } in
    Http_client.make_endpoint ~host:"127.0.0.1" ~port ~credential ()
  in
  let first = endpoint "first" and second = endpoint "second" in
  let io = Io_domain.start ~sw ~env in
  let hub = Sse_hub.create ~io ~clock:env#clock ~endpoint:first in
  let cold, on_cold = Eio.Promise.create () in
  let delivered = function
    | Sse_hub.Observer_handshake { needs_cold_resync = true; _ } ->
        if not (Eio.Promise.is_resolved cold) then Eio.Promise.resolve on_cold ()
    | Sse_hub.Observer_handshake _ | Sse_hub.Observer_delivery _ | Sse_hub.Freshness _
    | Sse_hub.Fleet_event _ | Sse_hub.Raw_frame _ -> ()
  in
  Fun.protect ~finally:(fun () -> Sse_hub.shutdown hub) (fun () ->
    (match Sse_hub.sync_streams hub ~on_event:delivered [ Sse_hub.Stream_spec.default_observer ] with
    | Ok _ -> () | Error reason -> Alcotest.fail reason);
    let rec accept_http_request () =
      let flow, _ = Eio.Net.accept ~sw listener in
      let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
      match Eio.Buf_read.peek_char reader with
      | None ->
          Eio.Flow.close flow;
          accept_http_request ()
      | Some _ -> flow, reader
    in
    let serve ~cookie ~cursor ~event_id ~rotate =
      let flow, reader = accept_http_request () in
      Fun.protect ~finally:(fun () -> Eio.Flow.close flow) (fun () ->
        let request = Eio.Buf_read.line reader in
        Alcotest.(check bool) "account Observer route" true
          (String.starts_with ~prefix:"GET /api/v1/auth/events " request);
        let headers = Eio.Buf_read.lines reader |> Seq.take_while (fun s -> s <> "")
          |> Seq.filter_map (fun line ->
            Option.map (fun i ->
              String.lowercase_ascii (String.sub line 0 i),
              String.trim (String.sub line (i + 1) (String.length line - i - 1)))
              (String.index_opt line ':'))
          |> List.of_seq in
        Alcotest.(check (option string)) "effective session" (Some cookie)
          (List.assoc_opt "cookie" headers);
        Alcotest.(check (option string)) "event ID belongs to the session"
          (Option.map string_of_int cursor) (List.assoc_opt "last-event-id" headers);
        Alcotest.(check (option string)) "instance always travels with its cursor"
          (Option.map (fun _ -> "workspace") cursor)
          (List.assoc_opt "x-masc-sse-instance-id" headers);
        if rotate then Sse_hub.update_endpoint hub second;
        let handshake, _ = Sse_wire.negotiate_observer ~instance_id:"workspace"
            ~current_event_id:event_id ~headers ~last_event_id:cursor in
        let response_headers = Sse_wire.observer_response_headers handshake
          |> List.map (fun (k,v) -> k ^ ": " ^ v ^ "\r\n") |> String.concat "" in
        let frame = Sse_wire.format_event ~id:event_id {|{"type":"board_changed"}|} in
        Eio.Flow.copy_string
          ("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
           ^ response_headers ^ "Connection: close\r\n\r\n" ^ frame) flow)
    in
    let cookie label = Http_client.session_cookie_name ^ "=" ^ label ^ "." ^ String.make 64 'a' in
    serve ~cookie:(cookie "first") ~cursor:None ~event_id:7 ~rotate:false;
    serve ~cookie:(cookie "first") ~cursor:(Some 7) ~event_id:8 ~rotate:true;
    serve ~cookie:(cookie "second") ~cursor:None ~event_id:9 ~rotate:false;
    Eio.Promise.await cold)

let test_sse_disconnect_uses_the_subscription_owner () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let listener =
    Eio.Net.listen ~sw ~backlog:2 env#net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port = match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "expected TCP listener"
  in
  let cli = match Cli_args.parse ~env:empty_env ~cwd:"/tmp" ["--port"; string_of_int port] with
    | Cli_args.Run cli -> cli
    | _ -> Alcotest.fail "expected fixture endpoint"
  in
  let io = Io_domain.start ~sw ~env in
  let hub = Sse_hub.create ~io ~clock:env#clock ~endpoint:(Local_operator_login.endpoint_of_cli cli) in
  let older = Epoch.initial in
  let current = Epoch.next older in
  let disconnected = ref [] in
  let deliver epoch = function
    | Sse_hub.Freshness { freshness = Health.Disconnected _; _ } ->
        disconnected := Epoch.to_int epoch :: !disconnected
    | _ -> ()
  in
  let sync epoch specs =
    match Sse_hub.sync_streams hub ~on_event:(deliver epoch) specs with
    | Ok _ -> ()
    | Error message -> Alcotest.fail message
  in
  Fun.protect ~finally:(fun () -> Sse_hub.shutdown hub) (fun () ->
    let desired = [ Sse_hub.Stream_spec.logs () ] in
    sync older desired;
    sync current [];
    sync current desired;
    Sse_hub.shutdown hub;
    Alcotest.(check (list int)) "unsubscribe and shutdown report to their original owners"
      [ Epoch.to_int older; Epoch.to_int current ]
      (List.rev !disconnected))

let test_machine_stream_pins_view_scope () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 5. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let listener =
    Eio.Net.listen ~sw ~backlog:2 env#net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port = match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port | `Unix _ -> Alcotest.fail "expected TCP listener" in
  let request_count = ref 0 in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec accept () =
      Eio.Net.accept_fork ~sw listener
        ~on_error:(function End_of_file -> () | exn -> raise exn) (fun flow _ ->
        let reader = Eio.Buf_read.of_flow flow ~max_size:4096 in
        (match String.split_on_char ' ' (Eio.Buf_read.line reader) with
        | ["GET"; "/api/v1/machines/stream?machine=dos"; _] -> ()
        | _ -> Alcotest.fail "expected machine stream GET");
        let headers = Eio.Buf_read.lines reader
          |> Seq.take_while (fun line -> line <> "") |> List.of_seq in
        let instance_headers = headers |> List.filter_map (fun line ->
          match String.split_on_char ':' line with
          | [name; value] when String.lowercase_ascii name = Sse_wire.instance_header ->
              Some (String.trim value)
          | _ -> None) in
        incr request_count;
        let frame data = Sse_wire.format_event ~event_type:"machine_frame" data in
        let expected, status, content_type, instance, body = match !request_count with
          | 1 -> [], "200 OK", "text/event-stream", "server.old", frame "old"
          | 2 -> ["server.old"], "200 OK", "text/event-stream", "server.new", frame "rejected"
          | 3 -> [], "200 OK", "text/event-stream", "server.new", frame "new"
          | 4 -> ["server.new"], "409 Conflict", "application/json", "server.new",
                 {|{"code":"observer_instance_changed"}|}
          | 5 -> [], "409 Conflict", "application/json", "server.new",
                 {|{"code":"workspace_mismatch","expected_instance":"server","observed_instance":"other"}|}
          | _ -> Alcotest.fail "a stopped machine view attempted another request" in
        Alcotest.(check (list string)) "only reconnect sends the exact pinned instance"
          expected instance_headers;
        Eio.Flow.copy_string (Printf.sprintf
          "HTTP/1.1 %s\r\nContent-Type: %s\r\n%s: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
          status content_type Sse_wire.instance_header instance (String.length body) body) flow);
      accept () in
    accept ());
  let io = Io_domain.start ~sw ~env in
  let endpoint = Http_client.make_endpoint ~host:"127.0.0.1" ~port () in
  let hub = Sse_hub.create ~io ~clock:env#clock ~endpoint in
  let module Machine = Masc_tui_protocol.Wire_machine_stream in
  let frames = Atomic.make [] in
  let on_event stop = function
    | Sse_hub.Raw_frame { frame; _ } -> Atomic.set frames (frame.data :: Atomic.get frames)
    | Sse_hub.Freshness
        { freshness = (Health.Disconnected { reason = Health.Http_status 409; _ }
                     | Health.Workspace_mismatch _) as rejection; _ } ->
        Eio.Promise.resolve stop rejection
    | _ -> () in
  let sync ~on_event specs = match Sse_hub.sync_streams hub ~on_event specs with
    | Ok diff -> diff | Error message -> Alcotest.fail message in
  let desired id = [ Sse_hub.Stream_spec.machine { Machine.source = Machine.Dos; id } ] in
  let start id =
    let stopped, stop = Eio.Promise.create () in
    ignore (sync ~on_event:(on_event stop) (desired id) : Sse_hub.sync_diff);
    Eio.Promise.await stopped in
  let expect_scope_rejection = function
    | Health.Disconnected { reason = Health.Http_status 409; _ } -> ()
    | _ -> Alcotest.fail "expected terminal view scope rejection" in
  Fun.protect ~finally:(fun () -> Sse_hub.shutdown hub) (fun () ->
    expect_scope_rejection (start 1);
    Alcotest.(check (list string)) "a different instance delivered no frame"
      ["old"] (List.rev (Atomic.get frames));
    let diff = sync ~on_event:ignore (desired 1) in
    Alcotest.(check int) "sync leaves a rejected view stopped" 0 (List.length diff.to_start);
    ignore (sync ~on_event:ignore [] : Sse_hub.sync_diff);
    expect_scope_rejection (start 2);
    Alcotest.(check (list string)) "a reopened view pins the new scope and stops on 409"
      ["old"; "new"] (List.rev (Atomic.get frames));
    ignore (sync ~on_event:ignore [] : Sse_hub.sync_diff);
    match start 3 with
    | Health.Workspace_mismatch { expected_instance; observed_instance } ->
        Alcotest.(check (pair string string)) "workspace refusal retains the global receipt"
          ("server", "other") (expected_instance, observed_instance)
    | _ -> Alcotest.fail "expected workspace mismatch receipt")

let test_sse_hub_stops_on_permanent_4xx () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 5. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let listener =
    Eio.Net.listen ~sw ~backlog:2 env#net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "expected TCP listener"
  in
  let request_count = Atomic.make 0 in
  Eio.Fiber.fork_daemon ~sw (fun () ->
      let rec accept () =
        Eio.Net.accept_fork ~sw listener
          ~on_error:(function End_of_file -> () | exn -> raise exn)
          (fun flow _ ->
            let reader = Eio.Buf_read.of_flow flow ~max_size:4096 in
            ignore (Eio.Buf_read.line reader : string);
            Eio.Buf_read.lines reader
            |> Seq.take_while (fun line -> line <> "")
            |> Seq.iter ignore;
            let n = Atomic.fetch_and_add request_count 1 + 1 in
            let status, body =
              match n with
              | 1 -> ("404 Not Found", {|{"error":"not_found"}|})
              | 2 -> ("403 Forbidden", {|{"error":"forbidden"}|})
              | _ -> Alcotest.fail "permanent 4xx stream must not reconnect"
            in
            Eio.Flow.copy_string
              (Printf.sprintf
                 "HTTP/1.1 %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
                 status (String.length body) body)
              flow);
        accept ()
      in
      accept ());
  let io = Io_domain.start ~sw ~env in
  let endpoint = Http_client.make_endpoint ~host:"127.0.0.1" ~port () in
  let hub = Sse_hub.create ~io ~clock:env#clock ~endpoint in
  let run_and_expect spec expected_status =
    let stopped, resolve_stopped = Eio.Promise.create () in
    let reconnecting = Atomic.make false in
    let on_event = function
      | Sse_hub.Freshness { freshness = Health.Reconnecting _; _ } ->
          Atomic.set reconnecting true
      | Sse_hub.Freshness { freshness = Health.Disconnected { reason; _ }; _ } ->
          if not (Eio.Promise.is_resolved stopped) then
            Eio.Promise.resolve resolve_stopped reason
      | Sse_hub.Freshness
          {
            freshness =
              ( Health.Connecting | Health.Live _ | Health.Stale _
              | Health.Workspace_mismatch _ );
            _;
          }
      | Sse_hub.Observer_handshake _ | Sse_hub.Observer_delivery _
      | Sse_hub.Fleet_event _ | Sse_hub.Raw_frame _ ->
          ()
    in
    (match Sse_hub.sync_streams hub ~on_event [ spec ] with
    | Ok _ -> ()
    | Error message -> Alcotest.fail message);
    let reason = Eio.Promise.await stopped in
    Alcotest.(check bool) "no Reconnecting emitted on permanent 4xx" false
      (Atomic.get reconnecting);
    (match reason with
    | Health.Http_status actual ->
        Alcotest.(check int) "terminal Disconnected carries HTTP status"
          expected_status actual
    | Health.Connect_refused | Health.Timeout | Health.Timeout_detail _
    | Health.Stream_eof | Health.Protocol_error _ | Health.Other_io _ ->
        Alcotest.fail "expected Health.Http_status disconnect reason");
    let diff =
      match Sse_hub.sync_streams hub ~on_event [ spec ] with
      | Ok d -> d
      | Error message -> Alcotest.fail message
    in
    Alcotest.(check int) "unchanged sync does not restart rejected stream" 0
      (List.length diff.to_start);
    ignore
      (Sse_hub.sync_streams hub ~on_event:ignore []
        : (Sse_hub.sync_diff, string) result)
  in
  Fun.protect
    ~finally:(fun () -> Sse_hub.shutdown hub)
    (fun () ->
      run_and_expect (Sse_hub.Stream_spec.logs ()) 404;
      run_and_expect Sse_hub.Stream_spec.model_metrics 403;
      Alcotest.(check int) "exactly 2 total HTTP attempts (zero retries)" 2
        (Atomic.get request_count))

let test_queue_drawer_walks_all_http_pages () =
  let alpha = "alpha" and beta = "beta" and stalled = "stalled" in
  let start keeper = "/api/v1/keepers/" ^ keeper ^ "/chat/operations?state=queued" in
  let after keeper sequence = start keeper ^ "&after_sequence=" ^ string_of_int sequence in
  let operation prefix number sequence =
    `Assoc ["operation_id", `String (Printf.sprintf "%s-%d" prefix number);
            "sequence", `String (string_of_int sequence); "state", `String "Queued";
            "input", `Assoc ["message", `String "queued input"]] in
  let page ?(running_batch = `Null) rows =
    `Assoc ["schema", `String "masc.keeper_chat_operations.list.v1"; "state", `String "Queued";
            "operations", `List rows; "running_batch", running_batch] in
  let running_batch = `Assoc ["execution_id", `String "alpha-batch"; "member_count", `Int 2] in
  let first_page = List.init 100 (fun n -> operation alpha (n + 1) (n + 1)) in
  (* Operation 2 moves to the tail after the first page was read. *)
  let next_page = [operation alpha 101 101; operation alpha 102 102; operation alpha 103 103;
                   operation alpha 2 104] in
  let expected_first = List.init 100 (fun i -> Printf.sprintf "alpha-%d" (i + 1)) in
  let expected_all =
    List.filter ((<>) "alpha-2") expected_first @ ["alpha-101"; "alpha-102"; "alpha-103"; "alpha-2"] in
  let beta_size = 5_001 in
  let rec beta_pages_from sequence =
    let path = if sequence = 0 then start beta else after beta sequence in
    let count = min 100 (beta_size - sequence) in
    if count = 0 then [path, page []]
    else
      let rows = List.init count (fun i ->
        let n = sequence + i + 1 in operation beta n n) in
      (path, page rows) :: beta_pages_from (sequence + count) in
  let beta_pages = beta_pages_from 0 in
  let expected_beta = List.init beta_size (fun i -> Printf.sprintf "beta-%d" (i + 1)) in
  let seen = ref [] and alpha_reads = ref 0 in
  let held, hold = Eio.Promise.create () and release, resume = Eio.Promise.create () in
  let respond ~meth ~path =
    if meth <> "GET" then Alcotest.failf "unexpected HTTP method %s" meth;
    seen := path :: !seen;
    if path = start alpha then (incr alpha_reads; 200, page ~running_batch first_page)
    else if path = after alpha 100 then
      (match !alpha_reads with
       | 1 -> 503, `Assoc []
       | 2 -> Eio.Promise.resolve hold (); Eio.Promise.await release; 503, `Assoc []
       | _ -> 200, page next_page)
    else if path = after alpha 104 then 200, page []
    else if path = start stalled || path = after stalled 1 then
      200, page [operation stalled 1 1]
    else match List.assoc_opt path beta_pages with
      | Some body -> 200, body
      | None -> Alcotest.failf "unexpected queue path %s" path in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let model = ref (Model.initial ~auth_session:Rbac.admin_session ()) in
  let dispatch keeper action =
    let m = { !model with drafts = Drafts.set_active_keeper keeper !model.drafts } in
    let next, cmds = Update.execute_action ~now:(Clock.Mono.now ()) m action in
    model := next;
    match List.filter (function Cmd.Http_get { req = Cmd.Get_chat_queue { keeper = k }; _ } ->
               String.equal k keeper | _ -> false) (Cmd.flatten cmds) with
    | [cmd] -> Cmd_executor.execute exec cmd
    | _ -> Alcotest.fail "expected the drawer to issue one queue read" in
  let rec await_reply keeper accept =
    let found = List.fold_left (fun found -> function
      | Ui_bus.Snapshot (_, (Msg.Http_reply { reply = Msg.Reply_chat_queue r; _ } as msg)) ->
          let next, _ = Update.step ~now:(Clock.Mono.now ()) !model msg in
          model := next; (String.equal keeper r.keeper && accept r.result) || found
      | _ -> found) false (Ui_bus.drain bus) in
    if not found then (Eio.Time.sleep clock 0.001; await_reply keeper accept) in
  let queue keeper = fst (Model.drawer_queue ~keeper !model) in
  let ids keeper = List.map (fun (row : Masc_tui_protocol.Wire_chat_operations.chat_operation) ->
      Keeper_chat_operation.Operation_id.to_string row.id) (queue keeper).operations in
  let complete = function Some (Ok ()) -> true | _ -> false in
  let failed = function Some (Error (Msg.Http_error {status=503; _})) -> true | _ -> false in
  dispatch alpha Masc_tui_keymap.Keymap.Open_queue_context;
  await_reply alpha failed;
  Alcotest.(check (list string)) "a second-page error retains every first-page id" expected_first (ids alpha);
  let batch keeper =
    Option.map (fun (batch : Masc_tui_protocol.Wire_chat_operations.running_chat_batch) ->
        (Keeper_chat_operation.Operation_id.to_string batch.execution_id, batch.member_count))
      (queue keeper).running_batch
  in
  Alcotest.(check (option (pair string int))) "a partial reply retains the first-page execution"
    (Some ("alpha-batch", 2)) (batch alpha);
  Alcotest.(check bool) "the partial inventory remains explicitly failed" true
    (match (queue alpha).read with Observed.Failed { retryable = true; _ } -> true | _ -> false);
  dispatch alpha Masc_tui_keymap.Keymap.Refresh;
  Eio.Promise.await held;
  await_reply alpha Option.is_none;
  dispatch beta Masc_tui_keymap.Keymap.Refresh;
  await_reply beta complete;
  Alcotest.(check bool) "another Keeper receives all 5,001 ordered operation IDs" true
    (ids beta = expected_beta);
  dispatch alpha Masc_tui_keymap.Keymap.Refresh;
  await_reply alpha complete;
  Alcotest.(check (list string)) "all 103 durable ids include the operation moved across pages once"
    expected_all (ids alpha);
  Alcotest.(check (option (pair string int))) "later pages preserve the first-page execution"
    (Some ("alpha-batch", 2)) (batch alpha);
  Alcotest.(check (option (pair string int))) "running batch belongs to the requested Keeper"
    None (batch beta);
  Eio.Promise.resolve resume ();
  await_reply alpha failed;
  Alcotest.(check bool) "an older deferred failure leaves the newer complete read intact" true
    (Observed.to_option (queue alpha).read = Some () && ids alpha = expected_all);
  Alcotest.(check bool) "refreshing alpha preserves beta" true (ids beta = expected_beta);
  dispatch stalled Masc_tui_keymap.Keymap.Refresh;
  await_reply stalled (function Some (Error (Msg.Decode_error _)) -> true | _ -> false);
  Alcotest.(check (list string)) "a repeated cursor stops with the last valid inventory"
    ["stalled-1"] (ids stalled);
  Alcotest.(check (list string)) "the actual HTTP requests advance by returned sequence and refresh from the beginning"
    ([start alpha; after alpha 100; start alpha; after alpha 100] @ List.map fst beta_pages
     @ [start alpha; after alpha 100; after alpha 104; start stalled; after stalled 1])
    (List.rev !seen)

let test_bus_key_hash_and_stream_frames () =
  (* Logs cursors coalesce within their subscription generation. *)
  let older = Epoch.initial in
  let current = Epoch.next older in
  let freshness_key epoch since_seq =
    Executor_bus.Key_freshness (epoch, Subscriptions.Stream_logs { since_seq })
  in
  let k1 = freshness_key current None in
  let k2 = freshness_key current (Some 42) in
  Alcotest.(check bool) "Stream_logs keys equal" true
    (Executor_bus.equal_bus_key k1 k2);
  Alcotest.(check int) "Stream_logs hashes equal"
    (Executor_bus.hash_bus_key k1)
    (Executor_bus.hash_bus_key k2);
  let bus = Executor_bus.create_bus () in
  Ui_bus.publish_snapshot bus ~key:k1
    (Msg.Sse_freshness
       {
         epoch = current;
         stream = Subscriptions.Stream_logs { since_seq = None };
         freshness = Health.Connecting;
       });
  Ui_bus.publish_snapshot bus ~key:k2
    (Msg.Sse_freshness
       {
         epoch = current;
         stream = Subscriptions.Stream_logs { since_seq = Some 42 };
         freshness = Health.Live { last_event_ns = Clock.Mono.zero; revision = 5 };
       });
  Ui_bus.publish_snapshot bus ~key:(freshness_key older None)
    (Msg.Sse_freshness
       {
         epoch = older;
         stream = Subscriptions.Stream_logs { since_seq = None };
         freshness = Health.Connecting;
       });
  let revisions =
    Ui_bus.drain bus
    |> List.filter_map (function
      | Ui_bus.Snapshot (_, Msg.Sse_freshness
          { epoch; freshness = Health.Live { revision; _ }; _ })
        when Epoch.equal epoch current -> Some revision
      | _ -> None)
  in
  Alcotest.(check int) "only the current generation's keys coalesced" 1
    (Ui_bus.stats bus).total_coalesced_snapshots;
  Alcotest.(check (list int)) "later old connection state cannot replace Live"
    [ 5 ] revisions;

  let bus = Executor_bus.create_bus ~stream_capacity:1 () in
  let publish_freshness ~epoch freshness =
    Hub_messages.decode_hub_event_msgs ~epoch
      ~observed_at:Clock.Mono.zero
      (Sse_hub.Freshness { stream = Sse_hub.Stream_spec.Logs { since_seq = None }; freshness })
    |> Hub_messages.publish_hub_messages bus
  in
  let mismatch =
    Health.Workspace_mismatch { expected_instance = "expected"; observed_instance = "other" }
  in
  publish_freshness ~epoch:current mismatch;
  publish_freshness ~epoch:current Health.Connecting;
  Ui_bus.publish_stream bus (Msg.Stream_gap 1);
  let receipt =
    List.find_map (function
      | Ui_bus.Stream_event (Msg.Sse_freshness
          { epoch; freshness = Health.Workspace_mismatch _; _ } as msg)
        when Epoch.equal epoch current -> Some msg
      | _ -> None) (Ui_bus.drain bus)
  in
  let model = { (Model.initial ~auth_session:Rbac.admin_session ()) with epoch = current } in
  let receive = Update.step ~now:Clock.Mono.zero model in
  (match receipt with
  | None -> Alcotest.fail "a new status and a stream burst erased the workspace mismatch"
  | Some msg ->
      let next, commands = receive msg in
      Alcotest.(check bool) "a current rejection from an inactive view starts a handshake"
        true (List.mem (Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_health })
                (Cmd.flatten commands)));
  let _, old_commands =
    receive (Msg.Sse_freshness
      { epoch = older; stream = Subscriptions.Stream_logs { since_seq = None };
        freshness = mismatch })
  in
  Alcotest.(check int) "the older workspace rejection starts no handshake" 0
    (List.length old_commands);

  let module Machine = Masc_tui_protocol.Wire_machine_stream in
  let subscription = { Machine.source = Machine.Dos; id = 1 } in
  let stream = (Sse_hub.Stream_spec.machine subscription).kind in
  Alcotest.(check string) "the DOS view opens the shared machine endpoint"
    "/api/v1/machines/stream?machine=dos" (Sse_hub.Stream_spec.path stream);
  let publish_machine event =
    Hub_messages.decode_hub_event_msgs ~epoch:current ~observed_at:Clock.Mono.zero event
    |> Hub_messages.publish_hub_messages bus
  in
  let publish_frame_data data =
    publish_machine (Sse_hub.Raw_frame
       { stream; name = Some "machine_frame"; frame = { Sse_wire.id = None; data } })
  in
  (* #49804: a frame names its PNG blob; the picture is read from the screen
     route. *)
  let publish_frame count =
    let data =
      Printf.sprintf
        {|{"source_kind":"dos_capture","state":"changed","incarnation":"worker","change_count":%d,"screen":{"format":"png","width":1,"height":1,"png":{"uri":"lane-png:%d","sha256":"%d"}}}|}
        count count count
    in
    publish_frame_data data
  in
  publish_frame 1;
  publish_frame 2;
  let latest_frames =
    Ui_bus.drain bus
    |> List.filter_map (function
      | Ui_bus.Snapshot (_, Msg.Sse_event
          { event = Msg.Sse_machine_publication (_, Machine.Frame frame); _ }) ->
          Some frame.change_count
      | _ -> None)
  in
  Alcotest.(check (list int))
    "queued machine frames coalesce to the most recent announcement" [ 2 ] latest_frames;
  Alcotest.(check string) "the screen route path names the capture source"
    "/api/v1/lane-addons/live/screen.png?source_kind=dos_capture" (Machine.screen_path Machine.Dos);
  let green_png = "\137\080\078\071\013\010\026\010\000\000\000\013\073\072\068\082\000\000\000\001\000\000\000\001\008\002\000\000\000\144\119\083\222\000\000\000\012\073\068\065\084\120\156\099\096\248\207\000\000\002\002\001\000\123\009\129\120\000\000\000\000\073\069\078\068\174\066\096\130" in
  Alcotest.(check (result string string)) "the screen route's PNG decodes to its RGBA pixels"
    (Ok "\000\255\000\255")
    (Result.map (fun (image : Masc_tui_term.Png_decode.rgba_image) -> Bytes.to_string image.rgba)
       (Machine.decode_screen green_png));
  let check_unavailable message invalidate =
    publish_frame 3;
    invalidate ();
    let pending_machine_states =
      Ui_bus.drain bus
      |> List.filter_map (function
        | Ui_bus.Snapshot (_, Msg.Sse_event
            { event = Msg.Sse_machine_publication (_, latest); _ }) -> Some latest
        | _ -> None)
    in
    Alcotest.(check bool) message true (pending_machine_states = [Machine.Unavailable])
  in
  check_unavailable "a reconnect refusal clears an undrained frame" (fun () ->
    publish_machine (Sse_hub.Freshness
      { stream; freshness = Health.Reconnecting
          { last_live_ns = None; attempt = 1; reason = Health.Http_status 403 } }));
  check_unavailable "a scope conflict clears an undrained frame" (fun () ->
    publish_machine (Sse_hub.Freshness
      { stream; freshness = Health.Disconnected
          { since_ns = Clock.Mono.zero; reason = Health.Http_status 409 } }));
  check_unavailable "a malformed refreshed frame clears an undrained frame" (fun () ->
    publish_frame_data {|{"state":"changed"}|});
  check_unavailable "a frame that carries pixels instead of naming its PNG is refused" (fun () ->
    publish_frame_data
      {|{"source_kind":"dos_capture","state":"changed","incarnation":"worker","change_count":4,"screen":{"format":"png","width":1,"height":1,"png_base64":"iVBORw0KGgo="}}|});

  (* /api/v1/dashboard/logs/stream sends newest-first batch frames
     {"reset": true, "entries": [seq=2, seq=1]}; the frame reaches the store
     whole, reset flag included. *)
  let batch_json =
    {|{"reset":true,"entries":[{"seq":2,"ts":"2026-11-22T00:00:02Z","level":"WARN","source":"server","module":"Http","message":"second"},{"seq":1,"ts":"2026-11-22T00:00:01Z","level":"INFO","source":"server","module":"Http","message":"first"}]}|}
  in
  let log_msgs =
    Hub_messages.decode_hub_event_msgs ~epoch:Epoch.initial
      ~observed_at:Clock.Mono.zero
      (Sse_hub.Raw_frame
         {
           stream = Sse_hub.Stream_spec.Logs { since_seq = None };
           name = None;
           frame = { Sse_wire.id = None; data = batch_json };
         })
  in
  let seqs =
    List.filter_map
      (fun (delivery, msg) ->
        match delivery, msg with
        | ( Hub_messages.Hub_event
          , Msg.Sse_event
              { event = Msg.Sse_log_frame { reset = true; entries }; _ } ) ->
            Some
              (List.map
                 (fun (e : Masc_tui_protocol.Wire_infra.system_log_entry) -> e.seq)
                 entries)
        | Hub_messages.Hub_event, Msg.Sse_event { event = Msg.Sse_log_frame { reset = false; _ }; _ }
          ->
            None
        | (Hub_messages.Hub_snapshot _ | Hub_messages.Hub_receipt), _ -> None
        | ( Hub_messages.Hub_event
          , ( Msg.Sse_event
                {
                  event =
                    ( Msg.Sse_observer_handshake _
                    | Msg.Sse_observer_delivery _
                    | Msg.Sse_fleet _
                    | Msg.Sse_models_metrics_snapshot _
                    | Msg.Sse_tool_series _
                    | Msg.Sse_machine_publication _ );
                  _;
                }
            | Msg.Boot
            | Msg.Key_event _
            | Msg.Paste_text _
            | Msg.Mouse_event _
            | Msg.Terminal_focus _
            | Msg.Resize _
            | Msg.Tick _
            | Msg.Server_health_result _
            | Msg.Server_start_result _
            | Msg.Http_reply _
            | Msg.Sse_freshness _
            | Msg.Chat_stream_chunk _
            | Msg.Chat_stream_done _
            | Msg.Chat_stream_decode_warning _
            | Msg.Memory_diagram_progressed _
            | Msg.Memory_diagram_rendered _
            | Msg.Github_login_chunk _
            | Msg.Github_login_done _
            | Msg.Setup_login_output _
            | Msg.Setup_login_input_ready _
            | Msg.Models_told _
  | Msg.Attachment_uploaded _
  | Msg.Inspector_image_fetched _
            | Msg.Voice_event _
            | Msg.Stream_gap _ ) ) ->
            None)
      log_msgs
  in
  Alcotest.(check (list (list int))) "one reset frame, newest first" [ [ 2; 1 ] ]
    seqs;

  (* A model metrics frame for another window (the server's unbucketed
     30-minute default) never replaces the 24h chart and is reported as a
     skipped frame instead of vanishing. *)
  let model_metrics_agg =
    {|{"window_minutes":30,"bucket_minutes":0,"total_entries":0,"total_error_entries":0,"models":[]}|}
  in
  let agg_msgs =
    Hub_messages.decode_hub_event_msgs ~epoch:Epoch.initial
      ~observed_at:Clock.Mono.zero
      (Sse_hub.Raw_frame
         {
           stream = Sse_hub.Stream_spec.Model_metrics;
           name = None;
           frame = { Sse_wire.id = None; data = model_metrics_agg };
         })
  in
  Alcotest.(check bool) "other-window model metrics frame is reported, not applied" true
    (match agg_msgs with
    | [ ( Hub_messages.Hub_event
        , Msg.Sse_event
            {
              event =
                Msg.Sse_observer_delivery
                  { decoded = Masc_tui_protocol.Wire_observer.Undecodable _; _ };
              _;
            } ) ] ->
        true
    | _ -> false);

  (* The tool series stream answers a failed read with {"error": detail} and
     ends; the skipped frame names the server's detail. *)
  let tool_error_msgs =
    Hub_messages.decode_hub_event_msgs ~epoch:Epoch.initial
      ~observed_at:Clock.Mono.zero
      (Sse_hub.Raw_frame
         {
           stream = Sse_hub.Stream_spec.Tool_metrics_series;
           name = None;
           frame =
             { Sse_wire.id = None; data = {|{"error":"metrics store locked"}|} };
         })
  in
  Alcotest.(check bool) "tool series error frame names the server's detail" true
    (match tool_error_msgs with
    | [ ( Hub_messages.Hub_event
        , Msg.Sse_event
            {
              event =
                Msg.Sse_observer_delivery
                  { decoded = Masc_tui_protocol.Wire_observer.Undecodable reason; _ };
              _;
            } ) ] ->
        String.equal reason "tool series stream: metrics store locked"
    | _ -> false);

  (* v2.5: bucketed model metrics SSE frame decodes into Sse_models_metrics_snapshot *)
  let model_metrics_bucketed =
    {|{"window_minutes":1440,"bucket_minutes":60,"total_entries":10,"total_error_entries":0,"models":[]}|}
  in
  let bucket_msgs =
    Hub_messages.decode_hub_event_msgs ~epoch:Epoch.initial
      ~observed_at:Clock.Mono.zero
      (Sse_hub.Raw_frame
         {
           stream = Sse_hub.Stream_spec.Model_metrics;
           name = None;
           frame = { Sse_wire.id = None; data = model_metrics_bucketed };
         })
  in
  Alcotest.(check int) "bucketed model metrics frame emits 1 msg" 1
    (List.length bucket_msgs);
  (match snd (List.hd bucket_msgs) with
  | Msg.Sse_event
      {
        event =
          Msg.Sse_models_metrics_snapshot
            { window_minutes = 1440; bucket_minutes = 60; _ };
        _;
      } ->
      ()
  | Msg.Sse_event
      {
        event =
          ( Msg.Sse_models_metrics_snapshot _
          | Msg.Sse_observer_handshake _
          | Msg.Sse_observer_delivery _
          | Msg.Sse_fleet _
          | Msg.Sse_tool_series _
          | Msg.Sse_machine_publication _
          | Msg.Sse_log_frame _ );
        _;
      }
  | Msg.Boot
  | Msg.Key_event _
  | Msg.Paste_text _
  | Msg.Mouse_event _
  | Msg.Terminal_focus _
  | Msg.Resize _
  | Msg.Tick _
  | Msg.Server_health_result _
  | Msg.Server_start_result _
  | Msg.Http_reply _
  | Msg.Sse_freshness _
  | Msg.Chat_stream_chunk _
  | Msg.Chat_stream_done _
  | Msg.Chat_stream_decode_warning _
  | Msg.Memory_diagram_progressed _
  | Msg.Memory_diagram_rendered _
  | Msg.Github_login_chunk _
  | Msg.Github_login_done _
  | Msg.Setup_login_output _
  | Msg.Setup_login_input_ready _
  | Msg.Models_told _
  | Msg.Attachment_uploaded _
  | Msg.Inspector_image_fetched _
  | Msg.Voice_event _
  | Msg.Stream_gap _ ->
      Alcotest.fail "expected Sse_models_metrics_snapshot");

  (* P1-6: /health readiness check distinguishes ready=false from ready=true. *)
  Alcotest.(check bool) "health ready=false is not ready" false
    (Owned_local_server.is_health_body_ready
       {|{"ok":true,"ready":false,"status":"starting","version":"0.1.0"}|});
  Alcotest.(check bool) "health ok=false is not ready" false
    (Owned_local_server.is_health_body_ready
       {|{"ok":false,"ready":true,"status":"degraded","version":"0.1.0"}|});
  Alcotest.(check bool) "health ok=true ready=true is ready" true
    (Owned_local_server.is_health_body_ready
       {|{"ok":true,"ready":true,"status":"ok","version":"0.1.0","account_mode":"Multi_account"}|})

let test_setup_login_stream_error_and_single_delivery () =
  let sse_frame json = "data: " ^ json ^ "\n\n" in
  let running_json =
    {|{"login_id":"login-001","integration_id":"vibe_acp","status":"running","account":"keyring_host"}|}
  in
  let complete_json =
    {|{"login_id":"login-001","integration_id":"vibe_acp","status":"complete","account":"keyring_host","authentication":"login_completed"}|}
  in
  let failed_json =
    {|{"login_id":"login-001","integration_id":"vibe_acp","status":"failed"}|}
  in
  let collect ~stream =
    let emitted = ref [] in
    Cmd_streams.run_setup_login_stream
      ~on_interrupted:(fun ~login_id:_ err -> emitted := Error err :: !emitted)
      ~publish:(fun res -> emitted := res :: !emitted)
      ~stream ();
    List.rev !emitted
  in
  (* 1. SSE error after non-terminal "running" receipt MUST propagate Error *)
  let err_after_running =
    collect ~stream:(fun ~on_chunk ->
        on_chunk (sse_frame running_json);
        Error (Msg.Transport (Health.Other_io "connection reset")))
  in
  Alcotest.(check int) "running + stream error emits 2 events" 2
    (List.length err_after_running);
  (match err_after_running with
  | [ Ok r; Error (Msg.Transport (Health.Other_io msg)) ] ->
      Alcotest.(check string) "first event is running receipt" "running" r.status;
      Alcotest.(check string) "second event propagates stream error"
        "connection reset" msg
  | _ ->
      Alcotest.fail
        "expected [Ok running; Error Transport] when SSE drops after running");
  (* 2. Normal "running" -> "complete" stream emits "complete" EXACTLY ONCE *)
  let normal =
    collect ~stream:(fun ~on_chunk ->
        on_chunk (sse_frame running_json);
        on_chunk (sse_frame complete_json);
        Ok ())
  in
  Alcotest.(check int) "running -> complete emits exactly 2 events (no duplicate complete)" 2
    (List.length normal);
  (match normal with
  | [ Ok r1; Ok r2 ] ->
      Alcotest.(check string) "first is running" "running" r1.status;
      Alcotest.(check string) "second is complete" "complete" r2.status
  | _ -> Alcotest.fail "expected [Ok running; Ok complete]");
  (* 3. Terminal receipt followed by post-terminal transport error preserves terminal receipt once *)
  let after_terminal_err =
    collect ~stream:(fun ~on_chunk ->
        on_chunk (sse_frame running_json);
        on_chunk (sse_frame failed_json);
        Error (Msg.Transport Health.Stream_eof))
  in
  Alcotest.(check int) "terminal failed suppresses trailing EOF error" 2
    (List.length after_terminal_err);
  (match after_terminal_err with
  | [ Ok r1; Ok r2 ] ->
      Alcotest.(check string) "first is running" "running" r1.status;
      Alcotest.(check string) "second is terminal failed" "failed" r2.status
  | _ -> Alcotest.fail "expected [Ok running; Ok failed]");
  (* 4. Empty clean stream close emits Decode_error *)
  let empty_ok = collect ~stream:(fun ~on_chunk:_ -> Ok ()) in
  (match empty_ok with
  | [ Error (Msg.Decode_error _) ] -> ()
  | _ -> Alcotest.fail "expected single Decode_error on empty login stream")

let test_setup_login_interruption_closes_owned_input () =
  let now = Clock.Mono.zero in
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let model = ref { initial with nav = { initial.nav with overlay = Some Nav.Account } } in
  let send msg = let next, _ = Update.step ~now !model msg in model := next in
  let reply msg = send (Msg.Http_reply { epoch = !model.epoch; reply = msg }) in
  let frames = ref [] in
  let interrupted ~login_id error =
    frames := (login_id, error) :: !frames;
    reply (Msg.Reply_setup_login_interrupted
             { attempt = !model.runtime.setup_login_attempt; login_id; error })
  in
  let on_input_ready ~login_id =
    send (Msg.Setup_login_input_ready
            { epoch = !model.epoch; attempt = !model.runtime.setup_login_attempt; login_id })
  in
  let input_is_open id =
    Option.equal Nav.equal_overlay !model.nav.overlay
      (Some (Nav.Inline_action (Nav.Setup_login_input_form { login_id = id })))
    && !model.runtime.setup_login_input_ready
  in
  let event name data = "event: " ^ name ^ "\ndata: " ^ data ^ "\n\n" in
  Cmd_streams.run_setup_login_stream ~on_interrupted:interrupted ~on_input_ready
    ~publish:(fun result ->
      reply
        (Msg.Reply_setup_login_receipt
           { origin = Msg.Login_stream { attempt = !model.runtime.setup_login_attempt };
             result }))
    ~stream:(fun ~on_chunk ->
      on_chunk (event "started" {|{"login_id":"one","integration_id":"codex_cli","status":"running"}|});
      on_chunk "event: input_";
      on_chunk "ready\r\ndata: {}\r\n\r\n";
      let open Masc_tui_keymap.Keymap.Input in
      send (Msg.Key_event { key = Char "e"; mods = { ctrl = false; alt = false; shift = false } });
      Alcotest.(check bool) "the live login owns the input form" true (input_is_open "one");
      interrupted ~login_id:"older" (Msg.Transport Health.Stream_eof);
      Alcotest.(check bool) "a late interruption preserves another login's input" true (input_is_open "one");
      Ok ()) ();
  Alcotest.(check bool) "clean EOF emits one interruption for the observed login" true
    (!frames = [ ("one", Msg.Transport Health.Stream_eof); ("older", Msg.Transport Health.Stream_eof) ]);
  Alcotest.(check bool) "EOF clears input readiness and the owned modal" true
    (not !model.runtime.setup_login_input_ready && !model.inline_modal = None
     && Option.equal Nav.equal_overlay !model.nav.overlay (Some Nav.Account));
  Alcotest.(check bool) "EOF preserves the last server receipt" true
    (Option.fold ~none:false ~some:(fun (r : Masc_tui_protocol.Wire_setup_login.setup_login_receipt) ->
      r.login_id = "one" && r.status = "running")
      !model.runtime.setup_login)

let test_setup_login_stream_output_auth_url_input_ready_and_oauth_tick_gate () =
  let sse_event name json = "event: " ^ name ^ "\ndata: " ^ json ^ "\n\n" in
  let started_json =
    {|{"login_id":"login-042","integration_id":"codex_cli","status":"running","account":"keyring_host"}|}
  in
  let complete_json =
    {|{"login_id":"login-042","integration_id":"codex_cli","status":"complete","account":"keyring_host","authentication":"login_completed"}|}
  in
  let receipts = ref [] in
  let outputs = ref [] in
  let inputs_ready = ref [] in
  Cmd_streams.run_setup_login_stream
    ~on_interrupted:(fun ~login_id:_ err -> receipts := Error err :: !receipts)
    ~on_output:(fun ~text ~auth_url ~device_code ->
      outputs := (text, auth_url, device_code) :: !outputs)
    ~on_input_ready:(fun ~login_id ->
      inputs_ready := login_id :: !inputs_ready)
    ~publish:(fun res -> receipts := res :: !receipts)
    ~stream:(fun ~on_chunk ->
      on_chunk (sse_event "started" started_json);
      on_chunk
        (sse_event "output"
           {|{"stream":"stdout","text":"\u001b[36mVisit https://auth.openai (split) HTTP-4000 2026-1124\u001b[0m"}|});
      on_chunk
        (sse_event "auth_url"
           {|{"login_id":"login-042","url":"https://auth.example.com/authorize?state=abc"}|});
      on_chunk
        (sse_event "device_code"
           {|{"login_id":"login-042","code":"ABCD-1234","verification_uri":"https://auth.example.com/verify"}|});
      on_chunk (sse_event "screen" {|{"text":"Paste code below:"}|});
      on_chunk (sse_event "input_ready" {|{"login_id":"login-042"}|});
      on_chunk (sse_event "complete" complete_json);
      Ok ()) ();
  let outputs = List.rev !outputs in
  let inputs_ready = List.rev !inputs_ready in
  let receipts = List.rev !receipts in
  Alcotest.(check int) "started + complete emit 2 receipts" 2
    (List.length receipts);
  Alcotest.(check int) "4 output/auth_url/device_code/screen events delivered" 4
    (List.length outputs);
  (match outputs with
  | [ (_, u1, c1); (_, u2, c2); (_, u3, c3); (t4, u4, c4) ] ->
      Alcotest.(check (option string))
        "raw output chunk does not race structured auth hints with half-URL scrape"
        None u1;
      Alcotest.(check (option string))
        "raw output chunk does not scrape unguarded device code" None c1;
      Alcotest.(check (option string)) "typed auth_url frame"
        (Some "https://auth.example.com/authorize?state=abc") u2;
      Alcotest.(check (option string)) "auth_url has no code" None c2;
      Alcotest.(check (option string)) "typed device_code verification_uri"
        (Some "https://auth.example.com/verify") u3;
      Alcotest.(check (option string)) "typed device_code code"
        (Some "ABCD-1234") c3;
      Alcotest.(check string) "screen text forwarded" "Paste code below:" t4;
      Alcotest.(check (option string)) "screen has no URL" None u4;
      Alcotest.(check (option string)) "screen has no code" None c4
  | _ -> Alcotest.fail "expected 4 output events");
  Alcotest.(check (list (option string))) "input_ready carries login_id"
    [ Some "login-042" ] inputs_ready;
  (* App.should_emit_tick: idle stays 0 Hz; a pending OAuth read deadline wakes on time *)
  let t0 = 5_000_000_000L in
  let due_idle, dl_idle =
    App.should_emit_tick ~server_read_deadline_ns:None ~now_ns:t0
      ~last_voice_tick_ns:0L ~toast_expires_ns:None ~arm_expires_ns:None
      ~voice_recording:false
  in
  Alcotest.(check bool) "idle oauth deadline emits no tick" false due_idle;
  Alcotest.(check (option int64)) "idle oauth deadline stays 0 Hz" None dl_idle;
  let future_dl = Int64.add t0 2_000_000_000L in
  let due_wait, dl_wait =
    App.should_emit_tick ~server_read_deadline_ns:(Some future_dl) ~now_ns:t0
      ~last_voice_tick_ns:0L ~toast_expires_ns:None ~arm_expires_ns:None
      ~voice_recording:false
  in
  Alcotest.(check bool) "future oauth deadline does not emit immediately" false
    due_wait;
  Alcotest.(check (option int64)) "future oauth deadline scheduled"
    (Some future_dl) dl_wait;
  let due_now, dl_now =
    App.should_emit_tick ~server_read_deadline_ns:(Some t0) ~now_ns:t0
      ~last_voice_tick_ns:0L ~toast_expires_ns:None ~arm_expires_ns:None
      ~voice_recording:false
  in
  Alcotest.(check bool) "elapsed oauth deadline emits tick immediately" true
    due_now;
  Alcotest.(check (option int64)) "elapsed oauth deadline consumed" None dl_now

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
  (* Planning enrichment propagates execution?light=true errors (never swallows) *)
  let obs_t0 = Clock.Mono.of_ns 1_000L in
  let sample_goal : Masc_tui_protocol.Wire_goals.goal =
    {
      id = "g-1";
      title = "Goal";
      phase = Masc_tui_protocol.Wire_goals.Executing;
      priority = 1;
      due_date = None;
      measure = "3 stack";
      procedure = "test";
      criterion_revision = Some "r1";
      criterion_verdict = Masc_tui_protocol.Wire_goals.Criterion_valid;
      last_review_note = None;
      last_review_at = None;
      created_at = None;
      updated_at = None;
      linked_task_count = Observed.unreported;
    }
  in
  let empty_snap : Masc_tui_protocol.Wire_planning.planning_snapshot =
    { goals = [ sample_goal ]; tasks = [] }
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
     Planning_reads.fetch_planning_with_tasks ~observed_at:obs_t0
       ~fetch_planning:(fun () -> Ok empty_snap)
       ~fetch_tasks:(fun () -> Error mismatch_err)
   with
  | Error (Msg.Planning_tasks_failed
             (Msg.Workspace_mismatch { observed_instance = Some "srv-b"; _ })) -> ()
  | Ok _ | Error _ ->
      Alcotest.fail "expected Workspace_mismatch propagated from execution tasks");
  (match
     Planning_reads.fetch_planning_with_tasks ~observed_at:obs_t0
       ~fetch_planning:(fun () -> Ok empty_snap)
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
      created_at = None;
      updated_at = None;
      unanswered_rejection = None;
    }
  in
  (match
     Planning_reads.fetch_planning_with_tasks ~observed_at:obs_t0
       ~fetch_planning:(fun () -> Ok empty_snap)
       ~fetch_tasks:(fun () -> Ok [ task_1 ])
   with
  | Ok enriched ->
      Alcotest.(check int) "enriched tasks count" 1 (List.length enriched.tasks);
      Alcotest.(check (option int)) "goal linked_task_count enriched" (Some 1)
        (Observed.to_option (List.hd enriched.goals).linked_task_count)
  | Error _ -> Alcotest.fail "expected enriched planning snapshot");
  let fetch_tasks_called = ref false in
  (match
     Planning_reads.fetch_planning_with_tasks ~observed_at:obs_t0
       ~fetch_planning:(fun () -> Ok { goals = [ sample_goal ]; tasks = [ task_1 ] })
       ~fetch_tasks:(fun () ->
         fetch_tasks_called := true;
         Ok [])
   with
  | Ok snap ->
      Alcotest.(check bool) "skip secondary fetch when planning already has tasks"
        false !fetch_tasks_called;
      Alcotest.(check int) "preserved tasks" 1 (List.length snap.tasks)
  | Error _ -> Alcotest.fail "expected direct planning snapshot");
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

(* A chat stream that drops while the server reports its operation queued or
   running is posted again with its last journal seq, and only to the server
   instance that accepted it; anything else ends the submit. *)
let test_harness_followup_preserves_undrained_sample () =
  let first, first_started = Eio.Promise.create () in
  let second, second_started = Eio.Promise.create () in
  let first_release, finish_first = Eio.Promise.create () in
  let second_release, finish_second = Eio.Promise.create () in
  let calls = ref 0 in
  let respond ~meth:_ ~path:_ =
    incr calls;
    if !calls = 1 then (
      Eio.Promise.resolve first_started ();
      Eio.Promise.await first_release;
      (* The TUI reads harnessHealth over GraphQL (#57836), so the first
         reply carries a typed [Harness_health_graphql_t.query_root] encoded
         with [atdgen] inside the GraphQL [data] envelope. *)
      let module Hh_t = Masc_tui_protocol.Harness_health_graphql_t in
      let module Hh_j = Masc_tui_protocol.Harness_health_graphql_j in
      let stub_root : Hh_t.query_root =
        Hh_t.
          {
            harness_health =
              {
                generated_at = 1.0;
                scope_note = "";
                overview =
                  {
                    evaluator_status = HEALTHY;
                    fallback_ratio = Some 0.0;
                    last_signal_at = None;
                  };
                calibration =
                  {
                    total_verdicts = 1;
                    approve_count = 1;
                    reject_count = 0;
                    labeled_count = 0;
                    false_positive_count = 0;
                    false_negative_count = 0;
                    agreement_rate = Some 0.0;
                    fallback_count = 0;
                    distinct_runtime_count = 0;
                    verdicts_with_generator_runtime = 0;
                    distinct_runtime_rate = None;
                    recent_fallback_reasons = [];
                    unreadable_record_count = 0;
                  };
                recent_verdicts =
                  [
                    {
                      timestamp = 1.0;
                      task_id = "first-verdict";
                      task_title = "";
                      agent_name = "";
                      gate = STRUCTURED_TOOL;
                      decision = APPROVE;
                      reason = "";
                      evaluator_runtime = "";
                      fallback_reason = None;
                      notes_hash = String.make 64 'a';
                    };
                  ];
                recent_verdicts_unreadable_count = 0;
              };
          }
      in
      ( 200
      , `Assoc
          [ ( "data"
            , Yojson.Safe.from_string (Hh_j.string_of_query_root stub_root) )
          ] ))
    else (
      Eio.Promise.resolve second_started ();
      Eio.Promise.await second_release;
      (503, `Assoc [ "error", `String "retry later" ]))
  in
  with_loopback_executor ~respond @@ fun clock bus exec ->
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let get () =
    Cmd_executor.execute exec
      (Cmd.Http_get { epoch = initial.epoch; req = Cmd.Get_harness_health })
  in
  let apply model =
    List.fold_left
      (fun m -> function
        | Ui_bus.Snapshot (_, msg) ->
            fst (Update.step ~now:(Clock.Mono.now ()) m msg)
        | Ui_bus.Stream_event _ | Ui_bus.Stream_gap _ -> m)
      model (Ui_bus.drain bus)
  in
  let sampled_tasks (m : Model.t) =
    Work_store.harness_verdicts_list m.work
    |> List.map (fun (row : Masc_tui_protocol.Wire_verification.harness_verdict_row) -> row.task_id)
  in
  get ();
  Eio.Promise.await first;
  get ();
  Eio.Promise.resolve finish_first ();
  Eio.Promise.await second;
  let reading = apply initial in
  Alcotest.(check (list string)) "first result survives before the follow-up starts"
    ["first-verdict"] (sampled_tasks reading);
  Alcotest.(check bool) "actual second read is pending" true
    (Observed.is_loading reading.work.harness_read);
  Eio.Promise.resolve finish_second ();
  let rec await_terminal () =
    if (Ui_bus.stats bus).queued_snapshots = 0 then (
      Eio.Time.sleep clock 0.001;
      await_terminal ())
  in
  await_terminal ();
  let failed = apply reading in
  Alcotest.(check bool) "second failure retains the earlier sample" true
    (Observed.is_failed failed.work.harness_read
     && sampled_tasks failed = ["first-verdict"]);
  Alcotest.(check int) "original read and one coalesced follow-up" 2 !calls

let test_chat_reattach_decision () =
  let delay ?(acceptance = Some Keeper_chat_operation.State_name.Running)
      ?(terminal_seen = false) ?(reattaches = 0) result =
    Cmd_streams.chat_reattach_delay ~acceptance ~terminal_seen ~reattaches
      result
  in
  let dropped = Error (Msg.Transport Health.Stream_eof) in
  Alcotest.(check (option (float 0.0))) "accepted stream dropped mid-turn reattaches"
    (Some 1.0) (delay dropped);
  Alcotest.(check (option (float 0.0)))
    "clean close without a terminal reattaches for the missed terminal" (Some 1.0)
    (delay (Ok ()));
  Alcotest.(check (option (float 0.0))) "a refused connection after acceptance waits longer"
    (Some 15.0)
    (delay ~reattaches:4 (Error (Msg.Transport Health.Connect_refused)));
  Alcotest.(check (option (float 0.0))) "reattach budget is bounded" None
    (delay ~reattaches:5 dropped);
  Alcotest.(check (option (float 0.0))) "a failure before acceptance is the submit's error"
    None (delay ~acceptance:None dropped);
  Alcotest.(check (option (float 0.0))) "a queued operation reattaches" (Some 1.0)
    (delay ~acceptance:(Some Keeper_chat_operation.State_name.Queued) dropped);
  List.iter
    (fun state ->
       let acceptance = Some state in
       Alcotest.(check (option (float 0.0)))
         "a clean cut after settled acceptance reattaches for replay"
         (Some 1.0) (delay ~acceptance (Ok ()));
       Alcotest.(check (option (float 0.0)))
         "a transport cut after settled acceptance reattaches for replay"
         (Some 1.0) (delay ~acceptance dropped);
       Alcotest.(check (option (float 0.0)))
         "a settled operation's terminal prevents a reattach"
         None (delay ~acceptance ~terminal_seen:true (Ok ())))
    [ Keeper_chat_operation.State_name.Succeeded
    ; Keeper_chat_operation.State_name.Failed
    ; Keeper_chat_operation.State_name.Cancelled ];
  Alcotest.(check (option (float 0.0))) "a terminal frame ends the stream" None
    (delay ~terminal_seen:true (Ok ()));
  Alcotest.(check (option (float 0.0))) "a 4xx is final" None
    (delay
       (Error (Msg.Http_error { status = 400; body = "bad request"; api_error = None })));
  let guard instance : Http_client.workspace_guard =
    { Http_client.expected_instance = instance; expected_workspace = Some "ws-sha" }
  in
  let same ~submitted_to current =
    Cmd_streams.chat_reattach_same_instance ~submitted_to:(guard submitted_to)
      (guard current)
  in
  Alcotest.(check bool) "the instance that accepted the request still answers" true
    (same ~submitted_to:(Some "instance-1") (Some "instance-1"));
  Alcotest.(check bool) "a restarted server is another instance" false
    (same ~submitted_to:(Some "instance-1") (Some "instance-2"));
  Alcotest.(check bool) "a guard cleared for a handshake names no instance" false
    (same ~submitted_to:(Some "instance-1") None);
  Alcotest.(check bool) "a request sent before /health named an instance" false
    (same ~submitted_to:None (Some "instance-1"));
  (* Unexpected fiber exceptions become Transport errors for Chat_stream_done
     while Eio cancellation and Io_domain.Closed propagate unchanged. *)
  (match Cmd_streams.run_chat_stream_result (fun () -> Ok ()) with
  | Ok () -> ()
  | Error _ -> Alcotest.fail "expected Ok () pass-through");
  (match
     Cmd_streams.run_chat_stream_result (fun () -> failwith "stream_boom")
   with
  | Error (Msg.Transport (Health.Other_io detail)) ->
      Alcotest.(check bool) "exception detail preserved" true
        (contains_substring ~needle:"stream_boom" detail)
  | Ok () | Error _ ->
      Alcotest.fail "expected Transport Other_io from unexpected exception");
  let closed_propagated =
    try
      ignore (Cmd_streams.run_chat_stream_result (fun () -> raise Io_domain.Closed));
      false
    with Io_domain.Closed -> true
  in
  Alcotest.(check bool) "Io_domain.Closed propagates" true closed_propagated;
  let cancel_propagated =
    try
      ignore
        (Cmd_streams.run_chat_stream_result (fun () ->
             raise (Eio.Cancel.Cancelled (Failure "stop"))));
      false
    with Eio.Cancel.Cancelled _ -> true
  in
  Alcotest.(check bool) "Eio.Cancel.Cancelled propagates" true cancel_propagated

let test_feature_wave1_osc52_and_artifact_export_safety () =
  (* 1. OSC 52 wrapping (never raw text) *)
  let seq_plain = Masc_tui_term.Clipboard.osc52_sequence ~in_tmux:false "<h1>Hi</h1>" in
  Alcotest.(check bool) "plain OSC 52 starts with ESC ]52;c;" true
    (String.starts_with ~prefix:"\x1b]52;c;" seq_plain);
  Alcotest.(check bool) "plain OSC 52 does not leak raw HTML" false
    (contains_substring ~needle:"<h1>Hi</h1>" seq_plain);
  let seq_tmux = Masc_tui_term.Clipboard.osc52_sequence ~in_tmux:true "<h1>Hi</h1>" in
  Alcotest.(check bool) "tmux OSC 52 wrapped in DCS passthrough" true
    (String.starts_with ~prefix:"\x1bPtmux;\x1b\x1b]52;c;" seq_tmux);
  (* 2. Dynamic export directory resolution (ZERO hardcoded /Users) *)
  let tmp = make_temp_dir () in
  Fun.protect
    ~finally:(fun () -> rm_rf tmp)
    (fun () ->
      let fake_home = Filename.concat tmp "home" in
      let fake_base = Filename.concat tmp "ws" in
      Fs_compat.mkdir_p fake_home;
      Fs_compat.mkdir_p fake_base;
      let env_with_home = function "HOME" -> Some fake_home | _ -> None in
      let dir_fallback =
        Desktop_handoff.resolve_artifact_export_dir ~getenv:env_with_home
          ~base_path:fake_base ()
      in
      Alcotest.(check bool) "falls back to <base>/.masc/exports when Downloads absent"
        true
        (contains_substring ~needle:".masc/exports" dir_fallback);
      Fs_compat.mkdir_p (Filename.concat fake_home "Downloads");
      let dir_dl =
        Desktop_handoff.resolve_artifact_export_dir ~getenv:env_with_home
          ~base_path:fake_base ()
      in
      Alcotest.(check bool) "uses $HOME/Downloads/masc-artifacts when Downloads exists"
        true
        (contains_substring ~needle:"Downloads/masc-artifacts" dir_dl);
      (* 3. Filename sanitization + distinct artifact-<32hex> suffixes + local export safety *)
      let fname =
        Desktop_handoff.build_artifact_export_filename ~filename_stem:"../evil report/v2"
          ~id:"artifact-a1b2c3d4e5f60718293a4b5c6d7e8f90" ~ext:".html"
      in
      let fname2 =
        Desktop_handoff.build_artifact_export_filename ~filename_stem:"../evil report/v2"
          ~id:"artifact-99998888777766665555444433332222" ~ext:".html"
      in
      Alcotest.(check bool) "filename ends with .html" true
        (Filename.check_suffix fname ".html");
      Alcotest.(check bool) "filename strips path separators" false
        (String.contains fname '/');
      Alcotest.(check bool) "distinct artifact-<32hex> IDs yield unique filenames"
        false (String.equal fname fname2);
      Alcotest.(check bool) "suffix uses unique hex tail, not constant '-artifact'"
        true (contains_substring ~needle:"6d7e8f90.html" fname);
      List.iter
        (fun (ext, kept, opens) ->
          let name =
            Desktop_handoff.build_artifact_export_filename ~filename_stem:"photo" ~id:"img-1" ~ext
          in
          Alcotest.(check string) ("saved as " ^ kept) kept (Filename.extension name);
          let path = Filename.concat fake_base name in
          (match Fs_compat.save_file_atomic path "bytes" with
           | Ok () -> ()
           | Error e -> Alcotest.fail e);
          Alcotest.(check bool) ("opens " ^ kept) opens
            (Desktop_handoff.is_safe_local_export_file path))
        [ (".png", ".png", true); (".jpg", ".jpg", true); (".webp", ".webp", true);
          (".gif", ".gif", true); (".command", ".bin", false) ];
      let good_file = Filename.concat fake_base "ok.html" in
      let bad_file = Filename.concat fake_base "bad.sh" in
      (match Fs_compat.save_file_atomic good_file "<!doctype html><h1>Safe</h1>" with
      | Ok () -> ()
      | Error e -> Alcotest.fail e);
      (match Fs_compat.save_file_atomic bad_file "#!/bin/sh\necho hi\n" with
      | Ok () -> ()
      | Error e -> Alcotest.fail e);
      Alcotest.(check bool) "regular .html allowed for open_local_export_file"
        true (Desktop_handoff.is_safe_local_export_file good_file);
      Alcotest.(check bool) ".sh rejected for open_local_export_file" false
        (Desktop_handoff.is_safe_local_export_file bad_file);
      Alcotest.(check bool) "file:// STILL rejected by is_safe_external_url" false
        (Desktop_handoff.is_safe_external_url ("file://" ^ good_file));
      (* 4. Live Cmd.Export_artifact writes atomic file and publishes Reply_action_ack *)
      let cli : Cli_args.config =
        {
          scheme = "http";
          host = "127.0.0.1";
          port = 8935;
          base_path = fake_base;
          workspace = "test";
          theme = Theme.Midnight;
          themes_dir = None;
          lang = Say.Lang_en;
          theme_explicit = false;
          lang_explicit = false;
          url_explicit = false;
          base_path_explicit = false;
          auto_start = false;
          token = None;
        }
      in
      let fake_voice : Voice_runner.backend =
        {
          probe =
            (fun () ->
              Ok
                {
                  recorder_available = false;
                  recorder_cmd = None;
                  stt_available = false;
                });
          record_until_stopped =
            (fun ~device:_ ~stop_signal ~on_level:_ ->
              Eio.Promise.await stop_signal;
              Error "stopped");
          transcribe = (fun ~audio_path:_ -> Error "unused");
          cleanup_audio = (fun ~audio_path:_ -> ());
        }
      in
      (* Point HOME at a subdir without Downloads so Export_artifact writes cleanly
         into <fake_base>/.masc/exports (outside HOME, respecting Fs_compat test guard). *)
      let empty_home = Filename.concat tmp "home_no_downloads" in
      Fs_compat.mkdir_p empty_home;
      let orig_home = Sys.getenv_opt "HOME" in
      Unix.putenv "HOME" empty_home;
      let items =
        Fun.protect
          ~finally:(fun () ->
            Unix.putenv "HOME" (Option.value ~default:"" orig_home))
          (fun () ->
            Eio_main.run @@ fun env ->
            Eio.Switch.run @@ fun sw ->
            let clock = Eio.Stdenv.clock env in
            let io = Io_domain.start ~sw ~env in
            let worker = Worker_pool.create ~sw (Eio.Stdenv.domain_mgr env) in
            let bus = Executor_bus.create_bus () in
            let exec =
              Executor_state.create ~sw ~io ~worker ~clock ~cli ~bus
                ~bearer_token:None ~voice_backend:fake_voice
                ~on_quit:(fun _ -> ()) ~on_restart:(fun () -> ()) ()
            in
            Cmd_executor.execute exec
              (Cmd.Export_artifact
                 {
                   epoch = Epoch.initial;
                   id = "art-export-1";
                   revision = Some 1;
                   filename_stem = "wave1-report";
                   ext = ".html";
                   content_opt = Some "<!doctype html><h1>Exported Wave 1</h1>";
                   open_after = false;
                 });
            let rec wait_drain tries acc =
              let got = Ui_bus.drain bus in
              let acc = acc @ got in
              if acc <> [] || tries <= 0 then acc
              else begin
                Eio.Time.sleep clock 0.02;
                wait_drain (tries - 1) acc
              end
            in
            let drained = wait_drain 40 [] in
            Cmd_executor.shutdown exec;
            drained)
      in
      let saved_label =
        List.find_map
          (function
            | Ui_bus.Stream_event
                (Msg.Http_reply
                   {
                     reply =
                       Msg.Reply_action_ack
                         { label; ack_scope = _; for_modal = None; result = Ok () };
                     _;
                   }) ->
                Some (Say.resolve Say.Lang_en label)
            | Ui_bus.Stream_event _ | Ui_bus.Snapshot _ | Ui_bus.Stream_gap _ -> None)
          items
      in
      match saved_label with
      | Some lbl ->
          Alcotest.(check bool) "ack toast includes .html saved path" true
            (contains_substring ~needle:".html" lbl);
          let prefix = "Exported: " in
          if String.starts_with ~prefix lbl then begin
            let path =
              String.sub lbl (String.length prefix)
                (String.length lbl - String.length prefix)
            in
            Alcotest.(check bool) "exported file exists on disk" true
              (Sys.file_exists path);
            let ic = In_channel.open_text path in
            let body =
              Fun.protect ~finally:(fun () -> In_channel.close_noerr ic)
                (fun () -> In_channel.input_all ic)
            in
            Alcotest.(check string) "exported HTML content matches"
              "<!doctype html><h1>Exported Wave 1</h1>" body;
            (try Sys.remove path with Sys_error _ -> ())
          end
      | None -> Alcotest.fail "expected Reply_action_ack for Export_artifact")

let test_github_login_stream_exception_emits_done () =
  let keeper = "alpha" in
  let m_running =
    let base = Model.initial ~auth_session:Rbac.admin_session () in
    {
      base with
      keeper_context =
        Keeper_context_store.start_github_login ~keeper base.keeper_context;
    }
  in
  Alcotest.(check bool) "github_login starts running = true" true
    (Keeper_context_store.get_keeper ~keeper m_running.keeper_context)
      .github_login.running;
  (* 1. Non-cancel exception inside stream emits Github_login_done with Error
     and clears running = false in the store. *)
  let done_evt = ref None in
  Cmd_streams.run_github_login_stream
    ~publish_chunk:(fun _ -> ())
    ~publish_done:(fun ~observation ~error ->
      done_evt := Some (observation, error))
    ~stream:(fun ~on_chunk:_ -> failwith "gh_stream_boom");
  (match !done_evt with
  | Some (None, Some err_msg) ->
      Alcotest.(check bool) "stream exception detail preserved" true
        (contains_substring ~needle:"gh_stream_boom" err_msg);
      let m_after, _ =
        Update.step ~now:Clock.Mono.zero m_running
          (Msg.Github_login_done
             {
               epoch = m_running.epoch;
               keeper;
               observation = None;
               error = Some err_msg;
             })
      in
      let gl =
        (Keeper_context_store.get_keeper ~keeper m_after.keeper_context)
          .github_login
      in
      Alcotest.(check bool) "Github_login_done clears running = false" false
        gl.running;
      Alcotest.(check bool) "Github_login_done records error" true
        (Option.is_some gl.error)
  | Some _ | None ->
      Alcotest.fail "expected publish_done with error on stream exception");
  (* 2. Non-cancel exception raised during on_chunk also emits Github_login_done
     so running cannot get stuck true. *)
  let done_chunk_evt = ref None in
  Cmd_streams.run_github_login_stream
    ~publish_chunk:(fun _ -> failwith "chunk_boom")
    ~publish_done:(fun ~observation ~error ->
      done_chunk_evt := Some (observation, error))
    ~stream:(fun ~on_chunk ->
      on_chunk "data: {\"text\":\"Enter code ABCD-1234\"}\n\n";
      Ok ());
  (match !done_chunk_evt with
  | Some (None, Some err_msg) ->
      Alcotest.(check bool) "on_chunk exception detail preserved" true
        (contains_substring ~needle:"chunk_boom" err_msg)
  | Some _ | None ->
      Alcotest.fail "expected publish_done with error on on_chunk exception");
  (* 3. Eio.Cancel.Cancelled and Io_domain.Closed propagate unchanged. *)
  let done_on_cancel = ref false in
  let cancel_propagated =
    try
      Cmd_streams.run_github_login_stream
        ~publish_chunk:(fun _ -> ())
        ~publish_done:(fun ~observation:_ ~error:_ -> done_on_cancel := true)
        ~stream:(fun ~on_chunk:_ ->
          raise (Eio.Cancel.Cancelled (Failure "cancelled")));
      false
    with Eio.Cancel.Cancelled _ -> true
  in
  Alcotest.(check bool) "Eio.Cancel.Cancelled propagates in github login stream"
    true cancel_propagated;
  Alcotest.(check bool) "Cancelled does not emit fake Github_login_done" false
    !done_on_cancel;
  let closed_propagated =
    try
      Cmd_streams.run_github_login_stream
        ~publish_chunk:(fun _ -> ())
        ~publish_done:(fun ~observation:_ ~error:_ -> ())
        ~stream:(fun ~on_chunk:_ -> raise Io_domain.Closed);
      false
    with Io_domain.Closed -> true
  in
  Alcotest.(check bool) "Io_domain.Closed propagates in github login stream"
    true closed_propagated

let test_bounded_clipboard_url_opener_and_async_wiki_editor () =
  (* 1. P1-4: Clipboard.copy_text bounds wedged pbcopy via WNOHANG + SIGKILL *)
  let bin_dir = Filename.temp_dir "tui-clip-hang-" "" in
  let fake_pbcopy = Filename.concat bin_dir "pbcopy" in
  let orig_path = Sys.getenv_opt "PATH" in
  Fun.protect
    ~finally:(fun () ->
      (match orig_path with
       | Some p -> Unix.putenv "PATH" p
       | None -> Unix.unsetenv "PATH");
      (try Sys.remove fake_pbcopy with Sys_error _ -> ());
      try Unix.rmdir bin_dir with Unix.Unix_error _ -> ())
    (fun () ->
      Out_channel.with_open_bin fake_pbcopy (fun oc ->
          Out_channel.output_string oc "#!/bin/sh\nexec /bin/sleep 30\n");
      Unix.chmod fake_pbcopy 0o700;
      Unix.putenv "PATH" bin_dir;
      let osc52_called = ref false in
      let t0 = Clock.Mono.now () in
      let outcome =
        Masc_tui_term.Clipboard.copy_text ~timeout_s:0.08
          Masc_tui_term.Clipboard.Local
          ~write_osc52:(fun _ -> osc52_called := true)
          "clip-payload"
      in
      let elapsed = Clock.Mono.seconds_since (Clock.Mono.now ()) ~since:t0 in
      Alcotest.(check bool) "wedged pbcopy bounded under 1.0s" true
        (elapsed < 1.0);
      Alcotest.(check bool) "fell back to OSC 52 after timeout" true
        !osc52_called;
      Alcotest.(check bool) "outcome reports Tools_failed fallback" true
        (match outcome with
         | Masc_tui_term.Clipboard.Sent_to_terminal
             (Masc_tui_term.Clipboard.Tools_failed _) ->
             true
         | _ -> false);
      (* Cancelled copy_text MUST NOT call write_osc52 *)
      let osc52_cancelled = ref false in
      ignore
        (Masc_tui_term.Clipboard.copy_text ~timeout_s:1.0
           ~cancelled:(fun () -> true)
           Masc_tui_term.Clipboard.Local
           ~write_osc52:(fun _ -> osc52_cancelled := true)
           "cancelled-payload"
          : Masc_tui_term.Clipboard.copy_outcome);
      Alcotest.(check bool) "cancelled copy_text skips write_osc52" false
        !osc52_cancelled;
      (* Cancelled read_image aborts immediately with cancelled Unreadable *)
      Alcotest.(check bool) "cancelled read_image aborts immediately" true
        (match
           Masc_tui_term.Clipboard.read_image ~timeout_s:1.0
             ~cancelled:(fun () -> true)
             ()
         with
         | Error (Masc_tui_term.Clipboard.Unreadable { detail = "cancelled"; _ })
           ->
             true
         | _ -> false);
      (* Directory named pbcopy on PATH is ignored (S_REG check) *)
      let dir_path = Filename.temp_dir "tui-clip-dir-" "" in
      let dir_pbcopy = Filename.concat dir_path "pbcopy" in
      Fun.protect
        ~finally:(fun () ->
          (try Unix.rmdir dir_pbcopy with Unix.Unix_error _ -> ());
          try Unix.rmdir dir_path with Unix.Unix_error _ -> ())
        (fun () ->
          Unix.mkdir dir_pbcopy 0o755;
          Unix.putenv "PATH" dir_path;
          let osc52_dir = ref false in
          let out_dir =
            Masc_tui_term.Clipboard.copy_text ~timeout_s:0.2
              Masc_tui_term.Clipboard.Local
              ~write_osc52:(fun _ -> osc52_dir := true)
              "dir-test"
          in
          Alcotest.(check bool) "directory pbcopy skipped -> Terminal_only" true
            (!osc52_dir
             &&
             match out_dir with
             | Masc_tui_term.Clipboard.Sent_to_terminal
                 Masc_tui_term.Clipboard.Not_tried ->
                 true
             | _ -> false)));

  (* 2. P1-4: Desktop_handoff.wait_reap_pid bounds & cancels wedged opener PID *)
  let safe_close fd =
    match Unix.close fd with () -> () | exception Unix.Unix_error _ -> ()
  in
  let devnull = Unix.openfile "/dev/null" [ Unix.O_RDWR; Unix.O_CLOEXEC ] 0 in
  Fun.protect
    ~finally:(fun () -> safe_close devnull)
    (fun () ->
      let pid1 =
        Unix.create_process "/bin/sh"
          [| "/bin/sh"; "-c"; "exec /bin/sleep 30" |]
          devnull devnull devnull
      in
      let t0 = Clock.Mono.now () in
      let res1 = Desktop_handoff.wait_reap_pid ~timeout_s:0.08 pid1 in
      let elapsed1 = Clock.Mono.seconds_since (Clock.Mono.now ()) ~since:t0 in
      Alcotest.(check bool) "wait_reap_pid timed out under 1.0s" true
        (elapsed1 < 1.0);
      (match res1 with
       | Error msg ->
           Alcotest.(check bool) "timeout error message" true
             (contains_substring ~needle:"timed out" msg)
       | Ok () -> Alcotest.fail "expected timeout error");
      let pid2 =
        Unix.create_process "/bin/sh"
          [| "/bin/sh"; "-c"; "exec /bin/sleep 30" |]
          devnull devnull devnull
      in
      let res2 =
        Desktop_handoff.wait_reap_pid ~timeout_s:5.0 ~cancelled:(fun () -> true)
          pid2
      in
      Alcotest.(check bool) "cancelled wait_reap_pid returns Error promptly" true
        (Result.is_error res2));

  (* 3. P1-6: App.can_launch_pending_wiki_editor predicate *)
  let m_wiki =
    let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 () in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge };
      knowledge = { m0.knowledge with active_tab = Nav.Knowledge_wiki };
    }
  in
  Alcotest.(check bool) "can_launch on Knowledge_wiki" true
    (App.can_launch_pending_wiki_editor m_wiki);
  let m_wiki_zoomed =
    { m_wiki with nav = { m_wiki.nav with zoomed = true } }
  in
  Alcotest.(check bool) "can_launch on zoomed Knowledge_wiki" true
    (App.can_launch_pending_wiki_editor m_wiki_zoomed);
  Alcotest.(check bool) "blocked after switching to Pulse" false
    (App.can_launch_pending_wiki_editor
       { m_wiki with nav = { m_wiki.nav with workspace = Nav.Pulse } });
  Alcotest.(check bool) "blocked on Knowledge_board" false
    (App.can_launch_pending_wiki_editor
       {
         m_wiki with
         knowledge = { m_wiki.knowledge with active_tab = Nav.Knowledge_board };
       });
  Alcotest.(check bool) "blocked when overlay open" false
    (App.can_launch_pending_wiki_editor
       { m_wiki with nav = { m_wiki.nav with overlay = Some Nav.Palette } });
  Alcotest.(check bool) "blocked when filter focused" false
    (App.can_launch_pending_wiki_editor
       { m_wiki with nav = { m_wiki.nav with filter_focused = true } });
  Alcotest.(check bool) "blocked in Micro breakpoint" false
    (App.can_launch_pending_wiki_editor
       {
         (Model.initial ~auth_session:Rbac.admin_session ~cols:100 ~rows:20 ()) with
         nav = { (Model.initial ~auth_session:Rbac.admin_session ~cols:100 ~rows:20 ()).nav with workspace = Nav.Knowledge };
         knowledge = { Knowledge_state.empty with active_tab = Nav.Knowledge_wiki };
       });

  (* 4. P1-6: Cmd.Edit_wiki_page async fetch + stale-epoch, can_launch, and
     out-of-order/double-Ctrl+E guards *)
  let orig_editor = Sys.getenv_opt "EDITOR" in
  let orig_visual = Sys.getenv_opt "VISUAL" in
  let editor_dir = Filename.temp_dir "tui-wiki-editor-" "" in
  let fake_editor = Filename.concat editor_dir "noop-editor.sh" in
  Fun.protect
    ~finally:(fun () ->
      (match orig_editor with
       | Some v -> Unix.putenv "EDITOR" v
       | None -> Unix.unsetenv "EDITOR");
      (match orig_visual with
       | Some v -> Unix.putenv "VISUAL" v
       | None -> Unix.unsetenv "VISUAL");
      (try Sys.remove fake_editor with Sys_error _ -> ());
      try Unix.rmdir editor_dir with Unix.Unix_error _ -> ())
    (fun () ->
      Out_channel.with_open_bin fake_editor (fun oc ->
          Out_channel.output_string oc "#!/bin/sh\nexit 0\n");
      Unix.chmod fake_editor 0o700;
      Unix.putenv "EDITOR" fake_editor;
      Unix.unsetenv "VISUAL";
      let wiki_json slug =
        Printf.sprintf
          {|{"data":{"wikiPage":{"slug":"%s","file":"%s.md","title":"T","summary":"","source":"DIRECT_EXPERIENCE","author":"op","created":"2026-01-01","updated":"2026-01-01","revision":1,"tags":[],"sha256":"abc123","detail":{"bodyMarkdown":"hello","outgoingLinks":[],"embeds":[],"backlinks":[],"lintFindings":[]}}}}|}
          slug slug
      in
      let http_200 body =
        Printf.sprintf
          "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
          (String.length body) body
      in
      Eio_main.run @@ fun env ->
      Eio.Time.with_timeout_exn env#clock 5.0 @@ fun () ->
      (try
         Eio.Switch.run @@ fun sw ->
         let clock = Eio.Stdenv.clock env in
         let listener =
           Eio.Net.listen ~sw ~backlog:8 env#net
             (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
         in
         let port =
           match Eio.Net.listening_addr listener with
           | `Tcp (_, p) -> p
           | `Unix _ -> Alcotest.fail "expected TCP listener"
         in
         Eio.Fiber.fork_daemon ~sw (fun () ->
             let rec loop () =
               let flow, _addr = Eio.Net.accept ~sw listener in
               Eio.Fiber.fork ~sw (fun () ->
                   try
                     let br = Eio.Buf_read.of_flow flow ~max_size:4096 in
                     let req = Eio.Buf_read.line br in
                     if contains_substring ~needle:"stall-page" req then
                       Eio.Time.sleep clock 4.0
                     else if contains_substring ~needle:"slow-a" req then begin
                       Eio.Time.sleep clock 0.14;
                       Eio.Flow.copy_string (http_200 (wiki_json "slow-a")) flow
                     end
                     else
                       Eio.Flow.copy_string (http_200 (wiki_json "fast-b")) flow;
                     Eio.Flow.close flow
                   with
                   | Eio.Cancel.Cancelled _ as ex -> raise ex
                   | _ -> ());
               loop ()
             in
             loop ());
         let io = Io_domain.start ~sw ~env in
         let worker = Worker_pool.create ~sw (Eio.Stdenv.domain_mgr env) in
         let bus = Executor_bus.create_bus () in
         let cli : Cli_args.config =
           {
             scheme = "http";
             host = "127.0.0.1";
             port;
             base_path = "/tmp/masc-tui-async-wiki-test";
             workspace = "test";
             theme = Theme.Midnight;
             themes_dir = None;
             lang = Say.Lang_en;
             theme_explicit = false;
             lang_explicit = false;
             url_explicit = false;
             base_path_explicit = false;
             auto_start = false;
             token = None;
           }
         in
         let pause_count = ref 0 in
         let resume_count = ref 0 in
         let editor_handoff : Executor_state.editor_handoff =
           {
             pause_terminal = (fun () -> incr pause_count);
             resume_terminal = (fun () -> incr resume_count);
           }
         in
         let executor =
           Executor_state.create ~sw ~io ~worker ~clock ~cli ~bus
             ~bearer_token:None ~editor_handoff
             ~on_quit:(fun _ -> ())
             ~on_restart:(fun () -> ())
             ()
         in
         let wait_pending ?(max_tries = 40) () =
           let rec go n =
             if Terminal_handoff.has_pending_editor executor then true
             else if n <= 0 then false
             else begin
               Eio.Time.sleep clock 0.01;
               go (n - 1)
             end
           in
           go max_tries
         in
         (* 4a. Stalled server does not block UI fiber *)
         let t0 = Clock.Mono.now () in
         Cmd_executor.execute executor
           (Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "stall-page"));
         let elapsed = Clock.Mono.seconds_since (Clock.Mono.now ()) ~since:t0 in
         Alcotest.(check bool)
           (Printf.sprintf
              "Edit_wiki_page returns immediately without blocking UI (%.3fs < 0.2s)"
              elapsed)
           true (elapsed < 0.2);

         (* 4b. Stale-epoch race: Sync_streams with new epoch clears pending_editor *)
         Cmd_executor.execute executor
           (Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "fast-b"));
         Alcotest.(check bool) "fast-b queued pending_editor" true
           (wait_pending ());
         let epoch2 = Epoch.next Epoch.initial in
         Cmd_executor.execute executor
           (Cmd.Sync_streams { epoch = epoch2; streams = [] });
         Alcotest.(check bool) "Sync_streams epoch bump clears pending_editor"
           false (Terminal_handoff.has_pending_editor executor);
         Terminal_handoff.run_pending_editor executor;
         Alcotest.(check int) "stale-epoch pending_editor never launched" 0
           !pause_count;

         (* 4c. can_launch=false discards stale pending_editor cleanly *)
         Cmd_executor.execute executor
           (Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "fast-b"));
         Alcotest.(check bool) "fast-b queued in epoch2" true (wait_pending ());
         Terminal_handoff.run_pending_editor ~can_launch:(fun () -> false) executor;
         Alcotest.(check bool) "can_launch=false discarded pending_editor" false
           (Terminal_handoff.has_pending_editor executor);
         Alcotest.(check int) "can_launch=false did not pause terminal" 0
           !pause_count;

         (* 4d. Out-of-order double Ctrl+E: slow-a then fast-b launches ONLY fast-b,
            and late slow-a is dropped by wiki_editor_gen without re-opening $EDITOR *)
         Cmd_executor.execute executor
           (Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "slow-a"));
         Cmd_executor.execute executor
           (Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "fast-b"));
         Alcotest.(check bool) "fast-b ready first" true (wait_pending ());
         Terminal_handoff.run_pending_editor ~can_launch:(fun () -> true) executor;
         Alcotest.(check int) "fast-b launched editor once" 1 !pause_count;
         Alcotest.(check int) "fast-b resumed terminal once" 1 !resume_count;
         (* Wait past slow-a's 140ms server delay; stale slow-a must NOT re-queue *)
         Eio.Time.sleep clock 0.22;
         Alcotest.(check bool) "stale slow-a ignored after newer generation"
           false (Terminal_handoff.has_pending_editor executor);

         Cmd_executor.shutdown executor;
         Eio.Switch.fail sw Exit
       with Exit -> ()))

let test_timeout_budgets_and_reattach_on_timeout_detail () =
  Alcotest.(check (float 0.001)) "standard_timeout_sec" 12.0
    Cmd.standard_timeout_sec;
  Alcotest.(check (float 0.001)) "heavy_timeout_sec" 30.0
    Cmd.heavy_timeout_sec;
  Alcotest.(check (float 0.001)) "chat_stream_header_timeout_sec" 45.0
    Cmd_streams.chat_stream_header_timeout_sec;

  let ws_scope = Masc_tui_protocol.Wire_infra.Ws_project in
  let heavy_gets =
    [
      ("Get_tools_catalog", Cmd.Get_tools_catalog { keeper = None });
      ("Get_sandboxes", Cmd.Get_sandboxes);
      ( "Get_workspace_search"
      , Cmd.Get_workspace_search { scope = ws_scope; query = "timeout" } );
      ("Get_workspace_files", Cmd.Get_workspace_files { scope = ws_scope });
      ( "Get_workspace_file"
      , Cmd.Get_workspace_file { scope = ws_scope; path = "dune" } );
      ("Get_git_status", Cmd.Get_git_status { scope = ws_scope });
      ( "Get_git_diff"
      , Cmd.Get_git_diff { scope = ws_scope; path = "dune" } );
      ("Get_dashboard_shell", Cmd.Get_dashboard_shell);
      ("Get_keepers_roster", Cmd.Get_keepers_roster);
      ("Get_planning", Cmd.Get_planning);
      ("Get_candle_ledger", Cmd.Get_candle_ledger { limit = Some 50 });
      ("Get_world_memory", Cmd.Get_world_memory);
      ( "Get_keeper_memory_journal"
      , Cmd.Get_keeper_memory_journal { keeper = "alpha"; limit = Some 20 } );
      ( "Get_keeper_tool_calls"
      , Cmd.Get_keeper_tool_calls
          {
            keeper = "alpha";
            limit = Some 50;
            execution_ids = None;
            turn_ref = None;
          } );
      ("Get_artifacts", Cmd.Get_artifacts { generation = 0 });
      ( "Get_artifact_detail"
      , Cmd.Get_artifact_detail { id = "art-1"; revision = None } );
      ( "Get_board_feed"
      , Cmd.Get_board_feed
          {
            filter =
              { Masc_tui_protocol.Wire_board.Feed_filter.sort_by =
                  Masc_tui_protocol.Wire_board.Sort_recent;
                hearth = None; signal_only = false };
            limit = Some 30;
            offset = None;
          } );
      ("Get_efficiency", Cmd.Get_efficiency);
      ("Get_harness_health", Cmd.Get_harness_health);
      ( "Get_verification_evidence"
      , Cmd.Get_verification_evidence
          { task_id = "t-1"; verification_id = "v-1" } );
      ( "Get_keeper_sandbox_logs"
      , Cmd.Get_keeper_sandbox_logs { keeper = "alpha"; tail = Some 100 } );
    ]
  in
  List.iter
    (fun (label, req) ->
      Alcotest.(check (float 0.001)) ("heavy GET: " ^ label) 30.0
        (Cmd.timeout_sec_for_get req))
    heavy_gets;

  let fast_gets =
    [
      ("Get_health", Cmd.Get_health);
      ("Get_keeper_turns", Cmd.Get_keeper_turns);
      ( "Get_asks"
      , Cmd.Get_asks { keeper = None; include_resolved = false } );
      ("Get_tool_approvals", Cmd.Get_tool_approvals);
      ("Get_gate_pending", Cmd.Get_gate_pending);
      ("Get_board_hearths", Cmd.Get_board_hearths);
      ("Get_wiki_page", Cmd.Get_wiki_page { page = "home" });
      ("Get_tui_preferences", Cmd.Get_tui_preferences);
      ("Get_chat_queue", Cmd.Get_chat_queue { keeper = "alpha" });
      ( "Get_chat_status"
      , Cmd.Get_chat_status { keeper = "alpha"; operation_id = "op-1" } );
      ("Get_mcp_clients", Cmd.Get_mcp_clients);
    ]
  in
  List.iter
    (fun (label, req) ->
      Alcotest.(check (float 0.001)) ("fast GET: " ^ label) 12.0
        (Cmd.timeout_sec_for_get req))
    fast_gets;

  let window_of_post req =
    match Cmd.wait_for_post req with
    | Cmd.Within seconds -> Some seconds
    | Cmd.Until_answer -> None
  in
  let heavy_posts =
    [
      ("Post_sandbox_probe", Cmd.Post_sandbox_probe `All);
      ( "Post_config_patch"
      , Cmd.Post_config_patch
          {
            target = Masc_tui_protocol.Wire_config.Target_runtime;
            keeper_name = None;
            expected_sha256 = None;
            dry_run = true;
            ops = [];
          } );
      ( "Post_memory_act"
      , Cmd.Post_memory_act
          {
            keeper = "alpha";
            act = Masc_tui_protocol.Wire_world_memory.Act_resume;
          } );
      ( "Post_oauth_identity_refresh"
      , Cmd.Post_oauth_identity_refresh
          { keeper = "alpha"; provider = "github"; account = "default" } );
      ("Post_browser_tabs", Cmd.Post_browser_tabs { client_id = "c-1" });
      ( "Post_repo_add"
      , Cmd.Post_repo_add { url = "https://example.com/r.git"; branch = None } );
      ( "Post_keeper_lifecycle(boot)"
      , Cmd.Post_keeper_lifecycle
          {
            keeper = "alpha";
            op = Masc_tui_protocol.Wire_keeper_lifecycle.Keeper_boot;
            expected_workspace = None;
            req_seq = 1;
            modal_submission_id = None;
          } );
      ( "Post_keeper_lifecycle(shutdown)"
      , Cmd.Post_keeper_lifecycle
          {
            keeper = "alpha";
            op = Masc_tui_protocol.Wire_keeper_lifecycle.Keeper_shutdown;
            expected_workspace = None;
            req_seq = 2;
            modal_submission_id = None;
          } );
      ( "Post_keeper_lifecycle(reset)"
      , Cmd.Post_keeper_lifecycle
          {
            keeper = "alpha";
            op = Masc_tui_protocol.Wire_keeper_lifecycle.Keeper_reset;
            expected_workspace = None;
            req_seq = 3;
            modal_submission_id = None;
          } );
      ( "Post_keeper_lifecycle(resume)"
      , Cmd.Post_keeper_lifecycle
          {
            keeper = "alpha";
            op =
              Masc_tui_protocol.Wire_keeper_lifecycle.Keeper_resume
                { operator_operation_id = "op-1" };
            expected_workspace = None;
            req_seq = 4;
            modal_submission_id = None;
          } );
    ]
  in
  List.iter
    (fun (label, req) ->
      Alcotest.(check (option (float 0.001))) ("heavy POST: " ^ label) (Some 30.0)
        (window_of_post req))
    heavy_posts;

  let fast_posts =
    [
      ( "Post_ask_answer"
      , Cmd.Post_ask_answer
          { keeper = "alpha"; ask_id = "ask-1"; answers = [] } );
      ( "Post_tool_approval"
      , Cmd.Post_tool_approval
          {
            keeper = "alpha";
            tool_call_id = "tc-1";
            approval_id = "ap-1";
            decision = Masc_tui_protocol.Wire_approvals.Tool_approve;
            expected_workspace = None;
          } );
      ( "Post_board_vote"
      , Cmd.Post_board_vote { post_id = "p-1"; direction = `Up } );
      ( "Post_task_cancel"
      , Cmd.Post_task_cancel
          {
            task_id = "task-1";
            reason = None;
            expected_workspace =
              { base_path = "/tmp/ws"; masc_root = "/tmp/ws/.masc" };
          } );
      ( "Post_gate_resolution"
      , Cmd.Post_gate_resolution
          { id = "g-1"; approved = true; reason = None } );
      ( "Post_keeper_lifecycle(wakeup)"
      , Cmd.Post_keeper_lifecycle
          {
            keeper = "alpha";
            op = Masc_tui_protocol.Wire_keeper_lifecycle.Keeper_wakeup;
            expected_workspace = None;
            req_seq = 5;
            modal_submission_id = None;
          } );
      ( "Post_keeper_lifecycle(pause)"
      , Cmd.Post_keeper_lifecycle
          {
            keeper = "alpha";
            op = Masc_tui_protocol.Wire_keeper_lifecycle.Keeper_pause;
            expected_workspace = None;
            req_seq = 6;
            modal_submission_id = None;
          } );
    ]
  in
  List.iter
    (fun (label, req) ->
      Alcotest.(check (option (float 0.001))) ("fast POST: " ^ label) (Some 12.0)
        (window_of_post req))
    fast_posts;

  (* Chat stream reattach treats Timeout_detail identically to retryable Timeout/Stream_eof *)
  let running = Some Keeper_chat_operation.State_name.Running in
  let stream_hdr_timeout =
    Error
      (Msg.Transport
         (Health.Timeout_detail
            {
              phase = Health.Timeout_stream_header;
              after_sec = Some 45.0;
              path = Some "/api/v1/keepers/chat/stream";
            }))
  in
  let stream_idle_timeout =
    Error
      (Msg.Transport
         (Health.Timeout_detail
            {
              phase = Health.Timeout_stream_idle;
              after_sec = Some 120.0;
              path = Some "/api/v1/keepers/chat/stream";
            }))
  in
  Alcotest.(check (option (float 0.001)))
    "Timeout_stream_header reattaches on running op" (Some 1.0)
    (Cmd_streams.chat_reattach_delay ~acceptance:running ~terminal_seen:false
       ~reattaches:0 stream_hdr_timeout);
  Alcotest.(check (option (float 0.001)))
    "Timeout_stream_idle reattaches on running op" (Some 2.0)
    (Cmd_streams.chat_reattach_delay ~acceptance:running ~terminal_seen:false
       ~reattaches:1 stream_idle_timeout)

let test_music_launch_args () =
  let base_path = "/ws" in
  let music_dir =
    Filename.concat
      (Common.masc_dir_from_base_path ~base_path)
      Common.tui_music_dirname
  in
  let roots =
    [
      "--project-root";
      Filename.concat music_dir "projects";
      "--session-root";
      Filename.concat music_dir "sessions";
    ]
  in
  Alcotest.(check (list string)) "workbench" ("--music" :: roots)
    (Music_launch.args ~base_path (Music_launch.Workbench None));
  Alcotest.(check (list string)) "midi import"
    ("--midi-file" :: "/tmp/a.mid" :: roots)
    (Music_launch.args ~base_path (Music_launch.Import_midi "/tmp/a.mid"));
  Alcotest.(check (list string)) "read-only midi audio synthesis takes no library roots"
    [ "--midi-file"; "/tmp/a.mid"; "--audio"; "/tmp/a.wav" ]
    (Music_launch.midi_audio_args ~midi_path:"/tmp/a.mid" ~wav_path:"/tmp/a.wav");
  Alcotest.(check (list string)) "score view takes no library roots"
    [ "--bundle"; "/tmp/s.json"; "--index"; "2"; "--cell-width"; "9";
      "--cell-height"; "18" ]
    (Music_launch.args ~base_path
       (Music_launch.Score
          { bundle = "/tmp/s.json"; index = 2; cell_pixels = (9, 18) }));
  let refused program ~cell_pixels =
    let called = ref false in
    let result =
      Music_launch.with_launch ~cell_pixels program (fun _ ->
          called := true;
          Ok ())
    in
    Alcotest.(check bool) "a refused launch never reaches the viewer" false
      !called;
    Alcotest.(check bool) "a refused launch is an error" true
      (Result.is_error result)
  in
  refused (Cmd.Music_import_midi "/nonexistent/masc-music-launch.mid")
    ~cell_pixels:None;
  refused (Cmd.Music_import_midi (Filename.get_temp_dir_name ()))
    ~cell_pixels:None;
  Alcotest.(check (result unit string)) "the missing file is named"
    (Error "MIDI file not found: /nonexistent/masc-music-launch.mid")
    (Music_launch.with_launch ~cell_pixels:None
       (Cmd.Music_import_midi "/nonexistent/masc-music-launch.mid")
       (fun _ -> Ok ()));
  refused (Cmd.Score_view { sources = [ "\\title \"a\"" ]; index = 1 })
    ~cell_pixels:None

let test_music_lane_admission () =
  let module Wire = Masc_tui_protocol.Wire_music in
  let base_path = Filename.temp_dir "masc-music-lane" "" |> Unix.realpath in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let revision = "test-revision" in
  let bundle = Filename.concat base_path revision in
  let executable = Filename.concat bundle "viewer.mjs" in
  Fun.protect ~finally:(fun () -> rm_rf base_path)
    (fun () ->
      Unix.mkdir masc_root 0o700; Unix.mkdir bundle 0o700;
      Out_channel.with_open_bin executable (fun _ -> ());
      let cap = match Wire.decode_capabilities
          (`Assoc ["protocol", `Int 1; "installed", `Bool true; "revision", `String revision;
                   "workspace", `Assoc ["base_path", `String base_path; "masc_root", `String masc_root];
                   "lanes", `List [`Assoc ["instance_id", `String "one"; "incarnation", `String "one"]]]) with
        | Ok cap -> cap | Error reason -> Alcotest.fail reason in
      let admits ?selected cap =
        Result.is_ok (Music_launch.lane_executable ~base_path ~executable ~selected cap) in
      Alcotest.(check bool) "slash opens authorized workspace" true (admits cap);
      Alcotest.(check bool) "selected exact incarnation" true (admits ~selected:"one" cap);
      Alcotest.(check bool) "reattached Lane" false (admits ~selected:"old" cap);
      Alcotest.(check bool) "stopped Lane" false (admits {cap with lanes = []});
      Alcotest.(check bool) "stale incarnation" false
        (admits ~selected:"one" {cap with lanes = ["one", "replacement"]});
      Alcotest.(check bool) "different workspace" false (admits {cap with masc_root = base_path});
      Alcotest.(check bool) "music programs of another revision" false (admits {cap with revision = Some "old"});
      Alcotest.(check bool) "a server without Studio" false (admits {cap with revision = None});
      let play_cmd =
        Cmd.Play_media
          {
            epoch = Epoch.initial;
            source = `Local "/tmp/a.mid";
            mime_type = Some "audio/midi";
            label = "a.mid";
          }
      in
      Alcotest.(check bool) "read session may play a MIDI attachment" true
        (Rbac_policy.is_cmd_allowed Rbac.worker_session play_cmd);
      Alcotest.(check bool) "read session cannot open the write-capable MIDI importer" false
        (Rbac_policy.is_cmd_allowed Rbac.worker_session
           (Cmd.Open_terminal_program (Cmd.Music_import_midi "/tmp/a.mid")));
      Alcotest.(check bool) "admin session may open the MIDI importer through Lane admission" true
        (Rbac_policy.is_cmd_allowed Rbac.admin_session
           (Cmd.Open_terminal_program (Cmd.Music_import_midi "/tmp/a.mid"))))

let test_music_launch_score_bundle () =
  let sources = [ "\\title \"newest\""; "\\title \"older\"" ] in
  let seen = ref None in
  let result =
    Music_launch.with_launch ~cell_pixels:(Some (9, 18))
      (Cmd.Score_view { sources; index = 2 })
      (fun launch ->
        match launch with
        | Music_launch.Score { bundle; index; cell_pixels } ->
            seen := Some bundle;
            Alcotest.(check int) "index reaches the viewer" 2 index;
            Alcotest.(check (pair int int)) "cell size reaches the viewer"
              (9, 18) cell_pixels;
            let json = Yojson.Safe.from_file bundle in
            Alcotest.(check (list string))
              "the bundle lists every source in order" sources
              (Yojson.Safe.Util.member "sources" json
              |> Yojson.Safe.Util.to_list
              |> List.map Yojson.Safe.Util.to_string);
            Ok ()
        | Music_launch.Workbench _ | Music_launch.Studio_file _ | Music_launch.Import_midi _ ->
            Error "a score request resolved to another program")
  in
  Alcotest.(check (result unit string)) "the launch succeeds" (Ok ()) result;
  (match !seen with
   | Some bundle ->
       Alcotest.(check bool) "the bundle is removed after the viewer exits"
         false (Sys.file_exists bundle)
   | None -> Alcotest.fail "the continuation never ran");
  let kept = ref None in
  let failed =
    Music_launch.with_launch ~cell_pixels:(Some (9, 18))
      (Cmd.Score_view { sources; index = 1 })
      (fun launch ->
        (match launch with
         | Music_launch.Score { bundle; _ } -> kept := Some bundle
         | Music_launch.Workbench _ | Music_launch.Studio_file _ | Music_launch.Import_midi _ -> ());
        Error "viewer failed")
  in
  Alcotest.(check (result unit string)) "the viewer's error comes back"
    (Error "viewer failed") failed;
  match !kept with
  | Some bundle ->
      Alcotest.(check bool) "the bundle is removed after a failure" false
        (Sys.file_exists bundle)
  | None -> Alcotest.fail "the continuation never ran"

(* Run [f] with this process's fd 2 pointed at a temp file. Returns what [f]
   returned and the text written to fd 2 meanwhile. *)
let with_stderr_in_file f =
  let path = Filename.temp_file "masc-music-launch-" ".stderr" in
  let saved = Unix.dup ~cloexec:true Unix.stderr in
  let capture = Unix.openfile path [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
  Unix.dup2 capture Unix.stderr;
  Unix.close capture;
  let restore () =
    flush stderr;
    Unix.dup2 saved Unix.stderr;
    Unix.close saved
  in
  let result = Fun.protect ~finally:restore f in
  let text = In_channel.with_open_bin path In_channel.input_all in
  Sys.remove path;
  (result, text)

let test_music_launch_run () =
  let parent = Sys.getenv_opt "MASC_TUI_MUSIC_PALETTE" in
  let receipt = Filename.temp_file "masc-music-palette" ".json" in
  Fun.protect ~finally:(fun () -> Sys.remove receipt) (fun () ->
    let theme = Theme.of_preset Theme.Paper_light in
    let result = Music_launch.run ~theme:(theme, Masc_tui_term.Color.Truecolor) ~executable:"/bin/sh"
        ["-c"; {|printf '%s' "$MASC_TUI_MUSIC_PALETTE" > "$1"|}; "probe"; receipt] in
    Alcotest.(check (result unit string)) "palette reaches the interactive child" (Ok ()) result;
    let payload = Yojson.Safe.from_file receipt in
    let open Yojson.Safe.Util in
    Alcotest.(check int) "resolved surface" theme.surface_0 (member "surface" payload |> to_int);
    Alcotest.(check int) "selection ink" theme.selection_fg (member "selection_fg" payload |> to_int);
    Alcotest.(check int) "score page uses resolved paper" theme.surface_0
      (member "score" payload |> member "paper" |> to_int);
    Alcotest.(check (option string)) "handoff keeps the parent environment"
      parent (Sys.getenv_opt "MASC_TUI_MUSIC_PALETTE"));
  let sh script = Music_launch.run ~executable:"/bin/sh" [ "-c"; script ] in
  let result, logged =
    with_stderr_in_file (fun () ->
        sh "echo 'notice: edits kept at /tmp/x' >&2; exit 0")
  in
  Alcotest.(check (result unit string)) "a clean exit stays Ok" (Ok ()) result;
  Alcotest.(check string)
    "what the viewer wrote lands in this process's stderr"
    "masc-alphatex stderr:\nnotice: edits kept at /tmp/x\n" logged;
  let result, logged = with_stderr_in_file (fun () -> sh "exit 0") in
  Alcotest.(check (result unit string)) "a silent exit is Ok" (Ok ()) result;
  Alcotest.(check string) "a silent viewer leaves the log alone" "" logged;
  let result, logged =
    with_stderr_in_file (fun () ->
        sh "echo first >&2; echo 'bad midi' >&2; echo >&2; exit 3")
  in
  Alcotest.(check (result unit string))
    "the last non-blank stderr line ends the message"
    (Error "masc-alphatex exited with status 3: bad midi")
    result;
  Alcotest.(check string) "the whole text reaches the log too"
    "masc-alphatex stderr:\nfirst\nbad midi\n\n" logged;
  Alcotest.(check (result unit string)) "no stderr, no detail"
    (Error "masc-alphatex exited with status 4")
    (sh "exit 4");
  (match sh "kill -9 $$" with
   | Error detail ->
       Alcotest.(check bool) "a signal is named" true
         (String.starts_with ~prefix:"masc-alphatex ended on signal" detail)
   | Ok () -> Alcotest.fail "a killed viewer is an error");
  match Music_launch.run ~executable:"/nonexistent/masc-alphatex" [] with
  | Error _ -> ()
  | Ok () -> Alcotest.fail "a missing executable is an error"

let test_graphql_forbidden_code_maps_to_403_and_latches () =
  (* 1. Path predicate covers /graphql and /graphql?... only. *)
  Alcotest.(check bool) "/graphql is graphql" true
    (Executor_http.is_graphql_path "/graphql");
  Alcotest.(check bool) "/graphql?query=... is graphql" true
    (Executor_http.is_graphql_path "/graphql?query=%7B__typename%7D");
  Alcotest.(check bool) "/graphql2 is not graphql" false
    (Executor_http.is_graphql_path "/graphql2");
  Alcotest.(check bool) "REST path is not graphql" false
    (Executor_http.is_graphql_path "/api/v1/keepers/alpha/checkpoints");
  let keeper = "unshared-alpha" in
  let decode = Masc_tui_protocol.Wire_keeper_checkpoints.decode_keeper_checkpoints in
  (* 2. GraphQL FORBIDDEN error (even with partial data) maps to HTTP 403 and
        triggers the checkpoints_auth_denied latch in Update.step. *)
  let forbidden_body =
    {|{"data":{"keeperCheckpoints":{"keeper":"unshared-alpha"}},"errors":[{"message":"caller is not authorized for this Keeper","extensions":{"code":"FORBIDDEN"}}]}|}
  in
  let forbidden_res =
    Executor_http.decode_raw_json_body ~is_graphql:true ~decode forbidden_body
  in
  (match forbidden_res with
  | Error (Msg.Http_error { status = 403; body; api_error = None }) ->
      Alcotest.(check string) "FORBIDDEN message preserved"
        "caller is not authorized for this Keeper" body
  | Ok _ | Error _ ->
      Alcotest.fail "expected Http_error { status = 403 } for FORBIDDEN code");
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let m_denied, _ =
    Update.step ~now:Clock.Mono.zero base
      (Msg.Http_reply
         {
           epoch = base.epoch;
           reply =
             Msg.Reply_keeper_checkpoints { keeper; result = forbidden_res };
         })
  in
  Alcotest.(check bool) "FORBIDDEN sets checkpoints_auth_denied latch" true
    (Keeper_context_store.get_keeper ~keeper m_denied.keeper_context)
      .checkpoints_auth_denied;
  (* 3. GraphQL error without extensions.code = "FORBIDDEN" stays Decode_error
        and does not latch auth_denied. *)
  let failed_body =
    {|{"data":null,"errors":[{"message":"keeper \"unshared-alpha\" not found"}]}|}
  in
  let failed_res =
    Executor_http.decode_raw_json_body ~is_graphql:true ~decode failed_body
  in
  (match failed_res with
  | Error (Msg.Decode_error _) -> ()
  | Ok _ | Error _ ->
      Alcotest.fail "expected Decode_error when extensions.code is absent");
  let m_not_denied, _ =
    Update.step ~now:Clock.Mono.zero base
      (Msg.Http_reply
         {
           epoch = base.epoch;
           reply = Msg.Reply_keeper_checkpoints { keeper; result = failed_res };
         })
  in
  Alcotest.(check bool) "non-FORBIDDEN error leaves checkpoints_auth_denied false"
    false
    (Keeper_context_store.get_keeper ~keeper m_not_denied.keeper_context)
      .checkpoints_auth_denied;
  (* 4. Non-GraphQL path does not apply GraphQL FORBIDDEN envelope check. *)
  let rest_decode _ = Ok "rest-ok" in
  match
    Executor_http.decode_raw_json_body ~is_graphql:false ~decode:rest_decode
      forbidden_body
  with
  | Ok "rest-ok" -> ()
  | Ok _ | Error _ ->
      Alcotest.fail "REST path must not be intercepted by GraphQL FORBIDDEN"

let () =
  Alcotest.run "masc_tui_app"
    [
      ( "music_launch"
      , [ Alcotest.test_case "viewer arguments and missing MIDI input" `Quick
            test_music_launch_args;
          Alcotest.test_case "live Lane and local workspace admission" `Quick test_music_lane_admission;
          Alcotest.test_case "score bundle lives only while the viewer runs" `Quick
            test_music_launch_score_bundle;
          Alcotest.test_case "viewer exit, signal and stderr detail" `Quick
            test_music_launch_run ] );
      ( "cli_args"
      , [
          Alcotest.test_case "info flags (--version, --build-commit, --help)"
            `Quick test_cli_info_flags;
          Alcotest.test_case "flags, URLs, themes, languages" `Quick
            test_cli_flags_and_urls;
          Alcotest.test_case "canonical named workspace"
            `Quick test_cli_named_workspace_root;
          Alcotest.test_case "workspace is not read from the environment" `Quick
            test_cli_workspace_ignores_the_environment;
          Alcotest.test_case "invalid ports, themes, langs, URLs rejected"
            `Quick test_cli_rejects_invalid_inputs;
          Alcotest.test_case "non-TTY exit code 2 detection" `Quick
            test_cli_non_tty_detection;
        ] );
      ( "frame_scheduler"
      , [
          Alcotest.test_case "60 FPS burst, 0 Hz idle sleep, rolling telemetry"
            `Quick test_scheduler_60fps_burst_and_0hz_idle;
          Alcotest.test_case "30 FPS animation & backpressure frame skip" `Quick
            test_scheduler_backpressure_and_animation;
          Alcotest.test_case "Work Task selection presentation and backpressure" `Quick
            test_scheduler_work_task_selection;
          Alcotest.test_case "empty diff before a settled update" `Quick
            test_scheduler_empty_diff_before_settlement;
        ] );
      ( "wake_bell_and_signals"
      , [
          Alcotest.test_case "lock-free bitmask coalesce & drain" `Quick
            test_wake_bell_coalesce_and_drain;
          Alcotest.test_case "signal pipe wake & timed timeout" `Quick
            test_wake_bell_signal_pipe_and_timeout;
          Alcotest.test_case "POSIX signal state machine & switch restore"
            `Quick test_signals_state_machine_and_restore;
          Alcotest.test_case "Ctrl+C arm, 3s auto-expire & withdraw on Paste/Mouse"
            `Quick test_ctrl_c_arm_expire_and_withdraw_on_paste_mouse;
        ] );
      ( "cmd_executor"
      , [
          Alcotest.test_case "local-operator session loading, Cookie/CSRF headers & SSE path"
            `Quick test_cmd_executor_auth_and_headers;
          Alcotest.test_case "stream mappings, URL safety & editor paths" `Quick
            test_cmd_executor_mappings_and_url_safety;
          Alcotest.test_case "async dispatch, Ui_bus replies & cancellation"
            `Quick test_cmd_executor_dispatch_and_cancellation;
          Alcotest.test_case
            "GET /health 401/403 anonymous fallback & explicit credential override"
            `Quick test_health_anon_fallback_and_explicit_token_override;
          Alcotest.test_case
            "account local-login keeps identity and SSE credentials"
            `Quick test_account_credentials;
          Alcotest.test_case
            "MA personal keepers 7-endpoint loopback HTTP roundtrip & strict assign key order"
            `Quick test_ma_personal_keepers_loopback_http;
          Alcotest.test_case
            "remote --url blocks local TOML $EDITOR & Target_keeper_create refuses fallback"
            `Quick test_remote_editor_escape_hatch_blocked;
          Alcotest.test_case "bus_key hash invariant, batch log stream & health readiness"
            `Quick test_bus_key_hash_and_stream_frames;
          Alcotest.test_case "ordered daily and named tool series receipts before drain"
            `Quick test_tool_series_receipts_share_stream_order;
          Alcotest.test_case "Planning keeps ordered Goal and Task receipts across refreshes"
            `Quick test_planning_retains_completed_tasks_across_refresh;
          Alcotest.test_case "Keeper sandbox GraphQL outcomes survive the command boundary"
            `Quick test_keeper_sandbox_typed_outcomes;
          Alcotest.test_case "a Keeper sandbox reply survives a late previous workspace reply"
            `Quick test_keeper_sandbox_current_epoch_survives_late_reply;
          Alcotest.test_case "a current Fleet sandbox denial survives a late previous workspace reply"
            `Quick test_fleet_sandbox_current_denial_survives_late_reply;
          Alcotest.test_case "Rocq revalidation keeps both request generations"
            `Quick test_rocq_refresh_keeps_the_request_generation;
          Alcotest.test_case "Artifact reads retain the store outage retry policy"
            `Quick test_artifact_store_outages_are_retryable;
          Alcotest.test_case "Artifact list keeps invalidations during an admitted GET"
            `Quick test_artifact_list_respects_invalidation_during_read;
          Alcotest.test_case "queue drawer follows HTTP keysets across overlapping refreshes"
            `Quick test_queue_drawer_walks_all_http_pages;
          Alcotest.test_case "roster replies survive an older generation finishing last"
            `Quick test_roster_replies_survive_an_older_epoch_finishing_last;
          Alcotest.test_case "Observer resumes only within the same session"
            `Quick test_observer_reconnect_after_session_change;
          Alcotest.test_case "SSE subscriptions disconnect through their own callbacks"
            `Quick test_sse_disconnect_uses_the_subscription_owner;
          Alcotest.test_case "machine streams pin the view scope through reconnect"
            `Quick test_machine_stream_pins_view_scope;
          Alcotest.test_case "SSE streams stop with Disconnected on permanent HTTP 4xx"
            `Quick test_sse_hub_stops_on_permanent_4xx;
          Alcotest.test_case "setup login stream propagates non-terminal error & delivers terminal receipt once"
            `Quick test_setup_login_stream_error_and_single_delivery;
          Alcotest.test_case "setup login EOF closes only the matching input form"
            `Quick test_setup_login_interruption_closes_owned_input;
          Alcotest.test_case "setup login stream output/auth_url/device_code/input_ready & OAuth tick gate"
            `Quick test_setup_login_stream_output_auth_url_input_ready_and_oauth_tick_gate;
          Alcotest.test_case "chat stream reattach decision" `Quick
            test_chat_reattach_decision;
          Alcotest.test_case "Harness follow-up keeps the last settled read"
            `Quick test_harness_followup_preserves_undrained_sample;
          Alcotest.test_case "github login stream catches non-cancel exceptions and emits done"
            `Quick test_github_login_stream_exception_emits_done;
          Alcotest.test_case "Feature Wave 1: OSC 52 wrapping & safe atomic artifact export"
            `Quick test_feature_wave1_osc52_and_artifact_export_safety;
          Alcotest.test_case "P1-4/P1-6: bounded clipboard & URL opener + async Edit_wiki_page"
            `Quick test_bounded_clipboard_url_opener_and_async_wiki_editor;
          Alcotest.test_case "exhaustive per-endpoint timeout budgets & Timeout_detail chat reattach"
            `Quick test_timeout_budgets_and_reattach_on_timeout_detail;
          Alcotest.test_case "GraphQL FORBIDDEN extensions.code maps to HTTP 403 and latches auth_denied"
            `Quick test_graphql_forbidden_code_maps_to_403_and_latches;
        ] );
      ( "app"
      , [
          Alcotest.test_case "server starting retry wakes the idle app"
            `Quick test_server_starting_retry_wakes_idle_app;
          Alcotest.test_case "Kitty Ctrl+C detection & 100ms voice tick gating"
            `Quick test_app_ctrl_c_and_voice_tick_gate;
          Alcotest.test_case "caller stderr exit line & local tz offset" `Quick
            test_exit_line_fd_and_local_tz_offset;
          Alcotest.test_case "P2-1 Voice_runner ffmpeg avfoundation argv & mouse capture toggle"
            `Quick test_p2_voice_runner_ffmpeg_and_mouse_capture;
        ] );
    ]
