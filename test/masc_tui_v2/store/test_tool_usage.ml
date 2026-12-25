open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

let t0 = Clock.Mono.of_ns 1_000_000_000L
let t1 = Clock.Mono.of_ns 2_000_000_000L
let t2 = Clock.Mono.of_ns 3_000_000_000L

let initial () =
  let m = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
  { m with nav = { m.nav with workspace = Nav.Runtime }
  ; runtime = Runtime_state.set_tab Nav.Runtime_tools_usage m.runtime }

let summary ?tool ?(width = `Hour) ?(generated = 7200.) calls : Wire_tool_series.summary =
  { tool_filter = tool; total_calls = calls; total_failures = 0; total_deferred = 0
  ; p50_ms = Some 7.; p95_ms = Some 30.
  ; failure_classes = { dependency_unavailable = 0; policy_rejection = 0;
      runtime_failure = 0; workflow_rejection = 0; operator_cancelled = 0; unclassified = 0 }
  ; series = { generated_at_unix = generated; bucket_width = width; utc_offset_min = 0
      ; buckets =
          [ { start_unix = 0.; activity = Series_active
                { calls = calls - 1; failures = 0; deferred = 0; p95_ms = 30. } }
          ; { start_unix = (if width = `Hour then 3600. else 86400.)
            ; activity = Series_active { calls = 1; failures = 0; deferred = 0; p95_ms = 2. } } ] } }

let apply ?(started_at = t0) ?(now = t1) (m : Model.t) query result =
  fst (Update.step ~now m (Msg.Http_reply
      { epoch = m.epoch; reply = Msg.Reply_tool_series {query; started_at; result} }))

let live (m : Model.t) report =
  fst (Update.step ~now:t1 m (Msg.Sse_event {epoch = m.epoch; event = Msg.Sse_tool_series report}))

let error = Error (Msg.Http_error {status = 503; body = "unavailable"; api_error = None})
let cycle (m : Model.t) = { m with runtime = Runtime_tools_store.cycle_tools_window m.runtime }

let check_calls label expected (slot : Tool_usage.slot) =
  Alcotest.(check (option int)) label expected
    (Option.map (fun (s : Wire_tool_series.summary) -> s.total_calls)
       (Observed.to_option slot))

let test_windows () =
  let day = apply (initial ()) Tool_usage.daily (Ok (summary 100)) in
  let week = cycle day in
  check_calls "daily calls do not become weekly calls" None (Runtime_tools_store.selected_tool_usage week.runtime);
  let read = Tool_usage.selected week.runtime.tool_usage in
  let weekly = apply week read (Ok (summary ~width:`Day 700)) in
  let longer = cycle weekly in
  check_calls "changing between daily buckets drops the old period" None
    (Runtime_tools_store.selected_tool_usage longer.runtime);
  let current = Tool_usage.selected longer.runtime.tool_usage in
  let newer = apply longer current (Ok (summary ~width:`Day 1450)) in
  let late = apply (apply newer read error) read (Ok (summary ~width:`Day 750)) in
  let held = Runtime_tools_store.selected_tool_usage late.runtime in
  check_calls "late success cannot replace a different window" (Some 1450) held;
  Alcotest.(check bool) "late failure does not mark the current answer stale"
    false (Observed.is_stale held);
  let live = live late (summary ~generated:7210. 120) in
  check_calls "a live daily summary leaves the fortnight intact" (Some 1450)
    (Runtime_tools_store.selected_tool_usage live.runtime);
  check_calls "the next day view reuses the actual live total" (Some 120)
    (Runtime_tools_store.selected_tool_usage (cycle live).runtime)

let test_detail () =
  let base = initial () in
  let selected = { base with nav = { base.nav with inspector = Some (Nav.Tool_inspector "new") } } in
  let for_tool name = Option.get (Tool_usage.for_tool base.runtime.tool_usage name) in
  let newer = apply selected (for_tool "new") (Ok (summary ~tool:"new" 40)) in
  let old = for_tool "old" in
  let late = apply (apply newer old error) old (Ok (summary ~tool:"old" 15)) in
  let report = Tool_usage.detail ~tool:"new" late.runtime.tool_usage in
  check_calls "the inspected tool owns the result" (Some 40) report;
  Alcotest.(check bool) "a different tool cannot fail this read" false (Observed.is_stale report);
  let week = cycle late in
  check_calls "same tool, different period" None (Tool_usage.detail ~tool:"new" week.runtime.tool_usage);
  Alcotest.(check bool) "empty inspector cannot read the fleet as a tool" true
    (Option.is_none (Tool_usage.for_tool base.runtime.tool_usage " "))

let test_order () =
  let base = live (initial ()) (summary ~generated:7300. 100) in
  let old = apply ~now:t2 base Tool_usage.daily (Ok (summary 65)) in
  let stale_error = apply ~now:t2 old Tool_usage.daily error in
  let m = live stale_error (summary ~generated:7290. 90) in
  let report = Runtime_tools_store.daily_tool_usage m.runtime in
  check_calls "a superseded read or old stream cannot replace a newer answer" (Some 100) report;
  Alcotest.(check bool) "the newer observation stays fresh" false (Observed.is_stale report);
  let hero = Pulse_scorecard.pulse_hero_metrics m in
  Alcotest.(check (option (float 0.))) "the window p95 differs from its last bucket"
    (Some 30.) (Observed.to_option hero.p95_latency_ms);
  let failed = apply ~started_at:t1 ~now:t2 m Tool_usage.daily error in
  let hero = Pulse_scorecard.pulse_hero_metrics failed in
  Alcotest.(check bool) "a current failure marks the held count stale" true
    (Observed.is_stale hero.tool_calls_24h);
  Alcotest.(check bool) "the latency retains the same observation time" true
    (Option.equal Clock.Mono.equal (Some t1) (Observed.observed_at hero.p95_latency_ms))

let test_notice_while_running () =
  let base = initial () in
  let get = Cmd.Get_tool_series Tool_usage.daily in
  let reserve ~now =
    let read = Cmd.read_of_get ~epoch:base.epoch ~now get in
    Tool_usage.reserve ~read Tool_usage.daily
  in
  let tool_usage =
    Tool_usage.empty |> reserve ~now:t0 |> Tool_usage.invalidate ~now:t1 |> reserve ~now:t1
  in
  let sent = { base with runtime = { base.runtime with tool_usage } } in
  let only = apply ~started_at:t2 ~now:t2 sent Tool_usage.daily (Ok (summary 80)) in
  Alcotest.(check bool) "a newer GET covers the notice without an earlier answer" false
    (Observed.is_stale (Runtime_tools_store.daily_tool_usage only.runtime));
  let first = apply ~started_at:t0 ~now:t2 sent Tool_usage.daily (Ok (summary 35)) in
  let slot = Runtime_tools_store.daily_tool_usage first.runtime in
  check_calls "a queued refresh does not starve the active read" (Some 35) slot;
  Alcotest.(check bool) "the later notice keeps the result stale" true (Observed.is_stale slot);
  let last = apply ~started_at:t2 ~now:t2 first Tool_usage.daily (Ok (summary ~generated:7300. 80)) in
  let slot = Runtime_tools_store.daily_tool_usage last.runtime in
  check_calls "the follow-up lands" (Some 80) slot;
  Alcotest.(check bool) "the follow-up settles the notice" false (Observed.is_stale slot)

let test_service_order () =
  let older = summary ~generated:7300. 100 in
  let fresher = summary ~generated:7310. 120 in
  let apply_report m report = apply ~now:t2 m Tool_usage.daily (Ok report) in
  let read_first = live (apply_report (initial ()) fresher) older in
  let live_first = apply_report (live (initial ()) older) fresher in
  let late = apply ~started_at:t2 ~now:t2
      (live (initial ()) fresher) Tool_usage.daily (Ok older) in
  List.iter (fun (m : Model.t) ->
    check_calls "the later server observation wins either delivery order" (Some 120)
      (Runtime_tools_store.daily_tool_usage m.runtime)) [read_first; live_first; late]

let test_coalesced_order () =
  let older = apply ~now:t2 (initial ()) Tool_usage.daily (Ok (summary 10)) in
  (* The follow-up starts in the executor before the UI drains the first reply. *)
  let newer = apply ~started_at:t1 ~now:t2 older Tool_usage.daily (Ok (summary ~generated:7300. 80)) in
  check_calls "the follow-up owns the latest result" (Some 80)
    (Runtime_tools_store.daily_tool_usage newer.runtime);
  let restored = apply ~started_at:t1 ~now:t2
      (apply ~now:t2 (initial ()) Tool_usage.daily error) Tool_usage.daily (Ok (summary 100)) in
  check_calls "a later read repairs the delayed failure" (Some 100)
    (Runtime_tools_store.daily_tool_usage restored.runtime)

let key k = Msg.Key_event { key = k; mods = {ctrl = false; alt = false; shift = false} }

let series_requests cmds =
  Cmd.flatten cmds |> List.filter_map (function
    | Cmd.Http_get { req = Cmd.Get_tool_series query; _ } -> Some query
    | _ -> None)

let test_idle_latency () =
  let module S = Masc_tui_ui.Chart.Series in
  let sample = summary 10 in
  let active p95_ms = Wire_tool_series.Series_active {calls=10; failures=0; deferred=0; p95_ms} in
  let report last = { sample with series = { sample.series with buckets =
      [{ start_unix=0.; activity=active 40. }; { start_unix=3600.; activity=last }] } } in
  let day = live (initial ()) (report Series_idle) in
  let buckets =
    match Runtime_spend_store.velocity_series_24h day.runtime with
    | Velocity_tool_calls_and_p95 buckets -> buckets
    | Velocity_empty | Velocity_calls_and_spend _ | Velocity_tokens _ ->
        Alcotest.fail "expected daily tool data"
  in
  let stats metric buckets =
    let cur, peak, avg = S.stats ~observed_at:t1 (Tool_usage.samples metric buckets) in
    Observed.to_option cur, Observed.to_option peak, Observed.to_option avg
  in
  let value = Alcotest.(option (float 0.)) in
  let check label current peak average =
    Alcotest.(check (triple value value value)) label (current, peak, average)
  in
  check "count the idle interval" (Some 0.) (Some 10.) (Some 5.) (stats Calls buckets);
  check "failures were observed" (Some 0.) (Some 0.) (Some 0.) (stats Failures buckets);
  check "idle latency is absent" None (Some 40.) (Some 40.) (stats Latency_p95 buckets);
  check "zero latency was measured" (Some 0.) (Some 40.) (Some 20.)
    (stats Latency_p95 (report (active 0.)).series.buckets);
  let current, peak, avg = S.stats ~observed_at:t2 [|S.sample Float.nan; S.Absent; S.Unread|] in
  Alcotest.(check bool) "a gap supplies no current or history" true
    (match current, peak, avg with Observed.Unreported, Absent, Absent -> true | _ -> false)

let test_settled_rates () =
  let check label expected ~calls ~failures ~deferred =
    Alcotest.(check (option (float 0.))) label expected
      (Wire_tool_series.failure_percent ~calls ~failures ~deferred)
  in
  check "idle" None ~calls:0 ~failures:0 ~deferred:0;
  check "still in progress" None ~calls:3 ~failures:0 ~deferred:3;
  check "all settled calls succeeded" (Some 0.) ~calls:3 ~failures:0 ~deferred:1;
  check "one of two settled calls failed" (Some 50.) ~calls:3 ~failures:1 ~deferred:1;
  check "impossible totals" None ~calls:3 ~failures:2 ~deferred:2

let test_pulse_rate () =
  let sample = summary 3 in
  let check label expected ~failures ~deferred =
    let report = { sample with
      total_failures = failures; total_deferred = deferred;
      failure_classes = { sample.failure_classes with runtime_failure = failures };
      series = { sample.series with buckets = [
        { start_unix = 0.; activity = Series_active
            { calls = 3; failures; deferred; p95_ms = 30. } } ] } } in
    let hero = Pulse_scorecard.pulse_hero_metrics (live (initial ()) report) in
    Alcotest.(check (option (float 0.))) label expected
      (Observed.to_option hero.tool_error_rate_pct)
  in
  check "Pulse reports one of two completed calls" (Some 50.) ~failures:1 ~deferred:1;
  check "Pulse has no settled calls" None ~failures:0 ~deferred:3

let test_copy_usage () =
  let copy m =
    let _, cmds = Update.execute_action ~now:t2 m Keymap.Copy_selected in
    List.find_map (function Cmd.Copy_clipboard text -> Some text | _ -> None)
      (Cmd.flatten cmds)
  in
  let empty = initial () in
  Alcotest.(check bool) "no observation cannot be copied" true (Option.is_none (copy empty));
  let week = cycle (live empty (summary 100)) in
  Alcotest.(check bool) "daily usage cannot substitute for weekly usage" true (Option.is_none (copy week));
  let week = apply week (Tool_usage.selected week.runtime.tool_usage) (Ok (summary ~width:`Day 700)) in
  let payload =
    match copy week with
    | Some json -> Yojson.Safe.from_string json
    | None -> Alcotest.fail "usage did not supply the clipboard"
  in
  let open Yojson.Safe.Util in
  Alcotest.(check int) "copy the selected period" 168 (payload |> member "hours" |> to_int);
  Alcotest.(check int) "copy its call count" 700 (payload |> member "calls" |> to_int);
  Alcotest.(check (float 0.)) "copy the overall latency" 30. (payload |> member "p95_ms" |> to_float)

let test_followup_behind_hidden_notice () =
  let base = initial () in
  let read = Cmd.read_of_get ~epoch:base.epoch ~now:t0 (Cmd.Get_tool_series Tool_usage.daily) in
  let tool_usage = Tool_usage.reserve ~read Tool_usage.daily Tool_usage.empty in
  let sent = { base with runtime = {base.runtime with tool_usage} } in
  let notice ~now m =
    View_fetches.tool_metrics_changed
      { m with Model.freshness = { m.Model.freshness with last_mono = now } }
  in
  let invalidated, _ = notice ~now:t1 sent in
  let first = apply ~started_at:t0 ~now:t1 invalidated Tool_usage.daily (Ok (summary 35)) in
  let hidden, _ = Nav_jump.switch_workspace first Nav.Work in
  let pending, reads = notice ~now:t2 hidden in
  Alcotest.(check int) "hidden notice has no third GET" 0 (List.length (series_requests reads));
  let late = apply ~started_at:t1 ~now:t2 pending Tool_usage.daily (Ok (summary ~generated:7300. 80)) in
  let slot = Runtime_tools_store.daily_tool_usage late.runtime in
  check_calls "keep the latest available observation" (Some 80) slot;
  Alcotest.(check bool) "the hidden notice postdates this follow-up" true (Observed.is_stale slot);
  let _, cmds = Nav_jump.switch_workspace late Nav.Pulse in
  Alcotest.(check bool) "returning to a visible reader asks again" true
    (series_requests cmds = [Tool_usage.daily])

let test_leave_before_delivery () =
  let day = live (initial ()) (summary 100) in
  let stream = { day with freshness = { day.freshness with
      view_stream = Some (Health.Live { last_event_ns = t1; revision = 1 }) } } in
  let changed, reads = View_fetches.tool_metrics_changed stream in
  Alcotest.(check int) "the open stream owns the immediate refresh" 0
    (List.length (series_requests reads));
  let _, cmds = Nav_jump.switch_workspace changed Nav.Pulse in
  Alcotest.(check bool) "leaving the stream before delivery re-reads the daily report" true
    (series_requests cmds = [Tool_usage.daily]);
  let current = live changed (summary ~generated:7300. 120) in
  let _, cmds = Nav_jump.switch_workspace current Nav.Pulse in
  Alcotest.(check int) "receipt of the newer sample settles the notice" 0
    (List.length (series_requests cmds))

let test_selection () =
  let select m = Update.step ~now:t1 m (key (Keymap.Input.Char "w")) in
  let day = apply (initial ()) Tool_usage.daily (Ok (summary 100)) in
  let week, cmds = select day in
  let check_week request =
    Alcotest.(check int) "the request spans the selected week" 168
      (Tool_usage.hours request.Tool_usage.window)
  in
  (match series_requests cmds with
   | [request] -> check_week request
   | _ -> Alcotest.fail "expected one weekly aggregate");
  Alcotest.(check bool) "an admitted read owns its empty slot" true
    (Observed.is_loading (Runtime_tools_store.selected_tool_usage week.runtime));
  let shown = { day with nav = { day.nav with inspector = Some (Nav.Tool_inspector "bash") } } in
  let named, cmds = select shown in
  let query =
    match List.find_opt (fun (q : Tool_usage.request) -> Option.is_some q.tool)
            (series_requests cmds) with
    | Some query -> query
    | None -> Alcotest.fail "expected a tool-scoped read"
  in
  check_week query;
  Alcotest.(check (option string)) "the query retains the inspected tool" (Some "bash") query.tool;
  let closed, _ = Update.step ~now:t2 named (key Keymap.Input.Escape) in
  let late = apply ~started_at:t1 ~now:t2 closed query (Ok (summary ~width:`Day ~tool:"bash" 60)) in
  Alcotest.(check bool) "a closed read cannot stall the next inspection" true
    (match Tool_usage.detail ~tool:"bash" late.runtime.tool_usage with
     | Observed.Unreported -> true | _ -> false)

let test_declared_domains () =
  let apply = Runtime_tools_store.apply_tools_dashboard ~observed_at:t0 in
  let groups = List.map Tool_domain.to_wire Tool_domain.all @ ["future"] in
  let catalog = Tui_tools_fixture.snapshot ~observed_at:t0
      (List.mapi (fun i _ -> "masc_board_" ^ string_of_int i, "", 0, 0) groups) in
  let entries = List.rev (List.map2
      (fun (e : Wire_tool_catalog.tool_catalog_entry) domain -> {e with domain})
      catalog.entries groups) in
  let state = apply {catalog with entries} Runtime_state.empty in
  let listed = (Runtime_tools_store.tool_catalog state).groups in
  Alcotest.(check (list string)) "declared domains, then an unknown one"
    groups (List.map (fun (g : Runtime_tools_store.tool_domain_group) -> g.domain) listed);
  let emptied = Runtime_tools_store.apply_tools_dashboard ~observed_at:t1
      (Tui_tools_fixture.snapshot ~observed_at:t1 []) state in
  Alcotest.(check bool) "an empty publication replaces the catalog" true
    (Runtime_tools_store.filtered_tool_catalog_entries emptied = [])

let test_alias_totals () =
  let snapshot = Tui_tools_fixture.snapshot ~observed_at:t0 ["backend", "", 3, 1] in
  let owner = List.hd snapshot.entries in
  let alias = {owner with name = "Read"; family = Some "files"} in
  let hidden = {owner with name = "private"; backend_name = "hidden"; observation = None} in
  let grouped ?(query = "") entries =
    let state = Runtime_tools_store.apply_tools_dashboard ~observed_at:t0
        {snapshot with entries} {Runtime_state.empty with filter_query = query} in
    let group = List.hd ((Runtime_tools_store.tool_catalog state).groups) in
    group.total_calls, List.length (Runtime_tools_store.filtered_tool_catalog_entries state)
  in
  let open Runtime_tools_store in
  Alcotest.(check bool) "one backend across two families" true
    (grouped [owner; alias] = (Observed_calls 3, 2));
  Alcotest.(check bool) "both labels are searchable by their owner" true
    (grouped ~query:"backend" [hidden; alias; owner] = (Observed_calls 3, 2));
  Alcotest.(check bool) "selecting an alias retains its owner's usage" true
    (grouped ~query:"read" [alias; owner] = (Observed_calls 3, 1));
  Alcotest.(check bool) "partially observed group" true
    (grouped [owner; alias; hidden] = (Partial_calls 3, 3));
  Alcotest.(check bool) "unobserved group" true
    (grouped [hidden] = (Unreported_calls, 1))

let test_tool_selection () =
  let catalog = Tui_tools_fixture.snapshot ~observed_at:t0
      [ "one", "", 1, 0; "two", "", 3, 1; "three", "", 7, 1 ] in
  let entries = List.map (fun (row : Wire_tool_catalog.tool_catalog_entry) ->
    if row.name = "three" then {row with domain = "files"}
    else {row with domain = "work"; family = Some "tasks"}) catalog.entries in
  let state = Runtime_tools_store.apply_tools_dashboard ~observed_at:t0 {catalog with entries}
      {Runtime_state.empty with active_tab = Nav.Runtime_tools_usage;
       tools_subview = Runtime_state.Tools_catalog_tree} in
  let name s = Option.map (fun (row : Wire_tool_catalog.tool_catalog_entry) -> row.name)
      (Runtime_tools_store.selected_tool_catalog_entry s) in
  let shrink = Tui_tools_fixture.snapshot ~observed_at:t1
      ["one", "", 1, 0; "two", "", 3, 0] in
  let reduced = Runtime_tools_store.apply_tools_dashboard ~observed_at:t1 shrink
      {state with tools_catalog_selected_index = 2} in
  Alcotest.(check (option string)) "one key after inventory reduction" (Some "two")
    (name (Runtime_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:(-1) reduced));
  let next = Runtime_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:1 state in
  Alcotest.(check (option string)) "select in group" (Some "one") (name next);
  Alcotest.(check (option string)) "move to the next domain" (Some "three")
    (name (Runtime_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:1 next));
  Alcotest.(check (option string)) "clamp to a filtered result" (Some "two")
    (name {next with filter_query = "two"});
  Alcotest.(check (option string)) "no matching tool" None (name {next with filter_query = "other"})

let test_catalog_read_order () =
  let open Tool_dashboard in
  let m = initial () in
  let reserve_at keeper now =
    let read = Cmd.read_of_get ~epoch:m.epoch ~now (Cmd.Get_tools_catalog {keeper}) in
    reserve ~keeper ~read
  in
  let reply keeper started_at n =
    let data = Tui_tools_fixture.snapshot ~observed_at:t2 ["Read", "", n, 0] in
    receive ~keeper ~started_at ~observed_at:t2 ~selected:(Some "alpha") (Ok data)
  in
  let alpha = Some "alpha" in
  let asked = reserve_at alpha t0 empty in
  let joined = reserve_at alpha t1 asked |> reply alpha t0 3 in
  Alcotest.(check bool) "a coalesced refresh honors the running read" true
    (Option.is_some (Observed.to_option (catalog joined)));
  let replaced = reserve_at None t1 asked |> reply alpha t0 3 in
  Alcotest.(check bool) "another URL can supersede the running read" true
    (Observed.is_loading (catalog replaced));
  let settled = reply None t1 4 replaced in
  Alcotest.(check bool) "the new read settles" false (Observed.is_loading (catalog settled));
  let changed = invalidate ~now:t2 settled |> reply alpha (Clock.Mono.after_ms t1 1) 3 in
  Alcotest.(check bool) "an old follow-up cannot swallow a notice" true
    (Observed.is_stale (catalog changed))

let test_inspector_backend () =
  let open Runtime_state in let open Runtime_tools_store in
  let base = initial () in
  let shown =
    {base with nav = {base.nav with inspector = Some (Nav.Tool_inspector "Write")}}
  in
  let publish ~started_at (m : Model.t) backend =
    let catalog = Tui_tools_fixture.snapshot ~observed_at:t1 ["Write", "", 3, 1] in
    let entry = { (List.hd catalog.entries) with backend_name = backend } in
    let result = Ok {catalog with entries = [entry]} in
    Update.step ~now:started_at m (Msg.Http_reply
      {epoch = m.epoch; reply = Msg.Reply_tools_dashboard { keeper = None; started_at; result }})
  in
  let expect_read owner cmds =
    match series_requests cmds with
    | [query] ->
      Alcotest.(check (option string)) "selected metric owner" (Some owner) query.tool;
      query
    | _ -> Alcotest.fail "expected one read for the current backend"
  in
  let old = expect_read "Write" (View_fetches.fetches_for_current_view shown) in
  let alias, follow = publish ~started_at:t0 shown "write_file" in
  let first = expect_read "write_file" follow in
  let detail (m : Model.t) = tool_detail ~name:"Write" m.runtime in
  Alcotest.(check bool) "the catalog started a replacement" true (Observed.is_loading (detail alias));
  let arrived = apply ~started_at:t0 ~now:t1 alias first (Ok (summary ~tool:"write_file" 3)) in
  let late = apply ~now:t1 arrived old (Ok (summary ~tool:"Write" 99)) in
  check_calls "ignore exact-name result for a projection" (Some 3) (detail late);
  let same, cmds = publish ~started_at:t1 late "write_file" in
  Alcotest.(check bool) "no repeat GET for an unchanged owner" true (series_requests cmds = []);
  let other, cmds = publish ~started_at:t2 same "save_file" in
  let second = expect_read "save_file" cmds in
  let late_error = apply ~started_at:t1 ~now:t2 other first error in
  Alcotest.(check bool) "old failure cannot settle a new binding" true
    (Observed.is_loading (detail late_error));
  let current = apply ~started_at:t2 ~now:t2 late_error second (Ok (summary ~tool:"save_file" 4)) in
  check_calls "the replacement is visible" (Some 4) (detail current);
  let filtered = {current with runtime = {current.runtime with filter_query = "elsewhere"}} in
  let _, cmds = Update.step ~now:t2 filtered (key (Keymap.Input.Char "w")) in
  let weekly = expect_read "save_file" cmds in
  Alcotest.(check int) "the selected period uses the same backend" 168
    (Tool_usage.hours weekly.window)

let () =
  let open Alcotest in
  run "tool usage"
    [ "ownership",
      [ test_case "catalog follows declared domains" `Quick test_declared_domains
      ; test_case "backend totals preserve aliases and omissions" `Quick test_alias_totals
      ; test_case "catalog selection follows grouping and filtering" `Quick test_tool_selection
      ; test_case "catalog requests can coalesce or overtake" `Quick test_catalog_read_order
      ; test_case "an open alias follows its backend across catalog refreshes" `Quick test_inspector_backend
      ; test_case "selected and daily windows" `Quick test_windows
      ; test_case "the selected tool owns both outcomes" `Quick test_detail
      ; test_case "notice during an active read" `Quick test_notice_while_running
      ; test_case "idle and zero latency" `Quick test_idle_latency
      ; test_case "settled failure rate" `Quick test_settled_rates
      ; test_case "settled failure rate on Pulse" `Quick test_pulse_rate
      ; test_case "copy the selected report" `Quick test_copy_usage
      ; test_case "notice after a coalesced GET started" `Quick test_followup_behind_hidden_notice
      ; test_case "leave stream before delivery" `Quick test_leave_before_delivery
      ; test_case "shared endpoint order" `Quick test_service_order
      ; test_case "executor order survives the UI drain" `Quick test_coalesced_order
      ; test_case "window key and inspector closure" `Quick test_selection
      ; test_case "an older read meets a newer live signal" `Quick test_order ] ]
