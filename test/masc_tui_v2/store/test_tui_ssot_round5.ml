open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store

let t0 = Clock.Mono.of_ns 1_000_000_000L
let t1 = Clock.Mono.of_ns 2_000_000_000L

let err_500 =
  Msg.Http_error { status = 500; body = "server error"; api_error = None }

let err_ws_mismatch =
  Msg.Workspace_mismatch
    {
      expected_instance = Some "inst-a";
      observed_instance = Some "inst-b";
      observed_workspace_sha256 = None;
      message = "workspace restarted";
    }

let ws_identity : Wire_common.workspace_identity =
  {
    instance_id = Some "inst-a";
    base_path = "/tmp/ws-a";
    masc_root = "/tmp/ws-a/.masc";
    workspace_sha256 = Some "sha-a";
  }

let expected_ws : Wire_common.expected_workspace =
  { base_path = ws_identity.base_path; masc_root = ws_identity.masc_root }

let other_ws : Wire_common.expected_workspace =
  { base_path = "/tmp/ws-other"; masc_root = "/tmp/ws-other/.masc" }

let base_model () =
  let m = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  {
    m with
    server_identity = { m.server_identity with workspace = Some ws_identity };
  }

let sample_keeper name : Wire_keepers_roster.keeper_summary =
  {
    name;
    group = Some "core";
    company = "core";
    health = Wire_keepers_roster.Keeper_healthy;
    paused = false;
    keepalive_running = true;
    activation_mode = Wire_keepers_roster.Activation_autonomous;
    runtime = Wire_keepers_roster.Runs_on "rt-1";
    model_id = Some "claude-opus";
    current_task_id = None;
    context = Observed.unreported;
    total_turns = Observed.known ~observed_at:t0 1;
    last_turn_at_unix = Some 1_700_000_000.0;
    active_turn = None;
  }

let deliver reply (m : Model.t) =
  Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply })

let has_get_health cmds =
  List.exists
    (function
      | Cmd.Http_get { req = Cmd.Get_health; _ } -> true
      | _ -> false)
    cmds

let is_fresh_idle (obs : _ Observed.t) =
  match obs with
  | Observed.Value { freshness = Observed.Fresh; reading = Observed.Idle; _ } ->
      true
  | Observed.Value _ | Observed.Loading _ | Observed.Absent
  | Observed.Unreported | Observed.Failed _ ->
      false

let is_stale_idle (obs : _ Observed.t) =
  match obs with
  | Observed.Value { freshness = Observed.Stale; reading = Observed.Idle; _ } ->
      true
  | Observed.Value _ | Observed.Loading _ | Observed.Absent
  | Observed.Unreported | Observed.Failed _ ->
      false

let is_failed_or_read_failed (obs : _ Observed.t) =
  match obs with
  | Observed.Failed _ | Observed.Value { reading = Observed.Read_failed _; _ } ->
      true
  | Observed.Value _ | Observed.Loading _ | Observed.Absent
  | Observed.Unreported ->
      false

let is_warning_toast (m : Model.t) =
  match m.toast with
  | Some { level = Model.Toast_warning; _ } -> true
  | Some { level = Model.Toast_info | Model.Toast_success | Model.Toast_error; _ }
  | None ->
      false

let assert_mismatch_recovered ~label ~(before : Model.t) (after, cmds) =
  Alcotest.(check bool) (label ^ ": bumps epoch") true
    (not (Epoch.equal after.Model.epoch before.epoch));
  Alcotest.(check bool) (label ^ ": transitions to Mismatch_recovering") true
    (match after.server_identity.mismatch_state with
    | Model.Mismatch_recovering -> true
    | Model.Mismatch_none | Model.Mismatch_halted -> false);
  Alcotest.(check bool) (label ^ ": auth_session enters Probing_health") true
    (Rbac.equal_auth_session after.auth_session Rbac.Probing_health);
  Alcotest.(check bool) (label ^ ": records incident") true
    (Incidents.count after.incidents > Incidents.count before.incidents);
  Alcotest.(check bool) (label ^ ": emits re-handshake Get_health") true
    (has_get_health cmds);
  Alcotest.(check bool) (label ^ ": preserves Toast_warning") true
    (is_warning_toast after)

let assert_stale_500_ignored ~label ~(before : Model.t) (after, cmds) =
  Alcotest.(check bool) (label ^ ": epoch unchanged") true
    (Epoch.equal after.Model.epoch before.epoch);
  Alcotest.(check int) (label ^ ": records 0 incidents")
    (Incidents.count before.incidents) (Incidents.count after.incidents);
  Alcotest.(check bool) (label ^ ": emits no toast") true
    (Option.is_none after.toast);
  Alcotest.(check int) (label ^ ": emits 0 cmds") 0 (List.length cmds)

(* 1. Active AND stale Workspace_mismatch handling across all 8 previously-dropping handlers. *)
let test_active_and_stale_workspace_mismatch_8_handlers () =
  let target : Wire_wardrobe.target =
    { keeper = "alpha"; workspace = ws_identity.base_path }
  in
  let stale_target : Wire_wardrobe.target =
    { keeper = "beta"; workspace = ws_identity.base_path }
  in

  (* 1a. shop_receipts *)
  let m_receipts =
    let m0 = base_model () in
    let book : Work_store.receipt_book =
      {
        buyer = target;
        receipts = Observed.known ~observed_at:t0 [];
        selected_receipt = None;
        next_before_seq = None;
      }
    in
    {
      m0 with
      work = { m0.work with receipt_book = Some book; receipt_generation = 4 };
    }
  in
  let active_rcpt_ws =
    deliver
      (Msg.Reply_shop_receipts
         { target; generation = 4; before_seq = None; result = Error err_ws_mismatch })
      m_receipts
  in
  assert_mismatch_recovered ~label:"active shop_receipts Workspace_mismatch"
    ~before:m_receipts active_rcpt_ws;
  Alcotest.(check bool) "active shop_receipts closes receipt_book on mismatch" true
    (Option.is_none (fst active_rcpt_ws).work.receipt_book);
  assert_mismatch_recovered ~label:"stale shop_receipts Workspace_mismatch"
    ~before:m_receipts
    (deliver
       (Msg.Reply_shop_receipts
          { target = stale_target; generation = 1; before_seq = None; result = Error err_ws_mismatch })
       m_receipts);
  assert_stale_500_ignored ~label:"stale shop_receipts 500"
    ~before:m_receipts
    (deliver
       (Msg.Reply_shop_receipts
          { target = stale_target; generation = 1; before_seq = None; result = Error err_500 })
       m_receipts);

  (* 1b. keeper_items *)
  let m_wardrobe =
    let m0 = base_model () in
    let read =
      Cmd.read_of_get ~epoch:m0.epoch ~now:t0
        (Cmd.Get_keeper_items { target; generation = 2 })
    in
    {
      m0 with
      work =
        {
          m0.work with
          wardrobe = Some (target, Observed.reserve read Observed.unreported);
          wardrobe_generation = 2;
        };
    }
  in
  assert_mismatch_recovered ~label:"active keeper_items Workspace_mismatch"
    ~before:m_wardrobe
    (deliver
       (Msg.Reply_keeper_items
          { target; generation = 2; result = Error err_ws_mismatch })
       m_wardrobe);
  assert_mismatch_recovered ~label:"stale keeper_items Workspace_mismatch"
    ~before:m_wardrobe
    (deliver
       (Msg.Reply_keeper_items
          { target = stale_target; generation = 1; result = Error err_ws_mismatch })
       m_wardrobe);
  assert_stale_500_ignored ~label:"stale keeper_items 500"
    ~before:m_wardrobe
    (deliver
       (Msg.Reply_keeper_items
          { target = stale_target; generation = 1; result = Error err_500 })
       m_wardrobe);

  (* 1c. goal_confirmation *)
  let m_goal, _ =
    Nav_forms.open_inline_modal (base_model ()) (Nav.Goal_confirm { goal_id = "g-1" })
  in
  let read_id, m_goal = Model.next_modal_submission_id m_goal in
  let m_goal = { m_goal with inline_modal = Option.map (fun (modal : Model.inline_modal_state) ->
       { modal with goal_standing = Model.Reading_goal_proof read_id }) m_goal.inline_modal } in
  let active_goal_ws =
    deliver
      (Msg.Reply_goal_confirmation { read_id; goal_id = "g-1"; result = Error err_ws_mismatch })
      m_goal
  in
  assert_mismatch_recovered ~label:"active goal_confirmation Workspace_mismatch"
    ~before:m_goal active_goal_ws;
  Alcotest.(check bool) "active goal_confirmation closes stale workspace dialog" true
    (Option.is_none (fst active_goal_ws).inline_modal
     && Option.is_none (fst active_goal_ws).nav.overlay);
  assert_mismatch_recovered ~label:"stale goal_confirmation Workspace_mismatch"
    ~before:m_goal
    (deliver
       (Msg.Reply_goal_confirmation { read_id; goal_id = "g-other"; result = Error err_ws_mismatch })
       m_goal);
  assert_stale_500_ignored ~label:"stale goal_confirmation 500"
    ~before:m_goal
    (deliver
       (Msg.Reply_goal_confirmation { read_id; goal_id = "g-other"; result = Error err_500 })
       m_goal);

  (* 1d. machine_screen *)
  let m_machine, active_sub =
    let m0 = base_model () in
    let rt0 =
      m0.runtime
      |> Runtime_state.set_tab Nav.Runtime_addons_browser
      |> Runtime_addons_store.open_machine_view ~instance_id:"m-1" Wire_machine_stream.Dos
    in
    let sub =
      match rt0.machine_view with
      | Some view -> view.subscription
      | None -> Alcotest.fail "machine view did not open"
    in
    let rt1, _ =
      Runtime_addons_store.apply_machine_publication ~subscription:sub
        (Wire_machine_stream.Frame { change_count = 1; incarnation = "inc-1" })
        rt0
    in
    ({ m0 with nav = { m0.nav with workspace = Nav.Runtime }; runtime = rt1 }, sub)
  in
  Alcotest.(check bool) "machine_screen fixture starts with active machine_view" true
    (Option.is_some (Model.active_machine_view m_machine));
  let stale_sub : Wire_machine_stream.subscription =
    { source = Wire_machine_stream.Dos; id = active_sub.id + 99 }
  in
  let direct_ms_ws =
    Update_http_lanes.machine_screen ~now:t1 (active_sub, Error err_ws_mismatch) m_machine
  in
  assert_mismatch_recovered ~label:"direct active machine_screen Workspace_mismatch"
    ~before:m_machine direct_ms_ws;
  Alcotest.(check bool)
    "direct active machine_screen keeps machine_view non-Screen_failed on mismatch"
    true
    (match (fst direct_ms_ws).runtime.machine_view with
    | Some { screen = Runtime_state.Screen_waiting | Runtime_state.Screen_shown _; _ } ->
        true
    | Some { screen = Runtime_state.Screen_failed _; _ } | None ->
        false);
  let active_ms_ws =
    deliver (Msg.Reply_machine_screen (active_sub, Error err_ws_mismatch)) m_machine
  in
  assert_mismatch_recovered ~label:"active machine_screen Workspace_mismatch"
    ~before:m_machine active_ms_ws;
  assert_mismatch_recovered ~label:"stale machine_screen Workspace_mismatch"
    ~before:m_machine
    (deliver (Msg.Reply_machine_screen (stale_sub, Error err_ws_mismatch)) m_machine);
  let stale_ms_500 =
    deliver (Msg.Reply_machine_screen (stale_sub, Error err_500)) m_machine
  in
  assert_stale_500_ignored ~label:"stale machine_screen 500"
    ~before:m_machine stale_ms_500;
  Alcotest.(check bool) "stale machine_screen 500 keeps active machine_view open" true
    (Option.is_some (Model.active_machine_view (fst stale_ms_500)));

  (* 1e. addon_inspector_reads: impact & logs *)
  let decl : Wire_lane_addons.addon_declaration =
    {
      id = "addon-a";
      title = "Addon A";
      source_path = "/tmp/addon-a.toml";
      enabled = true;
      source_revision = String.make 64 'a';
      desired_revision = String.make 64 'a';
      applied_revision = Some (String.make 64 'a');
      instance_id = Some "inst-addon-a";
      application_kind = Wire_lane_addons.Applied;
      application_messages = [];
      advertises_page = false;
      ui_category = None;
    }
  in
  let addon_target = Wire_addon_impact.target decl in
  let stale_addon_target = { addon_target with installation_id = "addon-other" } in
  let m_addon_base =
    let m0 = base_model () in
    let snap : Wire_lane_addons.lane_addons_snapshot =
      {
        configuration_complete = true;
        declarations = [ decl ];
        instances = [];
        issues = [];
      }
    in
    let rt =
      m0.runtime
      |> Runtime_state.set_tab Nav.Runtime_addons_browser
      |> Runtime_addons_store.apply_lane_addons ~observed_at:t0 snap
    in
    { m0 with nav = { m0.nav with workspace = Nav.Runtime }; runtime = rt }
  in
  let impact_read =
    Cmd.read_of_get ~epoch:m_addon_base.epoch ~now:t0
      (Cmd.Get_addon_impact addon_target)
  in
  let m_impact =
    {
      m_addon_base with
      runtime =
        {
          m_addon_base.runtime with
          addon_view = Runtime_state.Installations;
          addon_detail =
            Some
              (Runtime_state.Impact
                 (addon_target, Observed.reserve impact_read Observed.unreported));
        };
    }
  in
  assert_mismatch_recovered ~label:"active addon_impact Workspace_mismatch"
    ~before:m_impact
    (deliver
       (Msg.Reply_addon_impact
          { target = addon_target; started_at = t0; result = Error err_ws_mismatch })
       m_impact);
  assert_mismatch_recovered ~label:"stale addon_impact Workspace_mismatch"
    ~before:m_impact
    (deliver
       (Msg.Reply_addon_impact
          { target = stale_addon_target; started_at = t0; result = Error err_ws_mismatch })
       m_impact);
  assert_stale_500_ignored ~label:"stale addon_impact 500"
    ~before:m_impact
    (deliver
       (Msg.Reply_addon_impact
          { target = stale_addon_target; started_at = t0; result = Error err_500 })
       m_impact);

  let log_target = Wire_addon_impact.Registered addon_target in
  let stale_log_target = Wire_addon_impact.Registered stale_addon_target in
  let logs_read =
    Cmd.read_of_get ~epoch:m_addon_base.epoch ~now:t0
      (Cmd.Get_addon_logs log_target)
  in
  let m_logs =
    {
      m_addon_base with
      runtime =
        {
          m_addon_base.runtime with
          addon_view = Runtime_state.Logs `Current;
          addon_detail =
            Some
              (Runtime_state.Journal
                 (log_target, Observed.reserve logs_read Observed.unreported));
        };
    }
  in
  assert_mismatch_recovered ~label:"active addon_logs Workspace_mismatch"
    ~before:m_logs
    (deliver
       (Msg.Reply_addon_logs
          { target = log_target; started_at = t0; result = Error err_ws_mismatch })
       m_logs);
  assert_mismatch_recovered ~label:"stale addon_logs Workspace_mismatch"
    ~before:m_logs
    (deliver
       (Msg.Reply_addon_logs
          { target = stale_log_target; started_at = t0; result = Error err_ws_mismatch })
       m_logs);
  assert_stale_500_ignored ~label:"stale addon_logs 500"
    ~before:m_logs
    (deliver
       (Msg.Reply_addon_logs
          { target = stale_log_target; started_at = t0; result = Error err_500 })
       m_logs);

  (* 1f. memory_scene_view: metadata & image *)
  let scene_req : Wire_wardrobe.scene_request =
    {
      target;
      scene = Keeper_portrait_scene.Chapel;
      generation = 3;
      moment = Some 1000;
    }
  in
  let stale_scene_req = { scene_req with generation = 1 } in
  let scene_edition : Wire_wardrobe.scene_edition =
    {
      revision = "rev-1";
      source_revision = "src-1";
      moment_ms = 1000;
      refresh_after_ms = 1000;
    }
  in
  let scene_model phase =
    let m0 = base_model () in
    let fleet =
      m0.fleet
      |> Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper "alpha" ]
      |> Fleet_roster.select_keeper "alpha"
      |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox
    in
    let state : Work_store.scene_result =
      {
        phase;
        attempt = None;
        shown = None;
        refresh_at = None;
        rebased_after_eviction = false;
      }
    in
    {
      m0 with
      terminal_focused = true;
      fleet;
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          pane_index = 1;
          sidebar_focused = false;
        };
      work =
        {
          m0.work with
          wardrobe = Some (target, Observed.unreported);
          wardrobe_scene = Some Keeper_portrait_scene.Chapel;
          memory_scene = Some (scene_req, state);
          scene_generation = 3;
        };
    }
  in
  let m_scene_meta = scene_model (Work_store.Loading_scene Work_store.Checking) in
  assert_mismatch_recovered ~label:"active memory_scene metadata Workspace_mismatch"
    ~before:m_scene_meta
    (deliver
       (Msg.Reply_memory_scene (scene_req, Error err_ws_mismatch))
       m_scene_meta);
  assert_mismatch_recovered ~label:"stale memory_scene metadata Workspace_mismatch"
    ~before:m_scene_meta
    (deliver
       (Msg.Reply_memory_scene (stale_scene_req, Error err_ws_mismatch))
       m_scene_meta);
  assert_stale_500_ignored ~label:"stale memory_scene metadata 500"
    ~before:m_scene_meta
    (deliver (Msg.Reply_memory_scene (stale_scene_req, Error err_500)) m_scene_meta);
  let err_scene_changed =
    Msg.Http_error
      {
        status = 409;
        body = {|{"error":"scene_changed"}|};
        api_error = None;
      }
  in
  let m_scene_changed, cmds_scene_changed =
    deliver
      (Msg.Reply_memory_scene (scene_req, Error err_scene_changed))
      m_scene_meta
  in
  Alcotest.(check int) "self-recovering scene_changed records 0 incidents"
    (Incidents.count m_scene_meta.incidents)
    (Incidents.count m_scene_changed.incidents);
  Alcotest.(check bool) "self-recovering scene_changed emits refresh Get_memory_scene"
    true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_memory_scene _; _ } -> true
         | _ -> false)
       cmds_scene_changed);

  let m_scene_img =
    scene_model (Work_store.Loading_scene (Work_store.Fetching_image scene_edition))
  in
  assert_mismatch_recovered ~label:"active memory_scene image Workspace_mismatch"
    ~before:m_scene_img
    (deliver
       (Msg.Reply_memory_scene_image (scene_req, "rev-1", Error err_ws_mismatch))
       m_scene_img);
  assert_mismatch_recovered ~label:"stale memory_scene image Workspace_mismatch"
    ~before:m_scene_img
    (deliver
       (Msg.Reply_memory_scene_image (stale_scene_req, "rev-1", Error err_ws_mismatch))
       m_scene_img);
  assert_stale_500_ignored ~label:"stale memory_scene image 500"
    ~before:m_scene_img
    (deliver
       (Msg.Reply_memory_scene_image (stale_scene_req, "rev-1", Error err_500))
       m_scene_img);

  (* 1g. discord_reply *)
  let d_target : Wire_discord_reply.target =
    {
      keeper = "alpha";
      chat_id = "c-1";
      origin =
        {
          guild_id = Some "g-1";
          channel_id = "ch-1";
          original_message_id = "msg-1";
        };
    }
  in
  let d_req =
    Wire_discord_reply.Status { target = d_target; operation_id = "op-1" }
  in
  let m_discord =
    let m0 = base_model () in
    let kind =
      Nav.Discord_reply_form
        {
          keeper = d_target.keeper;
          chat_id = d_target.chat_id;
          guild_id = d_target.origin.guild_id;
          channel_id = d_target.origin.channel_id;
          message_id = d_target.origin.original_message_id;
          workspace_base_path = expected_ws.base_path;
          workspace_masc_root = expected_ws.masc_root;
        }
    in
    let opened, _ = Nav_forms.open_inline_modal m0 kind in
    {
      opened with
      discord_replies =
        Discord_reply_store.open_form ~epoch:opened.epoch ~workspace:expected_ws
          d_target opened.discord_replies;
    }
  in
  let active_discord_ws =
    deliver
      (Msg.Reply_discord_reply
         { request = d_req; workspace = expected_ws; result = Error err_ws_mismatch })
      m_discord
  in
  assert_mismatch_recovered ~label:"active discord_reply Workspace_mismatch"
    ~before:m_discord active_discord_ws;
  Alcotest.(check bool) "active discord_reply closes inline_modal on mismatch" true
    (Option.is_none (fst active_discord_ws).inline_modal);
  assert_mismatch_recovered ~label:"stale workspace discord_reply Workspace_mismatch"
    ~before:m_discord
    (deliver
       (Msg.Reply_discord_reply
          { request = d_req; workspace = other_ws; result = Error err_ws_mismatch })
       m_discord);
  assert_stale_500_ignored ~label:"stale workspace discord_reply 500"
    ~before:m_discord
    (deliver
       (Msg.Reply_discord_reply
          { request = d_req; workspace = other_ws; result = Error err_500 })
       m_discord);

  (* 1h. board_recipients & board_direct *)
  let m_recipients =
    let m0, _ = Nav_forms.open_inline_modal (base_model ()) Nav.Board_new_post in
    let modal =
      match m0.inline_modal with
      | Some modal ->
          { modal with board_draft = Model.Direct_draft; submitting = true; submission_id = 7 }
      | None -> Alcotest.fail "Board_new_post did not open"
    in
    { m0 with inline_modal = Some modal }
  in
  let active_rec_ws =
    deliver
      (Msg.Reply_board_recipients { modal_submission_id = 7; result = Error err_ws_mismatch })
      m_recipients
  in
  assert_mismatch_recovered ~label:"active board_recipients Workspace_mismatch"
    ~before:m_recipients active_rec_ws;
  Alcotest.(check bool) "active board_recipients closes inline_modal on mismatch" true
    (Option.is_none (fst active_rec_ws).inline_modal);
  assert_mismatch_recovered ~label:"stale board_recipients Workspace_mismatch"
    ~before:m_recipients
    (deliver
       (Msg.Reply_board_recipients { modal_submission_id = 1; result = Error err_ws_mismatch })
       m_recipients);
  assert_stale_500_ignored ~label:"stale board_recipients 500"
    ~before:m_recipients
    (deliver
       (Msg.Reply_board_recipients { modal_submission_id = 1; result = Error err_500 })
       m_recipients);

  let direct_draft : Wire_board.Direct.draft =
    { title = "T"; body = "@alice hi"; hearth = None }
  in
  let checked =
    match
      Wire_board.Direct.decode_preview direct_draft
        (`Assoc
          [
            ( "data"
            , `Assoc
                [
                  ( "boardDirectRecipients"
                  , `Assoc
                      [
                        ("__typename", `String "BoardAudienceTargets");
                        ("targets", `List [ `String "alice" ]);
                      ] );
                ] );
          ])
    with
    | Ok (Wire_board.Direct.Readers c) -> c
    | Ok (Wire_board.Direct.Unavailable e) | Error e -> Alcotest.fail e
  in
  let submission = Wire_board.Direct.new_submission checked in
  let m_direct_publish =
    let attempt : Model.direct_attempt =
      {
        submission;
        status = Model.Publishing_direct 9;
        draft_fields = [];
        draft_focus = 0;
      }
    in
    { m_recipients with direct_attempt = Some attempt }
  in
  let active_direct_publish_ws =
    deliver
      (Msg.Reply_board_direct { modal_submission_id = 9; result = Error err_ws_mismatch })
      m_direct_publish
  in
  assert_mismatch_recovered ~label:"active board_direct Publish Workspace_mismatch"
    ~before:m_direct_publish active_direct_publish_ws;
  Alcotest.(check bool)
    "active board_direct Publish Workspace_mismatch transitions to Refused_direct (surviving leave_old_epoch)"
    true
    (match (fst active_direct_publish_ws).direct_attempt with
    | Some { status = Model.Refused_direct _; _ } -> true
    | Some { status = Model.Publishing_direct _ | Model.Recovering_direct _ | Model.Unconfirmed_direct _; _ }
    | None ->
        false);
  let m_direct_recover =
    let attempt : Model.direct_attempt =
      {
        submission;
        status = Model.Recovering_direct 10;
        draft_fields = [];
        draft_focus = 0;
      }
    in
    { m_recipients with direct_attempt = Some attempt }
  in
  let active_direct_recover_ws =
    deliver
      (Msg.Reply_board_direct { modal_submission_id = 10; result = Error err_ws_mismatch })
      m_direct_recover
  in
  assert_mismatch_recovered ~label:"active board_direct Recover Workspace_mismatch"
    ~before:m_direct_recover active_direct_recover_ws;
  Alcotest.(check bool)
    "active board_direct Recover Workspace_mismatch stays Unconfirmed_direct"
    true
    (match (fst active_direct_recover_ws).direct_attempt with
    | Some { status = Model.Unconfirmed_direct _; _ } -> true
    | Some { status = Model.Publishing_direct _ | Model.Recovering_direct _ | Model.Refused_direct _; _ }
    | None ->
        false);
  assert_mismatch_recovered ~label:"stale board_direct Workspace_mismatch"
    ~before:m_direct_publish
    (deliver
       (Msg.Reply_board_direct { modal_submission_id = 2; result = Error err_ws_mismatch })
       m_direct_publish);
  assert_stale_500_ignored ~label:"stale board_direct 500"
    ~before:m_direct_publish
    (deliver
       (Msg.Reply_board_direct { modal_submission_id = 2; result = Error err_500 })
       m_direct_publish)

(* 2. turn_interrupt on Workspace_mismatch must NOT emit post-mismatch reads or Toast_error. *)
let test_turn_interrupt_workspace_mismatch_no_corruption () =
  let m0 = base_model () in
  let target = `Operation_id "op-1" in
  let has_post_mismatch_reads cmds =
    List.exists
      (function
        | Cmd.Http_get { req = Cmd.Get_chat_history _ | Cmd.Get_keeper_turns; _ } ->
            true
        | _ -> false)
      cmds
  in
  (* Direct handler call proves turn_interrupt itself emits no reads and no Toast_error *)
  let m_direct, cmds_direct =
    Update_http_fleet.turn_interrupt ~now:t1 ~keeper:"alpha" ~target
      (Error err_ws_mismatch) m0
  in
  assert_mismatch_recovered ~label:"turn_interrupt direct Workspace_mismatch"
    ~before:m0 (m_direct, cmds_direct);
  Alcotest.(check bool)
    "turn_interrupt emits NO Get_chat_history or Get_keeper_turns on Workspace_mismatch"
    false (has_post_mismatch_reads cmds_direct);

  (* Through Update.step as well *)
  let m_step, cmds_step =
    deliver
      (Msg.Reply_turn_interrupt { keeper = "alpha"; target; result = Error err_ws_mismatch })
      m0
  in
  assert_mismatch_recovered ~label:"turn_interrupt Update.step Workspace_mismatch"
    ~before:m0 (m_step, cmds_step);
  Alcotest.(check bool) "turn_interrupt Update.step emits no post-mismatch reads"
    false (has_post_mismatch_reads cmds_step);

  (* Second Workspace_mismatch transitions Mismatch_recovering -> Mismatch_halted with 0 cmds *)
  let m_halted, cmds_halted =
    Update_http_fleet.turn_interrupt ~now:t1 ~keeper:"alpha" ~target
      (Error err_ws_mismatch) m_direct
  in
  Alcotest.(check bool) "second Workspace_mismatch enters Mismatch_halted" true
    (match m_halted.server_identity.mismatch_state with
    | Model.Mismatch_halted -> true
    | Model.Mismatch_none | Model.Mismatch_recovering -> false);
  Alcotest.(check int) "Mismatch_halted emits 0 cmds" 0 (List.length cmds_halted);
  Alcotest.(check bool) "Mismatch_halted preserves Toast_warning" true
    (is_warning_toast m_halted)

(* 3. Active Workspace_mismatch slot preservation (browser_tabs, artifact_detail)
      + stale non-mismatch 500 incident isolation (artifacts, workspace_file,
      git_diff, lane_addon_declaration) + stale-target Workspace_mismatch parity. *)
let test_slot_preservation_and_stale_incident_isolation () =
  let scope_a = Wire_infra.Ws_keeper "alpha" in
  let scope_b = Wire_infra.Ws_keeper "beta" in

  (* 3a. browser_tabs: active Workspace_mismatch preserves slot stale-idle, not failed *)
  let m_tabs =
    let m0 = base_model () in
    let client : Wire_browser_lane.browser_client_row =
      {
        client_id = "cl-1";
        browser = "chrome";
        version = "1";
        engine_version = "1";
        transport = "ws";
        space = None;
        ownership = None;
        presence_state = None;
        presence_reason = None;
        interactions = [];
        last_activities = [];
      }
    in
    let lane : Wire_browser_lane.browser_lane_status =
      {
        ok = true;
        available = true;
        inventory_complete = true;
        client_count = 1;
        issue_count = 0;
        automatic_browse_ok = true;
        detail = None;
        clients = [ client ];
        issues = [];
      }
    in
    let tabs_resp =
      Wire_browser_lane.Tabs_read
        {
          client_id = "cl-1";
          space_id = None;
          tabs = [];
          coverage = Wire_browser_lane.All_tabs;
        }
    in
    let read =
      Cmd.read_of_post ~epoch:m0.epoch ~now:t0
        (Cmd.Post_browser_tabs { client_id = "cl-1"; generation = 1 })
    in
    let rt =
      m0.runtime
      |> Runtime_browser_store.apply_browser_lane ~observed_at:t0 lane
      |> Runtime_browser_store.apply_browser_tabs ~observed_at:t0 ~client_id:"cl-1" tabs_resp
      |> Runtime_browser_store.mark_browser_tabs_loading ~read ~client_id:"cl-1"
    in
    { m0 with runtime = rt }
  in
  let gen_tabs =
    match Runtime_state.String_map.find_opt "cl-1" m_tabs.runtime.pending_tab_reads with
    | Some g -> g
    | None -> Alcotest.fail "missing pending_tab_reads generation"
  in
  let m_tabs_ws, cmds_tabs_ws =
    deliver
      (Msg.Reply_browser_tabs
         { client_id = "cl-1"; generation = gen_tabs; result = Error err_ws_mismatch })
      m_tabs
  in
  assert_mismatch_recovered ~label:"active browser_tabs Workspace_mismatch"
    ~before:m_tabs (m_tabs_ws, cmds_tabs_ws);
  Alcotest.(check bool) "active browser_tabs mismatch does not mark slot failed" false
    (is_failed_or_read_failed
       (Runtime_browser_store.browser_tabs_for ~client_id:"cl-1" m_tabs_ws.runtime));
  Alcotest.(check bool)
    "active browser_tabs mismatch invalidates raw slot without turning it Failed"
    true
    (match Runtime_state.String_map.find_opt "cl-1" m_tabs_ws.runtime.browser_tabs with
    | Some (Observed.Value { freshness = Observed.Stale; reading = Observed.Reading _; _ }) ->
        true
    | Some _ | None -> false);
  assert_mismatch_recovered ~label:"stale browser_tabs Workspace_mismatch"
    ~before:m_tabs
    (deliver
       (Msg.Reply_browser_tabs
          { client_id = "cl-1"; generation = gen_tabs + 5; result = Error err_ws_mismatch })
       m_tabs);

  (* 3b. artifacts & artifact_detail: stale 500 = 0 incidents; active Workspace_mismatch != Failed *)
  let entry : Wire_artifacts.artifact_entry =
    {
      id = "art-1";
      revision = 1;
      title = "Report";
      summary = "Summary";
      author = "alpha";
      created_at_unix = 1_700_000_000.0;
      body = { sha256 = String.make 64 'a'; bytes = 10; mime = "text/markdown" };
    }
  in
  let detail : Wire_artifacts.published_artifact_detail =
    { artifact = entry; content = "# Report"; revisions = []; sharing = None }
  in
  let m_art =
    let m0 = base_model () in
    let knowledge =
      m0.knowledge
      |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ entry ]
      |> Knowledge_documents_store.apply_artifact_detail ~observed_at:t0 detail
    in
    {
      m0 with
      knowledge = { knowledge with artifact_list_generation = 5 };
    }
  in
  assert_stale_500_ignored ~label:"stale artifacts 500 does not pollute incidents"
    ~before:m_art
    (deliver
       (Msg.Reply_artifacts { generation = 1; result = Error err_500 })
       m_art);
  assert_mismatch_recovered ~label:"stale artifacts Workspace_mismatch"
    ~before:m_art
    (deliver
       (Msg.Reply_artifacts { generation = 1; result = Error err_ws_mismatch })
       m_art);
  let m_art_ws, cmds_art_ws =
    deliver
      (Msg.Reply_artifact_detail
         { id = "art-1"; requested_at = t1; result = Error err_ws_mismatch })
      m_art
  in
  assert_mismatch_recovered ~label:"active artifact_detail Workspace_mismatch"
    ~before:m_art (m_art_ws, cmds_art_ws);
  Alcotest.(check bool) "active artifact_detail mismatch keeps slot stale-idle (not failed)" true
    (is_stale_idle m_art_ws.knowledge.active_artifact_detail);
  assert_mismatch_recovered ~label:"stale artifact_detail Workspace_mismatch"
    ~before:m_art
    (deliver
       (Msg.Reply_artifact_detail
          { id = "art-other"; requested_at = t1; result = Error err_ws_mismatch })
       m_art);

  (* 3c. workspace_file & git_diff: stale 500 records 0 incidents; stale mismatch bumps epoch *)
  let m_code =
    let m0 = base_model () in
    let infra =
      m0.infra
      |> Infra_store.set_code_scope scope_b
      |> Infra_store.set_code_active_file (Some "lib/b.ml")
      |> Infra_store.apply_workspace_file ~observed_at:t0 ~scope:scope_b ~path:"lib/b.ml"
           { path = "lib/b.ml"; content = "let x = 1"; revision = "r1" }
      |> Infra_store.apply_git_diff ~observed_at:t0 ~scope:scope_b ~path:"lib/b.ml"
           { has_changes = false; rows = []; no_hunk_change = None }
    in
    { m0 with infra }
  in
  let m_wf_stale, cmds_wf_stale =
    deliver
      (Msg.Reply_workspace_file
         { scope = scope_a; path = "lib/a.ml"; result = Error err_500 })
      m_code
  in
  assert_stale_500_ignored ~label:"stale workspace_file 500"
    ~before:m_code (m_wf_stale, cmds_wf_stale);
  Alcotest.(check bool) "stale workspace_file 500 leaves open_file fresh" true
    (is_fresh_idle m_wf_stale.infra.code.open_file);
  assert_mismatch_recovered ~label:"stale workspace_file Workspace_mismatch"
    ~before:m_code
    (deliver
       (Msg.Reply_workspace_file
          { scope = scope_a; path = "lib/a.ml"; result = Error err_ws_mismatch })
       m_code);

  let m_gd_stale, cmds_gd_stale =
    deliver
      (Msg.Reply_git_diff
         { scope = scope_b; path = "lib/a.ml"; result = Error err_500 })
      m_code
  in
  assert_stale_500_ignored ~label:"stale git_diff 500"
    ~before:m_code (m_gd_stale, cmds_gd_stale);
  Alcotest.(check bool) "stale git_diff 500 leaves git_diff fresh" true
    (is_fresh_idle m_gd_stale.infra.code.git_diff);
  assert_mismatch_recovered ~label:"stale git_diff Workspace_mismatch"
    ~before:m_code
    (deliver
       (Msg.Reply_git_diff
          { scope = scope_b; path = "lib/a.ml"; result = Error err_ws_mismatch })
       m_code);

  (* 3d. lane_addon_declaration: stale 500 = 0 incidents; active mismatch keeps Toast_warning *)
  let m_decl_idle = base_model () in
  assert_stale_500_ignored ~label:"stale lane_addon_declaration 500"
    ~before:m_decl_idle
    (deliver
       (Msg.Reply_lane_addon_declaration
          { source_path = "stale.toml"; read_id = 1; result = Error err_500 })
       m_decl_idle);
  assert_mismatch_recovered ~label:"stale lane_addon_declaration Workspace_mismatch"
    ~before:m_decl_idle
    (deliver
       (Msg.Reply_lane_addon_declaration
          { source_path = "stale.toml"; read_id = 1; result = Error err_ws_mismatch })
       m_decl_idle);
  let m_decl_active =
    {
      m_decl_idle with
      runtime =
        {
          m_decl_idle.runtime with
          pending_addon_decl_path = Some ("active.toml", 2);
        };
    }
  in
  assert_mismatch_recovered
    ~label:"active lane_addon_declaration Workspace_mismatch preserves Toast_warning"
    ~before:m_decl_active
    (deliver
       (Msg.Reply_lane_addon_declaration
          { source_path = "active.toml"; read_id = 2; result = Error err_ws_mismatch })
       m_decl_active);

  (* 3d-bis. Active setup_login_interrupted, setup_login_receipt, and config_patch
     preserve Toast_warning (do not clobber with Toast_error) on Workspace_mismatch *)
  let m_login, login_attempt =
    let m0 = base_model () in
    let attempt, rt0 = Runtime_accounts_store.begin_setup_login m0.runtime in
    let receipt : Wire_setup_login.setup_login_receipt =
      {
        login_id = "login-1";
        integration_id = "anthropic";
        status = "pending";
        account = None;
        account_ref = None;
        authentication = None;
      }
    in
    let rt1 = Runtime_accounts_store.apply_setup_login_receipt receipt rt0 in
    ({ m0 with runtime = rt1 }, attempt)
  in
  assert_mismatch_recovered
    ~label:"active setup_login_interrupted Workspace_mismatch preserves Toast_warning"
    ~before:m_login
    (deliver
       (Msg.Reply_setup_login_interrupted
          { attempt = login_attempt; login_id = "login-1"; error = err_ws_mismatch })
       m_login);
  assert_mismatch_recovered
    ~label:"active setup_login_receipt Workspace_mismatch preserves Toast_warning"
    ~before:m_login
    (deliver
       (Msg.Reply_setup_login_receipt
          { origin = Msg.Login_stream { attempt = login_attempt }; result = Error err_ws_mismatch })
       m_login);
  let active_config_sub : Cmd.config_submission =
    {
      patch =
        {
          target = Wire_config.Target_runtime;
          keeper_name = None;
          expected_sha256 = None;
          dry_run = false;
          ops = [];
        };
      preview_generation = 0;
    }
  in
  assert_mismatch_recovered
    ~label:"active config_patch Workspace_mismatch preserves Toast_warning"
    ~before:m_decl_idle
    (deliver
       (Msg.Reply_config_patch
          { submission = active_config_sub; result = Error err_ws_mismatch })
       m_decl_idle);

  (* 3e. Stale-target / stale-generation Workspace_mismatch across remaining modules *)
  let m_stale_base =
    let m0 = base_model () in
    let fleet =
      m0.fleet
      |> Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper "beta" ]
      |> Fleet_roster.select_keeper "beta"
    in
    {
      m0 with
      fleet;
      nav = { m0.nav with workspace = Nav.Keepers };
      work =
        {
          m0.work with
          schedule_query =
            {
              active_only = true;
              keeper = None;
              cursor = None;
              generation = 5;
            };
        };
      account =
        {
          m0.account with
          provider_accounts_generation = 4;
          integrations_generation = 4;
        };
    }
  in
  let stale_ws_cases : (string * Msg.http_reply) list =
    [
      ( "config_schema stale target"
      , Msg.Reply_config_schema
          {
            target = Wire_config.Target_keeper "other";
            meta = [];
            result = Error err_ws_mismatch;
          } );
      ( "preset_detail stale name"
      , Msg.Reply_preset_detail { name = "old-preset"; result = Error err_ws_mismatch } );
      ( "exact_lane_run_detail stale run_id"
      , Msg.Reply_exact_lane_run_detail
          { run_id = "run-old"; result = Error err_ws_mismatch } );
      ( "addon_history non-history view"
      , Msg.Reply_addon_history (Error err_ws_mismatch) );
      ( "board_feed stale filter"
      , Msg.Reply_board_feed
          {
            filter =
              {
                Wire_board.Feed_filter.sort_by = Wire_board.Sort_hot;
                hearth = Some "other";
                signal_only = false;
              };
            result = Error err_ws_mismatch;
          } );
      ( "board_thread stale post_id"
      , Msg.Reply_board_thread { post_id = "p-stale"; result = Error err_ws_mismatch } );
      ( "wiki_search empty query"
      , Msg.Reply_wiki_search (Error err_ws_mismatch) );
      ( "schedule_page stale generation"
      , Msg.Reply_schedule_page
          ( { active_only = true; keeper = None; cursor = None; generation = 1 }
          , Error err_ws_mismatch ) );
      ( "lsp_question stale attempt"
      , Msg.Reply_lsp_question
          {
            attempt =
              {
                request =
                  Wire_infra.Lsp_outline { keeper = "alpha"; path = "lib/a.ml" };
                generation = 999;
              };
            result = Error err_ws_mismatch;
          } );
      ( "keeper_waiting_inventory stale keeper"
      , Msg.Reply_keeper_waiting_inventory
          { keeper = "alpha"; result = Error err_ws_mismatch } );
      ( "auth_provider_accounts stale generation"
      , Msg.Reply_auth_provider_accounts (1, Error err_ws_mismatch) );
      ( "auth_integrations stale generation"
      , Msg.Reply_auth_integrations (1, Error err_ws_mismatch) );
      ( "study_window stale generation"
      , Msg.Reply_study { generation = 99; result = Error err_ws_mismatch } );
    ]
  in
  List.iter
    (fun (label, reply) ->
      let after, cmds = deliver reply m_stale_base in
      assert_mismatch_recovered ~label ~before:m_stale_base (after, cmds);
      Alcotest.(check bool) (label ^ ": does not fail open_file") false
        (is_failed_or_read_failed after.infra.code.open_file))
    stale_ws_cases

let () =
  Alcotest.run "tui_ssot_round5"
    [
      ( "tui_ssot_round5"
      , [
          Alcotest.test_case
            "Active and stale Workspace_mismatch parity across all 8 previously-dropping handlers"
            `Quick test_active_and_stale_workspace_mismatch_8_handlers;
          Alcotest.test_case
            "turn_interrupt on Workspace_mismatch emits no post-mismatch reads or Toast_error"
            `Quick test_turn_interrupt_workspace_mismatch_no_corruption;
          Alcotest.test_case
            "Active Workspace_mismatch slot preservation & stale non-mismatch 500 incident isolation"
            `Quick test_slot_preservation_and_stale_incident_isolation;
        ] );
    ]
