(* GET /api/v1/runtime/resolved names the keeper fleet in two places: one
   assignment row per keeper, and the lanes those assignments resolve to. The
   fleet is every keeper with metadata in the keeper directory and every
   keeper [runtime.assignments] names. *)

open Alcotest
open Masc

let runtime_toml =
  "[providers.fleet_claude]\n\
   protocol = \"claude-code\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [providers.fleet_codex]\n\
   protocol = \"codex-app-server\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [providers.fleet_http]\n\
   protocol = \"openai-compatible-http\"\n\
   endpoint = \"http://127.0.0.1:1/v1\"\n\
   exact-body-timeout-s = 120.0\n\
   \n\
   [runtime]\n\
   default = \"main\"\n\
   \n\
   [runtime.assignments]\n\
   assigned = \"sol\"\n\
   both = \"main\"\n\
   \n\
   [runtime.orders.main]\n\
   steps = [{ service = \"claude-code\", model = \"sonnet\" }]\n\
   \n\
   [runtime.orders.sol]\n\
   steps = [{ service = \"codex\", model = \"gpt-5.6-sol\" }]\n\
   \n\
   [runtime.orders.small]\n\
   steps = [{ service = \"fleet_http\", model = \"small\" }]\n\
   \n\
   [runtime.services.claude-code.models.sonnet]\n\
   max-context = 200000\n\
   \n\
   [runtime.services.codex.models.\"gpt-5.6-sol\"]\n\
   max-context = 400000\n\
   \n\
   [runtime.services.codex.models.\"gpt-5.6-sol\".capabilities]\n\
   supports-image-input = true\n\
   \n\
   [runtime.services.fleet_http.models.small]\n\
   max-context = 32000\n\
   tools-support = false\n"
;;

let rec remove_tree path =
  if Sys.is_directory path
  then (
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Sys.rmdir path)
  else Sys.remove path
;;

(* Loads [runtime_toml] and writes a metadata file for each of
   [directory_keepers] into a fresh workspace's keeper directory. *)
let with_fleet ~directory_keepers f =
  let snapshot = Runtime.For_testing.snapshot () in
  let base = Filename.temp_dir "runtime-resolved-fleet" "" in
  Fun.protect
    ~finally:(fun () ->
      Runtime.For_testing.restore snapshot;
      remove_tree base)
    (fun () ->
       let config_path = Filename.concat base "runtime.toml" in
       Out_channel.with_open_bin config_path (fun oc -> output_string oc runtime_toml);
       (match Runtime.init_default ~config_path with
        | Ok () -> ()
        | Error detail -> failf "fixture runtime.toml should load: %s" detail);
       let config = Workspace.default_config base in
       let keepers = Keeper_fs.keeper_dir config in
       List.iter
         (fun keeper ->
            Out_channel.with_open_bin
              (Filename.concat keepers (keeper ^ ".json"))
              (fun (_ : Out_channel.t) -> ()))
         directory_keepers;
       f config)
;;

let resolved config =
  Server_dashboard_runtime_resolved_json.build
    ~generated_at_iso:"2026-09-30T00:00:00Z"
    ~config
;;

let assignment_rows json =
  Yojson.Safe.Util.(json |> member "assignments" |> to_list)
  |> List.map (fun row ->
    Yojson.Safe.Util.
      ( row |> member "keeper" |> to_string
      , row |> member "assignment_source" |> to_string
      , row |> member "resolved" |> member "id" |> to_string ))
;;

let lanes json =
  Yojson.Safe.Util.(json |> member "lanes" |> to_list)
  |> List.map (fun lane ->
    Yojson.Safe.Util.(lane |> member "id" |> to_string, lane |> member "declared" |> to_bool))
;;

let test_every_keeper_has_a_row_and_its_lane () =
  with_fleet ~directory_keepers:[ "both"; "rider" ] @@ fun config ->
  let json = resolved config in
  check
    (list (triple string string string))
    "one row per keeper in the directory or the assignments"
    [ "assigned", "explicit", "sol"
    ; "both", "explicit", "main"
    ; "rider", "default", "main"
    ]
    (assignment_rows json);
  check
    (list (pair string bool))
    "each order is listed once, whether or not a row resolves to it"
    [ "main", true; "sol", true; "small", true ]
    (lanes json)
;;

(* RFC exact-lane-walks-one-slot-list: every runtime's row says which kind
   of exact slot it is when a lane names it, from its protocol alone. ACP and
   the other official clients are CLI slots; the rest are HTTP slots. *)
let test_every_runtime_row_names_its_exact_slot_kind () =
  with_fleet ~directory_keepers:[] @@ fun config ->
  let rows = Yojson.Safe.Util.(resolved config |> member "runtimes" |> to_list) in
  let kind id =
    Yojson.Safe.Util.(
      List.find (fun row -> row |> member "id" |> to_string = id) rows
      |> member "exact_slot_kind"
      |> to_string)
  in
  check (list (pair string string)) "each row's kind"
    [ "fleet_claude.sonnet", "cli"; "fleet_codex.gpt-5.6-sol", "cli"; "fleet_http.small", "http" ]
    (List.map (fun id -> id, kind id)
       [ "fleet_claude.sonnet"; "fleet_codex.gpt-5.6-sol"; "fleet_http.small" ]);
  check bool "no exact_slot_group field is written" true
    (List.for_all (fun row -> Yojson.Safe.Util.member "exact_slot_group" row = `Null) rows)
;;

let () =
  run
    "runtime resolved fleet"
    [ ( "fleet"
      , [ test_case
            "every keeper has a row and its lane"
            `Quick
            test_every_keeper_has_a_row_and_its_lane
        ; test_case
            "every runtime row names its exact slot kind"
            `Quick
            test_every_runtime_row_names_its_exact_slot_kind
        ; test_case
            "resolved image admission distinguishes unreported declarations"
            `Quick
            (fun () -> with_fleet ~directory_keepers:[] @@ fun config ->
               let open Yojson.Safe.Util in
               let rows = resolved config |> member "runtimes" |> to_list in
               let row id = List.find (fun row -> row |> member "id" |> to_string = id) rows in
               let vision = row "fleet_codex.gpt-5.6-sol" in
               check bool "declared images reach a capable transport" true
                 (vision |> member "supports_image_input" |> to_bool);
               check bool "declaration is visible" true
                 (vision |> member "declared_image_input" |> to_bool);
               let undeclared = row "fleet_claude.sonnet" in
               check bool "Claude Code has effective image input without a declaration" true
                 (undeclared |> member "supports_image_input" |> to_bool);
               check bool "unreported stays null rather than false" true
                 (undeclared |> member "declared_image_input" = `Null))
        ] )
    ]
;;
