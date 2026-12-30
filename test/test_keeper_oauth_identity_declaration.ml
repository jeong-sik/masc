open Test_keeper_oauth_identity_fixture

(* The shipped declaration, read from the same embedded tree the binary
   serves it from. Copying it into this file would let the two drift, and
   then a broken shipped file would pass a green test. *)
let shipped_atlassian () =
  match Embedded_config.read "identity/atlassian.toml" with
  | Some contents -> contents
  | None ->
      Alcotest.fail
        "config/identity/atlassian.toml is not in the embedded config tree"

let shipped_github () =
  match Embedded_config.read "identity/github.toml" with
  | Some contents -> contents
  | None ->
      Alcotest.fail
        "config/identity/github.toml is not in the embedded config tree"

(* [atlassian_toml], for a server at [url]. *)
let atlassian_at url =
  String.split_on_char '\n' atlassian_toml
  |> List.map (fun line ->
       if String.starts_with ~prefix:"mcp_url =" line
       then Printf.sprintf "mcp_url = %S" url
       else line)
  |> String.concat "\n"

(* The HTTP client reads a host as an IPv4 address first and leaves the rest of
   the name to the path, and it drops a port that is no number to it. The login
   would go to a server the declaration does not name. *)
let test_the_client_dials_the_server_a_declaration_names () =
  List.iter
    (fun url -> expect_rejected ~why:("the client would not reach: " ^ url) (atlassian_at url))
    [ "https://192.0.2.7.sslip.example/mcp"
    ; "https://192.0.2.7.sslip.example:8443/mcp"
    ; "https://mcp.example.com:99999999999999999999/mcp"
    ; "https://user@mcp.example.com/mcp"
    ; "https:///mcp"
    ];
  List.iter
    (fun url -> check str url url (load_or_fail (atlassian_at url)).Keeper_oauth_provider.mcp_url)
    [ "https://192-0-2-7.sslip.example/mcp"
    ; "https://192.0.2.7:8443/mcp"
    ; "https://[2001:db8::7]:8443/mcp?x=y"
    ]

let test_a_declaration_may_name_the_registered_client () =
  let module Provider = Keeper_oauth_provider in
  let named = load_or_fail ~file_name:"figma" (shipped_figma ()) in
  check (Alcotest.list str) "Figma declares the name Figma admits, then its own"
    [ "Claude Code"; "MASC" ] (Provider.registration_names named);
  check Alcotest.bool "Figma allows missing RFC 9207 callback iss" true
    named.Provider.oauth.allow_missing_callback_iss;
  check (Alcotest.option str) "public server URL" (Some "https://mcp.figma.com/mcp")
    (Provider.public_mcp_url named);
  List.iter
    (fun url ->
      check (Alcotest.option str) "never export additional parameters" None
        (Provider.public_mcp_url (load_or_fail (atlassian_at url))))
    [ "https://example.com/mcp?x=y"; "https://example.com/mcp#x" ];
  let from_keys keys = load_or_fail (keys ^ "\n" ^ atlassian_toml) in
  let choices = from_keys {|oauth = { client_name = "MASC", alternative_client_names = ["MASC Work"] }|} in
  check (Alcotest.list str) "declared choices, default first"
    [ "MASC"; "MASC Work" ] (Provider.registration_names choices);
  check (Alcotest.result str str) "choose an admitted profile" (Ok "MASC Work")
    (Provider.registration_name choices ~default:"default" ~requested:(Some "MASC Work"));
  List.iter
    (fun keys ->
      let provider = from_keys keys in
      check (Alcotest.list str) "registration name is trimmed once"
        [ "Office Tools" ] (Provider.registration_names provider))
    [ {|oauth.client_name = " Office Tools "|}; {|client_name = "Office Tools"|} ];
  let basic_provider =
    from_keys
      {|oauth.token_endpoint_auth_method = "client_secret_basic"
oauth.allow_missing_callback_iss = true|}
  in
  check Alcotest.bool "client_secret_basic parses" true
    (basic_provider.Provider.oauth.token_endpoint_auth_method
     = Provider.Client_secret_basic);
  check Alcotest.bool "allow_missing_callback_iss parses" true
    basic_provider.Provider.oauth.allow_missing_callback_iss;
  List.iter
    (fun keys -> expect_rejected ~why:keys (keys ^ "\n" ^ atlassian_toml))
    [ {|oauth.client_name = "  "|}
    ; {|oauth.client_name = 42|}
    ; {|oauth.scope = "read  write"|}
    ; {|oauth.token_endpoint_auth_method = "unknown"|}
    ; {|oauth.pre_registered = "true"|}
    ; {|oauth = {pre_registered=true, client_name="Example"}|}
    ; {|oauth = {pre_registered=true, scope="read"}|}
    ; {|oauth.allow_missing_callback_iss = "true"|}
    ; {|oauth.client_name = "one\ntwo"|}
    ; {|oauth.alternative_client_names = ["MASC Work"]|}
    ; {|oauth = {client_name="A", alternative_client_names=[" A "]}|}
    ; {|oauth = {client_name="A", alternative_client_names=[1]}|}
    ; {|client_name = "A"
oauth.client_name = "B"|}
    ; {|oauth.client_nam = "A"|}
    ; {|ouath.client_name = "A"|}
    ; {|credential_source = "github_cli"
credential_source_host = "github.com"
oauth.client_name = "A"|}
    ];
  expect_rejected ~why:"puts a registration name on the authorization URL"
    (atlassian_toml ^ {|client_name = "A"|});
  let unnamed = load_or_fail atlassian_toml in
  check (Alcotest.option str) "an unnamed provider takes masc's name" None
    unnamed.Keeper_oauth_provider.oauth.client_name;
  expect_rejected ~why:"gives an empty client_name"
    {|
client_name = ""
id = "atlassian"
label = "Atlassian"
mcp_url = "https://mcp.atlassian.com/v2/mcp"
access_token_env = "ATLASSIAN_ACCESS_TOKEN"
expires_at_env = "ATLASSIAN_ACCESS_TOKEN_EXPIRES_AT"
refresh_token_file = "/home/keeper/.atlassian/refresh_token"
renew_before_sec = 600
|}

let credential_source_to_string = function
  | Keeper_oauth_provider.Oauth_exchange -> "oauth_exchange"
  | Keeper_oauth_provider.Github_cli { hostname } -> "github_cli:" ^ hostname
  | Keeper_oauth_provider.No_credential -> "no_credential"
  | Keeper_oauth_provider.Operator_bearer -> "operator_bearer"

(* GitHub publishes no registration endpoint, and the Keeper's gh CLI already
   holds a token for github.com. The shipped file says so; if that line is
   dropped the provider silently goes back to asking for an OAuth app nobody
   made, and the Identity screen answers 400 again. *)
let test_shipped_github_reads_the_gh_cli_credential () =
  let provider = load_or_fail ~file_name:"github" (shipped_github ()) in
  check str "credential source" "github_cli:github.com"
    (credential_source_to_string
       provider.Keeper_oauth_provider.credential_source)

(* Absent means the OAuth exchange -- the thirty-odd other declarations say
   nothing and must keep working. *)
let test_absent_credential_source_is_the_oauth_exchange () =
  let provider = load_or_fail (shipped_atlassian ()) in
  check str "credential source" "oauth_exchange"
    (credential_source_to_string
       provider.Keeper_oauth_provider.credential_source)

let contains_text ~sub text =
  let n = String.length sub and m = String.length text in
  let rec from i = i + n <= m && (String.equal (String.sub text i n) sub || from (i + 1)) in
  from 0

(* A server that takes no credential, such as the one the Figma desktop app
   opens on this host. Only the URL changes between cases. *)
let no_credential_toml ?(extra = "") ~mcp_url () =
  Printf.sprintf
    {|
id = "figmadesktop"
label = "Figma Desktop"
mcp_url = "%s"
credential_source = "no_credential"
access_token_env = "FIGMA_DESKTOP_ACCESS_TOKEN"
expires_at_env = "FIGMA_DESKTOP_ACCESS_TOKEN_EXPIRES_AT"
refresh_token_file = "/home/keeper/.figmadesktop/refresh_token"
renew_before_sec = 600
%s|}
    mcp_url extra

let shipped_figma_desktop () =
  match Embedded_config.read "identity/figmadesktop.toml" with
  | Some contents -> contents
  | None ->
      Alcotest.fail
        "config/identity/figmadesktop.toml is not in the embedded config tree"

(* The shipped file names the desktop app's loopback address and asks for no
   sign-in; if either line goes, attaching it starts an OAuth login against a
   server that has no authorization server. *)
let test_shipped_figma_desktop_takes_no_credential () =
  let provider = load_or_fail ~file_name:"figmadesktop" (shipped_figma_desktop ()) in
  check str "credential source" "no_credential"
    (credential_source_to_string provider.Keeper_oauth_provider.credential_source);
  check str "desktop server address" "http://127.0.0.1:3845/mcp"
    provider.Keeper_oauth_provider.mcp_url;
  check Alcotest.bool "one account only" false
    (Keeper_oauth_provider.takes_several_accounts provider)

(* Plain http is admitted on this host only, where nothing sits on the wire;
   a loopback address is not a public endpoint to copy into a client. *)
let test_no_credential_admits_loopback_http () =
  List.iter
    (fun url ->
      let provider =
        load_or_fail ~file_name:"figmadesktop" (no_credential_toml ~mcp_url:url ())
      in
      check str ("credential source for " ^ url) "no_credential"
        (credential_source_to_string provider.Keeper_oauth_provider.credential_source);
      check (Alcotest.option str) ("no public URL for " ^ url) None
        (Keeper_oauth_provider.public_mcp_url provider))
    [ "http://127.0.0.1:3845/mcp"; "http://localhost:3845/mcp"; "http://[::1]:3845/mcp" ]

(* Off this host a plain http answer can be replaced on the way, credential
   or not. A host that merely starts with a loopback address is another host. *)
let test_no_credential_refuses_http_off_this_host () =
  List.iter
    (fun url ->
      expect_rejected ~why:("reaches " ^ url ^ " in the clear") ~file_name:"figmadesktop"
        (no_credential_toml ~mcp_url:url ()))
    [ "http://mcp.example.com/mcp"
    ; "http://10.0.0.5:3845/mcp"
    ; "http://127.0.0.1.example.com/mcp"
    ; "ftp://127.0.0.1/mcp"
    ; "127.0.0.1:3845/mcp"
    ; "http://evil.example@127.0.0.1/mcp"
    ]

(* A public server that takes no credential is reached over https like any
   other, and can be copied into a client's own setup. *)
let test_no_credential_admits_https_anywhere () =
  let url = "https://mcp.example.com/mcp" in
  let provider = load_or_fail ~file_name:"figmadesktop" (no_credential_toml ~mcp_url:url ()) in
  check (Alcotest.option str) "public URL" (Some url)
    (Keeper_oauth_provider.public_mcp_url provider)

(* Registration settings for a server nobody signs in to would be read as a
   login that never happens. *)
let test_no_credential_refuses_an_oauth_table () =
  expect_rejected ~why:"asks for no credential and declares an OAuth client"
    ~file_name:"figmadesktop"
    (no_credential_toml ~mcp_url:"http://127.0.0.1:3845/mcp"
       ~extra:"\n[oauth]\nclient_name = \"MASC\"\n" ())

(* The loopback exception belongs to the no-credential source: an OAuth
   bearer still never travels over plain http, loopback or not. *)
let test_oauth_exchange_still_refuses_loopback_http () =
  expect_rejected ~why:"sends an OAuth bearer over plain http"
    {|
id = "atlassian"
label = "Atlassian"
mcp_url = "http://127.0.0.1:3845/mcp"
access_token_env = "ATLASSIAN_ACCESS_TOKEN"
expires_at_env = "ATLASSIAN_ACCESS_TOKEN_EXPIRES_AT"
refresh_token_file = "/home/keeper/.atlassian/refresh_token"
renew_before_sec = 600
|}

(* Neither the gh login nor no login at all can be kept apart under a second
   account name, and the refusal says which of the two it is. *)
let test_no_credential_takes_the_default_account_only () =
  let provider =
    load_or_fail ~file_name:"figmadesktop"
      (no_credential_toml ~mcp_url:"http://127.0.0.1:3845/mcp" ())
  in
  (match Keeper_oauth_provider.accepts_account provider Keeper_oauth_account.default with
   | Ok () -> ()
   | Error message -> Alcotest.failf "refused the default account: %s" message);
  match Keeper_oauth_account.of_string "work" with
  | Error message -> Alcotest.failf "fixture account name rejected: %s" message
  | Ok second ->
      (match Keeper_oauth_provider.accepts_account provider second with
       | Ok () -> Alcotest.fail "accepted a second account for a server with no sign-in"
       | Error message ->
           check Alcotest.bool "names the missing sign-in" true
             (contains_text ~sub:"no sign-in" message))

(* A server that takes an API key the operator files in the Keeper's
   secrets. Only the URL and an optional tail change between cases. *)
let operator_bearer_toml ?(extra = "") ~mcp_url () =
  Printf.sprintf
    {|
id = "apikeyfixture"
label = "API Key Fixture"
mcp_url = "%s"
credential_source = "operator_bearer"
access_token_env = "APIKEYFIXTURE_TOKEN"
expires_at_env = "APIKEYFIXTURE_TOKEN_EXPIRES_AT"
refresh_token_file = "/home/keeper/.apikeyfixture/refresh_token"
renew_before_sec = 600
%s|}
    mcp_url extra

let test_operator_bearer_reads_over_https () =
  let provider =
    load_or_fail ~file_name:"apikeyfixture"
      (operator_bearer_toml ~mcp_url:"https://mcp.apikey.example/mcp" ())
  in
  check str "credential source" "operator_bearer"
    (credential_source_to_string provider.Keeper_oauth_provider.credential_source);
  check Alcotest.bool "each account files its own token" true
    (Keeper_oauth_provider.takes_several_accounts provider)

(* The loopback exception is for a server with nothing to steal. A bearer
   never travels over plain http. *)
let test_operator_bearer_refuses_plain_http () =
  List.iter
    (fun url ->
      expect_rejected ~why:("sends an operator's bearer to " ^ url) ~file_name:"apikeyfixture"
        (operator_bearer_toml ~mcp_url:url ()))
    [ "http://127.0.0.1:3845/mcp"; "http://mcp.apikey.example/mcp" ]

let test_operator_bearer_refuses_an_oauth_table () =
  expect_rejected ~why:"takes the operator's token and declares an OAuth client"
    ~file_name:"apikeyfixture"
    (operator_bearer_toml ~mcp_url:"https://mcp.apikey.example/mcp"
       ~extra:"\n[oauth]\nclient_name = \"MASC\"\n" ())

(* Appended after [authorize_params] a bare key lands inside that table, not
   at the top level, and the declaration would parse as if nothing was said.
   So these go in above it. *)
let with_top_level_keys keys =
  let marker = "[authorize_params]" in
  match String.index_opt atlassian_toml '[' with
  | None -> Alcotest.fail "the Atlassian fixture no longer has a table"
  | Some _ ->
      let parts = String.split_on_char '\n' atlassian_toml in
      let rebuilt =
        List.concat_map
          (fun line -> if String.equal line marker then keys @ [ line ] else [ line ])
          parts
      in
      String.concat "\n" rebuilt

(* A misspelling must not fall through to a default: masc would then look for
   a token in a place the operator did not name and report it missing. *)
let test_unknown_credential_source_is_rejected () =
  expect_rejected ~why:"names a credential source that does not exist"
    (with_top_level_keys [ "credential_source = \"gh_cli\"" ])

(* The gh CLI keeps one credential per host, so a source that reads it has to
   say which host it means. *)
let test_github_cli_source_requires_a_host () =
  expect_rejected ~why:"reads the gh CLI without naming a host"
    (with_top_level_keys [ "credential_source = \"github_cli\"" ])

(* And the pair together is accepted, so the two refusals above are about the
   missing half rather than the field being unreadable. *)
let test_github_cli_source_with_a_host_is_accepted () =
  let provider =
    load_or_fail
      (with_top_level_keys
         [ "credential_source = \"github_cli\""
         ; "credential_source_host = \"ghe.example.com\""
         ])
  in
  check str "credential source" "github_cli:ghe.example.com"
    (credential_source_to_string
       provider.Keeper_oauth_provider.credential_source)

(* Keywords are what a person types for a service besides its English name.
   Absent is no words. A number or an empty string among them is a typo, and
   reading it as a word would leave the service unfindable by it. *)
let test_keywords_are_read_and_a_non_word_is_rejected () =
  check (Alcotest.list str) "absent is no words" []
    (load_or_fail atlassian_toml).Keeper_oauth_provider.keywords;
  check (Alcotest.list str) "the words, in order" [ "지라"; "위키" ]
    (load_or_fail (with_top_level_keys [ {|keywords = ["지라", "위키"]|} ]))
      .Keeper_oauth_provider.keywords;
  expect_rejected ~why:"gives a number as a keyword"
    (with_top_level_keys [ {|keywords = ["지라", 3]|} ]);
  expect_rejected ~why:"gives an empty keyword"
    (with_top_level_keys [ {|keywords = [""]|} ]);
  expect_rejected ~why:"gives one string instead of a list"
    (with_top_level_keys [ {|keywords = "지라"|} ])

(* The group a service is offered in. A misspelled one is an error in the file
   and not a service that moved to the end of the list. *)
let test_category_is_read_and_an_unknown_one_is_rejected () =
  let category contents =
    Option.map Keeper_oauth_provider.category_id
      (load_or_fail contents).Keeper_oauth_provider.category
  in
  check (Alcotest.option str) "absent is no group" None (category atlassian_toml);
  check (Alcotest.option str) "the group" (Some "planning")
    (category (with_top_level_keys [ {|category = "planning"|} ]));
  expect_rejected ~why:"names a group that no screen has"
    (with_top_level_keys [ {|category = "plannning"|} ])

let test_reads_the_shipped_declaration () =
  let provider = load_or_fail (shipped_atlassian ()) in
  check str "label" "Atlassian" provider.Keeper_oauth_provider.label;
  check str "access token env" "ATLASSIAN_ACCESS_TOKEN"
    provider.Keeper_oauth_provider.access_token_env;
  check str "only the server is named"
    "https://mcp.atlassian.com/v2/mcp"
    provider.Keeper_oauth_provider.mcp_url;
  (* Atlassian wants this on the authorize call and the specs do not define
     it. A branch that knew that would be the thing this design avoids. *)
  check (Alcotest.option str) "the server's own parameter is carried"
    (Some "api.atlassian.com")
    (List.assoc_opt "audience" provider.Keeper_oauth_provider.authorize_params)

let test_rejects_a_renamed_file () =
  (* A file renamed to jira.toml keeping id = "atlassian" would answer for a
     provider nobody declared under that name. *)
  expect_rejected ~why:"was renamed away from its id" ~file_name:"jira"
    atlassian_toml

let test_rejects_a_plaintext_endpoint () =
  let downgraded =
    Str.global_replace
      (Str.regexp_string "https://mcp.atlassian.com")
      "http://mcp.atlassian.com" atlassian_toml
  in
  expect_rejected ~why:"names a plaintext MCP server" downgraded

let test_rejects_a_missing_field () =
  let without_mcp_url =
    Str.global_replace (Str.regexp {|mcp_url = .*|}) "" atlassian_toml
  in
  expect_rejected ~why:"declares no MCP server" without_mcp_url

let with_client_setup lines =
  atlassian_toml ^ "\n[client_setup]\n" ^ String.concat "\n" lines ^ "\n"

let page = {|url = "https://example.com/apps"|}

(* [client_setup] is optional. Its page must be https like every other
   address here, steps need the page they describe, and a key the table does
   not read is refused: a top-level key written below its header lands
   inside it, and [callback] there would otherwise vanish. Each step look
   reads only its own keys, for the same reason. *)
let test_client_setup_is_read_and_a_stray_key_is_refused () =
  expect_rejected ~why:"references a missing group guide"
    (with_top_level_keys [ {|client_setup = "group"|}; {|client_group = "no-guide"|} ]);
  check Alcotest.bool "absent is none" true
    (Option.is_none
       (load_or_fail atlassian_toml).Keeper_oauth_provider.client_setup);
  (match
     (load_or_fail
        (with_client_setup
           [ page
           ; {|limits = ["한 계정만"]|}
           ; {|[[client_setup.steps]]|}
           ; {|look = "type_in"|}
           ; {|field = "Redirect"|}
           ; {|button = "+ Add"|}
           ; {|value_from = "callback_url"|}
           ; {|say = "붙여 넣으세요"|}
           ; {|[[client_setup.steps]]|}
           ; {|look = "type_in"|}
           ; {|field = "Name"|}
           ; {|value = "masc"|}
           ; {|say = "이름"|}
           ; {|[[client_setup.steps]]|}
           ; {|look = "tick"|}
           ; {|field = "Agent"|}
           ; {|say = "체크"|}
           ; {|[[client_setup.steps]]|}
           ; {|look = "press"|}
           ; {|field = "Continue"|}
           ; {|say = "누르세요"|}
           ; {|[[client_setup.steps]]|}
           ; {|look = "copy_back"|}
           ; {|fields = ["Client ID", "Client Secret"]|}
           ; {|say = "가져오세요"|}
           ]))
       .Keeper_oauth_provider.client_setup
   with
   | Some { Keeper_oauth_provider.url; steps; limits } ->
       check str "url" "https://example.com/apps" url;
       check (Alcotest.list str) "limits" [ "한 계정만" ] limits;
       let open Keeper_oauth_provider in
       check Alcotest.bool "every look, in order" true
         (match steps with
          | [ Type_in { field = "Redirect"; button = Some "+ Add"; entry = Callback_url; say = "붙여 넣으세요" }
            ; Type_in { field = "Name"; button = None; entry = Text "masc"; say = "이름" }
            ; Tick { field = "Agent"; say = "체크" }
            ; Press { field = "Continue"; say = "누르세요" }
            ; Copy_back { fields = [ "Client ID"; "Client Secret" ]; say = "가져오세요" }
            ] -> true
          | _ -> false)
   | None -> Alcotest.fail "a declared client_setup was dropped");
  let step lines = with_client_setup ([ page; {|[[client_setup.steps]]|} ] @ lines) in
  expect_rejected ~why:"names a plaintext app page"
    (with_client_setup [ {|url = "http://example.com/apps"|} ]);
  expect_rejected ~why:"gives steps without the page"
    (with_client_setup
       [ {|[[client_setup.steps]]|}; {|look = "press"|}; {|field = "Go"|}; {|say = "x"|} ]);
  expect_rejected ~why:"writes callback under [client_setup]"
    (with_client_setup [ page; {|callback = "https"|} ]);
  expect_rejected ~why:"names a look nobody draws"
    (step [ {|look = "drag"|}; {|field = "Go"|}; {|say = "x"|} ]);
  expect_rejected ~why:"gives a field both a value and a value_from"
    (step
       [ {|look = "type_in"|}; {|field = "F"|}; {|value = "v"|}
       ; {|value_from = "callback_url"|}; {|say = "x"|} ]);
  expect_rejected ~why:"takes a value from something the server does not know"
    (step [ {|look = "type_in"|}; {|field = "F"|}; {|value_from = "home"|}; {|say = "x"|} ]);
  expect_rejected ~why:"gives a tick a value"
    (step [ {|look = "tick"|}; {|field = "F"|}; {|value = "v"|}; {|say = "x"|} ]);
  expect_rejected ~why:"copies back nothing"
    (step [ {|look = "copy_back"|}; {|fields = []|}; {|say = "x"|} ]);
  expect_rejected ~why:"leaves out what to say"
    (step [ {|look = "press"|}; {|field = "Go"|} ])

(* ── the declaration against the projection that stores it ───────────── *)

module Keeper_secret_projection = Masc.Keeper_secret_projection

let test_the_shipped_file_entry_is_one_the_projection_accepts () =
  (* The declaration says where the refresh token goes; the projection
     decides what it will accept. Nothing makes those two agree, so this
     asks the projection directly rather than restating its rule here. *)
  let provider = load_or_fail (shipped_atlassian ()) in
  let base_path = temp_dir () in
  match
    Keeper_secret_projection.set_file_entry ~base_path ~keeper_name:"oauth-fixture"
      ~scope:Keeper_secret_projection.Keeper_secret
      ~container_path:provider.Keeper_oauth_provider.refresh_token_file
      ~value:"a-refresh-token"
  with
  | Ok () -> ()
  | Error message ->
      Alcotest.failf "the shipped refresh_token_file is not storable: %s" message

let test_the_shipped_env_entries_are_ones_the_projection_accepts () =
  let provider = load_or_fail (shipped_atlassian ()) in
  let base_path = temp_dir () in
  let set name value =
    Keeper_secret_projection.set_env_entry ~base_path ~keeper_name:"oauth-fixture"
      ~scope:Keeper_secret_projection.Keeper_secret ~name ~value
  in
  (match set provider.Keeper_oauth_provider.access_token_env "an-access-token" with
  | Ok () -> ()
  | Error message -> Alcotest.failf "access_token_env is not storable: %s" message);
  match set provider.Keeper_oauth_provider.expires_at_env "1780000000" with
  | Ok () -> ()
  | Error message -> Alcotest.failf "expires_at_env is not storable: %s" message

let suites =
  [ ( "declaration"
    , [ Alcotest.test_case "shipped GitHub file reads the gh CLI credential"
            `Quick test_shipped_github_reads_the_gh_cli_credential
      ; Alcotest.test_case "a declaration may name the registered client"
            `Quick test_a_declaration_may_name_the_registered_client
      ; Alcotest.test_case "the client dials the server a declaration names"
            `Quick test_the_client_dials_the_server_a_declaration_names
      ; Alcotest.test_case "absent credential source is the OAuth exchange"
            `Quick test_absent_credential_source_is_the_oauth_exchange
      ; Alcotest.test_case "shipped Figma desktop file takes no credential"
            `Quick test_shipped_figma_desktop_takes_no_credential
      ; Alcotest.test_case "no_credential admits loopback http"
            `Quick test_no_credential_admits_loopback_http
      ; Alcotest.test_case "no_credential refuses http off this host"
            `Quick test_no_credential_refuses_http_off_this_host
      ; Alcotest.test_case "no_credential admits https anywhere"
            `Quick test_no_credential_admits_https_anywhere
      ; Alcotest.test_case "no_credential refuses an [oauth] table"
            `Quick test_no_credential_refuses_an_oauth_table
      ; Alcotest.test_case "oauth_exchange still refuses loopback http"
            `Quick test_oauth_exchange_still_refuses_loopback_http
      ; Alcotest.test_case "no_credential takes the default account only"
            `Quick test_no_credential_takes_the_default_account_only
      ; Alcotest.test_case "operator_bearer reads over https"
            `Quick test_operator_bearer_reads_over_https
      ; Alcotest.test_case "operator_bearer refuses plain http"
            `Quick test_operator_bearer_refuses_plain_http
      ; Alcotest.test_case "operator_bearer refuses an [oauth] table"
            `Quick test_operator_bearer_refuses_an_oauth_table
      ; Alcotest.test_case "unknown credential source is rejected"
            `Quick test_unknown_credential_source_is_rejected
      ; Alcotest.test_case "github_cli source requires a host"
            `Quick test_github_cli_source_requires_a_host
      ; Alcotest.test_case "github_cli source with a host is accepted"
            `Quick test_github_cli_source_with_a_host_is_accepted
      ; Alcotest.test_case "a category is read and an unknown one is rejected"
            `Quick test_category_is_read_and_an_unknown_one_is_rejected
      ; Alcotest.test_case "keywords are read and a non-word is rejected"
            `Quick test_keywords_are_read_and_a_non_word_is_rejected
      ; Alcotest.test_case "reads the shipped Atlassian file" `Quick
            test_reads_the_shipped_declaration
      ; Alcotest.test_case "refuses a renamed file" `Quick
            test_rejects_a_renamed_file
      ; Alcotest.test_case "refuses a plaintext endpoint" `Quick
            test_rejects_a_plaintext_endpoint
      ; Alcotest.test_case "refuses a missing field" `Quick
            test_rejects_a_missing_field
      ; Alcotest.test_case "client_setup is read and a stray key is refused"
            `Quick test_client_setup_is_read_and_a_stray_key_is_refused
      ] )
  ; ( "what the declaration says against what stores it"
    , [ Alcotest.test_case "the shipped file entry is storable" `Quick
            test_the_shipped_file_entry_is_one_the_projection_accepts
      ; Alcotest.test_case "the shipped env entries are storable" `Quick
            test_the_shipped_env_entries_are_ones_the_projection_accepts
      ] )
  ]
