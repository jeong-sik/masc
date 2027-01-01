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

let has_cmd pred cmds = List.exists pred cmds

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

let sample_shell () : Wire_dashboard_shell.dashboard_shell =
  {
    generated_at_unix = Some 1795250000.0;
    project = Some "masc";
    version = Some "0.99.0";
    scorecard_24h =
      {
        tasks_done_24h = Observed.unreported;
        tasks_done_total = Observed.unreported;
        tasks_in_progress = Observed.unreported;
        tasks_claimed = Observed.unreported;
        tasks_awaiting_verification = Observed.unreported;
        tasks_todo = Observed.unreported;
        tasks_cancelled = Observed.unreported;
        verifications_passed_24h = Observed.unreported;
        verifications_rejected_24h = Observed.unreported;
        board_posts_24h = Observed.unreported;
        turns_coverage = Observed.unreported;
        turns_24h = Observed.unreported;
        cost_24h_usd = Observed.unreported;
      };
    tasks_done_24h_by_assignee = None;
    groups = Some [];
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
      Rbac.Keeper_answer { viewer_can_answer = true };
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

  (* The server says on each row who may answer. The role does not add to it:
     an Admin cannot answer another person's Keeper, and its owner can. *)
  List.iter (fun session ->
      check_verdict "the row allows this session's answer" Rbac.Allowed
        (Rbac.decide session (Rbac.Keeper_answer { viewer_can_answer = true }));
      check_verdict "the row refuses this session's answer"
        (Rbac.Denied Rbac.Answered_by_another)
        (Rbac.decide session (Rbac.Keeper_answer { viewer_can_answer = false })))
    [Rbac.admin_session; Rbac.admin_pat; Rbac.worker_session; Rbac.worker_pat];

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
      { connector = "slack"; scope = Wire_connectors.Channel_names }
  in
  check_verdict "account Worker cannot read the learned name list"
    (Rbac.Denied Rbac.Requires_admin) (Rbac_policy.decide_get Rbac.worker_session names);
  check_verdict "account Admin can read the learned name list" Rbac.Allowed
    (Rbac_policy.decide_get Rbac.admin_session names);
  check_verdict "account Worker cannot read connector status and bindings"
    (Rbac.Denied Rbac.Requires_admin) (Rbac_policy.decide_get Rbac.worker_session (Cmd.Get_connectors 0));
  check_verdict "account Admin PAT cannot read connector status and bindings"
    (Rbac.Denied Rbac.Pat_cannot_admin) (Rbac_policy.decide_get Rbac.admin_pat (Cmd.Get_connectors 0));
  check_verdict "account Admin can read connector status and bindings" Rbac.Allowed
    (Rbac_policy.decide_get Rbac.admin_session (Cmd.Get_connectors 0));
  let catalog = Cmd.Get_artifacts { generation = 1 } in
  check_verdict "account Worker can read the published catalog" Rbac.Allowed
    (Rbac_policy.decide_get Rbac.worker_session catalog);
  let schedule =
    match
      Wire_schedules.make_schedule_create ~schedule_id:"sched-alice" ~keeper_name:"alpha" ~message:"Scheduled wake"
        ~first_run:(Wire_schedules.After_seconds 60) ~repeat:Wire_schedules.One_shot
    with
    | Ok request -> Cmd.Post_schedule_create { request; modal_submission_id = 1 }
    | Error detail -> Alcotest.fail (Say.resolve Say.Lang_en detail)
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
          modal_submission_id = 1;
          connector = "discord";
          target = Wire_connectors.Channel_target "ch-1";
          keeper_name = "alpha";
          stance = Wire_connectors.no_bind_stance;
        };
      Cmd.Post_connector_unbind
        {
          connector = "discord";
          target = Wire_connectors.Channel_target "ch-1";
          keeper_name = "alpha";
        };
      Cmd.Post_lane_addon_attach
        {
          manifest_path = "addons/web.toml";
          expected_execution_revision = None;
          run_id = "run-1";
          binding = `Assoc [];
          submission_id = None;
        };
      Cmd.Post_lane_addon_detach (Nav.Detach_worker "web-1");
      Cmd.Post_lane_addon_detach (Nav.Remove_inactive
        {installation_id = "web"; source_path = "/config/web.toml";
         source_revision = String.make 64 'a'; desired_revision = "disabled"});
      Cmd.Post_lane_addon_declaration_save
        {
          submission_id = 1;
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

  (* What the Models screen asks of an account is the operator's. *)
  let epoch = Epoch.initial in
  let post req = Cmd.Http_post { epoch; req } in
  List.iter
    (fun (what, cmd) ->
      Alcotest.(check (pair bool bool)) (what ^ ": the operator, and not a worker")
        (true, false)
        ( Rbac_policy.is_cmd_allowed Rbac.admin_session cmd,
          Rbac_policy.is_cmd_allowed Rbac.worker_session cmd ))
    [
      ("finding connections", Cmd.Http_get { epoch; req = Get_model_connections });
      ( "a login",
        Cmd.Http_post_stream
          {
            epoch;
            req =
              Stream_model_login
                {
                  attempt = 1;
                  start = { into = New_account "claude-code"; rows = 24; columns = 80 };
                };
          } );
      ( "an answer to a login",
        post (Post_model_login { attempt = 1; login = "l"; request = Stop }) );
      ( "a new key",
        post
          (Post_model_account_key
             { attempt = 1; account = "a"; key = "k"; revision = "r" }) );
      ( "removing a login",
        post
          (Post_model_login_removal { attempt = 1; service = "claude-code"; login = "l" }) );
    ];

  (* D4 workspace read preservation (/api/v1/workspace/*, /api/v1/status) *)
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
          filter =
            { Wire_board.Feed_filter.sort_by = Wire_board.Sort_recent; hearth = None;
              signal_only = false };
        };
      Cmd.Get_artifacts { generation = 1 };
      Cmd.Get_artifact_detail { id = "art-1"; revision = None };
      Cmd.Get_memory_diff
        { keeper = Some "alpha"; window = Knowledge_state.Window_24h };
    ];

  (* World memory diff remains Workspace_read (Service allowed) *)
  check_verdict "world memory diff allowed for service_worker" Rbac.Allowed
    (Rbac_policy.decide_get Rbac.service_worker
       (Cmd.Get_memory_diff
          { keeper = None; window = Knowledge_state.Window_24h }));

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
  (match View_freshness.mode m2 with
  | View_freshness.Live_sse { planned_count = 2; _ } -> ()
  | View_freshness.Live_sse _ | View_freshness.Synced_snapshot _ | View_freshness.Snapshot_only _ ->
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
      nav = { m2.nav with overlay = Some (Nav.Settings Nav.Settings_keepers_companies) };
      infra = { m2.infra with logs_loaded = true };
      runtime =
        m2.runtime
        |> Runtime_accounts_store.apply_usage_windows ~observed_at:t0
             { accounts = [] };
    }
  in
  Alcotest.(check bool) "admin can retain the usage observation" true
    (usage_cache
       (Update_session.purge_disallowed_state ~session:m2.auth_session m_with_admin_state));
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
    (match View_freshness.mode m_pat_wiki with
    | View_freshness.Snapshot_only _ -> true
    | View_freshness.Live_sse _ | View_freshness.Synced_snapshot _ -> false);
  let m_player = Model.initial ~auth_session:Rbac.player_session () in
  Alcotest.(check bool) "player_session SSOT mode is Snapshot_only" true
    (match View_freshness.mode m_player with
    | View_freshness.Snapshot_only _ -> true
    | View_freshness.Live_sse _ | View_freshness.Synced_snapshot _ -> false);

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

let personal_keeper_form () =
  let step msg m = fst (Update.step ~now:t0 m msg) in
  let press key = step (Msg.Key_event key) in
  Model.initial ~auth_session:Rbac.worker_session ()
  |> press (char_key "@") |> press (char_key "p") |> press (char_key "n")

let submit_personal_keeper m =
  let next, commands =
    Update.step ~now:t1 m (Msg.Key_event (key_of Keymap.Input.Enter))
  in
  let posts =
    commands
    |> List.filter_map (function
        | Cmd.Http_post { req; _ } -> Some req
        | _ -> None)
  in
  next, posts

let test_personal_keeper_create_instructions () =
  let step msg m = fst (Update.step ~now:t0 m msg) in
  let press key = step (Msg.Key_event key) in
  let paste text = step (Msg.Paste_text text) in
  let check_body ?(mode = "on_demand") label fields m =
    let _, posts = submit_personal_keeper m in
    let fields = ("activation_mode", `String mode) :: fields in
    Alcotest.(check bool) label true
      (match posts with
      | [ req ] ->
          String.equal (Cmd.post_request_path req) "/api/v1/auth/keepers"
          && Yojson.Safe.equal (`Assoc (("keeper_id", `String "alpha") :: fields))
               (Cmd.post_request_body req)
      | _ -> false)
  in
  let form = personal_keeper_form () in
  let named = paste "alpha" form in
  check_body "a name alone explicitly requests on-demand turns" [] named;
  let instructions = press (key_of Keymap.Input.Tab) named in
  check_body "a blank field omits instructions" [] (paste " \n " instructions);
  let shift = { Keymap.Input.no_mods with shift = true } in
  let written =
    instructions |> paste "  기록을 읽어요."
    |> press (key_of ~mods:shift Keymap.Input.Enter)
    |> paste "  요약해요.\n끝  "
  in
  let role = [ ("instructions", `String "  기록을 읽어요.\n  요약해요.\n끝  ") ] in
  check_body "typing and pasting preserve line breaks and indentation" role written;
  let choose = press (key_of Keymap.Input.Tab) written in
  let left = press (key_of Keymap.Input.Left) and right = press (key_of Keymap.Input.Right) in
  check_body "left on the default cannot opt into automatic turns" role (left choose);
  check_body ~mode:"autonomous" "the default role can also run autonomously" []
    (instructions |> press (key_of Keymap.Input.Tab) |> right);
  check_body "editing and pasting cannot change the mode" role
    (choose |> press (key_of Keymap.Input.Backspace) |> press (char_key "a")
     |> paste "autonomous");
  let automatic = choose |> right |> right in
  check_body ~mode:"autonomous" "right selects autonomous without wrapping" role automatic;
  check_body "left restores on-demand without changing the role" role (left automatic);
  let closed = press (key_of Keymap.Input.Escape) automatic in
  let fresh, _ = Nav_forms.open_inline_modal closed Nav.Ma_keeper_create_form in
  check_body "a fresh form does not opt in" [] (paste "alpha" fresh);
  let no_post label m =
    let next, posts = submit_personal_keeper m in
    Alcotest.(check int) label 0 (List.length posts);
    next
  in
  List.iter
    (fun value ->
       let inline_modal =
         Option.map (Modal_form.modal_update_active_field (Fun.const value)) choose.inline_modal
       in
       ignore (no_post "refuse an invalid personal mode" { choose with inline_modal }))
    [ ""; "manual"; "autonomous "; "unknown" ];
  let missing_mode =
    Option.map (fun (modal : Model.inline_modal_state) ->
      let fields = List.filter (fun (field : Model.modal_form_field) ->
        not (String.equal field.key Modal_form.personal_activation_key)) modal.fields in
      { modal with fields }) named.inline_modal
  in
  ignore (no_post "never submit without a mode" { named with inline_modal = missing_mode });
  let (_ : Model.t) = no_post "an ID is required" form in
  let (_ : Model.t) =
    no_post "a service cannot submit the person's form"
      { written with auth_session = Rbac.service_worker }
  in
  let glyph = "한" in
  let max_bytes = Wire_personal_keepers.Instructions.max_bytes in
  let limit = String.make (max_bytes - String.length glyph) 'a' ^ glyph in
  check_body "the UTF-8 byte limit is inclusive" [ ("instructions", `String limit) ]
    (paste limit instructions);
  let over = limit ^ "b" in
  let blocked = no_post "one byte over the limit" (paste over instructions) in
  Alcotest.(check bool) "the draft stays editable after rejection" true
    (match blocked.inline_modal with
    | Some modal ->
        Option.is_some modal.error && Modal_form.is_editable blocked modal
        && String.equal over (Modal_form.modal_active_field_value modal)
    | None -> false)

let test_new_group_authority () =
  let group : Wire_keeper_group.creation =
    { id = "editors"; name = "Editors"; description = ""; instructions = ""; goals = [] }
  in
  let post = Cmd.Post_keeper_group_create { group; modal_submission_id = 1 } in
  let kind = Nav.Keeper_group_create_form in
  List.iter
    (fun (session, expected) ->
       let m, cmds = Nav_forms.open_inline_modal (Model.initial ~auth_session:session ()) kind in
       Alcotest.(check bool) "opening the form does not write" true (List.is_empty cmds);
       Alcotest.(check bool) "may open the form" expected (Option.is_some m.inline_modal);
       Alcotest.(check bool) "may send the mutation" expected
         (Rbac_policy.decide_post session post = Rbac.Allowed))
    [ Rbac.admin_session, true; Rbac.admin_pat, false; Rbac.worker_session, false;
      Rbac.player_session, false; Rbac.service_worker, false ];
  let other =
    Rbac.Signed_in
      { principal = { kind = Rbac.Human; id = "another-admin" };
        role = Rbac.Admin; binding = { kind = Rbac.Session; id = "other-session" };
        auth_methods = Rbac.default_auth_methods }
  in
  let recheck next_session m =
    fst (Update_session.apply_auth_session_transition ~now:t1 ~next_session m)
  in
  List.iter
    (fun form ->
       let opened, _ =
         Nav_forms.open_inline_modal (Model.initial ~auth_session:Rbac.admin_session ()) form
       in
       let draft, _ = Update.step ~now:t0 opened (Msg.Paste_text group.id) in
       let kept = recheck Rbac.admin_session draft in
       Alcotest.(check bool) "same admin keeps the draft" true
         (Option.is_some kept.inline_modal && kept.inline_modal = draft.inline_modal);
       let switched = recheck other draft in
       Alcotest.(check bool) "no draft follows a different admin" true
         (Option.is_none switched.inline_modal && Option.is_none switched.nav.overlay))
    [ kind; Nav.Task_create_form ]

let test_personal_keeper_create_retry () =
  let keeper_id = "alpha" in
  let instructions = "  한 줄\n다음 줄  " in
  let step msg m = fst (Update.step ~now:t0 m msg) in
  let draft =
    personal_keeper_form () |> step (Msg.Paste_text keeper_id)
    |> step (Msg.Key_event (key_of Keymap.Input.Tab))
    |> step (Msg.Paste_text instructions)
    |> step (Msg.Key_event (key_of Keymap.Input.Tab))
    |> step (Msg.Key_event (key_of Keymap.Input.Right))
  in
  let submit m =
    match submit_personal_keeper m with
    | pending, [ (Cmd.Post_auth_keeper_create { modal_submission_id; _ } as req) ] ->
        pending, modal_submission_id, Cmd.post_request_body req
    | _ -> Alcotest.fail "expected one Keeper creation"
  in
  let reply (m : Model.t) modal_submission_id result =
    let reply = Msg.Reply_auth_keeper_create { keeper_id; modal_submission_id; result } in
    fst (Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply }))
  in
  let pending, id, body = submit draft in
  let _, repeated = submit_personal_keeper pending in
  Alcotest.(check int) "one request in flight" 0 (List.length repeated);
  let http status = Msg.Http_error { status; body = "refused"; api_error = None } in
  let failed err =
    let next = reply pending id (Error err) in
    Alcotest.(check bool) "the name, instructions and mode survive a rejected request" true
      (match next.inline_modal with
      | Some modal ->
          Modal_form.is_editable next modal && Option.is_some modal.error
          && String.equal keeper_id (Modal_form.modal_field_raw_value ~key:"ma_keeper_id" modal)
          && String.equal instructions
               (Modal_form.modal_field_raw_value ~key:"ma_keeper_instructions" modal)
          && String.equal "autonomous"
               (Modal_form.modal_field_raw_value ~key:Modal_form.personal_activation_key modal)
      | None -> false);
    next
  in
  List.iter (fun status -> ignore (failed (http status))) [ 400; 403; 409; 503 ];
  let retry, next_id, retried = submit (failed (Msg.Transport Health.Stream_eof)) in
  Alcotest.(check bool) "retry has a new ID and the same body" true
    (not (Int.equal id next_id) && Yojson.Safe.equal body retried);
  let saved : Wire_personal_keepers.made_keeper =
    { keeper_id; record = Wire_personal_keepers.Record_existing }
  in
  List.iter
    (fun result ->
      let after = reply retry id result in
      Alcotest.(check bool) "an earlier reply cannot close or unlock this draft" true
        (after.inline_modal = retry.inline_modal))
    [ Error (http 409); Ok saved ];
  let other_session = Update_session.purge_disallowed_state ~session:Rbac.service_worker retry in
  Alcotest.(check bool) "a service cannot inherit a person's draft" true
    (Option.is_none other_session.inline_modal);
  let rechecked, _ =
    Update_session.apply_auth_session_transition ~now:t1 ~next_session:Rbac.worker_session retry
  in
  Alcotest.(check bool) "checking the same session preserves the request" true
    (rechecked.inline_modal = retry.inline_modal);
  let other_worker =
    Rbac.Signed_in
      { principal = { kind = Rbac.Human; id = "another-worker" };
        role = Rbac.Worker; binding = { kind = Rbac.Session; id = "other-session" };
        auth_methods = Rbac.default_auth_methods }
  in
  let changed, _ =
    Update_session.apply_auth_session_transition ~now:t1 ~next_session:other_worker retry
  in
  Alcotest.(check bool) "a different worker cannot inherit the draft" true
    (Option.is_none changed.inline_modal && Option.is_none changed.nav.overlay);
  let provider, _ =
    Nav_forms.open_inline_modal (Model.initial ~auth_session:Rbac.worker_session ())
      Nav.Ma_provider_key_add_form
  in
  let changed_provider, _ =
    Update_session.apply_auth_session_transition ~now:t1 ~next_session:other_worker provider
  in
  Alcotest.(check bool) "the same boundary applies to personal provider credentials" true
    (Option.is_some provider.inline_modal && Option.is_none changed_provider.inline_modal);
  let mismatch =
    Msg.Workspace_mismatch
      { expected_instance = Some "first"; observed_instance = Some "second";
        observed_workspace_sha256 = None; message = "changed workspace" }
  in
  let switched = reply retry next_id (Error mismatch) in
  Alcotest.(check bool) "the draft cannot follow a workspace change" true
    (Option.is_none switched.inline_modal);
  let confirmed = reply retry next_id (Ok saved) in
  Alcotest.(check bool) "confirmation of the existing Keeper closes the form" true
    (Option.is_none confirmed.inline_modal && Option.is_none confirmed.nav.overlay)

let test_dual_mode_keepers_and_account_flows () =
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
    let roster : Wire_keepers_roster.keepers_roster =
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
           {|{ "data": { "personalKeepers": [ { "keeperId": "kp-1", "engineName": "kp-east", "runtimeId": "rt-1" } ] } }|})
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
(* 6. The person's own accounts and sign-ins in the account overlay           *)
(* -------------------------------------------------------------------------- *)

let person_model ?(efforts = Some []) ?(thinking_switch = false) model :
    Wire_account.person_model =
  { model; efforts; thinking_switch }

let offering ~integration_id models : Wire_account.person_integrations_snapshot =
  { integrations =
      [ { integration_id; display_name = "Provider"; connect = [ Connect_key ]; models
        ; calls = Calls_allowed } ] }

let test_account_dropped_by_a_refresh () =
  (* #56813: a refresh can drop the account under the cursor. The overlay then
     highlights the first account, and [v] acts on that one. *)
  let m_admin, _ =
    Update.step ~now:t0
      (Model.initial ~auth_session:Rbac.admin_session ())
      (Msg.Key_event (char_key "@"))
  in
  let own provider_account_id : Wire_account.provider_account =
    {
      provider_account_id;
      integration_id = "claude";
      kind = Wire_account.Provider_login;
      blocked = None;
    }
  in
  let read provider_accounts (m : Model.t) =
    {
      m with
      account =
        Account_store.apply_provider_accounts ~observed_at:t0
          { provider_accounts; runtimes = [] } m.account
        |> Account_store.apply_integrations ~observed_at:t0
             (offering ~integration_id:"claude" [ person_model "model" ]);
    }
  in
  let press key m = fst (Update.step ~now:t0 m (Msg.Key_event key)) in
  let selected (m : Model.t) =
    Option.map
      (fun (acc : Wire_account.provider_account) -> acc.provider_account_id)
      (Account_store.selected_provider_account m.account)
  in
  let on_second = press (char_key "j") (read [ own "first"; own "second" ] m_admin) in
  Alcotest.(check (option string)) "[j] moves to the second account" (Some "second")
    (selected on_second);
  let dropped = read [ own "first" ] on_second in
  Alcotest.(check (option string)) "the overlay highlights the first account"
    (Some "first") (selected dropped);
  let verifying = press (char_key "v") dropped in
  Alcotest.(check bool) "[v] opens the verify form for the highlighted account" true
    (match verifying.inline_modal with
     | Some { Model.kind = Nav.Ma_provider_verify_form { provider_account_id; _ }; _ } ->
         String.equal provider_account_id "first"
     | Some _ | None -> false)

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
          (body = Wire_account.Verification.request_json
             { provider_account_id = "mine"; model = "model"; effort = None; thinking = None });
        request, sent
  in
  let answer record =
    let json = Yojson.Safe.from_string (Printf.sprintf {|
      {"request":{"provider_account_id":"mine","model":"model","effort":null,"thinking":null},
       "verification":{"schema":"masc.runtime_verification.v1","runtime_id":"mine.model",
       "model":"model","observed_model":"served","status":"verified",
       "checks":{"response":true,"tool_called":true,"tool_roundtrip":true},"failure":null},
       "runtime":{"runtime_id":"mine.model","record":%S}}
    |} record) in
    let expected : Wire_account.Verification.request =
      { provider_account_id = "mine"; model = "model"; effort = None; thinking = None } in
    match Wire_account.decode_account_verify_response ~expected json with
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
  let observes_only (after : Model.t) commands =
    check bool "reads accounts and runtimes, never repeats a write" true
      (has_get_req (function Cmd.Get_auth_provider_accounts _ -> true | _ -> false) commands
       && has_get_req (function Cmd.Get_runtime_resolved -> true | _ -> false) commands
       && not (has_cmd (function
           | Cmd.Http_put _ | Cmd.Http_post _ | Cmd.Http_delete _ -> true
           | _ -> false) commands));
    check bool "does not claim success" true
      (match after.toast with Some {level = Model.Toast_error; _} -> true | _ -> false)
  in
  List.iter (fun err ->
      let lost_rotation provider_account_id = Msg.Reply_ma_setup_account_key_replace
          { provider_account_id; result = Error err } in
      let lost_removal = Msg.Reply_ma_setup_account_key_remove
          { provider_account_id = "mine"; result = Error err } in
      List.iter (fun change ->
          let after, commands = reply checked change in
          observes_only after commands;
          check bool "uncertain key cannot keep a verification" false (has_result after);
          let waiting, _ = reply pending change in
          ignored waiting (made first))
        [lost_rotation "mine"; lost_removal];
      let other, _ = reply checked (lost_rotation "another") in
      check bool "other key is still verified" true (has_result other);
      let added, commands = reply checked (Msg.Reply_ma_setup_account_key_register
          { integration_id = "provider"; result = Error err }) in
      observes_only added commands;
      check bool "registration does not invalidate another key" true (has_result added);
      let lost, commands = reply pending
          (Msg.Reply_setup_account_verify {request = first; result = Error err}) in
      observes_only lost commands;
      check bool "no invented verification" false (has_result lost))
    [Msg.Transport (Health.Other_io "reply lost"); Msg.Decode_error "missing receipt";
     Msg.Http_error { status = 503; body = "cleanup interrupted"; api_error = None }];
  let forbidden, commands = reply checked (Msg.Reply_ma_setup_account_key_remove
      { provider_account_id = "mine"; result = Error denied }) in
  check bool "on forbidden, retire the accounts instead of fetching them" true
    (Option.is_some forbidden.account.own_provider_forbidden
     && Account_store.accounts_list forbidden.account = []
     && not (has_get_req (function Cmd.Get_auth_provider_accounts _ -> true | _ -> false) commands));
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

let own_login ~login_id status : Wire_setup_login.setup_login_receipt =
  {
    login_id;
    integration_id = "claude";
    status;
    account = None;
    account_ref = None;
    authentication = None;
  }

let test_own_login_in_account_overlay () =
  let page = Option.get (External_url.of_string "https://fixture.invalid/login") in
  let opened, _ =
    Update.step ~now:t0
      (Model.initial ~auth_session:Rbac.worker_session ())
      (Msg.Key_event (char_key "@"))
  in
  let running =
    {
      opened with
      runtime =
        opened.runtime
        |> Runtime_accounts_store.apply_setup_login_receipt (own_login ~login_id:"own-1" "running")
        |> Runtime_accounts_store.apply_setup_login_output ~text:"fixture output"
             ~auth_url:(Some page) ~device_code:(Some "fixture-code")
        |> Runtime_accounts_store.mark_setup_login_input_ready true;
    }
  in
  let press key = snd (Update.step ~now:t0 running (Msg.Key_event (char_key key))) in
  let routes cmds =
    List.filter_map
      (function
        | Cmd.Http_get { req = (Cmd.Get_setup_login_status _ as req); _ } ->
            Some (Cmd.get_request_path req)
        | Cmd.Http_post { req = (Cmd.Post_setup_login_cancel _ as req); _ } ->
            Some (Cmd.post_request_path req)
        | _ -> None)
      cmds
  in
  Alcotest.(check (list string)) "[L] reads where the login is"
    [ "/api/v1/setup/accounts/login/own-1" ]
    (routes (press "L"));
  Alcotest.(check (list string)) "[x] cancels the login"
    [ "/api/v1/setup/accounts/login/own-1/cancel" ]
    (routes (press "x"));
  Alcotest.(check bool) "[o] opens the login page again" true
    (has_cmd
       (function Cmd.Open_external_url url -> url = page | _ -> false)
       (press "o"));
  let cancel_reply ~login_id result =
    Update.step ~now:t0 running
      (Msg.Http_reply
         { epoch = running.epoch; reply = Msg.Reply_setup_login_cancel { login_id; result } })
  in
  let refused, _ =
    cancel_reply ~login_id:"own-1"
      (Error (Msg.Http_error { status = 403; body = "cancel refused"; api_error = None }))
  in
  Alcotest.(check bool) "a refused cancel says the person may not manage accounts" true
    (Option.is_some refused.account.own_provider_forbidden);
  let _, acknowledged = cancel_reply ~login_id:"own-1" (Ok ()) in
  Alcotest.(check (list string)) "an accepted cancel reads the login again"
    [ "/api/v1/setup/accounts/login/own-1" ]
    (routes acknowledged);
  let uncertain, reads = cancel_reply ~login_id:"own-1" (Error (Msg.Transport Health.Stream_eof)) in
  Alcotest.(check (list string)) "lost cancellation consults the recorded status"
    [ "/api/v1/setup/accounts/login/own-1" ] (routes reads);
  let _, repeated = Update.step ~now:t0 uncertain (Msg.Key_event (char_key "x")) in
  Alcotest.(check bool) "no repeated cancellation or input during recovery" true
    (routes repeated = []
     && not (Runtime_accounts_store.may_send_setup_login_input ~login_id:"own-1" uncertain.runtime));
  let stale, stale_cmds = cancel_reply ~login_id:"own-0" (Ok ()) in
  Alcotest.(check bool) "the cancel of an earlier login does not settle this one" true
    (stale.runtime.setup_login_input_ready && stale_cmds = []);
  let input, _ =
    Nav_forms.open_inline_modal running (Nav.Setup_login_input_form { login_id = "own-1" })
  in
  let may_not_sign_in =
    Update_session.purge_disallowed_state ~session:Rbac.service_worker input
  in
  Alcotest.(check bool) "a session that may not sign in drops the login and its form" true
    (Option.is_none may_not_sign_in.runtime.setup_login
     && Option.is_none may_not_sign_in.runtime.setup_login_auth_url
     && Option.is_none may_not_sign_in.runtime.setup_login_device_code
     && not may_not_sign_in.runtime.setup_login_input_ready
     && may_not_sign_in.runtime.setup_login_output_lines = []
     && Option.is_none may_not_sign_in.inline_modal);
  let may_sign_in = Update_session.purge_disallowed_state ~session:Rbac.worker_session input in
  Alcotest.(check bool) "a session that may keeps both" true
    (Option.is_some may_sign_in.runtime.setup_login
     && may_sign_in.runtime.setup_login_input_ready
     && Option.is_some may_sign_in.inline_modal)

let test_setup_login_reply_for_a_left_login_is_ignored () =
  (* #56871: a login can change within one epoch. A status reply or a stream
     message for a login the user has since left used to replace the login
     now shown. *)
  let reply (m : Model.t) origin result =
    fst
      (Update.step ~now:t0 m
         (Msg.Http_reply
            { epoch = m.epoch; reply = Msg.Reply_setup_login_receipt { origin; result } }))
  in
  let start (m : Model.t) =
    let attempt, runtime = Runtime_accounts_store.begin_setup_login m.runtime in
    (attempt, { m with runtime })
  in
  let is_current login_id (m : Model.t) =
    Option.equal String.equal (Runtime_accounts_store.active_setup_login_id m.runtime) (Some login_id)
  in
  (* A reply that is ignored leaves the login state, the toast and the
     incidents as they were. *)
  let untouched ~(before : Model.t) (after : Model.t) =
    after.runtime == before.runtime && after.toast == before.toast
    && after.incidents == before.incidents
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let earlier, m0 = start m0 in
  let m1 =
    reply m0 (Msg.Login_stream { attempt = earlier })
      (Ok (own_login ~login_id:"own-1" "running"))
  in
  Alcotest.(check bool) "the stream installs its login" true (is_current "own-1" m1);
  let later, m1 = start m1 in
  let m2 =
    reply m1 (Msg.Login_stream { attempt = later })
      (Ok (own_login ~login_id:"own-2" "running"))
  in
  Alcotest.(check bool) "the later start replaces it" true (is_current "own-2" m2);
  let late_poll =
    reply m2 (Msg.Login_status { login_id = "own-1" })
      (Ok (own_login ~login_id:"own-1" "running"))
  in
  Alcotest.(check bool) "the earlier login's status reply changes nothing" true
    (untouched ~before:m2 late_poll);
  let late_stream =
    reply m2 (Msg.Login_stream { attempt = earlier })
      (Ok (own_login ~login_id:"own-1" "complete"))
  in
  Alcotest.(check bool) "the earlier start's stream receipt changes nothing" true
    (untouched ~before:m2 late_stream);
  let late_error =
    reply m2 (Msg.Login_stream { attempt = earlier })
      (Error (Msg.Decode_error "fixture stream closed"))
  in
  Alcotest.(check bool) "the earlier start's stream error changes nothing" true
    (untouched ~before:m2 late_error);
  let late_output, _ =
    Update.step ~now:t0 m2
      (Msg.Setup_login_output
         {
           epoch = m2.epoch;
           attempt = earlier;
           text = "earlier output";
           auth_url = External_url.of_string "https://fixture.invalid/earlier";
           device_code = Some "fixture-code";
         })
  in
  Alcotest.(check bool) "the earlier start's output is not shown" true (untouched ~before:m2 late_output);
  let late_ready, _ =
    Update.step ~now:t0 m2
      (Msg.Setup_login_input_ready
         { epoch = m2.epoch; attempt = earlier; login_id = Some "own-1" })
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
                 attempt = earlier;
                 login_id = "own-1";
                 error = Msg.Transport Health.Stream_eof;
               };
         })
  in
  Alcotest.(check bool) "the earlier start's interruption changes nothing" true (untouched ~before:m2 late_break);
  let wrong = reply m2 (Msg.Login_status { login_id = "own-2" })
      (Ok (own_login ~login_id:"own-1" "complete")) in
  Alcotest.(check bool) "a poll naming the wrong login cannot complete the current one"
    true (untouched ~before:m2 wrong);
  let own_poll =
    reply m2 (Msg.Login_status { login_id = "own-2" })
      (Ok (own_login ~login_id:"own-2" "complete"))
  in
  Alcotest.(check (option string)) "the current login's status reply applies" (Some "complete")
    (Option.map
       (fun (r : Wire_setup_login.setup_login_receipt) -> r.status)
       own_poll.runtime.setup_login);
  let delayed = reply own_poll (Msg.Login_status { login_id = "own-2" })
      (Ok (own_login ~login_id:"own-2" "running")) in
  Alcotest.(check bool) "a late poll cannot reopen a terminal login"
    true (untouched ~before:own_poll delayed)

let test_slash_addon_status_rbac () =
  let parsed =
    Slash.Addon
      (Slash.Addon_status { instance_id = "inst-1"; request_id = "req-9" })
  in
  let req =
    Cmd.Get_lane_addon_action_status
      { instance_id = "inst-1"; request_id = "req-9"; submission_id = 1 }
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

let test_paste_and_upload_rbac_guards () =
  let ctrl_v =
    char_key ~mods:{ Keymap.Input.no_mods with ctrl = true } "v"
  in
  let has_upload_cmd cmds =
    List.exists
      (function
        | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _ -> true
        | _ -> false)
      cmds
  in
  let is_warning_toast (m : Model.t) =
    match m.toast with
    | Some { level = Model.Toast_warning; _ } -> true
    | Some { level = Model.Toast_info | Model.Toast_success | Model.Toast_error; _ }
    | None ->
        false
  in
  let tmp_png = Filename.temp_file "masc_tui_rbac_paste_" ".png" in
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists tmp_png then Sys.remove tmp_png)
    (fun () ->
      Out_channel.with_open_bin tmp_png (fun oc ->
          Out_channel.output_string oc "\x89PNG\r\n\x1a\n");
      let signed_out =
        Rbac.Signed_out
          {
            auth_methods = Rbac.default_auth_methods;
            reason = Rbac.Signed_out (Some "expired");
          }
      in
      (* 1. Non-Workspace_write sessions cannot paste text, paste media files, or Ctrl+V *)
      List.iter
        (fun (label, session) ->
          let m0 =
            let base =
              Model.initial ~auth_session:session ~cols:120 ~rows:36 ()
            in
            {
              base with
              nav = { base.nav with workspace = Nav.Keepers };
              drafts = Drafts.set_active_keeper "alpha" base.drafts;
            }
          in
          let m_img, cmds_img =
            Update.step ~now:t0 m0 (Msg.Paste_text tmp_png)
          in
          Alcotest.(check bool) (label ^ ": media paste shows warning denial toast") true
            (is_warning_toast m_img);
          Alcotest.(check bool) (label ^ ": media paste emits no upload cmd") false
            (has_upload_cmd cmds_img);
          Alcotest.(check int) (label ^ ": media paste keeps uploading_count = 0") 0
            (Drafts.draft_for ~keeper:"alpha" m_img.drafts).uploading_count;
          Alcotest.(check bool) (label ^ ": media paste keeps drafts unfocused") false
            (Drafts.is_focused m_img.drafts);

          let m_txt, cmds_txt =
            Update.step ~now:t0 m0 (Msg.Paste_text "unauthorized text")
          in
          Alcotest.(check bool) (label ^ ": plain paste shows warning denial toast") true
            (is_warning_toast m_txt);
          Alcotest.(check int) (label ^ ": plain paste emits 0 cmds") 0
            (List.length cmds_txt);
          Alcotest.(check bool) (label ^ ": plain paste keeps drafts unfocused") false
            (Drafts.is_focused m_txt.drafts);
          Alcotest.(check string) (label ^ ": plain paste leaves draft text empty") ""
            (Drafts.draft_for ~keeper:"alpha" m_txt.drafts).text;

          let m_focused = { m0 with drafts = Drafts.set_focus true m0.drafts } in
          let m_cv, cmds_cv =
            Update.step ~now:t0 m_focused (Msg.Key_event ctrl_v)
          in
          Alcotest.(check bool) (label ^ ": Ctrl+V shows warning denial toast") true
            (is_warning_toast m_cv);
          Alcotest.(check bool) (label ^ ": Ctrl+V emits no clipboard upload cmd") false
            (has_upload_cmd cmds_cv);
          Alcotest.(check int) (label ^ ": Ctrl+V keeps uploading_count = 0") 0
            (Drafts.draft_for ~keeper:"alpha" m_cv.drafts).uploading_count)
        [
          ("player_session", Rbac.player_session);
          ("signed_out", signed_out);
          ("probing_health", Rbac.Probing_health);
        ];

      (* 2. Active Personal_keepers screen rejects workspace paste / Ctrl+V / slash
         uploads with warning feedback, while switching to another workspace with
         Fleet_personal still selected allows paste and image uploads normally. *)
      let m_personal =
        let base =
          Model.initial ~auth_session:Rbac.worker_session ~cols:120 ~rows:36 ()
        in
        {
          base with
          nav = { base.nav with workspace = Nav.Keepers };
          fleet = { base.fleet with fleet_mode = Nav.Fleet_personal };
          drafts = Drafts.set_active_keeper "alpha" base.drafts;
        }
      in
      let m_pk_txt, cmds_pk_txt =
        Update.step ~now:t0 m_personal (Msg.Paste_text "do not leak to fleet")
      in
      Alcotest.(check bool) "Personal_keepers plain paste shows warning feedback" true
        (is_warning_toast m_pk_txt);
      Alcotest.(check bool) "Personal_keepers plain paste keeps drafts unfocused" false
        (Drafts.is_focused m_pk_txt.drafts);
      Alcotest.(check string) "Personal_keepers plain paste leaves workspace draft empty" ""
        (Drafts.draft_for ~keeper:"alpha" m_pk_txt.drafts).text;
      Alcotest.(check int) "Personal_keepers plain paste emits 0 cmds" 0
        (List.length cmds_pk_txt);
      let m_pk_img, cmds_pk_img =
        Update.step ~now:t0 m_personal (Msg.Paste_text tmp_png)
      in
      Alcotest.(check bool) "Personal_keepers media paste shows warning feedback" true
        (is_warning_toast m_pk_img);
      Alcotest.(check int) "Personal_keepers media paste keeps uploading_count = 0" 0
        (Drafts.draft_for ~keeper:"alpha" m_pk_img.drafts).uploading_count;
      Alcotest.(check bool) "Personal_keepers media paste emits no upload cmd" false
        (has_upload_cmd cmds_pk_img);
      let m_pk_cv, cmds_pk_cv =
        Update.step ~now:t0
          { m_personal with drafts = Drafts.set_focus true m_personal.drafts }
          (Msg.Key_event ctrl_v)
      in
      Alcotest.(check bool) "Personal_keepers Ctrl+V shows warning feedback" true
        (is_warning_toast m_pk_cv);
      Alcotest.(check int) "Personal_keepers Ctrl+V keeps uploading_count = 0" 0
        (Drafts.draft_for ~keeper:"alpha" m_pk_cv.drafts).uploading_count;
      Alcotest.(check bool) "Personal_keepers Ctrl+V emits no clipboard upload cmd" false
        (has_upload_cmd cmds_pk_cv);
      let m_pk_attach, cmds_pk_attach =
        Update.execute_slash ~now:t0 m_personal (Slash.Attach tmp_png)
      in
      Alcotest.(check bool) "Personal_keepers /attach shows warning feedback" true
        (is_warning_toast m_pk_attach);
      Alcotest.(check int) "Personal_keepers /attach keeps uploading_count = 0" 0
        (Drafts.draft_for ~keeper:"alpha" m_pk_attach.drafts).uploading_count;
      Alcotest.(check bool) "Personal_keepers /attach emits no upload cmd" false
        (has_upload_cmd cmds_pk_attach);
      let m_pk_paste_img, cmds_pk_paste_img =
        Update.execute_slash ~now:t0 m_personal Slash.Paste_image
      in
      Alcotest.(check bool) "Personal_keepers /paste-image shows warning feedback" true
        (is_warning_toast m_pk_paste_img);
      Alcotest.(check int) "Personal_keepers /paste-image keeps uploading_count = 0" 0
        (Drafts.draft_for ~keeper:"alpha" m_pk_paste_img.drafts).uploading_count;
      Alcotest.(check bool) "Personal_keepers /paste-image emits no clipboard upload cmd" false
        (has_upload_cmd cmds_pk_paste_img);

      (* Switching away from Keepers (e.g. Work or Knowledge) while Fleet_personal
         remains selected must NOT block workspace paste or Ctrl+V image upload. *)
      List.iter
        (fun (label, ws) ->
          let m_other =
            { m_personal with nav = { m_personal.nav with workspace = ws } }
          in
          Alcotest.(check bool) (label ^ ": is_personal_keepers_mode still true") true
            (Model.is_personal_keepers_mode m_other);
          Alcotest.(check bool) (label ^ ": shows_personal_keepers is false") false
            (Model.shows_personal_keepers m_other);
          let m_txt, _ =
            Update.step ~now:t0 m_other (Msg.Paste_text "allowed on other screen")
          in
          Alcotest.(check bool) (label ^ ": plain paste focuses draft") true
            (Drafts.is_focused m_txt.drafts);
          Alcotest.(check string) (label ^ ": plain paste inserts text")
            "allowed on other screen"
            (Drafts.draft_for ~keeper:"alpha" m_txt.drafts).text;
          let m_img, cmds_img =
            Update.step ~now:t0 m_other (Msg.Paste_text tmp_png)
          in
          Alcotest.(check int) (label ^ ": media paste increments uploading_count") 1
            (Drafts.draft_for ~keeper:"alpha" m_img.drafts).uploading_count;
          Alcotest.(check bool) (label ^ ": media paste emits upload cmd") true
            (has_upload_cmd cmds_img);
          let m_cv, cmds_cv =
            Update.step ~now:t0
              { m_other with drafts = Drafts.set_focus true m_other.drafts }
              (Msg.Key_event ctrl_v)
          in
          Alcotest.(check int) (label ^ ": Ctrl+V increments uploading_count") 1
            (Drafts.draft_for ~keeper:"alpha" m_cv.drafts).uploading_count;
          Alcotest.(check bool) (label ^ ": Ctrl+V emits clipboard upload cmd") true
            (has_upload_cmd cmds_cv))
        [ ("Work with Fleet_personal", Nav.Work);
          ("Knowledge with Fleet_personal", Nav.Knowledge) ];

      (* 3. Defensive modal upload guards after permission downgrade: Board_new_post & Discord_reply_form *)
      let m_board_open, _ =
        Nav_forms.open_inline_modal
          (Model.initial ~auth_session:Rbac.worker_session ~cols:120 ~rows:36 ())
          Nav.Board_new_post
      in
      let m_board_demoted =
        { m_board_open with auth_session = Rbac.player_session }
      in
      let pending_board_uploads (m : Model.t) =
        match m.inline_modal with
        | Some { board_draft = Model.Workspace_post att; _ } ->
            List.length att.pending_uploads
        | Some { board_draft = Model.Direct_draft | Model.Direct_review _ | Model.Attachment_conflict _; _ }
        | None ->
            0
      in
      let m_b_paste, cmds_b_paste =
        Update.step ~now:t0 m_board_demoted (Msg.Paste_text tmp_png)
      in
      Alcotest.(check bool) "demoted Board_new_post paste shows warning denial toast" true
        (is_warning_toast m_b_paste);
      Alcotest.(check int) "demoted Board_new_post paste leaves pending_uploads = 0" 0
        (pending_board_uploads m_b_paste);
      Alcotest.(check bool) "demoted Board_new_post paste emits no upload cmd" false
        (has_upload_cmd cmds_b_paste);
      let m_b_cv, cmds_b_cv =
        Update.step ~now:t0 m_board_demoted (Msg.Key_event ctrl_v)
      in
      Alcotest.(check bool) "demoted Board_new_post Ctrl+V shows warning denial toast" true
        (is_warning_toast m_b_cv);
      Alcotest.(check int) "demoted Board_new_post Ctrl+V leaves pending_uploads = 0" 0
        (pending_board_uploads m_b_cv);
      Alcotest.(check bool) "demoted Board_new_post Ctrl+V emits no upload cmd" false
        (has_upload_cmd cmds_b_cv);

      let ws_id : Wire_common.workspace_identity =
        {
          instance_id = Some "inst-rbac";
          base_path = "/tmp/ws-rbac";
          masc_root = "/tmp/ws-rbac/.masc";
          workspace_sha256 = None;
        }
      in
      let d_ws : Wire_common.expected_workspace =
        { base_path = ws_id.base_path; masc_root = ws_id.masc_root }
      in
      let d_target : Wire_discord_reply.target =
        {
          keeper = "alpha";
          chat_id = "c-1";
          origin =
            {
              guild_id = Some "g-1";
              channel_id = "ch-1";
              original_message_id = "m-1";
            };
        }
      in
      let d_kind =
        Nav.Discord_reply_form
          {
            keeper = d_target.keeper;
            chat_id = d_target.chat_id;
            guild_id = d_target.origin.guild_id;
            channel_id = d_target.origin.channel_id;
            message_id = d_target.origin.original_message_id;
            workspace_base_path = d_ws.base_path;
            workspace_masc_root = d_ws.masc_root;
          }
      in
      let m_discord_open, _ =
        let base =
          Model.initial ~auth_session:Rbac.worker_session ~cols:120 ~rows:36 ()
        in
        let base =
          {
            base with
            server_identity = { base.server_identity with workspace = Some ws_id };
            discord_replies =
              Discord_reply_store.open_form ~epoch:base.epoch ~workspace:d_ws
                d_target base.discord_replies;
          }
        in
        Nav_forms.open_inline_modal base d_kind
      in
      let m_discord_demoted =
        { m_discord_open with auth_session = Rbac.player_session }
      in
      let m_d_paste, cmds_d_paste =
        Update.step ~now:t0 m_discord_demoted (Msg.Paste_text tmp_png)
      in
      Alcotest.(check bool) "demoted Discord_reply paste shows warning denial toast" true
        (is_warning_toast m_d_paste);
      Alcotest.(check int) "demoted Discord_reply paste adds 0 files" 0
        (List.length (Discord_reply_draft.discord_reply_files m_d_paste d_kind));
      Alcotest.(check bool) "demoted Discord_reply paste emits no upload cmd" false
        (has_upload_cmd cmds_d_paste);
      let m_d_cv, cmds_d_cv =
        Update.step ~now:t0 m_discord_demoted (Msg.Key_event ctrl_v)
      in
      Alcotest.(check bool) "demoted Discord_reply Ctrl+V shows warning denial toast" true
        (is_warning_toast m_d_cv);
      Alcotest.(check int) "demoted Discord_reply Ctrl+V adds 0 files" 0
        (List.length (Discord_reply_draft.discord_reply_files m_d_cv d_kind));
      Alcotest.(check bool) "demoted Discord_reply Ctrl+V emits no upload cmd" false
        (has_upload_cmd cmds_d_cv))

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
          Alcotest.test_case "Keeper group creation and draft ownership" `Quick
            test_new_group_authority;
          Alcotest.test_case "SSE stream policy & D2/D4 route elevations" `Quick
            test_streams_and_d4_elevations;
          Alcotest.test_case "/addon status slash & GET RBAC (Workspace_read)"
            `Quick test_slash_addon_status_rbac;
          Alcotest.test_case
            "Paste, Ctrl+V, Personal_keepers, and modal upload RBAC guards"
            `Quick test_paste_and_upload_rbac_guards;
        ] );
      ( "bootstrap_and_lifecycle"
      , [
          Alcotest.test_case "unified /health -> whoami bootstrap & demotion cleanup"
            `Quick test_unified_bootstrap_and_demotion_cleanup;
        ] );
      ( "dual_mode_keepers_and_account"
      , [
          Alcotest.test_case "personal Keeper instructions from the creation form"
            `Quick test_personal_keeper_create_instructions;
          Alcotest.test_case "the same personal Keeper instructions can be retried"
            `Quick test_personal_keeper_create_retry;
          Alcotest.test_case "dual-mode Keepers (Fleet + Fleet_personal) & account flows"
            `Quick test_dual_mode_keepers_and_account_flows;
          Alcotest.test_case "account dropped by a refresh" `Quick
            test_account_dropped_by_a_refresh;
          Alcotest.test_case "a check asks for the model and the effort that were chosen" `Quick
            test_a_check_asks_for_what_was_chosen;
          Alcotest.test_case "account verification follows current requests and key changes" `Quick
            test_provider_verification_lifetime;
          Alcotest.test_case "own login in the account overlay" `Quick
            test_own_login_in_account_overlay;
          Alcotest.test_case "setup login reply for a left login is ignored" `Quick
            test_setup_login_reply_for_a_left_login_is_ignored;
        ] );
    ]
