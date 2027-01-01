open Masc_tui_core
open Masc_tui_term
open Masc_tui_keymap
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_screens_ops

(* A measured context reading: [ratio] of a 200k-token window. *)
let operation_provenance id transcript_slot =
  let open Keeper_chat_delivery_identity in
  match Request_id.of_string id with
  | Ok id -> Some { delivery_key = Operation id; transcript_slot }
  | Error error -> Alcotest.fail error

let measured_context ratio : Wire_keepers_roster.context_reading =
  Wire_keepers_roster.Context_measured
    {
      ratio = Some ratio;
      tokens = Float.to_int (ratio *. 200_000.0);
      window = Some 200_000;
      absolute_turn = None;
      measured_at_unix = None;
    }

let grid_row_text (grid : Cell_grid.t) ~y =
  let buf = Buffer.create (Cell_grid.cols grid) in
  for x = 0 to Cell_grid.cols grid - 1 do
    let cell = Cell_grid.get grid ~x ~y in
    match cell.glyph with
    | Cell_grid.Empty -> Buffer.add_char buf ' '
    | Cell_grid.Ascii ch -> Buffer.add_char buf ch
    | Cell_grid.Braille mask ->
        Buffer.add_string buf (Cell_grid.braille_utf8 mask)
    | Cell_grid.Utf8 s -> Buffer.add_string buf s
    | Cell_grid.Continuation -> ()
  done;
  Buffer.contents buf

let grid_all_text (grid : Cell_grid.t) =
  let rows = List.init (Cell_grid.rows grid) (fun y -> grid_row_text grid ~y) in
  String.concat "\n" rows

let non_empty_row_count (grid : Cell_grid.t) =
  let count = ref 0 in
  for y = 0 to Cell_grid.rows grid - 1 do
    let row = String.trim (grid_row_text grid ~y) in
    if String.length row > 0 then incr count
  done;
  !count

let contains_sub ~needle haystack =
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

let has_any_hyperlink (grid : Cell_grid.t) =
  let found = ref false in
  for y = 0 to Cell_grid.rows grid - 1 do
    for x = 0 to Cell_grid.cols grid - 1 do
      let cell = Cell_grid.get grid ~x ~y in
      if cell.style.hyperlink_id > 0 then found := true
    done
  done;
  !found

(* Two grids that show the same glyphs in the same styles. *)
let grids_draw_the_same (a : Cell_grid.t) (b : Cell_grid.t) =
  Int.equal (Cell_grid.cols a) (Cell_grid.cols b)
  && Int.equal (Cell_grid.rows a) (Cell_grid.rows b)
  &&
  let cells = Cell_grid.cols a * Cell_grid.rows a in
  let rec loop i =
    i >= cells
    ||
    let ca = Cell_grid.get_linear a i in
    let cb = Cell_grid.get_linear b i in
    ( Cell_grid.glyph_equal ca.glyph cb.glyph
      && Int.equal ca.width cb.width
      && Style.equal ca.style cb.style )
    && loop (i + 1)
  in
  loop 0

(* --- Rich Deterministic Fixture Model --- *)

let now_mono = Clock.Mono.of_ns 10_000_000_000L
let now_unix = 1_795_200_000.0

let sample_keepers : Wire_keepers_roster.keeper_summary list =
  [
    {
      name = "e-masc-the-leader";
      group = Some "MASC Core Eng";
      company = "MASC Core Eng";
      health = Wire_keepers_roster.Keeper_healthy;
      paused = false;
      keepalive_running = true;
      activation_mode = Wire_keepers_roster.Activation_autonomous;
      runtime = Wire_keepers_roster.Runs_on "sonnet-med-cascade";
      model_id = Some "claude-sonnet-4-6";
      current_task_id = Some "task-3898";
      context = Observed.known ~observed_at:now_mono (measured_context 0.48);
      total_turns = Observed.known ~observed_at:now_mono 412;
      last_turn_at_unix = Some (now_unix -. 45.0);
      active_turn = None;
    };
    {
      name = "wkbl-growth";
      group = Some "WKBL Startup";
      company = "WKBL Startup";
      health = Wire_keepers_roster.Keeper_failing;
      paused = false;
      keepalive_running = true;
      activation_mode = Wire_keepers_roster.Activation_autonomous;
      runtime = Wire_keepers_roster.Runs_on "gpt-6.2-sol";
      model_id = Some "gpt-6.2-sol";
      current_task_id = Some "task-3215";
      context = Observed.known ~observed_at:now_mono (measured_context 0.44);
      total_turns = Observed.known ~observed_at:now_mono 288;
      last_turn_at_unix = Some (now_unix -. 240.0);
      active_turn =
        Some
          {
            lane = Wire_keeper_turns.Lane_task;
            turn_ref = None;
            started_at_unix = now_unix -. 240.0;
            interrupt_token = "tok-wkbl-1";
            preview_observed_through = None;
            preview = None;
          };
    };
    {
      name = "code-reviewer";
      group = Some "Code Review Family";
      company = "Code Review Family";
      health = Wire_keepers_roster.Keeper_working;
      paused = false;
      keepalive_running = true;
      activation_mode = Wire_keepers_roster.Activation_on_demand;
      runtime = Wire_keepers_roster.Runs_on "glm-5-3";
      model_id = Some "glm-5-3";
      current_task_id = Some "task-3900";
      context = Observed.known ~observed_at:now_mono (measured_context 0.62);
      total_turns = Observed.known ~observed_at:now_mono 520;
      last_turn_at_unix = Some (now_unix -. 12.0);
      active_turn =
        Some
          {
            lane = Wire_keeper_turns.Lane_verification;
            turn_ref = None;
            started_at_unix = now_unix -. 12.0;
            interrupt_token = "tok-cr-1";
            preview_observed_through = None;
            preview = None;
          };
    };
    {
      name = "music-sensei";
      group = Some "Creative / R&D";
      company = "Creative / R&D";
      health = Wire_keepers_roster.Keeper_paused;
      paused = true;
      keepalive_running = false;
      activation_mode = Wire_keepers_roster.Activation_manual;
      runtime = Wire_keepers_roster.Runs_on "local-qwen";
      model_id = None;
      current_task_id = None;
      context = Observed.unreported;
      total_turns = Observed.known ~observed_at:now_mono 44;
      last_turn_at_unix = None;
      active_turn = None;
    };
  ]

let sample_goals : Wire_goals.goal list =
  [
    {
      id = "goal-overhaul";
      node_id = "node-goal-overhaul";
      title = "MASC Core Architecture Overhaul";
      phase = Wire_goals.Executing;
      priority = 1;
      due_date = Some "2026-12-01";
      measure = "3 Native Stacks merged and verified on main";
      procedure =
        "Inspect board:p-55f0c859abcdef and github:jeong-sik/masc/pulls confirming all stacks pass review.";
      criterion_revision = Some "rev-2";
      measurement = Masc_tui_protocol.Wire_goals.Measurement_not_recorded;
      criterion_verdict = Wire_goals.Criterion_valid;
      last_review_note = Some "Stacks 1 and 2 merged cleanly";
      last_review_at = Some "2026-11-21T18:00:00Z";
      proof = Wire_goals.Proof_idle;
      created_at = Some "2026-11-18T00:00:00Z";
      updated_at = Some "2026-11-21T19:00:00Z";
    };
    {
      id = "goal-runtime";
      node_id = "node-goal-runtime";
      title = "OpenAI gpt-6.2 Sol Runtime";
      phase = Wire_goals.Awaiting_confirmation;
      priority = 2;
      due_date = None;
      measure = "8/8 provider bindings passing probe";
      procedure = "Check board:p-991122334455 for final probe proof.";
      criterion_revision = Some "rev-1";
      measurement = Masc_tui_protocol.Wire_goals.Measurement_not_recorded;
      criterion_verdict = Wire_goals.Criterion_invalid "1 binding missing evidence";
      last_review_note = Some "Verifier refuted earlier run";
      last_review_at = Some "2026-11-21T17:00:00Z";
      proof = Wire_goals.Proof_idle;
      created_at = Some "2026-11-15T00:00:00Z";
      updated_at = Some "2026-11-21T17:30:00Z";
    };
    {
      id = "goal-tui-r6";
      node_id = "node-goal-tui-r6";
      title = "TUI V2 Round 6 Polish";
      phase = Wire_goals.Completed;
      priority = 3;
      due_date = None;
      measure = "Zero P0/P1 findings";
      procedure = "Verify release checklist";
      criterion_revision = Some "rev-3";
      measurement = Masc_tui_protocol.Wire_goals.Measurement_not_recorded;
      criterion_verdict = Wire_goals.Criterion_valid;
      last_review_note = None;
      last_review_at = None;
      proof = Wire_goals.Proof_idle;
      created_at = None;
      updated_at = None;
    };
  ]

let sample_tasks : Wire_tasks.task list =
  [
    {
      id = "task-3898";
      title = "Clockwork fault isolation & 3-tier cache";
      description = Some "See board:p-55f0c859abcdef for design invariants.";
      priority = 1;
      status =
        Wire_tasks.AwaitingVerification
          {
            assignee = "e-masc-the-leader";
            started_at = "2026-11-20T09:15:00Z";
            submitted_at = "2026-11-21T18:45:00Z";
            verification_id = "verif-901";
          };
      goal_link = Wire_tasks.Linked "goal-overhaul";
      contract = None;
      created_at = Some "2026-11-20T09:00:00Z";
      updated_at = Some "2026-11-21T18:45:00Z";
      unanswered_rejection = None;
    };
    {
      id = "task-3899";
      title = "Unified persistent ACP v1 multi-runtime";
      description = Some "Implement persistent ACP channels.";
      priority = 1;
      status =
        Wire_tasks.Done
          {
            assignee = "code-reviewer";
            completed_at = "2026-11-21T12:00:00Z";
            notes = Some "All Alcotests green";
          };
      goal_link = Wire_tasks.Linked "goal-overhaul";
      contract = None;
      created_at = Some "2026-11-19T08:00:00Z";
      updated_at = Some "2026-11-21T12:00:00Z";
      unanswered_rejection = None;
    };
    {
      id = "task-3900";
      title = "Living evolutionary memory & Librarian v2";
      description = None;
      priority = 2;
      status =
        Wire_tasks.InProgress
          { assignee = "wkbl-growth"; started_at = "2026-11-21T11:30:00Z" };
      goal_link = Wire_tasks.Unlinked;
      contract = None;
      created_at = Some "2026-11-21T11:00:00Z";
      updated_at = Some "2026-11-21T18:00:00Z";
      unanswered_rejection = None;
    };
    {
      id = "task-3901";
      title = "Audit unlinked backlog tasks";
      description = None;
      priority = 3;
      status = Wire_tasks.Todo;
      goal_link = Wire_tasks.Unlinked;
      contract = None;
      created_at = None;
      updated_at = None;
      unanswered_rejection = None;
    };
  ]

let sample_verifications : Wire_verification.verification_request list =
  [
    {
      request_id = "verif-901";
      task_id = "task-3898";
      task_title = "Clockwork fault isolation & 3-tier cache";
      submitted_by = "e-masc-the-leader";
      created_at_unix = Some (now_unix -. 600.0);
      completion_contract = [ "Unit tests pass"; "No race conditions" ];
      required_artifacts = Ok [ "alcotest-report.txt"; "bench-proof.md" ];
      submitted_evidence = Wire_verification.Submitted [ "alcotest-report.txt: 42/42 PASS" ];
      evidence_projection_error = Some "bench-proof.md missing";
      review_observation =
        Some
          {
            state = Wire_verification.Review_rejected;
            detail = "Missing bench-proof.md artifact";
            actor = "verifier_exact";
          };
    };
  ]

let sample_schedules : Wire_schedules.schedule_row list =
  [
    {
      schedule_instance_id = "si-1";
      schedule_id = "sched-wkbl-daily";
      status = Wire_schedules.Sched_scheduled;
      source = "keeper.toml";
      due_at_unix = now_unix +. 3600.0;
      next_due_at_unix = Some (now_unix +. 3600.0);
      recurrence_kind = "cron";
      recurrence_summary = "daily 18:00";
      payload_kind = Some "prompt";
      payload_support = "supported";
      payload_target = Some "wkbl-growth";
      payload_keeper_name = Some "wkbl-growth";
      payload_summary = Some "Published daily traffic digest (3,120 visits)";
      last_wake_unix = Some (now_unix -. 86400.0);
      last_disposition = Wire_schedules.Wake_succeeded;
      observation = None;
    };
    {
      schedule_instance_id = "si-2";
      schedule_id = "sched-leader-patrol";
      status = Wire_schedules.Sched_failed;
      source = "keeper.toml";
      due_at_unix = now_unix -. 300.0;
      next_due_at_unix = None;
      recurrence_kind = "interval";
      recurrence_summary = "every 30m";
      payload_kind = Some "prompt";
      payload_support = "supported";
      payload_target = Some "e-masc-the-leader";
      payload_keeper_name = Some "e-masc-the-leader";
      payload_summary = Some "PR stack patrol check";
      last_wake_unix = Some (now_unix -. 300.0);
      last_disposition = Wire_schedules.Wake_failed (Some "GitHub API 503");
      observation = None;
    };
  ]

let sample_asks : Wire_approvals.ask_row list =
  [
    {
      ask_id = "ask-54340";
      keeper = "e-masc-the-leader";
      asked_at = now_unix -. 120.0;
      context = Some "Native Stack #54340 has 4/4 layers approved.";
      questions =
        [
          {
            question_id = "q1";
            header = "Merge Native Stack #54340?";
            prompt = "Check board:p-55f0c859abcdef and choose merge action.";
            mode = Wire_approvals.Ask_single;
            allow_free_text = true;
            free_text_hint = Some "Optional note";
            choices =
              [
                { choice_id = "c1"; label = "Merge now"; description = Some "Squash-merge full stack" };
                { choice_id = "c2"; label = "Hold"; description = Some "Wait for next window" };
                { choice_id = "c3"; label = "Request changes"; description = None };
              ];
          };
        ];
      resolution = Wire_approvals.Ask_open;
      viewer_can_answer = true;
    };
  ]

let sample_tool_approvals : Wire_approvals.held_tool_approval list =
  [
    {
      approval_id = "ta-1";
      tool_call_id = "tc-1";
      keeper = "wkbl-growth";
      tool = "bash_exec";
      args_preview = {|{"cmd":"dune build","api_key":"sk-live-secret999"}|};
      question = "Approve running build command inside remote SSH pool?";
      because = Some "Workspace write boundary";
      asked_at = now_unix -. 30.0;
      timeout_sec = Some 300.0;
      viewer_can_answer = true;
    };
  ]

let sample_candle_ledger : Wire_candle.candle_ledger =
  {
    ledger_state = Wire_candle.Ledger_present;
    total_events = 3;
    balance_error = None;
    policy_configuration = Wire_candle.Configuration_enabled;
    pricing_mode = "fixed";
    half_life = Wire_candle.Half_life_hours 168;
    issued_milli = "15000";
    burned_milli = "2600";
    circulating_milli = "12400";
    total_supply_milli = "12400";
    active_keepers = 2;
    diagnostics =
      {
        unattributed_count = 3;
        backlog_fenced_count = 3;
        zero_linked_tasks_goals = 2;
        held_windows_count = 0;
      };
    balances =
      [
        {
          keeper = "e-masc-the-leader";
          balance_milli = 10000;
          decayed_milli = "8400";
          last_event_unix = Some (now_unix -. 3600.0);
          owned_items = [ "golden-crown"; "lantern-badge" ];
        };
        {
          keeper = "code-reviewer";
          balance_milli = 5000;
          decayed_milli = "4000";
          last_event_unix = Some (now_unix -. 7200.0);
          owned_items = [ "monocle" ];
        };
      ];
    recent_events =
      [
        {
          seq = 1;
          at_unix = now_unix -. 7200.0;
          kind =
            Wire_candle.Candle_paid
              {
                goal_id = "goal-overhaul";
                total_milli = 10000;
                allocations =
                  [ { keeper = "e-masc-the-leader"; amount_milli = 10000; weight = 1 } ];
              };
        };
        {
          seq = 2;
          at_unix = now_unix -. 5400.0;
          kind =
            Wire_candle.Candle_equipped
              {
                keeper = "e-masc-the-leader";
                slot = Keeper_portrait_item.Head;
                choice = "golden-crown";
              };
        };
        {
          seq = 3;
          at_unix = now_unix -. 1800.0;
          kind =
            Wire_candle.Candle_unattributed
              {
                goal_id = "goal-tui-r6";
                reason = "backlog_fenced";
                observation = "0 linked tasks";
                diagnostic_hint = Some "Link tasks to Goal before completion";
              };
        };
      ];
  }

let sample_metrics_24h : Wire_infra.tool_metrics_24h =
  Wire_infra.Tools_measured
  {
    coverage = All_recorded;
    calls = 148;
    failures = 5;
    deferred = 0;
    p50_ms = Observed.known ~observed_at:now_mono 18.4;
    p95_ms = Observed.known ~observed_at:now_mono 94.2;
    max_ms = Observed.known ~observed_at:now_mono 410.0;
    failure_classes =
      {
        dependency_unavailable = 2;
        runtime_failure = 1;
        policy_rejection = 1;
        workflow_rejection = 1;
        unclassified = 0;
        operator_cancelled = 0;
      };
  }

let sample_sandboxes : Wire_infra.sandboxes_snapshot =
  {
    probe_state = Wire_infra.Probe_fresh now_unix;
    microvm_declared = 19;
    microvm_running = 15;
    microvm_sockets_present = 15;
    microvm_shim_mismatch = 1;
    ssh_pools_count = 2;
    ssh_keepers_count = 13;
    ssh_unbound_keepers_count = 0;
    ssh_active_sessions = Observed.known ~observed_at:now_mono 6;
    ssh_max_sessions = 24;
    docker_keepers_count = 0;
    microvm_guests =
      [
        {
          keeper = "e-masc-the-leader";
          backend = "apple_container";
          guest_name = "vm-leader";
          presence = Masc_tui_protocol.Sandboxes_graphql_t.Gp_running;
          agent_socket = Wire_infra.Socket_present { path_basename = Some "agent.sock" };
          shim_parity = Wire_infra.Shim_matched "v0.77.1";
          network_mode = Wire_infra.Net_policy;
          cpus = Observed.known ~observed_at:now_mono 4;
          memory_mib = Observed.known ~observed_at:now_mono 4096;
          volume = Wire_infra.Volume_declared "ext4-leader-ok";
          metrics_24h = sample_metrics_24h;
        };
      ];
    ssh_pools =
      [
        {
          pool_name = "apple-wkbl-team-runtime";
          host = "127.0.0.1";
          port = 22268;
          unix_user = "wkbl";
          remote_root = "/srv/wkbl";
          private_home = true;
          max_sessions = 8;
          active_sessions = Observed.known ~observed_at:now_mono 3;
          reachability =
            Wire_infra.Ssh_reachable { rtt_ms = 22.0; measured_at_unix = now_unix };
          accounts = [];
          keeper_sessions =
            [
              {
                keeper = "wkbl-growth";
                last_dispatch =
                  `Assoc [ ("tool", `String "git_status"); ("ms", `Int 42) ];
                metrics_24h = sample_metrics_24h;
              };
            ];
          metrics_24h = sample_metrics_24h;
        };
      ];
    ssh_unbound_keepers = [];
    docker_keepers = [];
    fleet_metrics_24h = sample_metrics_24h;
    volume_gc_report = None; cleanup = Tui_sandbox_fixture.no_cleanup;
    host_storage = None;
    unobserved_reasons = [];
  }

let sample_memory_diff =
  let open Tui_memory_diff_fixture in
  let fact ~id ~category ~heat ~hits =
    fact ~category ~id
      ~first_seen_unix:(now_unix -. 7200.0)
      ~retrieval:{ Wire_memory_diff.retrieval_count = hits; heat }
  in
  keeper_diff
    ~range:
      (range ~from_rev:3794 ~to_rev:3828
         ~from_unix:(now_unix -. 86400.0)
         ~to_unix:now_unix ())
    ~retrieval_heat:(heat ~warm:8 ~cold:3 ~never_retrieved:1 ~total_events:1186 12)
    ~total_facts_now:313
    ~revisions:[ { rev = 3828; at_unix = now_unix -. 600.0; added = 1; removed = 1 } ]
    ~writer_status:
      (Wire_memory_diff.Keeper_writer_active
         {
           keeper = "e-masc-the-leader";
           state = Wire_world_memory.Writer_open;
           available_act_tokens = [ "resume"; "adopt" ];
           snapshot_file = None;
         })
    [
      Wire_memory_diff.Fact_retracted
        (retraction ~id:"m3" ~at_rev:3822
           ~removed_by:Wire_memory_diff.Removed_by_librarian
           ~drop_reason:"superseded" "Legacy endpoint active");
      Wire_memory_diff.Fact_updated
        {
          relation = Wire_memory_diff.Revision;
          after_source = Wire_memory_diff.Same_commit;
          at_rev = Some 3825;
          at_unix = now_unix -. 3600.0;
          before =
            fact ~id:"m2-old" ~category:"lesson" ~heat:Wire_memory_diff.Heat_warm
              ~hits:4 "Run full local dune build before push";
          after =
            fact ~id:"m2-new" ~category:"lesson" ~heat:Wire_memory_diff.Heat_warm
              ~hits:5 "Use targeted minimal checks per constitution";
        };
      Wire_memory_diff.Fact_added
        {
          fact =
            fact ~id:"m1" ~category:"constraint" ~heat:Wire_memory_diff.Heat_hot
              ~hits:12 "Check full Native Stack draft/approval state before ready";
        };
    ]

let sample_keeper_schema ~name : Wire_config.config_schema =
  {
    target = Wire_config.Target_keeper name;
    keeper = Some name;
    file_exists = true;
    file_sha256 = "abc123";
    sections =
      [
        {
          id = "keeper";
          category = Wire_config.Cat_keepers_companies;
          title = "Keeper";
          fields =
            [
              {
                table = "keeper";
                key = "group";
                full_key = "keeper.group";
                label = "Company Group";
                env = None;
                description = Some "Operational company grouping";
                kind = Wire_config.Field_string;
                value = Wire_config.Val_string "MASC Core Eng";
                default_value = None;
                provenance = Wire_config.Prov_keeper;
                value_state = Wire_config.Written_unshipped;
                shipped_value = None;
                reload_scope = Wire_config.Hot_reload;
                secret = false;
                writable = true;
              };
              {
                table = "keeper";
                key = "activation";
                full_key = "keeper.activation";
                label = "Activation";
                env = None;
                description = None;
                kind =
                  Wire_config.Field_enum
                    [ "autonomous"; "on_demand"; "manual" ];
                value = Wire_config.Val_string "autonomous";
                default_value = None;
                provenance = Wire_config.Prov_keeper;
                value_state = Wire_config.Written_unshipped;
                shipped_value = None;
                reload_scope = Wire_config.Next_turn;
                secret = false;
                writable = true;
              };
              {
                table = "keeper";
                key = "github_token";
                full_key = "keeper.github_token";
                label = "GitHub Token";
                env = Some "KEEPER_GH_PAT";
                description = None;
                kind = Wire_config.Field_secret;
                value =
                  Wire_config.Val_secret
                    {
                      configured = true;
                      source = Wire_config.Secret_env "KEEPER_GH_PAT";
                    };
                default_value = None;
                provenance = Wire_config.Prov_env_override;
                value_state = Wire_config.Inherited;
                shipped_value = None;
                reload_scope = Wire_config.Restart_required;
                secret = true;
                writable = false;
              };
            ];
        };
      ];
  }

let make_populated_model ~cols ~rows ~lang =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang () in
  let fleet =
    m0.fleet
    |> Fleet_roster.apply_keepers ~observed_at:now_mono sample_keepers
    |> Fleet_roster.select_keeper "e-masc-the-leader"
    |> Fleet_chat_stream.apply_chat_history ~observed_at:now_mono
         ~keeper:"e-masc-the-leader"
         {
           messages =
             [
               {
                 id = "msg-1";
                 role = Wire_chat_history.Role_system;
                 content = "3-Stack Native Overhaul started";
                 ts_unix = now_unix -. 900.0;
                 turn_ref = None;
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
                 id = "msg-2";
                 role = Wire_chat_history.Role_user;
                 content = "Check stack #54340 verification status";
                 ts_unix = now_unix -. 300.0;
                 turn_ref = Some "t-100";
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
                 id = "msg-3";
                 role = Wire_chat_history.Role_tool;
                 content = "3 files (+45 -12)";
                 ts_unix = now_unix -. 280.0;
                 turn_ref = Some "t-100";
                 model_used = None;
                 tool_call_id = Some "tc-99";
                 tool_call_name = Some "git_diff";
                 execution_id = None;
                 provenance = None;
                 failure_kind = None;
                 thinking = None;
                 retained_images = [];
                 tool_meta = None;
                 trace_tools = [];
               };
               {
                 id = "msg-4";
                 role = Wire_chat_history.Role_assistant;
                 content =
                   "All 4 layers are approved.\n```ocaml\nlet ready = true\n```";
                 ts_unix = now_unix -. 240.0;
                 turn_ref = Some "t-100";
                 model_used = Some "claude-sonnet-4-6";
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
    |> Fleet_chat_stream.start_chat_stream ~keeper:"e-masc-the-leader"
         ~request_id:"req-live-1"
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"e-masc-the-leader"
         ~request_id:"req-live-1"
         (Wire_chat_stream.Chunk_thinking_delta
            { operation_id = Some "op-1"; delta = "Checking head commit and approvals...";
              owner = { Wire_chat_journal.content_generation = 0; stream_scope = 0 } })
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"e-masc-the-leader"
         ~request_id:"req-live-1"
         (Wire_chat_stream.Chunk_tool_start
            {
              operation_id = Some "op-1";
              tool_use_id = "tu-1";
              provider_tool_call_id = None;
              stream_scope = None;
              tool_name = "gh_pr_view";
              args_preview = Some "#54340";
            })
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"e-masc-the-leader"
         ~request_id:"req-live-1"
         (Wire_chat_stream.Chunk_tool_end
            {
              operation_id = Some "op-1";
              tool_use_id = "tu-1";
              tool_name = Some "gh_pr_view";
              execution_id = None;
              ok = Some true;
              output_preview = Some "state=OPEN reviewDecision=APPROVED";
            })
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"e-masc-the-leader"
         ~request_id:"req-live-1"
         (Wire_chat_stream.Chunk_text_delta
            {
              operation_id = Some "op-1";
              delta = "Confirmed head SHA matches.";
              owner = Wire_chat_journal.Server_text;
            })
  in
  let fleet =
    Fleet_roster.apply_shell ~observed_at:now_mono
      {
        generated_at_unix = Some now_unix;
        project = Some "masc";
        version = Some "0.77.1";
        scorecard_24h =
          {
            tasks_done_24h = Observed.known ~observed_at:now_mono 34;
            tasks_done_total = Observed.known ~observed_at:now_mono 707;
            tasks_in_progress = Observed.known ~observed_at:now_mono 12;
            tasks_claimed = Observed.known ~observed_at:now_mono 4;
            tasks_awaiting_verification = Observed.known ~observed_at:now_mono 2;
            tasks_todo = Observed.known ~observed_at:now_mono 18;
            tasks_cancelled = Observed.known ~observed_at:now_mono 1;
            verifications_passed_24h = Observed.known ~observed_at:now_mono 31;
            verifications_rejected_24h = Observed.known ~observed_at:now_mono 3;
            board_posts_24h = Observed.known ~observed_at:now_mono 19;
            turns_coverage = Observed.unreported;
            turns_24h = Observed.known ~observed_at:now_mono 412;
            cost_24h_usd = Observed.known ~observed_at:now_mono 108.78;
          };
        tasks_done_24h_by_assignee = Some [ ("e-masc-the-leader", 34) ];
        groups = Some [];
      }
      fleet
  in
  (* Add an honest pending transmission in Drafts for e-masc-the-leader *)
  let drafts =
    m0.drafts
    |> Drafts.set_active_keeper "e-masc-the-leader"
    |> Drafts.insert_text "Proceed with merge after checks"
  in
  let drafts =
    match
      Drafts.enqueue_submission ~now:now_mono ~keeper:"e-masc-the-leader"
        ~mode:Drafts.Mode_steer drafts
    with
    | Some (d, tx) -> Drafts.mark_sending ~now:now_mono ~request_id:tx.request_id d
    | None -> drafts
  in
  (* Add resolved historical incidents on healthy keeper e-masc-the-leader *)
  let incidents, _ =
    Incidents.push ~occurred_at_unix:(now_unix -. 14400.0)
      ~source:(Health.Source_keeper "e-masc-the-leader")
      ~summary:(Say.make ~ko:"12시간 전 메모리 타임아웃 복구" ~en:"12h ago memory timeout recovered")
      ~detail:"transient timeout recovered"
      ~status:Health.Resolved m0.incidents
  in
  let incidents, _ =
    Incidents.push ~occurred_at_unix:(now_unix -. 7200.0)
      ~source:(Health.Source_keeper "e-masc-the-leader")
      ~summary:(Say.make ~ko:"과거 429 재시도" ~en:"Past 429 retry")
      ~detail:"retried cleanly" ~status:Health.Retried incidents
  in
  let work =
    m0.work
    |> Work_store.apply_planning ~observed_at:now_mono
         (Tui_planning_fixture.snapshot ~goals:sample_goals ~tasks:sample_tasks)
    |> Work_store.apply_verifications ~observed_at:now_mono sample_verifications
    |> Work_store.apply_schedules ~observed_at:now_mono (sample_schedules, None)
    |> Work_store.apply_asks ~observed_at:now_mono sample_asks
    |> Work_store.apply_tool_approvals ~observed_at:now_mono sample_tool_approvals
    |> Work_store.apply_candle_ledger ~observed_at:now_mono sample_candle_ledger
    |> Work_store.record_decision ~at_unix:(now_unix -. 1800.0)
         ~kind:Work_store.Decision_ask_answered ~target_id:"ask-prev-1"
         ~keeper:(Some "code-reviewer") ~summary:"Approved PR #54339"
  in
  let knowledge =
    m0.knowledge
    |> Knowledge_memory_store.set_memory_diff ~keeper:(Some "e-masc-the-leader")
         ~window:Knowledge_state.Window_24h
         (Observed.known ~observed_at:now_mono sample_memory_diff)
    |> Knowledge_board_store.apply_board ~observed_at:now_mono
         {
           posts =
             [
               {
                 id = "p-55f0c859";
                 node_id = "node-p-55f0c859";
                 title = "3-Stack Native Overhaul";
                 body = "Kickoff";
                 author = "e-masc-the-leader";
                 hearth = Some "ops";
                 post_kind = Some Wire_board.Automation_post;
                 visibility = Some Wire_board.Vis_internal;
                 created_at_unix = now_unix -. 900.0;
                 updated_at_unix = None;
                 score = 5;
                 comment_count = 3;
                 author_karma = Observed.known ~observed_at:now_mono 42;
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
  let infra =
    m0.infra
    |> Infra_store.apply_sandboxes ~observed_at:now_mono sample_sandboxes
    |> Infra_store.apply_log_snapshot
         [
           {
             seq = 1;
             ts = "19:55:01";
             level = Wire_infra.Log_info;
             source = "sandbox";
             module_name = "apple_container";
             message = "agent.sock healthy";
             keeper = Some "e-masc-the-leader";
             turn_id = Some 412;
             category = Some "sandbox";
             details = `Null;
           };
           {
             seq = 2;
             ts = "19:56:10";
             level = Wire_infra.Log_warn;
             source = "sandbox";
             module_name = "remote_ssh";
             message = "reconnecting channel";
             keeper = Some "wkbl-growth";
             turn_id = Some 288;
             category = Some "sandbox";
             details = `Null;
           };
         ]
  in
  let config =
    m0.config
    |> Config_store.set_target (Wire_config.Target_keeper "e-masc-the-leader")
    |> Config_store.apply_schema ~observed_at:now_mono
         (sample_keeper_schema ~name:"e-masc-the-leader")
    |> Config_store.stage_patch ~full_key:"keeper.group"
         (Wire_config.Set_scalar
            { table = "keeper"; key = "group"; value = "MASC Platform" })
    |> Config_store.apply_patch_response ~dry_run:true ~ops:[]
         {
           applied = false;
           dry_run = true;
           target = "keepers/e-masc-the-leader.toml";
           changed = true;
           before_sha256 = "abc123";
           new_sha256 = "def456";
           snapshot_id = None;
           snapshot_path = None;
           reload_scope = Wire_config.Hot_reload;
           diff_hunks =
             [
               {
                 old_start = 1;
                 old_count = 1;
                 new_start = 1;
                 new_count = 1;
                 header = "@@ -1,1 +1,1 @@";
                 lines =
                   [ "-group = \"MASC Core Eng\""; "+group = \"MASC Platform\"" ];
               };
             ];
           validation_warnings = [];
         }
  in
  { m0 with fleet; drafts; incidents; work; knowledge; infra; config }
  |> Model.rebuild_attention

let render_to_grid ~cols ~rows fn =
  let grid = Cell_grid.create ~cols ~rows in
  let cache = Card.Cache.create () in
  let rect = Rect.make ~x:0 ~y:0 ~w:cols ~h:rows in
  fn ~cache ~rect grid;
  grid

(* --- Tests --- *)

let test_keeper_files_retains_the_answer_and_the_failure () =
  let module Files = Keeper_changes_store in
  let cols = 110 and keeper = "alpha" and folder = "checkout-87" in
  let failed reason previous =
    let failure = Observed.failure ~reason ~retryable:true ~at:now_mono in
    Observed.settle (Observed.answer_failed failure) previous in
  let answer data =
    Observed.settle (Observed.answer ~observed_at:now_mono data) Observed.unreported in
  let scan : Wire_keeper_git_changes.work_folders =
    { complete = true; folders = [ { path = folder; head = Branch "branch-21" } ] } in
  let clean : Wire_keeper_git_changes.folder_changes =
    { root = folder; uncommitted = { files = []; total = 0; withheld = 0 };
      committed = Since_unknown } in
  let changed : Wire_keeper_git_changes.folder_changes =
    { clean with uncommitted = {
        files = [ { path = folder ^ "/target-85.ml"; change = Tracked Modified } ];
        total = 1; withheld = 0 } } in
  let exercise lang =
    let model = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows:24 ~lang () in
    let theme = Ops_common.theme_of_model model in
    let paint ?(rows = 14) ?(delta = 0) checkouts changes =
      let state =
        { Files.empty with
          checkouts = Files.String_map.singleton keeper { Files.slot = checkouts; generation = 1 };
          changes = Files.Folder_map.singleton { Files.Folder_key.keeper; folder }
            { Files.slot = changes; generation = 1 };
          max_generation = 1 } in
      let opened, _ = Files.toggle_folder ~keeper ~folder state in
      let keeper_changes = Files.move_selection ~keeper ~delta opened in
      let model = { model with keeper_changes } in
      render_to_grid ~cols ~rows (fun ~cache:_ ~rect grid ->
          Keeper_files_view.render_files_tab grid ~rect ~theme ~model ~name:keeper)
    in
    let reports grid reason =
      let critical = Color.of_rgb (Theme.status_color theme Theme.Status_critical) in
      List.exists (fun y ->
          contains_sub ~needle:reason (grid_row_text grid ~y)
          && List.exists (fun x ->
              Color.equal (Cell_grid.get grid ~x ~y).style.fg critical)
               (List.init cols Fun.id))
        (List.init (Cell_grid.rows grid) Fun.id) in
    let no_folders = answer { scan with folders = [] } in
    let gone = paint (failed "failure-608" no_folders) Observed.unreported in
    Alcotest.(check bool) "old empty checkout scan exposes the new failure" true
      (reports gone "failure-608");
    let old_clean = paint (answer scan) (failed "failure-217" (answer clean)) in
    Alcotest.(check bool) "clean working tree cannot hide a failed refresh" true
      (reports old_clean "failure-217");
    let previous = failed "failure-102" (answer scan) in
    let small = paint ~rows:2 ~delta:1 previous (answer changed) in
    Alcotest.(check bool) "scan failure remains visible over scrolled rows" true
      (reports small "failure-102");
    Alcotest.(check bool) "selection remains on the file under the warning" true
      (contains_sub ~needle:"target-85.ml" (grid_all_text small));
    let recovered = paint ~rows:2 ~delta:1 (answer scan) (answer changed) in
    Alcotest.(check bool) "successful refresh clears the failure" false
      (reports recovered "failure-102");
    Alcotest.(check bool) "selection is still visible after recovery" true
      (contains_sub ~needle:"target-85.ml" (grid_all_text recovered)) in
  List.iter exercise [ Say.Lang_ko; Say.Lang_en ]

let test_keeper_dive_all_tabs () =
  let viewports = [ (140, 40); (90, 28) ] in
  let langs = [ Say.Lang_ko; Say.Lang_en ] in
  List.iter
    (fun (cols, rows) ->
      List.iter
        (fun lang ->
          let m = make_populated_model ~cols ~rows ~lang in
          List.iter
            (fun tab ->
              let m_tab =
                match tab with
                | Nav.Keeper_memory ->
                    {
                      m with
                      knowledge =
                        Knowledge_memory_store.set_memory_view_mode
                          Knowledge_state.View_diff m.knowledge;
                    }
                | Nav.Keeper_chat
                | Nav.Keeper_trace
                | Nav.Keeper_work_sandbox
                | Nav.Keeper_files
                | Nav.Keeper_config
                | Nav.Keeper_identity ->
                    m
              in
              let grid =
                render_to_grid ~cols ~rows
                  (Screen_keepers.render_dive ~name:"e-masc-the-leader" ~tab ~model:m_tab)
              in
              let populated = non_empty_row_count grid in
              Alcotest.(check bool)
                (Printf.sprintf "Keeper Dive %dx%d populated" cols rows)
                true (populated >= 8);
              let text = grid_all_text grid in
              match tab with
              | Nav.Keeper_chat ->
                  Alcotest.(check bool) "shows tool card" true
                    (contains_sub ~needle:"gh_pr_view" text)
              | Nav.Keeper_trace -> ()
              | Nav.Keeper_memory ->
                  Alcotest.(check bool) "shows before->after updated lesson" true
                    (contains_sub ~needle:"constitution" text)
              | Nav.Keeper_work_sandbox ->
                  Alcotest.(check bool) "shows assigned task" true
                    (contains_sub ~needle:"task-3898" text);
                  Alcotest.(check bool) "shows microVM guest in sandbox summary" true
                    (contains_sub ~needle:"apple_container" text)
              | Nav.Keeper_files -> ()
              | Nav.Keeper_config ->
                  Alcotest.(check bool) "never leaks raw secret" false
                    (contains_sub ~needle:"sk-live" text);
                  Alcotest.(check bool) "shows TOML diff preview" true
                    (contains_sub ~needle:"MASC Platform" text)
              | Nav.Keeper_identity -> ())
            Nav.all_keeper_tabs)
        langs)
    viewports

let test_work_all_subtabs () =
  let viewports = [ (140, 40); (90, 28) ] in
  let langs = [ Say.Lang_ko; Say.Lang_en ] in
  List.iter
    (fun (cols, rows) ->
      List.iter
        (fun lang ->
          let m = make_populated_model ~cols ~rows ~lang in
          List.iter
            (fun tab ->
              let m_tab = { m with work = Work_store.set_tab tab m.work } in
              let grid =
                render_to_grid ~cols ~rows (Screen_work.render ~model:m_tab)
              in
              let populated = non_empty_row_count grid in
              Alcotest.(check bool)
                (Printf.sprintf "Work tab %dx%d populated (got %d)" cols rows populated)
                true (populated >= 10);
              let text = grid_all_text grid in
              match tab with
              | Nav.Work_pipeline ->
                  Alcotest.(check bool) "zero raw board:p-... strings" false
                    (contains_sub ~needle:"board:p-55f0c859" text);
                  Alcotest.(check bool) "interned OSC 8 hyperlinks" true
                    (has_any_hyperlink grid)
              | Nav.Work_tasks -> ()
              | Nav.Work_schedules ->
                  Alcotest.(check bool) "shows schedule output summary" true
                    (contains_sub ~needle:"wkbl-growth" text
                     || contains_sub ~needle:"sched-" text)
              | Nav.Work_inbox ->
                  (* Top urgency item is Held Tool Approval with Json_tree redacting secret *)
                  Alcotest.(check bool) "redacts secret inside tool args Json_tree" false
                    (contains_sub ~needle:"sk-live-secret999" text);
                  Alcotest.(check bool) "shows bash_exec tool" true
                    (contains_sub ~needle:"bash_exec" text)
              | Nav.Work_candle_scorecard ->
                  Alcotest.(check bool) "shows localized backlog hold" true
                    (contains_sub ~needle:"백로그 보류" text
                     || contains_sub ~needle:"backlog hold" text)
              | Nav.Work_harness -> ())
            Nav.all_work_tabs)
        langs)
    viewports

let count_sub ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  if n = 0 || n > h then 0
  else
    let rec loop i acc =
      if i + n > h then acc
      else if String.equal (String.sub haystack i n) needle then
        loop (i + n) (acc + 1)
      else loop (i + 1) acc
    in
    loop 0 0

let test_p1_scope_mismatch_memory_and_config () =
  let m = make_populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  (* Memory diff in model is scoped to e-masc-the-leader; viewing wkbl-growth MUST NOT leak leader's facts or acts *)
  let mem_grid =
    render_to_grid ~cols:140 ~rows:40
      (Screen_keepers.render_dive ~name:"wkbl-growth" ~tab:Nav.Keeper_memory
         ~model:m)
  in
  let mem_txt = grid_all_text mem_grid in
  Alcotest.(check bool) "scope mismatch hides other keeper facts" false
    (contains_sub ~needle:"Check full Native Stack" mem_txt);
  Alcotest.(check bool) "scope mismatch hides other keeper counts" false
    (contains_sub ~needle:"313 facts" mem_txt);
  Alcotest.(check bool) "scope mismatch hides other keeper writer acts" false
    (contains_sub ~needle:"[resume]" mem_txt);
  Alcotest.(check bool) "scope mismatch shows awaiting notice for wkbl-growth" true
    (contains_sub ~needle:"wkbl-growth" mem_txt);
  (* Config in model is Target_keeper e-masc-the-leader with 1 staged patch + dry_run diff; viewing wkbl-growth MUST NOT bleed dirty_n or diff *)
  let cfg_grid =
    render_to_grid ~cols:140 ~rows:40
      (Screen_keepers.render_dive ~name:"wkbl-growth" ~tab:Nav.Keeper_config
         ~model:m)
  in
  let cfg_txt = grid_all_text cfg_grid in
  Alcotest.(check bool) "cross-target config hides other keeper dry-run diff" false
    (contains_sub ~needle:"MASC Platform" cfg_txt);
  (* Secret field with secret=false & kind=Field_secret + Set_scalar staged op MUST stay masked *)
  let sec_schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_keeper "wkbl-growth";
      keeper = Some "wkbl-growth";
      file_exists = true;
      file_sha256 = "sha-sec";
      sections =
        [
          {
            id = "sec";
            category = Wire_config.Cat_keepers_companies;
            title = "Secrets";
            fields =
              [
                {
                  table = "keeper";
                  key = "api_token";
                  full_key = "keeper.api_token";
                  label = "API Token";
                  env = None;
                  description = None;
                  kind = Wire_config.Field_secret;
                  value =
                    Wire_config.Val_secret
                      { configured = true; source = Wire_config.Secret_inline_redacted };
                  default_value = None;
                  provenance = Wire_config.Prov_keeper;
                  value_state = Wire_config.Written_unshipped;
                  shipped_value = None;
                  reload_scope = Wire_config.Restart_required;
                  secret = false;
                  writable = false;
                };
              ];
          };
        ];
    }
  in
  let sec_cfg =
    Config_store.empty
    |> Config_store.set_target (Wire_config.Target_keeper "wkbl-growth")
    |> Config_store.apply_schema ~observed_at:now_mono sec_schema
    |> Config_store.stage_patch ~full_key:"keeper.api_token"
         (Wire_config.Set_scalar
            { table = "keeper"; key = "api_token"; value = "ghp_SHOULD_NOT_LEAK" })
  in
  let m_sec = { m with config = sec_cfg } in
  let sec_grid =
    render_to_grid ~cols:140 ~rows:40
      (Screen_keepers.render_dive ~name:"wkbl-growth" ~tab:Nav.Keeper_config
         ~model:m_sec)
  in
  let sec_txt = grid_all_text sec_grid in
  Alcotest.(check bool) "Field_secret staged Set_scalar never leaks plaintext" false
    (contains_sub ~needle:"ghp_SHOULD_NOT_LEAK" sec_txt)

let test_transcript_scroll_window_and_row_zero_reachability () =
  let check label ~total ~rect_h ~scroll ~exp_start ~exp_visible ~exp_hidden =
    let win = Keeper_transcript_rows.scroll_window ~total ~rect_h ~scroll in
    Alcotest.(check (triple int int int))
      label
      (exp_start, exp_visible, exp_hidden)
      (win.start, win.visible, win.hidden_below)
  in
  (* total = 20, rect_h = 10 -> max_scroll = 10 *)
  check "scroll=0 bottom flush" ~total:20 ~rect_h:10 ~scroll:0
    ~exp_start:10 ~exp_visible:10 ~exp_hidden:0;
  check "scroll=1 moves top immediately & shows cue" ~total:20 ~rect_h:10 ~scroll:1
    ~exp_start:9 ~exp_visible:9 ~exp_hidden:2;
  check "scroll=max_scroll reaches Row 0" ~total:20 ~rect_h:10 ~scroll:10
    ~exp_start:0 ~exp_visible:9 ~exp_hidden:11;
  check "scroll>max_scroll clamps at Row 0" ~total:20 ~rect_h:10 ~scroll:99
    ~exp_start:0 ~exp_visible:9 ~exp_hidden:11;
  check "scroll<0 clamps at bottom" ~total:20 ~rect_h:10 ~scroll:(-5)
    ~exp_start:10 ~exp_visible:10 ~exp_hidden:0;
  (* total = rect_h + 1 *)
  check "total=rect_h+1 scroll=0" ~total:11 ~rect_h:10 ~scroll:0
    ~exp_start:1 ~exp_visible:10 ~exp_hidden:0;
  check "total=rect_h+1 scroll=1 reaches Row 0" ~total:11 ~rect_h:10 ~scroll:1
    ~exp_start:0 ~exp_visible:9 ~exp_hidden:2;
  (* rect_h = 1: no follow cue steals the single row *)
  check "rect_h=1 scroll=0" ~total:5 ~rect_h:1 ~scroll:0
    ~exp_start:4 ~exp_visible:1 ~exp_hidden:0;
  check "rect_h=1 scroll=1" ~total:5 ~rect_h:1 ~scroll:1
    ~exp_start:3 ~exp_visible:1 ~exp_hidden:1;
  check "rect_h=1 scroll=max" ~total:5 ~rect_h:1 ~scroll:4
    ~exp_start:0 ~exp_visible:1 ~exp_hidden:4;
  (* Short content & empty bounds *)
  check "total<=rect_h" ~total:5 ~rect_h:10 ~scroll:3
    ~exp_start:0 ~exp_visible:5 ~exp_hidden:0;
  check "empty total" ~total:0 ~rect_h:10 ~scroll:0
    ~exp_start:0 ~exp_visible:0 ~exp_hidden:0;
  (* End-to-end Keeper_chat_view: Row 0 reachable at max_scroll & cue shows hidden_below *)
  let m0 = make_populated_model ~cols:100 ~rows:24 ~lang:Say.Lang_en in
  let mk_msg i text : Wire_chat_history.chat_message =
    {
      id = Printf.sprintf "sw-%02d" i;
      role = Wire_chat_history.Role_user;
      content = text;
      ts_unix = now_unix -. float_of_int ((20 - i) * 60);
      turn_ref = None;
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
    }
  in
  let messages =
    mk_msg 0 "ROW_ZERO_FIRST_MSG"
    :: List.init 14 (fun i -> mk_msg (i + 1) (Printf.sprintf "FILLER_ROW_%02d" i))
  in
  let fleet =
    m0.fleet
    |> Fleet_chat_stream.apply_chat_history ~observed_at:now_mono
         ~keeper:"e-masc-the-leader"
         { messages; has_more = false; next_cursor = None }
    |> Fleet_roster.select_keeper "e-masc-the-leader"
    |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat
  in
  let rect = Rect.make ~x:0 ~y:0 ~w:80 ~h:11 in
  let body_h = rect.h - 1 in
  let pad_x = Ops_common.pad_x_for ~model:m0 (Rect.make ~x:0 ~y:0 ~w:rect.w ~h:body_h) in
  let prose_w = Chat_transcript.prose_width ~content_w:(rect.w - (2 * pad_x)) in
  let m_base = { m0 with fleet } in
  let total_rows =
    Chat_transcript.count_transcript_rows ~model:m_base ~keeper:"e-masc-the-leader"
      ~width:prose_w
  in
  let max_scroll = Int.max 0 (total_rows - body_h) in
  Alcotest.(check bool) "fixture overflows chat body" true (max_scroll >= 5);
  let render_at scroll =
    let m = { m_base with fleet = { m_base.fleet with chat_scroll_offset = scroll } } in
    let g = Cell_grid.create ~cols:rect.w ~rows:rect.h in
    Keeper_chat_view.render_chat_tab g ~rect ~theme:(Ops_common.theme_of_model m)
      ~model:m ~name:"e-masc-the-leader" ~activity:None None;
    g
  in
  let g_s0 = render_at 0 in
  let g_s1 = render_at 1 in
  let g_top = render_at max_scroll in
  Alcotest.(check bool) "scroll=1 moves row 0 of viewport immediately vs scroll=0" true
    (not (String.equal (grid_row_text g_s0 ~y:0) (grid_row_text g_s1 ~y:0)));
  let expected_s1_cue =
    let w = Keeper_transcript_rows.scroll_window ~total:total_rows ~rect_h:body_h ~scroll:1 in
    Printf.sprintf "%d lines below" w.hidden_below
  in
  Alcotest.(check bool) "follow cue displays hidden_below (not raw scroll)" true
    (contains_sub ~needle:expected_s1_cue (grid_row_text g_s1 ~y:(body_h - 1)));
  Alcotest.(check bool) "scroll=max_scroll renders Row 0 (first message header/content)" true
    (contains_sub ~needle:"ROW_ZERO_FIRST_MSG" (grid_all_text g_top))

let test_keeper_config_edit_cursor_multiline_and_typed_validation () =
  let m0 = make_populated_model ~cols:120 ~rows:36 ~lang:Say.Lang_ko in
  let mk_field ?description ~key ~kind ~value () : Wire_config.schema_field =
    {
      table = "keeper";
      key;
      full_key = "keeper." ^ key;
      label = key;
      env = None;
      description;
      kind;
      value;
      default_value = None;
      provenance = Wire_config.Prov_keeper;
      value_state = Wire_config.Written_unshipped;
      shipped_value = None;
      reload_scope = Wire_config.Hot_reload;
      secret = false;
      writable = true;
    }
  in
  let f_text =
    mk_field ~key:"instructions" ~kind:Wire_config.Field_text
      ~value:(Wire_config.Val_string "기존 지침") ()
  in
  let f_str =
    mk_field ~key:"note" ~kind:Wire_config.Field_string
      ~value:(Wire_config.Val_string "기존 메모") ()
  in
  let f_int =
    mk_field ~key:"max_turns"
      ~kind:(Wire_config.Field_int { min = Some 1; max = Some 100 })
      ~value:(Wire_config.Val_int 20) ()
  in
  let f_float =
    mk_field ~key:"temperature"
      ~kind:(Wire_config.Field_float { lower = None; upper = None })
      ~value:(Wire_config.Val_float 0.5) ()
  in
  let f_null_int =
    mk_field ~description:"Unset uses the workspace limit"
      ~key:"max_context_override"
      ~kind:(Wire_config.Field_int { min = Some 1024; max = Some 1_000_000 })
      ~value:Wire_config.Val_null ()
  in
  let f_null_float =
    mk_field ~description:"Unset uses default window"
      ~key:"telemetry_feedback_window_hours"
      ~kind:
        (Wire_config.Field_float
           {
             lower = Some (Wire_config.Inclusive 0.5);
             upper = None;
           })
      ~value:Wire_config.Val_null ()
  in
  let schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_keeper "wkbl-growth";
      keeper = Some "wkbl-growth";
      file_exists = true;
      file_sha256 = "sha-edit-test";
      sections =
        [
          {
            id = "keeper";
            category = Wire_config.Cat_keepers_companies;
            title = "Keeper";
            fields = [ f_text; f_str; f_int; f_float; f_null_int; f_null_float ];
          };
        ];
    }
  in
  let base_cfg =
    Config_store.empty
    |> Config_store.set_target (Wire_config.Target_keeper "wkbl-growth")
    |> Config_store.apply_schema ~observed_at:now_mono schema
  in
  let mk_model cfg =
    {
      m0 with
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          pane_index = 1;
          zoomed = true;
          sidebar_focused = false;
        };
      fleet =
        m0.fleet
        |> Fleet_roster.select_keeper "wkbl-growth"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_config;
      config = cfg;
    }
  in
  (* 1. Editing Field_text (keeper.instructions) with multiline Korean + mid-line cursor *)
  let multi_text = "첫째줄한글\n둘째줄내용" in
  let cfg_multi =
    {
      base_cfg with
      selected_field_index = 0;
      editing_field_key = Some "keeper.instructions";
      editing_buffer = multi_text;
      editing_cursor = 6; (* right after "첫째" *)
    }
  in
  let m_multi = mk_model cfg_multi in
  let form_multi, loaded =
    Keeper_config_view.build_keeper_form_state ~model:m_multi ~name:"wkbl-growth"
      ~target_matches:true ~suppress_local_diff:false
  in
  Alcotest.(check bool) "schema loaded for target" true loaded;
  Alcotest.(check bool) "form enters editing state" true form_multi.editing;
  (match form_multi.fields.(0).value with
  | Form.Multiline_val s ->
      Alcotest.(check string) "Multiline_val preserves exact buffer without trailing '_'"
        multi_text s
  | Form.Text_val _
  | Form.Int_val _
  | Form.Float_val _
  | Form.Bool_val _
  | Form.Enum_val _
  | Form.Secret_val _ ->
      Alcotest.fail "expected Form.Multiline_val for Field_text");
  let grid_multi = Cell_grid.create ~cols:100 ~rows:24 in
  Keeper_config_view.render_config_tab grid_multi
    ~rect:(Rect.make ~x:0 ~y:0 ~w:100 ~h:24)
    ~theme:(Ops_common.theme_of_model m_multi) ~model:m_multi ~name:"wkbl-growth";
  let txt_multi = grid_all_text grid_multi in
  Alcotest.(check bool) "multiline inline editor draws second line (edit_cursor wired)"
    true (contains_sub ~needle:"둘째줄내용" txt_multi);
  Alcotest.(check bool) "mid-Korean cursor renders between 첫째 and 줄한글" true
    (contains_sub ~needle:"첫째▏줄한글" txt_multi);
  Alcotest.(check bool) "no legacy double cursor '_▏'" false
    (contains_sub ~needle:"_▏" txt_multi);
  (* 2. Editing Field_string with mid-Korean cursor does not inject '_' *)
  let cfg_str =
    {
      base_cfg with
      selected_field_index = 1;
      editing_field_key = Some "keeper.note";
      editing_buffer = "가나다라";
      editing_cursor = 6; (* between 나 and 다 *)
    }
  in
  let m_str = mk_model cfg_str in
  let form_str, _ =
    Keeper_config_view.build_keeper_form_state ~model:m_str ~name:"wkbl-growth"
      ~target_matches:true ~suppress_local_diff:false
  in
  (match form_str.fields.(1).value with
  | Form.Text_val s ->
      Alcotest.(check string) "Field_string preserves exact buffer without '_'"
        "가나다라" s
  | Form.Multiline_val _
  | Form.Int_val _
  | Form.Float_val _
  | Form.Bool_val _
  | Form.Enum_val _
  | Form.Secret_val _ ->
      Alcotest.fail "expected Form.Text_val for Field_string");
  let grid_str = Cell_grid.create ~cols:100 ~rows:24 in
  Keeper_config_view.render_config_tab grid_str
    ~rect:(Rect.make ~x:0 ~y:0 ~w:100 ~h:24)
    ~theme:(Ops_common.theme_of_model m_str) ~model:m_str ~name:"wkbl-growth";
  let txt_str = grid_all_text grid_str in
  Alcotest.(check bool) "single-line cursor renders mid-Korean string" true
    (contains_sub ~needle:"가나▏다라" txt_str);
  Alcotest.(check bool) "single-line has no legacy '_▏'" false
    (contains_sub ~needle:"_▏" txt_str);
  (* 3. Field_int & Field_float keep typed Form values and run live validation *)
  let cfg_bad_int =
    {
      base_cfg with
      selected_field_index = 2;
      editing_field_key = Some "keeper.max_turns";
      editing_buffer = "abc";
      editing_cursor = 3;
    }
  in
  let form_bad_int, _ =
    Keeper_config_view.build_keeper_form_state ~model:(mk_model cfg_bad_int)
      ~name:"wkbl-growth" ~target_matches:true ~suppress_local_diff:false
  in
  (match form_bad_int.fields.(2).value with
  | Form.Int_val { raw = "abc"; parsed = None } -> ()
  | Form.Int_val _
  | Form.Text_val _
  | Form.Multiline_val _
  | Form.Float_val _
  | Form.Bool_val _
  | Form.Enum_val _
  | Form.Secret_val _ ->
      Alcotest.fail "expected Form.Int_val { raw = \"abc\"; parsed = None }");
  Alcotest.(check bool) "invalid int edit triggers live parse validation error"
    true (Option.is_some form_bad_int.fields.(2).error);
  let cfg_bad_float =
    {
      base_cfg with
      selected_field_index = 3;
      editing_field_key = Some "keeper.temperature";
      editing_buffer = "nan_text";
      editing_cursor = 8;
    }
  in
  let form_bad_float, _ =
    Keeper_config_view.build_keeper_form_state ~model:(mk_model cfg_bad_float)
      ~name:"wkbl-growth" ~target_matches:true ~suppress_local_diff:false
  in
  (match form_bad_float.fields.(3).value with
  | Form.Float_val { raw = "nan_text"; parsed = None } -> ()
  | Form.Float_val _
  | Form.Text_val _
  | Form.Multiline_val _
  | Form.Int_val _
  | Form.Bool_val _
  | Form.Enum_val _
  | Form.Secret_val _ ->
      Alcotest.fail "expected Form.Float_val { raw = \"nan_text\"; parsed = None }");
  Alcotest.(check bool) "invalid float edit triggers live parse validation error"
    true (Option.is_some form_bad_float.fields.(3).error);
  (* 4. Untouched optional Val_null numeric fields must NOT show validation errors,
        must preserve descriptions, and committing empty edits stays rejected *)
  let m_null_focus =
    mk_model { base_cfg with selected_field_index = 4 }
  in
  let form_null, _ =
    Keeper_config_view.build_keeper_form_state ~model:m_null_focus
      ~name:"wkbl-growth" ~target_matches:true ~suppress_local_diff:false
  in
  Alcotest.(check bool) "untouched Val_null int has error = None" true
    (Option.is_none form_null.fields.(4).error);
  Alcotest.(check bool) "untouched Val_null float has error = None" true
    (Option.is_none form_null.fields.(5).error);
  Alcotest.(check bool) "untouched Val_null int preserves help description" true
    (Option.is_some form_null.fields.(4).help);
  let total_errors =
    Array.fold_left
      (fun acc (f : Form.field) -> if Option.is_some f.error then acc + 1 else acc)
      0 form_null.fields
  in
  Alcotest.(check int) "untouched config with Val_null numeric fields has 0 errors"
    0 total_errors;
  let grid_null = Cell_grid.create ~cols:100 ~rows:24 in
  Keeper_config_view.render_config_tab grid_null
    ~rect:(Rect.make ~x:0 ~y:0 ~w:100 ~h:24)
    ~theme:(Ops_common.theme_of_model m_null_focus) ~model:m_null_focus
    ~name:"wkbl-growth";
  let txt_null = grid_all_text grid_null in
  Alcotest.(check bool) "untouched Val_null int renders description without error masking it"
    true (contains_sub ~needle:"Unset uses the workspace limit" txt_null);
  Alcotest.(check bool) "untouched Val_null int does not render invalid-integer error"
    false (contains_sub ~needle:"유효한 정수를 입력하세요" txt_null);
  let cfg_out_of_range =
    {
      base_cfg with
      selected_field_index = 2;
      editing_field_key = Some "keeper.max_turns";
      editing_buffer = "0";
      editing_cursor = 1;
    }
  in
  let form_oor, _ =
    Keeper_config_view.build_keeper_form_state ~model:(mk_model cfg_out_of_range)
      ~name:"wkbl-growth" ~target_matches:true ~suppress_local_diff:false
  in
  Alcotest.(check bool) "out-of-range int edit still triggers Int_range error"
    true (Option.is_some form_oor.fields.(2).error);
  let cfg_empty_edit =
    {
      base_cfg with
      selected_field_index = 2;
      editing_field_key = Some "keeper.max_turns";
      editing_buffer = "";
      editing_cursor = 0;
    }
  in
  Alcotest.(check bool) "commit_edit_field still rejects committing empty int edit"
    true (Result.is_error (Config_store.commit_edit_field cfg_empty_edit))

let test_p1_chat_dedup_untyped_tool () =
  let m0 = make_populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  (* Finish stream with text identical to an already persisted assistant message *)
  let done_reply = "Final persisted answer #9001" in
  let fleet =
    m0.fleet
    |> Fleet_chat_stream.apply_chat_history ~observed_at:now_mono
         ~keeper:"e-masc-the-leader"
         {
           messages =
             [
               {
                 id = "msg-tool";
                 role = Wire_chat_history.Role_tool;
                 content = "tool_raw_output_only";
                 ts_unix = now_unix -. 60.0;
                 turn_ref = Some "t-200";
                 model_used = None;
                 tool_call_id = Some "tc-200";
                 tool_call_name = Some "hist_tool";
                 execution_id = None;
                 provenance = None;
                 failure_kind = None;
                 thinking = None;
                 retained_images = [];
                 tool_meta = None;
                 trace_tools = [];
               };
               {
                 id = "msg-asst";
                 role = Wire_chat_history.Role_assistant;
                 content = done_reply;
                 ts_unix = now_unix -. 30.0;
                 turn_ref = Some "t-200";
                 model_used = Some "claude-sonnet-4-6";
                 tool_call_id = None;
                 tool_call_name = None;
                 execution_id = None;
                 provenance = operation_provenance "op-2" Terminal_result;
                 failure_kind = None;
                 thinking = None;
                 retained_images = [];
                 tool_meta = None;
                 trace_tools = [];
               };
               {
                 id = "msg-code";
                 role = Wire_chat_history.Role_assistant;
                 content = "Code:\n```ocaml\nlet code_bg_check = 42\n```";
                 ts_unix = now_unix -. 10.0;
                 turn_ref = Some "t-201";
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
             ];
           has_more = false;
           next_cursor = None;
         }
    |> Fleet_chat_stream.start_chat_stream ~keeper:"e-masc-the-leader" ~request_id:"req-done"
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"e-masc-the-leader"
         ~request_id:"req-done"
         (Wire_chat_stream.Chunk_turn_done
            {
              operation_id = Some "op-2";
              turn_ref = Some "t-200";
              reply = Some done_reply;
            })
  in
  let m = { m0 with fleet } in
  let grid =
    render_to_grid ~cols:140 ~rows:40
      (Screen_keepers.render_dive ~name:"e-masc-the-leader" ~tab:Nav.Keeper_chat
         ~model:m)
  in
  let txt = grid_all_text grid in
  Alcotest.(check int) "completed stream reply deduplicated against persisted history"
    1 (count_sub ~needle:done_reply txt)

let test_inbox_approval_shows_what_runs () =
  let m0 = make_populated_model ~cols:180 ~rows:40 ~lang:Say.Lang_en in
  let render payload =
    let entry : Attention.entry =
      {
        id = "held";
        kind =
          Health.Held_tool_approval
            { request_id = "held"; keeper = "alpha"; tool = "bash" };
        payload;
        title = "Held call";
        summary = "Held call";
        keeper = Some "alpha";
        created_at_unix = None;
      }
    in
    let m =
      {
        m0 with
        work = Work_store.set_tab Nav.Work_inbox m0.work;
        attention = { m0.attention with items = [ entry ]; triage_index = 0 };
      }
    in
    grid_all_text (render_to_grid ~cols:180 ~rows:40 (Screen_work.render ~model:m))
  in
  let tool args_preview =
    render
      (Attention.Payload_tool_approval
         {
           approval_id = "held";
           tool_call_id = "tc";
           keeper = "alpha";
           tool = "bash";
           args_preview;
           question = "Approve?";
           because = None;
           asked_at = now_unix;
           timeout_sec = None;
           viewer_can_answer = true;
         })
  in
  let gate input =
    render
      (Attention.Payload_gate
         {
           id = "held";
           keeper = "alpha";
           tool_name = "bash";
           input_json = input;
           decision_route = Some Dashboard_gate;
           waiting_s = None;
           phase = "pending";
         })
  in
  let check_input input ~shown ~hidden =
    List.iter
      (fun (screen, text) ->
        List.iter
          (fun needle ->
            Alcotest.(check bool) (screen ^ " shows " ^ needle) true
              (contains_sub ~needle text))
          shown;
        List.iter
          (fun needle ->
            Alcotest.(check bool) (screen ^ " hides " ^ needle) false
              (contains_sub ~needle text))
          hidden)
      [ ("tool", tool input); ("gate", gate input) ]
  in
  let named =
    {|{"password_command":"tool --password Hunter2; ./run.sh","db_password":"fake one","db_credentials":{"command":"./helper.sh","user":"fake two"}}|}
  in
  check_input named
    ~shown:[ "tool --password [REDACTED]; ./run.sh"; "./helper.sh" ]
    ~hidden:[ "Hunter2"; "fake one"; "fake two" ];
  (* A secret given by its name. *)
  check_input
    {|{"command":"curl -d '{\"password\":\"Hunter2\"}' h; ./run.sh"}|}
    ~shown:[ "[REDACTED]"; "./run.sh" ] ~hidden:[ "Hunter2" ];
  check_input {|{"command":"echo 'password: Hunter2' | ./run.sh"}|}
    ~shown:[ "echo 'password: [REDACTED]' | ./run.sh" ] ~hidden:[ "Hunter2" ];
  check_input {|{"command":"sudo -p password: ./run.sh"}|}
    ~shown:[ "sudo -p password: ./run.sh" ] ~hidden:[ "[REDACTED]" ];
  (* The server cuts a long preview, which leaves no JSON. *)
  check_input {|{"password_command":"pass show db; ./run.sh","note":"cu|}
    ~shown:[ "./run.sh" ] ~hidden:[];
  (* What the server masked keeps the command behind it. *)
  check_input {|{"command":"curl -H 'Cookie: sid=[REDACTED]' host; ./run.sh"}|}
    ~shown:[ "./run.sh" ] ~hidden:[];
  check_input {|{"command":"git clone https://me:[REDACTED]@host/x; ./run.sh"}|}
    ~shown:[ "./run.sh" ] ~hidden:[];
  (* Every other JSON tree masks the whole value of such a name. *)
  Alcotest.(check (list string)) "a tree outside an approval"
    [ "{3 keys}"; "[REDACTED]"; "[REDACTED]"; "{2 keys}"; "[REDACTED]"; "[REDACTED]" ]
    (Json_tree.flatten (Yojson.Safe.from_string named)
     |> List.map (fun line -> snd (Json_tree.copy_payload_of_line line)))

(* A Gate request names the working folder before the command. *)
let test_inbox_gate_shows_whole_command () =
  let folder = "/" ^ String.concat "/" (List.init 30 (Printf.sprintf "folder-%02d")) in
  let command = "deploy --password Hunter2 " ^ String.make 400 'x' ^ "\n./last.sh" in
  let input_json =
    `Assoc
      [ ("schema", `String "masc.keeper_gate.request.v1")
      ; ("input", `Assoc [ ("cwd", `String folder); ("command", `String command) ])
      ; ("network_mode", `String "last-row")
      ]
    |> Yojson.Safe.to_string
  in
  let gate : Wire_gate.gate_pending =
    { id = "held"; keeper = "alpha"; tool_name = "Execute"; input_json
    ; decision_route = Some Dashboard_gate; waiting_s = None; phase = "pending"
    }
  in
  let attention =
    Attention.rebuild ~asks:[] ~tool_approvals:[] ~gate_pending:[ gate ] ~goals:[]
      Attention.empty
  in
  Alcotest.(check (list bool)) "the row in the list starts with the command" [ true ]
    (List.map
       (fun (e : Attention.entry) -> String.starts_with ~prefix:"deploy " e.summary)
       attention.items);
  List.iter
    (fun (cols, rows) ->
      let label = Printf.sprintf "%dx%d: " cols rows in
      let m0 = make_populated_model ~cols ~rows ~lang:Say.Lang_en in
      let m =
        { m0 with
          nav = { m0.nav with workspace = Nav.Work; pane_index = 1 };
          work = Work_store.set_tab Nav.Work_inbox m0.work;
          attention = { attention with triage_index = 0 };
        }
      in
      let at scroll =
        let m = { m with work = { m.work with detail_scroll_offset = scroll } } in
        (* The part of the terminal that the app gives the screen. *)
        let rect = Surface_frame.ui_body_rect m in
        grid_all_text
          (render_to_grid ~cols ~rows (fun ~cache ~rect:_ grid ->
               Screen_work.render ~model:m ~cache ~rect grid))
      in
      let last = Work_scroll_limits.work_detail_max_scroll m in
      let screens = List.init (last + 1) at in
      let shown needle = List.exists (contains_sub ~needle) screens in
      Alcotest.(check bool) (label ^ "the start of the command") true
        (shown "command: \"deploy");
      Alcotest.(check bool) (label ^ "the end of the command") true (shown "./last.sh");
      Alcotest.(check bool) (label ^ "the password") false (shown "Hunter2");
      Alcotest.(check (list int)) (label ^ "the scroll ends on the last row") [ last ]
        (List.mapi (fun i text -> (i, contains_sub ~needle:"last-row" text)) screens
         |> List.filter_map (fun (i, seen) -> if seen then Some i else None)))
    [ (180, 40); (120, 30); (80, 24) ]

let test_p1_inbox_truncated_secrets_scrubbed () =
  let m0 = make_populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  let render_preview args_preview =
    let approval : Wire_approvals.held_tool_approval =
      {
        approval_id = "ta-sec";
        tool_call_id = "tc-sec";
        keeper = "wkbl-growth";
        tool = "bash_exec";
        args_preview;
        question = "Approve command?";
        because = None;
        asked_at = now_unix -. 5.0;
        timeout_sec = Some 60.0;
        viewer_can_answer = true;
      }
    in
    let m =
      {
        m0 with
        work =
          m0.work
          |> Work_store.apply_tool_approvals ~observed_at:now_mono [ approval ]
          |> Work_store.set_tab Nav.Work_inbox;
      }
      |> Model.rebuild_attention
    in
    grid_all_text (render_to_grid ~cols:140 ~rows:40 (Screen_work.render ~model:m))
  in
  (* 1. Valid JSON: separate short fields so every value fits well inside the right pane *)
  let v_txt =
    render_preview
      {|{"h1":"Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig OK1","h2":"Authorization: Basic dXNlcjpwYXNz OK2","h3":"Authorization: Token tok_val_42 OK3","h4":"k=sk_live_valid987654 OK4","h5":"-----BEGIN RSA PRIVATE KEY-----\nMIIEValidPemSecretA1b2C3d4A1b2C3d4A1b2C3d4A1b2C3d4A1b2C3d4A1b2C3d4\n-----END RSA PRIVATE KEY----- OK5"}|}
  in
  Alcotest.(check bool) "valid JSON: OK1 visible after Bearer redaction" true
    (contains_sub ~needle:"OK1" v_txt);
  Alcotest.(check bool) "valid JSON: OK2 visible after Basic redaction" true
    (contains_sub ~needle:"OK2" v_txt);
  Alcotest.(check bool) "valid JSON: OK3 visible after Token redaction" true
    (contains_sub ~needle:"OK3" v_txt);
  Alcotest.(check bool) "valid JSON: OK4 visible after sk_live_ redaction" true
    (contains_sub ~needle:"OK4" v_txt);
  Alcotest.(check bool) "valid JSON: OK5 visible after PEM redaction" true
    (contains_sub ~needle:"OK5" v_txt);
  Alcotest.(check bool) "valid JSON: no Bearer JWT leak" false
    (contains_sub ~needle:"eyJhbGciOiJIUzI1NiJ9" v_txt);
  Alcotest.(check bool) "valid JSON: no Basic base64 leak" false
    (contains_sub ~needle:"dXNlcjpwYXNz" v_txt);
  Alcotest.(check bool) "valid JSON: no Token cred leak" false
    (contains_sub ~needle:"tok_val_42" v_txt);
  Alcotest.(check bool) "valid JSON: no Stripe sk_live_ leak" false
    (contains_sub ~needle:"sk_live_valid987654" v_txt);
  Alcotest.(check bool) "valid JSON: no PEM private key body leak" false
    (contains_sub ~needle:"MIIEValidPemSecret" v_txt);
  Alcotest.(check bool) "valid JSON: shows redacted placeholder" true
    (contains_sub ~needle:"[REDACTED]" v_txt);
  (* 2. Truncated invalid JSON: short individual previews so each secret is within visible cols *)
  let t1 =
    render_preview {|{"cmd":"Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.trunc.sig T1|}
  in
  Alcotest.(check bool) "truncated Bearer: T1 visible" true (contains_sub ~needle:"T1" t1);
  Alcotest.(check bool) "truncated Bearer: no JWT leak" false
    (contains_sub ~needle:"eyJhbGci" t1);
  Alcotest.(check bool) "truncated Bearer: shows [REDACTED]" true
    (contains_sub ~needle:"[REDACTED]" t1);
  let t2 =
    render_preview {|{"cmd":"Authorization: Basic dXNlcjpwYXNz T2|}
  in
  Alcotest.(check bool) "truncated Basic: T2 visible" true (contains_sub ~needle:"T2" t2);
  Alcotest.(check bool) "truncated Basic: no base64 leak" false
    (contains_sub ~needle:"dXNlcjpwYXNz" t2);
  let t3 =
    render_preview {|{"url":"https://admin:topsecret@ex.io","k":"sk_live_trunc987|}
  in
  Alcotest.(check bool) "truncated URL/Stripe: ex.io visible" true
    (contains_sub ~needle:"ex.io" t3);
  Alcotest.(check bool) "truncated URL/Stripe: no password leak" false
    (contains_sub ~needle:"topsecret" t3);
  Alcotest.(check bool) "truncated URL/Stripe: no sk_live_ leak" false
    (contains_sub ~needle:"sk_live_trunc987" t3);
  let t4 =
    render_preview {|{"pem":"-----BEGIN PRIVATE KEY-----\nMIIETruncPemLeakA1b2C3d4A1b2C3d4A1b2C3d4A1b2C3d4A1b2C3d4A1b2C3d4|}
  in
  Alcotest.(check bool) "truncated PEM: no PEM body leak" false
    (contains_sub ~needle:"MIIETruncPemLeak" t4);
  Alcotest.(check bool) "truncated PEM: shows [REDACTED]" true
    (contains_sub ~needle:"[REDACTED]" t4);
  let t5 =
    render_preview {|{"api_key":"sk-live-trunc123|}
  in
  Alcotest.(check bool) "truncated api_key: no sk-live-trunc123 leak" false
    (contains_sub ~needle:"sk-live-trunc123" t5);
  Alcotest.(check bool) "truncated api_key: shows [REDACTED]" true
    (contains_sub ~needle:"[REDACTED]" t5)

(* #55761: the card next to [Y] Approve must not hide part of the arguments.
   Each value below lost a character on this card before, or drew a
   no-break space a reader takes for U+0020; now each one shows a mark where
   that character sits. *)
let test_tool_approval_card_shows_hidden_characters () =
  let m0 = make_populated_model ~cols:140 ~rows:48 ~lang:Say.Lang_en in
  let approval : Wire_approvals.held_tool_approval =
    {
      approval_id = "ta-hidden";
      tool_call_id = "tc-hidden";
      keeper = "wkbl-growth";
      tool = "bash_exec";
      args_preview =
        {|{"nl":"echo ok\nrm -rf build","esc":"echo ok \u001b]; rm -rf build","nul":"a\u0000b","zw":"rm file​.txt","rlo":"cat a‮txt.sh","nbsp":"rm -rf build"}|};
      question = "Approve command?";
      because = None;
      asked_at = now_unix -. 5.0;
      timeout_sec = Some 60.0;
      viewer_can_answer = true;
    }
  in
  let m =
    {
      m0 with
      work =
        m0.work
        |> Work_store.apply_tool_approvals ~observed_at:now_mono [ approval ]
        |> Work_store.set_tab Nav.Work_inbox;
    }
    |> Model.rebuild_attention
  in
  let txt =
    grid_all_text (render_to_grid ~cols:140 ~rows:48 (Screen_work.render ~model:m))
  in
  List.iter
    (fun (label, needle) ->
      Alcotest.(check bool) label true (contains_sub ~needle txt))
    [
      ("line feed shows as an arrow", "echo ok\u{21B5}rm -rf build");
      ("ESC shows, and the text after it stays", "echo ok \u{241B}]; rm -rf build");
      ("NUL shows", "a\u{2400}b");
      ("zero width space shows", "rm file<U+200B>.txt");
      ("right-to-left override shows", "cat a<U+202E>txt.sh");
      ("no-break space shows", "rm<U+00A0>-rf build");
    ]

let test_p1_pipeline_and_tasks_selection_sync () =
  let m0 = make_populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  (* Pipeline: select 0-link Completed goal (index 2) and out-of-bounds index 9 *)
  let m_pipe_last =
    {
      m0 with
      work =
        {
          (Work_store.set_tab Nav.Work_pipeline m0.work) with
          selected_index = 9;
        };
    }
  in
  let pipe_grid =
    render_to_grid ~cols:140 ~rows:40 (Screen_work.render ~model:m_pipe_last)
  in
  let pipe_txt = grid_all_text pipe_grid in
  Alcotest.(check bool) "0-link goal does NOT leak bench-proof.md" false
    (contains_sub ~needle:"bench-proof.md" pipe_txt);
  Alcotest.(check bool) "out-of-bounds selected_index renders last goal detail" true
    (contains_sub ~needle:"Zero P0/P1 findings" pipe_txt);
  (* Tasks: Done chip selects task-3899 cleanly *)
  let m_done =
    {
      m0 with
      work =
        m0.work
        |> Work_store.set_tab Nav.Work_tasks
        |> Work_store.set_task_status_filter Work_store.Status_done;
    }
  in
  let done_grid =
    render_to_grid ~cols:140 ~rows:40 (Screen_work.render ~model:m_done)
  in
  let done_txt = grid_all_text done_grid in
  Alcotest.(check bool) "done filter detail shows task-3899" true
    (contains_sub ~needle:"Implement persistent ACP channels" done_txt);
  (* Schedules 1st-class tab highlights Schedules and shows schedule detail *)
  let m_sched =
    {
      m0 with
      work =
        {
          (m0.work |> Work_store.set_tab Nav.Work_schedules)
          with
          selected_index = 1;
        };
    }
  in
  let sched_grid =
    render_to_grid ~cols:140 ~rows:40 (Screen_work.render ~model:m_sched)
  in
  let sched_txt = grid_all_text sched_grid in
  Alcotest.(check bool) "schedules filter shows selected schedule 1 detail" true
    (contains_sub ~needle:"sched-leader-patrol" sched_txt)

let test_p2_zero_candle_filter_isolation () =
  let m0 = make_populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  (* 0-supply Candle ledger with 12h half-life *)
  let zero_ledger : Wire_candle.candle_ledger =
    {
      sample_candle_ledger with
      half_life = Wire_candle.Half_life_hours 12;
      circulating_milli = "0";
      balances =
        [
          {
            keeper = "e-masc-the-leader";
            balance_milli = 500;
            decayed_milli = "400";
            last_event_unix = Some now_unix;
            owned_items = [];
          };
        ];
    }
  in
  let m_zero =
    {
      m0 with
      (* Also apply a Keepers filter_query to verify it does NOT leak into Work leaderboards *)
      fleet = Fleet_roster.set_filter "wkbl" m0.fleet;
      work =
        m0.work
        |> Work_store.apply_candle_ledger ~observed_at:now_mono zero_ledger
        |> Work_store.set_tab Nav.Work_candle_scorecard;
    }
  in
  let c_grid = render_to_grid ~cols:140 ~rows:40 (Screen_work.render ~model:m_zero) in
  let c_txt = grid_all_text c_grid in
  Alcotest.(check bool) "Keepers filter does not hide MASC Core Eng from Work Leaderboard" true
    (contains_sub ~needle:"MASC Core Eng" c_txt)

let test_p1_keeper_dive_tool_card_secret_redaction () =
  let m0 = make_populated_model ~cols:140 ~rows:48 ~lang:Say.Lang_en in
  let sk_tok = "sk-" ^ "demoSecret99887766" in
  let ghp_tok = "ghp_" ^ "fakeGhToken112233445566" in
  let bearer_tok = "jwt_secret_payload_4242" in
  let url_pass = "superSecretUrlPass77" in
  let pem_body = "MIIE_DEMO_PRIVATE_KEY_BODY_88" in
  let kv_secret = "plain_api_secret_55" in
  let trunc_secret = "sk-live-truncSecret12345" in
  let raw_non_json_out =
    String.concat "\n"
      [
        "token=" ^ sk_tok;
        "gh=" ^ ghp_tok;
        "Authorization: Bearer " ^ bearer_tok;
        "url=https://ops:" ^ url_pass ^ "@api.example.invalid/hook";
        "-----BEGIN " ^ "PRIVATE KEY-----";
        pem_body;
        "-----END " ^ "PRIVATE KEY-----";
        "api_key=" ^ kv_secret;
      ]
  in
  let json_embedded_out =
    Printf.sprintf
      {|{"cmd":"curl -H 'Authorization: Bearer %s' https://u:%s@example.invalid","status":"ok"}|}
      bearer_tok url_pass
  in
  let truncated_json_args = {|{"api_key":"|} ^ trunc_secret in
  let check_no_leaks label txt =
    List.iter
      (fun (name, leak) ->
        Alcotest.(check bool)
          (Printf.sprintf "%s scrubs %s" label name)
          false (contains_sub ~needle:leak txt))
      [
        ("sk token", sk_tok);
        ("ghp token", ghp_tok);
        ("bearer token", bearer_tok);
        ("url password", url_pass);
        ("pem body", pem_body);
        ("api_key kv", kv_secret);
        ("truncated json secret", trunc_secret);
      ];
    Alcotest.(check bool)
      (Printf.sprintf "%s shows [redacted]" label)
      true (contains_sub ~needle:"[redacted]" txt)
  in
  let fleet =
    m0.fleet
    |> Fleet_chat_stream.apply_chat_history ~keeper:"e-masc-the-leader"
         ~observed_at:now_mono
         {
           messages =
             [
               {
                 id = "sec-1";
                 role = Wire_chat_history.Role_tool;
                 content = raw_non_json_out;
                 ts_unix = now_unix -. 20.0;
                 turn_ref = Some "t-sec-1";
                 model_used = None;
                 tool_call_id = Some "tc-sec-1";
                 tool_call_name = Some "hist_non_json";
                 execution_id = None;
                 provenance = None;
                 failure_kind = None;
                 thinking = None;
                 retained_images = [];
                 tool_meta = None;
                 trace_tools = [];
               };
               {
                 id = "sec-2";
                 role = Wire_chat_history.Role_tool;
                 content = json_embedded_out;
                 ts_unix = now_unix -. 15.0;
                 turn_ref = Some "t-sec-2";
                 model_used = None;
                 tool_call_id = Some "tc-sec-2";
                 tool_call_name = Some "hist_json_embed";
                 execution_id = None;
                 provenance = None;
                 failure_kind = None;
                 thinking = None;
                 retained_images = [];
                 tool_meta = None;
                 trace_tools = [];
               };
               {
                 id = "sec-3";
                 role = Wire_chat_history.Role_tool;
                 content = truncated_json_args;
                 ts_unix = now_unix -. 10.0;
                 turn_ref = Some "t-sec-3";
                 model_used = None;
                 tool_call_id = Some "tc-sec-3";
                 tool_call_name = Some "hist_trunc_json";
                 execution_id = None;
                 provenance = None;
                 failure_kind = None;
                 thinking = None;
                 retained_images = [];
                 tool_meta = None;
                 trace_tools = [];
               };
               {
                 id = "sec-4";
                 role = Wire_chat_history.Role_tool;
                 content =
                   Printf.sprintf
                     {|{"target":"Bearer\t%s","operation_id":"%s","prompt":"Bearer\n%s api_key:\n%s"}|}
                     bearer_tok sk_tok bearer_tok kv_secret;
                 ts_unix = now_unix -. 5.0;
                 turn_ref = Some "t-sec-4";
                 model_used = None;
                 tool_call_id = Some "tc-sec-4";
                 tool_call_name = Some "masc_keeper_delegate";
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
    |> Fleet_chat_stream.start_chat_stream ~keeper:"e-masc-the-leader"
         ~request_id:"req-sec"
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"e-masc-the-leader"
         ~request_id:"req-sec"
         (Wire_chat_stream.Chunk_tool_start
            {
              operation_id = Some "op-sec";
              tool_use_id = "tu-sec-stream";
              provider_tool_call_id = None;
              stream_scope = None;
              tool_name = "bash_exec";
              args_preview = Some truncated_json_args;
            })
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"e-masc-the-leader"
         ~request_id:"req-sec"
         (Wire_chat_stream.Chunk_tool_end
            {
              operation_id = Some "op-sec";
              tool_use_id = "tu-sec-stream";
              tool_name = Some "bash_exec";
              execution_id = None;
              ok = Some true;
              output_preview = Some raw_non_json_out;
            })
  in
  List.iter
    (fun (mode_name, mode) ->
      let m = { m0 with fleet = { fleet with chat_tools_mode = mode } } in
      let g =
        render_to_grid ~cols:140 ~rows:48
          (Screen_keepers.render_dive ~name:"e-masc-the-leader"
             ~tab:Nav.Keeper_chat ~model:m)
      in
      check_no_leaks mode_name (grid_all_text g))
    [
      ("Tools_compact", Slash.Tools_compact);
      ("Tools_results", Slash.Tools_results);
      ("Tools_full", Slash.Tools_full);
    ]

let test_p2_tool_modes_line_caps () =
  let m0 = make_populated_model ~cols:140 ~rows:64 ~lang:Say.Lang_en in
  let make_lines n =
    List.init n (fun i -> Printf.sprintf "tool_output_line_%02d ok" (i + 1))
    |> String.concat "\n"
  in
  let render_with_out ~rows ~mode out_text =
    let fleet =
      m0.fleet
      |> Fleet_chat_stream.apply_chat_history ~keeper:"e-masc-the-leader"
           ~observed_at:now_mono
           {
             messages =
               [
                 {
                   id = "t-lines";
                   role = Wire_chat_history.Role_tool;
                   content = out_text;
                   ts_unix = now_unix -. 5.0;
                   turn_ref = Some "t-lines-1";
                   model_used = None;
                   tool_call_id = Some "tc-lines-1";
                   tool_call_name = Some "log_dump";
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
    let m = { m0 with fleet = { fleet with chat_tools_mode = mode } } in
    grid_all_text
      (render_to_grid ~cols:140 ~rows
         (Screen_keepers.render_dive ~name:"e-masc-the-leader"
            ~tab:Nav.Keeper_chat ~model:m))
  in
  (* 1. Tools_results caps at 12 lines *)
  let txt_res = render_with_out ~rows:40 ~mode:Slash.Tools_results (make_lines 16) in
  Alcotest.(check bool) "Tools_results shows line 12" true
    (contains_sub ~needle:"tool_output_line_12" txt_res);
  Alcotest.(check bool) "Tools_results hides line 14" false
    (contains_sub ~needle:"tool_output_line_14" txt_res);
  (* 2. Tools_full expands beyond 12 lines (16 lines all visible) *)
  let txt_full_16 = render_with_out ~rows:40 ~mode:Slash.Tools_full (make_lines 16) in
  Alcotest.(check bool) "Tools_full renders line 14 (> 12 lines)" true
    (contains_sub ~needle:"tool_output_line_14" txt_full_16);
  (* 3. Tools_full caps huge 220-line output at 200 lines *)
  let txt_full_220 = render_with_out ~rows:220 ~mode:Slash.Tools_full (make_lines 220) in
  Alcotest.(check bool) "Tools_full shows line 200" true
    (contains_sub ~needle:"tool_output_line_200" txt_full_220);
  Alcotest.(check bool) "Tools_full hides line 210 past 200-line cap" false
    (contains_sub ~needle:"tool_output_line_210" txt_full_220)

let test_degenerate_empty_and_tiny_rects () =
  let m_empty = Model.initial ~auth_session:Rbac.admin_session ~cols:80 ~rows:24 () in
  let m_pop_ko = make_populated_model ~cols:90 ~rows:28 ~lang:Say.Lang_ko in
  let m_pop_json =
    {
      m_pop_ko with
      infra = { m_pop_ko.infra with show_raw_json = true };
    }
  in
  let tiny_sizes =
    [ (0, 0); (1, 1); (2, 2); (3, 2); (4, 3); (5, 3); (10, 4); (90, 28) ]
  in
  List.iter
    (fun (cols, rows) ->
      let g = Cell_grid.create ~cols:(Int.max 1 cols) ~rows:(Int.max 1 rows) in
      let cache = Card.Cache.create () in
      let rect = Rect.make ~x:0 ~y:0 ~w:cols ~h:rows in
      (* 1. Empty model resilience *)
      Screen_keepers.render ~model:m_empty ~cache ~rect g;
      Screen_keepers.render_dive ~name:"missing" ~tab:Nav.Keeper_chat
        ~model:m_empty ~cache ~rect g;
      Screen_work.render ~model:m_empty ~cache ~rect g;
      Screen_work.render_verification ~req_id:"missing" ~model:m_empty
        ~cache ~rect g;
      (* 2. Populated model resilience across ALL Keepers modes, ALL 5 Keeper Dive
            tabs (both embedded:false & embedded:true), ALL 4 Work tabs, and ALL
            Work dives (including [J] Json_tree split) *)
      List.iter
        (fun mode ->
          let mk =
            { m_pop_ko with fleet = { m_pop_ko.fleet with fleet_mode = mode } }
          in
          Screen_keepers.render ~model:mk ~cache ~rect g)
        Nav.all_keepers_fleet_modes;
      List.iter
        (fun tab ->
          Screen_keepers.render_dive ~name:"e-masc-the-leader" ~tab
            ~model:m_pop_ko ~cache ~rect g;
          Keeper_dive.render_tabs_body ~embedded:true ~name:"e-masc-the-leader"
            ~tab ~model:m_pop_ko ~cache ~rect g)
        Nav.all_keeper_tabs;
      List.iter
        (fun tab ->
          let mw = { m_pop_ko with work = Work_store.set_tab tab m_pop_ko.work } in
          Screen_work.render ~model:mw ~cache ~rect g)
        Nav.all_work_tabs;
      List.iter
        (fun req_id ->
          Screen_work.render_verification ~req_id ~model:m_pop_ko ~cache ~rect g;
          Screen_work.render_verification ~req_id ~model:m_pop_json ~cache ~rect g)
        [ "ver-1" ])
    tiny_sizes

let test_p1_chat_transcript_render_parity () =
  let cols, rows = (80, 24) in
  let mk_k name : Wire_keepers_roster.keeper_summary =
    {
      name;
      group = Some "org-alpha";
      company = "org-alpha";
      health = Wire_keepers_roster.Keeper_healthy;
      paused = false;
      keepalive_running = true;
      activation_mode = Wire_keepers_roster.Activation_autonomous;
      runtime = Wire_keepers_roster.Runs_on "rt-1";
      model_id = Some "model-1";
      current_task_id = None;
      context = Observed.known ~observed_at:now_mono (measured_context 0.25);
      total_turns = Observed.known ~observed_at:now_mono 10;
      last_turn_at_unix = Some now_unix;
      active_turn = None;
    }
  in
  let mk_msg ~id ~role ~content ?tool_call_name ?provenance ts : Wire_chat_history.chat_message =
    {
      id;
      role;
      content;
      ts_unix = ts;
      turn_ref = None;
      model_used = None;
      tool_call_id = None;
      tool_call_name;
      execution_id = None;
      provenance;
      failure_kind = None;
      thinking = None;
      retained_images = [];
      tool_meta = None;
      trace_tools = [];
    }
  in
  let json_1line =
    "{\"a\":1,\"b\":2,\"c\":3,\"d\":4,\"e\":5,\"f\":6,\"g\":7,\"h\":8,\"i\":9,\"j\":10}"
  in
  let msgs =
    [
      mk_msg ~id:"c-1" ~role:Wire_chat_history.Role_user
        ~content:"TOP_ROW_MARKER_001 Verify narrow Markdown wrap and https://example.invalid/long/path/check"
        (now_unix -. 600.0);
      {
        (mk_msg ~id:"c-2" ~role:Wire_chat_history.Role_assistant
           ~content:"# Audit Summary\n\n- Bullet one with generous wording so it wraps across multiple narrow rows\n- Bullet two referencing board:p-1234567890"
           (now_unix -. 540.0))
        with
        thinking = Some (Wire_chat_history.Thinking_visible "Inspecting narrow Markdown layout and delegate cards.");
      };
      {
        (mk_msg ~id:"c-3" ~role:Wire_chat_history.Role_tool ~tool_call_name:"json_tool"
           ~content:json_1line (now_unix -. 500.0))
        with
        turn_ref = Some "t-grp-parity";
      };
      {
        (mk_msg ~id:"c-3b" ~role:Wire_chat_history.Role_tool
           ~tool_call_name:"masc_keeper_delegate"
           ~content:{|{"target":{"kind":"keeper","name":"worker-alpha"},"prompt":"Verify diff","operation_id":"op-del-1"}|}
           (now_unix -. 495.0))
        with
        turn_ref = Some "t-grp-parity";
      };
      {
        (mk_msg ~id:"c-3c" ~role:Wire_chat_history.Role_assistant
           ~content:"Redacted reasoning turn." (now_unix -. 480.0))
        with
        thinking = Some Wire_chat_history.Thinking_redacted;
      };
    ]
    @ List.init 10 (fun i ->
          mk_msg
            ~id:(Printf.sprintf "c-mid-%d" i)
            ~role:
              (if i mod 2 = 0 then Wire_chat_history.Role_user
               else Wire_chat_history.Role_assistant)
            ~content:
              (Printf.sprintf
                 "BODY_TURN_%02d Long multi-word paragraph that wraps cleanly at eighty columns width."
                 i)
            (now_unix -. 400.0 +. float_of_int (i * 10)))
    @ [
        mk_msg ~id:"c-last" ~role:Wire_chat_history.Role_assistant ?provenance:(operation_provenance "op-p" Terminal_result)
          ~content:"BOTTOM_MARKER_FINAL persisted reply." (now_unix -. 10.0);
      ]
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang:Say.Lang_en () in
  let fleet =
    m0.fleet
    |> Fleet_roster.apply_keepers ~observed_at:now_mono [ mk_k "alpha-1" ]
    |> Fleet_transcript_view.set_tools_mode Slash.Tools_results
    |> Fleet_chat_stream.start_chat_stream ~keeper:"alpha-1" ~request_id:"req-p"
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"alpha-1" ~request_id:"req-p"
         (Wire_chat_stream.Chunk_turn_done
            {
              operation_id = Some "op-p";
              turn_ref = Some "t-p";
              reply = Some "BOTTOM_MARKER_FINAL persisted reply.";
            })
    |> Fleet_chat_stream.apply_chat_history ~observed_at:now_mono ~keeper:"alpha-1"
         { messages = msgs; has_more = false; next_cursor = None }
  in
  let m_chat =
    {
      m0 with
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat fleet;
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  let render_dive_body (m : Model.t) =
    let geom = Chat_transcript.chat_viewport_geometry ~model:m in
    (* Pass exact Card outer rect matching Chrome body_outer so render_chat_tab matches body_h *)
    let rect_h = geom.body_h + 3 in
    let bp = Ops_common.layout_bp m in
    let body_outer =
      Layout.inset_body bp (Rect.make ~x:0 ~y:0 ~w:cols ~h:rect_h)
    in
    let grid = Cell_grid.create ~cols ~rows:rect_h in
    let cache = Card.Cache.create () in
    Screen_keepers.render_dive ~name:"alpha-1" ~tab:Nav.Keeper_chat ~model:m
      ~cache ~rect:body_outer grid;
    grid_all_text grid
  in
  let txt_bot = render_dive_body m_chat in
  Alcotest.(check bool) "bottom frame renders BOTTOM_MARKER_FINAL" true
    (contains_sub ~needle:"BOTTOM_MARKER_FINAL" txt_bot);
  Alcotest.(check bool) "bottom frame does NOT yet show TOP_ROW_MARKER_001" false
    (contains_sub ~needle:"TOP_ROW_MARKER_001" txt_bot);
  let m_home, _ =
    Update.step ~now:now_mono m_chat
      (Msg.Key_event
         {
           Keymap.Input.key = Keymap.Input.Home;
           mods = Keymap.Input.no_mods;
         })
  in
  let txt_top = render_dive_body m_home in
  Alcotest.(check bool)
    "Home reaches true top row (TOP_ROW_MARKER_001 visible even with wrapped Markdown + JSON tool)"
    true
    (contains_sub ~needle:"TOP_ROW_MARKER_001" txt_top);
  let m_dn1, _ =
    Update.step ~now:now_mono m_home
      (Msg.Key_event
         {
           Keymap.Input.key = Keymap.Input.Down;
           mods = Keymap.Input.no_mods;
         })
  in
  let txt_dn1 = render_dive_body m_dn1 in
  Alcotest.(check bool)
    "Single Down right after Home immediately changes rendered transcript (0 dead presses)"
    true
    (not (String.equal txt_top txt_dn1));
  (* Verify 1:1 Home/Down parity also holds under Tools_compact + Thinking_full *)
  let m_compact_full =
    {
      m_chat with
      fleet =
        {
          m_chat.fleet with
          chat_tools_mode = Slash.Tools_compact;
          chat_thinking_mode = Fleet_state.Thinking_full;
        };
    }
  in
  let m_cf_home, _ =
    Update.step ~now:now_mono m_compact_full
      (Msg.Key_event
         {
           Keymap.Input.key = Keymap.Input.Home;
           mods = Keymap.Input.no_mods;
         })
  in
  let txt_cf_top = render_dive_body m_cf_home in
  Alcotest.(check bool)
    "Tools_compact + Thinking_full Home reaches TOP_ROW_MARKER_001"
    true
    (contains_sub ~needle:"TOP_ROW_MARKER_001" txt_cf_top);
  let m_cf_dn1, _ =
    Update.step ~now:now_mono m_cf_home
      (Msg.Key_event
         {
           Keymap.Input.key = Keymap.Input.Down;
           mods = Keymap.Input.no_mods;
         })
  in
  Alcotest.(check bool)
    "Tools_compact + Thinking_full single Down advances immediately"
    true
    (not (String.equal txt_cf_top (render_dive_body m_cf_dn1)))

(* A [user] row another Keeper wrote carries that Keeper's name, and its
   header row is counted for scrolling. *)
let test_chat_peer_rows_carry_their_author_and_count_for_scrolling () =
  let cols, rows = (80, 24) in
  let mk_k name : Wire_keepers_roster.keeper_summary =
    {
      name;
      group = Some "org-alpha";
      company = "org-alpha";
      health = Wire_keepers_roster.Keeper_healthy;
      paused = false;
      keepalive_running = true;
      activation_mode = Wire_keepers_roster.Activation_autonomous;
      runtime = Wire_keepers_roster.Runs_on "rt-1";
      model_id = Some "model-1";
      current_task_id = None;
      context = Observed.known ~observed_at:now_mono (measured_context 0.25);
      total_turns = Observed.known ~observed_at:now_mono 10;
      last_turn_at_unix = Some now_unix;
      active_turn = None;
    }
  in
  let mk_msg ~id ~role ~content ts : Wire_chat_history.chat_message =
    {
      id;
      role;
      content;
      ts_unix = ts;
      turn_ref = None;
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
    }
  in
  let broadcast =
    Wire_chat_history.Role_peer
      {
        peer = Wire_chat_history.Peer_keeper "leader-1";
        surface = Some Wire_chat_history.Surface_broadcast;
      }
  in
  let direct =
    Wire_chat_history.Role_peer
      {
        peer = Wire_chat_history.Peer_keeper "reviewer-2";
        surface = Some Wire_chat_history.Surface_agent;
      }
  in
  let msgs =
    [
      mk_msg ~id:"p-top" ~role:broadcast ~content:"PEER_TOP_MARKER freeze lifted"
        (now_unix -. 900.0);
    ]
    @ List.init 8 (fun i ->
          mk_msg
            ~id:(Printf.sprintf "p-%d" i)
            ~role:(if i mod 2 = 0 then direct else broadcast)
            ~content:
              (Printf.sprintf
                 "PEER_BODY_%02d Long multi-word paragraph that wraps cleanly at eighty columns width."
                 i)
            (now_unix -. 800.0 +. float_of_int (i * 10)))
    @ [
        mk_msg ~id:"u-last" ~role:Wire_chat_history.Role_user
          ~content:"OPERATOR_LAST_MARKER" (now_unix -. 10.0);
      ]
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang:Say.Lang_en () in
  let fleet =
    m0.fleet
    |> Fleet_roster.apply_keepers ~observed_at:now_mono [ mk_k "alpha-1" ]
    |> Fleet_chat_stream.apply_chat_history ~observed_at:now_mono ~keeper:"alpha-1"
         { messages = msgs; has_more = false; next_cursor = None }
  in
  let m_chat =
    {
      m0 with
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat fleet;
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  let render_dive_body (m : Model.t) =
    let geom = Chat_transcript.chat_viewport_geometry ~model:m in
    let rect_h = geom.body_h + 3 in
    let bp = Ops_common.layout_bp m in
    let body_outer =
      Layout.inset_body bp (Rect.make ~x:0 ~y:0 ~w:cols ~h:rect_h)
    in
    let grid = Cell_grid.create ~cols ~rows:rect_h in
    let cache = Card.Cache.create () in
    Screen_keepers.render_dive ~name:"alpha-1" ~tab:Nav.Keeper_chat ~model:m
      ~cache ~rect:body_outer grid;
    grid_all_text grid
  in
  let txt_bot = render_dive_body m_chat in
  Alcotest.(check bool) "bottom frame shows the operator's last row" true
    (contains_sub ~needle:"OPERATOR_LAST_MARKER" txt_bot);
  let m_home, _ =
    Update.step ~now:now_mono m_chat
      (Msg.Key_event
         {
           Keymap.Input.key = Keymap.Input.Home;
           mods = Keymap.Input.no_mods;
         })
  in
  let txt_top = render_dive_body m_home in
  Alcotest.(check bool) "Home reaches the first peer row" true
    (contains_sub ~needle:"PEER_TOP_MARKER" txt_top);
  let m_dn1, _ =
    Update.step ~now:now_mono m_home
      (Msg.Key_event
         {
           Keymap.Input.key = Keymap.Input.Down;
           mods = Keymap.Input.no_mods;
         })
  in
  Alcotest.(check bool) "one Down after Home moves the frame (no uncounted rows)"
    true
    (not (String.equal txt_top (render_dive_body m_dn1)));
  (* Who wrote a peer row is data the row carries. The names below are the
     fixture's Keeper names and nothing else on this screen holds them, so a
     peer row drawn as the operator's own would show neither. *)
  Alcotest.(check bool) "the broadcast row carries its Keeper's name" true
    (contains_sub ~needle:"leader-1" txt_top);
  Alcotest.(check bool) "the direct row carries its Keeper's name" true
    (contains_sub ~needle:"reviewer-2" txt_top);
  let m_inline =
    { m_home with fleet = Fleet_transcript_view.cycle_origin_mode m_home.fleet }
  in
  Alcotest.(check bool) "inline origin mode still carries the peer's name" true
    (contains_sub ~needle:"leader-1" (render_dive_body m_inline));
  (* [Keeper_history_rows.peer_label] decides the route part of that header: a direct
     message is headed by its author alone, and a broadcast by the same author
     with a route after it. *)
  let label surface =
    Keeper_history_rows.peer_label Say.Lang_en (Wire_chat_history.Peer_keeper "leader-1")
      (Some surface)
  in
  Alcotest.(check string) "a direct row is headed by its author alone"
    "leader-1"
    (label Wire_chat_history.Surface_agent);
  let broadcast_label = label Wire_chat_history.Surface_broadcast in
  Alcotest.(check bool) "a broadcast row is headed by its author and a route"
    true
    (String.starts_with ~prefix:"leader-1" broadcast_label
    && not (String.equal broadcast_label "leader-1"))

let test_agui_chat_failure_persistence_dedup () =
  let cols, rows = (120, 36) in
  let mk_k name : Wire_keepers_roster.keeper_summary =
    {
      name;
      group = Some "alpha";
      company = "alpha";
      health = Wire_keepers_roster.Keeper_healthy;
      paused = false;
      keepalive_running = true;
      activation_mode = Wire_keepers_roster.Activation_autonomous;
      runtime = Wire_keepers_roster.Runs_on "rt-1";
      model_id = Some "model-1";
      current_task_id = None;
      context = Observed.known ~observed_at:now_mono (measured_context 0.25);
      total_turns = Observed.known ~observed_at:now_mono 3;
      last_turn_at_unix = Some now_unix;
      active_turn = None;
    }
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows ~lang:Say.Lang_ko () in
  let hist_msg : Wire_chat_history.chat_message =
    {
      id = "hist-1";
      role = Wire_chat_history.Role_user;
      content = "HISTORY_FIRST_MSG";
      ts_unix = now_unix -. 120.0;
      turn_ref = None;
      model_used = None;
      tool_call_id = None;
      tool_call_name = None;
      execution_id = None;
      provenance = operation_provenance "op-old" Accepted_user;
      failure_kind = None;
      thinking = None;
      retained_images = [];
      tool_meta = None;
      trace_tools = [];
    }
  in
  let m1 =
    {
      m0 with
      fleet =
        m0.fleet
        |> Fleet_roster.apply_keepers ~observed_at:now_mono [ mk_k "alpha-leader" ]
        |> Fleet_chat_stream.apply_chat_history ~observed_at:now_mono
             ~keeper:"alpha-leader"
             { messages = [ hist_msg ]; has_more = false; next_cursor = None };
      drafts = Drafts.set_active_keeper "alpha-leader" m0.drafts;
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  (* 1. Submit active turn A (direct), start streaming text, then submit Follow_up B *)
  let m2 = { m1 with drafts = Drafts.insert_text "ACTIVE_USER_A" m1.drafts } in
  let m3, _ = Update.execute_action ~now:now_mono m2 Keymap.Submit_steer in
  let req_a =
    match Drafts.active_tx_for_keeper ~keeper:"alpha-leader" m3.drafts with
    | Some tx -> tx.request_id
    | None -> Alcotest.fail "missing active tx A"
  in
  let m4, _ =
    Update.step ~now:now_mono m3
      (Msg.Chat_stream_chunk
         {
           epoch = m3.epoch;
           keeper = "alpha-leader";
           request_id = req_a;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_text_delta
               {
                 operation_id = Some req_a;
                 delta = "LIVE_STREAM_A_REPLY";
                 owner = Wire_chat_journal.Server_text;
               };
         })
  in
  let m5 = { m4 with drafts = Drafts.insert_text "QUEUED_FOLLOWUP_B" m4.drafts } in
  let m6, _ = Update.execute_action ~now:now_mono m5 Keymap.Submit_followup in
  let req_b =
    match List.rev (Drafts.pending_txs_for_keeper ~keeper:"alpha-leader" m6.drafts) with
    | tx :: _ -> tx.request_id
    | [] -> Alcotest.fail "missing queued tx B"
  in
  let m7, _ =
    Update.step ~now:now_mono m6
      (Msg.Chat_stream_chunk
         {
           epoch = m6.epoch;
           keeper = "alpha-leader";
           request_id = req_b;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_accepted
               {
                 operation_id = req_b;
                 queued_count = 1;
                 state = Keeper_chat_operation.State_name.Queued;
                 interactive_outcome = None;
                 control_token = None;
               };
         })
  in
  (* 2. Persisted failure reconciliation renders Role_request_failure ONCE with 0 duplicate user rows *)
  let m_err, _ =
    Update.step ~now:now_mono m7
      (Msg.Chat_stream_chunk
         {
           epoch = m7.epoch;
           keeper = "alpha-leader";
           request_id = req_a;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_error
               {
                 operation_id = Some req_a;
                 code = Some "turn_failed";
                 message = "provider failed";
               };
         })
  in
  let m_reconciled, _ =
    Update.step ~now:now_mono m_err
      (Msg.Http_reply
         {
           epoch = m_err.epoch;
           reply =
             Msg.Reply_chat_history
               {
                 keeper = "alpha-leader";
                 result =
                   Ok
                     {
                       messages =
                         [
                           hist_msg;
                           {
                             id = "hist-2";
                             role = Wire_chat_history.Role_user;
                             content = "ACTIVE_USER_A";
                             ts_unix = now_unix -. 10.0;
                             turn_ref = None;
                             model_used = None;
                             tool_call_id = None;
                             tool_call_name = None;
                             execution_id = None;
                             provenance = operation_provenance req_a Accepted_user;
                             failure_kind = None;
                             thinking = None;
                             retained_images = [];
                             tool_meta = None;
                             trace_tools = [];
                           };
                           {
                             id = "hist-3";
                             role = Wire_chat_history.Role_request_failure;
                             content = "provider failed";
                             ts_unix = now_unix -. 9.0;
                             turn_ref = None;
                             model_used = None;
                             tool_call_id = None;
                             tool_call_name = None;
                             execution_id = None;
                             provenance = operation_provenance req_a Settled_failure;
                             failure_kind = Some "turn_exception";
                             thinking = None;
                             retained_images = [];
                             tool_meta = None;
                             trace_tools = [];
                           };
                         ];
                       has_more = false;
                       next_cursor = None;
                     };
               };
         })
  in
  let grid_rec =
    render_to_grid ~cols ~rows
      (Screen_keepers.render_dive ~name:"alpha-leader" ~tab:Nav.Keeper_chat
         ~model:m_reconciled)
  in
  let txt_rec = grid_all_text grid_rec in
  Alcotest.(check int) "ACTIVE_USER_A appears exactly ONCE after failure persistence"
    1 (count_sub ~needle:"ACTIVE_USER_A" txt_rec);
  Alcotest.(check bool) "Role_request_failure renders failure_kind" true
    (contains_sub ~needle:"turn_exception" txt_rec)

let cadence_slot ~starts_at ~ok ~scheduled ~reacted ~chat ~own : Wire_turn_pulse.turn_slot =
  { starts_at; ok; rested = 0; failed = 0; scheduled; reacted; chat; own; unknown = 0 }

(* A window is the last [hours * 2] half-hour slots, the current one included,
   and a pulse known only from inside the window says so instead of reading
   as a quiet start. *)
let test_keeper_cadence_window_counts_causes () =
  let slot = Wire_turn_pulse.turn_slot_seconds in
  let now_unix = 1_795_400_000.0 in
  let current = int_of_float now_unix / slot * slot in
  let pulse : Wire_turn_pulse.turn_pulse =
    {
      known_since = now_unix -. 90_000.0;
      slots =
        [
          (* the 6h window's oldest slot starts 11 slots back; 12 is outside *)
          cadence_slot ~starts_at:(current - (12 * slot)) ~ok:2 ~scheduled:2 ~reacted:0 ~chat:0 ~own:0;
          cadence_slot ~starts_at:(current - (11 * slot)) ~ok:3 ~scheduled:1 ~reacted:1 ~chat:1 ~own:0;
          cadence_slot ~starts_at:current ~ok:1 ~scheduled:0 ~reacted:0 ~chat:0 ~own:1;
        ];
    }
  in
  let six = Keeper_cadence.window ~now_unix ~hours:6 pulse in
  Alcotest.(check (list int)) "6h: turns, scheduled, reacted, chat, own"
    [ 4; 1; 1; 1; 1 ] [ six.turns; six.scheduled; six.reacted; six.chat; six.own ];
  Alcotest.(check bool) "6h window is fully known" true (six.known_from = None);
  let day = Keeper_cadence.window ~now_unix ~hours:24 pulse in
  Alcotest.(check int) "24h counts every slot" 6 day.turns;
  let late_start = { pulse with known_since = now_unix -. 3_600.0 } in
  Alcotest.(check (option (float 0.5))) "a pulse known from inside the window names its start"
    (Some (now_unix -. 3_600.0)) (Keeper_cadence.window ~now_unix ~hours:6 late_start).known_from

let cadence_schedules json_rows =
  match
    Wire_schedules.decode_schedules_snapshot
      (Yojson.Safe.from_string
         (Printf.sprintf
            {|{"data":{"scheduledAutomation":{"__typename":"ScheduledAutomationPage","requestCount":0,"nextCursor":null,"counts":{"due":0},"wakeCounts":{"succeeded":0,"failed":0},"fsm":{"activeCount":0},"requests":[%s]}}}|}
            json_rows))
  with
  | Ok (rows, _) -> rows
  | Error e -> Alcotest.fail ("schedules decode: " ^ e)

let cadence_row ~id ~keeper ~next_due =
  Printf.sprintf
    {|{"scheduleInstanceId":"si-%s","scheduleId":"%s","status":"SCHEDULED","source":"OPERATOR_REQUEST",
       "scheduledBy":{"actorId":"op-1"},"requestedAt":1795173500.0,"createdAt":null,"editedAt":null,
       "dueAt":%s,"nextDueAt":%s,"recurrenceKind":"interval","recurrenceSummary":"every 15m",
       "payloadKind":"keeper_wake","payloadSupport":"SUPPORTED","payloadTarget":"%s",
       "payloadKeeperName":"%s","payloadSummary":"poll",
       "definition":{"__typename":"ScheduleOpaquePayloadDefinition","kind":"keeper_wake"},
       "lastWake":{"dueAt":1795173600.0,"startedAt":1795173600.0,"finishedAt":1795173605.0,"status":"SUCCEEDED","error":null,"keeperReactionEvidence":null},
       "keeperQueueEvidence":null,"runnerHold":null}|}
    id id next_due next_due keeper keeper

(* The earliest due time among the keeper's own schedules decides; another
   keeper's schedule does not. *)
let test_keeper_cadence_next_due () =
  let now_unix = 1_795_400_000.0 in
  let rows =
    cadence_schedules
      (String.concat ","
         [
           cadence_row ~id:"a" ~keeper:"alpha" ~next_due:"1795400900.0";
           cadence_row ~id:"b" ~keeper:"alpha" ~next_due:"1795400300.0";
           cadence_row ~id:"c" ~keeper:"beta" ~next_due:"1795399000.0";
         ])
  in
  let due ?(more_pages = false) name =
    Keeper_cadence.next_due ~now_unix ~more_pages (Keeper_cadence.keeper_schedules ~name rows)
  in
  Alcotest.(check bool) "alpha is due in 300s" true (due "alpha" = Keeper_cadence.Due_in 300.0);
  Alcotest.(check bool) "beta is 1000s late" true (due "beta" = Keeper_cadence.Late_by 1000.0);
  Alcotest.(check bool) "gamma has no schedule" true (due "gamma" = Keeper_cadence.No_schedule);
  Alcotest.(check bool) "gamma may lie past the page read" true
    (due ~more_pages:true "gamma" = Keeper_cadence.Past_page_read)

(* A keeper's schedule list reads in time order: the earliest next wake first,
   a late one included, and a row that names no next wake last. *)
let test_keeper_cadence_by_next_due () =
  let no_next =
    {|{"scheduleInstanceId":"si-none","scheduleId":"none","status":"RUNNING","source":"OPERATOR_REQUEST",
       "scheduledBy":{"actorId":"op-1"},"requestedAt":1795173500.0,"createdAt":null,"editedAt":null,
       "dueAt":1795400100.0,"nextDueAt":null,"recurrenceKind":"once","recurrenceSummary":"once",
       "payloadKind":"keeper_wake","payloadSupport":"SUPPORTED","payloadTarget":"alpha",
       "payloadKeeperName":"alpha","payloadSummary":"poll",
       "definition":{"__typename":"ScheduleOpaquePayloadDefinition","kind":"keeper_wake"},
       "lastWake":null,"keeperQueueEvidence":null,"runnerHold":null}|}
  in
  let rows =
    cadence_schedules
      (String.concat ","
         [
           cadence_row ~id:"later" ~keeper:"alpha" ~next_due:"1795400900.0";
           no_next;
           cadence_row ~id:"soon" ~keeper:"alpha" ~next_due:"1795400300.0";
           cadence_row ~id:"late" ~keeper:"alpha" ~next_due:"1795399000.0";
         ])
  in
  Alcotest.(check (list string)) "earliest next wake first, no next wake last"
    [ "late"; "soon"; "later"; "none" ]
    (List.map
       (fun (sc : Wire_schedules.schedule_row) -> sc.schedule_id)
       (Keeper_cadence.by_next_due rows))

let test_layer2_ops_cadence_outcomes_and_diagnostics () =
  let now_unix = 1795254000.0 in
  (* 1. Keeper_cadence.window exposes ok/rested/failed breakdown *)
  let slot_ts = (int_of_float now_unix / 1800) * 1800 in
  let pulse : Wire_turn_pulse.turn_pulse =
    {
      known_since = Float.of_int (slot_ts - 3600);
      slots =
        [
          {
            starts_at = slot_ts;
            ok = 3;
            rested = 2;
            failed = 1;
            scheduled = 4;
            reacted = 1;
            chat = 1;
            own = 0;
            unknown = 0;
          };
        ];
    }
  in
  let w = Keeper_cadence.window ~now_unix ~hours:6 pulse in
  Alcotest.(check int) "cadence total turns" 6 w.turns;
  Alcotest.(check int) "cadence ok" 3 w.ok;
  Alcotest.(check int) "cadence rested" 2 w.rested;
  Alcotest.(check int) "cadence failed" 1 w.failed;

  (* 2. Fleet_roster.path_rest_for gates on runnable keepers + Keeper_dive renders diagnostic banner *)
  let m0 = make_populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  let extras : Wire_keepers_roster.keeper_roster_extras =
    {
      sandbox_profiles = [];
      candle_balances_milli = [];
      candle_summary = None;
      turn_pulses = [];
      diagnostics =
        [
          ( "e-masc-the-leader"
          , {
              Wire_keeper_diagnostics.empty_keeper_diagnostics with
              runtime_blocker_summary = Some "Quota resting across lane";
              runtime_blocker_signature = Some "lane_quota_rest";
              runtime_path_rest =
                Some
                  {
                    status = "resting";
                    runtime_id = "claude-sonnet-4";
                    release_at_unix = Some (now_unix +. 600.0);
                    release_basis = Some "quota_reset";
                  };
            } );
        ];
      roster_total = Some 25;
      roster_truncated = true;
    }
  in
  let fleet = Fleet_roster.apply_roster_extras extras m0.fleet in
  let m1 =
    {
      m0 with
      fleet;
      freshness = { m0.freshness with last_wall_unix = now_unix };
    }
  in
  let leader =
    match Fleet_state.find_keeper ~name:"e-masc-the-leader" m1.fleet with
    | Some k -> k
    | None -> Alcotest.fail "e-masc-the-leader missing in populated model"
  in
  Alcotest.(check bool) "runnable keeper surfaces path_rest" true
    (Option.is_some (Fleet_roster.path_rest_for ~keeper:leader m1.fleet));
  Alcotest.(check bool) "paused keeper suppresses path_rest" false
    (Option.is_some
       (Fleet_roster.path_rest_for ~keeper:{ leader with paused = true } m1.fleet));
  let g_keepers =
    render_to_grid ~cols:140 ~rows:40 (Screen_keepers.render ~model:m1)
  in
  let txt_keepers = grid_all_text g_keepers in
  Alcotest.(check bool) "Keeper dive renders diagnostic blocker banner" true
    (contains_sub ~needle:"Quota resting" txt_keepers);
  (* Healthy keeper with benign server pass/direct_message produces 0 banner rows *)
  let benign_extras : Wire_keepers_roster.keeper_roster_extras =
    {
      extras with
      diagnostics =
        [
          ( "e-masc-the-leader"
          , {
              Wire_keeper_diagnostics.empty_keeper_diagnostics with
              operator_disposition = Some Wire_keeper_diagnostics.Disp_pass;
              operator_disposition_reason = Some "healthy";
              next_action = Some Wire_keeper_diagnostics.Action_direct_message;
            } );
        ];
    }
  in
  let m_benign =
    {
      m0 with
      attention = Attention.empty;
      work = Work_store.empty;
      fleet = Fleet_roster.apply_roster_extras benign_extras m0.fleet;
    }
  in
  Alcotest.(check int) "benign pass/direct_message emits 0 banner rows" 0
    (List.length
       (Keeper_banner.keeper_diagnostic_banner ~name:"e-masc-the-leader" m_benign));
  (* Layer 3: Empty Work > Inbox renders live server gate_resolved_row 'approve' honestly *)
  let gate_snap : Wire_gate.gate_snapshot =
    {
      generated_at = Some "2026-11-25T03:00:00Z";
      pending = [];
      pending_error = None;
      retry_meta = [];
      rules = [];
      rules_error = None;
      recent_resolved =
        [
          {
            id = "gr-1";
            event = "resolved";
            keeper = "e-masc-the-leader";
            tool = "masc_board_post";
            decision = "approve";
            decision_kind = Wire_gate.Gate_approved;
            decision_reason = Some "safe post";
            decision_source = Some "operator";
            actor = Some "jeong-sik";
            ts = now_unix -. 60.0;
          };
        ];
      recent_resolved_error = None;
      recent_resolved_partial = false;
      hitl = None;
    }
  in
  let m_server_audit =
    {
      m0 with
      attention = Attention.empty;
      work =
        {
          m0.work with
          active_tab = Nav.Work_inbox;
          recent_decisions_24h = [];
          gate_snapshot = Observed.known ~observed_at:now_mono gate_snap;
        };
    }
  in
  let shows ?(work = m_server_audit.work) lang needle =
    contains_sub ~needle
      (grid_all_text
         (render_to_grid ~cols:140 ~rows:40
            (Screen_work.render ~model:{ m_server_audit with lang; work })))
  in
  Alcotest.(check bool) "Empty Work Inbox surfaces the server's live 'approve' decision"
    true
    (shows Say.Lang_en "approve" && shows Say.Lang_en "masc_board_post");
  Alcotest.(check bool) "with Korean on, the decision is not left in English" true
    (shows Say.Lang_ko "masc_board_post" && not (shows Say.Lang_ko "approve"));
  let history_finds typed =
    let work =
      m_server_audit.work
      |> Work_store.set_inbox_subview Work_store.Inbox_history
      |> Work_store.set_filter typed
    in
    shows ~work Say.Lang_ko "masc_board_post"
  in
  Alcotest.(check (list bool))
    "typing the word on the badge into the search finds the decision"
    [ true; false; true ]
    (List.map history_finds [ "승인"; "거절"; "approve" ])

(* --- Chat history rows: laid out once, kept while nothing changed --- *)

let history_msg ~id ~role ~content ~thinking ~seconds_ago :
    Wire_chat_history.chat_message =
  {
    id;
    role;
    content;
    ts_unix = now_unix -. seconds_ago;
    turn_ref = Some "t-history";
    model_used = None;
    tool_call_id = None;
    tool_call_name = None;
    execution_id = None;
    provenance = None;
    failure_kind = None;
    thinking;
    retained_images = [];
    tool_meta = None;
    trace_tools = [];
  }

let apply_history keeper messages fleet =
  Fleet_chat_stream.apply_chat_history ~observed_at:now_mono ~keeper
    { messages; has_more = false; next_cursor = None }
    fleet

(* A fleet whose named keepers each store [n] Markdown messages. A reply
   carries a visible block of its thinking. *)
let make_history_model ~n keepers =
  let m = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_ko () in
  let message i =
    history_msg ~id:(Printf.sprintf "h-%d" i)
      ~role:(if i mod 2 = 0 then Wire_chat_history.Role_user else Wire_chat_history.Role_assistant)
      ~content:
        (Printf.sprintf
           "메시지 %d번입니다.\n\n- 항목 하나\n- 항목 둘\n\n```ocaml\nlet x = %d\n```"
           i i)
      ~thinking:
        (if i mod 2 = 0 then None
         else Some (Wire_chat_history.Thinking_visible (Printf.sprintf "생각 %d" i)))
      ~seconds_ago:(float_of_int (600 - i))
  in
  let messages = List.init n message in
  let fleet =
    Fleet_roster.apply_keepers ~observed_at:now_mono sample_keepers m.fleet
  in
  let fleet =
    List.fold_left
      (fun fleet keeper -> apply_history keeper messages fleet)
      fleet keepers
  in
  { m with fleet }

(* The chat tab of one keeper, drawn with or without kept history rows. *)
let draw_chat ?history_rows ~cols ~name model =
  render_to_grid ~cols ~rows:40
    (Screen_keepers.render_dive_with_history_rows ~name ~tab:Nav.Keeper_chat
       ~history_rows ~model)

let test_chat_history_rows_kept_draw_a_fresh_layout () =
  let name = "e-masc-the-leader" in
  let m = make_history_model ~n:24 [ name ] in
  let kept = Keeper_history_rows.History_rows.create () in
  let fresh = draw_chat ~cols:140 ~name m in
  Alcotest.(check bool) "the stored history is on screen" true
    (contains_sub ~needle:"항목 둘" (grid_all_text fresh));
  let first = draw_chat ~history_rows:kept ~cols:140 ~name m in
  let second = draw_chat ~history_rows:kept ~cols:140 ~name m in
  Alcotest.(check bool) "first draw from the kept rows draws the fresh layout"
    true (grids_draw_the_same fresh first);
  Alcotest.(check bool) "second draw from the kept rows draws the fresh layout"
    true (grids_draw_the_same fresh second);
  let s = Keeper_history_rows.History_rows.stats kept in
  Alcotest.(check int) "history laid out once" 1 s.misses;
  Alcotest.(check int) "second draw reused the rows" 1 s.hits;
  Alcotest.(check int) "one keeper kept" 1 s.entries

(* The messages the model stores for one keeper. *)
let stored_history (model : Model.t) keeper =
  match Fleet_state.String_map.find_opt keeper model.fleet.chat_histories with
  | Some obs -> (
      match Observed.to_option obs with
      | Some page -> page.messages
      | None -> Alcotest.fail "the stored history is not reported")
  | None -> Alcotest.fail "the keeper has no stored history"

let test_chat_history_rows_are_laid_out_again_when_an_input_changes () =
  let name = "e-masc-the-leader" in
  let m = make_history_model ~n:12 [ name ] in
  let kept = Keeper_history_rows.History_rows.create () in
  ignore (draw_chat ~history_rows:kept ~cols:140 ~name m);
  let with_one_more_message =
    {
      m with
      fleet =
        apply_history name
          (stored_history m name
          @ [
              history_msg ~id:"h-new" ~role:Wire_chat_history.Role_user
                ~content:"새 메시지" ~thinking:None ~seconds_ago:1.;
            ])
          m.fleet;
    }
  in
  (* Each one differs from [m] in a single input of the history rows. *)
  let changed =
    [
      ("a new message", with_one_more_message, 140);
      ("a narrower pane", m, 100);
      ("another theme", { m with theme_preset = Theme.Paper_light }, 140);
      ("another language", { m with lang = Say.Lang_en }, 140);
      ( "another time zone",
        { m with tz_offset_sec = m.tz_offset_sec + 3600 },
        140 );
      ( "another origin mode",
        { m with fleet = Fleet_transcript_view.cycle_origin_mode m.fleet },
        140 );
      ( "another tools mode",
        { m with fleet = Fleet_transcript_view.set_tools_mode Slash.Tools_results m.fleet },
        140 );
      ( "expanded turn details",
        { m with fleet = Fleet_transcript_view.toggle_turn_details m.fleet },
        140 );
      ( "another thinking mode",
        { m with fleet = Fleet_transcript_view.cycle_thinking_mode m.fleet },
        140 );
    ]
  in
  List.iter
    (fun (what, changed_model, cols) ->
      let fresh = draw_chat ~cols ~name changed_model in
      let from_kept = draw_chat ~history_rows:kept ~cols ~name changed_model in
      Alcotest.(check bool)
        (Printf.sprintf "%s: kept rows draw the fresh layout" what)
        true (grids_draw_the_same fresh from_kept))
    changed;
  let s = Keeper_history_rows.History_rows.stats kept in
  Alcotest.(check int) "every changed input laid the history out again" 10
    s.misses;
  Alcotest.(check int) "no changed input reused rows laid out for another" 0 s.hits

let test_chat_history_rows_keep_the_keepers_drawn_last () =
  let names = [ "e-masc-the-leader"; "code-reviewer"; "wkbl-growth" ] in
  let m = make_history_model ~n:4 names in
  let kept = Keeper_history_rows.History_rows.create ~capacity:2 () in
  let draw name = ignore (draw_chat ~history_rows:kept ~cols:140 ~name m) in
  List.iter draw
    [ "e-masc-the-leader"; "code-reviewer"; "e-masc-the-leader"; "wkbl-growth" ];
  let s = Keeper_history_rows.History_rows.stats kept in
  Alcotest.(check int) "two keepers kept" 2 s.entries;
  Alcotest.(check int) "three histories laid out" 3 s.misses;
  Alcotest.(check int) "the keeper drawn again reused its rows" 1 s.hits;
  Alcotest.(check int) "the keeper drawn longest ago was dropped" 1 s.evictions;
  draw "code-reviewer";
  let s = Keeper_history_rows.History_rows.stats kept in
  Alcotest.(check int) "a dropped keeper is laid out again" 4 s.misses;
  Alcotest.(check int) "the keeper now drawn longest ago was dropped" 2 s.evictions

let test_chat_history_rows_keep_one_slot_per_keeper () =
  let first = "e-masc-the-leader" in
  let second = "code-reviewer" in
  let m = make_history_model ~n:4 [ first; second ] in
  let kept = Keeper_history_rows.History_rows.create ~capacity:2 () in
  let draw name model =
    ignore (draw_chat ~history_rows:kept ~cols:140 ~name model)
  in
  (* The first keeper gets one more message. *)
  let with_one_more_message model =
    let extra =
      history_msg ~id:"h-new" ~role:Wire_chat_history.Role_user ~content:"새 메시지"
        ~thinking:None ~seconds_ago:1.
    in
    let messages = stored_history model first @ [ extra ] in
    { model with fleet = apply_history first messages model.fleet }
  in
  draw first m;
  draw second m;
  (* Both slots are taken. The keeper drawn first gets two messages in a
     row, each laid out again. *)
  let m1 = with_one_more_message m in
  draw first m1;
  let m2 = with_one_more_message m1 in
  draw first m2;
  draw second m;
  let s = Keeper_history_rows.History_rows.stats kept in
  Alcotest.(check int) "two keepers kept" 2 s.entries;
  Alcotest.(check int) "four histories laid out" 4 s.misses;
  Alcotest.(check int) "the other keeper still has its rows" 1 s.hits;
  Alcotest.(check int) "a new message dropped no keeper" 0 s.evictions

let test_chat_history_rows_tool_result_refs_cache_and_invalidation () =
  let keeper = "e-masc-the-leader" in
  let eid = "ex-layout-ref-1" in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let tool_msg : Wire_chat_history.chat_message =
    {
      (history_msg ~id:"h-tool-ref" ~role:Wire_chat_history.Role_tool
         ~content:{|{"cmd":"git status"}|} ~thinking:None ~seconds_ago:5.)
      with
      tool_call_id = Some "tc-ref-1";
      tool_call_name = Some "bash";
      execution_id = Some eid;
      tool_meta =
        Some
          {
            Wire_chat_history.status = Some Wire_chat_history.Trace_tool_ok;
            dur = Some "12ms";
            result = None;
          };
    }
  in
  let fleet =
    Fleet_roster.apply_keepers ~observed_at:now_mono sample_keepers m0.fleet
    |> apply_history keeper [ tool_msg ]
    |> Fleet_transcript_view.set_tools_mode Slash.Tools_full
  in
  let base_model =
    { m0 with fleet; keeper_context = Keeper_context_store.empty }
  in
  let kept = Keeper_history_rows.History_rows.create () in
  let check_step ~label ~expect_misses ~expect_hits ~prev_grid model =
    let fresh = draw_chat ~cols:140 ~name:keeper model in
    let from_kept = draw_chat ~history_rows:kept ~cols:140 ~name:keeper model in
    Alcotest.(check bool) (label ^ ": kept rows match fresh layout") true
      (grids_draw_the_same fresh from_kept);
    (match prev_grid with
    | Some prev ->
        Alcotest.(check bool) (label ^ ": layout updated from previous state")
          false (grids_draw_the_same prev from_kept)
    | None -> ());
    let s = Keeper_history_rows.History_rows.stats kept in
    Alcotest.(check int) (label ^ ": misses") expect_misses s.misses;
    Alcotest.(check int) (label ^ ": hits") expect_hits s.hits;
    (* Repeat unchanged frame: must hit with zero additional misses. *)
    let repeat = draw_chat ~history_rows:kept ~cols:140 ~name:keeper model in
    Alcotest.(check bool) (label ^ ": repeated unchanged frame matches") true
      (grids_draw_the_same from_kept repeat);
    let s2 = Keeper_history_rows.History_rows.stats kept in
    Alcotest.(check int) (label ^ ": repeated unchanged frame adds 0 misses")
      expect_misses s2.misses;
    Alcotest.(check int) (label ^ ": repeated unchanged frame records hit")
      (expect_hits + 1) s2.hits;
    from_kept
  in
  let g0 =
    check_step ~label:"baseline" ~expect_misses:1 ~expect_hits:0 ~prev_grid:None
      base_model
  in
  (* Additional unchanged frame check on baseline *)
  let g0_again = draw_chat ~history_rows:kept ~cols:140 ~name:keeper base_model in
  Alcotest.(check bool) "baseline third unchanged frame matches" true
    (grids_draw_the_same g0 g0_again);
  let s0 = Keeper_history_rows.History_rows.stats kept in
  Alcotest.(check int) "baseline still 1 miss across repeated unchanged frames"
    1 s0.misses;
  Alcotest.(check int) "baseline recorded 2 hits" 2 s0.hits;
  (* 1. mark_tool_result_inflight invalidates cache *)
  let kc1 =
    Keeper_context_store.mark_tool_result_inflight ~keeper ~execution_id:eid
      base_model.keeper_context
  in
  let g1 =
    check_step ~label:"inflight" ~expect_misses:2 ~expect_hits:2
      ~prev_grid:(Some g0) { base_model with keeper_context = kc1 }
  in
  (* 2. apply_tool_result page 0 invalidates cache *)
  let kc2 =
    Keeper_context_store.apply_tool_result ~observed_at:now_mono ~keeper
      ~execution_id:eid
      (Wire_keeper_tool_calls.Tool_result_page
         {
           keeper;
           execution_id = eid;
           source_id = "src-ref-1";
           body_sha256 = "sha-ref-1";
           recorded_bytes = 48;
           is_error = false;
           offset = 0;
           next_offset = 16;
           total_bytes = 48;
           eof = false;
           content = "PAGE0_PAYLOAD_A\n";
           encoding = "utf-8";
         })
      kc1
  in
  let g2 =
    check_step ~label:"page 0" ~expect_misses:3 ~expect_hits:3
      ~prev_grid:(Some g1) { base_model with keeper_context = kc2 }
  in
  (* 3. apply_tool_result page 1 invalidates cache *)
  let kc3 =
    Keeper_context_store.apply_tool_result ~observed_at:now_mono ~keeper
      ~execution_id:eid
      (Wire_keeper_tool_calls.Tool_result_page
         {
           keeper;
           execution_id = eid;
           source_id = "src-ref-1";
           body_sha256 = "sha-ref-1";
           recorded_bytes = 48;
           is_error = false;
           offset = 16;
           next_offset = 32;
           total_bytes = 48;
           eof = false;
           content = "PAGE1_PAYLOAD_B\n";
           encoding = "utf-8";
         })
      kc2
  in
  let g3 =
    check_step ~label:"page 1" ~expect_misses:4 ~expect_hits:4
      ~prev_grid:(Some g2) { base_model with keeper_context = kc3 }
  in
  (* 4. mark_tool_result_failed (continuation error) invalidates cache *)
  let kc4 =
    Keeper_context_store.mark_tool_result_failed ~at:now_mono ~keeper
      ~execution_id:eid ~reason:"HTTP 503 timeout" ~retryable:true kc3
  in
  let g4 =
    check_step ~label:"continuation failed" ~expect_misses:5 ~expect_hits:5
      ~prev_grid:(Some g3) { base_model with keeper_context = kc4 }
  in
  (* 5. mark_tool_result_conflict (409) invalidates cache *)
  let kc5 =
    Keeper_context_store.mark_tool_result_conflict ~at:now_mono ~keeper
      ~execution_id:eid ~reason:"source rotated" kc4
  in
  ignore
    (check_step ~label:"409 conflict" ~expect_misses:6 ~expect_hits:6
       ~prev_grid:(Some g4) { base_model with keeper_context = kc5 })

let test_tool_expand_live_trace_pagination_and_row_count_parity () =
  let keeper = "e-masc-the-leader" in
  let m0 = make_populated_model ~cols:120 ~rows:36 ~lang:Say.Lang_en in
  (* 1. Live KEEPER_TOOL_RESULT_READY with output_preview=None & ok=None expands to show Args + status/hydrated Result *)
  let live_fleet =
    m0.fleet
    |> Fleet_chat_stream.apply_chat_history ~observed_at:now_mono ~keeper
         { messages = []; has_more = false; next_cursor = None }
    |> Fleet_chat_stream.start_chat_stream ~keeper ~request_id:"req-ready-1"
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:"req-ready-1"
         (Wire_chat_stream.Chunk_tool_start
            {
              operation_id = Some "op-ready-1";
              tool_use_id = "scope-1-block-0";
              provider_tool_call_id = None;
              stream_scope = Some 1;
              tool_name = "bash";
              args_preview = Some {|{"cmd":"ls -la"}|};
            })
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper ~request_id:"req-ready-1"
         (Wire_chat_stream.Chunk_tool_end
            {
              operation_id = Some "op-ready-1";
              tool_use_id = "scope-1-block-0";
              tool_name = Some "bash";
              execution_id = Some "ex-live-1";
              ok = None;
              output_preview = None;
            })
  in
  let m_live_loading =
    {
      m0 with
      fleet = Fleet_transcript_view.set_tools_mode Slash.Tools_results live_fleet;
      keeper_context =
        Keeper_context_store.mark_tool_result_inflight ~keeper
          ~execution_id:"ex-live-1" m0.keeper_context;
    }
  in
  let txt_live_loading =
    grid_all_text
      (render_to_grid ~cols:120 ~rows:36
         (Screen_keepers.render_dive ~name:keeper ~tab:Nav.Keeper_chat
            ~model:m_live_loading))
  in
  Alcotest.(check bool) "live expanded card shows its args" true
    (contains_sub ~needle:"ls -la" txt_live_loading);
  let m_live_hydrated =
    {
      m_live_loading with
      keeper_context =
        Keeper_context_store.apply_tool_result ~observed_at:now_mono ~keeper
          ~execution_id:"ex-live-1"
          (Wire_keeper_tool_calls.Tool_result_page
             {
               keeper;
               execution_id = "ex-live-1";
               source_id = "src-live-1";
               body_sha256 = "sha-live";
               recorded_bytes = 49152;
               is_error = false;
               offset = 0;
               next_offset = 16384;
               total_bytes = 49152;
               eof = false;
               content = "HYDRATED_LIVE_RESULT_BODY";
               encoding = "utf-8";
             })
          m_live_loading.keeper_context;
    }
  in
  let txt_live_hydrated =
    grid_all_text
      (render_to_grid ~cols:120 ~rows:36
         (Screen_keepers.render_dive ~name:keeper ~tab:Nav.Keeper_chat
            ~model:m_live_hydrated))
  in
  Alcotest.(check bool) "live hydrated card renders hydrated Result content" true
    (contains_sub ~needle:"HYDRATED_LIVE_RESULT_BODY" txt_live_hydrated);
  (* 2. Keeper_tool_calls after tool_stats loads *)
  let call_row : Wire_keeper_tool_calls.tool_call_entry =
    {
      ts_unix = now_unix -. 10.0;
      tool = "bash";
      execution_id = Some "exec-page-1";
      tool_use_id = Some "tu-p1";
      turn_kind = Some "direct";
      duration_ms = Some 55.0;
      outcome = Wire_keeper_tool_calls.Succeeded;
      failure_class = None;
      execution_mode = None;
      batch_index = None;
      batch_size = None;
      definition_source = Some "core";
      input = `Assoc [ ("cmd", `String "cat out.txt") ];
      output = "preview";
      original_bytes = Some 49152;
      truncated_to = Some 1024;
      file_target = None;
    }
  in
  let kc_calls_only =
    Keeper_context_store.empty
    |> Keeper_context_store.apply_tool_stats ~observed_at:now_mono ~keeper
         {
           keeper;
           window_hours = 24;
           total_entries = 12;
           health = None;
           stale_reason = None;
           tools =
             [
               {
                 name = "bash";
                 call_count = 12;
                 success_count = 12;
                 failure_count = 0;
                 avg_duration_ms = 50;
                 p95_duration_ms = 90;
                 max_duration_ms = 120;
                 last_used_at = "2026-11-25T08:00:00Z";
               };
             ];
           timeline = [ { hour = "08:00"; call_count = 4; error_count = 0 } ];
         }
    |> Keeper_context_store.apply_tool_calls ~observed_at:now_mono ~keeper
         {
           keeper;
           count = 1;
           health = None;
           stale_reason = None;
           entries = [ call_row ];
         }
    |> Keeper_context_store.set_trace_section ~keeper
         Keeper_context_store.Trace_tool_calls
  in
  let kc_p0 =
    kc_calls_only
    |> Keeper_context_store.apply_tool_result ~observed_at:now_mono ~keeper
         ~execution_id:"exec-page-1"
         (Wire_keeper_tool_calls.Tool_result_page
            {
              keeper;
              execution_id = "exec-page-1";
              source_id = "src-p1";
              body_sha256 = "sha-p1";
              recorded_bytes = 49152;
              is_error = false;
              offset = 0;
              next_offset = 16384;
              total_bytes = 49152;
              eof = false;
              content = "FIRST_PAGE_DATA";
              encoding = "utf-8";
            })
  in
  let kc_row_left_out =
    Keeper_context_store.apply_tool_calls ~observed_at:now_mono ~keeper
      {
        keeper;
        count = 2;
        health = Some "coverage_gap";
        stale_reason = Some "tool call row execution_id bad";
        entries = [ call_row ];
      }
      kc_calls_only
  in
  Alcotest.(check bool) "Keeper_tool_calls names the row it leaves out" true
    (contains_sub ~needle:"execution_id bad"
       (grid_all_text
          (render_to_grid ~cols:160 ~rows:36
             (Screen_keepers.render_dive ~name:keeper ~tab:Nav.Keeper_trace
                ~model:{ m0 with keeper_context = kc_row_left_out }))));
  (* P2-6: Keeper_tool_calls right pane keeps page 0 on a continuation 404, a
     continuation failure and a 409 conflict, and carries an initial failure's
     reason *)
  let kc_absent =
    Keeper_context_store.mark_tool_result_absent ~keeper
      ~execution_id:"exec-page-1" kc_calls_only
  in
  let kc_cont_absent =
    Keeper_context_store.mark_tool_result_absent ~keeper
      ~execution_id:"exec-page-1" kc_p0
  in
  let txt_tc_cont_absent =
    grid_all_text
      (render_to_grid ~cols:160 ~rows:36
         (Screen_keepers.render_dive ~name:keeper ~tab:Nav.Keeper_trace
            ~model:{ m0 with keeper_context = kc_cont_absent }))
  in
  Alcotest.(check bool)
    "Keeper_tool_calls continuation 404 preserves page 0 content"
    true
    (contains_sub ~needle:"FIRST_PAGE_DATA" txt_tc_cont_absent);
  let kc_initial_failed =
    Keeper_context_store.mark_tool_result_failed ~at:now_mono ~keeper
      ~execution_id:"exec-page-1" ~reason:"HTTP 502 bad gateway" ~retryable:true
      kc_absent
  in
  let txt_tc_initial_failed =
    grid_all_text
      (render_to_grid ~cols:140 ~rows:36
         (Screen_keepers.render_dive ~name:keeper ~tab:Nav.Keeper_trace
            ~model:{ m0 with keeper_context = kc_initial_failed }))
  in
  Alcotest.(check bool) "Keeper_tool_calls carries the initial failure's reason" true
    (contains_sub ~needle:"HTTP 502" txt_tc_initial_failed);
  let kc_cont_failed =
    Keeper_context_store.mark_tool_result_failed ~at:now_mono ~keeper
      ~execution_id:"exec-page-1"
      ~reason:"HTTP 503 Authorization: Bearer secret_err_tok_99" ~retryable:true
      kc_p0
  in
  let txt_tc_cont_failed =
    grid_all_text
      (render_to_grid ~cols:160 ~rows:36
         (Screen_keepers.render_dive ~name:keeper ~tab:Nav.Keeper_trace
            ~model:{ m0 with keeper_context = kc_cont_failed }))
  in
  Alcotest.(check bool)
    "Keeper_tool_calls continuation failure preserves page 0 content + scrubs secret"
    true
    (contains_sub ~needle:"FIRST_PAGE_DATA" txt_tc_cont_failed
     && contains_sub ~needle:"HTTP 503" txt_tc_cont_failed
     && not (contains_sub ~needle:"secret_err_tok_99" txt_tc_cont_failed));
  let kc_conflict =
    Keeper_context_store.mark_tool_result_conflict ~at:now_mono ~keeper
      ~execution_id:"exec-page-1" ~reason:"source_id mismatch" kc_p0
  in
  let txt_tc_conflict =
    grid_all_text
      (render_to_grid ~cols:160 ~rows:36
         (Screen_keepers.render_dive ~name:keeper ~tab:Nav.Keeper_trace
            ~model:{ m0 with keeper_context = kc_conflict }))
  in
  Alcotest.(check bool)
    "Keeper_tool_calls 409 conflict preserves page 0 content"
    true
    (contains_sub ~needle:"FIRST_PAGE_DATA" txt_tc_conflict);
  (* 3. 1:1 count_transcript_rows vs Keeper_dive Home/Down parity with expanded Role_tool,
        Role_assistant trace_tools, and live stream hydrated tool + History_rows invalidation *)
  let parity_msgs : Wire_chat_history.chat_message list =
    [
      {
        Wire_chat_history.id = "p-user-top";
        role = Wire_chat_history.Role_user;
        content = "TOP_EXPANDED_PARITY_001 Please inspect tools";
        ts_unix = now_unix -. 600.0;
        turn_ref = Some "tr-p1";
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
        Wire_chat_history.id = "p-approval-1";
        role =
          Wire_chat_history.Role_approval
            {
              tool_name = Some "bash";
              held_tool = None;
              phase = Keeper_approval_lifecycle.Approval_requested;
              decided_by = None;
              call_summary = Some "git status";
            };
        content = "";
        ts_unix = now_unix -. 550.0;
        turn_ref = None;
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
        Wire_chat_history.id = "p-tool-1";
        role = Wire_chat_history.Role_tool;
        content = {|{"cmd":"git status"}|};
        ts_unix = now_unix -. 500.0;
        turn_ref = Some "tr-p1";
        model_used = None;
        tool_call_id = Some "tc-p1";
        tool_call_name = Some "bash";
        execution_id = Some "ex-hist-1";
        provenance = None;
        failure_kind = None;
        thinking = None;
        retained_images = [];
        tool_meta =
          Some
            {
              Wire_chat_history.status = Some Wire_chat_history.Trace_tool_ok;
              dur = Some "18ms";
              result = None;
            };
        trace_tools = [];
      };
      {
        Wire_chat_history.id = "p-asst-1";
        role = Wire_chat_history.Role_assistant;
        content = "Both trace tools completed cleanly across lines.\nSecond paragraph here.";
        ts_unix = now_unix -. 400.0;
        turn_ref = Some "tr-p1";
        model_used = Some "claude-sonnet-4-6";
        tool_call_id = None;
        tool_call_name = None;
        execution_id = None;
        provenance = None;
        failure_kind = None;
        thinking = Some (Wire_chat_history.Thinking_visible "Reviewing tool outputs.");
        retained_images = [];
        tool_meta = None;
        trace_tools =
          [
            {
              Wire_chat_history.name = "read_file";
              tool_call_id = Some "tc-tr-1";
              execution_id = Some "ex-trace-1";
              status = Some Wire_chat_history.Trace_tool_ok;
              dur = Some "12ms";
              args = Some {|{"path":"a.ml"}|};
              result = None;
            };
            {
              Wire_chat_history.name = "grep";
              tool_call_id = Some "tc-tr-2";
              execution_id = None;
              status = Some Wire_chat_history.Trace_tool_err;
              dur = Some "5ms";
              args = Some {|{"pattern":"foo"}|};
              result = Some "line1\nline2\nline3";
            };
          ];
      };
    ]
    @ List.init 8 (fun i ->
          {
            Wire_chat_history.id = Printf.sprintf "p-pad-%d" i;
            role =
              if i mod 2 = 0 then Wire_chat_history.Role_user
              else Wire_chat_history.Role_assistant;
            content =
              Printf.sprintf "Filler turn %d to exceed viewport height cleanly." i;
            ts_unix = now_unix -. float_of_int (300 - (i * 20));
            turn_ref = Some (Printf.sprintf "tr-pad-%d" i);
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
          })
  in
  let kc_parity =
    m_live_hydrated.keeper_context
    |> Keeper_context_store.apply_tool_result ~observed_at:now_mono ~keeper
         ~execution_id:"ex-hist-1"
         (Wire_keeper_tool_calls.Tool_result_page
            {
              keeper;
              execution_id = "ex-hist-1";
              source_id = "src-h1";
              body_sha256 = "sha-h1";
              recorded_bytes = 32768;
              is_error = false;
              offset = 0;
              next_offset = 16384;
              total_bytes = 32768;
              eof = false;
              content =
                String.concat "\n"
                  (List.init 15 (fun i -> Printf.sprintf "hist_line_%02d" (i + 1)));
              encoding = "utf-8";
            })
    |> Keeper_context_store.apply_tool_result ~observed_at:now_mono ~keeper
         ~execution_id:"ex-trace-1"
         (Wire_keeper_tool_calls.Tool_result_page
            {
              keeper;
              execution_id = "ex-trace-1";
              source_id = "src-t1";
              body_sha256 = "sha-t1";
              recorded_bytes = 256;
              is_error = false;
              offset = 0;
              next_offset = 256;
              total_bytes = 256;
              eof = true;
              content = "TRACE_HYDRATED_BODY";
              encoding = "utf-8";
            })
  in
  let fleet_parity =
    live_fleet
    |> Fleet_roster.select_keeper keeper
    |> Fleet_chat_stream.apply_chat_history ~observed_at:now_mono ~keeper
         { messages = parity_msgs; has_more = false; next_cursor = None }
  in
  let parity_cols = 90 in
  let parity_rows = 24 in
  let render_dive_chat (m : Model.t) =
    let geom = Chat_transcript.chat_viewport_geometry ~model:m in
    let banner_h =
      List.length
        (Keeper_banner.shown_banner ~name:keeper ~avail_h:(geom.body_h + 4) m)
    in
    let rect_h = geom.body_h + 3 + banner_h in
    let bp = Ops_common.layout_bp m in
    let body_outer =
      Layout.inset_body bp (Rect.make ~x:0 ~y:0 ~w:parity_cols ~h:rect_h)
    in
    let grid = Cell_grid.create ~cols:parity_cols ~rows:rect_h in
    let cache = Card.Cache.create () in
    Screen_keepers.render_dive ~name:keeper ~tab:Nav.Keeper_chat ~model:m
      ~cache ~rect:body_outer grid;
    grid_all_text grid
  in
  List.iter
    (fun (mode_lbl, mode) ->
      let m_base =
        {
          m0 with
          viewport = { Model.cols = parity_cols; rows = parity_rows };
          breakpoint = Model.Compact;
          fleet = Fleet_transcript_view.set_tools_mode mode fleet_parity;
          keeper_context = kc_parity;
          nav =
            {
              m0.nav with
              workspace = Nav.Keepers;
              zoomed = true;
              pane_index = 0;
            };
        }
      in
      let m_home, _ =
        Update.step ~now:now_mono m_base
          (Msg.Key_event
             { Keymap.Input.key = Keymap.Input.Home; mods = Keymap.Input.no_mods })
      in
      let txt_top = render_dive_chat m_home in
      Alcotest.(check bool)
        (mode_lbl ^ ": Home reaches TOP_EXPANDED_PARITY_001") true
        (contains_sub ~needle:"TOP_EXPANDED_PARITY_001" txt_top);
      let m_dn, _ =
        Update.step ~now:now_mono m_home
          (Msg.Key_event
             { Keymap.Input.key = Keymap.Input.Down; mods = Keymap.Input.no_mods })
      in
      let txt_dn = render_dive_chat m_dn in
      Alcotest.(check bool)
        (mode_lbl ^ ": single Down immediately scrolls (0 dead presses)") true
        (not (String.equal txt_top txt_dn)))
    [
      ("Tools_compact", Slash.Tools_compact);
      ("Tools_results", Slash.Tools_results);
      ("Tools_full", Slash.Tools_full);
    ];
  (* History_rows cache invalidates immediately when /tool-result arrives *)
  let kept = Keeper_history_rows.History_rows.create ~capacity:2 () in
  let m_before =
    {
      m0 with
      fleet = Fleet_transcript_view.set_tools_mode Slash.Tools_full fleet_parity;
      keeper_context = Keeper_context_store.empty;
    }
  in
  let g_before = draw_chat ~history_rows:kept ~cols:120 ~name:keeper m_before in
  let m_after = { m_before with keeper_context = kc_parity } in
  let g_after = draw_chat ~history_rows:kept ~cols:120 ~name:keeper m_after in
  Alcotest.(check bool) "History_rows cache invalidates when /tool-result arrives"
    false (grids_draw_the_same g_before g_after);
  Alcotest.(check int) "History_rows recorded 2 misses across tool-result arrival" 2
    (Keeper_history_rows.History_rows.stats kept).misses;
  (* Continuation failure invalidates History_rows, preserves page content,
     and maintains 1:1 count_transcript_rows vs Keeper_dive parity *)
  let kc_parity_err =
    Keeper_context_store.mark_tool_result_failed ~at:now_mono ~keeper
      ~execution_id:"ex-hist-1" ~reason:"HTTP 503 timeout" ~retryable:true
      kc_parity
  in
  let m_top_base =
    let m_tmp =
      {
        m0 with
        viewport = { Model.cols = parity_cols; rows = parity_rows };
        breakpoint = Model.Compact;
        fleet = Fleet_transcript_view.set_tools_mode Slash.Tools_full fleet_parity;
        keeper_context = kc_parity;
        nav =
          {
            m0.nav with
            workspace = Nav.Keepers;
            zoomed = true;
            pane_index = 0;
          };
      }
    in
    let m_home, _ =
      Update.step ~now:now_mono m_tmp
        (Msg.Key_event
           { Keymap.Input.key = Keymap.Input.Home; mods = Keymap.Input.no_mods })
    in
    m_home
  in
  let kept_err = Keeper_history_rows.History_rows.create ~capacity:2 () in
  let g_top_ok = draw_chat ~history_rows:kept_err ~cols:120 ~name:keeper m_top_base in
  let m_err_home = { m_top_base with keeper_context = kc_parity_err } in
  let g_top_err = draw_chat ~history_rows:kept_err ~cols:120 ~name:keeper m_err_home in
  Alcotest.(check bool)
    "History_rows cache invalidates when continuation error is recorded" false
    (grids_draw_the_same g_top_ok g_top_err);
  Alcotest.(check int)
    "History_rows recorded 2 misses across continuation error" 2
    (Keeper_history_rows.History_rows.stats kept_err).misses;
  let txt_top_err = grid_all_text g_top_err in
  Alcotest.(check bool)
    "Keeper_chat continuation error preserves page content"
    true
    (contains_sub ~needle:"hist_line_01" txt_top_err);
  let txt_err_top = render_dive_chat m_err_home in
  let m_err_dn, _ =
    Update.step ~now:now_mono m_err_home
      (Msg.Key_event
         { Keymap.Input.key = Keymap.Input.Down; mods = Keymap.Input.no_mods })
  in
  Alcotest.(check bool)
    "Keeper_chat continuation error maintains 1:1 Home/Down scroll parity" true
    (not (String.equal txt_err_top (render_dive_chat m_err_dn)));
  (* P3-3: Hydrated /tool-result JSON with bearer tokens in non-secret fields is scrubbed in Keeper_chat *)
  let hydrated_bearer_inline = "hydrated_jwt_inline_secret_7788" in
  let hydrated_bearer_nl = "hydrated_jwt_nl_secret_9900" in
  let kc_bearer_hydrated =
    Keeper_context_store.empty
    |> Keeper_context_store.apply_tool_result ~observed_at:now_mono ~keeper
         ~execution_id:"ex-live-1"
         (Wire_keeper_tool_calls.Tool_result_page
            {
              keeper;
              execution_id = "ex-live-1";
              source_id = "src-sec-1";
              body_sha256 = "sha-sec-1";
              recorded_bytes = 256;
              is_error = false;
              offset = 0;
              next_offset = 256;
              total_bytes = 256;
              eof = true;
              content =
                Printf.sprintf
                  {|{"cmd":"curl -H 'Authorization: Bearer %s' https://api.example.invalid","log":"Bearer\n%s","ok":true}|}
                  hydrated_bearer_inline hydrated_bearer_nl;
              encoding = "utf-8";
            })
  in
  let txt_hydrated_sec =
    grid_all_text
      (render_to_grid ~cols:140 ~rows:36
         (Screen_keepers.render_dive ~name:keeper ~tab:Nav.Keeper_chat
            ~model:
              {
                m_live_hydrated with
                fleet = Fleet_transcript_view.set_tools_mode Slash.Tools_full live_fleet;
                keeper_context = kc_bearer_hydrated;
              }))
  in
  Alcotest.(check bool)
    "hydrated /tool-result scrubs inline Bearer token in non-secret JSON field"
    false (contains_sub ~needle:hydrated_bearer_inline txt_hydrated_sec);
  Alcotest.(check bool)
    "hydrated /tool-result scrubs newline-delimited Bearer token in non-secret JSON field"
    false (contains_sub ~needle:hydrated_bearer_nl txt_hydrated_sec);
  Alcotest.(check bool)
    "hydrated /tool-result renders [redacted] marker" true
    (contains_sub ~needle:"[redacted]" txt_hydrated_sec)

let test_keeper_dive_peer_label_sanitizes_controls () =
  let open Wire_chat_history in
  let discord ?server_name ?channel_name () =
    Some
      (Surface_discord
         { reply_origin = None; location = { server_name; channel_name } })
  in
  Alcotest.(check string) "strips ANSI/C0/bidi controls and omits control-only channel"
    "minsu · Discord · 연구실"
    (Keeper_history_rows.peer_label Say.Lang_ko
       (Peer_external "\x1b[31mminsu\x1b[0m\r\n")
       (discord ~server_name:"\x1b]0;evil\x07연구실\u{202E}"
          ~channel_name:"\x1b[31m\x00\x1f" ()));
  (* The label must tell an agent session apart from a Keeper of the same
     name; the words that mark it are screen text and stay unpinned. *)
  let session_label lang name =
    Keeper_history_rows.peer_label lang (Peer_agent_session name) (Some Surface_agent)
  in
  let keeper_label lang name =
    Keeper_history_rows.peer_label lang (Peer_keeper name) (Some Surface_agent)
  in
  List.iter
    (fun lang ->
       Alcotest.(check bool) "agent session label carries its name" true
         (contains_sub ~needle:"codex-session" (session_label lang "codex-session"));
       Alcotest.(check bool) "agent session is not drawn as a Keeper" true
         (session_label lang "codex-session" <> keeper_label lang "codex-session"))
    [ Say.Lang_ko; Say.Lang_en ];
  Alcotest.(check bool) "control-only agent session name still marks the kind" true
    (String.trim (session_label Say.Lang_ko "\x1b[31m \r\n") <> "")

let test_roster_priority_sort_and_columns () =
  let base_k =
    match sample_keepers with
    | k :: _ -> k
    | [] -> Alcotest.fail "sample_keepers must be non-empty"
  in
  let mk name ?(group = "org-alpha") health ?(paused = false)
      ?(active_turn = None) () : Wire_keepers_roster.keeper_summary =
    { base_k with name; group = Some group; company = group; health; paused; active_turn }
  in
  let rest : Wire_keeper_diagnostics.runtime_path_rest =
    {
      status = "resting";
      runtime_id = "lane-1";
      release_at_unix = Some (now_unix +. 60.0);
      release_basis = Some "quota_reset";
    }
  in
  let k_fail = mk "failing" Wire_keepers_roster.Keeper_failing () in
  let k_deg = mk "degraded" Wire_keepers_roster.Keeper_degraded () in
  let k_rest = mk "resting" Wire_keepers_roster.Keeper_healthy () in
  let k_work = mk "working" Wire_keepers_roster.Keeper_working () in
  let k_heal_a = mk "healthy-a" Wire_keepers_roster.Keeper_healthy () in
  let k_heal_b = mk "healthy-b" Wire_keepers_roster.Keeper_healthy () in
  let k_idle = mk "idle" Wire_keepers_roster.Keeper_idle () in
  let k_paused = mk "paused" Wire_keepers_roster.Keeper_paused ~paused:true () in
  let k_off = mk "offline" Wire_keepers_roster.Keeper_offline () in
  Alcotest.(check int) "attention rank is 0" 0
    (Fleet_roster.roster_priority_rank ~has_attention:true k_off);
  Alcotest.(check int) "failing rank is 1" 1
    (Fleet_roster.roster_priority_rank ~has_attention:false k_fail);
  Alcotest.(check int) "degraded rank is 2" 2
    (Fleet_roster.roster_priority_rank ~has_attention:false k_deg);
  Alcotest.(check int) "runnable path_rest elevates healthy to rank 2" 2
    (Fleet_roster.roster_priority_rank ~has_attention:false ~path_rest:rest
       k_rest);
  Alcotest.(check int) "paused ignores path_rest" 5
    (Fleet_roster.roster_priority_rank ~has_attention:false ~path_rest:rest
       k_paused);
  Alcotest.(check int) "working rank is 3" 3
    (Fleet_roster.roster_priority_rank ~has_attention:false k_work);
  Alcotest.(check int) "healthy rank is 4" 4
    (Fleet_roster.roster_priority_rank ~has_attention:false k_heal_a);
  Alcotest.(check int) "idle rank is 5" 5
    (Fleet_roster.roster_priority_rank ~has_attention:false k_idle);
  Alcotest.(check int) "offline rank is 6" 6
    (Fleet_roster.roster_priority_rank ~has_attention:false k_off);
  let fleet =
    Fleet_state.empty
    |> Fleet_roster.set_wall_unix now_unix
    |> Fleet_roster.apply_keepers ~observed_at:now_mono
         [
           k_off;
           k_idle;
           k_heal_b;
           k_paused;
           k_work;
           k_heal_a;
           k_rest;
           k_deg;
           k_fail;
         ]
    |> Fleet_roster.apply_roster_extras
         {
           sandbox_profiles = [];
           candle_balances_milli = [];
           candle_summary = None;
           turn_pulses = [];
           diagnostics =
             [
               ( "resting"
               , {
                   Wire_keeper_diagnostics.empty_keeper_diagnostics with
                   runtime_path_rest = Some rest;
                 } );
             ];
           roster_total = None;
           roster_truncated = false;
         }
  in
  let expected_order =
    [
      "failing";
      "degraded";
      "resting";
      "working";
      "healthy-a";
      "healthy-b";
      "idle";
      "paused";
      "offline";
    ]
  in
  let names_of ks =
    List.map (fun (k : Wire_keepers_roster.keeper_summary) -> k.name) ks
  in
  let walk_down f n =
    let rec loop f rem acc =
      if rem = 0 then List.rev acc
      else
        let f' = Fleet_roster.move_selection ~viewport_rows:20 ~delta:1 f in
        loop f' (rem - 1) (f'.selected_keeper :: acc)
    in
    loop f (n - 1) [ f.selected_keeper ]
  in
  let expected_opts = List.map (fun s -> Some s) expected_order in
  Alcotest.(check (list string))
    "Fleet_companies grouped order prioritizes failing/degraded/path_rest"
    expected_order
    (names_of (Fleet_roster.filtered_keepers fleet));
  Alcotest.(check (list (option string)))
    "Fleet_companies move_selection ~delta:1 walks exact sorted order"
    expected_opts
    (walk_down fleet (List.length expected_order));
  let fleet_attn = Fleet_roster.set_fleet_mode Nav.Fleet_attention fleet in
  Alcotest.(check (list string))
    "Fleet_attention order matches shared comparator"
    expected_order
    (names_of (Fleet_roster.filtered_keepers fleet_attn));
  Alcotest.(check (list (option string)))
    "Fleet_attention move_selection ~delta:1 walks exact sorted order"
    expected_opts
    (walk_down fleet_attn (List.length expected_order));
  (* Attention-blocked healthy keeper synced via Model.rebuild_attention walks at rank 0 ahead of failing *)
  let ask0 =
    match sample_asks with
    | a :: _ -> a
    | [] -> Alcotest.fail "sample_asks must be non-empty"
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let m_with_ask =
    {
      m0 with
      fleet;
      work =
        {
          m0.work with
          asks = Observed.known ~observed_at:now_mono [ { ask0 with keeper = "healthy-b" } ];
        };
    }
    |> Model.rebuild_attention
  in
  let expected_with_attn =
    [
      "healthy-b";
      "failing";
      "degraded";
      "resting";
      "working";
      "healthy-a";
      "idle";
      "paused";
      "offline";
    ]
  in
  let expected_attn_opts = List.map (fun s -> Some s) expected_with_attn in
  let reset_to_first f =
    {
      f with
      Fleet_state.selected_keeper = Some "healthy-b";
      selected_index = 0;
      scroll_offset = 0;
    }
  in
  let fc_attn = reset_to_first m_with_ask.fleet in
  Alcotest.(check (list string))
    "Model.rebuild_attention promotes attention-blocked healthy keeper ahead of failing"
    expected_with_attn
    (names_of (Fleet_roster.filtered_keepers fc_attn));
  Alcotest.(check (list (option string)))
    "Fleet_companies move_selection ~delta:1 walks attention-blocked keeper first"
    expected_attn_opts
    (walk_down fc_attn (List.length expected_with_attn));
  let fa_attn =
    Fleet_roster.set_fleet_mode Nav.Fleet_attention m_with_ask.fleet
    |> reset_to_first
  in
  Alcotest.(check (list (option string)))
    "Fleet_attention move_selection ~delta:1 walks attention-blocked keeper first"
    expected_attn_opts
    (walk_down fa_attn (List.length expected_with_attn));
  let col_ids cols = List.map (fun (c : Table.column) -> c.id) cols in
  Alcotest.(check (list string))
    "narrow width omits trail and zero spark columns"
    [ "status"; "keeper"; "task"; "ctx"; "infra"; "next" ]
    (col_ids
       (Screen_keepers.roster_columns_for ~width:90 ~has_nonzero_trail:true
          ~has_nonzero_spark:false));
  Alcotest.(check (list string))
    "wide width omits zero-value trail while keeping spark"
    [ "status"; "keeper"; "task"; "ctx"; "infra"; "spark"; "next" ]
    (col_ids
       (Screen_keepers.roster_columns_for ~width:120 ~has_nonzero_trail:false
          ~has_nonzero_spark:false));
  Alcotest.(check (list string))
    "non-narrow width keeps nonzero trail and spark"
    [ "status"; "keeper"; "task"; "ctx"; "infra"; "spark"; "next"; "trail" ]
    (col_ids
       (Screen_keepers.roster_columns_for ~width:100 ~has_nonzero_trail:true
          ~has_nonzero_spark:true))

(* A list that was not read has no count and is not called empty, neither in
   its own card nor in the heading or pill above it. *)
let test_a_list_that_was_not_read_is_not_counted () =
  let text render = grid_all_text (render_to_grid ~cols:140 ~rows:40 render) in
  let check label expected needle text =
    Alcotest.(check bool) (label ^ ": " ^ needle) expected (contains_sub ~needle text)
  in
  let unread =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40
      ~lang:Say.Lang_en ()
  in
  let read = make_populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  let keepers model = text (Screen_keepers.render ~model) in
  check "unread roster" true "Keepers Fleet" (keepers unread);
  check "unread roster" false "0 Keepers Fleet" (keepers unread);
  check "unread roster" false "0 companies" (keepers unread);
  check "read roster" true
    (Printf.sprintf "%d Keepers Fleet" (List.length sample_keepers))
    (keepers read);
  let work_of name model =
    text (Screen_keepers.render_dive ~name ~tab:Nav.Keeper_work_sandbox ~model)
  in
  List.iter
    (fun claim ->
      check "unread Keeper work" false claim (work_of "music-sensei" unread);
      check "read Keeper work" true claim (work_of "music-sensei" read))
    [ "Assigned Tasks (0)"; "No assigned tasks"; "Schedules (0)";
      "Recent Board Posts (0)"; "No recent Board posts" ];
  let planning_failed =
    { unread with
      work =
        { unread.work with
          planning =
            Observed.failed ~reason:"http 503" ~retryable:true ~at:now_mono } }
  in
  check "failed Keeper work" true "Tasks read failed: http 503"
    (work_of "music-sensei" planning_failed);
  let on_tab tab (model : Model.t) =
    text
      (Screen_work.render
         ~model:{ model with work = Work_store.set_tab tab model.work })
  in
  check "unread Tasks" false "Tasks (" (on_tab Nav.Work_tasks unread);
  check "read Tasks" true "Tasks (" (on_tab Nav.Work_tasks read);
  let gate ?rules_error ?recent_resolved_error () =
    let snapshot : Wire_gate.gate_snapshot =
      { generated_at = None; pending = []; pending_error = None; retry_meta = [];
        rules = []; rules_error; recent_resolved = []; recent_resolved_error;
        recent_resolved_partial = false; hitl = None }
    in
    on_tab Nav.Work_inbox
      { unread with
        work = Work_store.apply_gate_snapshot ~observed_at:now_mono snapshot unread.work }
  in
  List.iter
    (fun pill ->
      check "unread Gate" false pill (on_tab Nav.Work_inbox unread);
      check "read Gate" true pill (gate ()))
    [ "Always Rules (0)"; "History (0)" ];
  check "Gate without its rules" false "Always Rules (0)"
    (gate ~rules_error:"store unavailable" ());
  check "Gate without its history" false "History (0)"
    (gate ~recent_resolved_error:"store unavailable" ())

(* The Board screen's own search does not decide what a Keeper's work tab says
   the Keeper wrote, and the tab scrolls over the rows it draws. *)
let test_a_board_search_does_not_hide_a_keepers_posts () =
  let name = "e-masc-the-leader" in
  let tab = Nav.Keeper_work_sandbox in
  let read = make_populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  let searched =
    { read with knowledge = { read.knowledge with filter_query = "no such words" } }
  in
  Alcotest.(check int) "the Board screen lists nothing" 0
    (List.length (Knowledge_board_store.filtered_posts searched.knowledge));
  let limit model =
    Update_nav_scroll_limits.keeper_tab_max_scroll ~embedded:false model ~name ~tab
  in
  Alcotest.(check int) "the scroll limit stays" (limit read) (limit searched);
  let text model =
    grid_all_text
      (render_to_grid ~cols:140 ~rows:80 (Screen_keepers.render_dive ~name ~tab ~model))
  in
  Alcotest.(check bool) "the Keeper's post is listed" true
    (contains_sub ~needle:"Recent Board Posts (1)" (text searched))

(* A work tab taller than its pane scrolls to its last row and no further,
   whatever the blocks above the posts say. *)
let test_the_work_tab_scrolls_to_its_last_row () =
  let name = "e-masc-the-leader" in
  let read = make_populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en in
  let feed : Wire_board.board_feed =
    match Observed.to_option read.knowledge.board with
    | Some ({ Wire_board.posts = [ post ]; _ } as feed) ->
        { feed with
          posts =
            List.init 40 (fun n -> { post with title = Printf.sprintf "Post %02d" n }) }
    | Some _ | None -> Alcotest.fail "the sample Board holds one post"
  in
  let model =
    { read with
      knowledge =
        { read.knowledge with board = Observed.known ~observed_at:now_mono feed } }
  in
  let judging slot (model : Model.t) =
    { model with
      runtime =
        Runtime_tools_store.update_keeper_board_attention_status ~keeper:name
          (fun _ -> slot) model.runtime }
  in
  let quiet : Wire_board_attention.board_attention_status =
    { keepers = [ { keeper_name = name; waiting = None; failed = None; held = [] } ];
      errors = [] }
  in
  let held reason : Wire_board_attention.board_attention_held =
    { reason; count = 1; latest_blocked_at = now_unix }
  in
  let every_row : Wire_board_attention.board_attention_status =
    { keepers =
        [ { keeper_name = name;
            waiting = Some { count = 2; oldest_created_at = now_unix };
            failed = Some { count = 1; latest_failed_at = now_unix };
            held =
              [ held Wire_board_attention.Board_attention_exact_flow_replayed;
                held Wire_board_attention.Board_attention_exact_completion_failed ] } ];
      errors =
        [ { keeper_name = name;
            ledger = Wire_board_attention.Board_attention_candidate_ledger;
            problem = Wire_board_attention.Board_attention_ledger_unavailable } ] }
  in
  List.iter
    (fun (label, (model : Model.t)) ->
      let w, h = Chat_transcript.keeper_content_rect_size ~embedded:false ~model in
      let limit =
        Update_nav_scroll_limits.keeper_tab_max_scroll ~embedded:false model ~name
          ~tab:Nav.Keeper_work_sandbox
      in
      let shows_the_last_post offset =
        let model =
          { model with nav = { model.nav with keeper_detail_scroll_offset = offset } }
        in
        let grid = Cell_grid.create ~cols:w ~rows:h in
        Keeper_work_sandbox_view.render_work_sandbox_tab grid
          ~rect:(Rect.make ~x:0 ~y:0 ~w ~h)
          ~theme:(Ops_common.theme_of_model model) ~model ~name;
        contains_sub ~needle:"Post 39" (grid_all_text grid)
      in
      Alcotest.(check (pair bool bool))
        (label ^ ": the last post is on the last step, not before") (true, false)
        (shows_the_last_post limit, shows_the_last_post (limit - 1)))
    [ ("judging not read", model);
      ( "nothing waits",
        judging (Observed.known ~observed_at:now_mono quiet) model );
      ( "every kind of judging row",
        judging (Observed.known ~observed_at:now_mono every_row) model );
      ( "judging failed to read",
        judging (Observed.failed ~reason:"http 503" ~retryable:true ~at:now_mono) model );
      ( "later schedule pages not read",
        { model with
          work =
            Work_store.apply_schedules ~observed_at:now_mono
              (sample_schedules, Some "page-2") model.work } ) ]

let test_keeper_config_view_uses_shared_wire_projection () =
  let t0 = Clock.Mono.of_ns 1_000_000_000L in
  let mk_field ~key ~kind ~value ?(secret = false) ?(env = None)
      ?(provenance = Wire_config.Prov_keeper)
      ?(reload_scope = Wire_config.Hot_reload) () : Wire_config.schema_field =
    {
      table = "keeper";
      key;
      full_key = "keeper." ^ key;
      label = key;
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
  let schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_keeper "alpha";
      keeper = Some "alpha";
      file_exists = true;
      file_sha256 = "sha256-test";
      sections =
        [
          {
            id = "keeper";
            category = Wire_config.Cat_keepers_companies;
            title = "Keeper";
            fields =
              [
                mk_field ~key:"api_token" ~kind:Wire_config.Field_secret
                  ~secret:true ~env:(Some "MASC_FOO")
                  ~provenance:Wire_config.Prov_env_override
                  ~value:
                    (Wire_config.Val_secret
                       {
                         configured = true;
                         source = Wire_config.Secret_env "MASC_FOO";
                       })
                  ();
                mk_field ~key:"unset_secret" ~kind:Wire_config.Field_secret
                  ~secret:true
                  ~value:
                    (Wire_config.Val_secret
                       { configured = true; source = Wire_config.Secret_unset })
                  ();
                mk_field ~key:"inline_secret" ~kind:Wire_config.Field_secret
                  ~secret:true
                  ~value:
                    (Wire_config.Val_secret
                       {
                         configured = true;
                         source = Wire_config.Secret_inline_redacted;
                       })
                  ();
                mk_field ~key:"secret_string" ~kind:Wire_config.Field_string
                  ~secret:true
                  ~value:(Wire_config.Val_string "sk-raw-secret-must-not-leak")
                  ();
                mk_field ~key:"structured_cfg"
                  ~kind:Wire_config.Field_structured
                  ~value:
                    (Wire_config.Val_structured
                       (`Assoc [ ("k1", `Int 1); ("k2", `Int 2) ]))
                  ();
              ];
          };
        ];
    }
  in
  let form_for lang =
    let base =
      Model.initial ~auth_session:Rbac.admin_session ~lang ~cols:140 ~rows:40 ()
    in
    let config =
      Config_store.empty
      |> Config_store.set_focus_mode Config_store.All_incl_defaults
      |> Config_store.set_target (Wire_config.Target_keeper "alpha")
      |> Config_store.apply_schema ~observed_at:t0 schema
    in
    let model = { base with config } in
    let st, loaded =
      Keeper_config_view.build_keeper_form_state ~model ~name:"alpha"
        ~target_matches:true ~suppress_local_diff:false
    in
    Alcotest.(check bool) "schema loaded for alpha" true loaded;
    st
  in
  let find_field (st : Form.state) key =
    match Array.find_opt (fun (f : Form.field) -> String.equal f.key key) st.fields with
    | Some f -> f
    | None -> Alcotest.fail ("missing projected field: " ^ key)
  in
  let st_en = form_for Say.Lang_en in
  let st_ko = form_for Say.Lang_ko in
  let f_api_token = find_field st_en "keeper.api_token" in
  let f_unset = find_field st_en "keeper.unset_secret" in
  let f_inline = find_field st_en "keeper.inline_secret" in
  let f_secret_str = find_field st_en "keeper.secret_string" in
  let f_struct_en = find_field st_en "keeper.structured_cfg" in
  let f_struct_ko = find_field st_ko "keeper.structured_cfg" in
  Alcotest.(check bool) "Prov_env_override preserves MASC_FOO env name" true
    (Form.equal_provenance (Form.Prov_env "MASC_FOO") f_api_token.provenance);
  Alcotest.(check bool) "Secret_env projects to [env:MASC_FOO]" true
    (Form.equal_field_value (Form.Text_val "[env:MASC_FOO]") f_api_token.value);
  Alcotest.(check bool) "Secret_unset projects to empty secret" true
    (Form.equal_field_value (Form.secret_val ~revealed:false "") f_unset.value);
  Alcotest.(check bool) "Secret_inline_redacted projects to redacted secret" true
    (Form.equal_field_value (Form.secret_val ~revealed:false "redacted") f_inline.value);
  Alcotest.(check bool) "secret=true on Field_string masks raw secret" true
    (Form.equal_field_value (Form.secret_val ~revealed:false "redacted") f_secret_str.value);
  Alcotest.(check bool) "Field_structured respects Lang_en summary" true
    (Form.equal_field_value
       (Form.Text_val (Say.resolve Say.Lang_en (Say.Common.keys_summary 2)))
       f_struct_en.value);
  Alcotest.(check bool) "Field_structured respects Lang_ko summary" true
    (Form.equal_field_value
       (Form.Text_val (Say.resolve Say.Lang_ko (Say.Common.keys_summary 2)))
       f_struct_ko.value)

let () =
  Alcotest.run "masc_tui_screens_ops"
    [
      ( "keepers"
      , [
          Alcotest.test_case
            "TUI tool expand: live READY, trace tools, pagination & 1:1 row-count parity"
            `Quick test_tool_expand_live_trace_pagination_and_row_count_parity;
          Alcotest.test_case "layer2 cadence outcomes, path_rest & diagnostics" `Quick
            test_layer2_ops_cadence_outcomes_and_diagnostics;
          Alcotest.test_case "keeper schedules read earliest next wake first" `Quick
            test_keeper_cadence_by_next_due;
          Alcotest.test_case "roster priority sort and narrow noise suppression"
            `Quick test_roster_priority_sort_and_columns;
          Alcotest.test_case "Keeper Files keeps the last read and its failure together"
            `Quick test_keeper_files_retains_the_answer_and_the_failure;
          Alcotest.test_case "all Keeper Dive tabs (KO/EN)"
            `Quick test_keeper_dive_all_tabs;
          Alcotest.test_case "scope-mismatched Memory/Config & Field_secret masking"
            `Quick test_p1_scope_mismatch_memory_and_config;
          Alcotest.test_case "chat transcript scroll_window reaches Row 0 and moves on first Up"
            `Quick test_transcript_scroll_window_and_row_zero_reachability;
          Alcotest.test_case "Keeper Config edit passes edit_cursor, opens multiline editor & validates typed fields"
            `Quick test_keeper_config_edit_cursor_multiline_and_typed_validation;
          Alcotest.test_case "Keeper Config shares wire projection (env provenance, secret sources, i18n JSON)"
            `Quick test_keeper_config_view_uses_shared_wire_projection;
          Alcotest.test_case "completed stream dedup & untyped Role_tool"
            `Quick test_p1_chat_dedup_untyped_tool;
          Alcotest.test_case "P1 Keeper Dive tool cards scrub JSON, non-JSON & truncated secrets"
            `Quick test_p1_keeper_dive_tool_card_secret_redaction;
          Alcotest.test_case "P2 Tools_results vs Tools_full line caps"
            `Quick test_p2_tool_modes_line_caps;
          Alcotest.test_case "P1 #1: Chat_transcript Home/Down render parity (narrow Markdown + JSON tool + dedup)"
            `Quick test_p1_chat_transcript_render_parity;
          Alcotest.test_case
            "Chat rows from another Keeper carry their author and are counted for scrolling"
            `Quick test_chat_peer_rows_carry_their_author_and_count_for_scrolling;
          Alcotest.test_case "Keeper_history_rows.peer_label sanitizes controls"
            `Quick test_keeper_dive_peer_label_sanitizes_controls;
          Alcotest.test_case "kept chat history rows draw what a fresh layout draws"
            `Quick test_chat_history_rows_kept_draw_a_fresh_layout;
          Alcotest.test_case
            "kept chat history rows are laid out again when an input changes"
            `Quick
            test_chat_history_rows_are_laid_out_again_when_an_input_changes;
          Alcotest.test_case "kept chat history rows hold the keepers drawn last"
            `Quick test_chat_history_rows_keep_the_keepers_drawn_last;
          Alcotest.test_case "kept chat history rows keep one slot per keeper"
            `Quick test_chat_history_rows_keep_one_slot_per_keeper;
          Alcotest.test_case
            "kept chat history rows reuse unchanged frames and invalidate across tool-result transitions"
            `Quick test_chat_history_rows_tool_result_refs_cache_and_invalidation;
          Alcotest.test_case "AG-UI chat failure persistence & dedup"
            `Quick test_agui_chat_failure_persistence_dedup;
          Alcotest.test_case "Keeper cadence window counts wake causes and notes short windows"
            `Quick test_keeper_cadence_window_counts_causes;
          Alcotest.test_case "Keeper cadence next_due selects earliest keeper schedule"
            `Quick test_keeper_cadence_next_due;
        ] );
      ( "work"
      , [
          Alcotest.test_case "all Work sub-tabs (KO/EN)"
            `Quick test_work_all_subtabs;
          Alcotest.test_case "inbox approval shows what runs"
            `Quick test_inbox_approval_shows_what_runs;
          Alcotest.test_case "a Gate call shows its whole command past a long folder"
            `Quick test_inbox_gate_shows_whole_command;
          Alcotest.test_case "Inbox truncated/non-JSON secret scrubbing" `Quick
            test_p1_inbox_truncated_secrets_scrubbed;
          Alcotest.test_case "Tool approval card shows hidden characters as marks" `Quick
            test_tool_approval_card_shows_hidden_characters;
          Alcotest.test_case "Pipeline 0-link isolation & Tasks/Schedules selection sync"
            `Quick test_p1_pipeline_and_tasks_selection_sync;
          Alcotest.test_case "0-supply Candle ledger & filter isolation"
            `Quick test_p2_zero_candle_filter_isolation;
          Alcotest.test_case "a list that was not read is not counted" `Quick
            test_a_list_that_was_not_read_is_not_counted;
          Alcotest.test_case "a Board search does not hide a Keeper's posts" `Quick
            test_a_board_search_does_not_hide_a_keepers_posts;
          Alcotest.test_case "the work tab scrolls to its last row" `Quick
            test_the_work_tab_scrolls_to_its_last_row;
          Alcotest.test_case "empty & populated tiny rect resilience across all tabs/dives"
            `Quick test_degenerate_empty_and_tiny_rects;
        ] );
    ]
