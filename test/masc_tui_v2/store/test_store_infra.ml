open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let test_sandbox_fleet_denial_clears_selected_rows () =
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let health = sample_health () in
  let m = { m with server_identity = { m.server_identity with health = Some health } } in
  let fleet = Tui_sandbox_fixture.fleet [ "alpha" ] in
  let reply (m : Model.t) reply =
    fst (Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply }))
  in
  let http status = Msg.Http_error { status; body = ""; api_error = None } in
  let detail : Wire_infra.keeper_sandbox_response =
    {
      keeper = "alpha";
      probe_state = None;
      sandbox = Wire_infra.Sandbox_docker (List.hd fleet.docker_keepers);
    }
  in
  let authorized =
    reply (reply m (Msg.Reply_sandboxes (Ok (Wire_infra.Sandboxes_fleet_ready fleet))))
      (Msg.Reply_keeper_sandbox { keeper = "alpha"; result = Ok (Wire_infra.Keeper_sandbox_found detail) })
  in
  let named_denied =
    reply authorized
      (Msg.Reply_keeper_sandbox { keeper = "alpha"; result = Error (http 403) })
  in
  let has_detail (m : Model.t) =
    Infra_store.keeper_sandbox_read_for ~keeper:"alpha" m.infra
    |> Infra_store.keeper_sandbox_detail |> Option.is_some
  in
  Alcotest.(check (option string)) "named denial keeps the authorized fleet row"
    (Some "alpha") (Model.selected_sandbox_keeper named_denied);
  Alcotest.(check bool) "named denial clears its cached detail" false
    (has_detail named_denied);
  let check_fleet_denial (m : Model.t) status =
    let denied, _ =
      Update.step ~now:t1 m
        (Msg.Http_reply { epoch = m.epoch; reply = Msg.Reply_sandboxes (Error (http status)) })
    in
    Alcotest.(check (option string)) "fleet denial clears the selected row" None
      (Model.selected_sandbox_keeper denied);
    Alcotest.(check bool) "fleet denial is a terminal failure" true
      (match denied.infra.sandboxes with
      | Observed.Failed { retryable = false; _ } -> true
      | Observed.Failed { retryable = true; _ } | Observed.Value _
      | Observed.Unreported | Observed.Loading _ | Observed.Absent -> false);
    denied
  in
  let account = Model.initial ~auth_session:Rbac.admin_session () in
  let account_denied =
    reply { account with infra = authorized.infra } (Msg.Reply_sandboxes (Error (http 401)))
  in
  Alcotest.(check bool) "account credential rejection signs out and clears sandbox details" true
    (Rbac.requires_auth_gate account_denied.auth_session && not (has_detail account_denied));
  let fleet_denied = check_fleet_denial authorized 403 in
  Alcotest.(check bool) "fleet denial keeps independently authorized detail" true
    (has_detail fleet_denied);
  let both_denied = check_fleet_denial named_denied 403 in
  Alcotest.(check bool) "both denied sources leave no detail" false
    (has_detail both_denied);
  let roster = Fleet_roster.apply_keepers ~observed_at:t0 [sample_keeper "alpha"] m.fleet in
  let fallback =
    reply { m with fleet =
              { roster with sandbox_profiles =
                  Fleet_state.String_map.singleton "alpha" Wire_keepers_roster.Profile_docker } }
      (Msg.Reply_sandboxes (Error (http 404)))
  in
  Alcotest.(check (option string)) "a declared profile is selectable on older servers"
    (Some "alpha") (Model.selected_sandbox_keeper fallback);
  ignore (check_fleet_denial fallback 403 : Model.t)

let test_sandbox_probe_reopens_named_absence () =
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let m =
    { initial with
      fleet =
        initial.fleet
        |> Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper "alpha" ]
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox;
      nav = { initial.nav with workspace = Nav.Keepers; zoomed = true } }
  in
  let settle_missing now (m : Model.t) =
    let reply =
      Msg.Reply_keeper_sandbox
        { keeper = "alpha";
          result =
            Ok (Wire_infra.Keeper_sandbox_not_found
                  { keeper = "alpha"; message = "keeper has no telemetry" }) }
    in
    Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply })
  in
  let observe now (m : Model.t) event =
    let event =
      Msg.Sse_observer_delivery { cursor = None; decoded = Wire_observer.Event event }
    in
    Update.step ~now m (Msg.Sse_event { epoch = m.epoch; event })
  in
  let named_requests cmds =
    cmds
    |> List.filter_map
         (function
           | Cmd.Http_get { req = Cmd.Get_keeper_sandbox { keeper }; _ } -> Some keeper
           | _ -> None)
  in
  let absent, _ = settle_missing t0 m in
  let forced =
    { absent with infra = Infra_store.request_keeper_sandbox ~keeper:"alpha" ~now:t1 absent.infra }
  in
  let reply =
    Msg.Reply_keeper_sandbox
      { keeper = "alpha"
      ; result =
          Ok (Wire_infra.Keeper_sandbox_pending { keeper = "alpha"; message = "warming" })
      }
  in
  let pending, _ =
    Update.step ~now:t2 forced (Msg.Http_reply { epoch = forced.epoch; reply })
  in
  Alcotest.(check bool) "Pending after a forced read supersedes a previous absence" true
    (Infra_store.keeper_sandbox_needed ~force:false ~keeper:"alpha" pending.infra);
  let failed =
    { m with infra = Infra_store.set_keeper_sandbox ~keeper:"alpha"
        (Observed.failed ~reason:"offline" ~retryable:true ~at:t0) m.infra }
  in
  let pending, _ =
    Update.step ~now:t2 failed (Msg.Http_reply { epoch = failed.epoch; reply })
  in
  Alcotest.(check bool) "Pending replaces the previous outage" true
    (Infra_store.keeper_sandbox_for ~keeper:"alpha" pending.infra = Observed.unreported);
  let scoped_other =
    Wire_observer.Observation_changed
      { topic = `Keeper_sandbox; scope = `Keeper "beta" }
  in
  let unchanged, unrelated_cmds = observe t0 absent scoped_other in
  Alcotest.(check (list string)) "another keeper leaves the stopped read alone" []
    (named_requests unrelated_cmds);
  Alcotest.(check bool) "another keeper leaves alpha's absence intact" true
    (Infra_store.keeper_sandbox_for ~keeper:"alpha" unchanged.infra = Observed.absent);
  let probe = Wire_observer.Tui_dataset_changed Wire_observer.Tui_infra_sandboxes in
  let pending, first = observe t1 unchanged probe in
  Alcotest.(check (list string)) "sandbox probe rereads the visible keeper" [ "alpha" ]
    (named_requests first);
  let pending, during_read = observe t1 pending probe in
  Alcotest.(check (list string)) "probe during a pending read waits for settlement" []
    (named_requests during_read);
  let followup, after_old_reply = settle_missing t2 pending in
  Alcotest.(check (list string)) "pre-probe absence starts exactly one follow-up"
    [ "alpha" ] (named_requests after_old_reply);
  let settled, quiet = settle_missing t2 followup in
  Alcotest.(check (list string)) "current absence sends no more requests" []
    (named_requests quiet);
  Alcotest.(check bool) "current absence settles again" true
    (Infra_store.keeper_sandbox_for ~keeper:"alpha" settled.infra = Observed.absent);
  let pending, _ = observe t1 settled probe in
  let event =
    Msg.Sse_observer_handshake
      { handshake = { instance_id = "server-b"; replay = Reset Instance_changed };
        identity = None; needs_cold_resync = true }
  in
  let resync, cmds =
    Update.step ~now:t1 pending (Msg.Sse_event { epoch = pending.epoch; event })
  in
  Alcotest.(check (list string)) "cold resync coalesces the pending Sandbox read"
    [] (named_requests cmds);
  let rereading, cmds = settle_missing t2 resync in
  Alcotest.(check (list string)) "absence from before the replay gap starts a new read"
    [ "alpha" ] (named_requests cmds);
  let _, cmds = settle_missing t2 rereading in
  Alcotest.(check (list string)) "absence observed after the gap settles"
    [] (named_requests cmds)

let test_sandbox_infra_probe_reads_selected_detail_with_fleet () =
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let initial =
    { base with
      nav = { base.nav with workspace = Nav.Infra };
      infra = { base.infra with active_tab = Nav.Infra_sandboxes } }
  in
  let fleet = Tui_sandbox_fixture.fleet [ "alpha" ] in
  let detail : Wire_infra.keeper_sandbox_response =
    { keeper = "alpha";
      probe_state = None;
      sandbox = Wire_infra.Sandbox_docker (List.hd fleet.docker_keepers) }
  in
  let reply ~now (m : Model.t) reply =
    Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply })
  in
  let settled_fleet = Msg.Reply_sandboxes (Ok (Wire_infra.Sandboxes_fleet_ready fleet)) in
  let settled_detail =
    Msg.Reply_keeper_sandbox { keeper = "alpha"; result = Ok (Wire_infra.Keeper_sandbox_found detail) }
  in
  let fleet_error status =
    Msg.Reply_sandboxes (Error (Msg.Http_error { status; body = ""; api_error = None }))
  in
  let observe now (m : Model.t) =
    let event =
      Msg.Sse_observer_delivery
        { cursor = None;
          decoded =
            Wire_observer.Event
              (Wire_observer.Tui_dataset_changed Wire_observer.Tui_infra_sandboxes) }
    in
    Update.step ~now m (Msg.Sse_event { epoch = m.epoch; event })
  in
  let named_requests cmds =
    cmds
    |> List.filter_map
         (function
           | Cmd.Http_get { epoch; req = Cmd.Get_keeper_sandbox { keeper } } ->
               Alcotest.(check bool) "named request carries the current epoch" true
                 (Epoch.equal initial.epoch epoch);
               Some keeper
           | _ -> None)
  in
  let identified, _ = reply ~now:t0 initial settled_fleet in
  let observed, _ = reply ~now:t0 identified settled_detail in
  let pending, reads = observe t1 observed in
  let get_fleet = Cmd.Http_get { epoch = initial.epoch; req = Cmd.Get_sandboxes } in
  Alcotest.(check bool) "current Fleet read is requested" true
    (List.mem get_fleet reads);
  Alcotest.(check (list string)) "selected detail is already requested with Fleet"
    [ "alpha" ] (named_requests reads);
  let _, after_fleet = reply ~now:t2 pending settled_fleet in
  Alcotest.(check (list string)) "Fleet success coalesces the pending detail read" []
    (named_requests after_fleet);
  let failed, after_503 = reply ~now:t2 pending (fleet_error 503) in
  Alcotest.(check (option string)) "Fleet 503 keeps the previously authorized selection"
    (Some "alpha") (Model.selected_sandbox_keeper failed);
  Alcotest.(check (list string)) "Fleet 503 leaves the existing detail read in flight" []
    (named_requests after_503);
  let refreshed, _ = reply ~now:t2 failed settled_detail in
  Alcotest.(check bool) "detail settles fresh despite Fleet 503" true
    (match Infra_store.keeper_sandbox_for ~keeper:"alpha" refreshed.infra with
    | Observed.Value { freshness = Observed.Fresh; observed_at; _ } -> Clock.Mono.equal t2 observed_at
    | Observed.Value { freshness = Observed.Stale; _ } | Observed.Loading _ | Observed.Absent
    | Observed.Unreported | Observed.Failed _ -> false);
  let cold, cold_reads = observe t1 initial in
  Alcotest.(check (list string)) "cold Fleet read has no selected detail" []
    (named_requests cold_reads);
  let _, after_first_fleet = reply ~now:t2 cold settled_fleet in
  Alcotest.(check (list string)) "first Fleet success reads its newly selected detail"
    [ "alpha" ] (named_requests after_first_fleet);
  let denied, after_403 = reply ~now:t2 cold (fleet_error 403) in
  let _, denied_reads = observe t2 denied in
  Alcotest.(check (list string)) "denied Fleet with no selection emits no detail read" []
    (named_requests (after_403 @ denied_reads))

let test_sandbox_navigation_waits_for_exact_keeper () =
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let base =
    { base with
      nav = { base.nav with workspace = Nav.Infra };
      infra = Infra_store.set_tab Nav.Infra_sandboxes base.infra }
  in
  let reply_for names =
    Msg.Reply_sandboxes
      (Ok (Wire_infra.Sandboxes_fleet_ready (Tui_sandbox_fixture.fleet names)))
  in
  let reply ~now (m : Model.t) names =
    Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply = reply_for names })
  in
  let target (m : Model.t) =
    { m with infra = Infra_store.select_sandbox_by_keeper ~fleet:m.fleet "alpha" m.infra }
  in
  let named_reads commands =
    commands
    |> List.filter_map (function
         | Cmd.Http_get { req = Cmd.Get_keeper_sandbox { keeper }; _ } -> Some keeper
         | _ -> None)
  in
  let probes (m : Model.t) =
    let _, commands = Update.step ~now:t2 (identified_workspace m) (Msg.Key_event (char_key "p")) in
    commands
    |> List.filter_map (function
         | Cmd.Http_post { req = Cmd.Post_sandbox_probe { target; _ }; _ } -> Some target
         | _ -> None)
  in
  let assert_waiting (m : Model.t) commands =
    Alcotest.(check (option string)) "explicit target waits for its own row" None
      (Model.selected_sandbox_keeper m);
    Alcotest.(check bool) "list has no highlighted sandbox" true
      (Option.is_none (Infra_store.sandbox_view ~fleet:m.fleet m.infra).selected);
    Alcotest.(check (list string)) "no read for another sandbox" []
      (named_reads (commands @ View_fetches.fetches_for_current_view m));
    Alcotest.(check bool) "no named or fleet probe while waiting" true
      (List.is_empty (probes m));
    let edited, _ = Update.step ~now:t2 m (Msg.Key_event (char_key "e")) in
    Alcotest.(check bool) "no settings overlay for another target" true
      (Option.is_none edited.nav.overlay)
  in
  let no_route =
    Msg.Reply_sandboxes (Error (Msg.Http_error { status = 404; body = ""; api_error = None }))
  in
  let settle (m : Model.t) reply =
    Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply })
  in
  let roster_reads cmds =
    cmds |> List.filter (function
      | Cmd.Http_get { req = Cmd.Get_keepers_roster; _ } -> true | _ -> false)
  in
  let waiting_roster, asks = settle (target base) no_route in
  Alcotest.(check int) "an older server needs a roster when Infra opens first" 1
    (List.length (roster_reads asks));
  Alcotest.(check int) "an in-flight roster coalesces subsequent 404s" 0
    (List.length (roster_reads (snd (settle waiting_roster no_route))));
  let extras : Wire_keepers_roster.keeper_roster_extras =
    { sandbox_profiles = [ "alpha", Wire_keepers_roster.Profile_remote_ssh ];
      diagnostics = []; candle_balances_milli = []; candle_summary = None;
      turn_pulses = []; roster_total = Some 1; roster_truncated = false }
  in
  let inventory_reads ~force workspace =
    let m = { waiting_roster with nav = { waiting_roster.nav with workspace } } in
    View_fetches.fetches_for_current_view ~force m
    |> List.filter (function Cmd.Http_get { req = Cmd.Get_sandboxes; _ } -> true | _ -> false)
    |> List.length
  in
  List.iter (fun workspace ->
    Alcotest.(check int) "known missing fleet route waits for refresh"
      0 (inventory_reads ~force:false workspace);
    Alcotest.(check int) "forced refresh still tries the fleet route"
      1 (inventory_reads ~force:true workspace))
    [Nav.Pulse; Nav.Keepers; Nav.Infra];
  List.iter (fun workspace ->
    let m = { waiting_roster with nav = { waiting_roster.nav with workspace } } in
    Alcotest.(check int) "workspace navigation cannot duplicate the pending roster read"
      0 (List.length (roster_reads (View_fetches.fetches_for_current_view m))))
    [Nav.Pulse; Nav.Keepers; Nav.Infra];
  let listed, asks =
    settle waiting_roster
      (roster_reply ~started_at:t1 ~extras (Ok (roster_of [sample_keeper "alpha"])))
  in
  Alcotest.(check (list string)) "newly visible declaration requests just the named detail"
    [ "alpha" ] (named_reads asks);
  Alcotest.(check bool) "no measurements are fabricated for the declared SSH profile"
    true (Option.is_none (Infra_store.resolve_sandbox ~keeper:"alpha" listed.infra));
  let denied, _ =
    settle listed (Msg.Reply_keeper_sandbox { keeper = "alpha";
      result = Error (Msg.Http_error { status = 403; body = ""; api_error = None }) })
  in
  Alcotest.(check (list string)) "a named denial blocks automatic retries"
    [] (named_reads (View_fetches.fetches_for_current_view denied));
  let refreshing, forced = Update.step ~now:t2 denied (Msg.Key_event (char_key "r")) in
  Alcotest.(check (list string)) "explicit refresh includes the visible declaration"
    ["alpha"] (named_reads forced);
  Alcotest.(check bool) "the admitted read is pending even after the row is invalidated"
    true (Option.is_some (Infra_store.keeper_sandbox_read_for ~keeper:"alpha" refreshing.infra).pending);
  let restored, asks = reply ~now:t2 refreshing [ "alpha" ] in
  Alcotest.(check (list string)) "a restored fleet waits for the already admitted read"
    [] (named_reads asks);
  let _, asks = settle restored (Msg.Reply_keeper_sandbox
    { keeper = "alpha";
      result = Ok (Wire_infra.Keeper_sandbox_not_found { keeper = "alpha"; message = "old" }) })
  in
  Alcotest.(check (list string)) "a stale absence cannot close the refreshed read"
    ["alpha"] (named_reads asks);
  let waiting, reads = reply ~now:t0 (target base) [ "beta" ] in
  assert_waiting waiting reads;
  let warm, _ = reply ~now:t0 base [ "beta" ] in
  let targeted = target warm in
  let clamped =
    { targeted with infra = Infra_store.move_selection ~max_detail_scroll:(lazy 0) ~fleet:targeted.fleet ~delta:0 targeted.infra }
  in
  assert_waiting clamped [];
  let missing =
    { waiting with infra =
        waiting.infra
        |> Infra_store.set_keeper_sandbox ~keeper:"alpha" Observed.absent
        |> Infra_store.set_keeper_sandbox ~keeper:"other" Observed.absent }
  in
  let returned, requests = reply ~now:t1 missing [ "beta"; "alpha" ] in
  Alcotest.(check (list string)) "newly reported Keeper reopens only its own absent detail"
    [ "alpha" ] (named_reads requests);
  Alcotest.(check bool) "unlisted Keeper stays absent" true
    (Infra_store.keeper_sandbox_for ~keeper:"other" returned.infra = Observed.absent);
  let keeper_view =
    { missing with
      nav = { missing.nav with workspace = Nav.Keepers };
      fleet =
        missing.fleet
        |> Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper "alpha" ]
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox }
  in
  let _, asks = reply ~now:t1 keeper_view [ "beta"; "alpha" ] in
  Alcotest.(check (list string)) "visible Keeper also reopens its absent detail"
    [ "alpha" ] (named_reads asks);
  let pending =
    { waiting with infra = Infra_store.request_keeper_sandbox ~now:t0 ~keeper:"alpha" waiting.infra }
  in
  let joined, asks = reply ~now:t1 pending [ "beta"; "alpha" ] in
  Alcotest.(check (list string)) "the older request is still in flight" [] (named_reads asks);
  let detail (m : Model.t) result =
    let reply = Msg.Reply_keeper_sandbox { keeper = "alpha"; result = Ok result } in
    Update.step ~now:t2 m (Msg.Http_reply { epoch = m.epoch; reply })
  in
  let _, asks =
    detail joined (Wire_infra.Keeper_sandbox_not_found { keeper = "alpha"; message = "old" })
  in
  Alcotest.(check (list string)) "older absence cannot suppress the new binding"
    [ "alpha" ] (named_reads asks);
  let snapshot = Option.get (Infra_store.sandbox_snapshot joined.infra) in
  let row = List.find (fun (d : Wire_infra.docker_keeper) -> d.keeper = "alpha") snapshot.docker_keepers in
  let found row = Wire_infra.Keeper_sandbox_found
      { keeper = "alpha"; probe_state = None; sandbox = Wire_infra.Sandbox_docker row }
  in
  let confirmed, asks = detail joined (found row) in
  Alcotest.(check (list string)) "matching answer needs no second fetch" [] (named_reads asks);
  let previous = { row with network_mode =
    (match row.network_mode with
     | Wire_infra.Net_inherit -> Wire_infra.Net_none
     | Wire_infra.Net_none | Wire_infra.Net_policy -> Wire_infra.Net_inherit) }
  in
  let replaced, asks = detail joined (found previous) in
  Alcotest.(check (list string)) "changed binding reads again" [ "alpha" ] (named_reads asks);
  Alcotest.(check bool) "late details cannot replace the reported assignment" true
    (match Infra_store.resolve_sandbox ~keeper:"alpha" replaced.infra with
     | Some (Wire_infra.Sandbox_docker d, Some Infra_store.Fleet_snapshot) ->
         d.network_mode = row.network_mode
     | None | Some _ -> false);
  let unchanged, asks = reply ~now:t2 confirmed [ "beta"; "alpha" ] in
  Alcotest.(check (list string)) "same assignment keeps fresh detail" [] (named_reads asks);
  let moved = { snapshot with docker_keepers = [previous]; docker_keepers_count = 1 } in
  let _, asks =
    Update.step ~now:t2 unchanged
      (Msg.Http_reply { epoch = unchanged.epoch;
                        reply = Msg.Reply_sandboxes (Ok (Wire_infra.Sandboxes_fleet_ready moved)) })
  in
  Alcotest.(check (list string)) "replacement retires obsolete detail" [ "alpha" ] (named_reads asks);
  let latest =
    Wire_infra.Keeper_sandbox_found
      { keeper = "alpha"; probe_state = Some (Wire_infra.Probe_fresh 20.);
        sandbox = Wire_infra.Sandbox_docker previous }
  in
  let recent_detail, _ = detail waiting latest in
  let earlier = { snapshot with probe_state = Wire_infra.Probe_fresh 10. } in
  let retained, asks =
    Update.step ~now:t2 recent_detail
      (Msg.Http_reply { epoch = recent_detail.epoch;
                        reply = Msg.Reply_sandboxes (Ok (Wire_infra.Sandboxes_fleet_ready earlier)) })
  in
  Alcotest.(check (list string)) "older inventory does not invalidate a newer server probe" []
    (named_reads asks);
  Alcotest.(check bool) "most recent measured assignment survives" true
    (match Infra_store.resolve_sandbox ~keeper:"alpha" retained.infra with
     | Some (Wire_infra.Sandbox_docker d, None) -> d.network_mode = previous.network_mode
     | None | Some _ -> false);
  let report ~now (m : Model.t) snapshot =
    let reply = Msg.Reply_sandboxes (Ok (Wire_infra.Sandboxes_fleet_ready snapshot)) in
    Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply })
  in
  let measured = { snapshot with probe_state = Wire_infra.Probe_fresh 30. } in
  let in_flight, _ = report ~now:t0 (target base) earlier in
  let newer, _ = report ~now:t1 in_flight measured in
  let _, asks = detail newer latest in
  Alcotest.(check (list string)) "an older assignment cannot displace a newer identical fleet"
    [ "alpha" ] (named_reads asks);
  let same_assignment =
    Wire_infra.Keeper_sandbox_found
      { keeper = "alpha"; probe_state = Some (Wire_infra.Probe_fresh 20.);
        sandbox = Wire_infra.Sandbox_docker row }
  in
  let newer_row, asks = detail newer same_assignment in
  Alcotest.(check (list string)) "a matching measured reply needs no second request"
    [] (named_reads asks);
  Alcotest.(check bool) "metrics from the later probe have precedence on the same assignment"
    true (match Infra_store.resolve_sandbox ~keeper:"alpha" newer_row.infra with
       | Some (_, Some Infra_store.Fleet_snapshot) -> true
       | Some _ | None -> false);
  let no_fleet, _ = settle newer_row no_route in
  Alcotest.(check bool) "losing a newer fleet leaves an older named detail stale"
    true (Observed.is_stale (Infra_store.keeper_sandbox_for ~keeper:"alpha" no_fleet.infra));
  let roster_with_detail, _ = detail listed same_assignment in
  let roster_with_detail =
    { roster_with_detail with
      infra = Infra_store.invalidate_sandbox_list roster_with_detail.infra }
  in
  let _, repeated = settle roster_with_detail no_route in
  Alcotest.(check (list string)) "a repeated missing route keeps the independent observation"
    [] (named_reads repeated);
  let changed_profile, asks =
    settle roster_with_detail
      (roster_reply ~started_at:t2
         ~extras:{ extras with sandbox_profiles = [ "alpha", Wire_keepers_roster.Profile_microvm ] }
         (Ok (roster_of [sample_keeper "alpha"])))
  in
  Alcotest.(check bool) "a changed declaration marks a retained observation stale" true
    (Observed.is_stale (Infra_store.keeper_sandbox_for ~keeper:"alpha" changed_profile.infra));
  Alcotest.(check (list string)) "a profile switch on the same selected name refreshes detail"
    [ "alpha" ] (named_reads asks);
  let after_observation, asks = detail changed_profile same_assignment in
  Alcotest.(check (list string)) "a named observation may differ from the declaration"
    [] (named_reads asks);
  Alcotest.(check bool) "the independent observation takes precedence" true
    (match Infra_store.resolve_sandbox ~keeper:"alpha" after_observation.infra with
     | Some (Wire_infra.Sandbox_docker _, None) -> true
     | Some _ | None -> false);
  let filtered_name (m : Model.t) query =
    Model.selected_sandbox_keeper { m with infra = Infra_store.set_filter query m.infra }
  in
  Alcotest.(check (option string)) "filter includes the actual detail over the declared profile"
    (Some "alpha") (filtered_name after_observation "docker");
  Alcotest.(check (option string)) "filter excludes the superseded profile"
    None (filtered_name after_observation "microvm");
  let ssh_detail =
    Wire_infra.Keeper_sandbox_found
        { keeper = "alpha"; probe_state = Some (Wire_infra.Probe_fresh 20.);
          sandbox = Wire_infra.Sandbox_ssh_unbound
            { keeper = "alpha"; backend = "remote_ssh"; remote_endpoint = Some "lab-a";
              binding_state = Masc_tui_protocol.Sandboxes_graphql_t.Sb_endpoint_unknown;
              metrics_24h = row.metrics_24h } }
  in
  let moved, _ = detail in_flight ssh_detail in
  let alpha_first, _ = reply ~now:t0 base [ "alpha"; "beta" ] in
  let _, commands = Nav_filter.set_active_filter_query "beta" alpha_first in
  Alcotest.(check (list string)) "filter change follows the new selection"
    [ "beta" ] (named_reads commands);
  let docker_view, commands = Nav_filter.set_active_filter_query "docker" alpha_first in
  Alcotest.(check (list string)) "selection already pending" [] (named_reads commands);
  let _, commands = detail docker_view ssh_detail in
  Alcotest.(check (list string)) "late detail changing filtered membership follows the new selection"
    [ "beta" ] (named_reads commands);
  List.iter (fun query ->
    Alcotest.(check (option string)) "filter follows the latest measured assignment"
      (Some "alpha") (filtered_name moved query))
    ["ssh"; "lab-a"];
  let failed, _ = detail moved (Wire_infra.Keeper_sandbox_unavailable { message = "offline" }) in
  Alcotest.(check bool) "the selected assignment stays historical after a failed read"
    true (match (Infra_store.sandbox_view ~fleet:failed.fleet failed.infra).selected with
          | Some (_, Infra_store.Retained (Wire_infra.Sandbox_ssh_unbound _)) -> true
          | Some _ | None -> false);
  Alcotest.(check bool) "the old inventory backend cannot select the changed Keeper"
    true (filtered_name moved "docker" <> Some "alpha");
  let errored = Wire_infra.Probe_error { measured_at_unix = 20.; detail = "probe failed" } in
  let stale_fleet = { snapshot with probe_state = errored } in
  let current, _ = detail in_flight same_assignment in
  let failed_after, _ = report ~now:t2 current stale_fleet in
  let failed_before, _ = report ~now:t1 in_flight stale_fleet in
  let failed_late, _ = detail failed_before same_assignment in
  let named_failed, _ =
    detail listed
      (Wire_infra.Keeper_sandbox_found
        { keeper = "alpha"; probe_state = Some errored; sandbox = Wire_infra.Sandbox_docker row })
  in
  let retained (m : Model.t) =
    match Infra_store.observed_sandbox_row ~keeper:"alpha" m.infra with
    | Some (Infra_store.Retained _) -> true
    | Some _ | None -> false
  in
  List.iter (fun m ->
    Alcotest.(check bool) "a probe error at the retained timestamp stays historical" true
      (retained m)) [ failed_after; failed_late; named_failed ];
  let after_loss, _ = settle failed_after no_route in
  Alcotest.(check bool) "losing the fleet cannot revive a known failed probe" true
    (retained after_loss);
  let after_denial, _ = settle failed_late
      (Msg.Reply_sandboxes (Error (Msg.Http_error { status = 403; body = ""; api_error = None })))
  in
  Alcotest.(check bool) "fleet denial cannot make independent old data current" true
    (retained after_denial);
  let current_lost, _ = settle current no_route in
  Alcotest.(check bool) "an independent newer named observation survives route loss" false
    (retained current_lost);
  let newest =
    Wire_infra.Keeper_sandbox_found
      { keeper = "alpha"; probe_state = Some (Wire_infra.Probe_fresh 40.);
        sandbox = Wire_infra.Sandbox_docker row }
  in
  List.iter (fun status ->
    let lost, _ = settle failed_before
        (Msg.Reply_sandboxes (Error (Msg.Http_error { status; body = ""; api_error = None })))
    in
    let late, _ = detail lost same_assignment in
    Alcotest.(check bool) "route loss cannot revive a pending reading of the failed probe"
      true (retained late);
    let fresh, _ = detail lost newest in
    Alcotest.(check bool) "a newer reading stays current even across route loss"
      false (retained fresh)) [404; 403];
  let later, _ = detail failed_after newest in
  Alcotest.(check bool) "a later measurement supersedes the old probe error" false
    (retained later);
  let not_found = Wire_infra.Keeper_sandbox_not_found { keeper = "alpha"; message = "old" } in
  let _, asks = detail newer not_found in
  Alcotest.(check (list string)) "an older absence races a newer identical fleet"
    [ "alpha" ] (named_reads asks);
  let absent, _ = detail in_flight not_found in
  let _, asks = report ~now:t2 absent earlier in
  Alcotest.(check (list string)) "re-reading the same probe does not reopen absence"
    [] (named_reads asks);
  let _, asks = report ~now:t2 absent measured in
  Alcotest.(check (list string)) "a new probe reopens a previously absent assignment"
    [ "alpha" ] (named_reads asks);
  let no_rows = { measured with docker_keepers = []; docker_keepers_count = 0 } in
  let named_first, _ = detail base latest in
  let gone, _ = report ~now:t2 named_first no_rows in
  Alcotest.(check bool) "the first measured inventory can retire a named detail"
    true (Option.is_none (Infra_store.resolve_sandbox ~keeper:"alpha" gone.infra));
  let before = { no_rows with probe_state = Wire_infra.Probe_fresh 10. } in
  let still_there, _ = report ~now:t2 named_first before in
  Alcotest.(check bool) "older missing rows cannot retire a newer assignment"
    true (Option.is_some (Infra_store.resolve_sandbox ~keeper:"alpha" still_there.infra));
  let also_gone, _ = report ~now:t2 still_there no_rows in
  Alcotest.(check bool) "a later absence reaches a detail missing in both inventories"
    true (Option.is_none (Infra_store.resolve_sandbox ~keeper:"alpha" also_gone.infra));
  let available, reads = reply ~now:t1 waiting [ "beta"; "alpha" ] in
  Alcotest.(check (option string)) "matching row becomes selected" (Some "alpha")
    (Model.selected_sandbox_keeper available);
  Alcotest.(check (list string)) "only the intended detail is fetched" [ "alpha" ]
    (named_reads reads);
  Alcotest.(check bool) "probe runs on the intended keeper" true
    (probes available = [ Wire_sandbox_probe.Keeper "alpha" ]);
  let disappeared, reads = reply ~now:t2 available [ "beta" ] in
  assert_waiting disappeared reads;
  let browsing =
    { disappeared with infra = Infra_store.move_selection ~max_detail_scroll:(lazy 0) ~fleet:disappeared.fleet ~delta:1 disappeared.infra }
  in
  Alcotest.(check (option string)) "explicit movement selects a browse row" (Some "beta")
    (Model.selected_sandbox_keeper browsing);
  Alcotest.(check bool) "probe follows the selected browse row" true
    (probes browsing = [ Wire_sandbox_probe.Keeper "beta" ]);
  let observe m keeper =
    settle m (Msg.Reply_sandbox_probe
      (Ok (Wire_sandbox_probe.Keeper_observed { keeper; measured_at = 90001. })))
  in
  let _, late = observe browsing "alpha" in
  Alcotest.(check bool) "a late measurement cannot probe or reread another row"
    false (List.exists (function
      | Cmd.Http_post _ | Cmd.Http_get { req = (Cmd.Get_sandboxes | Cmd.Get_keeper_sandbox _); _ } -> true
      | _ -> false) late);
  let known = { browsing with infra =
      Infra_store.set_keeper_sandbox ~keeper:"beta" Observed.absent browsing.infra } in
  let observed, refresh = observe known "beta" in
  Alcotest.(check (list string)) "a named result supersedes absence" ["beta"] (named_reads refresh);
  Alcotest.(check bool) "individual refresh preserves the fleet" true
    (known.infra.sandboxes == observed.infra.sandboxes && not (Cmd.reads Cmd.Get_sandboxes refresh));
  let joined, waiting = observe observed "beta" in
  Alcotest.(check (list string)) "the pending detail read is not duplicated" [] (named_reads waiting);
  let _, next = settle joined (Msg.Reply_keeper_sandbox {
    keeper = "beta"; result = Ok (Wire_infra.Keeper_sandbox_not_found { keeper = "beta"; message = "older" }) }) in
  Alcotest.(check (list string)) "an older absence cannot suppress the newer reading" ["beta"] (named_reads next)

(* Infra > Repos lists the selected repository's activity and nothing else:
   an answer or a failure for another repository is dropped, and moving the
   cursor to another repository waits for that repository's own answer. *)
let test_infra_changes_follow_the_selected_repository () =
  let repo id ~keepers : Wire_infra.repository =
    {
      id;
      name = id;
      url = "https://example.invalid/" ^ id;
      resolved_local_path = "/srv/repos/" ^ id;
      default_branch = Some "main";
      status = Wire_infra.Repo_active;
      keepers;
      auto_sync = false;
      pulls = Pulls_not_read;
    }
  in
  let listed repositories : Wire_infra.repository_list =
    { repositories; reader_problem = None; repositories_error = None }
  in
  let change ~path ~keeper : Wire_infra.file_change =
    {
      path;
      keeper;
      turn_ref = None;
      change =
        Wire_infra.Change_edit
          { before = "a\nb"; after = "a\nc"; replace_all = false };
      line_evidence =
        Some
          (Wire_infra.Edit_ranges
             [
               {
                 old_range = { start_line = 7; end_line = 8 };
                 new_range = Some { start_line = 7; end_line = 8 };
               };
             ]);
      succeeded = true;
    }
  in
  let activity changes : Wire_infra.repository_activity =
    { window_hours = 24.0; changes; incomplete = 0; unattributed = 0 }
  in
  let paths inf =
    List.map
      (fun (fc : Wire_infra.file_change) -> fc.path)
      (Infra_store.repo_changes inf)
  in
  let is_waiting inf =
    match Infra_store.selected_repo_activity inf with
    | Some (_, Observed.Loading _) -> true
    | Some
        ( _,
          ( Observed.Value _ | Observed.Absent | Observed.Unreported
          | Observed.Failed _ ) )
    | None ->
        false
  in
  let has_no_answer inf =
    match Infra_store.selected_repo_activity inf with
    | Some (_, Observed.Unreported) -> true
    | Some
        ( _,
          ( Observed.Value _ | Observed.Absent | Observed.Loading _
          | Observed.Failed _ ) )
    | None ->
        false
  in
  let masc_answer =
    activity
      [ change ~path:"lib/a.ml" ~keeper:"alpha"; change ~path:"lib/b.ml" ~keeper:"beta" ]
  in
  let docs_answer = activity [ change ~path:"README.md" ~keeper:"gamma" ] in
  let inf0 =
    Infra_store.empty
    |> Infra_store.set_tab Nav.Infra_repos_changes
    |> Infra_store.apply_repositories ~observed_at:t0
         (listed
            [ repo "masc" ~keepers:[ "alpha"; "beta" ]; repo "docs" ~keepers:[] ])
  in
  let inf_other =
    Infra_store.apply_repo_activity ~repo_id:"docs" ~observed_at:t0 docs_answer
      inf0
  in
  Alcotest.(check (list string))
    "an answer for a repository that is not selected is dropped" []
    (paths inf_other);
  let inf1 =
    Infra_store.apply_repo_activity ~repo_id:"masc" ~observed_at:t0 masc_answer
      inf_other
  in
  Alcotest.(check (list string)) "the selected repository's answer is listed"
    [ "lib/a.ml"; "lib/b.ml" ] (paths inf1);
  Alcotest.(check (list string)) "the filter narrows by keeper"
    [ "lib/b.ml" ]
    (paths (Infra_store.set_filter "beta" inf1));
  Alcotest.(check (list string))
    "filtering by repository URL keeps all changes of the matched repo visible"
    [ "lib/a.ml"; "lib/b.ml" ]
    (paths (Infra_store.set_filter "example.invalid" inf1));
  Alcotest.(check (list string))
    "filtering by repository name keeps all changes of the matched repo visible"
    [ "lib/a.ml"; "lib/b.ml" ]
    (paths (Infra_store.set_filter "masc" inf1));
  Alcotest.(check (list string))
    "filtering by changed file path keeps the repo selected and narrows changes"
    [ "lib/a.ml" ]
    (paths (Infra_store.set_filter "lib/a.ml" inf1));
  let inf_with_idle =
    Infra_store.apply_repositories ~observed_at:t0
      (listed [ repo "masc" ~keepers:[ "alpha"; "beta"; "idle" ] ])
      inf1
  in
  Alcotest.(check (list string))
    "filtering by an idle keeper in repo.keepers reports no matching changes"
    []
    (paths (Infra_store.set_filter "idle" inf_with_idle));
  Alcotest.(check (list (pair (option int) (option int))))
    "the preview is numbered from the recorded range"
    [ (Some 7, Some 7); (Some 8, None); (None, Some 8) ]
    (match Infra_store.selected_change inf1 with
     | Some fc ->
         List.map
           (fun (n : Masc_tui_ui.Diff.numbered) -> (n.old_line, n.new_line))
           (Infra_store.change_preview_rows fc)
     | None -> []);
  let inf2 = Infra_store.move_selection ~max_detail_scroll:(lazy 0) ~fleet:Fleet_state.empty ~pane_index:0 ~delta:1 inf1 in
  Alcotest.(check (option string)) "the cursor is on docs" (Some "docs")
    (Option.map
       (fun (r : Wire_infra.repository) -> r.id)
       (Infra_store.selected_repository inf2));
  Alcotest.(check (list string))
    "moving to another repository hides the previous answer" []
    (paths inf2);
  Alcotest.(check bool)
    "the moved-to repository has no answer until its read goes out" true
    (has_no_answer inf2);
  let inf3 =
    Infra_store.request_repo_activity ~repo_id:"docs" inf2
    |> Infra_store.apply_repo_activity ~repo_id:"masc" ~observed_at:t1
         masc_answer
    |> Infra_store.fail_repo_activity ~repo_id:"masc"
         (Observed.settle
            (Observed.answer_failed (Observed.failure ~reason:"HTTP 503" ~retryable:true ~at:t1)))
  in
  Alcotest.(check (list string))
    "a late answer for the previous repository is dropped" [] (paths inf3);
  Alcotest.(check bool) "a failure for the previous repository is dropped"
    true (has_no_answer inf3);
  let inf4 =
    Infra_store.apply_repo_activity ~repo_id:"docs" ~observed_at:t1 docs_answer
      inf3
  in
  Alcotest.(check (list string)) "the moved-to repository's answer is listed"
    [ "README.md" ] (paths inf4);
  (* Typing into the Repos filter can move the cursor too. *)
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let on_repos =
    { m0 with nav = { m0.nav with workspace = Nav.Infra }; infra = inf1 }
  in
  let activity_gets cmds =
    List.filter_map
      (function
        | Cmd.Http_get { req = Cmd.Get_repository_activity { repo_id }; _ } ->
            Some repo_id
        | _ -> None)
      cmds
  in
  let m_docs, cmds_docs = Nav_filter.set_active_filter_query "docs" on_repos in
  Alcotest.(check (list string))
    "a filter that moves the cursor asks for that repository's activity"
    [ "docs" ] (activity_gets cmds_docs);
  Alcotest.(check bool) "the changes panel has no answer for docs yet" true
    (has_no_answer m_docs.infra);
  let m_docs_sent, cmds_docs_sent =
    Update.step ~now:t1 m_docs
      (Msg.Http_reply
         {
           epoch = m_docs.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "refresh";
                 ack_scope = Msg.Ack_refresh_view;
                 for_modal = None;
                 result = Ok ();
               };
         })
  in
  Alcotest.(check (list string)) "a refresh sends the docs read"
    [ "docs" ] (activity_gets cmds_docs_sent);
  Alcotest.(check bool) "once its read is sent, the changes panel waits for docs"
    true (is_waiting m_docs_sent.infra);
  (* A repositories reply can move the cursor without pointing the panel. *)
  let m_moved, cmds_moved =
    Update.step ~now:t1 { on_repos with infra = inf2 }
      (Msg.Http_reply
         {
           epoch = on_repos.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "refresh";
                 ack_scope = Msg.Ack_refresh_view;
                 for_modal = None;
                 result = Ok ();
               };
         })
  in
  Alcotest.(check (list string)) "the moved-to repository is read"
    [ "docs" ] (activity_gets cmds_moved);
  Alcotest.(check (list string))
    "the panel keeps masc's answer while the docs read is out"
    [ "lib/a.ml"; "lib/b.ml" ]
    (paths (Infra_store.move_selection ~max_detail_scroll:(lazy 0) ~fleet:Fleet_state.empty ~pane_index:0 ~delta:(-1) m_moved.infra));
  let _, cmds_doc = Nav_filter.set_active_filter_query "doc" m_docs in
  Alcotest.(check (list string))
    "a filter edit that keeps the cursor asks for nothing" []
    (activity_gets cmds_doc)

(* The TUI draws host storage from the sandbox list on every screen, so a
   host disk change reads the list on any screen; a sandbox change reads it
   only on Infra. Keeper sandbox details carry no disk. *)
let test_host_disk_rereads_infra_sandboxes () =
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let base, _ =
    Update.step ~now:t0 initial
      (Msg.Http_reply
         { epoch = initial.epoch;
           reply = roster_reply (Ok (roster_of [ sample_keeper "alpha" ])) })
  in
  let alpha_sandbox : Wire_infra.keeper_sandbox_response =
    {
      keeper = "alpha";
      probe_state = None;
      sandbox =
        Wire_infra.Sandbox_docker
          {
            keeper = "alpha";
            backend = "docker";
            network_mode = Wire_infra.Net_none;
            metrics_24h = Tui_sandbox_fixture.idle;
          };
    }
  in
  let on workspace = { base with nav = { base.nav with workspace } } in
  let announce fields (model : Model.t) =
    let delivery =
      Wire_observer.decode_frame
        { id = None; data = Yojson.Safe.to_string (`Assoc fields) }
    in
    Update.step ~now:t1 model
      (Msg.Sse_event { epoch = model.epoch; event = Msg.Sse_observer_delivery delivery })
  in
  let host_disk_changed =
    announce
      [ "type", `String "dashboard_observation_changed";
        "topic", `String "host_disk"; "scope", `String "workspace" ]
  in
  let sandboxes_changed =
    announce
      [ "type", `String "tui_v2_dataset_changed"; "dataset", `String "infra_sandboxes" ]
  in
  let reads_sandboxes cmds =
    List.exists
      (function Cmd.Http_get { req = Cmd.Get_sandboxes; _ } -> true | _ -> false)
      cmds
  in
  let reads_alpha_sandbox cmds =
    List.exists
      (function
        | Cmd.Http_get { req = Cmd.Get_keeper_sandbox { keeper }; _ } ->
            String.equal keeper "alpha"
        | _ -> false)
      cmds
  in
  (* The top rail draws the disk on every screen. *)
  List.iter
    (fun workspace ->
      Alcotest.(check bool) "a host disk change reads the sandbox list on any screen" true
        (reads_sandboxes (snd (host_disk_changed (on workspace)))))
    [ Nav.Pulse; Nav.Work; Nav.Keepers; Nav.Knowledge; Nav.Runtime; Nav.Infra ];
  Alcotest.(check bool) "a sandbox change reads the list only on Infra" false
    (reads_sandboxes (snd (sandboxes_changed (on Nav.Work))));
  let on_alpha_sandbox =
    let m = on Nav.Keepers in
    { m with
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox m.fleet;
      infra =
        Infra_store.set_keeper_sandbox ~keeper:"alpha"
          (Observed.known ~observed_at:t0 alpha_sandbox) m.infra }
  in
  Alcotest.(check bool) "a sandbox change reads alpha's sandbox again" true
    (reads_alpha_sandbox (snd (sandboxes_changed on_alpha_sandbox)));
  let after_disk, disk_cmds = host_disk_changed on_alpha_sandbox in
  Alcotest.(check bool) "a host disk change does not: the Keeper detail has no disk" false
    (reads_alpha_sandbox disk_cmds);
  Alcotest.(check bool) "and alpha's sandbox stays fresh" false
    (Observed.is_stale (Infra_store.keeper_sandbox_for ~keeper:"alpha" after_disk.infra))

let test_the_copy_of_an_event_is_what_its_detail_shows () =
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let event : Infra_store.activity_row =
    {
      at_unix = 1.0;
      kind = Infra_store.Activity_other;
      keeper = Some "alpha";
      summary = "asked with Bearer secret_tok_999";
      detail = Some "and again Bearer secret_tok_999";
    }
  in
  let m =
    {
      m with
      nav = { m.nav with workspace = Nav.Infra };
      infra =
        Infra_store.empty
        |> Infra_store.set_tab Nav.Infra_activity_logs
        |> Infra_store.push_activity event;
    }
  in
  let _, cmds = Update.execute_action ~now:t1 m Masc_tui_keymap.Keymap.Copy_selected in
  let shown =
    Timeline_text.rows ~width:80 ~fold:Model.Fold_expanded
      (Infra_store.Entry_event event)
    |> List.filter_map (function
         | Timeline_text.Message text | Timeline_text.Detail text -> Some text
         | Timeline_text.Field _ | Timeline_text.Blank | Timeline_text.Section _
         | Timeline_text.Attribute _ | Timeline_text.Folded _ ->
             None)
  in
  Alcotest.(check (list string)) "copied" [ String.concat "\n" shown ]
    (List.filter_map
       (function Cmd.Copy_clipboard text -> Some text | _ -> None)
       cmds);
  Alcotest.(check bool) "the token is in neither" false
    (List.exists (Text_util.contains_ci ~needle:"secret_tok_999") shown)

(* A long secret takes many rows as sent and one word as drawn. The detail
   scrolls over the rows it draws, so it ends where the same log would end had
   the server hidden the secret itself. *)
let test_a_hidden_secret_does_not_lengthen_the_detail () =
  let m = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:30 () in
  let log message : Wire_infra.system_log_entry =
    { seq = 1
    ; ts = "2026-12-26T00:00:00Z"
    ; level = Wire_infra.Log_info
    ; source = "keeper"
    ; module_name = "http"
    ; message
    ; keeper = Some "alpha"
    ; turn_id = None
    ; category = None
    ; details = `Null
    }
  in
  let scrolls_to log =
    Infra_scroll_limits.infra_detail_max_scroll
      { m with
        nav = { m.nav with workspace = Nav.Infra; pane_index = 1 }
      ; infra =
          Infra_store.empty
          |> Infra_store.set_tab Nav.Infra_activity_logs
          |> Infra_store.apply_log_snapshot [ log ]
      }
  in
  let sent =
    log
      (Printf.sprintf "refused Bearer secret_%s %s" (String.make 4_000 'x')
         (String.concat " " (List.init 600 (Printf.sprintf "word%d"))))
  in
  let hidden = log (Timeline_text.message (Infra_store.Entry_log sent)) in
  Alcotest.(check bool) "the detail is longer than its pane" true (scrolls_to hidden > 0);
  Alcotest.(check int) "it ends at the last drawn row" (scrolls_to hidden) (scrolls_to sent)

(* Most log lines are at the info level, so the newest of every level hold few of the ones
   a level filter is for. The filter reads its own, and they stay its own: other screens
   show the lines of every level. *)
let test_a_log_filter_has_lines_of_its_own () =
  let line ?(level = Wire_infra.Log_info) seq : Wire_infra.system_log_entry =
    { seq
    ; ts = "2026-12-26T00:00:00Z"
    ; level
    ; source = "server"
    ; module_name = "http"
    ; message = "line"
    ; keeper = Some "alpha"
    ; turn_id = None
    ; category = None
    ; details = `Null
    }
  in
  let error = line ~level:Wire_infra.Log_error in
  let answer ?level lines (m : Model.t) =
    fst
      (Update.step ~now:t1 m
         (Msg.Http_reply
            { epoch = m.epoch; reply = Msg.Reply_system_logs { level; result = Ok lines } }))
  in
  let streams ?(reset = false) entries (m : Model.t) =
    Update.step ~now:t1 m
      (Msg.Sse_event { epoch = m.epoch; event = Msg.Sse_log_frame { reset; entries } })
  in
  let levels_read cmds =
    List.filter_map
      (function
        | Cmd.Http_get { req = Cmd.Get_system_logs { level; _ }; _ } -> Some level
        | _ -> None)
      cmds
  in
  let rec filter_to_errors (m : Model.t) =
    let next, cmds = Update.step ~now:t1 m (Msg.Key_event (char_key " ")) in
    match Infra_store.log_level next.infra with
    | Some Wire_infra.Log_error -> (next, cmds)
    | Some (Wire_infra.Log_debug | Wire_infra.Log_info | Wire_infra.Log_warn) ->
        filter_to_errors next
    | None -> Alcotest.fail "no press filters to errors"
  in
  let seqs = List.map (fun (entry : Wire_infra.system_log_entry) -> entry.seq) in
  let check_lines what expected (m : Model.t) =
    Alcotest.(check (list int)) what expected (seqs (Infra_store.visible_logs m.infra))
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let every_level =
    answer [ line 903; error 902; line 901 ]
      { m0 with
        nav = { m0.nav with workspace = Nav.Infra }
      ; infra = Infra_store.set_tab Nav.Infra_activity_logs m0.infra
      }
  in
  let filtered, cmds = filter_to_errors every_level in
  Alcotest.(check bool) "the filter reads its level" true
    (levels_read cmds = [ Some Wire_infra.Log_error ]);
  check_lines "until then it shows what the tab has" [ 902 ] filtered;
  let older = answer ~level:Wire_infra.Log_error [ error 902; error 40; error 7 ] filtered in
  check_lines "its answer reaches further back" [ 902; 40; 7 ] older;
  Alcotest.(check (list int)) "the lines of every level stay" [ 903; 902; 901 ]
    (seqs older.infra.logs);
  check_lines "the answer to another filter is left out" [ 902; 40; 7 ]
    (answer ~level:Wire_infra.Log_warn [ line ~level:Wire_infra.Log_warn 5 ] older);
  let busy, _ =
    streams (List.init Infra_store.max_logs (fun i -> line (2000 - i))) older
  in
  check_lines "newer lines of other levels push none of them out" [ 902; 40; 7 ] busy;
  let failed, _ = streams [ error 2001 ] busy in
  check_lines "a new line it lets through goes on top" [ 2001; 902; 40; 7 ] failed;
  let restarted, cmds = streams ~reset:true [ line 1; line 0 ] failed in
  Alcotest.(check bool) "a stream that starts over makes it read again" true
    (levels_read cmds = [ Some Wire_infra.Log_error ]);
  check_lines "and it keeps its lines until the answer" [ 2001; 902; 40; 7 ] restarted;
  let off, cmds = Update.step ~now:t1 older (Msg.Key_event (char_key " ")) in
  Alcotest.(check bool) "without a filter there is nothing to read" true
    (levels_read cmds = []);
  check_lines "every level is there again" [ 903; 902; 901 ] off

let suites =
  [ ( "infra"
    , [ Alcotest.test_case "Sandbox fleet denial clears cached selection"
            `Quick test_sandbox_fleet_denial_clears_selected_rows
      ; Alcotest.test_case "A Sandbox probe reopens visible named absence once"
            `Quick test_sandbox_probe_reopens_named_absence
      ; Alcotest.test_case "Infra Sandbox probe reads selected detail independently of Fleet"
            `Quick test_sandbox_infra_probe_reads_selected_detail_with_fleet
      ; Alcotest.test_case "Sandbox navigation waits for the exact Keeper"
            `Quick test_sandbox_navigation_waits_for_exact_keeper
      ; Alcotest.test_case "Infra changes follow the selected repository"
            `Quick test_infra_changes_follow_the_selected_repository
      ; Alcotest.test_case "a host disk change reads the Infra sandboxes again"
            `Quick test_host_disk_rereads_infra_sandboxes
      ; Alcotest.test_case "the copy of an event is what its detail shows"
            `Quick test_the_copy_of_an_event_is_what_its_detail_shows
      ; Alcotest.test_case "a hidden secret does not lengthen the detail"
            `Quick test_a_hidden_secret_does_not_lengthen_the_detail
      ; Alcotest.test_case "a log filter has lines of its own" `Quick
            test_a_log_filter_has_lines_of_its_own
      ; Alcotest.test_case
            "Infra_store @keeper activity log filter and off-tab sync" `Quick
            (fun () ->
              let mk_log ~seq ~keeper ~message : Wire_infra.system_log_entry =
                {
                  seq;
                  ts = "2026-12-07T00:00:00Z";
                  level = Wire_infra.Log_info;
                  source = "keeper";
                  module_name = "test";
                  message;
                  keeper = Some keeper;
                  turn_id = None;
                  category = None;
                  details = `Null;
                }
              in
              let entries =
                [
                  mk_log ~seq:1 ~keeper:"alice" ~message:"request timeout";
                  mk_log ~seq:2 ~keeper:"ALICE" ~message:"heartbeat ok";
                  mk_log ~seq:3 ~keeper:"bob" ~message:"request timeout";
                ]
              in
              let other =
                { (mk_log ~seq:4 ~keeper:"bob" ~message:"report") with
                  module_name = "docker"; source = "sandbox" }
              in
              let unattributed = { other with seq = 5; keeper = None } in
              let with_events =
                { (Infra_store.apply_log_snapshot (other :: unattributed :: entries) Infra_store.empty)
                  with activity_events =
                    [ { Infra_store.at_unix = 1_800_000_000.; keeper = Some "alice";
                        kind = Infra_store.Activity_tool_call; summary = "call"; detail = None } ] }
              in
              Alcotest.(check int) "a Keeper without logs cannot inherit another sandbox's events"
                0 (Infra_store.sandbox_inspector_event_count ~keeper:"missing" with_events);
              Alcotest.(check int) "sandbox inspection uses exact owner identity"
                2 (Infra_store.sandbox_inspector_event_count ~keeper:"alice" with_events);
              Alcotest.(check bool) "every retained event belongs to the requested Keeper"
                true (Infra_store.sandbox_inspector_events ~keeper:"alice" with_events
                      |> List.for_all (function
                          | Infra_store.Entry_event ev -> ev.keeper = Some "alice"
                          | Infra_store.Entry_log log -> log.keeper = Some "alice"));
              let record seq actor_kind kind : Wire_infra.activity_event_item =
                { seq; ts_ms = seq * 1000; ts_iso = "2026-12-07T00:00:00Z"; kind;
                  actor_kind; actor_id = Some "alice"; subject_id = None; tags = [];
                  payload = `Null }
              in
              let backfilled = Infra_store.apply_activity_events_backfill
                  [ record 1 (Some "agent") (Activity_event_kind.Keeper_turn Completed)
                  ; record 2 (Some "agent") (Tool_execution Keeper_in_turn_tool_executed)
                  ; record 3 (Some "keeper") (Other "board.action")
                  ; record 4 (Some "user") (Other "board.action")
                  ; record 5 (Some "agent") (Tool_execution External_tool_called)
                  ; record 6 None (Other "board.action") ] Infra_store.empty
              in
              Alcotest.(check int) "all actors remain in activity" 6
                (List.length (Infra_store.visible_activity_events backfilled));
              Alcotest.(check int) "only Keeper actors and Keeper-produced agent events are owned" 3
                (Infra_store.sandbox_inspector_event_count ~keeper:"alice" backfilled);
              let seqs s =
                List.map
                  (fun (e : Wire_infra.system_log_entry) -> e.seq)
                  (Infra_store.visible_logs s)
              in
              let s =
                Infra_store.empty
                |> Infra_store.apply_log_snapshot entries
                |> Infra_store.set_tab Nav.Infra_activity_logs
                |> Infra_store.set_filter "@Alice\ttimeout"
              in
              Alcotest.(check (option string))
                "extracts @Alice keeper filter" (Some "Alice")
                s.Infra_store.log_keeper_filter;
              Alcotest.(check string)
                "extracts residual timeout text" "timeout"
                (Infra_store.log_filter_text s);
              Alcotest.(check (list int))
                "filters case-insensitively on keeper and text" [ 1 ] (seqs s);
              let chosen =
                { (Infra_store.empty
                   |> Infra_store.apply_log_snapshot entries
                   |> Infra_store.set_tab Nav.Infra_activity_logs)
                  with selected_index = 1 }
              in
              let chosen_log (t : Infra_store.t) =
                match List.nth_opt (Infra_store.visible_timeline t) t.selected_index with
                | Some (Infra_store.Entry_log log) -> Some log.seq
                | Some (Infra_store.Entry_event _) | None -> None
              in
              Alcotest.(check (option int)) "the reader chose the second log" (Some 2)
                (chosen_log chosen);
              Alcotest.(check (option int)) "lists read again leave it chosen" (Some 2)
                (chosen_log
                   (Infra_store.apply_log_snapshot
                      (mk_log ~seq:9 ~keeper:"bob" ~message:"new" :: entries) chosen
                    |> Infra_store.apply_activity_events_backfill
                         [ record 1_900_000_000 (Some "keeper") (Other "board.action") ]));
              let s_all_alice = Infra_store.set_filter "@alice" s in
              Alcotest.(check (list int))
                "matches both alice and ALICE in seq descending order" [ 2; 1 ]
                (seqs s_all_alice);
              let s_off =
                Infra_store.empty
                |> Infra_store.apply_log_snapshot entries
                |> Infra_store.set_tab Nav.Infra_sandboxes
                |> Infra_store.set_filter "@bob"
              in
              Alcotest.(check (option string))
                "off-tab filter does not mutate log_keeper_filter" None
                s_off.Infra_store.log_keeper_filter;
              let s_on =
                Infra_store.set_tab Nav.Infra_activity_logs s_off
              in
              Alcotest.(check (option string))
                "switching to activity logs syncs @bob" (Some "bob")
                s_on.Infra_store.log_keeper_filter;
              Alcotest.(check (list int))
                "visible_logs reflects synced @bob filter" [ 3 ] (seqs s_on))
      ; Alcotest.test_case
            "workspace_search ignores stale query replies and errors"
            `Quick
            (fun () ->
              let base =
                Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()
              in
              let m0 =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Infra; pane_index = 0 };
                  infra =
                    base.infra
                    |> Infra_store.set_tab Nav.Infra_code
                    |> Infra_store.set_code_scope Wire_infra.Ws_project;
                }
              in
              let submit_search ~now query (m : Model.t) =
                let m_open, _ =
                  Nav_forms.open_inline_modal m Nav.Code_search_form
                in
                let m_filled =
                  match m_open.inline_modal with
                  | None -> Alcotest.fail "Code_search_form modal missing"
                  | Some md ->
                      let fields =
                        List.map
                          (fun (f : Model.modal_form_field) ->
                            if String.equal f.key "query" then { f with value = query }
                            else f)
                          md.fields
                      in
                      { m_open with inline_modal = Some { md with fields } }
                in
                Update.step ~now m_filled (Msg.Key_event (key Keymap.Input.Enter))
              in
              let m_foo, cmds_foo = submit_search ~now:t0 "foo" m0 in
              Alcotest.(check (option string)) "submitting foo records active_search_query"
                (Some "foo") m_foo.infra.code.active_search_query;
              Alcotest.(check bool) "submitting foo emits Get_workspace_search" true
                (List.exists
                   (function
                     | Cmd.Http_get
                         {
                           req =
                             Cmd.Get_workspace_search
                               { scope = Wire_infra.Ws_project; query = "foo"; generation = 1 };
                           _;
                         } ->
                         true
                     | _ -> false)
                   cmds_foo);
              let m_bar, cmds_bar = submit_search ~now:t1 "bar" m_foo in
              Alcotest.(check (option string)) "submitting bar updates active_search_query"
                (Some "bar") m_bar.infra.code.active_search_query;
              Alcotest.(check bool) "submitting bar emits Get_workspace_search" true
                (List.exists
                   (function
                     | Cmd.Http_get
                         {
                           req =
                             Cmd.Get_workspace_search
                               { scope = Wire_infra.Ws_project; query = "bar"; generation = 2 };
                           _;
                         } ->
                         true
                     | _ -> false)
                   cmds_bar);
              let mk_res query : Wire_infra.workspace_search_result =
                {
                  root = ".";
                  query;
                  truncated = false;
                  matches =
                    [
                      { path = "lib/a.ml"; line = 10; text = query ^ " 1" };
                      { path = "lib/b.ml"; line = 20; text = query ^ " 2" };
                    ];
                }
              in
              let err_500 =
                Msg.Http_error { status = 500; body = "search failed"; api_error = None }
              in
              (* Stale foo Error arriving while bar is STILL in flight leaves bar Loading
                 and preserves active_search_query = Some "bar" so bar's Ok still lands. *)
              let m_foo_err_during_bar, _ =
                Update.step ~now:t1 { m_bar with toast = None }
                  (Msg.Http_reply
                     {
                       epoch = m_bar.epoch;
                       reply =
                         Msg.Reply_workspace_search
                           { scope = Wire_infra.Ws_project; query = "foo"; generation = 1; result = Error err_500 };
                     })
              in
              Alcotest.(check (option string))
                "stale foo Error during in-flight bar keeps active_search_query = Some bar"
                (Some "bar") m_foo_err_during_bar.infra.code.active_search_query;
              Alcotest.(check bool)
                "stale foo Error during in-flight bar keeps search_result Loading" true
                (Observed.is_loading m_foo_err_during_bar.infra.code.search_result);
              Alcotest.(check bool)
                "stale foo Error during in-flight bar emits no toast" true
                (Option.is_none m_foo_err_during_bar.toast);
              let m_bar_ok, _ =
                Update.step ~now:t1 m_foo_err_during_bar
                  (Msg.Http_reply
                     {
                       epoch = m_foo_err_during_bar.epoch;
                       reply =
                         Msg.Reply_workspace_search
                           { scope = Wire_infra.Ws_project; query = "bar"; generation = 2; result = Ok (mk_res "bar") };
                     })
              in
              let stored_query (m : Model.t) =
                Option.map
                  (fun (r : Wire_infra.workspace_search_result) -> r.query)
                  (Infra_store.code_answer m.infra m.infra.code.search_result)
              in
              Alcotest.(check (option string)) "bar reply populates search_result"
                (Some "bar") (stored_query m_bar_ok);
              let m_user_moved =
                {
                  m_bar_ok with
                  nav = { m_bar_ok.nav with pane_index = 0 };
                  infra =
                    {
                      m_bar_ok.infra with
                      code = { m_bar_ok.infra.code with search_selected_index = 1 };
                    };
                  toast = None;
                }
              in
              let m_late_foo, _ =
                Update.step ~now:t2 m_user_moved
                  (Msg.Http_reply
                     {
                       epoch = m_user_moved.epoch;
                       reply =
                         Msg.Reply_workspace_search
                           { scope = Wire_infra.Ws_project; query = "foo"; generation = 1; result = Ok (mk_res "foo") };
                     })
              in
              Alcotest.(check (option string)) "late foo Ok leaves bar search_result intact"
                (Some "bar") (stored_query m_late_foo);
              Alcotest.(check int) "late foo Ok leaves search_selected_index untouched"
                1 m_late_foo.infra.code.search_selected_index;
              Alcotest.(check int) "late foo Ok leaves pane_index untouched"
                0 m_late_foo.nav.pane_index;
              let m_late_err, _ =
                Update.step ~now:t2 m_user_moved
                  (Msg.Http_reply
                     {
                       epoch = m_user_moved.epoch;
                       reply =
                         Msg.Reply_workspace_search
                           { scope = Wire_infra.Ws_project; query = "foo"; generation = 1; result = Error err_500 };
                     })
              in
              Alcotest.(check (option string)) "late foo Error leaves bar search_result intact"
                (Some "bar") (stored_query m_late_err);
              Alcotest.(check bool) "late foo Error does not mark bar search_result stale or failed"
                true
                (match m_late_err.infra.code.search_result with
                | Observed.Value { freshness = Observed.Fresh; reading = Observed.Idle; _ } ->
                    true
                | _ -> false);
              Alcotest.(check int) "late foo Error leaves pane_index untouched"
                0 m_late_err.nav.pane_index;
              Alcotest.(check bool) "late foo Error emits no error toast" true
                (Option.is_none m_late_err.toast);
              (* Matching Error for the active query settles Failed and clears active_search_query. *)
              let m_bar_err, _ =
                Update.step ~now:t2 m_bar
                  (Msg.Http_reply
                     {
                       epoch = m_bar.epoch;
                       reply =
                         Msg.Reply_workspace_search
                           { scope = Wire_infra.Ws_project; query = "bar"; generation = 2; result = Error err_500 };
                     })
              in
              Alcotest.(check (option string)) "matching bar Error clears active_search_query"
                None m_bar_err.infra.code.active_search_query;
              Alcotest.(check bool) "matching bar Error settles search_result to Failed" true
                (Observed.is_failed m_bar_err.infra.code.search_result);
              (* Stale Workspace_mismatch still bumps epoch without dropping workspace guard recovery. *)
              let ws_mismatch_err =
                Msg.Workspace_mismatch
                  {
                    expected_instance = Some "inst-1";
                    observed_instance = Some "inst-2";
                    observed_workspace_sha256 = None;
                    message = "instance changed";
                  }
              in
              let m_stale_ws, _ =
                Update.step ~now:t2 m_bar
                  (Msg.Http_reply
                     {
                       epoch = m_bar.epoch;
                       reply =
                         Msg.Reply_workspace_search
                           {
                             scope = Wire_infra.Ws_project;
                             query = "foo";
                             generation = 1;
                             result = Error ws_mismatch_err;
                           };
                     })
              in
              Alcotest.(check bool) "stale query Workspace_mismatch still bumps epoch" true
                (not (Epoch.equal m_stale_ws.epoch m_bar.epoch));
              (* Leaving search pane to file view clears active_search_query so
                 a pending search reply cannot yank right_mode or pane_index. *)
              let m_baz, _ = submit_search ~now:t2 "baz" m_user_moved in
              let m_file_view =
                {
                  m_baz with
                  nav = { m_baz.nav with pane_index = 0 };
                  infra =
                    Infra_store.set_code_right_mode Infra_store.Code_file
                      m_baz.infra;
                }
              in
              let m_late_baz, _ =
                Update.step ~now:t2 m_file_view
                  (Msg.Http_reply
                     {
                       epoch = m_file_view.epoch;
                       reply =
                         Msg.Reply_workspace_search
                           { scope = Wire_infra.Ws_project; query = "baz"; generation = 3; result = Ok (mk_res "baz") };
                     })
              in
              Alcotest.(check bool) "late baz Ok does not hijack right_mode after leaving search"
                true
                (Infra_store.equal_code_right_mode m_late_baz.infra.code.right_mode
                   Infra_store.Code_file);
              Alcotest.(check int) "late baz Ok does not hijack pane_index after leaving search"
                0 m_late_baz.nav.pane_index;
              (* The same words asked again are another search: only the reply to
                 the last one counts, whatever the earlier one says. *)
              let deliver ~generation result (m : Model.t) =
                fst
                  (Update.step ~now:t2 m
                     (Msg.Http_reply
                        {
                          epoch = m.epoch;
                          reply =
                            Msg.Reply_workspace_search
                              { scope = Wire_infra.Ws_project; query = "foo"; generation; result };
                        }))
              in
              let found marker = { (mk_res "foo") with root = marker } in
              let stored_root (m : Model.t) =
                Option.map
                  (fun (r : Wire_infra.workspace_search_result) -> r.root)
                  (Infra_store.code_answer m.infra m.infra.code.search_result)
              in
              let m_foo_foo, _ = submit_search ~now:t1 "foo" m_foo in
              let m_foo_bar_foo, _ = submit_search ~now:t1 "foo" m_bar in
              List.iter
                (fun (label, (m : Model.t)) ->
                  let last = m.infra.search_generation in
                  List.iter
                    (fun (what, first) ->
                      let waiting = deliver ~generation:1 first m in
                      Alcotest.(check bool) (label ^ ": the first " ^ what ^ " leaves the last waiting")
                        true
                        (Observed.is_loading waiting.infra.code.search_result);
                      Alcotest.(check (option string)) (label ^ ": the last answers after the first " ^ what)
                        (Some "last")
                        (stored_root (deliver ~generation:last (Ok (found "last")) waiting)))
                    [ "Ok", Ok (found "first"); "Error", Error err_500 ])
                [ "foo, foo", m_foo_foo; "foo, bar, foo", m_foo_bar_foo ];
              (* A scope left and entered again starts its code state over. *)
              let m_back =
                {
                  m_foo with
                  infra =
                    m_foo.infra
                    |> Infra_store.set_code_scope (Wire_infra.Ws_repo "other")
                    |> Infra_store.set_code_scope Wire_infra.Ws_project;
                }
              in
              let m_back_foo, _ = submit_search ~now:t1 "foo" m_back in
              Alcotest.(check bool) "a reply from before the scope changed is not the last one's" true
                (Observed.is_loading
                   (deliver ~generation:1 (Ok (found "first")) m_back_foo).infra.code.search_result);
              let m_mismatch = deliver ~generation:1 (Ok (mk_res "bar")) m_foo in
              Alcotest.(check bool) "an answer to another query ends the wait as a failure" true
                (Observed.is_failed m_mismatch.infra.code.search_result
                 && Option.is_none m_mismatch.infra.code.active_search_query))
      ; Alcotest.test_case
            "runtime_trace ignores stale replies after leaving Keeper_trace tab"
            `Quick
            (fun () ->
              let base =
                Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()
              in
              let sample_trace keeper : Wire_infra.runtime_trace_snapshot =
                {
                  keeper;
                  trace_id = "trace-" ^ keeper;
                  turn_id = Some 1;
                  health = "ok";
                  stale_reason = None;
                  manifest_returned_rows = 1;
                  receipt_returned_rows = 1;
                  raw = `Assoc [];
                }
              in
              let m_alpha =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Keepers; zoomed = true };
                  fleet =
                    base.fleet
                    |> Fleet_roster.apply_roster ~observed_at:t0
                         (roster_of [ sample_keeper "alpha"; sample_keeper "beta" ])
                    |> Fleet_roster.select_keeper "alpha"
                    |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace;
                  keeper_context =
                    base.keeper_context
                    |> Keeper_context_store.set_trace_section ~keeper:"alpha"
                         Keeper_context_store.Trace_runtime
                    |> Keeper_context_store.set_trace_section ~keeper:"beta"
                         Keeper_context_store.Trace_runtime;
                }
              in
              Alcotest.(check bool) "alpha in Trace_runtime requests alpha trace" true
                (List.exists
                   (function
                     | Cmd.Http_get
                         { req = Cmd.Get_keeper_runtime_trace { keeper = "alpha"; _ }; _ } ->
                         true
                     | _ -> false)
                   (View_fetches.fetches_for_current_view ~force:false m_alpha));
              let m_beta =
                {
                  m_alpha with
                  fleet = Fleet_roster.select_keeper "beta" m_alpha.fleet;
                  infra = Infra_store.sync_runtime_trace_keeper ~keeper:"beta" m_alpha.infra;
                }
              in
              let trace_beta = sample_trace "beta" in
              let m_beta_loaded, _ =
                Update.step ~now:t1 m_beta
                  (Msg.Http_reply
                     {
                       epoch = m_beta.epoch;
                       reply =
                         Msg.Reply_keeper_runtime_trace
                           { keeper = "beta"; result = Ok trace_beta };
                     })
              in
              Alcotest.(check bool) "in-tab beta trace loads normally" true
                (Option.is_some
                   (Infra_store.runtime_trace_for ~keeper:"beta" m_beta_loaded.infra));
              let m_left_tab =
                {
                  m_beta_loaded with
                  nav = { m_beta_loaded.nav with workspace = Nav.Work; zoomed = false };
                }
              in
              let m_after_stale_ok, _ =
                Update.step ~now:t2 m_left_tab
                  (Msg.Http_reply
                     {
                       epoch = m_left_tab.epoch;
                       reply =
                         Msg.Reply_keeper_runtime_trace
                           { keeper = "alpha"; result = Ok (sample_trace "alpha") };
                     })
              in
              Alcotest.(check bool) "stale alpha Ok does not overwrite beta trace after leaving tab"
                true
                (Option.is_some
                   (Infra_store.runtime_trace_for ~keeper:"beta" m_after_stale_ok.infra));
              let err_403 =
                Msg.Http_error { status = 403; body = "forbidden"; api_error = None }
              in
              let m_after_stale_403, _ =
                Update.step ~now:t2 m_left_tab
                  (Msg.Http_reply
                     {
                       epoch = m_left_tab.epoch;
                       reply =
                         Msg.Reply_keeper_runtime_trace
                           { keeper = "alpha"; result = Error err_403 };
                     })
              in
              Alcotest.(check bool) "stale alpha 403 does not fail beta trace after leaving tab"
                true
                (Option.is_some
                   (Infra_store.runtime_trace_for ~keeper:"beta" m_after_stale_403.infra)
                 && not (Observed.is_failed m_after_stale_403.infra.runtime_trace)))
      ] )
  ]
