(** What an attached work service contributes to a Keeper's tool surface.

    The catalog is written to disk and read back, so these run against real
    files under a temp base path. Nothing here reaches a provider: the point
    is what happens between the written catalog and the tool list a turn is
    handed. *)

module Identity_tools = Masc.Keeper_identity_tools
module Provider = Keeper_oauth_provider
module Projection = Masc.Keeper_secret_projection

let detach_local ~account ~base_path ~keeper_name ~provider ~revoke =
  Identity_tools.detach_local ~account ~base_path ~keeper_name ~provider ~revoke
  |> Result.map_error (function
       | Identity_tools.Detach_refused reason -> reason
       | Identity_tools.Detach_unconfirmed reason -> "incomplete: " ^ reason)


(* The Keeper name here is deliberately not a word: an ordinary one
   eventually picks a live Keeper's. *)
let check = Alcotest.check
let str = Alcotest.string

let declaration =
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

let provider () =
  match Provider.load ~file_name:"atlassian" ~contents:declaration with
  | Ok provider -> provider
  | Error err ->
      Alcotest.failf "declaration rejected: %s" (Provider.error_to_string err)

let https url =
  match Https_address.of_string url with
  | Some address -> address
  | None -> Alcotest.failf "%s is not an https address" url

let temp_base () =
  let path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-identity-tools-%d-%d" (Unix.getpid ())
         (Random.int 1_000_000))
  in
  Unix.mkdir path 0o700;
  path

let tool ?read_only name =
  {
    Mcp_client.name; output = Mcp_output_contract.empty;
    read_only;
    description = "does " ^ name;
    input_schema =
      `Assoc
        [ ("type", `String "object");
          ("properties", `Assoc [ ("key", `Assoc [ ("type", `String "string") ]) ])
        ];
  }

(* The catalog is normally written by a refresh against a live provider.
   Writing it directly is what lets everything after that point be tested
   without one. *)
let write_catalog ~base_path ~keeper_name tools =
  let catalog_json =
    `Assoc
      [ ("provider_id", `String "atlassian");
        ("provider_label", `String "Atlassian");
        ("discovered_at", `Float 1786000000.0);
        ( "tools",
          `List
            (List.map
               (fun (t : Mcp_client.tool) ->
                 `Assoc
                   ([ ("name", `String t.Mcp_client.name);
                      ("description", `String t.Mcp_client.description);
                      ("input_schema", t.Mcp_client.input_schema)
                    ]
                    @
                    match t.Mcp_client.read_only with
                    | Some value -> [ ("read_only", `Bool value) ]
                    | None -> []))
               tools) )
      ]
  in
  let dir =
    Filename.concat
      (Filename.concat (Filename.concat base_path ".masc") "identity")
      (Filename.concat "catalogs" keeper_name)
  in
  let rec ensure path =
    if not (Sys.file_exists path) then (
      ensure (Filename.dirname path);
      try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())
  in
  ensure dir;
  Out_channel.with_open_bin (Filename.concat dir "atlassian.json") (fun oc ->
      Out_channel.output_string oc (Yojson.Safe.to_string catalog_json))

let names offering =
  List.map
    (fun (offered : Identity_tools.offered_tool) ->
      offered.Identity_tools.schema.name)
    offering.Identity_tools.offered

(* Executing an offered tool in a turn now goes through
   {!Keeper_identity_gate}, which needs a turn's config and meta. What the
   tests here pin is the layer under it — which credential is read and what
   the model is told — and [run_call] plus [tool_result_of_call] is that
   layer. *)
(* The hops a case does not pin are not allowed to be reached: a case that
   expected a precondition failure and got a request instead has found a
   defect, and says so instead of hitting a fixture that answers. *)
let never_post ~url:_ ~headers:_ ~body:_ =
  Alcotest.fail "the MCP server was reached when it should not have been"

let never_token_post ~url:_ ~headers:_ ~body:_ =
  Alcotest.fail "the token endpoint was reached when it should not have been"

let never_discover ~mcp_url:_ =
  Alcotest.fail "renewal reached the network when it should not have"

let never_endpoint_post _ =
  Alcotest.fail "a host-token call reached a Remote_ssh endpoint"

let transports_of_post send =
  let post : Mcp_client.post = { deadline_s = 60.; send = (fun ~deadline:_ -> send) } in
  { Identity_tools.mcp_post = post
  ; token_post = never_token_post
  ; discover = never_discover
  ; endpoint_post = never_endpoint_post
  }

let execute_offered ?(post = never_post) ~base_path
    (offered : Identity_tools.offered_tool) arguments =
  let retained = ref [] in
  Identity_tools.tool_result_of_call ~base_path ~retain_artifacts:(fun roots -> retained := roots)
    ~accepts_image_input:false ~inline_ceiling_bytes:Common.max_tool_result_wire_bytes
    (Identity_tools.run_call ~account:Keeper_oauth_account.default ~transports:(transports_of_post post) ~config:(Masc.Workspace.default_config base_path)
       ~keeper_name:"acme-daycare" ~provider:offered.Identity_tools.provider
       ~remote_name:offered.Identity_tools.remote_name ~arguments ())
  |> fun projection -> projection.Identity_tools.tool_result

(* ── the on/off switch ───────────────────────────────────────────────── *)

module Switch = Masc.Keeper_identity_switch

let switch_config base_path = Masc.Workspace.default_config base_path

let names_offered_for_turn ~base_path ~keeper_name =
  (Identity_tools.for_turn ~base_path ~keeper_name).Identity_tools.offered
  |> List.map (fun (offered : Identity_tools.offered_tool) ->
         offered.Identity_tools.schema.name)

(* A turn reads its catalogs again. What it offers is still the schema the
   turn before was given, so what was worked out from that one holds. *)
let test_turns_offer_one_schema_for_one_definition () =
  let base_path = temp_base () in
  let schema_offered keeper_name =
    match (Identity_tools.for_turn ~base_path ~keeper_name).Identity_tools.offered with
    | [ offered ] -> offered.Identity_tools.schema
    | offered -> Alcotest.failf "expected one tool, got %d" (List.length offered)
  in
  let listed = tool "getJiraIssue" in
  write_catalog ~base_path ~keeper_name:"acme-daycare" [ listed ];
  write_catalog ~base_path ~keeper_name:"other-fixture" [ listed ];
  let first = schema_offered "acme-daycare" in
  check Alcotest.bool "the next turn offers the same schema" true
    (first == schema_offered "acme-daycare");
  check Alcotest.bool "another Keeper of the service does too" true
    (first == schema_offered "other-fixture");
  write_catalog ~base_path ~keeper_name:"acme-daycare"
    [ { listed with Mcp_client.description = "reads one issue" } ];
  let changed = schema_offered "acme-daycare" in
  check str "a tool the service changed is offered as it is now" "reads one issue"
    changed.Agent_core.Types.description;
  check str "and the other Keeper keeps what its catalog says"
    listed.Mcp_client.description
    (schema_offered "other-fixture").Agent_core.Types.description
;;

let test_no_switch_file_means_everything_on () =
  let base_path = temp_base () in
  (match Switch.disabled_rows ~base_path with
  | Ok [] -> ()
  | Ok _ -> Alcotest.fail "switches appeared that nobody threw"
  | Error message -> Alcotest.failf "an absent store read as broken: %s" message);
  match
    Switch.is_disabled ~base_path ~keeper_name:"acme-daycare"
      ~provider_id:"atlassian"
  with
  | Ok false -> ()
  | Ok true -> Alcotest.fail "an absent store switched a service off"
  | Error message -> Alcotest.failf "an absent store read as broken: %s" message

let test_a_thrown_switch_takes_the_tools_out_of_the_turn () =
  let base_path = temp_base () in
  write_catalog ~base_path ~keeper_name:"acme-daycare" [ tool "getJiraIssue" ];
  check (Alcotest.list str) "on: the turn is handed the tool"
    [ "atlassian_getJiraIssue" ]
    (names_offered_for_turn ~base_path ~keeper_name:"acme-daycare");
  (match
     Switch.set (switch_config base_path) ~actor:"switch-test"
       ~keeper_name:"acme-daycare" ~provider_id:"atlassian" ~enabled:false
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not throw the switch: %s" message);
  let off = Identity_tools.for_turn ~base_path ~keeper_name:"acme-daycare" in
  check (Alcotest.list str) "off: the turn is handed nothing" []
    (List.map
       (fun (offered : Identity_tools.offered_tool) ->
         offered.Identity_tools.schema.name)
       off.Identity_tools.offered);
  check Alcotest.bool "and off is a choice, not a problem" true
    (not
       (List.exists
          (fun (id, _) -> String.equal id "atlassian")
          off.Identity_tools.unusable));
  (* Another keeper's turn is untouched: the switch is per keeper. *)
  write_catalog ~base_path ~keeper_name:"other-fixture" [ tool "getJiraIssue" ];
  check (Alcotest.list str) "another keeper keeps its tools"
    [ "atlassian_getJiraIssue" ]
    (names_offered_for_turn ~base_path ~keeper_name:"other-fixture");
  (match
     Switch.set (switch_config base_path) ~actor:"switch-test"
       ~keeper_name:"acme-daycare" ~provider_id:"atlassian" ~enabled:true
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not clear the switch: %s" message);
  check (Alcotest.list str) "back on: the tool returns"
    [ "atlassian_getJiraIssue" ]
    (names_offered_for_turn ~base_path ~keeper_name:"acme-daycare")

let test_setting_the_state_it_already_has_writes_nothing () =
  let base_path = temp_base () in
  (match
     Switch.set (switch_config base_path) ~actor:"switch-test"
       ~keeper_name:"acme-daycare" ~provider_id:"atlassian" ~enabled:true
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "an on/on no-op failed: %s" message);
  check Alcotest.bool "no store file appears for a no-op" false
    (Sys.file_exists (Switch.path ~base_path))

let test_concurrent_switches_keep_both_rows () =
  let base_path = temp_base () in
  let cfg = switch_config base_path in
  Eio_main.run (fun env ->
    Eio.Switch.run @@ fun sw ->
    Eio_context.with_test_env
      ~net:(Eio.Stdenv.net env)
      ~clock:(Eio.Stdenv.clock env)
      ~mono_clock:(Eio.Stdenv.mono_clock env)
      ~sw
      (fun () ->
         Eio.Fiber.both
           (fun () ->
              match
                Switch.set cfg ~actor:"fiber-a"
                  ~keeper_name:"acme-daycare" ~provider_id:"atlassian" ~enabled:false
              with
              | Ok () -> ()
              | Error e -> Alcotest.failf "fiber-a switch failed: %s" e)
           (fun () ->
              match
                Switch.set cfg ~actor:"fiber-b"
                  ~keeper_name:"acme-daycare" ~provider_id:"github" ~enabled:false
              with
              | Ok () -> ()
              | Error e -> Alcotest.failf "fiber-b switch failed: %s" e)));
  match Switch.disabled_providers_for_keeper ~base_path ~keeper_name:"acme-daycare" with
  | Error e -> Alcotest.failf "disabled_providers_for_keeper failed: %s" e
  | Ok ids ->
    check (Alcotest.list str) "both concurrent provider switches survive"
      [ "atlassian"; "github" ]
      (List.sort String.compare ids)

let test_an_unreadable_switch_store_offers_nothing () =
  (* Handing out tools an operator may have turned off is the one wrong
     answer. The turn gets nothing, loudly, until the store is repaired. *)
  let base_path = temp_base () in
  write_catalog ~base_path ~keeper_name:"acme-daycare" [ tool "getJiraIssue" ];
  let file = Switch.path ~base_path in
  let rec ensure path =
    if not (Sys.file_exists path) then (
      ensure (Filename.dirname path);
      try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())
  in
  ensure (Filename.dirname file);
  Out_channel.with_open_bin file (fun oc ->
      Out_channel.output_string oc "{ not a list");
  let off = Identity_tools.for_turn ~base_path ~keeper_name:"acme-daycare" in
  check (Alcotest.list str) "nothing is offered" []
    (List.map
       (fun (offered : Identity_tools.offered_tool) ->
         offered.Identity_tools.schema.name)
       off.Identity_tools.offered);
  check Alcotest.bool "and the reason is loud, not silent" true
    (List.exists
       (fun (id, _) -> String.equal id "atlassian")
       off.Identity_tools.unusable)

(* ── the catalog ─────────────────────────────────────────────────────── *)

let test_never_attached_is_not_an_error () =
  (* "no catalog" and "a catalog that will not read" are different things,
     and reading the first as the second would have an operator hunting a
     failure that never happened. *)
  let base_path = temp_base () in
  match
    Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"acme-daycare"
      ~provider_id:"atlassian"
  with
  | Ok None -> ()
  | Ok (Some _) -> Alcotest.fail "found a catalog nobody wrote"
  | Error message -> Alcotest.failf "an absent catalog read as broken: %s" message

let test_an_unreadable_catalog_is_not_no_tools () =
  let base_path = temp_base () in
  let dir =
    Filename.concat
      (Filename.concat (Filename.concat base_path ".masc") "identity")
      (Filename.concat "catalogs" "acme-daycare")
  in
  let rec ensure path =
    if not (Sys.file_exists path) then (
      ensure (Filename.dirname path);
      try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())
  in
  ensure dir;
  Out_channel.with_open_bin (Filename.concat dir "atlassian.json") (fun oc ->
      Out_channel.output_string oc "{ this is not json");
  match
    Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"acme-daycare"
      ~provider_id:"atlassian"
  with
  | Error _ -> ()
  | Ok None -> Alcotest.fail "a broken catalog read as never attached"
  | Ok (Some _) -> Alcotest.fail "read a broken catalog as a catalog"

(* Measured against the live Atlassian server on 2026-08-26: the access
   token came back 3,446 characters long and the refresh token 2,792. Both
   go through the secret projection, and every earlier check here used a
   short placeholder -- which would have passed while a real one was
   refused. *)
let live_access_token_chars = 3_446
let live_refresh_token_chars = 2_792

let test_a_real_sized_token_is_storable () =
  let base_path = temp_base () in
  let provider = provider () in
  (match
     Projection.set_env_entry ~base_path ~keeper_name:"attaching-fixture"
       ~scope:Projection.Keeper_secret
       ~name:provider.Provider.access_token_env
       ~value:(String.make live_access_token_chars 'x')
   with
  | Ok () -> ()
  | Error message ->
      Alcotest.failf "a real-sized access token is not storable: %s" message);
  match
    Projection.set_file_entry ~base_path ~keeper_name:"attaching-fixture"
      ~scope:Projection.Keeper_secret
      ~container_path:provider.Provider.refresh_token_file
      ~value:(String.make live_refresh_token_chars 'y')
  with
  | Ok () -> ()
  | Error message ->
      Alcotest.failf "a real-sized refresh token is not storable: %s" message

let test_a_real_sized_token_survives_the_projection () =
  (* Stored is not the same as handed to a runtime. The token reaches a tool
     call through the projected environment, and that is the array a child
     process is given. *)
  let base_path = temp_base () in
  let provider = provider () in
  let token = String.make live_access_token_chars 'x' in
  (match
     Projection.set_env_entry ~base_path ~keeper_name:"attaching-fixture"
       ~scope:Projection.Keeper_secret
       ~name:provider.Provider.access_token_env ~value:token
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not store: %s" message);
  match
    Projection.local_env_for_keeper ~host_env:[||] ~base_path
      ~keeper_name:"attaching-fixture" ()
  with
  | Error message -> Alcotest.failf "projection failed: %s" message
  | Ok None -> Alcotest.fail "no projection for this keeper"
  | Ok (Some entries) ->
      let prefix = provider.Provider.access_token_env ^ "=" in
      let found =
        Array.to_list entries
        |> List.find_map (fun entry ->
               if String.starts_with ~prefix entry then
                 Some
                   (String.sub entry (String.length prefix)
                      (String.length entry - String.length prefix))
               else None)
      in
      check (Alcotest.option Alcotest.int) "the whole token comes through"
        (Some live_access_token_chars)
        (Option.map String.length found)

let test_ambiguous_saved_catalog () =
  let base_path = temp_base () in
  write_catalog ~base_path ~keeper_name:"acme-daycare"
    [tool ~read_only:true "same"; tool ~read_only:false "same"];
  check Alcotest.bool "ambiguous account catalog rejected" true
    (Result.is_error (Identity_tools.load ~account:Keeper_oauth_account.default
       ~base_path ~keeper_name:"acme-daycare" ~provider_id:"atlassian"))

let test_a_written_catalog_comes_back () =
  let base_path = temp_base () in
  write_catalog ~base_path ~keeper_name:"acme-daycare"
    [ tool "getJiraIssue"; tool "searchIssues" ];
  match
    Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"acme-daycare"
      ~provider_id:"atlassian"
  with
  | Ok (Some catalog) ->
      check str "label" "Atlassian" catalog.Identity_tools.provider_label;
      check (Alcotest.list str) "tool names"
        [ "getJiraIssue"; "searchIssues" ]
        (List.map
           (fun (t : Mcp_client.tool) -> t.Mcp_client.name)
           catalog.Identity_tools.tools)
  | Ok None -> Alcotest.fail "the written catalog did not come back"
  | Error message -> Alcotest.failf "reading back failed: %s" message

(* ── the tool surface ────────────────────────────────────────────────── *)

let test_names_are_namespaced_by_provider () =
  (* A provider is free to call something [search], and so is masc. Without
     the prefix the model is handed two tools with one name and no way to
     mean either. *)
  let base_path = temp_base () in
  write_catalog ~base_path ~keeper_name:"acme-daycare" [ tool "search" ];
  match
    Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"acme-daycare"
      ~provider_id:"atlassian"
  with
  | Ok (Some catalog) ->
      let offering =
        Identity_tools.agent_tools ~account:Keeper_oauth_account.default ~provider:(provider ()) catalog
      in
      check (Alcotest.list str) "prefixed" [ "atlassian_search" ]
        (names offering)
  | Ok None | Error _ -> Alcotest.fail "the catalog did not come back"

let test_a_schema_that_cannot_be_projected_is_reported () =
  (* Excluded, but named. A shorter tool list with no reason for it is how
     an operator ends up reading code to find out what happened. *)
  let base_path = temp_base () in
  let bad =
    { Mcp_client.name = "weird"; output = Mcp_output_contract.empty; description = ""; read_only = None;
      input_schema = `String "not a schema" }
  in
  write_catalog ~base_path ~keeper_name:"acme-daycare" [ tool "fine"; bad ];
  match
    Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"acme-daycare"
      ~provider_id:"atlassian"
  with
  | Ok (Some catalog) ->
      let offering =
        Identity_tools.agent_tools ~account:Keeper_oauth_account.default ~provider:(provider ()) catalog
      in
      check (Alcotest.list str) "the usable one is offered"
        [ "atlassian_fine" ] (names offering);
      check Alcotest.int "and the other is named" 1
        (List.length offering.Identity_tools.unusable)
  | Ok None | Error _ -> Alcotest.fail "the catalog did not come back"

let test_a_keeper_with_no_token_gets_a_refusal_not_a_crash () =
  (* The tools are on the surface because the catalog says so; the token is
     read when one is called. A Keeper whose credential was deleted has to
     get an answer, not an exception. *)
  let base_path = temp_base () in
  write_catalog ~base_path ~keeper_name:"acme-daycare" [ tool ~read_only:true "getJiraIssue" ];
  match
    Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"acme-daycare"
      ~provider_id:"atlassian"
  with
  | Ok (Some catalog) -> (
      let offering =
        Identity_tools.agent_tools ~account:Keeper_oauth_account.default ~provider:(provider ()) catalog
      in
      match offering.Identity_tools.offered with
      | [ offered ] -> (
          match execute_offered ~base_path offered (`Assoc []) with
          | Error err ->
              check Alcotest.bool "and the model is not told to retry" false
                err.Agent_core.Types.recoverable
          | Ok _ -> Alcotest.fail "called a provider with no credential")
      | _ -> Alcotest.fail "expected exactly one tool")
  | Ok None | Error _ -> Alcotest.fail "the catalog did not come back"

(* A transport that records what it was asked and answers whatever the test
   set. Nothing here reaches a network. *)
let echo_request_id request answer =
  match Yojson.Safe.from_string request, Yojson.Safe.from_string answer with
  | `Assoc request_fields, `Assoc answer_fields ->
    (match List.assoc_opt "id" request_fields with
     | Some id -> Yojson.Safe.to_string (`Assoc (("id", id) :: List.remove_assoc "id" answer_fields))
     | None -> answer)
  | _, _ -> answer

let recording_transport () =
  let sent = ref [] in
  let post ~url ~headers ~body =
    sent := (url, headers, body) :: !sent;
    let answer =
      if Str.string_match (Str.regexp ".*server/discover") body 0 then
        {|{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"Method not found"}}|}
      else if Str.string_match (Str.regexp ".*notifications/initialized") body 0 then "{}"
      else if String.length body > 0 && Str.string_match (Str.regexp ".*initialize") body 0
      then
        Printf.sprintf
          {|{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":%S,"capabilities":{}}}|}
          Mcp_transport_protocol.default_protocol_version
      else
        {|{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"PK-1"}]}}|}
    in
    Ok
      {
        Masc_http_client.status = 200;
        headers = [ ("content-type", "application/json") ];
        body = echo_request_id body answer;
      }
  in
  (post, sent)

let bearer sent =
  List.rev !sent
  |> List.find_map (fun (_, headers, _) -> List.assoc_opt "Authorization" headers)

let single_offered ~base_path =
  match
    Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"acme-daycare"
      ~provider_id:"atlassian"
  with
  | Ok (Some catalog) -> (
      let offering = Identity_tools.agent_tools ~account:Keeper_oauth_account.default ~provider:(provider ()) catalog in
      match offering.Identity_tools.offered with
      | [ offered ] -> offered
      | _ -> Alcotest.fail "expected exactly one tool")
  | Ok None | Error _ -> Alcotest.fail "the catalog did not come back"

(* ── where the bearer comes from ─────────────────────────────────────── *)

module Github = Masc.Keeper_github_identity

let github_declaration =
  {|
id = "github"
label = "GitHub"
mcp_url = "https://api.githubcopilot.com/mcp/"
credential_source = "github_cli"
credential_source_host = "github.com"
access_token_env = "GITHUB_ACCESS_TOKEN"
expires_at_env = "GITHUB_ACCESS_TOKEN_EXPIRES_AT"
refresh_token_file = "/home/keeper/.github/refresh_token"
renew_before_sec = 600
|}

let github_provider () =
  match Provider.load ~file_name:"github" ~contents:github_declaration with
  | Ok provider -> provider
  | Error err ->
      Alcotest.failf "declaration rejected: %s" (Provider.error_to_string err)

(* Writes the credential the way the Keeper Identity panel does -- through
   [ensure_config_dir], which resolves the directory from a workspace config
   -- and leaves the reader to resolve it from a base path. If those two ever
   name different directories the token is written where nothing looks. *)
let rec mkdir_p path =
  if Sys.file_exists path
  then ()
  else (
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o700)

let write_gh_hosts ~base_path ~keeper_name contents =
  let config = Masc.Workspace.default_config base_path in
  mkdir_p (Masc.Workspace.keepers_runtime_dir config);
  let config_dir =
    match Github.ensure_config_dir ~config ~keeper_name with
    | Error message -> Alcotest.failf "gh config dir: %s" message
    | Ok path -> path
  in
  let hosts = Filename.concat config_dir "hosts.yml" in
  let channel = open_out_bin hosts in
  Fun.protect
    ~finally:(fun () -> close_out_noerr channel)
    (fun () -> output_string channel contents);
  Unix.chmod hosts 0o600

let write_gh_identity ~base_path ~keeper_name token =
  write_gh_hosts ~base_path ~keeper_name
    (Printf.sprintf "github.com:\n  oauth_token: %s\n" token)

(* GitHub publishes no registration endpoint, so nothing ever writes
   GITHUB_ACCESS_TOKEN into the projection. The declaration says the bearer is
   the one gh already holds, and this is that claim as a sent request rather
   than as a field being set somewhere. *)
let test_github_cli_credential_is_what_gets_sent () =
  let base_path = temp_base () in
  let keeper_name = "acme-daycare" in
  write_gh_identity ~base_path ~keeper_name "gho_from_device_login";
  let post, sent = recording_transport () in
  match
    Identity_tools.run_call ~account:Keeper_oauth_account.default ~transports:(transports_of_post post) ~config:(Masc.Workspace.default_config base_path) ~keeper_name
      ~provider:(github_provider ()) ~remote_name:"list_issues"
      ~arguments:(`Assoc []) ()
  with
  | Error _ -> Alcotest.fail "a logged-in gh identity did not authorize the call"
  | Ok _ ->
      check (Alcotest.option str) "the gh token is the bearer"
        (Some "Bearer gho_from_device_login") (bearer sent)

(* The next login has to be the one that gets spent. masc keeps no copy, so
   this is the property that copy would have broken. *)
let test_github_cli_credential_follows_a_relogin () =
  let base_path = temp_base () in
  let keeper_name = "acme-daycare" in
  write_gh_identity ~base_path ~keeper_name "gho_first";
  let post, sent = recording_transport () in
  (match
     Identity_tools.run_call ~account:Keeper_oauth_account.default ~transports:(transports_of_post post) ~config:(Masc.Workspace.default_config base_path) ~keeper_name
       ~provider:(github_provider ()) ~remote_name:"list_issues"
       ~arguments:(`Assoc []) ()
   with
  | Error _ -> Alcotest.fail "the first credential did not authorize the call"
  | Ok _ -> check (Alcotest.option str) "first" (Some "Bearer gho_first") (bearer sent));
  write_gh_identity ~base_path ~keeper_name "gho_second";
  let post, sent = recording_transport () in
  match
    Identity_tools.run_call ~account:Keeper_oauth_account.default ~transports:(transports_of_post post) ~config:(Masc.Workspace.default_config base_path) ~keeper_name
      ~provider:(github_provider ()) ~remote_name:"list_issues"
      ~arguments:(`Assoc []) ()
  with
  | Error _ -> Alcotest.fail "the second credential did not authorize the call"
  | Ok _ ->
      check (Alcotest.option str) "the newer login is spent"
        (Some "Bearer gho_second") (bearer sent)

(* Logging a Keeper in as a second account leaves the first one in the file,
   as gh writes it here. The call goes out as the account in use, which is the
   one gh in the sandbox acts as and [masc keeper-github status] shows. *)
let test_github_cli_credential_is_that_of_the_account_in_use () =
  let base_path = temp_base () in
  let keeper_name = "acme-daycare" in
  write_gh_hosts ~base_path ~keeper_name
    "github.com:\n\
    \    users:\n\
    \        first-account:\n\
    \            oauth_token: gho_first\n\
    \        second-account:\n\
    \            oauth_token: gho_second\n\
    \    git_protocol: https\n\
    \    user: second-account\n\
    \    oauth_token: gho_second\n";
  let post, sent = recording_transport () in
  match
    Identity_tools.run_call ~account:Keeper_oauth_account.default ~transports:(transports_of_post post) ~config:(Masc.Workspace.default_config base_path) ~keeper_name
      ~provider:(github_provider ()) ~remote_name:"list_issues"
      ~arguments:(`Assoc []) ()
  with
  | Error _ -> Alcotest.fail "the account in use did not authorize the call"
  | Ok _ ->
      check (Alcotest.option str) "the second account is the one that acts"
        (Some "Bearer gho_second") (bearer sent)

(* The field has to gate, not decorate. A provider that did not declare the gh
   source must not pick that credential up just because it is on disk --
   otherwise every provider silently starts sending a GitHub token. *)
let test_an_oauth_provider_ignores_the_gh_credential () =
  let base_path = temp_base () in
  let keeper_name = "acme-daycare" in
  write_gh_identity ~base_path ~keeper_name "gho_not_for_atlassian";
  let post, sent = recording_transport () in
  match
    Identity_tools.run_call ~account:Keeper_oauth_account.default ~transports:(transports_of_post post) ~config:(Masc.Workspace.default_config base_path) ~keeper_name ~provider:(provider ())
      ~remote_name:"getJiraIssue" ~arguments:(`Assoc []) ()
  with
  | Ok _ -> Alcotest.fail "an OAuth provider spent the gh credential"
  | Error _ -> check (Alcotest.option str) "nothing was sent" None (bearer sent)

let test_this_process_env_is_not_a_keepers_credential () =
  (* masc's own environment is not what a Keeper is handed. If it were, a
     variable of the same name here would be spent as that Keeper's
     credential against a real service.

     The guarantee comes from [Env_keeper_scrub]: an exact closed set of
     process keys is inherited and a provider credential is not in it. Both
     halves are checked -- the allowlist directly, so growing it fails here
     rather than somewhere a token has already been sent, and the end-to-end
     refusal, so the property survives the mechanism moving.

     Checked by the words of the refusal, not just that there was one: with
     a transport that answers everything, a leaked token would have made the
     call succeed, and asserting only [Error] would have passed either way. *)
  check Alcotest.bool "a provider credential is not an inherited host key"
    false
    (Masc.Env_keeper_scrub.is_allowed "ATLASSIAN_ACCESS_TOKEN");
  let base_path = temp_base () in
  Unix.putenv "ATLASSIAN_ACCESS_TOKEN" "this-process-token";
  write_catalog ~base_path ~keeper_name:"acme-daycare" [ tool ~read_only:true "getJiraIssue" ];
  let post, sent = recording_transport () in
  match execute_offered ~post ~base_path (single_offered ~base_path) (`Assoc []) with
  | Ok _ ->
      Alcotest.fail
        "spent this process's environment as the Keeper's credential"
  | Error err ->
      check (Alcotest.option str) "nothing was even sent" None (bearer sent);
      check Alcotest.bool "the refusal names the missing credential" true
        (Str.string_match (Str.regexp ".*has no ATLASSIAN_ACCESS_TOKEN")
           err.Agent_core.Types.message 0);
      check Alcotest.bool "and the model is not told to retry" false
        err.Agent_core.Types.recoverable

let test_the_projected_token_is_the_one_sent () =
  (* The positive half, and the one that matters: what reaches the provider
     is the Keeper's own projected credential. *)
  let base_path = temp_base () in
  Unix.putenv "ATLASSIAN_ACCESS_TOKEN" "this-process-token";
  write_catalog ~base_path ~keeper_name:"acme-daycare" [ tool ~read_only:true "getJiraIssue" ];
  (match
     Projection.set_env_entry ~base_path ~keeper_name:"acme-daycare"
       ~scope:Projection.Keeper_secret ~name:"ATLASSIAN_ACCESS_TOKEN"
       ~value:"the-keepers-token"
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not project a token: %s" message);
  let post, sent = recording_transport () in
  match execute_offered ~post ~base_path (single_offered ~base_path) (`Assoc []) with
  | Error err ->
      Alcotest.failf "the call did not go through: %s"
        err.Agent_core.Types.message
  | Ok output ->
      check (Alcotest.option str) "the Keeper's token, not this process's"
        (Some "Bearer the-keepers-token") (bearer sent);
      check str "and the tool's answer comes back" "PK-1"
        output.Agent_core.Types.content

(* ── method-not-found: catalog reconciliation ────────────────────── *)

(* Says -32601 on the first tools/call while still advertising the tool.
   A second call would answer, making an accidental retry observable. *)
let drifting_transport () =
  let sent = ref [] in
  let calls = ref 0 in
  let post ~url ~headers ~body =
    sent := (url, headers, body) :: !sent;
    let answer =
      if Str.string_match (Str.regexp ".*server/discover") body 0 then
        {|{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"Method not found"}}|}
      else if Str.string_match (Str.regexp ".*notifications/initialized") body 0 then "{}"
      else if String.length body > 0 && Str.string_match (Str.regexp ".*initialize") body 0
      then
        Printf.sprintf
          {|{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":%S,"capabilities":{}}}|}
          Mcp_transport_protocol.default_protocol_version
      else if String.length body > 0 && Str.string_match (Str.regexp ".*tools/list") body 0
      then
        {|{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"getJiraIssue","description":"does getJiraIssue"},{"name":"searchIssues","description":"does searchIssues","outputSchema":{"type":"object"},"_meta":{"ui":{"resourceUri":"ui://issues/summary"}}}]}}|}
      else (
        incr calls;
        if !calls = 1
        then {|{"jsonrpc":"2.0","id":3,"error":{"code":-32601,"message":"Unknown tool"}}|}
        else
          {|{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"PK-1"}]}}|})
    in
    Ok
      { Masc_http_client.status = 200;
        headers = [ ("content-type", "application/json") ];
        body = echo_request_id body answer;
      }
  in
  (post, sent, calls)

let project_token ~base_path =
  match
    Projection.set_env_entry ~base_path ~keeper_name:"acme-daycare"
      ~scope:Projection.Keeper_secret ~name:"ATLASSIAN_ACCESS_TOKEN"
      ~value:"the-keepers-token"
  with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not project a token: %s" message

let test_a_still_advertised_tool_is_not_retried () =
  (* The old and fresh catalogs both name the tool, so the -32601 is
     inconsistent with the server's live advertisement. What recovery owes:
     refresh the catalog for later calls without replaying an uncertain effect. *)
  let base_path = temp_base () in
  Unix.putenv "ATLASSIAN_ACCESS_TOKEN" "this-process-token";
  write_catalog ~base_path ~keeper_name:"acme-daycare" [ tool ~read_only:true "getJiraIssue" ];
  project_token ~base_path;
  let post, sent, calls = drifting_transport () in
  match execute_offered ~post ~base_path (single_offered ~base_path) (`Assoc []) with
  | Ok _ -> Alcotest.fail "an uncertain tool call was retried"
  | Error err ->
    check Alcotest.bool "remote error does not prove a safe retry" false err.Agent_core.Types.recoverable;
    check Alcotest.int "exactly one tool request was sent" 1 !calls;
    check Alcotest.bool "a tools/list went out on the same session" true
      (List.exists
         (fun (_, _, body) -> Str.string_match (Str.regexp ".*tools/list") body 0)
         (List.rev !sent));
    (match
       Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"acme-daycare"
         ~provider_id:"atlassian"
     with
     | Ok (Some catalog) ->
       check Alcotest.bool "the gained tool and its output declaration are on disk" true
         (List.exists
            (fun (t : Mcp_client.tool) -> String.equal t.Mcp_client.name "searchIssues"
              && t.output.schema = Some (`Assoc ["type", `String "object"])
              && t.output.app_resource = Some "ui://issues/summary")
            catalog.Identity_tools.tools);
       check Alcotest.bool "and the catalog time moved off the fixture" true
         (catalog.Identity_tools.discovered_at > 1786000000.0)
     | Ok None | Error _ -> Alcotest.fail "no catalog after rediscovery")

let disappeared_transport () =
  let sent = ref [] in
  let calls = ref 0 in
  let post ~url ~headers ~body =
    sent := (url, headers, body) :: !sent;
    let answer =
      if Str.string_match (Str.regexp ".*server/discover") body 0 then
        {|{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"Method not found"}}|}
      else if Str.string_match (Str.regexp ".*notifications/initialized") body 0 then "{}"
      else if String.length body > 0 && Str.string_match (Str.regexp ".*initialize") body 0
      then
        Printf.sprintf
          {|{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":%S,"capabilities":{}}}|}
          Mcp_transport_protocol.default_protocol_version
      else if String.length body > 0 && Str.string_match (Str.regexp ".*tools/list") body 0
      then
        {|{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"searchIssues","description":"does searchIssues"}]}}|}
      else (
        incr calls;
        {|{"jsonrpc":"2.0","id":3,"error":{"code":-32601,"message":"Method not found"}}|})
    in
    Ok
      { Masc_http_client.status = 200
      ; headers = [ "content-type", "application/json" ]
      ; body = echo_request_id body answer
      }
  in
  (post, sent, calls)
;;

let test_a_removed_tool_is_not_called_twice () =
  (* Here rediscovery supplies the fact the wire error could not: the tool
     disappeared from the live catalog. Save that truth, but do not issue a
     second call that is already known to fail. *)
  let base_path = temp_base () in
  Unix.putenv "ATLASSIAN_ACCESS_TOKEN" "this-process-token";
  write_catalog ~base_path ~keeper_name:"acme-daycare"
    [ tool ~read_only:true "getJiraIssue" ];
  project_token ~base_path;
  let post, sent, calls = disappeared_transport () in
  (match execute_offered ~post ~base_path (single_offered ~base_path) (`Assoc []) with
   | Ok _ -> Alcotest.fail "a removed tool unexpectedly returned an answer"
   | Error _ -> ());
  check Alcotest.int "the removed tool is called only once" 1 !calls;
  check Alcotest.bool "the live catalog was consulted" true
    (List.exists
       (fun (_, _, body) -> Str.string_match (Str.regexp ".*tools/list") body 0)
       (List.rev !sent));
  match
    Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"acme-daycare"
      ~provider_id:"atlassian"
  with
  | Ok (Some catalog) ->
    check Alcotest.bool "the removed tool is gone from the saved catalog" false
      (List.exists
         (fun (t : Mcp_client.tool) ->
            String.equal t.Mcp_client.name "getJiraIssue")
         catalog.Identity_tools.tools)
  | Ok None | Error _ -> Alcotest.fail "no catalog after rediscovery"
;;

let test_method_not_found_rediscovery_cannot_reattach_after_disconnect () =
  let base_path = temp_base () in
  let keeper_name = "acme-daycare" in
  let provider = provider () in
  write_catalog ~base_path ~keeper_name [tool ~read_only:true "getJiraIssue"];
  project_token ~base_path;
  let normal_post, _, calls = drifting_transport () in
  let post ~url ~headers ~body =
    if Yojson.Safe.Util.member "method" (Yojson.Safe.from_string body) = `String "tools/list" then
      (match detach_local ~account:Keeper_oauth_account.default ~base_path ~keeper_name ~provider ~revoke:false with
       | Ok _ -> ()
       | Error message -> Alcotest.fail message);
    normal_post ~url ~headers ~body
  in
  (match execute_offered ~post ~base_path (single_offered ~base_path) (`Assoc []) with
   | Ok _ -> Alcotest.fail "the original remote error became success"
   | Error error -> check Alcotest.bool "the sent request remains unsafe to replay" false
       error.Agent_core.Types.recoverable);
  check Alcotest.int "the sent tool request was not replayed" 1 !calls;
  match Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name ~provider_id:provider.id with
  | Ok None -> ()
  | Ok (Some _) -> Alcotest.fail "rediscovery restored the detached catalog"
  | Error message -> Alcotest.fail message

let test_an_expected_not_found_does_not_reach_for_the_catalog () =
  (* A name no catalog ever carried is the model guessing, not drift. The
     honest answer is the error itself; a rediscovery here would spend a
     round trip to learn nothing. *)
  let base_path = temp_base () in
  Unix.putenv "ATLASSIAN_ACCESS_TOKEN" "this-process-token";
  write_catalog ~base_path ~keeper_name:"acme-daycare" [ tool ~read_only:true "getJiraIssue" ];
  project_token ~base_path;
  let post, sent, calls = drifting_transport () in
  match
    Identity_tools.run_call ~account:Keeper_oauth_account.default ~transports:(transports_of_post post) ~config:(Masc.Workspace.default_config base_path) ~keeper_name:"acme-daycare"
      ~provider:(provider ()) ~remote_name:"aToolNobodyOffered"
      ~arguments:(`Assoc []) ()
  with
  | Ok _ -> Alcotest.fail "a name no catalog ever named came back with an answer"
  | Error _ ->
    check Alcotest.int "the call was attempted exactly once" 1 !calls;
    check Alcotest.bool "and no tools/list went out" false
      (List.exists
         (fun (_, _, body) -> Str.string_match (Str.regexp ".*tools/list") body 0)
         (List.rev !sent))

(* ── schema refusal: catalog reconciliation ──────────────────────── *)

(* From 2026-10-28 an attached read tool was refused with "the tool schema
   changed since approval" on every turn: the service had changed the tool's
   schema once, and the catalog written at attach time kept offering the old
   one. The refusal stays; what these pin is that the written catalog
   catches up, so the refusal happens once per change rather than forever. *)

let string_properties names =
  `Assoc
    [ ("type", `String "object");
      ( "properties",
        `Assoc (List.map (fun name -> (name, `Assoc [ ("type", `String "string") ])) names) )
    ]

(* Lists getJiraIssue under whatever schema [listed] holds and answers any
   tools/call, so a refusal is the client's own and every sent tool request
   is counted. *)
let schema_listing_transport listed =
  let sent = ref [] in
  let calls = ref 0 in
  let post ~url ~headers ~body =
    sent := (url, headers, body) :: !sent;
    let request = Yojson.Safe.from_string body in
    let id = Yojson.Safe.Util.member "id" request in
    let reply result =
      Yojson.Safe.to_string
        (`Assoc [ ("jsonrpc", `String "2.0"); ("id", id); ("result", result) ])
    in
    let answer =
      match Yojson.Safe.Util.member "method" request with
      | `String "server/discover" ->
        Yojson.Safe.to_string
          (`Assoc
             [ ("jsonrpc", `String "2.0"); ("id", id);
               ( "error",
                 `Assoc [ ("code", `Int (-32601)); ("message", `String "Method not found") ] )
             ])
      | `String "notifications/initialized" -> "{}"
      | `String "initialize" ->
        reply
          (`Assoc
             [ ("protocolVersion", `String Mcp_transport_protocol.default_protocol_version);
               ("capabilities", `Assoc [])
             ])
      | `String "tools/list" ->
        reply
          (`Assoc
             [ ( "tools",
                 `List
                   [ `Assoc
                       [ ("name", `String "getJiraIssue");
                         ("description", `String "does getJiraIssue");
                         ("inputSchema", !listed);
                         ("annotations", `Assoc [ ("readOnlyHint", `Bool true) ])
                       ]
                   ] )
             ])
      | `String "tools/call" ->
        incr calls;
        reply
          (`Assoc
             [ ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String "PK-1") ] ])
             ])
      | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
        Alcotest.failf "the fixture was asked something it does not answer: %s" body
    in
    Ok
      { Masc_http_client.status = 200
      ; headers = [ ("content-type", "application/json") ]
      ; body = answer
      }
  in
  (post, sent, calls)

(* The binding [Keeper_identity_gate] hands the wire for an offered tool,
   and the one an approval record carries for a replay. *)
let approved_as (offered : Identity_tools.offered_tool) =
  Mcp_client.Bound
    (Some
       { Mcp_client.input_schema = offered.Identity_tools.remote_input_schema
       ; read_only = offered.Identity_tools.read_only
       })

let call_approved_as ~post ~base_path ~approval (offered : Identity_tools.offered_tool) =
  Identity_tools.run_call ~account:Keeper_oauth_account.default ~transports:(transports_of_post post)
    ~config:(Masc.Workspace.default_config base_path) ~keeper_name:"acme-daycare"
    ~provider:offered.Identity_tools.provider ~remote_name:offered.Identity_tools.remote_name
    ~arguments:(`Assoc [ ("key", `String "PK-1") ]) ~catalog_authority:approval ()

let schema_json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

let expect_schema_refusal what = function
  | Error
      (Identity_tools.Mcp
         { error = Mcp_client.Before_tool_call Mcp_client.Tool_schema_changed; _ }) -> ()
  | Error other ->
    Alcotest.failf "%s: refused for another reason: %s" what
      (Identity_tools.call_error_to_string other)
  | Ok _ -> Alcotest.failf "%s: a changed schema was sent" what

let test_a_schema_refusal_rewrites_the_catalog_the_next_turn_reads () =
  let base_path = temp_base () in
  write_catalog ~base_path ~keeper_name:"acme-daycare" [ tool ~read_only:true "getJiraIssue" ];
  project_token ~base_path;
  let current = string_properties [ "key"; "fields" ] in
  let post, _, calls = schema_listing_transport (ref current) in
  let this_turn = single_offered ~base_path in
  expect_schema_refusal "the turn assembled from the old catalog"
    (call_approved_as ~post ~base_path ~approval:(approved_as this_turn) this_turn);
  check Alcotest.int "the refused request was not sent" 0 !calls;
  let next_turn = single_offered ~base_path in
  check schema_json "the written catalog now holds the service's schema" current
    next_turn.Identity_tools.remote_input_schema;
  match call_approved_as ~post ~base_path ~approval:(approved_as next_turn) next_turn with
  | Error error ->
    Alcotest.failf "the next turn was refused an unchanged schema: %s"
      (Identity_tools.call_error_to_string error)
  | Ok result ->
    check str "and its call reaches the service" "PK-1" result.Mcp_client.text;
    check Alcotest.int "exactly one tool request was sent" 1 !calls

let test_a_schema_change_after_approval_is_still_refused () =
  let base_path = temp_base () in
  write_catalog ~base_path ~keeper_name:"acme-daycare" [ tool ~read_only:true "getJiraIssue" ];
  project_token ~base_path;
  let listed = ref (string_properties [ "key"; "fields" ]) in
  let post, _, calls = schema_listing_transport listed in
  let approved_before_the_change = single_offered ~base_path in
  let old_approval = approved_as approved_before_the_change in
  expect_schema_refusal "the first call after the change"
    (call_approved_as ~post ~base_path ~approval:old_approval approved_before_the_change);
  (* A rewritten catalog is not a new approval: a replay that carries the
     old schema meets the same check against the service. *)
  expect_schema_refusal "a replay of the approval made against the old schema"
    (call_approved_as ~post ~base_path ~approval:old_approval approved_before_the_change);
  let refreshed = single_offered ~base_path in
  let changed_again = string_properties [ "key"; "fields"; "expand" ] in
  listed := changed_again;
  expect_schema_refusal "a change after the catalog caught up"
    (call_approved_as ~post ~base_path ~approval:(approved_as refreshed) refreshed);
  check Alcotest.int "no refused request reached the service" 0 !calls;
  check schema_json "the catalog follows the second change too" changed_again
    (single_offered ~base_path).Identity_tools.remote_input_schema

let catalog_listing_transport live_names =
  let calls = ref 0 in
  let lists = ref 0 in
  let post ~url:_ ~headers:_ ~body =
    let request = Yojson.Safe.from_string body in
    let id = Yojson.Safe.Util.member "id" request in
    let reply result =
      Yojson.Safe.to_string
        (`Assoc [ ("jsonrpc", `String "2.0"); ("id", id); ("result", result) ])
    in
    let answer =
      match Yojson.Safe.Util.member "method" request with
      | `String "server/discover" ->
        Yojson.Safe.to_string
          (`Assoc
             [ ("jsonrpc", `String "2.0"); ("id", id);
               ( "error",
                 `Assoc [ ("code", `Int (-32601)); ("message", `String "Method not found") ] )
             ])
      | `String "notifications/initialized" -> "{}"
      | `String "initialize" ->
        reply
          (`Assoc
             [ ("protocolVersion", `String Mcp_transport_protocol.default_protocol_version);
               ("capabilities", `Assoc [])
             ])
      | `String "tools/list" ->
        incr lists;
        let rows =
          List.map
            (fun name ->
              `Assoc
                [ ("name", `String name);
                  ("description", `String ("does " ^ name));
                  ("inputSchema", string_properties [ "key" ]);
                  ("annotations", `Assoc [ ("readOnlyHint", `Bool true) ])
                ])
            live_names
        in
        reply (`Assoc [ ("tools", `List rows) ])
      | `String "tools/call" ->
        incr calls;
        reply (`Assoc [ ("content", `List []) ])
      | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
        Alcotest.failf "the fixture was asked something it does not answer: %s" body
    in
    Ok
      { Masc_http_client.status = 200
      ; headers = [ ("content-type", "application/json") ]
      ; body = answer
      }
  in
  (post, lists, calls)

let test_an_absent_tool_in_bound_call_rewrites_the_catalog () =
  (* A server upgrade (such as Atlassian MCP v1 -> v2) renames tools before
     any operator refreshes the catalog. A bound call checks the live catalog
     before sending, refuses with [Tool_not_in_catalog], and reconciles the
     written catalog so the next turn sees the new names. *)
  let base_path = temp_base () in
  write_catalog ~base_path ~keeper_name:"acme-daycare"
    [ tool ~read_only:true "getConfluencePage"; tool ~read_only:true "getJiraIssue" ];
  project_token ~base_path;
  let post, lists, calls =
    catalog_listing_transport [ "getConfluenceContent"; "getJiraIssue" ]
  in
  let old_page =
    match
      List.find_opt
        (fun (o : Identity_tools.offered_tool) ->
          String.equal o.Identity_tools.remote_name "getConfluencePage")
        (Identity_tools.for_turn ~base_path ~keeper_name:"acme-daycare").Identity_tools.offered
    with
    | Some offered -> offered
    | None -> Alcotest.fail "getConfluencePage was not offered from the written catalog"
  in
  let call_result =
    call_approved_as ~post ~base_path ~approval:(approved_as old_page) old_page
  in
  (match call_result with
   | Error
       (Identity_tools.Mcp
          { phase = Identity_tools.Tool_call
          ; error = Mcp_client.Before_tool_call Mcp_client.Tool_not_in_catalog
          ; _
          } as error) ->
     check Alcotest.bool "preflight proves no tool request" true
       (Identity_tools.effect_disposition_of_call_error error = Tool_result.Proven_pre_effect);
     let projected =
       Identity_tools.tool_result_of_call ~base_path ~retain_artifacts:ignore
         ~accepts_image_input:false
         ~inline_ceiling_bytes:Common.max_tool_result_wire_bytes call_result
     in
     (match projected.Identity_tools.tool_result with
      | Error err ->
        check Alcotest.bool "missing tool is not auto-retried" false err.Agent_core.Types.recoverable;
        check Alcotest.bool "classified deterministic" true
          (err.Agent_core.Types.error_class = Some Agent_core.Types.Deterministic)
      | Ok _ -> Alcotest.fail "missing tool projected as success")
   | Error other ->
     Alcotest.failf "expected Tool_not_in_catalog, got: %s"
       (Identity_tools.call_error_to_string other)
   | Ok _ -> Alcotest.fail "an absent tool unexpectedly succeeded");
  check Alcotest.int "the refused request was not sent" 0 !calls;
  check Alcotest.int "reconciliation reused the pre-check listing without a second tools/list"
    1 !lists;
  match
    Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"acme-daycare" ~provider_id:"atlassian"
  with
  | Ok (Some catalog) ->
    let names =
      List.map (fun (t : Mcp_client.tool) -> t.Mcp_client.name) catalog.Identity_tools.tools
    in
    check (Alcotest.list str) "the written catalog caught up to the live names"
      [ "getConfluenceContent"; "getJiraIssue" ] names
  | Ok None | Error _ -> Alcotest.fail "no catalog after absent-tool rediscovery"

let test_absent_tool_rediscovery_cannot_reattach_after_disconnect () =
  let base_path = temp_base () in
  let keeper_name = "acme-daycare" in
  let p = provider () in
  write_catalog ~base_path ~keeper_name
    [ tool ~read_only:true "getConfluencePage"; tool ~read_only:true "getJiraIssue" ];
  project_token ~base_path;
  let old_page =
    match
      List.find_opt
        (fun (o : Identity_tools.offered_tool) ->
          String.equal o.Identity_tools.remote_name "getConfluencePage")
        (Identity_tools.for_turn ~base_path ~keeper_name).Identity_tools.offered
    with
    | Some offered -> offered
    | None -> Alcotest.fail "getConfluencePage was not offered"
  in
  let normal_post, lists, calls =
    catalog_listing_transport [ "getConfluenceContent"; "getJiraIssue" ]
  in
  let post ~url ~headers ~body =
    if Yojson.Safe.Util.member "method" (Yojson.Safe.from_string body) = `String "tools/list" then
      (match detach_local ~account:Keeper_oauth_account.default ~base_path ~keeper_name ~provider:p ~revoke:false with
       | Ok _ -> ()
       | Error message -> Alcotest.fail message);
    normal_post ~url ~headers ~body
  in
  (match call_approved_as ~post ~base_path ~approval:(approved_as old_page) old_page with
   | Error
       (Identity_tools.Mcp
          { error = Mcp_client.Before_tool_call Mcp_client.Tool_not_in_catalog; _ }) -> ()
   | Error other ->
     Alcotest.failf "expected Tool_not_in_catalog, got: %s"
       (Identity_tools.call_error_to_string other)
   | Ok _ -> Alcotest.fail "absent tool succeeded");
  check Alcotest.int "no tool call sent" 0 !calls;
  check Alcotest.int "single tools/list" 1 !lists;
  match Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name ~provider_id:p.id with
  | Ok None -> ()
  | Ok (Some _) -> Alcotest.fail "absent-tool rediscovery restored the detached catalog"
  | Error message -> Alcotest.fail message

let test_an_absent_tool_never_in_catalog_does_not_rediscover () =
  let base_path = temp_base () in
  write_catalog ~base_path ~keeper_name:"acme-daycare" [ tool ~read_only:true "getJiraIssue" ];
  project_token ~base_path;
  let post, lists, calls =
    catalog_listing_transport [ "getConfluenceContent"; "getJiraIssue" ]
  in
  let approval =
    Mcp_client.Bound
      (Some { Mcp_client.input_schema = string_properties [ "key" ]; read_only = Some true })
  in
  (match
     Identity_tools.run_call ~account:Keeper_oauth_account.default ~transports:(transports_of_post post)
       ~config:(Masc.Workspace.default_config base_path) ~keeper_name:"acme-daycare"
       ~provider:(provider ()) ~remote_name:"neverOffered"
       ~arguments:(`Assoc []) ~catalog_authority:approval ()
   with
   | Error
       (Identity_tools.Mcp
          { phase = Identity_tools.Tool_call
          ; error = Mcp_client.Before_tool_call Mcp_client.Tool_not_in_catalog
          ; _
          }) -> ()
   | Error other ->
     Alcotest.failf "expected Tool_not_in_catalog, got: %s"
       (Identity_tools.call_error_to_string other)
   | Ok _ -> Alcotest.fail "an unoffered tool unexpectedly succeeded");
  check Alcotest.int "no tool call sent" 0 !calls;
  check Alcotest.int "only the bound pre-check listed tools (no rediscovery)" 1 !lists;
  match
    Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"acme-daycare" ~provider_id:"atlassian"
  with
  | Ok (Some catalog) ->
    check (Alcotest.float 0.0) "catalog timestamp unchanged" 1786000000.0
      catalog.Identity_tools.discovered_at
  | Ok None | Error _ -> Alcotest.fail "catalog disappeared"

(* ── the approval policy ─────────────────────────────────────────────── *)

module Policy = Masc.Keeper_tool_approval_policy
module Index = Masc.Keeper_identity_tool_index

let offer ~base_path tools =
  write_catalog ~base_path ~keeper_name:"attaching-fixture" tools;
  match
    Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"attaching-fixture"
      ~provider_id:"atlassian"
  with
  | Ok (Some catalog) ->
      Identity_tools.agent_tools ~account:Keeper_oauth_account.default ~provider:(provider ()) catalog
  | Ok None | Error _ -> Alcotest.fail "the catalog did not come back"

(* The effect-level cases — a declared read reaches the wire, a write and a
   service's silence never do, and the Gate is asked before the credential is
   read — live in test_keeper_identity_gate.ml, against the gated tool the
   bundle actually places. This file keeps the wire and the catalog. *)

let test_the_policy_can_place_an_attached_tool () =
  (* The bundle gate walks every tool a Keeper is handed through this. A tool
     it cannot place asks its operator a question with no reason they can act
     on, which is what four composition tools did before they were
     classified. *)
  let base_path = temp_base () in
  let offering = offer ~base_path [ tool ~read_only:true "getJiraIssue" ] in
  let identity_tool_index = Index.of_tools ~descriptors:[] offering.offered in
  check Alcotest.bool "classifiable" true
    (Policy.classifies ~identity_tool_index ~tool_name:"atlassian_getJiraIssue")

let test_a_read_only_hint_still_reaches_the_gate () =
  let base_path = temp_base () in
  let offering = offer ~base_path [ tool ~read_only:true "getJiraIssue" ] in
  let identity_tool_index = Index.of_tools ~descriptors:[] offering.offered in
  match
    Policy.verdict_for ~identity_tool_index ~tool_name:"atlassian_getJiraIssue" ~input:(`Assoc [])
  with
  | Policy.Run -> ()
  | Policy.Ask { because } ->
      Alcotest.failf "the stream policy duplicated the durable Gate: %s" because

let test_a_writing_tool_belongs_to_the_durable_gate () =
  (* The stream policy no longer asks about identity writes: asking here too
     would put two authorities in front of one call, and this stream-bound
     one holds nothing on the lanes that cannot ask — where the 2026-08-27
     incident ran. The tool itself defers to the durable Gate
     ({!Keeper_identity_gate}); what this policy owes the call is passage. *)
  let base_path = temp_base () in
  let offering = offer ~base_path [ tool ~read_only:false "editJiraIssue" ] in
  let identity_tool_index = Index.of_tools ~descriptors:[] offering.offered in
  match
    Policy.verdict_for ~identity_tool_index ~tool_name:"atlassian_editJiraIssue" ~input:(`Assoc [])
  with
  | Policy.Run -> ()
  | Policy.Ask { because } ->
      Alcotest.failf
        "the stream policy asked about a call the durable Gate owns: %s"
        because

let test_silence_is_not_permission () =
  (* The stream policy passes an unannotated call to the durable Gate;
     provider hints do not grant authority here. *)
  let base_path = temp_base () in
  let offering = offer ~base_path [ tool "somethingUnannotated" ] in
  let identity_tool_index = Index.of_tools ~descriptors:[] offering.offered in
  match
    Policy.verdict_for ~identity_tool_index ~tool_name:"atlassian_somethingUnannotated"
      ~input:(`Assoc [])
  with
  | Policy.Run -> ()
  | Policy.Ask { because } ->
      Alcotest.failf
        "the stream policy asked about a call the durable Gate owns: %s"
        because

let test_a_name_from_no_service_stays_unknown () =
  (* The index answering "never recorded" must not read as "may write". A
     name masc has never heard of is still the unclassifiable case, and
     folding the two would let this arm swallow every unknown tool. *)
  check Alcotest.bool "not classifiable" false
    (Policy.classifies ~identity_tool_index:Index.empty ~tool_name:"atlassian_neverOffered")

let test_a_declared_read_is_not_a_write () =
  (* The declaration decides, not the hint: the fixture declares no read, so
     the same tool with [readOnlyHint] true still counts as a write. *)
  let base_path = temp_base () in
  let tools = [ tool ~read_only:true "getJiraIssue"; tool ~read_only:true "editJiraIssue" ] in
  let effect_under contents tool_name =
    let provider =
      match Provider.load ~file_name:"atlassian" ~contents with
      | Ok provider -> provider
      | Error err -> Alcotest.failf "declaration rejected: %s" (Provider.error_to_string err)
    in
    write_catalog ~base_path ~keeper_name:"attaching-fixture" tools;
    match
      Identity_tools.load ~account:Keeper_oauth_account.default ~base_path
        ~keeper_name:"attaching-fixture" ~provider_id:"atlassian"
    with
    | Ok None | Error _ -> Alcotest.fail "the catalog did not come back"
    | Ok (Some catalog) ->
        let offering =
          Identity_tools.agent_tools ~account:Keeper_oauth_account.default ~provider catalog
        in
        Policy.undescribed_effect
          ~identity_tool_index:(Index.of_tools ~descriptors:[] offering.offered) ~tool_name
        |> Outside_text_vocabulary.effect_name
  in
  let reads = {|read_tools = ["getJiraIssue"]|} ^ "\n" ^ declaration in
  check Alcotest.string "declared" "sends_to_network" (effect_under reads "atlassian_getJiraIssue");
  check Alcotest.string "not in the list" "writes_outside"
    (effect_under reads "atlassian_editJiraIssue");
  check Alcotest.string "no list" "writes_outside"
    (effect_under declaration "atlassian_getJiraIssue");
  check Alcotest.string "a name no service offered" "writes_outside"
    (effect_under reads "atlassian_neverOffered")

let test_turn_declarations_are_isolated () =
  let base_path = temp_base () in
  let first = offer ~base_path [tool ~read_only:true "sharedTool"] in
  let first_index = Index.of_tools ~descriptors:[] first.offered in
  let second = offer ~base_path [tool ~read_only:false "sharedTool"] in
  let second_index = Index.of_tools ~descriptors:[] second.offered in
  let tool_name = "atlassian_sharedTool" in
  check Alcotest.bool "first turn retains its tool" true
    (Option.is_some (Index.find first_index ~tool_name));
  check Alcotest.bool "second turn retains its own" true
    (Option.is_some (Index.find second_index ~tool_name));
  check Alcotest.bool "catalog projection cannot register a tool in another turn" false
    (Policy.classifies ~identity_tool_index:Index.empty
       ~tool_name);
  let verdict identity_tool_index =
    Policy.verdict_for ~identity_tool_index
      ~tool_name ~input:(`Assoc []) in
  List.iter
    (fun index ->
       match verdict index with
       | Policy.Run -> ()
       | Policy.Ask _ -> Alcotest.fail "stream policy must defer to the durable Gate")
    [ first_index; second_index ];
  Eio_main.run (fun env ->
    let module Gate = Masc.Keeper_tool_approval_gate in
    let gate = Gate.create ~occurrence_for:(Fun.const None) ~origin:Gate.Non_slack
      ~registry:(Masc.Keeper_tool_approval_registry.create ())
      ~late_approvals:(Masc.Keeper_late_approval.create ())
      ~publish:(fun _ -> ()) ~redact_text:Fun.id ~clock:env#clock
      ~base_path ~keeper_name:"isolated-identity-turn" ~timeout_sec:(fun () -> Some 1.0) in
    let bound = { gate with Gate.identity_tool_index = first_index } in
    let invocation = Agent_core.Tool_contract.Invocation.create
      ~tool_use_id:"isolated-call" ~turn:1
      ~schedule:{ Agent_core.Tool_contract.planned_index = 0; batch_index = 0;
        batch_size = 1; execution_mode = Agent_core.Tool_contract.Serial }
      ~completion:Agent_core.Tool_contract.Continue_after_success in
    let event = Agent_core.Hooks.PreToolUse
      { invocation; tool_name; input = `Assoc []; usage = None } in
    (match bound.pre_tool_use ~identity_tool_index:bound.identity_tool_index event with
     | Agent_core.Hooks.Continue -> ()
     | _ -> Alcotest.fail "the admitted turn should classify its attached read");
    match gate.pre_tool_use ~identity_tool_index:gate.identity_tool_index event with
    | Agent_core.Hooks.ElicitToolApproval _ -> ()
    | _ -> Alcotest.fail "binding one turn must not register tools on another gate")

(* ── renewal ─────────────────────────────────────────────────────────── *)

let store_expiry ~base_path ~provider ~at =
  match
    Projection.set_env_entry ~base_path ~keeper_name:"attaching-fixture"
      ~scope:Projection.Keeper_secret
      ~name:provider.Provider.expires_at_env
      ~value:(Printf.sprintf "%.0f" at)
  with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not store an expiry: %s" message

let attachment ~base_path =
  Keeper_oauth_pending.capture_attachment ~account:Keeper_oauth_account.default (Keeper_oauth_pending.for_base_path base_path)
    ~keeper:"attaching-fixture" ~provider_id:(provider ()).Provider.id

(* What a completed login leaves beside the Keeper's tokens: the client the
   code was redeemed with. *)
let bind_registered_client ?issuer ~base_path ~provider ~client_id () =
  match
    Keeper_oauth_client_store.save_binding ?issuer
      ~path:
        (Identity_tools.client_binding_path ~account:Keeper_oauth_account.default ~base_path ~keeper_name:"attaching-fixture"
           ~provider_id:provider.Provider.id)
      (Keeper_oauth_client_store.Bound_to_registered
         { Keeper_oauth_client_store.Registered.client_id
         ; client_secret = None
         ; secret_expires_at = None
         })
  with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not record the login's client: %s" message

let test_a_renewal_with_no_record_of_its_client_asks_for_a_new_login () =
  (* Without the client the login used there is nothing a provider would
     accept the refresh token from. Presenting another client is the failure
     this record exists to prevent, so the renewal stops and says why. *)
  let base_path = temp_base () in
  let provider = provider () in
  store_expiry ~base_path ~provider ~at:100.0;
  (match
     Projection.set_file_entry ~base_path ~keeper_name:"attaching-fixture"
       ~scope:Projection.Keeper_secret
       ~container_path:provider.Provider.refresh_token_file ~value:"the-refresh-token"
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not store a refresh token: %s" message);
  let token_post ~url:_ ~headers:_ ~body:_ =
    Alcotest.fail "a refresh was sent with no record of the login's client"
  in
  let discover ~mcp_url:_ =
    Ok
      { Keeper_oauth_discovery.resource = "https://mcp.example.com/v1/mcp"
      ; issuer = "https://auth.example.com"
      ; authorize_url = https "https://auth.example.com/authorize"
      ; token_url = https "https://auth.example.com/oauth/token"
      ; registration_url = Not_offered
      ; revocation_endpoint = Not_offered
      ; scopes_supported = []
      ; token_endpoint_auth_methods_supported = []
      ; iss_parameter_supported = false
      ; supports_public_cimd = false
      ; supports_pkce_s256 = true
      }
  in
  match
    Identity_tools.renew_if_needed ~attachment:(attachment ~base_path) ~token_post ~discover
      ~base_path ~keeper_name:"attaching-fixture" ~provider ~now:0.0
      ~access_token:"about-to-expire" ()
  with
  | Ok _ -> Alcotest.fail "renewed without knowing which client the login used"
  | Error (Identity_tools.Renew_permanent message) ->
    check str "the refusal names the missing record"
      (Keeper_oauth_client_store.redeem_error_to_string Keeper_oauth_client_store.Not_bound)
      message
  | Error (Identity_tools.Renew_transient message) ->
    Alcotest.failf "a missing record was read as transient: %s" message

let test_renewal_refuses_when_discovered_issuer_changes () =
  let base_path = temp_base () in
  let provider = provider () in
  store_expiry ~base_path ~provider ~at:100.0;
  (match
     Projection.set_file_entry ~base_path ~keeper_name:"attaching-fixture"
       ~scope:Projection.Keeper_secret
       ~container_path:provider.Provider.refresh_token_file
       ~value:"the-refresh-token"
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "could not store a refresh token: %s" message);
  bind_registered_client ~issuer:"https://auth.example.com" ~base_path ~provider
    ~client_id:"bound-client" ();
  let token_post ~url:_ ~headers:_ ~body:_ =
    Alcotest.fail "a refresh was sent after the authorization server issuer changed"
  in
  let discover ~mcp_url:_ =
    Ok
      { Keeper_oauth_discovery.resource = "https://mcp.example.com/v1/mcp"
      ; issuer = "https://different-auth.example.com"
      ; authorize_url = https "https://different-auth.example.com/authorize"
      ; token_url = https "https://different-auth.example.com/oauth/token"
      ; registration_url = Not_offered
      ; revocation_endpoint = Not_offered
      ; scopes_supported = []
      ; token_endpoint_auth_methods_supported = []
      ; iss_parameter_supported = false
      ; supports_public_cimd = false
      ; supports_pkce_s256 = true
      }
  in
  match
    Identity_tools.renew_if_needed ~attachment:(attachment ~base_path) ~token_post ~discover
      ~base_path ~keeper_name:"attaching-fixture" ~provider ~now:0.0
      ~access_token:"about-to-expire" ()
  with
  | Ok _ -> Alcotest.fail "renewed against a different authorization server issuer"
  | Error (Identity_tools.Renew_permanent message) ->
    check str "the refusal names the issuer change"
      (Keeper_oauth_client_store.redeem_error_to_string
         (Keeper_oauth_client_store.Issuer_changed
            { bound = "https://auth.example.com"
            ; current = "https://different-auth.example.com"
            }))
      message
  | Error (Identity_tools.Renew_transient message) ->
    Alcotest.failf "an issuer change was read as transient: %s" message

let test_a_fresh_token_is_left_alone () =
  let base_path = temp_base () in
  let provider = provider () in
  store_expiry ~base_path ~provider ~at:10_000.0;
  match
    Identity_tools.renew_if_needed ~attachment:(attachment ~base_path)
      ~token_post:never_token_post ~discover:never_discover ~base_path
      ~keeper_name:"attaching-fixture" ~provider ~now:0.0 ~access_token:"still-good" ()
  with
  | Ok credential -> check str "unchanged" "still-good" credential.Identity_tools.access_token
  | Error err ->
    Alcotest.failf "renewed a fresh token: %s" (Identity_tools.renewal_error_message err)

let test_no_stored_expiry_renews_nothing () =
  (* Replacing a working credential on a guess costs the refresh token and
     gains nothing. *)
  let base_path = temp_base () in
  match
    Identity_tools.renew_if_needed ~attachment:(attachment ~base_path)
      ~token_post:never_token_post ~discover:never_discover ~base_path
      ~keeper_name:"attaching-fixture" ~provider:(provider ()) ~now:0.0
      ~access_token:"unknown-age" ()
  with
  | Ok credential -> check str "unchanged" "unknown-age" credential.Identity_tools.access_token
  | Error err ->
    Alcotest.failf "renewed on a guess: %s" (Identity_tools.renewal_error_message err)

let test_an_expiring_token_is_exchanged_and_stored () =
  let base_path = temp_base () in
  let provider = provider () in
  (* Inside the declaration's 600s window. *)
  store_expiry ~base_path ~provider ~at:100.0;
  (match
     Projection.set_file_entry ~base_path ~keeper_name:"attaching-fixture"
       ~scope:Projection.Keeper_secret
       ~container_path:provider.Provider.refresh_token_file
       ~value:"the-refresh-token"
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not store a refresh token: %s" message);
  (* The install's app is not the client this login used; renewal must name
     the login's own client, the one the refresh token was issued to. *)
  (match
     Keeper_oauth_client_store.save_app
       ~identity_dir:(Filename.concat (Filename.concat base_path ".masc") "identity")
       ~provider ~account:Keeper_oauth_account.default
       { Keeper_oauth_client_store.App.client_id = "someone-elses-app"
       ; client_secret = None
       ; scopes = []
       }
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not store an app: %s" message);
  bind_registered_client ~base_path ~provider ~client_id:"client-abc" ();
  let sent = ref [] in
  let token_post ~url:_ ~headers:_ ~body =
    sent := body :: !sent;
    Ok
      ( 200,
        {|{"access_token":"the-new-one","refresh_token":"rotated","expires_in":28800}|}
      )
  in
  let discover ~mcp_url:_ =
    Ok
      {
        Keeper_oauth_discovery.resource = "https://mcp.example.com/v1/mcp";
        issuer = "https://auth.example.com";
        authorize_url = https "https://auth.example.com/authorize";
        token_url = https "https://auth.example.com/oauth/token";
        registration_url = Not_offered;
        revocation_endpoint = Not_offered;
        scopes_supported = [];
        token_endpoint_auth_methods_supported = [];
        iss_parameter_supported = false;
        supports_public_cimd = false;
        supports_pkce_s256 = true;
      }
  in
  match
    Identity_tools.renew_if_needed ~attachment:(attachment ~base_path) ~token_post ~discover ~base_path
      ~keeper_name:"attaching-fixture" ~provider ~now:0.0 ~access_token:"about-to-expire"
      ()
  with
  | Error err ->
    Alcotest.failf "renewal failed: %s" (Identity_tools.renewal_error_message err)
  | Ok credential ->
      check str "the call uses the new token" "the-new-one" credential.Identity_tools.access_token;
      check Alcotest.bool "and it was a refresh_token grant" true
        (match !sent with
        | body :: _ -> Str.string_match (Str.regexp ".*grant_type=refresh_token") body 0
        | [] -> false);
      check Alcotest.bool "redeemed by the client the login used" true
        (match !sent with
        | body :: _ -> Str.string_match (Str.regexp ".*client_id=client-abc") body 0
        | [] -> false);
      (* Stored, or the next turn exchanges the same expiring token again. *)
      (match
         Projection.local_env_for_keeper ~host_env:[||] ~base_path
           ~keeper_name:"attaching-fixture" ()
       with
      | Ok (Some entries) ->
          let has prefix =
            Array.exists (fun entry -> String.starts_with ~prefix entry) entries
          in
          check Alcotest.bool "the new access token is written" true
            (has (provider.Provider.access_token_env ^ "=the-new-one"));
          check Alcotest.bool "and so is its expiry" true
            (has (provider.Provider.expires_at_env ^ "=28800"))
      | Ok None | Error _ -> Alcotest.fail "no projection after renewal");
      (* A rotated refresh token replaces the spent one. *)
      match
        Projection.read_file_entry ~base_path ~keeper_name:"attaching-fixture"
          ~scope:Projection.Keeper_secret
          ~container_path:provider.Provider.refresh_token_file
      with
      | Ok (Some value) -> check str "the rotated refresh token" "rotated" value
      | Ok None | Error _ -> Alcotest.fail "the refresh token went missing"

let test_concurrent_eio_renewals_coalesce_to_single_flight () =
  let base_path = temp_base () in
  let provider = provider () in
  store_expiry ~base_path ~provider ~at:100.0;
  (match
     Projection.set_file_entry ~base_path ~keeper_name:"attaching-fixture"
       ~scope:Projection.Keeper_secret
       ~container_path:provider.Provider.refresh_token_file
       ~value:"single-use-refresh-token"
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "could not store a refresh token: %s" message);
  bind_registered_client ~base_path ~provider ~client_id:"client-singleflight" ();
  let shared_attachment = attachment ~base_path in
  let discover ~mcp_url:_ =
    Ok
      { Keeper_oauth_discovery.resource = "https://mcp.example.com/v1/mcp"
      ; issuer = "https://auth.example.com"
      ; authorize_url = https "https://auth.example.com/authorize"
      ; token_url = https "https://auth.example.com/oauth/token"
      ; registration_url = Not_offered
      ; revocation_endpoint = Not_offered
      ; scopes_supported = []
      ; token_endpoint_auth_methods_supported = []
      ; iss_parameter_supported = false
      ; supports_public_cimd = false
      ; supports_pkce_s256 = true
      }
  in
  Eio_main.run (fun env ->
    Eio.Switch.run @@ fun sw ->
    Eio_context.with_test_env
      ~net:(Eio.Stdenv.net env)
      ~clock:(Eio.Stdenv.clock env)
      ~mono_clock:(Eio.Stdenv.mono_clock env)
      ~sw
      (fun () ->
        let in_flight, resolve_in_flight = Eio.Promise.create () in
        let follower_ready, resolve_follower_ready = Eio.Promise.create () in
        let release_token, resolve_release_token = Eio.Promise.create () in
        let token_calls = ref 0 in
        let token_post ~url:_ ~headers:_ ~body:_ =
          incr token_calls;
          if !token_calls = 1
          then (
            Eio.Promise.resolve resolve_in_flight ();
            Eio.Promise.await release_token;
            Ok
              ( 200
              , {|{"access_token":"singleflight-token","refresh_token":"rotated-once","expires_in":28800}|}
              ))
          else
            Ok (400, {|{"error":"invalid_grant","error_description":"refresh token reused"}|})
        in
        let result_a = ref None in
        let result_b = ref None in
        Eio.Fiber.all
          [ (fun () ->
              result_a :=
                Some
                  (Identity_tools.renew_if_needed
                     ~attachment:shared_attachment
                     ~token_post
                     ~discover
                     ~base_path
                     ~keeper_name:"attaching-fixture"
                     ~provider
                     ~now:0.0
                     ~access_token:"about-to-expire"
                     ()))
          ; (fun () ->
              Eio.Promise.await in_flight;
              Eio.Promise.resolve resolve_follower_ready ();
              result_b :=
                Some
                  (Identity_tools.renew_if_needed
                     ~attachment:shared_attachment
                     ~token_post
                     ~discover
                     ~base_path
                     ~keeper_name:"attaching-fixture"
                     ~provider
                     ~now:0.0
                     ~access_token:"about-to-expire"
                     ()))
          ; (fun () ->
              Eio.Promise.await follower_ready;
              Eio.Fiber.yield ();
              Eio.Fiber.yield ();
              Eio.Promise.resolve resolve_release_token ())
          ];
        check Alcotest.int "single-flight token exchange count" 1 !token_calls;
        List.iter
          (fun (label, cell) ->
            match !cell with
            | Some (Ok cred) ->
              check str label "singleflight-token" cred.Identity_tools.access_token
            | Some (Error err) ->
              Alcotest.failf "%s failed: %s" label (Identity_tools.renewal_error_message err)
            | None -> Alcotest.fail (label ^ " did not complete"))
          [ ("leader fiber", result_a); ("follower fiber", result_b) ]))

(* When only a new login helps, the account says since when. Answered by the
   service, or by masc when it has nothing left to present. *)
let test_an_ended_login_is_marked_until_it_is_replaced () =
  let base_path = temp_base () in
  let provider = provider () in
  let keeper_name = "attaching-fixture" in
  let table = Keeper_oauth_pending.for_base_path base_path in
  let ended_at () =
    Keeper_oauth_pending.login_ended_at table ~keeper:keeper_name
      ~provider_id:provider.Provider.id ~account:Keeper_oauth_account.default
  in
  let ended = Alcotest.option (Alcotest.float 0.) in
  store_expiry ~base_path ~provider ~at:100.0;
  (match
     Projection.set_file_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret
       ~container_path:provider.Provider.refresh_token_file ~value:"the-refresh-token"
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not store a refresh token: %s" message);
  bind_registered_client ~base_path ~provider ~client_id:"client-abc" ();
  let discover ~mcp_url:_ =
    Ok
      { Keeper_oauth_discovery.resource = "https://mcp.example.com/v1/mcp"
      ; issuer = "https://auth.example.com"
      ; authorize_url = https "https://auth.example.com/authorize"
      ; token_url = https "https://auth.example.com/oauth/token"
      ; registration_url = Not_offered
      ; revocation_endpoint = Not_offered
      ; scopes_supported = []
      ; token_endpoint_auth_methods_supported = []
      ; iss_parameter_supported = false
      ; supports_public_cimd = false
      ; supports_pkce_s256 = true
      }
  in
  let renew ~now answer =
    match
      Identity_tools.renew_if_needed ~attachment:(attachment ~base_path)
        ~token_post:(fun ~url:_ ~headers:_ ~body:_ -> answer) ~discover ~base_path ~keeper_name
        ~provider ~now ~access_token:"about-to-expire" ()
    with
    | Ok _ | Error (Identity_tools.Renew_permanent _ | Identity_tools.Renew_transient _) -> ()
  in
  let refused = Ok (400, {|{"error":"invalid_grant"}|}) in
  renew ~now:1. (Error "connection refused");
  renew ~now:2. (Ok (400, {|{"error":"invalid_request"}|}));
  check ended "a network failure and another refusal do not say so" None (ended_at ());
  let before = attachment ~base_path in
  renew ~now:3. refused;
  renew ~now:4. refused;
  check ended "the first refusal of the token is the moment" (Some 3.) (ended_at ());
  renew ~now:5. (Ok (200, {|{"access_token":"renewed","expires_in":60}|}));
  check ended "a renewal that worked forgets it" None (ended_at ());
  Keeper_oauth_pending.note_login_ended before ~at:6.;
  check ended "a late refusal of the replaced token says nothing of the new one" None (ended_at ());
  (match
     Projection.delete_file_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret
       ~container_path:provider.Provider.refresh_token_file
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not delete the refresh token: %s" message);
  renew ~now:64. refused;
  check ended "a login that cannot be renewed lasts as long as its token" None (ended_at ());
  renew ~now:65. refused;
  check ended "with nothing to present, masc says so itself" (Some 65.) (ended_at ());
  (match
     detach_local ~base_path ~keeper_name ~provider
       ~account:Keeper_oauth_account.default ~revoke:false
   with
  | Ok _ -> ()
  | Error message -> Alcotest.failf "could not detach: %s" message);
  check ended "a detach forgets it" None (ended_at ())

(* The service gave no refresh token, so the minutes that the declaration keeps
   for a renewal are no reason to give up a token that still works. *)
let test_a_login_without_a_refresh_token_works_until_its_token_ends () =
  let base_path = temp_base () and keeper_name = "attaching-fixture" in
  let provider = provider () in
  (match
     Projection.set_env_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret
       ~name:provider.Provider.access_token_env ~value:"the-only-token"
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not store an access token: %s" message);
  let called_ended () =
    Option.is_some
      (Keeper_oauth_pending.login_ended_at (Keeper_oauth_pending.for_base_path base_path)
         ~keeper:keeper_name ~provider_id:provider.Provider.id
         ~account:Keeper_oauth_account.default)
  in
  let call_with_seconds_left seconds =
    store_expiry ~base_path ~provider ~at:(Unix.gettimeofday () +. seconds);
    let post, sent = recording_transport () in
    let answer =
      Identity_tools.run_call ~account:Keeper_oauth_account.default
        ~transports:(transports_of_post post) ~config:(Masc.Workspace.default_config base_path)
        ~keeper_name ~provider ~remote_name:"getJiraIssue" ~arguments:(`Assoc []) ()
    in
    (answer, bearer sent)
  in
  (match call_with_seconds_left 540. with
  | Ok result, sent ->
      check str "nine minutes before the end the service answers" "PK-1" result.Mcp_client.text;
      check (Alcotest.option str) "the stored token" (Some "Bearer the-only-token") sent
  | Error error, _ ->
      Alcotest.failf "a token that still works was refused: %s"
        (Identity_tools.call_error_to_string error));
  check Alcotest.bool "the account is not called ended" false (called_ended ());
  (match call_with_seconds_left (-60.) with
  | Error (Identity_tools.Precondition _), sent ->
      check (Alcotest.option str) "an ended token is not sent" None sent
  | Error error, _ ->
      Alcotest.failf "refused for another reason: %s" (Identity_tools.call_error_to_string error)
  | Ok _, _ -> Alcotest.fail "a call went out after the token had ended");
  check Alcotest.bool "the account needs a new login" true (called_ended ())

let test_a_transient_renewal_failure_is_marked_transient () =
  (* A network blip while renewing must not be reported as permanent: the token
     may still be good, and reporting it as deterministic tells the model the
     call can never work. *)
  let base_path = temp_base () in
  let provider = provider () in
  store_expiry ~base_path ~provider ~at:100.0;
  (match
     Projection.set_file_entry ~base_path ~keeper_name:"attaching-fixture"
       ~scope:Projection.Keeper_secret
       ~container_path:provider.Provider.refresh_token_file ~value:"the-refresh-token"
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not store a refresh token: %s" message);
  let discover ~mcp_url:_ =
    Error
      (Keeper_oauth_discovery.Transport
         { url = "https://auth.example.com"; detail = "connection refused" })
  in
  match
    Identity_tools.renew_if_needed ~attachment:(attachment ~base_path)
      ~token_post:never_token_post ~discover ~base_path
      ~keeper_name:"attaching-fixture"
      ~provider ~now:0.0 ~access_token:"about-to-expire" ()
  with
  | Error (Identity_tools.Renew_transient _) -> ()
  | Error (Identity_tools.Renew_permanent message) ->
    Alcotest.failf "a network blip was marked permanent: %s" message
  | Ok _ -> Alcotest.fail "a failed renewal handed back a token as if it worked"

let check_a_401_is_cleared_by_one_reactive_refresh ~proactive () =
  (* A provider that issues no expiry never renews proactively, so a token it
     rejects with 401 is the only signal to spend the refresh token. The call
     must refresh once and retry, not fail with "attach it again" while a
     spendable refresh token sits unused. *)
  let base_path = temp_base () in
  let provider = provider () in
  let keeper_name = "attaching-fixture" in
  if proactive then store_expiry ~base_path ~provider ~at:100.;
  (match
     Projection.set_env_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret
       ~name:provider.Provider.access_token_env ~value:"stale-token"
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not store an access token: %s" message);
  (match
     Projection.set_file_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret
       ~container_path:provider.Provider.refresh_token_file ~value:"the-refresh-token"
   with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not store a refresh token: %s" message);
  bind_registered_client ~base_path ~provider ~client_id:"client-abc" ();
  (* The endpoint accepts only the refreshed token; the stale one is a 401. *)
  let mcp_post ~url:_ ~headers ~body =
    let authorized =
      List.assoc_opt "Authorization" headers = Some "Bearer the-new-one"
    in
    if not authorized then
      Ok
        { Masc_http_client.status = 401;
          headers = [ ("content-type", "application/json") ];
          body = {|{"error":"invalid_token"}|} }
    else if Str.string_match (Str.regexp ".*initialize") body 0 then
      Ok
        { Masc_http_client.status = 200;
          headers = [ ("content-type", "application/json") ];
          body =
            Printf.sprintf
              {|{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":%S,"capabilities":{}}}|}
              Mcp_transport_protocol.default_protocol_version }
    else
      Ok
        { Masc_http_client.status = 200;
          headers = [ ("content-type", "application/json") ];
          body =
            {|{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"PK-1"}]}}|}
        }
  in
  let mcp_post : Mcp_client.post =
    { deadline_s = 60.; send = (fun ~deadline:_ -> mcp_post) }
  in
  let renewals = ref 0 in
  let token_post ~url:_ ~headers:_ ~body:_ =
    incr renewals;
    let access_token = if proactive && !renewals=1 then "proactively-renewed" else "the-new-one" in
    Ok (200, Printf.sprintf
      {|{"access_token":%S,"refresh_token":"rotated","expires_in":28800}|} access_token)
  in
  let discover ~mcp_url:_ =
    Ok
      {
        Keeper_oauth_discovery.resource = "https://mcp.example.com/v1/mcp";
        issuer = "https://auth.example.com";
        authorize_url = https "https://auth.example.com/authorize";
        token_url = https "https://auth.example.com/oauth/token";
        registration_url = Not_offered;
        revocation_endpoint = Not_offered;
        scopes_supported = [];
        token_endpoint_auth_methods_supported = [];
        iss_parameter_supported = false;
        supports_public_cimd = false;
        supports_pkce_s256 = true;
      }
  in
  match
    Identity_tools.run_call ~account:Keeper_oauth_account.default
      ~transports:{ Identity_tools.mcp_post; token_post; discover; endpoint_post = never_endpoint_post }
      ~config:(Masc.Workspace.default_config base_path) ~keeper_name
      ~provider ~remote_name:"getJiraIssue" ~arguments:(`Assoc []) ()
  with
  | Ok result ->
    check str "the retry with the refreshed token succeeded" "PK-1"
      result.Mcp_client.text;
    check Alcotest.int "only the admitted refreshes ran" (if proactive then 2 else 1) !renewals
  | Error _ -> Alcotest.fail "a 401 a refresh could clear was not retried"

let test_a_401_is_cleared_by_one_reactive_refresh () =
  check_a_401_is_cleared_by_one_reactive_refresh ~proactive:false ()

let test_reactive_refresh_uses_the_proactive_credential_revision () =
  check_a_401_is_cleared_by_one_reactive_refresh ~proactive:true ()

let test_check_one_catalog_without_publishing () =
  let base_path = temp_base () and keeper_name = "probe-fixture" in
  let config = switch_config base_path and provider = provider () in
  let provider_id = provider.Provider.id in
  let account = Result.get_ok (Keeper_oauth_account.of_string "work") in
  let pending = Keeper_oauth_pending.for_base_path base_path in
  let attachment = Keeper_oauth_pending.capture_attachment pending ~keeper:keeper_name ~provider_id ~account in
  let probe ?(admitted=fun () -> true) post =
    Identity_tools.check_catalog ~attachment ~transports:(transports_of_post post)
      ~config ~provider ~admitted ~now:(fun () -> 1000.) () in
  (* A catalog and credential exist under the default name only. *)
  write_catalog ~base_path ~keeper_name [tool "defaultOnly"];
  let set_token name value =
    match Projection.set_env_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret ~name ~value with
    | Ok () -> () | Error problem -> Alcotest.fail problem in
  set_token provider.access_token_env "default-fixture";
  check Alcotest.bool "no fallback to default" true (probe never_post = Error Identity_tools.Check_unattached);
  let saved : Identity_tools.catalog = {
    provider_id; provider_label = provider.label; discovered_at = 100.;
    tools = [tool "common"; tool "old"] } in
  let publication = Option.get (Keeper_oauth_pending.begin_catalog attachment) in
  check Alcotest.bool "fixture publication" true
    (Identity_tools.save ~publication saved = Keeper_oauth_pending.Published ());
  check Alcotest.bool "no fallback to default credential" true
    (probe never_post = Error Identity_tools.Check_credential);
  let places = Provider.places provider ~account in
  set_token places.token_env "named-fixture";
  set_token places.expiry_env "1000";
  check Alcotest.bool "no request or renewal for an expired account" true
    (probe never_post = Error Identity_tools.Check_expired);
  set_token places.expiry_env "2000";
  let version = Keeper_oauth_pending.observe_catalog attachment in
  let post, lists, calls = catalog_listing_transport ["common";"new"] in
  let selected ~url ~headers ~body =
    check (Alcotest.option str) "selected projected account" (Some "Bearer named-fixture")
      (List.assoc_opt "authorization" (List.map (fun (k,v) -> String.lowercase_ascii k,v) headers));
    post ~url ~headers ~body in
  let result = Result.get_ok (probe selected) in
  check str "reports negotiated protocol" Mcp_transport_protocol.default_protocol_version result.protocol;
  check (Alcotest.list Alcotest.int) "same count can hide different tools" [2;2;1;1]
    [result.stored; result.live; result.added; result.removed];
  check Alcotest.int "one tools/list" 1 !lists;
  check Alcotest.int "no tools/call" 0 !calls;
  check Alcotest.bool "does not supersede a concurrent reader" true
    (Option.is_some (Keeper_oauth_pending.begin_catalog_if_unchanged version));
  let read () = Identity_tools.load ~base_path ~keeper_name ~provider_id ~account in
  check Alcotest.bool "saved snapshot unchanged" true (read () = Ok (Some saved));
  let sent = ref [] in
  let modern ~url:_ ~headers:_ ~body =
    let request = Yojson.Safe.from_string body in
    let meth = Yojson.Safe.Util.member "method" request in
    sent := meth :: !sent;
    let result = match meth with
      | `String "server/discover" ->
          ["supportedVersions", `List [`String Mcp_transport_protocol.protocol_version_2026_07_28];
           "capabilities", `Assoc ["tools", `Assoc []]]
      | `String "tools/list" ->
          let cursor = Yojson.Safe.Util.(member "params" request |> member "cursor") in
          (match cursor with
           | `Null -> ["tools", `List []; "nextCursor", `String "second"]
           | `String "second" -> ["tools", `List []]
           | _ -> Alcotest.fail "invalid next page")
      | _ -> Alcotest.fail "catalog check left discovery" in
    let answer = `Assoc ["jsonrpc", `String "2.0"; "id", Yojson.Safe.Util.member "id" request;
                         "result", `Assoc (("resultType", `String "complete") :: result)] in
    Ok {Masc_http_client.status=200;headers=["content-type","application/json"];
        body=Yojson.Safe.to_string answer} in
  let empty = Result.get_ok (probe modern) in
  check Alcotest.bool "both pages, no call" true
    (List.rev !sent = [`String "server/discover"; `String "tools/list"; `String "tools/list"]);
  check Alcotest.int "a complete empty list is reachable" 0 empty.live;
  check Alcotest.int "tools absent from the live set" 2 empty.removed;
  let denied ~url:_ ~headers:_ ~body:_ =
    Ok { Masc_http_client.status=401; headers=[]; body="rejected" } in
  (match probe denied with
   | Error (Identity_tools.Check_protocol (Mcp_client.Unauthorized _)) -> ()
   | _ -> Alcotest.fail "authentication refusal must not renew or use the saved catalog");
  let off enabled =
    match Switch.set config ~actor:"switch-test" ~keeper_name ~provider_id ~enabled with
    | Ok () -> () | Error detail -> Alcotest.fail detail in
  off false;
  check Alcotest.bool "operator disabled" true (probe never_post = Error Identity_tools.Check_disabled);
  off true;
  let admitted = ref true and sent = ref 0 in
  let lose_authority ~url ~headers ~body =
    incr sent; admitted := false; post ~url ~headers ~body in
  check Alcotest.bool "recheck before next request" true
    (probe ~admitted:(fun () -> !admitted) lose_authority = Error Identity_tools.Check_changed);
  check Alcotest.int "handshake stops here" 1 !sent;
  let replace_on_last_page ~url ~headers ~body =
    let answer = post ~url ~headers ~body in
    if Yojson.Safe.Util.member "method" (Yojson.Safe.from_string body) = `String "tools/list" then
      set_token (Provider.places provider ~account).token_env "replacement-fixture";
    answer in
  check Alcotest.bool "late list cannot verify the replacement login" true
    (probe replace_on_last_page = Error Identity_tools.Check_changed);
  let listed = ref false in
  let last_page ~url ~headers ~body =
    let answer = post ~url ~headers ~body in
    listed := Yojson.Safe.Util.member "method" (Yojson.Safe.from_string body) = `String "tools/list";
    answer in
  let replacement = { saved with tools = [tool "common"; tool "renamed"] } in
  let admission () =
    if !listed then (
      listed := false;
      let publication = Option.get (Keeper_oauth_pending.begin_catalog attachment) in
      check Alcotest.bool "concurrent publisher" true
        (Identity_tools.save ~publication replacement = Keeper_oauth_pending.Published ()));
    true in
  check Alcotest.bool "catalog changed during final authority check" true
    (probe ~admitted:admission last_page = Error Identity_tools.Check_changed);
  check Alcotest.bool "replacement survives" true
    (Identity_tools.load ~base_path ~keeper_name ~provider_id ~account = Ok (Some replacement));
  let revoke ~url ~headers ~body =
    let answer = post ~url ~headers ~body in
    if Yojson.Safe.Util.member "method" (Yojson.Safe.from_string body) = `String "tools/list" then
      ignore (Keeper_oauth_pending.retire_scope pending ~keeper:keeper_name ~provider_id ~account
        ~local_delete:(fun () -> Ok ()) : (unit, string) result);
    answer in
  check Alcotest.bool "disconnected while awaiting answer" true (probe revoke = Error Identity_tools.Check_changed)

let test_check_stops_at_github_relogin () =
  let base_path = temp_base () and keeper_name = "probe-github" in
  let config = switch_config base_path and provider = github_provider () in
  let provider_id = provider.Provider.id in
  let attachment = Keeper_oauth_pending.capture_attachment (Keeper_oauth_pending.for_base_path base_path)
      ~keeper:keeper_name ~provider_id ~account:Keeper_oauth_account.default in
  let publication = Option.get (Keeper_oauth_pending.begin_catalog attachment) in
  let catalog : Identity_tools.catalog =
    { provider_id; provider_label=provider.label; discovered_at=11.; tools=[tool "list_issues"] } in
  check Alcotest.bool "attached GitHub" true
    (Identity_tools.save ~publication catalog = Keeper_oauth_pending.Published ());
  write_gh_identity ~base_path ~keeper_name "gho_first";
  let normal, _, _ = catalog_listing_transport ["list_issues"] and packets = ref 0 in
  let replace ~url ~headers ~body =
    incr packets;
    let response = normal ~url ~headers ~body in
    write_gh_identity ~base_path ~keeper_name "gho_second";
    response in
  let result = Identity_tools.check_catalog ~attachment ~transports:(transports_of_post replace)
      ~config ~provider ~admitted:(fun () -> true) ~now:(fun () -> 1000.) () in
  check Alcotest.bool "a CLI relogin is not an OAuth publication" true
    (Keeper_oauth_pending.attachment_current attachment);
  check Alcotest.bool "reject a superseded GitHub result" true (result = Error Identity_tools.Check_changed);
  check Alcotest.int "no next request on the old login" 1 !packets

let test_attachment_checks_the_bearer_and_rechecks_publication () =
  let base_path = temp_base () and keeper_name = "attach-github" in
  let config = switch_config base_path and provider = github_provider () in
  let provider_id = provider.Provider.id and account = Keeper_oauth_account.default in
  let script = Filename.concat base_path "gh" in
  Out_channel.with_open_text script (fun ch -> output_string ch
    {|#!/bin/sh
set -eu
[ "$1" = api ] && [ "$2" = --hostname ] && [ "$3" = github.com ] || exit 2
case "$GH_TOKEN" in
  gho_first) echo reader ;;
  gho_second) echo other ;;
  *) exit 1 ;;
esac
|});
  Unix.chmod script 0o700;
  let old = Sys.getenv "PATH" in
  Unix.putenv "PATH" (base_path ^ ":" ^ old);
  Fun.protect ~finally:(fun () -> Unix.putenv "PATH" old) (fun () ->
    let expected : Masc.Keeper_github_login_lane.account =
      { host = "github.com"; login = "reader" } in
    let refresh ~now github_account post =
      let attachment = Keeper_oauth_pending.capture_attachment
          (Keeper_oauth_pending.for_base_path base_path) ~keeper:keeper_name ~provider_id ~account in
      Identity_tools.refresh ~github_account ~attachment ~transports:(transports_of_post post)
        ~config ~keeper_name ~provider ~now ()
    in
    let normal, _, _ = catalog_listing_transport ["list_issues"] in
    write_gh_identity ~base_path ~keeper_name "gho_first";
    (match refresh ~now:1. expected normal with
     | Ok _ -> ()
     | Error detail -> Alcotest.fail detail);
    check Alcotest.bool "mismatched host refused before MCP" true
      (Result.is_error (refresh ~now:2. { expected with host = "elsewhere.invalid" } never_post));
    write_gh_identity ~base_path ~keeper_name "gho_second";
    check Alcotest.bool "login changed after the dashboard read" true
      (Result.is_error (refresh ~now:3. expected never_post));
    write_gh_identity ~base_path ~keeper_name "gho_first";
    let switched = ref false in
    let change_on_list ~url ~headers ~body =
      let response = normal ~url ~headers ~body in
      if Yojson.Safe.Util.member "method" (Yojson.Safe.from_string body) = `String "tools/list"
      then (
        switched := true;
        write_gh_identity ~base_path ~keeper_name "gho_second");
      response
    in
    check Alcotest.bool "login changed while the last page was in flight" true
      (Result.is_error (refresh ~now:4. expected change_on_list));
    check Alcotest.bool "the listing actually reached the switch" true !switched;
    match Identity_tools.load ~base_path ~keeper_name ~provider_id ~account with
    | Ok (Some catalog) ->
      check (Alcotest.float 0.) "original catalog survived" 1. catalog.discovered_at
    | Ok None | Error _ -> Alcotest.fail "lost the checked catalog")
;;

let test_catalog_discovery_cannot_reattach_after_disconnect () =
  let base_path = temp_base () in
  let keeper_name = "attaching-fixture" in
  let provider = provider () in
  (match Projection.set_env_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret
           ~name:provider.access_token_env ~value:"fixture-access" with
   | Ok () -> ()
   | Error message -> Alcotest.fail message);
  write_catalog ~base_path ~keeper_name [tool "getJiraIssue"];
  let initial = attachment ~base_path in
  let normal_post, _ = recording_transport () in
  let mcp_post ~url ~headers ~body =
    if Yojson.Safe.Util.member "method" (Yojson.Safe.from_string body) = `String "tools/list" then (
      (match detach_local ~account:Keeper_oauth_account.default ~base_path ~keeper_name ~provider ~revoke:false with
       | Ok _ -> ()
       | Error message -> Alcotest.fail message);
      Ok {Masc_http_client.status=200;headers=["content-type", "application/json"];
          body=echo_request_id body {|{"jsonrpc":"2.0","id":1,"result":{"tools":[]}}|}})
    else normal_post ~url ~headers ~body
  in
  let mcp_post : Mcp_client.post =
    { deadline_s = 60.; send = (fun ~deadline:_ -> mcp_post) }
  in
  let transports =
    { Identity_tools.mcp_post
    ; token_post = never_token_post
    ; discover = never_discover
    ; endpoint_post = never_endpoint_post
    }
  in
  (match Identity_tools.refresh ~attachment:initial ~transports
           ~config:(Masc.Workspace.default_config base_path) ~keeper_name ~provider ~now:1. () with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "late discovery reported a published catalog");
  (match Identity_tools.load ~account:Keeper_oauth_account.default ~base_path ~keeper_name ~provider_id:provider.id with
   | Ok None -> ()
   | Ok (Some _) -> Alcotest.fail "late discovery restored the detached catalog"
   | Error message -> Alcotest.fail message);
  check Alcotest.bool "the earlier attachment remains retired" false
    (Keeper_oauth_pending.attachment_current initial)

let test_renewal_cannot_restore_detached_credentials () =
  let base_path = temp_base () in
  let keeper_name = "attaching-fixture" in
  let provider = provider () in
  let require = function Ok value -> value | Error message -> Alcotest.fail message in
  store_expiry ~base_path ~provider ~at:100.;
  Projection.set_env_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret
    ~name:provider.access_token_env ~value:"fixture-access" |> require;
  Projection.set_file_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret
    ~container_path:provider.refresh_token_file ~value:"fixture-refresh" |> require;
  bind_registered_client ~base_path ~provider ~client_id:"fixture-client" ();
  let discover ~mcp_url:_ = Ok {
    Keeper_oauth_discovery.resource="https://mcp.example.com";
    issuer="https://auth.example.com";authorize_url=https "https://auth.example.com/authorize";
    token_url=https "https://auth.example.com/token";registration_url=Not_offered;revocation_endpoint=Not_offered;
    scopes_supported=[];token_endpoint_auth_methods_supported=[];iss_parameter_supported=false;
    supports_public_cimd=false;supports_pkce_s256=true} in
  let token_post ~url:_ ~headers:_ ~body:_ =
    ignore (detach_local ~account:Keeper_oauth_account.default ~base_path ~keeper_name ~provider ~revoke:false |> require);
    Ok (200, {|{"access_token":"late-access","refresh_token":"late-refresh","expires_in":3600}|}) in
  (match Identity_tools.renew_if_needed ~attachment:(attachment ~base_path)
           ~token_post ~discover ~base_path ~keeper_name ~provider ~now:0.
           ~access_token:"fixture-access" () with
   | Error (Identity_tools.Renew_permanent _) -> ()
   | Error (Identity_tools.Renew_transient _) -> Alcotest.fail "retired publication became a network retry"
   | Ok _ -> Alcotest.fail "late renewal restored detached credentials");
  check (Alcotest.result (Alcotest.option str) str) "refresh token stays absent" (Ok None)
    (Projection.read_file_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret
       ~container_path:provider.refresh_token_file);
  match Projection.local_env_for_keeper ~host_env:[||] ~base_path ~keeper_name () with
  | Error message -> Alcotest.fail message
  | Ok None -> ()
  | Ok (Some entries) -> check Alcotest.bool "access token stays absent" false
      (Array.exists (String.starts_with ~prefix:(provider.access_token_env ^ "=")) entries)

let test_post_send_401_does_not_refresh_and_repeat () =
  let base_path = temp_base () in
  let keeper_name = "attaching-fixture" in
  let provider = provider () in
  (match Projection.set_env_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret
           ~name:provider.Provider.access_token_env ~value:"active-token" with
   | Ok () -> ()
   | Error message -> Alcotest.fail message);
  let calls = ref 0 in
  let mcp_post ~url:_ ~headers:_ ~body =
    let request = Yojson.Safe.from_string body in
    let method_ = Yojson.Safe.Util.member "method" request in
    if method_ = `String "tools/call" then (
      incr calls;
      Ok { Masc_http_client.status = 401; headers = []; body = "{}" })
    else if method_ = `String "initialize" then
      Ok { Masc_http_client.status = 200; headers = [ "content-type", "application/json" ];
           body = Printf.sprintf
             {|{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":%S,"capabilities":{}}}|}
             Mcp_transport_protocol.default_protocol_version }
    else if method_ = `String "server/discover" then
      Ok { Masc_http_client.status = 200; headers = [ "content-type", "application/json" ];
           body = {|{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"not found"}}|} }
    else Ok { Masc_http_client.status = 200; headers = [ "content-type", "application/json" ]; body = "{}" }
  in
  let mcp_post : Mcp_client.post =
    { deadline_s = 60.; send = (fun ~deadline:_ -> mcp_post) }
  in
  let token_post ~url:_ ~headers:_ ~body:_ = Alcotest.fail "post-send 401 triggered token refresh" in
  let discover ~mcp_url:_ = Alcotest.fail "post-send 401 triggered OAuth discovery" in
  (match Identity_tools.run_call ~account:Keeper_oauth_account.default
           ~transports:{ Identity_tools.mcp_post; token_post; discover; endpoint_post = never_endpoint_post }
           ~config:(Masc.Workspace.default_config base_path) ~keeper_name ~provider
           ~remote_name:"getJiraIssue" ~arguments:(`Assoc []) () with
   | Error (Identity_tools.Mcp { phase = Identity_tools.Tool_call; error = Mcp_client.Unauthorized _; _ } as error) ->
     check Alcotest.bool "effect remains unknown" true
       (Identity_tools.effect_disposition_of_call_error error = Tool_result.Effect_outcome_unknown)
   | Error error -> Alcotest.failf "wrong error: %s" (Identity_tools.call_error_to_string error)
   | Ok _ -> Alcotest.fail "post-send 401 became success");
  check Alcotest.int "tool request was sent only once" 1 !calls

(* An isolated owner for the model view and any raw reply artifacts. *)
let small_answer_view answer =
  let retained = ref [] in
  Identity_tools.tool_result_of_call ~base_path:(temp_base ())
    ~retain_artifacts:(fun roots -> retained := roots)
    ~accepts_image_input:false ~inline_ceiling_bytes:Common.max_tool_result_wire_bytes answer
  |> fun projection -> projection.Identity_tools.tool_result

let test_images_survive_only_successful_projection () =
  let encoded = "c2hhcmVkIGJ5dGVz" in
  let image = `Assoc [ "type", `String "image"; "data", `String encoded
                     ; "mimeType", `String "image/png" ] in
  let project ~is_error ~accepts_image_input content =
    let reply : Mcp_client.tool_result =
      { is_error; text = ""; content = `List content; contract = Mcp_output_contract.empty; structured_content = None } in
    Identity_tools.tool_result_of_call ~base_path:(temp_base ())
      ~retain_artifacts:ignore ~accepts_image_input
      ~inline_ceiling_bytes:Common.max_tool_result_wire_bytes (Ok reply)
  in
  List.iter (fun accepts_image_input ->
    let view = project ~is_error:false ~accepts_image_input [ image ] in
    (match view.tool_result, view.shared_images with
     | Ok _, [ shared ] ->
       check Alcotest.string "same bytes for either model capability" encoded shared.encoded
     | _ -> Alcotest.fail "successful image projection lost");
    let failed = project ~is_error:true ~accepts_image_input [ image ] in
    let malformed = project ~is_error:false ~accepts_image_input [ image; `Null ] in
    List.iter (fun (p : Identity_tools.call_projection) ->
      check Alcotest.bool "no display images on failure" true
        (Result.is_error p.tool_result && p.shared_images = [])) [ failed; malformed ])
    [ true; false ]

let test_tool_error_does_not_authorize_retry () =
  let private_text = `Assoc ["type",`String "text"; "text",`String "private detail";
                             "annotations",`Assoc ["audience",`List [`String "assistant"]]] in
  let structured = `Assoc ["password",`String "private-secret"] in
  let reply : Mcp_client.tool_result =
    { is_error=true; text=""; contract=Mcp_output_contract.empty; structured_content=Some structured;
      content=`List [`Assoc ["type",`String "text";"text",`String "summary"]; private_text] } in
  let projection = Identity_tools.tool_result_of_call ~base_path:(temp_base ())
      ~retain_artifacts:ignore ~accepts_image_input:false
      ~inline_ceiling_bytes:Common.max_tool_result_wire_bytes (Ok reply) in
  (match projection.tool_result with
   | Error error ->
     let message = error.Agent_core.Types.message in
     check Alcotest.bool "the model keeps the assistant-only hint" true
       (String.starts_with ~prefix:"summary\nprivate detail\n" message);
     check Alcotest.bool "observations mask before writing failure previews" true
       (String.starts_with ~prefix:"summary\n[REDACTED]\nstructuredContent: {\"password\":\"[REDACTED]\"}\n"
          (Masc.Keeper_mcp_view.observed_text ~recorded:message projection.shared_view))
   | Ok _ -> Alcotest.fail "a mixed tool error became success");
  let result : Mcp_client.tool_result =
    { is_error = true; text = "provider failed"; content = `List []; contract = Mcp_output_contract.empty; structured_content = None }
  in
  match small_answer_view (Ok result) with
  | Error error ->
    check Alcotest.bool "a partial external effect cannot be excluded" false
      error.Agent_core.Types.recoverable
  | Ok _ -> Alcotest.fail "a tool-reported error became success"

let test_preflight_failure_proves_tool_was_not_sent () =
  let error =
    Identity_tools.Mcp
      { phase = Identity_tools.Tool_call
      ; error = Mcp_client.Before_tool_call Mcp_client.Tool_schema_changed
      ; credential = Identity_tools.This_host }
  in
  check Alcotest.bool "preflight proves no tool request" true
    (Identity_tools.effect_disposition_of_call_error error = Tool_result.Proven_pre_effect);
  match small_answer_view (Error error) with
  | Error result ->
    check Alcotest.bool "catalog drift requires a new decision" false result.Agent_core.Types.recoverable;
    check Alcotest.string "catalog refusal detail"
      ("the tool request was not sent: the tool schema changed since approval "
       ^ "(input schema or read-only status). Refresh the service catalog and authorize a new request.")
      result.Agent_core.Types.message
  | Ok _ -> Alcotest.fail "catalog drift became success"

let test_interrupted_input_never_authorizes_replay () =
  List.iter (fun reason ->
    let error = Identity_tools.Input_stopped reason in
    check Alcotest.bool "first call was sent" true
      (Identity_tools.effect_disposition_of_call_error error = Tool_result.Effect_outcome_unknown);
    match small_answer_view (Error error) with
    | Error result -> check Alcotest.bool "do not send the original again" false result.Agent_core.Types.recoverable
    | Ok _ -> Alcotest.fail "input interruption became a completed operation")
    Mcp_client_input.[Expired; Superseded; Unsupported; Unanswered; Schema_changed; Tool_removed; Continuation_failed]

let test_post_send_errors_do_not_prove_no_effect () =
  List.iter (fun error ->
    let call_error =
      Identity_tools.Mcp { phase = Identity_tools.Tool_call; error; credential = Identity_tools.This_host }
    in
    check Alcotest.bool "post-send response leaves effect unknown" true
      (Identity_tools.effect_disposition_of_call_error call_error = Tool_result.Effect_outcome_unknown);
    match small_answer_view (Error call_error) with
    | Error result -> check Alcotest.bool "do not offer an automatic retry" false result.Agent_core.Types.recoverable
    | Ok _ -> Alcotest.fail "remote error became success")
    [ Mcp_client.Unauthorized { resource_metadata = None }
    ; Mcp_client.Rpc
        { code = -32601
        ; message = Mcp_client.Server_text.of_string "method not found"
        ; data = None
        ; http_status = None
        } ]

(* A Remote_ssh Keeper's post says when its request did not leave the
   endpoint. Both kinds prove no effect; only [Unsent] is worth trying again
   before someone fixes the endpoint. The catalog read inside [call_tool]
   reaches the model as [Before_tool_call] and keeps that split. *)
let test_a_request_the_post_did_not_send_proves_no_effect () =
  let endpoint_fault = "endpoint login-box: the endpoint's GitHub login is missing or expired" in
  let endpoint_deadline = "endpoint login-box: the MCP deadline left no time to start the request" in
  List.iter (fun (phase, error, retry) ->
    let call_error =
      Identity_tools.Mcp { phase; error; credential = Identity_tools.Keeper_endpoint }
    in
    let named = Mcp_client.error_to_string error in
    check Alcotest.bool (named ^ ": the post proves no request") true
      (Identity_tools.effect_disposition_of_call_error call_error = Tool_result.Proven_pre_effect);
    match small_answer_view (Error call_error) with
    | Error result ->
      check Alcotest.bool (named ^ ": a retry is offered only when it can work") retry
        result.Agent_core.Types.recoverable;
      check Alcotest.string (named ^ ": the model reads why") named result.Agent_core.Types.message
    | Ok _ -> Alcotest.failf "%s: a request that never left became success" named)
    [ Identity_tools.Session_open, Mcp_client.Unsendable endpoint_fault, false
    ; Identity_tools.Tool_call, Mcp_client.Unsendable endpoint_fault, false
    ; Identity_tools.Tool_call, Mcp_client.Unsent endpoint_deadline, true
    ; Identity_tools.Tool_call, Mcp_client.Before_tool_call (Mcp_client.Unsendable endpoint_fault), false
    ; Identity_tools.Tool_call, Mcp_client.Before_tool_call (Mcp_client.Unsent endpoint_deadline), true ]

let test_insufficient_scope_reports_reattach_and_preserves_effect_proof () =
  let scope_err ?required_scope () =
    Mcp_client.Http
      { status = 403
      ; body = Mcp_client.Server_text.of_string {|{"error":"insufficient_scope"}|}
      ; www_authenticate = [ {|Bearer error="insufficient_scope"|} ]
      ; bearer_error = Some "insufficient_scope"
      ; required_scope
      ; resource_metadata = None
      }
  in
  let has_substring ~needle haystack =
    match Str.search_forward (Str.regexp_string needle) haystack 0 with
    | _ -> true
    | exception Not_found -> false
  in
  let session_err =
    Identity_tools.Mcp
      { phase = Identity_tools.Session_open
      ; error = scope_err ~required_scope:"read:jira:agent-interface" ()
      ; credential = Identity_tools.This_host
      }
  in
  check Alcotest.bool "session 403 insufficient_scope proves no effect" true
    (Identity_tools.effect_disposition_of_call_error session_err = Tool_result.Proven_pre_effect);
  (match small_answer_view (Error session_err) with
   | Error result ->
     check Alcotest.bool "not retryable without re-attach" false result.Agent_core.Types.recoverable;
     check Alcotest.bool "deterministic error class" true
       (result.Agent_core.Types.error_class = Some Agent_core.Types.Deterministic);
     check Alcotest.bool "asks to attach again" true
       (has_substring ~needle:"attach it again" result.Agent_core.Types.message);
     check Alcotest.bool "names required scope" true
       (has_substring ~needle:"read:jira:agent-interface" result.Agent_core.Types.message)
   | Ok _ -> Alcotest.fail "insufficient_scope became success");
  let preflight_err =
    Identity_tools.Mcp
      { phase = Identity_tools.Tool_call
      ; error = Mcp_client.Before_tool_call (scope_err ~required_scope:"   " ())
      ; credential = Identity_tools.This_host
      }
  in
  check Alcotest.bool "preflight 403 insufficient_scope proves no effect" true
    (Identity_tools.effect_disposition_of_call_error preflight_err = Tool_result.Proven_pre_effect);
  (match small_answer_view (Error preflight_err) with
   | Error result ->
     check Alcotest.bool "preflight scope error not retryable" false result.Agent_core.Types.recoverable;
     check Alcotest.bool "preflight asks to attach again" true
       (has_substring ~needle:"attach it again" result.Agent_core.Types.message);
     check Alcotest.bool "blank scope omits empty parenthetical" false
       (has_substring ~needle:"required scope:" result.Agent_core.Types.message)
   | Ok _ -> Alcotest.fail "preflight insufficient_scope became success");
  let endpoint_err =
    Identity_tools.Mcp
      { phase = Identity_tools.Session_open
      ; error = scope_err ()
      ; credential = Identity_tools.Keeper_endpoint
      }
  in
  (match small_answer_view (Error endpoint_err) with
   | Error result ->
     check Alcotest.bool "endpoint scope error not retryable" false result.Agent_core.Types.recoverable;
     check Alcotest.bool "endpoint names remote login" true
       (has_substring ~needle:"log in again on that endpoint" result.Agent_core.Types.message)
   | Ok _ -> Alcotest.fail "endpoint insufficient_scope became success");
  let oversized_scope = String.make 200 's' in
  let oversized_err =
    Identity_tools.Mcp
      { phase = Identity_tools.Session_open
      ; error = scope_err ~required_scope:oversized_scope ()
      ; credential = Identity_tools.This_host
      }
  in
  let spilled =
    Identity_tools.tool_result_of_call ~base_path:(temp_base ())
      ~retain_artifacts:ignore ~accepts_image_input:false
      ~inline_ceiling_bytes:120 (Error oversized_err)
  in
  check Alcotest.bool "oversized required_scope spills to artifact" true
    (Option.is_some spilled.Identity_tools.model_artifact);
  (match spilled.Identity_tools.tool_result with
   | Error result ->
     check Alcotest.bool "spilled scope failure stays non-recoverable" false
       result.Agent_core.Types.recoverable;
     check Alcotest.bool "spilled preview keeps re-attach guidance" true
       (has_substring ~needle:"attach it again" result.Agent_core.Types.message)
   | Ok _ -> Alcotest.fail "oversized scope became success");
  let post_send_err =
    Identity_tools.Mcp
      { phase = Identity_tools.Tool_call
      ; error = scope_err ~required_scope:"write:jira:agent-interface" ()
      ; credential = Identity_tools.This_host
      }
  in
  check Alcotest.bool "post-send 403 leaves effect unknown" true
    (Identity_tools.effect_disposition_of_call_error post_send_err = Tool_result.Effect_outcome_unknown);
  (match small_answer_view (Error post_send_err) with
   | Error result ->
     check Alcotest.bool "post-send 403 not retryable" false result.Agent_core.Types.recoverable;
     check Alcotest.bool "post-send 403 error class is Unknown" true
       (result.Agent_core.Types.error_class = Some Agent_core.Types.Unknown);
     check Alcotest.bool "post-send 403 warns effect is unknown" true
       (has_substring ~needle:"whether it applied is unknown" result.Agent_core.Types.message);
     check Alcotest.bool "post-send 403 also asks to attach again" true
       (has_substring ~needle:"attach it again" result.Agent_core.Types.message);
     check Alcotest.bool "post-send 403 names required scope" true
       (has_substring ~needle:"write:jira:agent-interface" result.Agent_core.Types.message)
   | Ok _ -> Alcotest.fail "post-send 403 became success");
  let plain_forbidden =
    Identity_tools.Mcp
      { phase = Identity_tools.Session_open
      ; error =
          Mcp_client.Http
            { status = 403; body = Mcp_client.Server_text.of_string "forbidden"; www_authenticate = []; bearer_error = None
            ; required_scope = None; resource_metadata = None }
      ; credential = Identity_tools.This_host
      }
  in
  match small_answer_view (Error plain_forbidden) with
  | Error result ->
    check Alcotest.bool "plain 403 at Session_open keeps existing retryability" true
      result.Agent_core.Types.recoverable
  | Ok _ -> Alcotest.fail "plain 403 became success"

let catalog_watch_fixture () =
  let base_path = temp_base () and keeper_name = "acme-daycare" in
  let account = Keeper_oauth_account.default and provider = provider () in
  let provider_id = provider.Provider.id and config = switch_config base_path in
  write_catalog ~base_path ~keeper_name [tool "getJiraIssue"];
  project_token ~base_path;
  let now = ref 1786000000. in
  let selected = Keeper_oauth_pending.capture_attachment
      (Keeper_oauth_pending.for_base_path base_path) ~keeper:keeper_name ~provider_id ~account in
  let _,revision = Identity_tools.catalog_watch_selection ~config ~keeper_name ~provider ~account
      ~authorized:(fun () -> true) ~now:(fun () -> !now) |> Result.get_ok in
  let prepare ~authorized ~discovered_at ~send =
    Identity_tools.prepare_catalog_watch ~post:(transports_of_post send).mcp_post
      ~config ~keeper_name ~provider ~account ~authorized ~discovered_at ~revision ~now:(fun () -> !now) in
  let disable () = Switch.set config ~actor:"switch-test" ~keeper_name ~provider_id ~enabled:false |> Result.get_ok in
  let retire () =
    Keeper_oauth_pending.retire_scope (Keeper_oauth_pending.for_base_path base_path)
      ~keeper:keeper_name ~provider_id ~account ~local_delete:(fun () -> Ok ()) |> Result.get_ok in
  let rotate () =
    Projection.set_env_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret
      ~name:provider.access_token_env ~value:"replacement" |> Result.get_ok in
  let expires at =
    Projection.set_env_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret
      ~name:provider.expires_at_env ~value:(Printf.sprintf "%.0f" at) |> Result.get_ok in
  let republish () =
    match Keeper_oauth_pending.publish_renewal selected ~write:(fun () -> Ok ()) with
    | Published _ -> ()
    | Publication_superseded | Publication_failed _ -> Alcotest.fail "fixture renewal failed" in
  let restore () = project_token ~base_path in
  { Keeper_catalog_watch_cases.prepare; disable; retire; rotate; restore; expires; now; republish }

(* A reply too large to inline is stored and reaches the model as a marker.
   Until 2026-12-19 that marker was all the model had: a Keeper asked for
   screenshots of a Figma page, could not see where a 204 KB metadata reply
   began, and made 83 metadata calls in one turn. The model now also gets the
   beginning of the reply, as a text block of its own ahead of the marker.
   [content] stays the bare marker: it is what a person reads and what every
   marker reader recognises. *)
let test_a_stored_reply_gives_the_model_its_beginning_as_a_block () =
  let ceiling = 120 in
  let project ?(with_resource = false) text =
    let resource =
      `Assoc
        [ "type", `String "resource"
        ; "resource",
          `Assoc
            [ "uri", `String "file:///design/frame.bin"
            ; "mimeType", `String "application/octet-stream"
            ; "blob", `String "YmluYXJ5" ] ]
    in
    let reply : Mcp_client.tool_result =
      { is_error = false
      ; text = ""
      ; content =
          `List
            ( `Assoc [ "type", `String "text"; "text", `String text ]
            :: (if with_resource then [ resource ] else []) )
      ; contract = Mcp_output_contract.empty
      ; structured_content = None
      }
    in
    Identity_tools.tool_result_of_call ~base_path:(temp_base ())
      ~retain_artifacts:ignore ~accepts_image_input:false ~inline_ceiling_bytes:ceiling
      (Ok reply)
  in
  (* The first 4,095 bytes are ASCII and the next character is three bytes
     wide, so the cut at 4,096 falls inside a character and steps back. *)
  let tag = {|<frame id="1:2" name="표지">|} in
  let beginning = tag ^ String.make (4095 - String.length tag) 'a' in
  check Alcotest.int "the beginning ends one byte short of the limit" 4095 (String.length beginning);
  let text = beginning ^ String.concat "" (List.init 500 (fun _ -> "가")) in
  let check_stored label (projection : Identity_tools.call_projection) =
    check Alcotest.bool (label ^ ": the reply is stored") true
      (Option.is_some projection.Identity_tools.model_artifact);
    match projection.Identity_tools.tool_result with
    | Error _ -> Alcotest.fail (label ^ ": a large successful reply became failure")
    | Ok (result : Agent_core.Types.tool_output) ->
      check Alcotest.bool (label ^ ": content is one marker and nothing else") true
        (String.starts_with ~prefix:"[masc:blob sha256=" result.Agent_core.Types.content
         && not (String.contains result.Agent_core.Types.content '\n'));
      (match result.Agent_core.Types.content_blocks with
       | Some [ Agent_core.Llm_provider.Types.Text head; Agent_core.Llm_provider.Types.Text marker ] ->
         check str (label ^ ": the first block is the beginning of the reply") beginning head;
         check str (label ^ ": the second block is the marker that is content")
           result.Agent_core.Types.content marker
       | Some _ | None ->
         Alcotest.fail (label ^ ": the model gets two text blocks, the beginning then the marker"));
      result
  in
  let projection = project text in
  let result = check_stored "text only" projection in
  (* What a person reads is [content] under the view: still a marker, and
     not one byte of the reply's beginning. *)
  let observed =
    Masc.Keeper_mcp_view.observed_text ~recorded:result.Agent_core.Types.content
      projection.Identity_tools.shared_view
  in
  let holds hay needle =
    let needle_length = String.length needle and hay_length = String.length hay in
    let rec loop i =
      i + needle_length <= hay_length
      && (String.sub hay i needle_length = needle || loop (i + 1))
    in
    loop 0
  in
  check Alcotest.bool "a person's text is still a marker" true
    (String.starts_with ~prefix:"[masc:blob sha256=" observed);
  check Alcotest.bool "a person's text holds none of the reply's beginning" false
    (holds observed beginning);
  ignore (check_stored "with a resource" (project ~with_resource:true text))
;;

let () =
  Alcotest.run "keeper_identity_tools"
    [ Keeper_catalog_watch_cases.cases catalog_watch_fixture;
      ( "the on/off switch",
        [ Alcotest.test_case "turns offer one schema for one definition" `Quick
            test_turns_offer_one_schema_for_one_definition;
          Alcotest.test_case "no switch file means everything on" `Quick
            test_no_switch_file_means_everything_on;
          Alcotest.test_case "a thrown switch takes the tools out of the turn"
            `Quick test_a_thrown_switch_takes_the_tools_out_of_the_turn;
          Alcotest.test_case "setting the state it already has writes nothing"
            `Quick test_setting_the_state_it_already_has_writes_nothing;
          Alcotest.test_case "concurrent switches keep both rows" `Quick
            test_concurrent_switches_keep_both_rows;
          Alcotest.test_case "an unreadable switch store offers nothing" `Quick
            test_an_unreadable_switch_store_offers_nothing;
        ] );
      ( "the written catalog",
        [ Alcotest.test_case "never attached is not an error" `Quick
            test_never_attached_is_not_an_error;
          Alcotest.test_case "an unreadable catalog is not no tools" `Quick
            test_an_unreadable_catalog_is_not_no_tools;
          Alcotest.test_case "a written catalog comes back" `Quick
            test_a_written_catalog_comes_back;
          Alcotest.test_case "ambiguous saved tool name" `Quick test_ambiguous_saved_catalog;
          Alcotest.test_case "a real-sized token is storable" `Quick
            test_a_real_sized_token_is_storable;
          Alcotest.test_case "a real-sized token survives the projection"
            `Quick test_a_real_sized_token_survives_the_projection;
          Alcotest.test_case "catalog discovery cannot reattach after disconnect" `Quick
            test_catalog_discovery_cannot_reattach_after_disconnect;
        ] );
      ( "renewal",
        [ Alcotest.test_case "a fresh token is left alone" `Quick
            test_a_fresh_token_is_left_alone;
          Alcotest.test_case "no stored expiry renews nothing" `Quick
            test_no_stored_expiry_renews_nothing;
          Alcotest.test_case "an expiring token is exchanged and stored" `Quick
            test_an_expiring_token_is_exchanged_and_stored;
          Alcotest.test_case "concurrent Eio renewals coalesce to single-flight" `Quick
            test_concurrent_eio_renewals_coalesce_to_single_flight;
          Alcotest.test_case "a transient renewal failure is marked transient"
            `Quick test_a_transient_renewal_failure_is_marked_transient;
          Alcotest.test_case "a 401 is cleared by one reactive refresh" `Quick
            test_a_401_is_cleared_by_one_reactive_refresh;
          Alcotest.test_case "reactive refresh uses the proactive credential revision" `Quick
            test_reactive_refresh_uses_the_proactive_credential_revision;
          Alcotest.test_case "renewal cannot restore detached credentials" `Quick
            test_renewal_cannot_restore_detached_credentials;
          Alcotest.test_case "no record of the login's client asks for a new login" `Quick
            test_a_renewal_with_no_record_of_its_client_asks_for_a_new_login;
          Alcotest.test_case "an ended login is marked until it is replaced" `Quick
            test_an_ended_login_is_marked_until_it_is_replaced;
          Alcotest.test_case "a login without a refresh token works until its token ends" `Quick
            test_a_login_without_a_refresh_token_works_until_its_token_ends;
          Alcotest.test_case "renewal fails closed when discovered issuer changes" `Quick
            test_renewal_refuses_when_discovered_issuer_changes;
          Alcotest.test_case "post-send 401 does not repeat" `Quick
            test_post_send_401_does_not_refresh_and_repeat;
        ] );
      ( "the approval policy",
        [ Alcotest.test_case "the policy can place an attached tool" `Quick
            test_the_policy_can_place_an_attached_tool;
          Alcotest.test_case "a read-only hint still reaches the Gate" `Quick
            test_a_read_only_hint_still_reaches_the_gate;
          Alcotest.test_case "a writing tool belongs to the durable Gate"
            `Quick test_a_writing_tool_belongs_to_the_durable_gate;
          Alcotest.test_case "a declared read is not a write" `Quick
            test_a_declared_read_is_not_a_write;
          Alcotest.test_case "silence is not permission" `Quick
            test_silence_is_not_permission;
          Alcotest.test_case "a name from no service stays unknown" `Quick
            test_a_name_from_no_service_stays_unknown;
      Alcotest.test_case "turn declarations are isolated" `Quick test_turn_declarations_are_isolated;
        ] );
      ( "the tool surface",
        [ Alcotest.test_case "names are namespaced by provider" `Quick
            test_names_are_namespaced_by_provider;
          Alcotest.test_case "a schema that cannot be projected is reported"
            `Quick test_a_schema_that_cannot_be_projected_is_reported;
          Alcotest.test_case "no token is a refusal, not a crash" `Quick
            test_a_keeper_with_no_token_gets_a_refusal_not_a_crash;
          Alcotest.test_case "this process's env is not a keeper's credential"
            `Quick test_this_process_env_is_not_a_keepers_credential;
          Alcotest.test_case "the gh CLI credential is what gets sent" `Quick
            test_github_cli_credential_is_what_gets_sent;
          Alcotest.test_case "the gh CLI credential follows a relogin" `Quick
            test_github_cli_credential_follows_a_relogin;
          Alcotest.test_case "the gh CLI credential is that of the account in use" `Quick
            test_github_cli_credential_is_that_of_the_account_in_use;
          Alcotest.test_case "an OAuth provider ignores the gh credential" `Quick
            test_an_oauth_provider_ignores_the_gh_credential;
          Alcotest.test_case "the projected token is the one sent" `Quick
            test_the_projected_token_is_the_one_sent;
          Alcotest.test_case "check only one attached account without publishing" `Quick
            test_check_one_catalog_without_publishing;
          Alcotest.test_case "catalog check stops on GitHub relogin" `Quick test_check_stops_at_github_relogin;
          Alcotest.test_case "GitHub attachment checks account before and after listing" `Quick
            test_attachment_checks_the_bearer_and_rechecks_publication;
          Alcotest.test_case "a still-advertised tool is not retried" `Quick
            test_a_still_advertised_tool_is_not_retried;
          Alcotest.test_case "a removed tool is not called twice" `Quick
            test_a_removed_tool_is_not_called_twice;
          Alcotest.test_case "method-not-found rediscovery cannot reattach after disconnect" `Quick
            test_method_not_found_rediscovery_cannot_reattach_after_disconnect;
          Alcotest.test_case "images survive only successful projection" `Quick
            test_images_survive_only_successful_projection;
          Alcotest.test_case "tool error does not authorize retry" `Quick
            test_tool_error_does_not_authorize_retry;
          Alcotest.test_case "a stored reply gives the model its beginning as a block" `Quick
            test_a_stored_reply_gives_the_model_its_beginning_as_a_block;
          Alcotest.test_case "preflight failure proves no tool request" `Quick
            test_preflight_failure_proves_tool_was_not_sent;
          Alcotest.test_case "post-send errors leave the effect unknown" `Quick
            test_post_send_errors_do_not_prove_no_effect;
          Alcotest.test_case "interrupted input never authorizes replay" `Quick
            test_interrupted_input_never_authorizes_replay;
          Alcotest.test_case "a request the post did not send proves no effect" `Quick
            test_a_request_the_post_did_not_send_proves_no_effect;
          Alcotest.test_case "an expected not-found leaves the catalog alone"
            `Quick test_an_expected_not_found_does_not_reach_for_the_catalog;
          Alcotest.test_case "a schema refusal rewrites the catalog the next turn reads"
            `Quick test_a_schema_refusal_rewrites_the_catalog_the_next_turn_reads;
          Alcotest.test_case "a schema change after approval is still refused"
            `Quick test_a_schema_change_after_approval_is_still_refused;
          Alcotest.test_case "an absent tool in a bound call rewrites the catalog"
            `Quick test_an_absent_tool_in_bound_call_rewrites_the_catalog;
          Alcotest.test_case "absent-tool rediscovery cannot reattach after disconnect"
            `Quick test_absent_tool_rediscovery_cannot_reattach_after_disconnect;
          Alcotest.test_case "an absent tool never in the catalog does not rediscover"
            `Quick test_an_absent_tool_never_in_catalog_does_not_rediscover;
          Alcotest.test_case "insufficient_scope asks to re-attach and preserves effect proof"
            `Quick test_insufficient_scope_reports_reattach_and_preserves_effect_proof;
        ] );
    ]
