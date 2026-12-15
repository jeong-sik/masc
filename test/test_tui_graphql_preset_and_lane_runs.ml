(** End-to-end TUI GraphQL contract tests for [Query.preset] and
    [Query.laneRun].

    Exercises the exact percent-encoded [GET /graphql?query=...] URLs built by
    [Wire_runtime.preset_show_path] and [Wire_runtime.exact_lane_run_detail_path]
    against live [Masc.Graphql_api.handle_query] and decodes the server's JSON
    responses through the TUI ATD decoders. *)

open Masc
module Wire_runtime = Masc_tui_protocol.Wire_runtime
module Preset_query = Masc_tui_protocol.Preset_detail_graphql_query
module Lane_run_query = Masc_tui_protocol.Lane_run_detail_graphql_query

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let expect_err label = function
  | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label
  | Error msg -> msg

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_preset_lane_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let with_workspace f =
  Masc_test_deps.with_process_env "MASC_CONFIG_DIR" None @@ fun () ->
  Config_dir_resolver.reset ();
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (Workspace.init config ~agent_name:None : string);
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Config_dir_resolver.reset ();
      Fs_compat.clear_fs ();
      Masc_test_deps.cleanup_test_workspace base_path)
    (fun () -> f ~base_path ~config)

let worker_caller () : Auth_gate.authenticated =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Worker
  ; narrowing = Auth.Unnarrowed
  }

let player_caller () : Auth_gate.authenticated =
  { (Masc_test_deps.operator_caller ()) with
    Auth_gate.role = Masc_domain.Player
  ; narrowing = Auth.Unnarrowed
  }

let exec_get_path ~config ?(caller = Masc_test_deps.operator_caller ()) path =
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
    Graphql_api.handle_query ~config ~caller ?variables_json
      ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK for %s, got 400: %s" path resp.body);
  Yojson.Safe.from_string resp.body

let test_preset_detail_live_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  (* 1. Absent preset -> Preset_detail_not_found *)
  let missing_json =
    exec_get_path ~config ~caller:(worker_caller ())
      (Wire_runtime.preset_show_path ~name:"missing-preset")
  in
  (match
     ok_or_fail "decode missing preset"
       (Wire_runtime.decode_preset_detail_read missing_json)
   with
   | Wire_runtime.Preset_detail_not_found { name } ->
       Alcotest.(check string) "missing preset name" "missing-preset" name
   | Wire_runtime.Preset_detail_found _ | Wire_runtime.Preset_detail_unavailable _ ->
       Alcotest.fail "expected Preset_detail_not_found");
  (* 2. Corrupt preset dir -> Preset_detail_unavailable *)
  let presets_root =
    Filename.concat (Filename.concat base_path ".masc")
      Prompt_preset.presets_dirname
  in
  if not (Sys.file_exists presets_root) then Unix.mkdir presets_root 0o755;
  Unix.mkdir (Filename.concat presets_root "corrupt-preset") 0o755;
  let unavail_json =
    exec_get_path ~config ~caller:(worker_caller ())
      (Wire_runtime.preset_show_path ~name:"corrupt-preset")
  in
  (match
     ok_or_fail "decode corrupt preset"
       (Wire_runtime.decode_preset_detail_read unavail_json)
   with
   | Wire_runtime.Preset_detail_unavailable { name; reason } ->
       Alcotest.(check string) "corrupt preset name" "corrupt-preset" name;
       Alcotest.(check bool) "corrupt reason non-empty" true
         (String.length reason > 0)
   | Wire_runtime.Preset_detail_found _ | Wire_runtime.Preset_detail_not_found _ ->
       Alcotest.fail "expected Preset_detail_unavailable");
  (* 3. Saved preset -> Preset_detail_found *)
  let snapshot : Prompt_preset.snapshot =
    { name = "night-shift"
    ; description = "Stable shift"
    ; created_at = "2026-12-15T00:00:00Z"
    ; default_revisions = None
    ; prompt_overrides =
        [ { Prompt_override_persistence.key = "keeper.system"
          ; value = "Be concise."
          ; authored_against = "abc123"
          ; template_variables = [ "agent" ]
          }
        ]
    ; instructions = [ ("alpha.toml", "Focus on tests.") ]
    ; assignments = [ ("alpha", "default-runtime") ]
    ; lanes =
        [ { owner =
              Prompt_preset.Current_lane
                (Runtime_schema.Builtin Standalone_lane.Librarian)
          ; enabled = true
          ; slots = [ "slot-a" ]
          ; cli_slots = []
          ; max_output_tokens = Prompt_preset.Recorded (Some 2048)
          ; thinking = Prompt_preset.Recorded None
          }
        ]
    }
  in
  ok_or_fail "save preset" (Prompt_preset.save ~base_path snapshot);
  let found_json =
    exec_get_path ~config ~caller:(worker_caller ())
      (Wire_runtime.preset_show_path ~name:"night-shift")
  in
  let detail =
    ok_or_fail "decode found preset"
      (Wire_runtime.decode_preset_detail found_json)
  in
  Alcotest.(check string) "preset name" "night-shift" detail.name;
  Alcotest.(check string) "preset description" "Stable shift" detail.description;
  Alcotest.(check (list string)) "override keys" [ "keeper.system" ]
    detail.override_keys;
  Alcotest.(check (list string)) "keeper files" [ "alpha.toml" ]
    detail.keeper_files;
  Alcotest.(check (list (pair string string))) "assignments"
    [ ("alpha", "default-runtime") ] detail.assignments;
  Alcotest.(check (list string)) "lane_ids" [ "librarian_exact" ]
    detail.lane_ids;
  (* 4. Player denied CanReadState -> GraphQL error *)
  let denied_json =
    exec_get_path ~config ~caller:(player_caller ())
      (Wire_runtime.preset_show_path ~name:"night-shift")
  in
  ignore
    (expect_err "Player denied Query.preset"
       (Wire_runtime.decode_preset_detail_read denied_json))

let test_lane_run_detail_live_roundtrip () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let reg = Exact_lane_run_registry.global () in
  let run_id = "tui-gql-lane-run-detail-1" in
  Exact_lane_run_registry.register_running reg ~run_id
    ~lane:Exact_lane_run_registry.Librarian ~actor:"tui-actor"
    ~started_at:1_781_200_000.0
    ~input:
      (Exact_lane_run_registry.Exact_input
         (`Assoc [ ("prompt", `String "summarize") ]));
  ignore
    (Exact_lane_run_registry.mark_completed reg ~run_id
       ~outcome:Exact_lane_run_registry.Succeeded ~elapsed_s:2.5
       ~selected_slot:(Some "slot-primary")
       ~usage:
         { input_tokens = 100
         ; output_tokens = 40
         ; cache_creation_input_tokens = 0
         ; cache_read_input_tokens = 0
         ; cost_usd = Some 0.001
         }
       ~output:(`Assoc [ ("summary", `String "ok") ]) ());
  (* 1. Found run via Wire_runtime.exact_lane_run_detail_path *)
  let found_json =
    exec_get_path ~config (Wire_runtime.exact_lane_run_detail_path ~run_id)
  in
  let detail =
    ok_or_fail "decode found lane run"
      (Wire_runtime.decode_exact_lane_run_detail found_json)
  in
  Alcotest.(check string) "run_id" run_id detail.run_id;
  Alcotest.(check string) "run_kind" "exact_output" detail.run_kind;
  Alcotest.(check string) "lane" "librarian_exact" detail.lane;
  Alcotest.(check (option string)) "actor" (Some "tui-actor") detail.actor;
  Alcotest.(check string) "status" "succeeded" detail.status;
  Alcotest.(check (option (float 0.01))) "elapsed_s" (Some 2.5) detail.elapsed_s;
  Alcotest.(check (option string)) "selected_slot" (Some "slot-primary")
    detail.selected_slot;
  Alcotest.(check (option string)) "skill_evidence_state"
    (Some "no_keeper_skills") detail.skill_evidence_state;
  Alcotest.(check bool) "input_json decoded" true
    (detail.input_json =
       Some
         (`Assoc
            [ ("kind", `String "exact")
            ; ("payload", `Assoc [ ("prompt", `String "summarize") ])
            ]));
  Alcotest.(check bool) "output_json decoded" true
    (detail.output_json = Some (`Assoc [ ("summary", `String "ok") ]));
  (* 2. Missing run -> Lane_run_detail_not_found *)
  let missing_json =
    exec_get_path ~config
      (Wire_runtime.exact_lane_run_detail_path ~run_id:"no-such-run-id")
  in
  (match
     ok_or_fail "decode missing lane run"
       (Wire_runtime.decode_exact_lane_run_detail_read missing_json)
   with
   | Wire_runtime.Lane_run_detail_not_found { run_id = missing } ->
       Alcotest.(check string) "missing run_id" "no-such-run-id" missing
   | Wire_runtime.Lane_run_detail_found _ | Wire_runtime.Lane_run_detail_changed _
   | Wire_runtime.Lane_run_detail_ambiguous _ ->
       Alcotest.fail "expected Lane_run_detail_not_found");
  (* 3. Worker denied CanAdmin -> GraphQL error *)
  let denied_json =
    exec_get_path ~config ~caller:(worker_caller ())
      (Wire_runtime.exact_lane_run_detail_path ~run_id)
  in
  ignore
    (expect_err "Worker denied Query.laneRun"
       (Wire_runtime.decode_exact_lane_run_detail_read denied_json))

let test_operation_names_and_url_budgets () =
  Alcotest.(check string) "preset op name" "TuiPresetDetailQuery"
    Preset_query.operation_name;
  Alcotest.(check string) "laneRun op name" "TuiLaneRunDetailQuery"
    Lane_run_query.operation_name;
  Alcotest.(check bool) "preset GET URL <= 7500B" true
    (String.length (Wire_runtime.preset_show_path ~name:"baseline") <= 7500);
  Alcotest.(check bool) "laneRun GET URL <= 7500B" true
    (String.length (Wire_runtime.exact_lane_run_detail_path ~run_id:"run-123")
     <= 7500)

let () =
  Alcotest.run "test_tui_graphql_preset_and_lane_runs"
    [ ( "preset_and_lane_run_detail"
      , [ Alcotest.test_case "Query.preset live roundtrip (Found/NotFound/Unavailable/RBAC)"
            `Quick test_preset_detail_live_roundtrip
        ; Alcotest.test_case "Query.laneRun live roundtrip (Found/NotFound/RBAC)"
            `Quick test_lane_run_detail_live_roundtrip
        ; Alcotest.test_case "GET URL budgets and operation metadata"
            `Quick test_operation_names_and_url_budgets
        ] )
    ]
