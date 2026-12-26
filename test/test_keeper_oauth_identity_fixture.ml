let check = Alcotest.check

let str = Alcotest.string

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

let https url =
  match Https_address.of_string url with
  | Some address -> address
  | None -> Alcotest.failf "%s is not an https address" url

let expect_rejected ~why ?(file_name = "atlassian") contents =
  match Keeper_oauth_provider.load ~file_name ~contents with
  | Ok _ -> Alcotest.failf "accepted a declaration that %s" why
  | Error _ -> ()

let shipped_figma () =
  match Embedded_config.read "identity/figma.toml" with
  | Some contents -> contents
  | None ->
      Alcotest.fail "config/identity/figma.toml is not in the embedded config tree"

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

(* Where discovery looks for the metadata of https://mcp.example.com/mcp. *)
let computed_url = "https://mcp.example.com/.well-known/oauth-protected-resource/mcp"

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

let recording_post answer =
  let seen = ref None in
  let post ~url ~headers ~body =
    seen := Some (url, headers, body);
    answer
  in
  (post, seen)

let ok_answer =
  Ok
    ( 200,
      {|{"access_token":"at-1","refresh_token":"rt-1","expires_in":3600,"scope":"read:jira:agent-interface"}|}
    )

(* ── the whole login, both halves ───────────────────────────────────── *)

let stub_discover
      ?(supports_pkce = true)
      ?(registration = Keeper_oauth_discovery.Offered (https "https://auth.example.com/dcr"))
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

(* ── which client redeems a Keeper's tokens ─────────────────────────── *)

let temp_dir () =
  let path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-oauth-client-%d-%d" (Unix.getpid ())
         (Random.int 1_000_000))
  in
  Unix.mkdir path 0o700;
  path
