(** The declared-provider contract and the exchange it drives.

    Every case here runs without a provider: the exchange takes its HTTP call
    as an argument, so what is pinned is the request this builds and the
    answer it accepts, which is the part a live provider cannot tell us
    anything about anyway. *)

let check = Alcotest.check
let str = Alcotest.string

(* The shipped declaration, read from the same embedded tree the binary
   serves it from. Copying it into this file would let the two drift, and
   then a broken shipped file would pass a green test. *)
let shipped_atlassian () =
  match Embedded_config.read "identity/atlassian.toml" with
  | Some contents -> contents
  | None ->
      Alcotest.fail
        "config/identity/atlassian.toml is not in the embedded config tree"

let atlassian_toml =
  {|
id = "atlassian"
label = "Atlassian"
mcp_url = "https://mcp.atlassian.com/v2/mcp"
access_token_env = "ATLASSIAN_ACCESS_TOKEN"
expires_at_env = "ATLASSIAN_ACCESS_TOKEN_EXPIRES_AT"
refresh_token_file = "/home/keeper/.atlassian/refresh_token"
renew_before_sec = 600

[authorize_params]
audience = "api.atlassian.com"
|}

let load_or_fail ?(file_name = "atlassian") contents =
  match Keeper_oauth_provider.load ~file_name ~contents with
  | Ok provider -> provider
  | Error err ->
      Alcotest.failf "declaration rejected: %s"
        (Keeper_oauth_provider.error_to_string err)

let expect_rejected ~why ?(file_name = "atlassian") contents =
  match Keeper_oauth_provider.load ~file_name ~contents with
  | Ok _ -> Alcotest.failf "accepted a declaration that %s" why
  | Error _ -> ()

let shipped_github () =
  match Embedded_config.read "identity/github.toml" with
  | Some contents -> contents
  | None ->
      Alcotest.fail
        "config/identity/github.toml is not in the embedded config tree"

let shipped_figma () =
  match Embedded_config.read "identity/figma.toml" with
  | Some contents -> contents
  | None ->
      Alcotest.fail "config/identity/figma.toml is not in the embedded config tree"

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
      let contents =
        String.split_on_char '\n' atlassian_toml
        |> List.map (fun line ->
             if String.starts_with ~prefix:"mcp_url =" line
             then Printf.sprintf "mcp_url = %S" url
             else line)
        |> String.concat "\n"
      in
      check (Alcotest.option str) "never export additional parameters" None
        (Provider.public_mcp_url (load_or_fail contents)))
    [ "https://example.com/mcp?x=y"; "https://user@example.com/mcp"; "https://example.com/mcp#x" ];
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
    ; "http://localhost:/mcp"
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

(* ── discovery ──────────────────────────────────────────────────────── *)

(* The two answers as the live servers gave them (protected-resource from
   /v2/mcp on 2026-12-13; authorization-server identical since 2026-08-26).
   Recorded, not fetched: what these pin is our reading of the shapes, and a
   test that needs the network cannot say when a shape changed. *)
(* Same shape [test_keeper_toml.ml] uses: DUNE_SOURCEROOT when dune sets it,
   otherwise walk up until the tree looks like this repo. Reading the file
   rather than pasting it here keeps one copy of what the servers actually
   said. *)
let rec ascend_to_repo path =
  if Sys.file_exists (Filename.concat path "dune-project") then Some path
  else
    let parent = Filename.dirname path in
    if String.equal parent path then None else ascend_to_repo parent

let repo_root () =
  match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root when Sys.file_exists (Filename.concat root "dune-project") ->
      Some root
  | _ -> ascend_to_repo (Sys.getcwd ())

let fixture name =
  match repo_root () with
  | None -> Alcotest.failf "cannot find the repo root from %s" (Sys.getcwd ())
  | Some root ->
      let path =
        Filename.concat
          (Filename.concat root "test/fixtures/oauth_discovery")
          name
      in
      if Sys.file_exists path then
        In_channel.with_open_bin path In_channel.input_all
      else Alcotest.failf "recorded answer %s is missing" path

let atlassian_mcp_url = "https://mcp.atlassian.com/v2/mcp"

let recorded_get ~expect_first ~expect_second =
  let asked = ref [] in
  let get ~url =
    asked := url :: !asked;
    if String.equal url expect_first then
      Ok (200, fixture "atlassian-protected-resource.json")
    else if String.equal url expect_second then
      Ok (200, fixture "atlassian-authorization-server.json")
    else Ok (404, "not found")
  in
  (get, asked)

(* Discovery asks the MCP endpoint where its metadata is before computing a
   URL, and the default does that over the network. Every test here says
   what the server answered instead, so none of them reaches for it. *)
let no_header ~url:_ = Keeper_oauth_discovery.Unanswered

let protected_resource_url =
  "https://mcp.atlassian.com/.well-known/oauth-protected-resource/v2/mcp"

let authorization_server_url =
  "https://auth.atlassian.com/.well-known/oauth-authorization-server/VCeDsk8ZHncYF1g234fKtc4lNipbBhu3"

(* ── the exchange ────────────────────────────────────────────────────── *)

let redirect_uri = "http://127.0.0.1:8935/api/v1/keepers/oauth-fixture/oauth/callback"

(* Built from the recorded answers rather than by hand, so what the exchange
   is handed is what discovery actually produces. *)
let discovered_atlassian () =
  let get, _ =
    recorded_get ~expect_first:protected_resource_url
      ~expect_second:authorization_server_url
  in
  match Keeper_oauth_discovery.discover ~get ~ask:no_header
    ~mcp_url:atlassian_mcp_url () with
  | Ok found -> found
  | Error err ->
      Alcotest.failf "discovery failed: %s"
        (Keeper_oauth_discovery.error_to_string err)

let begin_for ?(keeper="oauth-fixture") provider =
  Keeper_oauth_flow.begin_authorization ~account:Keeper_oauth_account.default ~provider
    ~discovered:(discovered_atlassian ()) ~client_id:"client-abc" ~scopes:[]
    ~redirect_uri ~keeper

let query_of url =
  match String.index_opt url '?' with
  | None -> Alcotest.failf "authorize URL carries no query: %s" url
  | Some at ->
      String.sub url (at + 1) (String.length url - at - 1)
      |> String.split_on_char '&'
      |> List.filter_map (fun pair ->
             match String.index_opt pair '=' with
             | None -> None
             | Some eq ->
                 Some
                   ( Uri.pct_decode (String.sub pair 0 eq),
                     Uri.pct_decode
                       (String.sub pair (eq + 1) (String.length pair - eq - 1))
                   ))

let param query key =
  match List.assoc_opt key query with
  | Some value -> value
  | None -> Alcotest.failf "authorize URL carries no %s" key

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
        "https://mcp.ramp.com/oauth/authorize?auth_level=auto"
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
        "https://mcp.ramp.com/oauth/authorize?tenant=acme&prompt=old&resource=https%3A%2F%2Fmcp.atlassian.com%2Fv2%2Fmcp#step%202"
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

let recording_post answer =
  let seen = ref None in
  let post ~url ~headers ~body =
    seen := Some (url, headers, body);
    answer
  in
  (post, seen)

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

let complete_with _provider pending ~state ~answer =
  let post, seen = recording_post answer in
  let result =
    Keeper_oauth_flow.complete ~post ~discovered:(discovered_atlassian ())
      ~client_id:"client-abc" ~pending ~code:"the-code" ~state
      ~now:1000.0 ()
  in
  (result, seen)

let ok_answer =
  Ok
    ( 200,
      {|{"access_token":"at-1","refresh_token":"rt-1","expires_in":3600,"scope":"read:jira:agent-interface"}|}
    )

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
       ~registration_url:"https://auth.example.com/register"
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
       ~url:"https://auth.example.com/revoke" ~client_id ~token:"rt-1"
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

(* ── the exchanges waiting for a browser ─────────────────────────────── *)

(* The four writes of a login that one Keeper keeps for itself. *)
let publish_its_own table ~state ~write =
  match
    Keeper_oauth_pending.publish_login table ~state ~decide:(fun () ->
      Ok (Keeper_oauth_pending.Its_own_login write))
  with
  | Keeper_oauth_pending.Published (attachment, (_ : unit option)) ->
    Keeper_oauth_pending.Published attachment
  | Keeper_oauth_pending.Publication_superseded -> Keeper_oauth_pending.Publication_superseded
  | Keeper_oauth_pending.Publication_failed detail ->
    Keeper_oauth_pending.Publication_failed detail
;;

let in_flight_for ?(keeper="oauth-fixture") provider : Keeper_oauth_pending.in_flight =
  { pending = begin_for ~keeper provider
  ; discovered = discovered_atlassian ()
  ; client =
      Keeper_oauth_client_store.Registered
        { Keeper_oauth_client_store.Registered.client_id = "client-abc"
        ; client_secret = None
        ; secret_expires_at = None
        }
  ; token_auth_method = Keeper_oauth_provider.Public_client
  ; allow_missing_callback_iss = false
  ; others = []
  }

let admit_scope table provider =
  Keeper_oauth_pending.admit ~account:Keeper_oauth_account.default table ~keeper:"oauth-fixture"
    ~provider_id:provider.Keeper_oauth_provider.id

let admit_held table (held : Keeper_oauth_pending.in_flight) =
  Keeper_oauth_pending.admit ~account:Keeper_oauth_account.default table
    ~keeper:held.Keeper_oauth_pending.pending.Keeper_oauth_flow.keeper
    ~provider_id:held.Keeper_oauth_pending.pending.Keeper_oauth_flow.provider_id

(* One start with nothing admitted after it: the order rule cannot refuse it. *)
let remember_held table ~now ~ttl_sec held =
  match
    Keeper_oauth_pending.remember table (admit_held table held) ~now
      ~ttl_sec held
  with
  | Ok attempt_id -> attempt_id
  | Error Keeper_oauth_pending.Newer_start_admitted ->
      Alcotest.fail "a lone start was refused as stale"


(* Every change a status reader would see reaches the change observer, named
   by the table's workspace and the Keeper; reads, refused starts and replayed
   or unadmitted calls change nothing and report nothing. *)
let test_attempt_changes_reach_the_change_observer () =
  let provider = load_or_fail atlassian_toml in
  let provider_id = provider.Keeper_oauth_provider.id in
  let heard = ref [] in
  Keeper_oauth_pending.install_change_observer (fun ~base_path ~keeper ->
    heard := (base_path, keeper) :: !heard);
  Fun.protect
    ~finally:(fun () ->
      Keeper_oauth_pending.install_change_observer (fun ~base_path:_ ~keeper:_ -> ()))
    (fun () ->
      let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
      let reports () = List.length !heard in
      let held = in_flight_for provider in
      let state = held.Keeper_oauth_pending.pending.Keeper_oauth_flow.state in
      let stale = admit_held table held in
      let attempt_id = remember_held table ~now:0. ~ttl_sec:600. held in
      check Alcotest.int "holding an attempt reports it" 1 (reports ());
      (match
         Keeper_oauth_pending.remember table stale ~now:0. ~ttl_sec:600.
           (in_flight_for provider)
       with
       | Error Keeper_oauth_pending.Newer_start_admitted -> ()
       | Ok _ -> Alcotest.fail "an earlier admission replaced a later start");
      check Alcotest.int "a refused start reports nothing" 1 (reports ());
      ignore
        (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:1. ~attempt_id ~keeper:"oauth-fixture"
           ~provider_id);
      ignore (Keeper_oauth_pending.waiting table ~now:1.);
      check Alcotest.int "reading reports nothing" 1 (reports ());
      ignore (Keeper_oauth_pending.take table ~now:1. ~state);
      check Alcotest.int "admitting the callback reports it" 2 (reports ());
      ignore (Keeper_oauth_pending.take table ~now:2. ~state);
      check Alcotest.int "a replayed callback reports nothing" 2 (reports ());
      ignore
        (publish_its_own table ~state ~write:(function
           | Keeper_oauth_pending.Client -> Error "fixture storage failure"
           | Keeper_oauth_pending.Refresh_token | Keeper_oauth_pending.Access_token
           | Keeper_oauth_pending.Expiry -> Ok ()));
      check Alcotest.int "an interrupted publication reports it" 3 (reports ());
      check Alcotest.bool "the interrupted attempt admits no finish" true
        (Keeper_oauth_pending.finish table ~state (Error ())
         = Keeper_oauth_pending.Not_admitted);
      check Alcotest.int "a finish that records nothing reports nothing" 3 (reports ());
      let next = in_flight_for provider in
      let next_state = next.Keeper_oauth_pending.pending.Keeper_oauth_flow.state in
      ignore (remember_held table ~now:3. ~ttl_sec:600. next);
      ignore (Keeper_oauth_pending.take table ~now:4. ~state:next_state);
      check Alcotest.bool "the next attempt's outcome is recorded" true
        (Keeper_oauth_pending.finish table ~state:next_state
           (Ok (Keeper_oauth_pending.Tools_discovered 2))
         = Keeper_oauth_pending.Recorded);
      check Alcotest.int "holding, admitting and finishing each report" 6 (reports ());
      ignore
        (Keeper_oauth_pending.retire_scope ~account:Keeper_oauth_account.default table ~keeper:"oauth-fixture" ~provider_id
           ~local_delete:(fun () -> Ok ()));
      check Alcotest.int "retiring the scope reports it" 7 (reports ());
      check Alcotest.bool "every report names the workspace and the Keeper" true
        (List.for_all
           (fun (base_path, keeper) ->
             String.equal base_path "isolated-oauth-test"
             && String.equal keeper "oauth-fixture")
           !heard))


let test_a_state_is_redeemed_once () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let held = in_flight_for provider in
  ignore (remember_held table ~now:0.0 ~ttl_sec:600.0 held);
  let state = held.Keeper_oauth_pending.pending.Keeper_oauth_flow.state in
  (match Keeper_oauth_pending.take table ~now:1.0 ~state with
  | None -> Alcotest.fail "the exchange was not held"
  | Some found ->
      check str "the verifier came back"
        held.Keeper_oauth_pending.pending.Keeper_oauth_flow.verifier
        found.Keeper_oauth_pending.pending.Keeper_oauth_flow.verifier;
      (* The callback redeems at the endpoint the authorize call was built
         from, not one discovered again in between. *)
      check str "and so did the endpoint it must redeem at"
        held.Keeper_oauth_pending.discovered.Keeper_oauth_discovery.token_url
        found.Keeper_oauth_pending.discovered.Keeper_oauth_discovery.token_url);
  (* A replayed callback finds nothing, which is what it should find. *)
  Alcotest.(check Alcotest.bool)
    "a second callback finds nothing" true
    (Keeper_oauth_pending.take table ~now:2.0 ~state = None)

let test_an_abandoned_login_expires () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let held = in_flight_for provider in
  ignore (remember_held table ~now:0.0 ~ttl_sec:600.0 held);
  let state = held.Keeper_oauth_pending.pending.Keeper_oauth_flow.state in
  Alcotest.(check int) "held while inside the window" 1
    (Keeper_oauth_pending.waiting table ~now:599.0);
  Alcotest.(check int) "gone once past it" 0
    (Keeper_oauth_pending.waiting table ~now:601.0);
  Alcotest.(check Alcotest.bool)
    "and a late callback finds nothing" true
    (Keeper_oauth_pending.take table ~now:601.0 ~state = None)

let test_logins_do_not_collide () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let one = in_flight_for provider and two = in_flight_for ~keeper:"other-keeper" provider in
  ignore (remember_held table ~now:0.0 ~ttl_sec:600.0 one);
  ignore (remember_held table ~now:0.0 ~ttl_sec:600.0 two);
  Alcotest.(check int) "both are held" 2
    (Keeper_oauth_pending.waiting table ~now:1.0);
  let verifier (f : Keeper_oauth_pending.in_flight) =
    f.Keeper_oauth_pending.pending.Keeper_oauth_flow.verifier
  in
  let state_of (f : Keeper_oauth_pending.in_flight) =
    f.Keeper_oauth_pending.pending.Keeper_oauth_flow.state
  in
  match
    ( Keeper_oauth_pending.take table ~now:1.0 ~state:(state_of one),
      Keeper_oauth_pending.take table ~now:1.0 ~state:(state_of two) )
  with
  | Some a, Some b ->
      check str "the first kept its own verifier" (verifier one) (verifier a);
      check str "the second kept its own" (verifier two) (verifier b)
  | _ -> Alcotest.fail "one of two concurrent logins was lost"

let test_admitted_exchange_status_outlives_deadline () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let held = in_flight_for provider in
  let attempt_id = remember_held table ~now:0. ~ttl_sec:600. held in
  let state = held.pending.Keeper_oauth_flow.state in
  check Alcotest.bool "completion id is not callback authority" true (attempt_id <> state);
  let status now = Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now ~attempt_id
    ~keeper:"oauth-fixture" ~provider_id:provider.Keeper_oauth_provider.id in
  let post ~url:_ ~headers:_ ~body:_ =
    check Alcotest.bool "admission survives deadline during actual exchange" true
      (status 601. = Some Keeper_oauth_pending.Callback_admitted);
    check Alcotest.bool "callback replay cannot redeem admitted exchange" true
      (Keeper_oauth_pending.take table ~now:601. ~state = None);
    Ok (200, {|{"access_token":"synthetic-token"}|}) in
  (match Keeper_oauth_session.finish ~post ~pending:table ~state ~code:"synthetic-code" ~now:599. () with
   | Error error -> Alcotest.fail (Keeper_oauth_session.finish_error_to_string error)
   | Ok _ -> ());
  check Alcotest.bool "exchange alone does not claim credential publication" true
    (status 602. = Some Keeper_oauth_pending.Callback_admitted);
  ignore (Keeper_oauth_pending.finish table ~state
    (Ok Keeper_oauth_pending.Credentials_published_discovery_failed));
  check Alcotest.bool "publication remains observable after consent deadline" true
    (status 603. = Some (Keeper_oauth_pending.Completed
      { completion = Credentials_published_discovery_failed; shared = None }));
  ignore (Keeper_oauth_pending.finish table ~state (Error ()));
  check Alcotest.bool "replay cannot replace terminal completion" true
    (status 604. = Some (Keeper_oauth_pending.Completed
      { completion = Credentials_published_discovery_failed; shared = None }));
  check Alcotest.bool "other Keeper cannot read handle" true
    (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:604. ~attempt_id ~keeper:"other" ~provider_id:provider.id = None)

let test_a_start_that_never_registers_still_refuses_an_earlier_one () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let earlier = admit_scope table provider in
  (* The later start consumed its admission and then died during discovery,
     so it never reaches this table. *)
  ignore (admit_scope table provider);
  let held = in_flight_for provider in
  check Alcotest.bool "an issued admission refuses an earlier start, not a registered one" true
    (Keeper_oauth_pending.remember table earlier ~now:0. ~ttl_sec:600. held
     = Error Keeper_oauth_pending.Newer_start_admitted);
  Alcotest.(check int) "nothing was remembered" 0 (Keeper_oauth_pending.waiting table ~now:1.)

let test_a_newer_start_supersedes_an_admitted_publication () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let first = in_flight_for provider and second = in_flight_for provider in
  let first_id = remember_held table ~now:0. ~ttl_sec:600. first in
  let state = first.pending.Keeper_oauth_flow.state in
  check Alcotest.bool "the first exchange was admitted for publication" true
    (Keeper_oauth_pending.take table ~now:1. ~state <> None);
  let () = match Keeper_oauth_pending.remember table (admit_scope table provider) ~now:2. ~ttl_sec:600. second with
    | Ok _ -> ()
    | Error Keeper_oauth_pending.Newer_start_admitted ->
        Alcotest.fail "the newer start was refused" in
  ignore (Keeper_oauth_pending.finish table ~state
    (Ok Keeper_oauth_pending.Credentials_published_discovery_failed));
  check Alcotest.bool "a superseded publication cannot complete over the newer attempt" true
    (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:3. ~attempt_id:first_id
       ~keeper:"oauth-fixture" ~provider_id:provider.Keeper_oauth_provider.id
     = Some Keeper_oauth_pending.Superseded)

let test_a_start_for_another_scope_does_not_refuse_an_earlier_one () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let earlier = admit_scope table provider in
  (* Another Keeper logging in to the same provider is unrelated to this
     Keeper's start, however its admission compares. *)
  ignore
    (Keeper_oauth_pending.admit ~account:Keeper_oauth_account.default table ~keeper:"another-keeper"
       ~provider_id:provider.Keeper_oauth_provider.id);
  (match
     Keeper_oauth_pending.remember table earlier ~now:0. ~ttl_sec:600.
       (in_flight_for provider)
   with
   | Ok _ -> ()
   | Error Keeper_oauth_pending.Newer_start_admitted ->
       Alcotest.fail "a start for another Keeper refused this Keeper's start");
  Alcotest.(check int) "the earlier start is held" 1
    (Keeper_oauth_pending.waiting table ~now:1.)

let test_a_superseded_publication_writes_nothing () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let first = in_flight_for provider and second = in_flight_for provider in
  let _first_id = remember_held table ~now:0. ~ttl_sec:600. first in
  let state = first.pending.Keeper_oauth_flow.state in
  check Alcotest.bool "the callback was admitted" true
    (Keeper_oauth_pending.take table ~now:1. ~state <> None);
  let writes = ref 0 in
  check Alcotest.bool "an admitted publication runs its writes" true
    (match publish_its_own table ~state
       ~write:(fun _ -> incr writes; Ok ()) with
     | Published _ -> true
     | Publication_superseded | Publication_failed _ -> false);
  let () = match Keeper_oauth_pending.remember table (admit_scope table provider)
                   ~now:2. ~ttl_sec:600. second with
    | Ok _ -> ()
    | Error Keeper_oauth_pending.Newer_start_admitted ->
        Alcotest.fail "the newer start was refused" in
  check Alcotest.bool "a superseded publication runs no write" true
    (publish_its_own table ~state ~write:(fun _ -> incr writes; Ok ())
     = Keeper_oauth_pending.Publication_superseded);
  Alcotest.(check int) "only the admitted publication wrote its four entries" 4 !writes

(* The login that is being finished is not a consent that its own change
   cancels. One that another Keeper has open is, once that Keeper came. *)
let test_a_shared_login_does_not_cancel_itself () =
  let base_path = Filename.temp_dir "masc-shared-consent-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let provider = load_or_fail atlassian_toml in
  let provider_id = provider.Keeper_oauth_provider.id in
  let table = Keeper_oauth_pending.create ~base_path () in
  let held = in_flight_for provider and other = in_flight_for ~keeper:"another" provider in
  let state = held.pending.Keeper_oauth_flow.state in
  let account = Keeper_oauth_account.default in
  let attempt = remember_held table ~now:0. ~ttl_sec:600. held in
  let other_attempt = remember_held table ~now:0. ~ttl_sec:600. other in
  ignore (Keeper_oauth_pending.take table ~now:1. ~state);
  let joining = [ "oauth-fixture"; "another" ] in
  let status keeper attempt_id =
    Keeper_oauth_pending.status table ~now:2. ~attempt_id ~keeper ~provider_id ~account
  in
  let publish write =
    Keeper_oauth_pending.publish_login table ~state ~decide:(fun () ->
      Ok
        (Keeper_oauth_pending.A_shared_login
           { taken_off = []; joining; write; shared_login = Replaced_if Result.is_ok }))
  in
  check Alcotest.bool "a login that was not written is not published" true
    (publish (fun () -> Error "disk full") = Keeper_oauth_pending.Publication_failed "disk full");
  check Alcotest.bool "and the other Keeper can still finish the login it has open" true
    (match status "another" other_attempt with
     | Some (Keeper_oauth_pending.Awaiting_consent _) -> true
     | Some _ | None -> false);
  let write_records () =
    List.fold_left
      (fun so_far keeper ->
        Result.bind so_far (fun () ->
          Keeper_shared_login.write_use ~base_path ~keeper ~provider_id ~account))
      (Ok ()) joining
    |> Result.map (fun () -> joining)
  in
  (match publish write_records with
   | Keeper_oauth_pending.Published (_, written) ->
     check Alcotest.(option (list string)) "what was written is returned" (Some joining) written
   | Keeper_oauth_pending.Publication_superseded | Keeper_oauth_pending.Publication_failed _ ->
     Alcotest.fail "the login cancelled itself");
  check Alcotest.bool "its outcome is recorded" true
    (Keeper_oauth_pending.finish table ~state (Ok (Keeper_oauth_pending.Tools_discovered 2))
     = Keeper_oauth_pending.Recorded);
  check Alcotest.bool "and read back" true
    (status "oauth-fixture" attempt
     = Some (Keeper_oauth_pending.Completed { completion = Tools_discovered 2; shared = None }));
  check Alcotest.bool "the other Keeper's open consent is cancelled" true
    (status "another" other_attempt = Some Keeper_oauth_pending.Superseded)

(* A call refused with an old token goes again only as the same login. *)
let test_renewed_since_follows_a_renewal_and_not_a_new_login () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let attempt = in_flight_for provider in
  let _id = remember_held table ~now:0. ~ttl_sec:600. attempt in
  let capture () =
    Keeper_oauth_pending.capture_attachment table ~keeper:"oauth-fixture"
      ~provider_id:provider.Keeper_oauth_provider.id ~account:Keeper_oauth_account.default in
  let renewed attachment = Option.is_some (Keeper_oauth_pending.renewed_since attachment) in
  let renew ~write = ignore (Keeper_oauth_pending.publish_renewal (capture ()) ~write) in
  let first = capture () in
  check Alcotest.bool "nothing was renewed" false (renewed first);
  renew ~write:(fun () -> Ok ());
  renew ~write:(fun () -> Ok ());
  check Alcotest.bool "two renewals are the same login" true (renewed first);
  let before_failure = capture () in
  renew ~write:(fun () -> Error "disk is full");
  check Alcotest.bool "a renewal that was not stored is none" false (renewed before_failure);
  let before_login = capture () in
  let state = attempt.pending.Keeper_oauth_flow.state in
  check Alcotest.bool "the callback was admitted" true
    (Keeper_oauth_pending.take table ~now:1. ~state <> None);
  check Alcotest.bool "the new login is published" true
    (match publish_its_own table ~state ~write:(fun _ -> Ok ()) with
     | Published _ -> true
     | Publication_superseded | Publication_failed _ -> false);
  check Alcotest.bool "a new login may be another user" false (renewed before_login);
  let before_detach = capture () in
  check Alcotest.bool "the connection was detached" true
    (Result.is_ok (Keeper_oauth_pending.retire_scope table ~keeper:"oauth-fixture"
       ~provider_id:provider.Keeper_oauth_provider.id ~account:Keeper_oauth_account.default
       ~local_delete:(fun () -> Ok ())));
  check Alcotest.bool "a detached connection is not picked up" false (renewed before_detach)

let test_incomplete_publication_preserves_progress () =
  let provider = load_or_fail atlassian_toml in
  List.iter (fun (interrupted, completed) ->
    let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
    let held = in_flight_for provider in
    let attempt_id = remember_held table ~now:0. ~ttl_sec:600. held in
    let state = held.pending.Keeper_oauth_flow.state in
    ignore (Keeper_oauth_pending.take table ~now:1. ~state);
    let writes = ref [] in
    let result = publish_its_own table ~state
      ~write:(fun stage -> writes := !writes @ [stage];
        if stage=interrupted then Error "fixture storage failure" else Ok ()) in
    check Alcotest.bool "failure returned" true
      (result=Keeper_oauth_pending.Publication_failed "fixture storage failure");
    check Alcotest.bool "later writes did not run" true (!writes=completed @ [interrupted]);
    let status () = Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:2. ~attempt_id
      ~keeper:"oauth-fixture" ~provider_id:provider.Keeper_oauth_provider.id in
    let before = status () in
    check Alcotest.bool "completed writes and interrupted write remain distinct" true
      (match before with
       | Some (Keeper_oauth_pending.Credential_publication_incomplete progress) ->
           progress.completed_writes=completed && progress.interrupted_write=interrupted
       | None | Some (Awaiting_consent _ | Callback_admitted | Completed _ | Failed _
         | Expired | Superseded) -> false);
    ignore (Keeper_oauth_pending.finish table ~state (Error ()));
    check Alcotest.bool "outer failure cannot erase publication progress" true (status ()=before);
    check Alcotest.bool "a replay cannot start writes again" true
      (publish_its_own table ~state
        ~write:(fun _ -> Alcotest.fail "a replay reached storage")
       = Keeper_oauth_pending.Publication_superseded))
    Keeper_oauth_pending.[Refresh_token, []; Client, [Refresh_token];
      Access_token, [Refresh_token; Client];
      Expiry, [Refresh_token; Client; Access_token]]

let test_publication_exception_preserves_progress_and_unlocks () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let held = in_flight_for provider in
  let attempt_id = remember_held table ~now:0. ~ttl_sec:600. held in
  let state = held.pending.Keeper_oauth_flow.state in
  ignore (Keeper_oauth_pending.take table ~now:1. ~state);
  let interrupted = ref false in
  (try ignore (publish_its_own table ~state
      ~write:(function
        | Refresh_token | Client -> Ok ()
        | Access_token -> raise Exit
        | Expiry -> Alcotest.fail "expiry ran after interrupted access write"))
   with Exit -> interrupted := true);
  check Alcotest.bool "the original exception escaped" true !interrupted;
  check Alcotest.bool "the mutex was released and progress survived" true
    (match Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:2. ~attempt_id
       ~keeper:"oauth-fixture" ~provider_id:provider.Keeper_oauth_provider.id with
     | Some (Credential_publication_incomplete progress) ->
         progress.completed_writes=[Refresh_token; Client]
         && progress.interrupted_write=Access_token
     | None | Some (Awaiting_consent _ | Callback_admitted | Completed _ | Failed _
       | Expired | Superseded) -> false)

let test_disconnect_retires_callback_and_slow_start_authority () =
  List.iter (fun admitted ->
    let provider = load_or_fail atlassian_toml in
    let table = Keeper_oauth_pending.create ~base_path:"isolated-detach-test" () in
    let held = in_flight_for provider in
    let attempt_id = remember_held table ~now:0. ~ttl_sec:600. held in
    let state = held.pending.Keeper_oauth_flow.state in
    let earlier_start = admit_scope table provider in
    if admitted then ignore (Keeper_oauth_pending.take table ~now:1. ~state);
    ignore (Keeper_oauth_pending.retire_scope ~account:Keeper_oauth_account.default table ~keeper:"oauth-fixture"
      ~provider_id:provider.id ~local_delete:(fun () -> Ok ()));
    check Alcotest.bool "detach retires both awaiting and admitted callbacks" true
      (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:2. ~attempt_id
         ~keeper:"oauth-fixture" ~provider_id:provider.id = Some Superseded);
    check Alcotest.bool "the verifier cannot be redeemed after detach" true
      (Keeper_oauth_pending.take table ~now:2. ~state = None);
    check Alcotest.bool "late callback cannot write credentials" true
      (publish_its_own table ~state
        ~write:(fun _ -> Alcotest.fail "retired callback wrote credentials")
       = Publication_superseded);
    check Alcotest.bool "late success is not an attached result" true
      (Keeper_oauth_pending.finish table ~state (Ok (Tools_discovered 1)) = Not_admitted);
    check Alcotest.bool "slow start cannot restore consent after detach" true
      (Keeper_oauth_pending.remember table earlier_start ~now:2. ~ttl_sec:600. held
       = Error Newer_start_admitted)) [false; true]

let test_retire_keeper_retires_all_scopes_entries_and_slow_starts () =
  let provider = load_or_fail atlassian_toml in
  let provider_id = provider.Keeper_oauth_provider.id in
  List.iter
    (fun admitted ->
      let heard = ref [] in
      Keeper_oauth_pending.install_change_observer (fun ~base_path ~keeper ->
        heard := (base_path, keeper) :: !heard);
      Fun.protect
        ~finally:(fun () ->
          Keeper_oauth_pending.install_change_observer (fun ~base_path:_ ~keeper:_ -> ()))
        (fun () ->
          let table =
            Keeper_oauth_pending.create ~base_path:"isolated-retire-keeper-test" ()
          in
          let held = in_flight_for ~keeper:"oauth-fixture" provider in
          let attempt_id = remember_held table ~now:0. ~ttl_sec:600. held in
          let state = held.pending.Keeper_oauth_flow.state in
          let earlier_start = admit_scope table provider in
          if admitted then ignore (Keeper_oauth_pending.take table ~now:1. ~state);
          let second_attachment =
            Keeper_oauth_pending.capture_attachment ~account:Keeper_oauth_account.default table
              ~keeper:"oauth-fixture" ~provider_id:"other-provider"
          in
          let other_held = in_flight_for ~keeper:"other-fixture" provider in
          let other_attempt_id = remember_held table ~now:0. ~ttl_sec:600. other_held in
          let other_attachment =
            Keeper_oauth_pending.capture_attachment ~account:Keeper_oauth_account.default table
              ~keeper:"other-fixture" ~provider_id
          in
          heard := [];
          check (Alcotest.result Alcotest.unit str) "retire_keeper succeeds"
            (Ok ())
            (Keeper_oauth_pending.retire_keeper table ~keeper:"oauth-fixture"
               ~local_delete:(fun () -> Ok ()));
          check (Alcotest.list (Alcotest.pair str str))
            "retire_keeper reports once for the retired Keeper"
            [ "isolated-retire-keeper-test", "oauth-fixture" ]
            !heard;
          check Alcotest.bool "retire_keeper supersedes awaiting and admitted callbacks" true
            (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:2. ~attempt_id
               ~keeper:"oauth-fixture" ~provider_id
             = Some Keeper_oauth_pending.Superseded);
          check Alcotest.bool "verifier cannot be redeemed after retire_keeper" true
            (Keeper_oauth_pending.take table ~now:2. ~state = None);
          check Alcotest.bool "late callback cannot write credentials after retire_keeper" true
            (publish_its_own table ~state
               ~write:(fun _ -> Alcotest.fail "retired callback wrote credentials")
             = Keeper_oauth_pending.Publication_superseded);
          check Alcotest.bool "late finish is not admitted after retire_keeper" true
            (Keeper_oauth_pending.finish table ~state
               (Ok (Keeper_oauth_pending.Tools_discovered 1))
             = Keeper_oauth_pending.Not_admitted);
          check Alcotest.bool "slow start admitted before purge cannot remember consent" true
            (Keeper_oauth_pending.remember table earlier_start ~now:2. ~ttl_sec:600. held
             = Error Keeper_oauth_pending.Newer_start_admitted);
          check Alcotest.bool "other provider scope of the retired Keeper is also retired" false
            (Keeper_oauth_pending.attachment_current second_attachment);
          check Alcotest.bool "another Keeper's awaiting login stays intact" true
            (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:2. ~attempt_id:other_attempt_id
               ~keeper:"other-fixture" ~provider_id
             = Some (Keeper_oauth_pending.Awaiting_consent 600.));
          check Alcotest.bool "another Keeper's attachment stays current" true
            (Keeper_oauth_pending.attachment_current other_attachment);
          heard := [];
          check (Alcotest.result Alcotest.unit str)
            "retire_keeper for a Keeper with no scopes or entries is a quiet no-op"
            (Ok ())
            (Keeper_oauth_pending.retire_keeper table ~keeper:"never-attached"
               ~local_delete:(fun () -> Ok ()));
          check (Alcotest.list (Alcotest.pair str str))
            "no-op retire_keeper fires no change observer notification"
            []
            !heard;
          let before_failed_delete =
            Keeper_oauth_pending.capture_attachment ~account:Keeper_oauth_account.default table
              ~keeper:"oauth-fixture" ~provider_id
          in
          check (Alcotest.result Alcotest.unit str)
            "retire_keeper surfaces local_delete error"
            (Error "delete refused")
            (Keeper_oauth_pending.retire_keeper table ~keeper:"oauth-fixture"
               ~local_delete:(fun () -> Error "delete refused"));
          check Alcotest.bool
            "failed local_delete still retires pre-purge attachment"
            false
            (Keeper_oauth_pending.attachment_current before_failed_delete)))
    [ false; true ]

let test_failed_new_catalog_request_still_retires_older_result () =
  let table = Keeper_oauth_pending.create ~base_path:"isolated-catalog-test" () in
  let attachment = Keeper_oauth_pending.capture_attachment ~account:Keeper_oauth_account.default table
    ~keeper:"oauth-fixture" ~provider_id:"fixture" in
  let begin_catalog () = match Keeper_oauth_pending.begin_catalog attachment with
    | Some publication -> publication
    | None -> Alcotest.fail "current attachment could not start discovery" in
  let older = begin_catalog () in
  let newer = begin_catalog () in
  check Alcotest.bool "latest request reports its storage error" true
    (Keeper_oauth_pending.publish_catalog newer ~write:(fun () -> Error "fixture refusal")
     = Publication_failed "fixture refusal");
  check Alcotest.bool "older discovery cannot replace it after the failure" true
    (Keeper_oauth_pending.publish_catalog older
      ~write:(fun () -> Alcotest.fail "old discovery overwrote the catalog")
     = Publication_superseded)

let test_failed_renewal_or_detach_invalidates_borrowed_results () =
  let table = Keeper_oauth_pending.create ~base_path:"isolated-renewal-test" () in
  let capture provider_id = Keeper_oauth_pending.capture_attachment ~account:Keeper_oauth_account.default table
    ~keeper:"oauth-fixture" ~provider_id in
  let old = capture "fixture" and unrelated = capture "other-provider" in
  let publication = match Keeper_oauth_pending.begin_catalog old with
    | Some publication -> publication
    | None -> Alcotest.fail "initial discovery was refused" in
  check Alcotest.bool "partial renewal error is returned" true
    (Keeper_oauth_pending.publish_renewal old ~write:(fun () -> Error "partial write")
     = Publication_failed "partial write");
  check Alcotest.bool "a partial credential write invalidates the old observation" false
    (Keeper_oauth_pending.attachment_current old);
  check Alcotest.bool "old discovery cannot publish against changed credentials" true
    (Keeper_oauth_pending.publish_catalog publication
      ~write:(fun () -> Alcotest.fail "old credential catalog was published")
     = Publication_superseded);
  let before_detach = capture "fixture" in
  check (Alcotest.result Alcotest.unit str) "delete error remains an error"
    (Error "delete refused")
    (Keeper_oauth_pending.retire_scope ~account:Keeper_oauth_account.default table ~keeper:"oauth-fixture" ~provider_id:"fixture"
       ~local_delete:(fun () -> Error "delete refused"));
  check Alcotest.bool "delete failure does not readmit earlier work" false
    (Keeper_oauth_pending.attachment_current before_detach);
  check Alcotest.bool "fresh explicit work has its own authority" true
    (Keeper_oauth_pending.attachment_current (capture "fixture"));
  check Alcotest.bool "another provider remains independent" true
    (Keeper_oauth_pending.attachment_current unrelated)

let test_an_earlier_start_cannot_retire_a_later_one () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let earlier = admit_scope table provider in
  let later = admit_scope table provider in
  let first = in_flight_for provider and second = in_flight_for provider in
  let status_of attempt_id = Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:2. ~attempt_id
    ~keeper:"oauth-fixture" ~provider_id:provider.Keeper_oauth_provider.id in
  (* The restart's discovery answered first, so its consent was handed out
     before the earlier start reached the table. *)
  let later_id =
    match Keeper_oauth_pending.remember table later ~now:0. ~ttl_sec:600. second with
    | Ok attempt_id -> attempt_id
    | Error Keeper_oauth_pending.Newer_start_admitted ->
        Alcotest.fail "the later start was refused"
  in
  check Alcotest.bool "the earlier start finishing last is refused" true
    (Keeper_oauth_pending.remember table earlier ~now:1. ~ttl_sec:600. first
     = Error Keeper_oauth_pending.Newer_start_admitted);
  check Alcotest.bool "the consent the operator holds is still waiting" true
    (status_of later_id = Some (Keeper_oauth_pending.Awaiting_consent 600.));
  Alcotest.(check int) "and it is the only one" 1
    (Keeper_oauth_pending.waiting table ~now:2.);
  check Alcotest.bool "the refused start left no callback to redeem" true
    (Keeper_oauth_pending.take table ~now:2.
       ~state:first.Keeper_oauth_pending.pending.Keeper_oauth_flow.state = None);
  (* Arrival order still lets a later start retire an earlier consent. *)
  let next = admit_scope table provider in
  (match Keeper_oauth_pending.remember table next ~now:3. ~ttl_sec:600.
           (in_flight_for provider) with
   | Ok _ -> ()
   | Error Keeper_oauth_pending.Newer_start_admitted ->
       Alcotest.fail "the newest start was refused");
  check Alcotest.bool "a later start supersedes the earlier consent" true
    (status_of later_id = Some Keeper_oauth_pending.Superseded)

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
        found.Keeper_oauth_discovery.authorize_url;
      check str "token" "https://auth.atlassian.com/oauth/token"
        found.Keeper_oauth_discovery.token_url;
      Alcotest.(check Alcotest.bool)
        "S256 is offered" true found.Keeper_oauth_discovery.supports_pkce_s256;
      check Alcotest.bool "the issuer supports public client metadata" true
        found.Keeper_oauth_discovery.supports_public_cimd;
      Alcotest.(check Alcotest.bool)
        "dynamic registration is offered" true
        (found.Keeper_oauth_discovery.registration_url <> None);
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

let computed_url = "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"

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
  | Error (Keeper_oauth_discovery.Bad_mcp_url _) -> ()
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_discovery.error_to_string other)
  | Ok _ -> Alcotest.fail "a plaintext MCP server was discovered"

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
    check str "authorize_url" "https://mcp.klaviyo.com/authorize" d.Keeper_oauth_discovery.authorize_url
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
      ~registration_url:"https://auth.example.com/dcr/register"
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
      ~registration_url:"https://auth.example.com/dcr/register"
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
      ~registration_url:"https://auth.example.com/dcr/register"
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

(* ── the whole login, both halves ───────────────────────────────────── *)

let stub_discover
      ?(supports_pkce = true)
      ?(registration = Some "https://auth.example.com/dcr")
      ()
  =
  fun ~mcp_url ->
    ignore mcp_url;
    let base = discovered_atlassian () in
    Ok
      { base with
        Keeper_oauth_discovery.supports_pkce_s256 = supports_pkce
      ; registration_url = registration
      }

let never_register ~registration_url:_ ~client_name:_ ~redirect_uri:_ =
  Alcotest.fail "registered a client when an operator app was on file"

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

let operator_app ?secret ?(scopes = []) client_id =
  { Keeper_oauth_client_store.App.client_id; client_secret = secret; scopes }

let start_login ?metadata_client_id ?(app = None) ?(now = 0.0) ?(redirect_uri = redirect_uri)
    ?(account = Keeper_oauth_account.default) ~discover ~register provider table =
  let app =
    Option.map
      (fun app -> { Keeper_oauth_client_store.account = Keeper_oauth_account.default; app })
      app
  in
  Keeper_oauth_session.start ?metadata_client_id ~account ~discover ~register ~provider ~app
    ~client_name:"masc" ~redirect_uri ~keeper:"oauth-fixture" ~pending:table
    ~now:(fun () -> now) ~ttl_sec:600.0 ()

let started_client_id = function
  | Ok (started : Keeper_oauth_session.started) ->
    Keeper_oauth_client_store.login_client_id started.Keeper_oauth_session.client
  | Error err ->
    Alcotest.failf "start failed: %s" (Keeper_oauth_session.start_error_to_string err)

let test_a_restart_during_discovery_keeps_the_restarts_consent () =
  let provider = load_or_fail atlassian_toml in
  let table = Keeper_oauth_pending.create ~base_path:"isolated-oauth-test" () in
  let app = Some (operator_app "operators-own-app") in
  let restart = ref None in
  (* The operator restarts while the first start is still discovering, and
     the restart's discovery answers first. *)
  let slow_discover ~mcp_url =
    restart :=
      Some (start_login ~app ~discover:(stub_discover ())
              ~register:never_register provider table);
    stub_discover () ~mcp_url
  in
  (match
     start_login ~app ~discover:slow_discover ~register:never_register
       provider table
   with
   | Error Keeper_oauth_session.Superseded_by_newer_start -> ()
   | Error err ->
       Alcotest.failf "refused for another reason: %s"
         (Keeper_oauth_session.start_error_to_string err)
   | Ok _ -> Alcotest.fail "the earlier start replaced the restart's consent");
  match !restart with
  | None -> Alcotest.fail "the restart never ran"
  | Some (Error err) ->
      Alcotest.failf "the restart failed: %s"
        (Keeper_oauth_session.start_error_to_string err)
  | Some (Ok started) ->
      check Alcotest.bool "the restart's consent is the one waiting" true
        (Keeper_oauth_pending.status ~account:Keeper_oauth_account.default table ~now:1.
           ~attempt_id:started.Keeper_oauth_session.attempt_id
           ~keeper:"oauth-fixture" ~provider_id:provider.Keeper_oauth_provider.id
         = Some (Keeper_oauth_pending.Awaiting_consent 600.));
      Alcotest.(check int) "and nothing else waits" 1
        (Keeper_oauth_pending.waiting table ~now:1.)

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
  let register ~registration_url ~client_name ~redirect_uri:registered_for =
    check str "registers where discovery said" "https://auth.example.com/dcr"
      registration_url;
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
    start_login ~discover:(stub_discover ~registration:None ())
      ~register:never_register provider table
  with
  | Error (Keeper_oauth_session.No_registration _) -> ()
  | Error other ->
      Alcotest.failf "wrong refusal: %s"
        (Keeper_oauth_session.start_error_to_string other)
  | Ok _ -> Alcotest.fail "a login started with no client id and no way to get one"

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

(* ── which client redeems a Keeper's tokens ─────────────────────────── *)

let temp_dir () =
  let path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-oauth-client-%d-%d" (Unix.getpid ())
         (Random.int 1_000_000))
  in
  Unix.mkdir path 0o700;
  path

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
       (start ~metadata_client_id ~discover:(stub_discover ~registration:None ()) never_register));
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

let test_no_app_until_one_is_entered () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  match Store.load_app ~identity_dir ~provider ~account:Keeper_oauth_account.default with
  | Ok None -> ()
  | Ok (Some found) ->
      Alcotest.failf "found an app nobody entered: %s" found.Store.App.client_id
  | Error message -> Alcotest.failf "reading an empty directory failed: %s" message

let test_an_app_comes_back_and_stays_private () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  (match
     Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default
       (operator_app ~secret:"s3cret" ~scopes:[ "read"; "write" ] "operators-app")
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "saving failed: %s" message);
  (match Store.load_app ~identity_dir ~provider ~account:Keeper_oauth_account.default with
  | Ok (Some found) ->
      check str "the id that was saved" "operators-app" found.Store.App.client_id;
      check (Alcotest.option Alcotest.string) "the secret" (Some "s3cret")
        found.Store.App.client_secret;
      check Alcotest.(list string) "the scopes" [ "read"; "write" ] found.Store.App.scopes
  | Ok None -> Alcotest.fail "the saved app did not come back"
  | Error message -> Alcotest.failf "reading back failed: %s" message);
  check Alcotest.int "readable only by this user" 0o600
    (Unix.stat (Store.app_path ~identity_dir ~provider ~account:Keeper_oauth_account.default)).Unix.st_perm

let test_an_unreadable_app_is_not_no_app () =
  (* Reading a damaged file as "no app" would invite the operator to type a
     new one over credentials that may still be good. *)
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  let path = Store.app_path ~identity_dir ~provider ~account:Keeper_oauth_account.default in
  Unix.mkdir (Filename.dirname path) 0o700;
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc {|{"client_id":"  "}|});
  match Store.load_app ~identity_dir ~provider ~account:Keeper_oauth_account.default with
  | Error _ -> ()
  | Ok None -> Alcotest.fail "a damaged app file read as no app"
  | Ok (Some found) -> Alcotest.failf "read a blank id as an app: %S" found.Store.App.client_id

let account_or_fail name =
  match Keeper_oauth_account.of_string name with
  | Ok account -> account
  | Error problem -> Alcotest.failf "%s is not an account name: %s" name problem

let registered ?secret ?secret_expires_at client_id =
  { Store.Registered.client_id; client_secret = secret; secret_expires_at }

let test_a_binding_comes_back_as_written () =
  let dir = temp_dir () in
  List.iter
    (fun binding ->
      let path = Filename.concat (Filename.concat dir "keeper") "atlassian.json" in
      (match Store.save_binding ~path binding with
       | Ok () -> ()
       | Error message -> Alcotest.failf "saving failed: %s" message);
      check Alcotest.bool "the same binding comes back" true
        (Store.load_binding ~path = Ok (Some binding)))
    [ Store.Bound_to_app { client_id = "operators-app"; app_account = Keeper_oauth_account.default }
    ; Store.Bound_to_app { client_id = "work-app"; app_account = account_or_fail "work" }
    ; Store.Bound_to_registered
        (registered ~secret:"s3cret" ~secret_expires_at:1.7e9 "per-login")
    ; Store.Bound_to_registered (registered "public-per-login")
    ]

let test_binding_issuer_roundtrip_and_fail_closed_redemption () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  let path = Filename.concat identity_dir "binding-issuer.json" in
  let binding =
    Store.Bound_to_registered (registered ~secret:"s3cret" "issuer-bound-client")
  in
  (match Store.save_binding ~path ~issuer:"https://auth.example.com" binding with
   | Ok () -> ()
   | Error message -> Alcotest.failf "saving issuer-bound binding failed: %s" message);
  check Alcotest.bool "load_binding remains backwards-compatible" true
    (Store.load_binding ~path = Ok (Some binding));
  let record =
    match Store.load_binding_record ~path with
    | Ok (Some r) -> r
    | Ok None -> Alcotest.fail "missing saved binding record"
    | Error message -> Alcotest.failf "load_binding_record failed: %s" message
  in
  check (Alcotest.option str) "saved issuer round-trips"
    (Some "https://auth.example.com") record.Store.issuer;
  (match
     Store.redeeming_client_for_issuer ~identity_dir ~provider ~stored:record
       ~expected_issuer:"https://auth.example.com/" ~now:100.
   with
   | Ok (cid, secret) ->
     check str "matching issuer (trailing slash normalized) redeems" "issuer-bound-client" cid;
     check (Alcotest.option str) "secret preserved" (Some "s3cret") secret
   | Error err -> Alcotest.fail (Store.redeem_error_to_string err));
  (match
     Store.redeeming_client_for_issuer ~identity_dir ~provider ~stored:record
       ~expected_issuer:"https://attacker.example.com" ~now:100.
   with
   | Error (Store.Issuer_changed { bound; current }) ->
     check str "reports bound issuer" "https://auth.example.com" bound;
     check str "reports current issuer" "https://attacker.example.com" current
   | Error other -> Alcotest.failf "wrong error: %s" (Store.redeem_error_to_string other)
   | Ok _ -> Alcotest.fail "redeemed client credentials against a different issuer");
  (* Entra {tenantid} template binding MUST NOT expand to an arbitrary single-tenant issuer on refresh. *)
  (match
     Store.redeeming_client_for_issuer ~identity_dir ~provider
       ~stored:{ Store.binding; issuer = Some "https://login.microsoftonline.com/{tenantid}/v2.0" }
       ~expected_issuer:"https://login.microsoftonline.com/11111111-2222-3333-4444-555555555555/v2.0"
       ~now:100.
   with
   | Error (Store.Issuer_changed _) -> ()
   | Error other -> Alcotest.failf "wrong error: %s" (Store.redeem_error_to_string other)
   | Ok _ -> Alcotest.fail "Entra template binding expanded to a single tenant on refresh");
  (* Legacy bindings without an issuer field keep working cleanly. *)
  (match
     Store.redeeming_client_for_issuer ~identity_dir ~provider
       ~stored:{ Store.binding; issuer = None }
       ~expected_issuer:"https://auth.example.com" ~now:100.
   with
   | Ok (cid, _) -> check str "legacy binding without issuer still redeems" "issuer-bound-client" cid
   | Error err -> Alcotest.fail (Store.redeem_error_to_string err))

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

let test_a_binding_that_says_something_else_is_refused () =
  (* Each of these, read leniently, would become a different client: a
     public one where a secret was meant, or a kind nobody wrote. *)
  let dir = temp_dir () in
  List.iter
    (fun contents ->
      let path = Filename.concat dir "binding.json" in
      Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc contents);
      check Alcotest.bool (contents ^ " is refused") true
        (match Store.load_binding ~path with Error _ -> true | Ok _ -> false))
    [ {|{"kind":"shared","client_id":"x"}|}
    ; {|{"kind":"client_id_metadata_document","client_id":"https://masc.example.org/client.json","client_secret":"s"}|}
    ; {|{"kind":"registered","client_id":"x","client_secret":null}|}
    ; {|{"kind":"registered","client_id":"x","clientSecret":"s"}|}
    ; {|{"kind":"registered","client_id":"  "}|}
    ; {|{"kind":"operator_app","client_id":"x","app_account":"Work"}|}
    ; {|{"kind":"operator_app","client_id":"x","app_account":7}|}
    ; {|{"kind":"operator_app","client_id":"x","app_account":"default"}|}
    ; {|{"kind":"registered","client_id":"x","issuer":7}|}
    ; {|{"kind":"registered","client_id":"x","issuer":"  "}|}
    ]

(* The record of the default account's app has no app_account. *)
let test_the_default_apps_record_names_no_account () =
  let path = Filename.concat (temp_dir ()) "binding.json" in
  Out_channel.with_open_bin path (fun oc ->
    Out_channel.output_string oc {|{"kind":"operator_app","client_id":"old"}|});
  check Alcotest.bool "an old record is the default app's" true
    (Store.load_binding ~path
     = Ok (Some (Store.Bound_to_app
                   { client_id = "old"; app_account = Keeper_oauth_account.default })));
  ignore
    (Store.save_binding ~path
       (Store.Bound_to_app { client_id = "old"; app_account = Keeper_oauth_account.default }));
  check str "written the same way" {|{"kind":"operator_app","client_id":"old"}|}
    (In_channel.with_open_bin path In_channel.input_all)

(* A Google app made in personal mode signs in only the account that made it,
   so a second Google account files an app of its own. One without its own
   logs in with the default account's. *)
let test_a_login_starts_with_its_accounts_own_app () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  let work = account_or_fail "work" in
  let picked account =
    match Store.app_for_login ~identity_dir ~provider ~account with
    | Ok (Some filed) ->
      Some (Keeper_oauth_account.to_string filed.Store.account,
            filed.Store.app.Store.App.client_id)
    | Ok None -> None
    | Error problem -> Alcotest.failf "picking an app failed: %s" problem
  in
  check Alcotest.(option (pair string string)) "no app anywhere registers instead" None
    (picked work);
  ignore (Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default
            (operator_app "default-app"));
  check Alcotest.(option (pair string string)) "without its own, the default app" (Some ("default", "default-app"))
    (picked work);
  ignore (Store.save_app ~identity_dir ~provider ~account:work (operator_app "work-app"));
  check Alcotest.(option (pair string string)) "its own once filed" (Some ("work", "work-app"))
    (picked work);
  check Alcotest.(option (pair string string)) "the default account keeps its own" (Some ("default", "default-app"))
    (picked Keeper_oauth_account.default);
  check str "filed beside, not over, the default app"
    (Filename.concat (Filename.concat (Filename.concat identity_dir "apps") "work") "atlassian.json")
    (Store.app_path ~identity_dir ~provider ~account:work);
  check Alcotest.(result (list string) string) "both accounts are listed, default first"
    (Ok [ "default"; "work" ])
    (Result.map (List.map Keeper_oauth_account.to_string) (Store.app_accounts ~identity_dir ~provider));
  (* An apps directory that cannot be listed is not "no other apps". A file
     in its place fails the listing even for root, where a denied mode does
     not. *)
  let apps_dir = Filename.concat identity_dir "apps" in
  Sys.rename apps_dir (apps_dir ^ ".aside");
  Out_channel.with_open_bin apps_dir (fun oc -> Out_channel.output_string oc "");
  let unlisted = Store.app_accounts ~identity_dir ~provider in
  Sys.remove apps_dir;
  Sys.rename (apps_dir ^ ".aside") apps_dir;
  check Alcotest.(result (list string) string) "an unlistable apps directory is an error, not a shorter list"
    (Error "not a directory")
    (Result.map (List.map Keeper_oauth_account.to_string) unlisted);
  check Alcotest.bool "a login on the work app records the work account" true
    (match Store.app_for_login ~identity_dir ~provider ~account:work with
     | Ok (Some filed) ->
       Store.binding_of_login_client (Store.Operator_app filed)
       = Store.Bound_to_app { client_id = "work-app"; app_account = work }
     | Ok None | Error _ -> false)

(* Falling through to the default app would bind the login to an app the
   operator did not file for this account, and say nothing. *)
let test_an_unreadable_account_app_stops_the_login () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  let work = account_or_fail "work" in
  ignore (Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default
            (operator_app "default-app"));
  let path = Store.app_path ~identity_dir ~provider ~account:work in
  Unix.mkdir (Filename.dirname path) 0o700;
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc {|{"client_id":"  "}|});
  check Alcotest.bool "the damaged file is the answer" true
    (match Store.app_for_login ~identity_dir ~provider ~account:work with
     | Error _ -> true
     | Ok _ -> false);
  (* A path that cannot be reached is not a path with nothing at it. *)
  let home = account_or_fail "home" in
  let home_dir = Filename.dirname (Store.app_path ~identity_dir ~provider ~account:home) in
  Out_channel.with_open_bin home_dir (fun oc -> Out_channel.output_string oc "not a directory");
  check Alcotest.bool "an account directory that is a file is not no app" true
    (match Store.app_for_login ~identity_dir ~provider ~account:home with
     | Error _ -> true
     | Ok _ -> false)

(* Renewal follows the app the login recorded, never the one a new login
   would pick: filing a work app does not strand a work login made with the
   default app, and replacing the default app does not touch a login made
   with the work app. *)
let test_renewal_uses_the_app_the_login_recorded () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  let work = account_or_fail "work" in
  let redeem binding = Store.redeeming_client ~identity_dir ~provider ~binding ~now:0. in
  let on_default_app = Store.Bound_to_app { client_id = "default-app"; app_account = Keeper_oauth_account.default } in
  let on_work_app = Store.Bound_to_app { client_id = "work-app"; app_account = work } in
  ignore (Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default
            (operator_app ~secret:"d" "default-app"));
  ignore (Store.save_app ~identity_dir ~provider ~account:work (operator_app ~secret:"w" "work-app"));
  check Alcotest.bool "a login on the default app keeps it after a work app is filed" true
    (redeem on_default_app = Ok ("default-app", Some "d"));
  check Alcotest.bool "a login on the work app uses the work app" true
    (redeem on_work_app = Ok ("work-app", Some "w"));
  ignore (Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default
            (operator_app "default-app-2"));
  check Alcotest.bool "replacing the default app leaves the work login alone" true
    (redeem on_work_app = Ok ("work-app", Some "w"));
  check Alcotest.bool "and refuses the login that used it" true
    (redeem on_default_app
     = Error (Store.App_replaced { bound = "default-app"; current = "default-app-2" }));
  Sys.remove (Store.app_path ~identity_dir ~provider ~account:work);
  check Alcotest.bool "a work app gone from file is named, not replaced by the default" true
    (redeem on_work_app = Error (Store.App_gone { client_id = "work-app" }))

(* A refresh token is bound to the client it was issued to. Renewal follows
   the login's own record, whatever the install's app is now. *)
let test_renewal_redeems_with_the_logins_own_client () =
  let identity_dir = temp_dir () in
  let provider = load_or_fail atlassian_toml in
  let redeem binding ~now = Store.redeeming_client ~identity_dir ~provider ~binding ~now in
  check Alcotest.bool "an app gone from file is named, not guessed" true
    (redeem (Store.Bound_to_app { client_id = "app-1"; app_account = Keeper_oauth_account.default }) ~now:0.
     = Error (Store.App_gone { client_id = "app-1" }));
  ignore (Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default (operator_app ~secret:"rotated" "app-1"));
  check Alcotest.bool "the app the login used, with its current secret" true
    (redeem (Store.Bound_to_app { client_id = "app-1"; app_account = Keeper_oauth_account.default }) ~now:0.
     = Ok ("app-1", Some "rotated"));
  ignore (Store.save_app ~identity_dir ~provider ~account:Keeper_oauth_account.default (operator_app "app-2"));
  check Alcotest.bool "a replaced app is refused by name" true
    (redeem (Store.Bound_to_app { client_id = "app-1"; app_account = Keeper_oauth_account.default }) ~now:0.
     = Error (Store.App_replaced { bound = "app-1"; current = "app-2" }));
  check Alcotest.bool "a registered login ignores the install's app" true
    (redeem (Store.Bound_to_registered (registered ~secret:"s" ~secret_expires_at:0. "per-login"))
       ~now:1.7e9
     = Ok ("per-login", Some "s"));
  check Alcotest.bool "a lapsed registration is named" true
    (redeem (Store.Bound_to_registered (registered ~secret:"s" ~secret_expires_at:100. "old"))
       ~now:101.
     = Error (Store.Registration_lapsed { client_id = "old" }));
  check Alcotest.bool "a secret with no stated deadline is left to the provider" true
    (redeem (Store.Bound_to_registered (registered ~secret:"s" "undated")) ~now:1.7e9
     = Ok ("undated", Some "s"));
  check Alcotest.bool "a public client never lapses" true
    (redeem (Store.Bound_to_registered (registered "public")) ~now:1.7e9
     = Ok ("public", None))

(* Where a provider sends the browser back to is a declared fact, measured
   per provider: absent is this server's callback, "loopback" is RFC 8252's
   127.0.0.1 form, "https" requires an https:// callback, and anything else is
   a declaration error, not a default. *)
let test_a_declaration_names_its_callback () =
  let with_callback value =
    Str.global_replace (Str.regexp_string "renew_before_sec = 600")
      ("renew_before_sec = 600\ncallback = " ^ value) atlassian_toml
  in
  check Alcotest.bool "absent is the server's own callback" true
    ((load_or_fail atlassian_toml).Keeper_oauth_provider.callback
     = Keeper_oauth_provider.Server_callback);
  check Alcotest.bool "loopback is the RFC 8252 form" true
    ((load_or_fail (with_callback {|"loopback"|})).Keeper_oauth_provider.callback
     = Keeper_oauth_provider.Loopback_callback);
  check Alcotest.bool "https requires an https callback" true
    ((load_or_fail (with_callback {|"https"|})).Keeper_oauth_provider.callback
     = Keeper_oauth_provider.Https_callback);
  expect_rejected ~why:"names a callback kind nobody defined" (with_callback {|"public"|});
  expect_rejected ~why:"gives the callback as a number" (with_callback "1")

(* The providers that name the loopback callback ship declaring it: the ten
   measured on 2026-11-02 to refuse a public callback and take the loopback
   one, and the ones whose authorize step goes to sign-in before it looks at
   the redirect, where Atlassian and Datadog refused the public callback after
   sign-in on 2026-11-03. One measured to take the public callback before
   sign-in does not. *)
let test_the_shipped_loopback_providers_declare_it () =
  let callback id =
    match Keeper_oauth_declarations.find id with
    | Some (Keeper_oauth_declarations.Declared provider) -> provider.Keeper_oauth_provider.callback
    | Some (Keeper_oauth_declarations.Unreadable { problem; _ }) ->
      Alcotest.failf "the shipped %s declaration does not read: %s" id problem
    | None -> Alcotest.failf "no shipped declaration %s" id
  in
  List.iter
    (fun id ->
      check Alcotest.bool (id ^ " names the loopback callback") true
        (callback id = Keeper_oauth_provider.Loopback_callback))
    [ "airtable"; "algolia"; "apify"; "atlassian"; "betterstack"; "braze"
    ; "canva"; "circleci"; "datadog"; "flagsmith"; "incidentio"
    ; "make"; "mintlify"; "mixpanel"; "monday"; "netlify"; "posthog"; "prisma"
    ; "prismic"; "ramp"; "rootly"; "rudderstack"; "shortcut"; "square"
    ; "storyblok"; "stripe"; "turso"; "upstash"; "vercel"; "webflow" ];
  check Alcotest.bool "calendly requires HTTPS" true
    (callback "calendly" = Keeper_oauth_provider.Https_callback);
  check Alcotest.bool "slack prefers HTTPS and accepts local MCP callbacks" true
    (callback "slack" = Keeper_oauth_provider.Https_or_loopback_callback);
  check Alcotest.bool "linear keeps the server's callback" true
    (callback "linear" = Keeper_oauth_provider.Server_callback);
  check Alcotest.bool "asana v2 uses the server's callback" true
    (callback "asana" = Keeper_oauth_provider.Server_callback)

let test_the_id_has_to_be_one_path_component () =
  (* [t] is private and the client store joins the id onto a directory
     without checking, so the check has to be here. *)
  let escaping =
    Str.global_replace
      (Str.regexp_string {|id = "atlassian"|})
      {|id = "../elsewhere"|} atlassian_toml
  in
  expect_rejected ~why:"names a path rather than a provider"
    ~file_name:"../elsewhere" escaping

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

let () =
  Alcotest.run "keeper_oauth_identity"
    [ ( "declaration",
        [ Alcotest.test_case "shipped GitHub file reads the gh CLI credential"
            `Quick test_shipped_github_reads_the_gh_cli_credential;
          Alcotest.test_case "a declaration may name the registered client"
            `Quick test_a_declaration_may_name_the_registered_client;
          Alcotest.test_case "absent credential source is the OAuth exchange"
            `Quick test_absent_credential_source_is_the_oauth_exchange;
          Alcotest.test_case "shipped Figma desktop file takes no credential"
            `Quick test_shipped_figma_desktop_takes_no_credential;
          Alcotest.test_case "no_credential admits loopback http"
            `Quick test_no_credential_admits_loopback_http;
          Alcotest.test_case "no_credential refuses http off this host"
            `Quick test_no_credential_refuses_http_off_this_host;
          Alcotest.test_case "no_credential admits https anywhere"
            `Quick test_no_credential_admits_https_anywhere;
          Alcotest.test_case "no_credential refuses an [oauth] table"
            `Quick test_no_credential_refuses_an_oauth_table;
          Alcotest.test_case "oauth_exchange still refuses loopback http"
            `Quick test_oauth_exchange_still_refuses_loopback_http;
          Alcotest.test_case "no_credential takes the default account only"
            `Quick test_no_credential_takes_the_default_account_only;
          Alcotest.test_case "operator_bearer reads over https"
            `Quick test_operator_bearer_reads_over_https;
          Alcotest.test_case "operator_bearer refuses plain http"
            `Quick test_operator_bearer_refuses_plain_http;
          Alcotest.test_case "operator_bearer refuses an [oauth] table"
            `Quick test_operator_bearer_refuses_an_oauth_table;
          Alcotest.test_case "unknown credential source is rejected"
            `Quick test_unknown_credential_source_is_rejected;
          Alcotest.test_case "github_cli source requires a host"
            `Quick test_github_cli_source_requires_a_host;
          Alcotest.test_case "github_cli source with a host is accepted"
            `Quick test_github_cli_source_with_a_host_is_accepted;
          Alcotest.test_case "keywords are read and a non-word is rejected"
            `Quick test_keywords_are_read_and_a_non_word_is_rejected;
          Alcotest.test_case "reads the shipped Atlassian file" `Quick
            test_reads_the_shipped_declaration;
          Alcotest.test_case "refuses a renamed file" `Quick
            test_rejects_a_renamed_file;
          Alcotest.test_case "refuses a plaintext endpoint" `Quick
            test_rejects_a_plaintext_endpoint;
          Alcotest.test_case "refuses a missing field" `Quick
            test_rejects_a_missing_field;
          Alcotest.test_case "client_setup is read and a stray key is refused"
            `Quick test_client_setup_is_read_and_a_stray_key_is_refused;
        ] );
      ( "authorize",
        [ Alcotest.test_case "the challenge proves the verifier" `Quick
            test_authorize_url_proves_the_verifier;
          Alcotest.test_case "a server naming no scopes is asked for none"
            `Quick test_a_server_that_names_no_scopes_is_asked_for_none;
          Alcotest.test_case "recorded scopes replace the published ones"
            `Quick test_recorded_scopes_replace_the_published_ones;
          Alcotest.test_case "two exchanges share nothing" `Quick
            test_two_exchanges_do_not_share_a_verifier;
          Alcotest.test_case "existing query parameters preserve separator"
            `Quick test_authorize_url_with_existing_query_uses_ampersand;
          Alcotest.test_case "merges query params, deduplicates resource, preserves fragment"
            `Quick test_authorize_url_merges_query_dedups_resource_and_preserves_fragment;
          Alcotest.test_case "Google logins ask which account" `Quick
            test_google_logins_ask_which_account;
        ] );
      ( "exchange",
        [ Alcotest.test_case "redeems the verifier and dates the expiry" `Quick
            test_completion_sends_the_verifier_and_dates_the_expiry;
          Alcotest.test_case "refuses a foreign state before sending" `Quick
            test_a_foreign_state_is_refused_before_anything_is_sent;
          Alcotest.test_case "carries a missing refresh token" `Quick
            test_a_missing_refresh_token_is_carried_not_refused;
          Alcotest.test_case "carries an answer stating no expiry" `Quick
            test_an_answer_stating_no_expiry_is_carried;
          Alcotest.test_case "keeps the provider's reason" `Quick
            test_a_refusal_keeps_the_providers_reason;
          Alcotest.test_case "a refusal inside a 200 is still a refusal" `Quick
            test_a_refusal_inside_a_200_is_still_a_refusal;
          Alcotest.test_case "an empty error member is not a refusal" `Quick
            test_an_empty_error_member_is_not_a_refusal;
          Alcotest.test_case "does not invent an expiry" `Quick
            test_an_answer_without_expiry_is_not_guessed;
          Alcotest.test_case "refresh asks for a refresh grant" `Quick
            test_refresh_asks_for_a_refresh_grant;
          Alcotest.test_case "the renewal window opens before expiry" `Quick
            test_renewal_window_opens_before_expiry;
          Alcotest.test_case "client_secret_basic registration, Basic header, and auto-negotiation"
            `Quick test_client_secret_basic_registration_and_token_auth;
          Alcotest.test_case "token error parsing, HTML/control sanitization, and guidance"
            `Quick test_token_error_parsing_sanitization_and_guidance;
          Alcotest.test_case "RFC 9207 callback iss verification and allow_missing_iss"
            `Quick test_rfc9207_callback_iss_verification;
        ] );
      ( "discovery",
        [ Alcotest.test_case "reads both hops from the recorded answers" `Quick
            test_discovery_reads_both_hops;
          Alcotest.test_case "refuses a plaintext MCP server" `Quick
            test_discovery_refuses_a_plaintext_server;
          Alcotest.test_case "names a server that publishes nothing" `Quick
            test_discovery_names_a_server_that_publishes_nothing;
          Alcotest.test_case "names a resource with no authorization server"
            `Quick test_discovery_names_a_resource_with_no_authorization_server;
          Alcotest.test_case "a terminating slash in the issuer is removed"
            `Quick test_a_terminating_slash_in_the_issuer_is_removed;
          Alcotest.test_case "the server says where its metadata is" `Quick
            test_the_server_says_where_its_metadata_is;
          Alcotest.test_case "no header falls back to the computed URL" `Quick
            test_no_header_falls_back_to_the_computed_url;
          Alcotest.test_case "a plaintext location is not followed" `Quick
            test_a_plaintext_location_is_not_followed;
          Alcotest.test_case "a header without the parameter is not a location"
            `Quick test_a_header_without_the_parameter_is_not_a_location;
          Alcotest.test_case "a token value is read as a token" `Quick
            test_a_token_value_is_read_as_a_token;
          Alcotest.test_case "an unquoted URL is not a token" `Quick
            test_an_unquoted_url_is_not_a_token;
          Alcotest.test_case "a quoted-pair in the location is unescaped" `Quick
            test_a_quoted_pair_in_the_location_is_unescaped;
          Alcotest.test_case "the same letters inside another value are not the location"
            `Quick test_the_same_letters_inside_another_value_are_not_the_location;
          Alcotest.test_case "a decoy before the parameter does not shadow it"
            `Quick test_a_decoy_before_the_parameter_does_not_shadow_it;
          Alcotest.test_case "a location under another scheme is not read" `Quick
            test_a_location_under_another_scheme_is_not_read;
          Alcotest.test_case "the Bearer challenge may come second" `Quick
            test_the_bearer_challenge_may_come_second;
          Alcotest.test_case "scheme and parameter name carry no case" `Quick
            test_scheme_and_parameter_name_carry_no_case;
          Alcotest.test_case "a later header may carry the location" `Quick
            test_a_later_header_may_carry_the_location;
          Alcotest.test_case "a malformed header names nothing" `Quick
            test_a_malformed_header_names_nothing;
          Alcotest.test_case "falls back to root when path-scoped endpoint is 404"
            `Quick test_discovery_falls_back_to_root_when_path_scoped_404;
          Alcotest.test_case "falls back to OIDC path-insert and OIDC 1.0 path-append metadata"
            `Quick test_discovery_oidc_path_insert_and_append_fallback;
          Alcotest.test_case "validates RFC 8414 issuer with direct-path origin and Entra rules"
            `Quick test_discovery_validates_issuer_and_special_rules;
          Alcotest.test_case "preserves non-404 fallback errors and reads ASM scopes/auth/iss"
            `Quick test_discovery_preserves_non_404_fallback_error_and_asm_scopes;
          Alcotest.test_case "origin connect failure short-circuits before same-origin get"
            `Quick test_origin_unreachable_short_circuits_before_same_origin_get;
          Alcotest.test_case "ask failure classifier separates origin and exchange errors"
            `Quick test_ask_outcome_of_failure_separates_origin_from_exchange;
        ] );
      ( "www-authenticate grammar",
        [ Alcotest.test_case "the RFC 9728 example is one Bearer challenge" `Quick
            test_the_rfc_9728_example_is_one_bearer_challenge;
          Alcotest.test_case "a malformed header names no location" `Quick
            test_a_malformed_header_names_no_location;
          Alcotest.test_case "the RFC 9110 example is two challenges" `Quick
            test_the_rfc_9110_example_is_two_challenges;
          Alcotest.test_case "a token68 fills its challenge" `Quick
            test_a_token68_fills_its_challenge;
          Alcotest.test_case "empty elements and whitespace are passed over" `Quick
            test_empty_elements_and_whitespace_are_passed_over;
          Alcotest.test_case "where the grammar stops is named" `Quick
            test_where_the_grammar_stops_is_named;
        ] );
      ( "registration",
        [ Alcotest.test_case "Figma registers and redeems with a per-login secret" `Quick
            test_figma_confidential_registration;
          Alcotest.test_case "asks as a public client" `Quick
            test_registration_asks_as_a_public_client;
          Alcotest.test_case "keeps a secret when the provider issues one" `Quick
            test_registration_keeps_an_issued_secret;
          Alcotest.test_case "keeps the server's reason" `Quick
            test_registration_keeps_the_servers_reason;
          Alcotest.test_case "classifies refusals and sanitizes response bodies" `Quick
            test_registration_classifies_refusals_and_sanitizes_body;
        ] );
      ( "login",
        [ Alcotest.test_case "client identification follows discovery and saved apps" `Quick
            test_client_identification_order;
          Alcotest.test_case "CIMD login and renewal use the original public URL" `Quick
            test_cimd_grant_keeps_its_original_client;
          Alcotest.test_case "CIMD rejection store and session Cimd_rejected classification" `Quick
            test_cimd_rejection_store_and_session_classification;
          Alcotest.test_case "uses the operator's app rather than registering"
            `Quick test_start_uses_a_configured_client_rather_than_registering;
          Alcotest.test_case "registers when no app is on file" `Quick
            test_start_registers_when_nobody_configured_one;
          Alcotest.test_case "refuses a server without PKCE" `Quick
            test_start_refuses_a_server_without_pkce;
          Alcotest.test_case "says when there is no way to get a client" `Quick
            test_start_says_when_there_is_no_way_to_get_a_client;
          Alcotest.test_case "guides operator when registration fails" `Quick
            test_start_guides_operator_when_registration_fails;
          Alcotest.test_case "no secret back means a public client" `Quick
            test_a_registration_with_no_secret_is_a_public_client;
          Alcotest.test_case "a secret from registration is kept" `Quick
            test_a_secret_from_registration_is_kept;
          Alcotest.test_case "each login registers for the callback it names" `Quick
            test_each_login_registers_for_the_callback_it_names;
          Alcotest.test_case "a secret rides along on the redemption" `Quick
            test_a_secret_rides_along_on_the_redemption;
          Alcotest.test_case "no secret means no parameter" `Quick
            test_no_secret_means_no_parameter;
          Alcotest.test_case "the callback finishes the login it started" `Quick
            test_the_callback_finishes_the_login_it_started;
          Alcotest.test_case "two accounts wait side by side and finish as themselves" `Quick
            test_two_accounts_wait_side_by_side_and_finish_as_themselves;
          Alcotest.test_case "a token that never expires needs no warning" `Quick
            test_a_token_that_never_expires_needs_no_warning;
          Alcotest.test_case "an expiry with no way to renew is warned about"
            `Quick test_an_expiry_with_no_way_to_renew_is_warned_about;
          Alcotest.test_case "a callback nobody is waiting on says so" `Quick
            test_a_callback_nobody_is_waiting_on_says_so;
        ] );
      ( "which client redeems",
        [ Alcotest.test_case "no app until one is entered" `Quick
            test_no_app_until_one_is_entered;
          Alcotest.test_case "an app comes back and stays private" `Quick
            test_an_app_comes_back_and_stays_private;
          Alcotest.test_case "an unreadable app is not no app" `Quick
            test_an_unreadable_app_is_not_no_app;
          Alcotest.test_case "a binding comes back as written" `Quick
            test_a_binding_comes_back_as_written;
          Alcotest.test_case "issuer-bound bindings fail closed on issuer change" `Quick
            test_binding_issuer_roundtrip_and_fail_closed_redemption;
          Alcotest.test_case "a binding that says something else is refused" `Quick
            test_a_binding_that_says_something_else_is_refused;
          Alcotest.test_case "renewal redeems with the login's own client" `Quick
            test_renewal_redeems_with_the_logins_own_client;
          Alcotest.test_case "the default app's record names no account" `Quick
            test_the_default_apps_record_names_no_account;
          Alcotest.test_case "a login starts with its account's own app" `Quick
            test_a_login_starts_with_its_accounts_own_app;
          Alcotest.test_case "an unreadable account app stops the login" `Quick
            test_an_unreadable_account_app_stops_the_login;
          Alcotest.test_case "renewal uses the app the login recorded" `Quick
            test_renewal_uses_the_app_the_login_recorded;
          Alcotest.test_case "the id has to be one path component" `Quick
            test_the_id_has_to_be_one_path_component;
          Alcotest.test_case "a declaration names its callback" `Quick
            test_a_declaration_names_its_callback;
          Alcotest.test_case "the shipped loopback providers declare it" `Quick
            test_the_shipped_loopback_providers_declare_it;
        ] );
      ( "what the declaration says against what stores it",
        [ Alcotest.test_case "the shipped file entry is storable" `Quick
            test_the_shipped_file_entry_is_one_the_projection_accepts;
          Alcotest.test_case "the shipped env entries are storable" `Quick
            test_the_shipped_env_entries_are_ones_the_projection_accepts;
        ] );
      ( "pending",
        [ Alcotest.test_case "admitted exchange survives consent deadline" `Quick test_admitted_exchange_status_outlives_deadline;
          Alcotest.test_case "a state is redeemed once" `Quick
            test_a_state_is_redeemed_once;
          Alcotest.test_case "attempt changes reach the change observer" `Quick
            test_attempt_changes_reach_the_change_observer;
          Alcotest.test_case "an abandoned login expires" `Quick
            test_an_abandoned_login_expires;
          Alcotest.test_case "two logins do not collide" `Quick
            test_logins_do_not_collide;
          Alcotest.test_case "a start that never registers still refuses an earlier one" `Quick
            test_a_start_that_never_registers_still_refuses_an_earlier_one;
          Alcotest.test_case "a newer start supersedes an admitted publication" `Quick
            test_a_newer_start_supersedes_an_admitted_publication;
          Alcotest.test_case "a start for another scope does not refuse an earlier one" `Quick
            test_a_start_for_another_scope_does_not_refuse_an_earlier_one;
          Alcotest.test_case "a superseded publication writes nothing" `Quick
            test_a_superseded_publication_writes_nothing;
          Alcotest.test_case "a shared login does not cancel itself" `Quick
            test_a_shared_login_does_not_cancel_itself;
          Alcotest.test_case "a refused call goes again only as the same login" `Quick
            test_renewed_since_follows_a_renewal_and_not_a_new_login;
          Alcotest.test_case "incomplete publication preserves step progress" `Quick
            test_incomplete_publication_preserves_progress;
          Alcotest.test_case "publication exception preserves progress and unlocks" `Quick
            test_publication_exception_preserves_progress_and_unlocks;
          Alcotest.test_case "disconnect retires callback and slow-start authority" `Quick
            test_disconnect_retires_callback_and_slow_start_authority;
          Alcotest.test_case "retire_keeper retires all scopes, entries, and slow starts" `Quick
            test_retire_keeper_retires_all_scopes_entries_and_slow_starts;
          Alcotest.test_case "failed new catalog request retires the older result" `Quick
            test_failed_new_catalog_request_still_retires_older_result;
          Alcotest.test_case "failed renewal and detach invalidate borrowed results" `Quick
            test_failed_renewal_or_detach_invalidates_borrowed_results;
          Alcotest.test_case "an earlier start cannot retire a later one" `Quick
            test_an_earlier_start_cannot_retire_a_later_one;
          Alcotest.test_case "a restart during discovery keeps its consent" `Quick
            test_a_restart_during_discovery_keeps_the_restarts_consent;
        ] );
    ]
