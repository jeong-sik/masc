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
default = "main"

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "claude"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]

[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 1000000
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
           {|{"integration_id":"codex","expected_scope_id":null}|};
           {|{"integration_id":"codex","expected_scope_id":""}|};
           {|{"integration_id":"codex","expected_scope_id":" x "}|};
           {|{"integration_id":"codex","expected_scope_id":"a","expected_scope_id":"b"}|};
           {|{"integration_id":"codex","cli-path":"arbitrary"}|};
           {|{"integration_id":"codex","integration_id":"claude"}|};
           {|{"integration_id":"codex","account_ref":"bad"}|};
           {|{"integration_id":"antigravity_acp","terminal_size":{"rows":0,"columns":120}}|};
           {|{"integration_id":"antigravity_acp","terminal_size":{"rows":40,"columns":65536}}|};
           {|{"integration_id":"antigravity_acp","terminal_size":{"rows":300,"columns":300}}|};
           {|{"integration_id":"antigravity_acp","terminal_size":{"rows":132,"columns":500}}|};
           {|{"integration_id":"antigravity_acp","terminal_size":{"rows":40,"rows":41}}|}];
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
          ["codex"; "antigravity_acp"];
        let runtime_file = Filename.concat config Config_dir_resolver.runtime_toml_filename in
        (* The id the settings give of an account, which the screens send back. *)
        let scope_shown id =
          let config =
            match
              Runtime_toml.parse_string
                (In_channel.with_open_text runtime_file In_channel.input_all)
            with
            | Ok config -> config
            | Error _ -> fail "the declared file must parse"
          in
          Models_account_view.load ~now:0. config
          |> List.concat_map (fun (row : Models_account_view.t) -> row.accounts)
          |> List.find_map (fun (account : Models_account_view.account) ->
            if String.equal account.name id then account.scope_id else None)
        in
        let sign_in ~account ~scope_id =
          let body =
            Masc_tui_protocol.Wire_model_login.start_body
              { into = Account { account; scope_id }; rows = 24; columns = 80 }
            |> Yojson.Safe.to_string
          in
          request router ~headers:admin_post ~method_:"POST"
            ~path:"/api/v1/setup/host-accounts/login" ~body in
        (* The declared Claude Code provider names no account-home: it runs on
           the sign-in of the server's user, which a login here does not
           change. *)
        check string "an operator's login of a provider without an account-home" "400"
          (sign_in ~account:"claude_code" ~scope_id:(scope_shown "claude_code"));
        List.iter (fun (label, body, status) ->
          check string label status
            (request router ~headers:admin_post ~method_:"POST" ~path:"/api/v1/setup/host-accounts/login"
               ~body))
          [ "a new account of a service", {|{"service":"claude-code"}|}, "503";
            "a service a person signs in to at a terminal", {|{"service":"muse_code"}|}, "400";
            "a service that takes a key", {|{"service":"deepseek"}|}, "400";
            "a service and a row at once",
            {|{"service":"claude-code","integration_id":"claude_code"}|}, "400";
            "a new account of an account",
            {|{"service":"claude-code","expected_scope_id":"a"}|}, "400" ];
        check string "valid terminal size reaches the operator login start" "503"
          (request router ~headers:admin_post ~method_:"POST" ~path:"/api/v1/setup/host-accounts/login"
             ~body:{|{"integration_id":"antigravity_acp","terminal_size":{"columns":120,"rows":40}}|});
        List.iter (fun (rows, columns) ->
          let tui_body =
            Masc_tui_protocol.Wire_runtime.encode_setup_account_login_start
              ~integration_id:"antigravity_acp" ~terminal_size:(rows, columns) ()
            |> Yojson.Safe.to_string
          in
          check string
            (Printf.sprintf "TUI-encoded %dx%d viewport accepted by server parser" columns rows)
            "503"
            (request router ~headers:admin_post ~method_:"POST" ~path:"/api/v1/setup/host-accounts/login"
               ~body:tui_body))
          [ (132, 500); (500, 132); (65535, 65535); (100000, 100000); (0, 120) ];
        let declare path =
          Out_channel.with_open_bin runtime_file (fun out ->
            Printf.fprintf out {|%s
[providers.art]
protocol = "acp"
driver = "antigravity"
command = "agy"
[providers.art.credentials]
type = "file"
path = %S
[runtime.orders.art]
steps = [{ service = "antigravity", model = "claude-sonnet-5" }]
[runtime.services.antigravity.models.claude-sonnet-5]
max-context = 1000000
|} declared_toml path) in
        let scope path = Runtime_quota_window.(scope_id (scope_of_key_file path)) in
        let start account scope_id = sign_in ~account ~scope_id:(Some scope_id) in
        let private_file = Filename.concat base "selected-file" in
        declare private_file;
        check string "a matching scope does not authorize an unrelated store" "400"
          (start "art" (scope private_file));
        let host = Filename.concat (Sys.getenv "HOME")
          ".gemini/antigravity-cli/antigravity-oauth-token" in
        declare host;
        check string "same provider and binding now point at a different account" "409"
          (start "art" (scope private_file));
        check string "a matching account reaches the client start" "503"
          (start "art" (scope host));
        check string "a launcher cannot consume an existing account selection" "409"
          (start "codex" (scope private_file));
        let live_in home =
          Out_channel.with_open_bin runtime_file (fun out ->
            Printf.fprintf out "%s\n[providers.work]\nprotocol = \"codex-app-server\"\n\
              command = \"codex\"\naccount-home = %S\n" declared_toml
              (Filename.concat base home)) in
        live_in "first";
        let shown = scope_shown "work" in
        check bool "the settings say which login the account uses" true (Option.is_some shown);
        check string "a login for the account on the screen begins" "503"
          (sign_in ~account:"work" ~scope_id:shown);
        check string "one from a screen that saw no login there does not" "409"
          (sign_in ~account:"work" ~scope_id:None);
        live_in "second";
        check string "nor one for the folder the file had before" "409"
          (sign_in ~account:"work" ~scope_id:shown);
        check string "until the screen has the new one" "503"
          (sign_in ~account:"work" ~scope_id:(scope_shown "work"))))))

let acp_person_refusals () =
  let cfg_toml = {|[runtime]
default = "main"

[providers.vibe_acp]
display-name = "Mistral Vibe"
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"

[providers.kimi_acp]
display-name = "Kimi Code"
protocol = "acp"
driver = "kimi_code"
command = "kimi"

[providers.agy_acp]
display-name = "Antigravity ACP"
protocol = "acp"
driver = "antigravity"
command = "agy"

[runtime.orders.main]
steps = [{ service = "mistral_vibe", model = "devstral-2" }]

[runtime.services.mistral_vibe.models.devstral-2]
max-context = 128000
|} in
  let cfg = match Runtime_toml.parse_string cfg_toml with
    | Ok c -> c | Error _ -> fail "valid ACP config must parse" in
  let check_acp integration expected_client expected_name forbid_antigravity =
    match Person_login_target.person_target cfg ~integration_id:integration with
    | Error (Person_login_target.Host_keyring_without_owner client as refusal) ->
      check bool (integration ^ " client matches") true (client = expected_client);
      let msg = Person_login_target.person_refusal_message refusal in
      check bool (integration ^ " message names " ^ expected_name) true
        (String_util.contains_substring msg expected_name);
      if forbid_antigravity then
        check bool (integration ^ " message must not blame Antigravity") false
          (String_util.contains_substring msg "Antigravity")
    | Error other ->
      fail (integration ^ " unexpected refusal: " ^ Person_login_target.person_refusal_message other)
    | Ok _ -> fail (integration ^ " host-keyring ACP must be refused for multi-account person")
  in
  check_acp "vibe_acp" Runtime_setup_login_client.Mistral_vibe "Mistral Vibe" true;
  check_acp "kimi_acp" Runtime_setup_login_client.Kimi_code "Kimi Code" true;
  check_acp "agy_acp" Runtime_setup_login_client.Antigravity_acp "Antigravity" false

let login_rows () =
  match Runtime_toml.parse_string {|[runtime]
default = "main"

[providers.claude_code_a]
protocol = "claude-code"
command = "claude"
account-home = "/srv/accounts/claude-a"

[providers.claude_code_ambient]
protocol = "claude-code"
command = "claude"

[providers.codex_b]
protocol = "codex-app-server"
command = "codex"
account-home = "/srv/accounts/codex-b"

[providers.vibe_acp]
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-sonnet-5", accounts = ["claude_code_a"] }]

[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 1000000
|} with
  | Ok config -> config
  | Error _ -> fail "valid config must parse"

(* The account a login signs in to follows the row it starts from. Before
   this, an operator's login through a declared provider made a new home every
   time, so the provider's own account was never signed in again and the home
   was left to no provider (2026-12-19: 15 Claude Code and 16 Codex homes). *)
let a_login_signs_in_to_the_account_of_its_row () =
  let cfg = login_rows () in
  let module Client = Runtime_setup_login_client in
  let shown = function
    | Ok Client.New_home -> "new home"
    | Ok (Client.Declared_home home) -> "declared " ^ home
    | Ok Client.Host_store -> "host store"
    | Error (_ : string) -> "refused" in
  let operator = Server_setup_account_login.Operator { actor = "admin" } in
  let account_of config subject client =
    shown (Server_setup_account_login.For_testing.account_of operator config subject client) in
  let account integration_id client =
    account_of cfg (Row { integration_id; expected_scope_id = None }) client in
  check string "a declared provider signs in to its own home" "declared /srv/accounts/claude-a"
    (account "claude_code_a" Client.Claude);
  check string "a provider without a home is refused" "refused"
    (account "claude_code_ambient" Client.Claude);
  check string "a client row makes a new account" "new home"
    (account "claude-code" Client.Claude);
  check string "a declared Codex provider signs in to its own home" "declared /srv/accounts/codex-b"
    (account "codex_b" Client.Codex);
  check string "the Codex client row makes a new account" "new home"
    (account "codex" Client.Codex);
  check string "an ACP provider signs in to the host store" "host store"
    (account "vibe_acp" Client.Mistral_vibe);
  (* The first account of a service has the name of the service. *)
  let named_as_its_service =
    match Runtime_toml.parse_string {|
[providers.codex]
protocol = "codex-app-server"
command = "codex"
account-home = "/srv/accounts/codex"
|} with
    | Ok config -> config
    | Error _ -> fail "valid config must parse" in
  check string "the account of that name signs in to its own home" "declared /srv/accounts/codex"
    (account_of named_as_its_service
       (Row { integration_id = "codex"; expected_scope_id = None }) Client.Codex);
  check string "another account of the service makes a new one" "new home"
    (account_of named_as_its_service (New_account Codex) Client.Codex);
  (* An ACP client keeps one login, and another would take its place. *)
  check string "the first account of an ACP client" "host store"
    (account_of named_as_its_service (New_account (Acp Mistral_vibe)) Client.Mistral_vibe);
  check string "another one is refused before anybody signs in" "refused"
    (account_of cfg (New_account (Acp Mistral_vibe)) Client.Mistral_vibe);
  check string "and so is a row that no provider declares" "refused"
    (account "mistral-vibe" Client.Mistral_vibe)

(* A login replaces the refused credential. It says nothing about the
   account's credits, so that refusal stays until a call is answered. *)
let a_confirmed_login_ends_the_refusal_of_the_replaced_credential () =
  let module Quota = Runtime_quota_window in
  let module Refusal = Runtime_credential_refusal in
  let module Client = Runtime_setup_login_client in
  let cfg = login_rows () in
  let scope = Quota.scope_of_claude_code_home (Some "/srv/accounts/claude-a") in
  let refused_at = 1_000. in
  Quota.note_observed_exhausted_at ~scope ~source:Quota.Payment_refused ~now:refused_at;
  Refusal.note_refused ~scope ~at:refused_at Refusal.Credential_rejected;
  let sign_in ?(asked_at = refused_at +. 1.) integration_id observed =
    Server_setup_account_login.For_testing.note_signed_in
      (Server_setup_account_login.Operator { actor = "admin" }) cfg
      (Row { integration_id; expected_scope_id = None }) ~asked_at observed in
  let credential_refused label expected =
    check bool label expected (Option.is_some (Refusal.held_for_person ~scope)) in
  sign_in "claude-code" Client.Authenticated;
  credential_refused "a client row makes another account" true;
  sign_in "claude_code_a" Client.Login_completed;
  credential_refused "a login no client confirmed" true;
  sign_in ~asked_at:(refused_at -. 1.) "claude_code_a" Client.Authenticated;
  credential_refused "a refusal from after the client was asked" true;
  sign_in "claude_code_a" Client.Authenticated;
  credential_refused "the provider's own row" false;
  check bool "its credits stay refused" true
    ((Quota.read ~scope ~now:refused_at).Quota.unanswered <> [])

(* The add route takes a login as a sign-in only when the client reported the
   account authenticated and the registry holds its home: a reference alone,
   or a login that did not finish, adds nothing. *)
let only_a_signed_in_login_adds_an_account () =
  let module Receipt = Runtime_setup_login_receipt in
  let reference = match Runtime_setup_accounts.reference_of_string (Auth.generate_token ()) with
    | Ok reference -> reference
    | Error _ -> fail "a generated token is a reference" in
  let verdict status account =
    match Server_setup_account_addition.For_testing.signed_in_reference
            { Receipt.login_id = "login-1"; integration_id = "claude-code"; account; status } with
    | Ok (_ : Runtime_setup_accounts.reference) -> "adds"
    | Error (`Bad_request, (_ : string)) -> "400"
    | Error (`Conflict, (_ : string)) -> "409"
    | Error (other, (_ : string)) -> Httpun.Status.to_string other in
  let authenticated = Receipt.Complete Runtime_setup_login_client.Authenticated in
  check string "signed in, with the home in the registry" "adds"
    (verdict authenticated (Receipt.Published reference));
  check (list string) "signed in, with no registry home"
    [ "400"; "400"; "400" ]
    (List.map (verdict authenticated) [ Receipt.Unselected; Receipt.Linked; Receipt.Keyring_host ]);
  check (list string) "not signed in, even with a reference"
    [ "409"; "409"; "409"; "409"; "409" ]
    (List.map (fun status -> verdict status (Receipt.Published reference))
       [ Receipt.Complete Runtime_setup_login_client.Login_completed; Receipt.Running; Receipt.Failed;
         Receipt.Cancelled; Receipt.Interrupted ])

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
  "row_account", [test_case "a login signs in to the account of its row" `Quick
    a_login_signs_in_to_the_account_of_its_row;
    test_case "it ends the refusal of the credential it replaced" `Quick
      a_confirmed_login_ends_the_refusal_of_the_replaced_credential];
  "account_addition", [test_case "only a signed-in login adds an account" `Quick
    only_a_signed_in_login_adds_an_account];
  "auth_hints", [test_case "opt-in typed auth_url and device_code SSE frames" `Quick auth_hint_sse_frames]]
