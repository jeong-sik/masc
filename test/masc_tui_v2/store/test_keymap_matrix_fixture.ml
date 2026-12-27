open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_screens_core
open Masc_tui_screens_ops
open Masc_tui_screens_domain

(* The standing the server sends with a usable account (RFC quotas D4). *)
let verified_standing : Wire_runtime_standing.t option =
  Some
    { Wire_runtime_standing.state = Wire_runtime_standing.Verified;
      cause = None; until = None }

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

let t0 = Clock.Mono.of_ns 1_000_000_000L

let obs v = Observed.known ~observed_at:t0 v

let gate_snapshot pending : Wire_gate.gate_snapshot =
  { generated_at = None; pending; pending_error = None; retry_meta = [];
    rules = []; rules_error = None; recent_resolved = [];
    recent_resolved_error = None; recent_resolved_partial = false; hitl = None }

let mk_key ?(ctrl = false) ?(alt = false) ?(shift = false) key :
    Keymap.Input.key_event =
  { key; mods = { Keymap.Input.ctrl; alt; shift } }

let char_key ?ctrl ?alt ?shift s = mk_key ?ctrl ?alt ?shift (Keymap.Input.Char s)

let step m ev = Update.step ~now:t0 m (Msg.Key_event ev)

let step_keys m keys =
  List.fold_left
    (fun (acc_m, acc_cmds) ev ->
      let next_m, cmds = step acc_m ev in
      (next_m, acc_cmds @ cmds))
    (m, []) keys

let type_str m s =
  let n = String.length s in
  let keys = List.init n (fun i -> char_key (String.make 1 s.[i])) in
  step_keys m keys

let has_cmd pred cmds = List.exists pred cmds

let render_full ~(model : Model.t) =
  let cols = model.viewport.cols in
  let rows = model.viewport.rows in
  let grid = Cell_grid.create ~cols ~rows in
  let cache = Card.Cache.create () in
  let render_body rect g =
    match Model.active_inspector model with
    | Some (Nav.Verification_inspector req_id) ->
        Screen_work.render_verification ~req_id ~model ~cache ~rect g
    | Some (Nav.Tool_inspector name) ->
        Screen_runtime.render_inspector ~target:(`Tool name) ~model ~cache ~rect
          g
    | Some (Nav.Skill_inspector ref_s) ->
        Screen_runtime.render_inspector ~target:(`Skill ref_s) ~model ~cache
          ~rect g
    | Some (Nav.Exact_run_inspector run_id) ->
        Screen_runtime.render_inspector ~target:(`Exact_run run_id) ~model
          ~cache ~rect g
    | Some (Nav.File_inspector peek) ->
        Screen_file_peek.render ~peek ~model ~cache ~rect g
    | None -> (
        match model.nav.workspace with
        | Nav.Pulse -> Screen_pulse.render ~model ~cache ~rect g
        | Nav.Work -> Screen_work.render ~model ~cache ~rect g
        | Nav.Knowledge -> Screen_knowledge.render ~model ~cache ~rect g
        | Nav.Keepers -> Screen_keepers.render ~model ~cache ~rect g
        | Nav.Runtime -> Screen_runtime.render ~model ~cache ~rect g
        | Nav.Infra -> Screen_infra.render ~model ~cache ~rect g)
  in
  let render_overlay rect g = Overlays.render ~model ~cache ~rect g in
  ignore (Chrome.render_frame ~model ~cache ~render_body ~render_overlay grid);
  grid

(* ---------- Rich Populated Model Fixture ---------- *)

let mk_keeper ~name ~company ~health : Wire_keepers_roster.keeper_summary =
  {
    name;
    group = Some company;
    company;
    health;
    paused = (match health with Wire_keepers_roster.Keeper_paused -> true | _ -> false);
    keepalive_running = true;
    activation_mode = Wire_keepers_roster.Activation_autonomous;
    runtime = Wire_keepers_roster.Runs_on "lane-primary";
    model_id = Some "claude-sonnet-4";
    current_task_id = Some "task-1";
    context = obs (measured_context 0.45);
    total_turns = obs 84;
    last_turn_at_unix = Some 1700000000.0;
    active_turn = None;
  }

let mk_goal ~id ~title ~phase : Wire_goals.goal =
  {
    id;
    node_id = "node-" ^ id;
    title;
    phase;
    priority = 1;
    due_date = Some "2026-12-01";
    measure = "100% matrix pass";
    procedure = "Run dune runtest";
    criterion_revision = Some "rev-1";
    measurement = Masc_tui_protocol.Wire_goals.Measurement_not_recorded;
    criterion_verdict = Wire_goals.Criterion_valid;
    last_review_note = None;
    last_review_at = None;
    proof_refusal = Wire_goals.Proof_not_refused;
    created_at = Some "2026-11-20T00:00:00Z";
    updated_at = Some "2026-11-22T00:00:00Z";
    linked_task_count = obs 1;
  }

let mk_task ~id ~title ~goal_id : Wire_tasks.task =
  {
    id;
    title;
    description = Some ("Description for " ^ title);
    priority = 1;
    status =
      Wire_tasks.InProgress
        { assignee = "alpha"; started_at = "2026-11-22T00:00:00Z" };
    goal_link =
      (match goal_id with
       | Some g -> Wire_tasks.Linked g
       | None -> Wire_tasks.Unlinked);
    contract = None;
    created_at = Some "2026-11-22T00:00:00Z";
    updated_at = Some "2026-11-22T01:00:00Z";
    unanswered_rejection = None;
  }

let mk_verif ~req_id ~task_id ~title : Wire_verification.verification_request =
  {
    request_id = req_id;
    task_id;
    task_title = title;
    submitted_by = "alpha";
    created_at_unix = Some 1700000000.0;
    completion_contract = [ "dune runtest passes" ];
    required_artifacts = [ "report.md" ];
    submitted_evidence = Wire_verification.Submitted [ "all green" ];
    evidence_projection_error = None;
    review_observation = None;
  }

let mk_schedule ~id ~name ~keeper : Wire_schedules.schedule_row =
  {
    schedule_instance_id = id;
    schedule_id = name;
    status = Wire_schedules.Sched_scheduled;
    source = "toml";
    due_at_unix = 1700003600.0;
    next_due_at_unix = Some 1700007200.0;
    recurrence_kind = "cron";
    recurrence_summary = "*/15 * * * *";
    payload_kind = Some "keeper_prompt";
    payload_support = "supported";
    payload_target = Some keeper;
    payload_keeper_name = Some keeper;
    payload_summary = Some ("Check health for " ^ name);
    last_wake_unix = Some 1700000000.0;
    last_disposition = Wire_schedules.Wake_succeeded;
    observation = None;
  }

let mk_post ~id ~title ~author ~signal : Wire_board.board_post =
  {
    id;
    title;
    body =
      "Body line 1\nBody line 2\nBody line 3\nBody line 4\nBody line 5\nBody \
       line 6\nBody line 7\nBody line 8";
    author;
    hearth = Some "engineering";
    post_kind =
      Some (if signal then Wire_board.Human_post else Wire_board.System_post);
    visibility = Some Wire_board.Vis_public;
    created_at_unix = 1700000000.0;
    updated_at_unix = Some 1700000100.0;
    score = 5;
    comment_count = 2;
    author_karma = obs 42;
    line = None;
    extras = None;
    pinned = false;
    typed_media = [];
    attachments = [];
  }

let mk_wiki_summary ~slug ~title : Wire_wiki.wiki_page_summary =
  {
    slug;
    file = slug ^ ".md";
    title;
    summary = "Summary of " ^ title;
    source = Wire_wiki.Source_direct_experience;
    author = "alpha";
    created = "2026-11-20";
    updated = "2026-11-22";
    revision = 3;
    tags = [ "architecture" ];
    backlink_count = 2;
    outgoing_link_count = 1;
    sources_count = 2;
    hearsay_count = 0;
    sha256 = "sha-" ^ slug;
  }

let mk_wiki_detail ~slug ~title : Wire_wiki.wiki_page_detail =
  {
    page = slug;
    slug;
    file = "wiki/" ^ slug ^ ".md";
    frontmatter =
      {
        title;
        summary = "Summary of " ^ title;
        source = Wire_wiki.Source_direct_experience;
        author = "alpha";
        created = "2026-11-20";
        updated = "2026-11-22";
        revision = 3;
        tags = [ "architecture" ];
      };
    sha256 = "sha-" ^ slug;
    body_markdown =
      "# " ^ title
      ^ "\n\nLine 1\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6\nLine 7\nLine \
         8\nLine 9\nLine 10";
    backlinks = [ "runbook" ];
    outgoing_links = [];
    embeds = [];
    lint_findings = [];
  }

let empty_wiki_lint : Wire_wiki.wiki_index_lint =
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
        orphan = 0;
        orphan_unconfirmed = 0;
        missing_sources = 0;
        hearsay_only = 0;
        unreadable_page = 0;
        revision_log_gap = 0;
        revision_log_hole = 0;
        duplicate_title_candidates = 0;
      };
    orphans = [];
    duplicate_title_candidates = [];
  }

let populated_model ?(cols = 140) ?(rows = 40) ?(lang = Say.Lang_en)
    ?(with_attention = true) () : Model.t =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang () in
  let keepers =
    [
      mk_keeper ~name:"alpha" ~company:"platform"
        ~health:Wire_keepers_roster.Keeper_working;
      mk_keeper ~name:"beta" ~company:"platform"
        ~health:Wire_keepers_roster.Keeper_healthy;
      mk_keeper ~name:"gamma" ~company:"ops" ~health:Wire_keepers_roster.Keeper_idle;
    ]
  in
  let chat_page : Wire_chat_history.chat_history_page =
    {
      messages =
        List.init 32 (fun i : Wire_chat_history.chat_message ->
            {
              id = Printf.sprintf "msg-%d" i;
              role =
                (if i mod 2 = 0 then Wire_chat_history.Role_user
                 else Wire_chat_history.Role_assistant);
              content =
                Printf.sprintf
                  "Message content line %d for alpha with enough detail to \
                   verify chat transcript scrolling"
                  i;
              ts_unix = 1700000000.0 +. float_of_int (i * 10);
              turn_ref = None;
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
            });
      has_more = false;
      next_cursor = None;
    }
  in
  let fleet =
    Fleet_state.empty
    |> Fleet_roster.apply_keepers ~observed_at:t0 keepers
    |> Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper:"alpha" chat_page
  in
  let asks : Wire_approvals.ask_row list =
    if not with_attention then []
    else
      [
        {
          ask_id = "ask-1";
          keeper = "alpha";
          asked_at = 1700000010.0;
          context = Some "Plan A details";
          questions =
            [
              {
                question_id = "q-1";
                header = "Plan A";
                prompt = "Approve plan A?";
                mode = Wire_approvals.Ask_single;
                allow_free_text = false;
                free_text_hint = None;
                choices =
                  [
                    { choice_id = "yes"; label = "Yes"; description = None };
                    { choice_id = "no"; label = "No"; description = None };
                  ];
              };
            ];
          resolution = Wire_approvals.Ask_open;
          viewer_can_answer = true;
        };
        {
          ask_id = "ask-2";
          keeper = "beta";
          asked_at = 1700000020.0;
          context = Some "Plan B details";
          questions =
            [
              {
                question_id = "q-2";
                header = "Plan B";
                prompt = "Approve plan B?";
                mode = Wire_approvals.Ask_single;
                allow_free_text = false;
                free_text_hint = None;
                choices =
                  [
                    { choice_id = "ship"; label = "Ship"; description = None };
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
    if not with_attention then []
    else
      [
        {
          approval_id = "appr-1";
          tool_call_id = "tc-1";
          keeper = "alpha";
          tool = "bash";
          args_preview = "dune runtest";
          question = "Allow bash tool?";
          because = Some "verification";
          asked_at = 1700000005.0;
          timeout_sec = Some 300.0;
          viewer_can_answer = true;
        };
      ]
  in
  let gate_pending : Wire_gate.gate_pending list =
    if not with_attention then []
    else
      [
        {
          id = "gate-1";
          keeper = "gamma";
          tool_name = "deploy";
          input_json = "staging";
          decision_route = Some Dashboard_gate;
          waiting_s = Some 12.0;
          phase = "pending";
        };
      ]
  in
  let goals =
    [
      mk_goal ~id:"goal-1" ~title:"Harden TUI Matrix" ~phase:Wire_goals.Executing;
      mk_goal ~id:"goal-2" ~title:"Confirm Deployment"
        ~phase:Wire_goals.Awaiting_confirmation;
      mk_goal ~id:"goal-3" ~title:"Paused Migration"
        ~phase:(Wire_goals.Paused Wire_goals.Resume_executing);
      mk_goal ~id:"goal-4" ~title:"Shipped Cleanup" ~phase:Wire_goals.Completed;
    ]
  in
  let tasks =
    [
      mk_task ~id:"task-1" ~title:"Build slash popup" ~goal_id:(Some "goal-1");
      mk_task ~id:"task-2" ~title:"Fix Tab focus" ~goal_id:(Some "goal-1");
      mk_task ~id:"task-3" ~title:"Unlinked audit" ~goal_id:None;
    ]
  in
  let verifs =
    [
      mk_verif ~req_id:"verif-1" ~task_id:"task-1" ~title:"Build slash popup";
      mk_verif ~req_id:"verif-2" ~task_id:"task-2" ~title:"Fix Tab focus";
      mk_verif ~req_id:"verif-3" ~task_id:"task-3" ~title:"Unlinked audit";
    ]
  in
  let schedules =
    [
      mk_schedule ~id:"sched-1" ~name:"nightly-check" ~keeper:"alpha";
      mk_schedule ~id:"sched-2" ~name:"hourly-sync" ~keeper:"beta";
    ]
  in
  let candle_ledger : Wire_candle.candle_ledger =
    {
      ledger_state = Wire_candle.Ledger_present;
      total_events = 2;
      balance_error = None;
      policy_configuration = Wire_candle.Configuration_enabled;
      pricing_mode = "standard";
      half_life = Wire_candle.Half_life_hours 24;
      issued_milli = "200000";
      burned_milli = "12500";
      circulating_milli = "187500";
      total_supply_milli = "200000";
      active_keepers = 2;
      diagnostics =
        {
          unattributed_count = 0;
          backlog_fenced_count = 0;
          zero_linked_tasks_goals = 0;
          held_windows_count = 0;
        };
      balances =
        [
          {
            keeper = "alpha";
            balance_milli = 120500;
            decayed_milli = "500";
            last_event_unix = Some 1700000000.0;
            owned_items = [];
          };
          {
            keeper = "beta";
            balance_milli = 80000;
            decayed_milli = "200";
            last_event_unix = Some 1700000000.0;
            owned_items = [];
          };
        ];
      recent_events = [];
    }
  in
  let work =
    Work_store.empty
    |> Work_store.apply_planning ~observed_at:t0 { goals; tasks }
    |> Work_store.apply_verifications ~observed_at:t0 verifs
    |> Work_store.apply_schedules ~observed_at:t0 (schedules, None)
    |> Work_store.apply_asks ~observed_at:t0 asks
    |> Work_store.apply_tool_approvals ~observed_at:t0 tool_approvals
    |> Work_store.apply_gate_snapshot ~observed_at:t0 (gate_snapshot gate_pending)
    |> Work_store.apply_candle_ledger ~observed_at:t0 candle_ledger
  in
  let posts =
    [
      mk_post ~id:"post-1" ~title:"Signal Thread Alpha" ~author:"alpha"
        ~signal:true;
      mk_post ~id:"post-2" ~title:"Signal Thread Beta" ~author:"beta"
        ~signal:true;
      mk_post ~id:"post-3" ~title:"Routine Heartbeat" ~author:"gamma"
        ~signal:false;
    ]
  in
  let wiki_pages =
    [
      mk_wiki_summary ~slug:"arch-overview" ~title:"Architecture Overview";
      mk_wiki_summary ~slug:"runbook" ~title:"Operations Runbook";
    ]
  in
  let artifacts : Wire_artifacts.artifact_entry list =
    [
      {
        id = "artifact-aaaa1111bbbb2222aaaa1111bbbb2222";
        revision = 1;
        title = "Matrix Report";
        summary = "Keymap matrix report";
        author = "alpha";
        created_at_unix = 1700000000.0;
        body =
          { sha256 = "aaaa1111bbbb2222"; bytes = 4096; mime = "text/markdown" };
      };
      {
        id = "artifact-cccc3333dddd4444cccc3333dddd4444";
        revision = 2;
        title = "Perf Trace";
        summary = "Trace export";
        author = "beta";
        created_at_unix = 1700000100.0;
        body = { sha256 = "cccc3333dddd4444"; bytes = 8192; mime = "text/html" };
      };
    ]
  in
  let conflicts : Wire_world_memory.memory_conflict list =
    [
      {
        conflict_id = "conf-1";
        description = "Cache TTL disagreement";
        member_count = 2;
        competing_claims = [];
      };
      {
        conflict_id = "conf-2";
        description = "Port binding preference";
        member_count = 2;
        competing_claims = [];
      };
    ]
  in
  let world_memory : Wire_world_memory.world_memory =
    {
      ledger_state = Wire_world_memory.World_ledger_available;
      ledger_sha256 = Some "deadbeef";
      claims_count = 2;
      facts_count = 10;
      conflicts_count = 2;
      claims =
        [
          {
            claim_id = "cl-1";
            claim = "Cache TTL is 60s";
            stage = "accepted";
            supporting_keepers = [ "alpha" ];
            support_count = 1;
            category = "uncategorized";
            scope = "unreported";
          };
        ];
      edges = [];
      active_conflicts = conflicts;
      briefing =
        {
          status = Wire_world_memory.Briefing_current;
          text = Some "All systems nominal";
          source_ids_count = 3;
        };
      librarian_writers = Wire_world_memory.Writers_none_in_process;
    }
  in
  let memory_diff : Wire_memory_diff.memory_diff =
    {
      scope = Wire_memory_diff.Scope_world;
      range =
        {
          window = Some "24h";
          from_rev = Some 1;
          to_rev = Some 3;
          end_total = None;
          from_unix = None;
          to_unix = None;
        };
      retrieval_heat =
        Some {
          hot = 3;
          warm = 2;
          cold = 1;
          never_retrieved = 0;
          total_events = 6;
          unreadable_event_lines = 0;
        };
      body =
        Wire_memory_diff.World_diff
          {
            counts =
              {
                total_claims_now = 5;
                added = 2;
                updated = 0;
                retracted = 0;
                incomplete_batches = 0;
                aborted_batches = 0;
              };
            history = None;
            unparseable_timestamps = 0;
            revisions = [];
            added =
              [
                {
                  seq = 1;
                  batch_id = "b-1";
                  fact_id = "f-1";
                  summary = "Added cache policy";
                  recorded_at = "2026-11-22T10:00:00Z";
                  claim_id = None; author_keeper = None;
                  claim_text = None;
                  payload = `Null;
                };
                {
                  seq = 2;
                  batch_id = "b-2";
                  fact_id = "f-2";
                  summary = "Added failover route";
                  recorded_at = "2026-11-22T10:05:00Z";
                  claim_id = None; author_keeper = None;
                  claim_text = None;
                  payload = `Null;
                };
              ];
            updated = [];
            retracted = [];
          };
    }
  in
  let knowledge =
    Knowledge_state.empty
    |> Knowledge_board_store.apply_board ~observed_at:t0
         {
           posts;
           has_more = false;
           unreadable_sources = [];
         }
    |> Knowledge_documents_store.apply_wiki_index ~observed_at:t0
         {
           pages_total = 2;
           pages = wiki_pages;
           lint = empty_wiki_lint;
         }
    |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 artifacts
    |> Knowledge_memory_store.apply_world_memory ~observed_at:t0 world_memory
    |> Knowledge_memory_store.set_memory_diff ~keeper:None
         ~window:Knowledge_state.Window_24h
         (Observed.known ~observed_at:t0 memory_diff)
  in
  let usage_windows : Wire_account_usage.provider_usage_windows =
    {
      accounts =
        [
          {
            scope = "anthropic";
            scope_id = "anth-main";
            credential_source = Wire_account_usage.Source_provider_row "anthropic";
            runtime_ids = [ "claude-sonnet-4" ];
            credential_state = None;
            providers = [ { id = "anthropic"; display_name = "Anthropic" } ];
            state =
              Wire_account_usage.Account_reported
                [
                  {
                    limit_id = Some "5h";
                    source = None;
                    kind = Wire_account_usage.Window_five_hour;
                    role = Wire_account_usage.Role_gates_model_calls;
                    utilization = Wire_account_usage.Util_percent 35;
                    resets_at_unix = Some 1700018000.0;
                    observed_at_unix = 1700000000.0;
                  };
                  {
                    limit_id = Some "7d";
                    source = None;
                    kind = Wire_account_usage.Window_seven_day;
                    role = Wire_account_usage.Role_gates_model_calls;
                    utilization = Wire_account_usage.Util_percent 55;
                    resets_at_unix = Some 1700600000.0;
                    observed_at_unix = 1700000000.0;
                  };
                ];
            cost_state = Format_val.Subscription_zero;
            standing = verified_standing;
          };
          {
            scope = "openai";
            scope_id = "oai-credits";
            credential_source = Wire_account_usage.Source_provider_row "openai";
            runtime_ids = [ "gpt-5" ];
            credential_state = None;
            providers = [ { id = "openai"; display_name = "OpenAI" } ];
            state =
              Wire_account_usage.Account_reported
                [
                  {
                    limit_id = Some "credits";
                    source = None;
                    kind = Wire_account_usage.Window_provider_label "Credits";
                    role = Wire_account_usage.Role_gates_model_calls;
                    utilization =
                      Wire_account_usage.Util_credit_balance
                        { currency = "USD"; total = Some 100.0; remaining = 42.0 };
                    resets_at_unix = None;
                    observed_at_unix = 1700000000.0;
                  };
                ];
            cost_state = Format_val.Amount 42.0;
            standing = verified_standing;
          };
        ];
    }
  in
  let runtime_resolved : Wire_runtime_resolved.runtime_resolved_snapshot =
    {
      lanes =
        [
          {
            id = "lane-primary";
            runtime_ids = [ "claude-sonnet-4"; "gpt-5" ];
          };
          {
            id = "lane-fallback";
            runtime_ids = [ "gpt-5" ];
          };
        ];
      runtimes =
        [
          {
            id = "claude-sonnet-4";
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
            id = "gpt-5";
            provider_id = "openai";
            provider = "openai";
            model = Some "gpt-5";
            declared_reasoning_effort = None;
            is_local = false;
            credential_state = None;
            supports_image_input = None;
            supports_image_output = None;
          };
        ];
    }
  in
  let tools =
    Tui_tools_fixture.snapshot ~observed_at:t0
      [ "read_file", "Read file", 120, 0
      ; "edit_file", "Edit file", 45, 1
      ; "run_command", "Shell exec", 30, 2 ]
  in
  let connectors : Wire_connectors.connector_row list =
    [
      {
        connector_id = "telegram-eng";
        display_name = "Telegram #eng";
        connection = Wire_connectors.Connector_connected;
        enabled = true;
        config_state = Wire_connectors.Config_enabled;
        error = None;
        configured_bindings =
          Some
            (Wire_connectors.Bindings_read
               [
                 {
                   target = Wire_connectors.Channel_target "C01ENG";
                   keeper_name = "alpha";
                   stance = None;
                 };
                 {
                   target = Wire_connectors.Channel_target "C02OPS";
                   keeper_name = "gamma";
                   stance = None;
                 };
               ]);
        gateway = None;
      };
      {
        connector_id = "discord-ops";
        display_name = "Discord #ops";
        connection = Wire_connectors.Connector_connected;
        enabled = true;
        config_state = Wire_connectors.Config_enabled;
        error = None;
        configured_bindings =
          Some
            (Wire_connectors.Bindings_read
               [
                 {
                   target = Wire_connectors.Channel_target "998877";
                   keeper_name = "beta";
                   stance =
                     Some
                       {
                         Wire_connectors.trigger = None;
                         unmentioned = Wire_connectors.Unmentioned_wake;
                       };
                 };
                 {
                   target = Wire_connectors.Server_target "5544";
                   keeper_name = "alpha";
                   stance =
                     Some
                       {
                         Wire_connectors.trigger = Some "all";
                         unmentioned = Wire_connectors.Unmentioned_ignore;
                       };
                 };
               ]);
        gateway = None;
      };
      {
        connector_id = "github-webhook";
        display_name = "GitHub Hooks";
        connection = Wire_connectors.Connector_stale;
        enabled = true;
        config_state = Wire_connectors.Config_enabled;
        error = Some "slow poll";
        configured_bindings =
          Some (Wire_connectors.Bindings_unreadable "binding store read failed");
        gateway = None;
      };
    ]
  in
  let runtime =
    Runtime_state.empty
    |> Runtime_spend_store.apply_runtime_resolved ~observed_at:t0 runtime_resolved
    |> Runtime_accounts_store.apply_usage_windows ~observed_at:t0
         (usage_windows)
    |> Runtime_tools_store.apply_tools_dashboard ~observed_at:t0 tools
    |> Runtime_connectors_store.apply_connectors ~observed_at:t0 connectors
  in
  let healthy_metrics : Wire_infra.tool_metrics_24h =
    Wire_infra.Tools_measured
    {
      coverage = All_recorded;
      calls = 10;
      failures = 0;
      deferred = 0;
      p50_ms = obs 12.0;
      p95_ms = obs 25.0;
      max_ms = obs 40.0;
      failure_classes =
        {
          dependency_unavailable = 0;
          runtime_failure = 0;
          policy_rejection = 0;
          workflow_rejection = 0;
          unclassified = 0;
          operator_cancelled = 0;
        };
    }
  in
  let sandboxes : Wire_infra.sandboxes_snapshot =
    {
      probe_state = Wire_infra.Probe_fresh 1700000000.0;
      microvm_declared = 1;
      microvm_running = 1;
      microvm_sockets_present = 1;
      microvm_shim_mismatch = 0;
      ssh_pools_count = 1;
      ssh_keepers_count = 1;
      ssh_unbound_keepers_count = 0;
      ssh_active_sessions = obs 1;
      ssh_max_sessions = 4;
      docker_keepers_count = 1;
      microvm_guests =
        [
          {
            keeper = "alpha";
            backend = "apple_container";
            guest_name = "vm-alpha";
            presence = Masc_tui_protocol.Sandboxes_graphql_t.Gp_running;
            agent_socket =
              Wire_infra.Socket_present { path_basename = Some "agent.sock" };
            shim_parity = Wire_infra.Shim_matched "aaa";
            network_mode = Wire_infra.Net_inherit;
            cpus = obs 2;
            memory_mib = obs 2048;
            volume = Wire_infra.Volume_declared "/workspace";
            metrics_24h = healthy_metrics;
          };
        ];
      ssh_pools =
        [
          {
            pool_name = "gpu-pool";
            host = "10.0.0.5";
            port = 22;
            unix_user = "keeper";
            remote_root = "/srv";
            private_home = true;
            max_sessions = 4;
            active_sessions = obs 1;
            reachability =
              Wire_infra.Ssh_reachable
                { rtt_ms = 4.2; measured_at_unix = 1700000000.0 };
            accounts =
              [
                {
                  unix_user = "keeper";
                  active_sessions = obs 1;
                  max_sessions = 4;
                  keepers = [ "beta" ];
                };
              ];
            keeper_sessions =
              [
                {
                  keeper = "beta";
                  last_dispatch = `Assoc [ ("status", `String "ok") ];
                  metrics_24h = healthy_metrics;
                };
              ];
            metrics_24h = healthy_metrics;
          };
        ];
      ssh_unbound_keepers = [];
      docker_keepers =
        [
          {
            keeper = "gamma";
            backend = "docker";
            network_mode = Wire_infra.Net_none;
            metrics_24h = healthy_metrics;
          };
        ];
      fleet_metrics_24h = healthy_metrics;
      volume_gc_report = None; cleanup = Tui_sandbox_fixture.no_cleanup;
      host_storage = None;
      unobserved_reasons = [];
    }
  in
  let repos : Wire_infra.repository list =
    [
      {
        id = "repo-masc";
        name = "masc";
        codebase = None;
        url = "https://example.invalid/masc";
        resolved_local_path = "/workspace/masc";
        default_branch = "main";
        auto_sync = true;
        status = Wire_infra.Repo_active;
        keepers = [ "alpha"; "beta" ];
      };
      {
        id = "repo-docs";
        name = "masc-docs";
        codebase = None;
        url = "https://example.invalid/masc-docs";
        resolved_local_path = "/workspace/masc-docs";
        default_branch = "main";
        auto_sync = false;
        status = Wire_infra.Repo_cloning;
        keepers = [ "gamma" ];
      };
    ]
  in
  let repo_activity : Wire_infra.repository_activity =
    {
      window_hours = 24.0;
      changes =
        [
          {
            path = "lib/masc_tui/keymap/keymap.ml";
            keeper = "alpha";
            change =
              Wire_infra.Change_edit
                {
                  before = "let x = 1\nlet a = 4";
                  after = "let x = 1\nlet y = 2\nlet z = 3\nlet a = 4";
                  replace_all = false;
                };
            line_evidence =
              Some
                (Wire_infra.Edit_ranges
                   [
                     {
                       old_range = { start_line = 1; end_line = 2 };
                       new_range = Some { start_line = 1; end_line = 4 };
                     };
                   ]);
            succeeded = true;
          };
          {
            path = "lib/masc_tui/store/update_nav.ml";
            keeper = "beta";
            change = Wire_infra.Change_insert { line = 10; text = "let g = 2" };
            line_evidence = None;
            succeeded = true;
          };
          {
            path = "docs/TUI-GUIDE.md";
            keeper = "gamma";
            change = Wire_infra.Change_write { content = "# Guide\nUpdated\n" };
            line_evidence =
              Some (Wire_infra.Write_range (Some { start_line = 1; end_line = 2 }));
            succeeded = true;
          };
        ];
      incomplete = 0;
      unattributed = 0;
    }
  in
  let logs : Wire_infra.system_log_entry list =
    [
      {
        seq = 1;
        ts = "2026-11-22T10:00:00Z";
        level = Wire_infra.Log_info;
        source = "server";
        module_name = "http";
        message = "Started server";
        keeper = Some "alpha";
        turn_id = Some 1;
        category = Some "boot";
        details = `Assoc [ ("port", `Int 8935); ("host", `String "127.0.0.1") ];
      };
      {
        seq = 2;
        ts = "2026-11-22T10:01:00Z";
        level = Wire_infra.Log_warn;
        source = "sandbox";
        module_name = "vm";
        message = "High memory usage";
        keeper = Some "beta";
        turn_id = Some 2;
        category = Some "perf";
        details = `Assoc [ ("rss_mb", `Int 512) ];
      };
    ]
  in
  let infra =
    Infra_store.empty
    |> Infra_store.apply_sandboxes ~observed_at:t0 sandboxes
    |> Infra_store.apply_repositories ~observed_at:t0 repos
    |> Infra_store.apply_repo_activity ~repo_id:"repo-masc" ~observed_at:t0
         repo_activity
    |> Infra_store.apply_log_snapshot logs
  in
  let incidents, _ =
    let inc1, _ =
      Incidents.push ~occurred_at_unix:1700000000.0
        ~source:(Health.Source_keeper "alpha") ~status:Health.Resolved
        ~summary:(Say.literal "Timeout recovered")
        ~detail:"Recovered after retry" Incidents.empty
    in
    Incidents.push ~occurred_at_unix:1700000100.0
      ~source:(Health.Source_runtime "anthropic") ~status:Health.Retried
      ~summary:(Say.literal "429 backoff") ~detail:"Retried after 2s" inc1
  in
  let attention =
    if not with_attention then Attention.empty
    else
      Attention.rebuild ~asks ~tool_approvals ~gate_pending ~goals
        Attention.empty
  in
  let cfg_schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "snap-1";
      sections =
        [
          {
            id = "economy_connectors";
            category = Wire_config.Cat_voice_integrations;
            title = "Voice & Integrations";
            fields =
              [
                {
                  table = "voice";
                  key = "voice_id";
                  full_key = "voice.voice_id";
                  label = "Voice";
                  env = None;
                  description = Some "Speaking voice";
                  kind = Wire_config.Field_string;
                  value = Wire_config.Val_string "calm";
                  default_value = Some (Wire_config.Val_string "calm");
                  provenance = Wire_config.Prov_default;
                  value_state = Wire_config.Inherited;
                  shipped_value = None;
                  reload_scope = Wire_config.Hot_reload;
                  secret = false;
                  writable = true;
                };
              ];
          };
        ];
    }
  in
  let config =
    Config_store.empty
    |> Config_store.apply_schema ~observed_at:t0 cfg_schema
  in
  {
    m0 with
    fleet;
    work;
    knowledge;
    runtime;
    infra;
    incidents;
    attention;
    config;
    drafts = Drafts.set_active_keeper "alpha" m0.drafts;
  }

(* ---------- 8. Dedicated Ask Answer Modal & Unified Keymap Consistency ---------- *)

let mk_ask_choice ?description choice_id label : Wire_approvals.ask_choice =
  { choice_id; label; description }

let mk_single_ask ?(ask_id = "ask-single-1") ?(keeper = "alpha")
    ?(allow_free_text = true) () : Wire_approvals.ask_row =
  {
    ask_id;
    keeper;
    asked_at = 1710000000.0;
    context = Some "Review deployment strategy before applying.";
    questions =
      [
        {
          question_id = "q-deploy";
          header = "Deployment";
          prompt = "Which rollout path should we use?";
          mode = Wire_approvals.Ask_single;
          allow_free_text;
          free_text_hint = Some "Custom rollout notes";
          choices =
            [
              mk_ask_choice ~description:"Gradual 10% rollout" "canary"
                "Canary first";
              mk_ask_choice ~description:"Direct full rollout" "full"
                "Full rollout";
              mk_ask_choice "hold" "Hold release";
            ];
        };
      ];
    resolution = Wire_approvals.Ask_open;
    viewer_can_answer = true;
  }

let mk_multi_question_ask () : Wire_approvals.ask_row =
  {
    ask_id = "ask-multi-q";
    keeper = "alpha";
    asked_at = 1710000010.0;
    context = Some "Multi-step release confirmation.";
    questions =
      [
        {
          question_id = "q1";
          header = "Environment";
          prompt = "Target environment?";
          mode = Wire_approvals.Ask_single;
          allow_free_text = false;
          free_text_hint = None;
          choices =
            [
              mk_ask_choice "staging" "Staging";
              mk_ask_choice "prod" "Production";
            ];
        };
        {
          question_id = "q2";
          header = "Checks";
          prompt = "Select verification gates (multi-select or custom note):";
          mode = Wire_approvals.Ask_multi;
          allow_free_text = true;
          free_text_hint = Some "Enter custom verification notes";
          choices =
            [
              mk_ask_choice "lint" "Lint";
              mk_ask_choice "unit" "Unit tests";
              mk_ask_choice "smoke" "Smoke check";
            ];
        };
        {
          question_id = "q3";
          header = "Notes";
          prompt = "Optional release note?";
          mode = Wire_approvals.Ask_single;
          allow_free_text = true;
          free_text_hint = None;
          choices = [ mk_ask_choice "auto" "Auto-generate" ];
        };
      ];
    resolution = Wire_approvals.Ask_open;
    viewer_can_answer = true;
  }
