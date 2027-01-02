open Masc_tui_core
open Masc_tui_protocol

let get_cmd epoch req = Cmd.Http_get { epoch; req }

(* The operator's account usage is admin only: a notice re-reads it only for
   a session that may read it. *)
let admin_usage_cmds (m : Model.t) e reqs =
  List.filter_map
    (fun req ->
      if Rbac_policy.can_fetch_get m.auth_session req then Some (get_cmd e req)
      else None)
    reqs

let can_retain_keeper_turns (fleet : Fleet_state.t) =
  fleet.turns_background_refresh
  || match fleet.turns with
     | Observed.Value { freshness = Observed.Fresh; _ } -> true
     | Observed.Value { freshness = Observed.Stale; _ }
     | Observed.Loading _ | Observed.Absent | Observed.Failed _ | Observed.Unreported ->
         false

let keeper_queue_target (m : Model.t) =
  if Option.equal Nav.equal_overlay m.nav.overlay
       (Some (Nav.Queue_context Nav.Drawer_queue))
  then Model.target_keeper m
  else None

let is_viewing_keeper_context ~keeper (m : Model.t) =
  match m.nav.overlay with
  | Some (Nav.Queue_context Nav.Drawer_context) -> (
      match Model.target_keeper m with
      | Some target -> String.equal target keeper
      | None -> false)
  | Some
      ( Nav.Palette
      | Nav.Account
      | Nav.Settings _
      | Nav.Incidents
      | Nav.Queue_context (Nav.Drawer_queue | Nav.Drawer_schedules)
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Help
      | Nav.System_gate _ ) ->
      false
  | None -> (
      match Model.active_inspector m with
      | Some _ -> false
      | None ->
          Nav.equal_workspace m.nav.workspace Nav.Keepers
          && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_trace
          && Option.equal String.equal (Model.selected_keeper_name m)
               (Some keeper)
          &&
          let ks = Keeper_context_store.get_keeper ~keeper m.keeper_context in
          Keeper_context_store.equal_trace_section ks.trace_section
            Keeper_context_store.Trace_context)

let is_viewing_keeper_tool_calls ~keeper (m : Model.t) =
  if Option.is_some m.nav.overlay then false
  else
    match Model.active_inspector m with
    | Some _ -> false
    | None ->
        Nav.equal_workspace m.nav.workspace Nav.Keepers
        && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_trace
        && Option.equal String.equal (Model.selected_keeper_name m) (Some keeper)
        &&
        let ks = Keeper_context_store.get_keeper ~keeper m.keeper_context in
        Keeper_context_store.equal_trace_section ks.trace_section
          Keeper_context_store.Trace_tool_calls

let is_viewing_keeper_causal ~keeper (m : Model.t) =
  if Option.is_some m.nav.overlay then false
  else
    match Model.active_inspector m with
    | Some _ -> false
    | None ->
        Nav.equal_workspace m.nav.workspace Nav.Keepers
        && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_trace
        && Option.equal String.equal (Model.selected_keeper_name m) (Some keeper)
        &&
        let ks = Keeper_context_store.get_keeper ~keeper m.keeper_context in
        Keeper_context_store.equal_trace_section ks.trace_section
          Keeper_context_store.Trace_causal

(* The same rule as the tool calls section above: the read is sent only with
   no overlay or inspector in front. The personal Keepers mode is left out
   because its view plan reads no dive tab. *)
let is_viewing_keeper_metrics ~keeper (m : Model.t) =
  if Option.is_some m.nav.overlay then false
  else
    match Model.active_inspector m with
    | Some _ -> false
    | None ->
        Nav.equal_workspace m.nav.workspace Nav.Keepers
        && (not (Model.is_personal_keepers_mode m))
        && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_trace
        && Option.equal String.equal (Model.selected_keeper_name m) (Some keeper)
        &&
        let ks = Keeper_context_store.get_keeper ~keeper m.keeper_context in
        Keeper_context_store.equal_trace_section ks.trace_section
          Keeper_context_store.Trace_metrics_logs

let is_viewing_keeper_chat ~keeper (m : Model.t) =
  match Model.active_inspector m with
  | None ->
      Nav.equal_workspace m.nav.workspace Nav.Keepers
      && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_chat
      && Option.equal String.equal (Model.selected_keeper_name m) (Some keeper)
  | Some _ -> false

let active_memory_keeper (m : Model.t) =
  match Model.active_inspector m with
  | Some _ -> None
  | None -> (
      match m.nav.workspace with
      | Nav.Knowledge
        when Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_memory
        ->
          m.knowledge.memory_diff_keeper
      | Nav.Keepers
        when Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory ->
          Model.selected_keeper_name m
      | Nav.Pulse
      | Nav.Work
      | Nav.Knowledge
      | Nav.Keepers
      | Nav.Runtime
      | Nav.Infra ->
          None)

let is_viewing_memory (m : Model.t) =
  match Model.active_inspector m with
  | Some _ -> false
  | None -> (
      match m.nav.workspace with
      | Nav.Knowledge ->
          Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_memory
      | Nav.Keepers ->
          Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
      | Nav.Pulse | Nav.Work | Nav.Runtime | Nav.Infra -> false)

(* The views that read the schedule rows: Work's schedule list, the Keepers
   list's next-due column and a keeper's work tab, wherever it was opened. *)
let reads_schedules (m : Model.t) =
  match Model.active_inspector m with
  | Some _ -> false
  | None -> (
      match m.nav.workspace with
      | Nav.Pulse | Nav.Work | Nav.Keepers -> true
      | Nav.Knowledge | Nav.Runtime | Nav.Infra -> false)

(* The sandbox list is read again unless its last read failed for good. *)
let sandbox_list_read (m : Model.t) (infra : Infra_store.t) =
  match infra.sandboxes with
  | Observed.Failed { retryable = false; _ } -> []
  | Observed.Failed { retryable = true; _ } | Observed.Value _
  | Observed.Absent | Observed.Unreported | Observed.Loading _ ->
      [ get_cmd m.epoch Cmd.Get_sandboxes ]

(* A sandbox change reads the list again on Infra. Elsewhere the list stays
   stale until a screen that reads it (Pulse, Keepers, Infra) is shown. *)
let apply_sandbox_invalidation ?keeper (m : Model.t) =
  let infra = Infra_store.invalidate_sandboxes ?keeper m.infra in
  let next = { m with infra } in
  let fleet_cmds =
    if Nav.equal_workspace m.nav.workspace Nav.Infra then sandbox_list_read m infra
    else []
  in
  let detail_cmds = View_fetches.sandbox_detail_fetch ?keeper next in
  (next, fleet_cmds @ detail_cmds)

(* The disk is drawn from the sandbox list on every screen: the top rail and
   Pulse show it, not only Infra. The server answers the list with the disk
   the [host_disk] announcement was made from, so a disk change reads the
   list on any screen. Keeper sandbox details carry no disk and are not read
   again. *)
let apply_host_disk_invalidation (m : Model.t) =
  let infra = Infra_store.invalidate_sandbox_list m.infra in
  ({ m with infra }, sandbox_list_read m infra)

let shows_personal_keepers (m : Model.t) =
  Nav.equal_workspace m.nav.workspace Nav.Keepers
  && Model.is_personal_keepers_mode m

(* The server announces [provider_accounts] after a write that can change
   the provider account list of a person. Two views draw the list: the
   account overlay and the Keepers of a personal session. *)
let shows_provider_accounts (m : Model.t) =
  match m.nav.overlay with
  | Some Nav.Account -> true
  | Some
      ( Nav.System_gate _ | Nav.Palette | Nav.Settings _ | Nav.Incidents
      | Nav.Queue_context _ | Nav.Inline_action _ | Nav.Ask_answer | Nav.Help )
  | None -> shows_personal_keepers m

let reread_provider_accounts (m : Model.t) =
  let account =
    {
      m.account with
      provider_accounts = Observed.invalidate m.account.provider_accounts;
    }
  in
  let next = { m with account } in
  ( next,
    if shows_provider_accounts next then View_fetches.provider_accounts_fetch next
    else [] )

(* The server announces [personal_keepers] after a person made a Keeper, gave
   it a Runtime or set who reads it, on any screen or over MCP. *)
let reread_personal_keepers (m : Model.t) =
  let personal_keepers =
    { m.personal_keepers with
      keepers = Observed.invalidate m.personal_keepers.keepers }
  in
  let next = { m with personal_keepers } in
  ( next,
    if shows_personal_keepers next then View_fetches.personal_keepers_fetch next
    else [] )

(* A read of each pending login an announcement or a reconnect may have
   changed; the reply settles it or sets when to read next. *)
let read_oauth_attempts ?keeper (m : Model.t) =
  List.map
    (fun (keeper, provider, attempt_id) ->
      get_cmd m.epoch (Cmd.Get_oauth_attempt_status { keeper; provider; attempt_id }))
    (Keeper_context_store.pending_oauth_reads ?keeper m.keeper_context)

(* The server's [Runtime_resolved] observation fired. It comes with every
   provider standing change and usage report, and each of those has its own
   notice that re-reads the accounts ([reread_provider_standing],
   [reread_provider_usage]), so this re-reads the runtime document and the
   model settings, which hold the standings and the usage themselves. *)
let reread_runtime_resolved (m : Model.t) =
  let runtime =
    {
      m.runtime with
      runtime_resolved = Observed.invalidate m.runtime.runtime_resolved;
    }
  in
  let shown =
    match m.nav.workspace with
    | Nav.Pulse | Nav.Keepers -> true
    | Nav.Runtime | Nav.Work | Nav.Knowledge | Nav.Infra -> false
  in
  let next, model_cmds = Update_models.changed { m with runtime } in
  let cmds = if shown then [ get_cmd m.epoch Cmd.Get_runtime_resolved ] else [] in
  (next, cmds @ model_cmds)

(* Pulse draws the account read. *)
let accounts_are_shown (m : Model.t) =
  Nav.equal_workspace m.nav.workspace Nav.Pulse

(* A runtime's standing moved. The account read carries the standing the
   server decides from its runtimes in the same read (RFC
   quotas-says-who-works-what-is-usable-and-when-limits-free D4), so the
   accounts are read again with the runtime document, on the views that draw
   them and for a session that may read them. *)
let reread_provider_standing (m : Model.t) =
  let m, cmds = reread_runtime_resolved m in
  let runtime =
    { m.runtime with usage_windows = Observed.invalidate m.runtime.usage_windows }
  in
  let account_cmds =
    if accounts_are_shown m then
      admin_usage_cmds m m.epoch [ Cmd.Get_runtime_accounts ]
    else []
  in
  ({ m with runtime }, cmds @ account_cmds)

let refresh_scene (m, reads) =
  let next, scene_reads = Memory_scene_view.refresh m in
  next, reads @ scene_reads

let reload_verifications (m : Model.t) work =
  let work = Work_store.invalidate_verifications work in
  let cmds =
    match m.nav.workspace with
    | Nav.Work | Nav.Pulse ->
        [ get_cmd m.epoch (View_fetches.verification_requests_read work) ]
    | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra -> []
  in
  work, cmds

(* Goals and the backlog are one planning read. *)
let reread_planning (m : Model.t) =
  let e = m.epoch in
  let ws = m.nav.workspace in
  let work = Work_store.invalidate_planning m.work in
  let wants_planning =
    Option.is_some (keeper_queue_target m)
    || (match ws with
        | Nav.Work | Nav.Pulse -> true
        | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra -> false)
  in
  let cmds = if wants_planning then [ get_cmd e Cmd.Get_planning ] else [] in
  ({ m with work }, cmds)

(* A backlog change also moves the pending verification list. *)
let reread_backlog (m : Model.t) =
  let planned, cmds = reread_planning m in
  if planned.work.verification_view = `Pending then
    let work, verification_cmds = reload_verifications planned planned.work in
    ({ planned with work }, cmds @ verification_cmds)
  else (planned, cmds)

let reread_board (m : Model.t) =
  let e = m.epoch in
  let ws = m.nav.workspace in
  let knowledge =
    {
      m.knowledge with
      board = Observed.invalidate m.knowledge.board;
      (* The feed's answer reads a stale open thread again. A thread the server
         refused for good stays refused: every read of it adds an incident. *)
      active_thread =
        (match m.knowledge.active_thread with
         | (Observed.Value _ | Observed.Loading _) as thread ->
             Observed.invalidate thread
         | (Observed.Failed _ | Observed.Absent | Observed.Unreported) as thread ->
             thread);
    }
  in
  let cmds =
    match ws with
    | Nav.Knowledge | Nav.Pulse ->
        [
          get_cmd e
            (Cmd.Get_board_feed
               { filter = Knowledge_board_store.board_filter knowledge });
        ]
    | Nav.Work | Nav.Keepers | Nav.Runtime | Nav.Infra -> []
  in
  ({ m with knowledge }, cmds)

(* The Keeper memory tab's health and journal pages each draw a read of their
   own, sent only while that page is open. A refused journal waits for r. *)
let memory_page_reads ~keeper (m : Model.t) =
  match m.nav.workspace, m.knowledge.keeper_memory_subview with
  | Nav.Keepers, Knowledge_state.Kmem_health ->
      [ Cmd.Get_keeper_memory_health { keeper = Some keeper } ]
  | Nav.Keepers, Knowledge_state.Kmem_journal
    when not
           (Knowledge_state.String_set.mem keeper
              m.knowledge.keeper_memory_journal_auth_denied) ->
      [ Cmd.Get_keeper_memory_journal { keeper; limit = Some 50 } ]
  | ( Nav.Keepers
    , ( Knowledge_state.Kmem_diff_flow | Knowledge_state.Kmem_facts_tree
      | Knowledge_state.Kmem_journal ) )
  | (Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Runtime | Nav.Infra), _ ->
      []

(* The named Keeper's slots turn stale; with no Keeper named, every Keeper's
   slots do. *)
let invalidate_memory_health ?keeper (m : Model.t) =
  let e = m.epoch in
  let ws = m.nav.workspace in
  let mark_scoped slots =
    match keeper with
    | None -> Knowledge_state.String_map.map Observed.invalidate slots
    | Some target ->
        Knowledge_state.String_map.update target
          (Option.map Observed.invalidate)
          slots
  in
  let concerns name = Option.fold ~none:true ~some:(String.equal name) keeper in
  (* These slots hold one Keeper's answer at a time, beside its name. *)
  let mark_held slot =
    match Observed.to_option slot with
    | Some (held, _) when not (concerns held) -> slot
    | Some _ | None -> Observed.invalidate slot
  in
  (* The World diff is made of what every Keeper wrote. *)
  let memory_diffs =
    Knowledge_state.Memory_diff_map.mapi
      (fun (scope, _) diff ->
        if Option.fold ~none:true ~some:concerns scope then
          Observed.invalidate diff
        else diff)
      m.knowledge.memory_diffs
  in
  let knowledge =
    {
      m.knowledge with
      world_memory = Observed.invalidate m.knowledge.world_memory;
      memory_diffs;
      keeper_memory_health =
        Observed.invalidate m.knowledge.keeper_memory_health;
      memory_health_keeper = mark_held m.knowledge.memory_health_keeper;
      keeper_memory_facts = mark_scoped m.knowledge.keeper_memory_facts;
      keeper_memory_activity = mark_scoped m.knowledge.keeper_memory_activity;
      keeper_memory_journal = mark_held m.knowledge.keeper_memory_journal;
      memory_os_internals = mark_scoped m.knowledge.memory_os_internals;
    }
  in
  let base_cmds =
    match ws with
    | Nav.Knowledge | Nav.Pulse -> [ get_cmd e Cmd.Get_world_memory ]
    | Nav.Work | Nav.Keepers | Nav.Runtime | Nav.Infra -> []
  in
  let mem_cmds =
    if not (is_viewing_memory m) then []
    else
      let window = m.knowledge.memory_diff_window in
      let scope_reads =
        match active_memory_keeper m with
        | Some kp when concerns kp ->
            [
              Cmd.Get_memory_diff { keeper = Some kp; window };
              Cmd.Get_keeper_memory_activity { keeper = kp; limit = 50 };
              Cmd.Get_keeper_memory_facts { keeper = kp };
              Cmd.Get_keeper_memory_os_internals { keeper = kp };
            ]
            @ memory_page_reads ~keeper:kp m
        | None when Nav.equal_workspace ws Nav.Knowledge ->
            [ Cmd.Get_memory_diff { keeper = None; window } ]
        | Some _ | None -> []
      in
      List.map (get_cmd e)
        (Cmd.Get_keeper_memory_health { keeper = None } :: scope_reads)
  in
  ({ m with knowledge }, base_cmds @ mem_cmds)

(* The painting is invalidated by a change that names no Keeper, or the Keeper
   it shows. *)
let reread_memory_health ?keeper (m : Model.t) =
  let changed = invalidate_memory_health ?keeper m in
  match keeper with
  | None -> refresh_scene changed
  | Some named
    when Option.equal String.equal (Model.selected_keeper_name m) (Some named) ->
      refresh_scene changed
  | Some _ -> changed

let reread_world_memory (m : Model.t) =
  let e = m.epoch in
  let ws = m.nav.workspace in
  let knowledge =
    {
      m.knowledge with
      world_memory = Observed.invalidate m.knowledge.world_memory;
    }
  in
  let cmds =
    match ws with
    | Nav.Knowledge | Nav.Pulse -> [ get_cmd e Cmd.Get_world_memory ]
    | Nav.Work | Nav.Keepers | Nav.Runtime | Nav.Infra -> []
  in
  ({ m with knowledge }, cmds)

let reread_runtime_config (m : Model.t) =
  let e = m.epoch in
  (* A config change adds, drops or re-points accounts, so the account
     read moves with the runtime document. *)
  let runtime =
    {
      m.runtime with
      runtime_resolved = Observed.invalidate m.runtime.runtime_resolved;
      usage_windows = Observed.invalidate m.runtime.usage_windows;
    }
  in
  let config =
    { m.config with schema = Observed.invalidate m.config.schema }
  in
  let view_cmds =
    if accounts_are_shown m then
      get_cmd e Cmd.Get_runtime_resolved
      :: admin_usage_cmds m e [ Cmd.Get_runtime_accounts ]
    else []
  in
  let cmds =
    match m.nav.overlay with
    | Some (Nav.Settings _) ->
        get_cmd e (Cmd.Get_config_schema config.target) :: view_cmds
    | Some
        ( Nav.Palette
        | Nav.Account
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Help
        | Nav.System_gate _ )
    | None -> view_cmds
  in
  (* The runtime.toml also names the model of each Runtime in the provider
     account list. *)
  let next, account_cmds = reread_provider_accounts { m with runtime; config } in
  let next, model_cmds = Update_models.changed next in
  refresh_scene (next, cmds @ account_cmds @ model_cmds)

let reread_provider_usage (m : Model.t) =
  (* A recorded report moves the account windows; the runtime document holds
     no windows. *)
  let runtime =
    {
      m.runtime with
      usage_windows = Observed.invalidate m.runtime.usage_windows;
    }
  in
  let cmds =
    if accounts_are_shown m then
      admin_usage_cmds m m.epoch [ Cmd.Get_runtime_accounts ]
    else []
  in
  ({ m with runtime }, cmds)

let reread_verification_requests (m : Model.t) =
  let work, cmds = reload_verifications m m.work in
  ({ m with work }, cmds)

let reread_scheduled_automation (m : Model.t) =
  let e = m.epoch in
  let work =
    Work_store.invalidate_schedule_observations
      { m.work with schedules = Observed.invalidate m.work.schedules }
  in
  let next = { m with work; runtime = Runtime_addons_store.invalidate_impact m.runtime } in
  let cmds =
    if Nav.equal_workspace m.nav.workspace Nav.Work
       && Nav.equal_work_tab work.active_tab Nav.Work_schedules
    then View_fetches.fetches_for_current_view next
    else if reads_schedules m then [ get_cmd e (Cmd.Get_schedules { cursor = None }) ]
    else []
  in
  (next, cmds)

let reread_wiki (m : Model.t) =
  let e = m.epoch in
  let ws = m.nav.workspace in
  let knowledge =
    {
      m.knowledge with
      wiki_index = Observed.invalidate m.knowledge.wiki_index;
      wiki_lint = Observed.invalidate m.knowledge.wiki_lint;
    }
  in
  let cmds =
    match ws with
    | Nav.Knowledge ->
        [
          get_cmd e
            Cmd.Get_wiki_index;
        ]
    | Nav.Pulse | Nav.Work | Nav.Keepers | Nav.Runtime | Nav.Infra -> []
  in
  ({ m with knowledge }, cmds)

let reread_candle_ledger (m : Model.t) =
  let e = m.epoch in
  let ws = m.nav.workspace in
  let work =
    { m.work with candle_ledger = Observed.invalidate m.work.candle_ledger;
      wardrobe = Option.map (fun (target, obs) -> target, Observed.invalidate obs) m.work.wardrobe }
  in
  let cmds =
    match ws with
    | Nav.Work -> [ get_cmd e (Cmd.Get_candle_ledger { limit = Some 50 }) ]
    | Nav.Keepers when Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_work_sandbox ->
        View_fetches.candle_account_fetches { m with work }
    | Nav.Pulse | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra -> []
  in
  refresh_scene ({ m with work }, cmds)

let reread_candle_shop_receipts (m : Model.t) =
  match m.work.receipt_book with
  | None -> m, []
  | Some book ->
      let book = { book with receipts = Observed.invalidate book.receipts } in
      let next = { m with work = { m.work with receipt_book = Some book } } in
      next, View_fetches.shop_receipt_fetches next

let reread_gate (m : Model.t) =
  let e = m.epoch in
  (* Global attention surface always stays fresh. *)
  let work = Work_store.invalidate_gate m.work in
  ({ m with work }, [ get_cmd e Cmd.Get_gate_pending ])

let reread_connectors (m : Model.t) =
  let runtime = Runtime_connectors_store.invalidate m.runtime in
  let cmds =
    match m.nav.workspace with
    | Nav.Runtime -> [ get_cmd m.epoch (Cmd.Get_connectors runtime.connector_generation) ]
    | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Infra -> []
  in
  ({ m with runtime }, cmds)

(* Every Gate input and every Keeper tool call sends this. Only the Gate's
   event list on the Runtime tools screen shows those events. *)
let reread_gate_tool_events (m : Model.t) =
  let runtime =
    {
      m.runtime with
      gate_tool_events = Observed.invalidate m.runtime.gate_tool_events;
    }
  in
  let next = { m with runtime } in
  let shown =
    Nav.equal_workspace next.nav.workspace Nav.Runtime
    && Nav.equal_runtime_tab runtime.active_tab Nav.Runtime_tools_usage
    &&
    match runtime.tools_subview with
    | Runtime_state.Tools_quality_gate -> true
    | Runtime_state.Tools_keeper_skills | Runtime_state.Tools_usage_calls
    | Runtime_state.Tools_catalog_tree | Runtime_state.Tools_prompts_presets ->
        false
  in
  (next, if shown then View_fetches.fetches_for_current_view next else [])

(* The footer announces pending questions in every workspace. *)
let reread_lane_addon_asks (m : Model.t) =
  let runtime =
    {
      m.runtime with
      lane_addon_asks = Observed.invalidate m.runtime.lane_addon_asks;
    }
  in
  let req = Cmd.Get_lane_addon_asks { include_resolved = false } in
  let cmds = if Rbac_policy.can_fetch_get m.auth_session req then [get_cmd m.epoch req] else [] in
  ({ m with runtime }, cmds)

let reread_lane_addons ?(declarations = false) (m : Model.t) =
  let e = m.epoch in
  let ws = m.nav.workspace in
  let runtime =
    {
      m.runtime with
      lane_addons = Observed.invalidate m.runtime.lane_addons;
      addon_history = Observed.invalidate m.runtime.addon_history;
      browser_lane = Observed.invalidate m.runtime.browser_lane;
    }
  in
  let next = { m with runtime } in
  let browser, addons =
    match ws with
    | Nav.Runtime ->
        let browser =
          match runtime.active_tab with
          | Nav.Runtime_connectors -> true
          | Nav.Runtime_addons_browser -> runtime.addon_view = Browser
          | Nav.Runtime_models | Nav.Runtime_job_runs | Nav.Runtime_tools_usage
          | Nav.Runtime_efficiency_spend -> false
        in
        let addons =
          Nav.equal_runtime_tab runtime.active_tab Nav.Runtime_addons_browser
          && Runtime_state.without_logs runtime.addon_view <> History
          && runtime.addon_view <> Catalog
        in
        browser, addons
    | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Infra -> false, false
  in
  let next, cmds =
    if declarations || addons || Nav.equal_workspace ws Nav.Pulse then
      reread_lane_addon_asks next
    else next, []
  in
  let cmds = if addons then get_cmd e Cmd.Get_lane_addons :: cmds else cmds in
  next, (if browser then get_cmd e Cmd.Get_browser_lane :: cmds else cmds)

(* The repository list and every repository detail turn stale: the notice
   names no repository, and a sync rewrites the catalog row a detail repeats.
   The list is read when the Repos tab is shown; the reply then plans the
   selected repository's detail. *)
let reread_repositories (m : Model.t) =
  let infra =
    {
      m.infra with
      repositories = Observed.invalidate m.infra.repositories;
      repository_details =
        Infra_store.String_map.map Observed.invalidate
          m.infra.repository_details;
    }
  in
  let cmds =
    if
      Nav.equal_workspace m.nav.workspace Nav.Infra
      && Nav.equal_infra_tab infra.active_tab Nav.Infra_repos_changes
    then [ get_cmd m.epoch Cmd.Get_repositories ]
    else []
  in
  ({ m with infra }, cmds)

let reread_harness_verdicts (m : Model.t) =
  let work = Work_store.invalidate_harness m.work in
  let cmds =
    if
      Nav.equal_workspace m.nav.workspace Nav.Work
      && Nav.equal_work_tab work.active_tab Nav.Work_harness
    then [ get_cmd m.epoch Cmd.Get_harness_health ]
    else []
  in
  ({ m with work }, cmds)

let reread_clients (m : Model.t) =
  let runtime =
    { m.runtime with mcp_clients = Observed.invalidate m.runtime.mcp_clients }
  in
  let cmds =
    if
      Nav.equal_workspace m.nav.workspace Nav.Runtime
      && Nav.equal_runtime_tab runtime.active_tab Nav.Runtime_connectors
    then [ get_cmd m.epoch Cmd.Get_mcp_clients ]
    else []
  in
  ({ m with runtime }, cmds)

(* The setup inventory is the only slot that holds account emails. The Keepers
   list outside the personal mode draws them. *)
let reread_account_emails (m : Model.t) =
  let runtime =
    {
      m.runtime with
      setup_inventory = Observed.invalidate m.runtime.setup_inventory;
    }
  in
  let cmds =
    if
      Nav.equal_workspace m.nav.workspace Nav.Keepers
      && not (Model.is_personal_keepers_mode m)
    then [ get_cmd m.epoch Cmd.Get_setup_inventory ]
    else []
  in
  ({ m with runtime }, cmds)

(* The costs are read where the view plan reads them: Pulse, the Keepers list
   outside the personal mode, the Efficiency tab, and the context drawer when
   it has a target Keeper. On any other view the slot only turns stale. *)
let reread_keeper_costs (m : Model.t) =
  let runtime =
    { m.runtime with keeper_costs = Observed.invalidate m.runtime.keeper_costs }
  in
  let shown_by_overlay =
    match m.nav.overlay with
    | Some (Nav.Queue_context Nav.Drawer_context) ->
        Option.is_some (Model.target_keeper m)
    | Some
        ( Nav.Queue_context (Nav.Drawer_queue | Nav.Drawer_schedules)
        | Nav.Palette
        | Nav.Account
        | Nav.Settings _
        | Nav.Incidents
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Help
        | Nav.System_gate _ )
    | None ->
        false
  in
  let shown_by_workspace =
    match m.nav.workspace with
    | Nav.Pulse -> true
    | Nav.Keepers -> not (Model.is_personal_keepers_mode m)
    | Nav.Runtime -> (
        match runtime.active_tab with
        | Nav.Runtime_efficiency_spend -> true
        | Nav.Runtime_models
        | Nav.Runtime_job_runs
        | Nav.Runtime_tools_usage
        | Nav.Runtime_connectors
        | Nav.Runtime_addons_browser ->
            false)
    | Nav.Work | Nav.Knowledge | Nav.Infra -> false
  in
  let cmds =
    if shown_by_overlay || shown_by_workspace then
      [
        get_cmd m.epoch
          (Cmd.Get_keeper_costs
             { window_minutes = View_fetches.keeper_costs_window_minutes });
      ]
    else []
  in
  ({ m with runtime }, cmds)

(* The named Keeper's metrics turn stale; with no Keeper named, every Keeper's
   do. The selected Keeper's metrics are read when its Trace metrics section is
   shown. *)
let reread_keeper_metrics ?keeper (m : Model.t) =
  let keeper_context =
    Keeper_context_store.mark_metrics_stale ?keeper m.keeper_context
  in
  let next = { m with keeper_context } in
  let keeper_to_read =
    match keeper with
    | Some named -> Some named
    | None -> Model.selected_keeper_name next
  in
  let cmds =
    match keeper_to_read with
    | Some name when is_viewing_keeper_metrics ~keeper:name next ->
        [ get_cmd m.epoch (Cmd.Get_keeper_metrics { keeper = name }) ]
    | Some _ | None -> []
  in
  (next, cmds)

(* Every name a [workspace_dataset_changed] frame can carry. The names that
   start no read here are listed one by one, so a name added to
   [Sse_event.Types.workspace_dataset_named] stops the build here. *)
let apply_dataset_notice (m : Model.t)
    ({ dataset; keeper } : Wire_observer.dataset_notice) =
  match dataset with
  | `Goals -> reread_planning m
  | `Backlog -> reread_backlog m
  | `Memory_health -> reread_memory_health ?keeper m
  (* World Memory includes the writers, but no Curator source text. A
     writer commit already has its own Memory_health announcement. *)
  | `Memory_sources -> m, []
  | `World_memory -> reread_world_memory m
  | `Runtime_config -> reread_runtime_config m
  | `Provider_usage -> reread_provider_usage m
  | `Provider_standing -> refresh_scene (reread_provider_standing m)
  | `Verification_requests -> reread_verification_requests m
  | `Candle_ledger -> reread_candle_ledger m
  | `Candle_shop_receipts -> reread_candle_shop_receipts m
  | `Lane_addons -> Study_window.changed (reread_lane_addons m)
  | `Lane_addon_declarations -> Study_window.changed (reread_lane_addons ~declarations:true m)
  | `Browser_observation -> reread_lane_addons m
  (* The model settings name the patches that call each order; the job runs
     tab also shows Patchbay group check runs. *)
  | `Patchbay ->
      let runtime =
        {
          (Runtime_addons_store.invalidate_impact m.runtime) with
          patchbay_runs = Observed.invalidate m.runtime.patchbay_runs;
        }
      in
      let next, model_cmds = Update_models.changed { m with runtime } in
      (next, model_cmds @ View_fetches.patchbay_runs_fetches next)
  | `Keeper_oauth_attempts -> (m, read_oauth_attempts ?keeper m)
  | `Repositories -> reread_repositories m
  | `Harness_verdicts -> reread_harness_verdicts m
  | `Clients -> reread_clients m
  | `Account_emails -> reread_account_emails m
  | `Keeper_costs -> reread_keeper_costs m
  | `Keeper_metrics -> reread_keeper_metrics ?keeper m
  (* [runtime_metrics] starts nothing here: the server derives a
     model_metrics and a telemetry observation from every such notice, and
     [apply_observation_changed] turns the slot stale on either.
     [machine_live] says a machine has a new frame, and the machine view
     takes its frames from its own stream. The two Play notices and the
     runtime alerts notice name data this client draws on no screen. *)
  | `Runtime_metrics | `Machine_live | `Play_seats | `Play_room
  | `Runtime_alerts ->
      (m, [])

let apply_tui_dataset (m : Model.t) = function
  | Wire_observer.Tui_infra_sandboxes -> apply_sandbox_invalidation m
  | Wire_observer.Tui_wiki -> reread_wiki m

(* efficiency and runtime_metrics keep the rule every metrics notice had: RFC
   tui-rereads-what-the-notice-names did not measure which notices change
   them. *)
let invalidate_efficiency_and_runtime_metrics (rt : Runtime_state.t) =
  {
    rt with
    efficiency = Observed.invalidate rt.efficiency;
    runtime_metrics = Observed.invalidate rt.runtime_metrics;
  }

(* A second notice queues a trailing GET in the executor. Let the first
   recovery settle while new notices arrive. *)
let await_roster ~now fleet =
  if Fleet_roster.roster_refresh_required fleet then fleet
  else Fleet_roster.require_roster_read ~since:now fleet

(* Row notifications do not supersede the observation of the whole roster.
   Bootstrap and reconnect still need its membership and aggregate fields. *)
let keeper_row_changed ~now ~keeper ~may_end_turn (m : Model.t) =
  let turn_records = Fleet_state.String_map.update keeper (Option.map Observed.invalidate)
      m.fleet.turn_records in
  let fleet = { m.fleet with turn_records } in
  let fleet = if may_end_turn then
      { fleet with turns = Observed.invalidate fleet.turns; turns_background_refresh = false }
    else fleet in
  let fleet, req = match Fleet_roster.roster_observer_instance_id fleet with
    | Some observer_instance_id when Fleet_roster.can_read_roster_member ~keeper fleet &&
        Option.fold ~none:true ~some:(String.equal observer_instance_id)
          m.server_identity.observer_instance_id ->
        fleet, Cmd.Get_keeper_row { keeper; observer_instance_id }
    | Some _ | None -> await_roster ~now fleet, Cmd.Get_keepers_roster in
  ({ m with fleet }, [get_cmd m.epoch req])

let apply_observation_changed ~now (m : Model.t)
    (payload : Sse_event.Types.dashboard_observation_changed_payload) =
  let e = m.epoch in
  match payload.topic with
  | `Logs -> (m, [])
  (* A source the Shell reads changed. *)
  | `Shell -> (m, [ get_cmd e Cmd.Get_dashboard_shell ])
  | `Runtime_resolved -> refresh_scene (reread_runtime_resolved m)
  | `Model_metrics ->
      (* The server sends model_metrics with each decision or cost row it
         writes, and after a row leaves the 24-hour window this slot reads
         (Server_cost_24h_refresh). *)
      let runtime =
        {
          (invalidate_efficiency_and_runtime_metrics m.runtime) with
          models_metrics = Observed.invalidate m.runtime.models_metrics;
        }
      in
      let models_metrics_read =
        get_cmd e
          (Cmd.Get_models_metrics
             {
               window_minutes = Wire_model_metrics.models_chart_window_minutes;
               bucket_minutes = Wire_model_metrics.models_chart_bucket_minutes;
             })
      in
      let cmds =
        match m.nav.workspace with
        | Nav.Runtime ->
            [
              get_cmd e (Cmd.Get_efficiency);
              models_metrics_read;
            ]
        | Nav.Pulse -> [ models_metrics_read ]
        | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Infra -> []
      in
      ({ m with runtime }, cmds)
  | `Runtime_observables | `Telemetry ->
      (* The decision and cost rows the server writes send model_metrics
         themselves, so these keep the model metrics slot. *)
      let runtime = invalidate_efficiency_and_runtime_metrics m.runtime in
      let cmds =
        match m.nav.workspace with
        | Nav.Runtime -> [ get_cmd e (Cmd.Get_efficiency) ]
        | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Infra -> []
      in
      ({ m with runtime }, cmds)
  | `Keeper_row | `Keeper_runtime_trace ->
      (match payload.scope with
       | `Keeper keeper -> keeper_row_changed ~now ~keeper ~may_end_turn:false m
       | `Workspace | `Operation _ | `Artifact _ ->
           let fleet = Fleet_roster.mark_keeper_details_stale m.fleet |> await_roster ~now in
           ({ m with fleet }, [ get_cmd e Cmd.Get_keepers_roster ]))
  | `Keeper_turns ->
      let wants_turns =
        match Model.active_inspector m with
        | Some _ -> false
        | None -> (
            match m.nav.workspace with
            | Nav.Keepers | Nav.Pulse -> true
            | Nav.Infra ->
                Nav.equal_infra_tab m.infra.active_tab Nav.Infra_activity_logs
            | Nav.Work | Nav.Knowledge | Nav.Runtime -> false)
      in
      let req = Cmd.Get_keeper_turns in
      let send_read = wants_turns && Rbac_policy.can_fetch_get m.auth_session req in
      let turns = Observed.invalidate m.fleet.turns in
      let turns_background_refresh =
        send_read && can_retain_keeper_turns m.fleet
      in
      let cmds = if send_read then [ get_cmd e req ] else [] in
      ({ m with fleet = { m.fleet with turns; turns_background_refresh } }, cmds)
  | `Keeper_sandbox -> (
      match payload.scope with
      | `Keeper keeper | `Operation { keeper_name = keeper; _ } ->
          apply_sandbox_invalidation ~keeper m
      | `Workspace -> apply_sandbox_invalidation m
      | `Artifact _ -> (m, []))
  | `Host_disk -> apply_host_disk_invalidation m
  | `Provider_accounts -> reread_provider_accounts m
  | `Personal_keepers -> reread_personal_keepers m
  (* Only the dashboard reads the workspace Curator's live status. *)
  | `Memory_curator -> (m, [])
  | `Scheduled_automation -> reread_scheduled_automation m
  | `Tools | `Tool_metrics -> View_fetches.tool_metrics_changed m
  | `Published_artifacts | `Artifact_checks ->
      let knowledge = Knowledge_documents_store.invalidate_artifacts m.knowledge in
      let cmds =
        match m.nav.workspace with
        | Nav.Knowledge ->
            [ get_cmd e (Cmd.Get_artifacts { generation = knowledge.artifact_list_generation }) ]
        | Nav.Pulse | Nav.Work | Nav.Keepers | Nav.Runtime | Nav.Infra -> []
      in
      ({ m with knowledge }, cmds)
  | `Verification_requests -> reread_verification_requests m
  | `Verification_rocq ->
      let work = { m.work with verification_rocq = Observed.invalidate m.work.verification_rocq } in
      let req = View_fetches.verification_rocq_read work in
      let visible =
        match Model.active_inspector m with
        | Some (Nav.Verification_inspector _) ->
            Work_store.equal_verification_dive_tab work.verification_dive_tab Work_store.Verif_tab_rocq
        | Some (Nav.Tool_inspector _ | Nav.Skill_inspector _ | Nav.Exact_run_inspector _
               | Nav.File_inspector _) | None -> false
      in
      let cmds =
        if visible && Rbac_policy.can_fetch_get m.auth_session req then [get_cmd e req] else []
      in
      ({ m with work }, cmds)
  (* The Gate query reads the queue, the rules and both modes at once. *)
  | `Gate_queue | `Gate_policy -> reread_gate m
  | `Gate_tool_events -> reread_gate_tool_events m
  | `Gate_connector -> reread_connectors m
  (* The client list has a row for each agent and each registered Keeper. *)
  | `Ide_presence -> reread_clients m
  | `Installation_asks -> reread_lane_addon_asks m
  (* The TUI follows these through the Keeper's own events (tool approval
     waits, approval mode, asks, waiting list, event queue) and the
     [memory_health] dataset notice; reading on this notice too would read
     twice. *)
  | `Tool_approval_waits | `Tool_approval_mode | `Keeper_asks | `Keeper_queue
  | `Keeper_memory_health ->
      (m, [])
  | `Chat_operation -> (
      match payload.scope with
      | `Operation { keeper_name; _ } | `Keeper keeper_name ->
          let fleet =
            Fleet_transcript_view.mark_chat_history_stale ~keeper:keeper_name m.fleet
          in
          let cmds =
            if is_viewing_keeper_chat ~keeper:keeper_name m then
              [
                get_cmd e
                  (Cmd.recent_chat_history ~keeper:keeper_name);
              ]
            else []
          in
          ({ m with fleet }, cmds)
      | `Workspace | `Artifact _ -> (m, []))
  | `Async_requests ->
      let runtime =
        {
          m.runtime with
          async_requests = Observed.invalidate m.runtime.async_requests;
          async_requests_absent = false;
        }
      in
      let next = { m with runtime } in
      let viewing_async =
        Option.is_none (Model.active_inspector next)
        && Nav.equal_workspace next.nav.workspace Nav.Runtime
        && Nav.equal_runtime_tab next.runtime.active_tab Nav.Runtime_tools_usage
        && Runtime_state.equal_tools_subview next.runtime.tools_subview
             Runtime_state.Tools_prompts_presets
        && Runtime_state.equal_prompts_presets_section next.runtime.pp_section
             Runtime_state.Sec_async_requests
      in
      let cmds =
        if viewing_async && not next.runtime.async_requests_auth_denied then
          [ get_cmd e Cmd.Get_async_requests ]
        else []
      in
      (next, cmds)
  | `Skills
  | `Skill_usage
  | `Skill_activations
  | `Activity
  | `Ide_events
  | `Artifact_draft
  | `Connector_inputs
  | `Discord_reply ->
      (m, [])

let apply_agent_core (m : Model.t) (ev : Wire_observer.agent_core_event) =
  match ev.kind with
  | Wire_observer.Agent_failed { error_code; error; _ } ->
      (* Channel 3 isolation: historical agent failure goes to Incidents + Activity,
         NEVER mutates Channel 2 live keeper health directly. *)
      let source =
        match ev.agent with
        | Some k -> Health.Source_keeper k
        | None -> Health.Source_stream
      in
      let summary =
        Say.make
          ~ko:("에이전트 실행 실패 (" ^ error_code ^ ")")
          ~en:("Agent failure (" ^ error_code ^ ")")
      in
      let incidents, _ =
        Incidents.push ~occurred_at_unix:ev.at_unix ~source ~summary
          ~detail:error ~status:Health.Resolved m.incidents
      in
      let infra =
        Infra_store.push_activity
          {
            at_unix = ev.at_unix;
            kind = Infra_store.Activity_agent_core;
            keeper = ev.agent;
            summary = "agent_failed: " ^ error_code;
            detail = Some error;
          }
          m.infra
      in
      ({ m with incidents; infra }, [])
  | Wire_observer.Agent_cancelled { reason; _ } ->
      (* A run stopped from outside (an operator stop, an interrupt, a lost
         race) is not a failure: it goes to Activity and raises no incident. *)
      let infra =
        Infra_store.push_activity
          {
            at_unix = ev.at_unix;
            kind = Infra_store.Activity_agent_core;
            keeper = ev.agent;
            summary = "agent_cancelled";
            detail = Some reason;
          }
          m.infra
      in
      ({ m with infra }, [])
  | Wire_observer.Relay_subscription_loss { source_id; dropped_count; _ } ->
      let infra =
        m.infra
        |> Infra_store.record_stream_gap dropped_count
        |> Infra_store.push_activity
             {
               at_unix = ev.at_unix;
               kind = Infra_store.Activity_stream_gap;
               keeper = ev.agent;
               summary =
                 Printf.sprintf "relay loss on %s (%d dropped)" source_id
                   dropped_count;
               detail = None;
             }
      in
      let incidents, _ =
        Incidents.push ~occurred_at_unix:ev.at_unix ~source:Health.Source_stream
          ~summary:
            (Say.make
               ~ko:(Printf.sprintf "스트림 유실 %d건 (%s)" dropped_count source_id)
               ~en:(Printf.sprintf "Stream gap %d (%s)" dropped_count source_id))
          ~detail:
            (Printf.sprintf "Relay subscription loss on %s: %d events dropped"
               source_id dropped_count)
          ~status:Health.Resolved m.incidents
      in
      ({ m with infra; incidents }, [])
  | Wire_observer.Agent_input_required { request_id; question; _ } ->
      let infra =
        Infra_store.push_activity
          {
            at_unix = ev.at_unix;
            kind = Infra_store.Activity_agent_core;
            keeper = ev.agent;
            summary = "input_required: " ^ request_id;
            detail = Some question;
          }
          m.infra
      in
      ( { m with infra; work = { m.work with asks = Observed.invalidate m.work.asks } }
      , [
          get_cmd m.epoch
            (View_fetches.asks_read m);
        ] )
  | Wire_observer.Telemetry
  | Wire_observer.Turn_started
  | Wire_observer.Turn_ready
  | Wire_observer.Turn_completed ->
      (* A provider call's timing and lifecycle are available in its trace.
         Keep the Activity feed for agent outcomes and tool observations. *)
      (m, [])
  | Wire_observer.Tool_called
  | Wire_observer.Tool_completed
  | Wire_observer.Agent_started
  | Wire_observer.Agent_completed _
  | Wire_observer.Agent_yielded _
  | Wire_observer.Tool_approval_completed
  | Wire_observer.Agent_core_other _ ->
      let summary =
        match ev.tool with Some tool -> "tool: " ^ tool | None -> "agent_core"
      in
      let infra =
        Infra_store.push_activity
          {
            at_unix = ev.at_unix;
            kind = Infra_store.Activity_agent_core;
            keeper = ev.agent;
            summary;
            detail = ev.task;
          }
          m.infra
      in
      ({ m with infra }, [])

let keeper_turns_changed ?keeper ?(preview_only = false) (m : Model.t) =
  let wants_turns ~keeper ~preview_only =
    (match keeper_queue_target m with
    | Some target -> Option.fold ~none:true ~some:(String.equal target) keeper
    | None -> false)
    ||
    match Model.active_inspector m with
    | Some _ -> false
    | None -> (
        match m.nav.workspace with
        | Nav.Keepers ->
            if Model.is_zoomed_active m then
              Option.fold ~none:true
                ~some:(fun k ->
                  Option.equal String.equal (Model.selected_keeper_name m)
                    (Some k))
                keeper
            else true
        | Nav.Pulse -> not preview_only
        | Nav.Infra ->
            not preview_only
            && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_activity_logs
        | Nav.Work | Nav.Knowledge | Nav.Runtime -> false)
  in
  let read_in_flight =
    match m.fleet.turns with
    | Observed.Value { reading = Observed.Reading read; _ } | Observed.Loading read ->
        Epoch.equal read.epoch m.epoch
    | Observed.Value { reading = (Observed.Idle | Observed.Read_failed _); _ }
    | Observed.Absent | Observed.Failed _ | Observed.Unreported -> false
  in
  let can_read = Rbac_policy.can_fetch_get m.auth_session Cmd.Get_keeper_turns in
  let wants_notice_read = wants_turns ~keeper ~preview_only in
  let send_read =
    can_read
    && (wants_notice_read
        || (read_in_flight && wants_turns ~keeper:None ~preview_only:false))
  in
  let turns, turns_background_refresh =
    match keeper with
    | None -> Observed.invalidate m.fleet.turns, false
    | Some _ when wants_notice_read && can_read ->
        Observed.invalidate m.fleet.turns, can_retain_keeper_turns m.fleet
    | Some name ->
        (* A hidden Keeper's row is no longer current. If this also
           invalidates a read used by the visible view, send its follow-up
           intent through the same reducer admission as any other read. *)
        let turns =
          if read_in_flight then Observed.invalidate m.fleet.turns else m.fleet.turns
        in
        Observed.map
          (List.filter (fun (row : Wire_keeper_turns.keeper_turn_row) ->
               not (String.equal row.keeper_name name))) turns,
        m.fleet.turns_background_refresh
  in
  let turns_pending_lifecycle =
    match keeper with
    | Some name when not preview_only ->
        Fleet_state.String_set.add name m.fleet.turns_pending_lifecycle
    | Some _ | None -> m.fleet.turns_pending_lifecycle
  in
  let fleet = { m.fleet with turns; turns_background_refresh; turns_pending_lifecycle } in
  let cmds = if send_read then [ get_cmd m.epoch Cmd.Get_keeper_turns ] else [] in
  ({ m with fleet }, cmds)

(* A run registry changed. Which slot each registry feeds follows the server's
   endpoints: the run list and a run's detail are built from all three
   registries, and the Verification queue's rows read their review from the
   verification registry. *)
let apply_internal_agent_runs_changed (m : Model.t)
    (registry : Sse_event.Internal_agent_runs.registry) =
  let m, queue_cmds =
    match registry with
    | Sse_event.Internal_agent_runs.Verification ->
        reread_verification_requests m
    | Sse_event.Internal_agent_runs.Goal_verification
    | Sse_event.Internal_agent_runs.Exact_lane ->
        (m, [])
  in
  let runtime =
    {
      m.runtime with
      exact_lane_runs = Observed.invalidate m.runtime.exact_lane_runs;
      exact_run_detail = Observed.invalidate m.runtime.exact_run_detail;
    }
  in
  let next = { m with runtime } in
  (next, queue_cmds @ View_fetches.internal_agent_run_fetches next)

(* A notice named a topic this build does not know: the server comes from
   another build. The notice still says that something changed and not what, so
   the screen reads what it shows again. The ledger names the topic once, so a
   mismatch does not hide behind the reads and does not crowd the ledger on
   every notice (RFC a-notice-names-the-read-that-changed §4.5). Either side
   can be the older one, so the summary asks for one build on both. *)
let unknown_topic_summary =
  Say.make ~ko:"서버와 TUI의 빌드가 다릅니다 · 같은 빌드로 다시 시작하세요"
    ~en:"Server and TUI builds differ · restart both from one build"

(* The name comes from the wire, so %S keeps control characters escaped. *)
let unknown_topic_detail name =
  Printf.sprintf "%s topic %S"
    (Sse_event.Workspace_dataset.kind_to_wire `Dashboard_observation)
    name

(* Every read the screen shows is asked again, with nothing marked stale.
   Marking the domains stale also closes what the person opened and resets
   paging, and a server of another build sends such names with most changes.
   The rail's attention count is on every screen, so its reads go out on
   every screen too. A hidden screen keeps what it last read until a notice
   comes while it is shown. *)
let apply_unknown_observation_topic (m : Model.t) name =
  let m =
    if Model.String_set.mem name m.unknown_observation_topics then m
    else
      Model.with_incident ~source:Health.Source_stream
        ~summary:unknown_topic_summary ~detail:(unknown_topic_detail name)
        ~status:Health.Retried
        {
          m with
          unknown_observation_topics =
            Model.String_set.add name m.unknown_observation_topics;
        }
  in
  (m, View_fetches.fetches_for_whole_screen m)

let apply_observer_event ~now (m : Model.t) = function
  | Wire_observer.Observation_changed payload ->
      apply_observation_changed ~now m payload
  | Wire_observer.Observation_topic_unknown name ->
      apply_unknown_observation_topic m name
  | Wire_observer.Dataset_changed notice -> apply_dataset_notice m notice
  | Wire_observer.Tui_dataset_changed dataset -> apply_tui_dataset m dataset
  | Wire_observer.Agent_core ev -> apply_agent_core m ev
  | Wire_observer.Keeper_heartbeat { keeper; in_turn; at_unix; _ } ->
      let fleet = Fleet_turns.apply_heartbeat ~keeper ~in_turn ~at_unix m.fleet in
      ({ m with fleet }, [])
  | Wire_observer.Keeper_turn_complete { keeper; turn; model; at_unix; _ } ->
      let summary =
        match turn, model with
        | Some n, Some mdl -> Printf.sprintf "turn #%d complete (%s)" n mdl
        | Some n, None -> Printf.sprintf "turn #%d complete" n
        | None, Some mdl -> "turn complete (" ^ mdl ^ ")"
        | None, None -> "turn complete"
      in
      let infra =
        Infra_store.push_activity
          {
            at_unix;
            kind = Infra_store.Activity_turn_complete;
            keeper = Some keeper;
            summary;
            detail = None;
          }
          m.infra
      in
      let keeper_context =
        Keeper_context_store.mark_keeper_context_stale ~keeper m.keeper_context
      in
      let fleet =
        {
          m.fleet with
          turn_records =
            Fleet_state.String_map.update keeper
              (Option.map Observed.invalidate)
              m.fleet.turn_records;
        }
      in
      let next = { m with infra; keeper_context; fleet } in
      let view_cmds =
        if
          is_viewing_keeper_context ~keeper next
          || is_viewing_keeper_tool_calls ~keeper next
          || is_viewing_keeper_causal ~keeper next
        then View_fetches.fetches_for_current_view next
        else []
      in
      (next, get_cmd m.epoch Cmd.Get_dashboard_shell :: view_cmds)
  | Wire_observer.Keeper_turn_succeeded { keeper; elapsed_ms; at_unix } ->
      let fleet = Fleet_turns.observe_worked ~keeper ~elapsed_ms ~at_unix m.fleet in
      ({ m with fleet }, [])
  | Wire_observer.Keeper_tool_call { keeper; tool; at_unix; _ } ->
      let infra =
        Infra_store.push_activity
          {
            at_unix;
            kind = Infra_store.Activity_tool_call;
            keeper = Some keeper;
            summary = "tool: " ^ tool;
            detail = None;
          }
          m.infra
      in
      let keeper_context =
        Keeper_context_store.mark_keeper_tool_calls_stale ~keeper
          m.keeper_context
      in
      let next = { m with infra; keeper_context } in
      let cmds =
        if is_viewing_keeper_tool_calls ~keeper next then
          View_fetches.fetches_for_current_view next
        else []
      in
      (next, cmds)
  | Wire_observer.Keeper_chat_queue_changed keeper ->
      let queue = Fleet_chat_stream.chat_queue_for ~keeper m.fleet in
      let queue = { queue with read = Observed.invalidate queue.read } in
      let slot_matches =
        match m.runtime.keeper_waiting_inventory with
        | Observed.Value { data = k, _; _ } -> String.equal k keeper
        | Observed.Loading _ | Observed.Absent | Observed.Unreported
        | Observed.Failed _ ->
            true
      in
      let runtime =
        let cleared =
          Runtime_tools_store.clear_keeper_waiting_inventory_absent ~keeper m.runtime
        in
        if slot_matches then
          {
            cleared with
            keeper_waiting_inventory =
              Observed.invalidate cleared.keeper_waiting_inventory;
          }
        else cleared
      in
      let next =
        { m with fleet = Fleet_chat_stream.set_chat_queue ~keeper queue m.fleet; runtime }
      in
      let reads =
        if Option.equal String.equal (keeper_queue_target m) (Some keeper)
        then [get_cmd m.epoch (Cmd.Get_chat_queue { keeper })] else []
      in
      let waiting_cmds =
        let viewing_waiting =
          match Model.active_inspector next with
          | Some _ -> false
          | None -> (
              match next.nav.workspace with
              | Nav.Keepers ->
                  Option.equal String.equal (Model.selected_keeper_name next)
                    (Some keeper)
                  || Option.equal String.equal (Model.target_keeper next)
                       (Some keeper)
              | Nav.Runtime
                when Nav.equal_runtime_tab next.runtime.active_tab
                       Nav.Runtime_tools_usage
                     && Runtime_state.equal_tools_subview
                          next.runtime.tools_subview Runtime_state.Tools_quality_gate
                ->
                  Option.equal String.equal (Model.tools_surface_keeper next) (Some keeper)
              | Nav.Runtime | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Infra ->
                  false)
        in
        if viewing_waiting then
          [ get_cmd next.epoch (Cmd.Get_keeper_waiting_inventory { keeper }) ]
        else []
      in
      (next, reads @ waiting_cmds @ View_fetches.chat_status_fetches ~keeper next)
  | Wire_observer.Keeper_waiting_inventory_changed { keeper; queue_kind = _ } ->
      let slot_matches =
        match m.runtime.keeper_waiting_inventory with
        | Observed.Value { data = k, _; _ } -> String.equal k keeper
        | Observed.Loading _ | Observed.Absent | Observed.Unreported
        | Observed.Failed _ ->
            true
      in
      let runtime =
        let cleared =
          Runtime_tools_store.clear_keeper_waiting_inventory_absent ~keeper m.runtime
        in
        if slot_matches then
          {
            cleared with
            keeper_waiting_inventory =
              Observed.invalidate cleared.keeper_waiting_inventory;
          }
        else cleared
      in
      let next = { m with runtime } in
      let viewing_keeper =
        match Model.active_inspector next with
        | Some _ -> false
        | None -> (
            match next.nav.workspace with
            | Nav.Keepers ->
                Option.equal String.equal (Model.selected_keeper_name next)
                  (Some keeper)
                || Option.equal String.equal (Model.target_keeper next)
                     (Some keeper)
            | Nav.Runtime
              when Nav.equal_runtime_tab next.runtime.active_tab
                     Nav.Runtime_tools_usage
                   && Runtime_state.equal_tools_subview
                        next.runtime.tools_subview Runtime_state.Tools_quality_gate
              ->
                Option.equal String.equal (Model.tools_surface_keeper next) (Some keeper)
            | Nav.Runtime | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Infra ->
                false)
      in
      let cmds =
        if viewing_keeper then
          [ get_cmd next.epoch (Cmd.Get_keeper_waiting_inventory { keeper }) ]
        else []
      in
      (next, cmds)
  | Wire_observer.Keeper_chat_appended { keeper; _ } ->
      let fleet = Fleet_transcript_view.mark_chat_history_stale ~keeper m.fleet in
      let viewing_chat = is_viewing_keeper_chat ~keeper m in
      let has_pending = Drafts.has_unreconciled_tx_for ~keeper m.drafts in
      let cmds =
        if viewing_chat || has_pending then
          [
            get_cmd m.epoch
              (Cmd.recent_chat_history ~keeper);
          ]
        else []
      in
      ({ m with fleet }, cmds)
  | Wire_observer.Keeper_chat_stream_frame { chunk = None; _ } -> (m, [])
  | Wire_observer.Keeper_chat_stream_frame
      { keeper; operation_id; position; chunk = Some chunk; _ } -> (
      let fleet =
        Fleet_chat_stream.apply_observer_chat_stream_chunk ~keeper ~operation_id ~position
          chunk m.fleet
      in
      if fleet == m.fleet then (m, [])
      else
        let next = { m with fleet } in
        match chunk with
        | Wire_chat_stream.Chunk_turn_done _
        | Wire_chat_stream.Chunk_run_cancelled _
        | Wire_chat_stream.Chunk_error _
        | Wire_chat_stream.Chunk_accepted
            {
              state =
                ( Keeper_chat_operation.State_name.Succeeded
                | Keeper_chat_operation.State_name.Failed
                | Keeper_chat_operation.State_name.Cancelled );
              _;
            } ->
            let fleet = Fleet_transcript_view.mark_chat_history_stale ~keeper next.fleet in
            let viewing_chat = is_viewing_keeper_chat ~keeper next in
            let has_pending = Drafts.has_unreconciled_tx_for ~keeper next.drafts in
            let cmds =
              if viewing_chat || has_pending then
                [
                  get_cmd next.epoch
                    (Cmd.recent_chat_history ~keeper);
                ]
              else []
            in
            ({ next with fleet }, cmds)
        | Wire_chat_stream.Chunk_tool_end { execution_id = Some _; _ } ->
            View_fetches.hydrate_chat_tool_results ~keeper next
        | Wire_chat_stream.Chunk_tool_approval_event { refresh_approvals = true; _ } ->
            let work =
              {
                next.work with
                tool_approvals = Observed.invalidate next.work.tool_approvals;
              }
            in
            ({ next with work }, [ get_cmd next.epoch (View_fetches.tool_approvals_read next) ])
        | Wire_chat_stream.Chunk_tool_approval_event { refresh_approvals = false; _ }
        | Wire_chat_stream.Chunk_tool_end { execution_id = None; _ }
        | Wire_chat_stream.Chunk_accepted
            {
              state =
                ( Keeper_chat_operation.State_name.Queued
                | Keeper_chat_operation.State_name.Running );
              _;
            }
        | Wire_chat_stream.Chunk_run_started _
        | Wire_chat_stream.Chunk_runtime_attempt_started _
        | Wire_chat_stream.Chunk_provider_retry _
        | Wire_chat_stream.Chunk_continuation_checkpoint _
        | Wire_chat_stream.Chunk_native_tool_progress _
        | Wire_chat_stream.Chunk_stream_protocol_error _
        | Wire_chat_stream.Chunk_text_delta _
        | Wire_chat_stream.Chunk_thinking_delta _
        | Wire_chat_stream.Chunk_thinking_snapshot _
        | Wire_chat_stream.Chunk_model_content _
        | Wire_chat_stream.Chunk_model_response_start _
        | Wire_chat_stream.Chunk_model_response_stop _
        | Wire_chat_stream.Chunk_tool_start _
        | Wire_chat_stream.Chunk_tool_args _
        | Wire_chat_stream.Chunk_tool_block_end _
        | Wire_chat_stream.Chunk_tool_quarantined _
        | Wire_chat_stream.Chunk_batch_bound _
        | Wire_chat_stream.Chunk_external_effect_completed _
        | Wire_chat_stream.Chunk_attachment _
        | Wire_chat_stream.Chunk_media_delta _
        | Wire_chat_stream.Chunk_reply_details _
        | Wire_chat_stream.Chunk_ignored ->
            (next, []))
  | Wire_observer.Keeper_roster_changed (Some keeper) ->
      let changed = keeper_row_changed ~now ~keeper ~may_end_turn:true m in
      if Model.selected_keeper_name m = Some keeper then refresh_scene changed else changed
  | Wire_observer.Keeper_roster_changed None ->
      let fleet = Fleet_roster.mark_keepers_stale m.fleet |> await_roster ~now in
      refresh_scene ({ m with fleet }, [ get_cmd m.epoch Cmd.Get_keepers_roster ])
  | Wire_observer.Keeper_turn_preview { keeper; update } ->
      let fleet = Fleet_turns.observe_turn_preview ~keeper update m.fleet in
      ({ m with fleet }, [])
  | Wire_observer.Keeper_turn_changed { keeper; preview_only } ->
      keeper_turns_changed ~keeper ~preview_only m
  | Wire_observer.Board_changed _ -> reread_board m
  | Wire_observer.Approval_changed ev -> (
      match ev with
      | Wire_observer.Approval_queue_changed
      | Wire_observer.Approval_rules_changed
      | Wire_observer.Gate_mode_changed ->
          ( { m with work = Work_store.invalidate_gate m.work },
            [ get_cmd m.epoch Cmd.Get_gate_pending ] )
      | Wire_observer.Tool_approval_waits_changed _ ->
          ( { m with
              work =
                { m.work with tool_approvals = Observed.invalidate m.work.tool_approvals } },
            [ get_cmd m.epoch (View_fetches.tool_approvals_read m) ] )
      | Wire_observer.Tool_approval_mode_changed _ ->
          let work =
            {
              m.work with
              tool_approval_modes =
                Observed.invalidate m.work.tool_approval_modes;
              tool_approval_modes_absent = false;
            }
          in
          ({ m with work }, [ get_cmd m.epoch Cmd.Get_tool_approval_modes ])
      | Wire_observer.Keeper_asks_changed _ ->
          ( { m with work = { m.work with asks = Observed.invalidate m.work.asks } }
          , [
              get_cmd m.epoch
                (View_fetches.asks_read m);
            ] ))
  | Wire_observer.Gate_connector_changed _ -> reread_connectors m
  | Wire_observer.Keeper_event_queue_changed _ ->
      (* A retained run can belong to a Keeper that is no longer the
         schedule's target. Keep the observation stale even off-screen. *)
      let work = Work_store.invalidate_schedule_observations m.work in
      let next = { m with work } in
      if Nav.equal_workspace m.nav.workspace Nav.Work
         && Nav.equal_work_tab work.active_tab Nav.Work_schedules
      then (next, View_fetches.fetches_for_current_view next)
      else (next, [])
  | Wire_observer.Schedule_store_changed -> reread_scheduled_automation m
  | Wire_observer.Pending_confirms_changed
  | Wire_observer.Goal_projection_changed ->
      ( { m with work = Work_store.invalidate_planning m.work }
      , [ get_cmd m.epoch Cmd.Get_planning ] )
  | Wire_observer.Runtime_config_changed -> reread_runtime_config m
  | Wire_observer.Internal_agent_runs_changed registry ->
      apply_internal_agent_runs_changed m registry
  | Wire_observer.Other _ -> (m, [])

let apply_sse_event ~now (m : Model.t) = function
  | Msg.Sse_observer_handshake hs ->
      let instance_id = hs.handshake.instance_id in
      let previous_owner = match m.server_identity.observer_instance_id with
        | Some _ as owner -> owner
        | None -> Fleet_roster.roster_observer_instance_id m.fleet in
      let instance_changed =
        match hs.handshake.replay with
        | Reset Instance_changed -> true
        | Fresh | Resumed | Resumed_after_gap _ | Reset (Unscoped_cursor | Cursor_ahead) ->
            Option.exists (fun previous -> not (String.equal previous instance_id)) previous_owner
            || Fleet_turns.turns_owner_changed ~observer_instance_id:(Some instance_id) m.fleet
      in
      let observer_version, observer_commit =
        match hs.identity with
        | Some id -> (Some id.version, id.binary_commit)
        | None when instance_changed -> (None, None)
        | None ->
            ( m.server_identity.observer_version
            , m.server_identity.observer_commit )
      in
      let server_identity =
        {
          m.server_identity with
          observer_instance_id = Some instance_id;
          observer_version;
          observer_commit;
        }
      in
      let next = { m with server_identity } in
      (* Frames may have been lost unless the stream resumed from its cursor,
         and one of them may have announced a change to a pending login. *)
      let oauth_reads =
        match hs.handshake.replay with
        | Resumed -> []
        | Fresh | Resumed_after_gap _ | Reset _ ->
            Rbac_policy.filter_cmds next.auth_session (read_oauth_attempts next)
      in
      if hs.needs_cold_resync || instance_changed then
        let fleet =
          if instance_changed then
            next.fleet |> Fleet_roster.clear_roster_read_order
            |> Fleet_turns.clear_turns_scope ~since:now
          else Fleet_turns.clear_turn_preview_updates next.fleet
        in
        let fleet = await_roster ~now fleet in
        let next =
          { next with fleet; infra = Infra_store.forget_log_cursor next.infra }
          |> Model.mark_all_domains_stale
        in
        Study_window.changed (next, View_fetches.bootstrap_fetches next @ oauth_reads)
      else
        let fresh_connection =
          match hs.handshake.replay with
          | Fresh -> true
          | Resumed | Resumed_after_gap _ | Reset _ -> false
        in
        let next, models_reads = Update_models.reached_again next in
        let reads =
          oauth_reads @ models_reads @ View_fetches.confirming_message_fetches next
        in
        if fresh_connection then refresh_scene (next, reads) else (next, reads)
  | Msg.Sse_observer_delivery delivery -> (
      let freshness =
        match delivery.cursor with
        | Some c -> { m.freshness with last_observer_cursor = Some c }
        | None -> m.freshness
      in
      let m' = { m with freshness } in
      match delivery.decoded with
      | Wire_observer.Event ev ->
          let next, cmds = apply_observer_event ~now m' ev in
          (next, Rbac_policy.filter_cmds next.auth_session cmds)
      | Wire_observer.Undecodable reason ->
          let incidents, _ =
            Incidents.push ~occurred_at_unix:m'.freshness.last_wall_unix
              ~source:Health.Source_stream
              ~summary:
                (Say.make ~ko:"SSE 프레임 디코드 건너뜀"
                   ~en:"Skipped undecodable SSE frame")
              ~detail:reason ~status:Health.Resolved m'.incidents
          in
          ({ m' with incidents }, []))
  | Msg.Sse_fleet ev ->
      let fleet =
        Fleet_turns.apply_fleet_stream_event ~observed_at:now ev m.fleet
      in
      ({ m with fleet }, [])
  | Msg.Sse_log_frame frame ->
      let next = { m with infra = Infra_store.apply_log_frame frame m.infra } in
      (next, if frame.reset then View_fetches.level_logs_fetches next else [])
  | Msg.Sse_machine_publication (subscription, publication) ->
      if Option.is_none (Model.active_machine_view m) then (m, [])
      else
        let runtime, read =
          Runtime_addons_store.apply_machine_publication ~subscription publication m.runtime
        in
        if runtime == m.runtime then (m, [])
        else
          (* The frame names its screen; the picture is read from the screen
             route (#49804). *)
          ( { m with runtime },
            match read with
            | Some subscription -> [ get_cmd m.epoch (Cmd.Get_machine_screen subscription) ]
            | None -> [] )
  | Msg.Sse_models_metrics_snapshot snap ->
      ( {
          m with
          runtime =
            Runtime_spend_store.apply_models_metrics ~observed_at:now snap m.runtime;
        }
        |> Pulse_scorecard.sync_effective_scorecard
      , [] )
  | Msg.Sse_tool_series summary ->
      let runtime =
        Runtime_tools_store.map_tool_usage (Tool_usage.publish ~observed_at:now summary) m.runtime
      in
      ({ m with runtime }, [])

let apply_sse_freshness ~now ~stream ~freshness (m : Model.t) =
  let current_view_stream =
    Option.equal Subscriptions.equal_stream_kind
      (Subscriptions.view_scoped_stream m) (Some stream)
  in
  let machine_view_refused =
    match stream with
    | Subscriptions.Stream_machine _ ->
        Wire_machine_stream.is_access_refusal freshness
    | Subscriptions.Stream_observer
    | Subscriptions.Stream_fleet
    | Subscriptions.Stream_model_metrics | Subscriptions.Stream_tool_metrics_series
    | Subscriptions.Stream_logs _ -> false
  in
  let local =
    match stream with
    | Subscriptions.Stream_observer ->
        { m with freshness = { m.freshness with observer = freshness } }
    | Subscriptions.Stream_fleet ->
        let fleet =
          match freshness with
          | Health.Connecting | Health.Reconnecting _ | Health.Disconnected _
          | Health.Workspace_mismatch _ ->
              Fleet_turns.mark_fleet_reading_stale m.fleet
          (* A quiet stream is still the connection that told the reading. *)
          | Health.Live _ | Health.Stale _ -> m.fleet
        in
        { m with fleet; freshness = { m.freshness with fleet = freshness } }
    | Subscriptions.Stream_model_metrics
    | Subscriptions.Stream_tool_metrics_series
    | Subscriptions.Stream_logs _
    | Subscriptions.Stream_machine _ ->
        if current_view_stream then
          let runtime =
            match stream with
            | Subscriptions.Stream_machine subscription when machine_view_refused ->
                (* An unavailable stream starts no screen read. *)
                fst (Runtime_addons_store.apply_machine_publication
                  ~subscription Wire_machine_stream.Unavailable m.runtime)
            | Subscriptions.Stream_observer
            | Subscriptions.Stream_fleet
            | Subscriptions.Stream_model_metrics | Subscriptions.Stream_tool_metrics_series
            | Subscriptions.Stream_logs _ | Subscriptions.Stream_machine _ ->
                m.runtime
          in
          { m with runtime; freshness = { m.freshness with view_stream = Some freshness } }
        else m
  in
  match freshness with
  | ( Health.Reconnecting { reason = Health.Http_status (401 | 403); _ }
    | Health.Disconnected { reason = Health.Http_status (401 | 403); _ } )
    when machine_view_refused ->
      (* The viewer's bearer requirement can differ from the dashboard
         session. Let the canonical auth probe decide the session. *)
      if current_view_stream then Update_session.maybe_recheck_auth ~now local
      else (local, [])
  | Health.Workspace_mismatch { expected_instance; observed_instance } ->
      (* The current epoch's rejection applies to the workspace even when the
         operator has already left the tab that detected it. *)
      Update_incident.handle_workspace_mismatch ~now
        ~expected:(Some expected_instance) ~observed:(Some observed_instance)
        ~message:"SSE stream reported 409 workspace_mismatch" local
  | Health.Reconnecting { reason = Health.Http_status 401; _ }
  | Health.Disconnected { reason = Health.Http_status 401; _ } ->
      let auth_methods = Rbac.auth_methods_of_session local.auth_session in
      let next_session =
        Rbac.Signed_out
          {
            auth_methods;
            reason = Rbac.Signed_out (Some "SSE stream returned HTTP 401");
          }
      in
      Update_session.apply_auth_session_transition ~now ~next_session local
  | Health.Reconnecting { reason = Health.Http_status 403; _ }
  | Health.Disconnected { reason = Health.Http_status 403; _ } ->
      Update_session.maybe_recheck_auth ~now local
  | Health.Reconnecting
      {
        reason =
          ( Health.Connect_refused | Health.Timeout | Health.Timeout_detail _
          | Health.Http_status _ | Health.Stream_eof | Health.Protocol_error _
          | Health.Other_io _ );
        _;
      }
  | Health.Disconnected
      {
        reason =
          ( Health.Connect_refused | Health.Timeout | Health.Timeout_detail _
          | Health.Http_status _ | Health.Stream_eof | Health.Protocol_error _
          | Health.Other_io _ );
        _;
      }
  | Health.Connecting | Health.Live _ | Health.Stale _ ->
      (local, [])

let allow_stream_takeover ~keeper ~request_id (m : Model.t) =
  match Fleet_state.String_map.find_opt keeper m.fleet.chat_streams with
  | None -> true
  | Some b when String.equal b.request_id request_id -> false
  | Some b -> (
      let inc_is_terminal =
        match
          List.find_opt
            (fun (tx : Drafts.pending_message) ->
              String.equal tx.request_id request_id)
            m.drafts.pending_txs
        with
        | Some { state = Drafts.Delivered | Drafts.No_operation_record | Drafts.Failed_retryable _; _ } ->
            true
        | Some
            {
              state =
                ( Drafts.Queued
                | Drafts.Sending
                | Drafts.Pending_processing
                | Drafts.Confirming_delivery
                | Drafts.Interrupting );
              _;
            }
        | None ->
            false
      in
      if inc_is_terminal then false
      else
        let cur_pos =
          Drafts.tx_position_for_keeper ~keeper ~request_id:b.request_id m.drafts
        in
        let inc_pos =
          Drafts.tx_position_for_keeper ~keeper ~request_id m.drafts
        in
        match cur_pos, inc_pos with
        | Some cp, Some ip -> ip > cp
        | None, Some _ -> true
        | Some _, None -> false
        | None, None -> not b.active)

(* What a /btw still waiting for its answer shows when cancelled while
   queued: before any turn, or between a continuation's turns that gave no
   answer (a gate wait, a retry). The server sends no message. *)
let btw_cancelled_reason = "Cancelled"

(* What a Steer's receipt says when it cut nothing: the server's typed
   reason, or the public message of an interrupt that failed. A Steer that
   cut the turn, named no turn, or was replayed says nothing. *)
let steer_outcome_notice = function
  | Some (Wire_turn_interrupt.Interactive_applied (Wire_turn_interrupt.Applied_skipped reason)) ->
      Some
        (match reason with
        | Wire_turn_interrupt.Skipped_not_current ->
            Say.make
              ~ko:"방향 수정 대상 턴이 현재 실행 중인 턴이 아니므로 중단하지 않았습니다. 메시지는 순서대로 실행됩니다"
              ~en:"The turn you steered at is not the one running: nothing was cut, your message runs in order"
        | Wire_turn_interrupt.Skipped_settling ->
            Say.make
              ~ko:"끊으려던 턴이 이미 마무리 중이라 끊지 않았습니다. 메시지는 차례대로 실행됩니다"
              ~en:"The turn was already finishing: nothing was cut, your message runs in order"
        | Wire_turn_interrupt.Skipped_maintenance_running ->
            Say.make
              ~ko:"정리 작업이 돌고 있어서 끊지 않았습니다. 메시지는 차례대로 실행됩니다"
              ~en:"A maintenance run holds the Keeper: nothing was cut, your message runs in order"
        | Wire_turn_interrupt.Skipped_held_by_autonomous_turn ->
            Say.make
              ~ko:"자율 턴이 돌고 있어서 끊지 않았습니다. 메시지는 차례대로 실행됩니다"
              ~en:"An autonomous turn holds the Keeper: nothing was cut, your message runs in order")
  | Some (Wire_turn_interrupt.Interactive_applied (Wire_turn_interrupt.Applied_interrupt_failed message)) ->
      Some
        (Say.make
           ~ko:"턴을 끊지 못했습니다. 메시지는 접수됐습니다"
           ~en:("The interrupt failed, your message is admitted: " ^ message))
  | Some Wire_turn_interrupt.Interactive_stale_control ->
      Some
        (Say.make
           ~ko:"실행 중인 턴이 이미 바뀌어서 끊지 않았습니다. 메시지는 차례를 기다립니다"
           ~en:"The running turn changed: nothing was cut, your message waits its turn")
  | Some Wire_turn_interrupt.Interactive_paused ->
      Some
        (Say.make
           ~ko:"지금은 턴을 새로 받지 않는 상태라 끊지 않았습니다. 메시지는 접수됐습니다"
           ~en:"The Keeper is not taking turns: nothing was cut, your message is admitted")
  | Some
      (Wire_turn_interrupt.Interactive_applied
        (Wire_turn_interrupt.Applied_nothing_named | Wire_turn_interrupt.Applied_signalled))
  | Some Wire_turn_interrupt.Interactive_replayed
  | None ->
      None

let apply_chat_stream_chunk ~now ~keeper ~request_id ~is_btw ?position ~chunk
    (m : Model.t) =
  if is_btw then (
    if Drafts.btw_already_applied ~request_id ~position m.drafts then (m, [])
    else (
      let drafts =
      match chunk with
      | Wire_chat_stream.Chunk_run_started _ ->
          Drafts.reset_btw_run ~request_id m.drafts
      | Wire_chat_stream.Chunk_runtime_attempt_started _ ->
          Drafts.retire_btw_attempt ~request_id m.drafts
      | Wire_chat_stream.Chunk_text_delta { delta; owner; _ } ->
          Drafts.append_btw_delta ~owner ~request_id ~delta m.drafts
      | Wire_chat_stream.Chunk_reply_details { reply; _ } ->
          Drafts.set_btw_reply ~request_id ~reply m.drafts
      | Wire_chat_stream.Chunk_turn_done { reply = Some reply; _ } ->
          Drafts.finish_btw ~request_id ~reply m.drafts
      | Wire_chat_stream.Chunk_turn_done { reply = None; _ } ->
          Drafts.finish_btw_buffered ~request_id m.drafts
      | Wire_chat_stream.Chunk_run_cancelled _ ->
          Drafts.fail_btw ~request_id ~reason:btw_cancelled_reason m.drafts
      | Wire_chat_stream.Chunk_error { message; _ } ->
          Drafts.fail_btw ~request_id ~reason:message m.drafts
      | Wire_chat_stream.Chunk_accepted _
      | Wire_chat_stream.Chunk_provider_retry _
      | Wire_chat_stream.Chunk_continuation_checkpoint _
      | Wire_chat_stream.Chunk_native_tool_progress _
      | Wire_chat_stream.Chunk_tool_approval_event _
      | Wire_chat_stream.Chunk_stream_protocol_error _
      | Wire_chat_stream.Chunk_thinking_delta _
      | Wire_chat_stream.Chunk_thinking_snapshot _
      | Wire_chat_stream.Chunk_model_content _
      | Wire_chat_stream.Chunk_model_response_start _
      | Wire_chat_stream.Chunk_model_response_stop _
      | Wire_chat_stream.Chunk_tool_start _
      | Wire_chat_stream.Chunk_tool_args _
      | Wire_chat_stream.Chunk_tool_block_end _
      | Wire_chat_stream.Chunk_tool_end _
      | Wire_chat_stream.Chunk_batch_bound _
      | Wire_chat_stream.Chunk_external_effect_completed _
      | Wire_chat_stream.Chunk_attachment _
      | Wire_chat_stream.Chunk_media_delta _
      | Wire_chat_stream.Chunk_tool_quarantined _
      | Wire_chat_stream.Chunk_ignored ->
          m.drafts
    in
    let drafts = Drafts.record_btw_position ~request_id ~position drafts in
    ({ m with drafts }, [])))
  else
    let allow_takeover = allow_stream_takeover ~keeper ~request_id m in
    let fleet =
      Fleet_chat_stream.apply_chat_stream_chunk ~allow_takeover ?position ~keeper
        ~request_id chunk m.fleet
    in
    let drafts, cmds =
      match chunk with
      | Wire_chat_stream.Chunk_accepted
          { operation_id; state; interactive_outcome; _ } ->
          let d0 =
            match interactive_outcome with
            | Some Wire_turn_interrupt.Interactive_stale_control ->
                Drafts.downgrade_mode_to_follow_up ~request_id m.drafts
            | Some
                ( Wire_turn_interrupt.Interactive_applied _
                | Wire_turn_interrupt.Interactive_paused
                | Wire_turn_interrupt.Interactive_replayed )
            | None ->
                m.drafts
          in
          let d1, extra_cmds =
            match state with
            | Keeper_chat_operation.State_name.Queued ->
                ( Drafts.mark_queued ~now ~request_id
                    ~operation_id:(Some operation_id) d0
                , [ get_cmd m.epoch Cmd.Get_keeper_turns ] )
            | Keeper_chat_operation.State_name.Running ->
                ( Drafts.mark_accepted ~now ~request_id
                    ~operation_id:(Some operation_id) d0
                , [ get_cmd m.epoch Cmd.Get_keeper_turns ] )
            | Keeper_chat_operation.State_name.Succeeded | Keeper_chat_operation.State_name.Cancelled ->
                let d_conf =
                  Drafts.mark_accepted ~now ~request_id
                    ~operation_id:(Some operation_id) d0
                  |> Drafts.mark_confirming ~now ~request_id
                in
                ( d_conf
                , [
                    get_cmd m.epoch
                      (Cmd.recent_chat_history ~keeper);
                  ] )
            | Keeper_chat_operation.State_name.Failed ->
                let d_fail =
                  Drafts.mark_accepted ~now ~request_id
                    ~operation_id:(Some operation_id) d0
                  |> Drafts.mark_failed_retryable ~now ~request_id
                       ~reason:"operation failed"
                in
                ( d_fail
                , [
                    get_cmd m.epoch
                      (Cmd.recent_chat_history ~keeper);
                  ] )
          in
          (d1, extra_cmds)
      | Wire_chat_stream.Chunk_run_started { operation_id }
      | Wire_chat_stream.Chunk_runtime_attempt_started { operation_id; _ }
      | Wire_chat_stream.Chunk_text_delta { operation_id; _ }
      | Wire_chat_stream.Chunk_thinking_delta { operation_id; _ }
      | Wire_chat_stream.Chunk_thinking_snapshot { operation_id; _ }
      | Wire_chat_stream.Chunk_tool_start { operation_id; _ }
      | Wire_chat_stream.Chunk_tool_args { operation_id; _ }
      | Wire_chat_stream.Chunk_tool_end { operation_id; _ }
      | Wire_chat_stream.Chunk_reply_details { operation_id; _ } ->
          (Drafts.mark_accepted ~now ~request_id ~operation_id m.drafts, [])
      (* A cancel settles the request like a reply does: the history read
         confirms what the transcript holds. *)
      | Wire_chat_stream.Chunk_turn_done _ | Wire_chat_stream.Chunk_run_cancelled _ ->
          ( Drafts.mark_confirming ~now ~request_id m.drafts
          , [
              get_cmd m.epoch
                (Cmd.recent_chat_history ~keeper);
            ] )
      | Wire_chat_stream.Chunk_error { message; _ } ->
          let tx = Drafts.pending_txs_for_keeper ~keeper m.drafts
            |> List.find_opt (fun (tx : Drafts.pending_message) -> String.equal tx.request_id request_id) in
          let history = get_cmd m.epoch
            (Cmd.recent_chat_history ~keeper) in
          if Option.fold ~none:false ~some:(fun (tx : Drafts.pending_message) -> tx.state = Drafts.No_operation_record) tx then
            (m.drafts, [])
          else (match Option.bind tx (fun (tx : Drafts.pending_message) -> tx.operation_id) with
           | Some operation_id ->
               (Drafts.mark_confirming ~now ~request_id m.drafts,
                [history; get_cmd m.epoch (Cmd.Get_chat_status { keeper; operation_id })])
           | None ->
               (Drafts.mark_failed_retryable ~now ~request_id ~reason:message m.drafts, [history]))
      | Wire_chat_stream.Chunk_model_content _
      | Wire_chat_stream.Chunk_model_response_start _
      | Wire_chat_stream.Chunk_model_response_stop _
      | Wire_chat_stream.Chunk_provider_retry _
      | Wire_chat_stream.Chunk_continuation_checkpoint _
      | Wire_chat_stream.Chunk_native_tool_progress _
      | Wire_chat_stream.Chunk_tool_approval_event _
      | Wire_chat_stream.Chunk_stream_protocol_error _
      | Wire_chat_stream.Chunk_batch_bound _
      | Wire_chat_stream.Chunk_external_effect_completed _
      | Wire_chat_stream.Chunk_attachment _
      | Wire_chat_stream.Chunk_media_delta _
      | Wire_chat_stream.Chunk_tool_quarantined _
      | Wire_chat_stream.Chunk_tool_block_end _
      | Wire_chat_stream.Chunk_ignored -> (m.drafts, [])
    in
    let next = { m with fleet; drafts } in
    match chunk with
    | Wire_chat_stream.Chunk_tool_end { execution_id = Some _; _ } ->
        let next, tool_cmds =
          View_fetches.hydrate_chat_tool_results ~keeper next
        in
        (next, cmds @ tool_cmds)
    | Wire_chat_stream.Chunk_tool_approval_event { refresh_approvals = true; _ } ->
        let work =
          {
            next.work with
            tool_approvals = Observed.invalidate next.work.tool_approvals;
          }
        in
        ({ next with work }, cmds @ [ get_cmd next.epoch (View_fetches.tool_approvals_read next) ])
    | Wire_chat_stream.Chunk_accepted { interactive_outcome; _ } ->
        let next =
          match steer_outcome_notice interactive_outcome with
          | None -> next
          | Some notice -> Model.with_toast ~now ~level:Model.Toast_warning notice next
        in
        (next, cmds)
    | Wire_chat_stream.Chunk_tool_approval_event { refresh_approvals = false; _ }
    | Wire_chat_stream.Chunk_tool_end { execution_id = None; _ }
    | Wire_chat_stream.Chunk_run_started _
    | Wire_chat_stream.Chunk_runtime_attempt_started _
    | Wire_chat_stream.Chunk_provider_retry _
    | Wire_chat_stream.Chunk_continuation_checkpoint _
    | Wire_chat_stream.Chunk_native_tool_progress _
    | Wire_chat_stream.Chunk_stream_protocol_error _
    | Wire_chat_stream.Chunk_text_delta _
    | Wire_chat_stream.Chunk_thinking_delta _
    | Wire_chat_stream.Chunk_thinking_snapshot _
    | Wire_chat_stream.Chunk_model_content _
    | Wire_chat_stream.Chunk_model_response_start _
    | Wire_chat_stream.Chunk_model_response_stop _
    | Wire_chat_stream.Chunk_tool_start _
    | Wire_chat_stream.Chunk_tool_args _
    | Wire_chat_stream.Chunk_tool_block_end _
    | Wire_chat_stream.Chunk_tool_quarantined _
    | Wire_chat_stream.Chunk_batch_bound _
    | Wire_chat_stream.Chunk_external_effect_completed _
    | Wire_chat_stream.Chunk_attachment _
    | Wire_chat_stream.Chunk_media_delta _
    | Wire_chat_stream.Chunk_reply_details _
    | Wire_chat_stream.Chunk_turn_done _
    | Wire_chat_stream.Chunk_run_cancelled _
    | Wire_chat_stream.Chunk_error _
    | Wire_chat_stream.Chunk_ignored ->
        (next, cmds)

let apply_chat_stream_decode_warning ~keeper ~request_id ~reason
    (m : Model.t) =
  let incidents, _ =
    Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
      ~source:Health.Source_stream
      ~summary:
        (Say.make ~ko:"대화 스트림 프레임 디코드 경고"
           ~en:"Chat stream frame decode warning")
      ~detail:(Printf.sprintf "%s (%s): %s" keeper request_id reason)
      ~status:Health.Resolved m.incidents
  in
  ({ m with incidents }, [])

(* The server that answered is not the instance the request went to: a
   reattach POST that reached a restarted server. *)
let refused_by_another_instance = function
  | Msg.Workspace_mismatch _ -> true
  | Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _ -> false

let apply_chat_stream_done ~now ~keeper ~request_id ~is_btw ~result (m : Model.t)
    =
  if is_btw then
    match result with
    | Ok () ->
        let drafts =
          Drafts.fail_btw ~request_id ~reason:"Stream closed before the operation ended"
            m.drafts
        in
        ({ m with drafts }, [])
    | Error err ->
        let drafts =
          Drafts.fail_btw ~request_id ~reason:(Msg.http_error_detail err) m.drafts
        in
        Update_incident.record_http_incident ~now
          ~source:(Health.Source_keeper keeper)
          ~context:(Say.make ~ko:"/btw 질의" ~en:"/btw query")
          err { m with drafts }
  else
    let hist_cmd epoch =
      get_cmd epoch
        (Cmd.recent_chat_history ~keeper)
    in
    let tx =
      List.find_opt (fun (tx : Drafts.pending_message) ->
        String.equal tx.request_id request_id && String.equal tx.keeper keeper) m.drafts.pending_txs in
    let tx_state_opt = Option.map (fun (tx : Drafts.pending_message) -> tx.state) tx in
    let accepted = Option.exists (fun (tx : Drafts.pending_message) -> Option.is_some tx.operation_id) tx in
    let reads epoch =
      match tx with
      | None -> [hist_cmd epoch]
      | Some tx ->
          let operation_id = Option.value tx.operation_id ~default:request_id in
          [hist_cmd epoch; get_cmd epoch (Cmd.Get_chat_status { keeper; operation_id })] in
    let context = Say.make ~ko:"Keeper 대화 전송" ~en:"Keeper chat stream" in
    match result with
    | Ok () ->
        let fleet =
          Fleet_chat_stream.finish_chat_stream ~keeper ~request_id ~error:None m.fleet
        in
        (match tx_state_opt with
        | Some (Drafts.Delivered | Drafts.No_operation_record) -> ({ m with fleet }, [])
        | Some (Drafts.Failed_retryable _) ->
            ({ m with fleet }, [ hist_cmd m.epoch ])
        | Some
            ( Drafts.Queued
            | Drafts.Sending
            | Drafts.Pending_processing
            | Drafts.Confirming_delivery
            | Drafts.Interrupting )
        | None ->
            let drafts = Drafts.mark_confirming ~now ~request_id m.drafts in
            ({ m with fleet; drafts }, reads m.epoch))
    | Error err when Option.equal Drafts.equal_tx_state tx_state_opt (Some Drafts.No_operation_record) ->
        let fleet = Fleet_chat_stream.finish_chat_stream ~keeper ~request_id ~error:None m.fleet in
        Update_incident.record_http_incident ~now ~source:(Health.Source_keeper keeper) ~context err { m with fleet }
    | Error err
      when refused_by_another_instance err && accepted
      ->
        (* The old instance accepted the request, and only the reattach was
           refused. The 409 moves the epoch, so [Update.step] ends the buffer
           and sends the request to [Confirming_delivery], where the next
           epoch's history settles it. Marking it failed here would keep a
           failure row beside a reply the history delivers. *)
        Update_incident.record_http_incident ~now
          ~source:(Health.Source_keeper keeper) ~context err m
    | Error err ->
        let rejected =
          match Msg.write_outcome err with
          | Msg.Write_refused -> not accepted
          | Msg.Write_unknown -> false
        in
        let detail = Msg.http_error_detail err in
        let fleet = Fleet_chat_stream.finish_chat_stream ~keeper ~request_id
            ~error:(if rejected then Some detail else None) m.fleet in
        let drafts =
          if rejected then Drafts.mark_failed_retryable ~now ~request_id ~reason:detail m.drafts
          else Drafts.mark_confirming ~now ~request_id m.drafts in
        let next, inc_cmds = Update_incident.record_http_incident ~now
            ~source:(Health.Source_keeper keeper) ~context err { m with fleet; drafts } in
        (next, inc_cmds @ (if rejected then [hist_cmd next.epoch] else reads next.epoch))

(* The screen stopped taking frames, for example behind an editor, and the UI
   bus let its oldest ones go. The connection held, so no handshake recovers
   them. Nobody knows what they announced, so every answer may be old: a hidden
   screen reads when it opens, and the one in front reads now. *)
let apply_stream_gap ~now dropped (m : Model.t) =
  if dropped <= 0 then (m, [])
  else
    let infra =
      m.infra
      |> Infra_store.record_stream_gap dropped
      |> Infra_store.push_activity
           {
             at_unix = m.freshness.last_wall_unix;
             kind = Infra_store.Activity_stream_gap;
             keeper = None;
             summary = Printf.sprintf "UI bus dropped %d stream events" dropped;
             detail = None;
           }
    in
    let summary =
      Say.make
        ~ko:(Printf.sprintf "알림 %d건을 놓쳐 화면을 다시 읽습니다" dropped)
        ~en:(Printf.sprintf "Missed %d updates · reading the screen again" dropped)
    in
    let incidents, _ =
      Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
        ~source:Health.Source_stream ~summary
        ~detail:
          (Printf.sprintf "Bounded UI bus evicted %d unread stream items"
             dropped)
        ~status:Health.Resolved m.incidents
    in
    let next =
      { m with infra; incidents }
      |> Model.with_toast ~now ~level:Model.Toast_warning summary
    in
    let next, turns_reads = keeper_turns_changed next in
    let next =
      Model.mark_all_answers_stale
        {
          next with
          fleet = await_roster ~now next.fleet;
          infra = Infra_store.forget_log_cursor next.infra;
        }
    in
    let next, reads =
      refresh_scene (next, View_fetches.fetches_after_lost_notices next)
    in
    let turns_reads =
      if Cmd.reads Cmd.Get_keeper_turns reads then [] else turns_reads
    in
    (next, turns_reads @ reads @ read_oauth_attempts next)
