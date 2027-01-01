open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_screens_core

(* A measured context reading: [ratio] of a 200k-token window. *)
let measured_context ratio : Wire_keepers_roster.context_reading =
  Wire_keepers_roster.Context_measured
    {
      ratio = Some ratio;
      tokens = Float.to_int (ratio *. 200_000.0);
      window = Some 200_000;
      absolute_turn = None;
      measured_at_unix = None;
    }

let obs v = Observed.known ~observed_at:Clock.Mono.zero v

let empty_gate_snapshot : Wire_gate.gate_snapshot =
  { generated_at = None; pending = []; pending_error = None; retry_meta = [];
    rules = []; rules_error = None; recent_resolved = [];
    recent_resolved_error = None; recent_resolved_partial = false; hitl = None }

let grid_row_text (grid : Cell_grid.t) y =
  let cols = Cell_grid.cols grid in
  let buf = Buffer.create cols in
  for x = 0 to cols - 1 do
    let cell = Cell_grid.get grid ~x ~y in
    match cell.glyph with
    | Cell_grid.Empty -> Buffer.add_char buf ' '
    | Cell_grid.Ascii c -> Buffer.add_char buf c
    | Cell_grid.Braille mask -> Buffer.add_string buf (Cell_grid.braille_utf8 mask)
    | Cell_grid.Utf8 s -> Buffer.add_string buf s
    | Cell_grid.Continuation -> ()
  done;
  Buffer.contents buf

let grid_all_text (grid : Cell_grid.t) =
  let rows = Cell_grid.rows grid in
  List.init rows (grid_row_text grid) |> String.concat "\n"

let has_substring ~needle haystack =
  Text_util.contains_ci ~needle haystack

let assert_contains ~label ~needle haystack =
  if not (has_substring ~needle haystack) then
    Alcotest.fail
      (Printf.sprintf "%s: expected %S in rendered text:\n%s" label needle
         haystack)

let assert_not_contains ~label ~needle haystack =
  if has_substring ~needle haystack then
    Alcotest.fail
      (Printf.sprintf "%s: did NOT expect %S in rendered text:\n%s" label needle
         haystack)

let assert_clean_grid ~label (grid : Cell_grid.t) =
  (* Verify width-2 continuation invariant across all cells *)
  let cols = Cell_grid.cols grid in
  let rows = Cell_grid.rows grid in
  for y = 0 to rows - 1 do
    for x = 0 to cols - 1 do
      let c = Cell_grid.get grid ~x ~y in
      match c.glyph with
      | Cell_grid.Continuation ->
          if not (x > 0 && Int.equal (Cell_grid.get grid ~x:(x - 1) ~y).width 2)
          then
            Alcotest.fail
              (Printf.sprintf "%s: orphaned continuation at (%d,%d)" label x y)
      | Cell_grid.Empty | Cell_grid.Ascii _ | Cell_grid.Braille _ | Cell_grid.Utf8 _ ->
          if Int.equal c.width 2 then
            let ok_cont =
              x + 1 < cols
              &&
              match (Cell_grid.get grid ~x:(x + 1) ~y).glyph with
              | Cell_grid.Continuation -> true
              | Cell_grid.Empty | Cell_grid.Ascii _ | Cell_grid.Braille _ | Cell_grid.Utf8 _ ->
                  false
            in
            if not ok_cont then
              Alcotest.fail
                (Printf.sprintf "%s: wide glyph at (%d,%d) missing continuation"
                   label x y)
    done
  done

(* ---------- Realistic Populated Model Fixture ---------- *)

let mk_keeper ~name ~company ~health ?(turns = 120) ?(ctx = 0.42) () :
    Wire_keepers_roster.keeper_summary =
  {
    name;
    group = Some company;
    company;
    health;
    paused = (match health with Wire_keepers_roster.Keeper_paused -> true | _ -> false);
    keepalive_running =
      (match health with
       | Wire_keepers_roster.Keeper_paused | Wire_keepers_roster.Keeper_offline -> false
       | _ -> true);
    activation_mode = Wire_keepers_roster.Activation_autonomous;
    runtime = Wire_keepers_roster.Runs_on "sonnet-med-glm";
    model_id = Some "claude-sonnet-4";
    current_task_id = Some "task-3898";
    context = obs (measured_context ctx);
    total_turns = obs turns;
    last_turn_at_unix = Some 1763700000.0;
    active_turn = None;
  }

let populated_model ~cols ~rows ~lang =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang () in
  let now_unix = 1763701200.0 in
  let keepers =
    [
      mk_keeper ~name:"e-masc-the-leader" ~company:"MASC Core Eng"
        ~health:Wire_keepers_roster.Keeper_working ~turns:412 ();
      mk_keeper ~name:"ocaml-dev" ~company:"MASC Core Eng"
        ~health:Wire_keepers_roster.Keeper_healthy ~turns:285 ();
      mk_keeper ~name:"code-reviewer" ~company:"Code Review Family"
        ~health:Wire_keepers_roster.Keeper_working ~turns:510 ();
      mk_keeper ~name:"code-rev-brother" ~company:"Code Review Family"
        ~health:Wire_keepers_roster.Keeper_healthy ~turns:340 ();
      mk_keeper ~name:"wkbl-growth" ~company:"WKBL Startup"
        ~health:Wire_keepers_roster.Keeper_failing ~turns:190 ();
      mk_keeper ~name:"wkbl-front" ~company:"WKBL Startup"
        ~health:Wire_keepers_roster.Keeper_healthy ~turns:150 ();
      mk_keeper ~name:"kidsnote-ops" ~company:"KidsNote Ops"
        ~health:Wire_keepers_roster.Keeper_working ~turns:95 ();
      mk_keeper ~name:"music-sensei" ~company:"Creative / R&D"
        ~health:Wire_keepers_roster.Keeper_paused ~turns:80 ();
    ]
  in
  let scorecard : Wire_dashboard_shell.daily_scorecard =
    {
      tasks_done_24h = obs 34;
      tasks_done_total = obs 707;
      tasks_in_progress = obs 12;
      tasks_claimed = obs 8;
      tasks_awaiting_verification = obs 5;
      tasks_todo = obs 522;
      tasks_cancelled = obs 4;
      verifications_passed_24h = obs 31;
      verifications_rejected_24h = obs 3;
      board_posts_24h = obs 19;
      turns_coverage = Observed.unreported;
      turns_24h = obs 1420;
      cost_24h_usd = obs 108.78;
    }
  in
  let shell : Wire_dashboard_shell.dashboard_shell =
    {
      generated_at_unix = Some now_unix;
      project = Some "masc";
      version = Some "0.77.1";
      scorecard_24h = scorecard;
      tasks_done_24h_by_assignee = None;
      groups = Some [];
    }
  in
  let fleet_reading : Wire_fleet_stream.fleet_stream_reading =
    {
      status = "ok";
      operator_action_required = true;
      bootable_count = 8;
      running_count = 7;
      executable_count = 8;
      failing_count = 1;
      recovering_count = 0;
      paused_count = 1;
      proactive_interval_sec = Some 60;
    }
  in
  let chat_page : Wire_chat_history.chat_history_page =
    {
      messages =
        [
          {
            id = "m1";
            role = Wire_chat_history.Role_user;
            content = "Check daily status";
            ts_unix = now_unix -. 120.0;
            turn_ref = Some "t1";
            model_used = None;
            tool_call_id = None;
            tool_call_name = None;
            execution_id = None;
            provenance = None;
            failure_kind = None;
            thinking = None;
            retained_images = [];
            tool_meta = None;
            trace_tools = [];
          };
          {
            id = "m2";
            role = Wire_chat_history.Role_assistant;
            content = "All 4 stack layers verified and ready.";
            ts_unix = now_unix -. 60.0;
            turn_ref = Some "t1";
            model_used = Some "claude-sonnet-4";
            tool_call_id = None;
            tool_call_name = None;
            execution_id = None;
            provenance = None;
            failure_kind = None;
            thinking = None;
            retained_images = [];
            tool_meta = None;
            trace_tools = [];
          };
        ];
      has_more = false;
      next_cursor = None;
    }
  in
  let fleet =
    Fleet_state.empty
    |> Fleet_roster.apply_shell ~observed_at:Clock.Mono.zero shell
    |> Fleet_roster.apply_keepers ~observed_at:Clock.Mono.zero keepers
    |> Fleet_turns.apply_fleet_stream_event ~observed_at:Clock.Mono.zero
         (Wire_fleet_stream.Fleet_snapshot
            {
              schema = 1;
              revision = 42;
              measured_at_unix = now_unix;
              reading = fleet_reading;
              degraded = None;
            })
    |> Fleet_chat_stream.apply_chat_history ~observed_at:Clock.Mono.zero
         ~keeper:"e-masc-the-leader" chat_page
    |> Fleet_roster.select_keeper "e-masc-the-leader"
  in
  let goals : Wire_goals.goal list =
    [
      {
        id = "goal-1";
        node_id = "node-goal-1";
        title = "MASC Core Overhaul (Clockwork/ACP/Memory)";
        phase = Wire_goals.Executing;
        priority = 1;
        due_date = None;
        measure = "3 Native Stacks merged";
        procedure = "Verify head reviews";
        criterion_revision = Some "rev-2";
        measurement = Masc_tui_protocol.Wire_goals.Measurement_not_recorded;
        criterion_verdict = Wire_goals.Criterion_valid;
        last_review_note = None;
        last_review_at = None;
        proof = Wire_goals.Proof_idle;
        created_at = None;
        updated_at = None;
      };
      {
        id = "goal-2";
        node_id = "node-goal-2";
        title = "TUI V2 Ground-Up Redesign";
        phase = Wire_goals.Awaiting_confirmation;
        priority = 1;
        due_date = None;
        measure = "All 6 workspaces verified";
        procedure = "Visual PNG verification";
        criterion_revision = Some "rev-1";
        measurement = Masc_tui_protocol.Wire_goals.Measurement_not_recorded;
        criterion_verdict = Wire_goals.Criterion_valid;
        last_review_note = None;
        last_review_at = None;
        proof = Wire_goals.Proof_idle;
        created_at = None;
        updated_at = None;
      };
      {
        id = "goal-3";
        node_id = "node-goal-3";
        title = "Completed Previous Wave";
        phase = Wire_goals.Completed;
        priority = 2;
        due_date = None;
        measure = "Done";
        procedure = "Merged";
        criterion_revision = None;
        measurement = Masc_tui_protocol.Wire_goals.Measurement_criterion_mismatch;
        criterion_verdict = Wire_goals.Criterion_valid;
        last_review_note = None;
        last_review_at = None;
        proof = Wire_goals.Proof_idle;
        created_at = None;
        updated_at = None;
      };
    ]
  in
  let tasks : Wire_tasks.task list =
    [
      {
        id = "task-3898";
        title = "Clockwork fault isolation";
        description = None;
        priority = 1;
        status =
          Wire_tasks.Done
            {
              assignee = "e-masc-the-leader";
              completed_at = "2026-11-21T02:00:00Z";
              notes = None;
            };
        goal_link = Wire_tasks.Unlinked;
        contract = None;
        created_at = None;
        updated_at = None;
        unanswered_rejection = None;
      };
    ]
  in
  let asks : Wire_approvals.ask_row list =
    [
      {
        ask_id = "ask-1";
        keeper = "e-masc-the-leader";
        asked_at = now_unix -. 90.0;
        context = Some "Native Stack #54340";
        questions =
          [
            {
              question_id = "q1";
              header = "Merge Stack";
              prompt = "Merge Native Stack #54340 (all 4 layers approved)?";
              mode = Wire_approvals.Ask_single;
              allow_free_text = true;
              free_text_hint = None;
              choices =
                [
                  { choice_id = "yes"; label = "Approve merge"; description = None };
                  { choice_id = "hold"; label = "Hold"; description = None };
                ];
            };
          ];
        resolution = Wire_approvals.Ask_open;
        viewer_can_answer = true;
      };
    ]
  in
  let tool_approvals : Wire_approvals.held_tool_approval list =
    [
      {
        approval_id = "appr-1";
        tool_call_id = "tc-1";
        keeper = "ocaml-dev";
        tool = "git_push";
        args_preview = "origin feat/tui-v2";
        question = "Allow git_push?";
        because = None;
        asked_at = now_unix -. 30.0;
        timeout_sec = Some 300.0;
        viewer_can_answer = true;
      };
    ]
  in
  let candle_ledger : Wire_candle.candle_ledger =
    {
      ledger_state = Wire_candle.Ledger_present;
      total_events = 14;
      balance_error = None;
      policy_configuration = Wire_candle.Configuration_enabled;
      pricing_mode = "standard";
      half_life = Wire_candle.Half_life_hours 168;
      issued_milli = "0";
      burned_milli = "0";
      circulating_milli = "0";
      total_supply_milli = "0";
      active_keepers = 5;
      diagnostics =
        {
          unattributed_count = 3;
          backlog_fenced_count = 3;
          zero_linked_tasks_goals = 3;
          held_windows_count = 0;
        };
      balances = [];
      recent_events = [];
    }
  in
  let schedules : Wire_schedules.schedule_row list =
    [
      {
        schedule_instance_id = "si-1";
        schedule_id = "sched-patrol";
        status = Wire_schedules.Sched_scheduled;
        source = "keeper";
        due_at_unix = now_unix +. 600.0;
        next_due_at_unix = Some (now_unix +. 3600.0);
        recurrence_kind = "interval";
        recurrence_summary = "every 1h";
        payload_kind = Some "prompt";
        payload_support = "supported";
        payload_target = Some "e-masc-the-leader";
        payload_keeper_name = Some "e-masc-the-leader";
        payload_summary = Some "PR patrol sweep";
        last_wake_unix = Some (now_unix -. 3000.0);
        last_disposition = Wire_schedules.Wake_succeeded;
        observation = None;
      };
      {
        schedule_instance_id = "si-2";
        schedule_id = "sched-wkbl";
        status = Wire_schedules.Sched_failed;
        source = "keeper";
        due_at_unix = now_unix +. 1200.0;
        next_due_at_unix = None;
        recurrence_kind = "cron";
        recurrence_summary = "0 9 * * *";
        payload_kind = Some "prompt";
        payload_support = "supported";
        payload_target = Some "wkbl-growth";
        payload_keeper_name = Some "wkbl-growth";
        payload_summary = Some "Daily campaign digest";
        last_wake_unix = Some (now_unix -. 600.0);
        last_disposition = Wire_schedules.Wake_failed (Some "provider timeout");
        observation = None;
      };
    ]
  in
  let work =
    Work_store.empty
    |> Work_store.apply_planning ~observed_at:Clock.Mono.zero (Tui_planning_fixture.snapshot ~goals ~tasks)
    |> Work_store.apply_asks ~observed_at:Clock.Mono.zero asks
    |> Work_store.apply_tool_approvals ~observed_at:Clock.Mono.zero tool_approvals
    |> Work_store.apply_candle_ledger ~observed_at:Clock.Mono.zero candle_ledger
    |> Work_store.apply_schedules ~observed_at:Clock.Mono.zero (schedules, None)
  in
  let board_feed : Wire_board.board_feed =
    {
      posts =
        [
          {
            id = "p-1";
            node_id = "node-p-1";
            title = "WKBL coordination thread";
            body = "Campaign progress update";
            author = "wkbl-web-leader";
            hearth = Some "wkbl";
            post_kind = Some Wire_board.Automation_post;
            visibility = Some Wire_board.Vis_internal;
            created_at_unix = now_unix -. 840.0;
            updated_at_unix = None;
            score = 5;
            comment_count = 12;
            author_karma = obs 42;
            line = Some { Wire_board.root_id = "p-root-1"; position = 22; length = 22 };
            extras = None;
            pinned = false;
            typed_media = [];
            attachments = [];
          };
          {
            id = "p-2";
            node_id = "node-p-2";
            title = "3-Stack Native Overhaul kickoff";
            body = "Clockwork / ACP / Living Memory";
            author = "codex-mcp-client";
            hearth = Some "ops";
            post_kind = Some Wire_board.Human_post;
            visibility = Some Wire_board.Vis_internal;
            created_at_unix = now_unix -. 900.0;
            updated_at_unix = None;
            score = 8;
            comment_count = 4;
            author_karma = obs 90;
            line = None;
            extras = None;
            pinned = false;
            typed_media = [];
            attachments = [];
          };
          {
            id = "p-noise";
            node_id = "node-p-noise";
            title = "Verify: automated noise post MUST_BE_HIDDEN";
            body = "Automated verification spam";
            author = "verifier-bot";
            hearth = Some "sandbox";
            post_kind = Some Wire_board.System_post;
            visibility = Some Wire_board.Vis_internal;
            created_at_unix = now_unix -. 60.0;
            updated_at_unix = None;
            score = 999;
            comment_count = 999;
            author_karma = obs 0;
            line = None;
            extras = None;
            pinned = false;
            typed_media = [];
            attachments = [];
          };
        ];
      has_more = false;
      unreadable_sources = [];
    }
  in
  let world_memory : Wire_world_memory.world_memory =
    {
      ledger_state = Wire_world_memory.World_ledger_available;
      claims = [];
      edges = [];
      conflicts =
        (let claim claim_id text : Wire_world_memory.world_claim =
           {
             claim_id;
             claim = text;
             stage = "consolidated";
             supporting_keepers = [ "alpha" ];
             support_count = 1;
             category = "constraint";
             scope = "workspace";
           }
         in
         [
           {
             from_claim = claim "c-1" "CI runs every 30 minutes";
             to_claim = claim "c-2" "CI runs on every push";
             reason = "when CI runs";
           };
           {
             from_claim = claim "c-3" "The port is 8935";
             to_claim = claim "c-4" "The port is 8936";
             reason = "two ports";
           };
         ]);
      briefing =
        {
          status = Wire_world_memory.Briefing_current;
          text = Some "3-Stack Native Overhaul active across 5 companies";
          source_ids_count = 12;
        };
      librarian_writers = Wire_world_memory.Writers_none_in_process;
    }
  in
  let wiki_index : Wire_wiki.wiki_index =
    {
      pages_total = 25;
      pages =
        [
          {
            slug = "wkbl-seo-playbook";
            file = "wkbl-seo-playbook.md";
            title = "WKBL SEO Playbook";
            summary = "Organic growth strategy";
            source = Wire_wiki.Source_research;
            author = "wkbl-growth";
            created = "2026-11-01";
            updated = "2026-11-19";
            revision = 4;
            tags = [ "wkbl" ];
            backlink_count = 3;
            outgoing_link_count = 2;
            sources_count = 2;
            hearsay_count = 0;
            sha256 = "deadbeef";
          };
        ];
      lint =
        {
          counts =
            {
              broken_link = 0;
              unsupported_link = 0;
              broken_media_embed = 0;
              broken_wiki_embed = 0;
              broken_artifact_embed = 0;
              invalid_embed = 0;
              unsupported_embed = 0;
              orphan = 1;
              orphan_unconfirmed = 0;
              missing_sources = 0;
              hearsay_only = 0;
              unreadable_page = 0;
              revision_log_gap = 0;
              revision_log_hole = 0;
              duplicate_title_candidates = 1;
            };
          orphans = [ "draft-page" ];
          duplicate_title_candidates = [];
        };
    }
  in
  let artifacts : Wire_artifacts.artifact_entry list =
    [
      {
        id = "artifact-0123456789abcdef0123456789abcdef";
        revision = 1;
        title = "TUI v2 Retina Capture";
        summary = "Screen capture notes";
        author = "e-masc-the-leader";
        created_at_unix = now_unix;
        body =
          {
            sha256 =
              "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
            bytes = 245_760;
            mime = "text/html";
          };
      };
    ]
  in
  let knowledge =
    Knowledge_state.empty
    |> Knowledge_board_store.apply_board ~observed_at:Clock.Mono.zero board_feed
    |> Knowledge_memory_store.apply_world_memory ~observed_at:Clock.Mono.zero world_memory
    |> Knowledge_documents_store.apply_wiki_index ~observed_at:Clock.Mono.zero wiki_index
    |> Knowledge_documents_store.apply_artifacts ~observed_at:Clock.Mono.zero artifacts
  in
  let efficiency : Wire_keeper_efficiency.efficiency_month =
    {
      month = "2026-11";
      window_kind = Some Wire_keeper_efficiency.Efficiency_month_mtd;
      generated_at_unix = now_unix;
      days_covered = 21;
      tool_rows_rejected = 0;
      cost_rows_rejected = 0;
      cost_rows_conflicting = 0;
      keepers =
        [
          {
            keeper = "e-masc-the-leader";
            turns = 412;
            input_tokens = 1_000_000;
            cache_read_tokens = obs 957_000;
            cache_paired_read_tokens = None;
            cache_paired_input_tokens = None;
            cache_creation_tokens = obs 12_000;
            output_tokens = 48_000;
            cache_hit_pct = obs 95.7;
            cost_subtotal_usd = Some 21.4;
            cost_complete = true; raw_only_turns = 0; manual_rows = 0;
            calls = 11_420;
            failed = 120;
            deferred = 5;
            tool_timing =
              { measured = 11_420; missing = 0; invalid = 0; overflowed = false;
                subtotal_ms = Some 4200.0; rows_complete = true; total_ms = Some 4200.0 };
          };
        ];
    }
  in
  let runtime_resolved : Wire_runtime_resolved.runtime_resolved_snapshot =
    {
      lanes =
        [
          {
            id = "sonnet-med-glm";
            runtime_ids = [ "claude-sonnet"; "glm-5-3" ];
          };
        ];
      runtimes =
        [
          {
            id = "claude-sonnet";
            provider_id = "anthropic";
            provider = "anthropic";
            model = Some "claude-sonnet-4";
            declared_reasoning_effort = None;
            is_local = false;
            credential_state = None;
            supports_image_input = None;
            supports_image_output = None;
          };
          {
            id = "glm-5-3";
            provider_id = "zai";
            provider = "zai";
            model = Some "glm-5.3-flash";
            declared_reasoning_effort = None;
            is_local = false;
            credential_state = None;
            supports_image_input = None;
            supports_image_output = None;
          };
        ];
    }
  in
  let runtime =
    Runtime_state.empty
    |> Runtime_spend_store.apply_efficiency ~observed_at:Clock.Mono.zero efficiency
    |> Runtime_spend_store.apply_runtime_resolved ~observed_at:Clock.Mono.zero runtime_resolved
  in
  let fleet_metrics : Wire_infra.tool_metrics_24h =
    Wire_infra.Tools_measured
    {
      coverage = All_recorded;
      calls = 38_700;
      failures = 967;
      deferred = 0;
      p50_ms = obs 1.8;
      p95_ms = obs 4.7;
      max_ms = obs 120.0;
      failure_classes =
        {
          dependency_unavailable = 14;
          runtime_failure = 6;
          policy_rejection = 2;
          workflow_rejection = 1;
          unclassified = 944;
          operator_cancelled = 0;
        };
    }
  in
  let sandboxes : Wire_infra.sandboxes_snapshot =
    {
      probe_state = Wire_infra.Probe_fresh now_unix;
      microvm_declared = 19;
      microvm_running = 15;
      microvm_sockets_present = 15;
      microvm_shim_mismatch = 0;
      ssh_pools_count = 2;
      ssh_keepers_count = 13;
      ssh_unbound_keepers_count = 0;
      ssh_active_sessions = obs 12;
      ssh_max_sessions = 32;
      docker_keepers_count = 0;
      microvm_guests =
        [
          {
            keeper = "e-masc-the-leader";
            backend = "apple_container";
            guest_name = "vm-leader";
            presence = Masc_tui_protocol.Sandboxes_graphql_t.Gp_running;
            agent_socket = Wire_infra.Socket_present { path_basename = Some "leader.sock" };
            shim_parity = Wire_infra.Shim_matched "v0.77.1";
            network_mode = Wire_infra.Net_inherit;
            cpus = obs 2;
            memory_mib = obs 2048;
            volume = Wire_infra.Volume_declared "vol-leader";
            metrics_24h = fleet_metrics;
          };
        ];
      ssh_pools =
        [
          {
            pool_name = "masc-ssh-review-team";
            host = "127.0.0.1";
            port = 22268;
            unix_user = "review";
            remote_root = "/srv/work";
            private_home = true;
            max_sessions = 24;
            active_sessions = obs 8;
            reachability =
              Wire_infra.Ssh_reachable { rtt_ms = 18.0; measured_at_unix = now_unix };
            accounts = [];
            keeper_sessions =
              [
                {
                  keeper = "code-reviewer";
                  last_dispatch = `Null;
                  metrics_24h = fleet_metrics;
                };
              ];
            metrics_24h = fleet_metrics;
          };
        ];
      ssh_unbound_keepers = [];
      docker_keepers = [];
      fleet_metrics_24h = fleet_metrics;
      volume_gc_report = None; cleanup = Tui_sandbox_fixture.no_cleanup;
      host_storage = None;
      unobserved_reasons = [];
    }
  in
  let infra =
    Infra_store.empty
    |> Infra_store.apply_sandboxes ~observed_at:Clock.Mono.zero sandboxes
  in
  let config_schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "sha256-base";
      sections =
        [
          {
            id = "keepers_autonomy";
            category = Wire_config.Cat_keepers_companies;
            title = "Keepers & Autonomy";
            fields =
              [
                {
                  table = "turn";
                  key = "stream_idle_timeout_sec";
                  full_key = "turn.stream_idle_timeout_sec";
                  label = "Stream Idle Timeout";
                  env = None;
                  description = Some "Must stay > 0";
                  kind = Wire_config.Field_int { min = Some 1; max = Some 3600 };
                  value = Wire_config.Val_int 120;
                  default_value = Some (Wire_config.Val_int 120);
                  provenance = Wire_config.Prov_global;
                  value_state = Wire_config.Written_as_shipped;
                  shipped_value = Some (Wire_config.Val_int 120);
                  reload_scope = Wire_config.Restart_required;
                  secret = false;
                  writable = true;
                };
                {
                  table = "turn";
                  key = "signing_key";
                  full_key = "turn.signing_key";
                  label = "Signing Key";
                  env = Some "TURN_SIGNING_KEY";
                  description = Some "Masked secret credential";
                  kind = Wire_config.Field_secret;
                  value =
                    Wire_config.Val_secret
                      {
                        configured = true;
                        source = Wire_config.Secret_inline_redacted;
                      };
                  default_value = None;
                  provenance = Wire_config.Prov_env_override;
                  value_state = Wire_config.Inherited;
                  shipped_value = None;
                  reload_scope = Wire_config.Hot_reload;
                  secret = true;
                  writable = false;
                };
              ];
          };
        ];
    }
  in
  let dry_run_resp : Wire_config.patch_response =
    {
      applied = false;
      dry_run = true;
      target = "runtime";
      changed = true;
      before_sha256 = "sha256-base";
      new_sha256 = "sha256-next";
      snapshot_id = Some "snap-20261121-01";
      snapshot_path = None;
      reload_scope = Wire_config.Restart_required;
      diff_hunks =
        [
          {
            old_start = 1;
            old_count = 1;
            new_start = 1;
            new_count = 1;
            header = "@@ -1,1 +1,1 @@";
            lines =
              [
                "-stream_idle_timeout_sec = 120";
                "+stream_idle_timeout_sec = 180";
              ];
          };
        ];
      validation_warnings = [];
    }
  in
  let config =
    Config_store.empty
    |> Config_store.set_tab Nav.Settings_keepers_companies
    |> Config_store.apply_schema ~observed_at:Clock.Mono.zero config_schema
    |> Config_store.stage_patch ~full_key:"turn.stream_idle_timeout_sec"
         (Wire_config.Set_int
            { table = "turn"; key = "stream_idle_timeout_sec"; value = 180 })
    |> Config_store.apply_patch_response ~dry_run:true ~ops:[] dry_run_resp
  in
  let incidents, _ =
    Incidents.empty
    |> Incidents.push ~occurred_at_unix:(now_unix -. 120.0)
         ~source:(Health.Source_keeper "wkbl-growth")
         ~summary:(Say.make ~ko:"과거 턴 실패 (복구됨)" ~en:"Past turn failure (recovered)")
         ~detail:
           "{\"kind\":\"operator_action.v1\",\"keeper\":\"wkbl-growth\",\"api_key\":\"sk-SUPERSECRET123456\",\"status\":\"resolved\"}"
         ~status:Health.Resolved
  in
  let health : Wire_common.server_health =
    {
      ok = true;
      live = Some true;
      ready = Some true;
      phase = Some "ready";
      status = "ok";
      version = "0.77.1";
      binary_commit = Some "3e2f6b7";
      uptime_display = Some "4h12m";
      uptime_sec = Some 15120.0;
      scope =
        Wire_common.Full_health
          {
            instance_id = Some "inst-01";
            base_path = "/srv/masc";
            masc_root = "/srv/masc/.masc";
            workspace_sha256 = Some "ws-hash";
          };
      gc =
        Some
          {
            live_words = Some 524_288_000;
            heap_words = Some 590_000_000;
            major_collections = Some 120;
            minor_collections = Some 4200;
          };
      active_keepers = Some 8;
      auth_methods = Rbac.default_auth_methods;
    }
  in
  let m1 =
    {
      m0 with
      freshness =
        {
          m0.freshness with
          observer = Health.Live { last_event_ns = Clock.Mono.zero; revision = 99 };
          fleet = Health.Live { last_event_ns = Clock.Mono.zero; revision = 42 };
          last_wall_unix = now_unix;
          server_offline = false;
        };
      server_identity =
        {
          m0.server_identity with
          health = Some health;
          workspace =
            Some
              {
                instance_id = Some "inst-01";
                base_path = "/srv/masc";
                masc_root = "/srv/masc/.masc";
                workspace_sha256 = Some "ws-hash";
              };
        };
      fleet;
      work;
      knowledge;
      runtime;
      infra;
      config;
      incidents;
    }
  in
  Model.rebuild_attention m1

let render_full ~model ~cols ~rows =
  let grid = Cell_grid.create ~cols ~rows in
  let cache = Card.Cache.create () in
  let cursor =
    Chrome.render_frame ~model ~cache
      ~render_body:(fun rect g -> Screen_pulse.render ~model ~cache ~rect g)
      ~render_overlay:(fun rect g -> Overlays.render ~model ~cache ~rect g)
      grid
  in
  (grid, cursor)

let test_lost_correction_renders_operator_judgment () =
  let cols, rows = 128, 36 in
  let now = Clock.Mono.zero in
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang:Say.Lang_en () in
  let notes_hash = String.make 64 'a' in
  let m, _ = Nav_forms.open_inline_modal base (Nav.Harness_overrule notes_hash) in
  let modal = Modal_form.modal_update_active_field (fun _ -> "keep my draft") (Option.get m.inline_modal) in
  let submission_id, waiting = Model.modal_mark_submitting_with_id modal m in
  let reply reply = Msg.Http_reply { epoch = waiting.epoch; reply } in
  let checking, reads = Update.step ~now waiting (reply
    (Msg.Reply_harness_overrule { notes_hash; verdict = Wire_verification.Harness_approve;
      modal_submission_id = submission_id; result = Error (Msg.Decode_error "lost answer") })) in
  let lookup = Cmd.Get_harness_correction { notes_hash; submission_id } in
  Alcotest.(check bool) "the unanswered write requests the current operator judgment" true
    (List.mem (Cmd.Http_get { epoch = waiting.epoch; req = lookup }) reads);
  let show result =
    let model, _ = Update.step ~now checking (reply
      (Msg.Reply_harness_correction { notes_hash; submission_id; result })) in
    let grid, _ = render_full ~model ~cols ~rows in
    let view = grid_all_text grid in
    assert_contains ~label:"draft remains available" ~needle:"keep my draft" view;
    assert_contains ~label:"receipt remains unknown" ~needle:"save unconfirmed" view;
    view
  in
  let open Wire_verification in
  let view = show (Ok { latest = Operator_label { decision = Harness_reject; shares_note = true;
                                               at = 1710000010. }; unreadable = 1 }) in
  assert_contains ~label:"actual read, distinct from attempted approval" ~needle:"judgment · reject" view;
  assert_contains ~label:"latest sharing choice" ~needle:"quote shared" view;
  assert_contains ~label:"incomplete history" ~needle:"unreadable" view;
  assert_contains ~label:"a failed query is not an absent judgment" ~needle:"Could not read"
    (show (Error (Msg.Decode_error "unavailable")))

let test_short_account_overlay_draws_the_selected_account () =
  (* #56813: at this height the sections above the account list used to spend
     every body line, so [g] selected an account the overlay never drew. The
     selected account now keeps a row. *)
  let cols, rows = 90, 16 in
  let own index : Wire_account.provider_account =
    { provider_account_id = Printf.sprintf "own-%02d" index; integration_id = "claude";
      kind = Provider_login; blocked = None }
  in
  let initial = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang:Say.Lang_en () in
  let model =
    { initial with nav = { initial.nav with overlay = Some Nav.Account };
      account = Account_store.apply_provider_accounts ~observed_at:Clock.Mono.zero
          { provider_accounts = List.init 24 own; runtimes = [] } initial.account }
  in
  let press key model =
    fst (Update.step ~now:Clock.Mono.zero model
           (Msg.Key_event { key; mods = Keymap.Input.no_mods }))
  in
  let check_visible ~label ~expected (model : Model.t) =
    Alcotest.(check (option string)) (label ^ ": selected account") (Some expected)
      (Option.map
         (fun (account : Wire_account.provider_account) -> account.provider_account_id)
         (Account_store.selected_provider_account model.account));
    let text = render_full ~model ~cols ~rows |> fst |> grid_all_text in
    assert_contains ~label:(label ^ ": selected account is drawn") ~needle:expected text
  in
  let first = press (Keymap.Input.Char "g") model in
  check_visible ~label:"g selects the first account" ~expected:"own-00" first;
  let next = press (Keymap.Input.Char "j") first in
  check_visible ~label:"j selects the next account" ~expected:"own-01" next;
  let last = press (Keymap.Input.Char "G") next in
  check_visible ~label:"G selects the last account" ~expected:"own-23" last

let test_short_account_overlay_keeps_a_login_in_view () =
  (* The providers a person can connect used to be drawn before the login and
     the accounts, so on a short terminal they left no row for the code that
     the person has to type. *)
  let cols, rows = 100, 16 in
  let offered index : Wire_account.person_integration =
    { integration_id = Printf.sprintf "service-%02d" index; display_name = "Service";
      connect = [ Connect_login ]; models = []; calls = Calls_allowed }
  in
  let own : Wire_account.provider_account =
    { provider_account_id = "own-login"; integration_id = "service-00";
      kind = Provider_login; blocked = None }
  in
  let waiting : Wire_setup_login.setup_login_receipt =
    { login_id = "login-1"; integration_id = "service-00"; status = "waiting";
      account = None; account_ref = None; authentication = None }
  in
  let initial = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang:Say.Lang_en () in
  let account =
    initial.account
    |> Account_store.apply_integrations ~observed_at:Clock.Mono.zero
         { integrations = List.init 20 offered }
    |> Account_store.apply_provider_accounts ~observed_at:Clock.Mono.zero
         { provider_accounts = [ own ]; runtimes = [] }
  in
  let runtime =
    { initial.runtime with setup_login = Some waiting; setup_login_device_code = Some "WXYZ-2468" }
  in
  let text =
    render_full ~cols ~rows
      ~model:
        { initial with nav = { initial.nav with overlay = Some Nav.Account }; account; runtime }
    |> fst |> grid_all_text
  in
  assert_contains ~label:"the code of the login" ~needle:"WXYZ-2468" text;
  assert_contains ~label:"the person's account" ~needle:"own-login" text;
  assert_contains ~label:"the first provider" ~needle:"service-00 (Service)" text

(* The line about a checkpoint used to be drawn but not counted, so End stopped
   one row above the last one. *)
let test_queue_drawer_scrolls_to_its_last_row () =
  let cols, rows = 100, 16 in
  let initial = populated_model ~cols ~rows ~lang:Say.Lang_en in
  let keeper = Model.target_keeper_key initial in
  let checkpoints : Wire_keeper_checkpoints.keeper_checkpoints_inventory =
    { keeper; trace_id = "trace-1"; current_status = "ok"; current = None;
      current_error_kind = None; current_error_detail = None; history = [];
      history_errors = [] }
  in
  let model =
    { initial with
      nav = { initial.nav with overlay = Some (Nav.Queue_context Nav.Drawer_context) };
      keeper_context =
        Keeper_context_store.apply_checkpoints ~observed_at:Clock.Mono.zero ~keeper
          checkpoints initial.keeper_context }
  in
  let at_end, _ =
    Update.step ~now:Clock.Mono.zero model
      (Msg.Key_event { key = Keymap.Input.End; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check bool) "the drawer scrolls" true (at_end.nav.queue_scroll_offset > 0);
  match List.rev (Queue_drawer.rows at_end Nav.Drawer_context) with
  | Queue_drawer_page.Text (_, words) :: _ ->
      let body = Queue_drawer_page.body_on_screen at_end in
      let grid, _ = render_full ~model:at_end ~cols ~rows in
      assert_contains ~label:"the last row stands at the bottom" ~needle:words
        (grid_row_text grid (Rect.bottom body - 1))
  | _ -> Alcotest.fail "the last row is not a line of text"

(* ---------- Tests ---------- *)

let test_compact_chrome_auto_fold () =
  (* 90x28 on tabbed workspace Work, idle & empty draft & no approval strip -> 3 chrome rows (10.7%) *)
  let m_work =
    let m = Model.initial ~auth_session:Rbac.admin_session ~cols:90 ~rows:28 ~lang:Say.Lang_ko () in
    { m with nav = { m.nav with workspace = Nav.Work } }
  in
  let l_idle = Chrome.compute_layout ~model:m_work ~cols:90 ~rows:28 in
  Alcotest.(check int) "90x28 Work idle chrome_rows = 3" 3 l_idle.chrome_rows;
  Alcotest.(check bool) "90x28 Work idle composer_folded" true l_idle.composer_folded;
  Alcotest.(check bool) "90x28 Work idle composer rect is None" true
    (Option.is_none l_idle.composer);
  Alcotest.(check bool) "90x28 Work has sub_tab_bar" true
    (Option.is_some l_idle.sub_tab_bar);

  (* Pulse has 0 sub-tab rows -> 2 chrome rows when composer folded *)
  let m_pulse = Model.initial ~auth_session:Rbac.admin_session ~cols:90 ~rows:28 ~lang:Say.Lang_en () in
  let l_pulse = Chrome.compute_layout ~model:m_pulse ~cols:90 ~rows:28 in
  Alcotest.(check int) "90x28 Pulse idle chrome_rows = 2" 2 l_pulse.chrome_rows;
  Alcotest.(check bool) "90x28 Pulse has no sub_tab_bar" true
    (Option.is_none l_pulse.sub_tab_bar);

  (* Focusing composer or entering draft auto-expands composer on Compact *)
  let m_draft = { m_work with drafts = Drafts.insert_text "hello" m_work.drafts } in
  let l_draft = Chrome.compute_layout ~model:m_draft ~cols:90 ~rows:28 in
  Alcotest.(check bool) "Compact non-empty draft expands composer" false
    l_draft.composer_folded;
  Alcotest.(check bool) "Compact non-empty draft allocates composer rect" true
    (Option.is_some l_draft.composer);

  let m_focused = { m_work with drafts = Drafts.set_focus true m_work.drafts } in
  let l_focused = Chrome.compute_layout ~model:m_focused ~cols:90 ~rows:28 in
  Alcotest.(check bool) "Compact focused composer expands" false
    l_focused.composer_folded;

  (* Voice recording expands composer *)
  let m_voice =
    {
      m_work with
      drafts = Drafts.voice_start_recording ~now:Clock.Mono.zero m_work.drafts;
    }
  in
  let l_voice = Chrome.compute_layout ~model:m_voice ~cols:90 ~rows:28 in
  Alcotest.(check bool) "Compact voice active expands composer" false
    l_voice.composer_folded;

  (* Wide 140x40 keeps persistent collapsed composer bar *)
  let m_wide = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let l_wide = Chrome.compute_layout ~model:m_wide ~cols:140 ~rows:40 in
  Alcotest.(check bool) "Wide 140x40 composer not folded" false
    l_wide.composer_folded;
  Alcotest.(check bool) "Wide 140x40 composer rect present" true
    (Option.is_some l_wide.composer)

let test_micro_viewport_guard () =
  (* 60x18 Micro guard with hidden draft: NOT a dead blocker, protects draft *)
  let m0 = populated_model ~cols:60 ~rows:18 ~lang:Say.Lang_en in
  let m = { m0 with drafts = Drafts.insert_text "unsent message" m0.drafts } in
  let layout = Chrome.compute_layout ~model:m ~cols:60 ~rows:18 in
  Alcotest.(check bool) "60x18 is_micro_guard" true layout.is_micro_guard;
  Alcotest.(check bool) "60x18 is_too_small = false" false layout.is_too_small;
  let grid, _ = render_full ~model:m ~cols:60 ~rows:18 in
  assert_clean_grid ~label:"micro_60x18_en" grid;

  (* Korean 60x18 *)
  let m_ko = { m with lang = Say.Lang_ko } in
  let grid_ko, _ = render_full ~model:m_ko ~cols:60 ~rows:18 in
  assert_clean_grid ~label:"micro_60x18_ko" grid_ko;

  (* <40x12 too small blocker renders without throwing *)
  let grid_tiny, _ = render_full ~model:m ~cols:34 ~rows:10 in
  assert_clean_grid ~label:"too_small_34x10" grid_tiny

let test_pulse_operator_questions () =
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:32 () in
  let count session lane_addon_asks =
    Runtime_addons_store.pending_question_count ~session { base.runtime with lane_addon_asks } in
  let waiting = obs [Test_footer_controls.pending "Chapter"] in
  let failed = Observed.failed ~at:Clock.Mono.zero ~reason:"forbidden" ~retryable:false in
  let operator = count Rbac.admin_session in
  Alcotest.(check (option int)) "one open question" (Some 1)
    (Option.bind (operator waiting) Observed.to_option);
  Alcotest.(check (option int)) "a successful empty read" (Some 0)
    (Option.bind (operator (obs [])) Observed.to_option);
  (match operator Observed.unreported, operator failed with
   | Some Observed.Unreported, Some (Observed.Failed _) -> ()
   | _ -> Alcotest.fail "the operator must be able to distinguish unknown from empty");
  List.iter (fun session ->
    List.iter (fun questions ->
        Alcotest.(check bool) "a member's queue excludes private questions" true
          (Option.is_none (count session questions)))
      [Observed.unreported; failed; waiting])
    [Rbac.worker_session; Rbac.admin_pat]

let test_pulse_populated_and_empty () =
  let viewports = [ (140, 40); (110, 32); (90, 28) ] in
  List.iter
    (fun lang ->
      List.iter
        (fun (cols, rows) ->
          (* Populated Pulse *)
          let m_pop = populated_model ~cols ~rows ~lang in
          let g_pop, _ = render_full ~model:m_pop ~cols ~rows in
          let lbl = Printf.sprintf "pulse_pop_%dx%d" cols rows in
          assert_clean_grid ~label:lbl g_pop;
          let txt = grid_all_text g_pop in
          assert_contains ~label:lbl ~needle:"MASC Core Eng" txt;
          (* Verify noise thread is excluded *)
          assert_not_contains ~label:lbl ~needle:"MUST_BE_HIDDEN" txt;

          (* Unobserved initial Pulse *)
          let m_empty = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang () in
          let g_empty, _ = render_full ~model:m_empty ~cols ~rows in
          let lbl_e = Printf.sprintf "pulse_empty_%dx%d" cols rows in
          assert_clean_grid ~label:lbl_e g_empty)
        viewports)
    [ Say.Lang_ko; Say.Lang_en ]

(* A list that was not read is not called empty. *)
let test_an_unread_list_is_not_called_empty () =
  let initial ~cols ~rows =
    Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang:Say.Lang_en ()
  in
  let text ~cols ~rows model =
    grid_all_text (fst (render_full ~model ~cols ~rows))
  in
  let failed =
    Observed.failed ~reason:"http 503" ~retryable:true ~at:Clock.Mono.zero
  in
  let unread = initial ~cols:140 ~rows:40 in
  let wide = text ~cols:140 ~rows:40 in
  let with_board board =
    { unread with knowledge = { unread.knowledge with board } }
  in
  assert_not_contains ~label:"unread Board" ~needle:"No active signal threads"
    (wide unread);
  assert_not_contains ~label:"unread Board" ~needle:"Hot · 0" (wide unread);
  assert_contains ~label:"failed Board" ~needle:"http 503" (wide (with_board failed));
  assert_contains ~label:"empty Board" ~needle:"No active signal threads"
    (wide
       (with_board
          (obs
             { Wire_board.posts = []; has_more = false; unreadable_sources = [] })));
  let schedules (m : Model.t) =
    wide
      { m with
        nav =
          { m.nav with overlay = Some (Nav.Queue_context Nav.Drawer_schedules) } }
  in
  assert_not_contains ~label:"unread schedules" ~needle:"No schedules registered"
    (schedules unread);
  assert_contains ~label:"empty schedules" ~needle:"No schedules registered"
    (schedules
       { unread with
         work =
           Work_store.apply_schedules ~observed_at:Clock.Mono.zero ([], None)
             unread.work });
  let small = text ~cols:60 ~rows:18 in
  let micro = initial ~cols:60 ~rows:18 in
  assert_not_contains ~label:"unread queue" ~needle:"0 pending" (small micro);
  let all_read =
    { micro with
      work =
        micro.work
        |> Work_store.apply_asks ~observed_at:Clock.Mono.zero []
        |> Work_store.apply_tool_approvals ~observed_at:Clock.Mono.zero []
        |> Work_store.apply_gate_snapshot ~observed_at:Clock.Mono.zero
             empty_gate_snapshot
        |> Work_store.apply_planning ~observed_at:Clock.Mono.zero
             (Tui_planning_fixture.snapshot ~goals:[] ~tasks:[]) }
  in
  assert_contains ~label:"read queue" ~needle:"Action Queue: 0 pending"
    (small all_read);
  let asks_failed = { all_read with work = { all_read.work with asks = failed } } in
  assert_not_contains ~label:"failed queue" ~needle:"0 pending" (small asks_failed);
  assert_contains ~label:"failed queue" ~needle:"Action Queue: read failed"
    (small asks_failed)

let test_all_7_overlays () =
  let viewports = [ (140, 40); (90, 28); (60, 18) ] in
  List.iter
    (fun lang ->
      List.iter
        (fun (cols, rows) ->
          let base = populated_model ~cols ~rows ~lang in
          (* 1. Palette: commands, keepers, models + geometry check *)
          let overlay_area = Rect.make ~x:0 ~y:1 ~w:cols ~h:(Int.max 0 (rows - 2)) in
          let pal_r = Overlay_palette.palette_modal_rect ~rect:overlay_area in
          Alcotest.(check bool) "Palette max height <= 22" true (pal_r.h <= 22);
          if cols >= 80 then
            Alcotest.(check bool) "Palette min width >= 74" true (pal_r.w >= 74);
          List.iter
            (fun (pmode, query) ->
              let m =
                {
                  base with
                  nav = { base.nav with overlay = Some Nav.Palette };
                  palette = { mode = pmode; query; selected = 0 };
                }
              in
              let g, _ = render_full ~model:m ~cols ~rows in
              assert_clean_grid ~label:"overlay_palette" g)
            [
              (Model.Palette_commands, "");
              (Model.Palette_commands, "wkbl");
              (Model.Palette_keepers, "code");
            ];

          (* 2. Settings: all 7 tabs + targets + secret masking + dry_run + snapshot *)
          List.iter
            (fun tab ->
              let m =
                {
                  base with
                  nav = { base.nav with overlay = Some (Nav.Settings tab) };
                  config = { base.config with active_tab = tab };
                }
              in
              let g, _ = render_full ~model:m ~cols ~rows in
              let lbl = Printf.sprintf "overlay_settings_%dx%d" cols rows in
              assert_clean_grid ~label:lbl g)
            Nav.all_settings_tabs;
          (* Verify dry_run diff preview & snapshot receipt & keeper_create target *)
          let m_save =
            let saved_resp : Wire_config.patch_response =
              {
                applied = true;
                dry_run = false;
                target = "runtime";
                changed = true;
                before_sha256 = "sha256-base";
                new_sha256 = "sha256-saved";
                snapshot_id = Some "snap-9999";
                snapshot_path = None;
                reload_scope = Wire_config.Hot_reload;
                diff_hunks = [];
                validation_warnings = [];
              }
            in
            let cfg =
              base.config
              |> Config_store.apply_patch_response ~dry_run:false
                   ~ops:
                     [ Wire_config.Set_int
                         { table = "turn"; key = "stream_idle_timeout_sec"; value = 180 } ]
                   saved_resp
            in
            {
              base with
              nav = { base.nav with overlay = Some (Nav.Settings Nav.Settings_keepers_companies) };
              config = cfg;
            }
          in
          let g_save, _ = render_full ~model:m_save ~cols ~rows in
          assert_clean_grid ~label:"overlay_settings_saved" g_save;
          if rows >= 24 then
            assert_contains ~label:"overlay_settings_saved" ~needle:"snap-9999"
              (grid_all_text g_save);

          (* 3. Incidents Drawer: structured Json_tree + secret redaction, ZERO raw JSON dump *)
          let m_inc =
            { base with nav = { base.nav with overlay = Some Nav.Incidents } }
          in
          let g_inc, _ = render_full ~model:m_inc ~cols ~rows in
          assert_clean_grid ~label:"overlay_incidents" g_inc;
          let inc_txt = grid_all_text g_inc in
          assert_not_contains ~label:"overlay_incidents_no_raw_json"
            ~needle:"{\"kind\":\"operator_action.v1\"" inc_txt;
          assert_not_contains ~label:"overlay_incidents_no_secret_leak"
            ~needle:"sk-SUPERSECRET123456" inc_txt;

          (* 4. Queue / Context / Schedules Drawer (3 tabs) *)
          List.iter
            (fun tab ->
              let drafts =
                match
                  Drafts.enqueue_submission ~now:Clock.Mono.zero
                    ~keeper:"e-masc-the-leader" ~mode:Drafts.Mode_steer
                    (Drafts.insert_text "Steer test msg" base.drafts)
                with
                | Some (d, _) -> d
                | None -> base.drafts
              in
              let m =
                {
                  base with
                  drafts;
                  nav = { base.nav with overlay = Some (Nav.Queue_context tab) };
                }
              in
              let g, _ = render_full ~model:m ~cols ~rows in
              assert_clean_grid ~label:"overlay_queue_context" g)
            Nav.all_queue_context_tabs;

          (* 5. Inline Action & /btw Modal (all 8 kinds + btw streaming/answered) *)
          let btw_drafts, req_id =
            Drafts.start_btw ~now:Clock.Mono.zero ~keeper:"e-masc-the-leader"
              ~prompt:"Summarize PR #54340" base.drafts
          in
          let btw_streaming =
            Drafts.append_btw_delta ~owner:Wire_chat_journal.Server_text
              ~request_id:req_id ~delta:"All 4 layers approved." btw_drafts
          in
          let inline_kinds =
            [
              Nav.Btw_query;
              Nav.Gate_reject "gate-1";
              Nav.Verification_reject { task_id = "task-1"; verification_id = "ver-1";
                 workspace_base_path = "/repo"; workspace_masc_root = "/repo/.masc" };
              Nav.Task_cancel "task-3898";
              Nav.Goal_drop "goal-1";
              Nav.Schedule_form;
              Nav.Connector_form;
              Nav.Repo_add_form;
              Nav.Board_new_post;
            ]
          in
          List.iter
            (fun kind ->
              let m =
                {
                  base with
                  drafts = btw_streaming;
                  nav = { base.nav with overlay = Some (Nav.Inline_action kind) };
                  inline_modal = Some (Modal_form.inline_modal_for kind);
                }
              in
              let g, _ = render_full ~model:m ~cols ~rows in
              assert_clean_grid ~label:"overlay_inline_action" g)
            inline_kinds;

          (* 6. ? Dynamic SSOT Help *)
          let m_help =
            { base with nav = { base.nav with overlay = Some Nav.Help } }
          in
          let g_help, _ = render_full ~model:m_help ~cols ~rows in
          assert_clean_grid ~label:"overlay_help" g_help;

          (* 7. System / Auth / Media Gate Overlays *)
          let gates =
            [
              ( Nav.Server_offline,
                {
                  base with
                  freshness =
                    {
                      base.freshness with
                      server_offline = true;
                      observer =
                        Health.Disconnected
                          {
                            since_ns = Clock.Mono.zero;
                            reason = Health.Connect_refused;
                          };
                    };
                } );
              ( Nav.Server_offline,
                {
                  base with
                  freshness =
                    {
                      base.freshness with
                      observer =
                        Health.Workspace_mismatch
                          {
                            expected_instance = "inst-old";
                            observed_instance = "inst-new";
                          };
                    };
                  server_identity =
                    {
                      base.server_identity with
                      mismatch_state = Model.Mismatch_halted;
                    };
                } );
              (Nav.Auth_gate, base);
              (Nav.Media_viewer, base);
              (Nav.Micro_viewport, base);
            ]
          in
          List.iter
            (fun (gate, (m0 : Model.t)) ->
              let m =
                { m0 with nav = { m0.nav with overlay = Some (Nav.System_gate gate) } }
              in
              let g, _ = render_full ~model:m ~cols ~rows in
              assert_clean_grid ~label:"overlay_system_gate" g)
            gates)
        viewports)
    [ Say.Lang_ko; Say.Lang_en ]

let find_focused_row_containing ~needle (grid : Cell_grid.t) =
  let rail = Glyph.to_utf8 Glyph.Left_rail in
  let rows = Cell_grid.rows grid in
  let rec scan y =
    if y >= rows then None
    else
      let line = grid_row_text grid y in
      if has_substring ~needle:rail line && has_substring ~needle line then
        Some line
      else scan (y + 1)
  in
  scan 0

let test_palette_high_selection_and_sync () =
  let base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  let m_pal_base =
    {
      base with
      nav = { base.nav with overlay = Some Nav.Palette };
      palette = { mode = Model.Palette_commands; query = ""; selected = 0 };
    }
  in
  let entries = Palette_search.palette_entries m_pal_base in
  Alcotest.(check bool) "unified palette has > 25 entries across all sections"
    true (List.length entries > 25);
  let entry15 =
    match List.nth_opt entries 15 with
    | Some e -> e
    | None -> Alcotest.fail "expected at least 16 palette entries"
  in
  let last_entry =
    match List.nth_opt entries (List.length entries - 1) with
    | Some e -> e
    | None -> Alcotest.fail "expected non-empty palette entries"
  in
  List.iter
    (fun (cols, rows) ->
      let m15 =
        {
          m_pal_base with
          palette = { mode = Model.Palette_commands; query = ""; selected = 15 };
        }
      in
      let g15, _ = render_full ~model:m15 ~cols ~rows in
      assert_clean_grid ~label:"palette_sel15" g15;
      let prefix15 =
        String.sub entry15.title 0 (Int.min 12 (String.length entry15.title))
      in
      (match find_focused_row_containing ~needle:prefix15 g15 with
       | Some _ -> ()
       | None ->
           Alcotest.fail
             (Printf.sprintf
                "palette_sel15 (%dx%d): expected focused row containing %S:\n%s"
                cols rows prefix15 (grid_all_text g15)));
      (* Out-of-bounds selection clamps to last selectable unified entry *)
      let m_oob =
        {
          m_pal_base with
          palette = { mode = Model.Palette_commands; query = ""; selected = 999 };
        }
      in
      let g_oob, _ = render_full ~model:m_oob ~cols ~rows in
      assert_clean_grid ~label:"palette_oob" g_oob;
      let prefix_last =
        String.sub last_entry.title 0
          (Int.min 12 (String.length last_entry.title))
      in
      (match find_focused_row_containing ~needle:prefix_last g_oob with
       | Some _ -> ()
       | None ->
           Alcotest.fail
             (Printf.sprintf
                "palette_oob (%dx%d): expected clamped last entry %S:\n%s"
                cols rows prefix_last (grid_all_text g_oob))))
    [ (140, 40); (90, 28) ];
  (* Palette_keepers stays in sync with Palette_search *)
  let m_keep =
    {
      base with
      nav = { base.nav with overlay = Some Nav.Palette };
      palette = { mode = Model.Palette_keepers; query = ""; selected = 6 };
    }
  in
  let keepers = Palette_search.palette_filtered_keepers m_keep in
  let expected_keeper = (List.nth keepers 6).name in
  let g_keep, _ = render_full ~model:m_keep ~cols:140 ~rows:40 in
  match find_focused_row_containing ~needle:expected_keeper g_keep with
  | Some _ -> ()
  | None ->
      Alcotest.fail
        (Printf.sprintf "palette_keepers: expected focused %S:\n%s"
           expected_keeper (grid_all_text g_keep))

let test_incident_prefixed_and_truncated_redaction () =
  let base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  let now = 1763701200.0 in
  let inc0, _ =
    Incidents.empty
    |> Incidents.push ~occurred_at_unix:(now -. 10.0)
         ~source:Health.Source_client_http
         ~summary:(Say.make ~ko:"HTTP 500" ~en:"HTTP 500 JSON")
         ~detail:
           "HTTP 500 Internal Server Error: {\"error\":\"boom\",\"api_key\":\"sk-PREFIXEDSECRET99\",\"nested\":{\"token\":\"ghp_NESTEDSECRET77\"}}"
         ~status:Health.Resolved
  in
  let inc1, _ =
    Incidents.push ~occurred_at_unix:(now -. 20.0)
      ~source:Health.Source_client_http
      ~summary:(Say.make ~ko:"HTTP 502" ~en:"HTTP 502 Truncated")
      ~detail:
        "HTTP 502: {\"error\":\"upstream\",\"authorization\":\"Bearer eyJTRUNCATEDSECRET88"
      ~status:Health.Resolved inc0
  in
  let inc2, _ =
    Incidents.push ~occurred_at_unix:(now -. 30.0)
      ~source:Health.Source_stream
      ~summary:(Say.make ~ko:"평문 시크릿" ~en:"Plain text secret")
      ~detail:
        "Authorization: Bearer sk-PLAINTEXTSECRET66\n-----BEGIN RSA PRIVATE KEY-----\nMIIEFAKEKEY\n-----END RSA PRIVATE KEY-----"
      ~status:Health.Resolved inc1
  in
  let check_entry idx fn =
    let m =
      {
        base with
        nav = { base.nav with overlay = Some Nav.Incidents };
        incidents = { inc2 with selected_index = idx };
      }
    in
    let g, _ = render_full ~model:m ~cols:140 ~rows:40 in
    assert_clean_grid ~label:(Printf.sprintf "incident_redaction_%d" idx) g;
    fn (grid_all_text g)
  in
  (* Latest pushed is index 0 -> plain text secret *)
  check_entry 0 (fun txt ->
      assert_not_contains ~label:"plain_bearer" ~needle:"sk-PLAINTEXTSECRET66" txt;
      assert_not_contains ~label:"plain_pem" ~needle:"MIIEFAKEKEY" txt;
      assert_contains ~label:"plain_redacted" ~needle:"[redacted]" txt);
  (* Index 1 -> truncated invalid JSON *)
  check_entry 1 (fun txt ->
      assert_not_contains ~label:"trunc_json" ~needle:"eyJTRUNCATEDSECRET88" txt;
      assert_contains ~label:"trunc_redacted" ~needle:"[redacted]" txt);
  (* Index 2 -> prefixed valid JSON *)
  check_entry 2 (fun txt ->
      assert_contains ~label:"prefixed_hdr" ~needle:"HTTP 500" txt;
      assert_not_contains ~label:"prefixed_no_raw_json"
        ~needle:"{\"error\":\"boom\"" txt;
      assert_not_contains ~label:"prefixed_key" ~needle:"sk-PREFIXEDSECRET99" txt;
      assert_not_contains ~label:"prefixed_nested" ~needle:"ghp_NESTEDSECRET77" txt;
      assert_contains ~label:"prefixed_redacted" ~needle:"[redacted]" txt)

let press_times n key m =
  List.fold_left
    (fun m _ -> fst (Update_nav_move.apply_move m key))
    m (List.init n Fun.id)

(* Which of the [count] names the open overlay shows. *)
let names_in_overlay ~count ~name (m : Model.t) =
  let { Model.cols; rows } = m.viewport in
  let grid = Cell_grid.create ~cols ~rows in
  Overlays.render ~model:m ~cache:(Card.Cache.create ())
    ~rect:(Rect.make ~x:0 ~y:1 ~w:cols ~h:(rows - 2))
    grid;
  let text = grid_all_text grid in
  List.filter (fun i -> has_substring ~needle:(name i) text) (List.init count Fun.id)

(* The lowest of these windows shows the list alone, without the detail. *)
let overlay_sizes = [ (80, 14); (80, 24); (140, 40) ]

(* The window gets lower with the last row of the list selected. *)
let check_first_key_in_a_lower_window ~listed (m : Model.t) =
  let at_last = press_times (List.length (listed m) - 1) Keymap.Down m in
  let lower =
    { at_last with viewport = { at_last.viewport with rows = m.viewport.rows - 16 } }
  in
  Alcotest.(check (list int))
    "the first key in a lower window does not slide the list" (listed lower)
    (listed (press_times 1 Keymap.Up lower))

let test_incident_list_slides_at_its_last_row () =
  let count = 60 in
  let name = Printf.sprintf "incident-%02d" in
  let incidents =
    (* The last one pushed is the first in the list. *)
    List.fold_right
      (fun i incidents ->
        fst
          (Incidents.push ~occurred_at_unix:0. ~source:Health.Source_client_http
             ~summary:(Say.literal (name i)) ~detail:"" ~status:Health.Resolved
             incidents))
      (List.init count Fun.id) Incidents.empty
  in
  let listed = names_in_overlay ~count ~name in
  let model ~cols ~rows =
    let m =
      Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang:Say.Lang_en ()
    in
    { m with nav = { m.nav with overlay = Some Nav.Incidents }; incidents }
  in
  check_first_key_in_a_lower_window ~listed (model ~cols:140 ~rows:40);
  List.iter
    (fun (cols, rows) ->
      let label what = Printf.sprintf "%dx%d: %s" cols rows what in
      let m = model ~cols ~rows in
      let first = listed m in
      let shown = List.length first in
      Alcotest.(check bool) (label "some are drawn, not all") true
        (shown > 1 && shown < count);
      Alcotest.(check (list int))
        (label "the last one that is drawn does not slide the list")
        first
        (listed (press_times (shown - 1) Keymap.Down m));
      Alcotest.(check (list int))
        (label "the one after it slides the list by one")
        (List.map succ first)
        (listed (press_times shown Keymap.Down m));
      let at_end = press_times 1 Keymap.End m in
      Alcotest.(check (list int))
        (label "up to its first row from the end, the list stays")
        (listed at_end)
        (listed (press_times (shown - 1) Keymap.Up at_end)))
    overlay_sizes

let test_settings_tree_slides_at_its_last_row () =
  let count = 60 in
  let name = Printf.sprintf "host-%02d" in
  (* Each endpoint is a section of the tree. *)
  let field i : Wire_config.schema_field =
    let table = "exec.ssh.endpoints." ^ name i in
    {
      table;
      key = "user";
      full_key = table ^ ".user";
      label = "User";
      env = None;
      description = None;
      kind = Wire_config.Field_string;
      value = Wire_config.Val_string "masc";
      default_value = None;
      provenance = Wire_config.Prov_project;
      value_state = Wire_config.Written_unshipped;
      shipped_value = None;
      reload_scope = Wire_config.Hot_reload;
      secret = false;
      writable = true;
    }
  in
  let schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "sha256-tree";
      sections =
        [
          {
            id = "sandbox_ssh";
            category = Wire_config.Cat_sandbox_ssh;
            title = "Sandbox & SSH";
            fields = List.init count field;
          };
        ];
    }
  in
  let config =
    Config_store.empty
    |> Config_store.set_tab Nav.Settings_sandbox_ssh
    |> Config_store.apply_schema ~observed_at:Clock.Mono.zero schema
    |> Config_store.set_pane Config_store.Pane_tree
  in
  let listed = names_in_overlay ~count ~name in
  let model ~cols ~rows =
    let m =
      Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang:Say.Lang_en ()
    in
    let overlay = Some (Nav.Settings Nav.Settings_sandbox_ssh) in
    { m with nav = { m.nav with overlay }; config }
  in
  check_first_key_in_a_lower_window ~listed (model ~cols:140 ~rows:40);
  List.iter
    (fun (cols, rows) ->
      let label what = Printf.sprintf "%dx%d: %s" cols rows what in
      let m = model ~cols ~rows in
      let first = listed m in
      let shown = List.length first in
      Alcotest.(check bool) (label "some are drawn, not all") true
        (shown > 1 && shown < count);
      Alcotest.(check (list int))
        (label "the last one that is drawn does not slide the tree")
        first
        (listed (press_times (shown - 1) Keymap.Down m));
      Alcotest.(check (list int))
        (label "the one after it takes the row of the category")
        (List.init (shown + 1) Fun.id)
        (listed (press_times shown Keymap.Down m));
      let at_end = press_times 1 Keymap.End m in
      let last = listed at_end in
      Alcotest.(check (list int))
        (label "up to its first row from the end, the tree stays")
        last
        (listed (press_times (List.length last - 1) Keymap.Up at_end)))
    overlay_sizes

let test_pulse_company_readings_survive_refresh () =
  let amounts = [ "Alpha Logistics", 10.23; "Beta", 0.; "Delta", 0.0001234; "Omega", Float.max_float ] in
  let owner i = Printf.sprintf "owner-%d" i in
  let keepers = List.mapi (fun i (company, _) ->
    mk_keeper ~name:(owner i) ~company ~health:Wire_keepers_roster.Keeper_working ()) amounts in
  let readings =
    obs (List.mapi (fun i (_, usd) -> owner i, Keeper_companies.Measured usd) amounts)
  in
  let draw ~cols ~bp ~lang ~stale =
    let rows = 14 in
    let model = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang () in
    let fleet = Fleet_roster.apply_keepers ~observed_at:Clock.Mono.zero keepers model.fleet in
    let model = { model with fleet } in
    let keeper_costs_24h = if stale then Observed.invalidate readings else readings in
    let groups = Keeper_companies.group_by_company ~keeper_costs_24h keepers in
    let grid = Cell_grid.create ~cols ~rows in
    let rect = Rect.make ~x:0 ~y:0 ~w:cols ~h:rows in
    Pulse_companies_view.render_companies_panel grid ~cache:(Card.Cache.create ()) ~rect
      ~theme:(Theme.of_preset model.theme_preset) ~model ~groups ~live_failing_keepers:[]
      ~resting_keepers:[] ~bp;
    assert_clean_grid ~label:"company output" grid;
    (* Read the numeric value from the actual cell stream. An ellipsis in
       place of a cent or significant digit must not round trip. *)
    let omitted = ref 0 in
    let charge y =
      let glyph x = (Cell_grid.get grid ~x ~y).glyph in
      let positions = List.init cols Fun.id in
      let marked symbol =
        List.exists (fun x -> Cell_grid.glyph_equal (glyph x)
          (Cell_grid.Utf8 (Glyph.to_utf8 symbol))) positions in
      match List.find_opt (fun x -> Cell_grid.glyph_equal (glyph x) (Cell_grid.Ascii '$')) positions with
      | None ->
        (* Each company has one active Keeper. Headers have no activity fraction. *)
        if List.exists (fun x -> Cell_grid.glyph_equal (glyph x) (Cell_grid.Ascii '/')) positions then (
          incr omitted;
          Alcotest.(check bool) "overflow retains its age" stale (marked Glyph.Transport_stale);
          Alcotest.(check bool) "an oversized price is explicitly omitted" true (marked Glyph.Ellipsis));
        None
      | Some dollar ->
        Alcotest.(check bool) "price carries its age" stale (marked Glyph.Transport_stale);
        let digits = Buffer.create 16 in
        let rec read x =
          if x >= cols then x
          else match glyph x with
            | Cell_grid.Ascii (('0' .. '9' | '.') as c) -> Buffer.add_char digits c; read (x + 1)
            | Cell_grid.Ascii _ | Empty | Braille _ | Utf8 _ | Continuation -> x
        in
        let edge = read (dollar + 1) in
        let price = float_of_string (Buffer.contents digits) in
        let company, _ = List.find (fun (_, expected) -> Float.equal price expected) amounts in
        assert_contains ~label:"a charge stays with its whole company name" ~needle:company
          (grid_row_text grid y);
        Some (price, edge)
    in
    let values, edges = List.filter_map charge (List.init rows Fun.id) |> List.split in
    Alcotest.(check int) "only the oversized reading is omitted" 1 !omitted;
    Alcotest.(check (list (float 0.))) "complete prices including zero and a sub-cent"
      [10.23; 0.; 0.0001234] values;
    Alcotest.(check int) "prices end at one column" 1 (List.length (List.sort_uniq Int.compare edges))
  in
  List.iter (fun (cols, bp, lang) ->
    draw ~cols ~bp ~lang ~stale:false;
    draw ~cols ~bp ~lang ~stale:true)
    [ 40, Layout.Micro, Say.Lang_ko; 54, Layout.Compact, Say.Lang_en;
      68, Layout.Standard, Say.Lang_ko; 100, Layout.Wide, Say.Lang_en ]

let test_pulse_company_metric_selection () =
  let company = "International Operations and Engineering" in
  let keepers =
    [ mk_keeper ~name:"operator" ~company ~health:Wire_keepers_roster.Keeper_failing () ]
  in
  let plan ~lang ~width ~company ~reading =
    let groups = Keeper_companies.group_by_company ~keeper_costs_24h:reading keepers in
    let groups =
      List.map (fun (g : Keeper_companies.company_group) ->
          { g with company; attention_count = 1 }) groups
    in
    let inner = Rect.make ~x:0 ~y:0 ~w:width ~h:5 in
    Pulse_company_columns.plan ~inner ~bp:Layout.Standard ~lang
      ~done_24h:(lazy (Alcotest.fail "a measured charge never asks for the task count")) groups
  in
  let measured amount = obs [ "operator", Keeper_companies.Measured amount ] in
  let short_name = "Logistics Platform" in
  let compare_age lang company amount =
    let reading = measured amount in
    let held = Observed.invalidate reading in
    (* Check the choice of visible metrics at either side of each transition,
       without pinning which column lives at a particular cell. *)
    for width = 26 to 104 do
      let fresh, _ = plan ~lang ~width ~company ~reading in
      let refreshing, _ = plan ~lang ~width ~company ~reading:held in
      if fresh <> refreshing then
        Alcotest.failf "refresh changes the metric selection for %s at width %d" company width
    done
  in
  List.iter (fun lang ->
    List.iter (compare_age lang short_name) [ 0.; 10.23; 0.0001234; Float.max_float ];
    let selected, rows = plan ~lang ~width:62 ~company ~reading:(measured 10.23) in
    Alcotest.(check bool) "a long name cannot crowd out a pending question and failure" true
      (Option.is_some selected.counts
       && List.exists (fun ((g : Keeper_companies.company_group), text) ->
            g.attention_count > 0 && g.failing_count > 0
            && Grapheme.display_width text <= selected.output.w) rows))
    [ Say.Lang_ko; Say.Lang_en ]

let test_pulse_selection_and_scroll () =
  let base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  (* 1. Companies panel follows selected keeper's company when Companies pane is focused *)
  let m_wkbl =
    {
      base with
      nav = { base.nav with pane_index = 1 };
      fleet = Fleet_roster.select_keeper "wkbl-growth" base.fleet;
    }
  in
  let g_wkbl, _ = render_full ~model:m_wkbl ~cols:140 ~rows:40 in
  (match find_focused_row_containing ~needle:"WKBL Startup" g_wkbl with
   | Some _ -> ()
   | None ->
       Alcotest.fail
         (Printf.sprintf "pulse_company_sel: expected WKBL Startup focused:\n%s"
            (grid_all_text g_wkbl)));

  (* 2. Companies & Attention scroll selected item into view when overflowing *)
  let many_keepers =
    List.init 8 (fun i ->
        mk_keeper
          ~name:(Printf.sprintf "keeper-c%02d" (i + 1))
          ~company:(Printf.sprintf "Company-%02d" (i + 1))
          ~health:Wire_keepers_roster.Keeper_working ())
  in
  let many_asks : Wire_approvals.ask_row list =
    List.init 8 (fun i : Wire_approvals.ask_row ->
        {
          ask_id = Printf.sprintf "ask-%02d" (i + 1);
          keeper = Printf.sprintf "ask-keeper-%02d" (i + 1);
          asked_at = 1763701100.0 -. float_of_int i;
          context = None;
          questions =
            [
              {
                question_id = "q1";
                header = "Approve";
                prompt = Printf.sprintf "Confirm action #%d?" (i + 1);
                mode = Wire_approvals.Ask_single;
                allow_free_text = false;
                free_text_hint = None;
                choices = [];
              };
            ];
          resolution = Wire_approvals.Ask_open;
          viewer_can_answer = true;
        })
  in
  let m_scroll =
    let fleet =
      base.fleet
      |> Fleet_roster.apply_keepers ~observed_at:Clock.Mono.zero many_keepers
      |> Fleet_roster.select_keeper "keeper-c08"
    in
    let work =
      base.work
      |> Work_store.apply_asks ~observed_at:Clock.Mono.zero many_asks
      |> Work_store.apply_tool_approvals ~observed_at:Clock.Mono.zero []
    in
    let m1 = Model.rebuild_attention { base with fleet; work } in
    let last_idx = Int.max 0 (Attention.count m1.attention - 1) in
    { m1 with attention = { m1.attention with triage_index = last_idx } }
  in
  let g_scroll, _ = render_full ~model:m_scroll ~cols:140 ~rows:40 in
  assert_clean_grid ~label:"pulse_scroll" g_scroll;
  let g_scroll_co, _ =
    render_full
      ~model:{ m_scroll with nav = { m_scroll.nav with pane_index = 1 } }
      ~cols:140 ~rows:40
  in
  (match find_focused_row_containing ~needle:"Company-08" g_scroll_co with
   | Some _ -> ()
   | None ->
       Alcotest.fail
         (Printf.sprintf "pulse_company_scroll: expected Company-08 visible & focused:\n%s"
            (grid_all_text g_scroll_co)));
  let last_attn_needle =
    match Attention.current_triage_item m_scroll.attention with
    | Some item -> (
        match Render_util.attention_kind_keeper item.kind with
        | Some k -> k
        | None ->
            if String.length item.title > 12 then String.sub item.title 0 12
            else item.title)
    | None -> "ask-keeper-08"
  in
  match find_focused_row_containing ~needle:last_attn_needle g_scroll with
  | Some _ -> ()
  | None ->
      Alcotest.fail
        (Printf.sprintf "pulse_attn_scroll: expected %S visible & focused:\n%s"
           last_attn_needle (grid_all_text g_scroll))

let test_round1_local_clock_pills_and_compact_fit () =
  (* P1-6: Pure local HH:MM clock via model.tz_offset_sec (+09:00 KST) *)
  let utc_21_06 = 1763759160.0 in
  Alcotest.(check (option string)) "UTC 21:06" (Some "21:06")
    (Render_util.format_hhmm_utc utc_21_06);
  Alcotest.(check (option string)) "KST +09:00 -> 06:06" (Some "06:06")
    (Render_util.format_hhmm_with_offset ~tz_offset_sec:32400 utc_21_06);
  let base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_ko in

  (* P2-1 + P2-2: Compact 90x28 Work & Settings fit *)
  let m_work_90 =
    {
      base with
      viewport = { cols = 90; rows = 28 };
      breakpoint = Model.Compact;
      nav = { base.nav with workspace = Nav.Work };
    }
  in
  let g_w90, _ = render_full ~model:m_work_90 ~cols:90 ~rows:28 in
  assert_clean_grid ~label:"work_90x28_ko" g_w90;

  let m_set_90 =
    {
      m_work_90 with
      nav = { m_work_90.nav with overlay = Some (Nav.Settings Nav.Settings_general_ui) };
    }
  in
  let g_s90, _ = render_full ~model:m_set_90 ~cols:90 ~rows:28 in
  assert_clean_grid ~label:"settings_90x28_ko" g_s90

let test_settings_scroll_keeps_the_focused_field () =
  let base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_ko in
  let mk_f ~table ~key ~kind ~value ?(prov = Wire_config.Prov_global)
      ?(rel = Wire_config.Hot_reload) () : Wire_config.schema_field =
    {
      table;
      key;
      full_key = table ^ "." ^ key;
      label = table ^ "." ^ key;
      env = None;
      description = Some ("desc " ^ key);
      kind;
      value;
      default_value = None;
      provenance = prov;
      value_state = Wire_config.Written_unshipped;
      shipped_value = None;
      reload_scope = rel;
      secret = false;
      writable = true;
    }
  in
  let schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "sha256-v25-grp";
      sections =
        [
          {
            id = "keepers_autonomy";
            category = Wire_config.Cat_keepers_companies;
            title = "Keepers & Autonomy";
            fields =
              [
                mk_f ~table:"turn" ~key:"locale"
                  ~kind:Wire_config.Field_string
                  ~value:(Wire_config.Val_string "ko-KR") ();
                mk_f ~table:"turn" ~key:"timeout_sec"
                  ~kind:(Wire_config.Field_int { min = Some 10; max = Some 300 })
                  ~value:(Wire_config.Val_int 60) ();
                mk_f ~table:"turn" ~key:"max_retries"
                  ~kind:(Wire_config.Field_int { min = Some 1; max = Some 10 })
                  ~value:(Wire_config.Val_int 3) ();
                mk_f ~table:"turn" ~key:"concurrency"
                  ~kind:(Wire_config.Field_int { min = Some 1; max = Some 64 })
                  ~value:(Wire_config.Val_int 8) ();
                mk_f ~table:"turn" ~key:"rate_limit"
                  ~kind:(Wire_config.Field_int { min = Some 1; max = Some 1000 })
                  ~value:(Wire_config.Val_int 100) ();
                mk_f ~table:"turn" ~key:"max_images"
                  ~kind:(Wire_config.Field_int { min = Some 1; max = Some 20 })
                  ~value:(Wire_config.Val_int 4) ();
                mk_f ~table:"turn" ~key:"last_field"
                  ~kind:Wire_config.Field_string
                  ~value:(Wire_config.Val_string "FOCUSED_TARGET_OK") ();
              ];
          };
        ];
    }
  in
  let cfg0 =
    Config_store.empty
    |> Config_store.set_tab Nav.Settings_keepers_companies
    |> Config_store.apply_schema ~observed_at:Clock.Mono.zero schema
  in
  let shown =
    {
      base with
      nav =
        {
          base.nav with
          overlay = Some (Nav.Settings Nav.Settings_keepers_companies);
        };
      config = cfg0;
    }
  in
  (* P2 #4b: Height-aware scroll keeps focused last field visible even when 5 earlier fields have 2-row validation errors *)
  let cfg_err =
    cfg0
    |> Config_store.stage_patch ~full_key:"turn.timeout_sec"
         (Wire_config.Set_int
            { table = "turn"; key = "timeout_sec"; value = -1 })
    |> Config_store.stage_patch ~full_key:"turn.max_retries"
         (Wire_config.Set_int
            { table = "turn"; key = "max_retries"; value = -1 })
    |> Config_store.stage_patch ~full_key:"turn.concurrency"
         (Wire_config.Set_int
            { table = "turn"; key = "concurrency"; value = -1 })
    |> Config_store.stage_patch ~full_key:"turn.rate_limit"
         (Wire_config.Set_int
            { table = "turn"; key = "rate_limit"; value = -1 })
    |> Config_store.stage_patch ~full_key:"turn.max_images"
         (Wire_config.Set_int
            {
              table = "turn";
              key = "max_images";
              value = -1;
            })
    |> fun c ->
    {
      c with
      settings_pane = Config_store.Pane_inspector;
      selected_field_index = 6;
    }
  in
  let m_err = { shown with config = cfg_err } in
  let g_err, _ = render_full ~model:m_err ~cols:90 ~rows:28 in
  assert_clean_grid ~label:"v25_settings_err_scroll_90x28" g_err;
  assert_contains ~label:"v25_settings_err_scroll_focused_visible"
    ~needle:"FOCUSED_TARGET_OK" (grid_all_text g_err)

(* The screen is where a person corrects a value the file got wrong, so it opens
   and shows that value until a new one is chosen. *)
let test_settings_show_an_unreadable_value () =
  let schema =
    match
      Wire_config.decode_config_schema
        (Yojson.Safe.from_string
           {|{
             "target": "runtime", "file_exists": true, "file_sha256": "sha256-unread",
             "categories": [{
               "id": "keepers_autonomy", "title": "Keepers", "field_count": 2,
               "fields": [{
                 "table": "turn", "key": "timeout_sec",
                 "type": "integer", "secret": false, "writable": true,
                 "current_value": "soon", "default_value": null,
                 "provenance": "project", "value_state": "written_unshipped",
                 "reload_scope": "hot_reload"
               }, {
                 "table": "turn", "key": "locale",
                 "type": "string", "secret": false, "writable": true,
                 "current_value": "beside.example", "default_value": null,
                 "provenance": "project", "value_state": "written_unshipped",
                 "reload_scope": "hot_reload"
               }]
             }]
           }|})
    with
    | Ok schema -> schema
    | Error detail -> Alcotest.failf "the schema must decode: %s" detail
  in
  let base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_ko in
  let text_of config =
    let model =
      {
        base with
        nav =
          {
            base.nav with
            overlay = Some (Nav.Settings Nav.Settings_keepers_companies);
          };
        config;
      }
    in
    let grid, _ = render_full ~model ~cols:140 ~rows:40 in
    assert_clean_grid ~label:"settings_unreadable_value" grid;
    grid_all_text grid
  in
  let config =
    Config_store.empty
    |> Config_store.set_tab Nav.Settings_keepers_companies
    |> Config_store.apply_schema ~observed_at:Clock.Mono.zero schema
    |> fun c -> { c with settings_pane = Config_store.Pane_inspector }
  in
  let text = text_of config in
  assert_contains ~label:"the value as written" ~needle:"읽지 못한 값: soon" text;
  assert_contains ~label:"the row beside it" ~needle:"beside.example" text;
  let corrected =
    Config_store.stage_patch ~full_key:"turn.timeout_sec"
      (Wire_config.Set_int { table = "turn"; key = "timeout_sec"; value = 60 })
      config
  in
  assert_not_contains ~label:"a new value was chosen" ~needle:"읽지 못한 값"
    (text_of corrected)

(* A goal confirmation with a long title and a held tool approval each get the
   approval strip, at both supported sizes in both languages. *)
let test_attention_reserves_an_approval_strip () =
  let long_goal_title =
    "MASC Core Overhaul (Clockwork / ACP / Living Memory / Runtime Failover / MCP Streamable HTTP Transport)"
  in
  let long_goal : Wire_goals.goal =
    {
      id = "goal-long";
      node_id = "node-goal-long";
      title = long_goal_title;
      phase = Wire_goals.Awaiting_confirmation;
      priority = 1;
      due_date = None;
      measure = "All 3 stacks merged cleanly with zero regressions across 140x40 and 90x28";
      procedure = "Visual Retina verification";
      criterion_revision = Some "rev-9";
      measurement = Masc_tui_protocol.Wire_goals.Measurement_not_recorded;
      criterion_verdict = Wire_goals.Criterion_valid;
      last_review_note = None;
      last_review_at = None;
      proof = Wire_goals.Proof_idle;
      created_at = None;
      updated_at = None;
    }
  in
  let long_approval : Wire_approvals.held_tool_approval =
    {
      approval_id = "appr-long";
      tool_call_id = "tc-long";
      keeper = "e-masc-the-leader";
      tool = "masc_shell";
      args_preview = "dune build && dune runtest";
      question =
        "Allow executing long cross-repo verification pipeline for Living Memory and Runtime Failover MCP checks?";
      because = None;
      asked_at = 1763701100.0;
      timeout_sec = Some 300.0;
      viewer_can_answer = true;
    }
  in
  List.iter
    (fun lang ->
      List.iter
        (fun (cols, rows) ->
          let base = populated_model ~cols ~rows ~lang in
          let attn_goal =
            Attention.rebuild ~asks:[] ~tool_approvals:[] ~gate_pending:[]
              ~goals:[ long_goal ] Attention.empty
          in
          let m_goal = { base with attention = attn_goal } in
          let layout_g = Chrome.compute_layout ~model:m_goal ~cols ~rows in
          (match layout_g.approval_strip with
           | Some _ -> ()
           | None -> Alcotest.fail "expected approval_strip rect for goal");
          let attn_tool =
            Attention.rebuild ~asks:[] ~tool_approvals:[ long_approval ]
              ~gate_pending:[] ~goals:[] Attention.empty
          in
          let m_tool = { base with attention = attn_tool } in
          let layout_t = Chrome.compute_layout ~model:m_tool ~cols ~rows in
          (match layout_t.approval_strip with
           | Some _ -> ()
           | None -> Alcotest.fail "expected approval_strip rect for tool"))
        [ (140, 40); (90, 28) ])
    [ Say.Lang_ko; Say.Lang_en ]

let test_p1_pulse_collapsed_company_highlight_and_scroll () =
  let mk_k group name : Wire_keepers_roster.keeper_summary =
    {
      name;
      group = Some group;
      company = group;
      health = Wire_keepers_roster.Keeper_healthy;
      paused = false;
      keepalive_running = true;
      activation_mode = Wire_keepers_roster.Activation_autonomous;
      runtime = Wire_keepers_roster.Runs_on "rt-1";
      model_id = Some "model-1";
      current_task_id = None;
      context = Observed.known ~observed_at:Clock.Mono.zero (measured_context 0.30);
      total_turns = Observed.known ~observed_at:Clock.Mono.zero 20;
      last_turn_at_unix = Some 1_795_200_000.0;
      active_turn = None;
    }
  in
  let ks =
    [
      mk_k "org-alpha" "alpha-1";
      mk_k "org-beta" "beta-1";
      mk_k "org-mid" "mid-1";
      mk_k "org-zeta" "zeta-1";
    ]
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let fleet =
    m0.fleet
    |> Fleet_roster.apply_keepers ~observed_at:Clock.Mono.zero ks
    |> Fleet_roster.toggle_company_collapsed "org-beta"
    |> Fleet_roster.move_company_selection ~viewport_rows:10 ~delta:1
  in
  let m = { m0 with fleet; nav = { m0.nav with workspace = Nav.Pulse } } in
  let g, _ = render_full ~model:m ~cols:140 ~rows:40 in
  assert_clean_grid ~label:"pulse_collapsed_beta_highlight" g;
  let rail = Glyph.to_utf8 Glyph.Left_rail in
  let has_sub ~needle haystack =
    let n = String.length needle and h = String.length haystack in
    if n = 0 then true
    else if n > h then false
    else
      let rec loop i =
        if i + n > h then false
        else if String.equal (String.sub haystack i n) needle then true
        else loop (i + 1)
      in
      loop 0
  in
  let rail_row_text =
    let rec scan y =
      if y >= 40 then None
      else
        let row = grid_row_text g y in
        if has_sub ~needle:rail row && has_sub ~needle:"org-" row then
          Some row
        else scan (y + 1)
    in
    scan 6
  in
  match rail_row_text with
  | None -> Alcotest.fail "Expected highlighted org row on Pulse Panel B"
  | Some row ->
      Alcotest.(check bool)
        ("Pulse highlights collapsed org-beta row (got: " ^ String.trim row ^ ")")
        true
        (has_sub ~needle:"org-beta" row)

let test_setup_key_inline_modal_masks_secret () =
  let base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  let modal : Model.inline_modal_state =
    {
      kind = Nav.Ma_provider_key_add_form;
      fields =
        [
          {
            key = "ma_key_integration";
            label = Say.make ~ko:"제공자 ID" ~en:"Provider ID";
            value = "gemini";
            required = true;
            secret = false;
          };
          {
            key = "ma_key_secret";
            label = Say.make ~ko:"API 키" ~en:"API key";
            value = "sk-SUPER-SECRET-TOKEN-999";
            required = true;
            secret = true;
          };
        ];
      active_field = 1;
      submitting = false;
      submission_id = 0;
      board_draft = Model.Workspace_post Drafts.empty_board_attachments;
      schedule_draft_id = None;
      correction_recovery = None;
      addon_preview_at_open = None;
      skill_target_at_open = None;
      skill_preview_id = None;
      addon_check_failed_for = None;
      note_prefill_id = None;
      goal_standing = Model.No_goal_read;
      prompt_as_read = None;
      goal_due_date_base = Model.Due_date_read None;
      error = None;
    }
  in
  let m =
    {
      base with
      nav =
        {
          base.nav with
          overlay = Some (Nav.Inline_action Nav.Ma_provider_key_add_form);
        };
      inline_modal = Some modal;
    }
  in
  let g, _ = render_full ~model:m ~cols:140 ~rows:40 in
  assert_clean_grid ~label:"setup_key_modal_secret_masked" g;
  let txt = grid_all_text g in
  assert_contains ~label:"setup_key_provider_visible" ~needle:"gemini" txt;
  assert_not_contains ~label:"setup_key_raw_secret_never_rendered"
    ~needle:"sk-SUPER-SECRET-TOKEN-999" txt;
  List.iter
    (fun kind ->
      Alcotest.(check bool) "distinct from Board_new_post" false
        (Nav.equal_inline_action_kind kind Nav.Board_new_post);
      Alcotest.(check bool) "reflexive equality" true
        (Nav.equal_inline_action_kind kind kind))
    [
      Nav.Board_goal_proposal;
      Nav.Goal_confirm { goal_id = "goal-1" };
      Nav.Memory_act_form;
      Nav.Wiki_edit_form;
    ]

(* A person confirms what this dialog says: the rows that do not fit are reached
   by moving, and no key passes over one. *)
let test_goal_confirmation_shows_all_of_a_long_proof () =
  let cols = 100 in
  let line index = Printf.sprintf "check %02d passed" index in
  let proof : Wire_goal_confirmation.proof =
    {
      goal_node_id = "node-goal-1";
      criterion_revision = "rev-1";
      request_id = "req-1";
      verification_run_id = "run-1";
      actor = "verifier";
      recorded_at = "2026-12-25T01:02:03Z";
      evidence = String.concat "\n" ("password=hunter2" :: List.init 60 line);
    }
  in
  let kind = Nav.Goal_confirm { goal_id = "goal-1" } in
  let opened ~rows =
    let initial =
      Model.initial ~auth_session:Rbac.admin_session ~cols ~rows
        ~lang:Say.Lang_en ()
    in
    {
      initial with
      nav = { initial.nav with overlay = Some (Nav.Inline_action kind) };
      inline_modal =
        Some
          {
            (Modal_form.inline_modal_for kind) with
            goal_standing = Model.Goal_standing (Wire_goal_confirmation.Proven proof);
          };
    }
  in
  let receive message model =
    fst (Update.step ~now:Clock.Mono.zero model message)
  in
  let press key = receive (Msg.Key_event { key; mods = Keymap.Input.no_mods }) in
  let screen (model : Model.t) =
    render_full ~model ~cols ~rows:model.viewport.rows |> fst |> grid_all_text
  in
  let lines_on_screen model =
    let text = screen model in
    List.filter
      (fun index -> has_substring ~needle:(line index) text)
      (List.init 60 Fun.id)
  in
  let first model = List.nth_opt (lines_on_screen model) 0 in
  let last model =
    List.fold_left (fun _ index -> Some index) None (lines_on_screen model)
  in
  let dialog = opened ~rows:24 in
  Alcotest.(check (option int)) "it opens at the first line" (Some 0)
    (first dialog);
  Alcotest.(check bool) "a secret is masked, and masked once" true
    (has_substring ~needle:"password=[redacted] " (screen dialog));
  Alcotest.(check (option int)) "j shows one more line"
    (Option.map succ (last dialog))
    (last (press (Keymap.Input.Char "j") dialog));
  let at_the_end = press Keymap.Input.End dialog in
  Alcotest.(check (option int)) "End shows the last line" (Some 59)
    (last at_the_end);
  let short = opened ~rows:12 in
  Alcotest.(check (option int)) "PgDn goes on where a short page ended"
    (Option.map succ (last short))
    (first (press Keymap.Input.Page_down short));
  let grown = receive (Msg.Resize { cols; rows = 50 }) at_the_end in
  Alcotest.(check (option int)) "k moves at once in a window that grew"
    (Option.map pred (first grown))
    (first (press (Keymap.Input.Char "k") grown))

let test_memory_activity_journal_window () =
  let keeper = "alpha" in
  let event : Wire_keeper_memory.memory_activity_event =
    { identity = "event-1"; recorded_at_unix = 1.; revision = 1;
      kind = Activity_created; before = [];
      after = [ { memory_id = "fact-1"; claim = Some "visible claim" } ]; reason = None }
  in
  let render ~journal_lines ~rows =
    let model = Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en () in
    let activity : Wire_keeper_memory.keeper_memory_activity =
      { keeper; limit = 3; journal_lines; undecodable_lines = 0; events = [ event ]; notes = [] }
    in
    let knowledge = model.knowledge
      |> Knowledge_memory_store.set_memory_view_mode Knowledge_state.View_evolution
      |> Knowledge_memory_store.set_keeper_memory_activity ~keeper (obs activity)
    in
    let grid = Cell_grid.create ~cols:80 ~rows in
    Memory_explorer.render_keeper_memory ~grid ~rect:(Rect.make ~x:0 ~y:0 ~w:80 ~h:rows)
      ~theme:Theme.default ~model:{ model with knowledge } ~keeper
      ~focused:true ~diff_scroll:0;
    grid_all_text grid
  in
  let bounded = render ~journal_lines:3 ~rows:5 in
  assert_contains ~label:"the selected event remains visible" ~needle:"visible claim" bounded;
  assert_contains ~label:"a single available body row still shows the selected event"
    ~needle:"visible claim" (render ~journal_lines:3 ~rows:2)

(* A Keeper's diff that is drawn from an incomplete history says which changes
   are missing, and a complete one says nothing. *)
let test_a_partial_memory_history_is_drawn_as_such () =
  let keeper = "alpha" in
  let render ?partial_history () =
    let model = Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en () in
    let diff =
      Tui_memory_diff_fixture.(
        keeper_diff ?partial_history ~total_facts_now:1
          [ Wire_memory_diff.Fact_added { fact = fact ~id:"m-1" "The port is 8935" } ])
    in
    let knowledge =
      model.knowledge
      |> Knowledge_memory_store.set_memory_view_mode Knowledge_state.View_diff
      |> Knowledge_memory_store.set_memory_diff ~keeper:(Some keeper)
           ~window:model.knowledge.memory_diff_window (obs diff)
    in
    let cols = 120 and rows = 24 in
    let grid = Cell_grid.create ~cols ~rows in
    Memory_explorer.render_keeper_memory ~grid
      ~rect:(Rect.make ~x:0 ~y:0 ~w:cols ~h:rows)
      ~theme:Theme.default ~model:{ model with knowledge } ~keeper ~focused:true
      ~diff_scroll:0;
    grid_all_text grid
  in
  let whole = render () in
  let partial =
    render
      ~partial_history:
        {
          Wire_memory_diff.folded_through_seq = None;
          limit_causes = [];
          archive_inconsistent = false;
          conflicting_sequences = 0;
          missing_sequences = [ { first = 7; last = 9 } ];
          unreadable_lines = 0;
          unplaced_changes = 0;
          unresolved_successors = 0;
          snapshot_ahead = false;
          snapshot_behind = false;
        }
      ()
  in
  List.iter
    (assert_contains ~label:"the change is drawn" ~needle:"The port is 8935")
    [ whole; partial ];
  assert_contains ~label:"the missing changes are named" ~needle:"7–9" partial;
  assert_not_contains ~label:"a complete history names none" ~needle:"7–9" whole

let test_memory_health_os_read_errors () =
  let keeper = "alpha" in
  let health_lines result =
    let model = Model.initial ~auth_session:Rbac.admin_session () in
    let knowledge = model.knowledge |> Knowledge_memory_store.set_keeper_memory_subview Kmem_health in
    let reply = Msg.Reply_keeper_memory_os_internals { keeper; result } in
    let model, _ =
      Update.step ~now:Clock.Mono.zero { model with knowledge }
        (Msg.Http_reply { epoch = model.epoch; reply })
    in
    Memory_detail_lines.keeper_memory_subview_lines ~width:120 ~name:keeper model.knowledge
    |> List.map (fun (l : Detail_text.styled_line) -> l.text)
    |> String.concat "\n"
  in
  let wire = Yojson.Safe.from_string {|{
    "keeper":"alpha",
    "compaction":{"present":false,"epoch_count":0,"archived_turns_count":0,"anchor_bytes":0,"read_error":"bad anchor"},
    "canonical_turns":{"present":false,"turn_count":0,"read_error":"bad turn log"},
    "memory_digest":{"present":false},
    "librarian_molt":{"writer_kind":"resting","available_acts":[]}
  }|} in
  let internals =
    match Wire_keeper_memory_journal.decode_memory_os_internals wire with
    | Ok value -> value
    | Error reason -> Alcotest.fail reason
  in
  let failed_sources = health_lines (Ok internals) in
  assert_contains ~label:"compaction read failure" ~needle:"bad anchor" failed_sources;
  assert_contains ~label:"canonical turns read failure" ~needle:"bad turn log" failed_sources;
  assert_contains ~label:"failed request carries its own reason" ~needle:"malformed OS response"
    (health_lines (Error (Msg.Decode_error "malformed OS response")))

let test_memory_diff_viewport_skip_multi_row_selection () =
  let skip = Masc_tui_screens_core.Memory_explorer.diff_viewport_skip in
  (* Selected 3-row block [30..32] starts past avail_h=12 when scroll=15:
     skip must advance so [30, 32] lies inside [skip, skip + 11]. *)
  let s1 =
    skip ~total_rows:80 ~avail_h:12 ~scroll:15 ~selected_range:(Some (30, 32))
  in
  Alcotest.(check int) "advances skip so multi-row selection stays visible" 21 s1;
  Alcotest.(check bool) "sel_start >= skip" true (30 >= s1);
  Alcotest.(check bool) "sel_end <= skip + avail_h - 1" true (32 <= s1 + 11);
  (* Selected block above current scroll pulls viewport back up to sel_start *)
  let s2 =
    skip ~total_rows:80 ~avail_h:12 ~scroll:20 ~selected_range:(Some (5, 7))
  in
  Alcotest.(check int) "pulls skip up to sel_start" 5 s2;
  (* Tall wrapped entry taller than avail_h pins header at top of viewport *)
  let s3 =
    skip ~total_rows:80 ~avail_h:12 ~scroll:10 ~selected_range:(Some (40, 65))
  in
  Alcotest.(check int) "pins tall entry header at sel_start" 40 s3;
  (* Already-visible selection leaves scroll untouched *)
  let s4 =
    skip ~total_rows:80 ~avail_h:12 ~scroll:10 ~selected_range:(Some (12, 14))
  in
  Alcotest.(check int) "keeps scroll when selection already visible" 10 s4;
  (* Bottom clamp respects max_skip *)
  let s5 =
    skip ~total_rows:40 ~avail_h:12 ~scroll:999 ~selected_range:(Some (38, 39))
  in
  Alcotest.(check int) "clamps to max_skip at bottom" 28 s5;
  (* None selection preserves clamped scroll *)
  let s6 = skip ~total_rows:40 ~avail_h:12 ~scroll:9 ~selected_range:None in
  Alcotest.(check int) "None selection keeps clamped scroll" 9 s6

let test_build_commit_display_in_help_and_settings () =
  (* 1. Pure Model build-label & mismatch helpers *)
  let m_bare = Model.initial ~auth_session:Rbac.admin_session ~tui_version:"0.81.0" ~tui_commit:None () in
  Alcotest.(check string) "tui_build_label without commit" "v0.81.0"
    (Server_build_label.tui_build_label m_bare);
  Alcotest.(check (option string)) "server_build_label when unknown" None
    (Server_build_label.server_build_label m_bare);
  Alcotest.(check bool) "no mismatch when commits missing" false
    (Server_build_label.build_commit_mismatch m_bare);
  let m_short = Model.initial ~auth_session:Rbac.admin_session ~tui_version:"0.81.0" ~tui_commit:(Some "abc") () in
  Alcotest.(check string) "tui_build_label safe on short commit" "v0.81.0 (abc)"
    (Server_build_label.tui_build_label m_short);
  let m_full =
    let m0 =
      Model.initial ~auth_session:Rbac.admin_session ~tui_version:"0.81.0"
        ~tui_commit:(Some "2a58dc5799999999999999999999999999999999") ()
    in
    {
      m0 with
      server_identity =
        {
          m0.server_identity with
          observer_version = Some "0.81.0";
          observer_commit = Some "4a271ac588888888888888888888888888888888";
        };
    }
  in
  Alcotest.(check string) "tui_build_label 8-char short SHA"
    "v0.81.0 (2a58dc57)" (Server_build_label.tui_build_label m_full);
  Alcotest.(check (option string)) "server_build_label 8-char short SHA"
    (Some "v0.81.0 (4a271ac5)") (Server_build_label.server_build_label m_full);
  Alcotest.(check bool) "mismatch detected when commits differ" true
    (Server_build_label.build_commit_mismatch m_full);
  let m_same =
    {
      m_full with
      server_identity =
        {
          m_full.server_identity with
          observer_commit = Some "2a58dc5799999999999999999999999999999999";
        };
    }
  in
  Alcotest.(check bool) "no mismatch when commits equal" false
    (Server_build_label.build_commit_mismatch m_same)

(* Where to change a secret stands whole in the one line the notice gets. The
   variable is the longest the server names. *)
let test_settings_say_whole_where_to_change_a_secret () =
  let shown ~env ~writable =
    let field : Wire_config.schema_field =
      {
        table = "";
        key = "BRAVE_SEARCH_API_KEY";
        full_key = "BRAVE_SEARCH_API_KEY";
        label = "Brave";
        env;
        description = None;
        kind = Wire_config.Field_secret;
        value =
          Wire_config.Val_secret
            { configured = true; source = Wire_config.Secret_inline_redacted };
        default_value = None;
        provenance = Wire_config.Prov_default;
        value_state = Wire_config.Inherited;
        shipped_value = None;
        reload_scope = Wire_config.Hot_reload;
        secret = true;
        writable;
      }
    in
    match Config_store.begin_edit_field field Config_store.empty with
    | Ok _ -> Alcotest.fail "a secret was opened for editing"
    | Error said ->
        let cols, rows = 80, 24 in
        let base = populated_model ~cols ~rows ~lang:Say.Lang_en in
        let model =
          Model.with_toast ~now:Clock.Mono.zero ~level:Model.Toast_info
            (Say.literal said)
            { base with
              nav =
                { base.nav with
                  overlay = Some (Nav.Settings Nav.Settings_voice_integrations) } }
        in
        said, render_full ~model ~cols ~rows |> fst |> grid_all_text
  in
  List.iter
    (fun (label, env, writable) ->
       let said, screen = shown ~env ~writable in
       assert_contains ~label ~needle:said screen)
    [ "one with a variable", Some "BRAVE_SEARCH_API_KEY", false
    ; "one written into the file", None, true ]

let test_pr54557_settings_secret_mask () =
  let base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in

  (* Settings grouped inspector never leaks unrevealed Secret_val during inline editing *)
  let secret_plain = "sk-ant-super-secret-999" in
  let secret_field : Wire_config.schema_field =
    {
      table = "voice";
      key = "api_key";
      full_key = "voice.api_key";
      label = "API Key";
      env = Some "VOICE_API_KEY";
      description = None;
      kind = Wire_config.Field_secret;
      value = Wire_config.Val_string secret_plain;
      default_value = None;
      provenance = Wire_config.Prov_project;
      value_state = Wire_config.Written_unshipped;
      shipped_value = None;
      reload_scope = Wire_config.Hot_reload;
      secret = true;
      writable = true;
    }
  in
  let schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "sha256-secret-test";
      sections =
        [
          {
            id = "economy_connectors";
            category = Wire_config.Cat_voice_integrations;
            title = "Voice & Integrations";
            fields = [ secret_field ];
          };
        ];
    }
  in
  let cfg_editing =
    let c0 =
      Config_store.empty
      |> Config_store.set_tab Nav.Settings_voice_integrations
      |> Config_store.apply_schema ~observed_at:Clock.Mono.zero schema
    in
    {
      c0 with
      editing_field_key = Some "voice.api_key";
      editing_buffer = secret_plain;
      editing_cursor = String.length secret_plain;
    }
  in
  let m_set =
    {
      base with
      nav =
        {
          base.nav with
          overlay = Some (Nav.Settings Nav.Settings_voice_integrations);
          pane_index = 1;
        };
      config = cfg_editing;
    }
  in
  let g_set, _ = render_full ~model:m_set ~cols:140 ~rows:40 in
  assert_clean_grid ~label:"PR54557/SettingsSecretEdit" g_set;
  let txt_set = grid_all_text g_set in
  Alcotest.(check bool)
    "PR54557/SettingsSecretEdit renders masked cursor while editing secret" true
    (Text_util.contains_ci ~needle:"▏" txt_set);
  Alcotest.(check bool)
    "PR54557/SettingsSecretEdit must never leak plaintext secret" false
    (Text_util.contains_ci ~needle:secret_plain txt_set)

let test_render_util_redaction_linear_and_embedded_cap () =
  (* 1. Secrets embedded INSIDE a quoted non-secret field must still be redacted. *)
  let inner_bearer =
    Chat_secrets.scrub_secrets_in_text
      {|"detail":"Upstream failed: Authorization: Bearer sk-INNERBEARER999"|}
  in
  assert_not_contains ~label:"inner_bearer_hidden" ~needle:"sk-INNERBEARER999"
    inner_bearer;
  assert_contains ~label:"inner_bearer_redacted" ~needle:"[redacted]"
    inner_bearer;
  let inner_kv =
    Chat_secrets.scrub_secrets_in_text
      {|"message":"retrying with api_key=sk-INNERKEY888 on host"|}
  in
  assert_not_contains ~label:"inner_kv_hidden" ~needle:"sk-INNERKEY888" inner_kv;
  assert_contains ~label:"inner_kv_redacted" ~needle:"[redacted]" inner_kv;
  (* 2. Pathological repeated escaped quotes + trailing secret stays linear and redacts. *)
  let repeated = String.concat "" (List.init 2000 (fun _ -> {|\"x|})) in
  let big_quoted =
    "\"" ^ repeated ^ " Bearer sk-PATHOLOGICAL777\""
  in
  let redacted_big = Chat_secrets.scrub_secrets_in_text big_quoted in
  assert_not_contains ~label:"pathological_secret_hidden"
    ~needle:"sk-PATHOLOGICAL777" redacted_big;
  assert_contains ~label:"pathological_secret_redacted" ~needle:"[redacted]"
    redacted_big;
  (* 3. Unterminated trailing quote with subsequent quotes & secret stays linear and redacts. *)
  let unterminated =
    "\"" ^ repeated ^ " token=ghp_UNTERMINATED666"
  in
  let redacted_unterm = Chat_secrets.scrub_secrets_in_text unterminated in
  assert_not_contains ~label:"unterminated_secret_hidden"
    ~needle:"ghp_UNTERMINATED666" redacted_unterm;
  assert_contains ~label:"unterminated_secret_redacted" ~needle:"[redacted]"
    redacted_unterm;
  (* Cookie / Set-Cookie headers scrub unquoted, apostrophe, RFC-quoted, and spaced-quoted session values across Render_util too. *)
  let redacted_cookie =
    Chat_secrets.scrub_secrets_in_text
      "Cookie: session=sess_abc123; csrf=tok_xyz\nSet-Cookie: sid=secret999; HttpOnly\nCookie: session=\"q_abc123\"; csrf = 'q_xyz987'\nSet-Cookie: sid= \"q_secret999\"; HttpOnly\nCookie: session=abc'def456; csrf=apos_xyz987\nSet-Cookie: sid=it's_secret; HttpOnly"
  in
  assert_not_contains ~label:"cookie_session_hidden" ~needle:"sess_abc123"
    redacted_cookie;
  assert_not_contains ~label:"cookie_csrf_hidden" ~needle:"tok_xyz"
    redacted_cookie;
  assert_not_contains ~label:"set_cookie_sid_hidden" ~needle:"secret999"
    redacted_cookie;
  assert_not_contains ~label:"quoted_cookie_session_hidden" ~needle:"q_abc123"
    redacted_cookie;
  assert_not_contains ~label:"quoted_cookie_csrf_hidden" ~needle:"q_xyz987"
    redacted_cookie;
  assert_not_contains ~label:"quoted_set_cookie_sid_hidden" ~needle:"q_secret999"
    redacted_cookie;
  assert_not_contains ~label:"apostrophe_cookie_suffix_hidden" ~needle:"def456"
    redacted_cookie;
  assert_not_contains ~label:"apostrophe_cookie_csrf_hidden" ~needle:"apos_xyz987"
    redacted_cookie;
  assert_not_contains ~label:"apostrophe_set_cookie_hidden" ~needle:"s_secret"
    redacted_cookie;
  assert_contains ~label:"cookie_redacted_marker" ~needle:"[redacted]"
    redacted_cookie;
  (* 3b. Non-secret key prefixes (arg=sk-..., header:ghp_...), single-quoted
     values, and lowercase PEM blocks must all redact cleanly. *)
  let non_secret_prefix =
    Chat_secrets.scrub_secrets_in_text
      "arg=sk-proj-LEAK111 header:ghp_LEAK222 api_key='LEAK333' -----begin private key-----\nLEAK444\n-----end private key-----"
  in
  List.iter
    (fun needle ->
      assert_not_contains ~label:("hidden_" ^ needle) ~needle non_secret_prefix)
    [ "LEAK111"; "LEAK222"; "LEAK333"; "LEAK444" ];
  (* 4. extract_embedded_json caps oversized strings and repeated invalid openings. *)
  let oversized = "{" ^ String.make 300_000 ' ' ^ "}" in
  Alcotest.(check bool) "oversized embedded json rejected" true
    (Option.is_none (Detail_text.extract_embedded_json oversized));
  let many_broken =
    String.concat "" (List.init 12 (fun _ -> "{bad ")) ^ {|{"ok":true}|}
  in
  Alcotest.(check bool) "excessive broken json openings capped" true
    (Option.is_none (Detail_text.extract_embedded_json many_broken));
  let small_prefixed = {|HTTP 500: {"ok":true}|} in
  Alcotest.(check bool) "small prefixed json still extracts" true
    (Option.is_some (Detail_text.extract_embedded_json small_prefixed))

let test_layer2_pulse_honesty_degradation_and_waiting_verifications () =
  let t0 = Clock.Mono.of_ns 5_000_000_000L in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let deg : Wire_fleet_stream.fleet_degradation =
    { since_unix = 1795253000.0; reason = "store read timeout" }
  in
  let m_deg =
    {
      m0 with
      freshness =
        {
          m0.freshness with
          observer = Health.Live { last_event_ns = t0; revision = 1 };
          fleet = Health.Live { last_event_ns = t0; revision = 1 };
        };
      fleet = { m0.fleet with fleet_degradation = Some deg };
      work =
        m0.work
        |> Work_store.apply_asks ~observed_at:t0 []
        |> Work_store.apply_tool_approvals ~observed_at:t0 []
        |> Work_store.apply_gate_snapshot ~observed_at:t0 empty_gate_snapshot
        |> Work_store.apply_planning ~observed_at:t0
             (Tui_planning_fixture.snapshot ~goals:[] ~tasks:[]);
    }
  in
  let _g, _pill_lbl, pill_tone =
    Render_util.freshness_pill ~model:m_deg ~compact:false
  in
  Alcotest.(check bool) "freshness_pill uses Status_attention on fleet_degradation"
    true (pill_tone = Theme.Status_attention)

let test_terminal_blur_hides_hardware_cursor () =
  let base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  (* Focused composer exposes hardware cursor; terminal blur hides it while
        preserving logical focus & draft text. *)
  let m_comp =
    {
      base with
      drafts =
        base.drafts
        |> Drafts.set_focus true
        |> Drafts.set_current_text_and_cursor ~text:"hello" ~cursor:5;
    }
  in
  let _g_foc, cur_foc = render_full ~model:m_comp ~cols:140 ~rows:40 in
  Alcotest.(check bool) "focused composer shows hardware cursor" true
    cur_foc.visible;
  let m_blur = { m_comp with terminal_focused = false } in
  let g_blur, cur_blur = render_full ~model:m_blur ~cols:140 ~rows:40 in
  assert_clean_grid ~label:"TerminalBlur/Composer" g_blur;
  Alcotest.(check bool) "blurred terminal hides hardware cursor" false
    cur_blur.visible;
  Alcotest.(check bool) "logical composer focus preserved across blur render"
    true (Drafts.is_focused m_blur.drafts)

let test_query_tail_and_filter_narrow_rendering () =
  let ell = Glyph.to_utf8 Glyph.Ellipsis in
  let long_ko = "도구검색필터테스트긴한국어문자열끝단어" in
  for max_w = 0 to 24 do
    let res = Render_util.query_tail ~max_w long_ko in
    Alcotest.(check bool)
      (Printf.sprintf "query_tail valid UTF-8 at max_w=%d" max_w)
      true (String.is_valid_utf_8 res);
    Alcotest.(check bool)
      (Printf.sprintf "query_tail display_width <= %d (got %d for %S)" max_w
         (Grapheme.display_width res) res)
      true (Grapheme.display_width res <= max_w);
    if max_w >= 5 && Grapheme.display_width long_ko > max_w then begin
      Alcotest.(check bool)
        (Printf.sprintf "query_tail starts with ellipsis at max_w=%d" max_w)
        true (String.starts_with ~prefix:ell res);
      let tail =
        String.sub res (String.length ell) (String.length res - String.length ell)
      in
      Alcotest.(check bool)
        (Printf.sprintf "query_tail preserves suffix at max_w=%d" max_w)
        true (String.ends_with ~suffix:tail long_ko)
    end
  done;
  (* Trailing space is preserved by query_tail *)
  Alcotest.(check string) "query_tail keeps trailing space when fitting"
    "도구 " (Render_util.query_tail ~max_w:10 "도구 ");
  let tail_sp = Render_util.query_tail ~max_w:5 "가나다라 도구 " in
  Alcotest.(check bool) "truncated query_tail keeps trailing space" true
    (String.ends_with ~suffix:" " tail_sp && String.is_valid_utf_8 tail_sp);
  (* Narrow 80x24 Chrome sub-tab filter keeps untrimmed trailing space while focused *)
  let base80 = populated_model ~cols:80 ~rows:24 ~lang:Say.Lang_ko in
  let m_space =
    {
      base80 with
      nav = { base80.nav with workspace = Nav.Work; filter_focused = true };
      work = { base80.work with filter_query = "도구 " };
    }
  in
  let g_space, _ = render_full ~model:m_space ~cols:80 ~rows:24 in
  assert_clean_grid ~label:"chrome_filter_trailing_space" g_space;
  assert_contains ~label:"focused sub-tab filter preserves trailing space"
    ~needle:"/ 도구 _" (grid_row_text g_space 1);
  (* Narrow 80x24 long Korean query preserves typed suffix across Chrome, Palette, Help, Settings *)
  let long_query = "긴검색어앞부분이넘어가고마지막입력끝단어" in
  let m_chrome_long =
    {
      base80 with
      nav = { base80.nav with workspace = Nav.Work; filter_focused = true };
      work = { base80.work with filter_query = long_query };
    }
  in
  let g_chrome_long, _ = render_full ~model:m_chrome_long ~cols:80 ~rows:24 in
  assert_clean_grid ~label:"chrome_long_korean_filter" g_chrome_long;
  assert_contains ~label:"sub-tab filter preserves typed Korean suffix"
    ~needle:"끝단어_" (grid_row_text g_chrome_long 1);
  let m_pal_long =
    {
      base80 with
      nav = { base80.nav with overlay = Some Nav.Palette };
      palette = { mode = Model.Palette_commands; query = long_query ^ long_query; selected = 0 };
    }
  in
  let g_pal_long, _ = render_full ~model:m_pal_long ~cols:80 ~rows:24 in
  assert_clean_grid ~label:"palette_long_korean_query" g_pal_long;
  assert_contains ~label:"Ctrl+K palette preserves typed Korean suffix"
    ~needle:"끝단어" (grid_all_text g_pal_long);
  let m_help_long =
    {
      base80 with
      nav =
        {
          base80.nav with
          overlay = Some Nav.Help;
          filter_focused = true;
          help_filter_query = long_query ^ long_query;
        };
    }
  in
  let g_help_long, _ = render_full ~model:m_help_long ~cols:80 ~rows:24 in
  assert_clean_grid ~label:"help_long_korean_filter" g_help_long;
  assert_contains ~label:"Help filter preserves typed Korean suffix"
    ~needle:"끝단어_" (grid_all_text g_help_long);
  let m_settings_long =
    {
      base80 with
      nav =
        {
          base80.nav with
          overlay = Some (Nav.Settings Nav.Settings_keepers_companies);
          filter_focused = true;
        };
      config = { base80.config with search_query = long_query };
    }
  in
  let g_settings_long, _ = render_full ~model:m_settings_long ~cols:80 ~rows:24 in
  assert_clean_grid ~label:"settings_long_korean_filter" g_settings_long;
  assert_contains ~label:"Settings filter preserves typed Korean suffix"
    ~needle:"끝단어_" (grid_all_text g_settings_long);
  assert_not_contains ~label:"Settings filter truncates prefix rather than suffix"
    ~needle:"긴검색어" (grid_all_text g_settings_long);
  (* Palette_discord_replies with Korean original_message_id never byte-slices UTF-8 *)
  let ws_id : Wire_common.workspace_identity =
    { instance_id = Some "srv"; base_path = "/workspace";
      masc_root = "/workspace/.masc"; workspace_sha256 = None }
  in
  let ws : Wire_common.expected_workspace =
    { base_path = ws_id.base_path; masc_root = ws_id.masc_root }
  in
  let ko_src : Model.discord_source =
    {
      target =
        {
          keeper = "e-masc-the-leader";
          chat_id = "chat-ko-1";
          origin =
            {
              guild_id = Some "guild-1";
              channel_id = "ch-1";
              original_message_id = "디스코드메시지식별자긴아이디";
            };
        };
      speaker = "운영자";
      excerpt = "한국어 답장 대상 메시지";
    }
  in
  let m_disc_ko =
    {
      base80 with
      server_identity = { base80.server_identity with workspace = Some ws_id };
      nav = { base80.nav with overlay = Some Nav.Palette };
      palette =
        {
          mode =
            Model.Palette_discord_replies
              { epoch = base80.epoch; workspace = ws; sources = [ ko_src ] };
          query = "";
          selected = 0;
        };
    }
  in
  let g_disc_ko, _ = render_full ~model:m_disc_ko ~cols:80 ~rows:24 in
  assert_clean_grid ~label:"palette_discord_korean_id" g_disc_ko;
  for y = 0 to Cell_grid.rows g_disc_ko - 1 do
    Alcotest.(check bool)
      (Printf.sprintf "palette_discord row %d valid UTF-8" y)
      true (String.is_valid_utf_8 (grid_row_text g_disc_ko y))
  done

let test_config_form_wire_ssot () =
  let mk_field ~kind ~value ?(secret = false) ?(env = None)
      ?(provenance = Wire_config.Prov_keeper)
      ?(reload_scope = Wire_config.Hot_reload) () : Wire_config.schema_field =
    {
      table = "keeper";
      key = "sample";
      full_key = "keeper.sample";
      label = "Sample";
      env;
      description = None;
      kind;
      value;
      default_value = None;
      provenance;
      value_state = Wire_config.Written_as_shipped;
      shipped_value = None;
      reload_scope;
      secret;
      writable = true;
    }
  in
  Alcotest.(check bool) "Prov_env_override preserves env name" true
    (Form.equal_provenance (Form.Prov_env "MASC_FOO")
       (Config_form_wire.form_provenance_of_wire
          ~target:(Wire_config.Target_keeper "alpha") ~env:(Some "MASC_FOO")
          Wire_config.Prov_env_override));
  Alcotest.(check bool) "Prov_env_override defaults to ENV when env is None" true
    (Form.equal_provenance (Form.Prov_env "ENV")
       (Config_form_wire.form_provenance_of_wire
          ~target:Wire_config.Target_runtime ~env:None
          Wire_config.Prov_env_override));
  Alcotest.(check bool) "reload_scope_of_wire preserves Next_turn" true
    (Form.equal_reload_scope Form.Next_turn
       (Config_form_wire.reload_scope_of_wire Wire_config.Next_turn));
  let secret_env =
    mk_field ~kind:Wire_config.Field_secret ~secret:true
      ~value:
        (Wire_config.Val_secret
           { configured = true; source = Wire_config.Secret_env "OPENAI_API_KEY" })
      ()
  in
  Alcotest.(check bool) "Secret_env formats as [env:NAME]" true
    (Form.equal_field_value (Form.Text_val "[env:OPENAI_API_KEY]")
       (Config_form_wire.form_value_of_wire_field ~lang:Say.Lang_en secret_env));
  let secret_unset =
    mk_field ~kind:Wire_config.Field_secret ~secret:true
      ~value:
        (Wire_config.Val_secret
           { configured = true; source = Wire_config.Secret_unset })
      ()
  in
  Alcotest.(check bool) "Secret_unset yields empty secret value" true
    (Form.equal_field_value (Form.secret_val ~revealed:false "")
       (Config_form_wire.form_value_of_wire_field ~lang:Say.Lang_en secret_unset));
  let secret_redacted =
    mk_field ~kind:Wire_config.Field_secret ~secret:true
      ~value:
        (Wire_config.Val_secret
           { configured = true; source = Wire_config.Secret_inline_redacted })
      ()
  in
  Alcotest.(check bool) "Secret_inline_redacted stays masked" true
    (Form.equal_field_value (Form.secret_val ~revealed:false "redacted")
       (Config_form_wire.form_value_of_wire_field ~lang:Say.Lang_en secret_redacted));
  let secret_string_override =
    mk_field ~kind:Wire_config.Field_string ~secret:true
      ~value:(Wire_config.Val_string "sk-live-secret-token") ()
  in
  Alcotest.(check bool) "secret=true on Field_string masks value without leaking raw"
    true
    (Form.equal_field_value (Form.secret_val ~revealed:false "redacted")
       (Config_form_wire.form_value_of_wire_field ~lang:Say.Lang_en
          secret_string_override));
  let structured =
    mk_field ~kind:Wire_config.Field_structured
      ~value:(Wire_config.Val_structured (`Assoc [ ("a", `Int 1); ("b", `Int 2) ]))
      ()
  in
  Alcotest.(check bool) "Field_structured localizes KO summary" true
    (Form.equal_field_value
       (Form.Text_val (Say.resolve Say.Lang_ko (Say.Common.keys_summary 2)))
       (Config_form_wire.form_value_of_wire_field ~lang:Say.Lang_ko structured));
  Alcotest.(check bool) "Field_structured localizes EN summary" true
    (Form.equal_field_value
       (Form.Text_val (Say.resolve Say.Lang_en (Say.Common.keys_summary 2)))
       (Config_form_wire.form_value_of_wire_field ~lang:Say.Lang_en structured))

let () =
  Alcotest.run "masc_tui_screens_core"
    [
      ( "chrome",
        [
          Alcotest.test_case "Render_util redaction stays linear on pathological quotes & caps embedded JSON"
            `Quick test_render_util_redaction_linear_and_embedded_cap;
          Alcotest.test_case "Layer 2: fleet_degradation freshness pill tone"
            `Quick test_layer2_pulse_honesty_degradation_and_waiting_verifications;
          Alcotest.test_case "compact 3-row auto-fold and expand triggers" `Quick
            test_compact_chrome_auto_fold;
          Alcotest.test_case "quiz notices fit around the active controls" `Quick
            Test_footer_controls.test_notice_fits;
          Alcotest.test_case "short account overlay draws the selected account" `Quick
            test_short_account_overlay_draws_the_selected_account;
          Alcotest.test_case "short account overlay keeps a login in view" `Quick
            test_short_account_overlay_keeps_a_login_in_view;
          Alcotest.test_case "the Keeper drawer scrolls to its last row" `Quick
            test_queue_drawer_scrolls_to_its_last_row;
          Alcotest.test_case "micro 60x18 cockpit guard and <40x12 blocker" `Quick
            test_micro_viewport_guard;
          Alcotest.test_case "round1 local clock format & 90x28 compact fit"
            `Quick test_round1_local_clock_pills_and_compact_fit;
          Alcotest.test_case "OS terminal blur hides hardware cursor and keeps logical focus"
            `Quick test_terminal_blur_hides_hardware_cursor;
          Alcotest.test_case "Render_util.query_tail & narrow Korean filter/palette rendering"
            `Quick test_query_tail_and_filter_narrow_rendering;
        ] );
      ( "pulse",
        [
          Alcotest.test_case "unavailable operator questions do not hold Pulse open"
            `Quick test_pulse_operator_questions;
          Alcotest.test_case "populated and empty Pulse at 140x40, 110x32, 90x28 KO & EN"
            `Quick test_pulse_populated_and_empty;
          Alcotest.test_case "a list that was not read is not called empty" `Quick
            test_an_unread_list_is_not_called_empty;
          Alcotest.test_case "Pulse company prices during refresh"
            `Quick test_pulse_company_readings_survive_refresh;
          Alcotest.test_case "Pulse keeps the same metrics across refresh and protects alerts"
            `Quick test_pulse_company_metric_selection;
          Alcotest.test_case "Pulse selection sync and scroll windows"
            `Quick test_pulse_selection_and_scroll;
          Alcotest.test_case "P1 #3: Pulse highlights collapsed company row correctly"
            `Quick test_p1_pulse_collapsed_company_highlight_and_scroll;
        ] );
      ( "overlays",
        [
          Alcotest.test_case "all 7 universal overlays at 140x40, 90x28, 60x18 KO & EN"
            `Quick test_all_7_overlays;
          Alcotest.test_case "palette high selection >12 and Palette_search parity"
            `Quick test_palette_high_selection_and_sync;
          Alcotest.test_case "incident prefixed JSON and truncated/plain-text secret redaction"
            `Quick test_incident_prefixed_and_truncated_redaction;
          Alcotest.test_case "the incident list slides at its last row" `Quick
            test_incident_list_slides_at_its_last_row;
          Alcotest.test_case "the settings tree slides at its last row" `Quick
            test_settings_tree_slides_at_its_last_row;
          Alcotest.test_case "Settings keeps the focused field in view under 2-row errors"
            `Quick test_settings_scroll_keeps_the_focused_field;
          Alcotest.test_case "Settings show a value the row cannot read" `Quick
            test_settings_show_an_unreadable_value;
          Alcotest.test_case "An attention goal or held tool approval gets an approval strip"
            `Quick test_attention_reserves_an_approval_strip;
          Alcotest.test_case "Unknown correction displays the latest operator decision and draft"
            `Quick test_lost_correction_renders_operator_judgment;
          Alcotest.test_case "Setup API key inline modal masks secret field on screen"
            `Quick test_setup_key_inline_modal_masks_secret;
          Alcotest.test_case "Goal confirmation shows all of a long proof" `Quick
            test_goal_confirmation_shows_all_of_a_long_proof;
          Alcotest.test_case "Model build labels and commit mismatch"
            `Quick test_build_commit_display_in_help_and_settings;
          Alcotest.test_case "Settings say whole where to change a secret" `Quick
            test_settings_say_whole_where_to_change_a_secret;
          Alcotest.test_case "PR #54557: Settings secret edit masking"
            `Quick test_pr54557_settings_secret_mask;
          Alcotest.test_case "Config_form_wire SSOT provenance, secrets & localized summaries"
            `Quick test_config_form_wire_ssot;
        ] );
      ( "memory_explorer",
        [
          Alcotest.test_case "bounded journal activity keeps the selected event visible"
            `Quick test_memory_activity_journal_window;
          Alcotest.test_case "a partial history names the changes it misses"
            `Quick test_a_partial_memory_history_is_drawn_as_such;
          Alcotest.test_case "Memory Health carries read failure details"
            `Quick test_memory_health_os_read_errors;
          Alcotest.test_case
            "diff_viewport_skip keeps multi-row selection inside visible slice"
            `Quick test_memory_diff_viewport_skip_multi_row_selection;
        ] );
    ]
