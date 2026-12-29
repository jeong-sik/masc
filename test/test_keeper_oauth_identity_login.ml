open Test_keeper_oauth_identity_fixture

let exchange_body ?client_secret provider =
  let pending = begin_for provider in
  let post, seen =
    recording_post
      (Ok
         ( 200,
           {|{"access_token":"at-1","refresh_token":"rt-1","expires_in":3600}|}
         ))
  in
  let _ =
    Keeper_oauth_flow.complete ~post ?client_secret
      ~discovered:(discovered_atlassian ()) ~client_id:"client-abc" ~pending
      ~code:"the-code" ~state:pending.Keeper_oauth_flow.state ~now:0.0 ()
  in
  match !seen with
  | Some (_, _, body) -> body
  | None -> Alcotest.fail "the exchange was never sent"

let test_a_secret_rides_along_on_the_redemption () =
  let provider = load_or_fail atlassian_toml in
  let body = exchange_body ~client_secret:"s3cret" provider in
  Alcotest.(check Alcotest.bool)
    "client_secret is in the form body" true
    (List.mem_assoc "client_secret" (query_of ("?" ^ body)));
  check str "and it is the one given" "s3cret"
    (param (query_of ("?" ^ body)) "client_secret")

let test_no_secret_means_no_parameter () =
  (* Not an empty one: a server that issued no secret refuses a redemption
     that carries client_secret= with nothing after it. *)
  let provider = load_or_fail atlassian_toml in
  let body = exchange_body provider in
  Alcotest.(check Alcotest.bool)
    "no client_secret at all" false
    (List.mem_assoc "client_secret" (query_of ("?" ^ body)))

(* ── registering this installation as a client ───────────────────────── *)

(* A public registration can still return a secret. *)
let registration_answer =
  {|{"client_id":"registered-client-id","client_id_issued_at":1787720214,
     "client_name":"masc","client_secret":"PLACEHOLDER-NOT-KEPT",
     "client_secret_expires_at":0,"disabled":false,
     "redirect_uris":["http://127.0.0.1:8935/cb"],
     "token_endpoint_auth_method":"none"}|}

let test_registration_asks_as_a_public_client () =
  let provider = load_or_fail atlassian_toml in
  let post, seen = recording_post (Ok (201, registration_answer)) in
  let result =
    Keeper_oauth_registration.register ~post ~oauth:provider.oauth ~application_type:Native
      ~registration_url:(https "https://auth.example.com/dcr/register")
      ~client_name:"masc" ~redirect_uri:"http://127.0.0.1:8935/cb" ()
  in
  (match !seen with
  | None -> Alcotest.fail "registration sent nothing"
  | Some (url, _, body) ->
      check str "registration endpoint"
        "https://auth.example.com/dcr/register" url;
      (* "none" is what makes this a public client, and what lets PKCE be the
         proof instead of a secret with nowhere to live. *)
      Alcotest.(check Alcotest.bool)
        "asks for a public client" true
        (Str.string_match
           (Str.regexp ".*\"token_endpoint_auth_method\":\"none\"") body 0);
      Alcotest.(check Alcotest.bool)
        "asks for a refresh grant" true
        (Str.string_match (Str.regexp ".*refresh_token") body 0));
  match result with
  | Ok registered ->
      check str "client id" "registered-client-id"
        registered.Keeper_oauth_registration.client_id
  | Error err ->
      Alcotest.failf "registration failed: %s"
        (Keeper_oauth_registration.error_to_string err)

let test_registration_keeps_an_issued_secret () =
  let provider = load_or_fail atlassian_toml in
  match
    Keeper_oauth_registration.register ~oauth:provider.oauth ~application_type:Native
      ~post:(fun ~url:_ ~headers:_ ~body:_ -> Ok (201, registration_answer))
      ~registration_url:(https "https://auth.example.com/dcr/register")
      ~client_name:"masc" ~redirect_uri:"http://127.0.0.1:8935/cb" ()
  with
  | Error err ->
      Alcotest.failf "registration failed: %s"
        (Keeper_oauth_registration.error_to_string err)
  | Ok registered ->
      check Alcotest.bool "issued secret available to the exchange" true
        (Option.is_some registered.Keeper_oauth_registration.client_secret);
      check (Alcotest.float 0.001) "issued_at is the server's" 1787720214.0
        registered.Keeper_oauth_registration.issued_at

let test_registration_keeps_the_servers_reason () =
  let provider = load_or_fail atlassian_toml in
  match
    Keeper_oauth_registration.register ~oauth:provider.oauth ~application_type:Web
      ~post:(fun ~url:_ ~headers:_ ~body:_ ->
        Ok (400, {|{"error":"invalid_redirect_uri"}|}))
      ~registration_url:(https "https://auth.example.com/dcr/register")
      ~client_name:"masc" ~redirect_uri:"nonsense" ()
  with
  | Error (Keeper_oauth_registration.Refused { status; body }) ->
      Alcotest.(check int) "status" 400 status;
      Alcotest.(check Alcotest.bool)
        "the reason an operator can act on survives" true
        (Str.string_match (Str.regexp ".*invalid_redirect_uri") body 0)
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_registration.error_to_string other)
  | Ok _ -> Alcotest.fail "a 400 was read as a registration"

let test_figma_confidential_registration () =
  let module Registration = Keeper_oauth_registration in
  let module Session = Keeper_oauth_session in
  let provider = load_or_fail ~file_name:"figma" (shipped_figma ()) in
  let pending = Keeper_oauth_pending.create ~base_path:"figma-fixture" () in
  let login requested body =
    let client_name =
      match Keeper_oauth_provider.registration_name provider ~default:"default" ~requested with
      | Ok name -> name
      | Error message -> Alcotest.fail message
    in
    let post ~url:_ ~headers:_ ~body:payload =
      let open Yojson.Safe.Util in
      let json = Yojson.Safe.from_string payload in
      let field key = member key json |> to_string in
      check str "registered name" (Option.value requested ~default:"Claude Code") (field "client_name");
      check str "registered scope" "mcp:connect" (field "scope");
      check str "confidential registration" "client_secret_post" (field "token_endpoint_auth_method");
      Ok (201, body)
    in
    let register ~registration_url ~client_name ~redirect_uri =
      Registration.register ~post ~oauth:provider.oauth ~application_type:Native
        ~registration_url ~client_name ~redirect_uri ()
    in
    Session.start ~provider ~discover:(stub_discover ()) ~register ~app:None ~client_name
      ~redirect_uri ~keeper:"fixture" ~account:Keeper_oauth_account.default ~pending ~now:(fun () -> 0.) ~ttl_sec:600. ()
  in
  (match login None {|{"client_id":"missing-secret"}|} with
   | Error (Session.Registration_failed (Registration.Malformed _)) -> ()
   | Error err -> Alcotest.fail (Session.start_error_to_string err)
   | Ok _ -> Alcotest.fail "confidential registration without a secret reached consent");
  List.iter (fun requested ->
    let started =
      match login requested {|{"client_id":"new-client","client_secret":"fixture-only"}|} with
      | Ok started -> started
      | Error err -> Alcotest.fail (Session.start_error_to_string err)
    in
    let query = query_of started.authorize_url in
    check str "consent scope" "mcp:connect" (param query "scope");
    check str "PKCE" "S256" (param query "code_challenge_method");
    check Alcotest.bool "no client secret in browser" false (List.mem_assoc "client_secret" query);
    let post ~url:_ ~headers:_ ~body =
      let form = query_of ("?" ^ body) in
      check str "registered id" "new-client" (param form "client_id");
      check Alcotest.bool "returns issued secret to token endpoint" true
        (String.equal (param form "client_secret") "fixture-only");
      check str "verifier" (param query "code_challenge") (Pkce.s256 (param form "code_verifier"));
      ok_answer
    in
    match Session.finish ~post ~pending ~state:started.state ~code:"fixture" ~now:1. () with
    | Ok _ -> ()
    | Error err -> Alcotest.fail (Session.finish_error_to_string err))
    [ None; Some "MASC" ]

let test_slack_uses_only_its_registered_app () =
  let module Session = Keeper_oauth_session in
  let module Pending = Keeper_oauth_pending in
  let provider =
    match Embedded_config.read "identity/slack.toml" with
    | Some toml -> load_or_fail ~file_name:"slack" toml
    | None -> Alcotest.fail "Slack is missing from the embedded catalog"
  in
  let pending = Pending.create ~base_path:"slack-fixture" () in
  let discover ~mcp_url =
    check str "official MCP server" "https://mcp.slack.com/mcp" mcp_url;
    Ok { Keeper_oauth_discovery.resource = mcp_url
       ; issuer = "https://mcp.slack.com"
       ; authorize_url = https "https://slack.com/oauth/v2_user/authorize"
       ; token_url = https "https://slack.com/api/oauth.v2.user.access"
       ; registration_url = Not_offered
       ; revocation_endpoint = Not_offered
       ; supports_public_cimd = false
       ; supports_pkce_s256 = true
       ; iss_parameter_supported = false
       ; scopes_supported = ["search:read.public"; "files:read"; "chat:write"]
       ; token_endpoint_auth_methods_supported = ["client_secret_post"] }
  in
  let no_discovery ~mcp_url:_ = Alcotest.fail "incomplete app reached discovery" in
  let login ~discover app =
    start_login ~app ~discover ~register:never_register provider pending
  in
  let scopes = ["search:read.public"; "files:read"] in
  let started =
    match login ~discover (Some (operator_app ~secret:"fixture-only" ~scopes "slack-client")) with
    | Ok started -> started
    | Error err -> Alcotest.fail (Session.start_error_to_string err)
  in
  (match login ~discover:no_discovery None with
   | Error Session.Missing_app -> ()
   | Error err -> Alcotest.fail (Session.start_error_to_string err)
   | Ok _ -> Alcotest.fail "an unconfigured Slack app asked for consent");
  (match login ~discover:no_discovery (Some (operator_app "slack-client")) with
   | Error Session.Missing_app_secret -> ()
   | Error err -> Alcotest.fail (Session.start_error_to_string err)
   | Ok _ -> Alcotest.fail "Slack accepted a public client");
  check Alcotest.int "only the configured attempt is pending" 1 (Pending.waiting pending ~now:0.5);
  let query = query_of started.authorize_url in
  check str "only selected user scopes" (String.concat " " scopes) (param query "scope");
  check str "PKCE" "S256" (param query "code_challenge_method");
  check Alcotest.bool "no secret in browser" false (List.mem_assoc "client_secret" query);
  let post ~url ~headers:_ ~body =
    check str "Slack token endpoint" "https://slack.com/api/oauth.v2.user.access" url;
    let form = query_of ("?" ^ body) in
    check str "registered client" "slack-client" (param form "client_id");
    check str "confidential exchange" "fixture-only" (param form "client_secret");
    check str "verifier" (param query "code_challenge") (Pkce.s256 (param form "code_verifier"));
    Ok (200, {|{"ok":true,"access_token":"fixture-user","token_type":"user"}|})
  in
  match Session.finish ~post ~pending ~state:started.state ~code:"fixture" ~now:1. () with
  | Ok { provider_id = "slack"; expiry = Never; _ } -> ()
  | Ok _ -> Alcotest.fail "the grant changed service or acquired a fictitious expiry"
  | Error err -> Alcotest.fail (Session.finish_error_to_string err)
;;

let started_client_id = function
  | Ok (started : Keeper_oauth_session.started) ->
    Keeper_oauth_client_store.login_client_id started.Keeper_oauth_session.client
  | Error err ->
    Alcotest.failf "start failed: %s" (Keeper_oauth_session.start_error_to_string err)

let test_start_uses_a_configured_client_rather_than_registering () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  match
    start_login ~app:(Some (operator_app "operators-own-app")) ~discover:(stub_discover ())
      ~register:never_register provider table
  with
  | Error err ->
      Alcotest.failf "start failed: %s"
        (Keeper_oauth_session.start_error_to_string err)
  | Ok started ->
      check Alcotest.bool "the operator's app is the login's client" true
        (match started.Keeper_oauth_session.client with
         | Keeper_oauth_client_store.Operator_app filed ->
           String.equal filed.Keeper_oauth_client_store.app.Keeper_oauth_client_store.App.client_id
             "operators-own-app"
         | Keeper_oauth_client_store.Metadata_document _
         | Keeper_oauth_client_store.Registered _ -> false);
      Alcotest.(check int) "the login is waiting" 1
        (Keeper_oauth_pending.waiting table ~now:1.0)

let test_start_registers_when_nobody_configured_one () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let register ~(registration_url : Https_address.t) ~client_name ~redirect_uri:registered_for =
    check str "registers where discovery said" "https://auth.example.com/dcr"
      (registration_url :> string);
    check str "under our own name" "masc" client_name;
    check str "for the callback this login names" redirect_uri registered_for;
    Ok
      { Keeper_oauth_registration.client_id = "freshly-registered"
      ; client_secret = None
      ; secret_expires_at = None
      ; issued_at = 1.0
      }
  in
  match start_login ~discover:(stub_discover ()) ~register provider table with
  | Error err ->
      Alcotest.failf "start failed: %s"
        (Keeper_oauth_session.start_error_to_string err)
  | Ok started ->
      check Alcotest.bool "the login carries the registered client" true
        (match started.Keeper_oauth_session.client with
         | Keeper_oauth_client_store.Registered registered ->
           String.equal registered.Keeper_oauth_client_store.Registered.client_id
             "freshly-registered"
         | Keeper_oauth_client_store.Metadata_document _
         | Keeper_oauth_client_store.Operator_app _ -> false)

let test_start_refuses_a_server_without_pkce () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  match
    start_login ~app:(Some (operator_app "id")) ~discover:(stub_discover ~supports_pkce:false ())
      ~register:never_register provider table
  with
  | Error (Keeper_oauth_session.No_pkce_s256 _) ->
      Alcotest.(check int) "and holds no login" 0
        (Keeper_oauth_pending.waiting table ~now:1.0)
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_session.start_error_to_string other)
  | Ok _ -> Alcotest.fail "a server with no S256 was accepted"

let test_start_says_when_there_is_no_way_to_get_a_client () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  match
    start_login ~discover:(stub_discover ~registration:Keeper_oauth_discovery.Not_offered ())
      ~register:never_register provider table
  with
  | Error (Keeper_oauth_session.No_registration _) -> ()
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_session.start_error_to_string other)
  | Ok _ -> Alcotest.fail "a login started with no client id and no way to get one"

(* The sign-in code, the client secret and the refresh token go to the addresses
   the metadata names. An authorization server that builds them from the request
   its proxy hands over can name plain http. *)
let test_no_secret_goes_to_a_plaintext_endpoint () =
  let discover endpoints =
    let get ~url =
      if String.equal url computed_url then
        Ok
          ( 200,
            {|{"resource":"https://mcp.example.com/mcp","authorization_servers":["https://as.example.com"]}|}
          )
      else
        Ok
          ( 200,
            Yojson.Safe.to_string
              (`Assoc
                 (( "issuer", `String "https://as.example.com" )
                 :: ( "code_challenge_methods_supported", `List [ `String "S256" ] )
                 :: List.map (fun (key, url) -> key, `String url) endpoints)) )
    in
    Keeper_oauth_discovery.discover ~get ~ask:no_header ~mcp_url:"https://mcp.example.com/mcp" ()
  in
  let authorize scheme = "authorization_endpoint", scheme ^ "://as.example.com/authorize" in
  let token scheme = "token_endpoint", scheme ^ "://as.example.com/token" in
  List.iter
    (fun endpoints ->
      match discover endpoints with
      | Error (Keeper_oauth_discovery.Malformed _) -> ()
      | Error other ->
          Alcotest.failf "wrong refusal: %s" (Keeper_oauth_discovery.error_to_string other)
      | Ok _ -> Alcotest.fail "a plaintext endpoint was taken")
    [ [ authorize "https"; token "http" ]; [ authorize "http"; token "https" ] ];
  (* A login needs neither of these two, so it goes on without them. *)
  match
    discover
      [ authorize "https"; token "https"
      ; "registration_endpoint", "http://as.example.com/register"
      ; "revocation_endpoint", "http://as.example.com/revoke"
      ]
  with
  | Error err -> Alcotest.fail (Keeper_oauth_discovery.error_to_string err)
  | Ok found ->
      check Alcotest.bool "the revocation address is not one to send to" true
        (match found.Keeper_oauth_discovery.revocation_endpoint with
         | Keeper_oauth_discovery.Unusable _ -> true
         | Keeper_oauth_discovery.Offered _ | Keeper_oauth_discovery.Not_offered -> false);
      let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
      (match
         start_login ~discover:(fun ~mcp_url:_ -> Ok found) ~register:never_register
           (load_or_fail atlassian_toml) table
       with
       | Error (Keeper_oauth_session.No_registration { unusable = Some _; _ }) -> ()
       | Error other ->
           Alcotest.failf "wrong refusal: %s" (Keeper_oauth_session.start_error_to_string other)
       | Ok _ -> Alcotest.fail "a client was registered over plain http")

let test_registration_classifies_refusals_and_sanitizes_body () =
  let module R = Keeper_oauth_registration in
  let reason_to_string = function
    | R.Redirect_uri_rejected -> "redirect_uri_rejected"
    | R.Metadata_rejected -> "metadata_rejected"
    | R.Client_not_admitted -> "client_not_admitted"
    | R.Registration_auth_required -> "registration_auth_required"
    | R.Registration_unsupported -> "registration_unsupported"
    | R.Rate_limited -> "rate_limited"
    | R.Server_unavailable -> "server_unavailable"
    | R.Other_refusal -> "other_refusal"
  in
  let check_case label ~status ~body ~expected_reason ~expected_code =
    let reason, detail = R.classify_refusal ~status ~body in
    check str (label ^ " reason") (reason_to_string expected_reason) (reason_to_string reason);
    check (Alcotest.option str) (label ^ " rfc7591 code") expected_code
      (Option.map R.rfc7591_error_to_string detail.oauth_error)
  in
  check_case "400 invalid_redirect_uri" ~status:400
    ~body:{|{"error":"invalid_redirect_uri","error_description":"https required"}|}
    ~expected_reason:R.Redirect_uri_rejected ~expected_code:(Some "invalid_redirect_uri");
  check_case "400 invalid_client_metadata" ~status:400
    ~body:{|{"error":"invalid_client_metadata","error_description":"bad scope"}|}
    ~expected_reason:R.Metadata_rejected ~expected_code:(Some "invalid_client_metadata");
  check_case "400 invalid_software_statement" ~status:400
    ~body:{|{"error":"invalid_software_statement"}|}
    ~expected_reason:R.Metadata_rejected ~expected_code:(Some "invalid_software_statement");
  check_case "400 unapproved_software_statement" ~status:400
    ~body:{|{"error":"unapproved_software_statement"}|}
    ~expected_reason:R.Client_not_admitted ~expected_code:(Some "unapproved_software_statement");
  check_case "400 non-metadata oauth error stays Other_refusal" ~status:400
    ~body:{|{"error":"access_denied","error_description":"blocked"}|}
    ~expected_reason:R.Other_refusal ~expected_code:(Some "access_denied");
  check_case "400 malformed wire error code does not coerce to RFC 7591 variant" ~status:400
    ~body:{|{"error":"invalid_\u0000redirect_uri"}|}
    ~expected_reason:R.Other_refusal ~expected_code:(Some "invalid_redirect_uri");
  check_case "400 plain non-json falls back to Metadata_rejected" ~status:400
    ~body:"Bad Request"
    ~expected_reason:R.Metadata_rejected ~expected_code:None;
  check_case "403 plain forbidden" ~status:403 ~body:"Forbidden"
    ~expected_reason:R.Client_not_admitted ~expected_code:None;
  check_case "401 auth required" ~status:401 ~body:{|{"error":"invalid_token"}|}
    ~expected_reason:R.Registration_auth_required ~expected_code:(Some "invalid_token");
  check_case "404 unsupported" ~status:404 ~body:"Not Found"
    ~expected_reason:R.Registration_unsupported ~expected_code:None;
  check_case "405 unsupported" ~status:405 ~body:"Method Not Allowed"
    ~expected_reason:R.Registration_unsupported ~expected_code:None;
  check_case "501 unsupported takes precedence over 5xx" ~status:501 ~body:"Not Implemented"
    ~expected_reason:R.Registration_unsupported ~expected_code:None;
  check_case "429 rate limited" ~status:429 ~body:"Too Many Requests"
    ~expected_reason:R.Rate_limited ~expected_code:None;
  check_case "503 unavailable" ~status:503 ~body:"Service Unavailable"
    ~expected_reason:R.Server_unavailable ~expected_code:None;
  check_case "409 other" ~status:409 ~body:"Conflict"
    ~expected_reason:R.Other_refusal ~expected_code:None;
  (* C0/C1 control characters are stripped, invalid UTF-8 bytes are replaced, and
     oversized UTF-8 bodies truncate cleanly. *)
  let noisy = "\027[31m\xc2\x9b31mForbidden\xff\n\t  " ^ String.concat "" (List.init 100 (fun _ -> "가")) in
  let detail = R.parse_refusal_body noisy in
  check Alcotest.bool "C0/C1 stripped and invalid UTF-8 replaced" true
    (String.starts_with ~prefix:"[31m31mForbidden\xef\xbf\xbd " detail.raw_summary);
  check Alcotest.bool "truncated with ellipsis" true (String.ends_with ~suffix:"..." detail.raw_summary);
  check Alcotest.bool "valid utf-8 after truncation" true (String.is_valid_utf_8 detail.raw_summary);
  check str "empty body summary"
    "the server declined to register a client (HTTP 403): empty response body"
    (R.error_to_string (R.Refused { status = 403; body = "   \n\t" }));
  check str "formatted json error"
    "the server declined to register a client (HTTP 400): invalid_redirect_uri (https required)"
    (R.error_to_string (R.Refused { status = 400; body = {|{"error":"invalid_redirect_uri","error_description":"https required"}|} }));
  let has_substr haystack needle =
    let nlen = String.length needle and hlen = String.length haystack in
    let rec loop i =
      if i + nlen > hlen then false
      else if String.sub haystack i nlen = needle then true
      else loop (i + 1)
    in
    loop 0
  in
  let utf8_msg =
    Keeper_oauth_session.format_start_error ~provider_label:"Figma"
      ~client_name:"마스크" ~redirect_uri:"   "
      (Keeper_oauth_session.Registration_failed (R.Refused { status = 403; body = "Forbidden" }))
  in
  check Alcotest.bool "UTF-8 client_name preserved without octal/decimal escaping" true
    (has_substr utf8_msg "client_name=\"마스크\"");
  check Alcotest.bool "blank redirect_uri omitted from context" false
    (has_substr utf8_msg "redirect_uri=")

let test_start_guides_operator_when_registration_fails () =
  let provider = load_or_fail atlassian_toml in
  let has_substr msg needle =
    let nlen = String.length needle and mlen = String.length msg in
    let rec loop i =
      if i + nlen > mlen then false
      else if String.sub msg i nlen = needle then true
      else loop (i + 1)
    in
    loop 0
  in
  let check_failure label err expected_fragments =
    let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
    let fail_register ~registration_url:_ ~client_name:_ ~redirect_uri:_ = Error err in
    match
      start_login ~discover:(stub_discover ()) ~register:fail_register provider table
    with
    | Error (Keeper_oauth_session.Registration_failed _ as e) ->
        let msg =
          Keeper_oauth_session.format_start_error ~provider_label:"Figma"
            ~client_name:"MASC" ~redirect_uri:"http://127.0.0.1:8935/api/v1/keepers/oauth/callback" e
        in
        List.iter
          (fun needle ->
            if not (has_substr msg needle) then
              Alcotest.failf "%s: missing %S in %S" label needle msg)
          ([ "Figma"; "client_name=\"MASC\""; "Keeper Identity"; "/api/v1/keepers/oauth/client" ]
           @ expected_fragments)
    | Error other ->
        Alcotest.failf "%s: wrong refusal: %s" label
          (Keeper_oauth_session.start_error_to_string other)
    | Ok _ -> Alcotest.failf "%s: a login succeeded when registration failed" label
  in
  check_failure "403 allowlist"
    (Keeper_oauth_registration.Refused { status = 403; body = "Forbidden" })
    [ "HTTP 403"; "pre-approved or allowlisted"; "keeper_oauth.registration_name" ];
  check_failure "404 unsupported"
    (Keeper_oauth_registration.Refused { status = 404; body = "Not Found" })
    [ "HTTP 404"; "does not support RFC 7591" ];
  check_failure "401 auth required"
    (Keeper_oauth_registration.Refused { status = 401; body = "Unauthorized" })
    [ "HTTP 401"; "initial access token" ];
  check_failure "400 redirect uri"
    (Keeper_oauth_registration.Refused
       { status = 400; body = {|{"error":"invalid_redirect_uri","error_description":"https only"}|} })
    [ "HTTP 400"; "invalid_redirect_uri"; "https only"; "transport.http_base_url" ];
  check_failure "400 metadata"
    (Keeper_oauth_registration.Refused
       { status = 400; body = {|{"error":"invalid_client_metadata","error_description":"bad name"}|} })
    [ "HTTP 400"; "invalid_client_metadata"; "registration metadata" ];
  check_failure "429 rate limited"
    (Keeper_oauth_registration.Refused { status = 429; body = "slow down" })
    [ "HTTP 429"; "rate-limited" ];
  check_failure "503 server error"
    (Keeper_oauth_registration.Refused { status = 503; body = "unavailable" })
    [ "HTTP 503"; "server error" ];
  check_failure "transport error"
    (Keeper_oauth_registration.Transport "timed out")
    [ "timed out"; "network connectivity" ];
  check_failure "malformed answer"
    (Keeper_oauth_registration.Malformed "no client_secret")
    [ "no client_secret"; "token_endpoint_auth_method" ]

let test_a_registration_with_no_secret_is_a_public_client () =
  (* Measured 2026-08-27: Vercel and Hugging Face both leave "none" out of
     the methods their metadata lists, and both answer registration with a
     public client. An earlier version refused on that metadata and turned
     two working providers into two that could not be attached; the field it
     read is gone, so there is no longer a place to make that call. What a
     server accepts is in its registration answer, and this is that half. *)
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let register ~registration_url:_ ~client_name:_ ~redirect_uri:_ =
    Ok
      { Keeper_oauth_registration.client_id = "public-anyway"
      ; client_secret = None
      ; secret_expires_at = None
      ; issued_at = 1.0
      }
  in
  match
    start_login ~discover:(stub_discover ()) ~register provider table
  with
  | Ok started ->
      check str "registered despite the metadata" "public-anyway"
        (Keeper_oauth_client_store.login_client_id started.Keeper_oauth_session.client)
  | Error err ->
      Alcotest.failf "a login was refused on metadata alone: %s"
        (Keeper_oauth_session.start_error_to_string err)

(* A client a login registered names the callback of that moment. Measured
   2026-11-02: 27 of 48 clients this install had kept refused the public
   callback once the server moved off 127.0.0.1. So a login without an operator
   app registers for itself, every time, and the authorize call names the client
   and the callback that registration was for. *)
let test_each_login_registers_for_the_callback_it_names () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let registrations = ref [] in
  let register ~registration_url:_ ~client_name:_ ~redirect_uri =
    let client_id = Printf.sprintf "client-%d" (List.length !registrations + 1) in
    registrations := (client_id, redirect_uri) :: !registrations;
    Ok
      { Keeper_oauth_registration.client_id
      ; client_secret = None
      ; secret_expires_at = None
      ; issued_at = 1.0
      }
  in
  let loopback = "http://127.0.0.1:8935/api/v1/keepers/oauth/callback" in
  let public = "https://masc.example.org/api/v1/keepers/oauth/callback" in
  let first =
    start_login ~redirect_uri:loopback ~discover:(stub_discover ()) ~register provider table
  in
  let second =
    start_login ~redirect_uri:public ~now:5.0 ~discover:(stub_discover ()) ~register
      provider table
  in
  check
    Alcotest.(list (pair string string))
    "one registration per login, each for its own callback"
    [ "client-1", loopback; "client-2", public ]
    (List.rev !registrations);
  check str "the second login uses its own client" "client-2" (started_client_id second);
  let authorize_query = function
    | Ok (started : Keeper_oauth_session.started) ->
      Uri.query (Uri.of_string started.Keeper_oauth_session.authorize_url)
    | Error err ->
      Alcotest.failf "start failed: %s" (Keeper_oauth_session.start_error_to_string err)
  in
  let param name query =
    match List.assoc_opt name query with
    | Some [ value ] -> value
    | Some _ | None -> Alcotest.failf "the authorize call has no single %s" name
  in
  let q1 = authorize_query first and q2 = authorize_query second in
  check str "first authorize names the loopback callback" loopback (param "redirect_uri" q1);
  check str "with the client registered for it" "client-1" (param "client_id" q1);
  check str "second authorize names the public callback" public (param "redirect_uri" q2);
  check str "with the client registered for it" "client-2" (param "client_id" q2)

let test_a_secret_from_registration_is_kept () =
  (* monday.com answers a request for a public client with a secret, which is
     it saying its token endpoint wants one. Dropping it would leave the
     redemption to fail with the server's word for "who are you". *)
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let register ~registration_url:_ ~client_name:_ ~redirect_uri:_ =
    Ok
      { Keeper_oauth_registration.client_id = "confidential"
      ; client_secret = Some "s3cret"
      ; secret_expires_at = None
      ; issued_at = 1.0
      }
  in
  match start_login ~discover:(stub_discover ()) ~register provider table with
  | Ok started ->
      check
        (Alcotest.option Alcotest.string)
        "the login carries it to the redemption" (Some "s3cret")
        (Keeper_oauth_client_store.login_client_secret started.Keeper_oauth_session.client)
  | Error err ->
      Alcotest.failf "start failed: %s"
        (Keeper_oauth_session.start_error_to_string err)

(* Two accounts of one service log in at the same time. Neither start
   pushes the other's consent out -- a newer start supersedes only its own
   account's -- and each callback hands back the account its start named,
   which is where the credentials are then written. *)
let test_two_accounts_wait_side_by_side_and_finish_as_themselves () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let work =
    match Keeper_oauth_account.of_string "work" with
    | Ok account -> account
    | Error problem -> Alcotest.failf "work is not an account name: %s" problem
  in
  let start account =
    match
      start_login ~account ~app:(Some (operator_app "client-abc"))
        ~discover:(stub_discover ()) ~register:never_register provider table
    with
    | Ok started -> started
    | Error err ->
      Alcotest.failf "start failed: %s" (Keeper_oauth_session.start_error_to_string err)
  in
  let first = start Keeper_oauth_account.default in
  let second = start work in
  let waiting account (started : Keeper_oauth_session.started) =
    Keeper_oauth_pending.status table ~now:1. ~account
      ~attempt_id:started.Keeper_oauth_session.attempt_id ~keeper:"oauth-fixture"
      ~provider_id:provider.Keeper_oauth_provider.id
    = Some (Keeper_oauth_pending.Awaiting_consent 600.)
  in
  check Alcotest.bool "the default account's consent still waits" true
    (waiting Keeper_oauth_account.default first);
  check Alcotest.bool "beside the work account's" true (waiting work second);
  let finished_account (started : Keeper_oauth_session.started) =
    let post, _ = recording_post ok_answer in
    match
      Keeper_oauth_session.finish ~post ~pending:table
        ~state:started.Keeper_oauth_session.state ~code:"the-code" ~now:1.0 ()
    with
    | Ok finished -> Keeper_oauth_account.to_string finished.Keeper_oauth_session.account
    | Error err ->
      Alcotest.failf "finish failed: %s" (Keeper_oauth_session.finish_error_to_string err)
  in
  check str "the work callback finishes as work" "work" (finished_account second);
  check str "the default callback finishes as default" "default" (finished_account first)
;;

let test_the_callback_finishes_the_login_it_started () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  match
    start_login ~app:(Some (operator_app "client-abc")) ~discover:(stub_discover ())
      ~register:never_register provider table
  with
  | Error err ->
      Alcotest.failf "start failed: %s"
        (Keeper_oauth_session.start_error_to_string err)
  | Ok started -> (
      let post, seen = recording_post ok_answer in
      let result =
        Keeper_oauth_session.finish ~post ~pending:table
          ~state:started.Keeper_oauth_session.state ~code:"the-code" ~now:1.0 ()
      in
      (match !seen with
      | None -> Alcotest.fail "the callback sent nothing"
      | Some (url, _, _) ->
          (* Redeemed where the first half was built from, not somewhere
             discovered again in between. *)
          check str "redeems at the endpoint the login was built from"
            "https://auth.atlassian.com/oauth/token" url);
      match result with
      | Error err ->
          Alcotest.failf "finish failed: %s"
            (Keeper_oauth_session.finish_error_to_string err)
      | Ok finished ->
          check str "for the Keeper that started it" "oauth-fixture"
            finished.Keeper_oauth_session.keeper;
          check str "under the provider it started with" "atlassian"
            finished.Keeper_oauth_session.provider_id;
          check str "access token" "at-1"
            finished.Keeper_oauth_session.access_token;
          check str "redeemed by the client the login started with" "client-abc"
            (Keeper_oauth_client_store.login_client_id finished.Keeper_oauth_session.client);
          (match finished.Keeper_oauth_session.expiry with
          | Keeper_oauth_session.Renewable { refresh_token; expires_at } ->
              check str "refresh token" "rt-1" refresh_token;
              Alcotest.(check (option (float 0.001)))
                "and the expiry it stated" (Some 3601.0) expires_at
          | Keeper_oauth_session.Never ->
              Alcotest.fail "an answer with both fields read as neither"
          | Keeper_oauth_session.Expiring_without_renewal _ ->
              Alcotest.fail "an answer with a refresh token read as unrenewable");
          Alcotest.(check int) "and the login is no longer waiting" 0
            (Keeper_oauth_pending.waiting table ~now:2.0))

(* The three shapes a finished login can land in, and what each one tells
   the operator. Slack without token rotation is the first; a provider that
   states an expiry and hands over no way to renew is the third, and that is
   the only one anybody has to be warned about. *)
let finish_answering answer =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  match
    start_login ~app:(Some (operator_app "client-abc")) ~discover:(stub_discover ())
      ~register:never_register provider table
  with
  | Error err ->
      Alcotest.failf "start failed: %s"
        (Keeper_oauth_session.start_error_to_string err)
  | Ok started ->
      let post, _ = recording_post (Ok (200, answer)) in
      Keeper_oauth_session.finish ~post ~pending:table
        ~state:started.Keeper_oauth_session.state ~code:"the-code" ~now:1.0 ()

let test_a_token_that_never_expires_needs_no_warning () =
  match finish_answering {|{"access_token":"at-1","token_type":"user"}|} with
  | Error err ->
      Alcotest.failf "a login Slack completes was refused: %s"
        (Keeper_oauth_session.finish_error_to_string err)
  | Ok finished -> (
      match finished.Keeper_oauth_session.expiry with
      | Keeper_oauth_session.Never ->
          Alcotest.(check (option string))
            "nothing hangs over this one" None
            (Keeper_oauth_session.expiry_warning finished.Keeper_oauth_session.expiry)
      | Keeper_oauth_session.Renewable _ ->
          Alcotest.fail "an answer carrying no refresh token read as renewable"
      | Keeper_oauth_session.Expiring_without_renewal _ ->
          Alcotest.fail "an answer naming no expiry read as expiring")

let test_an_expiry_with_no_way_to_renew_is_warned_about () =
  match finish_answering {|{"access_token":"at-1","expires_in":3600}|} with
  | Error err ->
      Alcotest.failf "finish failed: %s"
        (Keeper_oauth_session.finish_error_to_string err)
  | Ok finished -> (
      match finished.Keeper_oauth_session.expiry with
      | Keeper_oauth_session.Expiring_without_renewal expires_at ->
          Alcotest.(check (float 0.001))
            "dated from the moment it was read" 3601.0 expires_at;
          (* The one shape that ends in a Keeper losing a provider with
             nothing on disk to say why, so the page has to say it. *)
          Alcotest.(check Alcotest.bool)
            "the operator is told before they close the tab" true
            (Keeper_oauth_session.expiry_warning finished.Keeper_oauth_session.expiry
            <> None)
      | Keeper_oauth_session.Never ->
          Alcotest.fail "a stated expiry read as none"
      | Keeper_oauth_session.Renewable _ ->
          Alcotest.fail "an answer carrying no refresh token read as renewable")

let test_a_callback_nobody_is_waiting_on_says_so () =
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  match
    Keeper_oauth_session.finish
      ~post:(fun ~url:_ ~headers:_ ~body:_ ->
        Alcotest.fail "sent an exchange for a state nobody was waiting on")
      ~pending:table ~state:"never-issued" ~code:"the-code"
      ~now:1.0 ()
  with
  | Error Keeper_oauth_session.Unknown_state -> ()
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_session.finish_error_to_string other)
  | Ok _ -> Alcotest.fail "a code was redeemed against no login"

module Store = Keeper_oauth_client_store

let metadata_client_id = "https://masc.example.com/oauth/masc-client.json"

let test_client_identification_order () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"cimd-order" () in
  let start ?app ?metadata_client_id ~discover register =
    start_login ?metadata_client_id ?app ~discover ~register provider table
  in
  let discover = stub_discover () in
  check str "a filed app wins even when both automatic options exist" "saved"
    (started_client_id
       (start ~app:(Some (operator_app "saved")) ~metadata_client_id ~discover never_register));
  check str "metadata is preferred over creating a client" metadata_client_id
    (started_client_id (start ~metadata_client_id ~discover never_register));
  check str "a metadata-only issuer needs no registration endpoint" metadata_client_id
    (started_client_id
       (start ~metadata_client_id
          ~discover:(stub_discover ~registration:Keeper_oauth_discovery.Not_offered ())
          never_register));
  (match start ~metadata_client_id ~discover:(stub_discover ~supports_pkce:false ()) never_register with
   | Error (Keeper_oauth_session.No_pkce_s256 _) -> ()
   | Error e -> Alcotest.fail (Keeper_oauth_session.start_error_to_string e)
   | Ok _ -> Alcotest.fail "a public client needs PKCE");
  let register ~registration_url:_ ~client_name:_ ~redirect_uri:_ =
    Ok { Keeper_oauth_registration.client_id = "dynamic"; client_secret = None
       ; secret_expires_at = None; issued_at = 0. }
  in
  check str "no hosted document still permits registration" "dynamic"
    (started_client_id (start ~discover register));
  (* A resource cannot declare this capability on behalf of the issuer. *)
  List.iter
    (fun optional_fields ->
       let get ~url =
         if String.equal url protected_resource_url
         then Ok (200, {|{"authorization_servers":["https://as.example.com"],"client_id_metadata_document_supported":true}|})
         else Ok (200, {|{"authorization_endpoint":"https://as.example.com/authorize",
                         "token_endpoint":"https://as.example.com/token",
                         "registration_endpoint":"https://as.example.com/register",
                         "code_challenge_methods_supported":["S256"]|} ^ optional_fields ^ "}")
       in
       let discover ~mcp_url = Keeper_oauth_discovery.discover ~get ~ask:no_header ~mcp_url () in
       check str ("registration fallback " ^ optional_fields) "dynamic"
         (started_client_id (start ~metadata_client_id ~discover register)))
    [ ""
    ; {|,"client_id_metadata_document_supported":false|}
    ; {|,"client_id_metadata_document_supported":"true"|}
    ; {|,"client_id_metadata_document_supported":true,"token_endpoint_auth_methods_supported":["client_secret_post"]|}
    ; {|,"client_id_metadata_document_supported":true,"token_endpoint_auth_methods_supported":"none"|}
    ]

let test_cimd_grant_keeps_its_original_client () =
  let module Session = Keeper_oauth_session in
  let module Flow = Keeper_oauth_flow in
  let provider = load_or_fail atlassian_toml in
  let pending = Keeper_oauth_pending.create ~base_path:"cimd-grant" () in
  let started =
    match start_login ~metadata_client_id ~discover:(stub_discover ()) ~register:never_register provider pending with
    | Ok started -> started
    | Error err -> Alcotest.fail (Session.start_error_to_string err)
  in
  let query = query_of started.authorize_url in
  check str "document is the public client id" metadata_client_id (param query "client_id");
  check str "redirect is unchanged" redirect_uri (param query "redirect_uri");
  check str "PKCE" "S256" (param query "code_challenge_method");
  let post grant ~url:_ ~headers:_ ~body =
    let form = query_of ("?" ^ body) in
    check str "grant" grant (param form "grant_type");
    check str "issued to the original document" metadata_client_id (param form "client_id");
    check Alcotest.bool "public client sends no secret" false (List.mem_assoc "client_secret" form);
    if String.equal grant "authorization_code" then (
      check str "redirect matches" redirect_uri (param form "redirect_uri");
      check str "PKCE verifier" (param query "code_challenge") (Pkce.s256 (param form "code_verifier")))
    else check str "renews the issued token" "rt-1" (param form "refresh_token");
    ok_answer
  in
  let finished =
    match Session.finish ~post:(post "authorization_code") ~pending ~state:started.state ~code:"code" ~now:1. () with
    | Ok finished -> finished
    | Error err -> Alcotest.fail (Session.finish_error_to_string err)
  in
  let refresh_token =
    match finished.expiry with
    | Session.Renewable { refresh_token; _ } -> refresh_token
    | Session.Never | Session.Expiring_without_renewal _ -> Alcotest.fail "missing refresh token"
  in
  let identity_dir = temp_dir () in
  let path = Filename.concat identity_dir "binding.json" in
  let saved = Store.binding_of_login_client finished.client in
  check Alcotest.bool "a metadata binding" true (saved = Store.Bound_to_metadata_document { client_id = metadata_client_id });
  let write = function Ok () -> () | Error problem -> Alcotest.fail problem in
  write (Store.save_binding ~path saved);
  write (Store.save_app ~identity_dir ~provider ~account:finished.account (operator_app ~secret:"later" "different"));
  let binding =
    match Store.load_binding ~path with
    | Ok (Some binding) -> binding
    | Ok None -> Alcotest.fail "binding missing"
    | Error problem -> Alcotest.fail problem
  in
  let client_id, client_secret =
    match Store.redeeming_client ~identity_dir ~provider ~binding ~now:3600. with
    | Ok client -> client
    | Error err -> Alcotest.fail (Store.redeem_error_to_string err)
  in
  match Flow.refresh ~post:(post "refresh_token") ~discovered:(discovered_atlassian ())
          ~client_id ?client_secret ~refresh_token ~now:3600. () with
  | Ok _ -> ()
  | Error err -> Alcotest.fail (Flow.exchange_error_to_string err)

let test_cimd_rejection_store_and_session_classification () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  let url_v1 = "https://masc.example.com/oauth/masc-client.json" in
  let url_v2 = "https://masc.example.com/oauth/masc-client-v2.json" in
  check Alcotest.bool "not rejected initially" false
    (Store.cimd_rejected ~identity_dir ~provider ~client_id:url_v1);
  (match Store.mark_cimd_rejected ~identity_dir ~provider ~client_id:url_v1 ~now:100. with
   | Ok () -> ()
   | Error msg -> Alcotest.failf "mark_cimd_rejected failed: %s" msg);
  check Alcotest.bool "same CIMD URL is marked rejected" true
    (Store.cimd_rejected ~identity_dir ~provider ~client_id:url_v1);
  check Alcotest.bool "different CIMD URL is not masked" false
    (Store.cimd_rejected ~identity_dir ~provider ~client_id:url_v2);
  (match Store.clear_cimd_rejected ~identity_dir ~provider with
   | Ok () -> ()
   | Error msg -> Alcotest.failf "clear_cimd_rejected failed: %s" msg);
  check Alcotest.bool "cleared after disconnect" false
    (Store.cimd_rejected ~identity_dir ~provider ~client_id:url_v1);
  (* Session.finish maps CIMD invalid_client to Cimd_rejected, not Exchange_failed. *)
  let pending = Keeper_oauth_pending.create ~base_path:"cimd-reject-session" () in
  let started =
    match
      start_login ~metadata_client_id:url_v1 ~discover:(stub_discover ())
        ~register:never_register provider pending
    with
    | Ok s -> s
    | Error err -> Alcotest.fail (Keeper_oauth_session.start_error_to_string err)
  in
  let reject_post ~url:_ ~headers:_ ~body:_ =
    Ok (400, {|{"error":"invalid_client","error_description":"metadata URL not allowed"}|})
  in
  (match
     Keeper_oauth_session.finish ~post:reject_post ~pending ~state:started.state
       ~code:"c1" ~now:1.0 ()
   with
   | Error (Keeper_oauth_session.Cimd_rejected { provider_id; client_id; error }) ->
     check str "provider id" "atlassian" provider_id;
     check str "rejected client id" url_v1 client_id;
     check Alcotest.bool "underlying error is invalid_client" true
       (Keeper_oauth_flow.is_invalid_client error)
   | Error other ->
     Alcotest.failf "expected Cimd_rejected, got: %s"
       (Keeper_oauth_session.finish_error_to_string other)
   | Ok _ -> Alcotest.fail "invalid_client succeeded");
  (* Non-CIMD invalid_client stays Exchange_failed. *)
  let dcr_started =
    let register ~registration_url:_ ~client_name:_ ~redirect_uri:_ =
      Ok
        { Keeper_oauth_registration.client_id = "dcr-1"
        ; client_secret = None
        ; secret_expires_at = None
        ; issued_at = 0.
        }
    in
    match start_login ~discover:(stub_discover ()) ~register provider pending with
    | Ok s -> s
    | Error err -> Alcotest.fail (Keeper_oauth_session.start_error_to_string err)
  in
  match
    Keeper_oauth_session.finish ~post:reject_post ~pending ~state:dcr_started.state
      ~code:"c2" ~now:2.0 ()
  with
  | Error (Keeper_oauth_session.Exchange_failed err) ->
    check Alcotest.bool "DCR invalid_client stays Exchange_failed" true
      (Keeper_oauth_flow.is_invalid_client err)
  | Error other ->
    Alcotest.failf "expected Exchange_failed, got: %s"
      (Keeper_oauth_session.finish_error_to_string other)
  | Ok _ -> Alcotest.fail "invalid_client succeeded"

let suites =
  [ ( "registration"
    , [ Alcotest.test_case "Figma registers and redeems with a per-login secret" `Quick
            test_figma_confidential_registration
      ; Alcotest.test_case "asks as a public client" `Quick
            test_registration_asks_as_a_public_client
      ; Alcotest.test_case "keeps a secret when the provider issues one" `Quick
            test_registration_keeps_an_issued_secret
      ; Alcotest.test_case "keeps the server's reason" `Quick
            test_registration_keeps_the_servers_reason
      ; Alcotest.test_case "classifies refusals and sanitizes response bodies" `Quick
            test_registration_classifies_refusals_and_sanitizes_body
      ] )
  ; ( "login"
    , [ Alcotest.test_case "Slack needs a configured confidential app before consent" `Quick
            test_slack_uses_only_its_registered_app
      ; Alcotest.test_case "client identification follows discovery and saved apps" `Quick
            test_client_identification_order
      ; Alcotest.test_case "CIMD login and renewal use the original public URL" `Quick
            test_cimd_grant_keeps_its_original_client
      ; Alcotest.test_case "CIMD rejection store and session Cimd_rejected classification" `Quick
            test_cimd_rejection_store_and_session_classification
      ; Alcotest.test_case "uses the operator's app rather than registering"
            `Quick test_start_uses_a_configured_client_rather_than_registering
      ; Alcotest.test_case "registers when no app is on file" `Quick
            test_start_registers_when_nobody_configured_one
      ; Alcotest.test_case "refuses a server without PKCE" `Quick
            test_start_refuses_a_server_without_pkce
      ; Alcotest.test_case "says when there is no way to get a client" `Quick
            test_start_says_when_there_is_no_way_to_get_a_client
      ; Alcotest.test_case "no secret goes to a plaintext endpoint" `Quick
            test_no_secret_goes_to_a_plaintext_endpoint
      ; Alcotest.test_case "guides operator when registration fails" `Quick
            test_start_guides_operator_when_registration_fails
      ; Alcotest.test_case "no secret back means a public client" `Quick
            test_a_registration_with_no_secret_is_a_public_client
      ; Alcotest.test_case "a secret from registration is kept" `Quick
            test_a_secret_from_registration_is_kept
      ; Alcotest.test_case "each login registers for the callback it names" `Quick
            test_each_login_registers_for_the_callback_it_names
      ; Alcotest.test_case "a secret rides along on the redemption" `Quick
            test_a_secret_rides_along_on_the_redemption
      ; Alcotest.test_case "no secret means no parameter" `Quick
            test_no_secret_means_no_parameter
      ; Alcotest.test_case "the callback finishes the login it started" `Quick
            test_the_callback_finishes_the_login_it_started
      ; Alcotest.test_case "two accounts wait side by side and finish as themselves" `Quick
            test_two_accounts_wait_side_by_side_and_finish_as_themselves
      ; Alcotest.test_case "a token that never expires needs no warning" `Quick
            test_a_token_that_never_expires_needs_no_warning
      ; Alcotest.test_case "an expiry with no way to renew is warned about"
            `Quick test_an_expiry_with_no_way_to_renew_is_warned_about
      ; Alcotest.test_case "a callback nobody is waiting on says so" `Quick
            test_a_callback_nobody_is_waiting_on_says_so
      ] )
  ]
