open Alcotest
open Masc

let request router ~headers ~method_ ~path ~body =
  let authority =
    match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
    | Ok authority -> authority
    | Error `Malformed -> fail "invalid fixture authority"
  in
  Server_request_authority.with_current authority (fun () ->
    let output = Buffer.create 512 in
    let connection = Httpun.Server_connection.create (fun reqd ->
      Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd)) in
    let extra_headers =
      List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers |> String.concat ""
    in
    let wire = Printf.sprintf "%s %s HTTP/1.1\r\nHost: localhost:8935\r\n%sContent-Length: %d\r\n\r\n%s"
      method_ path extra_headers (String.length body) body in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length wire) wire in
    ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
    let rec drain () = match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let bytes = List.fold_left (fun total (iov:Bigstringaf.t Httpun.IOVec.t) ->
          Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
          total+iov.len) 0 iovecs in
        Httpun.Server_connection.report_write_result connection (`Ok bytes); drain ()
      | `Yield | `Close _ -> () in
    drain ();
    match String.split_on_char ' ' (Buffer.contents output) with
    | _ :: code :: _ -> code | _ -> fail "missing HTTP status")

(* A workspace that declares Claude Code and no other client. *)
let declared_toml = {|[runtime]
default = "claude_code.claude-sonnet-5"

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "claude"
is-non-interactive = true

[models."claude-sonnet-5"]
api-name = "claude-sonnet-5"
max-context = 1000000
tools-support = true
streaming = true

[claude_code."claude-sonnet-5"]
|}

let boundaries () = Eio_main.run (fun env ->
  let base = Filename.temp_dir "masc-login-routes-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    Masc_test_rbac_fixture.with_fixture ~base_path:base (fun fx ->
      Eio.Switch.run (fun sw ->
        let state = Mcp_server.For_testing.create_state ~base_path:base in
        let admin_get = Masc_test_rbac_fixture.admin_headers fx in
        let admin_post =
          Masc_test_rbac_fixture.admin_headers ~origin:"http://localhost:8935" ~unsafe:true fx
        in
        let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
        let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
        let player = Masc_test_rbac_fixture.player_credential_headers fx.player_credential in
        let previous = Server_auth.For_testing.snapshot_server_state () in
        Eio.Switch.on_release sw (fun () -> Server_auth.For_testing.restore_server_state previous);
        Server_auth.publish_server_state state;
        let router = Server_routes_http_routes_dashboard.add_routes ~sw ~clock:(Eio.Stdenv.clock env)
          (Http_server_eio.Router.create ()) in
        let paths = ["POST","/api/v1/setup/host-accounts/login";
          "POST","/api/v1/setup/host-accounts/login?auth_hints=1";
          "POST","/api/v1/setup/host-accounts/login/invalid/input";
          "POST","/api/v1/setup/host-accounts/login/invalid/cancel";
          "GET","/api/v1/setup/host-accounts/login/invalid"] in
        List.iter (fun (method_,path) ->
          check string "anonymous denied" "401" (request router ~headers:[] ~method_ ~path ~body:"{}");
          check string "worker denied" "403" (request router ~headers:worker ~method_ ~path ~body:"{}");
          check string "admin PAT denied CanAdmin" "403"
            (request router ~headers:admin_pat ~method_ ~path ~body:"{}");
          check string "player denied" "403"
            (request router ~headers:player ~method_ ~path ~body:"{}")) paths;
        List.iter (fun body -> check string "admin malformed login refused" "400"
          (request router ~headers:admin_post ~method_:"POST" ~path:"/api/v1/setup/host-accounts/login" ~body))
          ["{"; {|{"integration_id":"codex","home":"/tmp/other"}|};
           {|{"integration_id":"codex","cli-path":"arbitrary"}|};
           {|{"integration_id":"codex","integration_id":"claude"}|};
           {|{"integration_id":"codex","account_ref":"bad"}|};
           {|{"integration_id":"antigravity","terminal_size":{"rows":0,"columns":120}}|};
           {|{"integration_id":"antigravity","terminal_size":{"rows":40,"columns":65536}}|};
           {|{"integration_id":"antigravity","terminal_size":{"rows":300,"columns":300}}|};
           {|{"integration_id":"antigravity","terminal_size":{"rows":132,"columns":500}}|};
           {|{"integration_id":"antigravity","terminal_size":{"rows":40,"rows":41}}|}];
        check string "invalid recovery reference refused" "404"
          (request router ~headers:admin_get ~method_:"GET" ~path:"/api/v1/setup/host-accounts/login/invalid" ~body:"");
        (* An operator logs in to a client the workspace has not declared yet,
           and to Antigravity. The login gets past the choice of client and
           stops where it would start one: this process has no environment to
           start it in, the one reason a start answers 503. A person's login of
           either is refused before that, with 400. *)
        let config = Filename.concat (Common.masc_dir_from_base_path ~base_path:base) "config" in
        Fs_compat.mkdir_p config;
        Out_channel.with_open_bin (Filename.concat config Config_dir_resolver.runtime_toml_filename)
          (fun out -> output_string out declared_toml);
        check bool "no environment to start a client in" true (Option.is_none (Eio_context.get_env_opt ()));
        List.iter (fun integration ->
          check string ("an operator's login of " ^ integration) "503"
            (request router ~headers:admin_post ~method_:"POST" ~path:"/api/v1/setup/host-accounts/login"
               ~body:(Printf.sprintf {|{"integration_id":%S}|} integration)))
          ["codex"; "antigravity"];
        check string "valid terminal size reaches the operator login start" "503"
          (request router ~headers:admin_post ~method_:"POST" ~path:"/api/v1/setup/host-accounts/login"
             ~body:{|{"integration_id":"antigravity","terminal_size":{"columns":120,"rows":40}}|});
        List.iter (fun (rows, columns) ->
          let tui_body =
            Masc_tui_protocol.Wire_runtime.encode_setup_account_login_start
              ~integration_id:"antigravity" ~terminal_size:(rows, columns) ()
            |> Yojson.Safe.to_string
          in
          check string
            (Printf.sprintf "TUI-encoded %dx%d viewport accepted by server parser" columns rows)
            "503"
            (request router ~headers:admin_post ~method_:"POST" ~path:"/api/v1/setup/host-accounts/login"
               ~body:tui_body))
          [ (132, 500); (500, 132); (65535, 65535); (100000, 100000); (0, 120) ]))))

let acp_person_refusals () =
  let cfg_toml = {|[runtime]
default = "vibe_acp.devstral-2"

[providers.vibe_acp]
display-name = "Mistral Vibe"
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"
is-non-interactive = true

[providers.kimi_acp]
display-name = "Kimi Code"
protocol = "acp"
driver = "kimi_code"
command = "kimi"
is-non-interactive = true

[providers.agy_acp]
display-name = "Antigravity ACP"
protocol = "acp"
driver = "antigravity"
command = "agy"
is-non-interactive = true

[models."devstral-2"]
api-name = "devstral-2"
max-context = 128000
tools-support = true
streaming = true

[vibe_acp."devstral-2"]
|} in
  let cfg = match Runtime_toml.parse_string cfg_toml with
    | Ok c -> c | Error _ -> fail "valid ACP config must parse" in
  let check_acp integration expected_client expected_name forbid_antigravity =
    match Server_setup_account_login.person_target cfg ~integration_id:integration with
    | Error (Server_setup_account_login.Host_keyring_without_owner client as refusal) ->
      check bool (integration ^ " client matches") true (client = expected_client);
      let msg = Server_setup_account_login.person_refusal_message refusal in
      check bool (integration ^ " message names " ^ expected_name) true
        (String_util.contains_substring msg expected_name);
      if forbid_antigravity then
        check bool (integration ^ " message must not blame Antigravity") false
          (String_util.contains_substring msg "Antigravity")
    | Error other ->
      fail (integration ^ " unexpected refusal: " ^ Server_setup_account_login.person_refusal_message other)
    | Ok _ -> fail (integration ^ " host-keyring ACP must be refused for multi-account person")
  in
  check_acp "vibe_acp" Runtime_setup_login_client.Mistral_vibe "Mistral Vibe" true;
  check_acp "kimi_acp" Runtime_setup_login_client.Kimi_code "Kimi Code" true;
  check_acp "agy_acp" Runtime_setup_login_client.Antigravity_acp "Antigravity" false

let auth_hint_sse_frames () =
  let hints : Runtime_setup_login_session.auth_hint list =
    [ Auth_url { url = "https://auth.openai.com/codex/device" }
    ; Device_code
        { code = "A1B2-C3D4E"; verification_uri = Some "https://auth.openai.com/codex/device" }
    ; Device_code { code = "WDJB-MJHT"; verification_uri = None }
    ]
  in
  let frames query =
    let request = Httpun.Request.create `POST (Auth_preview.connect_path ^ query) in
    let emitted = ref [] in
    let send event json = emitted := (event, Yojson.Safe.to_string json) :: !emitted in
    let on_auth_hint =
      Server_setup_account_login.For_testing.auth_hint_sender request ~login_id:"login-123" ~send
    in
    Option.iter (fun emit -> List.iter emit hints) on_auth_hint;
    List.rev !emitted
  in
  let frame = pair string string in
  check (list frame) "existing clients receive no extra frames" [] (frames "");
  check (list frame) "unrecognized version keeps the existing contract" [] (frames "?auth_hints=2");
  check (list frame) "opted-in clients receive typed frames bound to the login"
    [ "auth_url", {|{"login_id":"login-123","url":"https://auth.openai.com/codex/device"}|}
    ; "device_code",
      {|{"login_id":"login-123","code":"A1B2-C3D4E","verification_uri":"https://auth.openai.com/codex/device"}|}
    ; "device_code", {|{"login_id":"login-123","code":"WDJB-MJHT"}|}
    ]
    (frames "?auth_hints=1")

let () = run "setup-account-login-routes" [
  "boundaries", [test_case "admin and request boundaries" `Quick boundaries];
  "acp_refusals", [test_case "client-specific host-keyring refusal messages" `Quick acp_person_refusals];
  "auth_hints", [test_case "opt-in typed auth_url and device_code SSE frames" `Quick auth_hint_sse_frames]]
