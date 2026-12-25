open Masc
open Test_server_runtime_bootstrap_fixture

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
    [ ("MASC_HOST", "127.0.0.1")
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

(* These fixtures reach the admission of an order's steps, rather than failing
   the TOML parser. Neither the embedded capability catalog nor the file
   describes [startup-uncatalogued-fixture]. *)
let write_uncatalogued_only_runtime base_path =
  let config_root = Filename.concat base_path ".masc/config" in
  mkdir_p config_root;
  write_file
    (Filename.concat config_root "runtime.toml")
    {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"

[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "local", model = "startup-uncatalogued-fixture" }]
|}

(* [orders] has to have the default, [main]. *)
let write_partial_catalog_runtime ~base_path ~endpoint ~orders =
  let config_root = Filename.concat base_path ".masc/config" in
  mkdir_p config_root;
  write_file
    (Filename.concat config_root "runtime.toml")
    (Printf.sprintf
       {|[providers.custom]
protocol = "openai-compatible-http"
endpoint = %S

[runtime.services.custom.models.startup-catalogued-fixture]
max-context = 8192
tools-support = true

[runtime.services.custom.models.startup-catalogued-fixture.capabilities]
max-output-tokens = 512
thinking-control-format = "none"
supports-system-prompt = true

[runtime]
default = "main"

%s|}
       endpoint orders)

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
   body can adopt a workspace. With none adopted and no recorded default, the
   binary reads [<cwd>/.masc/config], so the child starts in [dir]. *)
let test_main_eio_starts_with_an_unsynced_config_root () =
  with_temp_dir "unsynced-config" (fun dir ->
      let exe = Masc_test_runtime.find_main_eio_exe () in
      let config_root = Filename.concat dir ".masc/config" in
      mkdir_p config_root;
      let env =
        main_eio_env_overrides []
      in
      let out = Filename.concat dir "help.log" in
      let fd =
        Unix.openfile out [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_TRUNC ] 0o644
      in
      let pid =
        with_cwd dir @@ fun () ->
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
          check_health_request_timing ~expected:probe_phases
            (require_header_value health_headers "Server-Timing");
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
      with_cwd (project_root ()) @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
      let env =
        main_eio_env_overrides
          [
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
                Server_runtime_bootstrap.report_account_server_refusal
                  (Server_accounts.Port_not_announced rejection);
                Server_runtime_bootstrap.report_account_server_refusal
                  (Server_accounts.Http_mode_refused "bad-http-mode");
                Console_sink.For_testing.queued_count ()))
      in
      Alcotest.(check bool) "authoritative log lines enqueued in stalled mirror" true
        (queued_after >= 2);
      let captured = read_file stderr_file in
      let expected_port =
        "[FATAL] the HTTP port of this server is not announced to the host: port \
         announcement refused: the byte of port 18935 is locked by pid 42424"
      in
      if not (String_util.contains_substring captured expected_port)
      then
        Alcotest.failf
          "expected refusal line on stderr even while console mirror is stalled\n\
           expected substring: %s\n\
           captured:\n\
           %s"
          expected_port captured;
      let expected_http =
        "[FATAL] the account server does not start: "
        ^ Server_accounts.refusal_to_string (Server_accounts.Http_mode_refused "bad-http-mode")
      in
      if not (String_util.contains_substring captured expected_http)
      then
        Alcotest.failf
          "expected account-server refusal line on stderr even while console mirror is stalled\n\
           expected substring: %s\n\
           captured:\n\
           %s"
          expected_http captured)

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

let read_dashboard_runtimes ~output_dir ~port ~session_headers =
  let encoded_query =
    "%7BruntimeResolved%7Bruntimes%7BruntimeId%7D%7D%7D"
  in
  let headers, body =
    curl_request_capture ~headers:session_headers ~output_dir
      ~name:"catalog-dashboard" ~method_:"GET"
      ~url:(Printf.sprintf "http://127.0.0.1:%d/graphql?query=%s" port encoded_query)
      ()
  in
  Alcotest.(check int) "dashboard runtime settings respond" 200
    (require_http_status_from_headers headers);
  let json = parse_json_response_file body in
  Alcotest.(check bool) "dashboard runtimes query has no errors" true
    (Yojson.Safe.Util.member "errors" json = `Null);
  Yojson.Safe.Util.(json |> member "data" |> member "runtimeResolved")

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
      with_cwd (project_root ()) @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
      write_uncatalogued_only_runtime dir;
      let env =
        main_eio_env_overrides
          [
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
            ~diagnostic:"startup-uncatalogued-fixture";
          let dashboard = read_dashboard_runtimes ~output_dir:dir ~port ~session_headers in
          check_no_dashboard_runtime_fallback dashboard))

(* A server that is up on the file [write] leaves, where one of two models has
   no catalog row: its health, its default model as the health and the dashboard
   give it, and its log. *)
let with_server_on_a_partial_catalog ~write judge =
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
      with_cwd (project_root ()) @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
      write ~base_path:dir ~endpoint:(Printf.sprintf "http://127.0.0.1:%d/v1" mock_port);
      let env =
        main_eio_env_overrides
          [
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
          let dashboard = read_dashboard_runtimes ~output_dir:dir ~port ~session_headers in
          judge ~health ~model_runtime ~dashboard ~log:(read_file log_file)))

let check_only_the_catalogued_model_serves ~model_runtime ~dashboard runtime_id =
  let open Yojson.Safe.Util in
  Alcotest.(check string) "catalogued default remains available" "available"
    (model_runtime |> member "status" |> to_string);
  Alcotest.(check (list string)) "dashboard lists only admitted runtime" [ runtime_id ]
    (dashboard |> member "runtimes" |> to_list
     |> List.map (fun row -> row |> member "runtimeId" |> to_string))

let test_main_eio_partial_catalog_excludes_uncatalogued_step () =
  with_server_on_a_partial_catalog
    ~write:
      (write_partial_catalog_runtime
         ~orders:
           {|[runtime.orders.main]
steps = [
  { service = "custom", model = "startup-catalogued-fixture" },
  { service = "custom", model = "startup-uncatalogued-fixture" },
]
|})
    (fun ~health ~model_runtime ~dashboard ~log ->
       check_only_the_catalogued_model_serves ~model_runtime ~dashboard
         "custom.startup-catalogued-fixture";
       let step = "runtime.orders.main.steps.2.model" in
       Alcotest.(check bool) "the log names the uncatalogued step" true
         (String_util.contains_substring log step);
       let degradation = Yojson.Safe.Util.member "runtime_startup_degradation" health in
       Alcotest.(check bool) "the health is degraded" true
         Yojson.Safe.Util.(degradation |> member "degraded" |> to_bool);
       Alcotest.(check (list string)) "and names the step" [ step ]
         Yojson.Safe.Util.(degradation |> member "steps_passed_over"
           |> to_list |> List.map (fun passed -> passed |> member "path" |> to_string)))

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
      with_cwd (project_root ()) @@ fun () ->
      Server_runtime_bootstrap.bootstrap_base_path_config_root ~base_path:dir;
      write_partial_catalog_runtime ~base_path:dir
        ~endpoint:(Printf.sprintf "http://127.0.0.1:%d/v1" mock_port)
        ~orders:
          {|[runtime.orders.main]
steps = [{ service = "custom", model = "startup-uncatalogued-fixture" }]

[runtime.orders.other]
steps = [{ service = "custom", model = "startup-catalogued-fixture" }]
|};
      let env =
        main_eio_env_overrides
          [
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
            ~diagnostic:"startup-uncatalogued-fixture";
          Alcotest.(check bool) "diagnostic names the step of the configured default" true
            (String_util.contains_substring
               Yojson.Safe.Util.(model_runtime |> member "message" |> to_string)
               "runtime.orders.main.steps.1.model");
          let dashboard = read_dashboard_runtimes ~output_dir:dir ~port ~session_headers in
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
              [ "MASC_KEEPER_AUTONOMOUS_ENABLED", "0"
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

let suites =
  [ ( "main process"
    , [ Alcotest.test_case "main_eio serves health before lazy startup"
            `Slow test_main_eio_serves_health_before_lazy_startup
      ; Alcotest.test_case
            "main_eio fresh bootstrap and MCP handshake"
            `Slow test_main_eio_fresh_bootstrap_and_mcp_handshake
      ; Alcotest.test_case
            "main_eio rejects second server on same base path"
            `Slow test_main_eio_rejects_same_base_path_on_second_server
      ; Alcotest.test_case
            "main_eio stops when its port cannot be announced"
            `Slow (main_eio_stops_when_its_port_cannot_be_announced ~serving_domain:false)
      ; Alcotest.test_case
            "main_eio stops when its port cannot be announced, serving domain"
            `Slow (main_eio_stops_when_its_port_cannot_be_announced ~serving_domain:true)
      ; Alcotest.test_case
            "port announcement refusal reaches stderr while console mirror is stalled"
            `Quick test_port_announcement_refusal_reaches_stderr_when_console_mirror_stalled
      ; Alcotest.test_case
            "main_eio partial catalog excludes uncatalogued step"
            `Slow
            test_main_eio_partial_catalog_excludes_uncatalogued_step
      ; Alcotest.test_case
            "main_eio uncatalogued default never selects catalogued alternative"
            `Slow
            test_main_eio_uncatalogued_default_never_selects_catalogued_alternative
      ; Alcotest.test_case
            "main_eio starts with an unsynced config root"
            `Slow
            test_main_eio_starts_with_an_unsynced_config_root
      ; Alcotest.test_case
            "main_eio uncatalogued runtime serves setup without fallback"
            `Slow
            test_main_eio_uncatalogued_runtime_serves_setup_without_fallback
      ; Alcotest.test_case
            "main_eio start does not record default without flag"
            `Slow
            test_main_eio_start_does_not_record_default_without_flag
      ; Alcotest.test_case
            "main_eio start records default with flag"
            `Slow
            test_main_eio_start_records_default_with_flag
      ; Alcotest.test_case
            "main_eio failed start preserves default"
            `Slow
            test_main_eio_failed_start_preserves_default
      ; Alcotest.test_case
            "main_eio start refuses a host that is not an address"
            `Slow
            test_main_eio_start_refuses_a_host_that_is_not_an_address
      ] )
  ]
