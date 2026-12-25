open Masc

module Types = Masc_domain

module Runtime_under_test = Server_routes_http_runtime

let test_request_authority () =
  match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> Alcotest.fail "test authority must be valid"
;;

module Server_routes_http_runtime = struct
  include Runtime_under_test

  let make_health_json ?listener request =
    Runtime_under_test.make_health_json
      ?listener
      ~request_authority:(test_request_authority ())
      request
  ;;

  let make_health_response_json ?listener request =
    Runtime_under_test.make_health_response_json
      ?listener
      ~request_authority:(test_request_authority ())
      request
  ;;
end

let () = Mirage_crypto_rng_unix.use_default ()

let with_env name value f =
  let saved = Sys.getenv_opt name in
  (match value with
   | Some v -> Unix.putenv name v
   | None -> Unix.putenv name "");
  Fun.protect ~finally:(fun () ->
      match saved with
      | Some prior -> Unix.putenv name prior
      | None -> Unix.putenv name "")
    f

let with_clean_base_path_env f = Adopted_workspace.with_adopted None f

let write_file path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let read_file path =
  In_channel.with_open_bin path In_channel.input_all

let repo_runtime_toml = "# repo runtime seed\n"

let canonical_path path =
  try Unix.realpath path with Unix.Unix_error _ -> path

(* [Sys.is_directory] stats through a link, so a directory alias is walked into
   and then refused by [Unix.rmdir] (ENOTDIR); a dangling link reads false from
   [Sys.file_exists] and is skipped, leaving the parent non-empty (#26648). The
   credential fixture below builds loop links exactly this way, so the cleanup
   must read each entry with [Unix.lstat] and remove only the link. *)
let rec rm_rf path =
  match Unix.lstat path with
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Sys.readdir path
    |> Array.iter (fun name -> rm_rf (Filename.concat path name));
    Unix.rmdir path
  | _ -> Sys.remove path

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect ~finally:(fun () -> rm_rf dir)
    (fun () -> with_clean_base_path_env (fun () -> f dir))

let with_cwd path f =
  let saved = Sys.getcwd () in
  Unix.chdir path;
  Fun.protect ~finally:(fun () -> Unix.chdir saved) f

let rec mkdir_p path =
  if path = "" || path = "." || path = "/" then
    ()
  else if Sys.file_exists path then
    ()
  else begin
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o755
  end

(* The example keeper must satisfy the fail-closed profile contract
   (#24144/#24226): a TOML without inline instructions requires a non-empty
   keeper.instructions, and a keeper whose profile fails to load is
   excluded from autoboot/bootable targets entirely — which silently removed
   "example" from every blocked-target expectation below (#28485 layer 2). *)
let write_example_keeper config =
  write_file
    (Filename.concat config "keepers/example.toml")
    "[keeper]\nactivation_mode = \"autonomous\"\ninstructions = \"example instructions\"\n"

let make_base_path_config_root root =
  let config =
    Filename.concat (Filename.concat root Common.masc_dirname) "config"
  in
  mkdir_p (Filename.concat config "prompts");
  mkdir_p (Filename.concat config "keepers");
  write_file (Filename.concat config "runtime.toml") repo_runtime_toml;
  write_file (Filename.concat config "prompts/keeper.md") "prompt";
  write_example_keeper config;
  config

let make_keeper_meta ?(paused = false) ?(name = "alpha")
    ?(trace_id = "trace-alpha-live")
    ?(updated_at = "2026-03-29T10:36:57Z") () =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [
          ("name", `String name);
          ("trace_id", `String trace_id);
          ("updated_at", `String updated_at);
        ])
  with
  | Ok meta ->
      { meta with paused }
  | Error err -> Alcotest.fail ("meta_of_json failed: " ^ err)

let make_task ?(title = "Task") ?(description = "") ~id ~status () : Types.task =
  {
    id;
    title;
    description;
    task_status = status;
    priority = 3;
    files = [];
    created_at = "2026-06-26T00:00:00Z";
    created_by = Some "test";
    predecessor_task_id = None;
    contract = None;
    handoff_context = None;
    cycle_count = 0;
    flaw_rejections = [];
    execution_links = Masc_domain.no_execution_links;
  }

let write_keeper_meta_exn config meta =
  match Keeper_meta_store.replace_snapshot config meta with
  | Ok () -> ()
  | Error err -> Alcotest.fail ("keeper meta write failed: " ^ err)

let with_owner_inventory config f =
  Eio.Switch.run @@ fun sw ->
  (match
     Keeper_owner_registry.install_from_store
       ~sw
       ~operation_runner:None
       config
   with
   | Ok _ -> ()
   | Error error ->
     Alcotest.fail (Keeper_owner_registry.install_error_to_string error));
  f ()

let with_running_keeper_metas ?(owner_inventory = true) config metas f =
  let base_path = config.Workspace.base_path in
  List.iter
    (fun (meta : Keeper_meta_contract.keeper_meta) ->
      Keeper_registry.For_testing.unregister ~base_path meta.name;
      ignore (Keeper_registry.For_testing.register ~base_path meta.name meta))
    metas;
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun (meta : Keeper_meta_contract.keeper_meta) ->
          Keeper_registry.For_testing.unregister ~base_path meta.name)
        metas)
    (fun () -> if owner_inventory then with_owner_inventory config f else f ())

(* A failed turn as production records it: the turn streak the health
   projection reads. The phase stays Running. *)
let mark_keeper_failing config (meta : Keeper_meta_contract.keeper_meta) =
  Keeper_registry.increment_turn_failures ~base_path:config.Workspace.base_path meta.name

(* A probe's fields are read while the request waits, so each has its phase.
   Full health times its sections in the body ([section_timings]). *)
let probe_phases =
  [ "health_build_identity"; "health_paths"; "health_dashboard_surface"; "health_response"
  ; "json_serialize" ]

let check_health_request_timing ~expected value =
  let phases = String.split_on_char ',' value |> List.map (fun entry ->
    match String.split_on_char ';' (String.trim entry) with
    | [name; duration] when String.starts_with ~prefix:"dur=" duration ->
      let ms = String.sub duration 4 (String.length duration - 4) |> float_of_string in
      Alcotest.(check bool) (name ^ " is finite nonnegative elapsed time") true
        (Float.is_finite ms && ms >= 0.);
      name
    | _ -> Alcotest.failf "malformed health timing entry: %s" entry) in
  Alcotest.(check (list string)) "each request phase appears exactly once"
    (List.sort String.compare expected)
    (List.sort String.compare phases)
