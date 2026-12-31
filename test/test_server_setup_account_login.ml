open Alcotest
open Masc

let request = Admin_route_fixture.request

(* A workspace that declares an account of Claude Code and one of Antigravity,
   and none of another client. *)
let declared_toml = {|[runtime]
default = "main"

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "claude"

[providers.agy]
protocol = "acp"
driver = "antigravity"
command = "agy"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]

[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 1000000
|}

(* Use a real, request-owned session, without starting a provider client. *)
let controls ~router ~headers ~workspace ~agent =
  let module S = Runtime_setup_login_session in
  let actor = S.Agent agent in
  let answer = S.with_session ~workspace ~actor ~account_key:workspace (fun session ->
    let login_id = S.id session in
    let path = "/api/v1/setup/host-accounts/login/" ^ login_id in
    check string "the process is not ready for input" "409"
      (request router ~headers ~method_:"POST" ~path:(path ^ "/input")
         ~body:{|{"kind":"key","key":"enter"}|});
    check string "a cancellation has no payload" "400"
      (request router ~headers ~method_:"POST" ~path:(path ^ "/cancel")
         ~body:{|{"login_id":"elsewhere"}|});
    let raw = Admin_route_fixture.response router ~headers ~method_:"POST"
      ~path:(path ^ "/cancel") ~body:"{}" in
    check string "cancellation admitted" "202" (List.nth (String.split_on_char ' ' raw) 1);
    let rec body i =
      if i + 4 > String.length raw then fail "expected a login control receipt"
      else if String.sub raw i 4 = "\r\n\r\n" then
        Yojson.Safe.from_string (String.sub raw (i + 4) (String.length raw - i - 4))
      else body (i + 1)
    in
    let json = body 0 in
    let open Yojson.Safe.Util in
    check bool "accepted" true (json |> member "accepted" |> to_bool);
    check string "the active login" login_id (json |> member "login_id" |> to_string);
    check string "the action" "cancel" (json |> member "action" |> to_string);
    Ok login_id)
  in
  match answer with
  | Error err -> fail (S.error_message err)
  | Ok id ->
    check string "a closed login no longer accepts cancellation" "404"
      (request router ~headers ~method_:"POST"
        ~path:("/api/v1/setup/host-accounts/login/" ^ id ^ "/cancel") ~body:"{}")

let with_routes use = Eio_main.run (fun env ->
  let base = Filename.temp_dir "masc-login-routes-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    Masc_test_rbac_fixture.with_fixture ~base_path:base (fun fx ->
      Eio.Switch.run (fun sw ->
        let state = Mcp_server.For_testing.create_state ~base_path:base in
        let admin_post =
          Masc_test_rbac_fixture.admin_headers ~origin:"http://localhost:8935" ~unsafe:true fx
        in
        let previous = Server_auth.For_testing.snapshot_server_state () in
        Eio.Switch.on_release sw (fun () -> Server_auth.For_testing.restore_server_state previous);
        Server_auth.publish_server_state state;
        let router = Server_routes_http_routes_dashboard.add_routes ~sw ~clock:(Eio.Stdenv.clock env)
          (Http_server_eio.Router.create ())
          |> Server_dashboard_http_infra_sandboxes.add_routes ~sw ~transport_sw:sw ~clock:(Eio.Stdenv.clock env) in
        use ~base ~router ~fx ~admin_post))))

let boundaries () =
  with_routes (fun ~base ~router ~fx ~admin_post ->
        let admin_get = Masc_test_rbac_fixture.admin_headers fx in
        let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
        let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
        let player = Masc_test_rbac_fixture.player_credential_headers fx.player_credential in
        controls ~router ~headers:admin_post ~workspace:base ~agent:(Masc_test_rbac_fixture.admin_actor fx);
        let pool_path = "/api/v1/infra/sandboxes/workspace-pool" in
        let terminal = pool_path ^ "/terminal" in
        let paths = ["POST","/api/v1/setup/host-accounts/login";
          "GET",terminal;
          "GET",pool_path; "POST",pool_path;
          "POST","/api/v1/setup/host-accounts/login/invalid/input";
          "POST","/api/v1/setup/host-accounts/login/invalid/cancel";
          "GET","/api/v1/setup/host-accounts/login/invalid";
          "GET","/api/v1/setup/host-accounts/unused"] in
        List.iter (fun (method_,path) ->
          check string "anonymous denied" "401" (request router ~headers:[] ~method_ ~path ~body:"{}");
          check string "worker denied" "403" (request router ~headers:worker ~method_ ~path ~body:"{}");
          check string "admin PAT denied CanAdmin" "403"
            (request router ~headers:admin_pat ~method_ ~path ~body:"{}");
          check string "player denied" "403"
            (request router ~headers:player ~method_ ~path ~body:"{}")) paths;
        let terminal_request ?(path = terminal) headers =
          request router ~headers ~method_:"GET" ~path ~body:""
        in
        check string "admin must send Origin" "403" (terminal_request admin_get);
        let local = Masc_test_rbac_fixture.admin_headers ~origin:"http://localhost:8935" fx in
        check string "no terminal arguments in the URL" "403" (terminal_request ~path:(terminal ^ "?keeper=a") local);
        check string "admin needs an actual upgrade" "426" (terminal_request local);
        let other = Masc_test_rbac_fixture.admin_headers ~origin:"https://example.org" fx in
        check string "cross-origin credential refused" "403" (terminal_request other);
        List.iter (fun body -> check string "invalid pool action refused before work" "400"
          (request router ~headers:admin_post ~method_:"POST" ~path:pool_path ~body))
          [{|{"action":"run","revision":"v"}|};
           {|{"action":"enable","revision":"v","command":"run"}|};
           {|{"action":"enable","action":"disable","revision":"v"}|}];
        List.iter (fun body -> check string "admin malformed login refused" "400"
          (request router ~headers:admin_post ~method_:"POST" ~path:"/api/v1/setup/host-accounts/login" ~body))
          ["{"; {|{"integration_id":"codex","home":"/tmp/other"}|};
           {|{"integration_id":"codex","expected_revision":null}|};
           {|{"integration_id":"codex","expected_revision":"short"}|};
           {|{"integration_id":"codex","expected_revision":"a","expected_revision":"b"}|};
           {|{"integration_id":"codex","expected_scope_id":null}|};
           {|{"integration_id":"codex","expected_scope_id":""}|};
           {|{"integration_id":"codex","expected_scope_id":" x "}|};
           {|{"integration_id":"codex","expected_scope_id":"a","expected_scope_id":"b"}|};
           {|{"integration_id":"codex","cli-path":"arbitrary"}|};
           {|{"integration_id":"codex","integration_id":"claude"}|};
           {|{"integration_id":"codex","account_ref":"bad"}|};
           {|{"integration_id":"agy","terminal_size":{"rows":0,"columns":120}}|};
           {|{"integration_id":"agy","terminal_size":{"rows":40,"columns":65536}}|};
           {|{"integration_id":"agy","terminal_size":{"rows":300,"columns":300}}|};
           {|{"integration_id":"agy","terminal_size":{"rows":132,"columns":500}}|};
           {|{"integration_id":"agy","terminal_size":{"rows":40,"rows":41}}|}];
        check string "invalid recovery reference refused" "404"
          (request router ~headers:admin_get ~method_:"GET" ~path:"/api/v1/setup/host-accounts/login/invalid" ~body:""))

(* Exercise the selection with its own workspace and actor. A series of
   rejected authorization attempts above consumes a separate request budget. *)
let row_selection () =
  with_routes (fun ~base ~router ~fx:_ ~admin_post ->
        let config = Filename.concat (Common.masc_dir_from_base_path ~base_path:base) "config" in
        Fs_compat.mkdir_p config;
        Out_channel.with_open_bin (Filename.concat config Config_dir_resolver.runtime_toml_filename)
          (fun out -> output_string out declared_toml);
        (* A login that gets past the choice of account stops where it would
           start the client: this process has no environment to start it in,
           the one reason a start answers 503. *)
        check bool "no environment to start a client in" true (Option.is_none (Eio_context.get_env_opt ()));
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
        let revision text =
          Runtime_config_projection.(config_source_revision_of_text text |> config_source_revision_to_string)
        in
        let sign_in ?(rows = 24) ?(columns = 80) ~account ~scope_id () =
          let revision = revision (In_channel.with_open_bin runtime_file In_channel.input_all) in
          let body =
            Masc_tui_protocol.Wire_model_login.start_body
              { into = Account { account; scope_id; revision }; rows; columns }
            |> Yojson.Safe.to_string
          in
          request router ~headers:admin_post ~method_:"POST"
            ~path:"/api/v1/setup/host-accounts/login" ~body in
        check string "an operator's login of a declared account" "503"
          (sign_in ~account:"agy" ~scope_id:(scope_shown "agy") ());
        (* The declared Claude Code provider names no account-home: it runs on
           the sign-in of the server's user, which a login here does not
           change. *)
        check string "an operator's login of a provider without an account-home" "400"
          (sign_in ~account:"claude_code" ~scope_id:(scope_shown "claude_code") ());
        List.iter (fun (label, body, status) ->
          check string label status
            (request router ~headers:admin_post ~method_:"POST" ~path:"/api/v1/setup/host-accounts/login"
               ~body))
          [ "an account runtime.toml does not declare", {|{"integration_id":"codex"}|}, "400";
            "a new account of a service", {|{"service":"claude-code"}|}, "503";
            "a new account of a service that has none", {|{"service":"codex"}|}, "503";
            "a service a person signs in to at a terminal", {|{"service":"muse_code"}|}, "400";
            "a service that takes a key", {|{"service":"deepseek"}|}, "400";
            "a service and an account at once",
            {|{"service":"claude-code","integration_id":"claude_code"}|}, "400";
            "a new account of an account",
            {|{"service":"claude-code","expected_scope_id":"a"}|}, "400" ];
        check string "valid terminal size reaches the operator login start" "503"
          (request router ~headers:admin_post ~method_:"POST" ~path:"/api/v1/setup/host-accounts/login"
             ~body:{|{"service":"claude-code","terminal_size":{"columns":120,"rows":40}}|});
        List.iter (fun (rows, columns) ->
          check string
            (Printf.sprintf "TUI-encoded %dx%d viewport accepted by server parser" columns rows)
            "503"
            (sign_in ~rows ~columns ~account:"agy" ~scope_id:(scope_shown "agy") ()))
          [ (132, 500); (500, 132); (65535, 65535); (100000, 100000); (0, 120) ];
        let declare path =
          Out_channel.with_open_bin runtime_file (fun out ->
            Printf.fprintf out {|%s
[providers.agy.credentials]
type = "file"
path = %S
|} declared_toml path) in
        let scope path = Runtime_quota_window.(scope_id (scope_of_key_file path)) in
        let start account scope_id = sign_in ~account ~scope_id:(Some scope_id) () in
        let private_file = Filename.concat base "selected-file" in
        declare private_file;
        check string "a matching scope does not authorize an unrelated store" "400"
          (start "agy" (scope private_file));
        let host = Filename.concat (Sys.getenv "HOME")
          ".gemini/antigravity-cli/antigravity-oauth-token" in
        declare host;
        check string "the same provider now points at a different account" "409"
          (start "agy" (scope private_file));
        check string "a matching account reaches the client start" "503"
          (start "agy" (scope host));
        check string "a name no account has cannot take a selection" "409"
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
          (sign_in ~account:"work" ~scope_id:shown ());
        let on_file text =
          let body = Yojson.Safe.to_string (`Assoc
            [ "integration_id", `String "work"
            ; "expected_scope_id", `String (Option.get shown)
            ; "expected_revision", `String (revision text)
            ])
          in
          request router ~headers:admin_post ~method_:"POST"
            ~path:"/api/v1/setup/host-accounts/login" ~body
        in
        let original = In_channel.with_open_bin runtime_file In_channel.input_all in
        check string "the selected file and account reach the login" "503" (on_file original);
        let changed = original ^ "\n# another save on the same account\n" in
        Out_channel.with_open_bin runtime_file (fun out -> output_string out changed);
        check string "same scope on another revision is refused" "409" (on_file original);
        check string "reading the edited file allows the same login" "503" (on_file changed);
        check string "a new account cannot select a row revision" "400"
          (request router ~headers:admin_post ~method_:"POST"
            ~path:"/api/v1/setup/host-accounts/login"
            ~body:(Printf.sprintf {|{"service":"claude-code","expected_revision":%S}|} (revision changed)));
        check string "one from a screen that saw no login there does not" "409"
          (sign_in ~account:"work" ~scope_id:None ());
        live_in "second";
        check string "nor one for the folder the file had before" "409"
          (sign_in ~account:"work" ~scope_id:shown ());
        check string "until the screen has the new one" "503"
          (sign_in ~account:"work" ~scope_id:(scope_shown "work") ()))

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

(* An operator's login on a declared account signs in to the home that account
   states. A home made for it instead would be left to no provider, and the
   account itself never signed in again (2026-12-19: 15 Claude Code and 16
   Codex homes). *)
let a_login_signs_in_to_the_account_it_names () =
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
  check string "a declared account signs in to its own home" "declared /srv/accounts/claude-a"
    (account "claude_code_a" Client.Claude);
  check string "one without a home is refused" "refused"
    (account "claude_code_ambient" Client.Claude);
  check string "a declared Codex account signs in to its own home" "declared /srv/accounts/codex-b"
    (account "codex_b" Client.Codex);
  check string "an ACP account signs in to the host store" "host store"
    (account "vibe_acp" Client.Mistral_vibe);
  check string "a name no account has is refused" "refused" (account "codex" Client.Codex);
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
    (account_of cfg (New_account (Acp Mistral_vibe)) Client.Mistral_vibe)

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
  let sign_in ?(asked_at = refused_at +. 1.) subject observed =
    Server_setup_account_login.For_testing.note_signed_in
      (Server_setup_account_login.Operator { actor = "admin" }) cfg subject ~asked_at observed in
  let own = Server_setup_account_login.Row
      { integration_id = "claude_code_a"; expected_scope_id = None } in
  let credential_refused label expected =
    check bool label expected (Option.is_some (Refusal.held_for_person ~scope)) in
  sign_in (New_account Claude_code) Client.Authenticated;
  credential_refused "a login of another account" true;
  sign_in own Client.Login_completed;
  credential_refused "a login no client confirmed" true;
  sign_in ~asked_at:(refused_at -. 1.) own Client.Authenticated;
  credential_refused "a refusal from after the client was asked" true;
  sign_in own Client.Authenticated;
  credential_refused "a login on the account itself" false;
  check bool "its credits stay refused" true
    ((Quota.read ~scope ~now:refused_at).Quota.unanswered <> [])

let auth_hint_sse_frames () =
  let hints : Runtime_setup_login_session.auth_hint list =
    [ Auth_url { url = "https://auth.openai.com/codex/device" }
    ; Device_code
        { code = "A1B2-C3D4E"; verification_uri = Some "https://auth.openai.com/codex/device" }
    ; Device_code { code = "WDJB-MJHT"; verification_uri = None }
    ]
  in
  let emitted = ref [] in
  let send event json = emitted := (event, Yojson.Safe.to_string json) :: !emitted in
  let emit = Server_setup_account_login.For_testing.auth_hint_sender ~login_id:"login-123" ~send in
  List.iter emit hints;
  let frame = pair string string in
  check (list frame) "unconditionally emits typed frames bound to the login"
    [ "auth_url", {|{"login_id":"login-123","url":"https://auth.openai.com/codex/device"}|}
    ; "device_code",
      {|{"login_id":"login-123","code":"A1B2-C3D4E","verification_uri":"https://auth.openai.com/codex/device"}|}
    ; "device_code", {|{"login_id":"login-123","code":"WDJB-MJHT"}|}
    ]
    (List.rev !emitted)

let () = run "setup-account-login-routes" [
  "boundaries", [
    test_case "admin and request boundaries" `Quick boundaries;
    test_case "login selection and file revision" `Quick row_selection];
  "acp_refusals", [test_case "client-specific host-keyring refusal messages" `Quick acp_person_refusals];
  "account", [test_case "a login signs in to the account it names" `Quick
    a_login_signs_in_to_the_account_it_names;
    test_case "it ends the refusal of the credential it replaced" `Quick
      a_confirmed_login_ends_the_refusal_of_the_replaced_credential];
  "auth_hints", [test_case "unconditional typed auth_url and device_code SSE frames" `Quick auth_hint_sse_frames]]
