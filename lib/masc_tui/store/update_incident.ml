open Masc_tui_core

let handle_workspace_mismatch ~now ~expected ~observed ~message (m : Model.t) =
  let m =
    {
      m with
      server_starting_seen_mono = None;
      infra = Infra_store.clear_sandbox_observations m.infra;
      fleet = Fleet_store.clear_turns_scope ~since:now
        { m.fleet with sandbox_profiles = Fleet_store.String_map.empty };
    }
  in
  let exp_s = match expected with Some s -> s | None -> "?" in
  let obs_s = match observed with Some s -> s | None -> "?" in
  let summary =
    Say.make ~ko:"워크스페이스 불일치 · 재핸드셰이크"
      ~en:"Workspace mismatch · re-handshake"
  in
  let detail =
    Printf.sprintf "409 workspace_mismatch (expected=%s observed=%s): %s" exp_s
      obs_s message
  in
  let incidents, _ =
    Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
      ~source:Health.Source_client_http ~summary ~detail ~status:Health.Retried
      m.incidents
  in
  let next_epoch = Epoch.next m.epoch in
  let freshness =
    {
      m.freshness with
      observer =
        Health.Workspace_mismatch
          { expected_instance = exp_s; observed_instance = obs_s };
    }
  in
  let clear_modal_nav (nav : Model.nav_state) =
    match nav.overlay with
    | Some (Nav.Ask_answer | Nav.Inline_action _) -> { nav with overlay = None }
    | Some
        ( Nav.Palette
        | Nav.Account
        | Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Help
        | Nav.System_gate _ )
    | None ->
        nav
  in
  match m.server_identity.mismatch_state with
  | Model.Mismatch_recovering | Model.Mismatch_halted ->
      (* Anti-loop guard: transition to Mismatch_halted so Subscriptions stay
         blocked ([]) and stop issuing automatic re-handshakes until operator
         triggers Refresh (r). *)
      let server_identity =
        { m.server_identity with mismatch_state = Model.Mismatch_halted }
      in
      let next =
        {
          m with
          epoch = next_epoch;
          auth_session = Rbac.Probing_health;
          last_auth_recheck_mono = None;
          nav = clear_modal_nav m.nav;
          ask_modal = None;
          inline_modal = None;
          account = Account_store.close_token_editor m.account;
          incidents;
          freshness;
          server_identity;
        }
        |> Model.with_toast ~now ~level:Model.Toast_warning
             (Say.make
                ~ko:"워크스페이스 불일치가 지속됩니다. 새로고침(r)으로 재시도하세요."
                ~en:"Workspace mismatch persists. Press r to retry handshake.")
      in
      (next, [])
  | Model.Mismatch_none ->
      let server_identity =
        {
          m.server_identity with
          workspace = None;
          observer_instance_id = None;
          mismatch_state = Model.Mismatch_recovering;
          last_mismatch_epoch = Some next_epoch;
        }
      in
      let next =
        {
          m with
          epoch = next_epoch;
          auth_session = Rbac.Probing_health;
          last_auth_recheck_mono = None;
          nav = clear_modal_nav m.nav;
          ask_modal = None;
          inline_modal = None;
          account = Account_store.close_token_editor m.account;
          incidents;
          freshness;
          server_identity;
          infra = Infra_store.forget_log_cursor m.infra;
        }
        |> Model.mark_all_domains_stale
        |> Model.with_toast ~now ~level:Model.Toast_warning summary
      in
      let cmds =
        [
          Cmd.Update_workspace_guard
            { instance_id = None; workspace_sha256 = None };
          Cmd.Sync_streams { epoch = next_epoch; streams = [] };
          Cmd.Http_get { epoch = next_epoch; req = Cmd.Get_health };
        ]
      in
      (next, cmds)

let record_http_incident ~now ~source ~context err (m : Model.t) =
  match err with
  | Msg.Workspace_mismatch
      { expected_instance; observed_instance; message; _ } ->
      handle_workspace_mismatch ~now ~expected:expected_instance
        ~observed:observed_instance ~message m
  | Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _ ->
      let summary =
        Say.concat ~sep:": " [ context; Msg.http_error_summary err ]
      in
      let detail = Msg.http_error_detail err in
      let incidents, _ =
        Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix ~source
          ~summary ~detail ~status:Health.Resolved m.incidents
      in
      (* Channel 3 isolation: ONLY append to incidents, NEVER touch live health. *)
      let m1 = { m with incidents } in
      (match err with
      | Msg.Http_error { status = 401; _ } ->
          (match m1.auth_session with
           | Rbac.Signed_in { binding = { kind = (Session | Pat | Service_credential); _ };
                              auth_methods; _ } ->
               Update_session.apply_auth_session_transition ~now
                 ~next_session:
                   (Rbac.Signed_out
                      { auth_methods; reason = Rbac.Signed_out (Some detail) })
                 m1
           | Rbac.Signed_in { binding = { kind = Host _; _ }; _ } ->
               (* The host may require a token on this route while its shell
                  still admits the operator elsewhere. *)
               Update_session.maybe_recheck_auth ~now m1
           | Rbac.Probing_health | Rbac.Probing_identity _ | Rbac.Signed_out _
           | Rbac.Auth_unavailable _ -> (m1, []))
      | Msg.Http_error { status = 403; _ } ->
          Update_session.maybe_recheck_auth ~now m1
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _
      | Msg.Workspace_mismatch _ ->
          (m1, []))
