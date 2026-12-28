open Masc_tui_core
open Masc_tui_net
open Masc_tui_store
open Masc_tui_app
open Test_app_fixture

let credential_testable : Http_client.credential Alcotest.testable =
  let pp fmt = function
    | Http_client.No_credential -> Format.pp_print_string fmt "No_credential"
    | Http_client.Bearer_token s -> Format.fprintf fmt "Bearer_token(%S)" s
    | Http_client.Session_cookie { raw_value; csrf_token } ->
        Format.fprintf fmt "Session_cookie(%S, csrf=%S)" raw_value csrf_token
  in
  Alcotest.testable pp Http_client.equal_credential

let make_test_cookie_raw ~id ~fill =
  id ^ "." ^ String.make 64 fill

let test_cmd_executor_auth_and_headers () =
  let tmp = make_temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree tmp)
    (fun () ->
      let session_path = Local_operator_login.local_operator_session_path ~base_path:tmp in
      let pat_path = Local_operator_login.local_operator_pat_path ~base_path:tmp in
      Alcotest.(check bool) "session path uses Common.masc_dirname" true
        (contains_substring ~needle:Common.masc_dirname session_path);
      Alcotest.(check credential_testable) "missing files return No_credential"
        Http_client.No_credential
        (Local_operator_login.load_local_credential ~getenv:empty_env ~base_path:tmp ());
      Fs_compat.mkdir_p (Filename.dirname session_path);
      (* Fallback local-operator.pat loads as Bearer_token when session is absent *)
      Out_channel.with_open_text pat_path (fun oc ->
          Out_channel.output_string oc "  local-pat-fallback-1 \n");
      Alcotest.(check credential_testable) "loads local-operator.pat fallback"
        (Http_client.Bearer_token "local-pat-fallback-1")
        (Local_operator_login.load_local_credential ~getenv:empty_env ~base_path:tmp ());
      (* Valid local-operator.session takes precedence over local-operator.pat *)
      let raw_cookie = make_test_cookie_raw ~id:"sess-local-1" ~fill:'a' in
      let expected_csrf =
        match Http_client.csrf_token_of_session_cookie raw_cookie with
        | Some c -> c
        | None -> Alcotest.fail "expected valid CSRF token for test cookie"
      in
      let expected_session =
        Http_client.Session_cookie
          { raw_value = raw_cookie; csrf_token = expected_csrf }
      in
      Out_channel.with_open_text session_path (fun oc ->
          Out_channel.output_string oc ("  " ^ raw_cookie ^ " \n"));
      Alcotest.(check credential_testable) "loads local-operator.session"
        expected_session
        (Local_operator_login.load_local_credential ~getenv:empty_env ~base_path:tmp ());
      (* $MASC_TOKEN overrides disk session *)
      let env_override = function
        | "MASC_TOKEN" -> Some "env-override-tok"
        | _ -> None
      in
      Alcotest.(check credential_testable) "MASC_TOKEN overrides local session"
        (Http_client.Bearer_token "env-override-tok")
        (Local_operator_login.load_local_credential ~getenv:env_override ~base_path:tmp ());
      (* --token overrides $MASC_TOKEN and disk session, emits Bearer without Cookie *)
      (match
         Cli_args.parse ~env:empty_env [ "--token"; "cli-pat-token-123" ]
       with
      | Cli_args.Run cfg ->
          Alcotest.(check (option string)) "--token parsed into config"
            (Some "cli-pat-token-123") cfg.token;
          let ep_tok = Local_operator_login.endpoint_of_cli cfg in
          let hdrs_tok = Http_client.build_headers ep_tok in
          Alcotest.(check (option string)) "--token injects Bearer header"
            (Some "Bearer cli-pat-token-123")
            (List.assoc_opt "Authorization" hdrs_tok);
          Alcotest.(check (option string)) "--token omits Cookie header" None
            (List.assoc_opt "Cookie" hdrs_tok)
      | Cli_args.Info _ ->
          Alcotest.fail "expected Run for --token"
      | Cli_args.Parse_error msg ->
          Alcotest.fail ("unexpected --token error: " ^ msg));
      (match
         Cli_args.parse ~env:empty_env [ "--token"; "bad token with space" ]
       with
      | Cli_args.Parse_error _ -> ()
      | Cli_args.Run _ | Cli_args.Info _ ->
          Alcotest.fail "expected --token with whitespace to be rejected");
      (match
         Cli_args.parse ~env:empty_env [ "--token"; "   " ]
       with
      | Cli_args.Parse_error _ -> ()
      | Cli_args.Run _ | Cli_args.Info _ ->
          Alcotest.fail "expected blank --token to be rejected");

      let cli : Cli_args.config =
        {
          scheme = "http";
          host = "127.0.0.1";
          port = 8935;
          base_path = Ok tmp;
          workspace = "test";
          theme = Theme.Midnight;
          themes_dir = None;
          lang = Say.Lang_en;
          theme_explicit = false;
          lang_explicit = false;
          url_explicit = false;
          base_path_explicit = false;
          auto_start = false;
          token = None;
        }
      in
      let ep =
        Local_operator_login.endpoint_of_cli ~getenv:empty_env cli
        |> fun e ->
        Http_client.with_guard e
          {
            expected_instance = Some "inst-99";
            expected_workspace = Some "sha-abc";
          }
      in
      let safe_headers = Http_client.build_headers ep in
      let find_safe k = List.assoc_opt k safe_headers in
      Alcotest.(check (option string)) "Session_cookie GET injects Cookie header"
        (Some (Http_client.session_cookie_name ^ "=" ^ raw_cookie))
        (find_safe "Cookie");
      Alcotest.(check (option string)) "Session_cookie GET injects Origin header"
        (Some "http://127.0.0.1:8935")
        (find_safe "Origin");
      Alcotest.(check (option string)) "Session_cookie GET omits Authorization" None
        (find_safe "Authorization");
      Alcotest.(check (option string)) "Session_cookie GET omits CSRF header" None
        (find_safe Http_client.csrf_header_name);
      Alcotest.(check (option string)) "Instance guard header"
        (Some "inst-99")
        (find_safe Http_client.expected_instance_header);
      Alcotest.(check (option string)) "Workspace guard header"
        (Some "sha-abc")
        (find_safe Http_client.expected_workspace_header);
      let unsafe_headers = Http_client.build_headers ~unsafe:true ep in
      Alcotest.(check (option string)) "Session_cookie POST injects Cookie"
        (Some (Http_client.session_cookie_name ^ "=" ^ raw_cookie))
        (List.assoc_opt "Cookie" unsafe_headers);
      Alcotest.(check (option string)) "Session_cookie POST injects Origin"
        (Some "http://127.0.0.1:8935")
        (List.assoc_opt "Origin" unsafe_headers);
      Alcotest.(check (option string)) "Session_cookie POST injects CSRF header"
        (Some expected_csrf)
        (List.assoc_opt Http_client.csrf_header_name unsafe_headers);
      Alcotest.(check (option string)) "Session_cookie POST never injects Authorization"
        None
        (List.assoc_opt "Authorization" unsafe_headers);
      (* Defense-in-depth: never emit Cookie + Authorization together *)
      let conflict_headers =
        Http_client.build_headers
          ~extra:[ ("Authorization", "Bearer external-tok") ]
          ~unsafe:true ep
      in
      Alcotest.(check (option string)) "no Cookie added when Authorization present"
        None
        (List.assoc_opt "Cookie" conflict_headers);
      (* Set-Cookie extraction *)
      let fresh_cookie = make_test_cookie_raw ~id:"sess-local-2" ~fill:'c' in
      let parsed_cookie =
        Http_client.parse_set_session_cookie
          [
            ("Set-Cookie", "other=val; Path=/");
            ( "set-cookie"
            , Printf.sprintf
                "%s=%s; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=604800"
                Http_client.session_cookie_name fresh_cookie );
          ]
      in
      Alcotest.(check (option string)) "parses __Host-masc_session from Set-Cookie"
        (Some fresh_cookie) parsed_cookie;
      Alcotest.(check (option string)) "clearing Set-Cookie returns None" None
        (Http_client.parse_set_session_cookie
           [
             ( "Set-Cookie"
             , Http_client.session_cookie_name ^ "=" ^ fresh_cookie ^ "; Path=/" );
             ( "Set-Cookie"
             , Http_client.session_cookie_name ^ "=; Path=/; Max-Age=0" );
           ]);
      Alcotest.(check (option string)) "negative Max-Age Set-Cookie clears cookie"
        None
        (Http_client.parse_set_session_cookie
           [
             ( "Set-Cookie"
             , Http_client.session_cookie_name ^ "=" ^ fresh_cookie ^ "; Path=/" );
             ( "Set-Cookie"
             , Http_client.session_cookie_name ^ "=" ^ fresh_cookie
               ^ "; Path=/; Max-Age=-1" );
           ]);
      (* Hard-linked local-operator.session (st_nlink > 1) is rejected *)
      let hardlink_path = Filename.concat tmp "session-hardlink" in
      Unix.link session_path hardlink_path;
      Fun.protect
        ~finally:(fun () ->
          try Unix.unlink hardlink_path with Unix.Unix_error _ -> ())
        (fun () ->
          Alcotest.(check credential_testable)
            "hard-linked local-operator.session falls back past rejected session"
            (Http_client.Bearer_token "local-pat-fallback-1")
            (Local_operator_login.load_local_credential ~getenv:empty_env ~base_path:tmp ()));
      Alcotest.(check string) "observer_stream_path is /api/v1/auth/events"
        "/api/v1/auth/events"
        Masc_tui_protocol.Wire_observer.observer_stream_path;
      Alcotest.(check string) "Sse_hub Observer path is /api/v1/auth/events"
        "/api/v1/auth/events"
        (Sse_hub.Stream_spec.path Sse_hub.Stream_spec.Observer);
      Alcotest.(check string) "endpoint URL"
        "http://127.0.0.1:8935/health"
        (Http_client.build_url ep ~path:"/health"))

let test_cmd_executor_mappings_and_url_safety () =
  let ids =
    [
      Subscriptions.Stream_observer;
      Subscriptions.Stream_fleet;
      Subscriptions.Stream_model_metrics;
      Subscriptions.Stream_tool_metrics_series;
      Subscriptions.Stream_logs { since_seq = Some 12 };
    ]
  in
  List.iter
    (fun id ->
      let spec = Hub_messages.stream_spec_of_id id in
      let roundtrip = Hub_messages.stream_id_of_kind spec.kind in
      Alcotest.(check bool) "stream id roundtrip" true
        (Subscriptions.equal_stream_id id roundtrip))
    ids;
  let reads_as_url text = Option.is_some (External_url.of_string text) in
  Alcotest.(check bool) "https url allowed" true
    (reads_as_url "https://github.com/jeong-sik/masc");
  Alcotest.(check bool) "http url allowed" true
    (reads_as_url "http://127.0.0.1:8935/health");
  Alcotest.(check bool) "file url rejected" false (reads_as_url "file:///etc/passwd");
  Alcotest.(check bool) "newline url rejected" false
    (reads_as_url "https://example.com/\nrm -rf /");
  Alcotest.(check (option string)) "runtime editor has no local target" None
    (Terminal_handoff.editor_file_path ~base_path:"/tmp/base" Cmd.Edit_runtime_toml);
  Alcotest.(check (option string)) "wiki target has no local file path" None
    (Terminal_handoff.editor_file_path ~base_path:"/tmp/base"
       (Cmd.Edit_wiki_page "arch"))

(* A server started on a folder makes it a workspace, so the TUI starts one only
   for a workspace it found. [masc] on this PATH just leaves a file. *)
let test_no_workspace_starts_no_server () =
  let folder = Unix.realpath (make_temp_dir ()) in
  let bin = make_temp_dir () in
  let ran = Filename.concat bin "ran" in
  let masc = Filename.concat bin "masc" in
  Out_channel.with_open_bin masc (fun oc ->
      Printf.fprintf oc "#!/bin/sh\n: > %s\n" (Filename.quote ran));
  Unix.chmod masc 0o700;
  let path = Sys.getenv_opt "PATH" in
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "PATH" (Option.value ~default:"" path);
      Fs_compat.remove_tree folder;
      Fs_compat.remove_tree bin)
    (fun () ->
      Unix.putenv "PATH" bin;
      let cli =
        match Cli_args.parse ~env:empty_env ~cwd:folder [ "--port"; "1" ] with
        | Cli_args.Run cli -> cli
        | Cli_args.Info _ | Cli_args.Parse_error _ ->
            Alcotest.fail "a TUI without a workspace still runs"
      in
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      let io = Io_domain.start ~sw ~env in
      let worker = Worker_pool.create ~sw (Eio.Stdenv.domain_mgr env) in
      let bus = Executor_bus.create_bus () in
      let exec =
        Executor_state.create ~sw ~io ~worker ~clock:env#clock ~cli ~bus
          ~on_quit:ignore ~on_restart:ignore ()
      in
      Fun.protect
        ~finally:(fun () -> Cmd_executor.shutdown exec)
        (fun () ->
          Cmd_executor.execute exec Cmd.Start_local_server;
          let refusals =
            List.filter
              (function
                | Ui_bus.Stream_event (Msg.Server_start_result (Error _)) -> true
                | _ -> false)
              (Ui_bus.drain bus)
          in
          Alcotest.(check int) "the start is refused at once" 1 (List.length refusals);
          Alcotest.(check bool) "no server program ran" false (Sys.file_exists ran);
          Alcotest.(check (array string)) "the folder is as it was" [||]
            (Sys.readdir folder)))

let test_cmd_executor_dispatch_and_cancellation () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let io = Io_domain.start ~sw ~env in
  let worker = Worker_pool.create ~sw (Eio.Stdenv.domain_mgr env) in
  let woken = Atomic.make 0 in
  let bus =
    Executor_bus.create_bus ~on_wake:(fun () -> Atomic.incr woken) ()
  in
  let quit_seen = ref None in
  let restart_seen = ref false in
  let probe_caps : Voice_runner.capabilities =
    {
      recorder_available = true;
      recorder_cmd = Some "rec";
      stt_available = true;
    }
  in
  let fake_voice : Voice_runner.backend =
    {
      probe = (fun () -> Ok probe_caps);
      record_until_stopped =
        (fun ~device:_ ~stop_signal ~on_level:_ ->
          Eio.Promise.await stop_signal;
          Error "stopped");
      transcribe = (fun ~audio_path:_ -> Ok "hello");
      cleanup_audio = (fun ~audio_path:_ -> ());
    }
  in
  let cli : Cli_args.config =
    {
      scheme = "http";
      host = "127.0.0.1";
      port = 8935;
      base_path = Ok "/tmp";
      workspace = "test";
      theme = Theme.Midnight;
      themes_dir = None;
      lang = Say.Lang_en;
      theme_explicit = false;
      lang_explicit = false;
      url_explicit = false;
      base_path_explicit = false;
      auto_start = false;
      token = None;
    }
  in
  (* Run executor inside a nested switch to verify clean cancellation teardown. *)
  (match
     Eio.Switch.run (fun exec_sw ->
         let exec =
           Executor_state.create ~sw:exec_sw ~io ~worker ~clock ~cli ~bus
             ~bearer_token:(Some "tok-1") ~voice_backend:fake_voice
             ~on_quit:(fun r -> quit_seen := Some r)
             ~on_restart:(fun () -> restart_seen := true)
             ()
         in
         Cmd_executor.execute_all exec
           [
             Cmd.Update_workspace_guard
               { instance_id = Some "inst-1"; workspace_sha256 = Some "ws-1" };
             Cmd.Start_local_server;
             Cmd.Voice_cmd Cmd.Probe_capabilities;
             Cmd.Restart_tui;
             Cmd.Quit Exit_reason.Quit_key;
           ];
         let ep = Executor_state.current_endpoint exec in
         Alcotest.(check (option string)) "guard instance updated"
           (Some "inst-1") ep.guard.expected_instance;
         Alcotest.(check (option string)) "guard workspace updated"
           (Some "ws-1") ep.guard.expected_workspace;
         (* Runtime Set_bearer_token updates endpoint synchronously and clears cleanly *)
         Cmd_executor.execute exec (Cmd.Set_bearer_token (Some "  pat-runtime-42  "));
         Alcotest.(check credential_testable) "Set_bearer_token updates credential"
           (Http_client.Bearer_token "pat-runtime-42")
           (Executor_state.current_endpoint exec).credential;
         Cmd_executor.execute exec (Cmd.Set_bearer_token None);
         Alcotest.(check credential_testable) "Set_bearer_token None clears credential"
           Http_client.No_credential
           (Executor_state.current_endpoint exec).credential;
         Alcotest.(check bool) "restart callback fired" true !restart_seen;
         (match !quit_seen with
         | Some Exit_reason.Quit_key -> ()
         | Some _ | None -> Alcotest.fail "expected Quit_key callback");
         (* Allow forked voice probe fiber to publish onto Ui_bus. *)
         Eio.Time.sleep clock 0.02;
         let items = Ui_bus.drain bus in
         let saw_start_err = ref false in
         let saw_voice_caps = ref false in
         List.iter
           (fun item ->
             match item with
             | Ui_bus.Stream_event msg -> (
                 match msg with
                 | Msg.Server_start_result (Error _) -> saw_start_err := true
                 | Msg.Voice_event
                     (Msg.Voice_capabilities { stt_available = true; _ }) ->
                     saw_voice_caps := true
                 | Msg.Server_start_result (Ok _)
                 | Msg.Voice_event
                     ( Msg.Voice_capabilities { stt_available = false; _ }
                     | Msg.Voice_started
                     | Msg.Voice_level _
                     | Msg.Voice_transcribing
                     | Msg.Voice_idle
                     | Msg.Voice_transcript _
                     | Msg.Voice_failed _ )
                 | Msg.Boot
                 | Msg.Key_event _
                 | Msg.Paste_text _
                 | Msg.Mouse_event _
                 | Msg.Terminal_focus _
                 | Msg.Resize _
                 | Msg.Tick _
                 | Msg.Server_health_result _
                 | Msg.Http_reply _
                 | Msg.Sse_event _
                 | Msg.Sse_freshness _
                 | Msg.Chat_stream_chunk _
                 | Msg.Chat_stream_done _
                 | Msg.Chat_stream_decode_warning _
                 | Msg.Memory_diagram_progressed _
                 | Msg.Memory_diagram_rendered _
                 | Msg.Github_login_chunk _
                 | Msg.Github_login_done _
                 | Msg.Setup_login_output _
                 | Msg.Setup_login_input_ready _
                 | Msg.Models_told _
  | Msg.Attachment_uploaded _
  | Msg.Inspector_image_fetched _
                 | Msg.Stream_gap _ ->
                     ())
             | Ui_bus.Snapshot _ | Ui_bus.Stream_gap _ -> ())
           items;
         Alcotest.(check bool) "auto-start disabled error delivered" true
           !saw_start_err;
         Alcotest.(check bool) "voice capabilities delivered" true
           !saw_voice_caps;
         Alcotest.(check bool) "wake callback triggered" true
           (Atomic.get woken > 0);
         (* Start an active PTT recording fiber, then cancel exec_sw to verify
            cancellation propagates cleanly without deadlock or swallowed Cancelled. *)
         Cmd_executor.execute exec
           (Cmd.Voice_cmd (Cmd.Start_ptt { device = None }));
         Eio.Fiber.yield ();
         Cmd_executor.shutdown exec;
         Eio.Switch.fail exec_sw Exit)
   with
  | () -> Alcotest.fail "expected switch cancellation with Exit"
  | exception Exit -> ())

(* [s] while the automatic start still waits. A second server would be refused
   the workspace the first one holds. *)
let test_a_second_start_joins_the_first () =
  let dir = make_temp_dir () in
  let starts = Filename.concat dir "starts" in
  let release = Filename.concat dir "release" in
  let masc = Filename.concat dir "masc" in
  let path = Sys.getenv_opt "PATH" in
  Fun.protect
    ~finally:(fun () ->
      (match path with
       | Some path -> Unix.putenv "PATH" path
       | None -> Unix.unsetenv "PATH");
      Fs_compat.remove_tree dir)
  @@ fun () ->
  Out_channel.with_open_bin masc (fun oc ->
      Printf.fprintf oc
        "#!/bin/sh\n\
         echo started >> %s\n\
         while [ -d %s ] && ! [ -e %s ]; do /bin/sleep 0.05; done\n\
         exit 3\n"
        (Filename.quote starts) (Filename.quote dir) (Filename.quote release));
  Unix.chmod masc 0o700;
  Unix.putenv "PATH" dir;
  let port =
    let socket = Unix.socket ~cloexec:true Unix.PF_INET Unix.SOCK_STREAM 0 in
    Fun.protect ~finally:(fun () -> Unix.close socket) @@ fun () ->
    Unix.bind socket (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
    match Unix.getsockname socket with
    | Unix.ADDR_INET (_, port) -> port
    | Unix.ADDR_UNIX _ -> Alcotest.fail "expected a TCP port"
  in
  let cli =
    match
      Cli_args.parse ~env:empty_env ~cwd:dir
        [ "--base-path"; dir; "--port"; string_of_int port ]
    with
    | Cli_args.Run cli -> cli
    | _ -> Alcotest.fail "expected a local endpoint"
  in
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 20. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let io = Io_domain.start ~sw ~env in
  let worker = Worker_pool.create ~sw env#domain_mgr in
  let bus = Executor_bus.create_bus () in
  let exec =
    Executor_state.create ~sw ~io ~worker ~clock:env#clock ~cli ~bus ~bearer_token:None
      ~on_quit:ignore ~on_restart:ignore ()
  in
  Fun.protect ~finally:(fun () -> Cmd_executor.shutdown exec) @@ fun () ->
  let start () = Cmd_executor.execute exec Cmd.Start_local_server in
  let started () =
    match In_channel.with_open_bin starts In_channel.input_lines with
    | lines -> List.length lines
    | exception Sys_error _ -> 0
  in
  let ended = ref 0 in
  let count_ends () =
    List.iter
      (function
        | Ui_bus.Stream_event (Msg.Server_start_result (Error _)) -> incr ended
        | Ui_bus.Stream_event _ | Ui_bus.Snapshot _ | Ui_bus.Stream_gap _ -> ())
      (Ui_bus.drain bus);
    !ended
  in
  let rec wait_until reached =
    if not (reached ()) then begin
      Eio.Time.sleep env#clock 0.01;
      wait_until reached
    end
  in
  start ();
  wait_until (fun () -> started () = 1);
  start ();
  (* Only now can the server end, so both requests were waiting for it. *)
  Out_channel.with_open_bin release ignore;
  wait_until (fun () -> count_ends () = 1);
  Alcotest.(check int) "both requests started one server" 1 (started ());
  start ();
  wait_until (fun () -> count_ends () = 2);
  Alcotest.(check int) "a request after its end starts another" 2 (started ())

let test_health_anon_fallback_and_explicit_token_override () =
  let module W = Masc_tui_protocol.Wire_common in
  let rec ensure_dir dir =
    if Sys.file_exists dir then ()
    else begin
      ensure_dir (Filename.dirname dir);
      Unix.mkdir dir 0o700
    end
  in
  let base_ep : Http_client.endpoint =
    {
      scheme = "http";
      host = Host_address.(url_host_of_string loopback_peer);
      port = 8935;
      credential = Http_client.Bearer_token "tok-initial";
      guard = Http_client.no_guard;
    }
  in
  let public_health : W.server_health =
    {
      ok = true;
      live = Some true;
      ready = Some true;
      phase = Some "ready";
      status = "ok";
      version = "0.99.0";
      binary_commit = None;
      uptime_display = None;
      uptime_sec = None;
      scope = W.Public_health;
      gc = None;
      active_keepers = None;
      auth_methods = Rbac.default_auth_methods;
    }
  in
  let full_health : W.server_health =
    {
      public_health with
      scope =
        W.Full_health
          {
            instance_id = Some "inst-1";
            base_path = "/tmp";
            masc_root = "/tmp/.masc";
            workspace_sha256 = Some "sha-1";
          };
    }
  in
  (* 1. Pure fetch_health_with_anon_fallback: 401 & 403 with credential retry ONCE anonymously *)
  let session_cred =
    match
      Http_client.session_cookie_of_raw_value
        (make_test_cookie_raw ~id:"sess-fallback" ~fill:'d')
    with
    | Some c -> c
    | None -> Alcotest.fail "expected test session cookie"
  in
  List.iter
    (fun (cred_lbl, cred) ->
      let ep_with_cred = Http_client.with_credential base_ep cred in
      List.iter
        (fun status ->
          let seen_creds = ref [] in
          let res =
            Executor_credential.fetch_health_with_anon_fallback ep_with_cred
              ~fetch:(fun ep ->
                seen_creds := ep.credential :: !seen_creds;
                match ep.credential with
                | Http_client.Bearer_token _ | Http_client.Session_cookie _ ->
                    Error
                      (Msg.startup_probe_error
                         (Msg.Http_error { status; body = "denied"; api_error = None }))
                | Http_client.No_credential -> Ok public_health)
          in
          let lbl = Printf.sprintf "HTTP %d with %s" status cred_lbl in
          Alcotest.(check (list credential_testable))
            (lbl ^ " retries once anonymously")
            [ cred; Http_client.No_credential ]
            (List.rev !seen_creds);
          Alcotest.(check bool) (lbl ^ " resolves Ok Public_health") true
            (match res with
            | Ok { scope = W.Public_health; _ } -> true
            | Ok { scope = W.Full_health _; _ } | Error _ -> false))
        [ 401; 403 ])
    [
      ("Bearer_token", Http_client.Bearer_token "tok-initial");
      ("Session_cookie", session_cred);
    ];
  (* 2. Valid token returning Full_health does NOT retry anonymously *)
  let valid_calls = ref 0 in
  let res_full =
    Executor_credential.fetch_health_with_anon_fallback base_ep ~fetch:(fun _ ->
        incr valid_calls;
        Ok full_health)
  in
  Alcotest.(check int) "Full_health calls fetch once" 1 !valid_calls;
  Alcotest.(check bool) "Full_health preserved" true
    (match res_full with
    | Ok { scope = W.Full_health _; _ } -> true
    | Ok { scope = W.Public_health; _ } | Error _ -> false);
  (* 3. 401/403 with No_credential does NOT retry *)
  let anon_calls = ref 0 in
  let res_anon_401 =
    Executor_credential.fetch_health_with_anon_fallback
      (Http_client.with_credential base_ep Http_client.No_credential)
      ~fetch:(fun _ ->
        incr anon_calls;
        Error
          (Msg.startup_probe_error
             (Msg.Http_error { status = 401; body = "unauth"; api_error = None })))
  in
  Alcotest.(check int) "anon 401 calls fetch once (no loop)" 1 !anon_calls;
  Alcotest.(check bool) "anon 401 returns Error" true (Result.is_error res_anon_401);
  (* 4. 500 & Transport errors with token do NOT fall back anonymously *)
  let err500_calls = ref 0 in
  ignore
    (Executor_credential.fetch_health_with_anon_fallback base_ep ~fetch:(fun _ ->
         incr err500_calls;
         Error
           (Msg.startup_probe_error
              (Msg.Http_error { status = 500; body = "oops"; api_error = None }))));
  Alcotest.(check int) "HTTP 500 calls fetch once" 1 !err500_calls;
  let transport_calls = ref 0 in
  ignore
    (Executor_credential.fetch_health_with_anon_fallback base_ep ~fetch:(fun _ ->
         incr transport_calls;
         Error (Msg.startup_probe_error (Msg.Transport Health.Timeout))));
  Alcotest.(check int) "Transport error calls fetch once" 1 !transport_calls;

  (* 5. Live loopback Cmd_executor:
     - 403 on authenticated GET /health falls back anonymously WITHOUT mutating stored credential
     - Explicit Set_bearer_token None prevents Get_health from reloading disk local-operator.session
     - Reset_bearer_token_to_default reloads local-operator.session and sends Cookie (no Authorization) *)
  let tmp = make_temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree tmp)
    (fun () ->
      let disk_raw_cookie = make_test_cookie_raw ~id:"sess-disk-99" ~fill:'e' in
      let disk_cred =
        match Http_client.session_cookie_of_raw_value disk_raw_cookie with
        | Some c -> c
        | None -> Alcotest.fail "expected valid disk session cookie"
      in
      let session_path =
        Local_operator_login.local_operator_session_path ~base_path:tmp
      in
      ensure_dir (Filename.dirname session_path);
      Out_channel.with_open_bin session_path (fun oc ->
          Out_channel.output_string oc (disk_raw_cookie ^ "\n"));
      Eio_main.run @@ fun env ->
      Eio.Time.with_timeout_exn env#clock 5. @@ fun () ->
      Eio.Switch.run @@ fun sw ->
      let seen_headers = ref [] in
      let listener =
        Eio.Net.listen ~sw ~backlog:4 env#net
          (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
      in
      let port =
        match Eio.Net.listening_addr listener with
        | `Tcp (_, p) -> p
        | `Unix _ -> Alcotest.fail "expected TCP listener"
      in
      Eio.Fiber.fork_daemon ~sw (fun () ->
          let rec accept () =
            Eio.Net.accept_fork ~sw listener
              ~on_error:(function End_of_file -> () | exn -> raise exn)
              (fun flow _ ->
                let reader = Eio.Buf_read.of_flow flow ~max_size:4096 in
                let _request = Eio.Buf_read.line reader in
                let headers =
                  Eio.Buf_read.lines reader
                  |> Seq.take_while (fun s -> s <> "")
                  |> List.of_seq
                in
                let find_hdr target =
                  List.find_map
                    (fun h ->
                      match String.index_opt h ':' with
                      | None -> None
                      | Some idx ->
                          let k =
                            String.lowercase_ascii
                              (String.trim (String.sub h 0 idx))
                          in
                          if String.equal k target then
                            Some
                              (String.trim
                                 (String.sub h (idx + 1)
                                    (String.length h - idx - 1)))
                          else None)
                    headers
                in
                let auth_hdr = find_hdr "authorization" in
                let cookie_hdr = find_hdr "cookie" in
                seen_headers := (auth_hdr, cookie_hdr) :: !seen_headers;
                let status, raw =
                  match auth_hdr, cookie_hdr with
                  | Some _, _ | _, Some _ ->
                      ( 403
                      , {|{"error":"credential lacks CanReadState"}|} )
                  | None, None ->
                      ( 200
                      , {|{"ok":true,"live":true,"ready":true,"status":"ok","version":"0.99.0","account_mode":"Multi_account","auth_methods":{"google":false,"github":false}}|}
                      )
                in
                Eio.Flow.copy_string
                  (Printf.sprintf
                     "HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
                     status
                     (if status = 200 then "OK" else "Forbidden")
                     (String.length raw) raw)
                  flow);
            accept ()
          in
          accept ());
      let cli =
        match
          Cli_args.parse ~env:empty_env ~cwd:tmp
            [
              "--port";
              string_of_int port;
              "--base-path";
              tmp;
              "--no-auto-start";
            ]
        with
        | Cli_args.Run cli -> cli
        | Cli_args.Info _ | Cli_args.Parse_error _ ->
            Alcotest.fail "expected valid Cli_args.Run"
      in
      let io = Io_domain.start ~sw ~env in
      let worker = Worker_pool.create ~sw env#domain_mgr in
      let bus = Executor_bus.create_bus () in
      let exec =
        Executor_state.create ~sw ~io ~worker ~clock:env#clock ~cli ~bus
          ~bearer_token:(Some "su-player-tok") ~on_quit:ignore ~on_restart:ignore
          ()
      in
      let await_health () =
        let rec loop () =
          match
            Ui_bus.drain bus
            |> List.find_map (function
                 | Ui_bus.Snapshot (_, Msg.Server_health_result { result; _ })
                 | Ui_bus.Stream_event (Msg.Server_health_result { result; _ }) ->
                     Some result
                 | _ -> None)
          with
          | Some r -> r
          | None ->
              Eio.Time.sleep env#clock 0.002;
              loop ()
        in
        loop ()
      in
      Fun.protect
        ~finally:(fun () -> Cmd_executor.shutdown exec)
        (fun () ->
          (* First: runtime Set_bearer_token pins explicit override; Get_health gets 403 then retries anon *)
          Cmd_executor.execute exec (Cmd.Set_bearer_token (Some "su-player-tok"));
          Cmd_executor.execute exec
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_health });
          let res1 = await_health () in
          Alcotest.(check bool) "live 403 /health settles to Ok Public_health"
            true
            (match res1 with
            | Ok { scope = W.Public_health; _ } -> true
            | Ok { scope = W.Full_health _; _ } | Error _ -> false);
          Alcotest.(check credential_testable)
            "anon /health fallback does NOT clear stored credential"
            (Http_client.Bearer_token "su-player-tok")
            (Executor_state.current_endpoint exec).credential;
          Alcotest.(check (list (pair (option string) (option string))))
            "server saw Bearer then anonymous retry"
            [ (Some "Bearer su-player-tok", None); (None, None) ]
            (List.rev !seen_headers);
          (* Second: Set_bearer_token None + Get_health must NOT reload disk local-operator.session *)
          seen_headers := [];
          Cmd_executor.execute exec (Cmd.Set_bearer_token None);
          Cmd_executor.execute exec
            (Cmd.Http_get { epoch = Epoch.next Epoch.initial; req = Cmd.Get_health });
          let res2 = await_health () in
          Alcotest.(check bool) "cleared token Get_health succeeds anonymously"
            true (Result.is_ok res2);
          Alcotest.(check credential_testable)
            "Set_bearer_token None not clobbered by disk session on Get_health"
            Http_client.No_credential
            (Executor_state.current_endpoint exec).credential;
          Alcotest.(check (list (pair (option string) (option string))))
            "cleared token sends single anonymous /health request" [ (None, None) ]
            (List.rev !seen_headers);
          (* Third: Reset_bearer_token_to_default clears override & reloads disk local-operator.session *)
          seen_headers := [];
          Cmd_executor.execute exec Cmd.Reset_bearer_token_to_default;
          Alcotest.(check credential_testable)
            "Reset_bearer_token_to_default reloads disk local-operator.session"
            disk_cred
            (Executor_state.current_endpoint exec).credential;
          Cmd_executor.execute exec
            (Cmd.Http_get
               { epoch = Epoch.next (Epoch.next Epoch.initial); req = Cmd.Get_health });
          let res3 = await_health () in
          Alcotest.(check bool) "reverted Get_health settles via anon fallback after sending disk cookie"
            true (Result.is_ok res3);
          Alcotest.(check (list (pair (option string) (option string))))
            "server saw Cookie (no Authorization) then anonymous retry after Reset_bearer_token_to_default"
            [
              (None, Some (Http_client.session_cookie_name ^ "=" ^ disk_raw_cookie));
              (None, None);
            ]
            (List.rev !seen_headers)))

let test_account_credentials () =
  let module Machine = Masc_tui_protocol.Wire_machine_stream in
  let tmp = make_temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree tmp)
    (fun () ->
      let rec mkdir_p p =
        if not (Sys.file_exists p) then (
          mkdir_p (Filename.dirname p);
          Unix.mkdir p 0o700)
      in
      let expired_raw_cookie = make_test_cookie_raw ~id:"sess-expired" ~fill:'1' in
      let fresh_raw_cookie = make_test_cookie_raw ~id:"sess-fresh" ~fill:'2' in
      let local_key = String.make 64 'f' in
      let fresh_cred =
        match Http_client.session_cookie_of_raw_value fresh_raw_cookie with
        | Some c -> c
        | None -> Alcotest.fail "expected valid fresh session cookie"
      in
      let fresh_csrf =
        match Http_client.csrf_token_of_session_cookie fresh_raw_cookie with
        | Some c -> c
        | None -> Alcotest.fail "expected valid fresh CSRF token"
      in
      let session_path =
        Local_operator_login.local_operator_session_path ~base_path:tmp
      in
      let key_path = Local_operator_login.local_operator_key_path ~base_path:tmp in
      mkdir_p (Filename.dirname session_path);
      let save_session raw =
        Out_channel.with_open_bin session_path (fun oc ->
            Out_channel.output_string oc (raw ^ "\n"))
      in
      save_session expired_raw_cookie;
      Out_channel.with_open_bin key_path (fun oc ->
          Out_channel.output_string oc (local_key ^ "\n"));
      let parse_ok argv =
        match Cli_args.parse ~env:empty_env ~cwd:tmp argv with
        | Cli_args.Run cfg -> cfg
        | Cli_args.Info _ | Cli_args.Parse_error _ ->
            Alcotest.fail "expected valid Cli_args.Run"
      in
      (* 1. Foreign --url without --base-path must NOT auto-load local-operator.session *)
      let foreign_loopback =
        parse_ok [ "--url"; "http://127.0.0.1:43935"; "--no-auto-start" ]
      in
      Alcotest.(check bool) "foreign loopback --url sets url_explicit=true, base_path_explicit=false"
        true
        (foreign_loopback.url_explicit && not foreign_loopback.base_path_explicit);
      Alcotest.(check bool) "foreign loopback --url disallows local credential discovery"
        false
        (Local_operator_login.allow_local_credential_discovery foreign_loopback);
      Alcotest.(check credential_testable)
        "foreign loopback --url endpoint has NO auto-loaded local session"
        Http_client.No_credential
        (Local_operator_login.endpoint_of_cli ~getenv:empty_env foreign_loopback).credential;

      (* 2. Remote --url (even with --base-path) and non-loopback --host must NEVER load local session *)
      let remote_url =
        parse_ok
          [ "--url"; "https://remote.example:8935"; "--base-path"; tmp; "--no-auto-start" ]
      in
      let remote_host =
        parse_ok [ "--host"; "10.0.0.5"; "--port"; "8935"; "--base-path"; tmp ]
      in
      Alcotest.(check bool) "remote --url disallows local credential discovery" false
        (Local_operator_login.allow_local_credential_discovery remote_url);
      Alcotest.(check credential_testable) "remote --url has NO auto-loaded local session"
        Http_client.No_credential
        (Local_operator_login.endpoint_of_cli ~getenv:empty_env remote_url).credential;
      Alcotest.(check bool) "non-loopback --host disallows local credential discovery" false
        (Local_operator_login.allow_local_credential_discovery remote_host);
      Alcotest.(check credential_testable) "non-loopback --host has NO auto-loaded local session"
        Http_client.No_credential
        (Local_operator_login.endpoint_of_cli ~getenv:empty_env remote_host).credential;

      (* 3. Explicit --token and $MASC_TOKEN ARE still sent on foreign/remote --url *)
      let foreign_with_pat =
        parse_ok
          [ "--url"; "http://127.0.0.1:43935"; "--token"; "explicit-pat-1" ]
      in
      Alcotest.(check credential_testable) "explicit --token still attached to foreign --url"
        (Http_client.Bearer_token "explicit-pat-1")
        (Local_operator_login.endpoint_of_cli ~getenv:empty_env foreign_with_pat).credential;
      let env_with_pat = function "MASC_TOKEN" -> Some "env-pat-2" | _ -> None in
      Alcotest.(check credential_testable) "explicit MASC_TOKEN still attached to remote --url"
        (Http_client.Bearer_token "env-pat-2")
        (Local_operator_login.endpoint_of_cli ~getenv:env_with_pat remote_url).credential;

      (* 4. Live loopback server:
         - Foreign --url sends ZERO Cookie/Authorization and never calls local-login
         - Local --port + --base-path refreshes expired local-operator.session via
           POST /api/v1/auth/local-login (parsing HttpOnly Set-Cookie, persisting 0600 file),
           then authenticates /api/v1/auth/whoami and GET /api/v1/auth/events with Cookie+Origin
           and validates Sse_wire observer response headers
         - Explicit runtime Set_bearer_token (PAT) is preserved across /health (no Cookie) *)
      Eio_main.run @@ fun env ->
      Eio.Time.with_timeout_exn env#clock 5. @@ fun () ->
      Eio.Switch.run @@ fun sw ->
      let seen_requests = ref [] in
      let observer_stream_seen = ref None in
      let machine_stream_seen = ref None in
      let machine_available = ref true in
      let local_operator_advertised = ref false in
      let when_health_refuses = ref (fun () -> ()) in
      let listener =
        Eio.Net.listen ~sw ~backlog:8 env#net
          (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
      in
      let port =
        match Eio.Net.listening_addr listener with
        | `Tcp (_, p) -> p
        | `Unix _ -> Alcotest.fail "expected TCP listener"
      in
      let expected_origin = Printf.sprintf "http://127.0.0.1:%d" port in
      let expected_fresh_cookie_hdr =
        Http_client.session_cookie_name ^ "=" ^ fresh_raw_cookie
      in
      let expected_expired_cookie_hdr =
        Http_client.session_cookie_name ^ "=" ^ expired_raw_cookie
      in
      Eio.Fiber.fork_daemon ~sw (fun () ->
          let rec accept () =
            Eio.Net.accept_fork ~sw listener
              ~on_error:(function End_of_file -> () | exn -> raise exn)
              (fun flow _ ->
                let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
                let req_line = Eio.Buf_read.line reader in
                let meth, path =
                  match String.split_on_char ' ' req_line with
                  | m :: p :: _ -> (m, p)
                  | _ -> ("GET", req_line)
                in
                let headers =
                  Eio.Buf_read.lines reader
                  |> Seq.take_while (fun s -> s <> "")
                  |> List.of_seq
                in
                let find_hdr target =
                  List.find_map
                    (fun h ->
                      match String.index_opt h ':' with
                      | None -> None
                      | Some idx ->
                          let k =
                            String.lowercase_ascii
                              (String.trim (String.sub h 0 idx))
                          in
                          if String.equal k target then
                            Some
                              (String.trim
                                 (String.sub h (idx + 1)
                                    (String.length h - idx - 1)))
                          else None)
                    headers
                in
                let content_len =
                  match Option.bind (find_hdr "content-length") int_of_string_opt with
                  | Some n when n > 0 -> n
                  | Some _ | None -> 0
                in
                let body =
                  if content_len > 0 then Eio.Buf_read.take content_len reader
                  else ""
                in
                let auth_hdr = find_hdr "authorization" in
                let cookie_hdr = find_hdr "cookie" in
                let origin_hdr = find_hdr "origin" in
                seen_requests := (meth, path, auth_hdr, cookie_hdr) :: !seen_requests;
                let machine = String.equal path (Machine.path Machine.Dos) in
                if String.equal path "/api/v1/auth/events" || machine then begin
                  if machine then machine_stream_seen := Some (auth_hdr, cookie_hdr)
                  else observer_stream_seen := Some (auth_hdr, cookie_hdr, origin_hdr);
                  let sse_hdrs =
                    Sse_wire.observer_response_headers
                      { instance_id =
                          (if machine then "machine-inst-1" else "obs-inst-1");
                        replay = Sse_wire.Fresh }
                    |> List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v)
                    |> String.concat ""
                  in
                  let frame =
                    if not machine then
                      Sse_wire.format_event ~id:1 {|{"type":"board_changed"}|}
                    else if !machine_available then
                      Sse_wire.format_event ~event_type:"machine_frame"
                        {|{"source_kind":"dos_capture","state":"no_machine"}|}
                    else Sse_wire.format_event ~event_type:"unavailable" "{}"
                  in
                  Eio.Flow.copy_string
                    (Printf.sprintf
                       "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n%sConnection: close\r\n\r\n%s"
                       sse_hdrs frame)
                    flow
                end
                else
                  let status, extra_hdrs, raw =
                    if String.equal path "/health" then
                      match cookie_hdr with
                      | Some c when String.equal c expected_expired_cookie_hdr ->
                          !when_health_refuses ();
                          (401, "", {|{"error":"session expired"}|})
                      | Some _ | None ->
                          ( 200
                          , ""
                          , Printf.sprintf
                              {|{"ok":true,"live":true,"ready":true,"status":"ok","version":"0.99.0","account_mode":"Multi_account","auth_methods":{"local_operator":%b}}|}
                              !local_operator_advertised
                          )
                    else if String.equal meth "POST" && String.equal path "/api/v1/auth/local-login" then
                      let key_ok =
                        match Yojson.Safe.from_string body with
                        | `Assoc fields -> (
                            match List.assoc_opt "key" fields with
                            | Some (`String k) -> String.equal k local_key
                            | Some _ | None -> false)
                        | _ -> false
                        | exception Yojson.Json_error _ -> false
                      in
                      let guard_inst_hdr =
                        find_hdr
                          (String.lowercase_ascii
                             Http_client.expected_instance_header)
                      in
                      let guard_ws_hdr =
                        find_hdr
                          (String.lowercase_ascii
                             Http_client.expected_workspace_header)
                      in
                      if
                        key_ok
                        && Option.is_none auth_hdr
                        && Option.is_none cookie_hdr
                        && Option.is_none guard_inst_hdr
                        && Option.is_none guard_ws_hdr
                        && Option.equal String.equal origin_hdr (Some expected_origin)
                      then
                        ( 200
                        , Printf.sprintf
                            "Set-Cookie: %s=%s; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=604800\r\n"
                            Http_client.session_cookie_name fresh_raw_cookie
                        , Printf.sprintf
                            {|{"user_id":"local-op","expires_at_ms":9999999999,"csrf_token":%S}|}
                            fresh_csrf )
                      else (401, "", {|{"error":"invalid local-login request"}|})
                    else if String.equal path "/api/v1/auth/whoami" then
                      match auth_hdr, cookie_hdr with
                      | Some _, Some _ ->
                          (401, "", {|{"error":"both session cookie and bearer sent"}|})
                      | None, Some c when String.equal c expected_fresh_cookie_hdr ->
                          ( 200
                          , ""
                          , {|{"principal":{"kind":"human","id":"local-op"},"role":"admin","binding":{"kind":"session","id":"sess-fresh"}}|}
                          )
                      | Some "Bearer pat-real-99", None ->
                          ( 200
                          , ""
                          , {|{"principal":{"kind":"human","id":"member-bob"},"role":"worker","binding":{"kind":"pat","id":"pat-99"}}|}
                          )
                      | _, _ -> (401, "", {|{"error":"sign in required"}|})
                    else (404, "", {|{"error":"not found"}|})
                  in
                  Eio.Flow.copy_string
                    (Printf.sprintf
                       "HTTP/1.1 %d %s\r\nContent-Type: application/json\r\n%sContent-Length: %d\r\nConnection: close\r\n\r\n%s"
                       status
                       (if status = 200 then "OK" else "Unauthorized")
                       extra_hdrs (String.length raw) raw)
                    flow);
            accept ()
          in
          accept ());
      let io = Io_domain.start ~sw ~env in
      let worker = Worker_pool.create ~sw env#domain_mgr in
      (* try_local_login_refresh refuses non-loopback endpoints *)
      let remote_ep =
        Http_client.make_endpoint ~scheme:"https"
          ~host:(Host_address.url_host_of_string "remote.example") ~port:443 ()
      in
      Alcotest.(check bool) "try_local_login_refresh refuses non-loopback host" true
        (Result.is_error
           (Local_operator_login.try_local_login_refresh ~io ~clock:env#clock
              ~base_path:tmp remote_ep));
      let await_msg bus pred =
        let rec loop () =
          match Ui_bus.drain bus |> List.find_map pred with
          | Some v -> v
          | None ->
              Eio.Time.sleep env#clock 0.002;
              loop ()
        in
        loop ()
      in
      let health_pred = function
        | Ui_bus.Snapshot (_, Msg.Server_health_result { result; _ })
        | Ui_bus.Stream_event (Msg.Server_health_result { result; _ }) ->
            Some result
        | _ -> None
      in
      let whoami_pred = function
        | Ui_bus.Snapshot (_, Msg.Http_reply { reply = Msg.Reply_auth_whoami r; _ })
        | Ui_bus.Stream_event (Msg.Http_reply { reply = Msg.Reply_auth_whoami r; _ }) ->
            Some r
        | _ -> None
      in
      (* 4a. Foreign --url http://127.0.0.1:<port> without --base-path sends ZERO auth headers *)
      let cli_foreign =
        parse_ok
          [ "--url"; Printf.sprintf "http://127.0.0.1:%d" port; "--no-auto-start" ]
      in
      let bus_a = Executor_bus.create_bus () in
      let exec_a =
        Executor_state.create ~sw ~io ~worker ~clock:env#clock ~cli:cli_foreign
          ~bus:bus_a ~on_quit:ignore ~on_restart:ignore ()
      in
      Fun.protect
        ~finally:(fun () -> Cmd_executor.shutdown exec_a)
        (fun () ->
          seen_requests := [];
          Cmd_executor.execute exec_a
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_health });
          let h_res = await_msg bus_a health_pred in
          Alcotest.(check bool) "foreign --url /health succeeds cleanly" true
            (Result.is_ok h_res);
          Cmd_executor.execute exec_a
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_auth_whoami });
          let _ = await_msg bus_a whoami_pred in
          Alcotest.(check bool) "foreign --url sent zero Cookie/Authorization and never called local-login"
            true
            (List.for_all
               (fun (_, p, a, c) ->
                 (not (String.equal p "/api/v1/auth/local-login"))
                 && Option.is_none a && Option.is_none c)
               !seen_requests));

      (* 4b. Local --port + --base-path refreshes expired session via POST /api/v1/auth/local-login *)
      let cli_local =
        parse_ok
          [ "--port"; string_of_int port; "--base-path"; tmp; "--no-auto-start" ]
      in
      let bus_b = Executor_bus.create_bus () in
      let exec_b =
        Executor_state.create ~sw ~io ~worker ~clock:env#clock ~cli:cli_local
          ~bus:bus_b ~on_quit:ignore ~on_restart:ignore ()
      in
      Fun.protect
        ~finally:(fun () -> Cmd_executor.shutdown exec_b)
        (fun () ->
          (* A local key can outlive the server configuration that enabled it. *)
          seen_requests := [];
          Cmd_executor.execute exec_b
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_health });
          let unavailable_health = await_msg bus_b health_pred in
          Alcotest.(check bool) "read account health without local-login" true
            (Result.is_ok unavailable_health);
          Cmd_executor.execute exec_b
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_auth_whoami });
          let signed_out = await_msg bus_b whoami_pred in
          Alcotest.(check bool) "expired account stays signed out" true
            (match signed_out with
             | Error { error = Msg.Http_error { status = 401; _ }; _ } -> true
             | Ok _ | Error _ -> false);
          Alcotest.(check bool) "neither probe exchanges the local key" false
            (List.exists (fun (_, path, _, _) -> path = "/api/v1/auth/local-login") !seen_requests);
          local_operator_advertised := true;
          (* Seed a stale workspace guard to verify POST /api/v1/auth/local-login omits guard headers *)
          Executor_credential.update_workspace_guard exec_b
            ~instance_id:(Some "stale-inst-old")
            ~workspace_sha256:(Some "stale-ws-old");
          seen_requests := [];
          Cmd_executor.execute exec_b
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_health });
          let h_res = await_msg bus_b health_pred in
          Alcotest.(check bool) "local /health succeeds after anon fallback" true
            (Result.is_ok h_res);
          Alcotest.(check credential_testable)
            "expired local session refreshed via POST /api/v1/auth/local-login"
            fresh_cred
            (Executor_state.current_endpoint exec_b).credential;
          (* Persisted local-operator.session has 0600 permissions and fresh cookie *)
          let st = Unix.lstat session_path in
          Alcotest.(check int) "persisted local-operator.session mode is 0600"
            0o600 (st.Unix.st_perm land 0o777);
          Alcotest.(check credential_testable)
            "persisted local-operator.session reloads as fresh Session_cookie"
            fresh_cred
            (Local_operator_login.load_local_credential ~getenv:empty_env ~base_path:tmp ());
          (* /whoami now authenticates via fresh Cookie without Authorization *)
          Cmd_executor.execute exec_b
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_auth_whoami });
          let w_res = await_msg bus_b whoami_pred in
          Alcotest.(check bool) "whoami succeeds as Admin with refreshed session cookie"
            true (Result.is_ok w_res);
          (* This terminal holds an ended session. When another terminal, or
             masc login, has saved a newer one, that one is used; the key makes
             one more only when the file still holds the ended one. *)
          let hold_expired_session () =
            save_session expired_raw_cookie;
            Cmd_executor.execute exec_b Cmd.Reset_bearer_token_to_default;
            seen_requests := []
          in
          let whoami () =
            Cmd_executor.execute exec_b
              (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_auth_whoami });
            Result.is_ok (await_msg bus_b whoami_pred)
          in
          let sign_ins () =
            List.length
              (List.filter
                 (fun (_, path, _, _) -> String.equal path "/api/v1/auth/local-login")
                 !seen_requests)
          in
          hold_expired_session ();
          save_session fresh_raw_cookie;
          Alcotest.(check bool) "whoami works with the session saved meanwhile" true (whoami ());
          Alcotest.(check int) "whoami makes no session when a newer one is saved" 0 (sign_ins ());
          hold_expired_session ();
          Alcotest.(check bool) "whoami works after the key is traded" true (whoami ());
          Alcotest.(check int) "whoami makes one session when no newer one is saved" 1
            (sign_ins ());
          hold_expired_session ();
          (when_health_refuses := fun () -> save_session fresh_raw_cookie);
          Cmd_executor.execute exec_b
            (Cmd.Http_get { epoch = Epoch.initial; req = Cmd.Get_health });
          Alcotest.(check bool) "health answers" true
            (Result.is_ok (await_msg bus_b health_pred));
          Alcotest.(check credential_testable) "health uses the session saved meanwhile"
            fresh_cred
            (Executor_state.current_endpoint exec_b).credential;
          Alcotest.(check int) "health makes no session when a newer one is saved" 0 (sign_ins ());
          (* Observer SSE stream connects to /api/v1/auth/events with Cookie + Origin and validates Sse_wire *)
          let hub =
            Sse_hub.create ~io ~clock:env#clock
              ~endpoint:(Executor_state.current_endpoint exec_b)
          in
          let handshake_ok = ref false in
          Fun.protect
            ~finally:(fun () -> Sse_hub.shutdown hub)
            (fun () ->
              ignore
                (Sse_hub.sync_streams hub
                   ~on_event:(function
                     | Sse_hub.Observer_handshake res
                       when String.equal res.handshake.instance_id "obs-inst-1" ->
                         handshake_ok := true
                     | Sse_hub.Observer_handshake _
                     | Sse_hub.Freshness _
                     | Sse_hub.Observer_delivery _
                     | Sse_hub.Fleet_event _
                     | Sse_hub.Raw_frame _ ->
                         ())
                   [ Sse_hub.Stream_spec.default_observer ]
                  : (Sse_hub.sync_diff, string) result);
              let rec wait_hs attempts =
                if !handshake_ok || attempts <= 0 then ()
                else (
                  Eio.Time.sleep env#clock 0.01;
                  wait_hs (attempts - 1))
              in
              wait_hs 100);
          Alcotest.(check bool) "Sse_hub Observer handshake validated on /api/v1/auth/events"
            true !handshake_ok;
          Alcotest.(check (option (triple (option string) (option string) (option string))))
            "Observer SSE sent Cookie + Origin and zero Authorization"
            (Some (None, Some expected_fresh_cookie_hdr, Some expected_origin))
            !observer_stream_seen;
          (* Explicit runtime PAT is preserved across subsequent /health without Cookie *)
          Cmd_executor.execute exec_b (Cmd.Set_bearer_token (Some "pat-real-99"));
          Cmd_executor.execute exec_b
            (Cmd.Http_get
               { epoch = Epoch.next Epoch.initial; req = Cmd.Get_health });
          let _ = await_msg bus_b health_pred in
          Alcotest.(check credential_testable)
            "explicit PAT preserved across /health"
            (Http_client.Bearer_token "pat-real-99")
            (Executor_state.current_endpoint exec_b).credential;
          Cmd_executor.execute exec_b
            (Cmd.Http_get
               { epoch = Epoch.next Epoch.initial; req = Cmd.Get_auth_whoami });
          let w_pat_res = await_msg bus_b whoami_pred in
          Alcotest.(check bool) "whoami succeeds with preserved PAT" true
            (Result.is_ok w_pat_res);

          (* The machine stream carries the account credential: the server
             grants [CanPlayMachine] to the caller it admits. *)
          let epoch = Epoch.next (Epoch.next Epoch.initial) in
          Cmd_executor.execute exec_b Cmd.Reset_bearer_token_to_default;
          let machine = { Machine.source = Machine.Dos; id = 1 } in
          Cmd_executor.execute exec_b
            (Cmd.Sync_streams { epoch; streams = [Subscriptions.Stream_machine machine] });
          await_msg bus_b (function
            | Ui_bus.Snapshot
                (_, Msg.Sse_event { event = Msg.Sse_machine_publication (source, Machine.No_machine); _ })
              when Machine.equal_subscription machine source -> Some ()
            | _ -> None);
          Alcotest.(check (option (pair (option string) (option string))))
            "machine stream receives the account cookie"
            (Some (None, Some expected_fresh_cookie_hdr)) !machine_stream_seen))

let test_ma_personal_keepers_loopback_http () =
  (* Loopback HTTP roundtrip for the personal Keeper routes via Cmd_executor: the
     list is GraphQL (Query.personalKeepers), the other 6 are
     /api/v1/auth/keepers REST routes *)
  let module Wpk = Masc_tui_protocol.Wire_personal_keepers in
  Alcotest.(check bool) "Post_auth_keeper_turn waits until the server answers" true
    (match
       Cmd.wait_for_post
         (Cmd.Post_auth_keeper_turn
            { keeper_id = "alpha"; message = "hi"; expected_conversation_id = None })
     with
     | Cmd.Until_answer -> true
     | Cmd.Within _ -> false);
  let tmp = make_temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree tmp)
    (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Time.with_timeout_exn env#clock 5. @@ fun () ->
      Eio.Switch.run @@ fun sw ->
      let seen_create_body = ref None in
      let seen_assign_body = ref None in
      let seen_turn_body = ref None in
      let seen_requests = ref [] in
      let listener =
        Eio.Net.listen ~sw ~backlog:8 env#net
          (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
      in
      let port =
        match Eio.Net.listening_addr listener with
        | `Tcp (_, p) -> p
        | `Unix _ -> Alcotest.fail "expected TCP listener"
      in
      Eio.Fiber.fork_daemon ~sw (fun () ->
          let rec accept () =
            Eio.Net.accept_fork ~sw listener
              ~on_error:(function End_of_file -> () | exn -> raise exn)
              (fun flow _ ->
                let reader = Eio.Buf_read.of_flow flow ~max_size:16384 in
                let req_line = Eio.Buf_read.line reader in
                let headers =
                  Eio.Buf_read.lines reader
                  |> Seq.take_while (fun s -> s <> "")
                  |> List.of_seq
                in
                let content_len =
                  List.find_map
                    (fun h ->
                      match String.index_opt h ':' with
                      | None -> None
                      | Some idx ->
                          let k =
                            String.lowercase_ascii
                              (String.trim (String.sub h 0 idx))
                          in
                          if String.equal k "content-length" then
                            int_of_string_opt
                              (String.trim
                                 (String.sub h (idx + 1)
                                    (String.length h - idx - 1)))
                          else None)
                    headers
                  |> Option.value ~default:0
                in
                let req_body =
                  if content_len > 0 then Eio.Buf_read.take content_len reader
                  else ""
                in
                let parts = String.split_on_char ' ' req_line in
                let meth, target =
                  match parts with
                  | m :: t :: _ -> (m, t)
                  | _ -> ("", "")
                in
                seen_requests := (meth, target) :: !seen_requests;
                let status, reason, raw =
                  match (meth, target) with
                  | "GET", target
                    when String.equal target
                           Masc_tui_protocol.Wire_personal_keepers.keepers_list_path ->
                      ( 200
                      , "OK"
                      , {|{"data":{"personalKeepers":[{"keeperId":"alpha","engineName":"kp-west","runtimeId":"rt-1"}]}}|} )
                  | "POST", "/api/v1/auth/keepers" ->
                      seen_create_body := Some (Yojson.Safe.from_string req_body);
                      (200, "OK", {|{"keeper_id":"alpha","record":"made","definition":"written"}|})
                  | "POST", "/api/v1/auth/keepers/assign" ->
                      seen_assign_body := Some req_body;
                      ( 200
                      , "OK"
                      , {|{"keeper_id":"alpha","runtime_id":"rt-1","record":"assigned"}|}
                      )
                  | "GET", "/api/v1/auth/keepers/conversation?keeper_id=alpha" ->
                      ( 200
                      , "OK"
                      , {|{"keeper_id":"alpha","current_conversation_id":"conv-1","conversations":[{"conversation_id":"conv-1","provider_account_id":"pa-1","started_at_ms":100}],"conversation_id":"conv-1","turns":[]}|}
                      )
                  | "POST", "/api/v1/auth/keepers/conversation" ->
                      ( 200
                      , "OK"
                      , {|{"keeper_id":"alpha","conversation_id":"conv-2"}|} )
                  | "POST", "/api/v1/auth/keepers/turn" ->
                      seen_turn_body := Some req_body;
                      ( 200
                      , "OK"
                      , {|{"keeper_id":"alpha","runtime_id":"rt-1","model":"claude-sonnet-4-6","text":"pong","conversation_id":"conv-2","continued":false}|}
                      )
                  | "DELETE", "/api/v1/auth/keepers/conversation/conv-1" ->
                      ( 200
                      , "OK"
                      , {|{"conversation_id":"conv-1","vendor_copy":"may_remain"}|}
                      )
                  | "DELETE", "/api/v1/auth/keepers/conversation/conv-fail" ->
                      ( 503
                      , "Service Unavailable"
                      , {|{"error":"could not delete","code":"conversation_not_deleted"}|}
                      )
                  | _ ->
                      ( 404
                      , "Not Found"
                      , Printf.sprintf {|{"error":"unexpected %s %s"}|} meth target )
                in
                Eio.Flow.copy_string
                  (Printf.sprintf
                     "HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
                     status reason (String.length raw) raw)
                  flow);
            accept ()
          in
          accept ());
      let cli =
        match
          Cli_args.parse ~env:empty_env ~cwd:tmp
            [
              "--port";
              string_of_int port;
              "--base-path";
              tmp;
              "--no-auto-start";
            ]
        with
        | Cli_args.Run cli -> cli
        | Cli_args.Info _ | Cli_args.Parse_error _ ->
            Alcotest.fail "expected valid Cli_args.Run"
      in
      let io = Io_domain.start ~sw ~env in
      let worker = Worker_pool.create ~sw env#domain_mgr in
      let bus = Executor_bus.create_bus () in
      let exec =
        Executor_state.create ~sw ~io ~worker ~clock:env#clock ~cli ~bus
          ~bearer_token:(Some "pat-worker-1") ~on_quit:ignore ~on_restart:ignore
          ()
      in
      let await_reply () =
        let rec loop () =
          match
            Ui_bus.drain bus
            |> List.find_map (function
                 | Ui_bus.Snapshot (_, Msg.Http_reply { reply; _ })
                 | Ui_bus.Stream_event (Msg.Http_reply { reply; _ }) ->
                     Some reply
                 | _ -> None)
          with
          | Some r -> r
          | None ->
              Eio.Time.sleep env#clock 0.002;
              loop ()
        in
        loop ()
      in
      Fun.protect
        ~finally:(fun () -> Cmd_executor.shutdown exec)
        (fun () ->
          let ep = Epoch.initial in
          Cmd_executor.execute exec
            (Cmd.Http_get { epoch = ep; req = Cmd.Get_auth_keepers });
          Alcotest.(check bool) "GET personal keepers (GraphQL) ok" true
            (match await_reply () with
            | Msg.Reply_auth_keepers
                (Ok [ { keeper_id = "alpha"; engine_name = "kp-west"; runtime_id = Some "rt-1" } ]) ->
                true
            | _ -> false);
          let text = "  첫 줄\n다음 줄  " in
          let modal_submission_id = 17 in
          let instructions =
            match Wpk.Instructions.of_string text with
            | Ok value -> Some value
            | Error _ -> Alcotest.fail "valid instructions refused"
          in
          Cmd_executor.execute exec
            (Cmd.Http_post
               {
                 epoch = ep;
                 req =
                   Cmd.Post_auth_keeper_create
                     { keeper_id = "alpha"; instructions; activation = Wpk.Activation.Autonomous;
                       modal_submission_id };
               });
          Alcotest.(check bool) "POST /api/v1/auth/keepers ok" true
            (match await_reply () with
            | Msg.Reply_auth_keeper_create
                { modal_submission_id = received;
                  result = Ok { keeper_id = "alpha"; record = Wpk.Record_made }; _ } ->
                Int.equal received modal_submission_id
            | _ -> false);
          Alcotest.(check bool) "the HTTP server receives the chosen mode and exact instructions" true
            (Option.equal Yojson.Safe.equal
               (Some (`Assoc [ "keeper_id", `String "alpha"
                             ; "activation_mode", `String "autonomous"
                             ; "instructions", `String text ]))
               !seen_create_body);
          Cmd_executor.execute exec
            (Cmd.Http_post
               {
                 epoch = ep;
                 req =
                   Cmd.Post_auth_keeper_assign
                     { keeper_id = "alpha"; runtime_id = "rt-1" };
               });
          Alcotest.(check bool) "POST /api/v1/auth/keepers/assign ok" true
            (match await_reply () with
            | Msg.Reply_auth_keeper_assign { result = Ok { runtime_id = "rt-1"; _ }; _ } ->
                true
            | _ -> false);
          Alcotest.(check (option string))
            "assign raw wire JSON has exact key order keeper_id then runtime_id"
            (Some {|{"keeper_id":"alpha","runtime_id":"rt-1"}|})
            !seen_assign_body;
          Cmd_executor.execute exec
            (Cmd.Http_get
               {
                 epoch = ep;
                 req =
                   Cmd.Get_auth_keeper_conversation
                     { keeper_id = "alpha"; conversation_id = None };
               });
          Alcotest.(check bool) "GET /api/v1/auth/keepers/conversation ok" true
            (match await_reply () with
            | Msg.Reply_auth_keeper_conversation
                { result = Ok { current_conversation_id = Some "conv-1"; _ }; _ } ->
                true
            | _ -> false);
          Cmd_executor.execute exec
            (Cmd.Http_post
               {
                 epoch = ep;
                 req =
                   Cmd.Post_auth_keeper_conversation_start { keeper_id = "alpha" };
               });
          Alcotest.(check bool) "POST /api/v1/auth/keepers/conversation ok" true
            (match await_reply () with
            | Msg.Reply_auth_keeper_conversation_start
                { result = Ok { conversation_id = "conv-2"; _ }; _ } ->
                true
            | _ -> false);
          Cmd_executor.execute exec
            (Cmd.Http_post
               {
                 epoch = ep;
                 req =
                   Cmd.Post_auth_keeper_turn
                     { keeper_id = "alpha"; message = "ping";
                       expected_conversation_id = Some (Some "conv-2") };
               });
          Alcotest.(check bool) "POST /api/v1/auth/keepers/turn ok" true
            (match await_reply () with
            | Msg.Reply_auth_keeper_turn
                {
                  result =
                    Ok
                      {
                        text = "pong";
                        recording =
                          Wpk.Turn_recorded
                            { conversation_id = "conv-2"; continued = false };
                        _;
                      };
                  _;
                } ->
                true
            | _ -> false);
          Alcotest.(check (option string)) "turn carries the displayed conversation over HTTP"
            (Some {|{"keeper_id":"alpha","message":"ping","expected_conversation_id":"conv-2"}|})
            !seen_turn_body;
          Cmd_executor.execute exec
            (Cmd.Http_delete
               {
                 epoch = ep;
                 req =
                   Cmd.Delete_auth_keeper_conversation
                     { keeper_id = "alpha"; conversation_id = "conv-1" };
               });
          Alcotest.(check bool) "DELETE /conversation/conv-1 decodes vendor_copy=may_remain"
            true
            (match await_reply () with
            | Msg.Reply_auth_keeper_conversation_delete
                {
                  result =
                    Ok
                      {
                        conversation_id = "conv-1";
                        vendor_copy = Wpk.Vendor_copy_may_remain;
                      };
                  _;
                } ->
                true
            | _ -> false);
          Cmd_executor.execute exec
            (Cmd.Http_delete
               {
                 epoch = ep;
                 req =
                   Cmd.Delete_auth_keeper_conversation
                     { keeper_id = "alpha"; conversation_id = "conv-fail" };
               });
          Alcotest.(check bool) "delete_timeout_sec exceeds server 60s vendor timeout"
            true (Wpk.delete_timeout_sec > 60.0);
          Alcotest.(check bool) "DELETE /conversation/conv-fail surfaces 503 conversation_not_deleted"
            true
            (match await_reply () with
            | Msg.Reply_auth_keeper_conversation_delete
                {
                  result =
                    Error
                      (Msg.Http_error
                         {
                           status = 503;
                           api_error =
                             Some
                               {
                                 Masc_tui_protocol.Wire_common.code =
                                   Masc_tui_protocol.Wire_common.Conversation_not_deleted;
                                 _;
                               };
                           _;
                         });
                  _;
                } ->
                true
            | _ -> false)))

let suites =
  [ ( "credentials"
    , [ Alcotest.test_case "local-operator session loading, Cookie/CSRF headers & SSE path"
            `Quick test_cmd_executor_auth_and_headers
      ; Alcotest.test_case "stream mappings, URL safety & editor paths" `Quick
            test_cmd_executor_mappings_and_url_safety
      ; Alcotest.test_case "async dispatch, Ui_bus replies & cancellation"
            `Quick test_cmd_executor_dispatch_and_cancellation
      ; Alcotest.test_case "a second start joins the one that waits" `Quick
            test_a_second_start_joins_the_first
      ; Alcotest.test_case "without a workspace no server is started" `Quick
            test_no_workspace_starts_no_server
      ; Alcotest.test_case
            "GET /health 401/403 anonymous fallback & explicit credential override"
            `Quick test_health_anon_fallback_and_explicit_token_override
      ; Alcotest.test_case
            "account local-login keeps identity and SSE credentials"
            `Quick test_account_credentials
      ; Alcotest.test_case
            "MA personal keepers 7-endpoint loopback HTTP roundtrip & strict assign key order"
            `Quick test_ma_personal_keepers_loopback_http
      ] )
  ]
