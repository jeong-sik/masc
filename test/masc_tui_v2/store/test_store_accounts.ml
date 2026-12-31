open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

(* The standings the server sends with an account (RFC
   quotas-says-who-works-what-is-usable-and-when-limits-free D4). *)
let standing ?cause ?until state : Wire_runtime_standing.t =
  { Wire_runtime_standing.state; cause;
    until =
      Option.map (fun at -> (at, Wire_runtime_standing.By_provider)) until }

let verified_standing = Some (standing Wire_runtime_standing.Verified)

let test_tui_memory_os_internals_fetch_and_setup_cmds () =
  let t0 = Clock.Mono.of_ns 10_000_000_000L in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  (* 1. Keeper_memory dive triggers Get_keeper_memory_os_internals *)
  let m_kmem =
    {
      m0 with
      fleet =
        m0.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory;
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  let kmem_cmds = View_fetches.fetches_for_current_view ~force:false m_kmem in
  Alcotest.(check bool) "Keeper_memory fetches Get_keeper_memory_os_internals" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_keeper_memory_os_internals { keeper = "alpha" }; _ } -> true
         | _ -> false)
       kmem_cmds);
  (* 2. A person's CLI login starts at the size of the terminal it is drawn in *)
  let m_account, _ =
    Update.step ~now:t0 m0 (Msg.Key_event (key (Keymap.Input.Char "@")))
  in
  let m_login_modal, _ =
    Update.step ~now:t0 m_account (Msg.Key_event (key (Keymap.Input.Char "l")))
  in
  let m_login_filled =
    match m_login_modal.inline_modal with
    | None -> Alcotest.fail "login inline_modal missing"
    | Some st ->
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              if String.equal f.key "ma_login_integration" then
                { f with value = "vibe_acp" }
              else f)
            st.fields
        in
        { m_login_modal with inline_modal = Some { st with fields } }
  in
  let resized, _ =
    Update.step ~now:t0 m_login_filled (Msg.Resize { cols = 136; rows = 36 })
  in
  let _, login_cmds =
    Update.step ~now:t0 resized (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Submitting login sends the resized viewport" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 (Cmd.Post_setup_login_start
                   {
                     attempt = _;
                     integration_id = "vibe_acp";
                     terminal_size = Some (36, 136);
                   } as request);
               _;
             } ->
             Cmd.post_request_body request =
             `Assoc
               [ ("integration_id", `String "vibe_acp");
                 ("terminal_size",
                  `Assoc [ ("rows", `Int 36); ("columns", `Int 136) ]) ]
         | _ -> false)
       login_cmds);
  let resized_4k, _ =
    Update.step ~now:t0 m_login_filled (Msg.Resize { cols = 500; rows = 132 })
  in
  let _, login_cmds_4k =
    Update.step ~now:t0 resized_4k (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool)
    "Submitting login on 500x132 viewport clamps terminal_size within 65,536 cells"
    true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 (Cmd.Post_setup_login_start
                   {
                     attempt = _;
                     integration_id = "vibe_acp";
                     terminal_size = Some (r, c);
                   } as request);
               _;
             } ->
             r > 0 && c > 0 && r <= 65535 && c <= 65535 && r <= 65536 / c
             && r = 131 && c = 498
             && Cmd.post_request_body request
                = `Assoc
                    [
                      ("integration_id", `String "vibe_acp");
                      ( "terminal_size"
                      , `Assoc [ ("rows", `Int r); ("columns", `Int c) ] );
                    ]
         | _ -> false)
       login_cmds_4k);
  let resized_max, _ =
    Update.step ~now:t0 m_login_filled
      (Msg.Resize { cols = 65535; rows = 65535 })
  in
  let _, login_cmds_max =
    Update.step ~now:t0 resized_max (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool)
    "Submitting login on 65535x65535 viewport clamps to 256x256 (65,536 cells)"
    true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 (Cmd.Post_setup_login_start
                   {
                     attempt = _;
                     integration_id = "vibe_acp";
                     terminal_size = Some (256, 256);
                   } as request);
               _;
             } ->
             Cmd.post_request_body request
             = `Assoc
                 [
                   ("integration_id", `String "vibe_acp");
                   ( "terminal_size"
                   , `Assoc [ ("rows", `Int 256); ("columns", `Int 256) ] );
                 ]
         | _ -> false)
       login_cmds_max);
  Alcotest.(check bool)
    "Encoder omits terminal_size for non-positive dimensions" true
    (Wire_setup_login.encode_setup_account_login_start ~integration_id:"vibe_acp"
       ~terminal_size:(0, 120) ()
     = `Assoc [ ("integration_id", `String "vibe_acp") ])

let test_oauth_read_lifecycle () =
  let now = Clock.Mono.of_ns 1_000_000_000L in
  let later = Clock.Mono.after_s now 2. in
  let keeper = "alpha" and provider = "linear" in
  let initial = Model.initial ~auth_session:Rbac.admin_session ~wall_unix:100. () in
  let reply ~at (m : Model.t) reply =
    Update.step ~now:at m (Msg.Http_reply { epoch = m.epoch; reply })
  in
  let start attempt_id m =
    fst (reply ~at:now m (Msg.Reply_oauth_login { keeper; result =
      Ok (Wire_keeper_oauth.Oauth_login_exchange { provider; provider_label = "Linear";
        authorize_url = Option.get (External_url.of_string "https://auth.example.org/approve");
        attempt_id; expires_in = Some 5. }) }))
  in
  let answer ?(id = "one") ~at m result =
    reply ~at m (Msg.Reply_oauth_attempt_status { keeper; provider; attempt_id = id; result })
  in
  let status kind =
    match Wire_keeper_oauth.decode_oauth_attempt_status (`Assoc [ "kind", `String kind ]) with
    | Ok st -> Ok st
    | Error reason -> Alcotest.fail reason
  in
  let deadline (m : Model.t) =
    Keeper_context_store.next_oauth_read_deadline_ns m.keeper_context
  in
  let pending = start "one" initial in
  let active, _ = answer ~at:now pending (status "awaiting_consent") in
  let quiet, _ = answer ~at:later active (status "awaiting_consent") in
  Alcotest.(check bool) "unchanged consent keeps the current toast deadline" true (active.toast = quiet.toast);
  let admitted, _ = answer ~at:later quiet (status "callback_admitted") in
  Alcotest.(check bool) "callback admission is a new observation" true (quiet.toast <> admitted.toast);
  let limit = Clock.Mono.after_s now 5. in
  let _, cmds = Update.step ~now:limit admitted (Msg.Tick { wall_unix = 105. }) in
  Alcotest.(check bool) "the consent window's end reads an admitted login" true
    (List.mem (Cmd.Http_get { epoch = admitted.epoch; req = Cmd.Get_oauth_attempt_status
        { keeper; provider; attempt_id = "one" } }) cmds);
  List.iter (fun kind ->
    let stopped, cmds = answer ~at:later admitted (status kind) in
    Alcotest.(check (option int64)) kind None (deadline stopped);
    let expected =
      if String.equal kind "completed" then
        [ Cmd.Http_get { epoch = stopped.epoch; req = Cmd.Get_oauth_attached_tools { keeper } } ]
      else []
    in
    Alcotest.(check bool) "only published credentials refresh attached tools" true (cmds = expected);
    let late, cmds = answer ~at:later stopped (status "awaiting_consent") in
    Alcotest.(check bool) "settled attempt ignores a late reply" true
      (late.toast = stopped.toast && cmds = [] && deadline late = None))
    [ "unavailable"; "superseded"; "credential_publication_incomplete"; "failed"; "expired"; "completed" ];
  let outage = Error (Msg.Http_error { status = 503; body = "unavailable"; api_error = None }) in
  let first, _ = answer ~at:now pending outage in
  let repeated, _ = answer ~at:later first (Error (Msg.Transport Health.Stream_eof)) in
  (* The window ends (now + 5 s) before the doubled wait (later + 4 s). *)
  Alcotest.(check (option int64)) "the consent window's end comes first"
    (Some (Clock.Mono.to_ns limit)) (deadline repeated);
  let window_read, _ = Update.step ~now:limit repeated (Msg.Tick { wall_unix = 105. }) in
  Alcotest.(check (option int64)) "a second failure in a row reads again after twice the wait"
    (Some (Clock.Mono.to_ns (Clock.Mono.after_s later 4.))) (deadline window_read);
  Alcotest.(check int) "one incident for the outage" 1 (Incidents.count repeated.incidents);
  Alcotest.(check bool) "repeated transport errors preserve other notifications" true (first.toast = repeated.toast);
  let recovered, _ = answer ~at:limit window_read (status "awaiting_consent") in
  Alcotest.(check (option int64)) "a read that answers ends the owed retry" None (deadline recovered);
  let failed_again, _ = answer ~at:limit recovered outage in
  Alcotest.(check int) "a recovered read separates outages" 2 (Incidents.count failed_again.incidents);
  let invalid, _ = answer ~at:now pending (Error (Msg.Decode_error "unknown OAuth status")) in
  Alcotest.(check (option int64)) "a malformed status stops immediately" None (deadline invalid);
  let replacement = start "two" pending in
  let late, cmds = answer ~at:later replacement (status "completed") in
  Alcotest.(check bool) "a replaced attempt cannot complete the active login" true
    (late.toast = replacement.toast && cmds = [] && Option.is_some (deadline late));
  let reconnect, _ = Update.step ~now:later replacement (Msg.Server_start_result (Ok ())) in
  Alcotest.(check (option int64)) "a new server epoch drops process-owned attempts" None (deadline reconnect);
  let stale, cmds = Update.step ~now:later reconnect (Msg.Http_reply { epoch = initial.epoch;
    reply = Msg.Reply_oauth_attempt_status { keeper; provider; attempt_id = "two"; result = status "completed" } }) in
  Alcotest.(check bool) "the preceding epoch cannot refresh tools" true
    (stale.toast = reconnect.toast && cmds = [])

let test_oauth_auto_open_input_and_event_reads () =
  let t0 = Clock.Mono.of_ns 10_000_000_000L in
  let t1 = Clock.Mono.after_s t0 1.0 in
  let t10 = Clock.Mono.after_s t0 10.0 in
  (* Login hints are supplied only by the active stream. *)
  Alcotest.(check string) "setup login start path uses unconditional hint stream"
    "/api/v1/setup/accounts/login"
    (Cmd.post_request_path
       (Cmd.Post_setup_login_start
          {
            attempt = 1;
            integration_id = "codex_cli";
            terminal_size = None;
          }));
  let txt_req =
    Cmd.Post_setup_login_input
      {
        login_id = "login-9";
        modal_submission_id = 1;
        input = Wire_setup_login.Setup_login_text "123456";
      }
  in
  Alcotest.(check string) "setup login input path"
    "/api/v1/setup/accounts/login/login-9/input"
    (Cmd.post_request_path txt_req);
  Alcotest.(check string) "setup login text JSON (exact 2 fields)"
    {|{"kind":"text","text":"123456"}|}
    (Yojson.Safe.to_string (Cmd.post_request_body txt_req));
  let key_req =
    Cmd.Post_setup_login_input
      {
        login_id = "login-9";
        modal_submission_id = 1;
        input = Wire_setup_login.Setup_login_key Wire_setup_login.Login_key_enter;
      }
  in
  Alcotest.(check string) "setup login key JSON (exact 2 fields)"
    {|{"kind":"key","key":"enter"}|}
    (Yojson.Safe.to_string (Cmd.post_request_body key_req));
  (* A page is a hint derived from program output. Only [o] opens it. *)
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let m_running, _ =
    Update.step ~now:t0
      { m0 with nav = { m0.nav with overlay = Some Nav.Account } }
      (Msg.Http_reply
         {
           epoch = m0.epoch;
           reply =
             Msg.Reply_setup_login_receipt
               {
                 origin = Msg.Login_stream { attempt = m0.runtime.setup_login_attempt };
                 result =
                   Ok
                  {
                    login_id = "login-9";
                    integration_id = "codex_cli";
                    status = "running";
                    account = None;
                    account_ref = None;
                    authentication = None;
                  };
               };
         })
  in
  let opens cmds =
    List.filter_map (function Cmd.Open_external_url url -> Some (url :> string) | _ -> None) cmds
  in
  let show (m : Model.t) address device_code =
    Update.step ~now:t1 m
      (Msg.Setup_login_output {
          epoch = m.epoch; attempt = m.runtime.setup_login_attempt; text = "hint";
          auth_url = External_url.of_string address; device_code;
        })
  in
  let open_page m = opens (snd (Update.step ~now:t1 m (Msg.Key_event (char_key "o")))) in
  let guide = "https://example.test/help" and page = "https://auth.example.com/device" in
  let informed, cmds = show m_running guide None in
  Alcotest.(check (list string)) "no automatic guide" [] (opens cmds);
  let informed, cmds = show informed page (Some "WXYZ-4321") in
  Alcotest.(check (list string)) "no automatic verification page" [] (opens cmds);
  Alcotest.(check (option string)) "the code is still shown" (Some "WXYZ-4321")
    informed.runtime.setup_login_device_code;
  let informed, cmds = show informed guide None in
  Alcotest.(check (list string)) "no automatic repeat" [] (opens cmds);
  Alcotest.(check (list string)) "o opens exactly the page of the code" [ page ] (open_page informed);
  let runtime = informed.runtime in
  List.iter
    (fun runtime ->
      Alcotest.(check (list string)) "no stale login link" []
        (open_page { informed with runtime }))
    [ { runtime with setup_login_stream_lost = true };
      { runtime with setup_login_cancelling = true };
      snd (Runtime_accounts_store.begin_setup_login runtime);
      { runtime with setup_login = None } ];
  (* Input delivery and completion belong to the active login. *)
  let m_ack_ready, ack_ready_cmds =
    Update.step ~now:t0 m_running
      (Msg.Setup_login_input_ready
         { epoch = m_running.epoch; attempt = m_running.runtime.setup_login_attempt;
           login_id = Some "login-9" })
  in
  Alcotest.(check bool) "setup_login_input_ready marked true without auto-opening modal"
    true
    (m_ack_ready.runtime.setup_login_input_ready
    && Option.is_none m_ack_ready.inline_modal
    && ack_ready_cmds = []);
  let m_in_open, _ =
    Update.step ~now:t0 m_ack_ready (Msg.Key_event (char_key "e"))
  in
  (match m_in_open.nav.overlay with
  | Some (Nav.Inline_action (Nav.Setup_login_input_form { login_id = "login-9" })) ->
      ()
  | _ -> Alcotest.fail "[e] in the account overlay during active login must open Setup_login_input_form");
  let m_typed =
    match m_in_open.inline_modal with
    | None -> Alcotest.fail "expected inline_modal"
    | Some st ->
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              if String.equal f.key "setup_login_input" then
                { f with value = "987654" }
              else f)
            st.fields
        in
        { m_in_open with inline_modal = Some { st with fields } }
  in
  let m_sub, sub_cmds =
    Update.step ~now:t0 m_typed (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "submitting login input clears ready flag" false
    m_sub.runtime.setup_login_input_ready;
  Alcotest.(check bool) "submitting text emits Post_setup_login_input(Setup_login_text)"
    true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_setup_login_input
                   {
                     login_id = "login-9";
                     input = Wire_setup_login.Setup_login_text "987654";
                     _;
                   };
               _;
             } ->
             true
         | _ -> false)
       sub_cmds);
  let submission =
    match m_sub.runtime.setup_login_pending_input with
    | None -> Alcotest.fail "the input must be tracked until delivery"
    | Some id -> id
  in
  let reply (m : Model.t) result =
    fst (Update.step ~now:t0 m
      (Msg.Http_reply { epoch = m.epoch;
        reply = Msg.Reply_setup_login_input
          { login_id = "login-9"; modal_submission_id = submission; result } }))
  in
  let can_send (m : Model.t) =
    Runtime_accounts_store.may_send_setup_login_input ~login_id:"login-9" m.runtime
  in
  let admitted = reply m_sub (Ok ()) in
  Alcotest.(check bool) "admission closes its form but does not permit a second submission"
    true (Option.is_none admitted.inline_modal && not (can_send admitted));
  let refused = reply m_sub
    (Error (Msg.Http_error { status = 409; body = ""; api_error = None })) in
  Alcotest.(check bool) "refused input can be corrected and sent again" true
    (can_send refused && match refused.inline_modal with
     | Some modal -> not modal.submitting &&
         String.equal "987654" (Modal_form.modal_field_value ~key:"setup_login_input" modal)
     | None -> false);
  let lost = reply m_sub (Error (Msg.Decode_error "bad control receipt")) in
  let _, again = Update.step ~now:t0 lost (Msg.Key_event (key Keymap.Input.Enter)) in
  Alcotest.(check bool) "unknown admission never replays the input" false
    (can_send lost || List.exists (function
        | Cmd.Http_post { req = Cmd.Post_setup_login_input _; _ } -> true | _ -> false) again);
  let deliver (m : Model.t) login_id =
    fst (Update.step ~now:t0 m (Msg.Setup_login_input_ready
        { epoch = m.epoch; attempt = m.runtime.setup_login_attempt; login_id }))
  in
  Alcotest.(check bool) "another login cannot release the input" false
    (can_send (deliver lost (Some "other")) || can_send (deliver lost None));
  let broken, recover =
    Update.step ~now:t0 lost (Msg.Http_reply { epoch = lost.epoch;
      reply = Msg.Reply_setup_login_interrupted
        { attempt = lost.runtime.setup_login_attempt; login_id = "login-9";
          error = Msg.Transport Health.Stream_eof } })
  in
  Alcotest.(check bool) "EOF drops the form and pending submission, then reads the status" true
    (Option.is_none broken.inline_modal && Option.is_none broken.runtime.setup_login_pending_input
     && Cmd.reads (Cmd.Get_setup_login_status { login_id = "login-9" }) recover);
  let old_status = match m_running.runtime.setup_login with
    | Some receipt -> receipt
    | None -> Alcotest.fail "missing running login"
  in
  let other = { old_status with integration_id = "another"; status = "complete";
                              account = Some "linked"; authentication = Some "authenticated" } in
  let ignored, cmds = Update.step ~now:t0 broken (Msg.Http_reply { epoch = broken.epoch;
      reply = Msg.Reply_setup_login_receipt
        { origin = Login_status { login_id = "login-9" }; result = Ok other } }) in
  Alcotest.(check bool) "status from a different integration cannot settle the interrupted login" true
    (ignored.runtime.setup_login = broken.runtime.setup_login && not (can_send ignored) && cmds = []);
  let polled, _ = Update.step ~now:t0 broken (Msg.Http_reply { epoch = broken.epoch;
      reply = Msg.Reply_setup_login_receipt
        { origin = Login_status { login_id = "login-9" }; result = Ok old_status } }) in
  let another, _ = Update.step ~now:t0 polled (Msg.Key_event (char_key "e")) in
  Alcotest.(check bool) "a running status cannot restore delivery on a lost stream" true
    (polled.runtime.setup_login_stream_lost && not (can_send polled)
     && Option.is_none another.inline_modal);
  let fresh = Runtime_accounts_store.apply_setup_login_receipt
      { old_status with login_id = "fresh" } polled.runtime in
  Alcotest.(check bool) "a new login accepts input" true
    (Runtime_accounts_store.may_send_setup_login_input ~login_id:"fresh" fresh);
  let delivered = deliver lost (Some "login-9") in
  Alcotest.(check bool) "the matching delivery settles unknown admission" true
    (can_send delivered && Option.is_none delivered.inline_modal);
  let opened, _ =
    Nav_forms.open_inline_modal delivered (Nav.Setup_login_input_form { login_id = "login-9" })
  in
  let next, _ = Update.step ~now:t0 opened (Msg.Key_event (key Keymap.Input.Enter)) in
  let after_late = reply next (Ok ()) in
  Alcotest.(check bool) "late admission leaves the second input open and waiting" true
    (Option.is_some after_late.inline_modal && not (can_send after_late)
     && not (Option.equal Int.equal (Some submission) after_late.runtime.setup_login_pending_input));
  let _, blank_cmds =
    Update.step ~now:t0 m_in_open (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "blank Enter emits Setup_login_key(Login_key_enter)" true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_setup_login_input
                   {
                     login_id = "login-9";
                     input =
                       Wire_setup_login.Setup_login_key Wire_setup_login.Login_key_enter;
                     _;
                   };
               _;
             } ->
             true
         | _ -> false)
       blank_cmds);
  let m_interrupted, _ =
    Update.step ~now:t1 m_in_open
      (Msg.Http_reply
         {
           epoch = m_in_open.epoch;
           reply =
             Msg.Reply_setup_login_receipt
               {
                 origin = Msg.Login_stream { attempt = m_in_open.runtime.setup_login_attempt };
                 result =
                   Ok
                  {
                    login_id = "login-9";
                    integration_id = "codex_cli";
                    status = "interrupted";
                    account = None;
                    account_ref = None;
                    authentication = None;
                  };
               };
         })
  in
  Alcotest.(check bool) "interrupted setup login receipt auto-closes modal with error toast"
    true
    (Option.is_none m_interrupted.inline_modal
    && Option.equal Nav.equal_overlay m_interrupted.nav.overlay (Some Nav.Account)
    && match m_interrupted.toast with
       | Some { level = Model.Toast_error; _ } -> true
       | _ -> false);
  let m_term, _ =
    Update.step ~now:t1 m_in_open
      (Msg.Http_reply
         {
           epoch = m_in_open.epoch;
           reply =
             Msg.Reply_setup_login_receipt
               {
                 origin = Msg.Login_stream { attempt = m_in_open.runtime.setup_login_attempt };
                 result =
                   Ok
                  {
                    login_id = "login-9";
                    integration_id = "codex_cli";
                    status = "complete";
                    account = Some "keyring_host";
                    account_ref = None;
                    authentication = Some "login_completed";
                  };
               };
         })
  in
  Alcotest.(check bool) "terminal setup login receipt auto-closes open input modal"
    true
    (Option.is_none m_term.inline_modal
    && Option.equal Nav.equal_overlay m_term.nav.overlay (Some Nav.Account));
  (* 4. A Keeper OAuth exchange opens authorize_url and reads the attempt
     once; afterwards only an announcement, a lossy reconnect, the consent
     deadline or a retry after a failed read reads it again. *)
  let _, idle_tick_cmds =
    Update.step ~now:t0 m0 (Msg.Tick { wall_unix = 100.0 })
  in
  Alcotest.(check int) "idle Tick emits zero HTTP commands" 0
    (List.length idle_tick_cmds);
  let attempt_read =
    Cmd.Http_get
      {
        epoch = m0.epoch;
        req =
          Cmd.Get_oauth_attempt_status
            { keeper = "keeper-a"; provider = "github"; attempt_id = "att-7" };
      }
  in
  let reads cmds =
    List.length (List.filter (fun cmd -> cmd = attempt_read) cmds)
  in
  let attempt_reply ~at (m : Model.t) result =
    Update.step ~now:at m
      (Msg.Http_reply
         {
           epoch = m.epoch;
           reply =
             Msg.Reply_oauth_attempt_status
               { keeper = "keeper-a"; provider = "github"; attempt_id = "att-7"; result };
         })
  in
  let m_oauth, oauth_cmds =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         {
           epoch = m0.epoch;
           reply =
             Msg.Reply_oauth_login
               {
                 keeper = "keeper-a";
                 result =
                   Ok
                     (Wire_keeper_oauth.Oauth_login_exchange
                        {
                          provider = "github";
                          provider_label = "GitHub";
                          authorize_url =
                            Option.get
                              (External_url.of_string
                                 "https://github.com/login/oauth/authorize?state=s1");
                          attempt_id = "att-7";
                          expires_in = Some 600.0;
                        });
               };
         })
  in
  Alcotest.(check bool) "Oauth_login_exchange immediately emits Open_external_url"
    true
    (List.exists
       (function
         | Cmd.Open_external_url url ->
             String.equal (url :> string)
               "https://github.com/login/oauth/authorize?state=s1"
         | _ -> false)
       oauth_cmds);
  Alcotest.(check int) "the answer reads the attempt once" 1 (reads oauth_cmds);
  Alcotest.(check (option int64)) "the consent window's end is the next read"
    (Some (Clock.Mono.to_ns (Clock.Mono.after_s t0 600.0)))
    (Keeper_context_store.next_oauth_read_deadline_ns m_oauth.keeper_context);
  let _, quiet_cmds =
    Update.step ~now:t10 m_oauth (Msg.Tick { wall_unix = 110.0 })
  in
  Alcotest.(check int) "a Tick before the deadline reads nothing" 0 (reads quiet_cmds);
  let delivery keeper =
    Msg.Sse_event
      {
        epoch = m_oauth.epoch;
        event =
          Msg.Sse_observer_delivery
            {
              cursor = Some 11;
              decoded =
                Wire_observer.Event
                  (Wire_observer.Dataset_changed
                     { dataset = `Keeper_oauth_attempts; keeper });
            };
      }
  in
  let _, other_cmds =
    Update.step ~now:t1 m_oauth
      (delivery (Some "keeper-b"))
  in
  Alcotest.(check int) "another Keeper's announcement reads nothing" 0 (reads other_cmds);
  let _, named_cmds =
    Update.step ~now:t1 m_oauth
      (delivery (Some "keeper-a"))
  in
  Alcotest.(check int) "this Keeper's announcement reads the attempt" 1 (reads named_cmds);
  let reconnect replay =
    Update.step ~now:t1 m_oauth
      (Msg.Sse_event
         {
           epoch = m_oauth.epoch;
           event =
             Msg.Sse_observer_handshake
               {
                 handshake = { instance_id = "observer-1"; replay };
                 identity = None;
                 needs_cold_resync = false;
               };
         })
  in
  Alcotest.(check int) "a stream resumed from its cursor lost nothing" 0
    (reads (snd (reconnect Resumed)));
  Alcotest.(check int) "a fresh stream may have lost the announcement" 1
    (reads (snd (reconnect Fresh)));
  Alcotest.(check int) "a resume past a gap may have lost the announcement" 1
    (reads (snd (reconnect (Resumed_after_gap { missed_through = 10 }))));
  Alcotest.(check int) "a reset stream may have lost the announcement" 1
    (reads (snd (reconnect (Reset Instance_changed))));
  let _, all_cmds =
    Update.step ~now:t1 m_oauth (delivery None)
  in
  Alcotest.(check int) "an announcement for every Keeper reads this one too" 1 (reads all_cmds);
  let m_awaiting, _ =
    attempt_reply ~at:t1 m_oauth
      (Ok { kind = "awaiting_consent"; expires_in = Some 30.0; detail = None })
  in
  Alcotest.(check (option int64)) "an awaiting answer moves the deadline to its seconds left"
    (Some (Clock.Mono.to_ns (Clock.Mono.after_s t1 30.0)))
    (Keeper_context_store.next_oauth_read_deadline_ns m_awaiting.keeper_context);
  let m_admitted, _ =
    attempt_reply ~at:t1 m_awaiting
      (Ok { kind = "callback_admitted"; expires_in = None; detail = None })
  in
  Alcotest.(check (option int64)) "an answer without seconds keeps the deadline"
    (Some (Clock.Mono.to_ns (Clock.Mono.after_s t1 30.0)))
    (Keeper_context_store.next_oauth_read_deadline_ns m_admitted.keeper_context);
  let at_deadline = Clock.Mono.after_s t1 30.0 in
  let m_due, due_cmds =
    Update.step ~now:at_deadline m_admitted (Msg.Tick { wall_unix = 131.0 })
  in
  Alcotest.(check int) "the deadline reads the attempt once" 1 (reads due_cmds);
  Alcotest.(check (option int64)) "and is spent" None
    (Keeper_context_store.next_oauth_read_deadline_ns m_due.keeper_context);
  let m_settled, settled_cmds =
    attempt_reply ~at:at_deadline m_due
      (Ok { kind = "completed"; expires_in = None; detail = None })
  in
  Alcotest.(check bool) "completed attempt refreshes attached tools" true
    (List.exists
       (function
         | Cmd.Http_get
             { req = Cmd.Get_oauth_attached_tools { keeper = "keeper-a" }; _ } ->
             true
         | _ -> false)
       settled_cmds);
  let _, after_settled_cmds =
    Update.step ~now:at_deadline m_settled
      (delivery (Some "keeper-a"))
  in
  Alcotest.(check int) "a settled login is not read again" 0 (reads after_settled_cmds);
  List.iter
    (fun kind ->
      Alcotest.(check bool) ("settled terminal kind: " ^ kind) true
        (Keeper_context_store.is_oauth_attempt_settled kind))
    [ "unavailable"; "superseded"; "credential_publication_incomplete" ];
  (* A failed read owes another: 2 seconds after the first failure in a row,
     then a wait that doubles up to 30 seconds, until a read answers. Only
     the first failure in a row shows a toast. *)
  let outage_error = Msg.Http_error { status = 502; body = "bad gateway"; api_error = None } in
  let outage = Error outage_error in
  let toast_en (m : Model.t) =
    Option.map (fun (toast : Model.toast) -> Say.resolve Say.Lang_en toast.message) m.toast in
  let next_read (m : Model.t) =
    Keeper_context_store.next_oauth_read_deadline_ns m.keeper_context in
  let at_ns t = Some (Clock.Mono.to_ns t) in
  let tick ~at (m : Model.t) = Update.step ~now:at m (Msg.Tick { wall_unix = 100.0 }) in
  let m_retry, _ = attempt_reply ~at:t1 m_oauth outage in
  Alcotest.(check (option int64)) "a failed read owes a read 2 seconds later"
    (at_ns (Clock.Mono.after_s t1 2.0)) (next_read m_retry);
  Alcotest.(check (option string)) "the first failure says so"
    (Some (Say.resolve Say.Lang_en (Msg.http_error_summary outage_error)))
    (toast_en m_retry);
  let at_retry = Clock.Mono.after_s t1 2.0 in
  let m_retrying, retry_cmds = tick ~at:at_retry m_retry in
  Alcotest.(check int) "the retry reads once" 1 (reads retry_cmds);
  Alcotest.(check (option int64)) "the retry spends itself, not the window's end"
    (at_ns (Clock.Mono.after_s t0 600.0)) (next_read m_retrying);
  let m_second, _ = attempt_reply ~at:at_retry m_retrying outage in
  Alcotest.(check (option int64)) "the second failure in a row waits twice as long"
    (at_ns (Clock.Mono.after_s at_retry 4.0)) (next_read m_second);
  Alcotest.(check bool) "a retry's failure stays quiet" true (m_second.toast = m_retry.toast);
  Alcotest.(check int) "one incident for the run of failures" 1
    (Incidents.count m_second.incidents - Incidents.count m_oauth.incidents);
  let _, after_failures_cmds =
    Update.step ~now:at_retry m_second
      (delivery (Some "keeper-a"))
  in
  Alcotest.(check int) "the login is still read when the server announces a change" 1
    (reads after_failures_cmds);
  (* The read at the window's end fails again and again. Every failure owes
     the next read, so the login is never left without one. *)
  let at_window_end = Clock.Mono.after_s t0 600.0 in
  let m_window, window_cmds = tick ~at:at_window_end m_second in
  Alcotest.(check int) "the window's end and the overdue retry read once" 1 (reads window_cmds);
  Alcotest.(check (option int64)) "both are spent" None (next_read m_window);
  let m_failing =
    List.fold_left
      (fun ((m : Model.t), at) wait_s ->
        let failed, _ = attempt_reply ~at m outage in
        let due = Clock.Mono.after_s at wait_s in
        Alcotest.(check (option int64))
          (Printf.sprintf "a failure after the window's end owes a read %.0f seconds later" wait_s)
          (at_ns due) (next_read failed);
        let read, cmds = tick ~at:due failed in
        Alcotest.(check int) "and that read is sent" 1 (reads cmds);
        (read, due))
      (m_window, at_window_end) [ 8.0; 16.0; 30.0; 30.0 ]
    |> fst
  in
  let m_recovered, _ =
    attempt_reply ~at:at_window_end m_failing
      (Ok { kind = "awaiting_consent"; expires_in = Some 30.0; detail = None })
  in
  Alcotest.(check (option int64)) "a read that answers ends the retries"
    (at_ns (Clock.Mono.after_s at_window_end 30.0)) (next_read m_recovered);
  let m_after_recovery, _ = attempt_reply ~at:at_window_end m_recovered outage in
  Alcotest.(check (option int64)) "and starts the next run of failures from 2 seconds"
    (at_ns (Clock.Mono.after_s at_window_end 2.0)) (next_read m_after_recovery);
  Alcotest.(check (option string)) "whose first failure says so again"
    (Some (Say.resolve Say.Lang_en (Msg.http_error_summary outage_error)))
    (toast_en m_after_recovery);
  let m_err404, _ =
    attempt_reply ~at:t1 m_oauth
      (Error (Msg.Http_error { status = 404; body = "not found"; api_error = None }))
  in
  Alcotest.(check (option int64)) "a 404 gives the login up at once" None
    (Keeper_context_store.next_oauth_read_deadline_ns m_err404.keeper_context);
  (* 5. Github_login_chunk auto-opens first device_url once. The next line of gh can
     come in the same chunk. *)
  let m_gh1, gh1_cmds =
    Update.step ~now:t0 m0
      (Msg.Github_login_chunk
         {
           epoch = m0.epoch;
           keeper = "keeper-a";
           text =
             "First copy your one-time code: ABCD-5678\nOpen https://github.com/login/device\nWaiting for approval";
         })
  in
  Alcotest.(check bool) "first Github_login_chunk with device URL emits Open_external_url"
    true
    (List.exists
       (function
         | Cmd.Open_external_url url ->
             String.equal (url :> string) "https://github.com/login/device"
         | _ -> false)
       gh1_cmds);
  let _, gh2_cmds =
    Update.step ~now:t1 m_gh1
      (Msg.Github_login_chunk
         {
           epoch = m_gh1.epoch;
           keeper = "keeper-a";
           text = "Still waiting on https://github.com/login/device";
         })
  in
  Alcotest.(check int) "subsequent Github_login_chunk does not re-open browser" 0
    (List.length gh2_cmds)

(* The GET paths a command list sends. Every other command sends no GET. *)
let sent_get_paths (cmd : Cmd.t) =
  match cmd with
  | Cmd.Http_get { req; _ } -> [ Cmd.get_request_path req ]
  | Cmd.Http_post _ | Cmd.Http_put _ | Cmd.Http_delete _
  | Cmd.Open_keeper_gift_windows _
  | Cmd.Http_post_stream _ | Cmd.Sync_streams _ | Cmd.Set_bearer_token _
  | Cmd.Reset_bearer_token_to_default
  | Cmd.Update_workspace_guard _ | Cmd.Voice_cmd _ | Cmd.Copy_clipboard _
  | Cmd.Render_memory_diagram _ | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models
  | Cmd.Fetch_artifact_and_copy _ | Cmd.Export_artifact _
  | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _
  | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _
  | Cmd.Play_media _ | Cmd.Stop_media_playback
  | Cmd.Open_memory_postcard _
  | Cmd.Open_external_url _
  | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
  | Cmd.Start_local_server | Cmd.Restart_tui | Cmd.Quit _ ->
      []

(* #41964: a provider id hashes the connection, so the runtime label names
   the account by the email the setup inventory read for that provider. *)
let test_keeper_runtime_account_email () =
  let integration id configured_runtime_ids : Wire_setup_inventory.setup_integration =
    { id; configured_runtime_ids }
  in
  let inventory : Wire_setup_inventory.setup_inventory =
    {
      integrations =
        [
          integration "claude_code_ac22e641"
            [ "claude_code_ac22e641.claude-opus"; "claude_code_ac22e641.claude-sonnet" ];
          integration "claude_code_5b7f0c19" [ "claude_code_5b7f0c19.claude-opus" ];
          integration "claude_code_9d3a2e70" [ "claude_code_9d3a2e70.claude-opus" ];
        ];
      account_emails =
        [
          { integration_id = "claude_code_ac22e641"; email = Some "alice@example.com" };
          { integration_id = "claude_code_9d3a2e70"; email = None };
        ];
    }
  in
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()
  in
  let loaded =
    Runtime_accounts_store.apply_setup_inventory ~observed_at:t0 inventory m0.runtime
  in
  let email = Runtime_accounts_store.runtime_account_email in
  Alcotest.(check (option string)) "a read login names its email"
    (Some "alice@example.com")
    (email loaded "claude_code_ac22e641.claude-opus");
  Alcotest.(check (option string)) "every runtime of that provider names it"
    (Some "alice@example.com")
    (email loaded "claude_code_ac22e641.claude-sonnet");
  Alcotest.(check (option string))
    "a provider with no row names no email, not another provider's" None
    (email loaded "claude_code_5b7f0c19.claude-opus");
  Alcotest.(check (option string)) "a login not read names no email" None
    (email loaded "claude_code_9d3a2e70.claude-opus");
  Alcotest.(check (option string))
    "a runtime no provider lists names no email, whatever its prefix" None
    (email loaded "claude_code_ac22e641.unknown-model");
  Alcotest.(check (option string)) "an unread inventory names no email" None
    (email m0.runtime "claude_code_ac22e641.claude-opus");
  let sent (m : Model.t) =
    List.concat_map sent_get_paths
      (View_fetches.fetches_for_current_view ~force:false
         { m with nav = { m.nav with workspace = Nav.Keepers } })
  in
  let inventory_path = Cmd.get_request_path Cmd.Get_setup_inventory in
  Alcotest.(check bool) "Keepers reads the setup inventory" true
    (List.mem inventory_path (sent m0));
  Alcotest.(check bool) "a fresh inventory in the store is not read again" false
    (List.mem inventory_path (sent { m0 with runtime = loaded }))

let test_runtime_usability_partition_and_currency_summary () =
  let t0 = Clock.Mono.of_ns 1_000_000_000L in
  let now_unix = 1795250000.0 in
  let mk_acc ?(runtime_ids = []) ?(standing = verified_standing) ~id ~cred
      ~state () : Wire_account_usage.account_usage =
    {
      scope = "provider:" ^ id;
      scope_id = id;
      credential_source = Wire_account_usage.Source_provider_row id;
      runtime_ids;
      credential_state = cred;
      providers = [ { id; display_name = id } ];
      state;
      cost_state = Wire_account_usage.classify_account_cost_state state;
      standing;
    }
  in
  let win ?(role = Wire_account_usage.Role_gates_model_calls)
      ?(kind = Wire_account_usage.Window_five_hour) ?(resets_at_unix = None)
      utilization : Wire_account_usage.usage_window =
    {
      limit_id = None;
      source = None;
      kind;
      role;
      utilization;
      resets_at_unix;
      observed_at_unix = now_unix;
    }
  in
  let acc_openrouter =
    mk_acc ~id:"openrouter" ~cred:(Some Wire_account_usage.Credential_configured)
      ~state:
        (Wire_account_usage.Account_reported
           [
             win ~kind:(Wire_account_usage.Window_provider_label "credits")
               (Wire_account_usage.Util_credit_balance
                  { currency = "USD"; total = Some 100.0; remaining = 42.5 });
           ]) ()
  in
  let acc_deepseek =
    mk_acc ~id:"deepseek" ~cred:(Some Wire_account_usage.Credential_configured)
      ~state:
        (Wire_account_usage.Account_reported
           [
             win ~kind:(Wire_account_usage.Window_provider_label "balance")
               (Wire_account_usage.Util_credit_balance
                  { currency = "USD"; total = None; remaining = 0.0 });
             win ~kind:(Wire_account_usage.Window_provider_label "balance")
               (Wire_account_usage.Util_credit_balance
                  { currency = "RMB"; total = None; remaining = 50.0 });
           ]) ()
  in
  let acc_claude_overage =
    mk_acc ~id:"claude_code" ~cred:(Some Wire_account_usage.Credential_client_managed)
      ~state:
        (Wire_account_usage.Account_reported
           [
             win (Wire_account_usage.Util_percent 100);
             win ~role:Wire_account_usage.Role_counts_other_use
               (Wire_account_usage.Util_credit_overage { in_use = true });
           ]) ()
  in
  let acc_zai =
    mk_acc ~id:"zai" ~cred:(Some Wire_account_usage.Credential_configured)
      ~state:
        (Wire_account_usage.Account_reported
           [
             win (Wire_account_usage.Util_percent 12);
             win ~role:Wire_account_usage.Role_counts_other_use
               (Wire_account_usage.Util_percent 100);
             win ~role:Wire_account_usage.Role_unclassified_limit
               (Wire_account_usage.Util_percent 100);
           ]) ()
  in
  let acc_openai_key =
    mk_acc ~runtime_ids:[ "openai.gpt5" ] ~id:"openai" ~cred:(Some Wire_account_usage.Credential_configured)
      ~state:Wire_account_usage.Account_not_reported_since_start ()
  in
  let acc_ollama_local =
    mk_acc ~runtime_ids:[ "ollama.qwen" ] ~id:"ollama" ~cred:(Some Wire_account_usage.Credential_configured)
      ~state:Wire_account_usage.Account_not_reported_since_start ()
  in
  let acc_remote_open =
    mk_acc ~runtime_ids:[ "custom_open.m1" ] ~id:"custom_open" ~cred:(Some Wire_account_usage.Credential_not_required)
      ~state:Wire_account_usage.Account_not_reported_since_start ()
  in
  let acc_ollama_post_reset =
    mk_acc ~id:"ollama_cloud_reset" ~cred:(Some Wire_account_usage.Credential_configured)
      ~state:
        (Wire_account_usage.Account_reported
           [
             {
               limit_id = Some "included";
               source = None;
               kind = Wire_account_usage.Window_provider_label "included credit";
               role = Wire_account_usage.Role_gates_model_calls;
               utilization =
                 Wire_account_usage.Util_credit_balance
                   { currency = "USD"; total = Some 20.0; remaining = 0.0 };
               resets_at_unix = Some (now_unix -. 60.0);
               observed_at_unix = now_unix -. 600.0;
             };
           ]) ()
  in
  let key_missing =
    standing ~cause:Wire_runtime_standing.Cause_key_missing
      Wire_runtime_standing.Blocked_account
  in
  let acc_xai_missing =
    mk_acc ~id:"xai" ~cred:(Some Wire_account_usage.Credential_missing)
      ~standing:(Some key_missing)
      ~state:Wire_account_usage.Account_not_reported_since_start ()
  in
  let window_spent =
    standing ~cause:Wire_runtime_standing.Cause_window
      ~until:(now_unix +. 3600.0) Wire_runtime_standing.Deferred
  in
  let acc_exhausted_sub =
    mk_acc ~id:"kimi" ~cred:(Some Wire_account_usage.Credential_configured)
      ~standing:(Some window_spent)
      ~state:
        (Wire_account_usage.Account_reported
           [
             win (Wire_account_usage.Util_percent 100);
             win ~role:Wire_account_usage.Role_display_only_credit
               ~kind:(Wire_account_usage.Window_provider_label "booster credit balance")
               (Wire_account_usage.Util_credit_balance
                  { currency = "CNY"; total = Some 100.0; remaining = 50.0 });
           ]) ()
  in
  let credential_refused =
    standing ~cause:Wire_runtime_standing.Cause_credential
      Wire_runtime_standing.Blocked
  in
  let acc_refused =
    mk_acc ~runtime_ids:[ "anthropic_bad.sonnet" ] ~id:"anthropic_bad" ~cred:(Some Wire_account_usage.Credential_configured)
      ~standing:(Some credential_refused)
      ~state:Wire_account_usage.Account_not_reported_since_start ()
  in
  let resolved : Wire_runtime_resolved.runtime_resolved_snapshot =
    {
      lanes = [];
      runtimes =
        [
          {
            id = "openai.gpt5";
            provider_id = "openai";
            provider = "openai";
            model = Some "gpt-5";
            declared_reasoning_effort = None;
            is_local = false;
            credential_state = Some Wire_account_usage.Credential_configured;
            supports_image_input = None;
            supports_image_output = None;
          };
          {
            id = "ollama.qwen";
            provider_id = "ollama";
            provider = "ollama";
            model = Some "qwen3";
            declared_reasoning_effort = None;
            is_local = true;
            credential_state = Some Wire_account_usage.Credential_configured;
            supports_image_input = None;
            supports_image_output = None;
          };
          {
            id = "custom_open.m1";
            provider_id = "custom_open";
            provider = "custom_open";
            model = Some "m1";
            declared_reasoning_effort = None;
            is_local = false;
            credential_state = Some Wire_account_usage.Credential_not_required;
            supports_image_input = None;
            supports_image_output = None;
          };
          {
            id = "anthropic_bad.sonnet";
            provider_id = "anthropic_bad";
            provider = "anthropic";
            model = Some "claude-sonnet";
            declared_reasoning_effort = None;
            is_local = false;
            credential_state = Some Wire_account_usage.Credential_configured;
            supports_image_input = None;
            supports_image_output = None;
          };
        ];
    }
  in
  let rt =
    Runtime_state.empty
    |> Runtime_spend_store.apply_runtime_resolved ~observed_at:t0 resolved
    |> Runtime_accounts_store.apply_usage_windows ~observed_at:t0
         {
            accounts =
              [
                acc_openrouter;
                acc_deepseek;
                acc_claude_overage;
                acc_zai;
                acc_ollama_post_reset;
                acc_openai_key;
                acc_ollama_local;
                acc_remote_open;
                acc_xai_missing;
                acc_exhausted_sub;
                acc_refused;
              ];
          }
  in
  (* Two accounts on one provider: the server sends each its own standing,
     so a refused credential holds back only the account it belongs to. *)
  let blocked =
    { acc_refused with scope = "account:1"; scope_id = "blocked";
      runtime_ids = [ "anthropic_bad.sonnet" ] } in
  let ready =
    { acc_refused with scope = "account:2"; scope_id = "ready"; runtime_ids = [ "sibling" ];
      standing = verified_standing } in
  let shared = List.find
      (fun (r : Wire_runtime_resolved.runtime_option) -> String.equal r.id "anthropic_bad.sonnet")
      resolved.runtimes in
  let scoped = { resolved with runtimes = [ shared; { shared with id = "sibling" } ] } in
  let scoped_store =
    rt
    |> Runtime_spend_store.apply_runtime_resolved ~observed_at:t0 scoped
    |> Runtime_accounts_store.apply_usage_windows ~observed_at:t0
         { accounts = [ blocked; ready ] }
  in
  Alcotest.(check bool) "a sibling using the same provider stays ready" true
    (Runtime_accounts_store.account_usability scoped_store ready
     = Runtime_accounts_store.Usable_api_unreported Runtime_accounts_store.Api_configured_unreported);
  Alcotest.(check bool) "the refused account is held back by its own standing" true
    (Runtime_accounts_store.account_usability scoped_store blocked
     = Runtime_accounts_store.Held_back credential_refused);
  let up = Runtime_accounts_store.partition_accounts_by_usability ~now_unix rt in
  Alcotest.(check int) "3 usable credits/overage (openrouter, deepseek, claude_code)"
    3 (List.length up.usable_credits);
  Alcotest.(check int) "2 usable subs (zai + post-reset ollama_cloud)"
    2 (List.length up.usable_subscriptions);
  Alcotest.(check int) "3 usable api_ready (openai key + local ollama w/token + remote open)"
    3 (List.length up.usable_api_ready);
  Alcotest.(check int) "3 held back (xai key missing, kimi window, anthropic_bad credential)"
    3 (List.length up.unusable);
  Alcotest.(check (list string)) "the held-back rest that ends sooner comes first"
    [ "kimi"; "anthropic_bad"; "xai" ]
    (List.map (fun ((a : Wire_account_usage.account_usage), _) -> a.scope_id) up.unusable);
  Alcotest.(check bool) "openai_key is Api_configured_unreported" true
    (Runtime_accounts_store.account_usability rt acc_openai_key
     = Runtime_accounts_store.Usable_api_unreported
         Runtime_accounts_store.Api_configured_unreported);
  Alcotest.(check bool) "local ollama with token is Api_local_runtime" true
    (Runtime_accounts_store.account_usability rt acc_ollama_local
     = Runtime_accounts_store.Usable_api_unreported Runtime_accounts_store.Api_local_runtime);
  Alcotest.(check bool) "remote not_required is Api_no_credential_required" true
    (Runtime_accounts_store.account_usability rt acc_remote_open
     = Runtime_accounts_store.Usable_api_unreported
         Runtime_accounts_store.Api_no_credential_required);
  Alcotest.(check bool) "a spent limit the server does not hold back stays a subscription" true
    (Runtime_accounts_store.account_usability rt acc_ollama_post_reset
     = Runtime_accounts_store.Usable_subscription);
  Alcotest.(check bool) "kimi, deferred on its window, is held back" true
    (Runtime_accounts_store.account_usability rt acc_exhausted_sub
     = Runtime_accounts_store.Held_back window_spent);
  Alcotest.(check bool) "anthropic_bad, blocked on its credential, is held back" true
    (Runtime_accounts_store.account_usability rt acc_refused
     = Runtime_accounts_store.Held_back credential_refused);
  Alcotest.(check bool) "xai, blocked for its missing key, is held back" true
    (Runtime_accounts_store.account_usability rt acc_xai_missing
     = Runtime_accounts_store.Held_back key_missing);
  Alcotest.(check bool) "an account no runtime uses is No_runtime" true
    (Runtime_accounts_store.account_usability rt { acc_openai_key with standing = None }
     = Runtime_accounts_store.No_runtime);
  Alcotest.(check bool) "a spent window alone holds nothing back (D4)" true
    (Runtime_accounts_store.account_usability rt
       { acc_exhausted_sub with standing = verified_standing }
     = Runtime_accounts_store.Usable_subscription);
  Alcotest.(check (list string)) "multi-currency credit totals (USD first, RMB->CNY; excludes kimi booster)"
    [ "$42.50"; "CNY 50.00" ]
    (Runtime_accounts_store.summarize_credit_balances_of_partition ~now_unix up);
  (* A credit plan read before its period ended: the $12.00 left of the
     included credit went with the period, the purchased $5.00 did not. *)
  let included_of_last_period =
    {
      (win
         (Wire_account_usage.Util_credit_balance
            { currency = "USD"; total = Some 20.0; remaining = 12.0 }))
      with
      resets_at_unix = Some (now_unix -. 60.0);
      observed_at_unix = now_unix -. 600.0;
    }
  in
  let purchased =
    win ~role:Wire_account_usage.Role_counts_other_use
      (Wire_account_usage.Util_credit_balance
         { currency = "USD"; total = None; remaining = 5.0 })
  in
  let unknown remaining =
    win ~role:Wire_account_usage.Role_display_only_credit
      (Wire_account_usage.Util_credit_balance
         { currency = " "; total = None; remaining })
  in
  let mixed =
    mk_acc ~id:"mixed" ~cred:(Some Wire_account_usage.Credential_configured)
      ~state:(Wire_account_usage.Account_reported [ unknown 9.0; purchased ]) ()
  in
  Alcotest.(check (list string)) "a blank currency cannot inflate the USD total"
    [ "$5.00" ] (Runtime_accounts_store.account_credit_balances_summary ~now_unix mixed);
  Alcotest.(check bool) "account summary uses the same confirmed amount" true
    (mixed.cost_state =
       Format_val.Credit_amount { currency = "USD"; total = None; remaining = 5.0 });
  List.iter
    (fun remaining ->
      Alcotest.(check bool) "unknown unit alone is neither dollars nor exhausted" true
        (Wire_account_usage.classify_account_cost_state
           (Wire_account_usage.Account_reported [ unknown remaining ]) = Format_val.Unreported))
    [ 0.0; 9.0 ];
  Alcotest.(check (list string)) "credit totals leave out a window past its reset"
    [ "$5.00" ]
    (Runtime_accounts_store.account_credit_balances_summary ~now_unix
       (mk_acc ~id:"ollama_cloud_refilled"
          ~cred:(Some Wire_account_usage.Credential_configured)
          ~state:
            (Wire_account_usage.Account_reported [ included_of_last_period; purchased ])
          ()))

let test_antigravity_subscription_gates () =
  let now_unix = 1_795_250_000.0 in
  let reset = now_unix +. 60.0 in
  let bucket ?(source = "ANTIGRAVITY_USAGE_READ") ?group ?(at = reset) id fraction =
    let model_group = match group with
      | Some index -> `Assoc [ "index", `Int index; "count", `Int 2 ]
      | None -> `Null
    in
    `Assoc
      [
        ("limitId", `String id);
        ("modelGroup", model_group);
        ( "window",
          `Assoc [ ("__typename", `String "UsageWindowKindNamed"); ("name", `String "SEVEN_DAY") ] );
        ( "utilization",
          `Assoc
            [ ("__typename", `String "UsageUtilizationFraction"); ("fraction", `Float fraction) ] );
        ("resetsAt", `Float at);
        ("observedAt", `Float now_unix);
        ("source", `String source);
        ("role", `String "GATES_MODEL_CALLS");
      ]
  in
  let account windows =
    let account_json =
      `Assoc
        [
          ("label", `String "account:1");
          ("scopeId", `String "antigravity-scope");
          ( "credentialSource",
            `Assoc
              [
                ("__typename", `String "RuntimeAccountCredentialOfficialClientHome");
                ("client", `String "antigravity");
                ("home", `String "/home/op/.antigravity");
              ] );
          ("runtimeIds", `List [ `String "antigravity.gemini" ]);
          ("credentialState", `String "CONFIGURED");
          ( "providers",
            `List [ `Assoc [ ("providerId", `String "cli"); ("displayName", `String "CLI") ] ] );
          ( "usage",
            `Assoc
              [ ("__typename", `String "RuntimeAccountUsageReported"); ("windows", `List windows) ] );
          ( "standing",
            `Assoc [ ("state", `String "VERIFIED"); ("cause", `Null); ("until", `Null) ] );
        ]
    in
    let json =
      `Assoc [ ("data", `Assoc [ ("runtimeAccounts", `List [ account_json ]) ]) ]
    in
    match Wire_account_usage.decode_provider_usage_windows json with
    | Ok { accounts = [ account ] } -> account
    | Ok _ -> Alcotest.fail "expected one quota account"
    | Error err -> Alcotest.fail err
  in
  let spent = bucket "3p-weekly" 1.0 in
  let open_limit = bucket "gemini-weekly" 0.898768 in
  let partial = account [ spent; open_limit ] in
  let all_spent = account [ spent; bucket "gemini-weekly" 1.0 ] in
  let independently_blocked =
    account [ spent; open_limit; bucket ~source:"KIMI_CODING_USAGES_READ" "weekly" 1.0 ]
  in
  (* The windows say whether a limit is spent; whether calls are held back is
     the server's standing alone (D4). *)
  let spent_at ~now_unix (acct : Wire_account_usage.account_usage) =
    let is_spent (w : Wire_account_usage.usage_window) =
      match w.utilization with
      | Wire_account_usage.Util_fraction f ->
          f >= 1.0 && not (Wire_account_usage.is_window_reset_elapsed ~now_unix w)
      | _ -> false
    in
    match acct.state with
    | Wire_account_usage.Account_reported windows ->
        Wire_account_usage.spent_gating_windows ~is_spent windows <> []
    | Wire_account_usage.Account_not_reported_since_start
    | Wire_account_usage.Account_reported_no_windows _ -> false
  in
  let usability = Runtime_accounts_store.account_usability Runtime_state.empty in
  let left = bucket ~group:0 ~at:(reset +. 60.) "left" 1.0 in
  let remaining = bucket ~group:1 "another" 0.5 in
  let groups = account [ remaining; left; bucket ~group:1 "short" 1.0 ] in
  Alcotest.(check bool) "each group has a spent limit" true (spent_at ~now_unix groups);
  Alcotest.(check bool) "the short limit has reset in one group" false
    (spent_at ~now_unix:reset groups);
  let no_end = account [ bucket ~group:1 ~at:now_unix "short" 1.0; left ] in
  Alcotest.(check bool) "a spent reading at its own reset still counts" true
    (spent_at ~now_unix no_end);
  Alcotest.(check bool) "two spent limits in one group leave another free" false
    (spent_at ~now_unix (account [ left; bucket ~group:0 "short" 1.0; remaining ]));
  Alcotest.(check bool) "a missing group cannot establish exhaustion" false
    (spent_at ~now_unix (account [left]));
  Alcotest.(check bool) "a nearly spent window is not exhausted" false
    (spent_at ~now_unix (account [left; bucket ~group:1 "partial" 0.999]));
  Alcotest.(check bool) "a grouped report leaves the server's standing in charge" true
    (usability groups = Runtime_accounts_store.Usable_subscription);
  Alcotest.(check bool) "one remaining Antigravity bucket leaves the plan open"
    false (spent_at ~now_unix partial);
  Alcotest.(check bool) "every Antigravity bucket spent is a spent limit"
    true (spent_at ~now_unix all_spent);
  Alcotest.(check bool) "an elapsed reset makes room again"
    false (spent_at ~now_unix:reset all_spent);
  Alcotest.(check bool) "a spent shared subscription gate is a spent limit"
    true (spent_at ~now_unix independently_blocked);
  Alcotest.(check bool) "a spent report the server does not hold back stays usable"
    true (usability all_spent = Runtime_accounts_store.Usable_subscription)

let test_runtime_ids_separate_accounts_sharing_a_provider () =
  let t0 = Clock.Mono.of_ns 2_000_000_000L in
  let now_unix = 1795250000.0 in
  let mk_acc ?(standing = verified_standing) ~scope ~scope_id ~provider_id
      ~runtime_ids () : Wire_account_usage.account_usage =
    {
      scope;
      scope_id;
      credential_source = Wire_account_usage.Source_env ("OPENAI_KEY_" ^ scope_id);
      runtime_ids;
      credential_state = None;
      providers = [ { id = provider_id; display_name = provider_id } ];
      state = Wire_account_usage.Account_not_reported_since_start;
      cost_state = Format_val.Unreported;
      standing;
    }
  in
  let payment_refused =
    standing ~cause:Wire_runtime_standing.Cause_payment
      Wire_runtime_standing.Blocked
  in
  let acc_team_a =
    mk_acc ~scope:"account:1" ~scope_id:"team-a" ~provider_id:"openai"
      ~runtime_ids:[ "openai.team_a" ] ()
  in
  let acc_team_b =
    mk_acc ~scope:"account:2" ~scope_id:"team-b" ~provider_id:"openai"
      ~standing:(Some payment_refused)
      ~runtime_ids:[ "openai.team_b"; "openai.team_b_mini" ] ()
  in
  let acc_legacy =
    mk_acc ~scope:"account:3" ~scope_id:"legacy" ~provider_id:"legacy"
      ~runtime_ids:[ "legacy.m1" ] ()
  in
  let mk_rt ~id ~provider_id : Wire_runtime_resolved.runtime_option =
    {
      id;
      provider_id;
      provider = provider_id;
      model = Some "m1";
      declared_reasoning_effort = None;
      is_local = false;
      credential_state = Some Wire_account_usage.Credential_configured;
      supports_image_input = None;
      supports_image_output = None;
    }
  in
  let usage : Wire_account_usage.provider_usage_windows =
    { accounts = [ acc_team_a; acc_team_b; acc_legacy ] }
  in
  let resolved : Wire_runtime_resolved.runtime_resolved_snapshot =
    {
      lanes = [];
      runtimes =
        [
          mk_rt ~id:"openai.team_a" ~provider_id:"openai";
          mk_rt ~id:"openai.team_b" ~provider_id:"openai";
          mk_rt ~id:"openai.team_b_mini" ~provider_id:"openai";
          mk_rt ~id:"legacy.m1" ~provider_id:"legacy";
        ];
    }
  in
  let mk_row ~model_id ~entry_count ~error_count ~cost :
      Wire_model_metrics.model_metrics_row =
    {
      model_id;
      entry_count;
      success_count = entry_count - error_count;
      unobserved_outcome_count = 0;
      error_count;
      avg_tok_per_sec = None;
      p50_latency_ms = None;
      p95_latency_ms = None;
      total_input_tokens = None;
      total_output_tokens = None;
      total_cache_read_tokens = None;
      total_cache_creation_tokens = None;
      cached_input = None;
      total_cost_usd = Some cost;
      total_tool_calls = 0;
      buckets = [];
    }
  in
  let metrics : Wire_runtime_metrics.runtime_metrics_snapshot =
    {
      state = Wire_runtime_metrics.Runtime_metrics_ready;
      observed_at_unix = Some now_unix;
      window_minutes = 1440;
      attributed_entries = 38;
      unattributed_entries = 0;
      runtimes =
        [
          mk_row ~model_id:"openai.team_a" ~entry_count:12 ~error_count:0
            ~cost:0.80;
          mk_row ~model_id:"openai.team_b" ~entry_count:3 ~error_count:3
            ~cost:0.10;
          mk_row ~model_id:"openai.deleted_model" ~entry_count:9 ~error_count:0
            ~cost:4.50;
          mk_row ~model_id:"openai.unscoped" ~entry_count:5 ~error_count:1
            ~cost:0.20;
          mk_row ~model_id:"legacy.m1" ~entry_count:4 ~error_count:1 ~cost:0.30;
          mk_row ~model_id:"legacy.retired" ~entry_count:5 ~error_count:1
            ~cost:0.50;
        ];
      hourly_buckets = [];
      fleet_cache_hit_pct = Observed.absent;
      fleet_cost_usd = Observed.known ~observed_at:t0 6.40;
      fleet_input_tokens = 0;
      fleet_output_tokens = 0;
      fleet_cache_read_tokens = 0;
      fleet_cache_creation_tokens = 0;
      fleet_tool_calls = 0;
    }
  in
  let rt =
    Runtime_state.empty
    |> Runtime_spend_store.apply_runtime_resolved ~observed_at:t0 resolved
    |> Runtime_accounts_store.apply_usage_windows ~observed_at:t0 usage
    |> Runtime_spend_store.apply_runtime_metrics ~observed_at:t0 metrics
  in
  Alcotest.(check bool)
    "team-a stays usable while the other openai account is refused" true
    (Runtime_accounts_store.account_usability rt acc_team_a
     = Runtime_accounts_store.Usable_api_unreported
         Runtime_accounts_store.Api_configured_unreported);
  Alcotest.(check bool)
    "team-b is held back by the standing the server sends with it" true
    (Runtime_accounts_store.account_usability rt acc_team_b
     = Runtime_accounts_store.Held_back payment_refused);
  Alcotest.(check bool)
    "an account names its key from the runtimes it lists" true
    (Runtime_accounts_store.account_usability rt acc_legacy
     = Runtime_accounts_store.Usable_api_unreported
         Runtime_accounts_store.Api_configured_unreported);
  let observed_at = Clock.Mono.after_ms t0 1 in
  let reconfigured =
    {
      resolved with
      runtimes =
        List.map
          (fun (r : Wire_runtime_resolved.runtime_option) ->
            if String.equal r.id "openai.team_a"
            then { r with model = Some "m2" }
            else r)
          resolved.runtimes;
    }
  in
  let after_reconfigure =
    Runtime_spend_store.apply_runtime_resolved ~observed_at reconfigured rt
  in
  Alcotest.(check bool)
    "calls and costs stay on their recorded runtime IDs after credential changes"
    true (Observed.to_option after_reconfigure.runtime_metrics = Some metrics)

(* Held-back accounts: a hold that ends on its own first, then one that
   waits on a fix, then an account no runtime uses, whatever their names. *)
let test_held_back_accounts_order () =
  let now_unix = 1795250000.0 in
  let account scope_id standing : Wire_account_usage.account_usage =
    {
      scope = "account:" ^ scope_id;
      scope_id;
      credential_source = Wire_account_usage.Source_env "K";
      runtime_ids = [];
      credential_state = None;
      providers = [ { id = scope_id; display_name = scope_id } ];
      state = Wire_account_usage.Account_not_reported_since_start;
      cost_state = Format_val.Unreported;
      standing;
    }
  in
  let rt =
    Runtime_accounts_store.apply_usage_windows ~observed_at:t0
      {
        accounts =
          [
            account "a-unused" None;
            account "b-blocked"
              (Some
                 (standing ~cause:Wire_runtime_standing.Cause_credential
                    Wire_runtime_standing.Blocked));
            account "c-deferred"
              (Some
                 (standing ~cause:Wire_runtime_standing.Cause_rate
                    ~until:(now_unix +. 60.0) Wire_runtime_standing.Deferred));
          ];
      }
      Runtime_state.empty
  in
  Alcotest.(check (list string)) "dated hold, undated hold, unused account"
    [ "c-deferred"; "b-blocked"; "a-unused" ]
    (List.map
       (fun ((a : Wire_account_usage.account_usage), _) -> a.scope_id)
       (Runtime_accounts_store.partition_accounts_by_usability ~now_unix rt).unusable)

(* The account read carries the standing the server decided (RFC quotas D4):
   an object, or null for an account no runtime uses. A word the TUI does not
   know, a half-given end time and a missing field are errors, not a guess. *)
let test_account_standing_wire () =
  let decode fields =
    let account =
      `Assoc
        ([
           ("label", `String "account:1");
           ("scopeId", `String "acct");
           ( "credentialSource",
             `Assoc [ ("__typename", `String "RuntimeAccountCredentialEnv"); ("name", `String "K") ] );
           ("runtimeIds", `List [ `String "rt.a" ]);
           ("credentialState", `String "CONFIGURED");
           ("providers", `List []);
           ( "usage",
             `Assoc
               [ ("__typename", `String "RuntimeAccountUsageNotReported"); ("since", `Float 1795250000.0) ] );
         ]
        @ fields)
    in
    Result.map
      (fun (u : Wire_account_usage.provider_usage_windows) ->
        List.map (fun (a : Wire_account_usage.account_usage) -> a.standing) u.accounts)
      (Wire_account_usage.decode_provider_usage_windows
         (`Assoc [ ("data", `Assoc [ ("runtimeAccounts", `List [ account ]) ]) ]))
  in
  let standing_json ?(cause = `Null) ?(until = `Null) state =
    ( "standing",
      `Assoc [ ("state", `String state); ("cause", cause); ("until", until) ] )
  in
  let until_json ?by at =
    `Assoc
      (("at", `Float at)
       :: (match by with None -> [] | Some by -> [ ("by", `String by) ]))
  in
  Alcotest.(check bool) "a verified standing decodes" true
    (decode [ standing_json "VERIFIED" ] = Ok [ verified_standing ]);
  Alcotest.(check bool) "a deferral keeps its end and who set it" true
    (decode
       [ standing_json ~cause:(`String "RATE")
           ~until:(until_json ~by:"MASC" 1795250600.0) "DEFERRED" ]
     = Ok
         [ Some
             { Wire_runtime_standing.state = Wire_runtime_standing.Deferred;
               cause = Some Wire_runtime_standing.Cause_rate;
               until = Some (1795250600.0, Wire_runtime_standing.By_masc) } ]);
  Alcotest.(check bool) "null is an account no runtime uses" true
    (decode [ ("standing", `Null) ] = Ok [ None ]);
  Alcotest.(check bool) "an unknown state is refused" true
    (Result.is_error (decode [ standing_json "RESTING" ]));
  Alcotest.(check bool) "an unknown cause is refused" true
    (Result.is_error (decode [ standing_json ~cause:(`String "QUOTA") "BLOCKED" ]));
  Alcotest.(check bool) "an end without who set it is refused" true
    (Result.is_error
       (decode [ standing_json ~until:(until_json 1795250600.0) "DEFERRED" ]));
  Alcotest.(check bool) "an account without standing is refused" true
    (Result.is_error (decode []))

let test_setup_login_epoch_advance_clears_pending_and_allows_cancel () =
  let t0 = Clock.Mono.of_ns 10_000_000_000L in
  let t1 = Clock.Mono.after_s t0 1.0 in
  let t2 = Clock.Mono.after_s t0 2.0 in
  let t3 = Clock.Mono.after_s t2 5.0 in
  let admin_whoami : Wire_common.auth_whoami =
    match Rbac.admin_session with
    | Rbac.Signed_in { principal; role; binding; _ } ->
        { principal; role; binding }
    | Rbac.Probing_health | Rbac.Probing_identity _
    | Rbac.Signed_out _ | Rbac.Auth_unavailable _ ->
        Alcotest.fail "admin_session must be Signed_in"
  in
  let complete_handshake ?(whoami = admin_whoami) ~now (m : Model.t) =
    let m1, _ =
      Update.step ~now m
        (Msg.Server_health_result
           { epoch = m.epoch; result = Ok (sample_health ()) })
    in
    Update.step ~now m1
      (Msg.Http_reply
         { epoch = m1.epoch; reply = Msg.Reply_auth_whoami (Ok whoami) })
  in
  let has_cancel ~epoch ~login_id cmds =
    List.exists
      (function
        | Cmd.Http_post
            { epoch = cmd_epoch; req = Cmd.Post_setup_login_cancel { login_id = lid } } ->
            Epoch.equal cmd_epoch epoch && String.equal lid login_id
        | _ -> false)
      cmds
  in
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()
    |> complete_handshake ~now:t0 |> fst
  in
  let m_account, _ = Update.step ~now:t0 m0 (Msg.Key_event (char_key "@")) in
  let attempt, runtime =
    Runtime_accounts_store.begin_setup_login m_account.runtime
  in
  let receipt : Wire_setup_login.setup_login_receipt =
    {
      login_id = "login-e1";
      integration_id = "codex_cli";
      status = "pending";
      account = None;
      account_ref = None;
      authentication = None;
    }
  in
  let m_started, _ =
    Update.step ~now:t0 { m_account with runtime }
      (Msg.Http_reply
         {
           epoch = m_account.epoch;
           reply =
             Msg.Reply_setup_login_receipt
               { origin = Msg.Login_stream { attempt }; result = Ok receipt };
         })
  in
  (* Flow 1: open Setup_login_input_form with pending input + cancelling flag,
     advance epoch E1 -> E2 via handshake as the same Admin. *)
  let m_form, _ = Update.step ~now:t0 m_started (Msg.Key_event (char_key "e")) in
  let m_submitted, _ =
    Update.step ~now:t0 m_form (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "E1 input submission marks pending_input" true
    (Option.is_some m_submitted.runtime.setup_login_pending_input);
  Alcotest.(check bool) "E1 Setup_login_input_form stays open while awaiting ack" true
    (Option.is_some m_submitted.inline_modal);
  let m_e1_stuck =
    {
      m_submitted with
      runtime =
        {
          m_submitted.runtime with
          setup_login_input_ready = true;
          setup_login_cancelling = true;
        };
    }
  in
  let e1 = m_e1_stuck.epoch in
  let m_e2_probe, _ =
    Update.step ~now:t1 m_e1_stuck (Msg.Server_start_result (Ok ()))
  in
  let m_e2, _ = complete_handshake ~now:t2 m_e2_probe in
  Alcotest.(check bool) "epoch advanced E1 -> E2" false
    (Epoch.equal e1 m_e2.epoch);
  Alcotest.(check bool) "Setup_login_input_form modal closed on epoch advance" true
    (Option.is_none m_e2.inline_modal);
  Alcotest.(check bool) "Account overlay restored after Setup_login_input_form closes" true
    (Option.equal Nav.equal_overlay m_e2.nav.overlay (Some Nav.Account));
  Alcotest.(check bool) "setup_login_stream_lost marked true on epoch advance" true
    m_e2.runtime.setup_login_stream_lost;
  Alcotest.(check bool) "setup_login_input_ready cleared on epoch advance" false
    m_e2.runtime.setup_login_input_ready;
  Alcotest.(check (option int)) "setup_login_pending_input cleared on epoch advance"
    None m_e2.runtime.setup_login_pending_input;
  Alcotest.(check bool) "setup_login_cancelling cleared on epoch advance" false
    m_e2.runtime.setup_login_cancelling;
  let m_after_x, cmds_x = Update.step ~now:t3 m_e2 (Msg.Key_event (char_key "x")) in
  Alcotest.(check bool) "[x] dispatches fresh E2 cancel command after epoch advance" true
    (has_cancel ~epoch:m_e2.epoch ~login_id:"login-e1" cmds_x);
  Alcotest.(check bool) "[x] re-arms setup_login_cancelling for the new E2 request" true
    m_after_x.runtime.setup_login_cancelling;

  (* Flow 2: pressing [x] then [r] on Account overlay advances epoch and clears
     cancelling deadlock once the same Admin reconnects. *)
  let m_e1_cancelling, cmds_cancel_e1 =
    Update.step ~now:t0 m_started (Msg.Key_event (char_key "x"))
  in
  Alcotest.(check bool) "E1 [x] dispatches cancel in E1" true
    (has_cancel ~epoch:m_started.epoch ~login_id:"login-e1" cmds_cancel_e1);
  Alcotest.(check bool) "E1 [x] sets setup_login_cancelling" true
    m_e1_cancelling.runtime.setup_login_cancelling;
  let m_r_probe, _ =
    Update.step ~now:t1 m_e1_cancelling (Msg.Key_event (char_key "r"))
  in
  let m_r_e2, _ = complete_handshake ~now:t2 m_r_probe in
  Alcotest.(check bool) "[r] on Account overlay advances epoch" false
    (Epoch.equal m_started.epoch m_r_e2.epoch);
  Alcotest.(check bool) "[r] marks login stream lost" true
    m_r_e2.runtime.setup_login_stream_lost;
  Alcotest.(check bool) "[r] clears stale setup_login_cancelling" false
    m_r_e2.runtime.setup_login_cancelling;
  let m_after_e, _ = Update.step ~now:t3 m_r_e2 (Msg.Key_event (char_key "e")) in
  Alcotest.(check bool) "[e] refuses to open input form on disconnected stream" true
    (Option.is_none m_after_e.inline_modal);
  let _, cmds_cancel_e2 =
    Update.step ~now:t3 m_r_e2 (Msg.Key_event (char_key "x"))
  in
  Alcotest.(check bool) "[x] after [r] dispatches fresh E2 cancel command" true
    (has_cancel ~epoch:m_r_e2.epoch ~login_id:"login-e1" cmds_cancel_e2);

  (* Flow 3: another Admin may start logins too, and sees nothing of this one,
     whether the reconnect or the running session says who it is now. *)
  let another : Wire_common.auth_whoami =
    { admin_whoami with principal = { kind = Rbac.Human; id = "another-admin" } }
  in
  let m_shown =
    {
      m_started with
      runtime =
        {
          m_started.runtime with
          setup_login_device_code = Some "ABCD-1234";
          setup_login_output_lines = [ "Enter the code" ];
        };
    }
  in
  let reconnected, _ =
    let probe, _ = Update.step ~now:t1 m_shown (Msg.Server_start_result (Ok ())) in
    complete_handshake ~whoami:another ~now:t2 probe
  in
  let switched, _ =
    Update.step ~now:t1 m_shown
      (Msg.Http_reply
         { epoch = m_shown.epoch; reply = Msg.Reply_auth_whoami (Ok another) })
  in
  List.iter
    (fun (label, (m : Model.t)) ->
      Alcotest.(check bool) (label ^ ": the other Admin is signed in") true
        (match m.auth_session with
         | Rbac.Signed_in { principal; _ } -> String.equal principal.id "another-admin"
         | Rbac.Probing_health | Rbac.Probing_identity _
         | Rbac.Signed_out _ | Rbac.Auth_unavailable _ -> false);
      Alcotest.(check bool) (label ^ ": the last person's login is gone") true
        (Option.is_none m.runtime.setup_login
         && Option.is_none m.runtime.setup_login_device_code
         && List.is_empty m.runtime.setup_login_output_lines))
    [ "reconnect", reconnected; "whoami", switched ]

let suites =
  [ ( "runtime_usability"
    , [ Alcotest.test_case "usability partition, credential state & currency totals"
            `Quick test_runtime_usability_partition_and_currency_summary
      ; Alcotest.test_case "Antigravity gates alternatives as a group"
            `Quick test_antigravity_subscription_gates
      ; Alcotest.test_case "runtime_ids separate accounts sharing a provider"
            `Quick test_runtime_ids_separate_accounts_sharing_a_provider
      ; Alcotest.test_case "the account read carries the server's standing"
            `Quick test_account_standing_wire
      ; Alcotest.test_case "held-back accounts: dated, undated, unused"
            `Quick test_held_back_accounts_order
      ] )
  ; ( "keeper_runtime_account"
    , [ Alcotest.test_case "runtime label account email and its reads" `Quick
            test_keeper_runtime_account_email
      ] )
  ; ( "oauth_auto_open_and_event_reads"
    , [ Alcotest.test_case
            "setup login URL/input_ready, keeper OAuth auto-open & reads on change, GitHub device auto-open"
            `Quick test_oauth_auto_open_input_and_event_reads
      ; Alcotest.test_case "attempt ownership, terminal receipts and bounded retry"
            `Quick test_oauth_read_lifecycle
      ; Alcotest.test_case "epoch advance detaches active setup login and clears pending input/cancel"
            `Quick test_setup_login_epoch_advance_clears_pending_and_allows_cancel
      ] )
  ; ( "runtime_setup"
    , [ Alcotest.test_case "Memory OS internals fetch + Runtime assignment/key/login setup cmds"
            `Quick test_tui_memory_os_internals_fetch_and_setup_cmds
      ] )
  ]
