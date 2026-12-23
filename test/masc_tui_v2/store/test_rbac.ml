(** Unified TUI RBAC test suite: core SSOT parsers & exhaustive 2D access
    decision matrix (Admin/Worker/Player x Session/PAT/Service), D2/D4 route
    and SSE stream policy alignment, unified /health -> /api/v1/auth/whoami
    bootstrap and in-place demotion cleanup, dual-mode Keepers (Operator Fleet
    + Fleet_personal), runtime token swap, and own-provider / personal-keeper
    state transitions.

    Per docs/constitution.xml, TUI tests assert ONLY requests sent, stored
    state, and RBAC/update decisions — zero screen-text, cell-grid, or layout
    assertions. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

let t0 = Clock.Mono.of_ns 1_000_000_000L
let t1 = Clock.Mono.of_ns 2_000_000_000L

let char_key ?(mods = Keymap.Input.no_mods) s : Keymap.Input.key_event =
  { key = Keymap.Input.Char s; mods }

let key_of ?(mods = Keymap.Input.no_mods) key : Keymap.Input.key_event =
  { key; mods }

let has_cmd pred cmds = List.exists pred (Cmd.flatten cmds)

let has_get_req pred cmds =
  has_cmd
    (function Cmd.Http_get { req; _ } -> pred req | _ -> false)
    cmds

let sample_health ?(instance = "inst-rbac-1") ?(local_operator = true) () :
    Wire_common.server_health =
  {
    ok = true;
    live = Some true;
    ready = Some true;
    phase = Some "ready";
    status = "ok";
    version = "0.99.0";
    binary_commit = Some "deadbeef";
    uptime_display = Some "10m";
    uptime_sec = Some 600.0;
    auth_methods =
      {
        Rbac.google = true;
        github = false;
        local_operator;
      };
    scope =
      Wire_common.Full_health
        {
          instance_id = Some instance;
          base_path = "/tmp/masc-rbac";
          masc_root = "/tmp/masc-rbac/.masc";
          workspace_sha256 = Some "sha-rbac-1";
        };
    gc = None;
    active_keepers = Some 1;
  }

let sample_shell () : Wire_fleet.dashboard_shell =
  {
    generated_at_unix = Some 1795250000.0;
    project = Some "masc";
    version = Some "0.99.0";
    counts =
      {
        agents = 1;
        tasks = 2;
        tasks_done_24h = 1;
        keepers = 1;
        persisted_keepers = Observed.known ~observed_at:t0 1;
        configured_keepers = Observed.known ~observed_at:t0 1;
        total_runtimes = 1;
      };
    scorecard_24h =
      {
        tasks_done_24h = Observed.unreported;
        tasks_done_total = Observed.unreported;
        tasks_in_progress = Observed.unreported;
        tasks_claimed = Observed.unreported;
        tasks_awaiting_verification = Observed.unreported;
        tasks_todo = Observed.unreported;
        tasks_cancelled = Observed.unreported;
        goals_completed_24h = Observed.unreported;
        verifications_passed_24h = Observed.unreported;
        verifications_rejected_24h = Observed.unreported;
        board_posts_24h = Observed.unreported;
        turns_24h = Observed.unreported;
        cost_24h_usd = Observed.unreported;
      };
    groups = [];
  }

let whoami_of ~kind ~id ~role ~binding_kind ~binding_id : Wire_common.auth_whoami
    =
  {
    principal = { kind; id };
    role;
    binding = { kind = binding_kind; id = binding_id };
  }

let check_verdict label expected actual =
  Alcotest.(check bool) label true (Rbac.equal_access_verdict expected actual)

(* -------------------------------------------------------------------------- *)
(* 1. Core RBAC Parsers & Session Classification                              *)
(* -------------------------------------------------------------------------- *)

let test_parsers_and_session_classification () =
  (* Role parser: Admin | Worker | Player only (Reader purged per D1) *)
  Alcotest.(check bool) "role admin" true
    (Result.equal ~ok:Rbac.equal_role ~error:String.equal
       (Rbac.role_of_string "  Admin ") (Ok Rbac.Admin));
  Alcotest.(check bool) "role worker" true
    (Result.equal ~ok:Rbac.equal_role ~error:String.equal
       (Rbac.role_of_string "worker") (Ok Rbac.Worker));
  Alcotest.(check bool) "role player" true
    (Result.equal ~ok:Rbac.equal_role ~error:String.equal
       (Rbac.role_of_string "PLAYER") (Ok Rbac.Player));
  Alcotest.(check bool) "reject purged reader role" true
    (Result.is_error (Rbac.role_of_string "reader"));
  Alcotest.(check bool) "reject unknown role" true
    (Result.is_error (Rbac.role_of_string "superuser"));

  (* Principal kind parser *)
  Alcotest.(check bool) "principal human" true
    (Result.equal ~ok:Rbac.equal_principal_kind ~error:String.equal
       (Rbac.principal_kind_of_string "human") (Ok Rbac.Human));
  Alcotest.(check bool) "principal service" true
    (Result.equal ~ok:Rbac.equal_principal_kind ~error:String.equal
       (Rbac.principal_kind_of_string "Service") (Ok Rbac.Service));
  Alcotest.(check bool) "reject unknown principal kind" true
    (Result.is_error (Rbac.principal_kind_of_string "agent"));

  (* Binding kind parser *)
  Alcotest.(check bool) "binding session" true
    (Result.equal ~ok:Rbac.equal_binding_kind ~error:String.equal
       (Rbac.binding_kind_of_string "session") (Ok Rbac.Session));
  Alcotest.(check bool) "binding pat" true
    (Result.equal ~ok:Rbac.equal_binding_kind ~error:String.equal
       (Rbac.binding_kind_of_string "PAT") (Ok Rbac.Pat));
  Alcotest.(check bool) "binding service_credential" true
    (Result.equal ~ok:Rbac.equal_binding_kind ~error:String.equal
       (Rbac.binding_kind_of_string "service_credential")
       (Ok Rbac.Service_credential));
  Alcotest.(check bool) "reject unknown binding kind" true
    (Result.is_error (Rbac.binding_kind_of_string "bearer"));

  (* Session classification *)
  let probing_id =
    Rbac.Probing_identity { auth_methods = Rbac.default_auth_methods }
  in
  let signed_out =
    Rbac.Signed_out
      {
        auth_methods = Rbac.default_auth_methods;
        reason = Rbac.Signed_out (Some "expired");
      }
  in
  let unavail = Rbac.Auth_unavailable { reason = "store unavailable" } in
  Alcotest.(check bool) "Probing_health unauthenticated" false
    (Rbac.is_authenticated Rbac.Probing_health);
  Alcotest.(check bool) "Probing_health no auth gate yet" false
    (Rbac.requires_auth_gate Rbac.Probing_health);
  Alcotest.(check bool) "Probing_identity unauthenticated" false
    (Rbac.is_authenticated probing_id);
  Alcotest.(check bool) "Signed_out requires auth gate" true
    (Rbac.requires_auth_gate signed_out);
  Alcotest.(check bool) "Auth_unavailable requires auth gate" true
    (Rbac.requires_auth_gate unavail);
  Alcotest.(check bool) "admin_session authenticated + can_admin" true
    (Rbac.is_authenticated Rbac.admin_session && Rbac.can_admin Rbac.admin_session);
  Alcotest.(check bool) "admin_pat authenticated + NOT can_admin" true
    (Rbac.is_authenticated Rbac.admin_pat && not (Rbac.can_admin Rbac.admin_pat));
  Alcotest.(check bool) "worker_session authenticated + NOT can_admin" true
    (Rbac.is_authenticated Rbac.worker_session
     && not (Rbac.can_admin Rbac.worker_session));
  Alcotest.(check bool) "player_session role is Player" true
    (Option.equal Rbac.equal_role
       (Rbac.role_of_session Rbac.player_session) (Some Rbac.Player));

  (* Binding & display metadata *)
  Alcotest.(check bool) "admin_session binding display" true
    (Rbac.equal_binding_display
       (Rbac.binding_display_of_session Rbac.admin_session) Rbac.Binding_session);
  Alcotest.(check bool) "admin_pat binding display" true
    (Rbac.equal_binding_display
       (Rbac.binding_display_of_session Rbac.admin_pat) Rbac.Binding_pat);
  Alcotest.(check bool) "service_worker binding display" true
    (Rbac.equal_binding_display
       (Rbac.binding_display_of_session Rbac.service_worker)
       Rbac.Binding_service_credential);
  Alcotest.(check bool) "signed_out binding display none" true
    (Rbac.equal_binding_display
       (Rbac.binding_display_of_session signed_out) Rbac.Binding_none);
  Alcotest.(check (option string)) "signed_out error detail" (Some "expired")
    (Rbac.auth_error_detail_of_session signed_out);

  (* Capability matrix summaries *)
  let cm_admin = Rbac.capability_matrix_of_session Rbac.admin_session in
  Alcotest.(check bool) "admin_session full matrix" true
    (cm_admin.can_read && cm_admin.can_write && cm_admin.can_admin
     && cm_admin.can_manage_own_provider && cm_admin.can_manage_own_keeper);
  let cm_pat = Rbac.capability_matrix_of_session Rbac.admin_pat in
  Alcotest.(check bool) "admin_pat loses only can_admin" true
    (cm_pat.can_read && cm_pat.can_write && (not cm_pat.can_admin)
     && cm_pat.can_manage_own_provider && cm_pat.can_manage_own_keeper);
  let cm_svc = Rbac.capability_matrix_of_session Rbac.service_worker in
  Alcotest.(check bool) "service_worker read/write only, no admin/own" true
    (cm_svc.can_read && cm_svc.can_write && (not cm_svc.can_admin)
     && (not cm_svc.can_manage_own_provider) && not cm_svc.can_manage_own_keeper);
  let cm_player = Rbac.capability_matrix_of_session Rbac.player_session in
  Alcotest.(check bool) "player_session denied all workspace capabilities" true
    ((not cm_player.can_read) && (not cm_player.can_write)
     && (not cm_player.can_admin)
     && (not cm_player.can_manage_own_provider)
     && not cm_player.can_manage_own_keeper);
  Alcotest.(check int) "capability_rows count" 5
    (List.length (Rbac.capability_rows_of_session Rbac.admin_session))

(* -------------------------------------------------------------------------- *)
(* 2. Exhaustive 2D Decision Matrix + Demotion / Identity Change              *)
(* -------------------------------------------------------------------------- *)

let test_exhaustive_decision_matrix () =
  let all_routes =
    [
      Rbac.Always_public;
      Rbac.Identity_probe;
      Rbac.Workspace_read;
      Rbac.Workspace_write;
      Rbac.Member_read;
      Rbac.Admin_only;
      Rbac.Manage_own_provider;
      Rbac.Provider_login;
      Rbac.Infra_operator_read;
      Rbac.Artifact_catalog_read;
      Rbac.Manage_own_keeper;
      Rbac.Own_keeper_sandbox_read;
      Rbac.Observer_sse;
      Rbac.Keeper_operator_decision;
      Rbac.Machine_play;
    ]
  in
  let probing_id =
    Rbac.Probing_identity { auth_methods = Rbac.default_auth_methods }
  in
  let out_reason : Rbac.auth_gate_reason = Rbac.Signed_out (Some "cookie expired") in
  let signed_out =
    Rbac.Signed_out
      { auth_methods = Rbac.default_auth_methods; reason = out_reason }
  in
  let unavail = Rbac.Auth_unavailable { reason = "zone uncertain" } in

  (* Probing_health: ONLY Always_public allowed *)
  List.iter
    (fun r ->
      let exp =
        if Rbac.equal_route_access r Rbac.Always_public then Rbac.Allowed
        else Rbac.Denied Rbac.Probing_auth
      in
      check_verdict "Probing_health" exp (Rbac.decide Rbac.Probing_health r))
    all_routes;

  (* Probing_identity: ONLY Always_public & Identity_probe allowed *)
  List.iter
    (fun r ->
      let exp =
        if
          Rbac.equal_route_access r Rbac.Always_public
          || Rbac.equal_route_access r Rbac.Identity_probe
        then Rbac.Allowed
        else Rbac.Denied Rbac.Probing_auth
      in
      check_verdict "Probing_identity" exp (Rbac.decide probing_id r))
    all_routes;

  (* Signed_out & Auth_unavailable: ONLY Always_public allowed *)
  List.iter
    (fun r ->
      let exp_out =
        if Rbac.equal_route_access r Rbac.Always_public then Rbac.Allowed
        else Rbac.Denied (Rbac.Auth_required out_reason)
      in
      check_verdict "Signed_out" exp_out (Rbac.decide signed_out r);
      let exp_unavail =
        if Rbac.equal_route_access r Rbac.Always_public then Rbac.Allowed
        else Rbac.Denied (Rbac.Auth_required (Rbac.Auth_unavailable "zone uncertain"))
      in
      check_verdict "Auth_unavailable" exp_unavail (Rbac.decide unavail r))
    all_routes;

  (* Admin account sessions retain all unified server capabilities. *)
  List.iter
    (fun r ->
      check_verdict "admin_session" Rbac.Allowed (Rbac.decide Rbac.admin_session r))
    all_routes;

  (* Admin PAT: denied Admin_only (Pat_cannot_admin) & Observer_sse (Session_credential_required) *)
  check_verdict "admin_pat Admin_only"
    (Rbac.Denied Rbac.Pat_cannot_admin)
    (Rbac.decide Rbac.admin_pat Rbac.Admin_only);
  check_verdict "admin_pat Observer_sse"
    (Rbac.Denied Rbac.Session_credential_required)
    (Rbac.decide Rbac.admin_pat Rbac.Observer_sse);
  List.iter
    (fun r ->
      check_verdict "admin_pat non-admin/non-observer" Rbac.Allowed
        (Rbac.decide Rbac.admin_pat r))
    [
      Rbac.Always_public;
      Rbac.Identity_probe;
      Rbac.Workspace_read;
      Rbac.Workspace_write;
      Rbac.Member_read;
      Rbac.Manage_own_provider;
      Rbac.Manage_own_keeper;
      Rbac.Own_keeper_sandbox_read;
      Rbac.Machine_play;
    ];

  List.iter (fun session ->
      check_verdict "Keeper decisions keep account credential restrictions"
        (Rbac.decide session Rbac.Admin_only)
        (Rbac.decide session Rbac.Keeper_operator_decision))
    [Rbac.admin_session; Rbac.admin_pat; Rbac.worker_session; Rbac.worker_pat;
     Rbac.player_session; Rbac.service_worker];

  (* Worker Session: allowed everything except Admin_only *)
  check_verdict "worker_session Admin_only"
    (Rbac.Denied Rbac.Requires_admin)
    (Rbac.decide Rbac.worker_session Rbac.Admin_only);
  check_verdict "worker_session Observer_sse" Rbac.Allowed
    (Rbac.decide Rbac.worker_session Rbac.Observer_sse);
  check_verdict "worker_session Member_read" Rbac.Allowed
    (Rbac.decide Rbac.worker_session Rbac.Member_read);
  check_verdict "worker_session Manage_own_keeper" Rbac.Allowed
    (Rbac.decide Rbac.worker_session Rbac.Manage_own_keeper);

  (* Worker PAT: denied Admin_only & Observer_sse *)
  check_verdict "worker_pat Admin_only"
    (Rbac.Denied Rbac.Requires_admin)
    (Rbac.decide Rbac.worker_pat Rbac.Admin_only);
  check_verdict "worker_pat Observer_sse"
    (Rbac.Denied Rbac.Session_credential_required)
    (Rbac.decide Rbac.worker_pat Rbac.Observer_sse);
  check_verdict "worker_pat Workspace_read" Rbac.Allowed
    (Rbac.decide Rbac.worker_pat Rbac.Workspace_read);

  (* Service Worker: denied Admin_only, Member_read, Manage_own_*, Observer_sse *)
  check_verdict "service_worker Admin_only"
    (Rbac.Denied Rbac.Requires_admin)
    (Rbac.decide Rbac.service_worker Rbac.Admin_only);
  check_verdict "service_worker Member_read"
    (Rbac.Denied Rbac.Human_credential_required)
    (Rbac.decide Rbac.service_worker Rbac.Member_read);
  check_verdict "service_worker Manage_own_provider"
    (Rbac.Denied Rbac.Human_credential_required)
    (Rbac.decide Rbac.service_worker Rbac.Manage_own_provider);
  check_verdict "service_worker Manage_own_keeper"
    (Rbac.Denied Rbac.Human_credential_required)
    (Rbac.decide Rbac.service_worker Rbac.Manage_own_keeper);
  check_verdict "service_worker Observer_sse"
    (Rbac.Denied Rbac.Session_credential_required)
    (Rbac.decide Rbac.service_worker Rbac.Observer_sse);
  check_verdict "service_worker Workspace_read" Rbac.Allowed
    (Rbac.decide Rbac.service_worker Rbac.Workspace_read);
  check_verdict "service_worker Workspace_write" Rbac.Allowed
    (Rbac.decide Rbac.service_worker Rbac.Workspace_write);
  check_verdict "service_worker Own_keeper_sandbox_read" Rbac.Allowed
    (Rbac.decide Rbac.service_worker Rbac.Own_keeper_sandbox_read);
  check_verdict "service_worker Machine_play" Rbac.Allowed
    (Rbac.decide Rbac.service_worker Rbac.Machine_play);

  (* Unified server /api/v1/machines/stream grants CanPlayMachine to Admin, Worker, and Player. *)
  check_verdict "player_session Always_public" Rbac.Allowed
    (Rbac.decide Rbac.player_session Rbac.Always_public);
  check_verdict "player_session Identity_probe" Rbac.Allowed
    (Rbac.decide Rbac.player_session Rbac.Identity_probe);
  check_verdict "player_session Machine_play" Rbac.Allowed
    (Rbac.decide Rbac.player_session Rbac.Machine_play);
  check_verdict "player_session Admin_only"
    (Rbac.Denied Rbac.Requires_admin)
    (Rbac.decide Rbac.player_session Rbac.Admin_only);
  List.iter
    (fun r ->
      check_verdict "player_session denied non-play route"
        (Rbac.Denied Rbac.Requires_worker_or_admin)
        (Rbac.decide Rbac.player_session r))
    [
      Rbac.Workspace_read;
      Rbac.Workspace_write;
      Rbac.Member_read;
      Rbac.Manage_own_provider;
      Rbac.Manage_own_keeper;
      Rbac.Own_keeper_sandbox_read;
      Rbac.Observer_sse;
    ];

  (* Privilege demotion & identity change *)
  Alcotest.(check bool) "admin_session -> admin_pat is demotion" true
    (Rbac.is_privilege_demotion ~prev:Rbac.admin_session ~next:Rbac.admin_pat);
  Alcotest.(check bool) "worker_session -> worker_pat is demotion (loses Observer_sse)"
    true
    (Rbac.is_privilege_demotion ~prev:Rbac.worker_session ~next:Rbac.worker_pat);
  Alcotest.(check bool) "worker_session -> service_worker is demotion" true
    (Rbac.is_privilege_demotion ~prev:Rbac.worker_session ~next:Rbac.service_worker);
  Alcotest.(check bool) "worker_session -> player_session is demotion" true
    (Rbac.is_privilege_demotion ~prev:Rbac.worker_session ~next:Rbac.player_session);
  Alcotest.(check bool) "admin_session -> signed_out is demotion" true
    (Rbac.is_privilege_demotion ~prev:Rbac.admin_session ~next:signed_out);
  Alcotest.(check bool) "signed_out -> admin_session is NOT demotion" false
    (Rbac.is_privilege_demotion ~prev:signed_out ~next:Rbac.admin_session);
  Alcotest.(check bool) "worker_session -> admin_session is NOT demotion" false
    (Rbac.is_privilege_demotion ~prev:Rbac.worker_session ~next:Rbac.admin_session);
  Alcotest.(check bool) "same session identity unchanged" false
    (Rbac.session_identity_changed ~prev:Rbac.admin_session ~next:Rbac.admin_session);
  Alcotest.(check bool) "different binding identity changed" true
    (Rbac.session_identity_changed ~prev:Rbac.admin_session ~next:Rbac.admin_pat)

(* -------------------------------------------------------------------------- *)
(* 3. SSE Stream Policy & D4 Route Elevations                                 *)
(* -------------------------------------------------------------------------- *)

let test_streams_and_d4_elevations () =
  let logs_model session =
    let m0 = Model.initial ~auth_session:session () in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Infra };
      infra = { m0.infra with active_tab = Nav.Infra_activity_logs };
      server_identity = { m0.server_identity with health = Some (sample_health ()) };
    }
  in
  let check_plan label session expected =
    Alcotest.(check bool) label true
      (Subscriptions.equal_plan expected (Subscriptions.plan (logs_model session)))
  in
  check_plan "account Admin cookie subscribes to Observer, Fleet, and Activity Logs"
    Rbac.admin_session
    [ Subscriptions.Stream_observer; Subscriptions.Stream_fleet;
      Subscriptions.Stream_logs { since_seq = None } ];
  check_plan "account Worker cookie subscribes to Observer and Fleet (no Admin log stream)"
    Rbac.worker_session
    [ Subscriptions.Stream_observer; Subscriptions.Stream_fleet ];
  List.iter
    (fun session ->
      check_plan "account PAT and service worker keep Read_auth Fleet stream without Observer/Logs"
        session [ Subscriptions.Stream_fleet ])
    [ Rbac.admin_pat; Rbac.service_worker ];
  List.iter
    (fun session ->
      check_plan "player and unresolved identities have no streams"
        session [])
    [ Rbac.player_session; Rbac.Probing_health ];
  let logs = Cmd.Get_system_logs { limit = None; level = None } in
  check_verdict "account Worker cannot read the log snapshot"
    (Rbac.Denied Rbac.Requires_admin) (Rbac_policy.decide_get Rbac.worker_session logs);
  check_verdict "account Admin can read the log snapshot" Rbac.Allowed
    (Rbac_policy.decide_get Rbac.admin_session logs);
  let names =
    Cmd.Get_connector_names
      { connector = "slack"; scope = Wire_runtime.Channel_names }
  in
  check_verdict "account Worker cannot read the learned name list"
    (Rbac.Denied Rbac.Requires_admin) (Rbac_policy.decide_get Rbac.worker_session names);
  check_verdict "account Admin can read the learned name list" Rbac.Allowed
    (Rbac_policy.decide_get Rbac.admin_session names);
  let catalog = Cmd.Get_artifacts { generation = 1 } in
  check_verdict "account Worker can read the published catalog" Rbac.Allowed
    (Rbac_policy.decide_get Rbac.worker_session catalog);
  let schedule =
    Cmd.Post_schedule_create
      { keeper_name = "alpha"; message = "Scheduled wake"; first_due_in_sec = 60;
        repeat = Wire_schedules.Repeat_once }
  in
  check_verdict "account Worker can create a Schedule on unified server" Rbac.Allowed
    (Rbac_policy.decide_post Rbac.worker_session schedule);
  check_verdict "account Player cannot create a Schedule"
    (Rbac.Denied Rbac.Requires_worker_or_admin)
    (Rbac_policy.decide_post Rbac.player_session schedule);
  let account_schedule = Model.initial ~auth_session:Rbac.worker_session () in
  let account_schedule =
    { account_schedule with nav = { account_schedule.nav with workspace = Nav.Work };
      work = Work_store.set_tab Nav.Work_schedules account_schedule.work }
  in
  let after_create, _ =
    Update.step ~now:t0 account_schedule (Msg.Key_event (char_key "n"))
  in
  Alcotest.(check bool) "account Worker Schedule Create shortcut opens the form"
    true (Option.is_some after_create.inline_modal);
  let player_schedule = Model.initial ~auth_session:Rbac.player_session () in
  let player_schedule =
    { player_schedule with nav = { player_schedule.nav with workspace = Nav.Work };
      work = Work_store.set_tab Nav.Work_schedules player_schedule.work }
  in
  let after_player_create, _ =
    Update.step ~now:t0 player_schedule (Msg.Key_event (char_key "n"))
  in
  Alcotest.(check bool) "account Player Schedule Create shortcut leaves the form closed"
    true (Option.is_none after_player_create.inline_modal);

  (* D4 elevated host-affecting mutations -> Admin_only *)
  let d4_admin_posts =
    [
      Cmd.Post_connector_bind
        {
          connector = "discord";
          target = Wire_runtime.Channel_target "ch-1";
          keeper_name = "alpha";
          stance = Wire_runtime.no_bind_stance;
        };
      Cmd.Post_connector_unbind
        {
          connector = "discord";
          target = Wire_runtime.Channel_target "ch-1";
          keeper_name = "alpha";
        };
      Cmd.Post_lane_addon_attach
        {
          manifest_path = "addons/web.toml";
          run_id = "run-1";
          binding = `Assoc [];
          from_modal = false;
        };
      Cmd.Post_lane_addon_detach { instance_id = "web-1" };
      Cmd.Post_lane_addon_declaration_save
        {
          mode = `Save;
          file_name = "web.toml";
          source_text = "[addon]";
          expected_source_revision = None;
        };
    ]
  in
  List.iter
    (fun req ->
      check_verdict "D4 post allowed for admin_session" Rbac.Allowed
        (Rbac_policy.decide_post Rbac.admin_session req);
      check_verdict "D4 post denied for worker_session"
        (Rbac.Denied Rbac.Requires_admin)
        (Rbac_policy.decide_post Rbac.worker_session req);
      check_verdict "D4 post denied for admin_pat"
        (Rbac.Denied Rbac.Pat_cannot_admin)
        (Rbac_policy.decide_post Rbac.admin_pat req))
    d4_admin_posts;

  (* D4 workspace read preservation (/api/v1/workspace/*, /api/v1/dashboard/shell) *)
  List.iter
    (fun req ->
      check_verdict "workspace read allowed for worker_session" Rbac.Allowed
        (Rbac_policy.decide_get Rbac.worker_session req);
      check_verdict "workspace read denied for player_session"
        (Rbac.Denied Rbac.Requires_worker_or_admin)
        (Rbac_policy.decide_get Rbac.player_session req))
    [
      Cmd.Get_dashboard_shell;
      Cmd.Get_workspace_files { scope = Wire_infra.Ws_project };
      Cmd.Get_workspace_file { scope = Wire_infra.Ws_project; path = "README.md" };
      Cmd.Get_git_status { scope = Wire_infra.Ws_project };
    ];

  (* A language server's answer carries a Keeper's files: the operator's
     only, as the route's CanAdmin is (RFC keeper-lsp-runs-inside-the-sandbox
     D5). *)
  let lsp_question =
    Cmd.Get_lsp_question
      {
        generation = 1;
        request =
          Wire_infra.Lsp_at
            {
              keeper = "alpha";
              question = Wire_infra.Lsp_definition;
              path = "lib/a.ml";
              line = 3;
              symbol = "run";
              occurrence = 1;
            };
      }
  in
  check_verdict "lsp question allowed for admin_session" Rbac.Allowed
    (Rbac_policy.decide_get Rbac.admin_session lsp_question);
  check_verdict "lsp question denied for worker_session"
    (Rbac.Denied Rbac.Requires_admin)
    (Rbac_policy.decide_get Rbac.worker_session lsp_question);
  (* An outline lists the same file's symbols: the operator's too. *)
  let lsp_outline =
    Cmd.Get_lsp_question
      { generation = 1; request = Wire_infra.Lsp_outline { keeper = "alpha"; path = "lib/a.ml" } }
  in
  check_verdict "lsp outline allowed for admin_session" Rbac.Allowed
    (Rbac_policy.decide_get Rbac.admin_session lsp_outline);
  check_verdict "lsp outline denied for worker_session"
    (Rbac.Denied Rbac.Requires_admin)
    (Rbac_policy.decide_get Rbac.worker_session lsp_outline);

  (* Member_read denies Service credentials *)
  List.iter
    (fun req ->
      check_verdict "Member_read allowed for worker_session" Rbac.Allowed
        (Rbac_policy.decide_get Rbac.worker_session req);
      check_verdict "Member_read denied for service_worker"
        (Rbac.Denied Rbac.Human_credential_required)
        (Rbac_policy.decide_get Rbac.service_worker req))
    [
      Cmd.Get_board_feed
        {
          sort_by = "recent";
          hearth = None;
          signal_only = false;
          limit = Some 20;
          offset = None;
        };
      Cmd.Get_artifacts { generation = 1 };
      Cmd.Get_artifact_detail { id = "art-1"; revision = None };
      Cmd.Get_memory_diff
        { keeper = Some "alpha"; window = Knowledge_store.Window_24h };
    ];

  (* World memory diff remains Workspace_read (Service allowed) *)
  check_verdict "world memory diff allowed for service_worker" Rbac.Allowed
    (Rbac_policy.decide_get Rbac.service_worker
       (Cmd.Get_memory_diff
          { keeper = None; window = Knowledge_store.Window_24h }));

  (* Infra tab granularity: Worker can enter Infra -> Code/Repos, locked on Sandboxes/Logs *)
  check_verdict "worker can enter Infra workspace" Rbac.Allowed
    (Rbac_policy.decide_workspace Rbac.worker_session Nav.Infra);
  check_verdict "worker allowed on Infra_code" Rbac.Allowed
    (Rbac_policy.decide_infra_tab Rbac.worker_session Nav.Infra_code);
  check_verdict "worker allowed on Infra_repos_changes" Rbac.Allowed
    (Rbac_policy.decide_infra_tab Rbac.worker_session Nav.Infra_repos_changes);
  check_verdict "worker denied on Infra_sandboxes"
    (Rbac.Denied Rbac.Requires_admin)
    (Rbac_policy.decide_infra_tab Rbac.worker_session Nav.Infra_sandboxes);
  check_verdict "worker denied on Infra_activity_logs"
    (Rbac.Denied Rbac.Requires_admin)
    (Rbac_policy.decide_infra_tab Rbac.worker_session Nav.Infra_activity_logs);

  Alcotest.(check bool) "player denied Get_keepers_roster" false
    (Rbac_policy.is_cmd_allowed Rbac.player_session
       (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_keepers_roster }));
  check_verdict "account workers retain local and attachment media playback" Rbac.Allowed
    (Rbac_policy.decide_slash_command_id Rbac.worker_session Slash.Cmd_play);
  check_verdict "player denied /pulse slash"
    (Rbac.Denied Rbac.Requires_worker_or_admin)
    (Rbac_policy.decide_slash_command_id Rbac.player_session Slash.Cmd_pulse)

(* -------------------------------------------------------------------------- *)
(* 4. Unified /health -> /api/v1/auth/whoami Bootstrap & Demotion Cleanup     *)
(* -------------------------------------------------------------------------- *)

let test_unified_bootstrap_and_demotion_cleanup () =
  let m0 = Model.initial () in
  Alcotest.(check bool) "initial boot session is Probing_health" true
    (Rbac.equal_auth_session m0.auth_session Rbac.Probing_health);

  (* Step 1: /health succeeds -> transitions to Probing_identity + emits Get_auth_whoami *)
  let m1, cmds1 =
    Update.step ~now:t0 m0
      (Msg.Server_health_result { epoch = m0.epoch; result = Ok (sample_health ()) })
  in
  Alcotest.(check bool) "health transitions to Probing_identity" true
    (match m1.auth_session with Rbac.Probing_identity _ -> true | _ -> false);
  Alcotest.(check bool) "health emits Get_auth_whoami" true
    (has_get_req (function Cmd.Get_auth_whoami -> true | _ -> false) cmds1);
  Alcotest.(check bool) "health does NOT emit Get_dashboard_shell as auth probe" false
    (has_get_req (function Cmd.Get_dashboard_shell -> true | _ -> false) cmds1);
  Alcotest.(check bool) "health emits empty Sync_streams until whoami resolves" true
    (has_cmd (function Cmd.Sync_streams { streams = []; _ } -> true | _ -> false) cmds1);

  (* Step 2: whoami 200 settles Admin Session + starts workspace reads & SSE streams *)
  let admin_w =
    whoami_of ~kind:Rbac.Human ~id:"usr-admin" ~role:Rbac.Admin
      ~binding_kind:Rbac.Session ~binding_id:"ses-1"
  in
  let m2, cmds2 =
    Update.step ~now:t0 m1
      (Msg.Http_reply { epoch = m1.epoch; reply = Msg.Reply_auth_whoami (Ok admin_w) })
  in
  Alcotest.(check bool) "whoami settles Signed_in Admin Session" true
    (Rbac.is_authenticated m2.auth_session && Rbac.can_admin m2.auth_session);
  Alcotest.(check bool) "Auth_gate not open on verified session" true
    (Option.is_none m2.nav.overlay);
  Alcotest.(check bool) "verified account schedules Observer and Fleet streams" true
    (has_cmd
       (function
         | Cmd.Sync_streams { streams; _ } ->
             Subscriptions.equal_plan
               [ Subscriptions.Stream_observer; Subscriptions.Stream_fleet ]
               streams
         | _ -> false)
       cmds2);
  (match Model.active_view_ssot_mode m2 with
  | Model.Live_sse { planned_count = 2; _ } -> ()
  | Model.Live_sse _ | Model.Synced_snapshot _ | Model.Snapshot_only _ ->
      Alcotest.fail "Account Pulse should count Observer + Fleet streams");

  (* Reply_dashboard_shell never mutates auth_session *)
  let m_shell, _ =
    Update.step ~now:t0 m2
      (Msg.Http_reply
         { epoch = m2.epoch; reply = Msg.Reply_dashboard_shell (Ok (sample_shell ())) })
  in
  Alcotest.(check bool) "dashboard shell preserves auth_session" true
    (Rbac.equal_auth_session m2.auth_session m_shell.auth_session);

  (* In-place demotion: Admin Session -> Worker PAT bumps epoch, closes Settings,
     purges admin caches, and removes Observer_sse from Sync_streams *)
  let usage_cache (m : Model.t) =
    Option.is_some (Observed.to_option m.runtime.usage_windows)
  in
  let m_with_admin_state =
    {
      m2 with
      nav = { m2.nav with overlay = Some (Nav.Settings Nav.Settings_providers_models) };
      infra = { m2.infra with logs_loaded = true };
      runtime =
        m2.runtime
        |> Runtime_store.apply_usage_windows ~observed_at:t0
             { accounts = [] };
    }
  in
  Alcotest.(check bool) "admin can retain the usage observation" true
    (usage_cache
       (Update_http.purge_disallowed_state ~session:m2.auth_session m_with_admin_state));
  let worker_pat_w =
    whoami_of ~kind:Rbac.Human ~id:"usr-worker" ~role:Rbac.Worker
      ~binding_kind:Rbac.Pat ~binding_id:"pat-2"
  in
  let m_demoted, cmds_demoted =
    Update.step ~now:t1 m_with_admin_state
      (Msg.Http_reply
         { epoch = m_with_admin_state.epoch; reply = Msg.Reply_auth_whoami (Ok worker_pat_w) })
  in
  Alcotest.(check bool) "demotion bumps epoch" true
    (not (Epoch.equal m_with_admin_state.epoch m_demoted.epoch));
  Alcotest.(check bool) "demotion closes Settings overlay" true
    (Option.is_none m_demoted.nav.overlay);
  Alcotest.(check bool) "demotion purges admin infra logs" false
    m_demoted.infra.logs_loaded;
  Alcotest.(check bool) "demotion purges account usage" false
    (usage_cache m_demoted);
  Alcotest.(check bool) "demoted account Worker PAT drops Observer and keeps Read_auth Fleet stream" true
    (has_cmd
       (function
         | Cmd.Sync_streams { streams; _ } ->
             Subscriptions.equal_plan [ Subscriptions.Stream_fleet ] streams
         | _ -> false)
       cmds_demoted);

  (* SSOT mode honesty: PAT degrades Synced_snapshot to Snapshot_only; Player is Snapshot_only *)
  let m_pat_wiki =
    {
      m_demoted with
      nav = { m_demoted.nav with workspace = Nav.Knowledge };
      knowledge = { m_demoted.knowledge with active_tab = Nav.Knowledge_wiki };
    }
  in
  Alcotest.(check bool) "worker PAT Synced_snapshot degrades to Snapshot_only (no observer)"
    true
    (match Model.active_view_ssot_mode m_pat_wiki with
    | Model.Snapshot_only _ -> true
    | Model.Live_sse _ | Model.Synced_snapshot _ -> false);
  let m_player = Model.initial ~auth_session:Rbac.player_session () in
  Alcotest.(check bool) "player_session SSOT mode is Snapshot_only" true
    (match Model.active_view_ssot_mode m_player with
    | Model.Snapshot_only _ -> true
    | Model.Live_sse _ | Model.Synced_snapshot _ -> false);

  (* SSE 401 on authenticated session transitions to Signed_out + Auth_gate *)
  let m_sse_401, _ =
    Update.step ~now:t1 m2
      (Msg.Sse_freshness
         {
           epoch = m2.epoch;
           stream = Subscriptions.Stream_observer;
           freshness =
             Health.Disconnected
               {
                 reason = Health.Http_status 401;
                 since_ns = t1;
               };
         })
  in
  Alcotest.(check bool) "SSE 401 transitions to Signed_out" true
    (match m_sse_401.auth_session with Rbac.Signed_out _ -> true | _ -> false);
  Alcotest.(check bool) "SSE 401 opens Auth_gate" true
    (Option.equal Nav.equal_overlay m_sse_401.nav.overlay
       (Some (Nav.System_gate Nav.Auth_gate)));

  (* whoami 401 / 403 / 503 settle into Signed_out / Auth_unavailable + Auth_gate *)
  let check_whoami_err label status expect_pred =
    let m_err, _ =
      Update.step ~now:t1 m1
        (Msg.Http_reply
           {
             epoch = m1.epoch;
             reply =
               Msg.Reply_auth_whoami
                 (Error
                    (Msg.startup_probe_error
                       (Msg.Http_error { status; body = "err"; api_error = None })));
           })
    in
    Alcotest.(check bool) (label ^ " session") true (expect_pred m_err.auth_session);
    Alcotest.(check bool) (label ^ " Auth_gate") true
      (Option.equal Nav.equal_overlay m_err.nav.overlay
         (Some (Nav.System_gate Nav.Auth_gate)))
  in
  check_whoami_err "whoami 401" 401 (function
    | Rbac.Signed_out { reason = Rbac.Signed_out _; _ } -> true
    | _ -> false);
  check_whoami_err "whoami 403" 403 (function
    | Rbac.Signed_out { reason = Rbac.Forbidden_credential _; _ } -> true
    | _ -> false);
  check_whoami_err "whoami 503" 503 (function
    | Rbac.Auth_unavailable _ -> true
    | _ -> false)

(* -------------------------------------------------------------------------- *)
(* 5. Dual-Mode Keepers (Operator Fleet + Fleet_personal) & Account Flows     *)
(* -------------------------------------------------------------------------- *)

let test_dual_mode_keepers_and_account_flows () =
  (* All 4 fleet modes exist and have distinct policy gates *)
  Alcotest.(check int) "4 keepers fleet modes" 4
    (List.length Nav.all_keepers_fleet_modes);
  check_verdict "Fleet_companies -> Workspace_read (service allowed)" Rbac.Allowed
    (Rbac_policy.decide_keepers_fleet_mode Rbac.service_worker Nav.Fleet_companies);
  check_verdict "Fleet_personal -> Manage_own_keeper (worker allowed)" Rbac.Allowed
    (Rbac_policy.decide_keepers_fleet_mode Rbac.worker_session Nav.Fleet_personal);
  check_verdict "Fleet_personal -> Manage_own_keeper (service denied)"
    (Rbac.Denied Rbac.Human_credential_required)
    (Rbac_policy.decide_keepers_fleet_mode Rbac.service_worker Nav.Fleet_personal);
  check_verdict "Fleet_personal -> Manage_own_keeper (player denied)"
    (Rbac.Denied Rbac.Requires_worker_or_admin)
    (Rbac_policy.decide_keepers_fleet_mode Rbac.player_session Nav.Fleet_personal);

  (* Account overlay [@] -> [p] enters Fleet_personal on Nav.Keepers and fetches personal keepers *)
  let m_worker = Model.initial ~auth_session:Rbac.worker_session () in
  let m_acct, cmds_acct =
    Update.step ~now:t0 m_worker (Msg.Key_event (char_key "@"))
  in
  Alcotest.(check bool) "[@] opens Account overlay" true
    (Option.equal Nav.equal_overlay m_acct.nav.overlay (Some Nav.Account));
  Alcotest.(check bool) "Account overlay fetches own providers + integrations" true
    (has_get_req
       (function Cmd.Get_auth_provider_accounts _ -> true | _ -> false)
       cmds_acct
     && has_get_req
          (function Cmd.Get_auth_integrations _ -> true | _ -> false)
          cmds_acct);

  let m_pk, cmds_pk =
    Update.step ~now:t0 m_acct (Msg.Key_event (char_key "p"))
  in
  Alcotest.(check bool) "[p] closes Account and selects Nav.Keepers" true
    (Option.is_none m_pk.nav.overlay
     && Nav.equal_workspace m_pk.nav.workspace Nav.Keepers);
  Alcotest.(check bool) "[p] selects Fleet_personal" true
    (Nav.equal_keepers_fleet_mode m_pk.fleet.fleet_mode Nav.Fleet_personal);
  Alcotest.(check bool) "Fleet_personal fetches Get_auth_keepers (not operator roster)"
    true
    (has_get_req (function Cmd.Get_auth_keepers -> true | _ -> false) cmds_pk
     && not
          (has_get_req
             (function Cmd.Get_keepers_roster -> true | _ -> false)
             cmds_pk));

  (* The account overlay was opened on Pulse. The operator roster request
     belongs to this epoch even while the personal pane is selected. *)
  let requests_roster = has_get_req (function Cmd.Get_keepers_roster -> true | _ -> false) in
  let check_operator_read label (m : Model.t) key =
    let enter state = Update.step ~now:t0 state (Msg.Key_event (char_key key)) in
    let entered, commands = enter m in
    Alcotest.(check bool) (label ^ " selects Fleet companies") true
      (Nav.equal_keepers_fleet_mode entered.fleet.fleet_mode Nav.Fleet_companies);
    Alcotest.(check bool) (label ^ " shares the authorized Pulse request") true
      (requests_roster cmds_acct && Observed.is_loading entered.fleet.keepers
       && not (requests_roster commands));
    let roster : Wire_fleet.keepers_roster =
      { keepers = []; unreadable = []; declared = [] }
    in
    let settled, _ =
      Update.step ~now:t1 entered
        (Msg.Http_reply
           { epoch = m_acct.epoch;
             reply = Msg.Reply_keepers_roster
               { started_at = t0; result = Ok (roster, None, Some "operator") } })
    in
    Alcotest.(check bool) (label ^ " accepts the operator answer") true
      (Observed.is_value settled.fleet.keepers);
    let cold, commands =
      enter { m with fleet = { m.fleet with keepers = Observed.unreported } }
    in
    Alcotest.(check bool) (label ^ " requests the missing operator roster") true
      (requests_roster commands && Observed.is_loading cold.fleet.keepers)
  in
  let m_pk_p0 = { m_pk with nav = { m_pk.nav with pane_index = 0 } } in
  check_operator_read "pane 0 ]" m_pk_p0 "]";

  (* Pane 1 [']'] on Fleet_personal cycles personal keeper conversations without leaving Fleet_personal *)
  let pk_list =
    match
      Wire_personal_keepers.decode_keepers_list
        (Yojson.Safe.from_string
           {|{ "data": { "personalKeepers": [ { "keeperId": "kp-1", "runtimeId": "rt-1" } ] } }|})
    with
    | Ok ks -> ks
    | Error e -> Alcotest.fail ("decode personal keepers: " ^ e)
  in
  let conv_snap : Wire_personal_keepers.conversation_snapshot =
    {
      keeper_id = "kp-1";
      current_conversation_id = Some "conv-1";
      conversations =
        [
          {
            conversation_id = "conv-1";
            provider_account_id = "pa-1";
            started_at_ms = 1000;
            deletion = Wire_personal_keepers.Deletion_kept;
          };
          {
            conversation_id = "conv-2";
            provider_account_id = "pa-1";
            started_at_ms = 2000;
            deletion = Wire_personal_keepers.Deletion_kept;
          };
        ];
      conversation_id = Some "conv-1";
      turns = [];
    }
  in
  let m_pk_loaded0, _ =
    Update.step ~now:t0 m_pk
      (Msg.Http_reply
         { epoch = m_pk.epoch; reply = Msg.Reply_auth_keepers (Ok pk_list) })
  in
  let m_pk_loaded, _ =
    Update.step ~now:t0 m_pk_loaded0
      (Msg.Http_reply
         {
           epoch = m_pk_loaded0.epoch;
           reply =
             Msg.Reply_auth_keeper_conversation
               {
                 keeper_id = "kp-1";
                 conversation_id = None;
                 result = Ok conv_snap;
               };
         })
  in
  let m_pk_p1 = { m_pk_loaded with nav = { m_pk_loaded.nav with pane_index = 1 } } in
  let m_pk_conv, cmds_pk_conv =
    Update.step ~now:t0 m_pk_p1 (Msg.Key_event (char_key "]"))
  in
  Alcotest.(check bool) "pane 1 ] stays in Fleet_personal" true
    (Nav.equal_keepers_fleet_mode m_pk_conv.fleet.fleet_mode Nav.Fleet_personal);
  Alcotest.(check bool) "pane 1 ] fetches next personal keeper conversation" true
    (has_get_req
       (function
         | Cmd.Get_auth_keeper_conversation
             { keeper_id = "kp-1"; conversation_id = Some "conv-2" } ->
             true
         | _ -> false)
       cmds_pk_conv);

  let m_compact, _ =
    Update.step ~now:t0 m_pk_p1 (Msg.Resize { cols = 84; rows = 30 })
  in
  let m_compact_next, cmds_compact_next =
    Update.step ~now:t0 m_compact (Msg.Key_event (char_key "]"))
  in
  Alcotest.(check (option string)) "compact ] selects the previous conversation"
    (Some "conv-2") m_compact_next.personal_keepers.requested_conversation_id;
  Alcotest.(check bool) "compact ] requests the selected conversation" true
    (has_get_req
       (function
         | Cmd.Get_auth_keeper_conversation
             { keeper_id = "kp-1"; conversation_id = Some "conv-2" } ->
             true
         | _ -> false)
       cmds_compact_next);
  let m_compact_current, cmds_compact_current =
    Update.step ~now:t0 m_compact_next (Msg.Key_event (char_key "["))
  in
  Alcotest.(check (option string)) "compact [ returns to the active conversation"
    None m_compact_current.personal_keepers.requested_conversation_id;
  Alcotest.(check bool) "compact [ requests the active conversation" true
    (has_get_req
       (function
         | Cmd.Get_auth_keeper_conversation
             { keeper_id = "kp-1"; conversation_id = None } ->
             true
         | _ -> false)
       cmds_compact_current);
  check_operator_read "compact F" m_compact_current "F";

  (* Runtime token swap: [t] -> type -> [Enter] emits Set_bearer_token, wipes draft, re-probes /health *)
  let m_tok_edit, _ =
    Update.step ~now:t0 m_acct (Msg.Key_event (char_key "t"))
  in
  Alcotest.(check bool) "[t] activates masked token editor" true
    m_tok_edit.account.token_editor.active;
  let m_tok_typed =
    List.fold_left
      (fun acc ch ->
        fst (Update.step ~now:t0 acc (Msg.Key_event (char_key ch))))
      m_tok_edit [ "p"; "a"; "t"; "-"; "x" ]
  in
  let m_tok_applied, cmds_tok =
    Update.step ~now:t1 m_tok_typed (Msg.Key_event (key_of Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Enter wipes token draft" true
    ((not m_tok_applied.account.token_editor.active)
     && String.equal m_tok_applied.account.token_editor.draft "");
  Alcotest.(check bool) "Enter bumps epoch and resets session to Probing_health" true
    ((not (Epoch.equal m_tok_typed.epoch m_tok_applied.epoch))
     && Rbac.equal_auth_session m_tok_applied.auth_session Rbac.Probing_health);
  Alcotest.(check bool) "Enter emits Set_bearer_token (Some ...) + Get_health" true
    (has_cmd
       (function Cmd.Set_bearer_token (Some "pat-x") -> true | _ -> false)
       cmds_tok
     && has_get_req (function Cmd.Get_health -> true | _ -> false) cmds_tok);

  (* [f] in Account overlay emits Reset_bearer_token_to_default + Get_health *)
  let m_reset, cmds_reset =
    Update.step ~now:t1 m_acct (Msg.Key_event (char_key "f"))
  in
  Alcotest.(check bool) "[f] bumps epoch" true
    (not (Epoch.equal m_acct.epoch m_reset.epoch));
  Alcotest.(check bool) "[f] emits Reset_bearer_token_to_default + Get_health" true
    (has_cmd
       (function Cmd.Reset_bearer_token_to_default -> true | _ -> false)
       cmds_reset
     && has_get_req (function Cmd.Get_health -> true | _ -> false) cmds_reset);

  (* HTTP 403 on own-provider latches own_provider_forbidden *)
  let m_403, _ =
    Update.step ~now:t1 m_acct
      (Msg.Http_reply
         {
           epoch = m_acct.epoch;
           reply =
             Msg.Reply_auth_provider_accounts
               (m_acct.account.provider_accounts_generation, Error
                  (Msg.Http_error
                     {
                       status = 403;
                       body = "missing manage_own_provider";
                       api_error = None;
                     }));
         })
  in
  Alcotest.(check bool) "403 latches own_provider_forbidden" true
    (Option.is_some m_403.account.own_provider_forbidden)

(* -------------------------------------------------------------------------- *)
(* 6. Operator accounts in the account overlay (RFC                           *)
(*    operator-quota-under-accounts §4.3)                                     *)
(* -------------------------------------------------------------------------- *)

let operator_account ~scope_id ~runtime_ids : Wire_runtime.account_usage =
  {
    scope = "credential";
    scope_id;
    credential_source = Wire_runtime.Source_env "OPERATOR_TEST_KEY";
    runtime_ids;
    credential_state = Some Wire_runtime.Credential_configured;
    providers = [ { id = "kimi"; display_name = "Kimi" } ];
    state = Wire_runtime.Account_not_reported_since_start;
    cost_state = Format_val.Unreported;
    standing = Some { Wire_runtime_standing.state = Wire_runtime_standing.Verified; cause = None; until = None };
    account_fact_noted_at = None;
  }

let roster_keeper ~name ~runtime_id : Wire_fleet.keeper_summary =
  {
    name;
    group = None;
    company = "core";
    health = Wire_fleet.Keeper_healthy;
    paused = false;
    keepalive_running = true;
    activation_mode = Wire_fleet.Activation_autonomous;
    runtime_id;
    model_id = None;
    current_task_id = None;
    context = Observed.unreported;
    total_turns = Observed.unreported;
    last_turn_at_unix = None;
    active_turn = None;
  }

let setup_integration ~id ~configured_runtime_ids :
    Wire_runtime.setup_integration =
  {
    id;
    display_name = id;
    protocol = None;
    origin = "builtin";
    setup_support = "supported";
    enabled = true;
    credential_kind = None;
    host_login = SIGN_IN;
    api_key_writable = false;
    configured_runtime_ids;
  }

let test_operator_accounts_in_account_overlay () =
  let enter = key_of Keymap.Input.Enter in
  let esc = key_of Keymap.Input.Escape in
  let overlay_open (m : Model.t) =
    Option.equal Nav.equal_overlay m.nav.overlay (Some Nav.Account)
  in
  (* A worker neither asks for nor lists the operator accounts. *)
  let m_worker, cmds_worker =
    Update.step ~now:t0
      (Model.initial ~auth_session:Rbac.worker_session ())
      (Msg.Key_event (char_key "@"))
  in
  Alcotest.(check bool) "worker account overlay does not ask for operator accounts"
    false
    (has_get_req (function Cmd.Get_runtime_accounts -> true | _ -> false) cmds_worker);
  Alcotest.(check bool) "worker cannot read operator accounts" false
    (Operator_accounts.readable m_worker);
  (* An admin's overlay asks for the accounts and what the detail joins. *)
  let m_admin, cmds_admin =
    Update.step ~now:t0
      (Model.initial ~auth_session:Rbac.admin_session ())
      (Msg.Key_event (char_key "@"))
  in
  Alcotest.(check bool) "admin [@] opens the account overlay" true (overlay_open m_admin);
  Alcotest.(check bool) "admin overlay asks for accounts, lanes and setup inventory" true
    (has_get_req (function Cmd.Get_runtime_accounts -> true | _ -> false) cmds_admin
    && has_get_req (function Cmd.Get_runtime_resolved -> true | _ -> false) cmds_admin
    && has_get_req (function Cmd.Get_setup_inventory -> true | _ -> false) cmds_admin);
  let first = operator_account ~scope_id:"env:FIRST" ~runtime_ids:[ "rt-a" ] in
  let second = operator_account ~scope_id:"env:SECOND" ~runtime_ids:[ "rt-b" ] in
  let m =
    {
      m_admin with
      runtime =
        Runtime_store.apply_usage_windows ~observed_at:t0
          { accounts = [ first; second ] }
          m_admin.runtime;
    }
  in
  let rows = Operator_accounts.visible_rows m in
  Alcotest.(check int) "both operator accounts are rows" 2 (List.length rows);
  let selected (m : Model.t) =
    Account_store.selected_row ~rows:(Operator_accounts.visible_rows m) m.account
  in
  let is_row expected = function
    | Some row -> Account_store.equal_account_row row expected
    | None -> false
  in
  Alcotest.(check bool) "cursor starts on the first operator account" true
    (is_row (Account_store.Operator_account "env:FIRST") (selected m));
  let m_j, _ = Update.step ~now:t0 m (Msg.Key_event (char_key "j")) in
  Alcotest.(check bool) "[j] moves to the second operator account" true
    (is_row (Account_store.Operator_account "env:SECOND") (selected m_j));
  Alcotest.(check bool) "no own provider account is selected on an operator row" true
    (Option.is_none
       (Account_store.selected_provider_account
          ~rows:(Operator_accounts.visible_rows m_j) m_j.account));
  let m_detail, _ = Update.step ~now:t0 m_j (Msg.Key_event enter) in
  Alcotest.(check (option string)) "[Enter] opens the selected account's detail"
    (Some "env:SECOND")
    (Account_store.operator_detail
       ~rows:(Operator_accounts.visible_rows m_detail) m_detail.account);
  let m_back, _ = Update.step ~now:t0 m_detail (Msg.Key_event esc) in
  Alcotest.(check (option string)) "[Esc] closes the detail" None
    (Account_store.operator_detail
       ~rows:(Operator_accounts.visible_rows m_back) m_back.account);
  Alcotest.(check bool) "[Esc] on the detail keeps the overlay and the row" true
    (overlay_open m_back
    && is_row (Account_store.Operator_account "env:SECOND") (selected m_back));
  let m_closed, _ = Update.step ~now:t0 m_back (Msg.Key_event esc) in
  Alcotest.(check bool) "[Esc] on the list closes the overlay" false (overlay_open m_closed);
  (* Keepers reach an account through its runtime or a lane that lists it. *)
  let keepers =
    [
      roster_keeper ~name:"direct" ~runtime_id:"rt-a";
      roster_keeper ~name:"through-lane" ~runtime_id:"lane-b";
      roster_keeper ~name:"elsewhere" ~runtime_id:"rt-x";
    ]
  in
  let lanes : Wire_runtime.failover_lane list =
    [ { id = "lane-b"; declared = true; runtime_ids = [ "rt-x"; "rt-b" ] } ]
  in
  Alcotest.(check (list string)) "a Keeper on the account's runtime" [ "direct" ]
    (Operator_accounts.keepers_of ~keepers ~lanes first);
  Alcotest.(check (list string)) "a Keeper on a lane that lists the runtime"
    [ "through-lane" ]
    (Operator_accounts.keepers_of ~keepers ~lanes second);
  (* The login email comes from the integration that configures the runtime. *)
  let inventory : Wire_runtime.setup_inventory =
    {
      default_runtime_id = None;
      integrations =
        [
          setup_integration ~id:"claude" ~configured_runtime_ids:[ "rt-a" ];
          setup_integration ~id:"codex" ~configured_runtime_ids:[ "rt-c" ];
        ];
      account_emails =
        [
          {
            integration_id = "claude";
            account = Wire_runtime.Account_read { email = "op@example.invalid"; plan = [ "max" ] };
          };
          {
            integration_id = "codex";
            account = Wire_runtime.Account_not_read { cause = "no login" };
          };
        ];
    }
  in
  Alcotest.(check int) "one login for the account's integration" 1
    (List.length (Operator_accounts.logins_of ~inventory first));
  Alcotest.(check int) "no login for an account no integration configures" 0
    (List.length (Operator_accounts.logins_of ~inventory second))

let person_model ?(efforts = Some []) ?(thinking_switch = false) model :
    Wire_account.person_model =
  { model; efforts; thinking_switch }

let offering ~integration_id models : Wire_account.person_integrations_snapshot =
  { integrations =
      [ { integration_id; display_name = "Provider"; connect = [ Connect_key ]; models
        ; calls = Calls_allowed } ] }

let test_operator_account_dropped_by_a_refresh () =
  (* #56813: a refresh that drops the operator account under the cursor makes
     the overlay highlight the first own account. [v] used to read the dropped
     operator cursor and refuse; it now verifies the highlighted account. *)
  let m_admin, _ =
    Update.step ~now:t0
      (Model.initial ~auth_session:Rbac.admin_session ())
      (Msg.Key_event (char_key "@"))
  in
  let own : Wire_account.provider_account =
    {
      provider_account_id = "own-a";
      integration_id = "claude";
      kind = Wire_account.Provider_login;
      blocked = None;
    }
  in
  let first = operator_account ~scope_id:"env:FIRST" ~runtime_ids:[ "rt-a" ] in
  let second = operator_account ~scope_id:"env:SECOND" ~runtime_ids:[ "rt-b" ] in
  let with_operators accounts (m : Model.t) =
    {
      m with
      runtime =
        Runtime_store.apply_usage_windows ~observed_at:t0
          { accounts } m.runtime;
    }
  in
  let m =
    with_operators [ first; second ]
      {
        m_admin with
        account =
          Account_store.apply_provider_accounts ~observed_at:t0
            { provider_accounts = [ own ]; runtimes = [] } m_admin.account
          |> Account_store.apply_integrations ~observed_at:t0
               (offering ~integration_id:"claude" [ person_model "model" ]);
      }
  in
  let press key m = fst (Update.step ~now:t0 m (Msg.Key_event key)) in
  let rows (m : Model.t) = Operator_accounts.visible_rows m in
  let selected (m : Model.t) = Account_store.selected_row ~rows:(rows m) m.account in
  let is_row expected m =
    Option.equal Account_store.equal_account_row (Some expected) (selected m)
  in
  let on_second = press (char_key "j") (press (char_key "j") m) in
  Alcotest.(check bool) "[j][j] reaches the second operator account" true
    (is_row (Account_store.Operator_account "env:SECOND") on_second);
  let dropped = with_operators [ first ] on_second in
  Alcotest.(check bool) "the overlay highlights the first own account" true
    (is_row (Account_store.Own_account "own-a") dropped);
  Alcotest.(check (option string)) "keys act on the highlighted own account"
    (Some "own-a")
    (Option.map
       (fun (acc : Wire_account.provider_account) -> acc.provider_account_id)
       (Account_store.selected_provider_account ~rows:(rows dropped) dropped.account));
  let verifying = press (char_key "v") dropped in
  Alcotest.(check bool) "[v] opens the verify form for the highlighted account" true
    (match verifying.inline_modal with
     | Some { Model.kind = Nav.Ma_provider_verify_form { provider_account_id; _ }; _ } ->
         String.equal provider_account_id "own-a"
     | Some _ | None -> false);
  (* The overlay draws the list once a refresh drops the open detail's
     account, so [Esc] closes the overlay instead of a hidden detail. *)
  let detail = press (key_of Keymap.Input.Enter) on_second in
  Alcotest.(check (option string)) "[Enter] opens the second account's detail"
    (Some "env:SECOND")
    (Account_store.operator_detail ~rows:(rows detail) detail.account);
  let detail_dropped = with_operators [ first ] detail in
  Alcotest.(check bool) "the dropped account's detail is not drawn" false
    (Operator_accounts.detail_open detail_dropped);
  Alcotest.(check (option string)) "no detail is open once its account is dropped" None
    (Account_store.operator_detail ~rows:(rows detail_dropped) detail_dropped.account);
  let escaped = press (key_of Keymap.Input.Escape) detail_dropped in
  Alcotest.(check bool) "[Esc] closes the overlay" false
    (Option.equal Nav.equal_overlay escaped.nav.overlay (Some Nav.Account))

(* The check asks for what the arrow keys chose, and only of what the model takes. *)
let test_a_check_asks_for_what_was_chosen () =
  let open Alcotest in
  let own : Wire_account.provider_account =
    { provider_account_id = "mine"; integration_id = "provider";
      kind = Provider_key Key_readable; blocked = None }
  in
  let press key m = Update.step ~now:t1 m (Msg.Key_event key) in
  let presses keys m = List.fold_left (fun m key -> fst (press key m)) m keys in
  let overlay models =
    let m = presses [ char_key "@" ] (Model.initial ~auth_session:Rbac.admin_session ()) in
    { m with account =
        Account_store.apply_provider_accounts ~observed_at:t0
          { provider_accounts = [ own ]; runtimes = [] } m.account
        |> Account_store.apply_integrations ~observed_at:t0
             (offering ~integration_id:"provider" models) }
  in
  let asked keys =
    let form =
      overlay
        [ person_model ~efforts:(Some [ "low"; "high" ]) "levels"
        ; person_model ~thinking_switch:true "switch"
        ; person_model "plain" ]
      |> presses (char_key "v" :: keys)
    in
    let _, cmds = press (key_of Keymap.Input.Enter) form in
    List.find_map (function
        | Cmd.Http_post { req = Cmd.Post_setup_account_verify { model; effort; thinking; _ }; _ } ->
            Some (model, effort, thinking)
        | _ -> None) cmds
  in
  let next = key_of Keymap.Input.Right and field = key_of Keymap.Input.Tab in
  let asks name keys expected = check bool name true (asked keys = expected) in
  asks "nothing chosen is left to the service" [] (Some ("levels", None, None));
  asks "an effort of the list" [ field; next; next ] (Some ("levels", Some "high", None));
  asks "the switch" [ next; field; next ] (Some ("switch", None, Some true));
  asks "another model drops the effort of the last one" [ field; next; field; next; next ]
    (Some ("plain", None, None));
  asks "typing changes nothing, as each value is chosen from a list"
    [ next; field; next; char_key "x"; field; char_key "x"; key_of Keymap.Input.Backspace ]
    (Some ("switch", None, Some true));
  check bool "no form where the service has no model" true
    (Option.is_none (presses [ char_key "v" ] (overlay [])).inline_modal);
  let why offer =
    match Account_check_form.to_choose offer with
    | Ok (_ : Wire_account.person_model list) -> fail "there is nothing to choose"
    | Error why -> Say.resolve Say.Lang_en why
  in
  let offer integration_id = Account_store.offer_of ~integration_id (overlay []).account in
  check int "a list not read, a service taken out and no model are told apart" 3
    (List.length
       (List.sort_uniq String.compare
          [ why (Account_store.offer_of ~integration_id:"provider" Account_store.empty)
          ; why (offer "taken-out"); why (offer "provider") ]))

let test_provider_verification_lifetime () =
  let open Alcotest in
  let own : Wire_account.provider_account =
    { provider_account_id = "mine"; integration_id = "provider";
      kind = Provider_key Key_readable; blocked = None }
  in
  let runtime : Wire_account.provider_runtime =
    { runtime_id = "mine.model"; provider_account_id = "mine"; model = "model";
      effort = None; thinking = None; unread = None }
  in
  let roster (m : Model.t) accounts = Msg.Reply_auth_provider_accounts
      (m.account.provider_accounts_generation, Ok { provider_accounts = accounts; runtimes = [runtime] }) in
  let reply (m : Model.t) reply =
    Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply }) in
  let base, _ = Update.step ~now:t0 (Model.initial ~auth_session:Rbac.admin_session ())
      (Msg.Key_event (char_key "@")) in
  let base, _ = reply base (roster base [own]) in
  let base, _ = reply base (Msg.Reply_auth_integrations
      (base.account.integrations_generation,
       Ok (offering ~integration_id:"provider" [ person_model "model" ]))) in
  let submit (m : Model.t) =
    let form, _ = Update.step ~now:t1 m (Msg.Key_event (char_key "v")) in
    let sent, cmds = Update.step ~now:t1 form (Msg.Key_event (key_of Keymap.Input.Enter)) in
    match List.find_map (function
        | Cmd.Http_post { req = (Cmd.Post_setup_account_verify request as req); _ } ->
            Some (request, Cmd.post_request_body req)
        | _ -> None) cmds with
    | None -> fail "no verification request"
    | Some (request, body) ->
        check bool "local generation stays off the wire" true
          (body = Wire_account.encode_account_verify ~provider_account_id:"mine" ~model:"model"
             ~effort:None ~thinking:None);
        request, sent
  in
  let answer record =
    let json = Yojson.Safe.from_string (Printf.sprintf {|
      {"verification":{"schema":"masc.runtime_verification.v1","runtime_id":"mine.model",
       "model":"model","observed_model":"served","status":"verified",
       "checks":{"response":true,"tool_called":true,"tool_roundtrip":true},"failure":null},
       "runtime":{"runtime_id":"mine.model","record":%S}}
    |} record) in
    match Wire_account.decode_account_verify_response json with
    | Ok answer -> answer
    | Error detail -> fail detail
  in
  let success request = Msg.Reply_setup_account_verify { request; result = Ok (answer "existing") } in
  let made request = Msg.Reply_setup_account_verify { request; result = Ok (answer "made") } in
  let denied = Msg.Http_error { status = 403; body = "denied"; api_error = None } in
  let rotation provider_account_id = Msg.Reply_ma_setup_account_key_replace
      { provider_account_id; result = Ok { provider_account_id; old_keys_removed = false } } in
  let removal = Msg.Reply_ma_setup_account_key_remove
      { provider_account_id = "mine"; result = Ok { provider_account_id = "mine" } } in
  let has_result (m : Model.t) =
    Option.is_some (Account_store.last_verification m.account) in
  let ignored (before : Model.t) result =
    let after, commands = reply before result in
    check bool "obsolete receipt cannot replace displayed data" true
      (Account_store.last_verification after.account = Account_store.last_verification before.account
       && after.account.own_provider_forbidden = before.account.own_provider_forbidden
       && after.toast == before.toast && after.incidents == before.incidents && commands = [])
  in
  let first, pending = submit base in
  let checked, _ = reply pending (success first) in
  check bool "current receipt kept" true (has_result checked);
  ignored checked (success first);
  let other, _ = reply checked (rotation "someone-else") in
  check bool "another account keeps this receipt" true (has_result other);
  let unchanged, _ = reply other (roster other [own]) in
  check bool "same account in the list" true (has_result unchanged);
  List.iter (fun change ->
      let cleared, _ = reply checked (change checked) in
      check bool "account no longer the same" false (has_result cleared);
      let invalidated, _ = reply pending (change pending) in
      ignored invalidated (made first))
    [ (fun _ -> rotation "mine"); (fun _ -> removal);
      (fun m -> Msg.Reply_auth_provider_accounts (m.account.provider_accounts_generation, Error denied));
      (fun m -> roster m []); (fun m -> roster m [{own with integration_id = "other"}]);
      (fun m -> roster m [{own with blocked = Some Replacement_start_given_up}]);
      (fun m -> roster m [{own with kind = Provider_key Key_missing}]) ];
  let later, current = submit pending in
  let busy = Msg.Http_error { status = 409; body = "account_call_running"; api_error = None } in
  let collision = Msg.Reply_setup_account_verify { request = later; result = Error busy } in
  let refresh_only (m : Model.t) =
    let after, commands = reply m (made first) in
    check bool "the older call created a Runtime, keep the latest notice" true
      (after.toast == m.toast && not (has_result after)
       && has_get_req (function Cmd.Get_auth_provider_accounts _ -> true | _ -> false) commands
       && has_get_req (function Cmd.Get_runtime_resolved -> true | _ -> false) commands);
    ignored after (made first);
    after
  in
  ignore (refresh_only (fst (reply current collision)));
  let updating = refresh_only current in
  let forbidden, _ = reply updating
      (Msg.Reply_setup_account_verify { request = later; result = Error denied }) in
  let delayed, _ = reply forbidden (roster updating [own]) in
  let delayed, _ = reply delayed
      (Msg.Reply_auth_integrations
         (updating.account.integrations_generation, Ok { integrations = [] })) in
  check bool "reads started before the 403 cannot restore a roster or erase the refusal" true
    (Option.is_some delayed.account.own_provider_forbidden && Account_store.accounts_list delayed.account = []);
  let fresh, _ = reply checked (roster checked [own]) in
  let stale, _ = reply fresh (roster pending []) in
  check bool "a pre-verification roster cannot remove a newer receipt" true
    (has_result stale && Account_store.accounts_list stale.account = [own]);
  let conflicted, _ = reply updating collision in
  check bool "the collision creates no receipt" false (has_result conflicted);
  let rotating = { pending with account =
      Account_store.dismiss_verification ~provider_account_id:"mine" pending.account } in
  ignore (refresh_only (fst (reply rotating (Msg.Reply_ma_setup_account_key_replace
      { provider_account_id = "mine"; result = Error busy }))));
  ignored current (success first);
  let settled, _ = reply current (success later) in
  check bool "only the current request settles" true (has_result settled);
  ignored settled (Msg.Reply_setup_account_verify { request = first; result = Error denied });
  let again, pending = submit settled in
  let refused, _ = reply pending
      (Msg.Reply_setup_account_verify { request = again; result = Error denied }) in
  check bool "a refused verification drops own-provider data" true
    (Option.is_some refused.account.own_provider_forbidden && not (has_result refused));
  ignored refused (success again)
;;

let test_operator_account_key_in_account_overlay () =
  let enter = key_of Keymap.Input.Enter in
  let form_open (m : Model.t) =
    Option.equal Nav.equal_overlay m.nav.overlay
      (Some (Nav.Inline_action Nav.Setup_account_key_form))
  in
  let overlay_open (m : Model.t) =
    Option.equal Nav.equal_overlay m.nav.overlay (Some Nav.Account)
  in
  let field (m : Model.t) key =
    Option.map (fun modal -> Model.modal_field_value ~key modal) m.inline_modal
  in
  let m_admin, _ =
    Update.step ~now:t0
      (Model.initial ~auth_session:Rbac.admin_session ())
      (Msg.Key_event (char_key "@"))
  in
  let keyed = operator_account ~scope_id:"env:FIRST" ~runtime_ids:[ "rt-a" ] in
  let login =
    {
      (operator_account ~scope_id:"client:claude" ~runtime_ids:[ "rt-c" ]) with
      credential_source =
        Wire_runtime.Source_official_client_home
          { client = "claude"; home = "/operator/claude" };
      credential_state = Some Wire_runtime.Credential_client_managed;
    }
  in
  let m =
    {
      m_admin with
      runtime =
        Runtime_store.apply_usage_windows ~observed_at:t0
          { accounts = [ keyed; login ] }
          m_admin.runtime;
    }
  in
  let m, _ =
    Update.step ~now:t0 m
      (Msg.Http_reply
         {
           epoch = m.epoch;
           reply =
             Msg.Reply_runtime_config_raw
               (Ok
                  {
                    Wire_runtime.source_revision = "rev-operator-1";
                    source_text = None;
                    assignments = [];
                  });
         })
  in
  let pending, _ = Update.step ~now:t0 m (Msg.Key_event (char_key "u")) in
  Alcotest.(check bool) "wait for the inventory before offering key replacement" false
    (form_open pending);
  let key_row =
    { (setup_integration ~id:"kimi" ~configured_runtime_ids:[ "rt-a" ]) with
      host_login = UNAVAILABLE; api_key_writable = true }
  in
  let inventory : Wire_runtime.setup_inventory =
    { default_runtime_id = None; integrations = [key_row]; account_emails = [] } in
  let m = { m with runtime =
      Runtime_store.apply_setup_inventory ~observed_at:t0 inventory m.runtime } in
  (* [u] on a keyed account opens the admin key form for its provider. *)
  let m_form, form_cmds = Update.step ~now:t0 m (Msg.Key_event (char_key "u")) in
  Alcotest.(check bool) "[u] on an operator account opens the setup key form" true
    (form_open m_form);
  Alcotest.(check (option string)) "the form names the account's provider"
    (Some "kimi") (field m_form "setup_key_integration");
  Alcotest.(check bool) "the form returns to the account overlay" true
    (Option.equal Nav.equal_overlay m_form.nav.return_overlay (Some Nav.Account));
  Alcotest.(check bool) "opening the form sends no key" false
    (has_cmd
       (function Cmd.Http_post { req = Cmd.Post_setup_account_key _; _ } -> true | _ -> false)
       form_cmds);
  let m_filled =
    match m_form.inline_modal with
    | None -> Alcotest.fail "setup key form missing"
    | Some modal ->
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              if String.equal f.key "setup_key_secret" then
                { f with value = "test-operator-key" }
              else f)
            modal.fields
        in
        { m_form with inline_modal = Some { modal with fields } }
  in
  let m_filled, _ =
    Update.step ~now:t0 m_filled
      (Msg.Http_reply
         { epoch = m_filled.epoch;
           reply = Msg.Reply_runtime_config_raw
               (Ok { Wire_runtime.source_revision = "rev-operator-2";
                     source_text = None; assignments = [] }) })
  in
  let m_sent, sent_cmds = Update.step ~now:t0 m_filled (Msg.Key_event enter) in
  Alcotest.(check bool) "submitting retains the selected account when the revision refreshes"
    true
    (has_cmd
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_setup_account_key
                   {
                     integration_id = "kimi";
                     key = "test-operator-key";
                     source_revision = "rev-operator-2";
                     expected_scope_id = Some "env:FIRST";
                   };
               _;
             } ->
             true
         | _ -> false)
       sent_cmds);
  let posted_body =
    Cmd.flatten sent_cmds
    |> List.find_map (function
         | Cmd.Http_post { req = (Cmd.Post_setup_account_key _ as req); _ } ->
           Some (Cmd.post_request_body req)
         | _ -> None)
  in
  Alcotest.(check (option string)) "wire carries the selected scope"
    (Some "env:FIRST")
    (Option.map
       (fun body ->
          Yojson.Safe.Util.member "expected_scope_id" body |> Yojson.Safe.Util.to_string)
       posted_body);
  Alcotest.(check bool) "submitting returns to the account overlay" true
    (overlay_open m_sent);
  (* A saved key rereads the operator accounts. *)
  let _, saved_cmds =
    Update.step ~now:t0 m_sent
      (Msg.Http_reply
         {
           epoch = m_sent.epoch;
           reply =
             Msg.Reply_setup_account_key
               { integration_id = "kimi"; result = Ok () };
         })
  in
  Alcotest.(check bool) "a saved key rereads the operator accounts" true
    (has_get_req (function Cmd.Get_runtime_accounts -> true | _ -> false) saved_cmds);
  (* A login account has no key to put. *)
  let m_login, _ = Update.step ~now:t0 m (Msg.Key_event (char_key "j")) in
  let m_login_u, login_cmds =
    Update.step ~now:t0 m_login (Msg.Key_event (char_key "u"))
  in
  Alcotest.(check bool) "[u] on a login account opens no form" true
    (overlay_open m_login_u && Option.is_none m_login_u.inline_modal);
  Alcotest.(check bool) "[u] on a login account sends no key" false
    (has_cmd
       (function Cmd.Http_post { req = Cmd.Post_setup_account_key _; _ } -> true | _ -> false)
       login_cmds);
  (* A worker has no operator row, so [u] stays on its own accounts. *)
  let m_worker, _ =
    Update.step ~now:t0
      (Model.initial ~auth_session:Rbac.worker_session ())
      (Msg.Key_event (char_key "@"))
  in
  let m_worker_u, _ =
    Update.step ~now:t0 m_worker (Msg.Key_event (char_key "u"))
  in
  Alcotest.(check bool) "a worker's [u] opens no setup key form" false
    (form_open m_worker_u)

let test_operator_account_login_in_account_overlay () =
  let operator = Wire_runtime.Setup_login_operator in
  let m_admin, _ =
    Update.step ~now:t0
      (Model.initial ~auth_session:Rbac.admin_session ())
      (Msg.Key_event (char_key "@"))
  in
  let login =
    {
      (operator_account ~scope_id:"client:claude" ~runtime_ids:[ "rt-c" ]) with
      credential_source =
        Wire_runtime.Source_official_client_home
          { client = "claude"; home = "/operator/claude" };
      credential_state = Some Wire_runtime.Credential_client_managed;
    }
  in
  let keyed = operator_account ~scope_id:"env:FIRST" ~runtime_ids:[ "rt-a" ] in
  let inventory : Wire_runtime.setup_inventory =
    {
      default_runtime_id = None;
      integrations =
        [
          setup_integration ~id:"codex" ~configured_runtime_ids:[ "rt-x" ];
          setup_integration ~id:"claude" ~configured_runtime_ids:[ "rt-c" ];
        ];
      account_emails = [];
    }
  in
  let m =
    {
      m_admin with
      runtime =
        m_admin.runtime
        |> Runtime_store.apply_usage_windows ~observed_at:t0
             { accounts = [ login; keyed ] }
        |> Runtime_store.apply_setup_inventory ~observed_at:t0 inventory;
    }
  in
  let is_operator = Wire_runtime.equal_setup_login_owner operator in
  (* [o] on a login account starts the operator's login for the integration
     that configures its runtime, through the admin host route. *)
  let started model =
    let _, commands = Update.step ~now:t0 model (Msg.Key_event (char_key "o")) in
    List.filter_map
      (function
        | Cmd.Http_post { req = (Cmd.Post_setup_login_start { owner; integration_id; _ } as req); _ }
          when is_operator owner ->
            Some (integration_id, Cmd.post_request_path req)
        | _ -> None)
      (Cmd.flatten commands)
  in
  Alcotest.(check (list (pair string string)))
    "[o] starts the operator login for the configuring integration"
    [ ("claude", "/api/v1/setup/host-accounts/login?auth_hints=1") ]
    (started m);
  let from_file =
    { login with credential_source = Wire_runtime.Source_file "/fixture/cli/credential";
                 providers = [ { id = "claude"; display_name = "client" } ] }
  in
  let file_model =
    let runtime = Runtime_store.apply_usage_windows ~observed_at:t0
        { accounts = [ from_file; keyed ] } m.runtime in
    { m with runtime }
  in
  Alcotest.(check (list (pair string string)))
    "an explicit host file still signs in through the official client"
    [ ("claude", "/api/v1/setup/host-accounts/login?auth_hints=1") ] (started file_model);
  let sent, commands = Update.step ~now:t0 file_model (Msg.Key_event (char_key "o")) in
  let scopes = Cmd.flatten commands |> List.filter_map (function
    | Cmd.Http_post {req = (Cmd.Post_setup_login_start _ as req); _} ->
        let open Yojson.Safe.Util in
        Cmd.post_request_body req |> member "expected_scope_id" |> to_string_option
    | _ -> None)
  in
  Alcotest.(check (list string)) "the request carries the selected account scope"
    [ from_file.scope_id ] scopes;
  let _, refresh = Update.step ~now:t0 sent (Msg.Http_reply {
    epoch = sent.epoch;
    reply = Msg.Reply_setup_login_receipt {
      owner = operator; origin = Msg.Login_stream { attempt = sent.runtime.setup_login_attempt };
      result = Error (Msg.Http_error { status = 409; body = "changed"; api_error = None })
    } })
  in
  Alcotest.(check bool) "a conflicting selection refreshes both reads without starting a login" true
    (has_get_req (function Cmd.Get_runtime_accounts -> true | _ -> false) refresh
     && has_get_req (function Cmd.Get_setup_inventory -> true | _ -> false) refresh
     && not (has_cmd (function Cmd.Http_post _ -> true | _ -> false) refresh));
  let key_modal model =
    let after, _ = Update.step ~now:t0 model (Msg.Key_event (char_key "u")) in
    Option.is_some after.inline_modal
  in
  Alcotest.(check bool) "the client file cannot take an API key" false (key_modal file_model);
  List.iter (fun host_login ->
    let integrations = List.map (fun (row : Wire_runtime.setup_integration) ->
        { row with host_login }) inventory.integrations in
    let runtime = Runtime_store.apply_setup_inventory ~observed_at:t0
        { inventory with integrations } m.runtime in
    Alcotest.(check (list (pair string string)))
      "an unrelated store or new-account action cannot reauthenticate this account"
      [] (started { m with runtime });
    let runtime = Runtime_store.apply_setup_inventory ~observed_at:t0
        { inventory with integrations } file_model.runtime in
    let private_file = { file_model with runtime } in
    Alcotest.(check bool) "a private client file has neither action" true
      (started private_file = [] && not (key_modal private_file)))
    [ Setup_inventory_graphql_t.UNAVAILABLE; ADD_ACCOUNT ];
  (* The receipt keeps its owner, so the poll and the cancel use its route. *)
  let receipt status : Wire_runtime.setup_login_receipt =
    {
      login_id = "op-1";
      integration_id = "claude";
      status;
      account = None;
      account_ref = None;
      authentication = None;
    }
  in
  let m_running, _ =
    Update.step ~now:t0 m
      (Msg.Http_reply
         {
           epoch = m.epoch;
           reply =
             Msg.Reply_setup_login_receipt
               {
                 owner = operator;
                 origin = Msg.Login_stream { attempt = m.runtime.setup_login_attempt };
                 result = Ok (receipt "running");
               };
         })
  in
  Alcotest.(check bool) "the live login is the operator's" true
    (match Runtime_store.active_setup_login m_running.runtime with
    | Some (owner, "op-1") -> is_operator owner
    | Some _ | None -> false);
  let _, poll_cmds =
    Update.step ~now:t0 m_running (Msg.Key_event (char_key "L"))
  in
  Alcotest.(check (list string)) "[L] polls the operator login's route"
    [ "/api/v1/setup/host-accounts/login/op-1" ]
    (List.filter_map
       (function
         | Cmd.Http_get { req = (Cmd.Get_setup_login_status { owner; _ } as req); _ }
           when is_operator owner ->
             Some (Cmd.get_request_path req)
         | _ -> None)
       (Cmd.flatten poll_cmds));
  let _, cancel_cmds =
    Update.step ~now:t0 m_running (Msg.Key_event (char_key "x"))
  in
  Alcotest.(check (list string)) "[x] cancels on the operator login's route"
    [ "/api/v1/setup/host-accounts/login/op-1/cancel" ]
    (List.filter_map
       (function
         | Cmd.Http_post { req = (Cmd.Post_setup_login_cancel { owner; _ } as req); _ }
           when is_operator owner ->
             Some (Cmd.post_request_path req)
         | _ -> None)
       (Cmd.flatten cancel_cmds));
  let cancel_reply (m : Model.t) owner result =
    Update.step ~now:t0 m
      (Msg.Http_reply
         { epoch = m.epoch;
           reply = Msg.Reply_setup_login_cancel { owner; login_id = "op-1"; result } })
  in
  let refused =
    Error (Msg.Http_error { status = 403; body = "cancel refused"; api_error = None })
  in
  let after_operator_refusal, _ = cancel_reply m_running operator refused in
  Alcotest.(check (option string)) "operator cancel leaves personal provider access intact"
    None after_operator_refusal.account.own_provider_forbidden;
  let after_person_refusal, _ =
    cancel_reply m_running Wire_runtime.Setup_login_person refused
  in
  Alcotest.(check bool) "a personal cancellation refusal can still mark personal access"
    true (Option.is_some after_person_refusal.account.own_provider_forbidden);
  let _, acknowledged = cancel_reply m_running operator (Ok ()) in
  Alcotest.(check bool) "operator cancellation polls the same owner"
    true
    (has_get_req
       (function
         | Cmd.Get_setup_login_status { owner; login_id = "op-1" } -> is_operator owner
         | _ -> false)
       acknowledged);
  let input, _ =
    Update_nav.open_inline_modal m_running (Nav.Setup_login_input_form { login_id = "op-1" })
  in
  let runtime =
    input.runtime
    |> Runtime_store.apply_setup_login_output
         ~text:"operator output" ~auth_url:(Some "https://fixture.invalid/login")
         ~device_code:(Some "fixture-code")
    |> Runtime_store.mark_setup_login_input_ready true
  in
  let downgraded =
    Update_http.purge_disallowed_state ~session:Rbac.worker_session { input with runtime }
  in
  Alcotest.(check bool) "downgrade clears the operator receipt, hints, output and form" true
    (Option.is_none downgraded.runtime.setup_login
     && Option.is_none downgraded.runtime.setup_login_auth_url
     && Option.is_none downgraded.runtime.setup_login_device_code
     && not downgraded.runtime.setup_login_input_ready
     && downgraded.runtime.setup_login_output_lines = []
     && Option.is_none downgraded.inline_modal);
  let personal_runtime =
    Runtime_store.apply_setup_login_receipt
      ~owner:Wire_runtime.Setup_login_person (receipt "running") m.runtime
    |> Runtime_store.mark_setup_login_input_ready true
  in
  let personal = { input with runtime = personal_runtime } in
  let personal_worker =
    Update_http.purge_disallowed_state ~session:Rbac.worker_session personal
  in
  Alcotest.(check bool) "the worker still has the personal login and input form" true
    (Option.is_some personal_worker.runtime.setup_login
     && personal_worker.runtime.setup_login_input_ready
     && Option.is_some personal_worker.inline_modal);
  let after_stale, stale_cmds = cancel_reply personal operator (Ok ()) in
  Alcotest.(check bool) "a stale operator cancel does not settle a personal login" true
    (after_stale.runtime.setup_login_input_ready
     && Option.is_some after_stale.inline_modal
     && Cmd.flatten stale_cmds = []);
  (* A finished operator login rereads the operator accounts. *)
  let _, done_cmds =
    Update.step ~now:t0 m_running
      (Msg.Http_reply
         {
           epoch = m_running.epoch;
           reply =
             Msg.Reply_setup_login_receipt
               {
                 owner = operator;
                 origin = Msg.Login_status { login_id = "op-1" };
                 result = Ok (receipt "complete");
               };
         })
  in
  Alcotest.(check bool) "a finished operator login rereads the accounts" true
    (has_get_req (function Cmd.Get_runtime_accounts -> true | _ -> false) done_cmds);
  (* An API key account has no login. *)
  let m_keyed, _ = Update.step ~now:t0 m (Msg.Key_event (char_key "j")) in
  let _, keyed_cmds = Update.step ~now:t0 m_keyed (Msg.Key_event (char_key "o")) in
  Alcotest.(check bool) "[o] on a key account starts no login" false
    (has_cmd
       (function Cmd.Http_post { req = Cmd.Post_setup_login_start _; _ } -> true | _ -> false)
       keyed_cmds);
  (* Only an admin may start the operator's login. *)
  let operator_start =
    Cmd.Post_setup_login_start
      {
        owner = operator;
        attempt = 1;
        integration_id = "claude";
        expected_scope_id = Some login.scope_id;
        terminal_size = None;
      }
  in
  Alcotest.(check bool) "a worker may not start an operator login" false
    (Rbac_policy.can_post Rbac.worker_session operator_start);
  Alcotest.(check bool) "an admin may start an operator login" true
    (Rbac_policy.can_post Rbac.admin_session operator_start)

let test_setup_login_reply_for_a_left_login_is_ignored () =
  (* #56871: a login can change within one epoch. A status reply or a stream
     message for a login the user has since left used to replace the login
     now shown. *)
  let operator = Wire_runtime.Setup_login_operator in
  let person = Wire_runtime.Setup_login_person in
  let receipt ~login_id status : Wire_runtime.setup_login_receipt =
    {
      login_id;
      integration_id = "claude";
      status;
      account = None;
      account_ref = None;
      authentication = None;
    }
  in
  let reply (m : Model.t) owner origin result =
    fst
      (Update.step ~now:t0 m
         (Msg.Http_reply
            { epoch = m.epoch; reply = Msg.Reply_setup_login_receipt { owner; origin; result } }))
  in
  let start (m : Model.t) =
    let attempt, runtime = Runtime_store.begin_setup_login m.runtime in
    (attempt, { m with runtime })
  in
  let is_current owner login_id (m : Model.t) =
    match Runtime_store.active_setup_login m.runtime with
    | Some (o, id) -> Wire_runtime.equal_setup_login_owner o owner && String.equal id login_id
    | None -> false
  in
  (* A reply that is ignored leaves the login state, the toast and the
     incidents as they were. *)
  let untouched ~(before : Model.t) (after : Model.t) =
    after.runtime == before.runtime && after.toast == before.toast
    && after.incidents == before.incidents
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let operator_attempt, m0 = start m0 in
  let m1 =
    reply m0 operator (Msg.Login_stream { attempt = operator_attempt })
      (Ok (receipt ~login_id:"op-1" "running"))
  in
  Alcotest.(check bool) "the operator's stream installs its login" true
    (is_current operator "op-1" m1);
  let person_attempt, m1 = start m1 in
  let m2 =
    reply m1 person (Msg.Login_stream { attempt = person_attempt })
      (Ok (receipt ~login_id:"pa-1" "running"))
  in
  Alcotest.(check bool) "the person's later start replaces it" true (is_current person "pa-1" m2);
  let late_poll =
    reply m2 operator (Msg.Login_status { login_id = "op-1" })
      (Ok (receipt ~login_id:"op-1" "running"))
  in
  Alcotest.(check bool) "an old owner's status reply after the new receipt changes nothing" true
    (untouched ~before:m2 late_poll);
  let late_stream =
    reply m2 operator (Msg.Login_stream { attempt = operator_attempt })
      (Ok (receipt ~login_id:"op-1" "complete"))
  in
  Alcotest.(check bool) "the earlier start's stream receipt changes nothing" true
    (untouched ~before:m2 late_stream);
  let late_error =
    reply m2 operator (Msg.Login_stream { attempt = operator_attempt })
      (Error (Msg.Decode_error "fixture stream closed"))
  in
  Alcotest.(check bool) "the earlier start's stream error changes nothing" true
    (untouched ~before:m2 late_error);
  let late_output, _ =
    Update.step ~now:t0 m2
      (Msg.Setup_login_output
         {
           epoch = m2.epoch;
           attempt = operator_attempt;
           text = "operator output";
           auth_url = Some "https://fixture.invalid/operator";
           device_code = Some "fixture-code";
         })
  in
  Alcotest.(check bool) "the earlier start's output is not shown" true (untouched ~before:m2 late_output);
  let late_ready, _ =
    Update.step ~now:t0 m2
      (Msg.Setup_login_input_ready
         { epoch = m2.epoch; attempt = operator_attempt; login_id = Some "op-1" })
  in
  Alcotest.(check bool) "the earlier start's input ack is not taken" true (untouched ~before:m2 late_ready);
  let late_break, _ =
    Update.step ~now:t0 m2
      (Msg.Http_reply
         {
           epoch = m2.epoch;
           reply =
             Msg.Reply_setup_login_interrupted
               {
                 attempt = operator_attempt;
                 login_id = "op-1";
                 error = Msg.Transport Health.Stream_eof;
               };
         })
  in
  Alcotest.(check bool) "the earlier start's interruption changes nothing" true (untouched ~before:m2 late_break);
  let own_poll =
    reply m2 person (Msg.Login_status { login_id = "pa-1" })
      (Ok (receipt ~login_id:"pa-1" "complete"))
  in
  Alcotest.(check (option string)) "the current login's status reply applies" (Some "complete")
    (Option.map
       (fun (r : Wire_runtime.setup_login_receipt) -> r.status)
       (Runtime_store.setup_login_receipt own_poll.runtime));
  (* The reverse order: the operator signs in again after the person. *)
  let operator_again, m2 = start m2 in
  let m3 =
    reply m2 operator (Msg.Login_stream { attempt = operator_again })
      (Ok (receipt ~login_id:"op-2" "running"))
  in
  let late_person_poll =
    reply m3 person (Msg.Login_status { login_id = "pa-1" })
      (Ok (receipt ~login_id:"pa-1" "running"))
  in
  Alcotest.(check bool) "a person's status reply after the operator's new receipt changes nothing"
    true
    (untouched ~before:m3 late_person_poll && is_current operator "op-2" m3)

let test_operator_account_removal_in_account_overlay () =
  let esc = key_of Keymap.Input.Escape in
  let d = Msg.Key_event (char_key "d") in
  let scope_id = "client:claude-2" in
  let m_admin, _ =
    Update.step ~now:t0
      (Model.initial ~auth_session:Rbac.admin_session ())
      (Msg.Key_event (char_key "@"))
  in
  let login =
    {
      (operator_account ~scope_id ~runtime_ids:[ "rt-c2" ]) with
      credential_source =
        Wire_runtime.Source_official_client_home
          { client = "claude"; home = "/operator/claude-2" };
      credential_state = Some Wire_runtime.Credential_client_managed;
      providers = [ { id = "claude-2"; display_name = "Claude 2" } ];
    }
  in
  let keyed = operator_account ~scope_id:"env:FIRST" ~runtime_ids:[ "rt-a" ] in
  let m =
    {
      m_admin with
      runtime =
        Runtime_store.apply_usage_windows ~observed_at:t0
          { accounts = [ login; keyed ] }
          m_admin.runtime;
    }
  in
  let posts cmds =
    List.filter_map
      (function
        | Cmd.Http_post { req; _ } ->
            Some (Cmd.post_request_path req, Yojson.Safe.to_string (Cmd.post_request_body req))
        | _ -> None)
      (Cmd.flatten cmds)
  in
  let phase (m : Model.t) =
    match m.account.operator_removal with
    | None -> "none"
    | Some { removal_phase = Account_store.Removal_reading; _ } -> "reading"
    | Some { removal_phase = Account_store.Removal_read _; _ } -> "read"
    | Some { removal_phase = Account_store.Removal_removing _; _ } -> "removing"
  in
  let reply (m : Model.t) reply = Update.step ~now:t0 m (Msg.Http_reply { epoch = m.epoch; reply }) in
  let preview removal_state : Wire_runtime.account_removal_preview =
    { removal_integration_id = "claude-2"; removal_revision = "rev-1"; removal_state }
  in
  let removable =
    Wire_runtime.Removal_removable
      {
        changes =
          [
            Wire_runtime.Removal_table "providers.claude-2";
            Wire_runtime.Removal_assignment { keeper = "nick"; runtime = "rt-c2" };
          ];
        login_store = Some "/operator/claude-2";
      }
  in
  (* [d] on the sign-in's row opens its detail and asks what removing it
     changes. *)
  let m_reading, reading_cmds = Update.step ~now:t0 m d in
  let request_id = m_reading.account.operator_removal_sequence in
  Alcotest.(check (list (pair string string))) "[d] reads the removal preview"
    [ ("/api/v1/setup/accounts/removal", {|{"integration_id":"claude-2"}|}) ]
    (posts reading_cmds);
  Alcotest.(check bool) "[d] opens the account's detail" true
    (Operator_accounts.detail_open m_reading);
  Alcotest.(check string) "the preview is asked for" "reading" (phase m_reading);
  (* Esc closes the preview first and keeps the detail. *)
  let m_esc, _ = Update.step ~now:t0 m_reading (Msg.Key_event esc) in
  Alcotest.(check string) "Esc drops the preview" "none" (phase m_esc);
  Alcotest.(check bool) "Esc keeps the detail" true (Operator_accounts.detail_open m_esc);
  let m_late, _ =
    reply m_esc
      (Msg.Reply_setup_account_removal_preview { request_id; scope_id; result = Ok (preview removable) })
  in
  Alcotest.(check string) "a preview nobody waits for is dropped" "none" (phase m_late);
  let m_reopened, _ = Update.step ~now:t0 m_esc d in
  let reopened_id = m_reopened.account.operator_removal_sequence in
  Alcotest.(check bool) "reopening the same account assigns a new occurrence" true
    (reopened_id > request_id);
  let old_success = Msg.Reply_setup_account_removal_preview
      { request_id; scope_id; result = Ok (preview removable) }
  in
  let old_error = Msg.Reply_setup_account_removal_preview
      { request_id; scope_id;
        result = Error (Msg.Http_error { status = 409; body = "old"; api_error = None }) }
  in
  let m_after_old_success, _ = reply m_reopened old_success in
  let m_after_old_error, stale_error_cmds = reply m_after_old_success old_error in
  Alcotest.(check string) "both stale replies leave the reopened preview pending"
    "reading" (phase m_after_old_error);
  Alcotest.(check int) "stale preview errors schedule no work" 0 (List.length stale_error_cmds);
  let fresh_preview = { (preview removable) with removal_revision = "rev-2" } in
  let m_fresh, _ =
    reply m_after_old_error
      (Msg.Reply_setup_account_removal_preview
         { request_id = reopened_id; scope_id; result = Ok fresh_preview })
  in
  let _, fresh_remove_cmds = Update.step ~now:t0 m_fresh d in
  Alcotest.(check (list (pair string string))) "the reopened flow submits only its own revision"
    [ ("/api/v1/setup/accounts/remove", {|{"integration_id":"claude-2","revision":"rev-2"}|}) ]
    (posts fresh_remove_cmds);
  (* The preview answers; [d] again removes it at the preview's revision. *)
  let m_read, _ =
    reply m_reading
      (Msg.Reply_setup_account_removal_preview { request_id; scope_id; result = Ok (preview removable) })
  in
  Alcotest.(check string) "the preview is shown" "read" (phase m_read);
  let m_removing, remove_cmds = Update.step ~now:t0 m_read d in
  Alcotest.(check (list (pair string string))) "[d] again removes at the preview's revision"
    [ ("/api/v1/setup/accounts/remove", {|{"integration_id":"claude-2","revision":"rev-1"}|}) ]
    (posts remove_cmds);
  Alcotest.(check string) "the removal is sent" "removing" (phase m_removing);
  let _, again_cmds = Update.step ~now:t0 m_removing d in
  Alcotest.(check (list (pair string string))) "[d] while removing sends nothing" []
    (posts again_cmds);
  let m_esc_removing, _ = Update.step ~now:t0 m_removing (Msg.Key_event esc) in
  Alcotest.(check string) "Esc keeps an already-sent removal pending"
    "removing" (phase m_esc_removing);
  let _, send_after_esc = Update.step ~now:t0 m_esc_removing d in
  Alcotest.(check (list (pair string string))) "no duplicate submission after Esc"
    [] (posts send_after_esc);
  (* A removal that succeeds closes the detail and rereads the accounts. *)
  let m_removed, removed_cmds =
    reply m_removing (Msg.Reply_setup_account_remove { request_id; scope_id; result = Ok () })
  in
  Alcotest.(check string) "the removal is over" "none" (phase m_removed);
  Alcotest.(check bool) "the removed account's detail closes" false
    (Operator_accounts.detail_open m_removed);
  Alcotest.(check bool) "the accounts are read again" true
    (has_get_req (function Cmd.Get_runtime_accounts -> true | _ -> false) removed_cmds);
  (* A refused removal, say a file changed since the preview, keeps the
     detail; [d] reads a fresh preview. *)
  let m_failed, _ =
    reply m_removing
      (Msg.Reply_setup_account_remove
         {
           request_id;
           scope_id;
           result = Error (Msg.Http_error { status = 409; body = "changed"; api_error = None });
         })
  in
  Alcotest.(check string) "a refused removal drops the preview" "none" (phase m_failed);
  Alcotest.(check bool) "a refused removal keeps the detail" true
    (Operator_accounts.detail_open m_failed);
  (* The server can refuse in the preview: [d] then sends nothing. *)
  let m_refused, _ =
    reply m_reading
      (Msg.Reply_setup_account_removal_preview
         {
           request_id;
           scope_id;
           result = Ok (preview (Wire_runtime.Removal_refused "runtime.default is rt-c2"));
         })
  in
  let _, refused_cmds = Update.step ~now:t0 m_refused d in
  Alcotest.(check (list (pair string string))) "[d] on a refused preview sends nothing" []
    (posts refused_cmds);
  (* An API key account is not removed through that route. *)
  let m_keyed, _ = Update.step ~now:t0 m (Msg.Key_event (char_key "j")) in
  let _, keyed_cmds = Update.step ~now:t0 m_keyed d in
  Alcotest.(check (list (pair string string))) "[d] on a key account sends nothing" []
    (posts keyed_cmds);
  (* Only an admin may read or commit the removal, as on the server. *)
  let preview_req =
    Cmd.Post_setup_account_removal_preview { request_id; scope_id; integration_id = "claude-2" }
  in
  Alcotest.(check bool) "a worker may not read the removal" false
    (Rbac_policy.can_post Rbac.worker_session preview_req);
  Alcotest.(check bool) "an admin may read the removal" true
    (Rbac_policy.can_post Rbac.admin_session preview_req)

let test_slash_addon_status_rbac () =
  let parsed =
    Slash.Addon
      (Slash.Addon_status { instance_id = "inst-1"; request_id = "req-9" })
  in
  let req =
    Cmd.Get_lane_addon_action_status
      { instance_id = "inst-1"; request_id = "req-9" }
  in
  check_verdict "worker_session allowed /addon status" Rbac.Allowed
    (Rbac_policy.decide_slash_parsed Rbac.worker_session parsed);
  check_verdict "service_worker allowed /addon status" Rbac.Allowed
    (Rbac_policy.decide_slash_parsed Rbac.service_worker parsed);
  check_verdict "player_session denied /addon status"
    (Rbac.Denied Rbac.Requires_worker_or_admin)
    (Rbac_policy.decide_slash_parsed Rbac.player_session parsed);
  check_verdict "worker_session allowed Get_lane_addon_action_status"
    Rbac.Allowed (Rbac_policy.decide_get Rbac.worker_session req);
  check_verdict "service_worker allowed Get_lane_addon_action_status"
    Rbac.Allowed (Rbac_policy.decide_get Rbac.service_worker req);
  check_verdict "player_session denied Get_lane_addon_action_status"
    (Rbac.Denied Rbac.Requires_worker_or_admin)
    (Rbac_policy.decide_get Rbac.player_session req)

let () =
  Alcotest.run "masc_tui_v2_rbac"
    [
      ( "rbac_ssot"
      , [
          Alcotest.test_case "parsers & session classification" `Quick
            test_parsers_and_session_classification;
          Alcotest.test_case "exhaustive 2D decision matrix & demotion" `Quick
            test_exhaustive_decision_matrix;
        ] );
      ( "policy_and_d4_alignment"
      , [
          Alcotest.test_case "SSE stream policy & D2/D4 route elevations" `Quick
            test_streams_and_d4_elevations;
          Alcotest.test_case "/addon status slash & GET RBAC (Workspace_read)"
            `Quick test_slash_addon_status_rbac;
        ] );
      ( "bootstrap_and_lifecycle"
      , [
          Alcotest.test_case "unified /health -> whoami bootstrap & demotion cleanup"
            `Quick test_unified_bootstrap_and_demotion_cleanup;
        ] );
      ( "dual_mode_keepers_and_account"
      , [
          Alcotest.test_case "dual-mode Keepers (Fleet + Fleet_personal) & account flows"
            `Quick test_dual_mode_keepers_and_account_flows;
          Alcotest.test_case "operator accounts in the account overlay" `Quick
            test_operator_accounts_in_account_overlay;
          Alcotest.test_case "operator account dropped by a refresh" `Quick
            test_operator_account_dropped_by_a_refresh;
          Alcotest.test_case "a check asks for the model and the effort that were chosen" `Quick
            test_a_check_asks_for_what_was_chosen;
          Alcotest.test_case "account verification follows current requests and key changes" `Quick
            test_provider_verification_lifetime;
          Alcotest.test_case "operator account key from the account overlay" `Quick
            test_operator_account_key_in_account_overlay;
          Alcotest.test_case "operator account login from the account overlay" `Quick
            test_operator_account_login_in_account_overlay;
          Alcotest.test_case "setup login reply for a left login is ignored" `Quick
            test_setup_login_reply_for_a_left_login_is_ignored;
          Alcotest.test_case "operator account removal from the account overlay" `Quick
            test_operator_account_removal_in_account_overlay;
        ] );
    ]
