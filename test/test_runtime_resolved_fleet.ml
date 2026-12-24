(* The runtime view names the keeper fleet in two places: one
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

module View = Runtime_resolved_view

let load config = View.load ~now:0. ~config

let assignment_rows (view : View.t) =
  List.map
    (fun ({ keeper; assignment_source; resolved } : View.assignment) ->
       ( keeper
       , (match assignment_source with
          | Runtime_dispatch_lanes.Explicit -> "explicit"
          | Default -> "default")
       , match resolved with
         | Assignment_lane id -> id
         | Assignment_unavailable _ | Assignment_missing -> failf "%s has no lane" keeper ))
    view.assignments
;;

let lanes (view : View.t) =
  List.map
    (fun (lane : View.lane) ->
       ( lane.lane_id
       , match lane.origin with
         | Runtime_dispatch_lanes.Declared -> true
         | From_assignment -> false ))
    view.lanes
;;

let row (view : View.t) id =
  match List.find_opt (fun (row : View.runtime) -> row.runtime_id = id) view.runtimes with
  | Some row -> row
  | None -> failf "no row for runtime %s" id
;;

let test_every_keeper_has_a_row_and_its_lane () =
  with_fleet ~directory_keepers:[ "both"; "rider" ] @@ fun config ->
  let view = load config in
  check
    (list (triple string string string))
    "one row per keeper in the directory or the assignments"
    [ "assigned", "explicit", "sol"
    ; "both", "explicit", "main"
    ; "rider", "default", "main"
    ]
    (assignment_rows view);
  check
    (list (pair string bool))
    "each order is listed once, whether or not a row resolves to it"
    [ "main", true; "sol", true; "small", true ]
    (lanes view)
;;

(* RFC exact-lane-walks-one-slot-list: every runtime's row says which kind
   of exact slot it is when a lane names it, from its protocol alone. ACP and
   the other official clients are CLI slots; the rest are HTTP slots. *)
let test_every_runtime_row_names_its_exact_slot_kind () =
  with_fleet ~directory_keepers:[] @@ fun config ->
  let view = load config in
  let kind id =
    match (row view id).exact_slot_kind with
    | Exact_cli -> "cli"
    | Exact_http -> "http"
  in
  check (list (pair string string)) "each row's kind"
    [ "fleet_claude.sonnet", "cli"; "fleet_codex.gpt-5.6-sol", "cli"; "fleet_http.small", "http" ]
    (List.map (fun id -> id, kind id)
       [ "fleet_claude.sonnet"; "fleet_codex.gpt-5.6-sol"; "fleet_http.small" ])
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
            "an image reaches a runtime that declares it and one whose client takes it"
            `Quick
            (fun () -> with_fleet ~directory_keepers:[] @@ fun config ->
               let view = load config in
               check bool "declared images reach a capable transport" true
                 (row view "fleet_codex.gpt-5.6-sol").supports_image_input;
               check bool "Claude Code takes images without a declaration" true
                 (row view "fleet_claude.sonnet").supports_image_input)
        ] )
    ]
;;
