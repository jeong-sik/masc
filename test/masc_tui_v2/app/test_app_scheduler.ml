open Masc_tui_core
open Masc_tui_store
open Masc_tui_app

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
  let s_skipped = Frame_scheduler.record_skipped_backpressure s in
  Alcotest.(check bool) "still dirty after backpressure skip" true
    (Frame_scheduler.is_dirty s_skipped);
  Alcotest.(check int) "frames_skipped_backpressure" 1
    (Frame_scheduler.telemetry s_skipped).frames_skipped_backpressure

let check_late_task_frame_loss ~now ~input (model, selection, frame) =
  let open Masc_tui_term in
  let presenter = Presenter.create ~cols:3 ~rows:1 ~capabilities:Presenter.default_capabilities in
  let present write = Presenter.present_back presenter ~cursor:Presenter.hidden_cursor ~write in
  let scheduler = ref frame and work_selection = ref selection in
  let drawer_action : Queue_drawer_work.run_next =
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
    goal_link = Unlinked; contract = None; created_at = None; updated_at = None;
    unanswered_rejection = None } in
  let rows = [task "first"; task "second"] in
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let work = Work_store.apply_planning ~observed_at:(Clock.Mono.of_ns 0L)
      (Tui_planning_fixture.snapshot ~goals:[] ~tasks:rows) m.work in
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
  let skipped = second, requested, record_skipped_backpressure frame in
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
    {first with work = Work_store.apply_planning ~observed_at:now (Tui_planning_fixture.snapshot ~goals:[] ~tasks) first.work} in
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
    reply = Msg.Reply_planning (Ok (Tui_planning_fixture.snapshot ~goals:[] ~tasks)) } in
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
  let pending = record_skipped_backpressure (mark_observation empty) in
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

let suites =
  [ ( "frame_scheduler"
    , [ Alcotest.test_case "60 FPS burst, 0 Hz idle sleep, rolling telemetry"
            `Quick test_scheduler_60fps_burst_and_0hz_idle
      ; Alcotest.test_case "30 FPS animation & backpressure frame skip" `Quick
            test_scheduler_backpressure_and_animation
      ; Alcotest.test_case "Work Task selection presentation and backpressure" `Quick
            test_scheduler_work_task_selection
      ; Alcotest.test_case "empty diff before a settled update" `Quick
            test_scheduler_empty_diff_before_settlement
      ] )
  ; ( "wake_bell_and_signals"
    , [ Alcotest.test_case "lock-free bitmask coalesce & drain" `Quick
            test_wake_bell_coalesce_and_drain
      ; Alcotest.test_case "signal pipe wake & timed timeout" `Quick
            test_wake_bell_signal_pipe_and_timeout
      ; Alcotest.test_case "POSIX signal state machine & switch restore"
            `Quick test_signals_state_machine_and_restore
      ; Alcotest.test_case "Ctrl+C arm, 3s auto-expire & withdraw on Paste/Mouse"
            `Quick test_ctrl_c_arm_expire_and_withdraw_on_paste_mouse
      ] )
  ]
