open Test_keeper_oauth_identity_fixture

let test_discovery_reads_both_hops () =
  let get, asked =
    recorded_get ~expect_first:protected_resource_url
      ~expect_second:authorization_server_url
  in
  match Keeper_oauth_discovery.discover ~get ~ask:no_header
    ~mcp_url:atlassian_mcp_url () with
  | Error err ->
      Alcotest.failf "discovery failed: %s"
        (Keeper_oauth_discovery.error_to_string err)
  | Ok found ->
      (* RFC 9728 puts the well-known segment between origin and path.
         Appending happens to work on this server, which is why the order is
         worth pinning rather than discovering on one where it does not. *)
      Alcotest.(check (list string))
        "both hops, in the RFC's URL shape"
        [ protected_resource_url; authorization_server_url ]
        (List.rev !asked);
      check str "authorize" "https://auth.atlassian.com/authorize"
        (found.Keeper_oauth_discovery.authorize_url :> string);
      check str "token" "https://auth.atlassian.com/oauth/token"
        (found.Keeper_oauth_discovery.token_url :> string);
      Alcotest.(check Alcotest.bool)
        "S256 is offered" true found.Keeper_oauth_discovery.supports_pkce_s256;
      check Alcotest.bool "the issuer supports public client metadata" true
        found.Keeper_oauth_discovery.supports_public_cimd;
      Alcotest.(check Alcotest.bool)
        "dynamic registration is offered" true
        (Keeper_oauth_discovery.takes_registrations found);
      Alcotest.(check Alcotest.bool)
        "Jira scopes are published" true
        (List.mem "write:jira:agent-interface" found.Keeper_oauth_discovery.scopes_supported)

(* ── where the metadata is ───────────────────────────────────────────── *)

(* A server that publishes its metadata where only its 401 header says:
   below the MCP path, not at either place RFC 9728 lets a client compute
   (the path-qualified well-known URL, or the origin root that
   [fetch_with_root_fallback] tries after it). Only a location read out of
   the header reaches it, so an [Ok] here means the header was read, and a
   [Not_published] on the computed URL means it was not. A fixture that
   published at the origin root could not tell those two apart: the root
   fallback reaches it whether or not the header was read. *)
let named_only_metadata = "https://mcp.example.com/mcp/.well-known/oauth-protected-resource"

let named_only_get ~url =
  if String.equal url named_only_metadata then
    Ok (200, {|{"resource":"https://mcp.example.com","authorization_servers":["https://as.example.com"]}|})
  else if
    String.equal url "https://as.example.com/.well-known/oauth-authorization-server"
  then
    Ok
      ( 200,
        {|{"issuer":"https://as.example.com","authorization_endpoint":"https://as.example.com/authorize","token_endpoint":"https://as.example.com/token","code_challenge_methods_supported":["S256"],"token_endpoint_auth_methods_supported":["none"]}|}
      )
  else Ok (404, "not found")

let says ~header = fun ~url:_ -> Keeper_oauth_discovery.Answered [ ("WWW-Authenticate", header) ]

let test_the_server_says_where_its_metadata_is () =
  match
    Keeper_oauth_discovery.discover ~get:named_only_get
      ~ask:
        (says
           ~header:
             (Printf.sprintf {|Bearer realm="OAuth", resource_metadata="%s", error="invalid_token"|}
                named_only_metadata))
      ~mcp_url:"https://mcp.example.com/mcp" ()
  with
  | Ok found ->
      check str "the resource it named" "https://mcp.example.com"
        found.Keeper_oauth_discovery.resource
  | Error err ->
      Alcotest.failf
        "the computed URL was used even though the server named one: %s"
        (Keeper_oauth_discovery.error_to_string err)

let test_no_header_falls_back_to_the_computed_url () =
  (* Nine of the servers measured send no such header, so the computed URL
     is not a fallback for broken servers; it is the other half. *)
  match
    Keeper_oauth_discovery.discover ~get:named_only_get ~ask:no_header
      ~mcp_url:"https://mcp.example.com/mcp" ()
  with
  | Error (Keeper_oauth_discovery.Not_published { url; _ }) ->
      check str "asked where RFC 9728 puts it"
        "https://mcp.example.com/.well-known/oauth-protected-resource/mcp" url
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_discovery.error_to_string other)
  | Ok _ -> Alcotest.fail "the origin document answered a path-qualified ask"

let test_a_plaintext_location_is_not_followed () =
  (* The answer decides where a token comes from. One fetched over http
     could be replaced on the way, so it is dropped and the computed URL
     stands. *)
  match
    Keeper_oauth_discovery.discover ~get:named_only_get
      ~ask:
        (says
           ~header:
             {|Bearer resource_metadata="http://mcp.example.com/.well-known/oauth-protected-resource"|})
      ~mcp_url:"https://mcp.example.com/mcp" ()
  with
  | Error (Keeper_oauth_discovery.Not_published { url; _ }) ->
      check str "the computed URL was used instead"
        "https://mcp.example.com/.well-known/oauth-protected-resource/mcp" url
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_discovery.error_to_string other)
  | Ok _ -> Alcotest.fail "a plaintext metadata location was followed"

let test_a_header_without_the_parameter_is_not_a_location () =
  match
    Keeper_oauth_discovery.discover ~get:named_only_get
      ~ask:(says ~header:{|Bearer realm="OAuth", error="invalid_token"|})
      ~mcp_url:"https://mcp.example.com/mcp" ()
  with
  | Error (Keeper_oauth_discovery.Not_published { url; _ }) ->
      check str "the computed URL was used instead"
        "https://mcp.example.com/.well-known/oauth-protected-resource/mcp" url
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_discovery.error_to_string other)
  | Ok _ -> Alcotest.fail "a header with no location was read as one"

(* The header is read by RFC 9110's grammar, so where the value sits and how
   it is written are the grammar's business, not a search for its letters.
   Each case below is one thing a search got wrong. *)

let discover_with ~ask =
  Keeper_oauth_discovery.discover ~get:named_only_get ~ask
    ~mcp_url:"https://mcp.example.com/mcp" ()

let the_named_location_is_read ~header ~ask =
  match discover_with ~ask with
  | Ok found ->
      check str "the resource it named" "https://mcp.example.com"
        found.Keeper_oauth_discovery.resource
  | Error err ->
      Alcotest.failf "the location in %S was not read: %s" header
        (Keeper_oauth_discovery.error_to_string err)

let the_computed_url_stands ~header ~ask =
  match discover_with ~ask with
  | Error (Keeper_oauth_discovery.Not_published { url; _ }) ->
      check str "the computed URL was used instead" computed_url url
  | Error other ->
      Alcotest.failf "wrong refusal for %S: %s" header
        (Keeper_oauth_discovery.error_to_string other)
  | Ok _ -> Alcotest.failf "a location was read out of %S" header

let named header = the_named_location_is_read ~header ~ask:(says ~header)

let computed header = the_computed_url_stands ~header ~ask:(says ~header)

let test_a_token_value_is_read_as_a_token () =
  (* auth-param allows a value as a bare token; error carries one here and
     the location beside it is still found. *)
  named
    (Printf.sprintf {|Bearer error=invalid_token, resource_metadata="%s"|}
       named_only_metadata)

let test_an_unquoted_url_is_not_a_token () =
  (* RFC 9110 5.6.2: a token is 1*tchar, and neither the colon nor the slash
     is a tchar, so a URL can only travel quoted. Unquoted, the header is
     not one the grammar covers, and the computed URL stands. *)
  let header = Printf.sprintf "Bearer resource_metadata=%s" named_only_metadata in
  (match Masc_http_client.Www_authenticate.parse header with
  | Error (Masc_http_client.Www_authenticate.Expected_delimiter at) ->
      Alcotest.(check int) "stops at the colon after the scheme"
        (String.length "Bearer resource_metadata=https") at
  | Error other ->
      Alcotest.failf "stopped for another reason: %s"
        (Masc_http_client.Www_authenticate.fault_to_string other)
  | Ok _ -> Alcotest.fail "an unquoted URL was read as a token");
  computed header

let test_a_quoted_pair_in_the_location_is_unescaped () =
  (* RFC 9110 5.6.4: a recipient handles a quoted-pair as the octet it
     escapes. *)
  named
    {|Bearer resource_metadata="https://mcp.example.com/mcp/.well-known/oauth\-protected\-resource"|}

let test_the_same_letters_inside_another_value_are_not_the_location () =
  (* The text of the parameter sits inside error_description's quoted
     value. A search found it there; the grammar keeps it there. *)
  computed
    (Printf.sprintf
       {|Bearer error="invalid_token", error_description="see resource_metadata=\"%s\""|}
       named_only_metadata)

let test_a_decoy_before_the_parameter_does_not_shadow_it () =
  named
    (Printf.sprintf
       {|Bearer error_description="resource_metadata=\"https://evil.example.com/\"", resource_metadata="%s"|}
       named_only_metadata)

let test_a_location_under_another_scheme_is_not_read () =
  (* This client presents a bearer token, so the Bearer challenge is the
     one answering it. *)
  computed (Printf.sprintf {|DPoP resource_metadata="%s"|} named_only_metadata)

let test_the_bearer_challenge_may_come_second () =
  named
    (Printf.sprintf {|Basic realm="ops", Bearer resource_metadata="%s"|}
       named_only_metadata)

let test_scheme_and_parameter_name_carry_no_case () =
  (* RFC 9110 11.1: both are case-insensitive. *)
  named (Printf.sprintf {|bearer RESOURCE_METADATA="%s"|} named_only_metadata)

let test_a_later_header_may_carry_the_location () =
  (* Each WWW-Authenticate header is its own challenge list; the first
     Bearer challenge naming the location wins, whichever header it is in. *)
  let second = Printf.sprintf {|Bearer resource_metadata="%s"|} named_only_metadata in
  the_named_location_is_read ~header:second ~ask:(fun ~url:_ ->
      Keeper_oauth_discovery.Answered
        [ ("WWW-Authenticate", {|Basic realm="ops"|}); ("www-authenticate", second) ])

let test_a_malformed_header_names_nothing () =
  (* An unterminated quote is not a header the grammar covers. The parser
     says where it stopped; discovery treats the header as naming nothing
     and the computed URL stands. *)
  let header = Printf.sprintf {|Bearer resource_metadata="%s|} named_only_metadata in
  (match Masc_http_client.Www_authenticate.parse header with
  | Error (Masc_http_client.Www_authenticate.Unterminated_quoted_string _) -> ()
  | Error other ->
      Alcotest.failf "stopped for another reason: %s"
        (Masc_http_client.Www_authenticate.fault_to_string other)
  | Ok _ -> Alcotest.fail "an unterminated quote was read as a header");
  computed header

(* ── the challenge grammar itself ────────────────────────────────────── *)

module Www = Masc_http_client.Www_authenticate

let challenge_to_string (challenge : Www.challenge) =
  match challenge.Www.credentials with
  | Www.Token68 text -> Printf.sprintf "%s token68=%S" challenge.Www.scheme text
  | Www.Params params ->
      Printf.sprintf "%s [%s]" challenge.Www.scheme
        (String.concat "; "
           (List.map (fun (key, text) -> Printf.sprintf "%s=%S" key text) params))

let challenges =
  Alcotest.testable
    (fun fmt found ->
      Format.pp_print_string fmt
        (String.concat " | " (List.map challenge_to_string found)))
    (List.equal (fun (a : Www.challenge) b -> a = b))

let fault =
  Alcotest.testable
    (fun fmt found -> Format.pp_print_string fmt (Www.fault_to_string found))
    (fun (a : Www.fault) b -> a = b)

let parsed = Alcotest.result challenges fault

let rfc_9728_location =
  "https://resource.example.com/.well-known/oauth-protected-resource"

let test_the_rfc_9728_example_is_one_bearer_challenge () =
  (* RFC 9728 5.1, the example response, with its line folding undone. *)
  let header = Printf.sprintf {|Bearer resource_metadata="%s"|} rfc_9728_location in
  check parsed "one challenge, one parameter"
    (Ok
       [ { Www.scheme = "Bearer";
           credentials = Www.Params [ ("resource_metadata", rfc_9728_location) ] } ])
    (Www.parse header);
  check (Alcotest.option str) "and it is the location" (Some rfc_9728_location)
    (Www.resource_metadata_of_headers [ ("WWW-Authenticate", header) ])

let test_a_malformed_header_names_no_location () =
  (* The policy [location_of_parsed] states: a value the grammar rejects
     names no location, the same answer an absent header gives. Both callers
     then take the computed well-known URL. The values below stop the grammar
     in different places -- empty, a parameter with no scheme before it, an
     unterminated quoted string, a challenge holding both forms -- so a change
     to the parser cannot quietly turn one of them into a location. *)
  List.iter
    (fun value ->
      check Alcotest.bool ("the grammar rejects: " ^ value) true
        (Result.is_error (Www.parse value));
      check (Alcotest.option str) ("and so it names no location: " ^ value) None
        (Www.resource_metadata_of_headers [ ("WWW-Authenticate", value) ]))
    [ "";
      " , ";
      {|resource_metadata="https://example.test/x"|};
      {|Bearer resource_metadata="https://example.test/x|};
      {|Bearer token68 resource_metadata="https://example.test/x"|}
    ]

let test_the_rfc_9110_example_is_two_challenges () =
  (* RFC 9110 11.6.1's own example: a quoted-pair inside a value, and a
     second challenge that begins where a bare token follows a comma. *)
  check parsed "Newauth then Basic"
    (Ok
       [ { Www.scheme = "Newauth";
           credentials =
             Www.Params
               [ ("realm", "apps"); ("type", "1"); ("title", {|Login to "apps"|}) ] };
         { Www.scheme = "Basic"; credentials = Www.Params [ ("realm", "simple") ] } ])
    (Www.parse {|Newauth realm="apps", type=1, title="Login to \"apps\"", Basic realm="simple"|})

let test_a_token68_fills_its_challenge () =
  check parsed "token68 with padding, then a second challenge"
    (Ok
       [ { Www.scheme = "Negotiate"; credentials = Www.Token68 "YWJj==" };
         { Www.scheme = "Bearer"; credentials = Www.Params [ ("realm", "x") ] } ])
    (Www.parse {|Negotiate YWJj==, Bearer realm=x|});
  (* A lone name with one equals sign is a token68 with its padding; only a
     value after the sign makes it a parameter. *)
  check parsed "a name and an equals sign alone"
    (Ok [ { Www.scheme = "Bearer"; credentials = Www.Token68 "realm=" } ])
    (Www.parse {|Bearer realm=|})

let test_empty_elements_and_whitespace_are_passed_over () =
  (* RFC 9110 5.6.1.2: a recipient accepts empty list elements and OWS
     around the commas; BWS around the equals sign is 11.2. *)
  check parsed "the recipient list rule"
    (Ok
       [ { Www.scheme = "Bearer"; credentials = Www.Params [ ("realm", "x") ] };
         { Www.scheme = "Basic"; credentials = Www.Params [] } ])
    (Www.parse {| , Bearer realm = "x" ,, Basic , |})

let test_where_the_grammar_stops_is_named () =
  List.iter
    (fun (value, stop) -> check parsed value (Error stop) (Www.parse value))
    [ ("", Www.No_challenge);
      (" , ", Www.No_challenge);
      ({|realm="x"|}, Www.Param_before_scheme 0);
      ({|Bearer realm="x|}, Www.Unterminated_quoted_string 13);
      ({|Bearer realm=x, other=|}, Www.Expected_value 22);
      ({|Bearer realm=x y|}, Www.Expected_delimiter 15);
      ({|Bearer realm=x Basic realm=y|}, Www.Expected_delimiter 15);
      ({|Bearer abc, realm=x|}, Www.Param_after_token68 12);
      ({|Bearer realm="a\|}, Www.Bad_quoted_pair 15);
      ("Bearer realm=\"a\001b\"", Www.Bad_quoted_character 15);
      ({|="x"|}, Www.Expected_token 0);
      ({|Bearer/|}, Www.Expected_delimiter 6);
      ("Bearer\trealm=x", Www.Expected_delimiter 7);
      (* Byte 15 is where the value would have been whole: "Bearer token68"
         is a scheme and its token68, and a comma there starts the next
         challenge. What follows instead is neither, and reading it as a
         second challenge is what let a malformed header name a location. *)
      ({|Bearer token68 resource_metadata="x"|}, Www.Expected_delimiter 15) ]

let test_a_terminating_slash_in_the_issuer_is_removed () =
  (* RFC 8414 3.1. Every Google Workspace MCP server names its authorization
     server as "https://accounts.google.com/", and measured 2026-08-27 the
     URL built with that slash left on answers 404 while the one without
     answers 200 -- so this is the difference between reaching Google at all
     and not. *)
  let asked = ref [] in
  let get ~url =
    asked := url :: !asked;
    if String.equal url "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"
    then
      Ok
        ( 200,
          {|{"resource":"https://mcp.example.com/mcp","authorization_servers":["https://as.example.com/"]}|}
        )
    else Ok (404, "not found")
  in
  let _ =
    Keeper_oauth_discovery.discover ~get ~ask:no_header
      ~mcp_url:"https://mcp.example.com/mcp" ()
  in
  Alcotest.(check Alcotest.bool)
    "asked without the terminating slash" true
    (List.mem
       "https://as.example.com/.well-known/oauth-authorization-server"
       !asked);
  Alcotest.(check Alcotest.bool)
    "and not with it" false
    (List.mem
       "https://as.example.com/.well-known/oauth-authorization-server/"
       !asked)

let test_discovery_refuses_a_plaintext_server () =
  match
    Keeper_oauth_discovery.discover ~get:(fun ~url:_ -> Ok (200, "{}"))
      ~ask:no_header ~mcp_url:"http://mcp.example.com/v1" ()
  with
  | Error Keeper_oauth_discovery.Bad_mcp_url -> ()
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_discovery.error_to_string other)
  | Ok _ -> Alcotest.fail "a plaintext MCP server was discovered"

(* An address with an account is refused, and the refusal goes to the dashboard
   and the log. *)
let test_a_refused_address_does_not_show_its_password () =
  let password = "pw-7f3a" in
  let with_account rest = Printf.sprintf "https://user:%s@%s" password rest in
  let refusal ~mcp_url ~authorization_server =
    let get ~url:_ =
      Ok
        ( 200
        , Yojson.Safe.to_string
            (`Assoc
              [ "resource", `String "https://mcp.example.com/mcp"
              ; "authorization_servers", `List [ `String authorization_server ]
              ]) )
    in
    match Keeper_oauth_discovery.discover ~get ~ask:no_header ~mcp_url () with
    | Ok _ -> Alcotest.fail "an address with an account was asked"
    | Error err -> Keeper_oauth_discovery.error_to_string err
  in
  List.iter
    (fun text ->
      Alcotest.(check Alcotest.bool)
        ("no password in: " ^ text) false
        (String_util.string_contains_substring ~needle:password text))
    [ refusal
        ~mcp_url:(with_account "mcp.example.com/mcp")
        ~authorization_server:"https://as.example.com"
    ; refusal ~mcp_url:"https://mcp.example.com/mcp"
        ~authorization_server:(with_account "as.example.com")
    ]

let test_rejected_discovery_values_stay_out_of_error_text () =
  let module D = Keeper_oauth_discovery in
  let published = "http://private-discovery.example.invalid/internal" in
  List.iter
    (fun key ->
       let get ~url =
         if String.starts_with ~prefix:"https://mcp.example.com/" url
         then Ok (200, {|{"authorization_servers":["https://issuer.example.com"]}|})
         else
           Ok (200, Yojson.Safe.to_string (`Assoc
             (List.map
                (fun (name, valid) -> name, `String (if name = key then published else valid))
                [ "issuer", "https://issuer.example.com"
                ; "authorization_endpoint", "https://issuer.example.com/auth"
                ; "token_endpoint", "https://issuer.example.com/token"
                ])))
       in
       match D.discover ~get ~ask:no_header ~mcp_url:"https://mcp.example.com/mcp" () with
       | Ok _ -> Alcotest.fail "unexpected discovery success"
       | Error err ->
           let text = D.error_to_string err in
           check Alcotest.bool "names the rejected field" true
             (String_util.string_contains_substring ~needle:key text);
           check Alcotest.bool "omits the rejected value" false
             (String_util.string_contains_substring ~needle:"private-discovery" text))
    [ "issuer"; "authorization_endpoint"; "token_endpoint" ]

let test_discovery_names_a_server_that_publishes_nothing () =
  match
    Keeper_oauth_discovery.discover
      ~get:(fun ~url:_ -> Ok (404, "not found"))
      ~ask:no_header ~mcp_url:atlassian_mcp_url ()
  with
  | Error (Keeper_oauth_discovery.Not_published { status; _ }) ->
      Alcotest.(check int) "the status is kept" 404 status
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_discovery.error_to_string other)
  | Ok _ -> Alcotest.fail "a 404 was read as metadata"

let test_discovery_names_a_resource_with_no_authorization_server () =
  match
    Keeper_oauth_discovery.discover
      ~get:(fun ~url:_ ->
        Ok (200, {|{"resource":"https://mcp.example.com/v1"}|}))
      ~ask:no_header ~mcp_url:"https://mcp.example.com/v1" ()
  with
  | Error (Keeper_oauth_discovery.No_authorization_server _) -> ()
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_discovery.error_to_string other)
  | Ok _ -> Alcotest.fail "a resource naming no authorization server was accepted"
;;

let test_discovery_falls_back_to_root_when_path_scoped_404 () =
  let get ~url =
    if String.equal url "https://mcp.klaviyo.com/.well-known/oauth-protected-resource/mcp"
    then Ok (404, "not found")
    else if String.equal url "https://mcp.klaviyo.com/.well-known/oauth-protected-resource"
    then
      Ok
        ( 200,
          {|{"resource":"https://mcp.klaviyo.com","authorization_servers":["https://mcp.klaviyo.com"]}|}
        )
    else if String.equal url "https://mcp.klaviyo.com/.well-known/oauth-authorization-server"
    then
      Ok
        ( 200,
          {|{"issuer":"https://mcp.klaviyo.com","authorization_endpoint":"https://mcp.klaviyo.com/authorize","token_endpoint":"https://mcp.klaviyo.com/token","code_challenge_methods_supported":["S256"]}|}
        )
    else Error ("unexpected url: " ^ url)
  in
  let ask ~url:_ = Keeper_oauth_discovery.Unanswered in
  match Keeper_oauth_discovery.discover ~get ~ask ~mcp_url:"https://mcp.klaviyo.com/mcp" () with
  | Ok d ->
    check str "resource" "https://mcp.klaviyo.com" d.Keeper_oauth_discovery.resource;
    check str "authorize_url" "https://mcp.klaviyo.com/authorize"
      (d.Keeper_oauth_discovery.authorize_url :> string)
  | Error err ->
    Alcotest.failf "discovery should have succeeded via root fallback: %s"
      (Keeper_oauth_discovery.error_to_string err)

let test_discovery_oidc_path_insert_and_append_fallback () =
  let prm =
    {|{"resource":"https://mcp.example.com/mcp","authorization_servers":["https://idp.example.com/tenant1"]}|}
  in
  let oidc_doc =
    {|{"issuer":"https://idp.example.com/tenant1","authorization_endpoint":"https://idp.example.com/tenant1/authorize","token_endpoint":"https://idp.example.com/tenant1/token","code_challenge_methods_supported":["S256"]}|}
  in
  (* 1. OIDC path-insert fallback: /.well-known/openid-configuration/tenant1 *)
  let asked_insert = ref [] in
  let get_insert ~url =
    asked_insert := url :: !asked_insert;
    if String.equal url "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"
    then Ok (200, prm)
    else if String.equal url "https://idp.example.com/.well-known/openid-configuration/tenant1"
    then Ok (200, oidc_doc)
    else Ok (404, "not found")
  in
  (match
     Keeper_oauth_discovery.discover ~get:get_insert ~ask:no_header
       ~mcp_url:"https://mcp.example.com/mcp" ()
   with
   | Ok d ->
     check str "discovered via OIDC path-insert" "https://idp.example.com/tenant1"
       d.Keeper_oauth_discovery.issuer;
     check Alcotest.bool "tried RFC 8414 first" true
       (List.mem "https://idp.example.com/.well-known/oauth-authorization-server/tenant1"
          !asked_insert)
   | Error err -> Alcotest.fail (Keeper_oauth_discovery.error_to_string err));
  (* 2. OIDC 1.0 path-append fallback: /tenant1/.well-known/openid-configuration *)
  let get_append ~url =
    if String.equal url "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"
    then Ok (200, prm)
    else if String.equal url "https://idp.example.com/tenant1/.well-known/openid-configuration"
    then Ok (200, oidc_doc)
    else Ok (404, "not found")
  in
  match
    Keeper_oauth_discovery.discover ~get:get_append ~ask:no_header
      ~mcp_url:"https://mcp.example.com/mcp" ()
  with
  | Ok d ->
    check str "discovered via OIDC 1.0 path-append" "https://idp.example.com/tenant1"
      d.Keeper_oauth_discovery.issuer
  | Error err -> Alcotest.fail (Keeper_oauth_discovery.error_to_string err)

let test_discovery_validates_issuer_and_special_rules () =
  let prm_for auth_server =
    Printf.sprintf
      {|{"resource":"https://mcp.example.com/mcp","authorization_servers":[%S]}|}
      auth_server
  in
  let asm_for issuer =
    Printf.sprintf
      {|{"issuer":%S,"authorization_endpoint":"https://idp.example.com/auth","token_endpoint":"https://idp.example.com/token","code_challenge_methods_supported":["S256"]}|}
      issuer
  in
  (* 1. Wrong issuer fails RFC 8414 §3.3 check. *)
  let get_mismatch ~url =
    if String.equal url "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"
    then Ok (200, prm_for "https://idp.example.com")
    else Ok (200, asm_for "https://other.example.com")
  in
  (match
     Keeper_oauth_discovery.discover ~get:get_mismatch ~ask:no_header
       ~mcp_url:"https://mcp.example.com/mcp" ()
   with
   | Error (Keeper_oauth_discovery.Issuer_mismatch { expected; actual; _ }) ->
     check str "expected" "https://idp.example.com" expected;
     check str "actual" "https://other.example.com" actual
   | Error other -> Alcotest.fail (Keeper_oauth_discovery.error_to_string other)
   | Ok _ -> Alcotest.fail "accepted mismatched AS issuer");
  (* 2. Direct path-scoped origin-issued metadata (Strava rule) succeeds on direct URL... *)
  let get_direct_origin ~url =
    if String.equal url "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"
    then Ok (200, prm_for "https://api.example.com/mcp")
    else if String.equal url "https://api.example.com/.well-known/oauth-authorization-server/mcp"
    then Ok (200, asm_for "https://api.example.com")
    else Ok (404, "not found")
  in
  (match
     Keeper_oauth_discovery.discover ~get:get_direct_origin ~ask:no_header
       ~mcp_url:"https://mcp.example.com/mcp" ()
   with
   | Ok d -> check str "uses AS declared origin issuer" "https://api.example.com" d.issuer
   | Error err -> Alcotest.fail (Keeper_oauth_discovery.error_to_string err));
  (* ...but the SAME origin-only issuer is rejected when fetched from the root fallback URL! *)
  let get_root_origin ~url =
    if String.equal url "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"
    then Ok (200, prm_for "https://api.example.com/mcp")
    else if String.equal url "https://api.example.com/.well-known/oauth-authorization-server"
    then Ok (200, asm_for "https://api.example.com")
    else Ok (404, "not found")
  in
  (match
     Keeper_oauth_discovery.discover ~get:get_root_origin ~ask:no_header
       ~mcp_url:"https://mcp.example.com/mcp" ()
   with
   | Error (Keeper_oauth_discovery.Issuer_mismatch _) -> ()
   | Error other -> Alcotest.fail (Keeper_oauth_discovery.error_to_string other)
   | Ok _ -> Alcotest.fail "accepted root-fallback origin issuer for path-scoped authorization server");
  (* ...and path traversal / double-slash bypasses on direct-path origin_issued are rejected. *)
  List.iter
    (fun bad_server ->
      let get_bad ~url =
        if String.equal url "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"
        then Ok (200, prm_for bad_server)
        else Ok (200, asm_for "https://api.example.com")
      in
      match
        Keeper_oauth_discovery.discover ~get:get_bad ~ask:no_header
          ~mcp_url:"https://mcp.example.com/mcp" ()
      with
      | Error (Keeper_oauth_discovery.Issuer_mismatch _) -> ()
      | Error other -> Alcotest.fail (Keeper_oauth_discovery.error_to_string other)
      | Ok _ -> Alcotest.failf "origin_issued bypass accepted for %s" bad_server)
    [ "https://api.example.com//"
    ; "https://api.example.com/."
    ; "https://api.example.com/%2e%2e"
    ; "https://api.example.com/a/%2f.."
    ];
  (* Missing issuer on a root fallback document is rejected with Malformed. *)
  let get_root_no_issuer ~url =
    if String.equal url "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"
    then Ok (200, prm_for "https://api.example.com/tenantA")
    else if String.equal url "https://api.example.com/.well-known/oauth-authorization-server"
    then
      Ok
        ( 200
        , {|{"authorization_endpoint":"https://api.example.com/auth","token_endpoint":"https://api.example.com/token","code_challenge_methods_supported":["S256"]}|}
        )
    else Ok (404, "not found")
  in
  (match
     Keeper_oauth_discovery.discover ~get:get_root_no_issuer ~ask:no_header
       ~mcp_url:"https://mcp.example.com/mcp" ()
   with
   | Error (Keeper_oauth_discovery.Malformed _) -> ()
   | Error other -> Alcotest.fail (Keeper_oauth_discovery.error_to_string other)
   | Ok _ -> Alcotest.fail "accepted issuer-less root fallback metadata");
  (* 3. Entra {tenantid} template issuer matches /common/v2.0 and /consumers/v2.0. *)
  List.iter
    (fun endpoint ->
      let get_entra ~url =
        if String.equal url "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"
        then Ok (200, prm_for endpoint)
        else if String.equal url (endpoint ^ "/.well-known/openid-configuration")
        then Ok (200, asm_for "https://login.microsoftonline.com/{tenantid}/v2.0")
        else Ok (404, "not found")
      in
      match
        Keeper_oauth_discovery.discover ~get:get_entra ~ask:no_header
          ~mcp_url:"https://mcp.example.com/mcp" ()
      with
      | Ok d ->
        check str "preserves Entra template issuer"
          "https://login.microsoftonline.com/{tenantid}/v2.0" d.issuer
      | Error err -> Alcotest.fail (Keeper_oauth_discovery.error_to_string err))
    [ "https://login.microsoftonline.com/common/v2.0"
    ; "https://login.microsoftonline.com/consumers/v2.0"
    ]

let test_discovery_preserves_non_404_fallback_error_and_asm_scopes () =
  (* 1. A 403 on a fallback candidate is preserved instead of masked by the primary 404. *)
  let get_403 ~url =
    if String.equal url "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"
    then Ok (200, {|{"resource":"https://mcp.example.com/mcp","authorization_servers":["https://as.example.com"]}|})
    else if String.equal url "https://as.example.com/.well-known/oauth-authorization-server"
    then Ok (404, "not found")
    else if String.equal url "https://as.example.com/.well-known/openid-configuration"
    then Ok (403, "waf blocked")
    else Ok (404, "not found")
  in
  (match
     Keeper_oauth_discovery.discover ~get:get_403 ~ask:no_header
       ~mcp_url:"https://mcp.example.com/mcp" ()
   with
   | Error (Keeper_oauth_discovery.Rejected { status; url }) ->
     check Alcotest.int "keeps 403 status instead of primary 404" 403 status;
     check str "names the 403 URL" "https://as.example.com/.well-known/openid-configuration" url
   | Error other -> Alcotest.fail (Keeper_oauth_discovery.error_to_string other)
   | Ok _ -> Alcotest.fail "succeeded despite 403");
  (* 1b. A transient Transport error on a later fallback takes precedence over an earlier fallback 403. *)
  let get_403_then_timeout ~url =
    if String.equal url "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"
    then Ok (200, {|{"resource":"https://mcp.example.com/mcp","authorization_servers":["https://as.example.com/tenant"]}|})
    else if String.equal url "https://as.example.com/.well-known/oauth-authorization-server/tenant"
    then Ok (404, "not found")
    else if String.equal url "https://as.example.com/.well-known/openid-configuration/tenant"
    then Ok (403, "waf blocked")
    else if String.equal url "https://as.example.com/tenant/.well-known/openid-configuration"
    then Error "read timeout"
    else Ok (404, "not found")
  in
  (match
     Keeper_oauth_discovery.discover ~get:get_403_then_timeout ~ask:no_header
       ~mcp_url:"https://mcp.example.com/mcp" ()
   with
   | Error (Keeper_oauth_discovery.Transport { detail; _ }) ->
     check str "preserves transient timeout over earlier fallback 403" "read timeout" detail
   | Error other -> Alcotest.fail (Keeper_oauth_discovery.error_to_string other)
   | Ok _ -> Alcotest.fail "succeeded despite timeout");
  (* 2. ASM scopes_supported fallback + auth methods + RFC 9207 iss_parameter_supported. *)
  let get_asm_fields ~url =
    if String.equal url "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"
    then Ok (200, {|{"resource":"https://mcp.example.com/mcp","authorization_servers":["https://as.example.com"]}|})
    else
      Ok
        ( 200
        , {|{"issuer":"https://as.example.com","authorization_endpoint":"https://as.example.com/auth","token_endpoint":"https://as.example.com/token","code_challenge_methods_supported":["S256"],"scopes_supported":["asm:read","asm:write"],"token_endpoint_auth_methods_supported":["client_secret_basic"],"authorization_response_iss_parameter_supported":true}|}
        )
  in
  match
    Keeper_oauth_discovery.discover ~get:get_asm_fields ~ask:no_header
      ~mcp_url:"https://mcp.example.com/mcp" ()
  with
  | Ok d ->
    check (Alcotest.list str) "falls back to ASM scopes_supported"
      [ "asm:read"; "asm:write" ] d.Keeper_oauth_discovery.scopes_supported;
    check (Alcotest.list str) "exposes token_endpoint_auth_methods_supported"
      [ "client_secret_basic" ] d.Keeper_oauth_discovery.token_endpoint_auth_methods_supported;
    check Alcotest.bool "exposes iss_parameter_supported" true
      d.Keeper_oauth_discovery.iss_parameter_supported
  | Error err -> Alcotest.fail (Keeper_oauth_discovery.error_to_string err)

let test_origin_unreachable_short_circuits_before_same_origin_get () =
  let get_calls = ref 0 in
  let get ~url:_ =
    incr get_calls;
    Error "connect backoff: should not have retried the same origin"
  in
  let ask ~url:_ =
    Keeper_oauth_discovery.Origin_unreachable "connect timeout"
  in
  match
    Keeper_oauth_discovery.discover ~get ~ask ~mcp_url:atlassian_mcp_url ()
  with
  | Error (Keeper_oauth_discovery.Transport { url; detail }) ->
    check Alcotest.int "get was not called after origin connect failure" 0 !get_calls;
    check str "reports the mcp url that failed" atlassian_mcp_url url;
    check str "preserves the underlying connect detail" "connect timeout" detail
  | Error other ->
    Alcotest.failf "wrong error: %s"
      (Keeper_oauth_discovery.error_to_string other)
  | Ok _ -> Alcotest.fail "unreachable origin unexpectedly succeeded"

let test_ask_outcome_of_failure_separates_origin_from_exchange () =
  let origin : Masc_http_client.Pool.origin =
    { scheme = "https"; host = "mcp.atlassian.com"; port = 443 }
  in
  let expect_unreachable label failure =
    match Keeper_oauth_discovery.ask_outcome_of_failure failure with
    | Keeper_oauth_discovery.Origin_unreachable detail ->
      check Alcotest.bool (label ^ ": non-empty detail") true (String.length detail > 0)
    | Keeper_oauth_discovery.Unanswered ->
      Alcotest.fail (label ^ ": expected Origin_unreachable, got Unanswered")
    | Keeper_oauth_discovery.Answered _ ->
      Alcotest.fail (label ^ ": expected Origin_unreachable, got Answered")
  in
  let expect_unanswered label failure =
    match Keeper_oauth_discovery.ask_outcome_of_failure failure with
    | Keeper_oauth_discovery.Unanswered -> ()
    | Keeper_oauth_discovery.Origin_unreachable detail ->
      Alcotest.failf "%s: expected Unanswered, got Origin_unreachable (%s)" label detail
    | Keeper_oauth_discovery.Answered _ ->
      Alcotest.fail (label ^ ": expected Unanswered, got Answered")
  in
  expect_unreachable "pool unavailable" Masc_http_client.Pool_unavailable;
  expect_unreachable "connect timeout"
    (Masc_http_client.Request_failed
       (Masc_http_client.Pool.Connect_failed
          { origin
          ; failure = Masc_http_client.Pool.Establishment_timeout
          ; retry = Masc_http_client.Pool.Retry_in 5.0
          }));
  expect_unreachable "connect backoff"
    (Masc_http_client.Request_failed
       (Masc_http_client.Pool.Connect_held_back
          { origin
          ; failure = Masc_http_client.Pool.Establishment_timeout
          ; retry_in_seconds = 4.2
          }));
  expect_unreachable "invalid request"
    (Masc_http_client.Request_failed
       (Masc_http_client.Pool.Invalid_request
          (Masc_http_client.Pool.Negative_body_limit (-1))));
  expect_unanswered "request timeout"
    (Masc_http_client.Request_failed
       (Masc_http_client.Pool.Timed_out { after_seconds = 10.0 }));
  expect_unanswered "idle timeout"
    (Masc_http_client.Request_failed
       (Masc_http_client.Pool.Idle_timed_out { after_seconds = 10.0 }));
  expect_unanswered "body limit exceeded"
    (Masc_http_client.Request_failed
       (Masc_http_client.Pool.Body_limit_exceeded { status = 200; limit = 1024 }));
  expect_unanswered "exchange failed"
    (Masc_http_client.Request_failed
       (Masc_http_client.Pool.Exchange_failed "connection reset"))

let suites =
  [ ( "discovery"
    , [ Alcotest.test_case "reads both hops from the recorded answers" `Quick
            test_discovery_reads_both_hops
      ; Alcotest.test_case "refuses a plaintext MCP server" `Quick
            test_discovery_refuses_a_plaintext_server
      ; Alcotest.test_case "a refused address does not show its password" `Quick
            test_a_refused_address_does_not_show_its_password
      ; Alcotest.test_case "discovery refusals omit published values" `Quick
            test_rejected_discovery_values_stay_out_of_error_text
      ; Alcotest.test_case "names a server that publishes nothing" `Quick
            test_discovery_names_a_server_that_publishes_nothing
      ; Alcotest.test_case "names a resource with no authorization server"
            `Quick test_discovery_names_a_resource_with_no_authorization_server
      ; Alcotest.test_case "a terminating slash in the issuer is removed"
            `Quick test_a_terminating_slash_in_the_issuer_is_removed
      ; Alcotest.test_case "the server says where its metadata is" `Quick
            test_the_server_says_where_its_metadata_is
      ; Alcotest.test_case "no header falls back to the computed URL" `Quick
            test_no_header_falls_back_to_the_computed_url
      ; Alcotest.test_case "a plaintext location is not followed" `Quick
            test_a_plaintext_location_is_not_followed
      ; Alcotest.test_case "a header without the parameter is not a location"
            `Quick test_a_header_without_the_parameter_is_not_a_location
      ; Alcotest.test_case "a token value is read as a token" `Quick
            test_a_token_value_is_read_as_a_token
      ; Alcotest.test_case "an unquoted URL is not a token" `Quick
            test_an_unquoted_url_is_not_a_token
      ; Alcotest.test_case "a quoted-pair in the location is unescaped" `Quick
            test_a_quoted_pair_in_the_location_is_unescaped
      ; Alcotest.test_case "the same letters inside another value are not the location"
            `Quick test_the_same_letters_inside_another_value_are_not_the_location
      ; Alcotest.test_case "a decoy before the parameter does not shadow it"
            `Quick test_a_decoy_before_the_parameter_does_not_shadow_it
      ; Alcotest.test_case "a location under another scheme is not read" `Quick
            test_a_location_under_another_scheme_is_not_read
      ; Alcotest.test_case "the Bearer challenge may come second" `Quick
            test_the_bearer_challenge_may_come_second
      ; Alcotest.test_case "scheme and parameter name carry no case" `Quick
            test_scheme_and_parameter_name_carry_no_case
      ; Alcotest.test_case "a later header may carry the location" `Quick
            test_a_later_header_may_carry_the_location
      ; Alcotest.test_case "a malformed header names nothing" `Quick
            test_a_malformed_header_names_nothing
      ; Alcotest.test_case "falls back to root when path-scoped endpoint is 404"
            `Quick test_discovery_falls_back_to_root_when_path_scoped_404
      ; Alcotest.test_case "falls back to OIDC path-insert and OIDC 1.0 path-append metadata"
            `Quick test_discovery_oidc_path_insert_and_append_fallback
      ; Alcotest.test_case "validates RFC 8414 issuer with direct-path origin and Entra rules"
            `Quick test_discovery_validates_issuer_and_special_rules
      ; Alcotest.test_case "preserves non-404 fallback errors and reads ASM scopes/auth/iss"
            `Quick test_discovery_preserves_non_404_fallback_error_and_asm_scopes
      ; Alcotest.test_case "origin connect failure short-circuits before same-origin get"
            `Quick test_origin_unreachable_short_circuits_before_same_origin_get
      ; Alcotest.test_case "ask failure classifier separates origin and exchange errors"
            `Quick test_ask_outcome_of_failure_separates_origin_from_exchange
      ] )
  ; ( "www-authenticate grammar"
    , [ Alcotest.test_case "the RFC 9728 example is one Bearer challenge" `Quick
            test_the_rfc_9728_example_is_one_bearer_challenge
      ; Alcotest.test_case "a malformed header names no location" `Quick
            test_a_malformed_header_names_no_location
      ; Alcotest.test_case "the RFC 9110 example is two challenges" `Quick
            test_the_rfc_9110_example_is_two_challenges
      ; Alcotest.test_case "a token68 fills its challenge" `Quick
            test_a_token68_fills_its_challenge
      ; Alcotest.test_case "empty elements and whitespace are passed over" `Quick
            test_empty_elements_and_whitespace_are_passed_over
      ; Alcotest.test_case "where the grammar stops is named" `Quick
            test_where_the_grammar_stops_is_named
      ] )
  ]
