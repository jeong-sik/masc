(** TUI GraphQL [Query.runtimeResolved] contract test.

    Runs the query generated from
    [lib/masc_tui/protocol/runtime_resolved_graphql/runtime_resolved_graphql.atd]
    against the live [Masc.Graphql_api.handle_query] and decodes the server's
    answer through [Masc_tui_protocol.Wire_runtime.decode_runtime_resolved]. A
    field the ATD selects that the schema does not have, or an enum value one
    side renames, fails here and not on the Runtime screen. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Wire_runtime = Masc_tui_protocol.Wire_runtime
module Resolved_query = Masc_tui_protocol.Runtime_resolved_graphql_query
module View = Masc.Runtime_resolved_view

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_runtime_resolved_" "" in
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
  "[providers.rr_claude]\n\
   protocol = \"claude-code\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [providers.rr_codex]\n\
   protocol = \"codex-app-server\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [runtime]\n\
   default = \"main\"\n\
   \n\
   [runtime.assignments]\n\
   assigned = \"sol\"\n\
   \n\
   [runtime.orders.main]\n\
   steps = [{ service = \"claude-code\", model = \"sonnet\" }]\n\
   \n\
   [runtime.orders.sol]\n\
   steps = [{ service = \"codex\", model = \"gpt-5.6-sol\" }]\n\
   \n\
   [runtime.services.claude-code.models.sonnet]\n\
   max-context = 200000\n\
   \n\
   [runtime.services.codex.models.\"gpt-5.6-sol\"]\n\
   max-context = 400000\n"

let wire_credential : Runtime_credential_state.t -> Wire_runtime.credential_state =
  function
  | Runtime_credential_state.Configured -> Wire_runtime.Credential_configured
  | Runtime_credential_state.Not_required -> Wire_runtime.Credential_not_required
  | Runtime_credential_state.Client_managed ->
      Wire_runtime.Credential_client_managed
  | Runtime_credential_state.Person_scoped ->
      Wire_runtime.Credential_person_scoped
  | Runtime_credential_state.Missing -> Wire_runtime.Credential_missing
  | Runtime_credential_state.Unconfigured -> Wire_runtime.Credential_unconfigured

let test_query_fits_get_budget () =
  Alcotest.(check bool)
    "runtime_resolved_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_runtime.runtime_resolved_path);
  Alcotest.(check bool)
    "runtime_resolved_path well under the 7500-char GET limit" true
    (String.length Wire_runtime.runtime_resolved_path < 7500);
  Alcotest.(check string)
    "operation_name" "TuiRuntimeResolvedQuery" Resolved_query.operation_name

let test_live_roundtrip_via_atdgen () =
  with_workspace @@ fun ~base_path ~config ->
  let saved = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore saved)
    (fun () ->
      let config_path = Filename.concat base_path "runtime.toml" in
      write_raw config_path runtime_toml;
      (match Runtime.init_default ~config_path with
       | Ok () -> ()
       | Error detail ->
           Alcotest.failf "fixture runtime.toml should load: %s" detail);
      let resp =
        Graphql_api.handle_query ~config
          ~caller:(Masc_test_deps.operator_caller ())
          ~allow_mutations:false ~query:Resolved_query.compact_query ()
      in
      (match resp.status with
       | `OK -> ()
       | `Bad_request ->
           Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
      let snap, standings =
        match
          Wire_runtime.decode_runtime_resolved
            (Yojson.Safe.from_string resp.body)
        with
        | Ok r -> r
        | Error msg -> Alcotest.failf "decode_runtime_resolved failed: %s" msg
      in
      let view = View.load ~now:0. ~config in
      let ids_of_view =
        List.map (fun (r : View.runtime) -> r.runtime_id) view.runtimes
      in
      Alcotest.(check int) "the fixture loads two runtimes" 2
        (List.length ids_of_view);
      Alcotest.(check (list string)) "runtimes are the loaded ones, in order"
        ids_of_view
        (List.map (fun (r : Wire_runtime.runtime_option) -> r.id) snap.runtimes);
      Alcotest.(check (option string)) "default_route is the loaded default"
        (Some "main") snap.default_route;
      Alcotest.(check (list string)) "only the default runtime is the default"
        [ "rr_claude.sonnet" ]
        (List.filter_map
           (fun (r : Wire_runtime.runtime_option) ->
             if r.is_default then Some r.id else None)
           snap.runtimes);
      List.iter2
        (fun (v : View.runtime) (r : Wire_runtime.runtime_option) ->
          Alcotest.(check (option string)) (r.id ^ " transport") (Some "cli")
            r.transport;
          Alcotest.(check bool) (r.id ^ " credential_state") true
            (r.credential_state = Some (wire_credential v.credential_state));
          Alcotest.(check (option bool)) (r.id ^ " supports_image_input")
            (Some v.supports_image_input) r.supports_image_input;
          Alcotest.(check (option bool)) (r.id ^ " supports_image_output")
            (Some v.supports_image_output) r.supports_image_output)
        view.runtimes snap.runtimes;
      Alcotest.(check (list string)) "one standing per runtime, in order"
        ids_of_view (List.map fst standings);
      Alcotest.(check int) "CLI runtimes have no API admission" 0
        (List.length snap.provider_admission);
      Alcotest.(check (list (triple string (list string) bool)))
        "lanes are the orders the file states"
        (List.map
           (fun (l : View.lane) ->
             ( l.lane_id
             , l.runtime_ids
             , match l.origin with
               | Masc.Runtime_dispatch_lanes.Declared -> true
               | Masc.Runtime_dispatch_lanes.From_assignment -> false ))
           view.lanes)
        (List.map
           (fun (l : Wire_runtime.failover_lane) ->
             (l.id, l.runtime_ids, l.declared))
           snap.lanes);
      Alcotest.(check bool) "no media overrides" true
        (Option.is_none snap.media))

let () =
  let open Alcotest in
  run "Tui_graphql_runtime_resolved"
    [ ( "query"
      , [ test_case "generated query fits the GET budget" `Quick
            test_query_fits_get_budget
        ] )
    ; ( "roundtrip"
      , [ test_case "live Graphql_api runtimeResolved decodes via atdgen"
            `Quick test_live_roundtrip_via_atdgen
        ] )
    ]
