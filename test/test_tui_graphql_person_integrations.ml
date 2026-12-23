(** TUI GraphQL [Query.personIntegrations] contract test.

    Runs the query generated from
    [lib/masc_tui/protocol/person_integrations_graphql/person_integrations_graphql.atd]
    against the live [Masc.Graphql_api.handle_query] and decodes the server's
    answer through [Masc_tui_protocol.Wire_account.decode_person_integrations_snapshot].
    A field the ATD selects that the schema does not have, or an enum value one
    side renames, fails here and not on the Accounts overlay. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Wire_account = Masc_tui_protocol.Wire_account
module Integrations_query = Masc_tui_protocol.Person_integrations_graphql_query
module View = Masc.Person_integrations_view

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_person_integrations_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path
  in
  try rm dir with _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~base_path ~config)

let write_raw path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let runtime_toml =
  {|[runtime]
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

let calls_kind = function
  | Wire_account.Calls_allowed -> "allowed"
  | Wire_account.Calls_refused _ -> "refused"

let test_query_fits_get_budget () =
  Alcotest.(check bool)
    "auth_integrations_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_account.auth_integrations_path);
  Alcotest.(check bool)
    "auth_integrations_path well under the 7500-char GET limit" true
    (String.length Wire_account.auth_integrations_path < 7500);
  Alcotest.(check string)
    "operation_name" "TuiPersonIntegrationsQuery" Integrations_query.operation_name

let test_live_roundtrip_via_atdgen () =
  with_workspace @@ fun ~base_path ~config ->
  let config_path = Masc.Server_runtime_setup_actions.config_path ~base_path in
  Fs_compat.mkdir_p (Filename.dirname config_path);
  write_raw config_path runtime_toml;
  let expected =
    match View.load ~base_path with
    | Ok [ one ] -> one
    | Ok other ->
        Alcotest.failf "fixture should declare one integration, got %d"
          (List.length other)
    | Error detail -> Alcotest.failf "fixture runtime.toml should load: %s" detail
  in
  let resp =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~query:Integrations_query.compact_query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  let snap =
    match
      Wire_account.decode_person_integrations_snapshot
        (Yojson.Safe.from_string resp.body)
    with
    | Ok s -> s
    | Error msg ->
        Alcotest.failf "decode_person_integrations_snapshot failed: %s" msg
  in
  match snap.integrations with
  | [ it ] ->
      Alcotest.(check string) "integration_id"
        expected.View.integration_id it.integration_id;
      Alcotest.(check string) "display_name"
        expected.View.display_name it.display_name;
      Alcotest.(check (list string)) "connect: login first, then key"
        [ "login"; "key" ]
        (List.map Wire_account.connect_method_to_string it.connect);
      Alcotest.(check bool) "the fixture has a model to offer" true
        (expected.View.models <> []);
      Alcotest.(check (list (triple string (option (list string)) bool)))
        "each model with what it takes of thinking"
        (List.map
           (fun (m : View.model) ->
             ( m.model
             , Option.map
                 (List.map Llm_provider.Reasoning_effort.to_string)
                 m.efforts
             , m.thinking_switch ))
           expected.View.models)
        (List.map
           (fun (m : Wire_account.person_model) ->
             (m.model, m.efforts, m.thinking_switch))
           it.models);
      Alcotest.(check string) "calls"
        (match expected.View.calls with
         | View.Allowed -> "allowed"
         | View.Refused _ -> "refused")
        (calls_kind it.calls)
  | rows -> Alcotest.failf "expected one integration, got %d" (List.length rows)

(* One value the TUI does not know fails the whole read, as an unknown enum
   does for the other GraphQL reads; the same body with a known value decodes. *)
let test_unknown_enum_is_rejected () =
  let body connect =
    Yojson.Safe.from_string
      (Printf.sprintf
         {|{"data":{"personIntegrations":[{"integrationId":"x","displayName":"X","connect":["%s"],"models":[],"calls":{"__typename":"PersonIntegrationCallsAllowed","allowed":true}}]}}|}
         connect)
  in
  (match Wire_account.decode_person_integrations_snapshot (body "LOGIN") with
   | Ok _ -> ()
   | Error msg -> Alcotest.failf "a known connect method should decode: %s" msg);
  match Wire_account.decode_person_integrations_snapshot (body "PAT") with
  | Ok _ -> Alcotest.fail "an unknown connect method should be rejected"
  | Error _ -> ()

let () =
  let open Alcotest in
  run "Tui_graphql_person_integrations"
    [ ( "query"
      , [ test_case "generated query fits the GET budget" `Quick
            test_query_fits_get_budget
        ] )
    ; ( "roundtrip"
      , [ test_case "live Graphql_api personIntegrations decodes via atdgen"
            `Quick test_live_roundtrip_via_atdgen
        ; test_case "an unknown enum value is rejected" `Quick
            test_unknown_enum_is_rejected
        ] )
    ]
