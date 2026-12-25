open Test_keeper_oauth_identity_fixture

let test_authorize_url_proves_the_verifier () =
  let provider = load_or_fail atlassian_toml in
  let pending = begin_for provider in
  let query = query_of pending.Keeper_oauth_flow.authorize_url in
  check str "response type" "code" (param query "response_type");
  check str "method" "S256" (param query "code_challenge_method");
  (* The challenge has to be this verifier's, or the provider will refuse the
     redemption with nothing on our side saying why. *)
  check str "challenge is the verifier's"
    (Pkce.s256 pending.Keeper_oauth_flow.verifier)
    (param query "code_challenge");
  check str "state is echoed back to us" pending.Keeper_oauth_flow.state
    (param query "state");
  (* RFC 8707: a token minted for this MCP server cannot be presented to
     another one. *)
  check str "the resource is named" "https://mcp.atlassian.com/v2/mcp"
    (param query "resource");
  check str "the server's own parameter rides along" "api.atlassian.com"
    (param query "audience");
  Alcotest.(check Alcotest.bool)
    "offline_access is asked for" true
    (List.mem "offline_access"
       (String.split_on_char ' ' (param query "scope")))

let test_a_server_that_names_no_scopes_is_asked_for_none () =
  (* Two of the servers this ships a declaration for publish no scopes at
     all. "scope=" is not an empty list, it is a malformed one, and a server
     is entitled to answer it with invalid_scope -- so the parameter is left
     out rather than sent empty. *)
  let provider = load_or_fail atlassian_toml in
  let discovered =
    { (discovered_atlassian ()) with
      Keeper_oauth_discovery.scopes_supported = []
    }
  in
  let pending =
    Keeper_oauth_flow.begin_authorization ~account:Keeper_oauth_account.default ~provider ~discovered
      ~client_id:"client-abc" ~scopes:[] ~redirect_uri
      ~keeper:"oauth-fixture"
  in
  let query = query_of pending.Keeper_oauth_flow.authorize_url in
  Alcotest.(check Alcotest.bool)
    "no scope parameter at all" false
    (List.mem_assoc "scope" query);
  (* Everything else still rides along, so this is an omission rather than a
     shorter URL. *)
  check str "the resource is still named" "https://mcp.atlassian.com/v2/mcp"
    (param query "resource")

let test_recorded_scopes_replace_the_published_ones () =
  (* Slack publishes thirty scopes and a workspace app declares a handful.
     Asking for the thirty is refused, and adding them to the app means a
     reinstall an admin has to approve again -- so what the operator recorded
     beside the client is what goes on the authorize call. *)
  let provider = load_or_fail atlassian_toml in
  let pending =
    Keeper_oauth_flow.begin_authorization ~account:Keeper_oauth_account.default ~provider
      ~discovered:(discovered_atlassian ())
      ~client_id:"client-abc"
      ~scopes:[ "channels:read"; "chat:write" ]
      ~redirect_uri ~keeper:"oauth-fixture"
  in
  let query = query_of pending.Keeper_oauth_flow.authorize_url in
  check str "only what was recorded" "channels:read chat:write"
    (param query "scope")

let test_two_exchanges_do_not_share_a_verifier () =
  let provider = load_or_fail atlassian_toml in
  let one = begin_for provider and two = begin_for provider in
  Alcotest.(check Alcotest.bool)
    "verifiers differ" false
    (String.equal one.Keeper_oauth_flow.verifier two.Keeper_oauth_flow.verifier);
  Alcotest.(check Alcotest.bool)
    "states differ" false
    (String.equal one.Keeper_oauth_flow.state two.Keeper_oauth_flow.state)

let test_authorize_url_with_existing_query_uses_ampersand () =
  let provider = load_or_fail atlassian_toml in
  let discovered =
    { (discovered_atlassian ()) with
      Keeper_oauth_discovery.authorize_url =
        https "https://mcp.ramp.com/oauth/authorize?auth_level=auto"
    }
  in
  let pending =
    Keeper_oauth_flow.begin_authorization ~account:Keeper_oauth_account.default ~provider ~discovered
      ~client_id:"client-abc" ~scopes:[] ~redirect_uri
      ~keeper:"oauth-fixture"
  in
  let url = pending.Keeper_oauth_flow.authorize_url in
  let question_count =
    String.fold_left (fun acc c -> if c = '?' then acc + 1 else acc) 0 url
  in
  Alcotest.(check int) "exactly one question mark in authorize URL" 1 question_count;
  let query = query_of url in
  check str "preserved existing query param" "auto" (param query "auth_level");
  check str "response type" "code" (param query "response_type")

let test_authorize_url_merges_query_dedups_resource_and_preserves_fragment () =
  let provider = load_or_fail atlassian_toml in
  let discovered =
    { (discovered_atlassian ()) with
      Keeper_oauth_discovery.authorize_url =
        https "https://mcp.ramp.com/oauth/authorize?tenant=acme&prompt=old&resource=https%3A%2F%2Fmcp.atlassian.com%2Fv2%2Fmcp#step%202"
    }
  in
  let pending =
    Keeper_oauth_flow.begin_authorization ~account:Keeper_oauth_account.default ~provider ~discovered
      ~client_id:"client-abc" ~scopes:[] ~redirect_uri ~keeper:"oauth-fixture"
  in
  let url = pending.Keeper_oauth_flow.authorize_url in
  let parsed = Uri.of_string url in
  let hash_idx =
    match String.index_opt url '#' with
    | Some idx -> idx
    | None -> Alcotest.failf "missing fragment in %s" url
  in
  let query_idx =
    match String.index_opt url '?' with
    | Some idx -> idx
    | None -> Alcotest.failf "missing query in %s" url
  in
  check Alcotest.bool "query precedes fragment" true (query_idx < hash_idx);
  check (Alcotest.option str) "fragment is preserved and decoded" (Some "step 2")
    (Uri.fragment parsed);
  check (Alcotest.option str) "existing non-conflicting param preserved" (Some "acme")
    (Uri.get_query_param parsed "tenant");
  let values_for key =
    List.filter_map
      (fun (k, vs) -> if String.equal k key then Some vs else None)
      (Uri.query parsed)
    |> List.concat
  in
  check (Alcotest.list str) "prompt overridden without duplicate" [ "consent" ]
    (values_for "prompt");
  check (Alcotest.list str) "identical resource deduplicated"
    [ "https://mcp.atlassian.com/v2/mcp" ]
    (values_for "resource")

(* masc's own prompt asks for consent, not for an account, so a Google login
   could land on the account the browser holds and a second Google account
   could not be picked. A prompt in a declaration replaces the one masc
   sends, so the URL has to carry exactly one, naming both. A declaration
   that does not read fails here: its group is unknown, and skipping it
   would let a broken Google file pass. *)
let test_google_logins_ask_which_account () =
  let google =
    List.filter_map
      (function
        | Keeper_oauth_declarations.Declared provider
          when String.equal provider.Keeper_oauth_provider.client_group "google" ->
            Some provider
        | Keeper_oauth_declarations.Declared _ -> None
        | Keeper_oauth_declarations.Unreadable { id; problem } ->
            Alcotest.failf "config/identity/%s.toml does not read: %s" id problem)
      (Keeper_oauth_declarations.all ())
  in
  (match google with
   | [] -> Alcotest.fail "no shipped declaration is in the google client group"
   | _ :: _ -> ());
  List.iter
    (fun provider ->
      (match provider.Keeper_oauth_provider.client_setup with
       | Some setup ->
         check (Alcotest.option str) "Google web client requested" (Some "web")
           (Uri.get_query_param (Uri.of_string setup.url) "clientType");
         check (Alcotest.option str) "agent client requested" (Some "true")
           (Uri.get_query_param (Uri.of_string setup.url) "isAgent");
         check (Alcotest.option str) "Workspace and Tasks MCP services requested"
           (Some "ws,wsmcp,tasksmcp") (Uri.get_query_param (Uri.of_string setup.url) "apis")
       | None -> Alcotest.fail "missing Google Workspace app guide");
      let query = query_of (begin_for provider).Keeper_oauth_flow.authorize_url in
      check str "request offline access" "offline" (param query "access_type");
      check
        Alcotest.(list string)
        (provider.Keeper_oauth_provider.id ^ " prompt")
        [ "select_account consent" ]
        (List.filter_map
           (fun (key, value) -> if String.equal key "prompt" then Some value else None)
           query))
    google

let complete_with _provider pending ~state ~answer =
  let post, seen = recording_post answer in
  let result =
    Keeper_oauth_flow.complete ~post ~discovered:(discovered_atlassian ())
      ~client_id:"client-abc" ~pending ~code:"the-code" ~state
      ~now:1000.0 ()
  in
  (result, seen)

let test_completion_sends_the_verifier_and_dates_the_expiry () =
  let provider = load_or_fail atlassian_toml in
  let pending = begin_for provider in
  let result, seen =
    complete_with provider pending ~state:pending.Keeper_oauth_flow.state
      ~answer:ok_answer
  in
  (match !seen with
  | None -> Alcotest.fail "the exchange sent nothing"
  | Some (url, _, body) ->
      check str "token endpoint" "https://auth.atlassian.com/oauth/token" url;
      Alcotest.(check Alcotest.bool)
        "the verifier is redeemed with the code" true
        (Str.string_match
           (Str.regexp (".*code_verifier=" ^ pending.Keeper_oauth_flow.verifier))
           body 0));
  match result with
  | Error err ->
      Alcotest.failf "exchange failed: %s"
        (Keeper_oauth_flow.exchange_error_to_string err)
  | Ok tokens ->
      check str "access token" "at-1" tokens.Keeper_oauth_flow.access_token;
      check (Alcotest.option str) "refresh token" (Some "rt-1")
        tokens.Keeper_oauth_flow.refresh_token;
      (* expires_in is relative to the moment it was read, so what is stored
         is the instant. A later reader should not have to know when the
         exchange happened. *)
      check (Alcotest.option (Alcotest.float 0.001)) "expiry is dated from now"
        (Some 4600.0) tokens.Keeper_oauth_flow.expires_at

let test_a_foreign_state_is_refused_before_anything_is_sent () =
  let provider = load_or_fail atlassian_toml in
  let pending = begin_for provider in
  let result, seen =
    complete_with provider pending ~state:"someone-elses-state" ~answer:ok_answer
  in
  Alcotest.(check Alcotest.bool) "nothing was sent" true (!seen = None);
  match result with
  | Error Keeper_oauth_flow.State_mismatch -> ()
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_flow.exchange_error_to_string other)
  | Ok _ -> Alcotest.fail "a code arriving under another state was redeemed"

let test_a_missing_refresh_token_is_carried_not_refused () =
  (* RFC 6749 5.1 makes both fields optional, so an answer without one is a
     shape rather than a failure to read it. What a Keeper can do with a
     credential it cannot renew is decided where it is stored; refusing here
     read to an operator as a parsing bug in masc. *)
  let provider = load_or_fail atlassian_toml in
  let pending = begin_for provider in
  let result, _ =
    complete_with provider pending ~state:pending.Keeper_oauth_flow.state
      ~answer:(Ok (200, {|{"access_token":"at-1","expires_in":3600}|}))
  in
  match result with
  | Ok tokens ->
      Alcotest.(check (option string))
        "no refresh token came back" None tokens.Keeper_oauth_flow.refresh_token;
      Alcotest.(check (option (float 0.001)))
        "the stated expiry is still dated from now" (Some 4600.0)
        tokens.Keeper_oauth_flow.expires_at
  | Error err ->
      Alcotest.failf "refused an answer it should carry: %s"
        (Keeper_oauth_flow.exchange_error_to_string err)

let test_an_answer_stating_no_expiry_is_carried () =
  (* Slack's token endpoint answers this way for an app without token
     rotation: an access token, no expiry, no refresh token. Measured
     2026-08-27 against a real login. *)
  let provider = load_or_fail atlassian_toml in
  let pending = begin_for provider in
  let result, _ =
    complete_with provider pending ~state:pending.Keeper_oauth_flow.state
      ~answer:(Ok (200, {|{"access_token":"at-1","token_type":"user"}|}))
  in
  match result with
  | Ok tokens ->
      Alcotest.(check string)
        "the access token is read" "at-1" tokens.Keeper_oauth_flow.access_token;
      Alcotest.(check (option (float 0.001)))
        "no moment was named" None tokens.Keeper_oauth_flow.expires_at;
      Alcotest.(check (option string))
        "and nothing to renew with" None tokens.Keeper_oauth_flow.refresh_token
  | Error err ->
      Alcotest.failf "refused a token that simply never expires: %s"
        (Keeper_oauth_flow.exchange_error_to_string err)

let test_a_refusal_keeps_the_providers_reason () =
  let provider = load_or_fail atlassian_toml in
  let pending = begin_for provider in
  let result, _ =
    complete_with provider pending ~state:pending.Keeper_oauth_flow.state
      ~answer:(Ok (400, {|{"error":"invalid_grant"}|}))
  in
  match result with
  | Error (Keeper_oauth_flow.Provider_rejected { status; body }) ->
      Alcotest.(check int) "status" 400 status;
      Alcotest.(check Alcotest.bool) "the reason survives" true
        (Str.string_match (Str.regexp ".*invalid_grant") body 0)
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_flow.exchange_error_to_string other)
  | Ok _ -> Alcotest.fail "a 400 was read as success"

let test_a_refusal_inside_a_200_is_still_a_refusal () =
  (* Measured 2026-08-27: Slack's token endpoint answers a rejected code with
     HTTP 200 and {"ok":false,"error":"invalid_code"}. Reading the status
     alone files that under "the answer cannot be read", which sends an
     operator looking for a parsing bug instead of at the reason the server
     gave them. *)
  let provider = load_or_fail atlassian_toml in
  let pending = begin_for provider in
  let result, _ =
    complete_with provider pending ~state:pending.Keeper_oauth_flow.state
      ~answer:(Ok (200, {|{"ok":false,"error":"invalid_code"}|}))
  in
  match result with
  | Error (Keeper_oauth_flow.Provider_rejected { status; body }) ->
      Alcotest.(check int) "the status it actually sent" 200 status;
      Alcotest.(check Alcotest.bool) "the reason survives" true
        (Str.string_match (Str.regexp ".*invalid_code") body 0)
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_flow.exchange_error_to_string other)
  | Ok _ -> Alcotest.fail "a refusal was read as success"

let test_an_empty_error_member_is_not_a_refusal () =
  (* The member has to say something. An empty one is a provider filling in
     a field, not refusing, and reading it as a refusal would throw away a
     token that was issued. *)
  let provider = load_or_fail atlassian_toml in
  let pending = begin_for provider in
  let result, _ =
    complete_with provider pending ~state:pending.Keeper_oauth_flow.state
      ~answer:
        (Ok
           ( 200,
             {|{"access_token":"at-1","refresh_token":"rt-1","expires_in":3600,"error":""}|}
           ))
  in
  match result with
  | Ok tokens -> check str "the token came through" "at-1"
                   tokens.Keeper_oauth_flow.access_token
  | Error other ->
      Alcotest.failf "a usable answer was refused: %s"
        (Keeper_oauth_flow.exchange_error_to_string other)

let test_an_answer_without_expiry_is_not_guessed () =
  let provider = load_or_fail atlassian_toml in
  let pending = begin_for provider in
  let result, _ =
    complete_with provider pending ~state:pending.Keeper_oauth_flow.state
      ~answer:(Ok (200, {|{"access_token":"at-1","refresh_token":"rt-1"}|}))
  in
  (* Still the point of this test: no moment is made up. What changed is
     where that shows -- an absent expiry rather than a refusal, so a token
     the provider means to last is not read as an unreadable answer. *)
  match result with
  | Ok tokens ->
      Alcotest.(check (option (float 0.001)))
        "no expiry was invented" None tokens.Keeper_oauth_flow.expires_at;
      Alcotest.(check (option string))
        "and the refresh token it did carry is kept" (Some "rt-1")
        tokens.Keeper_oauth_flow.refresh_token
  | Error err ->
      Alcotest.failf "refused instead of carrying the absence: %s"
        (Keeper_oauth_flow.exchange_error_to_string err)

let test_refresh_asks_for_a_refresh_grant () =
  let post, seen = recording_post ok_answer in
  let result =
    Keeper_oauth_flow.refresh ~post ~discovered:(discovered_atlassian ())
      ~client_id:"client-abc" ~refresh_token:"rt-0" ~now:1000.0 ()
  in
  (match !seen with
  | None -> Alcotest.fail "the refresh sent nothing"
  | Some (_, _, body) ->
      Alcotest.(check Alcotest.bool)
        "grant type" true
        (Str.string_match (Str.regexp ".*grant_type=refresh_token") body 0);
      Alcotest.(check Alcotest.bool)
        "the spent token is presented" true
        (Str.string_match (Str.regexp ".*refresh_token=rt-0") body 0));
  match result with
  | Ok tokens ->
      (* A provider that rotates gives a new one back, and the caller has to
         store it: the one just used may already be spent. *)
      check (Alcotest.option str) "the rotated token is returned" (Some "rt-1")
        tokens.Keeper_oauth_flow.refresh_token
  | Error err ->
      Alcotest.failf "refresh failed: %s"
        (Keeper_oauth_flow.exchange_error_to_string err)

let test_renewal_window_opens_before_expiry () =
  let provider = load_or_fail atlassian_toml in
  (* renew_before_sec = 600 *)
  Alcotest.(check Alcotest.bool)
    "outside the window" false
    (Keeper_oauth_flow.needs_renewal ~provider ~expires_at:2000.0 ~now:1000.0);
  Alcotest.(check Alcotest.bool)
    "exactly at the window" true
    (Keeper_oauth_flow.needs_renewal ~provider ~expires_at:1600.0 ~now:1000.0);
  Alcotest.(check Alcotest.bool)
    "already expired" true
    (Keeper_oauth_flow.needs_renewal ~provider ~expires_at:900.0 ~now:1000.0)

let test_client_secret_basic_registration_and_token_auth () =
  let module Registration = Keeper_oauth_registration in
  let module Provider = Keeper_oauth_provider in
  let module Flow = Keeper_oauth_flow in
  let basic_provider =
    load_or_fail
      ({|oauth.token_endpoint_auth_method = "client_secret_basic"|} ^ "\n" ^ atlassian_toml)
  in
  (* Registration with Client_secret_basic advertises "client_secret_basic" and requires a secret. *)
  let reg_seen = ref None in
  let reg_post body ~url:_ ~headers:_ ~body:payload =
    reg_seen := Some payload;
    Ok (201, body)
  in
  (match
     Registration.register ~post:(reg_post {|{"client_id":"only-id"}|})
       ~oauth:basic_provider.Provider.oauth ~application_type:Native
       ~registration_url:(https "https://auth.example.com/register")
       ~client_name:"MASC" ~redirect_uri ()
   with
   | Error (Registration.Malformed _) -> ()
   | Error other -> Alcotest.fail (Registration.error_to_string other)
   | Ok _ -> Alcotest.fail "client_secret_basic accepted registration without a secret");
  (match !reg_seen with
   | Some payload ->
     let json = Yojson.Safe.from_string payload in
     check str "advertised auth method" "client_secret_basic"
       (Yojson.Safe.Util.(member "token_endpoint_auth_method" json |> to_string))
   | None -> Alcotest.fail "registration never posted");
  (* Flow.complete / refresh / revoke send RFC 6749 §2.3.1 Basic header and omit credentials from body. *)
  let client_id = "id:with/colon" in
  let client_secret = "sec ret+1" in
  let expected_auth = "Basic aWQlM0F3aXRoJTJGY29sb246c2VjK3JldCUyQjE=" in
  let discovered_basic_only =
    { (discovered_atlassian ()) with
      Keeper_oauth_discovery.token_endpoint_auth_methods_supported = [ "client_secret_basic" ]
    }
  in
  check Alcotest.bool "auto-negotiates client_secret_basic when server omits post" true
    (Flow.select_token_auth_method ~discovered:discovered_basic_only
       ~client_secret:(Some client_secret) ()
     = Provider.Client_secret_basic);
  let pending = begin_for basic_provider in
  let post, seen = recording_post ok_answer in
  (match
     Flow.complete ~post ~discovered:discovered_basic_only ~client_id ~client_secret
       ~pending ~code:"c1" ~state:pending.Flow.state ~now:100.0 ()
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Flow.exchange_error_to_string err));
  (match !seen with
   | None -> Alcotest.fail "complete sent nothing"
   | Some (_, headers, body) ->
     check (Alcotest.option str) "Authorization Basic header" (Some expected_auth)
       (List.assoc_opt "Authorization" headers);
     let form = query_of ("?" ^ body) in
     check Alcotest.bool "client_id omitted from form body" false
       (List.mem_assoc "client_id" form);
     check Alcotest.bool "client_secret omitted from form body" false
       (List.mem_assoc "client_secret" form));
  let rpost, rseen = recording_post (Ok (200, "{}")) in
  (match
     Flow.revoke ~post:rpost ~client_secret ~auth_method:Provider.Client_secret_basic
       ~url:(https "https://auth.example.com/revoke") ~client_id ~token:"rt-1"
       ~token_type_hint:"refresh_token" ()
   with
   | Ok () -> ()
   | Error err -> Alcotest.fail (Flow.revoke_error_to_string err));
  (match !rseen with
   | None -> Alcotest.fail "revoke sent nothing"
   | Some (_, headers, body) ->
     check (Alcotest.option str) "revoke Authorization Basic header" (Some expected_auth)
       (List.assoc_opt "Authorization" headers);
     let form = query_of ("?" ^ body) in
     check Alcotest.bool "revoke omits client_id from form body" false
       (List.mem_assoc "client_id" form);
     check Alcotest.bool "revoke omits client_secret from form body" false
       (List.mem_assoc "client_secret" form));
  (* Flow.refresh honors explicit Client_secret_basic even when server advertises both methods. *)
  let discovered_both =
    { (discovered_atlassian ()) with
      Keeper_oauth_discovery.token_endpoint_auth_methods_supported =
        [ "client_secret_basic"; "client_secret_post" ]
    }
  in
  let rf_post, rf_seen = recording_post ok_answer in
  (match
     Flow.refresh ~post:rf_post ~client_secret ~auth_method:Provider.Client_secret_basic
       ~discovered:discovered_both ~client_id ~refresh_token:"rt-1" ~now:200.0 ()
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Flow.exchange_error_to_string err));
  match !rf_seen with
  | None -> Alcotest.fail "refresh sent nothing"
  | Some (_, headers, body) ->
    check (Alcotest.option str) "refresh Authorization Basic header" (Some expected_auth)
      (List.assoc_opt "Authorization" headers);
    let form = query_of ("?" ^ body) in
    check Alcotest.bool "refresh omits client_id from form body" false
      (List.mem_assoc "client_id" form);
    check Alcotest.bool "refresh omits client_secret from form body" false
      (List.mem_assoc "client_secret" form)

let test_token_error_parsing_sanitization_and_guidance () =
  let module Flow = Keeper_oauth_flow in
  let ic =
    Flow.parse_token_error_body
      {|{"error":"invalid_client","error_description":"Unknown\u001b[31m client"}|}
  in
  check Alcotest.bool "invalid_client parsed" true
    (ic.Flow.oauth_error = Some Flow.Invalid_client);
  check (Alcotest.option str) "ESC stripped from error_description"
    (Some "Unknown[31m client") ic.Flow.description;
  check Alcotest.bool "is_invalid_client true" true
    (Flow.is_invalid_client
       (Flow.Provider_rejected { status = 400; body = {|{"error":"invalid_client"}|} }));
  check Alcotest.bool "is_invalid_client false for invalid_grant" false
    (Flow.is_invalid_client
       (Flow.Provider_rejected { status = 400; body = {|{"error":"invalid_grant"}|} }));
  let rendered_ic =
    Flow.exchange_error_to_string
      (Flow.Provider_rejected
         { status = 401
         ; body = {|{"error":"invalid_client","error_description":"bad credentials"}|}
         })
  in
  check Alcotest.bool "invalid_client mentions error and guidance" true
    (Str.string_match (Str.regexp ".*invalid_client.*bad credentials.*") rendered_ic 0);
  let waf_html =
    "<html><head><style>body{color:red}</style><script>alert('noise')</script></head>\
     <body><h1>Access\x07 \u{202E}Denied</h1><p>Blocked by WAF</p><div class=\"cut"
  in
  let rendered_waf =
    Flow.exchange_error_to_string (Flow.Provider_rejected { status = 403; body = waf_html })
  in
  check Alcotest.bool "HTML tags stripped" false (String.contains rendered_waf '<');
  check Alcotest.bool "control byte stripped" false (String.contains rendered_waf '\x07');
  check Alcotest.bool "style body omitted" false
    (Str.string_match (Str.regexp ".*color:red.*") rendered_waf 0);
  check Alcotest.bool "script body omitted" false
    (Str.string_match (Str.regexp ".*alert.*") rendered_waf 0);
  check Alcotest.bool "visible error message kept" true
    (Str.string_match (Str.regexp ".*Blocked by WAF.*") rendered_waf 0);
  check Alcotest.bool "WAF guidance included for non-JSON 403" true
    (Str.string_match (Str.regexp ".*WAF.*") rendered_waf 0);
  let oversized = String.make 400 'a' ^ "\xff" in
  let parsed_big = Flow.parse_token_error_body oversized in
  check Alcotest.bool "oversized body truncated with ellipsis" true
    (String.ends_with ~suffix:"..." parsed_big.Flow.raw_summary
     && String.length parsed_big.Flow.raw_summary <= 243)

let test_rfc9207_callback_iss_verification () =
  let module Flow = Keeper_oauth_flow in
  let provider = load_or_fail atlassian_toml in
  let pending = begin_for provider in
  let discovered_with_iss =
    { (discovered_atlassian ()) with Keeper_oauth_discovery.iss_parameter_supported = true }
  in
  let discovered_without_iss =
    { (discovered_atlassian ()) with Keeper_oauth_discovery.iss_parameter_supported = false }
  in
  (* Mismatched iss is rejected BEFORE posting to the token endpoint. *)
  let post, seen = recording_post ok_answer in
  (match
     Flow.complete ~post ~discovered:discovered_with_iss ~client_id:"c1" ~pending
       ~code:"code" ~state:pending.Flow.state ~iss:"https://evil.example.com" ~now:10.0 ()
   with
   | Error (Flow.Issuer_mismatch { expected; actual }) ->
     check str "expected issuer" discovered_with_iss.Keeper_oauth_discovery.issuer expected;
     check str "actual issuer" "https://evil.example.com" actual;
     check Alcotest.bool "nothing posted on iss mismatch" true (!seen = None)
   | Error other -> Alcotest.fail (Flow.exchange_error_to_string other)
   | Ok _ -> Alcotest.fail "accepted mismatched RFC 9207 iss");
  (* RFC 9207 §2.4: present empty/blank iss MUST be rejected as Issuer_mismatch, even when
     allow_missing_iss = true or iss_parameter_supported = false. *)
  List.iter
    (fun (label, discovered, allow_missing_iss, blank_iss) ->
      let p, s = recording_post ok_answer in
      match
        Flow.complete ~post:p ~discovered ~client_id:"c1" ~pending ~code:"code"
          ~state:pending.Flow.state ~iss:blank_iss ~allow_missing_iss ~now:10.0 ()
      with
      | Error (Flow.Issuer_mismatch _) ->
        check Alcotest.bool (label ^ ": nothing posted") true (!s = None)
      | Error other -> Alcotest.failf "%s: wrong error %s" label (Flow.exchange_error_to_string other)
      | Ok _ -> Alcotest.failf "%s: blank iss was accepted" label)
    [ "empty with allow_missing_iss", discovered_with_iss, true, ""
    ; "blank with allow_missing_iss", discovered_with_iss, true, "   "
    ; "empty without iss_parameter_supported", discovered_without_iss, false, ""
    ; "blank without iss_parameter_supported", discovered_without_iss, false, "  "
    ];
  (* Missing iss when advertised is rejected when allow_missing_iss = false. *)
  let post2, seen2 = recording_post ok_answer in
  (match
     Flow.complete ~post:post2 ~discovered:discovered_with_iss ~client_id:"c1" ~pending
       ~code:"code" ~state:pending.Flow.state ~allow_missing_iss:false ~now:10.0 ()
   with
   | Error (Flow.Missing_issuer expected) ->
     check str "names missing issuer" discovered_with_iss.Keeper_oauth_discovery.issuer expected;
     check Alcotest.bool "nothing posted on missing iss" true (!seen2 = None)
   | Error other -> Alcotest.fail (Flow.exchange_error_to_string other)
   | Ok _ -> Alcotest.fail "accepted missing iss when server advertised RFC 9207");
  (* allow_missing_iss = true accepts omitted iss, but STILL rejects a mismatched iss. *)
  let post3, _ = recording_post ok_answer in
  (match
     Flow.complete ~post:post3 ~discovered:discovered_with_iss ~client_id:"c1" ~pending
       ~code:"code" ~state:pending.Flow.state ~allow_missing_iss:true ~now:10.0 ()
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Flow.exchange_error_to_string err));
  let post4, seen4 = recording_post ok_answer in
  (match
     Flow.complete ~post:post4 ~discovered:discovered_with_iss ~client_id:"c1" ~pending
       ~code:"code" ~state:pending.Flow.state ~iss:"https://wrong.example.com"
       ~allow_missing_iss:true ~now:10.0 ()
   with
   | Error (Flow.Issuer_mismatch _) ->
     check Alcotest.bool "present mismatch still rejected even when allow_missing_iss=true" true
       (!seen4 = None)
   | Error other -> Alcotest.fail (Flow.exchange_error_to_string other)
   | Ok _ -> Alcotest.fail "allow_missing_iss bypassed mismatched iss");
  (* Entra {tenantid} template matches concrete tenant GUID iss, and rejects non-default port,
     encoded traversal, and meta-tenants. *)
  let entra_discovered =
    { discovered_with_iss with
      Keeper_oauth_discovery.issuer = "https://login.microsoftonline.com/{tenantid}/v2.0"
    }
  in
  let post5, _ = recording_post ok_answer in
  (match
     Flow.complete ~post:post5 ~discovered:entra_discovered ~client_id:"c1" ~pending
       ~code:"code" ~state:pending.Flow.state
       ~iss:"https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/v2.0"
       ~now:10.0 ()
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Flow.exchange_error_to_string err));
  List.iter
    (fun bad_entra ->
      let p, _ = recording_post ok_answer in
      match
        Flow.complete ~post:p ~discovered:entra_discovered ~client_id:"c1" ~pending
          ~code:"code" ~state:pending.Flow.state ~iss:bad_entra ~now:10.0 ()
      with
      | Error (Flow.Issuer_mismatch _) -> ()
      | Error other -> Alcotest.fail (Flow.exchange_error_to_string other)
      | Ok _ -> Alcotest.failf "accepted bad Entra tenant iss: %s" bad_entra)
    [ "https://login.microsoftonline.com:8443/11111111-2222-3333-4444-555555555555/v2.0"
    ; "https://login.microsoftonline.com/foo%2Fbar/v2.0"
    ; "https://login.microsoftonline.com/common/v2.0"
    ; "https://login.microsoftonline.com/organizations/v2.0"
    ; "https://login.microsoftonline.com/consumers/v2.0"
    ]

let suites =
  [ ( "authorize"
    , [ Alcotest.test_case "the challenge proves the verifier" `Quick
            test_authorize_url_proves_the_verifier
      ; Alcotest.test_case "a server naming no scopes is asked for none"
            `Quick test_a_server_that_names_no_scopes_is_asked_for_none
      ; Alcotest.test_case "recorded scopes replace the published ones"
            `Quick test_recorded_scopes_replace_the_published_ones
      ; Alcotest.test_case "two exchanges share nothing" `Quick
            test_two_exchanges_do_not_share_a_verifier
      ; Alcotest.test_case "existing query parameters preserve separator"
            `Quick test_authorize_url_with_existing_query_uses_ampersand
      ; Alcotest.test_case "merges query params, deduplicates resource, preserves fragment"
            `Quick test_authorize_url_merges_query_dedups_resource_and_preserves_fragment
      ; Alcotest.test_case "Google logins ask which account" `Quick
            test_google_logins_ask_which_account
      ] )
  ; ( "exchange"
    , [ Alcotest.test_case "redeems the verifier and dates the expiry" `Quick
            test_completion_sends_the_verifier_and_dates_the_expiry
      ; Alcotest.test_case "refuses a foreign state before sending" `Quick
            test_a_foreign_state_is_refused_before_anything_is_sent
      ; Alcotest.test_case "carries a missing refresh token" `Quick
            test_a_missing_refresh_token_is_carried_not_refused
      ; Alcotest.test_case "carries an answer stating no expiry" `Quick
            test_an_answer_stating_no_expiry_is_carried
      ; Alcotest.test_case "keeps the provider's reason" `Quick
            test_a_refusal_keeps_the_providers_reason
      ; Alcotest.test_case "a refusal inside a 200 is still a refusal" `Quick
            test_a_refusal_inside_a_200_is_still_a_refusal
      ; Alcotest.test_case "an empty error member is not a refusal" `Quick
            test_an_empty_error_member_is_not_a_refusal
      ; Alcotest.test_case "does not invent an expiry" `Quick
            test_an_answer_without_expiry_is_not_guessed
      ; Alcotest.test_case "refresh asks for a refresh grant" `Quick
            test_refresh_asks_for_a_refresh_grant
      ; Alcotest.test_case "the renewal window opens before expiry" `Quick
            test_renewal_window_opens_before_expiry
      ; Alcotest.test_case "client_secret_basic registration, Basic header, and auto-negotiation"
            `Quick test_client_secret_basic_registration_and_token_auth
      ; Alcotest.test_case "token error parsing, HTML/control sanitization, and guidance"
            `Quick test_token_error_parsing_sanitization_and_guidance
      ; Alcotest.test_case "RFC 9207 callback iss verification and allow_missing_iss"
            `Quick test_rfc9207_callback_iss_verification
      ] )
  ]
