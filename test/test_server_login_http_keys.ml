open Authz_types
open Test_server_login_http_fixture

module Http = Masc.Http_server_eio
module Q = Authz_browser_request
module R = Login_routes
module Z = Authz_zone

(* A PAT through the routes a browser calls (plan C4-10): the person issues
   one with their session, it acts as them where a bearer is read, and once
   they revoke it, it does not. A bearer alone does not reach the PAT routes,
   so a PAT issues no other PAT. *)
let a_pat_acts_until_it_is_revoked () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let csrf = csrf_of t admin in
    let issue browser headers =
      send
        browser
        router
        ~meth:"POST"
        ~path:"/api/v1/auth/pats"
        ~headers:(("Content-Type", "application/json") :: headers)
        ~body:
          {|{"name":"a test","scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state"]},"expires_at_ms":null}|}
    in
    let issued = issue admin (changing ~csrf ()) in
    Alcotest.(check int) ("issued: " ^ issued.body) 200 issued.status;
    let pat_id, token =
      match member "pat_id" issued, member "token" issued with
      | Some (`String pat_id), Some (`String token) -> pat_id, token
      | _ -> Alcotest.failf "no PAT in %S" issued.body
    in
    let listed = send admin router ~meth:"GET" ~path:"/api/v1/auth/pats" in
    Alcotest.(check int) ("listed: " ^ listed.body) 200 listed.status;
    Alcotest.(check (pair bool bool))
      "the list holds the PAT and not its token"
      (true, false)
      (contains ~sub:pat_id listed.body, contains ~sub:token listed.body);
    check_owner_bound_read ~router ~browser:admin ~user_id:(user_of t admin)
      ~path:"/api/v1/auth/pats" ~rows_field:"pats";
    let bearer = [ "Authorization", "Bearer " ^ token ] in
    Alcotest.(check string)
      "the PAT acts as the Admin"
      "200 admin human by pat"
      (whoami router (fresh_browser ()) ~headers:bearer ());
    Alcotest.(check int)
      "a bearer alone issues no PAT"
      401
      (issue (fresh_browser ()) (bearer @ changing ())).status;
    let revoked =
      send admin router ~meth:"DELETE" ~path:("/api/v1/auth/pats/" ^ pat_id) ~headers:(changing ~csrf ())
    in
    Alcotest.(check int) ("revoked: " ^ revoked.body) 204 revoked.status;
    Alcotest.(check string)
      "the revoked PAT does not act"
      ("401 " ^ Masc.Auth_gate.reason_to_string (Masc.Auth_gate.Pat_refused Authz_pat.Ended))
      (whoami router (fresh_browser ()) ~headers:bearer ()))
;;

(* The lines that [run] leaves in the server log about credentials. *)
let auth_lines run =
  let before =
    match Log.Ring.recent ~limit:1 () with
    | (entry : Log.Ring.entry) :: _ -> entry.seq
    | [] -> -1
  in
  run ();
  Log.Ring.recent ~limit:50 ~module_filter:"Auth" ~since_seq:before ()
;;

(* A client that goes on with a token after its end, and one that calls a tool
   its token does not allow, are seen nowhere but in the server log. The line
   names the token by id and holds no secret of it. A visitor who is not signed
   in leaves no line. *)
let a_refused_credential_is_logged () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let csrf = csrf_of t admin in
    let pat_id, token = issue_pat router admin ~csrf {|["read_state"]|} in
    let leaves_one_line label ~path ~reason run =
      match auth_lines run with
      | [ (entry : Log.Ring.entry) ] ->
        let text name =
          match entry.details with
          | `Assoc fields ->
            (match List.assoc_opt name fields with
             | Some (`String text) -> Some text
             | Some _ | None -> None)
          | _ -> None
        in
        Alcotest.(check (list (option string)))
          (label ^ ": the line says where, why and with which token")
          [ Some path; Some (Masc.Auth_gate.reason_to_string reason); Some ("pat:" ^ pat_id) ]
          (List.map text [ "path"; "reason"; "credential_id" ]);
        (match split_once ~on:(pat_id ^ ".") token with
         | None -> Alcotest.failf "the token of %s is not its id and a secret" pat_id
         | Some ((_ : string), secret) ->
           Alcotest.(check bool)
             (label ^ ": the line does not hold the secret")
             false
             (contains ~sub:secret (entry.message ^ Yojson.Safe.to_string entry.details)))
      | lines -> Alcotest.failf "%s: %d lines for one refusal" label (List.length lines)
    in
    leaves_one_line
      "a tool the token does not allow"
      ~path:"masc_my_keepers"
      ~reason:Masc.Auth_gate.Pat_scope_lacks_own_keeper
      (fun () ->
        ignore (Test_server_login_http_mcp.tool_answer router token "masc_my_keepers" : string * string));
    let revoked =
      send admin router ~meth:"DELETE" ~path:("/api/v1/auth/pats/" ^ pat_id) ~headers:(changing ~csrf ())
    in
    Alcotest.(check int) ("revoked: " ^ revoked.body) 204 revoked.status;
    let ask headers () = ignore (whoami router (fresh_browser ()) ~headers () : string) in
    leaves_one_line
      "a token after its end"
      ~path:"/api/v1/auth/whoami"
      ~reason:(Masc.Auth_gate.Pat_refused Authz_pat.Ended)
      (ask [ "Authorization", "Bearer " ^ token ]);
    Alcotest.(check int)
      "a visitor with no credential leaves no line"
      0
      (List.length (auth_lines (ask []))))
;;

(* The routes of a person's sign-ins over HTTP: each path reaches its own
   function, behind the checks of a browser session. What they answer in every
   case is [test_login_session_routes]. *)
let a_person_ends_sign_ins_over_http () =
  with_installation (fun t ->
    let sessions = "/api/v1/auth/sessions" in
    let signed_in ?fields label =
      let browser = fresh_browser () in
      Alcotest.(check int) label 200 (sign_in ?fields t browser ~user_id:583231).status;
      browser
    in
    let here = signed_in ~fields:[ "invite", admin_token ] "the Admin joins" in
    let laptop = signed_in "the Admin signs in on a laptop" in
    let phone = signed_in "and on a phone" in
    let rows (reply : reply) list =
      Alcotest.(check int) (list ^ ": " ^ reply.body) 200 reply.status;
      Yojson.Safe.Util.(Yojson.Safe.from_string reply.body |> member list |> to_list)
    in
    let own_session browser =
      let open Yojson.Safe.Util in
      match
        List.filter
          (fun row -> member "current" row |> to_bool)
          (rows (send browser t.router ~meth:"GET" ~path:sessions) "sessions")
      with
      | [ row ] -> member "session_id" row |> to_string
      | current -> Alcotest.failf "%d current sessions" (List.length current)
    in
    let acts browser = (send browser t.router ~meth:"GET" ~path:"/auth/session").status = 200 in
    check_owner_bound_read
      ~router:t.router
      ~browser:here
      ~user_id:(user_of t here)
      ~path:sessions
      ~rows_field:"sessions";
    let csrf = csrf_of t here in
    let change ?(headers = changing ~csrf ()) ~meth path = send here t.router ~meth ~path ~headers in
    let of_the_laptop = sessions ^ "/" ^ own_session laptop in
    let end_all =
      Printf.sprintf "/api/v1/auth/members/%s/end-credentials" (User_id.to_string (user_of t here))
    in
    List.iter
      (fun (meth, path) ->
        Alcotest.(check int)
          (meth ^ " " ^ path ^ " with no CSRF token")
          403
          (change ~headers:(changing ()) ~meth path).status)
      [ "DELETE", of_the_laptop; "POST", sessions ^ "/end-others"; "POST", end_all ];
    Alcotest.(check int) "the laptop is ended" 204 (change ~meth:"DELETE" of_the_laptop).status;
    Alcotest.(check (list bool))
      "and nothing else is"
      [ true; false; true ]
      (List.map acts [ here; laptop; phone ]);
    let others = change ~meth:"POST" (sessions ^ "/end-others") in
    Alcotest.(check string) "the others are ended" {|{"ended":1}|} others.body;
    let everybodys = send here t.router ~meth:"GET" ~path:"/api/v1/auth/credentials" in
    Alcotest.(check int) "the one sign-in that is left" 1 (List.length (rows everybodys "sessions"));
    let all = change ~meth:"POST" end_all in
    Alcotest.(check int) ("the Admin's own are ended: " ^ all.body) 200 all.status;
    Alcotest.(check (list string)) "with the cookie" [] (List.map fst here.cookies))
;;

(* The status of the answer, and its code when it has one. *)
let told (reply : reply) =
  ( reply.status
  , match member "code" reply with
    | Some (`String code) -> code
    | Some _ | None -> "" )
;;

(* The removal of a key account over the route (RFC
   a-persons-api-key-is-their-own-provider-account 3.6): what a request needs
   to reach it, and what it is told. What a removal does to the files and the
   log is tested in test_server_key_account_purge. *)
let a_person_removes_a_key_account () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let csrf = csrf_of t admin in
    let user_id = user_of t admin in
    let linked = function
      | Ok () -> ()
      | Error error -> Alcotest.fail (Authz_provider_account.error_to_string error)
    in
    (* The record of a key account comes before its files, and an account
       whose files were never made is removed too. *)
    let on_key = "account-on-a-key" in
    linked
      (Authz_provider_account.link_key
         t.routes.R.zone
         ~user_id
         ~provider_account_id:(get_ok (Provider_account_id.of_string on_key))
         ~integration_id:(get_ok (Integration_id.of_string "claude_code")));
    let on_login = "account-on-a-login" in
    linked
      (Authz_provider_account.link
         t.routes.R.zone
         ~user_id
         ~provider_account_id:(get_ok (Provider_account_id.of_string on_login))
         ~integration_id:(get_ok (Integration_id.of_string "claude_code")));
    let pat = pat_with router admin ~csrf in
    let remove ?(browser = fresh_browser ()) headers id =
      send browser router ~meth:"DELETE" ~path:(Server_key_account.entry_prefix ^ id) ~headers
    in
    let by_token token id = told (remove [ "Authorization", "Bearer " ^ token ] id) in
    Alcotest.(check int) "a request with no credential" 401 (remove [] on_key).status;
    Alcotest.(check int)
      "the session without its token"
      403
      (remove ~browser:admin (changing ()) on_key).status;
    Alcotest.(check int)
      "a PAT that manages Keepers and no provider account"
      403
      (remove [ "Authorization", "Bearer " ^ pat {|["manage_own_keeper","read_state"]|} ] on_key).status;
    let owner = pat {|["manage_own_provider"]|} in
    Alcotest.(check (pair int string))
      "an account no record links"
      (404, "unknown_account")
      (by_token owner "account-of-nobody");
    Alcotest.(check (pair int string))
      "an account that holds a login"
      (400, "not_a_key_account")
      (by_token owner on_login);
    let removed = remove ~browser:admin (changing ~csrf ()) on_key in
    Alcotest.(check int) ("the session with its token: " ^ removed.body) 200 removed.status;
    Alcotest.(check (option string))
      "the answer names the account"
      (Some on_key)
      (match member "provider_account_id" removed with
       | Some (`String id) -> Some id
       | Some _ | None -> None);
    Alcotest.(check (pair int string))
      "the removed account, again"
      (404, "unknown_account")
      (by_token owner on_key))
;;

(* The registration of a key over the route (RFC
   a-persons-api-key-is-their-own-provider-account 3.3): what a request needs
   to reach it, what it is told, and that the removal route takes the account
   it made. What a registration leaves on the server is tested in
   test_server_key_account_registration. The key is made up. *)
let a_person_registers_a_key () =
  with_installation (fun t ->
    declare_providers t;
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let csrf = csrf_of t admin in
    let user_id = user_of t admin in
    let pat = pat_with router admin ~csrf in
    let key = "sk-test-a-key-over-the-route" in
    let register ?(browser = fresh_browser ()) ?(integration = "claude_code") headers =
      send
        browser
        router
        ~meth:"POST"
        ~path:Server_key_account.path
        ~headers:(("Content-Type", "application/json") :: headers)
        ~body:(Yojson.Safe.to_string (`Assoc [ "integration_id", `String integration; "key", `String key ]))
    in
    let accounts () =
      List.length (Authz_provider_account.owned (Authz_zone.snapshot t.routes.R.zone).Authz_zone.state user_id)
    in
    Alcotest.(check int) "a request with no credential" 401 (register []).status;
    Alcotest.(check int) "the session without its token" 403 (register ~browser:admin (changing ())).status;
    Alcotest.(check int)
      "a PAT that manages Keepers and no provider account"
      403
      (register [ "Authorization", "Bearer " ^ pat {|["manage_own_keeper","read_state"]|} ]).status;
    Alcotest.(check int) "the requests that were turned away recorded no account" 0 (accounts ());
    let refused = register ~browser:admin ~integration:"agy" (changing ~csrf ()) in
    Alcotest.(check (pair int string))
      "a provider whose key is not taken"
      (400, "integration_takes_no_key")
      (told refused);
    Alcotest.(check bool) "that answer holds nothing of the key" false (contains ~sub:key refused.body);
    let registered = register ~browser:admin (changing ~csrf ()) in
    Alcotest.(check int) ("the session with its token: " ^ registered.body) 200 registered.status;
    Alcotest.(check bool) "the answer holds nothing of the key" false (contains ~sub:key registered.body);
    let account =
      match member "provider_account_id" registered, member "kind" registered with
      | Some (`String id), Some (`String "key") -> id
      | (Some _ | None), (Some _ | None) -> Alcotest.failf "no key account in %S" registered.body
    in
    Alcotest.(check int) "the log holds the account" 1 (accounts ());
    (* The list of the accounts of the person (RFC 3.8): the kind, the
       integration the record names, and whether the key file gives a key. *)
    let listed () = provider_accounts_of t (user_of t admin) in
    Alcotest.(check (pair int string))
      "the list of the accounts, after the registration"
      ( 200
      , Printf.sprintf
          {|{"provider_accounts":[{"provider_account_id":"%s","kind":"key","key":"readable","integration_id":"claude_code"}],"runtimes":[]}|}
          account )
      (listed ());
    let by_token = register [ "Authorization", "Bearer " ^ pat {|["manage_own_provider"]|} ] in
    Alcotest.(check int) ("a PAT that manages provider accounts: " ^ by_token.body) 200 by_token.status;
    Alcotest.(check int) "the same key again is a second account" 2 (accounts ());
    (* The replacement of the key of the account goes through the same
       gate (the same RFC, 3.7). *)
    let replace ?(browser = fresh_browser ()) headers =
      send
        browser
        router
        ~meth:"PUT"
        ~path:(Server_key_account.entry_prefix ^ account)
        ~headers:(("Content-Type", "application/json") :: headers)
        ~body:(Yojson.Safe.to_string (`Assoc [ "key", `String "sk-test-another-key-over-the-route" ]))
    in
    Alcotest.(check int) "a replacement with no credential" 401 (replace []).status;
    Alcotest.(check int) "a replacement by the session without its token" 403 (replace ~browser:admin (changing ())).status;
    Alcotest.(check int)
      "a replacement by a PAT that manages Keepers and no provider account"
      403
      (replace [ "Authorization", "Bearer " ^ pat {|["manage_own_keeper","read_state"]|} ]).status;
    let replaced = replace ~browser:admin (changing ~csrf ()) in
    Alcotest.(check (pair int string))
      "the replacement of its key, by the session with its token"
      (200, Printf.sprintf {|{"provider_account_id":"%s","old_keys_removed":true}|} account)
      (replaced.status, replaced.body);
    Alcotest.(check int) "a replacement makes no account" 2 (accounts ());
    let removed =
      send admin router ~meth:"DELETE" ~path:(Server_key_account.entry_prefix ^ account) ~headers:(changing ~csrf ())
    in
    Alcotest.(check int) ("the removal of the account it made: " ^ removed.body) 200 removed.status;
    let status, after = listed () in
    Alcotest.(check int) "the list of the accounts, after the removal" 200 status;
    Alcotest.(check bool) "the removed account is not in it" false (contains ~sub:account after);
    Alcotest.(check bool) "and nothing of the key is" false (contains ~sub:key after))
;;

(* HTTP API-key providers (RFC 3.9): listed with connect=["key"] (no login),
   eligible HTTP keys register/list/rotate/remove cleanly without creating any
   CLI account home, while vertex-gemini and uncredentialed local HTTP servers
   stay excluded, and POST /auth/connect refuses HTTP providers. *)
let an_http_provider_key_over_the_routes () =
  with_installation (fun t ->
    let config_dir = Filename.concat (Common.masc_dir_from_base_path ~base_path:t.base) "config" in
    Fs_compat.mkdir_p config_dir;
    Out_channel.with_open_bin
      (Filename.concat config_dir Config_dir_resolver.runtime_toml_filename)
      (fun out ->
        output_string
          out
          {|[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "claude"

[providers.openrouter]
display-name = "OpenRouter"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"

[providers.openrouter.credentials]
type = "inline"
value = "sk-operator-http-secret-must-not-leak"

[providers.openrouter.headers]
x-operator-secret = "op-http-header-must-not-leak"

[providers.custom_http]
display-name = "Custom HTTP"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"

[providers.custom_http.credentials]
type = "env"
key = "MASC_TEST_UNUSED_HTTP_ENV_KEY"

[providers.local]
display-name = "Local server"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[providers.vertex]
display-name = "Vertex Gemini"
protocol = "vertex-gemini"
endpoint = "https://us-central1-aiplatform.googleapis.com/v1"

[runtime.services.custom_http.models.custom-tool-model]
max-context = 128000
tools-support = true

[runtime.services.custom_http.models.custom-notools]
max-context = 128000
tools-support = false
|});
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let csrf = csrf_of t admin in
    let module Offer = Masc.Person_integrations_view in
    let offered =
      match Offer.load ~base_path:t.base with
      | Ok offered -> offered
      | Error detail -> Alcotest.failf "the integrations could not be read: %s" detail
    in
    let find_integration id =
      List.find_opt (fun (row : Offer.integration) -> String.equal row.integration_id id) offered
    in
    Alcotest.(check bool) "local stays excluded from integrations" false (Option.is_some (find_integration "local"));
    Alcotest.(check bool) "vertex stays excluded from integrations" false (Option.is_some (find_integration "vertex"));
    (match find_integration "openrouter" with
     | Some row ->
       Alcotest.(check bool) "openrouter connects by key alone" true (row.connect = [ Offer.Key ]);
       Alcotest.(check bool)
         "openrouter offers a model of the catalog the file does not name"
         true
         (List.exists
            (fun (model : Offer.model) -> String.equal model.model "anthropic/claude-sonnet-5")
            row.models);
       Alcotest.(check bool) "openrouter calls allowed" true (row.calls = Offer.Allowed)
     | None -> Alcotest.fail "missing openrouter");
    (match find_integration "custom_http" with
     | Some row ->
       Alcotest.(check bool) "custom_http connects by key alone" true (row.connect = [ Offer.Key ]);
       Alcotest.(check bool)
         "custom_http offers only the model that calls tools"
         true
         (row.models
          = [ { Offer.model = "custom-tool-model"; efforts = Some []; thinking_switch = false } ])
     | None -> Alcotest.fail "missing custom_http");
    let connect_http =
      send
        admin
        router
        ~meth:"POST"
        ~path:Masc.Auth_preview.connect_path
        ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
        ~body:{|{"integration_id":"openrouter"}|}
    in
    Alcotest.(check int) "POST /auth/connect rejects HTTP provider" 400 connect_http.status;
    let vertex_refused =
      send
        admin
        router
        ~meth:"POST"
        ~path:Server_key_account.path
        ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
        ~body:{|{"integration_id":"vertex","key":"sk-person-vertex-denied"}|}
    in
    Alcotest.(check (pair int string))
      "POST /setup/accounts/key rejects vertex-gemini"
      (400, "integration_takes_no_key")
      (told vertex_refused);
    let key = "sk-person-http-key-first" in
    let registered =
      send
        admin
        router
        ~meth:"POST"
        ~path:Server_key_account.path
        ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
        ~body:(Yojson.Safe.to_string (`Assoc [ "integration_id", `String "openrouter"; "key", `String key ]))
    in
    Alcotest.(check int) ("openrouter key registered: " ^ registered.body) 200 registered.status;
    Alcotest.(check bool) "registration body leaks no person key" false (contains ~sub:key registered.body);
    Alcotest.(check bool)
      "registration body leaks no operator key"
      false
      (contains ~sub:"sk-operator-http-secret-must-not-leak" registered.body);
    let account =
      match member "provider_account_id" registered, member "kind" registered with
      | Some (`String id), Some (`String "key") -> id
      | _ -> Alcotest.failf "missing HTTP key account id in %S" registered.body
    in
    let user_id = user_of t admin in
    let namespace =
      match Authz_principal_state.find_membership (Authz_zone.snapshot t.routes.R.zone).Authz_zone.state.Authz_state.principals user_id with
      | Some m -> m.Authz_principal_state.account_home_namespace
      | None -> Alcotest.fail "missing membership for admin"
    in
    let runtime_root = Runtime_account_home_layout.person_runtime_root ~base_path:t.base ~namespace in
    Alcotest.(check bool) "no CLI clients folder created for HTTP key" false (Sys.file_exists (Filename.concat runtime_root "clients"));
    Alcotest.(check (pair int string))
      "provider-accounts lists HTTP key account as readable"
      ( 200
      , Printf.sprintf
          {|{"provider_accounts":[{"provider_account_id":"%s","kind":"key","key":"readable","integration_id":"openrouter"}],"runtimes":[]}|}
          account )
      (provider_accounts_of t user_id);
    let rotated = "sk-person-http-key-rotated" in
    let replaced =
      send
        admin
        router
        ~meth:"PUT"
        ~path:(Server_key_account.entry_prefix ^ account)
        ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
        ~body:(Yojson.Safe.to_string (`Assoc [ "key", `String rotated ]))
    in
    Alcotest.(check (pair int string))
      "openrouter key rotation succeeds"
      (200, Printf.sprintf {|{"provider_account_id":"%s","old_keys_removed":true}|} account)
      (replaced.status, replaced.body);
    Alcotest.(check bool) "rotation still creates no CLI clients folder" false (Sys.file_exists (Filename.concat runtime_root "clients"));
    let removed =
      send
        admin
        router
        ~meth:"DELETE"
        ~path:(Server_key_account.entry_prefix ^ account)
        ~headers:(changing ~csrf ())
    in
    Alcotest.(check int) ("openrouter key removed: " ^ removed.body) 200 removed.status;
    let _, after = provider_accounts_of t user_id in
    Alcotest.(check bool) "removed HTTP account gone from listing" false (contains ~sub:account after);
    Alcotest.(check bool) "removed HTTP account leaks no key" false (contains ~sub:rotated after))
;;

(* Bytes another writer added to the log: the next commit finds the end moved
   and stops the log. From then on no route decides on the state the zone
   holds. A person who signed in before gets a 503 where they read or change
   anything of theirs, the answer names no path of the server, and the browser
   keeps its cookie for when the files are read again. *)
let a_stopped_zone_answers_no_person () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    let back = sign_in t admin ~user_id:583231 ~fields:[ "invite", admin_token; "return_to", "/" ] in
    Alcotest.(check int) ("signed in: " ^ back.body) 200 back.status;
    Alcotest.(check string)
      "the Admin, while the zone can be trusted"
      "200 admin human by session"
      (whoami router admin ());
    let csrf = csrf_of t admin in
    let user_id = user_of t admin in
    Out_channel.with_open_gen
      [ Open_append; Open_binary ]
      0o600
      (Authz_log.path_of_base_path ~base_path:t.base)
      (fun channel -> Out_channel.output_string channel "{}\n");
    (match
       Authz_provider_account.link
         t.routes.R.zone
         ~user_id
         ~provider_account_id:(get_ok (Provider_account_id.of_string "account-1"))
         ~integration_id:(get_ok (Integration_id.of_string "claude_code"))
     with
     | Ok () -> Alcotest.fail "the zone wrote over a log another writer moved"
     | Error error ->
       (* The route of the subscription connection gives this text to the
          person (Server_setup_account_login). *)
       Alcotest.(check bool)
         "the failure of the link names no path of the server"
         false
         (contains ~sub:(Filename.dirname t.base) (Authz_provider_account.error_to_string error)));
    let root = Filename.dirname t.base in
    let unavailable label (reply : reply) =
      Alcotest.(check int) (label ^ ": " ^ reply.body) 503 reply.status;
      Alcotest.(check bool) (label ^ " names no path of the server") false (contains ~sub:root reply.body)
    in
    List.iter
      (fun path -> unavailable path (send admin router ~meth:"GET" ~path))
      [ "/api/v1/auth/whoami"
      ; "/auth/session"
      ; Masc.Auth_preview_keeper.keepers_path
      ];
    unavailable
      "who-am-I with no credential"
      (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/auth/whoami");
    unavailable
      "a Keeper"
      (send
         admin
         router
         ~meth:"POST"
         ~path:Masc.Auth_preview_keeper.keepers_path
         ~headers:(changing ~csrf () @ [ "Content-Type", "application/json" ])
         ~body:{|{"keeper_id":"keeper-1"}|});
    unavailable
      "the sign-out"
      (send admin router ~meth:"POST" ~path:"/auth/logout" ~headers:(changing ~csrf ()));
    Alcotest.(check (list string))
      "the browser keeps the session"
      [ Q.session_cookie ]
      (List.map fst admin.cookies);
    unavailable "a new sign-in" (sign_in t (fresh_browser ()) ~user_id:583231))
;;

(* The request whose commit finds the end of the log moved is the one that
   stops the log. Its answer is one fixed sentence too, and names no path of
   the server: the reason is in the log of the server. *)
let the_request_that_meets_a_moved_log_names_no_path () =
  let signed_in_admin t =
    let admin = fresh_browser () in
    let back = sign_in t admin ~user_id:583231 ~fields:[ "invite", admin_token; "return_to", "/" ] in
    Alcotest.(check int) ("signed in: " ^ back.body) 200 back.status;
    let csrf = csrf_of t admin in
    Out_channel.with_open_gen
      [ Open_append; Open_binary ]
      0o600
      (Authz_log.path_of_base_path ~base_path:t.base)
      (fun channel -> Out_channel.output_string channel "{}\n");
    admin, csrf
  in
  let not_recorded label t (reply : reply) =
    Alcotest.(check int) (label ^ ": " ^ reply.body) 503 reply.status;
    Alcotest.(check (option string))
      (label ^ ": what the person is told")
      (Some "The server could not finish recording this. Try again later.")
      (match member "error" reply with
       | Some (`String text) -> Some text
       | Some _ | None -> None);
    Alcotest.(check bool)
      (label ^ " names no path of the server")
      false
      (contains ~sub:(Filename.dirname t.base) reply.body)
  in
  with_installation (fun t ->
    let admin, csrf = signed_in_admin t in
    not_recorded
      "the sign-out"
      t
      (send admin t.router ~meth:"POST" ~path:"/auth/logout" ~headers:(changing ~csrf ())));
  with_installation (fun t ->
    let admin, csrf = signed_in_admin t in
    not_recorded
      "an allowlist registration"
      t
      (register t admin ~csrf {|{"provider":"github","user_id":7}|}))
;;

let member_lifecycle_over_http () =
  with_installation (fun t ->
    let admin = fresh_browser () in
    Alcotest.(check int)
      "first Admin signs in"
      200
      (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:101).status;
    let admin_csrf = csrf_of t admin in
    let admin_id = User_id.to_string (user_of t admin) in
    let (_ : string) =
      registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":202}|})
    in
    let a_member = fresh_browser () in
    Alcotest.(check int) "Member joins" 200 (sign_in t a_member ~user_id:202).status;
    let member_csrf = csrf_of t a_member in
    let member_id = User_id.to_string (user_of t a_member) in
    let invite_reply =
      send
        admin
        t.router
        ~meth:"POST"
        ~path:"/api/v1/auth/invites"
        ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
        ~body:{|{"role":"admin"}|}
    in
    Alcotest.(check int) ("issue second Admin invite: " ^ invite_reply.body) 200 invite_reply.status;
    let second_invite_token =
      match member "link" invite_reply with
      | Some (`String link) ->
        (match String.split_on_char '#' link with
         | [ _; token ] -> token
         | _ -> Alcotest.failf "unexpected invite link %S" link)
      | _ -> Alcotest.failf "no link in %S" invite_reply.body
    in
    let second_admin = fresh_browser () in
    Alcotest.(check int)
      "second Admin joins"
      200
      (sign_in ~fields:[ "invite", second_invite_token ] t second_admin ~user_id:303).status;
    let second_admin_id = User_id.to_string (user_of t second_admin) in
    (* Disable: non-admin 403, missing CSRF 403, valid 200, unknown action 404 *)
    Alcotest.(check int)
      "Member cannot disable via HTTP"
      403
      (send
         a_member
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/disable")
         ~headers:(changing ~csrf:member_csrf ()))
        .status;
    Alcotest.(check int)
      "Admin without CSRF cannot disable"
      403
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/disable")
         ~headers:(changing ()))
        .status;
    Alcotest.(check int)
      "unknown member POST action is 404"
      404
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/promote")
         ~headers:(changing ~csrf:admin_csrf ()))
        .status;
    let disabled =
      send
        admin
        t.router
        ~meth:"POST"
        ~path:("/api/v1/auth/members/" ^ member_id ^ "/disable")
        ~headers:(changing ~csrf:admin_csrf ())
    in
    Alcotest.(check int) ("disable via HTTP: " ^ disabled.body) 200 disabled.status;
    (* Enable *)
    let enabled =
      send
        admin
        t.router
        ~meth:"POST"
        ~path:("/api/v1/auth/members/" ^ member_id ^ "/enable")
        ~headers:(changing ~csrf:admin_csrf ())
    in
    Alcotest.(check int) ("enable via HTTP: " ^ enabled.body) 200 enabled.status;
    (* Revoke-admin: invalid cause 400, valid cause 200, last Admin 409 *)
    Alcotest.(check int)
      "invalid revoke-admin cause is 400"
      400
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ second_admin_id ^ "/revoke-admin")
         ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
         ~body:{|{"cause":"invalid"}|})
        .status;
    let revoked =
      send
        admin
        t.router
        ~meth:"POST"
        ~path:("/api/v1/auth/members/" ^ second_admin_id ^ "/revoke-admin")
        ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
        ~body:{|{"cause":"operational"}|}
    in
    Alcotest.(check int) ("revoke-admin via HTTP: " ^ revoked.body) 200 revoked.status;
    Alcotest.(check int)
      "revoking the last Admin is 409"
      409
      (send
         admin
         t.router
         ~meth:"POST"
         ~path:("/api/v1/auth/members/" ^ admin_id ^ "/revoke-admin")
         ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
         ~body:{|{"cause":"security_incident"}|})
        .status;
    (* Delete: nested subpath 404, last Admin 409, valid member 204 *)
    Alcotest.(check int)
      "DELETE with nested segment is 404"
      404
      (send
         admin
         t.router
         ~meth:"DELETE"
         ~path:("/api/v1/auth/members/" ^ member_id ^ "/extra")
         ~headers:(changing ~csrf:admin_csrf ()))
        .status;
    Alcotest.(check int)
      "DELETE last Admin is 409"
      409
      (send
         admin
         t.router
         ~meth:"DELETE"
         ~path:("/api/v1/auth/members/" ^ admin_id)
         ~headers:(changing ~csrf:admin_csrf ()))
        .status;
    let deleted =
      send
        admin
        t.router
        ~meth:"DELETE"
        ~path:("/api/v1/auth/members/" ^ member_id)
        ~headers:(changing ~csrf:admin_csrf ())
    in
    Alcotest.(check int) ("delete member via HTTP: " ^ deleted.body) 204 deleted.status)
;;

(* A GIF header the attachment store accepts; the marker keeps records apart. *)
let gif_marked marker = "GIF89a\001\000\001\000\000\000\000;" ^ marker

let board_query browser router query =
  let reply =
    send browser router ~meth:"GET"
      ~path:
        ("/graphql?query=" ^ Uri.pct_encode ~component:`Query_value ("{ " ^ query ^ " }"))
  in
  Alcotest.(check int) ("the Board answers: " ^ reply.body) 200 reply.status;
  Yojson.Safe.Util.(Yojson.Safe.from_string reply.body |> member "data")
;;

(* The post's body and its comments for a reader who may open it. *)
let board_post browser router post_id =
  let open Yojson.Safe.Util in
  let post =
    board_query browser router
      (Printf.sprintf
         {|boardPost(id: %S) { __typename ... on BoardPostFound { post { body } comments { content } } }|}
         post_id)
    |> member "boardPost"
  in
  match post |> member "__typename" |> to_string with
  | "BoardPostFound" ->
    Some
      ( post |> member "post" |> member "body" |> to_string
      , post |> member "comments" |> to_list
        |> List.map (fun comment -> comment |> member "content" |> to_string) )
  | "BoardPostNotFound" -> None
  | other -> Alcotest.failf "the Board answered %s" other
;;

let board_post_shown = Alcotest.(option (pair string (list string)))

(* A member of the account server reads what the workspace shares. A Direct
   post and a Keeper's transient frame open only to their readers, and these
   routes write nothing. *)
let a_member_reads_what_the_workspace_shares () =
  with_installation (fun t ->
    let previous_fs = Fs_compat.get_fs_opt () in
    Fun.protect
      ~finally:(fun () ->
        match previous_fs with
        | Some fs -> Fs_compat.set_fs fs
        | None -> Fs_compat.clear_fs ())
    @@ fun () ->
    Fs_compat.set_fs (Eio.Stdenv.fs t.env);
    Masc_test_deps.with_workspace t.base
    @@ fun () ->
    Eio.Switch.run (fun sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      let config = Masc.Mcp_server.workspace_config state in
      ignore (Masc.Workspace.init config ~agent_name:None);
      let every_name_declared =
        Masc.Recipient_lookup.make (fun candidate ->
          Ok
            (Result.to_option
               (Masc.Board.Agent_id.parse
                  (Masc.Recipient_lookup.Candidate.to_string candidate))))
      in
      Result.get_ok
        (Masc.Board_dispatch.init_jsonl
           ~base_path:(Env_config_core.base_path ())
           ~recipient_lookup:every_name_declared
           ());
      let operator = Masc_board_handlers.Board_access.Operator in
      let create_post ?visibility ?hearth ~title content =
        match
          Masc.Board_dispatch.create_post
            ~author:"author-a"
            ~title
            ~content
            ?visibility
            ?hearth
            ~post_kind:Masc.Board.Human_post
            ()
        with
        | Ok post -> Masc.Board.Post_id.to_string post.Masc.Board.id
        | Error failure ->
          Alcotest.fail (Masc.Board.Post_publication_failure.to_string failure)
      in
      let post_id = create_post ~hearth:"kitchen" ~title:"Shared post" "shared board body" in
      (match
         Masc.Board_dispatch.add_comment
           ~reader:operator
           ~post_id
           ~author:"author-b"
           ~content:"first shared comment"
           ()
       with
       | Ok (_ : Masc.Board.comment) -> ()
       | Error error -> Alcotest.fail (Masc.Board.show_board_error error));
      (* A hearth of its own, so that hearths read by the wrong reader name it. *)
      let direct_id =
        create_post
          ~visibility:Masc.Board.Direct
          ~hearth:"private-hearth"
          ~title:"Direct post"
          "@someone-else a private note"
      in
      (match
         Masc.Board_dispatch.vote
           ~reader:operator
           ~voter:"author-b"
           ~post_id
           ~direction:Masc.Board.Up
       with
       | Ok (_ : int) -> ()
       | Error error -> Alcotest.fail (Masc.Board.show_board_error error));
      (match
         Masc.Board_dispatch.create_sub_board
           ~reader:operator
           ~slug:"announcements"
           ~name:"Announcements"
           ~description:"shared news"
           ~owner:"author-a"
           ()
       with
       | Ok (_ : Masc.Board.sub_board) -> ()
       | Error error -> Alcotest.fail (Masc.Board.show_board_error error));
      let artifact_id =
        let request =
          Masc.Published_artifact.request_of_json
            (`Assoc
               [ "title", `String "Shared doc"
               ; "summary", `String "published for the workspace"
               ; "format", `String "markdown"
               ; "content", `String "# Shared doc body"
               ])
          |> Result.get_ok
        in
        match
          Masc.Published_artifact_store.publish ~base_path:t.base ~author:"author-a" request
        with
        | Ok (artifact, _) -> artifact.Masc.Published_artifact.id
        | Error error ->
          Alcotest.fail (Masc.Published_artifact_store.error_message error)
      in
      let corrupt_id = "artifact-" ^ String.make 32 'c' in
      Fs_compat.save_file
        (Filename.concat
           (Filename.concat
              (Common.masc_dir_from_base_path ~base_path:t.base)
              "published_artifacts")
           (corrupt_id ^ ".json"))
        "{corrupt";
      let attachments = Attachment_store.create ~base_path:t.base in
      let put ~retention bytes =
        match
          Attachment_store.put
            ~origin:Attachment_store.User_upload
            ~created_by:"author-a"
            ~retention
            attachments
            ~bytes
        with
        | Ok meta -> meta.Attachment_store.id
        | Error error -> Alcotest.fail (Attachment_store.put_error_to_string error)
      in
      let durable = put ~retention:Attachment_store.Durable (gif_marked "durable") in
      let others_frame =
        put
          ~retention:(Attachment_store.Ephemeral { keeper = "kp-someone-else" })
          (gif_marked "others")
      in
      with_unified_router ~t ~sw ~state (fun router ->
      let admin = fresh_browser () in
      Alcotest.(check int)
        "Admin signs in"
        200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:601).status;
      let admin_csrf = csrf_of t admin in
      let (_ : string) =
        registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":602}|})
      in
      let worker = fresh_browser () in
      Alcotest.(check int) "Worker joins" 200 (sign_in t worker ~user_id:602).status;
      let worker_csrf = csrf_of t worker in
      let made =
        send
          worker
          router
          ~meth:"POST"
          ~path:Masc.Auth_preview_keeper.keepers_path
          ~headers:(("Content-Type", "application/json") :: changing ~csrf:worker_csrf ())
          ~body:{|{"keeper_id":"keeper-1"}|}
      in
      Alcotest.(check int) ("the member makes a Keeper: " ^ made.body) 200 made.status;
      let engine_name =
        match Authz_zone.read t.routes.R.zone with
        | Error (_ : Authz_zone.uncertain) -> Alcotest.fail "the zone is unreadable"
        | Ok trusted ->
          let authz = (trusted :> Authz_zone.snapshot).Authz_zone.state in
          (match
             Authz_keeper_state.owned_by authz.Authz_state.keepers (user_of t worker)
           with
           | [ (_, (keeper : Authz_keeper_state.keeper)) ] ->
             Engine_name.to_string keeper.engine_name
           | keepers -> Alcotest.failf "%d Keepers of the member" (List.length keepers))
      in
      let own_frame =
        put
          ~retention:(Attachment_store.Ephemeral { keeper = engine_name })
          (gif_marked "own")
      in
      (* The lookup here declares every name. A post to the member's Keeper
         asks the server's own lookup in
         [a_member_keeper_receives_a_direct_post]. *)
      let for_the_member =
        create_post
          ~visibility:Masc.Board.Direct
          ~title:"For the member"
          ("@" ^ User_id.to_string (user_of t worker) ^ " a note for you")
      in
      let get browser path = send browser router ~meth:"GET" ~path in
      let status_of browser path = (get browser path).status in
      let read label path =
        let reply = get worker path in
        Alcotest.(check int) (label ^ ": " ^ reply.body) 200 reply.status;
        reply.body
      in
      let has label sub body =
        Alcotest.(check bool) (label ^ ": " ^ body) true (contains ~sub body)
      in
      let shows label browser id expected =
        Alcotest.check board_post_shown label expected (board_post browser router id)
      in
      shows "a post with its comments" worker post_id
        (Some ("shared board body", [ "first shared comment" ]));
      shows "a Direct post addressed to someone else is not the member's" worker direct_id None;
      shows "nor the Admin's" admin direct_id None;
      shows "a Direct post addressed to the member" worker for_the_member
        (Some ("@" ^ User_id.to_string (user_of t worker) ^ " a note for you", []));
      shows "closed to the Admin" admin for_the_member None;
      let named field json =
        Yojson.Safe.Util.(
          json |> to_list |> List.map (fun row -> row |> member field |> to_string))
      in
      List.iter
        (fun (label, browser) ->
          Alcotest.(check (list string))
            (label ^ " sees the shared hearth and no Direct post's")
            [ "kitchen" ]
            (board_query browser router "boardHearths { name }"
             |> Yojson.Safe.Util.member "boardHearths" |> named "name"))
        [ "the member", worker; "the Admin", admin ];
      Alcotest.(check (list string))
        "the sub-boards"
        [ "announcements" ]
        (board_query worker router
           "boardSubBoards { ... on BoardSubBoardsReady { subBoards { slug } } }"
         |> Yojson.Safe.Util.member "boardSubBoards"
         |> Yojson.Safe.Util.member "subBoards" |> named "slug");
      let catalog browser =
        let listing =
          board_query browser router
            "publishedArtifacts { ... on PublishedArtifactsListing { publishedArtifacts { artifactId } \
             diagnostics { file error } } }"
          |> Yojson.Safe.Util.member "publishedArtifacts"
        in
        ( Yojson.Safe.Util.member "publishedArtifacts" listing |> named "artifactId"
        , Yojson.Safe.Util.member "diagnostics" listing )
      in
      let ids, diagnostics = catalog worker in
      Alcotest.(check (list string)) "a member lists the artifact" [ artifact_id ] ids;
      Alcotest.(check string)
        "a member is told that a file failed, not which or why"
        {|[{"file":"withheld","error":"artifact store unavailable"}]|}
        (Yojson.Safe.to_string diagnostics);
      let _, diagnostics = catalog admin in
      has "the Admin is told which one failed" corrupt_id (Yojson.Safe.to_string diagnostics);
      Alcotest.(check bool)
        "and why"
        false
        (contains ~sub:"artifact store unavailable" (Yojson.Safe.to_string diagnostics));
      has
        "the artifact source"
        "# Shared doc body"
        (read "one artifact" ("/api/v1/published-artifacts/" ^ artifact_id));
      let corrupt = get worker ("/api/v1/published-artifacts/" ^ corrupt_id) in
      Alcotest.(check int) ("an unreadable artifact: " ^ corrupt.body) 503 corrupt.status;
      has "with no host detail" "artifact store unavailable" corrupt.body;
      let diagnosed = get admin ("/api/v1/published-artifacts/" ^ corrupt_id) in
      Alcotest.(check int) "the Admin also receives the storage failure" 503 diagnosed.status;
      let expected =
        match Masc.Published_artifact_store.read ~base_path:t.base ~id:corrupt_id ~revision:None with
        | Error (Masc.Published_artifact_store.Unavailable detail) -> detail
        | Error _ | Ok _ -> Alcotest.fail "expected the retained artifact storage diagnostic"
      in
      Alcotest.(check string) "the authorized Admin receives the store diagnostic"
        expected (Yojson.Safe.from_string diagnosed.body |> Yojson.Safe.Util.member "error"
                  |> Yojson.Safe.Util.to_string);
      let attachment_path id = Attachment_store.url_prefix ^ id in
      Alcotest.(check string)
        "a durable attachment's bytes"
        (gif_marked "durable")
        (read "a durable attachment" (attachment_path durable));
      let (_ : string) = read "its metadata" (attachment_path durable ^ "/meta") in
      let own = get worker (attachment_path own_frame) in
      Alcotest.(check int) ("the member's own Keeper frame: " ^ own.body) 200 own.status;
      Alcotest.(check bool)
        "a browser asks again for another session"
        true
        (List.mem "Cookie" (all "vary" own));
      Alcotest.(check int)
        "another Keeper's frame"
        403
        (status_of worker (attachment_path others_frame));
      (* A chat message keeps the files it names, which opens them to everyone. *)
      let hand_on_others_frame ~keeper =
        (send
           worker
           router
           ~meth:"POST"
           ~path:"/api/v1/keepers/chat/stream"
           ~headers:(("Content-Type", "application/json") :: changing ~csrf:worker_csrf ())
           ~body:
             (Yojson.Safe.to_string
                (`Assoc
                   [ "request_id", `String "req-others-frame"
                   ; "name", `String keeper
                   ; "message", `String "look"
                   ; ( "user_blocks"
                     , `List
                         [ `Assoc
                             [ "type", `String "attachment"
                             ; "attachment_id", `String others_frame
                             ]
                         ] )
                   ])))
          .status
      in
      let others_frame_retention () =
        match Attachment_store.get_meta attachments ~id:others_frame with
        | Ok (Some meta) -> Attachment_store.retention_to_wire_string meta.retention
        | Ok None -> Alcotest.fail "the frame is gone"
        | Error error -> Alcotest.fail (Attachment_store.get_error_to_string error)
      in
      List.iter
        (fun (label, keeper, status) ->
          Alcotest.(check int) label status (hand_on_others_frame ~keeper);
          Alcotest.(check string)
            (label ^ ": the frame stays temporary")
            "ephemeral"
            (others_frame_retention ()))
        [ "a chat message to a Keeper the member may not use", "kp-someone-else", 403
        ; "a chat message to the member's own Keeper", engine_name, 400
        ];
      List.iter
        (fun path ->
          Alcotest.(check int)
            ("the Admin does not read " ^ path)
            403
            (status_of admin path))
        [ attachment_path own_frame; attachment_path own_frame ^ "/meta" ];
      Alcotest.(check int)
        "an attachment nobody uploaded"
        404
        (status_of worker (attachment_path (Attachment_store.id_prefix ^ String.make 64 '0')));
      let service_token =
        match
          Authz_service_credential.issue
            t.routes.R.zone
            ~service_id:(get_ok (Service_id.of_string "svc-shared-reader"))
            ~draw:(fun () -> "cred-svc-shared-1")
        with
        | Ok token -> Authz_credential_token.Service_credential.to_string token
        | Error error -> Alcotest.fail (Authz_write.error_to_string error)
      in
      List.iter
        (fun path ->
          let bearer token =
            (send
               (fresh_browser ())
               router
               ~meth:"GET"
               ~path
               ~headers:[ "Authorization", "Bearer " ^ token ])
              .status
          in
          Alcotest.(check int)
            ("anonymous GET " ^ path)
            401
            (status_of (fresh_browser ()) path);
          Alcotest.(check int) ("an unknown bearer GET " ^ path) 401 (bearer "not-a-token");
          Alcotest.(check int) ("a service credential GET " ^ path) 403 (bearer service_token))
        [ "/api/v1/published-artifacts/" ^ artifact_id
        ; attachment_path durable
        ; attachment_path own_frame
        ; attachment_path own_frame ^ "/meta"
        ];
      (* On the unified table, write routes require valid CSRF and appropriate role:
         Admin without CSRF gets 403; Worker on Admin-only publish gets 403. *)
      Alcotest.(check int)
        "POST /api/v1/published-artifacts without CSRF is 403"
        403
        (send admin router ~meth:"POST" ~path:"/api/v1/published-artifacts"
           ~headers:(("Content-Type", "application/json") :: changing ()) ~body:{|{}|})
          .status;
      Alcotest.(check int)
        "Worker POST /api/v1/published-artifacts is 403"
        403
        (send worker router ~meth:"POST" ~path:"/api/v1/published-artifacts"
           ~headers:(("Content-Type", "application/json") :: changing ~csrf:worker_csrf ()) ~body:{|{}|})
          .status;
      Alcotest.(check int)
        "POST /api/v1/board/reactions without CSRF is 403"
        403
        (send worker router ~meth:"POST" ~path:"/api/v1/board/reactions"
           ~headers:(("Content-Type", "application/json") :: changing ()) ~body:{|{}|})
          .status)))
;;

(* A Direct post names a member's Keeper, and the member reads it (issue
   #55858). The Board asks the server's own lookup: the engine does not run a
   person's Keeper, so the lookup finds its engine name in the authorization
   log. The engine name is also a Board author. *)
let a_member_keeper_receives_a_direct_post () =
  with_installation (fun t ->
    let previous_fs = Fs_compat.get_fs_opt () in
    Fun.protect
      ~finally:(fun () ->
        match previous_fs with
        | Some fs -> Fs_compat.set_fs fs
        | None -> Fs_compat.clear_fs ())
    @@ fun () ->
    Fs_compat.set_fs (Eio.Stdenv.fs t.env);
    Masc_test_deps.with_workspace t.base
    @@ fun () ->
    Eio.Switch.run (fun sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      let config = Masc.Mcp_server.workspace_config state in
      ignore (Masc.Workspace.init config ~agent_name:None);
      Result.get_ok
        (Masc.Board_dispatch.init_jsonl
           ~base_path:(Env_config_core.base_path ())
           ~recipient_lookup:(Masc.Keeper_board_recipient_lookup.make ~config)
           ());
      let create_post ~author ~visibility ~title content =
        Masc.Board_dispatch.create_post
          ~author
          ~title
          ~content
          ~visibility
          ~post_kind:Masc.Board.Human_post
          ()
        |> Result.map (fun (post : Masc.Board.post) -> Masc.Board.Post_id.to_string post.id)
      in
      let posted label = function
        | Ok post_id -> post_id
        | Error failure ->
          Alcotest.failf "%s: %s" label (Masc.Board.Post_publication_failure.to_string failure)
      in
      with_unified_router ~t ~sw ~state (fun router ->
        let admin = fresh_browser () in
        Alcotest.(check int)
          "Admin signs in"
          200
          (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:621).status;
        let admin_csrf = csrf_of t admin in
        let (_ : string) =
          registration_of
            (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":622}|})
        in
        let worker = fresh_browser () in
        Alcotest.(check int) "Worker joins" 200 (sign_in t worker ~user_id:622).status;
        let made =
          send
            worker
            router
            ~meth:"POST"
            ~path:Masc.Auth_preview_keeper.keepers_path
            ~headers:
              (("Content-Type", "application/json") :: changing ~csrf:(csrf_of t worker) ())
            ~body:{|{"keeper_id":"keeper-1"}|}
        in
        Alcotest.(check int) ("the member makes a Keeper: " ^ made.body) 200 made.status;
        let engine_name =
          match Authz_zone.read t.routes.R.zone with
          | Error (_ : Authz_zone.uncertain) -> Alcotest.fail "the zone is unreadable"
          | Ok trusted ->
            let authz = (trusted :> Authz_zone.snapshot).Authz_zone.state in
            (match Authz_keeper_state.owned_by authz.Authz_state.keepers (user_of t worker) with
             | [ (_, (keeper : Authz_keeper_state.keeper)) ] ->
               Engine_name.to_string keeper.engine_name
             | keepers -> Alcotest.failf "%d Keepers of the member" (List.length keepers))
        in
        let for_the_keeper =
          posted
            "a Direct post to the member's Keeper"
            (create_post
               ~author:"author-a"
               ~visibility:Masc.Board.Direct
               ~title:"For the member's Keeper"
               ("@" ^ engine_name ^ " a note for your Keeper"))
        in
        let by_the_keeper =
          posted
            "a post the Keeper writes"
            (create_post
               ~author:engine_name
               ~visibility:Masc.Board.Public
               ~title:"From the member's Keeper"
               "a note from your Keeper")
        in
        Alcotest.(check bool)
          "a Keeper name the log does not hold is no recipient"
          true
          (Result.is_error
             (create_post
                ~author:"author-a"
                ~visibility:Masc.Board.Direct
                ~title:"For nobody"
                ("@kp-" ^ String.make 32 '0' ^ " a note for nobody")));
        let shows label browser id expected =
          Alcotest.check board_post_shown label expected (board_post browser router id)
        in
        shows "the member reads the post to their Keeper" worker for_the_keeper
          (Some ("@" ^ engine_name ^ " a note for your Keeper", []));
        shows "the Admin does not" admin for_the_keeper None;
        shows "the member reads what the Keeper wrote" worker by_the_keeper
          (Some ("a note from your Keeper", [])))))
;;

let local_operator_session_is_told_apart_and_issues_an_mcp_pat () =
  let check_oauth_admin_refused () =
    with_installation (fun t ->
      let admin = fresh_browser () in
      Alcotest.(check int)
        "OAuth Admin signs in"
        200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:901).status;
      let trusted_snap =
        match Z.read t.routes.R.zone with
        | Ok trusted -> (trusted :> Z.snapshot).Z.state
        | Error err -> Alcotest.fail (Z.uncertain_to_string err)
      in
      let oauth_caller =
        { Masc.Auth_gate.principal = Principal.Human (user_of t admin)
        ; binding = Masc.Auth_gate.Session (get_ok (Session_id.of_string "oauth-admin-sess"))
        ; pat_binding = Pat_binding.Not_pat
        ; role = Masc_domain.Admin
        ; narrowing = Auth.Unnarrowed
        }
      in
      Alcotest.(check bool)
        "GitHub OAuth Admin is not the local operator session"
        false
        (Server_auth_context.is_local_operator_session ~state:trusted_snap oauth_caller))
  in
  let check_local_operator_allowed () =
    Eio_main.run (fun env ->
      let root = Filename.temp_dir "server-login-local-op-" "" in
      let previous = Sys.getenv_opt config_home in
      Fun.protect
        ~finally:(fun () ->
          (match previous with
           | Some value -> Unix.putenv config_home value
           | None -> Unix.unsetenv config_home);
          Fs_compat.remove_tree root)
        (fun () ->
          Unix.putenv config_home (Filename.concat root "xdg");
          let base = Filename.concat root "base" in
          Unix.mkdir base 0o700;
          let config = Filename.concat root "config" in
          let now_ms () = start_ms in
          let booted =
            match
              Authz_activation.auto_bootstrap
                ~base_path:base
                ~config_dir:(Some config)
                ~external_store:None
                ~operator_keepers:[]
                ~now_ms
            with
            | Ok booted -> booted
            | Error err -> Alcotest.fail (Authz_activation.auto_bootstrap_error_to_string err)
          in
          let zone =
            match
              Z.open_at_start ~changes:None
                ~now_ms
                ~log_path:(Authz_log.path_of_base_path ~base_path:base)
                ~store_path:booted.Authz_activation.external_store
            with
            | Ok zone -> zone
            | Error err -> Alcotest.fail (Z.open_error_to_string err)
          in
          let local_cookie =
            match Authz_local_operator.read_session ~base_path:base with
            | Ok cookie -> cookie
            | Error err -> Alcotest.fail (Authz_local_operator.session_read_error_to_string err)
          in
          let trusted =
            match Z.read zone with
            | Ok trusted -> trusted
            | Error err -> Alcotest.fail (Z.uncertain_to_string err)
          in
          let authz_state = (trusted :> Z.snapshot).Z.state in
          let local_sid =
            match Authz_browser_session.authenticate trusted ~now_ms:start_ms local_cookie with
            | Ok { Authz_browser_session.session_id; user_id = _; expires_at_ms = _ } -> session_id
            | Error err -> Alcotest.fail (Authz_browser_session.refusal_to_string err)
          in
          let local_session_caller =
            { Masc.Auth_gate.principal = Principal.Human booted.Authz_activation.user_id
            ; binding = Masc.Auth_gate.Session local_sid
            ; pat_binding = Pat_binding.Not_pat
            ; role = Masc_domain.Admin
            ; narrowing = Auth.Unnarrowed
            }
          in
          let local_pat_caller =
            { Masc.Auth_gate.principal = Principal.Human booted.Authz_activation.user_id
            ; binding = Masc.Auth_gate.Pat (get_ok (Pat_id.of_string "local-op-pat-1"))
            ; pat_binding =
                Pat_binding.Pat
                  { Pat_scope.scope = Authz_local_operator.mcp_pat_scope; expires_at = None }
            ; role = Masc_domain.Admin
            ; narrowing = Auth.Unnarrowed
            }
          in
          Alcotest.(check bool)
            "Local_operator Admin browser session satisfies is_local_operator_session"
            true
            (Server_auth_context.is_local_operator_session ~state:authz_state local_session_caller);
          Alcotest.(check bool)
            "Local_operator PAT never satisfies is_local_operator_session"
            false
            (Server_auth_context.is_local_operator_session ~state:authz_state local_pat_caller);
          let pending_intent : Authz_external_store.intent =
            { previous_record_hash = Authz_record.Hash.genesis
            ; intended_next_record_digest =
                (match Authz_record.Hash.of_hex (String.make 64 'b') with
                 | Some h -> h
                 | None -> Alcotest.fail "invalid hex hash")
            ; change =
                Authz_external_store.Change.Authz
                  { event = Authz_external_store.Change.Revoke
                  ; subject =
                      Authz_records.Subject.Principal
                        (Principal.Human booted.Authz_activation.user_id)
                  }
            }
          in
          let pending_state =
            match Authz_state.held_of_intent pending_intent with
            | Some held -> Authz_state.hold_revocations authz_state [ held ]
            | None -> Alcotest.fail "Revoke intent must produce a held revocation"
          in
          Alcotest.(check bool)
            "Local_operator Admin session with pending revocation is refused"
            false
            (Server_auth_context.is_local_operator_session ~state:pending_state local_session_caller);
          let routes =
            { R.zone
            ; transactions = Oidc_login_transaction.create ()
            ; google = None
            ; github = None
            ; get = (fun ~url:_ ~headers:_ -> answer "")
            ; post = (fun ~url:_ ~headers:_ ~body:_ -> answer "")
            ; now = (fun () -> start_instant)
            ; draw
            }
          in
          with_unbound_board @@ fun () ->
          Eio.Switch.run (fun sw ->
            let t =
              { router = Http.Router.create ()
              ; routes
              ; github = { grants = Hashtbl.create 1; tokens = Hashtbl.create 1; issued = ref 0 }
              ; base
              ; env
              ; sw
              }
            in
            let clock = Eio.Stdenv.clock env in
            let mono_clock = Eio.Stdenv.mono_clock env in
            let net = Eio.Stdenv.net env in
            Eio_context.with_test_env ~net ~clock ~mono_clock ~sw (fun () ->
              let state =
                Masc.Mcp_server_eio.create_state_eio
                  ~sw
                  ~proc_mgr:(Eio.Stdenv.process_mgr env)
                  ~fs:(Eio.Stdenv.fs env)
                  ~clock
                  ~mono_clock
                  ~net
                  ~base_path:base
              in
              ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config state) ~agent_name:None);
              with_unified_router ~t ~sw ~state (fun router ->
                let local_browser =
                  { cookies = [ Q.session_cookie, Authz_browser_session.Cookie.to_value local_cookie ] }
                in
                let local_csrf = Authz_browser_session.csrf_token local_cookie in
                let pat_name = Authz_local_operator.mcp_pat_name Authz_local_operator.Env in
                let pat_reply =
                  send
                    local_browser
                    router
                    ~meth:"POST"
                    ~path:Login_pat_routes.path
                    ~headers:(("Content-Type", "application/json") :: changing ~csrf:local_csrf ())
                    ~body:(Authz_local_operator.mcp_pat_issue_body ~name:pat_name ~expires_at_ms:None)
                in
                Alcotest.(check int)
                  ("Local_operator session issues MCP PAT via HTTP: " ^ pat_reply.body)
                  200
                  pat_reply.status;
                (match member "token" pat_reply with
                 | Some (`String raw_tok) ->
                   (match Authz_credential_token.read raw_tok with
                    | Authz_credential_token.Pat_token (_ : Authz_credential_token.Pat.t) -> ()
                    | _ -> Alcotest.failf "expected mpat_ token, got %S" raw_tok)
                 | _ -> Alcotest.failf "PAT response omitted token: %s" pat_reply.body);
                let expected_pat_id =
                  match member "pat_id" pat_reply with
                  | Some (`String id) -> id
                  | _ -> Alcotest.failf "PAT response omitted pat_id: %s" pat_reply.body
                in
                let listed = send local_browser router ~meth:"GET" ~path:Login_pat_routes.path in
                Alcotest.(check int) ("listed MCP PAT: " ^ listed.body) 200 listed.status;
                let pat_rows =
                  Yojson.Safe.from_string listed.body
                  |> Yojson.Safe.Util.member "pats"
                  |> Yojson.Safe.Util.to_list
                in
                match
                  List.find_opt
                    (fun row ->
                      String.equal
                        (Yojson.Safe.Util.member "pat_id" row |> Yojson.Safe.Util.to_string)
                        expected_pat_id)
                    pat_rows
                with
                | Some row ->
                  Alcotest.(check (option string))
                    "issued MCP PAT carries its mcp-config name"
                    (Some (Authz_name.to_string pat_name))
                    (Yojson.Safe.Util.member "name" row |> Yojson.Safe.Util.to_string_option)
                | None ->
                  Alcotest.failf "issued MCP PAT %s not in list: %s" expected_pat_id listed.body)))))
  in
  check_oauth_admin_refused ();
  check_local_operator_allowed ()
;;

let suites =
  [ ( "keys and members"
    , [ Alcotest.test_case "a PAT acts until it is revoked" `Quick a_pat_acts_until_it_is_revoked
      ; Alcotest.test_case "a refused credential is logged" `Quick a_refused_credential_is_logged
      ; Alcotest.test_case "a person ends sign-ins" `Quick a_person_ends_sign_ins_over_http
      ; Alcotest.test_case "a person removes a key account" `Quick a_person_removes_a_key_account
      ; Alcotest.test_case "a person registers a key" `Quick a_person_registers_a_key
      ; Alcotest.test_case "an HTTP provider key over the routes" `Quick an_http_provider_key_over_the_routes
      ; Alcotest.test_case "a stopped zone" `Quick a_stopped_zone_answers_no_person
      ; Alcotest.test_case
            "the request that meets a moved log"
            `Quick
            the_request_that_meets_a_moved_log_names_no_path
      ; Alcotest.test_case "member lifecycle over HTTP" `Quick member_lifecycle_over_http
      ; Alcotest.test_case
            "a member reads what the workspace shares"
            `Quick
            a_member_reads_what_the_workspace_shares
      ; Alcotest.test_case
            "a member's Keeper receives a Direct post"
            `Quick
            a_member_keeper_receives_a_direct_post
      ; Alcotest.test_case
            "the local operator's session is told apart and issues an MCP PAT"
            `Quick
            local_operator_session_is_told_apart_and_issues_an_mcp_pat
      ] )
  ]
