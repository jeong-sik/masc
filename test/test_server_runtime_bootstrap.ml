module Types = Masc_domain

open Masc

module Runtime_under_test = Server_routes_http_runtime

(* The payload reports what should run and what does; which keepers are
   missing is the difference between the two lists. *)
let keepers_not_running json =
  let open Yojson.Safe.Util in
  let names key = json |> member key |> to_list |> List.map to_string in
  let executable = names "executable_keeper_names" in
  names "autoboot_enabled_keeper_names"
  |> List.filter (fun name -> not (List.mem name executable))
  |> List.sort_uniq String.compare

let test_request_authority () =
  match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> Alcotest.fail "test authority must be valid"
;;

module Server_routes_http_runtime = struct
  include Runtime_under_test

  let make_health_json ?listener ?section_timings_ref request =
    Runtime_under_test.make_health_json
      ?listener
      ?section_timings_ref
      ~request_authority:(test_request_authority ())
      request
  ;;

  let make_health_response_json ?listener request =
    Runtime_under_test.make_health_response_json
      ?listener
      ~request_authority:(test_request_authority ())
      request
  ;;

  module For_testing = struct
    include Runtime_under_test.For_testing

    let refresh_full_health_snapshot_now ?listener request =
      Runtime_under_test.For_testing.refresh_full_health_snapshot_now
        ?listener
        ~request_authority:(test_request_authority ())
        request
    ;;
  end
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

let with_explicit_test_config_root config_root f =
  with_env "MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE" (Some "1") @@ fun () ->
  with_env "MASC_CONFIG_DIR" (Some config_root) f

let with_config_input name value f =
  let saved_env = Sys.getenv_opt name in
  let saved_override = Config_boot_overrides.get_opt name in
  (match value with
   | Some v ->
       Unix.putenv name v;
       Config_boot_overrides.set name v
   | None ->
       Unix.putenv name "";
       Config_boot_overrides.clear name);
  Fun.protect
    ~finally:(fun () ->
      (match saved_env with
       | Some prior -> Unix.putenv name prior
       | None -> Unix.putenv name "");
      match saved_override with
      | Some prior -> Config_boot_overrides.set name prior
      | None -> Config_boot_overrides.clear name)
    f

let with_clean_base_path_env f =
  with_config_input "MASC_BASE_PATH" None @@ fun () ->
  with_config_input "MASC_BASE_PATH_RESOLUTION_SOURCE" None f

let write_file path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let read_file path =
  In_channel.with_open_bin path In_channel.input_all

let repo_runtime_toml = "# repo runtime seed\n"
let local_runtime_toml = "# local runtime seed\n"

let canonical_path path =
  try Unix.realpath path with Unix.Unix_error _ -> path

let project_root () =
  match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root when String.trim root <> "" -> root
  | _ -> Sys.getcwd ()

let read_all ic =
  let buf = Buffer.create 256 in
  (try
     while true do
       Buffer.add_channel buf ic 1024
     done
   with End_of_file -> ());
  Buffer.contents buf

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

(* [create_server_state] binds the process-wide Board backend to its workspace
   ([Board_dispatch.init_jsonl]), and the binding refuses a different workspace
   while one is bound. Each server-state test runs in its own temporary
   workspace, so it starts with no Board bound and leaves none behind. *)
let with_server_state_dir prefix f =
  with_temp_dir prefix (fun dir ->
      let unbind () =
        Board.reset_global_for_test ();
        Board_dispatch.reset_for_test ()
      in
      unbind ();
      Fun.protect ~finally:unbind (fun () -> f dir))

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

let test_keeper_msg_startup_recovery_settles_disk_only_running_request () =
  with_temp_dir "keeper-msg-startup-recovery" (fun base_path ->
    Eio_main.run @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let request_id = "startup_recovery_running_0" in
    let active_path =
      match
        Keeper_msg_async.For_testing.active_record_path ~base_path ~request_id
      with
      | Some path -> path
      | None -> Alcotest.fail "startup recovery request id was rejected"
    in
    mkdir_p (Filename.dirname active_path);
    `Assoc
      [ "schema_version", `Int Keeper_msg_async.For_testing.record_schema_version
      ; "request_id", `String request_id
      ; "keeper_name", `String "startup-recovery-keeper"
      ; "base_path", `String (Fs_compat.realpath base_path)
      ; "submitted_by", `String "startup-recovery-caller"
      ; "status", `String "running"
      ; "submitted_at", `Float 1.0
      ; "request_context", `Null
      ]
    |> Yojson.Safe.to_string
    |> Fs_compat.save_file active_path;
    let report =
      Server_bootstrap_maintenance.recover_keeper_msg_requests_on_startup
        ~base_path
    in
    Alcotest.(check int) "startup recovered one request" 1 report.lost;
    match
      Keeper_msg_async.poll
        ~base_path
        ~caller:"startup-recovery-caller"
        request_id
    with
    | Keeper_msg_async.Found { status = Keeper_msg_async.Lost _; _ } -> ()
    | Keeper_msg_async.Found entry ->
      Alcotest.failf
        "startup recovery retained status=%s"
        (Keeper_msg_async.status_to_string entry.status)
    | Keeper_msg_async.Absent
    | Keeper_msg_async.Unreadable _
    | Keeper_msg_async.Rejected _ ->
      Alcotest.fail "startup recovery lost the durable request row")
;;

(* The example keeper must satisfy the fail-closed profile contract
   (#24144/#24226): a TOML without inline instructions requires a non-empty
   keeper.instructions, and a keeper whose profile fails to load is
   excluded from autoboot/bootable targets entirely — which silently removed
   "example" from every blocked-target expectation below (#28485 layer 2). *)
let write_example_keeper config =
  write_file
    (Filename.concat config "keepers/example.toml")
    "[keeper]\nactivation_mode = \"autonomous\"\ninstructions = \"example instructions\"\n"

let make_config_root root =
  let config = Filename.concat root "config" in
  mkdir_p (Filename.concat config "prompts");
  mkdir_p (Filename.concat config "keepers");
  write_file (Filename.concat root "agent-core-models.toml") "legacy full catalog must be ignored";
  write_file (Filename.concat config "runtime.toml") repo_runtime_toml;
  write_file (Filename.concat config "prompts/keeper.md") "prompt";
  write_example_keeper config;
  config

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

let test_model_catalog_configuration_installs_explicit_env_override () =
  let env = function
    | "AGENT_CORE_MODEL_CATALOG" -> Some "/explicit/agent-core-models.toml"
    | _ -> None
  in
  let load_calls = ref [] in
  let set_calls = ref 0 in
  let result =
    Runtime_model_catalog_boot.configure_agent_core_model_catalog_env
      ~env
      ~load_catalog:(fun path ->
        load_calls := path :: !load_calls;
        Ok Llm_provider.Model_catalog.empty)
      ~publish_catalog:(fun (_ : Llm_provider.Catalog_snapshot.t) -> incr set_calls)
      ()
  in
  Alcotest.(check (option string))
    "explicit override path"
    (Some "/explicit/agent-core-models.toml")
    result;
  Alcotest.(check (list string))
    "load explicit catalog"
    [ "/explicit/agent-core-models.toml" ]
    (List.rev !load_calls);
  Alcotest.(check int) "set catalog override" 1 !set_calls

let test_model_catalog_configuration_rejects_before_publication () =
  let module Snapshot = Llm_provider.Catalog_snapshot in
  let previous = Snapshot.current () in
  Fun.protect ~finally:(fun () -> Snapshot.publish previous) (fun () ->
    let invalid = Llm_provider.Model_catalog.of_toml_string
      ~source:"bootstrap rejected fixture" {|[[providers]]
id = "unmapped-bootstrap-provider"
kind = "openai_compat"
base_url = "https://bootstrap.example.invalid"
request_path = "/v1/chat/completions"
auth = "none"
|} in
    Alcotest.(check bool) "missing capability declaration fails decoding" true
      (Result.is_error invalid);
    let env = function
      | "AGENT_CORE_MODEL_CATALOG" -> Some "/fixture/rejected-catalog.toml"
      | _ -> None in
    (match Runtime_model_catalog_boot.configure_agent_core_model_catalog_env
       ~env ~load_catalog:(fun _ -> invalid) () with
     | _ -> Alcotest.fail "invalid provider admission must stop bootstrap"
     | exception Env_config_core.Config_error detail ->
       Alcotest.(check bool) "diagnostic retains the catalog path" true
         (String_util.contains_substring detail "/fixture/rejected-catalog.toml"));
    Alcotest.(check bool) "bootstrap failure preserves whole prior selection" true
      (Snapshot.current () == previous))

let test_model_catalog_configuration_replaces_whole_selection () =
  let module Snapshot = Llm_provider.Catalog_snapshot in
  let previous = Snapshot.current () in
  Fun.protect ~finally:(fun () -> Snapshot.publish previous) (fun () ->
    let providers = match Llm_provider.Provider_catalog.of_json
      (Yojson.Safe.from_string
        {|{"schema_version":1,"providers":[{"id":"retired-bootstrap-provider","aliases":["retired-bootstrap-alias"],"kind":"openai_compat","base_url":"https://old.example.invalid","request_path":"/v1/chat/completions","auth":{"type":"none"},"capabilities_base":"openai_chat"}]}|}) with
      | Ok catalog -> catalog | Error detail -> Alcotest.fail detail in
    let original = Masc_test_deps.admit_catalogs ~models:None ~providers:(Some providers) in
    Snapshot.publish original;
    let env = function
      | "AGENT_CORE_MODEL_CATALOG" -> Some "/fixture/replacement-catalog.toml"
      | _ -> None in
    ignore (Runtime_model_catalog_boot.configure_agent_core_model_catalog_env
      ~env ~load_catalog:(fun _ -> Ok Llm_provider.Model_catalog.empty) ());
    let models, providers = Snapshot.sources (Snapshot.current ()) in
    Alcotest.(check bool) "replacement installs explicit model facts" true
      (Option.is_some models);
    Alcotest.(check bool) "full replacement selects no provider overlay" true
      (Option.is_none providers);
    Alcotest.(check bool) "replacement removes old overlay identity" true
      (Snapshot.find (Snapshot.current ()) "retired-bootstrap-alias" = None);
    Alcotest.(check bool) "captured selection retains old overlay identity" true
      (Option.is_some (Snapshot.find original "retired-bootstrap-alias")))

let test_config_load_failure_diagnostic_attributes_to_config () =
  let output =
    Server_runtime_bootstrap.config_load_failure_diagnostic
      ~detail:
        "/ws/.masc/config/runtime.toml: model entry \"m\" contains unknown \
         field(s): supports_extended_thinking"
  in
  Alcotest.(check bool)
    "names the configuration class, not a connection problem"
    true
    (String_util.contains_substring output "not a model connection problem");
  Alcotest.(check bool)
    "carries the config file path verbatim"
    true
    (String_util.contains_substring output "runtime.toml");
  Alcotest.(check bool)
    "names the next action"
    true
    (String_util.contains_substring output "masc runtime-verify <RUNTIME_ID>");
  Alcotest.(check bool)
    "never claims a model connection failure"
    false
    (String_util.contains_substring output "Model connection failed")
let test_model_catalog_configuration_delegates_to_agent_core_ambient () =
  let env _ = None in
  let result =
    Runtime_model_catalog_boot.configure_agent_core_model_catalog_env
      ~env
      ~agent_core_catalog:(fun () -> Some Llm_provider.Model_catalog.empty)
      ()
  in
  Alcotest.(check bool) "no explicit path resolution" true (Option.is_none result)

(* Instructions live in [keeper.instructions]; the TOML is the whole setup. *)
let write_keeper_instructions keepers_dir name body =
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    (Printf.sprintf "[keeper]\ninstructions = %S\n" body)

let write_config_root_keeper_toml ?(autoboot_enabled = true) config_root name =
  let keepers_dir = Filename.concat config_root "keepers" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    (Printf.sprintf
       "[keeper]\ninstructions = \"instructions-%s\"\nactivation_mode = %S\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n"
       name
       (if autoboot_enabled then "autonomous" else "manual"))

let write_basepath_keeper_toml base_path name =
  let keepers_dir =
    Filename.concat (Filename.concat (Filename.concat base_path Common.masc_dirname) "config")
      "keepers"
  in
  mkdir_p keepers_dir;
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
{|[keeper]
instructions = "example"
activation_mode = "on_demand"
sandbox_profile = "docker"
sandbox_image = "base"
|}
let find_free_port_from start =
  let rec loop attempts port =
    if attempts <= 0 then
      Alcotest.skip ()
    else
      let socket = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
      let next_port = if port >= 65535 then 9200 else port + 1 in
      Fun.protect
        ~finally:(fun () -> Unix.close socket)
        (fun () ->
          match Unix.bind socket (Unix.ADDR_INET (Unix.inet_addr_loopback, port)) with
          | () -> port
          | exception Unix.Unix_error
                        ((Unix.EADDRINUSE | Unix.EADDRNOTAVAIL | Unix.EPERM | Unix.EACCES), "bind", _) ->
              loop (attempts - 1) next_port
          | exception Unix.Unix_error (err, fn, arg) ->
              Alcotest.failf "find_free_port bind failed: %s (%s %s)"
                (Unix.error_message err) fn arg)
  in
  loop 2048 start

let find_free_port () =
  find_free_port_from (9200 + (Unix.getpid () mod 1000))

let openai_text_response ?(id = "chatcmpl-1") text =
  Printf.sprintf
    {|{"id":"%s","object":"chat.completion","model":"mock","choices":[{"index":0,"message":{"role":"assistant","content":"%s"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":1,"total_tokens":11}}|}
    id text

let start_mock_openai_server ~port ~response =
  let program = "python3" in
  let script =
    {|
import http.server
import sys

response = sys.argv[2].encode()

class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(response)))
        self.end_headers()
        self.wfile.write(response)

    do_GET = reply
    do_POST = reply

    def log_message(self, _format, *_args):
        pass

http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
|}
  in
  let pid =
    Unix.create_process_env
      program
      [| program; "-c"; script; string_of_int port; response |]
      (Unix.environment ())
      Unix.stdin
      Unix.stdout
      Unix.stderr
  in
  Unix.sleepf 0.1;
  pid

let merge_env_overrides overrides =
  let override_keys = List.map fst overrides in
  let is_override_key entry =
    match String.index_opt entry '=' with
    | None -> false
    | Some idx ->
      let key = String.sub entry 0 idx in
      List.mem key override_keys
  in
  let base =
    Unix.environment ()
    |> Array.to_list
    |> List.filter (fun entry -> not (is_override_key entry))
  in
  let injected = List.map (fun (k, v) -> k ^ "=" ^ v) overrides in
  Array.of_list (base @ injected)

(* A spawned main_eio does not know it is inside a test, so the library-side
   refusal (which keys on the executable being a test binary) does not reach
   it. Without a config home of its own, `masc init` records the sandbox
   workspace as the operator's default in ~/.config/masc/default-base-path,
   and the next process resolves its base path there until that directory
   vanishes -- two Server_runtime_bootstrap cases went red exactly that way on
   2026-09-10. One temp dir for the whole run: nothing here reads it back. *)
let spawned_config_home =
  lazy
    (let dir = Filename.temp_file "masc-test-config-home" "" in
     Sys.remove dir;
     Unix.mkdir dir 0o700;
     dir)

let main_eio_env_overrides overrides =
  let defaults =
    [ ("MASC_INTERNAL_MCP_TOKEN", "")
    ; ("MASC_HTTP_BASE_URL", "")
    ; ("MASC_HOST", "127.0.0.1")
    ; ("XDG_CONFIG_HOME", Lazy.force spawned_config_home)
    ]
  in
  let override_keys = List.map fst overrides in
  let filtered_defaults =
    List.filter (fun (k, _) -> not (List.mem k override_keys)) defaults
  in
  merge_env_overrides (filtered_defaults @ overrides)

let curl_health_status ~port =
  let url = Printf.sprintf "http://127.0.0.1:%d/health" port in
  let args =
    [|
      "curl";
      "-sS";
      "--http1.1";
      "--max-time";
      "1";
      "-o";
      "/dev/null";
      "-w";
      "%{http_code}";
      url;
    |]
  in
  let ic = Unix.open_process_args_in "curl" args in
  let output = read_all ic |> String.trim in
  match Unix.close_process_in ic with
  | Unix.WEXITED 0 -> int_of_string_opt output
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> None

let curl_ready_ok ~port =
  let url = Printf.sprintf "http://127.0.0.1:%d/health/ready" port in
  let args = [| "curl"; "-fsS"; "--http1.1"; "--max-time"; "2"; url |] in
  let ic = Unix.open_process_args_in "curl" args in
  let output = read_all ic |> String.trim in
  match Unix.close_process_in ic with
  | Unix.WEXITED 0 ->
    (try
       match Yojson.Safe.from_string output |> Yojson.Safe.Util.member "ready" with
       | `Bool true -> true
       | _ -> false
     with _ -> false)
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> false

let http_status_from_headers path =
  let lines = String.split_on_char '\n' (read_file path) in
  let rec loop = function
    | [] -> None
    | line :: rest ->
        let line = String.trim line in
        if String.starts_with ~prefix:"HTTP/" line then
          match String.split_on_char ' ' line with
          | _version :: code :: _ -> int_of_string_opt code
          | _ -> loop rest
        else
          loop rest
  in
  loop lines

let require_http_status_from_headers path =
  match http_status_from_headers path with
  | Some status -> status
  | None -> Alcotest.failf "missing HTTP status\nheaders:\n%s" (read_file path)

let header_value path key =
  let key = String.lowercase_ascii key ^ ":" in
  let lines = String.split_on_char '\n' (read_file path) in
  let rec loop = function
    | [] -> None
    | line :: rest ->
        let normalized = String.lowercase_ascii line in
        if String.starts_with ~prefix:key normalized then
          let value =
            match String.split_on_char ':' line with
            | _name :: rest -> String.concat ":" rest |> String.trim
            | [] -> ""
          in
          Some (String.trim (String.map (fun c -> if Char.equal c '\r' then ' ' else c) value))
        else
          loop rest
  in
  loop lines

let require_header_value path key =
  match header_value path key with
  | Some value -> value
  | None ->
      Alcotest.failf "missing %s\nheaders:\n%s" key (read_file path)

let parse_json_response_file path =
  let text = read_file path in
  let trimmed = String.trim text in
  if trimmed <> "" && (trimmed.[0] = '{' || trimmed.[0] = '[') then
    Yojson.Safe.from_string trimmed
  else
    let lines = String.split_on_char '\n' text in
    let rec loop = function
      | [] -> Alcotest.failf "no JSON payload found in %s" path
      | line :: rest ->
          let line = String.trim line in
          if String.starts_with ~prefix:"data: " line then
            Yojson.Safe.from_string (String.sub line 6 (String.length line - 6))
          else
            loop rest
    in
    loop lines

let curl_request_capture ?(headers = []) ~output_dir ~name ~method_ ~url ?payload () =
  let headers_path = Filename.concat output_dir (name ^ ".headers") in
  let body_path = Filename.concat output_dir (name ^ ".body") in
  let base_args =
    [
      "curl";
      "-sS";
      "--http1.1";
      "--max-time";
      "5";
      "-D";
      headers_path;
      "-o";
      body_path;
      "-X";
      method_;
      url;
      "-H";
      "Accept: application/json, text/event-stream";
    ]
  in
  let header_args =
    headers |> List.concat_map (fun header -> [ "-H"; header ])
  in
  let payload_args =
    match payload with
    | Some body -> [ "-d"; body ]
    | None -> []
  in
  let args = Array.of_list (base_args @ header_args @ payload_args) in
  let ic = Unix.open_process_args_in "curl" args in
  let _ = read_all ic in
  match Unix.close_process_in ic with
  | Unix.WEXITED 0 -> (headers_path, body_path)
  | Unix.WEXITED code ->
      Alcotest.failf "curl %s failed with exit %d" name code
  | Unix.WSIGNALED signal ->
      Alcotest.failf "curl %s signaled %d" name signal
  | Unix.WSTOPPED signal ->
      Alcotest.failf "curl %s stopped %d" name signal

(* What the kernel says about a child this test spawned. [Reaped] is a child
   whose exit status an earlier poll already collected. *)
type child_state =
  | Running
  | Exited of Unix.process_status
  | Reaped

let poll_child pid =
  match Unix.waitpid [Unix.WNOHANG] pid with
  | 0, _ -> Running
  | _, status -> Exited status
  | exception Unix.Unix_error (Unix.ECHILD, _, _) -> Reaped

let process_alive pid =
  match poll_child pid with
  | Running -> true
  | Exited _ | Reaped -> false

(* How a wait on a spawned server ended. A server that died while starting and
   a server that is still starting are different findings, and neither one is
   "this machine cannot run the test" (#48992). *)
type server_wait =
  | Reached
  | Died of Unix.process_status
  | Gone
  | Timed_out

let wait_for_server ~pid ~timeout_s ~interval_s reached =
  let deadline = Unix.gettimeofday () +. timeout_s in
  let rec loop () =
    if reached () then Reached
    else
      match poll_child pid with
      | Exited status -> Died status
      | Reaped -> Gone
      | Running ->
        if Unix.gettimeofday () >= deadline then Timed_out
        else begin
          Unix.sleepf interval_s;
          loop ()
        end
  in
  loop ()

let wait_for_health ~pid ~port ~timeout_s =
  wait_for_server ~pid ~timeout_s ~interval_s:0.1 (fun () ->
    match curl_health_status ~port with
    | Some 200 -> true
    | Some _ | None -> false)

let describe_process_status = function
  | Unix.WEXITED code -> Printf.sprintf "exited with status %d" code
  | Unix.WSIGNALED signal -> Printf.sprintf "was killed by signal %d" signal
  | Unix.WSTOPPED signal -> Printf.sprintf "was stopped by signal %d" signal

(* A spawned server that did not reach [what] fails the test. [wait] is one of
   the waits above without its [~timeout_s]. The log is printed with the
   failure because the temp dir is removed when the test returns. *)
let require_server_reached ~what ~timeout_s ~log_file wait =
  match wait ~timeout_s with
  | Reached -> ()
  | Died status ->
    Alcotest.failf "%s was not reached: the server %s.\nlog:\n%s" what
      (describe_process_status status)
      (read_file log_file)
  | Gone ->
    Alcotest.failf
      "%s was not reached: the server is no longer a child of this test, so its exit \
       status was already collected.\nlog:\n%s"
      what (read_file log_file)
  | Timed_out ->
    Alcotest.failf "%s was not reached: the server was still running after %.0fs.\nlog:\n%s"
      what timeout_s (read_file log_file)

let wait_for_process_exit ~pid ~timeout_s =
  let deadline = Unix.gettimeofday () +. timeout_s in
  let rec loop () =
    if not (process_alive pid) then
      true
    else if Unix.gettimeofday () >= deadline then
      false
    else begin
      Unix.sleepf 0.1;
      loop ()
    end
  in
  loop ()

let wait_for_startup_ready ~pid ~port ~timeout_s =
  wait_for_server ~pid ~timeout_s ~interval_s:0.2 (fun () -> curl_ready_ok ~port)

let cookie_value_from_set_cookie_headers headers_path =
  let prefix = Authz_browser_request.session_cookie ^ "=" in
  let prefix_len = String.length prefix in
  String.split_on_char '\n' (read_file headers_path)
  |> List.find_map (fun line ->
    let trimmed = String.trim line in
    match String.index_opt trimmed ':' with
    | None -> None
    | Some colon ->
      let name = String.lowercase_ascii (String.trim (String.sub trimmed 0 colon)) in
      if not (String.equal name "set-cookie")
      then None
      else (
        let rest =
          String.trim (String.sub trimmed (colon + 1) (String.length trimmed - colon - 1))
        in
        let pair =
          match String.index_opt rest ';' with
          | Some semi -> String.sub rest 0 semi
          | None -> rest
        in
        if String.starts_with ~prefix pair
        then Some (String.sub pair prefix_len (String.length pair - prefix_len))
        else None))

let curl_local_operator_session_headers ~output_dir ~base_path ~port =
  let key =
    match Authz_local_operator.read_key ~base_path with
    | Ok k -> k
    | Error err ->
      Alcotest.failf
        "local-operator.key missing after auto-bootstrap: %s"
        (Authz_local_operator.verify_error_to_string err)
  in
  let origin = Printf.sprintf "http://127.0.0.1:%d" port in
  let headers_path, body_path =
    curl_request_capture
      ~output_dir
      ~name:"local-login"
      ~method_:"POST"
      ~url:(origin ^ Login_routes.local_login_path)
      ~headers:[ "Content-Type: application/json"; "Origin: " ^ origin ]
      ~payload:(Yojson.Safe.to_string (`Assoc [ "key", `String key ]))
      ()
  in
  Alcotest.(check int)
    "local-login responds 200"
    200
    (require_http_status_from_headers headers_path);
  let cookie =
    match cookie_value_from_set_cookie_headers headers_path with
    | Some c -> c
    | None ->
      Alcotest.failf
        "local-login response omitted %s cookie:\n%s"
        Authz_browser_request.session_cookie
        (read_file headers_path)
  in
  let json = parse_json_response_file body_path in
  let csrf = Yojson.Safe.Util.(json |> member "csrf_token" |> to_string) in
  [ Printf.sprintf "Cookie: %s=%s" Authz_browser_request.session_cookie cookie
  ; "Origin: " ^ origin
  ; Printf.sprintf "%s: %s" Authz_browser_request.csrf_header csrf
  ]

(* These fixtures reach runtime catalog admission, rather than failing the
   TOML parser or exercising retired profile/route syntax. The optional model
   is deliberately absent from the embedded capability catalog. *)
let write_uncatalogued_only_runtime base_path =
  let config_root = Filename.concat base_path ".masc/config" in
  mkdir_p config_root;
  write_file
    (Filename.concat config_root "runtime.toml")
    {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"

[models.uncatalogued]
api-name = "startup-uncatalogued-fixture"
max-context = 8192

[local.uncatalogued]

[runtime]
default = "local.uncatalogued"
|}

let write_partial_catalog_runtime ~base_path ~endpoint ~default_runtime_id =
  let config_root = Filename.concat base_path ".masc/config" in
  mkdir_p config_root;
  write_file
    (Filename.concat config_root "runtime.toml")
    (Printf.sprintf
       {|[providers.custom]
protocol = "openai-compatible-http"
endpoint = %S

[models.stable]
api-name = "startup-catalogued-fixture"
max-context = 8192
tools-support = true

[models.stable.capabilities]
max-output-tokens = 512
thinking-control-format = "none"
supports-system-prompt = true

[models.uncatalogued]
api-name = "startup-uncatalogued-fixture"
max-context = 8192

[custom.stable]

[custom.uncatalogued]

[runtime]
default = %S
|}
       endpoint default_runtime_id)

(* The wait must end even when SIGTERM cannot stop the child: an unbounded
   waitpid turned one stalled shutdown into a suite-wide hang that also
   swallowed the failure message that names the child's own log (task-3902).
   SIGTERM first, then SIGKILL after a short grace; the descriptor close that
   every exit performs, forced or not, is what releases the lease byte. *)
let stop_process pid =
  let rec wait_until deadline =
    match Unix.waitpid [ Unix.WNOHANG ] pid with
    | 0, _ ->
      if Unix.gettimeofday () >= deadline
      then false
      else (Unix.sleepf 0.1; wait_until deadline)
    | _, _ -> true
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait_until deadline
    | exception Unix.Unix_error (Unix.ECHILD, _, _) -> true
  in
  (try Unix.kill pid Sys.sigterm with _ -> ());
  if not (wait_until (Unix.gettimeofday () +. 5.0)) then begin
    (try Unix.kill pid Sys.sigkill with _ -> ());
    if not (wait_until (Unix.gettimeofday () +. 10.0))
    then
      Alcotest.failf "child %d survived SIGTERM and SIGKILL; inspect it before retrying"
        pid
  end

let json_assoc = function
  | `Assoc fields -> fields
  | _ -> Alcotest.fail "expected JSON object"

let json_string_field name json =
  match List.assoc_opt name (json_assoc json) with
  | Some (`String value) -> value
  | Some _ -> Alcotest.failf "field %s is not a string" name
  | None -> Alcotest.failf "missing field %s" name

let json_bool_field name json =
  match List.assoc_opt name (json_assoc json) with
  | Some (`Bool value) -> value
  | Some _ -> Alcotest.failf "field %s is not a bool" name
  | None -> Alcotest.failf "missing field %s" name

let test_bootstrap_base_path_config_root_copies_shared_seed_but_not_keepers () =
  with_temp_dir "startup-config-bootstrap" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      let base_path = Filename.concat dir "base" in
      mkdir_p base_path;
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd repo @@ fun () ->
      (match Server_bootstrap_maintenance.with_initial_configuration ~base_path ~fresh_root:Server_bootstrap_maintenance.Seeded
         (fun ~runtime_config_path:_ ->
           Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path) with
       | Ok () -> () | Error detail -> Alcotest.fail detail);
      let config_root = Filename.concat base_path ".masc/config" in
      Alcotest.(check bool) "config root created" true (Sys.is_directory config_root);
      Alcotest.(check string) "runtime copied" repo_runtime_toml
        (read_file (Filename.concat config_root "runtime.toml"));
      Alcotest.(check bool)
        "legacy full model catalog not copied"
        false
        (Sys.file_exists (Filename.concat config_root "agent-core-models.toml"));
      Alcotest.(check bool) "prompt copied" true
        (Sys.file_exists
           (Filename.concat config_root "prompts/keeper.md"));
      Alcotest.(check bool) "keepers dir created" true
        (Sys.file_exists (Filename.concat config_root "keepers"));
      Alcotest.(check bool) "repo keeper TOML not copied" false
        (Sys.file_exists (Filename.concat config_root "keepers/example.toml")))

let test_created_root_populated_before_lock_is_not_fresh_seeded () =
  with_temp_dir "startup-populated-created-root" (fun dir ->
    let repo = Filename.concat dir "repo" in
    mkdir_p repo;
    let seed = make_config_root repo in
    mkdir_p (Filename.concat seed "keepers-default");
    write_file (Filename.concat seed "keepers-default/default-imp.toml") "[keeper]";
    let base_path = Filename.concat dir "base" in
    let config_root = Filename.concat base_path ".masc/config" in
    mkdir_p (Filename.dirname config_root);
    Unix.mkdir config_root 0o755;
    let runtime_path = Filename.concat config_root "runtime.toml" in
    (* Startup created the directory, but another writer populated it before
       startup acquired the configuration lock. The old created flag alone
       must not turn this into a full fresh install. *)
    write_file runtime_path "# operator configuration";
    with_env "MASC_CONFIG_DIR" None @@ fun () ->
    with_cwd repo @@ fun () ->
    (match Runtime.with_config_lock ~runtime_config_path:runtime_path (fun () ->
       Server_runtime_config_root_bootstrap.bootstrap_initial_config_root ~base_path ~created:true;
       Ok ()) with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    Alcotest.(check string) "competing writer bytes survive" "# operator configuration" (read_file runtime_path);
    Alcotest.(check bool) "populated root does not receive a fresh default roster" false
      (Sys.file_exists (Filename.concat config_root "keepers/default-imp.toml")))

(* The boot of a multi-account installation asks for [Refilled]: a root it
   made gets what a root that was there gets, and no Keeper definition. The
   same seed gives a single-user boot its default roster, so the absence
   below is of the request and not of the seed. The refilled directory of
   definitions is empty: a definition under any name, the default roster
   this build embeds among them, fails the case. *)
let test_fresh_config_root_is_filled_as_asked () =
  with_temp_dir "startup-fresh-root-as-asked" (fun dir ->
    let repo = Filename.concat dir "repo" in
    mkdir_p repo;
    let seed = make_config_root repo in
    mkdir_p (Filename.concat seed "keepers-default");
    write_file (Filename.concat seed "keepers-default/default-imp.toml") "[keeper]";
    with_env "MASC_CONFIG_DIR" None @@ fun () ->
    with_cwd repo @@ fun () ->
    let definitions_after fresh_root name =
      let base_path = Filename.concat dir name in
      mkdir_p base_path;
      (match Server_bootstrap_maintenance.with_initial_configuration ~base_path ~fresh_root
         (fun ~runtime_config_path:_ -> ()) with
       | Ok () -> () | Error detail -> Alcotest.fail detail);
      let config_root = Filename.concat base_path ".masc/config" in
      Alcotest.(check bool) (name ^ ": the Keeper definitions directory is made") true
        (Sys.file_exists (Filename.concat config_root "keepers"));
      Alcotest.(check bool) (name ^ ": the prompt of the seed is there") true
        (Sys.file_exists (Filename.concat config_root "prompts/keeper.md"));
      List.sort String.compare
        (Array.to_list (Sys.readdir (Filename.concat config_root "keepers")))
    in
    Alcotest.(check bool) "a seeded root receives the default roster" true
      (List.mem "default-imp.toml"
         (definitions_after Server_bootstrap_maintenance.Seeded "seeded"));
    Alcotest.(check (list string)) "a refilled root receives no Keeper definition" []
      (definitions_after Server_bootstrap_maintenance.Refilled "refilled"))

let test_bootstrap_base_path_config_root_backfills_missing_prompts () =
  with_temp_dir "startup-config-preserve" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      let base_path = Filename.concat dir "base" in
      let config_root = Filename.concat base_path ".masc/config" in
      mkdir_p config_root;
      write_file (Filename.concat config_root "runtime.toml") local_runtime_toml;
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd repo @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path;
      Alcotest.(check string) "existing runtime preserved" local_runtime_toml
        (read_file (Filename.concat config_root "runtime.toml"));
      Alcotest.(check bool) "keepers dir scaffolded" true
        (Sys.is_directory (Filename.concat config_root "keepers"));
      Alcotest.(check bool) "prompts dir scaffolded" true
        (Sys.is_directory (Filename.concat config_root "prompts"));
      Alcotest.(check bool) "versioned keeper not resurrected" false
        (Sys.file_exists (Filename.concat config_root "keepers/example.toml"));
      Alcotest.(check bool) "versioned prompt backfilled" true
        (Sys.file_exists
           (Filename.concat config_root "prompts/keeper.md"));
      Alcotest.(check string) "backfilled prompt content" "prompt"
        (read_file (Filename.concat config_root "prompts/keeper.md"));
      Alcotest.(check bool)
        "legacy full model catalog not backfilled"
        false
        (Sys.file_exists (Filename.concat config_root "agent-core-models.toml"));
      ())

let test_bootstrap_base_path_config_root_skips_explicit_config_override () =
  with_temp_dir "startup-config-explicit" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      let base_path = Filename.concat dir "base" in
      mkdir_p base_path;
      let explicit = Filename.concat dir "override-config" in
      mkdir_p explicit;
      with_env "MASC_CONFIG_DIR" (Some explicit) @@ fun () ->
      with_cwd repo @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path;
      Alcotest.(check bool) "base-path config not bootstrapped" false
        (Sys.file_exists (Filename.concat base_path ".masc/config")))

let test_initial_configuration_relative_override_matches_writer_path () =
  with_temp_dir "startup-relative-override" (fun dir ->
    let process_cwd = Filename.concat dir "process" in
    let base_path = Filename.concat dir "workspace" in
    mkdir_p process_cwd;
    mkdir_p base_path;
    let config_root = Filename.concat base_path "relative-config" in
    mkdir_p config_root;
    let runtime_path = Filename.concat config_root "runtime.toml" in
    write_file runtime_path "[runtime]";
    with_env "MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE" (Some "1") @@ fun () ->
    with_env "MASC_CONFIG_DIR" (Some "relative-config") @@ fun () ->
    with_env "MASC_BASE_PATH" (Some base_path) @@ fun () ->
    with_cwd process_cwd @@ fun () ->
    Config_dir_resolver.reset ();
    Fun.protect ~finally:Config_dir_resolver.reset (fun () ->
    match Server_bootstrap_maintenance.with_initial_configuration ~base_path ~fresh_root:Server_bootstrap_maintenance.Seeded
       (fun ~runtime_config_path ->
         Alcotest.(check string) "initial lock uses explicit workspace override" runtime_path runtime_config_path;
         Alcotest.(check (option string)) "runtime initialization and resume use writer path"
           (Some runtime_path) (Runtime.config_path ());
         Alcotest.(check string) "generic prompt readers use the same root" config_root
           (Config_dir_resolver.resolve ()).config_root.path;
         Alcotest.(check string) "constructor uses the same config root" config_root
           (Server_runtime_bootstrap.startup_config_resolution ~base_path).config_root.path) with
     | Ok () -> () | Error detail -> Alcotest.fail detail))

let test_startup_config_resolution_defaults_to_bootstrapped_root () =
  with_temp_dir "startup-config-activate" (fun dir ->
      let base_path = Filename.concat dir "base" in
      let config_root = Filename.concat base_path ".masc/config" in
      mkdir_p (Filename.concat config_root "prompts");
      mkdir_p (Filename.concat config_root "keepers");
      write_file (Filename.concat config_root "runtime.toml") "";
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      let resolution =
        Server_runtime_bootstrap.startup_config_resolution ~base_path
      in
      let expected = config_root in
      Alcotest.(check string) "returns base-path config root" expected
        resolution.Config_dir_resolver.config_root.path;
      Alcotest.(check (option string)) "env remains effectively unset" None
        ((Host_config.from_env ()).config_dir))

let test_startup_config_resolution_preserves_explicit_override () =
  with_temp_dir "startup-config-activate-explicit" (fun dir ->
      let base_path = Filename.concat dir "base" in
      let explicit = Filename.concat dir "custom-config" in
      mkdir_p (Filename.concat base_path ".masc/config");
      mkdir_p explicit;
      with_env "MASC_CONFIG_DIR" (Some explicit) @@ fun () ->
      let resolution =
        Server_runtime_bootstrap.startup_config_resolution ~base_path
      in
      Alcotest.(check string) "explicit override preserved" explicit
        resolution.Config_dir_resolver.config_root.path;
      Alcotest.(check (option string)) "env override unchanged" (Some explicit)
        (Sys.getenv_opt "MASC_CONFIG_DIR"))

let test_bootstrap_base_path_config_root_collapses_masc_input () =
  with_temp_dir "startup-config-collapse" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      let base_path = Filename.concat dir "base" in
      mkdir_p (Filename.concat base_path Common.masc_dirname);
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd repo @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root
        ~base_path:(Filename.concat base_path Common.masc_dirname);
      Alcotest.(check bool) "config root created under parent .masc" true
        (Sys.file_exists (Filename.concat base_path ".masc/config/runtime.toml"));
      Alcotest.(check bool) "nested .masc/.masc config not created" false
        (Sys.file_exists
           (Filename.concat base_path ".masc/.masc/config/runtime.toml")))
let test_config_bootstrap_mode_parses_env () =
  let check expected value =
    with_env "MASC_CONFIG_BOOTSTRAP" value @@ fun () ->
    Alcotest.(check string) (Printf.sprintf "mode for %s" (Option.value ~default:"<unset>" value))
      expected
      (match Server_runtime_config_root_bootstrap.config_bootstrap_mode () with
       | `Auto -> "auto" | `Empty -> "empty" | `Skip -> "skip")
  in
  check "auto" None;
  check "auto" (Some "");
  check "auto" (Some "auto");
  check "empty" (Some "empty");
  check "empty" (Some "EMPTY");
  check "skip" (Some "skip");
  check "skip" (Some "SKIP")

let test_bootstrap_empty_mode_creates_scaffold_without_files () =
  with_temp_dir "startup-empty-mode" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      let base_path = Filename.concat dir "base" in
      mkdir_p base_path;
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_env "MASC_CONFIG_BOOTSTRAP" (Some "empty") @@ fun () ->
      with_cwd repo @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path;
      let config_root = Filename.concat base_path ".masc/config" in
      Alcotest.(check bool) "config root created" true (Sys.is_directory config_root);
      Alcotest.(check bool) "keepers dir scaffolded" true
        (Sys.is_directory (Filename.concat config_root "keepers"));
      Alcotest.(check bool) "prompts dir scaffolded" true
        (Sys.is_directory (Filename.concat config_root "prompts"));
      Alcotest.(check bool) "runtime not copied" false
        (Sys.file_exists (Filename.concat config_root "runtime.toml"));
      Alcotest.(check bool) "keeper not copied" false
        (Sys.file_exists (Filename.concat config_root "keepers/example.toml")))

let test_bootstrap_skip_mode_creates_nothing () =
  with_temp_dir "startup-skip-mode" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      let base_path = Filename.concat dir "base" in
      mkdir_p base_path;
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_env "MASC_CONFIG_BOOTSTRAP" (Some "skip") @@ fun () ->
      with_cwd repo @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path;
      let config_root = Filename.concat base_path ".masc/config" in
      Alcotest.(check bool) "config root not created" false
        (Sys.file_exists config_root))

let test_constructor_is_pure () =
  with_temp_dir "startup-pure" (fun dir ->
      let agents_dir = Workspace.agents_dir (Workspace.default_config dir) in
      Fs_compat.mkdir_p agents_dir;
      write_file (Filename.concat agents_dir "alice.json") "{}";
      let state = Mcp_server.For_testing.create_state ~base_path:dir in
      Alcotest.(check int) "constructor does not restore persisted sessions" 0
        (List.length (Session.connected_agents state.Mcp_server.session_registry)))

let test_restore_persisted_sessions_uses_flat_agents_dir () =
  with_temp_dir "startup-scope" (fun dir ->
      let state = Mcp_server.For_testing.create_state ~base_path:dir in
      let agents = Workspace.agents_dir (Mcp_server.workspace_config state) in
      Fs_compat.mkdir_p agents;
      write_file (Filename.concat agents "test-agent.json") "{}";
      Server_runtime_bootstrap.restore_persisted_sessions state;
      let restored =
        Session.connected_agents state.Mcp_server.session_registry |> List.sort String.compare
      in
      Alcotest.(check (list string))
        "restore uses flat agents dir"
        [ "test-agent" ] restored)

let test_keeper_paths_use_masc_root () =
  with_temp_dir "startup-masc-root" (fun dir ->
      let config = Workspace.default_config dir in
      let keeper_dir = Keeper_fs.keeper_dir config in
      Alcotest.(check bool) "keeper dir under <base>/.masc" true
        (String.starts_with ~prefix:(Filename.concat dir Common.masc_dirname) keeper_dir))

let test_tool_usage_log_uses_masc_root () =
  with_temp_dir "startup-tool-usage-root" (fun dir ->
      Tool_usage_log.init ~base_path:dir ();
      Tool_usage_log.log_call
        ~on_io_failure:(fun ~site:_ _ -> ())
        ~tool_name:"keeper_tasks_list"
        ~disposition:(Tool_result.Completed ())
        ~caller:(Some "oracle");
      let expected_dir =
        Filename.concat (Filename.concat dir Common.masc_dirname) "tool_usage"
      in
      Alcotest.(check bool) "tool_usage dir under <base>/.masc" true
        (Sys.file_exists expected_dir && Sys.is_directory expected_dir);
      match Tool_usage_log.read_recent ~n:10 () with
      | [ row ] ->
        Alcotest.(check string)
          "tool_usage row preserves disposition"
          "completed"
          Yojson.Safe.Util.(row |> member "disposition" |> to_string);
        Alcotest.(check bool)
          "tool_usage row has no legacy success bool"
          true
          Yojson.Safe.Util.(row |> member "success" = `Null)
      | rows ->
        Alcotest.failf "expected one tool_usage row, got %d" (List.length rows))

let test_keeper_tool_call_log_uses_masc_root () =
  with_temp_dir "startup-tool-call-root" (fun dir ->
      Keeper_tool_call_log.reset_for_testing ();
      Fun.protect
        ~finally:Keeper_tool_call_log.reset_for_testing
        (fun () ->
          Keeper_tool_call_log.init ~base_path:dir ();
          Keeper_tool_call_log.log_call
            ~keeper_name:"oracle" ~tool_name:"keeper_tasks_list"
            ~input:(`Assoc []) ~output_text:"ok"
            ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
          let expected_dir =
            Filename.concat (Filename.concat dir Common.masc_dirname) "tool_calls"
          in
          Alcotest.(check bool) "tool_calls dir under <base>/.masc" true
            (Sys.file_exists expected_dir && Sys.is_directory expected_dir);
          Alcotest.(check int) "tool_call row readable"
            1
            (match Keeper_tool_call_log.read_recent ~n:10 () with
             | Ok rows -> List.length rows
             | Error (Keeper_tool_call_log.Index_unavailable detail) ->
               Alcotest.fail detail)))

let test_workspace_init_bootstraps_keeper_runtime_dirs () =
  with_temp_dir "startup-keeper-dirs" (fun dir ->
      let config = Workspace.default_config dir in
      ignore (Workspace.init config ~agent_name:None);
      let root_dir = Workspace.masc_dir config in
      let keeper_dir = Filename.concat root_dir "keepers" in
      let traces_dir = Filename.concat root_dir "traces" in
      Alcotest.(check bool) "keeper dir exists" true
        (Sys.file_exists keeper_dir && Sys.is_directory keeper_dir);
      Alcotest.(check bool) "traces dir exists" true
        (Sys.file_exists traces_dir && Sys.is_directory traces_dir))

let test_otel_exporter_setup_failure_is_soft () =
  Otel_spans.shutdown ~enabled:true ();
  let setup_called = ref false in
  let raised =
    try
      Otel_spans.setup_exporter_with ~enabled:true
        ~endpoint:"http://127.0.0.1:4318"
        ~setup:(fun () ->
          setup_called := true;
          failwith "synthetic otel exporter failure")
        ();
      false
    with _ -> true
  in
  Alcotest.(check bool) "setup invoked" true !setup_called;
  Alcotest.(check bool) "failure does not escape" false raised;
  Alcotest.(check bool) "exporter inactive after failure" false
    (Otel_spans.is_exporter_active ());
  Otel_spans.shutdown ~enabled:true ()

let test_otel_exporter_setup_does_not_block_maintenance_wiring () =
  Eio.Switch.run @@ fun sw ->
  let started, resolve_started = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let returned = ref false in
  Server_bootstrap_maintenance.Otel_for_testing.start_exporter_background
    ~sw
    (fun () ->
      Eio.Promise.resolve resolve_started ();
      Eio.Promise.await release);
  returned := true;
  Eio.Promise.await started;
  Alcotest.(check bool)
    "maintenance wiring returns while exporter setup is blocked"
    true
    !returned;
  Eio.Promise.resolve resolve_release ()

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
    execution_links = Masc_domain.no_execution_links;
    skills = [];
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

let dispatch_keeper_event config (meta : Keeper_meta_contract.keeper_meta) event =
  match
    Keeper_registry.dispatch_event
      ~base_path:config.Workspace.base_path
      meta.name
      event
  with
  | Ok _ -> ()
  | Error err ->
      Alcotest.fail
        ("keeper phase transition failed: "
        ^ Keeper_state_machine.transition_error_to_string err)

(* A failed turn as production records it: the turn streak the health
   projection reads, then the phase event. *)
let mark_keeper_failing config (meta : Keeper_meta_contract.keeper_meta) =
  Keeper_registry.increment_turn_failures ~base_path:config.Workspace.base_path meta.name;
  dispatch_keeper_event config meta
    (Keeper_state_machine.Turn_failed { consecutive = 1 })

let test_health_json_surfaces_durable_paused_keepers () =
  with_temp_dir "health-durable-paused-keepers" (fun dir ->
      let config_root = make_base_path_config_root dir in
      List.iter
        (write_config_root_keeper_toml config_root)
        [ "durable-paused" ];
      with_explicit_test_config_root config_root @@ fun () ->
      let previous_state = Server_auth.For_testing.snapshot_server_state () in
      Config_dir_resolver.reset ();
      Fun.protect
        ~finally:(fun () ->
          Server_auth.For_testing.restore_server_state @@ previous_state;
          Config_dir_resolver.reset ())
        (fun () ->
          let state = Mcp_server.For_testing.create_state ~base_path:dir in
          Server_auth.For_testing.restore_server_state @@ Some state;
          let config = (Mcp_server.workspace_config state) in
          write_keeper_meta_exn config
            (make_keeper_meta ~name:"durable-paused" ~trace_id:"trace-paused"
               ~paused:true ());
          write_keeper_meta_exn config
            (make_keeper_meta ~name:"durable-active" ~trace_id:"trace-active"
               ~paused:false ());
          let ledger_stimulus : Keeper_event_queue.stimulus =
            { post_id = "health-post-1"
            ; urgency = Immediate
            ; arrived_at = 1234.5
            ; payload =
                Keeper_event_queue.Board_signal
                  { kind = Keeper_event_queue.Post_created
                  ; author = ""
                  ; title = ""
                  ; content = ""
                  ; hearth = None
                  ; updated_at = None
                  ; audience = Keeper_event_queue.Audience_discoverable
                  }
            }
          in
          Keeper_reaction_ledger.record_event_queue_stimulus
            ~base_path:dir
            ~keeper_name:"durable-active"
            ledger_stimulus;
          let request = Httpun.Request.create `GET "/health" in
          let json = Server_routes_http_runtime.make_health_json request in
          let open Yojson.Safe.Util in
          let paused = json |> member "paused_keepers" in
          let fd_observation = json |> member "fd_observation" in
          let fd_accountant = json |> member "fd_accountant" in
          let disk_observation = json |> member "disk_observation" in
          let runtime_truth = json |> member "runtime_truth" in
          let fleet_safety = json |> member "keeper_fleet_safety" in
          let publication_recovery =
            json |> member "publication_recovery_activation"
          in
          let reaction_ledger = json |> member "keeper_reaction_ledger" in
          let durable_names =
            paused |> member "durable_names" |> to_list |> List.map to_string
          in
	          let names = paused |> member "names" |> to_list |> List.map to_string in
          Alcotest.(check int) "durable paused count" 1
            (paused |> member "durable_count" |> to_int);
          Alcotest.(check string)
            "pure test state exposes unavailable recovery activation"
            "unavailable"
            (publication_recovery |> member "status" |> to_string);
          Alcotest.(check string)
            "pure test state names its missing runtime"
            "non_runtime_state"
            (publication_recovery |> member "reason" |> to_string);
	          Alcotest.(check int) "registry paused count" 0
	            (paused |> member "registry_paused_count" |> to_int);
	          Alcotest.(check string) "registry paused semantics"
	            "registered keepers whose persisted meta has paused=true; this is not FSM phase=Running"
	            (paused |> member "registry_paused_semantics" |> to_string);
	          Alcotest.(check (list string)) "durable paused names"
	            [ "durable-paused" ] durable_names;
          Alcotest.(check int) "durable paused autoboot count" 1
            (paused |> member "autoboot_enabled_count" |> to_int);
          Alcotest.(check (list string)) "durable paused autoboot names"
            [ "durable-paused" ]
            (paused |> member "autoboot_enabled_names" |> to_list
             |> List.map to_string);
          let paused_details = paused |> member "details" |> to_list in
          let durable_paused_detail =
            paused_details
            |> List.find (fun detail ->
                 detail |> member "name" |> to_string = "durable-paused")
          in
          Alcotest.(check string) "pause kind" "unclassified_paused"
            (durable_paused_detail |> member "pause_kind" |> to_string);
          Alcotest.(check bool) "pause missing root cause" true
            (durable_paused_detail |> member "missing_pause_root_cause" |> to_bool);
          Alcotest.(check string) "pause detail keeps activation mode" "autonomous"
            (durable_paused_detail |> member "activation_mode" |> to_string);
          Alcotest.(check bool) "union includes durable paused keeper" true
            (List.exists (( = ) "durable-paused") names);
          Alcotest.(check bool) "union excludes active durable keeper" false
            (List.exists (( = ) "durable-active") names);
          Alcotest.(check int) "durable read errors" 0
            (paused |> member "read_error_count" |> to_int);
          Alcotest.(check string) "FD surface is observation-only"
            "observation_only"
            (fd_observation |> member "mode" |> to_string);
          ignore (fd_observation |> member "active_keepers" |> to_int);
          ignore (fd_observation |> member "nofile_probe_supported" |> to_bool);
          Alcotest.(check bool) "FD surface has no admission decision" true
            (fd_observation |> member "admission_decision" = `Null);
          Alcotest.(check string) "disk surface is observation-only"
            "observation_only"
            (disk_observation |> member "mode" |> to_string);
          Alcotest.(check bool) "disk surface has no admission decision" true
            (disk_observation |> member "admission" = `Null);
          ignore (fd_accountant |> member "fd_open" |> to_int_option);
          ignore (fd_accountant |> member "fd_limit" |> to_int_option);
          Alcotest.(check string) "runtime truth schema"
            "masc.runtime_truth.v1"
            (runtime_truth |> member "schema" |> to_string);
          Alcotest.(check string) "runtime truth source"
            "running_process"
            (runtime_truth |> member "source" |> to_string);
          Alcotest.(check string) "runtime truth effective base path"
            (canonical_path dir)
            (runtime_truth |> member "effective_base_path" |> to_string |> canonical_path);
          Alcotest.(check string) "runtime truth effective masc root"
            (Filename.concat dir ".masc" |> canonical_path)
            (runtime_truth |> member "effective_masc_root" |> to_string |> canonical_path);
          ignore (runtime_truth |> member "process_cwd" |> to_string);
          ignore (runtime_truth |> member "executable_path" |> to_string);
          ignore (runtime_truth |> member "executable_dir" |> to_string);
          ignore (runtime_truth |> member "keeper_fibers" |> to_int);
          ignore (runtime_truth |> member "fd_open" |> to_int_option);
          ignore (runtime_truth |> member "fd_limit" |> to_int_option);
          let fd_accountant_per_kind =
            fd_accountant |> member "per_kind" |> to_list
          in
          Alcotest.(check int) "health exposes all FD accountant kinds"
            (List.length Fd_accountant.all_kinds)
            (List.length fd_accountant_per_kind);
          List.iter
            (fun kind ->
              let kind_name = Fd_accountant.kind_to_string kind in
              let row =
                fd_accountant_per_kind
                |> List.find (fun row ->
                  String.equal (row |> member "kind" |> to_string) kind_name)
              in
              ignore (row |> member "active_operations" |> to_int))
            Fd_accountant.all_kinds;
          Alcotest.(check int) "health exposes typed FD error series"
            (List.length Fd_accountant.all_kinds
             * List.length Fd_accountant.all_resource_errors)
            (fd_accountant |> member "resource_errors" |> to_list |> List.length);
          Alcotest.(check int) "health exposes bootable keeper count" 1
            (fleet_safety |> member "bootable_keeper_count" |> to_int);
          Alcotest.(check int) "health exposes autoboot keeper count" 1
            (fleet_safety |> member "autoboot_enabled_keeper_count" |> to_int);
          Alcotest.(check int) "health exposes paused autoboot keeper count" 1
            (fleet_safety |> member "paused_autoboot_enabled_keeper_count" |> to_int);
          Alcotest.(check int) "health exposes target reaction capacity" 1
            (fleet_safety |> member "target_reaction_capacity_count" |> to_int);
          Alcotest.(check string) "health marks fleet blocked" "blocked"
            (fleet_safety |> member "status" |> to_string);
          Alcotest.(check string) "health marks fleet blocker"
            "no_executable_keeper_fibers"
            (fleet_safety |> member "blocker" |> to_string);
          Alcotest.(check bool) "health marks no executable fibers" true
            (fleet_safety |> member "no_executable_keeper_fibers" |> to_bool);
          Alcotest.(check bool) "health marks capacity below target" true
            (fleet_safety |> member "reaction_capacity_below_target" |> to_bool);
          Alcotest.(check int) "health exposes capacity shortfall" 1
            (fleet_safety |> member "reaction_capacity_shortfall_count" |> to_int);
          Alcotest.(check bool) "health fleet asks for operator action" true
            (fleet_safety |> member "operator_action_required" |> to_bool);
          Alcotest.(check string) "health reaction ledger degraded"
            "degraded"
            (reaction_ledger |> member "status" |> to_string);
          Alcotest.(check int) "health reaction ledger pending stimuli" 1
            (reaction_ledger |> member "pending_stimulus_count" |> to_int);
          Alcotest.(check bool) "health reaction ledger names pending reason" true
            (reaction_ledger |> member "status_reasons" |> to_list
             |> List.map to_string
             |> List.exists (String.equal "reaction_ledger_pending_stimulus"));
          Alcotest.(check bool)
            "top-level health preserves reaction ledger reason"
            true
            (json |> member "operator_action_reasons" |> to_list
             |> List.map to_string
             |> List.exists
                  (String.equal
                     "keeper_reaction_ledger:reaction_ledger_pending_stimulus"));
          Alcotest.(check bool) "health reaction ledger asks for operator action"
            true
            (reaction_ledger |> member "operator_action_required" |> to_bool)))

(* The dashboard snapshot rebuilds the light runtime resolution every tick;
   the full one and /health are built on request. In each, the paused and
   autoboot scan, the bootable set, the execution owners and the active-task
   bindings all name a Keeper that is declared, persisted and queue-holding,
   and that Keeper's metadata file is read once for all of them. The reads
   are counted through the fail-open decode counter: a metadata file that is
   JSON but not a Keeper meta bumps it on every read. *)
let test_fleet_projections_read_each_keeper_meta_once () =
  with_temp_dir "light-fleet-meta-read-once" (fun dir ->
    let config_root = make_config_root dir in
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let keeper_name = "example" in
        let meta_path = Keeper_types_profile.keeper_meta_path config keeper_name in
        mkdir_p (Filename.dirname meta_path);
        write_file meta_path "{}";
        let queue_dir =
          Filename.concat (Workspace.keepers_runtime_dir config) keeper_name
        in
        mkdir_p queue_dir;
        write_file
          (Filename.concat queue_dir Keeper_event_queue_persistence.snapshot_filename)
          "{}";
        let undecodable_meta_reads () =
          Otel_metric_store.metric_value_or_zero
            Keeper_metrics.(to_string MetaReadFailures)
            ~labels:[ ("keeper", "aggregate"); ("site", "meta_parse") ]
            ()
        in
        let reads_during f =
          let before = undecodable_meta_reads () in
          let value = f () in
          value, undecodable_meta_reads () -. before
        in
        let open Yojson.Safe.Util in
        let light, light_reads =
          reads_during (fun () ->
            `Assoc
              (Server_routes_http_runtime.keeper_fleet_runtime_resolution_light_fields ()))
        in
        Alcotest.(check int) "the declared Keeper is an autoboot target"
          1
          (light |> member "keeper_fleet_safety"
           |> member "autoboot_enabled_keeper_count" |> to_int);
        Alcotest.(check (float 0.0))
          "one read of the Keeper's metadata per light projection"
          1.0
          light_reads;
        let full, full_reads =
          reads_during (fun () ->
            `Assoc (Server_routes_http_runtime.keeper_fleet_runtime_resolution_fields ()))
        in
        Alcotest.(check int) "the full projection sees the same autoboot target"
          1
          (full |> member "keeper_fleet_safety"
           |> member "autoboot_enabled_keeper_count" |> to_int);
        Alcotest.(check (float 0.0))
          "one read of the Keeper's metadata per full projection"
          1.0
          full_reads;
        let tools, tools_reads =
          reads_during (fun () ->
            `Assoc (Server_routes_http_runtime.keeper_fleet_runtime_resolution_tools_fields ()))
        in
        Alcotest.(check (float 0.0))
          "one read of the Keeper's metadata per Tools projection" 1.0 tools_reads;
        Alcotest.(check bool) "Tools omits the unconsumed reaction ledger" true
          (not (List.mem_assoc "keeper_reaction_ledger" (to_assoc tools)));
        let (_ : Yojson.Safe.t), health_reads =
          reads_during (fun () ->
            Server_routes_http_runtime.make_health_json
              (Httpun.Request.create `GET "/health"))
        in
        Alcotest.(check (float 0.0))
          "one read of the Keeper's metadata per health response"
          1.0
          health_reads))

(* The full runtime resolution answers bootable with the boot path's rule.
   [boot_path_bootable_names] must name the set
   [Keeper_runtime.bootable_keeper_names] names; the meta scan's own
   [bootable_names] differs for a Keeper whose meta file is unreadable and
   whose profile does not load, so the full projection must not report it. *)
let test_full_runtime_resolution_bootable_follows_the_boot_path () =
  with_temp_dir "full-fleet-bootable-boot-path" (fun dir ->
    let config_root = make_config_root dir in
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let keepers_dir = Filename.concat config_root "keepers" in
        let declare name body =
          write_file (Filename.concat keepers_dir (name ^ ".toml")) body
        in
        let autonomous =
          "[keeper]\nactivation_mode = \"autonomous\"\ninstructions = \"answer\"\n"
        in
        declare "unreadable" "[keeper\n";
        let unreadable_meta = Keeper_types_profile.keeper_meta_path config "unreadable" in
        mkdir_p (Filename.dirname unreadable_meta);
        write_file unreadable_meta "{";
        declare "held" autonomous;
        write_keeper_meta_exn config (make_keeper_meta ~paused:true ~name:"held" ());
        declare "manual"
          "[keeper]\nactivation_mode = \"manual\"\ninstructions = \"answer\"\n";
        declare "declared-only" autonomous;
        let boot_path = List.sort compare (Keeper_runtime.bootable_keeper_names config) in
        let reading = Server_routes_http_runtime_fleet_scan.read_keeper_metas config in
        Alcotest.(check (list string))
          "the boot path admits the declared Keepers that are not held"
          [ "declared-only"; "example" ]
          boot_path;
        Alcotest.(check (list string))
          "boot_path_bootable_names names the boot path's set"
          boot_path
          (Server_routes_http_runtime_fleet_scan.boot_path_bootable_names reading);
        Alcotest.(check bool)
          "the meta scan's own bootable counts the unreadable Keeper"
          true
          (List.mem "unreadable"
             (Server_routes_http_runtime_fleet_scan.keeper_fleet_meta_scan reading)
               .bootable_names);
        let open Yojson.Safe.Util in
        let full = `Assoc (Server_routes_http_runtime.keeper_fleet_runtime_resolution_fields ()) in
        let tools = `Assoc (Server_routes_http_runtime.keeper_fleet_runtime_resolution_tools_fields ()) in
        List.iter (fun projection -> Alcotest.(check (list string))
          "the full projection reports the boot path's bootable set"
          boot_path
          (projection
           |> member "keeper_fleet_safety"
           |> member "bootable_keeper_names" |> to_list |> List.map to_string
           |> List.sort compare)) [full; tools];
        let static_paused_health projection =
          let health = projection |> member "paused_keepers_health" in
          let details = health |> member "details" |> to_list in
          Alcotest.(check bool) "full paused details remain populated" true (details <> []);
          let static_details = List.map (fun detail ->
            let elapsed = detail |> member "paused_elapsed_sec" |> to_float in
            Alcotest.(check bool) "pause elapsed is finite and nonnegative" true
              (Float.is_finite elapsed && elapsed >= 0.0);
            `Assoc (List.remove_assoc "paused_elapsed_sec" (to_assoc detail))) details in
          `Assoc (List.map (fun (key, value) ->
            key, if String.equal key "details" then `List static_details else value)
            (to_assoc health))
        in
        Alcotest.(check string) "Tools retains all static full paused fields and details"
          (static_paused_health full |> Yojson.Safe.to_string)
          (static_paused_health tools |> Yojson.Safe.to_string);
        Alcotest.(check bool) "full projection retains the reaction ledger" true
          (full |> member "keeper_reaction_ledger" <> `Null)))

let test_health_json_observes_owner_turn () =
  with_temp_dir "health-keeper-owner-work" (fun dir ->
    let config_root = make_config_root dir in
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let keeper_name = "example" in
        let config = Mcp_server.workspace_config state in
        write_keeper_meta_exn
          config
          (make_keeper_meta ~name:keeper_name ~trace_id:"trace-owner-health" ());
        Eio.Switch.run (fun sw ->
          (match
             Keeper_owner_registry.install_from_store
               ~sw
               ~operation_runner:None
               config
           with
           | Ok _ -> ()
           | Error error ->
             Alcotest.fail (Keeper_owner_registry.install_error_to_string error));
          let started, set_started = Eio.Promise.create () in
          let release, set_release = Eio.Promise.create () in
          Eio.Fiber.fork ~sw (fun () ->
            match
              Keeper_owner_registry.run_maintenance_if_idle
                ~base_path:dir
                ~keeper_name
                (fun () ->
                   Eio.Promise.resolve set_started ();
                   Eio.Promise.await release)
            with
            | Ok (`Ran ()) -> ()
            | Ok (`Busy _) -> Alcotest.fail "free Owner must admit"
            | Error error ->
              Alcotest.fail (Keeper_owner_registry.command_error_to_string error));
          Eio.Promise.await started;
          let request = Httpun.Request.create `GET "/health" in
          let json = Server_routes_http_runtime.make_health_json request in
          let open Yojson.Safe.Util in
          let owner = json |> member "keeper_owner" in
          Alcotest.(check string) "in-flight Owner is not health degradation"
            "ok"
            (owner |> member "status" |> to_string);
          Alcotest.(check int) "Owner exposes one in-flight Keeper"
            1
            (owner |> member "in_flight_keeper_count" |> to_int);
          Alcotest.(check bool)
            "in-flight work does not require an operator"
            false
            (owner |> member "operator_action_required" |> to_bool);
          let runtime_resolution =
            `Assoc
              (Server_routes_http_runtime.keeper_fleet_runtime_resolution_fields ())
          in
          let runtime_owner =
            runtime_resolution |> member "keeper_owner"
          in
          Alcotest.(check bool)
            "runtime resolution exposes Owner"
            true
            (runtime_owner |> member "schema" |> to_string = "masc.keeper_owner.v1");
          let light_runtime_resolution =
            `Assoc
              (Server_routes_http_runtime.keeper_fleet_runtime_resolution_light_fields ())
          in
          let light_runtime_owner =
            light_runtime_resolution |> member "keeper_owner"
          in
          Alcotest.(check bool)
            "light runtime resolution exposes Owner"
            true
            (light_runtime_owner |> member "schema" |> to_string = "masc.keeper_owner.v1");
          Eio.Promise.resolve set_release ())))

let test_health_json_surfaces_board_event_collection_failure () =
  with_temp_dir "health-board-event-collection-failure" (fun dir ->
    let config_root = make_config_root dir in
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Keeper_heartbeat_loop_board_events.For_testing.reset ();
    Fun.protect
      ~finally:(fun () ->
        Keeper_heartbeat_loop_board_events.For_testing.reset ();
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let keeper_name = "example" in
        Keeper_heartbeat_loop_board_events.For_testing.record_collection_failure
          ~base_path:dir
          ~keeper_name
          ~message:"board event store unavailable";
        let request = Httpun.Request.create `GET "/health" in
        let json = Server_routes_http_runtime.make_health_json request in
        let open Yojson.Safe.Util in
        let collection = json |> member "keeper_board_event_collection" in
        Alcotest.(check string) "board collection health degraded"
          "degraded"
          (collection |> member "status" |> to_string);
        Alcotest.(check int) "board collection failure count"
          1
          (collection |> member "failure_count" |> to_int);
        Alcotest.(check bool) "board collection failure reason surfaced"
          true
          (collection |> member "status_reasons" |> to_list
           |> List.map to_string
           |> List.exists (String.equal "board_event_collection_failure"));
        Alcotest.(check bool)
          "top-level health preserves board collection failure reason"
          true
          (json |> member "operator_action_reasons" |> to_list
           |> List.map to_string
           |> List.exists
                (String.equal
                   "keeper_board_event_collection:board_event_collection_failure"));
        let runtime_resolution =
          `Assoc
            (Server_routes_http_runtime.keeper_fleet_runtime_resolution_fields ())
        in
        let runtime_collection =
          runtime_resolution |> member "keeper_board_event_collection"
        in
        Alcotest.(check int)
          "runtime resolution exposes board collection failure count"
          1
          (runtime_collection |> member "failure_count" |> to_int);
        let light_runtime_resolution =
          `Assoc
            (Server_routes_http_runtime.keeper_fleet_runtime_resolution_light_fields ())
        in
        let light_runtime_collection =
          light_runtime_resolution |> member "keeper_board_event_collection"
        in
        Alcotest.(check int)
          "light runtime resolution exposes board collection failure count"
          1
          (light_runtime_collection |> member "failure_count" |> to_int)))

(* #39269: the full builder carries the skill_catalog section, and a rejected
   [skills] table reaches the top-level operator reasons through it. *)
let test_health_json_surfaces_rejected_skill_config () =
  with_temp_dir "health-skill-catalog" (fun dir ->
    let config_root = make_config_root dir in
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let request = Httpun.Request.create `GET "/health" in
        let open Yojson.Safe.Util in
        let skill_catalog json = json |> member "skill_catalog" in
        let unpublished = Server_routes_http_runtime.make_health_json request in
        Alcotest.(check string) "the full builder carries the section"
          "masc.skill_catalog.v1"
          (skill_catalog unpublished |> member "schema" |> to_string);
        (match
           Server_skill_snapshot_runtime.refresh_from_observation
             ~base_path:dir
             (Runtime.config_observation
                ~path:(Filename.concat config_root "runtime.toml")
                (* A source that leaves its anchor is rejected whatever the
                   read bound is; #39285 made an over-bound
                   resource-read-max-bytes an ignored key. *)
                "[skills]\n[[skills.sources]]\nid = \"rejected-source\"\n\
                 anchor = \"base-path\"\npath = \"../escape\"\naccess = \"read-only\"\n")
         with
         | Ok _ -> ()
         | Error error ->
           Alcotest.fail (Server_skill_snapshot_runtime.error_to_string error));
        let rejected = Server_routes_http_runtime.make_health_json request in
        Alcotest.(check string) "the fixture is a rejected [skills] table"
          "rejected"
          (skill_catalog rejected |> member "config_state" |> to_string);
        Alcotest.(check string) "a rejected [skills] table degrades the section"
          "degraded"
          (skill_catalog rejected |> member "status" |> to_string);
        Alcotest.(check bool) "the rollup carries the section's reason" true
          (rejected |> member "operator_action_reasons" |> to_list
           |> List.map to_string
           |> List.exists (String.starts_with ~prefix:"skill_catalog:"))))

let test_keeper_identity_drift_health_json_surfaces_config_meta_split () =
  with_temp_dir "keeper-identity-drift" (fun dir ->
    let config_root = make_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    write_config_root_keeper_toml config_root "mad-improver";
    write_file
      (Filename.concat (Filename.concat config_root "keepers") "operator.toml")
      "[keeper]\ninstructions = \"test keeper\"\nactivation_mode = \"manual\"\n";
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        write_keeper_meta_exn config
          (make_keeper_meta ~name:"omicron-improver" ~trace_id:"trace-omicron-improver" ());
        write_keeper_meta_exn config
          (make_keeper_meta ~name:"operator" ~trace_id:"trace-operator" ());
        let json =
          Server_routes_http_runtime_fleet_scan.keeper_identity_drift_health_json
            config
        in
        let open Yojson.Safe.Util in
        Alcotest.(check string) "drift schema" "masc.keeper_identity_drift.v1"
          (json |> member "schema" |> to_string);
        Alcotest.(check string) "drift status" "blocked"
          (json |> member "status" |> to_string);
        Alcotest.(check bool) "drift blocks on stale meta" true
          (json |> member "blocking" |> to_bool);
        Alcotest.(check string) "drift terminal reason"
          "runtime_meta_without_keeper_toml"
          (json |> member "terminal_reason" |> to_string);
        Alcotest.(check bool) "drift asks operator action" true
          (json |> member "operator_action_required" |> to_bool);
        Alcotest.(check (list string)) "configured names include disabled keepers"
          [ "mad-improver"; "operator" ]
          (json |> member "configured_keeper_names" |> to_list
           |> List.map to_string);
        Alcotest.(check (list string)) "materializable configured names"
          [ "mad-improver" ]
          (json |> member "materializable_configured_keeper_names" |> to_list
           |> List.map to_string);
        Alcotest.(check (list string)) "persisted meta includes disabled keeper"
          [ "omicron-improver"; "operator" ]
          (json |> member "persisted_meta_names" |> to_list |> List.map to_string);
        Alcotest.(check (list string)) "configured without meta"
          [ "mad-improver" ]
          (json |> member "configured_without_meta_names" |> to_list
           |> List.map to_string);
        Alcotest.(check (list string)) "meta without config"
          [ "omicron-improver" ]
          (json |> member "meta_without_config_names" |> to_list
           |> List.map to_string);
        Alcotest.(check string) "drift next action"
          "add_matching_keeper_toml_or_retire_stale_meta"
          (json |> member "next_action" |> to_string);
        let request = Httpun.Request.create `GET "/health" in
        let health = Server_routes_http_runtime.make_health_json request in
        Alcotest.(check string) "health exposes drift status" "blocked"
          (health |> member "keeper_identity_drift" |> member "status"
           |> to_string)))

let test_keeper_identity_drift_treats_explicit_autoboot_base_as_materializable
    () =
  with_temp_dir "keeper-identity-drift-base-autoboot" (fun dir ->
    let config_root = make_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    write_file
      (Filename.concat (Filename.concat config_root "keepers") "base.toml")
      "[keeper]\nactivation_mode = \"autonomous\"\n";
    write_keeper_instructions
      (Filename.concat config_root "keepers")
      "base"
      "default keeper\n";
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        write_keeper_meta_exn config
          (make_keeper_meta ~name:"base" ~trace_id:"trace-base" ());
        let json =
          Server_routes_http_runtime_fleet_scan.keeper_identity_drift_health_json
            config
        in
        let open Yojson.Safe.Util in
        Alcotest.(check string) "drift status" "ok"
          (json |> member "status" |> to_string);
        Alcotest.(check bool) "base meta does not block drift" false
          (json |> member "blocking" |> to_bool);
        Alcotest.(check (list string)) "materializable configured names"
          [ "base" ]
          (json |> member "materializable_configured_keeper_names" |> to_list
           |> List.map to_string);
        Alcotest.(check (list string)) "meta without config"
          []
          (json |> member "meta_without_config_names" |> to_list
           |> List.map to_string)))

let test_health_json_reports_unclassified_timeout_pause_without_mutation () =
  with_temp_dir "health-timeout-paused-without-policy" (fun dir ->
    let config_root = make_config_root dir in
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = (Mcp_server.workspace_config state) in
        let timeout_paused =
          make_keeper_meta
            ~name:"timeout-without-policy"
            ~trace_id:"trace-timeout-without-policy"
            ~paused:true
            ()
        in
        write_keeper_meta_exn config timeout_paused;
        let request = Httpun.Request.create `GET "/health" in
        let json = Server_routes_http_runtime.make_health_json request in
        let open Yojson.Safe.Util in
        let paused_details =
          json |> member "paused_keepers" |> member "details" |> to_list
        in
        let detail =
          paused_details
          |> List.find (fun row ->
               row |> member "name" |> to_string = "timeout-without-policy")
        in
        Alcotest.(check string) "pause kind" "unclassified_paused"
          (detail |> member "pause_kind" |> to_string)))

let test_health_json_reports_dormant_task_owner_as_advisory () =
  with_temp_dir "health-active-task-owner-without-fiber" (fun dir ->
    let config_root = make_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    write_config_root_keeper_toml ~autoboot_enabled:false config_root "omega";
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let executor =
          make_keeper_meta ~name:"omega" ~trace_id:"trace-omega" ()
        in
        write_keeper_meta_exn config executor;
        let task =
          make_task
            ~id:"task-active-owner"
            ~title:"Active keeper task"
            ~status:
              (Types.InProgress
                 {
                   assignee = executor.Keeper_meta_contract.name;
                   started_at = "2026-06-26T00:00:01Z";
                 })
            ()
        in
        Workspace.write_backlog config
          { Types.tasks = [ task ]; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 };
        let request = Httpun.Request.create `GET "/health" in
        let json = Server_routes_http_runtime.make_health_json request in
        let open Yojson.Safe.Util in
        let fleet_safety = json |> member "keeper_fleet_safety" in
        Alcotest.(check int) "health keeps autoboot target empty" 0
          (fleet_safety |> member "target_reaction_capacity_count" |> to_int);
        Alcotest.(check bool) "health does not report target no-executable" false
          (fleet_safety |> member "no_executable_keeper_fibers" |> to_bool);
        Alcotest.(check string) "health keeps dormant task owner advisory"
          "ok"
          (fleet_safety |> member "status" |> to_string);
        Alcotest.(check (option string)) "health keeps blocker empty" None
          (fleet_safety |> member "blocker" |> to_string_option);
        Alcotest.(check bool) "health excludes non-target dormant owner" false
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber"
           |> to_bool);
        Alcotest.(check int) "health exposes no non-target owner rows" 0
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_count"
           |> to_int);
        Alcotest.(check (list string)) "health exposes no dormant owner names"
          []
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_names"
           |> to_list
           |> List.map to_string);
        let dormant_tasks =
          fleet_safety
          |> member "active_task_owner_without_executable_fiber_tasks"
          |> to_list
        in
        Alcotest.(check int) "health exposes no dormant owner task row" 0
          (List.length dormant_tasks);
        (* The row the name promised. A manual keeper holding work was
           invisible here until 2026-09-15: no blocker, and no row either. *)
        Alcotest.(check int) "health exposes one autoboot-excluded owner row" 1
          (fleet_safety |> member "excluded_keeper_active_task_owner_count" |> to_int);
        let excluded =
          fleet_safety |> member "excluded_keeper_active_task_owners" |> to_list
        in
        (match excluded with
         | [ row ] ->
           Alcotest.(check string) "the row names the keeper" "omega"
             (row |> member "keeper_name" |> to_string);
           Alcotest.(check string) "and its task" "task-active-owner"
             (row |> member "task_id" |> to_string);
           Alcotest.(check string) "and why the boot path skips it"
             "declarative_autoboot_disabled"
             (row |> member "exclusion_reason" |> to_string);
           Alcotest.(check bool) "and does not blame the fleet" false
             (row |> member "fleet_blocking" |> to_bool)
         | rows -> Alcotest.failf "expected one excluded owner row, got %d" (List.length rows));
        Alcotest.(check string) "health documents active owner scan semantics"
          Server_routes_http_runtime_fleet_scan.active_task_owner_fiber_scan_semantics
          (fleet_safety |> member "active_task_owner_fiber_scan_semantics" |> to_string);
        Alcotest.(check int) "health has no scan errors" 0
          (fleet_safety |> member "active_task_owner_scan_error_count" |> to_int);
        Alcotest.(check bool) "health does not ask fleet operator action" false
          (fleet_safety |> member "operator_action_required" |> to_bool)))

let test_health_json_keeps_awaiting_verification_in_system_llm_lane () =
  with_temp_dir "health-awaiting-verification-system-llm" (fun dir ->
    let config_root = make_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let task =
          make_task
            ~id:"task-awaiting-system-llm-verdict"
            ~title:"Task awaiting system LLM completion verdict"
            ~status:
              (Types.AwaitingVerification
                 {
                   assignee = "producer-agent";
                   started_at = "2026-06-26T00:00:00Z";
                   submitted_at = "2026-06-26T00:00:01Z";
                   verification_id = "verification-system-llm-001";
                 })
            ()
        in
        Workspace.write_backlog config
          { Types.tasks = [ task ]; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 };
        let phase_counts :
            Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
          { running = 0; failing = 0; recovering = 0 }
        in
        let phase_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot =
          {
            counts = phase_counts;
            running_names = [];
            recovering_names = [];
            configuration_blocked_names = [];
            official_client_recovery_required_names = [];
          }
        in
        let execution_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot =
          { owners = []; executable_names = [] }
        in
        let fleet_safety =
          Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json
            ~meta_reading:
              (Some (Server_routes_http_runtime_fleet_scan.read_keeper_metas config))
            ~bootable_names:[]
            ~autoboot_scan:
              Server_routes_http_runtime_fleet_scan.empty_autoboot_keeper_scan
            ~phase_snapshot
            ~execution_snapshot
            ~phase_counts
            ~paused_keepers_json:(`Assoc [ ("count", `Int 0) ])
            ()
        in
        let open Yojson.Safe.Util in
        Alcotest.(check string) "pending verdict does not degrade Keeper fleet"
          "ok"
          (fleet_safety |> member "status" |> to_string);
        Alcotest.(check (option string)) "pending verdict is not a Keeper blocker"
          None
          (fleet_safety |> member "blocker" |> to_string_option);
        Alcotest.(check bool) "pending verdict is absent from Keeper blocker flag"
          false
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber"
           |> to_bool);
        Alcotest.(check int) "pending verdict has no Keeper blocker rows" 0
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_count"
           |> to_int);
        Alcotest.(check bool) "system LLM pending flag" true
          (fleet_safety |> member "completion_authority_pending" |> to_bool);
        Alcotest.(check int) "one completion authority pending row" 1
          (fleet_safety
           |> member "completion_authority_pending_task_count"
           |> to_int);
        let pending_tasks =
          fleet_safety |> member "completion_authority_pending_tasks" |> to_list
        in
        Alcotest.(check int) "one exact pending task row" 1
          (List.length pending_tasks);
        let pending_task = List.hd pending_tasks in
        Alcotest.(check string) "pending row preserves producer"
          "producer-agent"
          (pending_task |> member "producer_agent_name" |> to_string);
        Alcotest.(check string) "pending row preserves task id"
          "task-awaiting-system-llm-verdict"
          (pending_task |> member "task_id" |> to_string);
        Alcotest.(check string) "pending row preserves submission time"
          "2026-06-26T00:00:01Z"
          (pending_task |> member "submitted_at" |> to_string);
        let pending_task_fields =
          match pending_task with
          | `Assoc fields -> fields
          | _ -> Alcotest.fail "pending task row must be a JSON object"
        in
        Alcotest.(check bool) "pending row does not duplicate status"
          false
          (List.mem_assoc "task_status" pending_task_fields);
        Alcotest.(check string) "pending row preserves verification id"
          "verification-system-llm-001"
          (pending_task |> member "verification_id" |> to_string);
        Alcotest.(check string) "pending row identifies system LLM authority"
          "system_llm_completion_authority"
          (pending_task |> member "owner_kind" |> to_string);
        Alcotest.(check bool) "pending row cannot block Keeper fleet" false
          (pending_task |> member "fleet_blocking" |> to_bool);
        Alcotest.(check bool) "pending verdict does not ask Keeper operator action"
          false
          (fleet_safety |> member "operator_action_required" |> to_bool)))
let test_health_json_reports_non_keeper_active_task_owner_as_advisory () =
  with_temp_dir "health-non-keeper-active-task-owner" (fun dir ->
    let config_root = make_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let assignee = "codex-mcp-client" in
        (match
           Auth.save_raw_token_credential
             config.Workspace_utils_backend_setup.base_path
             ~agent_name:assignee ~role:Masc_domain.Worker
             ~raw_token:"codex-mcp-client-token"
         with
        | Ok _ -> ()
        | Error err ->
            Alcotest.failf "failed to seed external client credential: %s"
              (Masc_domain.masc_error_to_string err));
        let task =
          make_task
            ~id:"task-external-owner"
            ~title:"External client-owned task"
            ~status:
              (Types.InProgress
                 { assignee; started_at = "2026-06-26T00:00:01Z" })
            ()
        in
        Workspace.write_backlog config
          { Types.tasks = [ task ]; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 };
        let request = Httpun.Request.create `GET "/health" in
        let json = Server_routes_http_runtime.make_health_json request in
        let open Yojson.Safe.Util in
        let fleet_safety = json |> member "keeper_fleet_safety" in
        Alcotest.(check string) "health ignores external client task owner"
          "ok"
          (fleet_safety |> member "status" |> to_string);
        Alcotest.(check (option string)) "health has no blocker" None
          (fleet_safety |> member "blocker" |> to_string_option);
        Alcotest.(check bool) "external client owner is not a keeper blocker" false
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber"
           |> to_bool);
        Alcotest.(check int) "health exposes no blocking owner rows" 0
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_count"
           |> to_int);
        Alcotest.(check int) "health exposes one advisory owner row" 1
          (fleet_safety |> member "non_keeper_active_task_owner_count" |> to_int);
        let owners =
          fleet_safety |> member "non_keeper_active_task_owners" |> to_list
        in
        Alcotest.(check int) "one advisory owner row" 1 (List.length owners);
        let owner = List.hd owners in
        Alcotest.(check string) "advisory row agent" assignee
          (owner |> member "agent_name" |> to_string);
        Alcotest.(check string) "advisory row task id" "task-external-owner"
          (owner |> member "task_id" |> to_string);
        Alcotest.(check string) "advisory row owner kind" "non_keeper_client"
          (owner |> member "owner_kind" |> to_string);
        Alcotest.(check (list string)) "advisory actions come from the lifecycle"
          [ "cancel"; "release"; "submit_for_verification" ]
          (owner |> member "valid_next_actions" |> to_list |> List.map to_string);
        let submission = owner |> member "completion_submission" in
        Alcotest.(check string) "completion guidance uses the public transition schema"
          "masc_transition"
          (submission |> member "tool" |> to_string);
        Alcotest.(check string) "completion guidance names the actual task"
          "task-external-owner" (submission |> member "task_id" |> to_string);
        Alcotest.(check string) "completion guidance preserves the authenticated owner"
          assignee (submission |> member "authenticated_agent" |> to_string);
        Alcotest.(check string) "completion guidance submits for an independent verdict"
          (Masc_domain.task_action_to_string Masc_domain.Submit_for_verification)
          (submission |> member "action" |> to_string);
        Alcotest.(check bool) "advisory row does not block fleet" false
          (owner |> member "fleet_blocking" |> to_bool);
        Alcotest.(check (list string)) "health has no blocked keeper names"
          []
          (keepers_not_running fleet_safety);
        Alcotest.(check bool) "health does not ask operator action" false
          (fleet_safety |> member "operator_action_required" |> to_bool)))

(* An operator pause is a decision, already recorded. The work the keeper
   holds waits for that decision to change, and the fleet is not at fault
   for it. Until 2026-09-15 this scan derived "should be running" from the
   activation mode alone, which does not read [paused]: keeper rondo, paused
   by its operator the night before, still owned task-701, and the fleet
   read degraded with operator_action_required until somebody intervened --
   asking the operator to act on the pause they had just chosen. *)
let test_health_json_reports_paused_keeper_active_task_owner_as_advisory () =
  with_temp_dir "health-paused-keeper-active-task-owner" (fun dir ->
    let config_root = make_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    write_config_root_keeper_toml config_root "omega";
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let executor =
          make_keeper_meta ~name:"omega" ~trace_id:"trace-omega" ~paused:true ()
        in
        write_keeper_meta_exn config executor;
        let task =
          make_task
            ~id:"task-paused-owner"
            ~title:"Task held by a paused keeper"
            ~status:
              (Types.InProgress
                 {
                   assignee = executor.Keeper_meta_contract.name;
                   started_at = "2026-06-26T00:00:01Z";
                 })
            ()
        in
        Workspace.write_backlog config
          { Types.tasks = [ task ]; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 };
        let request = Httpun.Request.create `GET "/health" in
        let json = Server_routes_http_runtime.make_health_json request in
        let open Yojson.Safe.Util in
        let fleet_safety = json |> member "keeper_fleet_safety" in
        Alcotest.(check bool) "a paused owner is not a keeper blocker" false
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber"
           |> to_bool);
        Alcotest.(check int) "and leaves no blocking row" 0
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_count"
           |> to_int);
        (* The keeper being paused with an autobooting mode is its own
           pre-existing reading ([durable_paused_autoboot_enabled]); what
           this case pins is that the task it holds is not a second one. *)
        Alcotest.(check (option string)) "the only blocker is the pause itself"
          (Some "durable_paused_autoboot_enabled")
          (fleet_safety |> member "blocker" |> to_string_option);
        Alcotest.(check int) "the work is reported as one advisory row" 1
          (fleet_safety |> member "excluded_keeper_active_task_owner_count" |> to_int);
        match fleet_safety |> member "excluded_keeper_active_task_owners" |> to_list with
        | [ row ] ->
          Alcotest.(check string) "the row names the keeper" "omega"
            (row |> member "keeper_name" |> to_string);
          Alcotest.(check string) "and the task it holds" "task-paused-owner"
            (row |> member "task_id" |> to_string);
          Alcotest.(check string) "and why nothing is moving" "paused"
            (row |> member "exclusion_reason" |> to_string);
          Alcotest.(check bool) "and does not blame the fleet" false
            (row |> member "fleet_blocking" |> to_bool)
        | rows -> Alcotest.failf "expected one excluded owner row, got %d" (List.length rows)))

(* A keeper whose profile does not load: the scan cannot say whether the boot
   path would run it, so its work is neither a blocker nor an advisory row,
   and the profile error is reported by name. The mode-only reader this scan
   used to have read the same keeper as disabled and reported nothing, which
   let the dormant fixture above stand for a manual keeper with no
   [keeper.instructions]. The meta itself was read, so the scan still knows
   every other name is not a keeper: a task held by one stays a blocker. *)
let test_health_json_reports_unreadable_keeper_profile_as_scan_error () =
  with_temp_dir "health-unreadable-keeper-profile" (fun dir ->
    let config_root = make_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    write_file
      (Filename.concat (Filename.concat config_root "keepers") "omega.toml")
      "[keeper]\nactivation_mode = \"manual\"\n";
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let executor = make_keeper_meta ~name:"omega" ~trace_id:"trace-omega" () in
        write_keeper_meta_exn config executor;
        let in_progress ~id ~title assignee =
          make_task ~id ~title
            ~status:
              (Types.InProgress { assignee; started_at = "2026-06-26T00:00:01Z" })
            ()
        in
        let tasks =
          [ in_progress ~id:"task-unreadable-profile" ~title:"Held by omega"
              executor.Keeper_meta_contract.name
          ; in_progress ~id:"task-no-such-keeper" ~title:"Held by nobody" "ghost"
          ]
        in
        Workspace.write_backlog config
          { Types.tasks; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 };
        let request = Httpun.Request.create `GET "/health" in
        let json = Server_routes_http_runtime.make_health_json request in
        let open Yojson.Safe.Util in
        let fleet_safety = json |> member "keeper_fleet_safety" in
        Alcotest.(check (list string)) "the unreadable profile is one scan error, by name"
          [ "omega" ]
          (fleet_safety |> member "active_task_owner_scan_errors" |> to_list
           |> List.map (fun row -> row |> member "source" |> to_string));
        Alcotest.(check int) "its work is not an advisory row" 0
          (fleet_safety |> member "excluded_keeper_active_task_owner_count" |> to_int);
        Alcotest.(check (list string)) "and not a blocker; the ghost's task still is"
          [ "task-no-such-keeper" ]
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_tasks"
           |> to_list
           |> List.map (fun row -> row |> member "task_id" |> to_string))))

(* Three neighbours whose answers each come from their own reads, found by
   review before merge. omega is manual but a message started it: its fiber
   is doing the work, so no row may say the work waits. pi is paused and its
   profile does not load: the boot path reads the pause first, and so does
   this scan -- one answer, [paused]. beta's meta is corrupt: that hides
   whether some unknown name is a keeper, not the reason already read for
   pi. *)
let test_health_json_owner_rows_answer_from_each_keepers_own_reads () =
  with_temp_dir "health-owner-rows-own-reads" (fun dir ->
    let config_root = make_config_root dir in
    let keepers_dir = Filename.concat config_root "keepers" in
    Sys.remove (Filename.concat keepers_dir "example.toml");
    write_config_root_keeper_toml ~autoboot_enabled:false config_root "omega";
    write_file (Filename.concat keepers_dir "pi.toml")
      "[keeper]\nactivation_mode = \"autonomous\"\n";
    write_config_root_keeper_toml config_root "beta";
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        write_keeper_meta_exn config
          (make_keeper_meta ~name:"omega" ~trace_id:"trace-omega" ());
        write_keeper_meta_exn config
          (make_keeper_meta ~name:"pi" ~trace_id:"trace-pi" ~paused:true ());
        write_file (Keeper_types_profile.keeper_meta_path config "beta")
          "{ invalid keeper meta";
        let in_progress ~id assignee =
          make_task ~id ~title:id
            ~status:
              (Types.InProgress { assignee; started_at = "2026-06-26T00:00:01Z" })
            ()
        in
        let tasks =
          [ in_progress ~id:"task-omega-running" "omega"
          ; in_progress ~id:"task-pi-paused" "pi"
          ]
        in
        Workspace.write_backlog config
          { Types.tasks; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 };
        let phase_counts :
            Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
          { running = 1; failing = 0; recovering = 0 }
        in
        let phase_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot =
          {
            counts = phase_counts;
            running_names = [ "omega" ];
            recovering_names = [];
            configuration_blocked_names = [];
            official_client_recovery_required_names = [];
          }
        in
        let execution_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot =
          { owners = []; executable_names = [ "omega" ] }
        in
        let fleet_safety =
          Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json
            ~meta_reading:
              (Some (Server_routes_http_runtime_fleet_scan.read_keeper_metas config))
            ~bootable_names:[]
            ~autoboot_scan:
              Server_routes_http_runtime_fleet_scan.empty_autoboot_keeper_scan
            ~phase_snapshot
            ~execution_snapshot
            ~phase_counts
            ~paused_keepers_json:(`Assoc [ ("count", `Int 0) ])
            ()
        in
        let open Yojson.Safe.Util in
        let excluded =
          fleet_safety |> member "excluded_keeper_active_task_owners" |> to_list
          |> List.map (fun row ->
                 ( row |> member "keeper_name" |> to_string,
                   row |> member "exclusion_reason" |> to_string ))
        in
        Alcotest.(check (list (pair string string)))
          "only pi's work waits, and it waits on the pause"
          [ ("pi", "paused") ]
          excluded;
        Alcotest.(check (list string)) "beta's meta is the only scan error"
          [ "beta" ]
          (fleet_safety |> member "active_task_owner_scan_errors" |> to_list
           |> List.map (fun row -> row |> member "source" |> to_string));
        Alcotest.(check int) "and nobody is a blocker" 0
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_count"
           |> to_int)))

let test_health_json_preserves_active_task_owner_meta_read_error () =
  with_temp_dir "health-active-task-owner-meta-read-error" (fun dir ->
    let config_root = make_config_root dir in
    Sys.remove (Filename.concat (Filename.concat config_root "keepers") "example.toml");
    write_config_root_keeper_toml config_root "broken";
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        write_file (Keeper_types_profile.keeper_meta_path config "broken")
          "{ invalid keeper meta";
        let assignee = "keeper-broken-agent" in
        let task =
          make_task
            ~id:"task-active-owner-corrupt-meta"
            ~title:"Active keeper task with unreadable keeper meta"
            ~status:
              (Types.InProgress
                 { assignee; started_at = "2026-06-26T00:00:01Z" })
            ()
        in
        Workspace.write_backlog config
          { Types.tasks = [ task ]; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:02Z"; version = 2 };
        let phase_counts :
            Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
          { running = 0; failing = 0; recovering = 0 }
        in
        let phase_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot =
          {
            counts = phase_counts;
            running_names = [];
            recovering_names = [];
            configuration_blocked_names = [];
            official_client_recovery_required_names = [];
          }
        in
        let execution_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot =
          { owners = []; executable_names = [] }
        in
        let fleet_safety =
          Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json
            ~meta_reading:
              (Some (Server_routes_http_runtime_fleet_scan.read_keeper_metas config))
            ~bootable_names:[]
            ~autoboot_scan:
              Server_routes_http_runtime_fleet_scan.empty_autoboot_keeper_scan
            ~phase_snapshot
            ~execution_snapshot
            ~phase_counts
            ~paused_keepers_json:(`Assoc [ ("count", `Int 0) ])
            ()
        in
        let open Yojson.Safe.Util in
        Alcotest.(check string) "health leaves incomplete owner scan non-degraded"
          "ok"
          (fleet_safety |> member "status" |> to_string);
        Alcotest.(check bool) "health does not reinterpret read error as owner gap"
          false
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber"
           |> to_bool);
        Alcotest.(check int) "health has no active owner task rows" 0
          (fleet_safety
           |> member "active_task_owner_without_executable_fiber_count"
           |> to_int);
        Alcotest.(check int) "health preserves active owner scan error" 1
          (fleet_safety |> member "active_task_owner_scan_error_count" |> to_int);
        Alcotest.(check (list string)) "health records broken keeper scan error"
          [ "broken" ]
          (fleet_safety |> member "active_task_owner_scan_errors" |> to_list
           |> List.map (fun row -> row |> member "source" |> to_string));
        Alcotest.(check bool) "health does not ask action for incomplete scan"
          false
          (fleet_safety |> member "operator_action_required" |> to_bool)))

let test_health_json_degrades_recovery_backed_owner_scan () =
  with_temp_dir "health-recovery-backed-owner-scan" (fun dir ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Fun.protect
      ~finally:(fun () -> Server_auth.For_testing.restore_server_state @@ previous_state)
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        Workspace.write_backlog config
          {
            Types.tasks = [];
            task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = [];
            last_updated = "2026-08-03T00:00:00Z";
            version = 1;
          };
        write_file (Workspace.backlog_path config) "{ invalid backlog";
        let phase_counts :
            Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
          { running = 0; failing = 0; recovering = 0 }
        in
        let execution_snapshot :
            Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot =
          { owners = []; executable_names = [] }
        in
        let fleet_safety =
          Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json
            ~meta_reading:
              (Some (Server_routes_http_runtime_fleet_scan.read_keeper_metas config))
            ~bootable_names:[]
            ~autoboot_scan:
              Server_routes_http_runtime_fleet_scan.empty_autoboot_keeper_scan
            ~execution_snapshot
            ~phase_counts
            ~paused_keepers_json:(`Assoc [ ("count", `Int 0) ])
            ()
        in
        let open Yojson.Safe.Util in
        Alcotest.(check string)
          "recovery-backed observation degrades fleet health"
          "degraded"
          (fleet_safety |> member "status" |> to_string);
        (* The dashboard reads this schema through an equality, not two
           independent fields: store-normalizers.ts:594 asserts
           [operator_action_required === (status !== 'ok')] and, when the two
           disagree, throws the payload away for a synthesized row reading
           status "blocked" with blocker "current_fact_invalid" -- a severity
           the fleet never reported and a blocker name the server never sends,
           with every real count replaced by null. This test held the status
           half only, so the verdict could drift out from under it. *)
        Alcotest.(check bool)
          "and the verdict the dashboard compares it against agrees"
          true
          (fleet_safety |> member "operator_action_required" |> to_bool);
        Alcotest.(check int)
          "recovery-backed observation records one scan error"
          1
          (fleet_safety |> member "active_task_owner_scan_error_count" |> to_int);
        let errors =
          fleet_safety |> member "active_task_owner_scan_errors" |> to_list
        in
        Alcotest.(check (list string))
          "recovery provenance identifies backlog"
          [ "backlog" ]
          (List.map (fun row -> row |> member "source" |> to_string) errors);
        Alcotest.(check bool)
          "recovery provenance names the snapshot"
          true
          (errors
           |> List.hd
           |> member "error"
           |> to_string
           |> fun error -> String_util.contains_substring error "observing recovery snapshot")))

let test_health_json_reuses_canonical_owner_execution_snapshot () =
  with_temp_dir "health-canonical-owner-execution-snapshot" (fun dir ->
    let config_root = make_base_path_config_root dir in
    write_config_root_keeper_toml
      ~autoboot_enabled:false
      config_root
      "canonical-meta-manual";
    write_config_root_keeper_toml config_root "canonical-meta-paused";
    with_explicit_test_config_root config_root @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let cached_missing =
          make_keeper_meta
            ~name:"canonical-meta-missing"
            ~trace_id:"trace-canonical-meta-missing"
            ()
        in
        let cached_manual =
          make_keeper_meta
            ~name:"canonical-meta-manual"
            ~trace_id:"trace-canonical-meta-manual"
            ()
        in
        let paused =
          make_keeper_meta
            ~paused:false
            ~name:"canonical-meta-paused"
            ~trace_id:"trace-canonical-meta-paused"
            ()
        in
        let cached_owners = [ cached_missing; cached_manual; paused ] in
        List.iter
          (fun (meta : Keeper_meta_contract.keeper_meta) ->
            Keeper_registry.For_testing.unregister
              ~base_path:config.Workspace.base_path
              meta.name;
            ignore
              (Keeper_registry.register_offline
                 ~base_path:config.Workspace.base_path
                 meta.name
                 meta);
            Keeper_event_queue_persistence.persist
              ~base_path:config.Workspace.base_path
              ~keeper_name:meta.name
              Keeper_event_queue.empty)
          cached_owners;
        Fun.protect
          ~finally:(fun () ->
            List.iter
              (fun (meta : Keeper_meta_contract.keeper_meta) ->
                Keeper_registry.For_testing.unregister
                  ~base_path:config.Workspace.base_path
                  meta.name)
              cached_owners)
          (fun () ->
            write_keeper_meta_exn
              config
              { cached_manual with activation_mode = Masc.Keeper_activation_mode.Manual };
            write_keeper_meta_exn config { paused with paused = true };
            with_owner_inventory config (fun () ->
            let missing_meta_path =
              Keeper_types_profile.keeper_meta_path config cached_missing.name
            in
            if Sys.file_exists missing_meta_path then Sys.remove missing_meta_path;
            let request = Httpun.Request.create `GET "/health" in
            let json = Server_routes_http_runtime.make_health_json request in
            let open Yojson.Safe.Util in
            let fleet_safety = json |> member "keeper_fleet_safety" in
            Alcotest.(check int)
              "offline cached registry owners are not running"
              0
              (fleet_safety |> member "running_keeper_fiber_count" |> to_int);
            Alcotest.(check int)
              "offline owners are not executable even when recoverable"
              0
              (fleet_safety |> member "executable_keeper_fiber_count" |> to_int);
            Alcotest.(check (list string))
              "canonical execution snapshot exposes no executable names"
              []
              (fleet_safety
               |> member "executable_keeper_names"
               |> to_list
               |> List.map to_string);
            let queue_owners =
              json
              |> member "keeper_event_queue"
              |> member "keepers"
              |> to_list
            in
            let owner name =
              List.find
                (fun row ->
                  String.equal
                    (row |> member "keeper_name" |> to_string)
                    name)
                queue_owners
            in
            Alcotest.(check string)
              "missing durable meta stays owner-local unknown"
              "unclassified"
              (owner cached_missing.name
               |> member "owner_lifecycle"
               |> to_string);
            Alcotest.(check string)
              "manual owner remains recoverable for requested work"
              "recoverable"
              (owner cached_manual.name
               |> member "owner_lifecycle"
               |> to_string);
            Alcotest.(check string)
              "durable pause overrides the unpaused registry cache"
              "paused_dead"
              (owner paused.name |> member "owner_lifecycle" |> to_string)))))
;;

let test_health_json_capacity_uses_execution_snapshot () =
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () -> Server_auth.For_testing.restore_server_state @@ previous_state)
    (fun () ->
      Server_auth.For_testing.restore_server_state @@ None;
      let running_names = [ "running-a"; "running-b"; "running-c" ] in
      let recovering_names =
        [ "recovering-a"; "recovering-b"; "recovering-c"; "recovering-d" ]
      in
      let target_names = running_names @ recovering_names in
      let phase_counts :
          Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
        { running = 3; failing = 4; recovering = 4 }
      in
      let phase_snapshot :
          Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot =
        { counts = phase_counts
        ; running_names
        ; recovering_names
        ; configuration_blocked_names = []
        ; official_client_recovery_required_names = []
        }
      in
      let execution_snapshot :
          Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot =
        { owners = []; executable_names = [ "running-a" ] }
      in
      let fleet_safety =
        Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json ~meta_reading:None
          ~bootable_names:target_names
          ~autoboot_scan:
            { autoboot_names = target_names; read_errors = [] }
          ~phase_snapshot
          ~execution_snapshot
          ~phase_counts
          ~paused_keepers_json:(`Assoc [ ("count", `Int 0) ])
          ()
      in
      let open Yojson.Safe.Util in
      Alcotest.(check int)
        "canonical capacity comes only from the execution snapshot"
        1
        (fleet_safety |> member "executable_keeper_fiber_count" |> to_int);
      Alcotest.(check int)
        "phase counts do not conceal executable shortfall"
        6
        (fleet_safety |> member "reaction_capacity_shortfall_count" |> to_int);
      Alcotest.(check bool)
        "capacity verdict uses executable truth"
        true
        (fleet_safety |> member "reaction_capacity_below_target" |> to_bool);
      Alcotest.(check string)
        "partial executable capacity degrades the fleet"
        "degraded"
        (fleet_safety |> member "status" |> to_string);
      Alcotest.(check bool)
        "partial executable capacity requires operator action"
        true
        (fleet_safety |> member "operator_action_required" |> to_bool))
;;

let test_health_json_keeps_in_flight_running_keeper_executable () =
  with_temp_dir "health-in-flight-running-executable" (fun dir ->
    let config_root = make_config_root dir in
    let keeper_name = "in-flight-running" in
    write_config_root_keeper_toml config_root keeper_name;
    with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let meta =
          make_keeper_meta
            ~name:keeper_name
            ~trace_id:"trace-in-flight-running"
            ()
          |> fun meta ->
          { meta with
            activation_mode = Masc.Keeper_activation_mode.Autonomous
          }
        in
        write_keeper_meta_exn config meta;
        with_running_keeper_metas ~owner_inventory:false config [ meta ] (fun () ->
          Eio.Switch.run (fun sw ->
          (match
             Keeper_owner_registry.install_from_store
               ~sw
               ~operation_runner:None
               config
           with
           | Ok _ -> ()
           | Error error ->
             Alcotest.fail (Keeper_owner_registry.install_error_to_string error));
          match
            Keeper_owner_registry.run_maintenance_if_idle
              ~base_path:dir
              ~keeper_name
              (fun () ->
                let meta_reading =
                  Server_routes_http_runtime_fleet_scan.read_keeper_metas config
                in
                let execution_snapshot =
                  Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot
                    meta_reading
                in
                let phase_snapshot =
                  Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot
                    ~base_path:dir
                    ()
                in
                Server_routes_http_runtime_fleet_scan
                .keeper_fleet_safety_health_json ~meta_reading:(Some meta_reading)
                  ~bootable_names:[ keeper_name ]
                  ~autoboot_scan:
                    { autoboot_names = [ keeper_name ]; read_errors = [] }
                  ~phase_snapshot
                  ~execution_snapshot
                  ~base_path:dir
                  ~phase_counts:phase_snapshot.counts
                  ~paused_keepers_json:(`Assoc [ ("count", `Int 0) ])
                  ())
          with
          | Error error ->
            Alcotest.fail (Keeper_owner_registry.command_error_to_string error)
          | Ok (`Busy _) -> Alcotest.fail "test Keeper Owner was busy"
          | Ok (`Ran fleet_safety) ->
            let open Yojson.Safe.Util in
            Alcotest.(check int) "in-flight Keeper remains executable" 1
              (fleet_safety |> member "executable_keeper_fiber_count" |> to_int);
            (* This workspace never writes a backlog, so the fleet cannot read
               one and [status] is already "degraded" here -- it was before this
               assertion changed, too. What moved is the verdict beside it. The
               dashboard does not read the two as independent fields:
               store-normalizers.ts:594 requires [operator_action_required ===
               (status !== 'ok')] and throws the payload away when they
               disagree, showing status "blocked" with blocker
               "current_fact_invalid" instead. A bare [false] next to a
               "degraded" status is that disagreement, so this test used to pin
               the shape the dashboard rejects. Assert the relation rather than
               a literal, so neither half can drift alone again. *)
            let status = fleet_safety |> member "status" |> to_string in
            Alcotest.(check string)
              "a fleet that cannot read its backlog is degraded" "degraded"
              status;
            Alcotest.(check bool)
              "and the verdict the dashboard compares it against agrees"
              (status <> "ok")
              (fleet_safety |> member "operator_action_required" |> to_bool);
            Alcotest.(check (list string)) "in-flight Keeper is running" []
              (keepers_not_running fleet_safety)))))

let test_health_json_blocked_count_matches_blocked_names_with_non_target_capacity () =
  with_temp_dir "health-blocked-count-non-target-capacity" (fun dir ->
    let config_root = make_base_path_config_root dir in
    List.iter
      (write_config_root_keeper_toml config_root)
      [ "target-missing"; "target-running" ];
    write_config_root_keeper_toml
      ~autoboot_enabled:false
      config_root
      "non-target-running";
    with_explicit_test_config_root config_root @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = Mcp_server.workspace_config state in
        let target_running =
          make_keeper_meta ~name:"target-running" ~trace_id:"trace-target-running" ()
        in
        let target_missing =
          make_keeper_meta ~name:"target-missing" ~trace_id:"trace-target-missing" ()
        in
        let non_target_running =
          make_keeper_meta
            ~name:"non-target-running"
            ~trace_id:"trace-non-target-running"
            ()
          |> fun meta -> { meta with activation_mode = Masc.Keeper_activation_mode.On_demand }
        in
        List.iter
          (write_keeper_meta_exn config)
          [ target_running; target_missing; non_target_running ];
        with_running_keeper_metas config [ target_running; non_target_running ]
          (fun () ->
            let request = Httpun.Request.create `GET "/health" in
            let json = Server_routes_http_runtime.make_health_json request in
            let open Yojson.Safe.Util in
            let fleet_safety = json |> member "keeper_fleet_safety" in
            Alcotest.(check int)
              "proactive-disabled Running keeper counts as reaction capacity"
              2
              (fleet_safety |> member "executable_keeper_fiber_count" |> to_int);
            Alcotest.(check int) "capacity shortfall remains numeric capacity" 1
              (fleet_safety |> member "reaction_capacity_shortfall_count" |> to_int);
            Alcotest.(check (list string)) "health names blocked target keepers"
              [ "example"; "target-missing" ]
              (keepers_not_running fleet_safety);
            Alcotest.(check int) "count matches the names not running" 2
              (List.length (keepers_not_running fleet_safety)))))

let test_health_json_distinguishes_failing_executable_keepers () =
  with_temp_dir "health-failing-executable-keepers" (fun dir ->
    let config_root = make_base_path_config_root dir in
    List.iter
      (write_config_root_keeper_toml config_root)
      [ "capacity-paused"; "capacity-failing" ];
    with_explicit_test_config_root config_root @@ fun () ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Config_dir_resolver.reset ();
    Fun.protect
      ~finally:(fun () ->
        Server_auth.For_testing.restore_server_state @@ previous_state;
        Config_dir_resolver.reset ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        Server_auth.For_testing.restore_server_state @@ Some state;
        let config = (Mcp_server.workspace_config state) in
        let paused =
          make_keeper_meta ~name:"capacity-paused" ~trace_id:"trace-capacity-paused"
            ~paused:true ()
        in
        let failing =
          make_keeper_meta ~name:"capacity-failing"
            ~trace_id:"trace-capacity-failing" ()
        in
        List.iter (write_keeper_meta_exn config) [ paused; failing ];
        with_running_keeper_metas config [ failing ] (fun () ->
          mark_keeper_failing config failing;
          let request = Httpun.Request.create `GET "/health" in
          let json = Server_routes_http_runtime.make_health_json request in
          let open Yojson.Safe.Util in
          let fleet_safety = json |> member "keeper_fleet_safety" in
          Alcotest.(check int) "health exposes failing keeper fibers" 1
            (fleet_safety |> member "failing_keeper_fiber_count" |> to_int);
          Alcotest.(check int) "health exposes executable keeper fibers" 1
            (fleet_safety |> member "executable_keeper_fiber_count" |> to_int);
          Alcotest.(check (list string)) "health exposes recovering keeper names"
            [ "capacity-failing" ]
            (fleet_safety |> member "recovering_keeper_names" |> to_list
             |> List.map to_string);
          Alcotest.(check (list string)) "health exposes executable keeper names"
            [ "capacity-failing" ]
            (fleet_safety |> member "executable_keeper_names" |> to_list
             |> List.map to_string);
          Alcotest.(check bool) "health does not mark no executable fibers" false
            (fleet_safety |> member "no_executable_keeper_fibers" |> to_bool);
          Alcotest.(check string) "health marks degraded not blocked" "degraded"
            (fleet_safety |> member "status" |> to_string);
          Alcotest.(check string) "health marks executable shortfall blocker"
            "reaction_capacity_below_target"
            (fleet_safety |> member "blocker" |> to_string);
          Alcotest.(check bool) "health still asks for operator action" true
            (fleet_safety |> member "operator_action_required" |> to_bool))))

(* The scan's own section as the health route serves it, read by the function
   the fleet stream uses. These tests are about the counts the scan wrote. *)
let stream_reading_of_scan section =
  Fleet_stream_health_section.fleet_of_health_fields
    [ "keeper_fleet_safety", section ]

let test_fleet_official_client_recovery ~paused ~autoboot () =
  with_temp_dir "fleet-official-recovery" (fun dir ->
    let config = Workspace.default_config dir in
    let native =
      List.map
        (fun (name, reason) -> make_keeper_meta ~name ~paused (), reason)
        [ "session-effect", Keeper_internal_error.Effect_fenced
        ; "session-floor", Keeper_internal_error.Bootstrap_floor_exceeded ]
    in
    let retrying = make_keeper_meta ~name:"retrying" () in
    let configuration = make_keeper_meta ~name:"configuration" () in
    let running = make_keeper_meta ~name:"running" () in
    let metas = List.map fst native @ [ retrying; configuration; running ] in
    with_running_keeper_metas ~owner_inventory:false config metas (fun () ->
      List.iter
        (fun (meta, reason) ->
          let error = Keeper_internal_error.core_error_of_masc_internal_error
              (Keeper_internal_error.Official_client_recovery_required
                 { runtime_id = "synthetic-runtime"; recovery_id = "synthetic-recovery"; reason })
          in
          let raw_error = Agent_core.Error.to_string error in
          let terminal = Keeper_turn_terminal.of_failure ~raw_error error in
          let failure = Keeper_unified_turn_types.registry_failure_reason_of_terminal_reason
              ~core_error:error terminal ~raw_error ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate in
          Keeper_registry.set_failure_reason ~base_path:dir meta.Keeper_meta_contract.name failure;
          mark_keeper_failing config meta)
        native;
      mark_keeper_failing config retrying;
      Keeper_registry.set_failure_reason ~base_path:dir retrying.name
        (Some (Keeper_registry.Turn_consecutive_failures 1));
      mark_keeper_failing config configuration;
      Keeper_registry.set_failure_reason ~base_path:dir configuration.name
        (Some (Keeper_registry.Turn_configuration_error
                 { code = "synthetic-config"; field = None; detail = "synthetic configuration error" }));
      (* A previous reason alone cannot turn a Running entry into a current
         session-recovery failure. The phase is part of the projection. *)
      Keeper_registry.set_failure_reason ~base_path:dir running.name
        (Some (Keeper_registry.Official_client_recovery_required
                 { runtime_id = "previous-runtime"; recovery_id = "previous-recovery"
                 ; reason = Keeper_internal_error.Effect_fenced }));
      let snapshot = Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot ~base_path:dir () in
      let names = List.map (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.name) metas in
      let json = Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json ~meta_reading:None
          ~base_path:dir ~bootable_names:names
          ~autoboot_scan:{ autoboot_names = (if autoboot then names else []); read_errors = [] }
          ~phase_snapshot:snapshot ~phase_counts:snapshot.counts
          ~execution_snapshot:{ owners = []; executable_names = names }
          ~paused_keepers_json:(`Assoc [ "count", `Int (if paused then 2 else 0) ]) () in
      Printf.printf "FLEET_OFFICIAL_RECOVERY %s\n%!" (Yojson.Safe.to_string json);
      let open Yojson.Safe.Util in
      let count key = json |> member key |> to_int in
      let names key = json |> member key |> to_list |> List.map to_string in
      Alcotest.(check int) "registry retains failing phase" (if paused then 2 else 4)
        (count "failing_keeper_fiber_count");
      Alcotest.(check int) "only ordinary failure is recovering" 1
        (count "recovering_keeper_fiber_count");
      Alcotest.(check (list string)) "recovering names match count" [ retrying.name ]
        (names "recovering_keeper_names");
      let required_names = if paused then [] else [ "session-effect"; "session-floor" ] in
      Alcotest.(check int) "session recovery count" (List.length required_names)
        (count "official_client_recovery_required_keeper_count");
      Alcotest.(check (list string)) "session recovery names are not autoboot scoped"
        required_names (names "official_client_recovery_required_keeper_names");
      Alcotest.(check (list string)) "configuration classification is unchanged"
        [ configuration.name ] (names "turn_configuration_error_keeper_names");
      Alcotest.(check int) "all failing causes remain visible"
        (count "failing_keeper_fiber_count")
        (count "recovering_keeper_fiber_count"
         + count "official_client_recovery_required_keeper_count"
         + count "turn_configuration_error_keeper_count");
      Alcotest.(check int) "execution inventory is unchanged" (List.length metas)
        (count "executable_keeper_fiber_count");
      Alcotest.(check int) "paused inventory stays separate" (if paused then 2 else 0)
        (count "paused_keeper_count");
      (* The configuration Keeper is active in every mixed case, including
         when both session-recovery Keepers are paused or manually started. *)
      Alcotest.(check string) "active configuration failure remains visible"
        "degraded" (json |> member "status" |> to_string);
      Alcotest.(check bool) "operator action agrees with health" true
        (json |> member "operator_action_required" |> to_bool);
      Alcotest.(check string) "configuration keeps its existing blocker priority"
        "turn_configuration_error" (json |> member "blocker" |> to_string);
      match stream_reading_of_scan json with
      | Error error -> Alcotest.fail (Fleet_stream_health_section.error_to_string error)
      | Ok fleet ->
        Alcotest.(check int) "the stream retains the recovering count" 1 fleet.fs_recovering_count;
        Alcotest.(check int) "the stream retains session recovery count" (List.length required_names)
          fleet.fs_official_client_recovery_required_count;
        Alcotest.(check (list string)) "the stream retains session recovery names" required_names
          (Fleet_stream.Names.to_list fleet.fs_official_client_recovery_required_names)))

let test_fleet_official_client_recovery_clears_after_success reason () =
  with_temp_dir "fleet-official-recovery-success" (fun dir ->
    let config = Workspace.default_config dir in
    let meta = make_keeper_meta ~name:"session-recovered" () in
    with_running_keeper_metas ~owner_inventory:false config [ meta ] (fun () ->
      let module Session = Keeper_official_client_session_store in
      let runtime_id = "synthetic-runtime" in
      let claimed =
        Session.claim ~base_path:dir ~keeper_name:meta.name ~expected:None
          ~client_kind:Session.Codex ~runtime_id
          ~owner_epoch:(Session.process_epoch ())
          ~tool_surface_sha256:
            (Session.tool_surface_sha256
               ~native_posture:Runtime_native_tools.Native_read [])
          ~updated_at:1.
        |> Result.get_ok
      in
      let held =
        Session.require_recovery ~base_path:dir ~keeper_name:meta.name
          ~expected:claimed ~failure:(Session.Input_rejected reason)
          ~detail:"synthetic fleet recovery" ~required_at:2.
        |> Result.get_ok
      in
      let recovery_id =
        match held.phase with
        | Session.Recovery_required required -> required.recovery_id
        | Session.Ready | Session.Start _ | Session.Active _
        | Session.Turn_inflight _ | Session.Settled _ ->
          Alcotest.fail "held recovery did not store Recovery_required phase"
      in
      Alcotest.(check bool) "next-turn claim auto-supersedes Input_rejected" true
        (Result.is_ok
           (Session.plan_claim ~expected:(Some held)
              ~client_kind:Session.Codex ~runtime_id));
      let expected_superseded =
        match reason with
        | Session.Effect_fenced -> Session.Superseding_effect_fenced
        | Session.Bootstrap_floor_exceeded -> Session.Superseding_bootstrap_floor_exceeded
      in
      Alcotest.(check bool) "superseded_input_rejection retains typed reason" true
        (Session.superseded_input_rejection
           ~expected:(Some held)
           ~client_kind:Session.Codex
           ~runtime_id
         = expected_superseded);
      let claim_error =
        Session.Input_recovery_required { runtime_id; recovery_id; reason }
      in
      let error = Session.core_error_of_claim_error claim_error in
      let raw_error = Agent_core.Error.to_string error in
      let terminal_reason = Keeper_turn_terminal.of_failure ~raw_error error in
      Keeper_unified_turn_failure.record_failure_observation
        ~config ~meta ~terminal_reason ~err:error ~error_text:raw_error
        ~terminal_error_origin:Keeper_unified_turn_types.Terminal_error_not_from_a_candidate;
      mark_keeper_failing config meta;
      let health () =
        let snapshot =
          Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot ~base_path:dir ()
        in
        Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json ~meta_reading:None
          ~base_path:dir ~bootable_names:[ meta.name ]
          ~autoboot_scan:{ autoboot_names = [ meta.name ]; read_errors = [] }
          ~phase_snapshot:snapshot ~phase_counts:snapshot.counts
          ~execution_snapshot:{ owners = []; executable_names = [ meta.name ] }
          ~paused_keepers_json:(`Assoc [ "count", `Int 0 ]) ()
      in
      let open Yojson.Safe.Util in
      let before = health () in
      Alcotest.(check string) "current refusal blocks the only fleet target" "blocked"
        (before |> member "status" |> to_string);
      Alcotest.(check int) "current refusal contributes one recovery" 1
        (before |> member "official_client_recovery_required_keeper_count" |> to_int);
      let reopened, application =
        Session.resolve_recovery ~base_path:dir ~keeper_name:meta.name
          ~expected:held ~recovery_id ~resolution:Session.Restart_fresh
          ~resolved_by:"synthetic-operator" ~resolved_at:3.
        |> Result.get_ok
      in
      Alcotest.(check bool) "durable recovery resolution applied" true
        (application = Session.Applied);
      Alcotest.(check bool) "resolved session admits the next claim" true
        (Result.is_ok
           (Session.plan_claim ~expected:(Some reopened)
              ~client_kind:Session.Codex ~runtime_id));
      (* The production success reset and completion event feed a fresh fleet
         projection after durable resolution; no provider or live loop runs. *)
      Alcotest.(check bool) "production success reset commits" true
        (Keeper_turn_failure_streak.reset ~base_path:dir ~keeper_name:meta.name);
      dispatch_keeper_event config meta Keeper_state_machine.Turn_succeeded;
      let registry_entry =
        match Keeper_registry.get ~base_path:dir meta.name with
        | Some entry -> entry
        | None -> Alcotest.fail "recovered Keeper disappeared from registry"
      in
      Keeper_heartbeat_loop.refresh_failure_reason_after_turn
        ~registry_entry
        ~turn_fail_count:(Keeper_registry.get_turn_failures ~base_path:dir meta.name);
      let after = health () in
      Alcotest.(check int) "successful keeper returns to running" 1
        (after |> member "running_keeper_fiber_count" |> to_int);
      Alcotest.(check int) "successful keeper has no recovery count" 0
        (after |> member "official_client_recovery_required_keeper_count" |> to_int);
      Alcotest.(check (list string)) "successful keeper has no recovery names" []
        (after |> member "official_client_recovery_required_keeper_names"
         |> to_list |> List.map to_string);
      Alcotest.(check string) "successful keeper restores fleet health" "ok"
        (after |> member "status" |> to_string);
      Alcotest.(check bool) "successful keeper needs no operator action" false
        (after |> member "operator_action_required" |> to_bool);
      Alcotest.(check bool) "successful keeper leaves no fleet blocker" true
        ((after |> member "blocker") = `Null);
      match stream_reading_of_scan after with
      | Error error -> Alcotest.fail (Fleet_stream_health_section.error_to_string error)
      | Ok fleet ->
        Alcotest.(check int) "the stream clears session recovery count" 0
          fleet.fs_official_client_recovery_required_count;
        Alcotest.(check (list string)) "the stream clears session recovery names" []
          (Fleet_stream.Names.to_list fleet.fs_official_client_recovery_required_names)))

let test_manual_keeper_failure_health ~paused ~phase ~reason
    ~expected_config_count ~expected_blocker () =
  with_temp_dir "manual-keeper-health" (fun dir ->
    let config = Workspace.default_config dir in
    let meta =
      { (make_keeper_meta ~name:"manual-health" ~paused ()) with
        activation_mode = Keeper_activation_mode.Manual }
    in
    with_running_keeper_metas ~owner_inventory:false config [ meta ] (fun () ->
      Keeper_registry.set_failure_reason ~base_path:dir meta.name (Some reason);
      (match phase with
       | Keeper_state_machine.Failing -> mark_keeper_failing config meta
       | Keeper_state_machine.Running -> ()
       | _ -> Alcotest.fail "fixture requires Running or Failing");
      let snapshot = Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot ~base_path:dir () in
      let executable_names = if paused then [] else [ meta.name ] in
      let json = Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json ~meta_reading:None
          ~base_path:dir ~bootable_names:[ meta.name ]
          ~autoboot_scan:{ autoboot_names = []; read_errors = [] }
          ~phase_snapshot:snapshot ~phase_counts:snapshot.counts
          ~execution_snapshot:{ owners = []; executable_names }
          ~paused_keepers_json:(`Assoc [ "count", `Int (if paused then 1 else 0) ]) () in
      (* Reuse this actual synthetic producer JSON in the browser regression. *)
      Printf.printf "MANUAL_CONFIG_FLEET %s\n%!" (Yojson.Safe.to_string json);
      let open Yojson.Safe.Util in
      let count key = json |> member key |> to_int in
      Alcotest.(check int) "manual Keeper is not an autoboot target" 0
        (count "autoboot_enabled_keeper_count");
      Alcotest.(check int) "target-scoped configuration count remains zero" 0
        (count "configuration_blocked_keeper_count");
      Alcotest.(check bool) "empty target set is not wholly configuration blocked" false
        (json |> member "all_target_keepers_configuration_blocked" |> to_bool);
      Alcotest.(check int) "unscoped current configuration observation" expected_config_count
        (count "turn_configuration_error_keeper_count");
      Alcotest.(check (list string)) "configuration count retains its name"
        (if expected_config_count = 0 then [] else [ meta.name ])
        (json |> member "turn_configuration_error_keeper_names" |> to_list |> List.map to_string);
      Alcotest.(check int) "execution projection is preserved" (List.length executable_names)
        (count "executable_keeper_fiber_count");
      Alcotest.(check int) "paused inventory remains separate" (if paused then 1 else 0)
        (count "paused_keeper_count");
      Alcotest.(check string) "operator health uses current cause, not target membership"
        (if Option.is_some expected_blocker then "degraded" else "ok")
        (json |> member "status" |> to_string);
      Alcotest.(check bool) "explicit operator action agrees with health"
        (Option.is_some expected_blocker)
        (json |> member "operator_action_required" |> to_bool);
      Alcotest.(check bool) "exact cause is preserved" true
        ((json |> member "blocker") = Json_util.string_opt_to_json expected_blocker)))

let test_phase_snapshot_separates_terminal_configuration_from_recovery () =
  with_temp_dir "terminal-config-not-recovering" (fun dir ->
    let config = Workspace.default_config dir in
    let meta = make_keeper_meta ~name:"config-failing" () in
    with_running_keeper_metas ~owner_inventory:false config [ meta ] (fun () ->
      mark_keeper_failing config meta;
      Keeper_registry.set_failure_reason
        ~base_path:config.base_path
        meta.name
        (Some
           (Keeper_registry.Turn_configuration_error
              { code = "missing_env_var"
              ; field = Some "OLLAMA_CLOUD_API_KEY"
              ; detail = "required environment variable is missing"
              }));
      let snapshot =
        Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot
          ~base_path:config.base_path
          ()
      in
      Alcotest.(check int) "terminal config is failing" 1 snapshot.counts.failing;
      Alcotest.(check int) "terminal config is not recovering" 0
        snapshot.counts.recovering;
      Alcotest.(check (list string)) "terminal config has no recovery name" []
        snapshot.recovering_names;
      Alcotest.(check (list string))
        "terminal config has a blocker name"
        [ meta.name ]
        snapshot.configuration_blocked_names))

let test_health_json_blocks_terminal_configuration_failures () =
  let keeper_name = "config-failing" in
  let phase_counts : Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
    { running = 0; failing = 1; recovering = 0 }
  in
  let phase_snapshot : Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot =
    { counts = phase_counts
    ; running_names = []
    ; recovering_names = []
    ; configuration_blocked_names = [ keeper_name ]
    ; official_client_recovery_required_names = []
    }
  in
  let execution_snapshot :
      Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot =
    { owners = []; executable_names = [ keeper_name ] }
  in
  let fleet_safety =
    Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json ~meta_reading:None
      ~bootable_names:[ keeper_name ]
      ~autoboot_scan:{ autoboot_names = [ keeper_name ]; read_errors = [] }
      ~phase_snapshot
      ~execution_snapshot
      ~phase_counts
      ~paused_keepers_json:(`Assoc [ "count", `Int 0 ])
      ()
  in
  let open Yojson.Safe.Util in
  Alcotest.(check int) "failing fiber remains visible" 1
    (fleet_safety |> member "failing_keeper_fiber_count" |> to_int);
  Alcotest.(check int) "executable fiber remains visible" 1
    (fleet_safety |> member "executable_keeper_fiber_count" |> to_int);
  Alcotest.(check int) "configuration blocker count" 1
    (fleet_safety |> member "configuration_blocked_keeper_count" |> to_int);
  Alcotest.(check int) "terminal blocker is not recovering" 0
    (fleet_safety |> member "recovering_keeper_fiber_count" |> to_int);
  Alcotest.(check (list string)) "terminal blocker has no recovering name" []
    (fleet_safety |> member "recovering_keeper_names" |> to_list
     |> List.map to_string);
  Alcotest.(check (list string))
    "configuration blocker names"
    [ keeper_name ]
    (fleet_safety |> member "configuration_blocked_keeper_names" |> to_list
     |> List.map to_string);
  Alcotest.(check int) "unscoped turn configuration error count" 1
    (fleet_safety |> member "turn_configuration_error_keeper_count" |> to_int);
  Alcotest.(check (list string)) "unscoped name matches inside autoboot too"
    [ keeper_name ]
    (fleet_safety |> member "turn_configuration_error_keeper_names" |> to_list
     |> List.map to_string);
  Alcotest.(check bool) "all targets blocked by configuration" true
    (fleet_safety |> member "all_target_keepers_configuration_blocked" |> to_bool);
  Alcotest.(check string) "fleet status" "blocked"
    (fleet_safety |> member "status" |> to_string);
  Alcotest.(check string) "typed blocker" "turn_configuration_error"
    (fleet_safety |> member "blocker" |> to_string);
  Alcotest.(check bool) "operator action required" true
    (fleet_safety |> member "operator_action_required" |> to_bool);
  let healthy_name = "healthy" in
  let partial_phase_counts :
      Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
    { running = 1; failing = 1; recovering = 0 }
  in
  let partial_phase_snapshot =
    { phase_snapshot with
      counts = partial_phase_counts
    ; running_names = [ healthy_name ]
    }
  in
  let partial =
    Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json ~meta_reading:None
      ~bootable_names:[ keeper_name; healthy_name ]
      ~autoboot_scan:
        { autoboot_names = [ keeper_name; healthy_name ]; read_errors = [] }
      ~phase_snapshot:partial_phase_snapshot
      ~execution_snapshot:
        { owners = []; executable_names = [ keeper_name; healthy_name ] }
      ~phase_counts:partial_phase_counts
      ~paused_keepers_json:(`Assoc [ "count", `Int 0 ])
      ()
  in
  Alcotest.(check bool) "partial fleet is not fully blocked" false
    (partial |> member "all_target_keepers_configuration_blocked" |> to_bool);
  Alcotest.(check string) "partial fleet is degraded" "degraded"
    (partial |> member "status" |> to_string);
  Alcotest.(check bool) "partial config failure still needs operator" true
    (partial |> member "operator_action_required" |> to_bool)

let test_health_json_blocks_all_target_operator_recovery () =
  let health ~configuration_names ~recovery_names =
    let target_names = configuration_names @ recovery_names in
    let failing = List.length target_names in
    let phase_counts : Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
      { running = 0; failing; recovering = 0 }
    in
    let phase_snapshot :
        Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot =
      { counts = phase_counts
      ; running_names = []
      ; recovering_names = []
      ; configuration_blocked_names = configuration_names
      ; official_client_recovery_required_names = recovery_names
      }
    in
    Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json ~meta_reading:None
      ~bootable_names:target_names
      ~autoboot_scan:{ autoboot_names = target_names; read_errors = [] }
      ~phase_snapshot
      ~execution_snapshot:{ owners = []; executable_names = target_names }
      ~phase_counts
      ~paused_keepers_json:(`Assoc [ "count", `Int 0 ])
      ()
  in
  let open Yojson.Safe.Util in
  let all_recovery =
    health ~configuration_names:[] ~recovery_names:[ "session-a"; "session-b" ]
  in
  Alcotest.(check bool) "recovery-only fleet is not configuration-blocked" false
    (all_recovery |> member "all_target_keepers_configuration_blocked" |> to_bool);
  Alcotest.(check string) "recovery-only target fleet is blocked" "blocked"
    (all_recovery |> member "status" |> to_string);
  Alcotest.(check string) "recovery-only fleet names its blocker"
    "official_client_recovery_required"
    (all_recovery |> member "blocker" |> to_string);
  let mixed =
    health ~configuration_names:[ "config" ] ~recovery_names:[ "session" ]
  in
  Alcotest.(check bool) "mixed fleet is not wholly configuration-blocked" false
    (mixed |> member "all_target_keepers_configuration_blocked" |> to_bool);
  Alcotest.(check string) "mixed non-retryable target fleet is blocked" "blocked"
    (mixed |> member "status" |> to_string);
  Alcotest.(check string) "mixed fleet retains the first actionable blocker"
    "turn_configuration_error" (mixed |> member "blocker" |> to_string)

(* A configuration-blocked keeper outside the autoboot set: manual
   activation, booted on request. The autoboot-scoped configuration_blocked_*
   fields must not name it -- they answer "would the auto-booted fleet come
   up blocked" -- but the failing count does, so the unscoped
   turn_configuration_error_* pair carries it and the TUI's failing
   partition still sums. *)
let test_health_json_counts_configuration_blocker_outside_autoboot () =
  let keeper_name = "manual-config-failing" in
  let phase_counts : Server_routes_http_runtime_fleet_scan.keeper_phase_counts =
    { running = 0; failing = 1; recovering = 0 }
  in
  let phase_snapshot : Server_routes_http_runtime_fleet_scan.keeper_phase_snapshot =
    { counts = phase_counts
    ; running_names = []
    ; recovering_names = []
    ; configuration_blocked_names = [ keeper_name ]
    ; official_client_recovery_required_names = []
    }
  in
  let fleet_safety =
    Server_routes_http_runtime_fleet_scan.keeper_fleet_safety_health_json ~meta_reading:None
      ~bootable_names:[ keeper_name ]
      ~autoboot_scan:{ autoboot_names = []; read_errors = [] }
      ~phase_snapshot
      ~execution_snapshot:{ owners = []; executable_names = [ keeper_name ] }
      ~phase_counts
      ~paused_keepers_json:(`Assoc [ "count", `Int 0 ])
      ()
  in
  let open Yojson.Safe.Util in
  Alcotest.(check int) "failing counts the blocked keeper" 1
    (fleet_safety |> member "failing_keeper_fiber_count" |> to_int);
  Alcotest.(check int) "autoboot-scoped blocker count stays zero" 0
    (fleet_safety |> member "configuration_blocked_keeper_count" |> to_int);
  Alcotest.(check (list string)) "autoboot-scoped blocker names stay empty" []
    (fleet_safety |> member "configuration_blocked_keeper_names" |> to_list
     |> List.map to_string);
  Alcotest.(check int) "unscoped turn configuration error count" 1
    (fleet_safety |> member "turn_configuration_error_keeper_count" |> to_int);
  Alcotest.(check (list string)) "unscoped name is present"
    [ keeper_name ]
    (fleet_safety |> member "turn_configuration_error_keeper_names" |> to_list
     |> List.map to_string)

let test_health_json_reaction_ledger_unavailable_shape () =
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () -> Server_auth.For_testing.restore_server_state @@ previous_state)
    (fun () ->
       Server_auth.For_testing.restore_server_state @@ None;
       let request = Httpun.Request.create `GET "/health" in
       let json = Server_routes_http_runtime.make_health_json request in
       let open Yojson.Safe.Util in
       let reaction_ledger = json |> member "keeper_reaction_ledger" in
       Alcotest.(check string) "unavailable reaction ledger status" "unavailable"
         (reaction_ledger |> member "status" |> to_string);
       Alcotest.(check int) "unavailable reaction ledger reasons empty" 0
         (reaction_ledger |> member "status_reasons" |> to_list |> List.length);
       Alcotest.(check int) "unavailable durable queue count" 0
         (reaction_ledger |> member "durable_event_queue_count" |> to_int);
       Alcotest.(check int) "unavailable durable discovery count" 0
         (reaction_ledger
          |> member "durable_event_queue_discovered_keeper_count"
          |> to_int);
       Alcotest.(check bool) "unavailable durable discovery error null" true
         (reaction_ledger |> member "durable_event_queue_discovery_error" = `Null);
       let residence = reaction_ledger |> member "durable_event_queue_residence" in
       Alcotest.(check bool) "unavailable queue residence is null" true
         (residence |> member "oldest_age_seconds" = `Null);
       Alcotest.(check string) "unavailable queue residence reason"
         "queue_observation_incomplete" (residence |> member "reason" |> to_string))

let test_health_json_owner_unavailable_shape () =
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () -> Server_auth.For_testing.restore_server_state @@ previous_state)
    (fun () ->
       Server_auth.For_testing.restore_server_state @@ None;
       let request = Httpun.Request.create `GET "/health" in
       let json = Server_routes_http_runtime.make_health_json request in
       let open Yojson.Safe.Util in
       let owner = json |> member "keeper_owner" in
       Alcotest.(check string) "unavailable Keeper Owner status" "unavailable"
         (owner |> member "status" |> to_string);
       Alcotest.(check int) "unavailable shutdown keeper count" 0
         (owner |> member "shutdown_keeper_count" |> to_int))

let test_health_json_surfaces_log_ring_summary () =
  Log.set_level Log.Info;
  Log.emit Log.Warn ~module_name:"HealthTest"
    "health-log-ring-summary-marker";
  let marker_seen =
    Log.Ring.recent ~limit:50 ~module_filter:"HealthTest" ()
    |> List.exists (fun (entry : Log.Ring.entry) ->
        entry.level = Log.Warn
        && String.equal entry.module_name "HealthTest"
        && String.equal entry.message "health-log-ring-summary-marker")
  in
  let request = Httpun.Request.create `GET "/health" in
  let json = Server_routes_http_runtime.make_health_json request in
  let open Yojson.Safe.Util in
  let logs = json |> member "logs" in
  let latest = logs |> member "latest" in
  Alcotest.(check string) "log ring active" "active"
    (logs |> member "status" |> to_string);
  Alcotest.(check bool) "total entries positive" true
    (logs |> member "total_entries" |> to_int > 0);
  Alcotest.(check bool) "retained entries positive" true
    (logs |> member "retained_entries" |> to_int > 0);
  Alcotest.(check bool) "recent window positive" true
    (logs |> member "recent_window" |> to_int > 0);
  Alcotest.(check bool) "recent warning count positive" true
    (logs |> member "recent_warnings" |> to_int > 0);
  Alcotest.(check bool) "warning marker retained in ring" true marker_seen;
  Alcotest.(check bool) "latest excludes message text" true
    (latest |> member "message" = `Null);
  Alcotest.(check bool) "latest excludes details payload" true
    (latest |> member "details" = `Null);
  ignore (logs |> member "file_sink" |> member "enabled" |> to_bool)

let test_health_json_surfaces_internal_mcp_auth_diagnostics () =
  with_temp_dir "health-internal-mcp-auth" @@ fun dir ->
  with_env Auth.internal_keeper_token_env_key None @@ fun () ->
  with_cwd dir @@ fun () ->
  Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
  let request = Httpun.Request.create `GET "/health" in
  let open Yojson.Safe.Util in
  let degraded =
    Server_routes_http_runtime.make_health_json request
    |> member "internal_mcp_auth"
  in
  let missing_names json =
    json |> member "missing" |> to_list |> List.map to_string
  in
  Alcotest.(check string) "auth schema" "masc.internal_mcp_auth.v1"
    (degraded |> member "schema" |> to_string);
  Alcotest.(check string) "missing token degrades" "degraded"
    (degraded |> member "status" |> to_string);
  Alcotest.(check (list string)) "missing token reasons"
    [ "env_token"; "token_hash_file" ]
    (missing_names degraded);
  Alcotest.(check bool) "env token absent" false
    (degraded |> member "env_token_present" |> to_bool);
  Alcotest.(check bool) "hash file absent" false
    (degraded |> member "token_hash_file_present" |> to_bool);
  Alcotest.(check bool) "not ready" false
    (degraded |> member "keeper_internal_runtime_mcp_ready" |> to_bool);
  let raw_token = Auth.ensure_internal_keeper_token dir in
  let ready =
    Server_routes_http_runtime.make_health_json request
    |> member "internal_mcp_auth"
  in
  Alcotest.(check string) "verified token is ok" "ok"
    (ready |> member "status" |> to_string);
  Alcotest.(check bool) "env token present" true
    (ready |> member "env_token_present" |> to_bool);
  Alcotest.(check bool) "hash file present" true
    (ready |> member "token_hash_file_present" |> to_bool);
  Alcotest.(check bool) "env token verifies" true
    (ready |> member "env_token_verifies" |> to_bool);
  Alcotest.(check bool) "ready" true
    (ready |> member "keeper_internal_runtime_mcp_ready" |> to_bool);
  Alcotest.(check bool) "no operator action when ready" false
    (ready |> member "operator_action_required" |> to_bool);
  Alcotest.(check string) "ready operator next action" "none"
    (ready |> member "operator_next_action" |> to_string);
  Alcotest.(check bool) "raw token not exposed" false
    (String_util.contains_substring (Yojson.Safe.to_string ready) raw_token);
  let hash_file = Auth.internal_keeper_token_hash_file dir in
  write_file hash_file " \n";
  let empty_hash =
    Server_routes_http_runtime.make_health_json request
    |> member "internal_mcp_auth"
  in
  Alcotest.(check bool) "empty hash is absent" false
    (empty_hash |> member "token_hash_file_present" |> to_bool);
  Alcotest.(check bool) "empty hash asks for hash file" true
    (List.mem "token_hash_file" (missing_names empty_hash));
  Alcotest.(check bool) "empty hash is not mismatch" false
    (List.mem "token_hash_mismatch" (missing_names empty_hash));
  write_file hash_file (Auth.sha256_hash (raw_token ^ "-stale"));
  let mismatch =
    Server_routes_http_runtime.make_health_json request
    |> member "internal_mcp_auth"
  in
  Alcotest.(check bool) "mismatch keeps hash present" true
    (mismatch |> member "token_hash_file_present" |> to_bool);
  Alcotest.(check bool) "mismatch reason is explicit" true
    (List.mem "token_hash_mismatch" (missing_names mismatch))

let check_otel_health_shape label json =
  let open Yojson.Safe.Util in
  let otel = json |> member "otel" in
  Alcotest.(check bool) (label ^ " otel object") true
    (match otel with `Assoc _ -> true | _ -> false);
  ignore (otel |> member "enabled" |> to_bool);
  Alcotest.(check bool) (label ^ " otel status bounded") true
    (List.mem
       (otel |> member "status" |> to_string)
       [ "ok"; "inactive"; "degraded"; "disabled" ]);
  ignore (otel |> member "endpoint" |> to_string);
  ignore (otel |> member "service_name" |> to_string);
  ignore (otel |> member "exporter_active" |> to_bool);
  ignore (otel |> member "exporter_degraded" |> to_bool);
  ignore (otel |> member "consecutive_failures" |> to_int)
;;

let rec check_unique_object_keys path = function
  | `Assoc fields ->
    let keys = List.map fst fields in
    Alcotest.(check int)
      (Printf.sprintf "%s has unique object keys" path)
      (List.length keys)
      (List.length (List.sort_uniq String.compare keys));
    List.iter
      (fun (key, value) ->
        check_unique_object_keys (Printf.sprintf "%s.%s" path key) value)
      fields
  | `List values ->
    List.iteri
      (fun index value ->
        check_unique_object_keys (Printf.sprintf "%s[%d]" path index) value)
      values
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> ()
;;

let check_health_request_timing value =
  let phases = String.split_on_char ',' value |> List.map (fun entry ->
    match String.split_on_char ';' (String.trim entry) with
    | [name; duration] when String.starts_with ~prefix:"dur=" duration ->
      let ms = String.sub duration 4 (String.length duration - 4) |> float_of_string in
      Alcotest.(check bool) (name ^ " is finite nonnegative elapsed time") true
        (Float.is_finite ms && ms >= 0.);
      name
    | _ -> Alcotest.failf "malformed health timing entry: %s" entry) in
  Alcotest.(check (list string)) "each request phase appears exactly once"
    (List.sort String.compare ["health_build_identity"; "health_paths";
      "health_internal_auth"; "health_dashboard_surface"; "health_response";
      "json_serialize"])
    (List.sort String.compare phases)

let timed_health_body ~listener request =
  let body, headers = Runtime_under_test.make_health_response_body ~listener
    ~request_authority:(test_request_authority ()) request in
  let timings = List.filter (fun (name, _) -> name = "server-timing") headers in
  Alcotest.(check int) "one lowercase timing header" 1 (List.length timings);
  check_health_request_timing (snd (List.hd timings));
  let json = Yojson.Safe.from_string body in
  check_unique_object_keys "$" json;
  Alcotest.(check string) "listener identity survives timed serialization" listener
    Yojson.Safe.Util.(json |> member "protocol" |> member "listener" |> to_string);
  json

let test_health_listener_label_names_the_request_protocol () =
  Alcotest.(check string) "an HTTP/1.1 request" "http/1.1"
    (Server_routes_http_runtime.listener_of_protocol Transport_metrics.H1);
  Alcotest.(check string) "an HTTP/2 request" "h2"
    (Server_routes_http_runtime.listener_of_protocol Transport_metrics.H2)

let test_health_request_timing_keeps_probe_shape () =
  List.iter (fun listener ->
    let request = Httpun.Request.create `GET "/health" in
    List.iter (fun () ->
      let json = timed_health_body ~listener request in
      let open Yojson.Safe.Util in
      Alcotest.(check string) "timed default response remains a probe" "probe"
        (json |> member "health_detail" |> to_string);
      Alcotest.(check string) "full-health pointer remains unchanged" "/health?full=1"
        (json |> member "full_health_url" |> to_string);
      Alcotest.(check bool) "timings stay outside the JSON body" true
        (json |> member "server_timing" = `Null);
      Alcotest.(check bool) "probe does not gain full scans" true
        (json |> member "keeper_reaction_ledger" = `Null)) [(); ()])
    ["http/1.1"; "h2"]

let test_health_response_default_is_light_probe () =
  let request = Httpun.Request.create `GET "/health" in
  let json = Server_routes_http_runtime.make_health_response_json request in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "default health detail" "probe"
    (json |> member "health_detail" |> to_string);
  Alcotest.(check string) "full health pointer" "/health?full=1"
    (json |> member "full_health_url" |> to_string);
  Alcotest.(check bool) "startup stays on default health" true
    (match json |> member "startup" with `Assoc _ -> true | _ -> false);
  Alcotest.(check bool) "paths stay on default health" true
    (match json |> member "paths" with `Assoc _ -> true | _ -> false);
  Alcotest.(check bool) "internal mcp auth stays on default health" true
    (match json |> member "internal_mcp_auth" with `Assoc _ -> true | _ -> false);
  check_otel_health_shape "default health" json;
  Alcotest.(check bool) "default health skips reaction ledger" true
    (json |> member "keeper_reaction_ledger" = `Null)

let test_health_response_full_query_uses_snapshot_cache () =
  with_temp_dir "health-full-snapshot-cache" (fun dir ->
      let config_root = make_config_root dir in
      with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
      with_config_input "MASC_BASE_PATH" (Some dir) @@ fun () ->
      let previous_state = Server_auth.For_testing.snapshot_server_state () in
      let previous_task_mutation_hook =
        Atomic.get Workspace_hooks.on_task_mutation_fn
      in
      Config_dir_resolver.reset ();
      Server_routes_http_runtime.For_testing.reset_full_health_snapshot ();
      Fun.protect
        ~finally:(fun () ->
          Server_auth.For_testing.restore_server_state @@ previous_state;
          Atomic.set
            Workspace_hooks.on_task_mutation_fn
            previous_task_mutation_hook;
          Config_dir_resolver.reset ();
          Server_routes_http_runtime.For_testing.reset_full_health_snapshot ())
        (fun () ->
          Server_auth.For_testing.restore_server_state @@ Some (Mcp_server.For_testing.create_state ~base_path:dir);
          let request = Httpun.Request.create `GET "/health?full=1" in
          let first =
            Server_routes_http_runtime.make_health_response_json request
          in
          let open Yojson.Safe.Util in
          Alcotest.(check string) "full health detail" "full"
            (first |> member "health_detail" |> to_string);
          check_otel_health_shape "full health" first;
          Alcotest.(check bool) "full health includes snapshot metadata" true
            (match first |> member "full_health_snapshot" with
             | `Assoc _ -> true
             | _ -> false);
          let first_snapshot_status =
            first |> member "full_health_snapshot" |> member "status"
            |> to_string
          in
          Alcotest.(check bool) "first full health status is bounded" true
            (List.mem first_snapshot_status
               [ "warming"; "ready"; "stale"; "error" ]);
          Alcotest.(check bool)
            "full health response keeps reaction ledger shape"
            true
            (match first |> member "keeper_reaction_ledger" with
             | `Assoc _ -> true
             | _ -> false);
          Alcotest.(check bool)
            "full health response keeps recovery activation shape"
            true
            (match first |> member "publication_recovery_activation" with
             | `Assoc _ -> true
             | _ -> false);
          Server_routes_http_runtime.For_testing.refresh_full_health_snapshot_now
            request;
          let refreshed =
            Server_routes_http_runtime.make_health_response_json request
          in
          check_unique_object_keys "$" refreshed;
          Alcotest.(check string) "cached health retains waiting inventory"
            "masc.health.keeper_waiting_inventory.v1"
            (refreshed |> member "keeper_waiting_inventory" |> member "schema" |> to_string);
          (* RFC-0484 §3.3: the probe the TUI reads on every refresh serves
             the snapshot's operator rollup, the same values the full
             response carries, without a second copy of any key. *)
          let probe =
            Server_routes_http_runtime.make_health_response_json
              (Httpun.Request.create `GET "/health")
          in
          check_unique_object_keys "$" probe;
          Alcotest.(check string) "the probe is still the probe" "probe"
            (probe |> member "health_detail" |> to_string);
          List.iter (fun key ->
            Alcotest.(check string) ("the probe carries the snapshot's " ^ key)
              (refreshed |> member key |> Yojson.Safe.to_string)
              (probe |> member key |> Yojson.Safe.to_string))
            Server_health_rollup.operator_field_names;
          List.iter (fun listener ->
            let timed = timed_health_body ~listener request in
            Alcotest.(check string) "timed full response retains full detail" "full"
              (timed |> member "health_detail" |> to_string);
            Alcotest.(check string) "request timing preserves inventory snapshot"
              (refreshed |> member "keeper_waiting_inventory" |> Yojson.Safe.to_string)
              (timed |> member "keeper_waiting_inventory" |> Yojson.Safe.to_string);
            List.iter (fun key ->
              Alcotest.(check string) ("request timing preserves cached " ^ key)
                (refreshed |> member "full_health_snapshot" |> member key |> Yojson.Safe.to_string)
                (timed |> member "full_health_snapshot" |> member key |> Yojson.Safe.to_string))
              ["computed_at_unix"; "duration_ms"; "section_timings";
               "refresh_worker_submissions_total"; "refresh_worker_joins_total"])
            ["http/1.1"; "h2"];
          Alcotest.(check string) "refreshed snapshot is ready" "ready"
            (refreshed |> member "full_health_snapshot" |> member "status"
           |> to_string);
          Alcotest.(check bool) "ready snapshot has no stale reason" true
            (refreshed |> member "full_health_snapshot"
             |> member "stale_reason" = `Null);
          Alcotest.(check bool) "ready snapshot has no stale age" true
            (refreshed |> member "full_health_snapshot"
             |> member "stale_age_ms" = `Null);
          Alcotest.(check bool)
            "refreshed full health keeps reaction ledger"
            true
            (match refreshed |> member "keeper_reaction_ledger" with
             | `Assoc _ -> true
             | _ -> false);
          Alcotest.(check string)
            "refreshed full health keeps recovery activation"
            "unavailable"
            (refreshed |> member "publication_recovery_activation"
             |> member "status" |> to_string);
          Server_dashboard_http_execution_surfaces
          .install_task_mutation_cache_invalidation
            ~invalidate_full_health_snapshot:
              Server_routes_http_runtime.invalidate_full_health_snapshot
            ();
          (Atomic.get Workspace_hooks.on_task_mutation_fn) ();
          let invalidated =
            Server_routes_http_runtime.make_health_response_json request
          in
          Alcotest.(check string)
            "invalidation preserves the last measured fleet inventory"
            (refreshed |> member "keeper_waiting_inventory" |> Yojson.Safe.to_string)
            (invalidated |> member "keeper_waiting_inventory" |> Yojson.Safe.to_string);
          Alcotest.(check string)
            "the fallback skill_catalog keeps its schema"
            "masc.skill_catalog.v1"
            (invalidated |> member "skill_catalog" |> member "schema"
             |> to_string);
          Alcotest.(check string)
            "invalidated observation reports stale"
            "stale"
            (invalidated |> member "full_health_snapshot" |> member "status"
             |> to_string);
          Alcotest.(check bool)
            "invalidated snapshot requests refresh"
            true
            (invalidated |> member "full_health_snapshot"
             |> member "refresh_requested" |> to_bool);
          Alcotest.(check bool) "invalidation retains a last-good observation" true
            (invalidated |> member "full_health_snapshot"
             |> member "last_good_available" |> to_bool);
          Alcotest.(check string) "invalidation retains measurement time"
            (refreshed |> member "full_health_snapshot" |> member "computed_at_unix"
             |> Yojson.Safe.to_string)
            (invalidated |> member "full_health_snapshot" |> member "computed_at_unix"
             |> Yojson.Safe.to_string);
          Alcotest.(check string) "invalidation explains freshness loss" "invalidated"
            (invalidated |> member "full_health_snapshot" |> member "stale_reason"
             |> to_string);
          (Atomic.get Workspace_hooks.on_task_mutation_fn) ();
          let invalidated_again =
            Server_routes_http_runtime.make_health_response_json request
          in
          Alcotest.(check string) "repeated invalidation keeps first stale timestamp"
            (invalidated |> member "full_health_snapshot" |> member "stale_since_ts"
             |> Yojson.Safe.to_string)
            (invalidated_again |> member "full_health_snapshot" |> member "stale_since_ts"
             |> Yojson.Safe.to_string);
          Alcotest.(check int)
            "full health publishes its bounded wake coalescing window"
            100
            (invalidated |> member "full_health_snapshot"
             |> member "refresh_wakeup_coalesce_ms" |> to_int)))

let test_full_health_refresh_timing_uses_dedicated_budget () =
  let interval_sec, timeout_sec, ttl_sec =
    Server_routes_http_runtime.For_testing.full_health_refresh_timing ()
  in
  Alcotest.(check (float 0.001)) "full health timeout uses dedicated budget"
    Env_config_runtime.Dashboard.full_health_refresh_timeout_sec
    timeout_sec;
  Alcotest.(check bool) "shell full budget remains configured" true
    (Env_config_runtime.Dashboard.shell_timeout_sec > 0.0);
  Alcotest.(check bool) "full health timeout is positive" true
    (timeout_sec >= 1.0);
  Alcotest.(check bool) "full health interval exceeds timeout" true
    (interval_sec > timeout_sec);
  Alcotest.(check bool) "snapshot ttl covers refresh interval" true
    (ttl_sec >= interval_sec *. 2.0);
  Alcotest.(check (float 0.0001))
    "full health wake coalescing has a 100ms hard bound"
    0.1
    (Server_routes_http_runtime.For_testing
     .full_health_refresh_wakeup_coalesce_sec ())

let test_full_health_refresh_worker_survives_waiter_cancellation () =
  Server_routes_http_runtime.For_testing.reset_full_health_snapshot ();
  Eio.Switch.run (fun sw ->
      let worker_started, resolve_worker_started = Eio.Promise.create () in
      let release_worker, resolve_release_worker = Eio.Promise.create () in
      let first_waiter_done, resolve_first_waiter_done = Eio.Promise.create () in
      let second_waiter_done, resolve_second_waiter_done = Eio.Promise.create () in
      let compute_count = ref 0 in
      let compute () =
        incr compute_count;
        Eio.Promise.resolve resolve_worker_started ();
        Eio.Promise.await release_worker;
        Ok []
      in
      Eio.Fiber.fork ~sw (fun () ->
          let outcome =
            Eio.Fiber.first
              (fun () ->
                 Server_routes_http_runtime.For_testing
                 .run_full_health_refresh_worker ~sw ~compute;
                 `Completed)
              (fun () ->
                 Eio.Promise.await worker_started;
                 `Caller_cancelled)
          in
          Eio.Promise.resolve resolve_first_waiter_done outcome);
      (match Eio.Promise.await first_waiter_done with
       | `Caller_cancelled -> ()
       | `Completed -> Alcotest.fail "first waiter unexpectedly completed");
      Eio.Fiber.fork ~sw (fun () ->
          Server_routes_http_runtime.For_testing.run_full_health_refresh_worker
            ~sw
            ~compute:(fun () -> Alcotest.fail "joined waiter submitted a worker");
          Eio.Promise.resolve resolve_second_waiter_done ());
      let submissions, joins, active, generation, snapshot_present,
          refresh_requested =
        Server_routes_http_runtime.For_testing.full_health_refresh_worker_stats ()
      in
      Alcotest.(check int) "one worker submitted" 1 submissions;
      Alcotest.(check int) "second waiter joined" 1 joins;
      Alcotest.(check bool) "worker survives caller cancellation" true active;
      Alcotest.(check int) "no invalidation yet" 0 generation;
      Alcotest.(check bool) "snapshot is not published early" false snapshot_present;
      Alcotest.(check bool) "no retry requested" false refresh_requested;
      Eio.Promise.resolve resolve_release_worker ();
      Eio.Promise.await second_waiter_done;
      let submissions, joins, active, _, snapshot_present, refresh_requested =
        Server_routes_http_runtime.For_testing.full_health_refresh_worker_stats ()
      in
      Alcotest.(check int) "compute ran exactly once" 1 !compute_count;
      Alcotest.(check int) "submission count stays one" 1 submissions;
      Alcotest.(check int) "join count stays one" 1 joins;
      Alcotest.(check bool) "worker settles" false active;
      Alcotest.(check bool) "late worker publishes current result" true snapshot_present;
      Alcotest.(check bool) "settled result needs no retry" false refresh_requested)

let test_full_health_refresh_worker_settles_on_owner_switch_cancellation () =
  let module Refresh = Server_routes_http_runtime.For_testing in
  let exception Worker_switch_cancelled in
  Refresh.reset_full_health_snapshot ();
  Fun.protect ~finally:Refresh.reset_full_health_snapshot (fun () ->
      Server_routes_http_runtime.invalidate_full_health_snapshot ();
      Eio.Switch.run (fun outer_sw ->
          let worker_started, resolve_worker_started = Eio.Promise.create () in
          let blocked, _ = Eio.Promise.create () in
          let joined_outcome, resolve_joined_outcome = Eio.Promise.create () in
          let owner_cancelled =
            try
              Eio.Switch.run (fun worker_sw ->
                  Eio.Fiber.fork ~sw:outer_sw (fun () ->
                      Eio.Promise.await worker_started;
                      let outcome =
                        try
                          Refresh.run_full_health_refresh_worker ~sw:outer_sw
                            ~compute:(fun () ->
                              Alcotest.fail "joined waiter started a second worker");
                          `Completed
                        with Eio.Cancel.Cancelled _ | Worker_switch_cancelled ->
                          `Cancelled
                      in
                      Eio.Promise.resolve resolve_joined_outcome outcome);
                  Eio.Fiber.fork ~sw:worker_sw (fun () ->
                      Eio.Promise.await worker_started;
                      Eio.Fiber.yield ();
                      Eio.Switch.fail worker_sw Worker_switch_cancelled);
                  Refresh.run_full_health_refresh_worker ~sw:worker_sw
                    ~compute:(fun () ->
                      Eio.Promise.resolve resolve_worker_started ();
                      Eio.Promise.await blocked;
                      Ok []));
              false
            with Worker_switch_cancelled -> true
          in
          Alcotest.(check bool) "worker switch cancellation propagates" true owner_cancelled;
          Alcotest.(check bool) "joined waiter is released on worker cancellation" true
            (Eio.Promise.await joined_outcome = `Cancelled);
          let submissions, joins, active, _, snapshot_present, requested =
            Refresh.full_health_refresh_worker_stats ()
          in
          Alcotest.(check int) "cancelled worker submitted once" 1 submissions;
          Alcotest.(check int) "joined waiter counted once" 1 joins;
          Alcotest.(check bool) "cancelled worker clears active ownership" false active;
          Alcotest.(check bool) "cancelled worker publishes no snapshot" false snapshot_present;
          Alcotest.(check bool) "cancelled worker preserves prior refresh request" true requested;
          Refresh.run_full_health_refresh_worker ~sw:outer_sw
            ~compute:(fun () -> Ok []);
          let submissions, _, active, _, snapshot_present, requested =
            Refresh.full_health_refresh_worker_stats ()
          in
          Alcotest.(check int) "successor worker submits cleanly" 2 submissions;
          Alcotest.(check bool) "successor worker settles" false active;
          Alcotest.(check bool) "successor worker publishes snapshot" true snapshot_present;
          Alcotest.(check bool) "successor worker clears request flag" false requested))

let test_full_health_refresh_state_preserves_independent_direct_and_worker_flight () =
  let module Refresh_state = Server_full_health_refresh_state in
  let state = Refresh_state.empty |> Refresh_state.request in
  let plan =
    match Refresh_state.admit state with
    | Refresh_state.Start plan -> plan
    | Refresh_state.Join _ -> Alcotest.fail "expected cold start plan"
  in
  let state_with_worker, worker =
    Refresh_state.start ~now:10.0 ~completion:() plan
  in
  let state_both_in_flight =
    Refresh_state.begin_direct ~now:25.0 state_with_worker
  in
  let after_direct_cancel =
    Refresh_state.cancel_direct ~was_requested:false state_both_in_flight
  in
  (match after_direct_cancel.flight with
   | Refresh_state.In_flight (Some started_at) ->
       Alcotest.(check (float 0.0001))
         "cancel_direct restores active worker started_at"
         10.0
         started_at
   | Refresh_state.In_flight None | Refresh_state.Idle ->
       Alcotest.fail "expected active worker flight timestamp after direct cancel");
  let after_worker_cancel, dirty =
    match Refresh_state.cancel_worker ~id:worker.id state_both_in_flight with
    | Some result -> result
    | None -> Alcotest.fail "expected active worker cancellation to succeed"
  in
  Alcotest.(check bool) "uninvalidated worker is not dirty" false dirty;
  Alcotest.(check bool)
    "worker cancel restores pre-existing request flag"
    true
    after_worker_cancel.requested;
  (match after_worker_cancel.flight with
   | Refresh_state.In_flight (Some started_at) ->
       Alcotest.(check (float 0.0001))
         "cancel_worker preserves concurrent direct refresh started_at"
         25.0
         started_at
   | Refresh_state.In_flight None | Refresh_state.Idle ->
       Alcotest.fail "expected direct refresh flight timestamp after worker cancel");
  let after_both_cancel =
    Refresh_state.cancel_direct ~was_requested:false after_worker_cancel
  in
  (match after_both_cancel.flight with
   | Refresh_state.Idle -> ()
   | Refresh_state.In_flight _ ->
       Alcotest.fail "expected Idle flight after both worker and direct cancel")

let test_full_health_refresh_worker_publishes_dirty_observation ~has_last_good =
  let module Refresh = Server_routes_http_runtime.For_testing in
  let open Yojson.Safe.Util in
  Refresh.reset_full_health_snapshot ();
  Fun.protect ~finally:Refresh.reset_full_health_snapshot (fun () ->
      let request = Httpun.Request.create `GET "/health?full=1" in
      let read () = Server_routes_http_runtime.make_health_response_json request in
      let metadata json = json |> member "full_health_snapshot" in
      let measured_fields n = ["audit_measurement", `Int n] in
      Eio.Switch.run (fun sw ->
          if has_last_good then
            Refresh.run_full_health_refresh_worker ~sw
              ~compute:(fun () -> Ok (measured_fields 0));
          let worker_started, resolve_worker_started = Eio.Promise.create () in
          let release_worker, resolve_release_worker = Eio.Promise.create () in
          let worker_done, resolve_worker_done = Eio.Promise.create () in
          Eio.Fiber.fork ~sw (fun () ->
              Refresh.run_full_health_refresh_worker ~sw ~compute:(fun () ->
                  Eio.Promise.resolve resolve_worker_started ();
                  Eio.Promise.await release_worker;
                  Ok (measured_fields 1));
              Eio.Promise.resolve resolve_worker_done ());
          Eio.Promise.await worker_started;
          let before_invalidation = Unix.gettimeofday () in
          Server_routes_http_runtime.invalidate_full_health_snapshot ();
          let after_invalidation = Unix.gettimeofday () in
          (* Further mutations must not move the first stale timestamp. *)
          Server_routes_http_runtime.invalidate_full_health_snapshot ();
          Eio.Promise.resolve resolve_release_worker ();
          Eio.Promise.await worker_done;
          let submissions, joins, active, generation, snapshot_present, requested =
            Refresh.full_health_refresh_worker_stats ()
          in
          let prior_submissions = if has_last_good then 1 else 0 in
          Alcotest.(check int) "dirty worker submitted once" (prior_submissions + 1) submissions;
          Alcotest.(check int) "dirty worker had no join" 0 joins;
          Alcotest.(check bool) "dirty worker settles" false active;
          Alcotest.(check int) "each invalidation advances generation" 2 generation;
          Alcotest.(check bool) "dirty success publishes a measured observation" true snapshot_present;
          Alcotest.(check bool) "dirty success retains successor request" true requested;
          let first = read () in
          let first_metadata = metadata first in
          Alcotest.(check int) "new scan replaces the older fields" 1
            (first |> member "audit_measurement" |> to_int);
          Alcotest.(check string) "dirty success is explicitly stale" "stale"
            (first_metadata |> member "status" |> to_string);
          Alcotest.(check string) "reason is invalidation, not compute failure" "invalidated"
            (first_metadata |> member "stale_reason" |> to_string);
          Alcotest.(check bool) "completed scan is a measured observation" true
            (first_metadata |> member "last_good_available" |> to_bool);
          Alcotest.(check bool) "successful scan has no fabricated error" true
            (first_metadata |> member "error" = `Null);
          let first_stale_at = first_metadata |> member "stale_since_ts" |> to_float in
          Alcotest.(check bool) "staleness uses the first actual invalidation time" true
            (before_invalidation <= first_stale_at && first_stale_at <= after_invalidation);
          Alcotest.(check bool) "observation retains its completed measurement time" true
            (first_metadata |> member "computed_at_unix" |> to_float >= after_invalidation);
          Refresh.run_full_health_refresh_worker ~sw ~compute:(fun () ->
              Server_routes_http_runtime.invalidate_full_health_snapshot ();
              Ok (measured_fields 2));
          let second = read () in
          Alcotest.(check int) "a second dirty success still advances the observation" 2
            (second |> member "audit_measurement" |> to_int);
          Alcotest.(check string) "continuous invalidation stays stale" "stale"
            (second |> metadata |> member "status" |> to_string);
          Alcotest.(check (float 0.0)) "success without freshness cannot reset stale age"
            first_stale_at (second |> metadata |> member "stale_since_ts" |> to_float);
          let failed = Proactive_refresh.Raised (Failure "after measured dirty scan") in
          Refresh.run_full_health_refresh_worker ~sw ~compute:(fun () -> Error failed);
          let after_failure = read () in
          Alcotest.(check int) "failed successor keeps newest measured fields" 2
            (after_failure |> member "audit_measurement" |> to_int);
          Alcotest.(check string) "failed successor keeps measured timestamp"
            (second |> metadata |> member "computed_at_unix" |> Yojson.Safe.to_string)
            (after_failure |> metadata |> member "computed_at_unix" |> Yojson.Safe.to_string);
          Alcotest.(check (float 0.0)) "failure keeps the same stale horizon"
            first_stale_at (after_failure |> metadata |> member "stale_since_ts" |> to_float);
          Refresh.run_full_health_refresh_worker ~sw
            ~compute:(fun () -> Ok (measured_fields 3));
          let fresh = read () in
          let _, _, active, generation, snapshot_present, requested =
            Refresh.full_health_refresh_worker_stats ()
          in
          Alcotest.(check bool) "fresh successor settles" false active;
          Alcotest.(check int) "fresh successor uses the latest generation" 3 generation;
          Alcotest.(check bool) "fresh successor publishes" true snapshot_present;
          Alcotest.(check bool) "fresh successor clears retry" false requested;
          Alcotest.(check int) "current observation replaces stale scan" 3
            (fresh |> member "audit_measurement" |> to_int);
          Alcotest.(check string) "only uninvalidated success is ready" "ready"
            (fresh |> metadata |> member "status" |> to_string);
          Alcotest.(check bool) "fresh success ends the stale period" true
            (fresh |> metadata |> member "stale_since_ts" = `Null);
          Alcotest.(check bool) "fresh success clears failure evidence" true
            (fresh |> metadata |> member "error" = `Null)))

let test_full_health_returned_failure_preserves_observation ~has_last_good ~dirty =
  let module Refresh = Server_routes_http_runtime.For_testing in
  Refresh.reset_full_health_snapshot ();
  Fun.protect ~finally:Refresh.reset_full_health_snapshot (fun () ->
      let request = Httpun.Request.create `GET "/health?full=1" in
      if has_last_good then Refresh.refresh_full_health_snapshot_now request;
      let before = Server_routes_http_runtime.make_health_response_json request in
      let open Yojson.Safe.Util in
      let metadata json = json |> member "full_health_snapshot" in
      Alcotest.(check bool) "seed is a last-good observation exactly when requested"
        has_last_good (before |> metadata |> member "last_good_available" |> to_bool);
      let failure = Proactive_refresh.Raised (Failure "returned refresh failure") in
      Eio.Switch.run (fun sw ->
          Refresh.run_full_health_refresh_worker ~sw ~compute:(fun () ->
              if dirty then Server_routes_http_runtime.invalidate_full_health_snapshot ();
              Error failure);
          let _, _, active, _, _, requested = Refresh.full_health_refresh_worker_stats () in
          Alcotest.(check bool) "returned failure settles worker" false active;
          Alcotest.(check bool) "dirty failed result retains successor request" dirty requested;
          let after = Server_routes_http_runtime.make_health_response_json request in
          Alcotest.(check bool) "failure preserves last-good availability"
            has_last_good (after |> metadata |> member "last_good_available" |> to_bool);
          Alcotest.(check string) "failed compute remains visible"
            (Proactive_refresh.failure_message failure)
            (after |> metadata |> member "error" |> to_string);
          Alcotest.(check string) "failed compute is stale with a prior measurement"
            (if has_last_good then "stale" else "error")
            (after |> metadata |> member "status" |> to_string);
          if has_last_good then begin
            Alcotest.(check string) "failure preserves measured component fields"
              (before |> member "keeper_reaction_ledger" |> Yojson.Safe.to_string)
              (after |> member "keeper_reaction_ledger" |> Yojson.Safe.to_string);
            Alcotest.(check string) "failure preserves measurement timestamp"
              (before |> metadata |> member "computed_at_unix" |> Yojson.Safe.to_string)
              (after |> metadata |> member "computed_at_unix" |> Yojson.Safe.to_string)
          end;
          Refresh.run_full_health_refresh_worker ~sw ~compute:(fun () -> Error failure);
          let repeated = Server_routes_http_runtime.make_health_response_json request in
          Alcotest.(check string) "repeated returned failures retain first stale time"
            (after |> metadata |> member "stale_since_ts" |> Yojson.Safe.to_string)
            (repeated |> metadata |> member "stale_since_ts" |> Yojson.Safe.to_string);
          Refresh.run_full_health_refresh_worker ~sw ~compute:(fun () -> Ok []);
          let recovered = Server_routes_http_runtime.make_health_response_json request in
          Alcotest.(check string) "successful successor restores current observation" "ready"
            (recovered |> metadata |> member "status" |> to_string);
          Alcotest.(check bool) "successful successor clears error" true
            (recovered |> metadata |> member "error" = `Null);
          Alcotest.(check bool) "successful successor clears stale time" true
            (recovered |> metadata |> member "stale_since_ts" = `Null)))

let test_full_health_returned_failure_after_wait_timeout () =
  let module Refresh = Server_routes_http_runtime.For_testing in
  Refresh.reset_full_health_snapshot ();
  Fun.protect ~finally:Refresh.reset_full_health_snapshot (fun () ->
      let request = Httpun.Request.create `GET "/health?full=1" in
      Refresh.refresh_full_health_snapshot_now request;
      let timeout = Proactive_refresh.Timed_out
        { label = "full_health_snapshot"; phase = Proactive_refresh.Refresh;
          timeout_s = 16.0; elapsed_s = 17.0 }
      in
      Eio.Switch.run (fun sw ->
          Refresh.run_full_health_refresh_worker ~sw ~compute:(fun () ->
              Refresh.mark_full_health_refresh_wait_failure timeout;
              Server_routes_http_runtime.invalidate_full_health_snapshot ();
              Error (Proactive_refresh.Raised (Failure "late returned failure"))));
      let _, _, active, _, _, requested = Refresh.full_health_refresh_worker_stats () in
      Alcotest.(check bool) "timed-out worker eventually settles" false active;
      Alcotest.(check bool) "invalidation still requests a successor" true requested;
      let after = Server_routes_http_runtime.make_health_response_json request in
      let open Yojson.Safe.Util in
      let metadata = after |> member "full_health_snapshot" in
      Alcotest.(check bool) "timeout keeps last-good observation" true
        (metadata |> member "last_good_available" |> to_bool);
      Alcotest.(check string) "failed attempt keeps its already recorded timeout"
        (Proactive_refresh.failure_message timeout)
        (metadata |> member "error" |> to_string))

let test_full_health_critical_failure_edge_and_recovery () =
  let module Refresh = Server_routes_http_runtime.For_testing in
  Refresh.reset_full_health_snapshot ();
  Fun.protect ~finally:Refresh.reset_full_health_snapshot (fun () ->
      let threshold = Env_config_runtime.Dashboard.full_health_critical_failure_threshold in
      let critical_total () =
        Otel_metric_store.metric_value_or_zero
          "masc_full_health_refresh_critical_total"
          ~labels:[ "reason", "consecutive_failures" ] ()
      in
      let before = critical_total () in
      let check_alerts label expected =
        Alcotest.(check (float 0.)) label expected (critical_total () -. before)
      in
      let failure = Proactive_refresh.Raised (Failure "critical refresh outage") in
      let timeout = Proactive_refresh.Timed_out
        { label = "full_health_snapshot"; phase = Proactive_refresh.Refresh;
          timeout_s = 16.0; elapsed_s = 17.0 }
      in
      Eio.Switch.run (fun sw ->
          let fail_refresh () =
            Refresh.run_full_health_refresh_worker ~sw ~compute:(fun () -> Error failure)
          in
          Refresh.run_full_health_refresh_worker ~sw ~compute:(fun () ->
              Refresh.mark_full_health_refresh_wait_failure timeout;
              Refresh.mark_full_health_refresh_wait_failure timeout;
              Error failure);
          check_alerts "waiter and late failure count as one failed attempt"
            (if threshold = 1 then 1. else 0.);
          for _ = 2 to threshold - 1 do fail_refresh () done;
          if threshold > 1 then begin
            check_alerts "no critical alert before the configured edge" 0.;
            fail_refresh ()
          end;
          check_alerts "one critical alert at the configured edge" 1.;
          fail_refresh ();
          check_alerts "further outage failures do not repeat the alert" 1.;
          Refresh.run_full_health_refresh_worker ~sw ~compute:(fun () -> Ok []);
          for _ = 1 to threshold - 1 do fail_refresh () done;
          check_alerts "success starts a new failure streak" 1.;
          fail_refresh ();
          check_alerts "a later outage has its own critical edge" 2.))

let test_full_health_dirty_success_after_wait_timeout () =
  let module Refresh = Server_routes_http_runtime.For_testing in
  let open Yojson.Safe.Util in
  Refresh.reset_full_health_snapshot ();
  Fun.protect ~finally:Refresh.reset_full_health_snapshot (fun () ->
      let request = Httpun.Request.create `GET "/health?full=1" in
      let timeout = Proactive_refresh.Timed_out
        { label = "full_health_snapshot"; phase = Proactive_refresh.Refresh;
          timeout_s = 16.0; elapsed_s = 17.0 }
      in
      let failed_stale_since = ref `Null in
      Eio.Switch.run (fun sw ->
          Refresh.run_full_health_refresh_worker ~sw ~compute:(fun () ->
              Refresh.mark_full_health_refresh_wait_failure timeout;
              let failed = Server_routes_http_runtime.make_health_response_json request in
              failed_stale_since := failed |> member "full_health_snapshot" |> member "stale_since_ts";
              Server_routes_http_runtime.invalidate_full_health_snapshot ();
              Ok ["audit_measurement", `Int 4]));
      let _, _, active, _, snapshot_present, requested = Refresh.full_health_refresh_worker_stats () in
      Alcotest.(check bool) "late success settles the timed-out worker" false active;
      Alcotest.(check bool) "late success supplies a real observation" true snapshot_present;
      Alcotest.(check bool) "late invalidated success still needs a successor" true requested;
      let after = Server_routes_http_runtime.make_health_response_json request in
      let metadata = after |> member "full_health_snapshot" in
      Alcotest.(check int) "late measured fields replace the error placeholder" 4
        (after |> member "audit_measurement" |> to_int);
      Alcotest.(check string) "compute success is still stale" "stale"
        (metadata |> member "status" |> to_string);
      Alcotest.(check string) "remaining problem is invalidation" "invalidated"
        (metadata |> member "stale_reason" |> to_string);
      Alcotest.(check bool) "successful compute clears the timeout error" true
        (metadata |> member "error" = `Null);
      Alcotest.(check bool) "success supplies measured data" true
        (metadata |> member "last_good_available" |> to_bool);
      Alcotest.(check string) "success without freshness preserves the failure's stale horizon"
        (Yojson.Safe.to_string !failed_stale_since)
        (metadata |> member "stale_since_ts" |> Yojson.Safe.to_string))

(* Every field the full computation produces is in the [/health?full=1]
   response, once. A section used to reach the response only when its name was
   also in the rollup's list, so [runtime_truth] and [server_hibernation] were
   computed on every refresh and left out (#53985). *)
let test_full_health_response_carries_every_computed_field () =
  Server_routes_http_runtime.For_testing.reset_full_health_snapshot ();
  let request = Httpun.Request.create `GET "/health?full=1" in
  Server_routes_http_runtime.For_testing.refresh_full_health_snapshot_now request;
  let computed =
    Yojson.Safe.Util.keys (Server_routes_http_runtime.make_health_json request)
  in
  let response =
    Yojson.Safe.Util.keys (Server_routes_http_runtime.make_health_response_json request)
  in
  Alcotest.(check (list string)) "no computed field is left out" []
    (List.filter (fun name -> not (List.mem name response)) computed);
  Alcotest.(check bool) "the Memory writers' section is answered" true
    (List.mem "librarian" response);
  Alcotest.(check (list string)) "no key is answered twice" []
    (List.filter
       (fun name -> List.length (List.filter (String.equal name) response) > 1)
       response)

let test_full_health_refresh_timeout_preserves_last_snapshot () =
  Server_routes_http_runtime.For_testing.reset_full_health_snapshot ();
  let request = Httpun.Request.create `GET "/health?full=1" in
  Server_routes_http_runtime.For_testing.refresh_full_health_snapshot_now request;
  let before = Server_routes_http_runtime.make_health_response_json request in
  let open Yojson.Safe.Util in
  let before_reaction_ledger = before |> member "keeper_reaction_ledger" in
  let timeout_failure =
    Proactive_refresh.Timed_out
      { label = "full_health_snapshot"
      ; phase = Proactive_refresh.Refresh
      ; timeout_s = 16.0
      ; elapsed_s = 17.0
      }
  in
  Server_routes_http_runtime.For_testing.mark_full_health_snapshot_failure
    timeout_failure;
  let after = Server_routes_http_runtime.make_health_response_json request in
  Alcotest.(check string) "timeout marks snapshot stale" "stale"
    (after |> member "full_health_snapshot" |> member "status" |> to_string);
  Alcotest.(check bool) "timeout marks timed out component" true
    (after |> member "full_health_snapshot" |> member "component_timed_out"
     |> to_bool);
  Alcotest.(check bool) "timeout keeps last-good marker" true
    (after |> member "full_health_snapshot" |> member "last_good_available"
     |> to_bool);
  Alcotest.(check string)
    "timeout error is surfaced"
    (Proactive_refresh.failure_message timeout_failure)
    (after |> member "full_health_snapshot" |> member "error" |> to_string);
  Alcotest.(check string) "timeout stale reason" "last_good_refresh_timeout"
    (after |> member "full_health_snapshot" |> member "stale_reason" |> to_string);
  Alcotest.(check bool) "timeout stale age is surfaced" true
    (match after |> member "full_health_snapshot" |> member "stale_age_ms" with
     | `Int age -> age >= 0
     | _ -> false);
  Alcotest.(check bool) "timeout records stale-since timestamp" true
    (match after |> member "full_health_snapshot" |> member "stale_since_ts" with
     | `Float _ | `Int _ -> true
     | _ -> false);
  Alcotest.(check string) "timeout preserves previous heavy fields"
    (Yojson.Safe.to_string before_reaction_ledger)
    (after |> member "keeper_reaction_ledger" |> Yojson.Safe.to_string)

let test_full_health_cold_refresh_timeout_is_timeout_not_error () =
  Server_routes_http_runtime.For_testing.reset_full_health_snapshot ();
  let request = Httpun.Request.create `GET "/health?full=1" in
  let _before = Server_routes_http_runtime.make_health_response_json request in
  let timeout_failure =
    Proactive_refresh.Timed_out
      { label = "full_health_snapshot"
      ; phase = Proactive_refresh.Refresh
      ; timeout_s = 16.0
      ; elapsed_s = 17.0
      }
  in
  Server_routes_http_runtime.For_testing.mark_full_health_snapshot_failure
    timeout_failure;
  let after = Server_routes_http_runtime.make_health_response_json request in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "cold timeout status" "timeout"
    (after |> member "full_health_snapshot" |> member "status" |> to_string);
  Alcotest.(check bool) "cold timeout marks metadata timeout" true
    (after |> member "full_health_snapshot" |> member "component_timed_out"
     |> to_bool);
  Alcotest.(check bool) "cold timeout has no last good" false
    (after |> member "full_health_snapshot" |> member "last_good_available"
     |> to_bool);
  Alcotest.(check string) "cold timeout stale reason" "refresh_timeout"
    (after |> member "full_health_snapshot" |> member "stale_reason" |> to_string);
  Alcotest.(check bool) "cold timeout stale age is surfaced" true
    (match after |> member "full_health_snapshot" |> member "stale_age_ms" with
     | `Int age -> age >= 0
     | _ -> false);
  (* The fleet stream reads this same body. A cold refresh that timed out has
     no reading to tell and is not a fleet of zeros. It is a scan that ran out
     of time, and the stream reports it as one. *)
  match Fleet_stream_health_section.fleet_of_health_fields (to_assoc after) with
  | Ok _ -> Alcotest.fail "a timed-out cold refresh read as a fleet reading"
  | Error (Fleet_stream_health_section.Scan_failed Fleet_stream.Scan_timed_out) -> ()
  | Error (Fleet_stream_health_section.Scan_failed Fleet_stream.Scan_failed) ->
    Alcotest.fail "a timed-out cold refresh read as a failed scan"
  | Error (Fleet_stream_health_section.Not_measured { status }) ->
    Alcotest.fail ("a timed-out cold refresh read as not measured: " ^ status)
  | Error (Fleet_stream_health_section.Unreadable detail) -> Alcotest.fail detail

(* After a refresh that timed out, the fleet section is still the last good
   scan, and only the snapshot beside it says so: it is stale, it still names
   when the last good refresh ran, and it gives the timeout as the reason
   (#38499). The section itself still reads as a fleet. *)
let test_a_last_good_snapshot_says_it_is_stale () =
  Server_routes_http_runtime.For_testing.reset_full_health_snapshot ();
  let request = Httpun.Request.create `GET "/health?full=1" in
  Server_routes_http_runtime.For_testing.refresh_full_health_snapshot_now request;
  let before = Server_routes_http_runtime.make_health_response_json request in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "a just-refreshed snapshot is ready" "ready"
    (before |> member "full_health_snapshot" |> member "status" |> to_string);
  let measured_at =
    before |> member "full_health_snapshot" |> member "computed_at_unix"
    |> to_number
  in
  Server_routes_http_runtime.For_testing.mark_full_health_snapshot_failure
    (Proactive_refresh.Timed_out
       { label = "full_health_snapshot"
       ; phase = Proactive_refresh.Refresh
       ; timeout_s = 16.0
       ; elapsed_s = 17.0
       });
  let after = Server_routes_http_runtime.make_health_response_json request in
  Alcotest.(check string) "the snapshot is stale" "stale"
    (after |> member "full_health_snapshot" |> member "status" |> to_string);
  Alcotest.(check (float 0.)) "measured when the last good refresh ran"
    measured_at
    (after |> member "full_health_snapshot" |> member "computed_at_unix" |> to_number);
  Alcotest.(check string) "the server's reason" "last_good_refresh_timeout"
    (after |> member "full_health_snapshot" |> member "stale_reason" |> to_string);
  match Fleet_stream_health_section.fleet_of_health_fields (to_assoc after) with
  | Ok _ -> ()
  | Error err -> Alcotest.fail (Fleet_stream_health_section.error_to_string err)

(* With no snapshot yet the health body carries the fleet section as the
   "warming" placeholder. The fleet stream reads that exact body as no
   reading, so a renamed placeholder key fails here rather than turning every
   rebuild into an unreadable section. *)
let test_a_rebuilding_snapshot_has_no_fleet_reading () =
  Server_routes_http_runtime.For_testing.reset_full_health_snapshot ();
  let request = Httpun.Request.create `GET "/health?full=1" in
  let body = Server_routes_http_runtime.make_health_response_json request in
  match Fleet_stream_health_section.fleet_of_health_fields (Yojson.Safe.Util.to_assoc body) with
  | Error (Fleet_stream_health_section.Not_measured { status }) ->
    Alcotest.(check string) "the placeholder's word" "warming" status
  | Ok _ -> Alcotest.fail "a snapshot being rebuilt read as a fleet reading"
  | Error (Fleet_stream_health_section.Scan_failed _) ->
    Alcotest.fail "a snapshot being rebuilt read as a failed scan"
  | Error (Fleet_stream_health_section.Unreadable detail) -> Alcotest.fail detail

let test_health_response_survives_deleted_cwd () =
  with_temp_dir "health-deleted-cwd" (fun dir ->
      let deleted_cwd = Filename.concat dir "deleted-cwd" in
      Unix.mkdir deleted_cwd 0o755;
      with_env "MASC_BASE_PATH" (Some dir) @@ fun () ->
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      let saved_cwd = Sys.getcwd () in
      let expected_base_path =
        try Unix.realpath dir with
        | Unix.Unix_error _ -> dir
      in
      Config_dir_resolver.reset ();
      Unix.chdir deleted_cwd;
      Unix.rmdir deleted_cwd;
      Fun.protect
        ~finally:(fun () ->
          Unix.chdir saved_cwd;
          Config_dir_resolver.reset ())
        (fun () ->
          let request = Httpun.Request.create `GET "/health" in
          let json =
            Server_routes_http_runtime.make_health_response_json request
          in
          let open Yojson.Safe.Util in
          Alcotest.(check string)
            "deleted cwd health still returns probe"
            "probe"
            (json |> member "health_detail" |> to_string);
          Alcotest.(check string)
            "deleted cwd resolver falls back to base path"
            expected_base_path
            (json
             |> member "paths"
             |> member "effective_base_path"
             |> to_string)))

let test_retention_does_not_hold_restoration () =
  let previous = Server_startup_state.snapshot () in
  Fun.protect
    ~finally:(fun () -> Server_startup_state.For_testing.restore previous)
    (fun () ->
      Server_startup_state.reset ();
      Server_startup_state.mark_state_ready () |> Result.get_ok;
      Server_startup_state.prepare_lazy_tasks
        ~tasks:(Server_runtime_bootstrap.lazy_startup_task_names ())
      |> Result.get_ok;
      Eio_main.run (fun _ ->
        Eio.Switch.run (fun sw ->
          let entered, entered_r = Eio.Promise.create () in
          let release, release_r = Eio.Promise.create () in
          let finished, finished_r = Eio.Promise.create () in
          Server_runtime_startup_maintenance.start_maintenance ~sw
            ~task:Server_runtime_startup_maintenance.Jsonl_retention
            ~run:(fun () ->
              Eio.Promise.resolve entered_r ();
              Eio.Promise.await release;
              Eio.Promise.resolve finished_r ());
          Eio.Promise.await entered;
          Alcotest.(check bool) "pending restoration remains observable"
            false (Server_startup_state.pending_lazy_tasks () = []);
          Server_startup_state.finish_lazy_task ~task:"restore_sessions";
          Alcotest.(check (list string)) "held retention does not hold the barrier"
            [] (Server_startup_state.pending_lazy_tasks ());
          let state = Server_startup_state.snapshot () in
          Alcotest.(check bool) "restoration completion publishes ready"
            true (state.phase = Server_startup_state.Ready);
          Alcotest.(check (option string)) "maintenance needs no boot-guard failure"
            None state.last_error;
          Eio.Promise.resolve release_r ();
          Eio.Promise.await finished)))

let test_retention_failure_does_not_fail_owner () =
  let previous = Server_startup_state.snapshot () in
  Fun.protect
    ~finally:(fun () -> Server_startup_state.For_testing.restore previous)
    (fun () ->
      Server_startup_state.reset ();
      Server_startup_state.mark_state_ready () |> Result.get_ok;
      let entered = ref false in
      Eio_main.run (fun _ ->
        Eio.Switch.run (fun sw ->
          Server_runtime_startup_maintenance.start_maintenance ~sw
            ~task:Server_runtime_startup_maintenance.Jsonl_retention
            ~run:(fun () -> entered := true; raise Exit)));
      Alcotest.(check bool) "failing maintenance actually ran" true !entered;
      let state = Server_startup_state.snapshot () in
      Alcotest.(check bool) "ordinary maintenance failure leaves owner ready"
        true (state.phase = Server_startup_state.Ready);
      Alcotest.(check (option string)) "maintenance does not fail the startup barrier"
        None state.last_error)

let test_keeper_lifecycle_refresh_invalidates_projection_snapshot () =
  with_temp_dir "keeper-lifecycle-projection" (fun dir ->
    let config = Workspace.default_config dir in
    let compute_count = ref 0 in
    let read_snapshot () =
      Dashboard_projection_cache.get_or_compute_snapshot_json
        ~config
        ~actor:(Some "lifecycle-test")
        (fun _ -> Pool_work.cpu ~name:__FUNCTION__ (fun () ->
           incr compute_count;
           `Assoc [ "revision", `Int !compute_count ]))
    in
    let revision =
      Yojson.Safe.Util.(read_snapshot () |> member "revision" |> to_int)
    in
    Alcotest.(check int) "initial revision" 1 revision;
    let cached_revision =
      Yojson.Safe.Util.(read_snapshot () |> member "revision" |> to_int)
    in
    Alcotest.(check int) "snapshot is cached" 1 cached_revision;
    Alcotest.(check int) "compute before lifecycle" 1 !compute_count;
    Server_bootstrap_loops.For_testing.refresh_dashboard_for_keeper_lifecycle
      ~config
      ~keeper_name:"purged-keeper"
      (Keeper_lifecycle_events.Custom_event
         { verb = Keeper_lifecycle_events.Purged; phase = None });
    let refreshed_revision =
      Yojson.Safe.Util.(read_snapshot () |> member "revision" |> to_int)
    in
    Alcotest.(check int) "purge invalidates snapshot" 2 refreshed_revision;
    Alcotest.(check int) "compute after lifecycle" 2 !compute_count)

(* The lifecycle listener's batch, fed by the real publisher through a
   subscription shaped like the listener's. [refresh] and [invalidate_all]
   record what the batch asks for instead of touching dashboard caches.

   [Event_bus_slots.set_masc] is process-wide with no unset, so after these
   cases the slot holds this bus, unsubscribed, instead of [None]. Every case
   that publishes below runs inside this helper, and no case in this binary
   asserts the empty slot. Reaching for an unset would mean adding a
   test-only backdoor to a production module. *)
let with_lifecycle_subscription ~capacity f =
  Eio_main.run @@ fun _env ->
  let bus = Agent_core.Event_bus.create () in
  Event_bus_slots.set_masc bus;
  let subscription =
    Runtime_event_bus.subscribe
      ~capacity
      ~overflow:Agent_core.Event_bus.Drop_oldest
      ~purpose:"lifecycle_listener_test"
      ~filter:(Agent_core.Event_bus.filter_topic "masc.keeper.lifecycle")
      bus
  in
  Fun.protect
    ~finally:(fun () -> Runtime_event_bus.unsubscribe bus subscription)
    (fun () -> f subscription)

let publish_keeper_started keeper_name =
  Keeper_event_publisher.publish_keeper_lifecycle
    ~event:
      (Keeper_lifecycle_events.Custom_event
         { verb = Keeper_lifecycle_events.Started; phase = None })
    ~keeper_name
    ~detail:"lifecycle listener test"
    ()

let test_keeper_lifecycle_batch_refreshes_past_a_raising_event () =
  with_lifecycle_subscription ~capacity:8 (fun subscription ->
    List.iter publish_keeper_started [ "keeper-a"; "keeper-b"; "keeper-c" ];
    let refreshed = ref [] in
    let invalidations = ref 0 in
    let results =
      Server_bootstrap_loops.For_testing.handle_keeper_lifecycle_batch
        ~refresh:(fun ~keeper_name _event ->
          if String.equal keeper_name "keeper-b"
          then
            invalid_arg
              "dashboard execution cache: unknown current keeper status \"bogus\"";
          refreshed := keeper_name :: !refreshed)
        ~invalidate_all:(fun () -> incr invalidations)
        (Runtime_event_bus.drain_reporting_drops subscription)
    in
    Alcotest.(check (list string))
      "events after the raising one are still refreshed"
      [ "keeper-a"; "keeper-c" ]
      (List.rev !refreshed);
    (match results with
     | [ Server_bootstrap_loops.Lifecycle_refreshed
       ; Server_bootstrap_loops.Lifecycle_refresh_failed
           { keeper_name = "keeper-b"; error = Invalid_argument _; _ }
       ; Server_bootstrap_loops.Lifecycle_refreshed
       ] -> ()
     | _ -> Alcotest.fail "expected keeper-b failed between two refreshed events");
    Alcotest.(check int)
      "a failed refresh invalidates every keeper cache once"
      1
      !invalidations)

let test_keeper_lifecycle_overflow_invalidates_every_keeper_cache () =
  with_lifecycle_subscription ~capacity:2 (fun subscription ->
    let refreshed = ref [] in
    let invalidations = ref 0 in
    let handle drained =
      let (_ : Server_bootstrap_loops.keeper_lifecycle_refresh list) =
        Server_bootstrap_loops.For_testing.handle_keeper_lifecycle_batch
          ~refresh:(fun ~keeper_name _event ->
            refreshed := keeper_name :: !refreshed)
          ~invalidate_all:(fun () -> incr invalidations)
          drained
      in
      ()
    in
    List.iter publish_keeper_started [ "keeper-a"; "keeper-b"; "keeper-c" ];
    let drained = Runtime_event_bus.drain_reporting_drops subscription in
    (match drained.Runtime_event_bus.overflow_loss with
     | Runtime_event_bus.Dropped 1 -> ()
     | Runtime_event_bus.Dropped count ->
       Alcotest.failf "expected one dropped event, got %d" count
     | Runtime_event_bus.Nothing_dropped ->
       Alcotest.fail "the overflow drop was not reported");
    handle drained;
    Alcotest.(check (list string))
      "the events that survived are refreshed"
      [ "keeper-b"; "keeper-c" ]
      (List.rev !refreshed);
    Alcotest.(check int) "a drop invalidates every keeper cache" 1 !invalidations;
    publish_keeper_started "keeper-d";
    let drained = Runtime_event_bus.drain_reporting_drops subscription in
    (match drained.Runtime_event_bus.overflow_loss with
     | Runtime_event_bus.Nothing_dropped -> ()
     | Runtime_event_bus.Dropped count ->
       Alcotest.failf "the earlier drop was reported again (%d)" count);
    handle drained;
    Alcotest.(check int)
      "a batch with no drop and no failure does not invalidate"
      1
      !invalidations)

let test_keeper_lifecycle_undecodable_invalidates_every_keeper_cache () =
  let malformed_lifecycle =
    Agent_core.Event_bus.mk_event
      (Agent_core.Event_bus.Custom
         ( "masc.keeper.lifecycle"
         , `Assoc [ "keeper_name", `String "keeper-a" ] ))
  in
  let unrelated =
    Agent_core.Event_bus.mk_event
      (Agent_core.Event_bus.Custom ("unrelated", `Assoc []))
  in
  let invalidations = ref 0 in
  let results =
    Server_bootstrap_loops.For_testing.handle_keeper_lifecycle_batch
      ~refresh:(fun ~keeper_name:_ _event ->
        Alcotest.fail "an undecodable or unrelated event must not refresh a keeper")
      ~invalidate_all:(fun () -> incr invalidations)
      { Runtime_event_bus.events = [ malformed_lifecycle; unrelated ]
      ; overflow_loss = Runtime_event_bus.Nothing_dropped
      }
  in
  (match results with
   | [ Server_bootstrap_loops.Lifecycle_undecodable
     ; Server_bootstrap_loops.Lifecycle_ignored
     ] -> ()
   | _ -> Alcotest.fail "expected one undecodable and one ignored event");
  Alcotest.(check int)
    "an undecodable lifecycle event invalidates every keeper cache once"
    1
    !invalidations

let test_keeper_lifecycle_cancellation_is_not_a_refresh_failure () =
  with_lifecycle_subscription ~capacity:4 (fun subscription ->
    publish_keeper_started "keeper-a";
    let invalidations = ref 0 in
    match
      Server_bootstrap_loops.For_testing.handle_keeper_lifecycle_batch
        ~refresh:(fun ~keeper_name:_ _event ->
          raise (Eio.Cancel.Cancelled (Failure "listener cancelled")))
        ~invalidate_all:(fun () -> incr invalidations)
        (Runtime_event_bus.drain_reporting_drops subscription)
    with
    | (_ : Server_bootstrap_loops.keeper_lifecycle_refresh list) ->
      Alcotest.fail "cancellation must leave the batch, not become a result"
    | exception Eio.Cancel.Cancelled _ ->
      Alcotest.(check int)
        "a cancelled batch invalidates nothing"
        0
        !invalidations)

let test_keeper_lifecycle_drop_and_failure_invalidate_once () =
  with_lifecycle_subscription ~capacity:2 (fun subscription ->
    List.iter publish_keeper_started [ "keeper-a"; "keeper-b"; "keeper-c" ];
    let refreshed = ref [] in
    let invalidations = ref 0 in
    let results =
      Server_bootstrap_loops.For_testing.handle_keeper_lifecycle_batch
        ~refresh:(fun ~keeper_name _event ->
          if String.equal keeper_name "keeper-b" then failwith "refresh failed";
          refreshed := keeper_name :: !refreshed)
        ~invalidate_all:(fun () -> incr invalidations)
        (Runtime_event_bus.drain_reporting_drops subscription)
    in
    Alcotest.(check (list string))
      "the event after the failing one is still refreshed"
      [ "keeper-c" ]
      (List.rev !refreshed);
    (match results with
     | [ Server_bootstrap_loops.Lifecycle_refresh_failed { keeper_name = "keeper-b"; _ }
       ; Server_bootstrap_loops.Lifecycle_refreshed
       ] -> ()
     | _ -> Alcotest.fail "expected keeper-b failed, then keeper-c refreshed");
    Alcotest.(check int)
      "a dropped event and a failed refresh invalidate once, not twice"
      1
      !invalidations)

(* A refresh that came back naming caches it could not drop is a failed
   refresh, not a success: the row it was meant to change is still in a cache
   somewhere, so the batch drops every keeper-dependent cache. *)
let test_keeper_lifecycle_partial_refresh_invalidates_every_keeper_cache () =
  with_lifecycle_subscription ~capacity:4 (fun subscription ->
    publish_keeper_started "keeper-a";
    let invalidations = ref 0 in
    let results =
      Server_bootstrap_loops.For_testing.handle_keeper_lifecycle_batch
        ~refresh:(fun ~keeper_name:_ _event ->
          Server_bootstrap_loops.For_testing.raise_if_surfaces_partly_dropped
            (Server_dashboard_http_keeper_api_lifecycle_post.Surfaces_partly_dropped
               [ "execution dashboard" ]))
        ~invalidate_all:(fun () -> incr invalidations)
        (Runtime_event_bus.drain_reporting_drops subscription)
    in
    (match results with
     | [ Server_bootstrap_loops.Lifecycle_refresh_failed
           { keeper_name = "keeper-a"
           ; error =
               Server_bootstrap_loops.Keeper_lifecycle_surfaces_partly_dropped
                 [ "execution dashboard" ]
           ; _
           }
       ] -> ()
     | _ ->
       Alcotest.fail "expected keeper-a to fail with the undropped cache prefix");
    Alcotest.(check int)
      "a partial refresh invalidates every keeper cache once"
      1
      !invalidations;
    Server_bootstrap_loops.For_testing.raise_if_surfaces_partly_dropped
      Server_dashboard_http_keeper_api_lifecycle_post.Surfaces_refreshed)

(* The listener fiber's own turn: drain, refresh, broadcast. The fiber body
   is this call plus the sleep, so a turn that stops draining or stops
   broadcasting fails here. *)
let test_keeper_lifecycle_listener_turn_refreshes_and_broadcasts () =
  with_lifecycle_subscription ~capacity:4 (fun subscription ->
    let refreshed = ref [] in
    let invalidations = ref 0 in
    let broadcasts = ref 0 in
    let turn () =
      Server_bootstrap_loops.For_testing.refresh_keeper_lifecycle_once
        ~subscription
        ~refresh:(fun ~keeper_name _event -> refreshed := keeper_name :: !refreshed)
        ~invalidate_all:(fun () -> incr invalidations)
        ~broadcast:(fun () -> incr broadcasts)
    in
    (match turn () with
     | [] -> ()
     | _ :: _ -> Alcotest.fail "an idle subscription has no events to refresh");
    Alcotest.(check int) "an idle turn broadcasts nothing" 0 !broadcasts;
    List.iter publish_keeper_started [ "keeper-a"; "keeper-b" ];
    (match turn () with
     | [ Server_bootstrap_loops.Lifecycle_refreshed
       ; Server_bootstrap_loops.Lifecycle_refreshed
       ] -> ()
     | _ -> Alcotest.fail "expected both published events refreshed");
    Alcotest.(check (list string))
      "both keepers refreshed, in the order they were published"
      [ "keeper-a"; "keeper-b" ]
      (List.rev !refreshed);
    Alcotest.(check int) "a turn that carried events broadcasts once" 1 !broadcasts;
    Alcotest.(check int) "a turn that lost nothing invalidates nothing" 0 !invalidations)

let test_keeper_lifecycle_listener_waits_for_publication () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let bus = Agent_core.Event_bus.create () in
      Event_bus_slots.set_masc bus;
      let subscription = Runtime_event_bus.subscribe
          ~capacity:8 ~overflow:Agent_core.Event_bus.Drop_oldest
          ~purpose:"lifecycle_wait_test"
          ~filter:(Agent_core.Event_bus.filter_topic "masc.keeper.lifecycle") bus in
      let active = ref true in
      let unsubscribe () =
        if !active then (active := false; Runtime_event_bus.unsubscribe bus subscription)
      in
      Fun.protect ~finally:unsubscribe (fun () ->
        let first, first_seen = Eio.Promise.create () in
        let second, second_seen = Eio.Promise.create () in
        let stopped, mark_stopped = Eio.Promise.create () in
        let observed = ref [] and broadcasts = ref 0 and invalidations = ref 0 in
        Eio.Fiber.fork ~sw (fun () ->
          Server_bootstrap_loops.For_testing.run_keeper_lifecycle_listener
            ~clock:(Eio.Stdenv.clock env) ~subscription ~retry_interval_s:60.0
            ~refresh:(fun ~keeper_name _ ->
              observed := keeper_name :: !observed;
              if String.equal keeper_name "wait-a" then Eio.Promise.resolve first_seen ();
              if String.equal keeper_name "wait-b" then Eio.Promise.resolve second_seen ())
            ~invalidate_all:(fun () -> incr invalidations)
            ~broadcast:(fun () -> incr broadcasts);
          Eio.Promise.resolve mark_stopped ());
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5.0 (fun () ->
          Eio.Fiber.yield ();
          Alcotest.(check int) "idle listener does not broadcast" 0 !broadcasts;
          publish_keeper_started "wait-a";
          Eio.Promise.await first;
          Eio.Fiber.yield ();
          publish_keeper_started "wait-b";
          Eio.Promise.await second;
          unsubscribe ();
          Eio.Promise.await stopped);
        Alcotest.(check (list string)) "events are refreshed in order"
          [ "wait-a"; "wait-b" ] (List.rev !observed);
        Alcotest.(check int) "each event batch broadcasts" 2 !broadcasts;
        Alcotest.(check int) "no invalidation on successful events" 0 !invalidations)))

let test_keeper_lifecycle_listener_resumes_after_iteration_failure () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let bus = Agent_core.Event_bus.create () in
      Event_bus_slots.set_masc bus;
      let subscription = Runtime_event_bus.subscribe
          ~capacity:8 ~overflow:Agent_core.Event_bus.Drop_oldest
          ~purpose:"lifecycle_retry_test"
          ~filter:(Agent_core.Event_bus.filter_topic "masc.keeper.lifecycle") bus in
      let active = ref true in
      let unsubscribe () =
        if !active then (active := false; Runtime_event_bus.unsubscribe bus subscription)
      in
      Fun.protect ~finally:unsubscribe (fun () ->
        let failed, mark_failed = Eio.Promise.create () in
        let second, second_seen = Eio.Promise.create () in
        let stopped, mark_stopped = Eio.Promise.create () in
        let attempts = ref 0 in
        Eio.Fiber.fork ~sw (fun () ->
          Server_bootstrap_loops.For_testing.run_keeper_lifecycle_listener
            ~clock:(Eio.Stdenv.clock env) ~subscription ~retry_interval_s:0.02
            ~refresh:(fun ~keeper_name _ ->
              if String.equal keeper_name "retry-b" then Eio.Promise.resolve second_seen ())
            ~invalidate_all:(fun () -> ())
            ~broadcast:(fun () ->
              incr attempts;
              if !attempts = 1 then (
                Eio.Promise.resolve mark_failed ();
                failwith "injected lifecycle broadcast failure"));
          Eio.Promise.resolve mark_stopped ());
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5.0 (fun () ->
          publish_keeper_started "retry-a";
          Eio.Promise.await failed;
          publish_keeper_started "retry-b";
          Eio.Promise.await second;
          unsubscribe ();
          Eio.Promise.await stopped);
        Alcotest.(check int) "later event broadcasts after failure" 2 !attempts)))

let test_keeper_lifecycle_wait_reports_queued_overflow () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let bus = Agent_core.Event_bus.create () in
      Event_bus_slots.set_masc bus;
      let subscription = Runtime_event_bus.subscribe
          ~capacity:2 ~overflow:Agent_core.Event_bus.Drop_oldest
          ~purpose:"lifecycle_wait_overflow_test"
          ~filter:(Agent_core.Event_bus.filter_topic "masc.keeper.lifecycle") bus in
      let active = ref true in
      let unsubscribe () =
        if !active then (active := false; Runtime_event_bus.unsubscribe bus subscription)
      in
      Fun.protect ~finally:unsubscribe (fun () ->
        let broadcasted, mark_broadcasted = Eio.Promise.create () in
        let stopped, mark_stopped = Eio.Promise.create () in
        let observed = ref [] and invalidations = ref 0 in
        List.iter publish_keeper_started [ "overflow-a"; "overflow-b"; "overflow-c" ];
        Eio.Fiber.fork ~sw (fun () ->
          Server_bootstrap_loops.For_testing.run_keeper_lifecycle_listener
            ~clock:(Eio.Stdenv.clock env) ~subscription ~retry_interval_s:60.0
            ~refresh:(fun ~keeper_name _ -> observed := keeper_name :: !observed)
            ~invalidate_all:(fun () -> incr invalidations)
            ~broadcast:(fun () -> Eio.Promise.resolve mark_broadcasted ());
          Eio.Promise.resolve mark_stopped ());
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5.0 (fun () ->
          Eio.Promise.await broadcasted;
          unsubscribe ();
          Eio.Promise.await stopped);
        Alcotest.(check (list string)) "the newest queued events are handled"
          [ "overflow-b"; "overflow-c" ] (List.rev !observed);
        Alcotest.(check int) "a lost event invalidates all dependent caches" 1 !invalidations)))

let test_startup_state_json () =
  Server_startup_state.reset ();
  Server_startup_state.mark_state_ready ()
  |> Result.get_ok;
  Server_startup_state.prepare_lazy_tasks
    ~tasks:[ "restore_sessions"; "keeper_bootstrap" ]
  |> Result.get_ok;
  Server_startup_state.finish_lazy_task ~task:"restore_sessions";
  Server_startup_state.fail_lazy_task ~task:"keeper_bootstrap"
    ~error:"keeper failed";
  let json = Server_startup_state.to_yojson () in
  Alcotest.(check string) "phase becomes degraded" "degraded"
    (json_string_field "phase" json);
  Alcotest.(check bool) "state remains ready" true
    (json_bool_field "state_ready" json);
  Alcotest.(check string) "last error recorded" "keeper failed"
    (json_string_field "last_error" json);
  Alcotest.(check (list string))
    "startup snapshot exposes only lifecycle and diagnostics"
    (List.sort String.compare
       [ "phase"; "state_ready"; "pending_lazy_tasks"; "last_error";
         "path_diagnostics"; "config_resolution"; "elapsed_sec";
         "step"; "idle_sec"; "stall_timeout_sec"; "product";
         "model_runtime" ])
    (json |> json_assoc |> List.map fst |> List.sort String.compare);
  let product = List.assoc "product" (json_assoc json) in
  Alcotest.(check (list string))
    "product snapshot exposes only owned state dimensions"
    (List.sort String.compare
       [ "lifecycle"; "lazy_tasks"; "readiness"; "last_error";
         "flat_phase" ])
    (product |> json_assoc |> List.map fst |> List.sort String.compare)

let test_startup_state_catalog_degraded_survives_lazy_activation () =
  Server_startup_state.reset ();
  Server_startup_state.mark_state_ready ()
  |> Result.get_ok;
  Server_startup_state.prepare_lazy_tasks ~tasks:[ "restore_sessions" ]
  |> Result.get_ok;
  Server_startup_state.mark_degraded
    ~error:"startup catalog validation failed: synthetic";
  Server_startup_state.finish_lazy_task ~task:"restore_sessions";
  let current = Server_startup_state.snapshot () in
  Alcotest.(check string) "phase stays degraded after lazy task completes"
    "degraded"
    (Server_startup_state.phase_to_string current.phase);
  Alcotest.(check bool) "ready flag stays true after degradation" true
    current.state_ready;
  Alcotest.(check (option string))
    "catalog validation error is preserved"
    (Some "startup catalog validation failed: synthetic")
    current.last_error

let test_startup_state_concurrent_lazy_completions_preserve_all_updates () =
  let previous = Server_startup_state.snapshot () in
  Fun.protect
    ~finally:(fun () -> Server_startup_state.For_testing.restore previous)
    (fun () ->
      let tasks = List.init 4 (Printf.sprintf "lazy-%d") in
      for _iteration = 1 to 32 do
        Server_startup_state.reset ();
        Server_startup_state.mark_state_ready () |> Result.get_ok;
        Server_startup_state.prepare_lazy_tasks ~tasks |> Result.get_ok;
        let ready = Atomic.make 0 in
        let workers =
          List.map
            (fun task ->
              Domain.spawn (fun () ->
                ignore (Atomic.fetch_and_add ready 1 : int);
                while Atomic.get ready < List.length tasks do
                  Domain.cpu_relax ()
                done;
                Server_startup_state.finish_lazy_task ~task))
            tasks
        in
        List.iter Domain.join workers;
        Alcotest.(check (list string))
          "all concurrent completions are retained"
          []
          (Server_startup_state.pending_lazy_tasks ())
      done)

let test_startup_state_liveness () =
  Server_startup_state.reset ();
  Alcotest.(check bool) "is_live returns true even during init" true
    (Server_startup_state.is_live ());
  Alcotest.(check bool) "elapsed_since_start is non-negative" true
    (Server_startup_state.elapsed_since_start () >= 0.0)

let test_startup_state_readiness_before_init () =
  Server_startup_state.reset ();
  let current = Server_startup_state.snapshot () in
  Alcotest.(check bool) "not ready before init" false current.state_ready;
  Alcotest.(check string) "phase is blocking" "blocking"
    (Server_startup_state.phase_to_string current.phase)

let test_startup_state_readiness_after_init () =
  Server_startup_state.reset ();
  Server_startup_state.mark_state_ready ()
  |> Result.get_ok;
  let current = Server_startup_state.snapshot () in
  Alcotest.(check bool) "ready after init" true current.state_ready;
  Alcotest.(check string) "phase is ready" "ready"
    (Server_startup_state.phase_to_string current.phase)

let startup_http_response ?(meth = "GET") ?(headers = []) router path =
  let output = Buffer.create 512 in
  let connection =
    Httpun.Server_connection.create (fun reqd ->
      Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
  in
  let header_lines =
    List.map (fun (name, value) -> Printf.sprintf "%s: %s\r\n" name value) headers
    |> String.concat ""
  in
  let wire =
    Printf.sprintf "%s %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%s\r\n" meth path header_lines
  in
  let input = Bigstringaf.of_string ~off:0 ~len:(String.length wire) wire in
  ignore
    (Httpun.Server_connection.read_eof connection input ~off:0
       ~len:(Bigstringaf.length input));
  let rec drain () =
    match Httpun.Server_connection.next_write_operation connection with
    | `Write iovecs ->
        let bytes =
          List.fold_left
            (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
              Buffer.add_string output
                (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
              total + iov.len)
            0 iovecs
        in
        Httpun.Server_connection.report_write_result connection (`Ok bytes);
        drain ()
    | `Yield | `Close _ -> ()
  in
  drain ();
  Buffer.contents output

(* Pin host/base_url so the shell the test runs in decides nothing. *)
let with_health_posture f =
  with_env "MASC_HOST" (Some "127.0.0.1") @@ fun () ->
  with_env "MASC_HTTP_BASE_URL" (Some "http://127.0.0.1:8935") f

(* The OpenAPI document names the listener a request was admitted on. The TLS
   listener admits a port-less Host at the https default port, and the
   document it serves is dialled back over https; the cleartext listener keeps
   http (#50025). *)
let test_openapi_servers_url_follows_the_admitted_authority () =
  with_health_posture @@ fun () ->
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  let previous_startup = Server_startup_state.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Server_startup_state.For_testing.restore previous_startup)
    (fun () ->
       Eio_main.run @@ fun _env ->
       Masc_test_rbac_fixture.with_fixture @@ fun rbac ->
       Server_startup_state.reset ();
       Server_startup_state.mark_blocking ();
       Server_auth.For_testing.restore_server_state @@
         Some
           (Mcp_server.For_testing.create_state
              ~base_path:rbac.Masc_test_rbac_fixture.base_path);
       Server_startup_state.mark_state_ready () |> Result.get_ok;
       let cleartext_authority =
         match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
         | Ok authority -> authority
         | Error `Malformed -> Alcotest.fail "fixture authority must be valid"
       in
       let tls_authority =
         let trust_policy =
           match
             Server_request_authority.make_trust_policy
               ~bind_host:"127.0.0.1" ~bind_port:8935 ~https_port:(Some 443)
               ~explicit_base_url:None
           with
           | Ok policy -> policy
           | Error error ->
             Alcotest.fail (Server_request_authority.trust_policy_error_to_string error)
         in
         let request =
           Httpun.Request.create
             ~headers:(Httpun.Headers.of_list [ "host", "127.0.0.1" ])
             `GET "/api/v1/openapi.json"
         in
         match Server_request_authority.classify_http1_request ~trust_policy request with
         | Server_request_authority.Single authority -> authority
         | Server_request_authority.Missing | Server_request_authority.Multiple
         | Server_request_authority.Malformed | Server_request_authority.Untrusted ->
           Alcotest.fail "a port-less host on the TLS listener must be admitted"
       in
       let router =
         Server_routes_http_routes_frontend.add_routes (Http_server_eio.Router.create ())
       in
       let headers = Masc_test_rbac_fixture.admin_headers rbac in
       let document authority =
         Server_request_authority.with_current authority @@ fun () ->
         startup_http_response ~headers router "/api/v1/openapi.json"
       in
       let cleartext = document cleartext_authority in
       Alcotest.(check bool) "the cleartext document is served" true
         (String.starts_with ~prefix:"HTTP/1.1 200" cleartext);
       Alcotest.(check bool) "the cleartext document is dialled over http" true
         (String_util.contains_substring cleartext "\"url\":\"http://127.0.0.1:8935\"");
       let tls = document tls_authority in
       Alcotest.(check bool) "the TLS document is served" true
         (String.starts_with ~prefix:"HTTP/1.1 200" tls);
       Alcotest.(check bool) "the TLS document is dialled over https at the default port" true
         (String_util.contains_substring tls "\"url\":\"https://127.0.0.1:443\""))

let test_openapi_and_main_eio_env_ignore_shell_public_http_base_url () =
  with_env "MASC_HTTP_BASE_URL" (Some "https://masc.example.org") @@ fun () ->
  test_openapi_servers_url_follows_the_admitted_authority ();
  let default_env = Array.to_list (main_eio_env_overrides []) in
  Alcotest.(check bool)
    "main_eio_env_overrides clears inherited MASC_HTTP_BASE_URL"
    true
    (List.mem "MASC_HTTP_BASE_URL=" default_env);
  let explicit_env =
    Array.to_list
      (main_eio_env_overrides [ ("MASC_HTTP_BASE_URL", "https://explicit.example") ])
  in
  Alcotest.(check bool)
    "main_eio_env_overrides preserves explicit MASC_HTTP_BASE_URL"
    true
    (List.mem "MASC_HTTP_BASE_URL=https://explicit.example" explicit_env)

let test_mcp_transport_requires_explicit_readiness () =
  with_health_posture @@ fun () ->
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  let previous_startup = Server_startup_state.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Server_startup_state.For_testing.restore previous_startup)
    (fun () ->
       Eio_main.run @@ fun _env ->
       Masc_test_rbac_fixture.with_fixture @@ fun rbac ->
       Server_startup_state.reset ();
       Server_startup_state.mark_blocking ();
       Server_auth.For_testing.restore_server_state @@
         Some
           (Mcp_server.For_testing.create_state
              ~base_path:rbac.Masc_test_rbac_fixture.base_path);
       let deps = Server_routes_http_common.mcp_transport_http_deps () in
       Alcotest.(check bool)
         "state publication alone does not admit MCP"
         false
         (deps.is_ready ());
       Alcotest.(check bool)
         "delayed owner readiness blocks public HTTP"
         false
         (Option.is_some (Server_auth.ready_server_state ()));
       Alcotest.(check bool)
         "state has been published before readiness"
         true
         (Result.is_ok (Server_routes_http_pages.get_server_state_result ()));
       Alcotest.(check bool)
         "unready response is not HTTP 200"
         true
         (Server_auth.not_initialized_status = `Service_unavailable);
       let authority =
         match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
         | Ok authority -> authority
         | Error `Malformed -> Alcotest.fail "fixture authority must be valid"
       in
       Server_request_authority.with_current authority @@ fun () ->
       let router =
         Server_routes_http_routes_frontend.add_routes
           (Http_server_eio.Router.create ())
       in
       let health = startup_http_response router "/health" in
       Alcotest.(check bool) "/health is live before readiness" true
         (String.starts_with ~prefix:"HTTP/1.1 200" health);
       Alcotest.(check bool) "/health reports Multi_account 4-key public probe before readiness" true
         (String_util.contains_substring health "\"account_mode\":\"Multi_account\""
          && String_util.contains_substring health "\"server\":\"masc\"");
       let readiness = startup_http_response router "/health/ready" in
       Alcotest.(check bool) "/health/ready rejects delayed owner" true
         (String.starts_with ~prefix:"HTTP/1.1 503" readiness
          && String_util.contains_substring readiness "\"ready\":false");
       let dashboard = startup_http_response router "/dashboard" in
       Alcotest.(check bool) "dashboard rejects delayed owner" true
         (String.starts_with ~prefix:"HTTP/1.1 503" dashboard);
       Alcotest.(check bool) "dashboard error body is explicit" true
         (String_util.contains_substring dashboard "engine_starting");
       Alcotest.(check bool) "dashboard gives retry hint" true
         (String_util.contains_substring (String.lowercase_ascii dashboard) "retry-after: 1");
       Server_startup_state.mark_state_ready ()
       |> Result.get_ok;
       Alcotest.(check bool)
         "explicit readiness admits MCP"
         true
         (deps.is_ready ());
       Alcotest.(check bool)
         "public HTTP admits published ready state"
         true
         (Option.is_some (Server_auth.ready_server_state ()));
       let readiness = startup_http_response router "/health/ready" in
       Alcotest.(check bool) "/health/ready admits published owner" true
         (String.starts_with ~prefix:"HTTP/1.1 200" readiness))

(* The health routes through the router, as the HTTP/1.1 listener runs them.
   [/health] answers one of three ways by who asks; the two sibling probes
   say the same to everyone. *)

let health_answer ?meth ?headers router path =
  let response = startup_http_response ?meth ?headers router path in
  let separator = "\r\n\r\n" in
  let head, body =
    let rec find from =
      if from + String.length separator > String.length response
      then Alcotest.failf "no complete response on %s: %S" path response
      else if String.equal (String.sub response from (String.length separator)) separator
      then
        ( String.sub response 0 from
        , String.sub response (from + String.length separator)
            (String.length response - from - String.length separator) )
      else find (from + 1)
    in
    find 0
  in
  match String.split_on_char '\n' head |> List.map String.trim with
  | [] -> Alcotest.failf "no status line on %s" path
  | status_line :: header_lines ->
    let status =
      match String.split_on_char ' ' status_line with
      | _ :: code :: _ ->
        (match int_of_string_opt code with
         | Some code -> code
         | None -> Alcotest.failf "unreadable status line on %s: %S" path status_line)
      | _ -> Alcotest.failf "unreadable status line on %s: %S" path status_line
    in
    let header line =
      match String.index_opt line ':' with
      | None -> None
      | Some colon ->
        Some
          ( String.lowercase_ascii (String.sub line 0 colon)
          , String.trim (String.sub line (colon + 1) (String.length line - colon - 1)) )
    in
    status, List.filter_map header header_lines, body
;;

let health_json path body =
  match Yojson.Safe.from_string body with
  | json -> json
  | exception Yojson.Json_error error ->
    Alcotest.failf "the body of %s is not JSON (%s): %S" path error body
;;

let json_keys = function
  | `Assoc fields -> List.sort String.compare (List.map fst fields)
  | json -> Alcotest.failf "expected a JSON object, got %s" (Yojson.Safe.to_string json)
;;

let public_health_keys =
  [ "account_mode"; "auth_methods"; "server"; "version" ]
let bearer token = [ "Authorization", "Bearer " ^ token ]
let server_timing_header = "server-timing"

type health_routes =
  { health_base_path : string
  ; health_router : Http_server_eio.Router.t
  ; rbac : Masc_test_rbac_fixture.t
  }

(* A published, ready Multi_account workspace with Admin, Worker, and Player
   credentials and the production table of the health routes. *)
let with_health_routes f =
  Masc_test_rbac_fixture.with_fixture_eio @@ fun rbac ->
  let dir = rbac.Masc_test_rbac_fixture.base_path in
  let config_root = make_config_root dir in
  with_env "MASC_CONFIG_DIR" (Some config_root) @@ fun () ->
  with_config_input "MASC_BASE_PATH" (Some dir) @@ fun () ->
  with_health_posture @@ fun () ->
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  let previous_startup = Server_startup_state.snapshot () in
  Config_dir_resolver.reset ();
  Server_routes_http_runtime.For_testing.reset_full_health_snapshot ();
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Server_startup_state.For_testing.restore previous_startup;
      Config_dir_resolver.reset ();
      Server_routes_http_runtime.For_testing.reset_full_health_snapshot ())
    (fun () ->
       let state = Mcp_server.For_testing.create_state ~base_path:dir in
       ignore (Workspace.init (Mcp_server.workspace_config state) ~agent_name:None);
       Server_startup_state.reset ();
       Server_startup_state.mark_blocking ();
       Server_auth.For_testing.restore_server_state (Some state);
       Server_startup_state.mark_state_ready () |> Result.get_ok;
       let authority =
         match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
         | Ok authority -> authority
         | Error `Malformed -> Alcotest.fail "fixture authority must be valid"
       in
       Server_request_authority.with_current authority @@ fun () ->
       f
         { health_base_path = dir
         ; health_router =
             Server_routes_http_routes_frontend.add_routes (Http_server_eio.Router.create ())
         ; rbac
         })
;;

let check_public_health ~name (status, headers, body) =
  let open Yojson.Safe.Util in
  let json = health_json name body in
  Alcotest.(check int) (name ^ ": status") 200 status;
  Alcotest.(check (list string)) (name ^ ": the public keys") public_health_keys
    (json_keys json);
  Alcotest.(check string) (name ^ ": server") "masc" (json |> member "server" |> to_string);
  Alcotest.(check string) (name ^ ": version") Build_version.current
    (json |> member "version" |> to_string);
  Alcotest.(check string) (name ^ ": account_mode") "Multi_account"
    (json |> member "account_mode" |> to_string);
  (match json |> member "auth_methods" with
   | `Assoc _ -> ()
   | other -> Alcotest.failf "%s: auth_methods is %s" name (Yojson.Safe.to_string other));
  Alcotest.(check bool) (name ^ ": no timing header") false
    (List.mem_assoc server_timing_header headers)
;;

let test_health_says_only_the_public_probe_without_a_credential_under_strict_auth () =
  with_health_routes @@ fun routes ->
  check_public_health ~name:Server_health_paths.health
    (health_answer routes.health_router Server_health_paths.health);
  let full_status, (_ : (string * string) list), (_ : string) =
    health_answer routes.health_router Server_health_paths.full
  in
  Alcotest.(check int) "/health?full=1 without credential requires Admin (401)" 401 full_status
;;

let test_health_answers_a_reader_in_full () =
  let open Yojson.Safe.Util in
  with_health_routes @@ fun routes ->
  let readers =
    [ "an admin browser session", Masc_test_rbac_fixture.admin_headers routes.rbac, true
    ; "a worker browser session", Masc_test_rbac_fixture.worker_headers routes.rbac, false
    ; "a worker PAT", Masc_test_rbac_fixture.pat_headers routes.rbac.worker_pat, false
    ; "an admin PAT", Masc_test_rbac_fixture.pat_headers routes.rbac.admin_pat, false
    ]
  in
  List.iter
    (fun (who, headers, is_admin_session) ->
       let status, response_headers, body =
         health_answer ~headers routes.health_router Server_health_paths.health
       in
       let json = health_json who body in
       Alcotest.(check int) (who ^ ": status") 200 status;
       Alcotest.(check string) (who ^ ": names the served workspace")
         (Unix.realpath routes.health_base_path)
         (Unix.realpath (json |> member "paths" |> member "effective_base_path" |> to_string));
       Alcotest.(check bool) (who ^ ": startup section") true
         (json |> member "startup" |> member "state_ready" |> to_bool);
       Alcotest.(check string) (who ^ ": status field") "ok"
         (json |> member "status" |> to_string);
       Alcotest.(check bool) (who ^ ": timing header") true
         (List.mem_assoc server_timing_header response_headers);
       Alcotest.(check (option string)) (who ^ ": the command line reads its version")
         (Some Build_version.current)
         (Server_upgrade_preparation.compact_health_version body);
       let full_status, (_ : (string * string) list), full_body =
         health_answer ~headers routes.health_router Server_health_paths.full
       in
       if is_admin_session
       then (
         let full = health_json who full_body in
         Alcotest.(check int) (who ^ ": full status") 200 full_status;
         Alcotest.(check string) (who ^ ": full detail") "full"
           (full |> member "health_detail" |> to_string);
         match full |> member "full_health_snapshot" with
         | `Assoc _ -> ()
         | json ->
           Alcotest.failf "%s: full_health_snapshot is %s" who (Yojson.Safe.to_string json))
       else
         Alcotest.(check int) (who ^ ": /health?full=1 requires Admin session (403)") 403 full_status)
    readers
;;

let test_health_refuses_a_credential_it_cannot_accept () =
  with_health_routes @@ fun routes ->
  let refused ~who ~expected headers =
    let status, (_ : (string * string) list), body =
      health_answer ~headers routes.health_router Server_health_paths.health
    in
    Alcotest.(check int) (who ^ ": status") expected status;
    (match health_json who body with
     | `Assoc fields ->
       List.iter
         (fun key ->
            Alcotest.(check bool) (who ^ ": no " ^ key) false (List.mem_assoc key fields))
         ("paths" :: "build" :: "startup" :: public_health_keys)
     | json -> Alcotest.failf "%s: the refusal is %s" who (Yojson.Safe.to_string json));
    Alcotest.(check bool) (who ^ ": does not name the workspace") false
      (String_util.contains_substring body routes.health_base_path)
  in
  refused ~who:"a header that is not a bearer" ~expected:401 [ "Authorization", "Basic x" ];
  refused ~who:"an unknown bearer" ~expected:401 (bearer "no-such-token");
  refused ~who:"a player session that may not read state" ~expected:403
    (Masc_test_rbac_fixture.player_session_headers routes.rbac);
  refused ~who:"a player credential that may not read state" ~expected:403
    (Masc_test_rbac_fixture.player_credential_headers routes.rbac.player_credential)
;;

let test_the_sibling_probes_say_the_same_to_everyone () =
  with_health_routes @@ fun routes ->
  List.iter
    (fun (who, headers) ->
       let live_status, (_ : (string * string) list), live_body =
         health_answer ~headers routes.health_router Server_health_paths.liveness
       in
       Alcotest.(check int) (who ^ ": liveness status") 200 live_status;
       Alcotest.(check (list string)) (who ^ ": liveness keys") [ "live" ]
         (json_keys (health_json who live_body));
       let ready_status, (_ : (string * string) list), ready_body =
         health_answer ~headers routes.health_router Server_health_paths.readiness
       in
       Alcotest.(check int) (who ^ ": readiness status") 200 ready_status;
       Alcotest.(check (list string)) (who ^ ": readiness keys") [ "phase"; "ready" ]
         (json_keys (health_json who ready_body)))
    [ "no credential", []
    ; "an admin browser session", Masc_test_rbac_fixture.admin_headers routes.rbac
    ; "an unknown bearer", bearer "no-such-token"
    ]
;;

(* HEAD runs the GET route of each of the three paths (#51921) and is
   answered with the status of GET and no content, so it carries neither the
   public probe nor the reader's body, nor the body of a refusal. *)
let test_head_on_a_health_route_carries_no_body () =
  with_health_routes @@ fun routes ->
  List.iter
    (fun path ->
       List.iter
         (fun (who, headers) ->
            let name = Printf.sprintf "%s, HEAD %s" who path in
            let get_status, (_ : (string * string) list), (_ : string) =
              health_answer ~headers routes.health_router path
            in
            let status, (_ : (string * string) list), body =
              health_answer ~meth:"HEAD" ~headers routes.health_router path
            in
            Alcotest.(check int) (name ^ ": the status of GET") get_status status;
            Alcotest.(check string) (name ^ ": no body") "" body)
         [ "no credential", []
         ; "an admin browser session", Masc_test_rbac_fixture.admin_headers routes.rbac
         ; "an unknown bearer", bearer "no-such-token"
         ])
    [ Server_health_paths.health; Server_health_paths.liveness; Server_health_paths.readiness ]
;;

let test_health_before_the_workspace_is_published_is_the_public_probe () =
  let open Yojson.Safe.Util in
  with_health_routes @@ fun routes ->
  Server_startup_state.reset ();
  Server_startup_state.mark_blocking ();
  Server_auth.For_testing.restore_server_state None;
  List.iter
    (fun (who, headers) ->
       check_public_health ~name:who
         (health_answer ~headers routes.health_router Server_health_paths.health);
       let status, (_ : (string * string) list), body =
         health_answer ~headers routes.health_router Server_health_paths.readiness
       in
       let json = health_json who body in
       Alcotest.(check int) (who ^ ": readiness status") 503 status;
       Alcotest.(check (list string)) (who ^ ": readiness keys")
         [ "phase"; "ready"; "step" ] (json_keys json);
       Alcotest.(check string) (who ^ ": the boot step is one fixed word")
         "initializing" (json |> member "step" |> to_string);
       Alcotest.(check bool) (who ^ ": not ready") false (json |> member "ready" |> to_bool))
    [ "no credential", []
    ; "an admin browser session", Masc_test_rbac_fixture.admin_headers routes.rbac
    ]
;;

let test_public_ready_follows_the_readiness_probe () =
  let open Yojson.Safe.Util in
  with_health_routes @@ fun routes ->
  let state = Server_auth.For_testing.snapshot_server_state () in
  Server_startup_state.reset ();
  Server_startup_state.mark_blocking ();
  Server_auth.For_testing.restore_server_state state;
  let readiness_probe () =
    let status, (_ : (string * string) list), body =
      health_answer routes.health_router Server_health_paths.readiness
    in
    status, health_json "readiness" body
  in
  check_public_health ~name:"published, before readiness"
    (health_answer routes.health_router Server_health_paths.health);
  let before_status, before_json = readiness_probe () in
  Alcotest.(check int) "readiness refuses before the startup flag" 503 before_status;
  Alcotest.(check bool) "readiness reports ready=false before startup flag" false
    (before_json |> member "ready" |> to_bool);
  Alcotest.(check string) "readiness reports blocking phase before startup flag" "blocking"
    (before_json |> member "phase" |> to_string);
  Server_startup_state.mark_state_ready () |> Result.get_ok;
  check_public_health ~name:"published and ready"
    (health_answer routes.health_router Server_health_paths.health);
  let after_status, after_json = readiness_probe () in
  Alcotest.(check int) "readiness admits after the startup flag" 200 after_status;
  Alcotest.(check bool) "readiness reports ready=true after startup flag" true
    (after_json |> member "ready" |> to_bool);
  Alcotest.(check string) "readiness reports ready phase after startup flag" "ready"
    (after_json |> member "phase" |> to_string)
;;

let test_only_a_reader_gets_the_rollup_and_asks_for_a_refresh () =
  with_health_routes @@ fun routes ->
  let module Refresh = Server_routes_http_runtime.For_testing in
  let refresh_requested () =
    let (_ : int), (_ : int), (_ : bool), (_ : int), (_ : bool), requested =
      Refresh.full_health_refresh_worker_stats ()
    in
    requested
  in
  let get ?headers path = health_answer ?headers routes.health_router path in
  let admin = Masc_test_rbac_fixture.admin_headers routes.rbac in
  Refresh.refresh_full_health_snapshot_now (Httpun.Request.create `GET Server_health_paths.full);
  let (_ : int), (_ : (string * string) list), reader_body =
    get ~headers:admin Server_health_paths.health
  in
  Alcotest.(check bool) "a reader's probe carries the rollup" true
    (List.mem "overall_status" (json_keys (health_json "reader" reader_body)));
  check_public_health ~name:"no credential, with a snapshot held"
    (get Server_health_paths.health);
  Refresh.reset_full_health_snapshot ();
  let unauth_full_status, (_ : (string * string) list), (_ : string) =
    get Server_health_paths.full
  in
  Alcotest.(check int) "no credential asking for full body is 401" 401 unauth_full_status;
  Alcotest.(check bool) "a request without admin access asks for no refresh" false
    (refresh_requested ());
  let status, (_ : (string * string) list), (_ : string) =
    get ~headers:admin Server_health_paths.full
  in
  Alcotest.(check int) "an admin's full body" 200 status;
  Alcotest.(check bool) "an admin asks for the refresh" true (refresh_requested ())
;;

let test_startup_state_lazy_inventory_does_not_publish_readiness () =
  Server_startup_state.reset ();
  Server_startup_state.mark_blocking ();
  (match
     Server_startup_state.prepare_lazy_tasks
       ~tasks:[ "restore_sessions" ]
   with
   | Ok () -> ()
   | Error error ->
     Alcotest.fail
       (Server_startup_state.lazy_prepare_error_to_string error));
  let current = Server_startup_state.snapshot () in
  Alcotest.(check bool) "lazy inventory remains not ready" false current.state_ready;
  Alcotest.(check string) "startup remains blocking" "blocking"
    (Server_startup_state.phase_to_string current.phase);
  Alcotest.(check (list string))
    "autoboot observes the complete lazy barrier"
    [ "restore_sessions" ]
    current.pending_lazy_tasks;
  Server_startup_state.mark_state_ready ()
  |> Result.get_ok;
  let ready = Server_startup_state.snapshot () in
  Alcotest.(check bool) "consumer ACK may publish readiness" true ready.state_ready;
  Alcotest.(check string) "pending lazy work projects lazy phase" "lazy"
    (Server_startup_state.phase_to_string ready.phase)

let test_startup_failure_disposition_requires_readiness_for_degraded_serving () =
  Alcotest.(check bool)
    "pre-ready failure is fatal"
    true
    (match
       Server_runtime_bootstrap.startup_failure_disposition ~state_ready:false
     with
     | Server_runtime_bootstrap.Fatal_pre_ready -> true
     | Server_runtime_bootstrap.Degraded_after_ready -> false);
  Alcotest.(check bool)
    "post-ready failure may degrade"
    true
    (match
       Server_runtime_bootstrap.startup_failure_disposition ~state_ready:true
     with
     | Server_runtime_bootstrap.Degraded_after_ready -> true
     | Server_runtime_bootstrap.Fatal_pre_ready -> false)

let test_stall_timeout_env () =
  with_env "MASC_STARTUP_STALL_SEC" (Some "90") (fun () ->
      Alcotest.(check (float 0.1)) "reads env" 90.0
        (Server_startup_state.stall_timeout_sec ()));
  with_env "MASC_STARTUP_STALL_SEC" (Some "10") (fun () ->
      Alcotest.(check (float 0.1)) "clamps to 30 s min" 30.0
        (Server_startup_state.stall_timeout_sec ()));
  with_env "MASC_STARTUP_STALL_SEC" (Some "999") (fun () ->
      Alcotest.(check (float 0.1)) "clamps to 600 max" 600.0
        (Server_startup_state.stall_timeout_sec ()));
  with_env "MASC_STARTUP_STALL_SEC" None (fun () ->
      Alcotest.(check (float 0.1)) "default 240" 240.0
        (Server_startup_state.stall_timeout_sec ()))

let test_startup_state_json_includes_stall_limit () =
  Server_startup_state.reset ();
  let json = Server_startup_state.to_yojson () in
  let elapsed =
    match Yojson.Safe.Util.member "elapsed_sec" json with
    | `Float v -> v
    | _ -> Alcotest.failf "elapsed_sec missing or not float"
  in
  Alcotest.(check bool) "elapsed_sec present and non-negative" true
    (elapsed >= 0.0);
  let stall_limit =
    match Yojson.Safe.Util.member "stall_timeout_sec" json with
    | `Float v -> v
    | _ -> Alcotest.failf "stall_timeout_sec missing or not float"
  in
  Alcotest.(check bool) "stall_timeout_sec is positive" true
    (stall_limit > 0.0);
  let idle =
    match Yojson.Safe.Util.member "idle_sec" json with
    | `Float v -> v
    | _ -> Alcotest.failf "idle_sec missing or not float"
  in
  Alcotest.(check bool) "idle_sec is non-negative" true (idle >= 0.0);
  Alcotest.(check string) "a boot that has reported nothing is initializing"
    "initializing" (json_string_field "step" json);
  Startup_progress.enter Startup_progress.Closing_open_turns;
  Alcotest.(check string) "the step follows what the boot reported"
    "closing_open_turns"
    (json_string_field "step" (Server_startup_state.to_yojson ()));
  Server_startup_state.reset ();
  Alcotest.(check string) "a reset boot starts over" "initializing"
    (json_string_field "step" (Server_startup_state.to_yojson ()))

(* The watchdog ends a boot that went silent, not one that is slow: a boot
   that keeps reporting is waited on, and only the silence of the stall limit
   ends it. *)
let startup_verdict_to_string = function
  | Startup_progress.Settled -> "settled"
  | Startup_progress.Wait seconds -> Printf.sprintf "wait %.0f" seconds
  | Startup_progress.Stalled seconds -> Printf.sprintf "stalled %.0f" seconds

let test_startup_watchdog_ends_a_silent_boot_not_a_slow_one () =
  let verdict ~ready ~idle_seconds =
    startup_verdict_to_string
      (Startup_progress.verdict ~stall_seconds:240.0 ~ready ~idle_seconds)
  in
  Alcotest.(check string) "a boot that just reported waits the whole limit"
    "wait 240" (verdict ~ready:false ~idle_seconds:0.0);
  Alcotest.(check string) "a boot silent for part of the limit waits the rest"
    "wait 40" (verdict ~ready:false ~idle_seconds:200.0);
  Alcotest.(check string) "a boot silent for the whole limit is stalled"
    "stalled 240" (verdict ~ready:false ~idle_seconds:240.0);
  Alcotest.(check string) "a ready server is never stalled"
    "settled" (verdict ~ready:true ~idle_seconds:1000.0);
  Startup_progress.reset ();
  Unix.sleepf 0.2;
  let silent = Startup_progress.idle_seconds () in
  Alcotest.(check bool) "silence grows with the time" true (silent >= 0.1);
  Startup_progress.beat ();
  Alcotest.(check bool) "a beat ends the silence" true
    (Startup_progress.idle_seconds () < silent);
  Unix.sleepf 0.2;
  let silent = Startup_progress.idle_seconds () in
  Startup_progress.enter Startup_progress.Starting_keeper_loops;
  Alcotest.(check bool) "entering a step ends the silence" true
    (Startup_progress.idle_seconds () < silent)

let test_startup_state_json_includes_runtime_resolution () =
  Server_startup_state.reset ();
  let path_diagnostics =
    `Assoc
      [
        ("effective_base_path", `String "/tmp/runtime-root");
        ("effective_masc_root", `String "/tmp/runtime-root/.masc");
      ]
  in
  let config_resolution =
    `Assoc
      [
        ( "config_root",
          `Assoc
            [
              ("path", `String "/tmp/runtime-root/.masc/config");
              ("exists", `Bool true);
              ("source", `String "local_masc");
            ] );
      ]
  in
  Server_startup_state.note_runtime_resolution ~path_diagnostics
    ~config_resolution;
  let json = Server_startup_state.to_yojson () in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "startup path diagnostics surfaced"
    "/tmp/runtime-root"
    (json |> member "path_diagnostics" |> member "effective_base_path"
   |> to_string);
  Alcotest.(check string) "startup config resolution surfaced"
    "/tmp/runtime-root/.masc/config"
    (json |> member "config_resolution" |> member "config_root" |> member "path"
   |> to_string)

let test_create_server_state_records_runtime_resolution () =
  with_server_state_dir "startup-create-state" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      with_env "AGENT_CORE_MODEL_CATALOG" None @@ fun () ->
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd repo @@ fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let clock, mono_clock, net, _domain_mgr, proc_mgr, fs =
        Server_runtime_bootstrap.init_runtime_context env
      in
      Eio.Switch.run @@ fun sw ->
      Server_startup_state.reset ();
      ignore
        (Server_runtime_bootstrap.create_server_state ~sw ~base_path:dir ~clock
           ~mono_clock ~net ~proc_mgr ~fs ());
      let json = Server_startup_state.to_yojson () in
      let open Yojson.Safe.Util in
      Alcotest.(check string) "create_server_state records config root"
        (Filename.concat dir ".masc/config")
        (json |> member "config_resolution" |> member "config_root" |> member "path"
       |> to_string);
      Alcotest.(check string) "create_server_state records effective masc root"
        (Unix.realpath (Filename.concat dir Common.masc_dirname))
        (json |> member "path_diagnostics" |> member "effective_masc_root"
       |> to_string))

let test_create_server_state_preserves_raw_input_base_path () =
  with_server_state_dir "startup-create-state-raw-input" (fun dir ->
      let repo = Filename.concat dir "repo" in
      let raw_input = Filename.concat dir Common.masc_dirname in
      mkdir_p repo;
      mkdir_p raw_input;
      ignore (make_config_root repo);
      with_env "AGENT_CORE_MODEL_CATALOG" None @@ fun () ->
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_env "MASC_BASE_PATH" None @@ fun () ->
      with_cwd repo @@ fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let clock, mono_clock, net, _domain_mgr, proc_mgr, fs =
        Server_runtime_bootstrap.init_runtime_context env
      in
      Eio.Switch.run @@ fun sw ->
      Server_startup_state.reset ();
      ignore
        (Server_runtime_bootstrap.create_server_state ~sw ~base_path:raw_input
           ~clock ~mono_clock ~net ~proc_mgr ~fs ());
      let json = Server_startup_state.to_yojson () in
      let open Yojson.Safe.Util in
      Alcotest.(check string) "raw input base path preserved in diagnostics"
        raw_input
        (json |> member "path_diagnostics" |> member "input_base_path"
       |> to_string);
      Alcotest.(check (option string)) "health and dashboard read the same spelling"
        (Some raw_input) (Server_startup_state.input_base_path ());
      Alcotest.(check string) "normalized env remains effective workspace root"
        dir (Sys.getenv "MASC_BASE_PATH"))

let full_health_invalidation_generation () =
  let _, _, _, generation, _, _ =
    Server_routes_http_runtime.For_testing.full_health_refresh_worker_stats ()
  in
  generation

(* #39307: boot hangs the full-health invalidation on the Skill publication
   CAS, so a Skill publication from any path clears the cached
   /health?full=1. Removing that line from create_server_state fails this. *)
let test_create_server_state_invalidates_health_on_skill_publication () =
  with_server_state_dir "startup-skill-health-invalidation" (fun dir ->
      let repo = Filename.concat dir "repo" in
      mkdir_p repo;
      ignore (make_config_root repo);
      with_env "AGENT_CORE_MODEL_CATALOG" None @@ fun () ->
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd repo @@ fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let clock, mono_clock, net, _domain_mgr, proc_mgr, fs =
        Server_runtime_bootstrap.init_runtime_context env
      in
      Eio.Switch.run @@ fun sw ->
      ignore
        (Server_runtime_bootstrap.create_server_state ~sw ~base_path:dir ~clock
           ~mono_clock ~net ~proc_mgr ~fs ());
      let before = full_health_invalidation_generation () in
      (match
         Server_skill_snapshot_runtime.refresh_from_observation ~base_path:dir
           (Runtime.config_observation
              ~path:(Filename.concat dir "runtime.toml")
              "[skills]\n[[skills.sources]]\nid = \"rejected-source\"\n\
               anchor = \"base-path\"\npath = \"../escape\"\naccess = \"read-only\"\n")
       with
       (* The text differs from what boot published, so this publishes. *)
       | Ok _ -> ()
       | Error error ->
         Alcotest.fail (Server_skill_snapshot_runtime.error_to_string error));
      Alcotest.(check bool) "the publication invalidated the cached full health"
        true
        (full_health_invalidation_generation () > before))

(* An observer can fire outside Eio (a test, a systhread). Its invalidation
   and a subsequent Eio invalidation both retain their generation. *)
let test_full_health_invalidation_outside_eio_keeps_the_wakeup () =
  let before = full_health_invalidation_generation () in
  Server_routes_http_runtime.invalidate_full_health_snapshot ();
  Alcotest.(check int) "outside Eio the cache is still invalidated" (before + 1)
    (full_health_invalidation_generation ());
  Eio_main.run @@ fun _env ->
  Server_routes_http_runtime.invalidate_full_health_snapshot ();
  Alcotest.(check int) "inside Eio the wakeup still works" (before + 2)
    (full_health_invalidation_generation ())

let test_prompt_markdown_dir_ignores_repo_seed_prompts () =
  with_temp_dir "startup-prompts" (fun dir ->
      let config_root = Filename.concat dir "config" in
      let repo_prompts = Filename.concat config_root "prompts" in
      let expected = Filename.concat dir ".masc/config/prompts" in
      Fs_compat.mkdir_p repo_prompts;
      Fs_compat.mkdir_p expected;
      write_file (Filename.concat config_root "runtime.toml") "";
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      (* Select this fixture explicitly: installer evidence may have a saved
         workspace, which correctly takes precedence over the current cwd. *)
      with_env "MASC_BASE_PATH" (Some dir) @@ fun () ->
      with_cwd dir @@ fun () ->
      Config_dir_resolver.reset ();
      let resolved =
        Fun.protect
          ~finally:(fun () -> Config_dir_resolver.reset ())
          (fun () ->
             Prompt_defaults.resolve_prompt_markdown_dir ~base_path:dir)
      in
      Alcotest.(check string) "repo seed prompts are not active config"
        (canonical_path expected) (canonical_path resolved))

(* The twin of the case above, before masc#35146: same body, same fixture,
   different name. Both asserted about whatever workspace the process was
   sitting in, so neither measured the directory it had just built. This one
   now measures what its name promises -- no repo seed at all -- and runs from
   an unrelated cwd, which is the part the old body could not distinguish. *)
let test_prompt_markdown_dir_without_repo_seed_answers_for_the_given_base () =
  with_temp_dir "startup-prompts-no-opt-in" (fun dir ->
      let expected = Filename.concat dir ".masc/config/prompts" in
      Fs_compat.mkdir_p expected;
      with_temp_dir "startup-prompts-elsewhere" (fun elsewhere ->
          with_env "MASC_CONFIG_DIR" None @@ fun () ->
          (* Select this fixture explicitly: installer evidence may have a saved
             workspace, which correctly takes precedence over the current cwd. *)
          with_env "MASC_BASE_PATH" (Some dir) @@ fun () ->
          with_cwd elsewhere @@ fun () ->
          Config_dir_resolver.reset ();
          let resolved =
            Fun.protect
              ~finally:(fun () -> Config_dir_resolver.reset ())
              (fun () ->
                 Prompt_defaults.resolve_prompt_markdown_dir ~base_path:dir)
          in
          Alcotest.(check string)
            "the given base path answers, not the cwd"
            (canonical_path expected) (canonical_path resolved)))

let test_prompt_markdown_dir_honors_masc_config_dir_override () =
  with_temp_dir "startup-prompts-override" (fun dir ->
      let workspace_prompts = Filename.concat dir "config/prompts" in
      let override_root = Filename.concat dir "override-config" in
      let override_prompts = Filename.concat override_root "prompts" in
      Fs_compat.mkdir_p workspace_prompts;
      Fs_compat.mkdir_p override_prompts;
      with_env "MASC_CONFIG_DIR" (Some override_root) @@ fun () ->
      Config_dir_resolver.reset ();
      let resolved =
        Fun.protect
          ~finally:(fun () -> Config_dir_resolver.reset ())
          (fun () ->
             Prompt_defaults.resolve_prompt_markdown_dir ~base_path:dir)
      in
      Alcotest.(check string) "resolved config root wins over workspace prompts"
        override_prompts resolved)

let test_prompt_markdown_dir_prefers_resolved_config_dir_over_cwd () =
  with_temp_dir "startup-prompts-priority" (fun dir ->
      let cwd_prompts = Filename.concat dir "config/prompts" in
      let resolved_config = Filename.concat dir ".masc/config" in
      let resolved_prompts = Filename.concat resolved_config "prompts" in
      Fs_compat.mkdir_p cwd_prompts;
      Fs_compat.mkdir_p resolved_prompts;
      with_cwd dir @@ fun () ->
      with_env "MASC_CONFIG_DIR" (Some resolved_config) @@ fun () ->
      Config_dir_resolver.reset ();
      Fun.protect
        ~finally:(fun () -> Config_dir_resolver.reset ())
        (fun () ->
          let resolved =
            Prompt_defaults.resolve_prompt_markdown_dir
              ~base_path:(Filename.concat dir "workspace")
          in
          Alcotest.(check string)
            "resolved config prompts win over cwd fallback"
            resolved_prompts resolved))

(* A config root with no prompts in it is what a first run looks like, and
   what every run looked like after an asset was added to the manifest: the
   sync that fills the directory runs inside main, so nothing has filled it
   yet when the binary's modules load.

   [default_wake_prompt] read that directory at module load and raised on
   absence, which killed the boot that would have created the file. The value
   comes from the embedded asset now, so the directory's contents cannot
   decide whether the binary starts.

   Run as a process rather than in-band because that is the only place the
   property lives: a module-load read has already happened by the time a test
   body can set an environment variable. *)
let test_main_eio_starts_with_an_unsynced_config_root () =
  with_temp_dir "unsynced-config" (fun dir ->
      let exe = Masc_test_runtime.find_main_eio_exe () in
      let config_root = Filename.concat dir "config" in
      Unix.mkdir config_root 0o700;
      let env =
        main_eio_env_overrides
          [ ("MASC_BASE_PATH", dir); ("MASC_CONFIG_DIR", config_root) ]
      in
      let out = Filename.concat dir "help.log" in
      let fd =
        Unix.openfile out [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
      in
      let pid =
        Unix.create_process_env exe [| exe; "--help" |] env Unix.stdin fd fd
      in
      Unix.close fd;
      (* [waitpid] takes EINTR here: the suite runs with signals in flight. *)
      let rec wait () =
        match Unix.waitpid [] pid with
        | _, status -> status
        | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait ()
      in
      let status = wait () in
      let body = In_channel.with_open_text out In_channel.input_all in
      Alcotest.(check bool)
        (Printf.sprintf "the binary starts against an unsynced config root: %s" body)
        true
        (match status with
         | Unix.WEXITED 0 -> true
         | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> false))
;;

let test_main_eio_serves_health_before_lazy_startup () =
  with_temp_dir "startup-health" (fun dir ->
      let exe = Masc_test_runtime.find_main_eio_exe () in
      let port = find_free_port () in
      let log_file = Filename.concat dir "server.log" in
      let log_fd =
        Unix.openfile log_file [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
      in
      let env =
        main_eio_env_overrides
          [
            ("MASC_BASE_PATH", dir);
            ("MASC_KEEPER_AUTONOMOUS_ENABLED", "0");
            ("MASC_USE_H2", "0");
            ("DUNE_SOURCEROOT", project_root ());
          ]
      in
      let pid =
        Unix.create_process_env exe
          [|
            exe;
            "--host";
            "127.0.0.1";
            "--port";
            string_of_int port;
            "--base-path";
            dir;
          |]
          env Unix.stdin log_fd log_fd
      in
      Unix.close log_fd;
      Fun.protect
        ~finally:(fun () -> stop_process pid)
        (fun () ->
          require_server_reached ~what:"main_eio /health" ~timeout_s:5.0 ~log_file
            (wait_for_health ~pid ~port)))

let test_main_eio_fresh_bootstrap_and_mcp_handshake () =
  with_temp_dir "startup-fresh-boot-e2e" (fun dir ->
      let exe = Masc_test_runtime.find_main_eio_exe () in
      let port = find_free_port () in
      let log_file = Filename.concat dir "server.log" in
      let log_fd =
        Unix.openfile log_file [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
      in
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd (project_root ()) @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
      let expected_config = Filename.concat dir ".masc/config" in
      let workspace_config = Workspace.default_config dir in
      ignore (Workspace.init workspace_config ~agent_name:(Some "startup-test"));
      let fenced_keeper =
        make_keeper_meta
          ~name:"restart-fenced-keeper"
          ~trace_id:"trace-restart-fenced-keeper"
          ()
      in
      write_keeper_meta_exn workspace_config fenced_keeper;
      let expected_backlog_version =
        match Workspace_backlog.read_backlog_r workspace_config with
        | Ok backlog -> backlog.version
        | Error detail -> Alcotest.fail detail
      in
      let operation_id =
        Keeper_shutdown_types.Operation_id.of_string
          "shutdown-00000000-0000-4000-8000-000000000001"
        |> Result.get_ok
      in
      let now = Masc_domain.now_iso () in
      let fenced_operation : Keeper_shutdown_types.t =
        { schema_version = Keeper_shutdown_types.schema_version
        ; revision = 0
        ; operation_id
        ; keeper_name = fenced_keeper.name
        ; lane_ownership = Keeper_shutdown_types.Dormant_meta
        ; trace_id = fenced_keeper.runtime.trace_id
        ; actor = "startup-test"
        ; cleanup_intent =
            { reason = Keeper_shutdown_types.Operator_stop_retain_meta
            ; remove_session = false
            }
        ; turn_disposition = Keeper_shutdown_types.No_inflight_turn
        ; expected_backlog_version
        ; owned_task_ids = []
        ; join_evidence = None
        ; phase = Keeper_shutdown_types.Prepared
        ; created_at = now
        ; updated_at = now
        }
      in
      (match Keeper_shutdown_store.persist_new ~config:workspace_config fenced_operation with
       | Ok () -> ()
       | Error error ->
         Alcotest.fail (Keeper_shutdown_store.error_to_string error));
      let env =
        main_eio_env_overrides
          [
            ("MASC_BASE_PATH", dir);
            ("MASC_KEEPER_AUTONOMOUS_ENABLED", "0");
            ("MASC_KEEPER_AUTONOMOUS_ENABLED", "false");
            ("MASC_USE_H2", "0");
            ("DUNE_SOURCEROOT", project_root ());
          ]
      in
      let pid =
        Unix.create_process_env exe
          [|
            exe;
            "--host";
            "127.0.0.1";
            "--port";
            string_of_int port;
            "--base-path";
            dir;
          |]
          env Unix.stdin log_fd log_fd
      in
      Unix.close log_fd;
      Fun.protect
        ~finally:(fun () -> stop_process pid)
        (fun () ->
          require_server_reached ~what:"main_eio fresh boot startup.phase=ready"
            ~timeout_s:10.0 ~log_file
            (fun ~timeout_s -> wait_for_startup_ready ~pid ~port ~timeout_s);
          let session_headers =
            curl_local_operator_session_headers ~output_dir:dir ~base_path:dir ~port
          in
          let health_headers, health_body =
            curl_request_capture ~output_dir:dir ~name:"health" ~method_:"GET"
              ~headers:session_headers
              ~url:(Printf.sprintf "http://127.0.0.1:%d/health" port) ()
          in
          check_health_request_timing (require_header_value health_headers "Server-Timing");
          let health_json = parse_json_response_file health_body in
          let startup =
            Yojson.Safe.Util.member "startup" health_json
          in
          let config_root_path =
            Yojson.Safe.Util.(
              health_json
              |> member "startup"
              |> member "config_resolution"
              |> member "config_root"
              |> member "path"
              |> to_string)
          in
          let effective_base_path =
            Yojson.Safe.Util.(
              health_json |> member "paths" |> member "effective_base_path"
              |> to_string)
          in
          Alcotest.(check string) "startup phase ready" "ready"
            Yojson.Safe.Util.(startup |> member "phase" |> to_string);
          Alcotest.(check bool)
            "durable shutdown admission restores after Owner inventory install"
            false
            (String_util.contains_substring
               (read_file log_file)
               "Keeper owner inventory is not installed");
          Alcotest.(check string) "effective base path matches fresh dir"
            (canonical_path dir) (canonical_path effective_base_path);
          Alcotest.(check string) "config root matches fresh dir"
            (canonical_path expected_config) (canonical_path config_root_path);
          let init_headers, init_body =
            curl_request_capture
              ~output_dir:dir ~name:"initialize" ~method_:"POST"
              ~url:(Printf.sprintf "http://127.0.0.1:%d/mcp" port)
              ~headers:("Content-Type: application/json" :: session_headers)
              ~payload:
                {|{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"fresh-boot-test","version":"1.0"}}}|}
              ()
          in
          Alcotest.(check (option int)) "initialize http 200" (Some 200)
            (http_status_from_headers init_headers);
          let init_json = parse_json_response_file init_body in
          Alcotest.(check string) "initialize protocol" "2025-11-25"
            Yojson.Safe.Util.(
              init_json |> member "result" |> member "protocolVersion" |> to_string);
          let session_id =
            require_header_value init_headers "Mcp-Session-Id"
          in
          let protocol_version =
            require_header_value init_headers "Mcp-Protocol-Version"
          in
          let notify_headers, _notify_body =
            curl_request_capture
              ~output_dir:dir ~name:"initialized" ~method_:"POST"
              ~url:(Printf.sprintf "http://127.0.0.1:%d/mcp" port)
              ~headers:
                ([ "Content-Type: application/json"
                 ; "Accept: application/json, text/event-stream"
                 ; "Mcp-Session-Id: " ^ session_id
                 ; "Mcp-Protocol-Version: " ^ protocol_version
                 ]
                 @ session_headers)
              ~payload:
                {|{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}|}
              ()
          in
          let notify_code =
            require_http_status_from_headers notify_headers
          in
          Alcotest.(check bool) "notifications/initialized accepted" true
            (List.mem notify_code [ 200; 202; 204 ]);
          let tools_headers, tools_body =
            curl_request_capture
              ~output_dir:dir ~name:"tools-list" ~method_:"POST"
              ~url:(Printf.sprintf "http://127.0.0.1:%d/mcp" port)
              ~headers:
                ([ "Content-Type: application/json"
                 ; "Accept: application/json, text/event-stream"
                 ; "Mcp-Session-Id: " ^ session_id
                 ; "Mcp-Protocol-Version: " ^ protocol_version
                 ]
                 @ session_headers)
              ~payload:
                {|{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}|}
              ()
          in
          Alcotest.(check (option int)) "tools/list http 200" (Some 200)
            (http_status_from_headers tools_headers);
          let tools_json = parse_json_response_file tools_body in
          let tool_names =
            Yojson.Safe.Util.(
              tools_json |> member "result" |> member "tools" |> to_list
              |> List.filter_map (fun tool ->
                     match member "name" tool with
                     | `String name -> Some name
                     | _ -> None))
          in
          Alcotest.(check bool) "tools/list nonempty" true (tool_names <> []);
          Alcotest.(check bool) "canonical tool present" true
            (List.mem "masc_status" tool_names)))

let test_main_eio_preserves_cli_agent_mcp_token_file () =
  with_temp_dir "startup-codex-token-preserve" (fun dir ->
      let exe = Masc_test_runtime.find_main_eio_exe () in
      let port = find_free_port () in
      let log_file = Filename.concat dir "server.log" in
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd (project_root ()) @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
      let auth_dir = Filename.concat dir ".masc/auth" in
      let token_path = Filename.concat auth_dir "codex-mcp-client.token" in
      Fs_compat.mkdir_p auth_dir;
      let seed_raw_token = "stale-codex-raw-token" in
      let seeded_hash =
        match
          Auth.save_raw_token_credential dir
            ~agent_name:"codex-mcp-client" ~role:Masc_domain.Worker
            ~raw_token:seed_raw_token
        with
        | Ok cred -> cred.token
        | Error err ->
            Alcotest.failf "failed to seed stale codex credential: %s"
              (Masc_domain.masc_error_to_string err)
      in
      Auth.save_private_text_file token_path seeded_hash;
      let auth_config = Auth.load_auth_config dir in
      Auth.save_auth_config dir { auth_config with enabled = false };
      let startup_admin =
        match Auth_login.mint ~base_path:dir ~host:"127.0.0.1" ~port
            ~agent_name:"startup-admin-client" ~role:Masc_domain.Admin
            ~token_env_var:"MASC_TOKEN" ~token_lifetime:Auth_login.Long_lived () with
        | Ok report -> report
        | Error error -> Alcotest.failf "startup Admin fixture failed: %s"
            (Masc_domain.masc_error_to_string error) in
      Alcotest.(check (option string)) "Admin login owns the startup identity"
        (Some startup_admin.agent_name) (Auth.read_initial_admin dir);
      let admin_paths =
        [ Auth.credential_file dir startup_admin.agent_name; startup_admin.raw_token_file ] in
      let admin_before = List.map (fun path -> Unix.lstat path, read_file path) admin_paths in
      let env =
        main_eio_env_overrides
          [
            ("MASC_ADMIN_TOKEN", "");
            ("MASC_BASE_PATH", dir);
            ("MASC_KEEPER_AUTONOMOUS_ENABLED", "0");
            ("MASC_KEEPER_AUTONOMOUS_ENABLED", "false");
            ("MASC_USE_H2", "0");
            ("DUNE_SOURCEROOT", project_root ());
          ]
      in
      let log_fd =
        Unix.openfile log_file [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644 in
      Fun.protect ~finally:(fun () -> Unix.close log_fd) @@ fun () ->
      let pid =
        Unix.create_process_env exe
            [|
              exe;
              "--host";
              "127.0.0.1";
              "--port";
              string_of_int port;
              "--base-path";
              dir;
            |]
            env Unix.stdin log_fd log_fd
      in
      Fun.protect
        ~finally:(fun () -> stop_process pid)
        (fun () ->
          require_server_reached ~what:"main_eio codex token preserve startup.phase=ready"
            ~timeout_s:10.0 ~log_file
            (fun ~timeout_s -> wait_for_startup_ready ~pid ~port ~timeout_s);
          let preserved_raw = String.trim (read_file token_path) in
          let preserved_mode = (Unix.stat token_path).Unix.st_perm land 0o777 in
          Alcotest.(check string) "startup preserves unmanaged client token file"
            seeded_hash preserved_raw;
          Alcotest.(check int) "token file is private" 0o600 preserved_mode;
          let credential =
            match Auth.load_credential dir "codex-mcp-client" with
            | Some cred -> cred
            | None -> Alcotest.fail "missing codex-mcp-client credential after startup"
          in
          Alcotest.(check bool) "existing role preserved" true
            (credential.role = Masc_domain.Worker);
          Alcotest.(check string) "seeded raw token hashes to stored credential"
            credential.token (Auth.sha256_hash seed_raw_token);
          List.iter2 (fun path (before, bytes) ->
            let after = Unix.lstat path in
            Alcotest.(check bool) "fresh-process startup preserves Admin pair bytes" true
              (String.equal bytes (read_file path));
            Alcotest.(check bool) "fresh-process startup preserves Admin pair inodes" true
              (before.Unix.st_ino <> 0 && before.Unix.st_dev = after.Unix.st_dev
               && before.Unix.st_ino = after.Unix.st_ino)) admin_paths admin_before;
          (match Auth.verify_token dir ~agent_name:startup_admin.agent_name
              ~token:startup_admin.bearer_token with
           | Ok _ -> ()
           | Error error -> Alcotest.failf "persisted Admin client bearer stopped verifying: %s"
               (Masc_domain.masc_error_to_string error));
          match
            Auth.verify_token dir ~agent_name:"codex-mcp-client"
              ~token:seed_raw_token
          with
           | Ok _ -> ()
           | Error err ->
             Alcotest.failf "seeded raw token should verify: %s"
               (Masc_domain.masc_error_to_string err)))

let test_sync_bootable_keeper_credentials_mints_keeper_token () =
  with_server_state_dir "startup-keeper-credential-sync" (fun dir ->
      with_env "AGENT_CORE_MODEL_CATALOG" None @@ fun () ->
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd (project_root ()) @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
      write_basepath_keeper_toml dir "omicron-improver";
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let clock, mono_clock, net, _domain_mgr, proc_mgr, fs =
        Server_runtime_bootstrap.init_runtime_context env
      in
      Eio.Switch.run @@ fun sw ->
      let state =
        Server_runtime_bootstrap.create_server_state ~sw ~base_path:dir ~clock
          ~mono_clock ~net ~proc_mgr ~fs ()
      in
      Server_runtime_bootstrap.bootstrap_server_state_blocking state;
      Server_runtime_bootstrap.sync_bootable_keeper_credentials state;
      let internal_raw_token =
        match Sys.getenv_opt "MASC_INTERNAL_MCP_TOKEN" with
        | Some raw when String.trim raw <> "" -> String.trim raw
        | _ -> Alcotest.fail "missing internal keeper token after startup sync"
      in
      let raw_token_path =
        Filename.concat (Auth.auth_dir dir) "omicron-improver.token"
      in
      let raw_token = String.trim (read_file raw_token_path) in
      let credential =
        match Auth.load_credential dir "omicron-improver" with
        | Some cred -> cred
        | None ->
            Alcotest.fail
              "missing omicron-improver credential after startup sync"
      in
      Alcotest.(check bool) "internal keeper token hash persisted" true
        (Sys.file_exists (Auth.internal_keeper_token_hash_file dir));
      Alcotest.(check string) "raw token hashes to keeper credential"
        credential.token (Auth.sha256_hash raw_token);
      Alcotest.(check bool) "keeper bearer separated from internal token" false
        (String.equal raw_token internal_raw_token);
      match
        Auth.verify_token dir ~agent_name:"omicron-improver"
          ~token:raw_token
      with
      | Ok resolved_cred ->
          Alcotest.(check string) "keeper credential resolves exact agent"
            "omicron-improver" resolved_cred.agent_name
      | Error err ->
          Alcotest.failf "bootable keeper token should verify exactly: %s"
            (Masc_domain.masc_error_to_string err))

let test_sync_admin_token_env_repairs_raw_token_file () =
  with_temp_dir "startup-admin-token-sync" (fun dir ->
      let stale_token = "stale-admin-token" in
      let current_token = "current-admin-token" in
      (match
         Auth.save_raw_token_credential dir ~agent_name:"admin"
           ~role:Masc_domain.Admin ~raw_token:stale_token
       with
       | Ok _ -> ()
       | Error error ->
           Alcotest.failf "failed to seed stale admin credential: %s"
             (Masc_domain.masc_error_to_string error));
      let token_file = Filename.concat (Auth.auth_dir dir) "admin.token" in
      Auth.save_private_text_file token_file stale_token;
      with_env "MASC_ADMIN_TOKEN" (Some current_token) @@ fun () ->
      let state = Mcp_server.For_testing.create_state ~base_path:dir in
      (match Server_runtime_startup_credentials.sync_admin_token_env state with
       | Ok () -> ()
       | Error error ->
         Alcotest.failf "startup Admin env publication failed: %s"
           (Masc_domain.masc_error_to_string error));
      Alcotest.(check (option string)) "raw token file follows startup env"
        (Some current_token) (Auth.load_raw_token dir ~agent_name:"admin");
      Alcotest.(check int) "startup raw token file is private" 0o600
        ((Unix.stat token_file).Unix.st_perm land 0o777);
      match Auth.verify_token dir ~agent_name:"admin" ~token:current_token with
      | Ok credential ->
          Alcotest.(check bool) "startup token keeps admin role" true
            (credential.role = Masc_domain.Admin)
      | Error error ->
          Alcotest.failf "startup admin bearer should verify: %s"
            (Masc_domain.masc_error_to_string error))

let startup_admin_fixture dir ~lifetime =
  let agent_name = "startup-admin-client" in
  let auth_config = Auth.load_auth_config dir in
  Auth.save_auth_config dir { auth_config with enabled = false };
  match Auth_login.mint ~base_path:dir ~host:"127.0.0.1" ~port:8935
      ~agent_name ~role:Masc_domain.Admin ~token_env_var:"MASC_TOKEN"
      ~token_lifetime:lifetime () with
  | Error error ->
    Alcotest.failf "startup Admin fixture mint failed: %s"
      (Masc_domain.masc_error_to_string error)
  | Ok report ->
    Alcotest.(check bool) "fixture uses Admin auth bootstrap" true
      (report.auth_change = Auth_login.Auth_enabled);
    Alcotest.(check (option string)) "fixture login owns the startup identity"
      (Some agent_name) (Auth.read_initial_admin dir);
    report

let startup_admin_path_snapshot paths =
  List.map (fun path ->
    match Unix.lstat path with
    | stat ->
      Alcotest.(check bool) "fixture path has a material inode" true (stat.Unix.st_ino <> 0);
      let content = match stat.Unix.st_kind with
        | Unix.S_REG -> Some (read_file path)
        | Unix.S_LNK -> Some (Unix.readlink path)
        | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> None in
      Some (stat.Unix.st_kind, stat.Unix.st_dev, stat.Unix.st_ino, stat.Unix.st_perm, content)
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None) paths

let test_sync_admin_token_env_reuses_current_pair () =
  List.iter (fun lifetime ->
    with_temp_dir "startup-admin-reuse" (fun dir ->
      with_config_input "MASC_ADMIN_TOKEN" None @@ fun () ->
      let report = startup_admin_fixture dir ~lifetime in
      let credential = match Auth.load_credential dir report.agent_name with
        | Some credential -> credential
        | None -> Alcotest.fail "fixture credential missing" in
      let id = Masc_domain.Credential_id.generate () in
      let credential = { credential with id = Some id } in
      Auth.save_credential dir credential;
      let paths =
        [ Auth.credential_file dir report.agent_name
        ; Auth.credential_file dir (Masc_domain.Credential_id.to_string id)
        ; report.raw_token_file
        ; Filename.concat (Auth.auth_dir dir) "initial_admin" ] in
      let state = Mcp_server.For_testing.create_state ~base_path:dir in
      let before = startup_admin_path_snapshot paths in
      (match Server_runtime_startup_credentials.sync_admin_token_env state with
       | Ok () -> ()
       | Error error ->
         Alcotest.failf "stored Admin pair refused: %s"
           (Masc_domain.masc_error_to_string error));
      Alcotest.(check bool) "reuse preserves bytes, permissions and inodes" true
        (before = startup_admin_path_snapshot paths);
      match Auth.verify_token dir ~agent_name:report.agent_name ~token:report.bearer_token with
      | Ok current ->
        Alcotest.(check bool) "reuse preserves complete credential identity and expiry" true
          (current = credential)
      | Error error ->
        Alcotest.failf "persisted client bearer stopped verifying: %s"
          (Masc_domain.masc_error_to_string error)))
    [ Auth_login.Long_lived; Auth_login.Expires_in_hours 720 ]

let test_sync_admin_token_env_mints_absent_pair () =
  with_temp_dir "startup-admin-absent" (fun dir ->
    with_config_input "MASC_ADMIN_TOKEN" None @@ fun () ->
    let state = Mcp_server.For_testing.create_state ~base_path:dir in
    (match Server_runtime_startup_credentials.sync_admin_token_env state with
     | Ok () -> ()
     | Error error ->
       Alcotest.failf "absent Admin pair could not be prepared: %s"
         (Masc_domain.masc_error_to_string error));
    let raw = match Auth.load_raw_token dir ~agent_name:"admin" with
      | Some raw -> raw
      | None -> Alcotest.fail "minted Admin bearer was not persisted" in
    Alcotest.(check int) "minted bearer is private" 0o600
      ((Unix.stat (Auth.raw_token_file dir "admin")).Unix.st_perm land 0o777);
    (match Auth.verify_token dir ~agent_name:"admin" ~token:raw with
     | Ok credential ->
       Alcotest.(check bool) "minted credential is Admin" true (credential.role = Masc_domain.Admin)
     | Error error ->
       Alcotest.failf "minted Admin bearer did not verify: %s"
         (Masc_domain.masc_error_to_string error));
    let paths = [ Auth.credential_file dir "admin"; Auth.raw_token_file dir "admin" ] in
    let before = startup_admin_path_snapshot paths in
    with_config_input "MASC_ADMIN_TOKEN" None (fun () ->
      match Server_runtime_startup_credentials.sync_admin_token_env state with
      | Ok () -> ()
      | Error _ -> Alcotest.fail "second startup Admin preparation failed");
    Alcotest.(check bool) "second preparation preserves the published pair" true
      (before = startup_admin_path_snapshot paths))

let test_sync_admin_token_env_refuses_invalid_authority () =
  let validation = function
    | Masc_domain.System (Masc_domain.System_error.ValidationError _) -> true
    | _ -> false in
  let io = function
    | Masc_domain.System (Masc_domain.System_error.IoError _) -> true
    | _ -> false in
  let invalid_token = function
    | Masc_domain.Auth (Masc_domain.Auth_error.InvalidToken _) -> true
    | _ -> false in
  let expired = function
    | Masc_domain.Auth (Masc_domain.Auth_error.TokenExpired _) -> true
    | _ -> false in
  let forbidden = function
    | Masc_domain.Auth (Masc_domain.Auth_error.Forbidden _) -> true
    | _ -> false in
  let update_credential dir (report : Auth_login.t) change =
    match Auth.load_credential dir report.agent_name with
    | Some credential -> Auth.save_credential dir (change credential)
    | None -> Alcotest.fail "fixture credential missing" in
  let cases =
    [ "missing raw", None, (fun _dir report _owner -> Sys.remove report.Auth_login.raw_token_file), validation
    ; "missing credential", None,
      (fun dir report _owner -> Sys.remove (Auth.credential_file dir report.Auth_login.agent_name)), validation
    ; "blank raw", None, (fun _dir report _owner -> write_file report.Auth_login.raw_token_file " \n"), validation
    ; "corrupt credential", None,
      (fun dir report _owner -> write_file (Auth.credential_file dir report.Auth_login.agent_name) "{"), validation
    ; "mismatched raw", None,
      (fun _dir report _owner -> write_file report.Auth_login.raw_token_file "replacement-admin-bearer"), invalid_token
    ; "expired credential", None,
      (fun dir report _owner -> update_credential dir report
        (fun credential -> { credential with expires_at = Some "2000-01-01T00:00:00Z" })), expired
    ; "non-Admin credential", None,
      (fun dir report _owner -> update_credential dir report
        (fun credential -> { credential with role = Masc_domain.Worker })), forbidden
    ; "raw read failure", None,
      (fun _dir report _owner -> Sys.remove report.Auth_login.raw_token_file;
        Unix.symlink report.raw_token_file report.raw_token_file), io
    ; "blank owner", None, (fun _dir _report owner -> write_file owner " \n"), validation
    ; "owner read failure", None,
      (fun _dir _report owner -> Sys.remove owner; Unix.symlink owner owner), io
    ; "supplied bearer cannot read current raw", Some "supplied-startup-admin-bearer",
      (fun _dir report _owner -> Sys.remove report.Auth_login.raw_token_file;
        Unix.mkdir report.raw_token_file 0o700), validation
    ] in
  List.iter (fun (label, supplied, change, expected_error) ->
    with_temp_dir "startup-admin-refusal" (fun dir ->
      with_config_input "MASC_ADMIN_TOKEN" supplied @@ fun () ->
      let report = startup_admin_fixture dir ~lifetime:Auth_login.Long_lived in
      let owner = Filename.concat (Auth.auth_dir dir) "initial_admin" in
      let paths = [ Auth.credential_file dir report.agent_name; report.raw_token_file; owner ] in
      Fun.protect ~finally:(fun () ->
        (* The fixture owns these loop links; unlink without following them so
           the enclosing temp-directory cleanup can always finish. *)
        List.iter (fun path ->
          match Unix.lstat path with
          | stat when stat.Unix.st_kind = Unix.S_LNK -> Unix.unlink path
          | _ -> ()
          | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()) paths)
        (fun () ->
          change dir report owner;
          let state = Mcp_server.For_testing.create_state ~base_path:dir in
          let before = startup_admin_path_snapshot paths in
          (match Server_runtime_startup_credentials.sync_admin_token_env state with
           | Error error -> Alcotest.(check bool) (label ^ " preserves typed refusal") true
               (expected_error error)
           | Ok () -> Alcotest.fail (label ^ " was accepted"));
          Alcotest.(check bool) (label ^ " preserves occupied state") true
            (before = startup_admin_path_snapshot paths)))) cases

let test_sync_bootable_keeper_credentials_rotates_shared_keeper_tokens () =
  with_server_state_dir "startup-keeper-credential-rotate" (fun dir ->
      with_env "AGENT_CORE_MODEL_CATALOG" None @@ fun () ->
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd (project_root ()) @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
      write_basepath_keeper_toml dir "delta";
      write_basepath_keeper_toml dir "omega";
      let shared_raw_token = "shared-keeper-bootstrap-token" in
      let seed agent_name =
        match
          Auth.save_raw_token_credential dir ~agent_name
            ~role:Masc_domain.Worker ~raw_token:shared_raw_token
        with
        | Ok _ ->
            Auth.save_private_text_file
              (Filename.concat (Auth.auth_dir dir) (agent_name ^ ".token"))
              shared_raw_token
        | Error err ->
            Alcotest.failf "failed to seed shared credential for %s: %s"
              agent_name (Masc_domain.masc_error_to_string err)
      in
      seed "delta";
      seed "omega";
      Alcotest.(check int) "seeded one duplicate group"
        1 (List.length (Auth.audit_token_uniqueness dir));
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let clock, mono_clock, net, _domain_mgr, proc_mgr, fs =
        Server_runtime_bootstrap.init_runtime_context env
      in
      Eio.Switch.run @@ fun sw ->
      let state =
        Server_runtime_bootstrap.create_server_state ~sw ~base_path:dir ~clock
          ~mono_clock ~net ~proc_mgr ~fs ()
      in
      Server_runtime_bootstrap.bootstrap_server_state_blocking state;
      Server_runtime_bootstrap.sync_bootable_keeper_credentials state;
      let delta =
        match Auth.load_credential dir "delta" with
        | Some cred -> cred
        | None -> Alcotest.fail "missing delta credential"
      in
      let executor =
        match Auth.load_credential dir "omega" with
        | Some cred -> cred
        | None -> Alcotest.fail "missing omega credential"
      in
      Alcotest.(check bool) "boot repair made keeper tokens unique" false
        (String.equal delta.token executor.token);
      Alcotest.(check int) "audit clean after boot repair"
        0 (List.length (Auth.audit_token_uniqueness dir));
      [ "delta"; "omega" ]
      |> List.iter (fun agent_name ->
             let raw_token_path =
               Filename.concat (Auth.auth_dir dir) (agent_name ^ ".token")
             in
             let raw_token = String.trim (read_file raw_token_path) in
             match Auth.verify_token dir ~agent_name ~token:raw_token with
             | Ok cred ->
                 Alcotest.(check string)
                   (agent_name ^ " rotated raw token verifies")
                   agent_name cred.agent_name
             | Error err ->
                 Alcotest.failf
                   "%s rotated raw token should verify after boot repair: %s"
                   agent_name (Masc_domain.masc_error_to_string err)))

let test_main_eio_rejects_same_base_path_on_second_server () =
  with_temp_dir "startup-base-path-owner-lock" (fun dir ->
      let canonical_base_path = Unix.realpath dir in
      let exe = Masc_test_runtime.find_main_eio_exe () in
      let primary_port = find_free_port () in
      let secondary_port = find_free_port_from (primary_port + 1) in
      let primary_log = Filename.concat dir "primary.log" in
      let secondary_log = Filename.concat dir "secondary.log" in
      let open_log path =
        Unix.openfile path [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
      in
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd (project_root ()) @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
      let env =
        main_eio_env_overrides
          [
            ("MASC_BASE_PATH", dir);
            ("MASC_KEEPER_AUTONOMOUS_ENABLED", "0");
            ("MASC_KEEPER_AUTONOMOUS_ENABLED", "false");
            ("MASC_USE_H2", "0");
            ("DUNE_SOURCEROOT", project_root ());
          ]
      in
      let primary_fd = open_log primary_log in
      let primary_pid =
        Unix.create_process_env exe
          [|
            exe;
            "--host";
            "127.0.0.1";
            "--port";
            string_of_int primary_port;
            "--base-path";
            dir;
          |]
          env Unix.stdin primary_fd primary_fd
      in
      Unix.close primary_fd;
      let secondary_pid = ref None in
      Fun.protect
        ~finally:(fun () ->
          (match !secondary_pid with
           | Some pid -> stop_process pid
           | None -> ());
          stop_process primary_pid)
        (fun () ->
          require_server_reached ~what:"primary main_eio /health" ~timeout_s:5.0
            ~log_file:primary_log
            (wait_for_health ~pid:primary_pid ~port:primary_port);
          let run_dir =
            match
              Server_startup_takeover.lease_run_dir
                (Host_config.from_env ()).base_path_lease_root
                ~base_path:canonical_base_path
            with
            | Ok run_dir -> Unix.realpath run_dir
            | Error rejection ->
              Alcotest.failf
                "the primary's lease root cannot be named: %s"
                (Server_startup_takeover.base_path_lock_rejection_to_string rejection)
          in
          let lease_path =
            Server_startup_takeover.For_testing.lease_path ~run_dir ~canonical_base_path
          in
          let secondary_fd = open_log secondary_log in
          let pid =
            Unix.create_process_env exe
              [|
                exe;
                "--host";
                "127.0.0.1";
                "--port";
                string_of_int secondary_port;
                "--base-path";
                dir;
              |]
              env Unix.stdin secondary_fd secondary_fd
          in
          secondary_pid := Some pid;
          Unix.close secondary_fd;
          let deadline = Unix.gettimeofday () +. 5.0 in
          let rec wait_for_secondary () =
            match Unix.waitpid [Unix.WNOHANG] pid with
            | 0, _ ->
                if Unix.gettimeofday () >= deadline then
                  Alcotest.failf
                    "secondary main_eio stayed alive despite shared base path\nlog:\n%s"
                    (read_file secondary_log);
                Unix.sleepf 0.1;
                wait_for_secondary ()
            | _, status -> secondary_pid := None; status
            | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait_for_secondary ()
          in
          Alcotest.(check bool) "secondary refuses startup with a nonzero exit" true
            (match wait_for_secondary () with
             | Unix.WEXITED code -> code <> 0
             | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> false);
          let secondary_text = read_file secondary_log in
          if not (String_util.contains_substring secondary_text
              (Printf.sprintf "Base path %s is locked." canonical_base_path)) then
            Alcotest.failf
              "secondary exit did not report the base-path owner\nsecondary log:\n%s\nprimary log:\n%s"
              secondary_text (read_file primary_log);
          Alcotest.(check bool) "secondary reports the canonical ownership lease" true
            (String_util.contains_substring secondary_text
              (Printf.sprintf "Lock file: %s." (Filename.quote lease_path)));
          Alcotest.(check bool) "secondary log preserves recorded-owner uncertainty" true
            (String_util.contains_substring secondary_text
              "its namespace and current holder are unverified");
          Alcotest.(check bool) "secondary log mentions recorded primary pid" true
            (String_util.contains_substring secondary_text
              (Printf.sprintf "The lease records PID %d;" primary_pid));
          require_server_reached ~what:"primary main_eio stays healthy" ~timeout_s:1.0
            ~log_file:primary_log
            (wait_for_health ~pid:primary_pid ~port:primary_port);
          (* A command line asks the kernel, not the server, which process
             serves the workspace (#51075). The primary served /health, so it
             passed the announcement of its boot. *)
          let holder = function
            | Ok holder -> holder
            | Error rejection ->
              Alcotest.failf
                "the announcement cannot be read: %s"
                (Server_startup_takeover.base_path_lock_rejection_to_string rejection)
          in
          Alcotest.(check (option int)) "the kernel names the primary for its port"
            (Some primary_pid)
            (holder
               (Server_startup_takeover.account_server_port_holder
                  ~run_dir ~base_path:canonical_base_path ~port:primary_port))))

(* A byte another process locked first is not announced over (#51075): the
   boot of the server of a single user stops before it serves, says which
   process holds the byte, and records no port. Both listener branches
   announce, so each is booted. A boot that stops for another reason fails
   here rather than skipping. *)
let main_eio_stops_when_its_port_cannot_be_announced ~serving_domain () =
  with_temp_dir "startup-port-not-announced" (fun dir ->
      let canonical_base_path = Unix.realpath dir in
      let exe = Masc_test_runtime.find_main_eio_exe () in
      let port = find_free_port () in
      let log_file = Filename.concat dir "server.log" in
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd (project_root ()) @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
      let run_dir =
        match
          Server_startup_takeover.lease_run_dir
            (Host_config.from_env ()).base_path_lease_root
            ~base_path:canonical_base_path
        with
        | Ok run_dir -> Unix.realpath run_dir
        | Error rejection ->
          Alcotest.failf "the lease root cannot be named: %s"
            (Server_startup_takeover.base_path_lock_rejection_to_string rejection)
      in
      (* Taking and giving up the lease makes the private lease directory, as
         a boot does. *)
      (match Server_startup_takeover.acquire_base_path_lock ~run_dir canonical_base_path with
       | Server_startup_takeover.Base_path_acquired lease ->
         Server_startup_takeover.release_base_path_lease lease
       | Server_startup_takeover.Base_path_already_owned _
       | Server_startup_takeover.Base_path_rejected _ ->
         Alcotest.fail "the lease directory was not made");
      let announcement =
        Server_startup_takeover.For_testing.lease_path ~run_dir ~canonical_base_path
        ^ ".account-server"
      in
      (* This process takes the byte of the port, as any process of the user
         can. *)
      let locker = Unix.openfile announcement [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_CLOEXEC ] 0o600 in
      Fun.protect
        ~finally:(fun () -> Unix.close locker)
        (fun () ->
          ignore (Unix.lseek locker port Unix.SEEK_SET : int);
          Unix.lockf locker Unix.F_TLOCK 1;
          let env =
            main_eio_env_overrides
              [
                ("MASC_BASE_PATH", dir);
                ("MASC_KEEPER_AUTONOMOUS_ENABLED", "false");
                ("MASC_USE_H2", "0");
                ("MASC_SERVING_DOMAIN_ENABLED", if serving_domain then "true" else "false");
                ("DUNE_SOURCEROOT", project_root ());
              ]
          in
          let log_fd =
            Unix.openfile log_file [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
          in
          let pid =
            Unix.create_process_env exe
              [| exe; "--host"; "127.0.0.1"; "--port"; string_of_int port; "--base-path"; dir |]
              env Unix.stdin log_fd log_fd
          in
          Unix.close log_fd;
          let deadline = Unix.gettimeofday () +. 60.0 in
          let rec wait_for_exit () =
            match Unix.waitpid [ Unix.WNOHANG ] pid with
            | 0, _ ->
              if Unix.gettimeofday () >= deadline
              then (
                stop_process pid;
                Alcotest.failf "the server went on booting with its port held\nlog:\n%s"
                  (read_file log_file));
              Unix.sleepf 0.1;
              wait_for_exit ()
            | _, status -> status
            | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait_for_exit ()
          in
          let status = wait_for_exit () in
          let log = read_file log_file in
          Alcotest.(check bool) "the boot stops with a nonzero exit" true
            (match status with
             | Unix.WEXITED code -> code <> 0
             | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> false);
          if not
               (String_util.contains_substring log
                  (Printf.sprintf
                     "port announcement refused: the byte of port %d is locked by pid %d"
                     port (Unix.getpid ())))
          then Alcotest.failf "the boot did not stop on the held byte\nlog:\n%s" log;
          Alcotest.(check bool) "no port is recorded" true
            (match Workspace_connection.read ~base_path:dir with
             | Ok None -> true
             | Ok (Some (_ : Workspace_connection.port)) | Error (_ : Workspace_connection.error) ->
               false)))

let test_port_announcement_refusal_reaches_stderr_when_console_mirror_stalled () =
  with_temp_dir "port-refusal-stalled-mirror" (fun dir ->
      let stderr_file = Filename.concat dir "stderr.log" in
      let rejection =
        Server_startup_takeover.Announcement_port_locked
          {
            path = Filename.concat dir "lease.single-user-server";
            port = 18935;
            holder = Some 42424;
          }
      in
      let queued_after =
        Fun.protect
          ~finally:Console_sink.For_testing.reset
          (fun () ->
            Console_sink.For_testing.reset ();
            Console_sink.For_testing.set_writer
              (Some (fun _ -> Alcotest.fail "stalled mirror writer must not drain"));
            Console_sink.For_testing.set_enqueue_active true;
            flush stderr;
            let saved_stderr = Unix.dup Unix.stderr in
            let out_fd =
              Unix.openfile stderr_file [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
            in
            Fun.protect
              ~finally:(fun () ->
                flush stderr;
                Unix.dup2 saved_stderr Unix.stderr;
                Unix.close saved_stderr;
                Unix.close out_fd)
              (fun () ->
                Unix.dup2 out_fd Unix.stderr;
                Server_runtime_bootstrap.report_port_announcement_refusal rejection;
                Console_sink.For_testing.queued_count ()))
      in
      Alcotest.(check bool) "authoritative log line enqueued in stalled mirror" true
        (queued_after >= 1);
      let captured = read_file stderr_file in
      let expected =
        "[FATAL] the HTTP port of this server is not announced to the host: port \
         announcement refused: the byte of port 18935 is locked by pid 42424"
      in
      if not (String_util.contains_substring captured expected)
      then
        Alcotest.failf
          "expected refusal line on stderr even while console mirror is stalled\n\
           expected substring: %s\n\
           captured:\n\
           %s"
          expected captured)

let require_startup_ready ~pid ~port ~log_file =
  require_server_reached ~what:"main_eio startup.phase=ready" ~timeout_s:10.0 ~log_file
    (fun ~timeout_s -> wait_for_startup_ready ~pid ~port ~timeout_s)

let read_startup_health ~output_dir ~port ~session_headers =
  let headers, body =
    curl_request_capture ~headers:session_headers ~output_dir
      ~name:"catalog-health" ~method_:"GET"
      ~url:(Printf.sprintf "http://127.0.0.1:%d/health" port) ()
  in
  Alcotest.(check int) "health responds" 200
    (require_http_status_from_headers headers);
  let json = parse_json_response_file body in
  let startup = Yojson.Safe.Util.member "startup" json in
  Alcotest.(check string) "owner phase ready" "ready"
    Yojson.Safe.Util.(startup |> member "phase" |> to_string);
  Alcotest.(check bool) "owner state ready" true
    Yojson.Safe.Util.(startup |> member "state_ready" |> to_bool);
  json, Yojson.Safe.Util.member "model_runtime" startup

let read_dashboard_runtime_defaults ~output_dir ~port ~session_headers =
  let headers, body =
    curl_request_capture ~headers:session_headers ~output_dir
      ~name:"catalog-dashboard" ~method_:"GET"
      ~url:(Printf.sprintf
        "http://127.0.0.1:%d/api/v1/dashboard/runtime-defaults" port) ()
  in
  Alcotest.(check int) "dashboard runtime settings respond" 200
    (require_http_status_from_headers headers);
  parse_json_response_file body

let check_model_setup_required model_runtime ~diagnostic =
  let open Yojson.Safe.Util in
  Alcotest.(check string) "model setup remains required" "setup_required"
    (model_runtime |> member "status" |> to_string);
  Alcotest.(check string) "model setup reports invalid configuration" "config_invalid"
    (model_runtime |> member "reason" |> to_string);
  Alcotest.(check bool) "model setup preserves catalog diagnostic" true
    (String_util.contains_substring
       (model_runtime |> member "message" |> to_string) diagnostic)

let check_no_dashboard_runtime_fallback dashboard =
  let open Yojson.Safe.Util in
  Alcotest.(check bool) "dashboard invents no default runtime" true
    (dashboard |> member "default_runtime_id" = `Null);
  Alcotest.(check int) "dashboard publishes no rejected runtimes" 0
    (dashboard |> member "runtimes" |> to_list |> List.length)

let test_main_eio_uncatalogued_runtime_serves_setup_without_fallback () =
  with_temp_dir "startup-uncatalogued-runtime" (fun dir ->
      let exe = Masc_test_runtime.find_main_eio_exe () in
      let port = find_free_port () in
      let log_file = Filename.concat dir "server.log" in
      let log_fd =
        Unix.openfile log_file [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
      in
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd (project_root ()) @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
      write_uncatalogued_only_runtime dir;
      let env =
        main_eio_env_overrides
          [
            ("MASC_BASE_PATH", dir);
            ("AGENT_CORE_MODEL_CATALOG", "");
            ("MASC_KEEPER_AUTONOMOUS_ENABLED", "false");
            ("MASC_USE_H2", "0");
            ("DUNE_SOURCEROOT", project_root ());
          ]
      in
      let pid =
        Unix.create_process_env exe
          [| exe; "--host"; "127.0.0.1"; "--port"; string_of_int port;
             "--base-path"; dir |]
          env Unix.stdin log_fd log_fd
      in
      Unix.close log_fd;
      Fun.protect
        ~finally:(fun () -> stop_process pid)
        (fun () ->
          require_startup_ready ~pid ~port ~log_file;
          let session_headers =
            curl_local_operator_session_headers ~output_dir:dir ~base_path:dir ~port
          in
          let _, model_runtime = read_startup_health ~output_dir:dir ~port ~session_headers in
          check_model_setup_required model_runtime
            ~diagnostic:"all configured runtime models are absent";
          let dashboard = read_dashboard_runtime_defaults ~output_dir:dir ~port ~session_headers in
          check_no_dashboard_runtime_fallback dashboard))

let test_main_eio_partial_catalog_excludes_uncatalogued_optional_runtime () =
  with_temp_dir "startup-partial-runtime" (fun dir ->
      let exe = Masc_test_runtime.find_main_eio_exe () in
      let port = find_free_port () in
      let mock_port = find_free_port_from (port + 1) in
      let mock_pid =
        start_mock_openai_server ~port:mock_port
          ~response:(openai_text_response "ok")
      in
      let log_file = Filename.concat dir "server.log" in
      let log_fd =
        Unix.openfile log_file [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
      in
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd (project_root ()) @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
      write_partial_catalog_runtime ~base_path:dir
        ~endpoint:(Printf.sprintf "http://127.0.0.1:%d/v1" mock_port)
        ~default_runtime_id:"custom.stable";
      let env =
        main_eio_env_overrides
          [
            ("MASC_BASE_PATH", dir);
            ("AGENT_CORE_MODEL_CATALOG", "");
            ("MASC_KEEPER_AUTONOMOUS_ENABLED", "false");
            ("MASC_USE_H2", "0");
            ("DUNE_SOURCEROOT", project_root ());
          ]
      in
      let pid =
        Unix.create_process_env exe
          [| exe; "--host"; "127.0.0.1"; "--port"; string_of_int port;
             "--base-path"; dir |]
          env Unix.stdin log_fd log_fd
      in
      Unix.close log_fd;
      Fun.protect
        ~finally:(fun () -> stop_process pid; stop_process mock_pid)
        (fun () ->
          require_startup_ready ~pid ~port ~log_file;
          let session_headers =
            curl_local_operator_session_headers ~output_dir:dir ~base_path:dir ~port
          in
          let health, model_runtime = read_startup_health ~output_dir:dir ~port ~session_headers in
          Alcotest.(check string) "catalogued default remains available" "available"
            Yojson.Safe.Util.(model_runtime |> member "status" |> to_string);
          let degradation = Yojson.Safe.Util.member "runtime_startup_degradation" health in
          Alcotest.(check bool) "uncatalogued optional runtime is surfaced" true
            Yojson.Safe.Util.(degradation |> member "degraded" |> to_bool);
          Alcotest.(check (list string)) "only uncatalogued runtime is excluded"
            ["custom.uncatalogued"]
            Yojson.Safe.Util.(degradation |> member "disabled_runtime_ids"
              |> to_list |> List.map to_string);
          let dashboard = read_dashboard_runtime_defaults ~output_dir:dir ~port ~session_headers in
          Alcotest.(check string) "dashboard retains configured default" "custom.stable"
            Yojson.Safe.Util.(dashboard |> member "default_runtime_id" |> to_string);
          Alcotest.(check (list string)) "dashboard lists only admitted runtime"
            ["custom.stable"]
            Yojson.Safe.Util.(dashboard |> member "runtimes" |> to_list
              |> List.map (fun row -> row |> member "id" |> to_string))))

let test_main_eio_uncatalogued_default_never_selects_catalogued_alternative () =
  with_temp_dir "startup-default-uncatalogued-runtime" (fun dir ->
      let exe = Masc_test_runtime.find_main_eio_exe () in
      let port = find_free_port () in
      let mock_port = find_free_port_from (port + 1) in
      let mock_pid =
        start_mock_openai_server ~port:mock_port
          ~response:(openai_text_response "ok")
      in
      let log_file = Filename.concat dir "server.log" in
      let log_fd =
        Unix.openfile log_file [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
      in
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      with_cwd (project_root ()) @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
      write_partial_catalog_runtime ~base_path:dir
        ~endpoint:(Printf.sprintf "http://127.0.0.1:%d/v1" mock_port)
        ~default_runtime_id:"custom.uncatalogued";
      let env =
        main_eio_env_overrides
          [
            ("MASC_BASE_PATH", dir);
            ("AGENT_CORE_MODEL_CATALOG", "");
            ("MASC_KEEPER_AUTONOMOUS_ENABLED", "false");
            ("MASC_USE_H2", "0");
            ("DUNE_SOURCEROOT", project_root ());
          ]
      in
      let pid =
        Unix.create_process_env exe
          [| exe; "--host"; "127.0.0.1"; "--port"; string_of_int port;
             "--base-path"; dir |]
          env Unix.stdin log_fd log_fd
      in
      Unix.close log_fd;
      Fun.protect
        ~finally:(fun () -> stop_process pid; stop_process mock_pid)
        (fun () ->
          require_startup_ready ~pid ~port ~log_file;
          let session_headers =
            curl_local_operator_session_headers ~output_dir:dir ~base_path:dir ~port
          in
          let _, model_runtime = read_startup_health ~output_dir:dir ~port ~session_headers in
          check_model_setup_required model_runtime
            ~diagnostic:"will not select a different default runtime";
          Alcotest.(check bool) "diagnostic names the configured rejected default" true
            (String_util.contains_substring
               Yojson.Safe.Util.(model_runtime |> member "message" |> to_string)
               "custom.uncatalogued");
          let dashboard = read_dashboard_runtime_defaults ~output_dir:dir ~port ~session_headers in
          check_no_dashboard_runtime_fallback dashboard))

let test_main_eio_start_does_not_record_default_without_flag () =
  with_temp_dir "start-no-record-default" (fun dir ->
      with_temp_dir "start-no-record-config-home" (fun config_home ->
          let exe = Masc_test_runtime.find_main_eio_exe () in
          let port = find_free_port () in
          let log_file = Filename.concat dir "server.log" in
          let log_fd =
            Unix.openfile log_file [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
          in
          let env =
            main_eio_env_overrides
              [
                ("XDG_CONFIG_HOME", config_home);
                ("MASC_BASE_PATH", dir);
                ("MASC_KEEPER_AUTONOMOUS_ENABLED", "0");
                ("MASC_USE_H2", "0");
                ("DUNE_SOURCEROOT", project_root ());
              ]
          in
          let pid =
            Unix.create_process_env exe
              [|
                exe;
                "start";
                "--host";
                "127.0.0.1";
                "--port";
                string_of_int port;
                "--base-path";
                dir;
              |]
              env Unix.stdin log_fd log_fd
          in
          Unix.close log_fd;
          Fun.protect
            ~finally:(fun () -> stop_process pid)
            (fun () ->
              require_server_reached ~what:"main_eio start /health" ~timeout_s:5.0 ~log_file
                (wait_for_health ~pid ~port);
              let record_file =
                Filename.concat (Filename.concat config_home "masc") "default-base-path"
              in
              Alcotest.(check bool)
                "default-base-path record does not exist without --record-default"
                false
                (Sys.file_exists record_file))))

let test_main_eio_start_records_default_with_flag () =
  with_temp_dir "start-with-record-default" (fun dir ->
      with_temp_dir "start-with-record-config-home" (fun config_home ->
          let exe = Masc_test_runtime.find_main_eio_exe () in
          let port = find_free_port () in
          let log_file = Filename.concat dir "server.log" in
          let log_fd =
            Unix.openfile log_file [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
          in
          let env =
            main_eio_env_overrides
              [
                ("XDG_CONFIG_HOME", config_home);
                ("MASC_BASE_PATH", dir);
                ("MASC_KEEPER_AUTONOMOUS_ENABLED", "0");
                ("MASC_USE_H2", "0");
                ("DUNE_SOURCEROOT", project_root ());
              ]
          in
          let pid =
            Unix.create_process_env exe
              [|
                exe;
                "start";
                "--host";
                "127.0.0.1";
                "--port";
                string_of_int port;
                "--base-path";
                dir;
                "--record-default";
              |]
              env Unix.stdin log_fd log_fd
          in
          Unix.close log_fd;
          Fun.protect
            ~finally:(fun () -> stop_process pid)
            (fun () ->
              require_server_reached ~what:"main_eio start /health" ~timeout_s:5.0 ~log_file
                (wait_for_health ~pid ~port);
              let record_file =
                Filename.concat (Filename.concat config_home "masc") "default-base-path"
              in
              (* /health is available during initialization. Recording waits
                 until both the owner and its listener are ready. *)
              let deadline = Unix.gettimeofday () +. 10.0 in
              let rec await_record () =
                if Sys.file_exists record_file then true
                else if not (process_alive pid) || Unix.gettimeofday () >= deadline
                then false
                else (Unix.sleepf 0.1; await_record ())
              in
              Alcotest.(check bool)
                "default-base-path record exists with --record-default"
                true
                (await_record ());
              let recorded = String.trim (read_file record_file) in
              let expected =
                match Unix.realpath dir with
                | canonical -> canonical
                | exception _ -> dir
              in
              Alcotest.(check string)
                "recorded path matches workspace base path"
                expected
                recorded)))

let test_main_eio_failed_start_preserves_default () =
  with_temp_dir "failed-start-record-default" (fun dir ->
      with_temp_dir "failed-start-record-config-home" (fun config_home ->
          let previous = Filename.concat dir "previous" in
          Fs_compat.mkdir_p (Filename.concat previous Common.masc_dirname);
          let record_dir = Filename.concat config_home "masc" in
          Fs_compat.mkdir_p record_dir;
          let record_file = Filename.concat record_dir "default-base-path" in
          let previous_record = previous ^ "\n" in
          write_file record_file previous_record;
          let attempted = Filename.concat dir "attempted" in
          let exe = Masc_test_runtime.find_main_eio_exe () in
          let port = find_free_port () in
          let log_file = Filename.concat dir "server.log" in
          let log_fd =
            Unix.openfile log_file [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
          in
          let env =
            main_eio_env_overrides
              [ "XDG_CONFIG_HOME", config_home
              ; "MASC_BASE_PATH", attempted
              ; "MASC_SHUTDOWN_FORCE_TIMEOUT", "0"
              ; "MASC_KEEPER_AUTONOMOUS_ENABLED", "0"
              ; "MASC_USE_H2", "0"
              ; "DUNE_SOURCEROOT", project_root ()
              ]
          in
          let pid =
            Unix.create_process_env exe
              [| exe; "start"; "--host"; "127.0.0.1"; "--port";
                 string_of_int port; "--base-path"; attempted; "--record-default" |]
              env Unix.stdin log_fd log_fd
          in
          Unix.close log_fd;
          Fun.protect
            ~finally:(fun () -> stop_process pid)
            (fun () ->
              if not (wait_for_process_exit ~pid ~timeout_s:5.0) then
                Alcotest.failf "invalid startup did not exit\nlog:\n%s" (read_file log_file);
              Alcotest.(check bool) "startup rejected the invalid shutdown timeout" true
                (String_util.contains_substring (read_file log_file)
                   "MASC_SHUTDOWN_FORCE_TIMEOUT must be greater than zero");
              Alcotest.(check string) "failed startup preserves the previous default"
                previous_record (read_file record_file))))

(* #46352: a host that is not an IP address used to bind loopback, and the
   server, naming itself by the text it was given, then refused every request
   that reached it there. *)
let test_main_eio_start_refuses_a_host_that_is_not_an_address () =
  List.iter
    (fun host ->
      with_temp_dir "start-unparsable-host" (fun dir ->
          let attempted = Filename.concat dir "attempted" in
          let exe = Masc_test_runtime.find_main_eio_exe () in
          let port = find_free_port () in
          let log_file = Filename.concat dir "server.log" in
          let log_fd =
            Unix.openfile log_file [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
          in
          let env =
            main_eio_env_overrides
              [ "MASC_BASE_PATH", attempted
              ; "MASC_KEEPER_AUTONOMOUS_ENABLED", "0"
              ; "MASC_USE_H2", "0"
              ; "DUNE_SOURCEROOT", project_root ()
              ]
          in
          let pid =
            Unix.create_process_env exe
              [| exe; "start"; "--host"; host; "--port"; string_of_int port;
                 "--base-path"; attempted |]
              env Unix.stdin log_fd log_fd
          in
          Unix.close log_fd;
          let deadline = Unix.gettimeofday () +. 5.0 in
          let rec wait_for_exit () =
            match Unix.waitpid [ Unix.WNOHANG ] pid with
            | 0, _ ->
              if Unix.gettimeofday () >= deadline then begin
                stop_process pid;
                Alcotest.failf "start --host %s kept running\nlog:\n%s"
                  host (read_file log_file)
              end;
              Unix.sleepf 0.1;
              wait_for_exit ()
            | _, status -> status
            | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait_for_exit ()
          in
          (match wait_for_exit () with
           | Unix.WEXITED 1 -> ()
           | Unix.WEXITED code ->
             Alcotest.failf "start --host %s exited %d\nlog:\n%s"
               host code (read_file log_file)
           | Unix.WSIGNALED signal | Unix.WSTOPPED signal ->
             Alcotest.failf "start --host %s stopped by signal %d\nlog:\n%s"
               host signal (read_file log_file));
          Alcotest.(check bool) ("refusal names " ^ host) true
            (String_util.contains_substring (read_file log_file)
               (Printf.sprintf "Cannot bind host %S" host));
          Alcotest.(check bool) "no workspace directory is created" false
            (Sys.file_exists attempted)))
    [ "999.0.0.1"; "localhost" ]

(* A wedged case in this suite has burned 57 CI minutes in silence: a hang
   never fails, so dune kept the Alcotest stream buffered and the log showed
   nothing (#32181 — load-only, unreproduced in three 6-way local rounds).
   The watchdog turns that silence into a named failure. It is a forked
   child, not a thread, so it shares no runtime state with the suite it
   watches — an in-process Thread.delay was measured never returning under
   this suite's Eio main loop, which would make a thread watchdog wedge
   with its patient. On expiry the child writes a marker to stderr and
   SIGKILLs the suite; dune then prints the captured stream, and the first
   registered case missing from it is the wedged one. The pipe's write end
   is cloexec and never written: kernel close at suite exit is the
   liveness signal that retires the watchdog early. 900s is ~40x the
   suite's measured wall time under 6-way self-contention; only a wedge
   reaches it. MASC_TEST_WATCHDOG_SEC overrides the deadline, 0 disables. *)
let watchdog_default_deadline_sec = 900.0

let install_suite_watchdog () =
  let deadline_sec =
    match Sys.getenv_opt "MASC_TEST_WATCHDOG_SEC" with
    | Some raw ->
      (match float_of_string_opt (String.trim raw) with
       | Some seconds -> seconds
       | None -> watchdog_default_deadline_sec)
    | None -> watchdog_default_deadline_sec
  in
  if deadline_sec > 0.0
  then begin
    let suite_alive_read, suite_alive_write = Unix.pipe ~cloexec:true () in
    match Unix.fork () with
    | 0 ->
      Unix.close suite_alive_write;
      let suite_pid = Unix.getppid () in
      let deadline = Unix.gettimeofday () +. deadline_sec in
      let rec watch () =
        let remaining = deadline -. Unix.gettimeofday () in
        let timeout = if remaining < 0.0 then 0.0 else remaining in
        match Unix.select [ suite_alive_read ] [] [] timeout with
        | _ :: _, _, _ ->
          (* EOF: the suite exited on its own; the watchdog retires. *)
          Stdlib.exit 0
        | [], _, _ ->
          if remaining <= 0.0
          then begin
            (* A raw write, not an OCaml channel: the channel state this
               forked child inherited belongs to the suite process. *)
            let marker =
              Printf.sprintf
                "MASC_TEST_WATCHDOG: Server_runtime_bootstrap exceeded \
                 %.0fs; killing the suite so the buffered Alcotest stream \
                 reaches the log — the first registered case missing from \
                 it is the wedged one\n"
                deadline_sec
            in
            (try
               ignore
                 (Unix.write_substring
                    Unix.stderr marker 0 (String.length marker)
                  : int)
             with
             | Unix.Unix_error _ -> ());
            (try Unix.kill suite_pid Sys.sigkill with
             | Unix.Unix_error _ -> ());
            Stdlib.exit 0
          end
          else watch ()
        | exception Unix.Unix_error (Unix.EINTR, _, _) -> watch ()
      in
      watch ()
    | _watchdog_pid -> Unix.close suite_alive_read
  end
;;

(* #45358: nothing in the server retired an expired bearer credential, so each
   one stayed in the store until an operator ran `masc token prune`. The 24h
   maintenance block now retires them. The live credential beside it must
   keep authenticating. *)
let test_daily_retention_retires_only_expired_credentials () =
  with_temp_dir "daily-credential-prune" (fun dir ->
    let config = Workspace.default_config dir in
    ignore (Workspace.init config ~agent_name:None);
    let mint name =
      match Auth.create_token dir ~agent_name:name ~role:Masc_domain.Worker with
      | Ok minted -> minted
      | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
    in
    let _, expired_credential = mint "claude-expired" in
    Auth.save_credential dir
      { expired_credential with expires_at = Some "2000-01-01T00:00:00Z" };
    let live_token, _ = mint "claude-live" in
    let stored name = Option.is_some (Auth.load_credential dir name) in
    Alcotest.(check bool) "expired credential is stored before the pass"
      true (stored "claude-expired");
    Server_bootstrap_maintenance.run_daily_retention config
      ~task_archive_retention_days:30 ~now:(Time_compat.now ());
    Alcotest.(check bool) "expired credential left the store"
      false (stored "claude-expired");
    match Auth.find_static_credential_by_token dir ~token:live_token with
    | Ok (credential : Masc_domain.agent_credential) ->
      Alcotest.(check string) "live bearer still authenticates its agent"
        "claude-live" credential.agent_name
    | Error error ->
      Alcotest.failf "live bearer was refused after the pass: %s"
        (Masc_domain.masc_error_to_string error))
;;

(* F-06 / D6-11: the 24h maintenance block runs one archive-first task-only
   GC pass, so the backlog shrinks without an operator running the manual
   masc_gc tool. The pass archives terminal tasks past the retention window
   and must leave recent completions, non-terminal obligations and old
   workspace messages untouched. *)
let test_periodic_task_gc_archives_only_stale_terminal_tasks () =
  with_temp_dir "periodic-task-gc" (fun dir ->
    let config = Workspace.default_config dir in
    ignore (Workspace.init config ~agent_name:None);
    let ancient = "2020-01-01T00:00:00Z" in
    let recent =
      Masc_domain.iso8601_of_unix_seconds (Time_compat.now ())
    in
    let stale_done =
      make_task
        ~id:"task-701"
        ~status:(Types.Done { assignee = "claude"; completed_at = ancient; notes = None })
        ()
    in
    let fresh_done =
      make_task
        ~id:"task-702"
        ~status:(Types.Done { assignee = "claude"; completed_at = recent; notes = None })
        ()
    in
    let stale_open =
      make_task
        ~id:"task-703"
        ~status:(Types.InProgress { assignee = "claude"; started_at = ancient })
        ()
    in
    Workspace.write_backlog config
      { Types.tasks = [ stale_done; fresh_done; stale_open ]
      ; task_creation_receipts = []; task_deletion_receipts = []
      ; pending_completion_approvals = []
      ; pending_completion_rejections = []; delivered_completion_rejections = []
      ; last_updated = recent
      ; version = 2
      };
    (* An old message the full [Workspace.gc] would delete: ancient, and its
       content names no open task. The task-only pass must leave it alone. *)
    let messages_dir = Workspace.messages_dir config in
    mkdir_p messages_dir;
    let sentinel = Filename.concat messages_dir "task-gc-sentinel.json" in
    let oc = open_out_bin sentinel in
    output_string oc
      ("{\"timestamp\": \"2020-01-01T00:00:00Z\", \
        \"content\": \"task-gc sentinel\"}");
    close_out oc;
    Server_bootstrap_maintenance.run_periodic_task_gc config ~days:30;
    let backlog_ids =
      List.map (fun (t : Types.task) -> t.id) (Workspace.read_backlog config).tasks
    in
    let archive_ids = Workspace.read_archive_task_ids config in
    Alcotest.(check bool) "stale done task left the live backlog"
      false (List.mem "task-701" backlog_ids);
    Alcotest.(check bool) "stale done task reached the archive"
      true (List.mem 701 archive_ids);
    Alcotest.(check bool) "recent completion stays in the live backlog"
      true (List.mem "task-702" backlog_ids);
    Alcotest.(check bool) "recent completion is not archived"
      false (List.mem 702 archive_ids);
    Alcotest.(check bool) "old non-terminal task stays in the live backlog"
      true (List.mem "task-703" backlog_ids);
    Alcotest.(check bool) "old non-terminal task is never archived"
      false (List.mem 703 archive_ids);
    Alcotest.(check bool) "old message survives the task-only pass"
      true (Sys.file_exists sentinel))
;;

(* The credential fixture builds loop links ([path] at itself) that only the
   cleanup has to finish once the fixture's own unlink step is gone. Both shapes
   are exercised here: a link at a path and a link at a directory, plus a second
   process-wide loop, and the outside target is checked to survive (#26648). *)
let test_rm_rf_unlinks_symlinks () =
  let fresh_dir prefix =
    let path = Filename.temp_file prefix "" in
    Sys.remove path;
    Unix.mkdir path 0o755;
    path
  in
  let dir = fresh_dir "bootstrap-rm-rf" in
  let kept_dir = fresh_dir "bootstrap-rm-rf-kept" in
  Fun.protect
    ~finally:(fun () ->
      rm_rf dir;
      rm_rf kept_dir)
  @@ fun () ->
  let kept = Filename.concat kept_dir "kept" in
  write_file kept "kept";
  let loop = Filename.concat dir "loop" in
  Unix.symlink loop loop;
  let root = Filename.concat dir "root" in
  Unix.mkdir root 0o755;
  Unix.symlink kept_dir (Filename.concat root "live_link");
  Unix.symlink (Filename.concat dir "gone") (Filename.concat root "dangling");
  rm_rf dir;
  Alcotest.(check bool) "the tree is gone" false (Sys.file_exists dir);
  Alcotest.(check bool) "the link target survived" true (Sys.file_exists kept);
  Alcotest.(check string) "the link target kept its contents" "kept" (read_file kept)

(* The server's pool domains collect on the 4M-word heap ([Minor_heap.Tuned]);
   a pool started from the plain manager would collect on the runtime's. *)
let test_domain_pools_collect_on_the_server_heap env () =
  let words () = (Gc.get ()).Gc.minor_heap_size in
  let expected =
    match Sys.getenv_opt "OCAMLRUNPARAM" with
    | Some _ -> Domain.join (Domain.spawn words)
    | None -> 4 * 1024 * 1024
  in
  Eio.Switch.run @@ fun sw ->
  let shared, read =
    Server_runtime_bootstrap.For_testing.create_domain_pools ~sw
      ~domain_mgr:(Eio.Stdenv.domain_mgr env) ~shared:1 ~read:1
  in
  Alcotest.(check int) "shared pool" expected
    (Domain_pool.submit_cpu ~name:__FUNCTION__ shared words);
  Alcotest.(check int) "read pool" expected
    (Domain_pool.submit_cpu ~name:__FUNCTION__ read words)
;;

let () =
  install_suite_watchdog ();
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio_guard.enable ();
  Alcotest.run "Server_runtime_bootstrap"
    [
      ( "temp directory cleanup",
        [ Alcotest.test_case "rm_rf unlinks loop, live and dangling links" `Quick
            test_rm_rf_unlinks_symlinks
        ] );
      ( "minor heap",
        [ Alcotest.test_case "the pools collect on the server's heap" `Quick
            (test_domain_pools_collect_on_the_server_heap env)
        ] );
      ( "periodic task gc",
        [ Alcotest.test_case "archives only stale terminal tasks" `Quick
            test_periodic_task_gc_archives_only_stale_terminal_tasks
        ] );
      ( "daily credential prune",
        [ Alcotest.test_case "retires only expired credentials" `Quick
            test_daily_retention_retires_only_expired_credentials
        ] );
      ( "manual configuration health",
        let configuration = Keeper_registry.Turn_configuration_error
            { code = "synthetic-config"; field = None; detail = "synthetic configuration error" } in
        [ Alcotest.test_case "active manual configuration failure needs action" `Quick
            (test_manual_keeper_failure_health ~paused:false ~phase:Keeper_state_machine.Failing
               ~reason:configuration ~expected_config_count:1
               ~expected_blocker:(Some "turn_configuration_error"))
        ; Alcotest.test_case "paused configuration failure is excluded" `Quick
            (test_manual_keeper_failure_health ~paused:true ~phase:Keeper_state_machine.Failing
               ~reason:configuration ~expected_config_count:0 ~expected_blocker:None)
        ; Alcotest.test_case "Running previous configuration cause is excluded" `Quick
            (test_manual_keeper_failure_health ~paused:false ~phase:Keeper_state_machine.Running
               ~reason:configuration ~expected_config_count:0 ~expected_blocker:None)
        ; Alcotest.test_case "ordinary manual retry does not need operator action" `Quick
            (test_manual_keeper_failure_health ~paused:false ~phase:Keeper_state_machine.Failing
               ~reason:(Keeper_registry.Turn_consecutive_failures 1)
               ~expected_config_count:0 ~expected_blocker:None)
        ; Alcotest.test_case "native recovery remains independently visible" `Quick
            (test_manual_keeper_failure_health ~paused:false ~phase:Keeper_state_machine.Failing
               ~reason:(Keeper_registry.Official_client_recovery_required
                  { runtime_id = "synthetic-runtime"; recovery_id = "synthetic-recovery"
                  ; reason = Keeper_internal_error.Effect_fenced })
               ~expected_config_count:0 ~expected_blocker:(Some "official_client_recovery_required"))
        ] );
      ( "official recovery fleet",
        [ Alcotest.test_case "mixed typed failures" `Quick
            (test_fleet_official_client_recovery ~paused:false ~autoboot:true)
        ; Alcotest.test_case "manual keepers outside autoboot" `Quick
            (test_fleet_official_client_recovery ~paused:false ~autoboot:false)
        ; Alcotest.test_case "paused recovery stays separate" `Quick
            (test_fleet_official_client_recovery ~paused:true ~autoboot:true)
        ; Alcotest.test_case "manual configuration remains visible after session recovery is paused" `Quick
            (test_fleet_official_client_recovery ~paused:true ~autoboot:false)
        ; Alcotest.test_case "effect-fenced recovery clears after success" `Quick
            (test_fleet_official_client_recovery_clears_after_success
               Keeper_internal_error.Effect_fenced)
        ; Alcotest.test_case "bootstrap-floor recovery clears after success" `Quick
            (test_fleet_official_client_recovery_clears_after_success
               Keeper_internal_error.Bootstrap_floor_exceeded)
        ] );
      ( "bootstrap",
        [
          Alcotest.test_case
            "model catalog installs explicit env override"
            `Quick test_model_catalog_configuration_installs_explicit_env_override;
          Alcotest.test_case
            "model catalog rejects before publication"
            `Quick test_model_catalog_configuration_rejects_before_publication;
          Alcotest.test_case
            "model catalog replaces whole selection"
            `Quick test_model_catalog_configuration_replaces_whole_selection;
          Alcotest.test_case
            "config load failure diagnostic attributes to config"
            `Quick test_config_load_failure_diagnostic_attributes_to_config;
          Alcotest.test_case
            "model catalog configuration delegates to agent_core ambient catalog"
            `Quick
            test_model_catalog_configuration_delegates_to_agent_core_ambient;
          Alcotest.test_case
            "bootstrap base-path config copies shared seed only"
            `Quick
            test_bootstrap_base_path_config_root_copies_shared_seed_but_not_keepers;
          Alcotest.test_case
            "bootstrap base-path config backfills prompts"
            `Quick
            test_bootstrap_base_path_config_root_backfills_missing_prompts;
          Alcotest.test_case
            "bootstrap base-path config skips explicit override"
            `Quick
            test_bootstrap_base_path_config_root_skips_explicit_config_override;
          Alcotest.test_case
            "startup config resolution defaults to bootstrapped root"
            `Quick test_startup_config_resolution_defaults_to_bootstrapped_root;
          Alcotest.test_case
            "startup config resolution preserves explicit override"
            `Quick test_startup_config_resolution_preserves_explicit_override;
          Alcotest.test_case
            "bootstrap base-path config collapses .masc input path"
            `Quick test_bootstrap_base_path_config_root_collapses_masc_input;
          Alcotest.test_case "config_bootstrap_mode parses env var" `Quick
            test_config_bootstrap_mode_parses_env;
          Alcotest.test_case
            "bootstrap empty mode creates scaffold without files"
            `Quick test_bootstrap_empty_mode_creates_scaffold_without_files;
          Alcotest.test_case "bootstrap skip mode creates nothing" `Quick
            test_bootstrap_skip_mode_creates_nothing;
          Alcotest.test_case "constructors stay pure" `Quick
            test_constructor_is_pure;
          Alcotest.test_case "restore_persisted_sessions uses flat agents dir"
            `Quick test_restore_persisted_sessions_uses_flat_agents_dir;
          Alcotest.test_case "keeper paths use the masc root" `Quick
            test_keeper_paths_use_masc_root;
          Alcotest.test_case "tool usage log uses the masc root" `Quick
            test_tool_usage_log_uses_masc_root;
          Alcotest.test_case "keeper tool call log uses the masc root" `Quick
            test_keeper_tool_call_log_uses_masc_root;
          Alcotest.test_case "workspace init bootstraps keeper runtime dirs" `Quick
            test_workspace_init_bootstraps_keeper_runtime_dirs;
          Alcotest.test_case "otel exporter setup failure is soft" `Quick
            test_otel_exporter_setup_failure_is_soft;
          Alcotest.test_case "otel exporter setup is background" `Quick
            test_otel_exporter_setup_does_not_block_maintenance_wiring;
          Alcotest.test_case "retention does not delay restored Keeper startup"
            `Quick test_retention_does_not_hold_restoration;
          Alcotest.test_case "retention failure is isolated"
            `Quick test_retention_failure_does_not_fail_owner;
          Alcotest.test_case
            "keeper lifecycle refresh invalidates projection snapshot"
            `Quick
            test_keeper_lifecycle_refresh_invalidates_projection_snapshot;
          Alcotest.test_case
            "keeper lifecycle batch refreshes past a raising event"
            `Quick
            test_keeper_lifecycle_batch_refreshes_past_a_raising_event;
          Alcotest.test_case
            "keeper lifecycle overflow invalidates every keeper cache"
            `Quick
            test_keeper_lifecycle_overflow_invalidates_every_keeper_cache;
          Alcotest.test_case
            "keeper lifecycle cancellation is not a refresh failure"
            `Quick
            test_keeper_lifecycle_cancellation_is_not_a_refresh_failure;
          Alcotest.test_case
            "keeper lifecycle drop and failure invalidate once"
            `Quick
            test_keeper_lifecycle_drop_and_failure_invalidate_once;
          Alcotest.test_case
            "keeper lifecycle partial refresh invalidates every keeper cache"
            `Quick
            test_keeper_lifecycle_partial_refresh_invalidates_every_keeper_cache;
          Alcotest.test_case
            "keeper lifecycle listener turn refreshes and broadcasts"
            `Quick
            test_keeper_lifecycle_listener_turn_refreshes_and_broadcasts;
          Alcotest.test_case
            "keeper lifecycle listener waits for publication"
            `Quick
            test_keeper_lifecycle_listener_waits_for_publication;
          Alcotest.test_case
            "keeper lifecycle listener resumes after iteration failure"
            `Quick
            test_keeper_lifecycle_listener_resumes_after_iteration_failure;
          Alcotest.test_case
            "keeper lifecycle wait reports queued overflow"
            `Quick
            test_keeper_lifecycle_wait_reports_queued_overflow;
          Alcotest.test_case
            "keeper lifecycle undecodable invalidates every keeper cache"
            `Quick
            test_keeper_lifecycle_undecodable_invalidates_every_keeper_cache;
          Alcotest.test_case "startup state json reports lazy failure" `Quick
            test_startup_state_json;
          Alcotest.test_case
            "startup catalog degradation survives lazy activation"
            `Quick
            test_startup_state_catalog_degraded_survives_lazy_activation;
          Alcotest.test_case
            "startup state retains concurrent lazy completions"
            `Quick
            test_startup_state_concurrent_lazy_completions_preserve_all_updates;
          Alcotest.test_case "liveness probe is always true" `Quick
            test_startup_state_liveness;
          Alcotest.test_case
            "health json surfaces durable paused keepers"
            `Quick test_health_json_surfaces_durable_paused_keepers;
          Alcotest.test_case
            "fleet projections read each Keeper meta once"
            `Quick test_fleet_projections_read_each_keeper_meta_once;
          Alcotest.test_case
            "full runtime resolution bootable follows the boot path"
            `Quick test_full_runtime_resolution_bootable_follows_the_boot_path;
          Alcotest.test_case
            "health json surfaces Keeper Owner turn"
            `Quick test_health_json_observes_owner_turn;
          Alcotest.test_case
            "health json surfaces board event collection failure"
            `Quick test_health_json_surfaces_board_event_collection_failure;
          Alcotest.test_case
            "health json surfaces a rejected skill config"
            `Quick test_health_json_surfaces_rejected_skill_config;
          Alcotest.test_case
            "health json surfaces keeper identity config/meta drift"
            `Quick
            test_keeper_identity_drift_health_json_surfaces_config_meta_split;
          Alcotest.test_case
            "health json treats explicit autoboot base as materializable"
            `Quick
            test_keeper_identity_drift_treats_explicit_autoboot_base_as_materializable;
          Alcotest.test_case
            "health json reports unclassified persisted pause without mutation"
            `Quick test_health_json_reports_unclassified_timeout_pause_without_mutation;
          Alcotest.test_case
            "health json reports dormant task owner as advisory"
            `Quick
            test_health_json_reports_dormant_task_owner_as_advisory;
          Alcotest.test_case
            "health json reports a paused keeper's task as advisory"
            `Quick
            test_health_json_reports_paused_keeper_active_task_owner_as_advisory;
          Alcotest.test_case
            "health json reports an unreadable keeper profile as a scan error"
            `Quick
            test_health_json_reports_unreadable_keeper_profile_as_scan_error;
          Alcotest.test_case
            "health json owner rows answer from each keeper's own reads"
            `Quick
            test_health_json_owner_rows_answer_from_each_keepers_own_reads;
          Alcotest.test_case
            "health json keeps awaiting verification in system LLM lane"
            `Quick
            test_health_json_keeps_awaiting_verification_in_system_llm_lane;
          Alcotest.test_case
            "health json reports non-keeper active task owner as advisory"
            `Quick
            test_health_json_reports_non_keeper_active_task_owner_as_advisory;
          Alcotest.test_case
            "health json preserves active task owner meta read error"
            `Quick
            test_health_json_preserves_active_task_owner_meta_read_error;
          Alcotest.test_case
            "health json degrades recovery-backed owner scan"
            `Quick test_health_json_degrades_recovery_backed_owner_scan;
          Alcotest.test_case
            "health json reuses canonical owner execution snapshot"
            `Quick
            test_health_json_reuses_canonical_owner_execution_snapshot;
          Alcotest.test_case
            "health json capacity uses execution snapshot"
            `Quick
            test_health_json_capacity_uses_execution_snapshot;
          Alcotest.test_case
            "health json keeps in-flight Running Keeper executable"
            `Quick
            test_health_json_keeps_in_flight_running_keeper_executable;
          Alcotest.test_case
            "health json blocked count matches named target blockers"
            `Quick
            test_health_json_blocked_count_matches_blocked_names_with_non_target_capacity;
          Alcotest.test_case
            "health json distinguishes failing executable keepers"
            `Quick test_health_json_distinguishes_failing_executable_keepers;
          Alcotest.test_case
            "phase snapshot separates terminal config from recovery"
            `Quick
            test_phase_snapshot_separates_terminal_configuration_from_recovery;
          Alcotest.test_case
            "health json blocks terminal configuration failures"
            `Quick test_health_json_blocks_terminal_configuration_failures;
          Alcotest.test_case
            "health json blocks target fleets on non-retryable causes"
            `Quick test_health_json_blocks_all_target_operator_recovery;
          Alcotest.test_case
            "health json counts configuration blocker outside autoboot"
            `Quick
            test_health_json_counts_configuration_blocker_outside_autoboot;
          Alcotest.test_case
            "health json reaction ledger unavailable shape"
            `Quick test_health_json_reaction_ledger_unavailable_shape;
          Alcotest.test_case
            "health json Keeper Owner unavailable shape"
            `Quick test_health_json_owner_unavailable_shape;
          Alcotest.test_case "health json surfaces log ring summary" `Quick
            test_health_json_surfaces_log_ring_summary;
          Alcotest.test_case
            "health json surfaces internal mcp auth diagnostics"
            `Quick
            test_health_json_surfaces_internal_mcp_auth_diagnostics;
          Alcotest.test_case "default health response is light probe" `Quick
            test_health_response_default_is_light_probe;
          Alcotest.test_case "listener label names the request protocol" `Quick
            test_health_listener_label_names_the_request_protocol;
          Alcotest.test_case "request timings retain probe shape" `Quick
            test_health_request_timing_keeps_probe_shape;
          Alcotest.test_case "full health query uses snapshot cache" `Quick
            test_health_response_full_query_uses_snapshot_cache;
          Alcotest.test_case "full health refresh timeout is independent"
            `Quick
            test_full_health_refresh_timing_uses_dedicated_budget;
          Alcotest.test_case
            "full health worker survives waiter cancellation" `Quick
            test_full_health_refresh_worker_survives_waiter_cancellation;
          Alcotest.test_case
            "full health worker settles on owner switch cancellation" `Quick
            test_full_health_refresh_worker_settles_on_owner_switch_cancellation;
          Alcotest.test_case
            "full health refresh state preserves direct and worker flight" `Quick
            test_full_health_refresh_state_preserves_independent_direct_and_worker_flight;
          Alcotest.test_case "dirty success after waiter timeout retains stale observation" `Quick
            test_full_health_dirty_success_after_wait_timeout;
          Alcotest.test_case
            "cold dirty full health worker publishes stale measurement" `Quick
            (fun () -> test_full_health_refresh_worker_publishes_dirty_observation ~has_last_good:false);
          Alcotest.test_case
            "warm dirty full health worker advances stale measurement" `Quick
            (fun () -> test_full_health_refresh_worker_publishes_dirty_observation ~has_last_good:true);
          Alcotest.test_case "cold returned failure" `Quick
            (fun () -> test_full_health_returned_failure_preserves_observation
                ~has_last_good:false ~dirty:false);
          Alcotest.test_case "cold dirty returned failure" `Quick
            (fun () -> test_full_health_returned_failure_preserves_observation
                ~has_last_good:false ~dirty:true);
          Alcotest.test_case "returned failure retains last observation" `Quick
            (fun () -> test_full_health_returned_failure_preserves_observation
                ~has_last_good:true ~dirty:false);
          Alcotest.test_case "dirty returned failure retains last observation" `Quick
            (fun () -> test_full_health_returned_failure_preserves_observation
                ~has_last_good:true ~dirty:true);
          Alcotest.test_case "returned failure after waiter timeout is recorded once" `Quick
            test_full_health_returned_failure_after_wait_timeout;
          Alcotest.test_case "full health critical edge resets after recovery" `Quick
            test_full_health_critical_failure_edge_and_recovery;
          Alcotest.test_case
            "full health response carries every computed field" `Quick
            test_full_health_response_carries_every_computed_field;
          Alcotest.test_case
            "full health refresh timeout preserves last snapshot" `Quick
            test_full_health_refresh_timeout_preserves_last_snapshot;
          Alcotest.test_case
            "full health cold refresh timeout is timeout" `Quick
            test_full_health_cold_refresh_timeout_is_timeout_not_error;
          Alcotest.test_case "a rebuilding snapshot has no fleet reading" `Quick
            test_a_rebuilding_snapshot_has_no_fleet_reading;
          Alcotest.test_case "a last good snapshot says it is stale" `Quick
            test_a_last_good_snapshot_says_it_is_stale;
          Alcotest.test_case "health response survives deleted cwd" `Quick
            test_health_response_survives_deleted_cwd;
          Alcotest.test_case "readiness false before init" `Quick
            test_startup_state_readiness_before_init;
          Alcotest.test_case "readiness true after init" `Quick
            test_startup_state_readiness_after_init;
          Alcotest.test_case
            "startup recovery settles disk-only keeper message request"
            `Quick
            test_keeper_msg_startup_recovery_settles_disk_only_running_request;
          Alcotest.test_case "MCP requires explicit readiness" `Quick
            test_mcp_transport_requires_explicit_readiness;
          Alcotest.test_case "OpenAPI servers url follows the admitted authority" `Quick
            test_openapi_servers_url_follows_the_admitted_authority;
          Alcotest.test_case
            "OpenAPI and main_eio env overrides ignore shell MASC_HTTP_BASE_URL" `Quick
            test_openapi_and_main_eio_env_ignore_shell_public_http_base_url;
          Alcotest.test_case
            "health says only the public probe without a credential under strict auth"
            `Quick
            test_health_says_only_the_public_probe_without_a_credential_under_strict_auth;
          Alcotest.test_case "health answers a reader in full" `Quick
            test_health_answers_a_reader_in_full;
          Alcotest.test_case "health refuses a credential it cannot accept" `Quick
            test_health_refuses_a_credential_it_cannot_accept;
          Alcotest.test_case "the sibling probes say the same to everyone" `Quick
            test_the_sibling_probes_say_the_same_to_everyone;
          Alcotest.test_case "HEAD on a health route carries no body" `Quick
            test_head_on_a_health_route_carries_no_body;
          Alcotest.test_case
            "health before the workspace is published is the public probe" `Quick
            test_health_before_the_workspace_is_published_is_the_public_probe;
          Alcotest.test_case "public ready follows the readiness probe" `Quick
            test_public_ready_follows_the_readiness_probe;
          Alcotest.test_case
            "only a reader gets the rollup and asks for a refresh" `Quick
            test_only_a_reader_gets_the_rollup_and_asks_for_a_refresh;
          Alcotest.test_case
            "lazy inventory stays blocking until explicit readiness"
            `Quick
            test_startup_state_lazy_inventory_does_not_publish_readiness;
          Alcotest.test_case
            "pre-ready init failure cannot degrade-continue"
            `Quick
            test_startup_failure_disposition_requires_readiness_for_degraded_serving;
          Alcotest.test_case "stall timeout env parsing" `Quick
            test_stall_timeout_env;
          Alcotest.test_case "startup json includes step and stall fields" `Quick
            test_startup_state_json_includes_stall_limit;
          Alcotest.test_case
            "startup watchdog ends a silent boot, not a slow one" `Quick
            test_startup_watchdog_ends_a_silent_boot_not_a_slow_one;
          Alcotest.test_case "startup json includes runtime resolution" `Quick
            test_startup_state_json_includes_runtime_resolution;
          Alcotest.test_case "created root populated before lock is not fresh seeded" `Quick
            test_created_root_populated_before_lock_is_not_fresh_seeded;
          Alcotest.test_case "fresh config root is filled as asked" `Quick
            test_fresh_config_root_is_filled_as_asked;
          Alcotest.test_case "initial configuration relative override matches writer path" `Quick
            test_initial_configuration_relative_override_matches_writer_path;
          Alcotest.test_case
            "create_server_state records runtime resolution"
            `Quick test_create_server_state_records_runtime_resolution;
          Alcotest.test_case
            "create_server_state preserves raw input base path"
            `Quick test_create_server_state_preserves_raw_input_base_path;
          Alcotest.test_case
            "create_server_state invalidates health on a Skill publication"
            `Quick test_create_server_state_invalidates_health_on_skill_publication;
          Alcotest.test_case
            "full health invalidation outside Eio keeps the wakeup"
            `Quick test_full_health_invalidation_outside_eio_keeps_the_wakeup;
          Alcotest.test_case
            "prompt markdown dir ignores repo seed prompts"
            `Quick test_prompt_markdown_dir_ignores_repo_seed_prompts;
          Alcotest.test_case
            "prompt markdown dir without a repo seed answers for the given base"
            `Quick test_prompt_markdown_dir_without_repo_seed_answers_for_the_given_base;
          Alcotest.test_case "prompt markdown dir honors MASC_CONFIG_DIR override"
            `Quick test_prompt_markdown_dir_honors_masc_config_dir_override;
          Alcotest.test_case
            "prompt markdown dir prefers resolved config dir over cwd fallback"
            `Quick
            test_prompt_markdown_dir_prefers_resolved_config_dir_over_cwd;
          Alcotest.test_case "main_eio serves health before lazy startup"
            `Slow test_main_eio_serves_health_before_lazy_startup;
          Alcotest.test_case
            "main_eio fresh bootstrap and MCP handshake"
            `Slow test_main_eio_fresh_bootstrap_and_mcp_handshake;
          Alcotest.test_case
            "main_eio preserves unmanaged mcp client token file"
            `Slow test_main_eio_preserves_cli_agent_mcp_token_file;
          Alcotest.test_case
            "startup sync mints bootable keeper credentials"
            `Quick test_sync_bootable_keeper_credentials_mints_keeper_token;
          Alcotest.test_case
            "startup admin env sync repairs raw token file"
            `Quick test_sync_admin_token_env_repairs_raw_token_file;
          Alcotest.test_case "startup Admin reuses the complete current pair" `Quick
            test_sync_admin_token_env_reuses_current_pair;
          Alcotest.test_case "startup Admin mints only an absent pair" `Quick
            test_sync_admin_token_env_mints_absent_pair;
          Alcotest.test_case "startup Admin refuses invalid occupied authority" `Quick
            test_sync_admin_token_env_refuses_invalid_authority;
          Alcotest.test_case
            "startup sync rotates shared bootable keeper tokens"
            `Quick
            test_sync_bootable_keeper_credentials_rotates_shared_keeper_tokens;
          Alcotest.test_case
            "main_eio rejects second server on same base path"
            `Slow test_main_eio_rejects_same_base_path_on_second_server;
          Alcotest.test_case
            "main_eio stops when its port cannot be announced"
            `Slow (main_eio_stops_when_its_port_cannot_be_announced ~serving_domain:false);
          Alcotest.test_case
            "main_eio stops when its port cannot be announced, serving domain"
            `Slow (main_eio_stops_when_its_port_cannot_be_announced ~serving_domain:true);
          Alcotest.test_case
            "port announcement refusal reaches stderr while console mirror is stalled"
            `Quick test_port_announcement_refusal_reaches_stderr_when_console_mirror_stalled;
          Alcotest.test_case
            "main_eio partial catalog excludes uncatalogued optional runtime"
            `Slow
            test_main_eio_partial_catalog_excludes_uncatalogued_optional_runtime;
          Alcotest.test_case
            "main_eio uncatalogued default never selects catalogued alternative"
            `Slow
            test_main_eio_uncatalogued_default_never_selects_catalogued_alternative;
          Alcotest.test_case
            "main_eio starts with an unsynced config root"
            `Slow
            test_main_eio_starts_with_an_unsynced_config_root;
          Alcotest.test_case
            "main_eio uncatalogued runtime serves setup without fallback"
            `Slow
            test_main_eio_uncatalogued_runtime_serves_setup_without_fallback;
          Alcotest.test_case
            "main_eio start does not record default without flag"
            `Slow
            test_main_eio_start_does_not_record_default_without_flag;
          Alcotest.test_case
            "main_eio start records default with flag"
            `Slow
            test_main_eio_start_records_default_with_flag;
          Alcotest.test_case
            "main_eio failed start preserves default"
            `Slow
            test_main_eio_failed_start_preserves_default;
          Alcotest.test_case
            "main_eio start refuses a host that is not an address"
            `Slow
            test_main_eio_start_refuses_a_host_that_is_not_an_address;
        ] );
    ]
