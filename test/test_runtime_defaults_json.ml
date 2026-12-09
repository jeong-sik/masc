let query =
  {|{
      runtimeDefaults {
        generatedAt
        configPath
        defaultRuntimeId
        defaultModel
        defaultMaxContext
        runtimes {
          runtimeId
          provider
          model
          maxContext
          isDefault
          supportsImageInput
          supportsImageOutput
        }
        media {
          visionReader
          imageGenerator
        }
      }
    }|}

let run_query () =
  let config = Masc.Workspace.default_config (Filename.get_temp_dir_name ()) in
  let resp =
    Masc.Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
     Alcotest.failf "expected OK response, got 400: %s" resp.body);
  let json = Yojson.Safe.from_string resp.body in
  Alcotest.(check bool) "no GraphQL errors" true
    (Yojson.Safe.Util.member "errors" json = `Null);
  Yojson.Safe.Util.(json |> member "data" |> member "runtimeDefaults")

let test_graphql_runtime_defaults_uninitialized_emits_null_without_fabrication () =
  (* No fabrication: an unresolved runtime config surfaces null/empty, never a
     fake default model or runtime, and never calls raising accessors. *)
  let snap = run_query () in
  let open Yojson.Safe.Util in
  Alcotest.(check bool) "generatedAt non-empty" true
    (String.length (snap |> member "generatedAt" |> to_string) > 0);
  Alcotest.(check bool) "configPath is null" true
    (member "configPath" snap = `Null);
  Alcotest.(check bool) "defaultRuntimeId is null" true
    (member "defaultRuntimeId" snap = `Null);
  Alcotest.(check bool) "defaultModel is null" true
    (member "defaultModel" snap = `Null);
  Alcotest.(check bool) "defaultMaxContext is null" true
    (member "defaultMaxContext" snap = `Null);
  Alcotest.(check int) "runtimes empty" 0
    (snap |> member "runtimes" |> to_list |> List.length);
  Alcotest.(check bool) "visionReader is null" true
    (snap |> member "media" |> member "visionReader" = `Null);
  Alcotest.(check bool) "imageGenerator is null" true
    (snap |> member "media" |> member "imageGenerator" = `Null)

let test_graphql_runtime_defaults_matches_live_snapshot () =
  let live = Runtime.dashboard_runtime_defaults_snapshot () in
  let snap = run_query () in
  let open Yojson.Safe.Util in
  Alcotest.(check (option string)) "configPath matches snapshot"
    live.config_path (snap |> member "configPath" |> to_string_option);
  Alcotest.(check (option string)) "defaultRuntimeId matches snapshot"
    (Option.map (fun (rt : Runtime_instance.t) -> rt.id) live.default_runtime)
    (snap |> member "defaultRuntimeId" |> to_string_option);
  Alcotest.(check (option string)) "defaultModel matches snapshot"
    (Option.map
       (fun (rt : Runtime_instance.t) -> rt.model.Runtime_schema.api_name)
       live.default_runtime)
    (snap |> member "defaultModel" |> to_string_option);
  Alcotest.(check (option int)) "defaultMaxContext matches snapshot"
    (Option.map Runtime_instance.max_context_of_runtime live.default_runtime)
    (snap |> member "defaultMaxContext" |> to_int_option);
  Alcotest.(check int) "runtimes length matches snapshot"
    (List.length live.runtimes)
    (snap |> member "runtimes" |> to_list |> List.length);
  Alcotest.(check (option string)) "visionReader matches snapshot"
    live.media.vision_reader
    (snap |> member "media" |> member "visionReader" |> to_string_option);
  Alcotest.(check (option string)) "imageGenerator matches snapshot"
    live.media.image_generator
    (snap |> member "media" |> member "imageGenerator" |> to_string_option)

let () =
  Alcotest.run "runtime_defaults_json"
    [ ( "graphql"
      , [ Alcotest.test_case "uninitialized emits null (no fabrication)" `Quick
            test_graphql_runtime_defaults_uninitialized_emits_null_without_fabrication
        ; Alcotest.test_case "matches live runtime snapshot" `Quick
            test_graphql_runtime_defaults_matches_live_snapshot
        ] )
    ]
