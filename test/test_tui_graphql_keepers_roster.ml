(** End-to-end TUI GraphQL contract tests for [Query.keepers].

    Exercises the exact percent-encoded [GET /graphql?query=...] URLs built by
    [Wire_keepers_roster.dashboard_keepers_path] and
    [Wire_keepers_roster.dashboard_keeper_row_path] against live
    [Masc_test_graphql.handle_query] and decodes the server's JSON responses
    through the TUI ATD decoders ([Wire_keepers_roster.decode_keepers_roster_snapshot] and
    [Wire_keepers_roster.decode_named_roster_row]). *)

open Masc
module Wire_keepers_roster = Masc_tui_protocol.Wire_keepers_roster
module Roster_query = Masc_tui_protocol.Keepers_roster_graphql_query

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let expect_err label = function
  | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label
  | Error msg -> msg

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_keepers_roster_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let rec mkdir_p path =
  if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch content)

let test_runtime_toml =
  {|
[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test_model" }]

[runtime.services.test_provider.models.test_model]
max-context = 8192
tools-support = true
streaming = true
|}

let runtime_initialized = ref false

let ensure_runtime () =
  if not !runtime_initialized then begin
    let path = Filename.temp_file "test-tui-graphql-roster-rt-" ".toml" in
    Fun.protect
      ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ())
      (fun () ->
        Out_channel.with_open_bin path (fun oc ->
          output_string oc test_runtime_toml);
        match Runtime.init_default ~config_path:path with
        | Ok () -> runtime_initialized := true
        | Error err -> Alcotest.failf "Runtime.init_default failed: %s" err)
  end

let with_workspace f =
  Config_dir_resolver.reset ();
  Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ensure_runtime ();
  ignore (Workspace.init config ~agent_name:None : string);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Keeper_registry.For_testing.clear ();
      Keeper_tool_surface.For_testing.reset_keeper_list_cache ();
      Keeper_runtime.reset_test_state base_path;
      Config_dir_resolver.reset ();
      Fs_compat.clear_fs ();
      Masc_test_deps.cleanup_test_workspace base_path)
    (fun () -> f ~base_path ~config)

let player_caller () : Auth_gate.authenticated =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Player
  ; narrowing = Auth.Unnarrowed
  }

let exec_get_path ~config ?(caller = Masc_test_deps.operator_caller ())
    ?observer_instance_id path =
  Alcotest.(check bool)
    "GET path uses /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool)
    "GET path fits 7500B URL budget" true
    (String.length path <= 7500);
  let uri = Uri.of_string path in
  let query =
    match Uri.get_query_param uri "query" with
    | Some q -> q
    | None -> Alcotest.failf "missing query param in %s" path
  in
  let variables_json =
    Option.map Yojson.Safe.from_string (Uri.get_query_param uri "variables")
  in
  let resp =
    Masc_test_graphql.handle_query ~config ~caller ~reads_keeper:(Fun.const true)
      ?observer_instance_id ?variables_json ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK for %s, got 400: %s" path resp.body);
  Yojson.Safe.from_string resp.body

let seed_declaration ~base_path ?group name =
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name in
  let group_line =
    match group with
    | Some g -> Printf.sprintf "group = %S\n" g
    | None -> ""
  in
  write_file path
    (Printf.sprintf
       "[keeper]\n\
        activation_mode = \"manual\"\n\
        sandbox_profile = \"docker\"\n\
        sandbox_image = \"base\"\n\
        instructions = \"Test keeper.\"\n\
        %s"
       group_line)

let seed_persisted_snapshot ~config name =
  let meta =
    ok_or_fail ("meta fixture " ^ name)
      (Masc_test_deps.meta_of_json_fixture (`Assoc [ ("name", `String name) ]))
  in
  ok_or_fail ("replace_snapshot " ^ name)
    (Keeper_meta_store.replace_snapshot config meta);
  meta

let append_measured_turn_record ~config ~keeper ~trace_id ~absolute_turn ~ts =
  let record : Turn_record.t =
    { request_observations = []
    ; execution_ids = []
    ; keeper
    ; agent_name = keeper ^ "-agent"
    ; turn_kind = Turn_record.Direct
    ; trace_id
    ; absolute_turn
    ; turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn
    ; prompt_link = Prompt_capture_link.Legacy_prompt_link
    ; blocks =
        [ { Turn_record.block = Prompt_block_id.Keeper_instructions
          ; bytes = 4
          ; digest = String.make 64 'a'
          }
        ]
    ; input_components =
        Some [ { component = Turn_record.Tool_schemas; bytes = 8192 } ]
    ; tool_surface_ref = None
    ; runtime_profile = "test_provider.test_model"
    ; selected_model = Some "test-model"
    ; finish_reason = Some "completed"
    ; context_window = Some 200_000
    ; provider_context_window = None
    ; price_input_per_million = None
    ; price_output_per_million = None
    ; request_latency_ms = Some 512
    ; ttfrc_ms = None
    ; request_wire_observation = None
    ; model_input_window = None
    ; response_observed_model_input = None
    ; refused_model_input = None
    ; raw_trace_run_ref = None
    ; sampling =
        { temperature = None
        ; top_p = None
        ; max_tokens = None
        ; enable_thinking = None
        }
    ; usage =
        { input_tokens = Some 40_000
        ; output_tokens = Some 412
        ; cache_creation_input_tokens = None
        ; cache_read_input_tokens = None
        ; scope = Runtime_usage_scope.Per_request
        ; input_provenance = Some Turn_input_provenance.Measured_request
        }
    ; turn_output_tokens = None
    ; causal_origin = None
    ; ts
    }
  in
  Dated_jsonl.append
    (Keeper_types_support.keeper_turn_record_store config keeper)
    (Turn_record.to_json record)

let test_keepers_roster_and_named_row_live_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  let observed_at = Masc_tui_core.Clock.Mono.of_ns 1_000_000_000L in
  let owner = "obs-roster-test" in
  let record_ts = 1_781_200_000.0 in
  (* 1. Persisted ready keeper with measured turn record -> observedAt & absoluteTurn. *)
  seed_declaration ~base_path ~group:"ops" "alpha";
  let alpha_meta = seed_persisted_snapshot ~config "alpha" in
  let alpha_trace_id = Keeper_id.Trace_id.to_string alpha_meta.runtime.trace_id in
  append_measured_turn_record ~config ~keeper:"alpha" ~trace_id:alpha_trace_id
    ~absolute_turn:7 ~ts:record_ts;
  (* 2. Declared-only keeper (TOML only, no persisted snapshot). *)
  seed_declaration ~base_path ~group:"lab" "gamma";
  (* 3. Persisted snapshot with broken TOML missing sandbox_profile -> unreadable. *)
  write_file
    (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "delta")
    "[keeper]\ninstructions = \"Missing sandbox profile\"\n";
  ignore (seed_persisted_snapshot ~config "delta");
  (* 4. The profile itself is readable even though its endpoint is missing. *)
  write_file
    (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "remote")
    "[keeper]\nactivation_mode = \"on_demand\"\nsandbox_profile = \"remote_ssh\"\ninstructions = \"No endpoint\"\n";
  ignore (seed_persisted_snapshot ~config "remote");
  (* Full roster read via Wire_keepers_roster.dashboard_keepers_path *)
  let roster_json =
    exec_get_path ~config ~observer_instance_id:owner
      Wire_keepers_roster.dashboard_keepers_path
  in
  let roster, extras, observer =
    ok_or_fail "decode_keepers_roster_snapshot"
      (Wire_keepers_roster.decode_keepers_roster_snapshot ~observed_at roster_json)
  in
  Alcotest.(check (option string)) "observerInstanceId matches" (Some owner) observer;
  Alcotest.(check (list string)) "ready keeper names" [ "alpha" ]
    (List.map (fun (k : Wire_keepers_roster.keeper_summary) -> k.name) roster.keepers);
  Alcotest.(check (list string)) "declared keeper names" [ "gamma" ]
    (List.map (fun (d : Wire_keepers_roster.declared_keeper) -> d.name) roster.declared);
  Alcotest.(check (list string)) "unreadable keeper names" [ "delta"; "remote" ]
    (List.map (fun (u : Wire_keepers_roster.unreadable_keeper) -> u.name) roster.unreadable
     |> List.sort String.compare);
  let alpha = List.hd roster.keepers in
  Alcotest.(check (option string)) "alpha group" (Some "ops") alpha.group;
  (match Masc_tui_core.Observed.to_option alpha.context with
   | Some
       (Wire_keepers_roster.Context_measured
          { ratio; tokens; window; absolute_turn; measured_at_unix }) ->
       Alcotest.(check (option (float 1e-9))) "measured ratio" (Some 0.2) ratio;
       Alcotest.(check int) "measured tokens" 40_000 tokens;
       Alcotest.(check (option int)) "context window" (Some 200_000) window;
       Alcotest.(check (option int)) "absoluteTurn preserved" (Some 7)
         absolute_turn;
       Alcotest.(check (option (float 1.0))) "observedAt parsed to unix"
         (Some record_ts) measured_at_unix
   | Some (Wire_keepers_roster.Context_not_measured _) | None ->
       Alcotest.fail "expected alpha context to decode as Context_measured");
  let extras =
    match extras with
    | None -> Alcotest.fail "missing roster extras"
    | Some extras -> extras
  in
  Alcotest.(check (option int)) "roster_total = 4" (Some 4) extras.roster_total;
  Alcotest.(check bool) "roster_truncated = false" false extras.roster_truncated;
  Alcotest.(check bool) "alpha sandbox_profile = docker" true
    (List.assoc_opt "alpha" extras.sandbox_profiles
     = Some Wire_keepers_roster.Profile_docker);
  Alcotest.(check bool) "no sandbox borrowed from a snapshot when the declaration omits it"
    false (List.mem_assoc "delta" extras.sandbox_profiles);
  Alcotest.(check bool) "an incomplete endpoint does not erase the declared SSH profile"
    true (List.assoc_opt "remote" extras.sandbox_profiles = Some Wire_keepers_roster.Profile_remote_ssh);
  (* Named single-row reads via Wire_keepers_roster.dashboard_keeper_row_path *)
  let decode_named keeper =
    let json =
      exec_get_path ~config ~observer_instance_id:owner
        (Wire_keepers_roster.dashboard_keeper_row_path ~keeper)
    in
    ok_or_fail ("decode_named_roster_row " ^ keeper)
      (Wire_keepers_roster.decode_named_roster_row ~keeper ~observer_instance_id:owner
         ~observed_at json)
  in
  (match fst (decode_named "alpha") with
   | Wire_keepers_roster.Listed (k, row_extras) ->
       Alcotest.(check string) "named alpha" "alpha" k.name;
       Alcotest.(check bool) "named alpha sandbox_profile" true
         (row_extras.sandbox_profile = Some Wire_keepers_roster.Profile_docker)
   | Wire_keepers_roster.Unreadable _ | Wire_keepers_roster.Declared_only _ | Wire_keepers_roster.Not_listed ->
       Alcotest.fail "expected Listed for alpha");
  (match fst (decode_named "gamma") with
   | Wire_keepers_roster.Declared_only (d, _) ->
       Alcotest.(check string) "named gamma" "gamma" d.name
   | Wire_keepers_roster.Listed _ | Wire_keepers_roster.Unreadable _ | Wire_keepers_roster.Not_listed ->
       Alcotest.fail "expected Declared_only for gamma");
  List.iter
    (fun name ->
      match fst (decode_named name) with
      | Wire_keepers_roster.Unreadable (u, row_extras) ->
          Alcotest.(check string) "same unreadable Keeper" name u.name;
          Alcotest.(check bool) ("same profile on refresh for " ^ name) true
            (row_extras.sandbox_profile = List.assoc_opt name extras.sandbox_profiles)
      | Wire_keepers_roster.Listed _ | Wire_keepers_roster.Declared_only _ | Wire_keepers_roster.Not_listed ->
          Alcotest.failf "expected Unreadable for %s" name)
    [ "delta"; "remote" ];
  (match fst (decode_named "no-such-keeper") with
   | Wire_keepers_roster.Not_listed -> ()
   | Wire_keepers_roster.Listed _ | Wire_keepers_roster.Declared_only _ | Wire_keepers_roster.Unreadable _ ->
       Alcotest.fail "expected Not_listed for missing keeper");
  (* RBAC: Player denied CanReadState on Query.keepers -> GraphQL error surfaces as Error *)
  let denied_json =
    exec_get_path ~config ~caller:(player_caller ()) ~observer_instance_id:owner
      Wire_keepers_roster.dashboard_keepers_path
  in
  ignore
    (expect_err "Player denied Query.keepers"
       (Wire_keepers_roster.decode_keepers_roster ~observed_at denied_json))

let test_roster_while_no_runtime_is_loaded () =
  with_workspace @@ fun ~base_path ~config ->
  seed_declaration ~base_path "alpha";
  ignore (seed_persisted_snapshot ~config "alpha");
  let runtime = Runtime_config_commit.For_testing.snapshot () in
  let startup = Runtime_startup_state.get () in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore runtime;
      Runtime_startup_state.set startup)
  @@ fun () ->
  Runtime.enter_setup_required ~reason:Runtime_startup_state.Config_missing ();
  let roster =
    ok_or_fail "decode_keepers_roster"
      (Wire_keepers_roster.decode_keepers_roster
         ~observed_at:(Masc_tui_core.Clock.Mono.of_ns 1_000_000_000L)
         (exec_get_path ~config ~observer_instance_id:"obs-roster-test"
            Wire_keepers_roster.dashboard_keepers_path))
  in
  Alcotest.(check bool) "alpha is listed, and no runtime is loaded" true
    (match roster.keepers with
     | [ { name = "alpha"; runtime = Wire_keepers_roster.Runtime_not_loaded; _ } ] -> true
     | _ -> false)

let test_query_url_budget_and_no_bare_id () =
  let full = Wire_keepers_roster.dashboard_keepers_path in
  let named =
    Wire_keepers_roster.dashboard_keeper_row_path ~keeper:"example-keeper-name"
  in
  Alcotest.(check bool) "full GET URL <= 7500B" true (String.length full <= 7500);
  Alcotest.(check bool) "named GET URL <= 7500B" true
    (String.length named <= 7500);
  Alcotest.(check string) "operation_name" "TuiKeepersRosterQuery"
    Roster_query.operation_name

let () =
  Alcotest.run "test_tui_graphql_keepers_roster"
    [ ( "keepers_roster_graphql"
      , [ Alcotest.test_case "live Query.keepers full & named row roundtrip + RBAC"
            `Quick test_keepers_roster_and_named_row_live_roundtrip
        ; Alcotest.test_case "roster while no runtime is loaded" `Quick
            test_roster_while_no_runtime_is_loaded
        ; Alcotest.test_case "GET URL budget and operation metadata"
            `Quick test_query_url_budget_and_no_bare_id
        ] )
    ]
