module Workspace = Masc.Workspace

module Keeper_registry = Masc.Keeper_registry

module Keeper_sandbox = Masc.Keeper_sandbox

module Keeper_sandbox_factory = Masc.Keeper_sandbox_factory

module Fs_compat = Fs_compat
module Json = Yojson.Safe.Util

(* ── Helpers ─────────────────────────────────────────────────────── *)

let with_env key value f =
  let prior = try Some (Sys.getenv key) with Not_found -> None in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () ->
      match prior with
      | Some v -> Unix.putenv key v
      | None -> Unix.putenv key "")
    f

let temp_dir () =
  let dir = Filename.temp_file "keeper_sandbox_docker_route_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with _ -> ()

let write_file path content =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) @@ fun () ->
  output_string oc content

let read_file path =
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in ic) @@ fun () ->
  really_input_string ic (in_channel_length ic)

let rec ensure_dir path =
  if path = "" || path = "." || path = "/" then ()
  else if Sys.file_exists path then ()
  else (
    let parent = Filename.dirname path in
    if parent <> path then ensure_dir parent;
    Unix.mkdir path 0o755)

let make_meta ~name ~sandbox () =
  let fields =
    [
      ("name", `String name);
      ("trace_id", `String ("trace-" ^ name));
    ]
  in
  let json =
    `Assoc fields
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta ->
    { meta with
      sandbox_profile = sandbox
    ; always_allow = Some true
    }
  | Error e -> Alcotest.fail e

let with_eio_fs f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing f

let setup ~sandbox f =
  with_eio_fs @@ fun () ->
  let base = temp_dir () in
  ensure_dir (Filename.concat base Common.masc_dirname);
  let config_dir =
    Filename.concat (Filename.concat base Common.masc_dirname) "config"
  in
  ensure_dir config_dir;
  let config = Workspace.default_config base in
  ensure_dir (Workspace.keepers_runtime_dir config);
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  Keeper_registry.For_testing.clear ();
  let meta = make_meta ~name:"acme-sandbox" ~sandbox () in
  let playground = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  ensure_dir playground;
  let repos_toml = Filename.concat config_dir "repositories.toml" in
  write_file repos_toml
    (Printf.sprintf
       "[repository.masc]\n\
        name = \"masc\"\n\
        url = \"%s\"\n\
        local_path = \"repos/masc\"\n\
        aliases = []\n\
        default_branch = \"main\"\n\
        status = \"Active\"\n\
        keepers = [\"acme-sandbox\"]\n\
        auto_sync = false\n\
        sync_interval = 300\n\
        created_at = 0\n\
        updated_at = 0\n"
       playground);
  f ~config ~meta ~playground

let setup_with_sandbox ~sandbox f =
  with_eio_fs @@ fun () ->
  let base = temp_dir () in
  ensure_dir (Filename.concat base Common.masc_dirname);
  let config_dir =
    Filename.concat (Filename.concat base Common.masc_dirname) "config"
  in
  ensure_dir config_dir;
  let config = Workspace.default_config base in
  ensure_dir (Workspace.keepers_runtime_dir config);
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  Keeper_registry.For_testing.clear ();
  let meta = make_meta ~name:"acme-sandbox" ~sandbox () in
  let playground = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  ensure_dir playground;
  let repos_toml = Filename.concat config_dir "repositories.toml" in
  write_file repos_toml
    (Printf.sprintf
       "[repository.masc]\n\
        name = \"masc\"\n\
        url = \"%s\"\n\
        local_path = \"repos/masc\"\n\
        aliases = []\n\
        default_branch = \"main\"\n\
        status = \"Active\"\n\
        keepers = [\"acme-sandbox\"]\n\
        auto_sync = false\n\
        sync_interval = 300\n\
        created_at = 0\n\
        updated_at = 0\n"
       playground);
  f ~config ~meta ~playground

let with_turn_sandbox_factory ~config ~meta f =
  let factory = Keeper_sandbox_factory.create ~config ~meta () in
  Fun.protect ~finally:(fun () -> Keeper_sandbox_factory.cleanup factory) @@ fun () ->
  f factory

let with_fake_docker script f =
  let dir = temp_dir () in
  let docker_path = Filename.concat dir "docker" in
  let gh_path = Filename.concat dir "gh" in
  let fake_gh_auth_status_ok =
    "#!/bin/sh\n\
     if [ \"$1\" = \"auth\" ] && [ \"$2\" = \"status\" ]; then\n\
       exit 0\n\
     fi\n\
     printf 'gh:%s\\n' \"$*\"\n\
     exit 0\n";
  in
  write_file docker_path script;
  write_file gh_path fake_gh_auth_status_ok;
  Unix.chmod docker_path 0o755;
  Unix.chmod gh_path 0o755;
  let path =
    match Sys.getenv_opt "PATH" with
    | Some prior when String.trim prior <> "" -> dir ^ ":" ^ prior
    | _ -> dir
  in
  Fun.protect ~finally:(fun () -> cleanup_dir dir) @@ fun () ->
  with_env "MASC_TEST_FAKE_DOCKER_PATH" docker_path @@ fun () ->
  with_env "PATH" path f

let message_mentions needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i = i + n <= h && (String.sub haystack i n = needle || scan (i + 1)) in
  scan 0

let parse_field raw field =
  Yojson.Safe.from_string raw |> Json.member field

let parse_string_field raw field =
  parse_field raw field |> Json.to_string_option

let response_mentions raw field needle =
  match parse_string_field raw field with
  | None -> false
  | Some s ->
      let len = String.length needle in
      let n = String.length s in
      let rec loop i =
        if i + len > n then false
        else if String.sub s i len = needle then true
        else loop (i + 1)
      in
      loop 0

let parse_bool_field raw field =
  parse_field raw field |> Json.to_bool_option

let parse_status_exit_code raw =
  match parse_field raw "status" |> Json.member "code" |> Json.to_int_option with
  | Some code -> code
  | None -> Alcotest.failf "missing status.code in %s" raw

let json_string_list values =
  `List (List.map (fun value -> `String value) values)

let tool_execute_typed_exec_args ?(argv = []) ~cwd program =
  `Assoc
    [
      ("argv", json_string_list (program :: argv));
      ("cwd", `String cwd);
      ("timeout_sec", `Float 5.0);
    ]

let tool_execute_command_args ~cwd script =
  `Assoc
    [
      ("command", `String script);
      ("cwd", `String cwd);
      ("timeout_sec", `Float 5.0);
    ]

let fake_docker_echo_script =
  "#!/bin/sh\n\
log_file=${MASC_KEEPER_TEST_DOCKER_LOG:-}\n\
state_inspect_count_file=\"$(dirname \"$0\")/echo-state-inspect.count\"\n\
read_count() { if [ -f \"$1\" ]; then cat \"$1\"; else printf '0'; fi }\n\
write_count() { printf '%s' \"$2\" > \"$1\"; }\n\
if [ -n \"$log_file\" ]; then\n\
  printf '%s\\n' \"$*\" >> \"$log_file\"\n\
fi\n\
if [ \"$1\" = \"info\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"image\" ] && [ \"$2\" = \"inspect\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"inspect\" ]; then\n\
  case \"$3\" in\n\
    *State.Running*)\n\
      count=$(read_count \"$state_inspect_count_file\")\n\
      count=$((count + 1))\n\
      write_count \"$state_inspect_count_file\" \"$count\"\n\
      if [ \"$count\" = \"1\" ]; then\n\
        printf 'no such container\\n' >&2\n\
        exit 1\n\
      fi\n\
      printf 'true\\n'\n\
      exit 0\n\
      ;;\n\
    *) printf 'fake-container-id\\n' ;;\n\
  esac\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"ps\" ]; then\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"exec\" ]; then\n\
  shift\n\
  while [ \"$#\" -gt 0 ]; do\n\
    case \"$1\" in\n\
      -i|--interactive) shift ;;\n\
      -w|--workdir|-e|--env|-u|--user) shift 2 ;;\n\
      --) shift; break ;;\n\
      *) shift; break ;;\n\
    esac\n\
  done\n\
  cat >/dev/null\n\
  printf 'stdout:%s\\n' \"$*\"\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"rm\" ]; then\n\
  exit 0\n\
fi\n\
if [ \"$1\" != \"run\" ]; then\n\
  printf 'unexpected docker invocation: %s\\n' \"$1\" >&2\n\
  exit 2\n\
fi\n\
shift\n\
while [ \"$#\" -gt 0 ]; do\n\
  if [ \"$1\" = \"alpine:test\" ]; then\n\
    shift\n\
    break\n\
  fi\n\
  shift\n\
done\n\
cat >/dev/null\n\
printf 'stdout:%s\\n' \"$*\"\n\
exit 0\n"
