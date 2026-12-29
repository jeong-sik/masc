(* Which machine a Keeper's GitHub device-flow login is written to.

   A stub is the endpoint's shim behind {!Ssh_stand_in}: it reads the framed
   request off stdin, records it under the call it belongs to, and answers with
   the trailer the shim writes. The login case does not answer until the test
   has seen the one-time code arrive through the chunk callback, so a lane that
   only handed over its output after the process ended would fail here on a
   distinct exit code rather than pass quietly. *)

open Alcotest
open Masc

let write_all fd content =
  let bytes = Bytes.unsafe_of_string content in
  let rec loop offset =
    if offset < Bytes.length bytes
    then (
      let wrote = Unix.write fd bytes offset (Bytes.length bytes - offset) in
      loop (offset + wrote))
  in
  loop 0
;;

let read_exact fd length =
  let bytes = Bytes.create length in
  let rec loop offset =
    if offset < length
    then (
      let got = Unix.read fd bytes offset (length - offset) in
      if got = 0 then failwith "ssh stub: truncated frame" else loop (offset + got))
  in
  loop 0;
  Bytes.unsafe_to_string bytes
;;

let save path content =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc content)
;;

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in ic)
    (fun () -> really_input_string ic (in_channel_length ic))
;;

let hostname = "github.com"
let keeper_name = "gh-lane-keeper"
let endpoint_name = "login-box"
let endpoint_remote_root = "/srv/masc/playground"

(* Pinned rather than read back off the endpoint value: this string is the
   contract the endpoint bootstrap installs and the preflight checks. *)
let expected_keeper_root = "/srv/masc/playground/gh-lane-keeper"
let expected_gh_dir = expected_keeper_root ^ "/.config/gh"
let device_code_line = "! First copy your one-time code: C3ED-117C\n"
let probe_login = "octocat"
let frame_path ~dir tag = Filename.concat dir ("frame-" ^ tag)
let observed_path ~dir = Filename.concat dir "device-code-observed"

(* Exit codes the stub mints for its own refusals, so a failure here says
   which contract broke instead of "exit 1". *)
let exit_code_never_streamed = 7
let exit_code_unexpected_argv = 64
let exit_code_preflight_order = 65

let stub_main () =
  let dir = Sys.argv.(2) in
  if Array.mem "--probe" Sys.argv
  then (
    save (Filename.concat dir "endpoint-probed") "ok";
    write_all Unix.stdout
      (Exec_ssh_protocol.render_probe
         { name = "masc-exec-shim"
         ; version = string_of_int Exec_ssh_protocol.protocol_version ^ ".0.0"
         ; capabilities = [ Exec_ssh_protocol.effect_box_capability ]
         ; release = None
         ; source_identity = None
         ; boot_id = None
         } ^ "\n");
    exit 0);
  let header = read_exact Unix.stdin 8 in
  let body_len = Bytes.get_int64_be (Bytes.unsafe_of_string header) 0 |> Int64.to_int in
  let frame = header ^ read_exact Unix.stdin body_len in
  let trailer exit_code =
    Exec_ssh_protocol.render_trailer
      { v = Exec_ssh_protocol.newest
      ; exit = Some exit_code
      ; signal = None
      ; timed_out = false
      ; shim_error = None
      ; observed_syscalls = []
      }
  in
  match Exec_ssh_protocol.decode_request frame with
  | Error error ->
    write_all Unix.stderr ("ssh stub: " ^ error);
    exit 1
  | Ok (request, input) ->
    let record tag = save (frame_path ~dir tag) frame in
    (match request.argv with
     | argv
       when List.equal
              String.equal
              argv
              (Keeper_github_identity.login_argv
                 ~hostname
                 ~scopes:[ Keeper_github_identity.Workflow ])
       ->
       record "login";
       (* stderr, not stdout: measured 2026-09-03, [gh auth login] with no
          terminal writes nothing to stdout and puts the one-time code there.
          It is also the stream the result trailer shares, so this is the one
          a lane can withhold while it waits for a trailer that has not
          arrived. *)
       write_all Unix.stderr device_code_line;
       (* Wait for the code to reach the caller before this process ends. A
          lane that buffered output until exit never creates the file. *)
       let deadline = Unix.gettimeofday () +. 10.0 in
       let rec wait () =
         if Sys.file_exists (observed_path ~dir)
         then write_all Unix.stderr (trailer 0)
         else if Unix.gettimeofday () >= deadline
         then write_all Unix.stderr (trailer exit_code_never_streamed)
         else (
           ignore (Unix.select [] [] [] 0.02);
           wait ())
       in
       wait ()
     | [ "gh"; "--version" ] ->
       record "version";
       if Sys.file_exists (Filename.concat dir "unsupported")
       then write_all Unix.stdout "unrecognized build\n"
       else if Sys.file_exists (Filename.concat dir "legacy")
       then write_all Unix.stdout "gh version 2.105.0 (fixture)\n"
       else write_all Unix.stdout "gh version 2.106.0 (fixture)\n";
       write_all Unix.stderr (trailer 0)
     | [ "env"; "GIT_CONFIG_COUNT=1"; "GIT_CONFIG_KEY_0=credential.helper"; "GIT_CONFIG_VALUE_0="
       ; "gh"; "auth"; "logout"; "--hostname"; host; "--user"; "former" ]
       when String.equal host hostname && Sys.file_exists (Filename.concat dir "legacy") ->
       record "remove-former";
       write_all Unix.stderr (trailer 0)
     | [ "env"; "GIT_CONFIG_COUNT=1"; "GIT_CONFIG_KEY_0=credential.helper"; "GIT_CONFIG_VALUE_0="
       ; "gh"; "auth"; "logout"; "--no-revoke"; "--hostname"; host ] when String.equal host hostname ->
       record "logout";
       if Sys.file_exists (Filename.concat dir "reject-logout")
       then write_all Unix.stderr ("unknown flag" ^ trailer 1)
       else (
         save (Filename.concat dir "removed") "yes";
         write_all Unix.stderr (trailer 0))
     | [ "cmp"; "-s"; path; "-" ] when String.equal path (expected_gh_dir ^ "/hosts.yml") ->
       record "empty-check";
       let removed = Sys.file_exists (Filename.concat dir "removed") in
       write_all Unix.stderr (trailer (if removed && String.equal input "{}\n" then 0 else 1))
     | argv
       when List.equal String.equal argv (Keeper_github_identity.auth_probe_argv ~hostname)
       ->
       record "probe";
       if Sys.file_exists (Filename.concat dir "removed")
       then (write_all Unix.stderr ("no saved login" ^ trailer 4); exit 0);
       if Sys.file_exists (Filename.concat dir "probe-error")
       then (write_all Unix.stderr ("GitHub unavailable" ^ trailer 1); exit 0);
       if Sys.file_exists (Filename.concat dir "fail-transport")
       then (
         (* The host goes away: no trailer, and exit 255, as ssh's own. *)
         write_all Unix.stderr "Connection to fixture.invalid closed by remote host.\n";
         exit 255);
       (* What real gh prints under [--include]: status line, headers, a CRLF
          blank line, then the login [--jq] selected. *)
       let probe_login =
         if Sys.file_exists (Filename.concat dir "changed-login") then "different-account"
         else probe_login in
       write_all
         Unix.stdout
         ("HTTP/2.0 200 OK\r\nX-Oauth-Scopes: repo, workflow\r\n\r\n" ^ probe_login ^ "\n");
       write_all Unix.stderr (trailer 0)
     | [ "test"; "-d"; path ] when String.equal path endpoint_remote_root ->
       record "preflight-endpoint-root";
       write_all Unix.stderr (trailer 0)
     | [ "test"; "-d"; path ]
       when String.equal path expected_keeper_root ->
       record "preflight-keeper-root";
       let root_was_bootstrapped = Sys.file_exists (frame_path ~dir "mkdir-root") in
       write_all Unix.stderr (trailer (if root_was_bootstrapped then 0 else 70))
     | [ "git"; "--version" ] ->
       record "preflight-git";
       let forced_failure = Sys.file_exists (Filename.concat dir "fail-preflight-git") in
       if not forced_failure then write_all Unix.stdout "git version 2.51.0\n";
       write_all Unix.stderr (trailer (if forced_failure then 72 else 0))
     | [ "rg"; "--version" ] ->
       record "preflight-rg";
       write_all Unix.stdout "ripgrep 14.1.1\n";
       write_all Unix.stderr (trailer 0)
     | [ "df"; "-Pk"; _ ] ->
       record "preflight-df";
       write_all Unix.stdout
         "Filesystem 1024-blocks Used Available Capacity Mounted on\n\
          /dev/test 100000000 1 99999999 1% /srv/masc/playground\n";
       write_all Unix.stderr (trailer 0)
     | [ "test"; "-s"; path ] when String.equal path (expected_gh_dir ^ "/hosts.yml") ->
       record "preflight-identity-file";
       if Sys.file_exists (Filename.concat dir "fail-identity-file-transport")
       then (
         (* The endpoint never answers: no trailer, and exit 255, as ssh's own. *)
         write_all Unix.stderr "Connection to fixture.invalid closed by remote host.\n";
         exit 255);
       let login_ran = Sys.file_exists (frame_path ~dir "login") in
       write_all Unix.stderr (trailer (if login_ran then 0 else 1))
     | [ "env"; gh_config; "gh"; "auth"; "status" ]
       when String.equal gh_config ("GH_CONFIG_DIR=" ^ expected_gh_dir) ->
       record "preflight-identity";
       write_all Unix.stderr (trailer 0)
     | [ "mkdir"; "-p"; path ] ->
       record (if String.equal path expected_gh_dir then "mkdir" else "mkdir-root");
       let endpoint_ready =
         String.equal path expected_gh_dir
         || (Sys.file_exists (Filename.concat dir "endpoint-probed")
            && Sys.file_exists (frame_path ~dir "preflight-endpoint-root"))
       in
       write_all Unix.stderr
         (trailer (if endpoint_ready then 0 else exit_code_preflight_order))
     | "chmod" :: mode :: _ ->
       record ("chmod-" ^ mode);
       write_all Unix.stderr (trailer 0)
     | "find" :: rest when List.mem "-exec" rest ->
       record "find-chmod";
       write_all Unix.stderr (trailer 0)
     | "find" :: _ ->
       (* The probe for an entry that exists but is not a regular file. This
          endpoint has none, so it prints nothing and exits 0. *)
       record "find-irregular";
       write_all Unix.stderr (trailer 0)
     | argv ->
       record "unexpected";
       write_all Unix.stderr ("ssh stub: unexpected argv " ^ String.concat " " argv);
       write_all Unix.stderr (trailer exit_code_unexpected_argv));
    exit 0
;;

let shell_quote s = "'" ^ String.concat "'\\''" (String.split_on_char '\'' s) ^ "'"

let temp_dir () =
  let path = Filename.temp_file "masc-gh-login-lane-" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  path
;;

let install_stub ~dir =
  Ssh_stand_in.install
    ~dir
    ~shim:
      (Printf.sprintf
         "#!/bin/sh\nexec %s --ssh-stub %s \"$@\"\n"
         (shell_quote Sys.executable_name)
         (shell_quote dir))
    ()
;;

let write_runtime_toml ~base_path =
  let path = Filename.concat base_path ".masc/config/runtime.toml" in
  Fs_compat.mkdir_p (Filename.dirname path);
  save
    path
    (Exec_ssh_endpoint.to_toml
       Exec_ssh_endpoint.
         { name = endpoint_name
         ; host = "fixture.invalid"
         ; user = "masc"
         ; port = default_port
         ; identity_file = default_identity_file ~name:endpoint_name
         ; known_hosts_file = default_known_hosts_file ~name:endpoint_name
         ; remote_root = endpoint_remote_root
         ; connect_timeout_sec = 1
         ; max_concurrent_sessions = 2
         ; env_allowlist = []
         ; channel = Exec_ssh_endpoint.Shell; tenant = None
         ; private_home = false
         ; allowed_paths = []
         });
  Ssh_stand_in.save_registered_keys ~base_path
;;

let write_keeper_toml ~base_path =
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper_name in
  Fs_compat.mkdir_p (Filename.dirname path);
  save
    path
    (Printf.sprintf
       "[keeper]\n\
        instructions = \"github login lane fixture\"\n\
        sandbox_profile = \"remote_ssh\"\n\
        remote_endpoint = %S\n"
       endpoint_name)
;;

let workspace ~base_path =
  let config = Workspace.default_config base_path in
  (* [local_lane] provisions under an existing keepers root rather than
     creating the workspace, so the fixture has to stand that root up. *)
  Fs_compat.mkdir_p (Workspace.keepers_runtime_dir config);
  config
;;

let meta ~sandbox =
  match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper_name ]) with
  | Ok fixture -> { fixture with Keeper_meta_contract.sandbox_profile = sandbox }
  | Error detail -> fail detail
;;

let with_eio f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
    Eio.Switch.run (fun sw -> Ssh_stand_in.as_server ~sw f))
;;

let with_stub_ssh ~dir f =
  let script = install_stub ~dir in
  Keeper_sandbox_ssh.For_testing.set_ssh_bin_override (Some script);
  Fun.protect
    ~finally:(fun () -> Keeper_sandbox_ssh.For_testing.set_ssh_bin_override None)
    f
;;

let status_testable =
  testable
    (fun fmt -> function
      | Unix.WEXITED code -> Format.fprintf fmt "exit %d" code
      | Unix.WSIGNALED signal -> Format.fprintf fmt "signal %d" signal
      | Unix.WSTOPPED signal -> Format.fprintf fmt "stopped %d" signal)
    ( = )
;;

let contains needle haystack =
  let n = String.length needle
  and h = String.length haystack in
  let rec go i =
    i + n <= h && (String.equal (String.sub haystack i n) needle || go (i + 1))
  in
  go 0
;;

let decoded_request path =
  match Exec_ssh_protocol.decode_request (read_file path) with
  | Ok (request, _stdin) -> request
  | Error error -> fail error
;;

(* A Remote_ssh Keeper with no endpoint is an error, not a host login. Were it
   to fall back, the operator would see a successful login on a directory the
   Keeper's turns never read, and every turn would keep failing the endpoint's
   identity preflight. *)
let test_profile_picks_the_lane () =
  with_eio
  @@ fun () ->
  let base_path = temp_dir () in
  let config = workspace ~base_path in
  (* #36066: the remote lane loads the keeper's declaration before it looks
     for an endpoint. The metas below carry three different profiles under
     one declaration, so it names none; the endpoint stays undeclared, which
     is what the Remote_ssh case asserts. *)
  Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None keeper_name;
  (match
     Keeper_github_login_lane.for_keeper
       ~config
       ~meta:(meta ~sandbox:Keeper_types_profile_sandbox.Docker)
       ~hostname
   with
   (* A lane is opaque closures, so [Ok] cannot be read as "the host one"
      directly. It discriminates here because this base path declares no ssh
      endpoint: had the profile routed to the remote lane, it would have failed
      to resolve one, which is exactly what the Remote_ssh case below asserts. *)
   | Ok _ -> ()
   | Error error -> failf "docker keeper built no lane: %s" error);
  (match
     Keeper_github_login_lane.for_keeper
       ~config
       ~meta:(meta ~sandbox:Keeper_types_profile_sandbox.Micro_vm)
       ~hostname
   with
   | Ok _ -> ()
   | Error error -> failf "micro_vm keeper built no lane: %s" error);
  match
    Keeper_github_login_lane.for_keeper
      ~config
      ~meta:(meta ~sandbox:Keeper_types_profile_sandbox.Remote_ssh)
      ~hostname
  with
  | Ok _ -> fail "a remote_ssh keeper with no endpoint fell back to a host login"
  | Error error ->
    check
      bool
      "the unresolved endpoint is named"
      true
      (String.starts_with ~prefix:"remote_ssh_endpoint_missing:" error)
;;

let test_remote_login_runs_and_is_observed_on_the_endpoint () =
  with_eio
  @@ fun () ->
  Masc_test_deps.with_process_env
    "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC"
    (Some "60")
  @@ fun () ->
  let base_path = temp_dir () in
  let dir = temp_dir () in
  write_runtime_toml ~base_path;
  write_keeper_toml ~base_path;
  with_stub_ssh ~dir
  @@ fun () ->
  let config = workspace ~base_path in
  match
    Keeper_github_login_lane.for_keeper
      ~config
      ~meta:(meta ~sandbox:Keeper_types_profile_sandbox.Remote_ssh)
      ~hostname
  with
  | Error error -> failf "remote lane was not built: %s" error
  | Ok lane ->
    check bool "the endpoint was probed before bootstrap" true
      (Sys.file_exists (Filename.concat dir "endpoint-probed"));
    let endpoint_check = decoded_request (frame_path ~dir "preflight-endpoint-root") in
    check string "endpoint preflight request root" endpoint_remote_root
      endpoint_check.remote_root;
    let root = decoded_request (frame_path ~dir "mkdir-root") in
    check
      (list string)
      "the endpoint bootstrap creates only the Keeper workspace"
      [ "mkdir"; "-p"; expected_keeper_root ]
      root.argv;
    check string "bootstrap request root" endpoint_remote_root root.remote_root;
    let keeper_check = decoded_request (frame_path ~dir "preflight-keeper-root") in
    check
      (list string)
      "the Keeper root is checked only after bootstrap"
      [ "test"; "-d"; expected_keeper_root ]
      keeper_check.argv;
    check bool "login setup does not run payload tool preflight" false
      (Sys.file_exists (frame_path ~dir "preflight-git"));
    let endpoint =
      match Keeper_sandbox_ssh.resolve_endpoint ~base_path ~keeper_name with
      | Error error -> failf "remote endpoint did not resolve: %s" error
      | Ok endpoint ->
        (match Keeper_sandbox_ssh.create ~base_path ~keeper_name ~endpoint () with
         | Error error -> failf "remote endpoint was not built: %s" error
         | Ok endpoint -> endpoint)
    in
    Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
    let preflight_failure = Filename.concat dir "fail-preflight-git" in
    save preflight_failure "fail";
    (match Keeper_sandbox_remote.check_preflight endpoint with
     | Ok () -> fail "the forced preflight failure unexpectedly passed"
     | Error failure ->
       check bool "the payload preflight reports the missing git" true
         (contains "remote_git_unavailable:" (Keeper_sandbox_remote.preflight_failure_text failure)));
    check
      (list string)
      "the lane creates the endpoint's gh directory before logging in"
      [ "mkdir"; "-p"; expected_gh_dir ]
      (decoded_request (frame_path ~dir "mkdir")).argv;
    let mkdir = decoded_request (frame_path ~dir "mkdir") in
    check string "ordinary request root" expected_keeper_root
      mkdir.remote_root;
    check string "ordinary cwd" mkdir.remote_root mkdir.cwd;
    let streamed = Buffer.create 128 in
    let status, _stdout, _stderr =
      lane.Keeper_github_identity.run_login
        ~scopes:[ Keeper_github_identity.Workflow ]
        ~on_stdout_chunk:(fun _chunk -> ())
        ~on_stderr_chunk:(fun chunk ->
          Buffer.add_string streamed chunk;
          if contains "one-time code" (Buffer.contents streamed)
          then save (observed_path ~dir) "seen")
    in
    check status_testable "the endpoint login exited 0" (Unix.WEXITED 0) status;
    check
      bool
      "the one-time code reached the caller before the process ended"
      true
      (contains "C3ED-117C" (Buffer.contents streamed));
    let login = decoded_request (frame_path ~dir "login") in
    check
      (list string)
      "the endpoint runs masc's own login argv, with the chosen scope"
      (Keeper_github_identity.login_argv
         ~hostname
         ~scopes:[ Keeper_github_identity.Workflow ])
      login.argv;
    check
      bool
      "the login sees the endpoint's gh config directory"
      true
      (List.exists
         (fun (name, value) ->
           String.equal name "GH_CONFIG_DIR" && String.equal value expected_gh_dir)
         login.env);
    check
      bool
      "no GitHub token is projected onto the endpoint"
      false
      (List.exists (fun (name, _value) -> String.equal name "GH_TOKEN") login.env);
    (match lane.Keeper_github_identity.secure_after_login () with
     | Error error -> failf "securing the endpoint identity failed: %s" error
     | Ok () ->
       (* Both names the host lane secures, and only regular files, so an
          absent one is nothing to do rather than a failed login. *)
       check
         (list string)
         "the identity files are narrowed on the endpoint"
         [ "find"
         ; expected_gh_dir
         ; "-maxdepth"
         ; "1"
         ; "("
         ; "-name"
         ; "hosts.yml"
         ; "-o"
         ; "-name"
         ; "config.yml"
         ; ")"
         ; "-type"
         ; "f"
         ; "-exec"
         ; "chmod"
         ; "0600"
         ; "{}"
         ; "+"
         ]
         (decoded_request (frame_path ~dir "find-chmod")).argv);
    (match lane.Keeper_github_identity.observe_after_login () with
     | Error error -> failf "observing the endpoint identity failed: %s" error
     | Ok observation ->
       check
         string
         "the observation names the endpoint directory"
         expected_gh_dir
         observation.Keeper_github_identity.config_dir;
       check
         (option string)
         "stored identity is the endpoint's"
         (Some probe_login)
         observation.Keeper_github_identity.stored.Keeper_github_identity.login;
       check
         (option string)
         "effective is that same reading, not a second probe"
         (Some probe_login)
         observation.Keeper_github_identity.effective.Keeper_github_identity.login;
       check
         (list string)
         "no projected token names on an endpoint"
         []
         observation.Keeper_github_identity.projected_token_env_names;
       check
         string
         "the probe is explicitly endpoint-scoped"
         "endpoint_process_only"
       (match observation.Keeper_github_identity.effective_probe_scope with
          | `Host_process_credential_only -> "host_process_credential_only"
          | `Endpoint_process_only -> "endpoint_process_only"));
    Sys.remove preflight_failure;
    (match Keeper_sandbox_remote.check_preflight endpoint with
     | Ok () -> fail "login discarded the cached workspace refusal"
     | Error failure ->
       check bool "login preserves the workspace readiness cache" true
         (contains "remote_git_unavailable:" (Keeper_sandbox_remote.preflight_failure_text failure)));
    check (result unit string) "the repaired workspace passes a fresh check" (Ok ())
      (Keeper_sandbox_remote.check_preflight ~force:true endpoint
       |> Result.map_error Keeper_sandbox_remote.preflight_failure_text);
    let git_check = decoded_request (frame_path ~dir "preflight-git") in
    check string "payload preflight checks the Keeper workspace"
      expected_keeper_root
      git_check.remote_root;
    check bool "payload preflight does not look for a login" false
      (Sys.file_exists (frame_path ~dir "preflight-identity-file"))
;;

(* The Keeper Identity panel reads status through [observe]. For a Remote_ssh Keeper the
   login lives on the endpoint, so a host read answered "not configured" right
   after a successful login. The read has to be the endpoint's probe, and it
   must not create anything there: the directories are the login's to make. *)
let test_remote_observe_reads_the_endpoint_and_writes_nothing () =
  with_eio
  @@ fun () ->
  let base_path = temp_dir () in
  let dir = temp_dir () in
  write_runtime_toml ~base_path;
  write_keeper_toml ~base_path;
  with_stub_ssh ~dir
  @@ fun () ->
  let config = workspace ~base_path in
  (match
     Keeper_github_login_lane.observe
       ~config
       ~meta:(meta ~sandbox:Keeper_types_profile_sandbox.Remote_ssh)
       ~hostname
   with
   | Error error -> failf "observing the endpoint identity failed: %s" error
   | Ok observation ->
     check
       string
       "the observation names the endpoint directory"
       expected_gh_dir
       observation.Keeper_github_identity.config_dir;
     check
       (option string)
       "stored identity is the endpoint's login"
       (Some probe_login)
       observation.Keeper_github_identity.stored.Keeper_github_identity.login;
     check
       (option (list string))
       "the endpoint probe reads the token's scopes"
       (Some [ "repo"; "workflow" ])
       observation.Keeper_github_identity.stored.Keeper_github_identity.scopes;
     check
       string
       "the probe is endpoint-scoped"
       "endpoint_process_only"
       (match observation.Keeper_github_identity.effective_probe_scope with
        | `Host_process_credential_only -> "host_process_credential_only"
        | `Endpoint_process_only -> "endpoint_process_only"));
  check
    (list string)
    "the endpoint ran masc's probe argv"
    (Keeper_github_identity.auth_probe_argv ~hostname)
    (decoded_request (frame_path ~dir "probe")).argv;
  List.iter
    (fun tag ->
      check bool ("a status read ran no " ^ tag) false
        (Sys.file_exists (frame_path ~dir tag)))
    [ "mkdir"; "mkdir-root"; "chmod-0700"; "login" ];
  check bool "no host identity directory was created" false
    (Sys.file_exists (Keeper_github_identity.config_dir ~config ~keeper_name))
;;

let test_logout_stays_on_endpoint () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let dir = temp_dir () in
  write_runtime_toml ~base_path;
  write_keeper_toml ~base_path;
  with_stub_ssh ~dir @@ fun () ->
  let config = workspace ~base_path in
  let meta = meta ~sandbox:Keeper_types_profile_sandbox.Remote_ssh in
  let logout ?user () = Keeper_github_login_lane.logout ~config ~meta ~hostname ~user in
  let unsupported = Filename.concat dir "unsupported" in
  save unsupported "yes";
  check bool "unknown version fails closed" true (Result.is_error (logout ()));
  check bool "unknown version did not try logout" false (Sys.file_exists (frame_path ~dir "logout"));
  Sys.remove unsupported;
  let refused = Filename.concat dir "reject-logout" in
  save refused "yes";
  check bool "logout itself failed" true (Result.is_error (logout ()));
  check bool "no second command without the flag" false
    (Sys.file_exists (frame_path ~dir "unexpected"));
  check bool "no success probe after a refusal" false
    (Sys.file_exists (frame_path ~dir "probe"));
  Sys.remove refused;
  let legacy = Filename.concat dir "legacy" in
  save legacy "yes";
  let offline = Filename.concat dir "fail-transport" in
  save offline "yes";
  (match logout ~user:"former" () with
   | Ok _ -> fail "lost observation reported a checked status"
   | Error _ ->
     check bool "the removal completed before the status read failed" true
       (Sys.file_exists (frame_path ~dir "remove-former")));
  Sys.remove offline;
  let api_down = Filename.concat dir "probe-error" in
  save api_down "yes";
  check int "a completed SSH request with a failed API probe needs operator attention" 1
    (Keeper_github_identity.run_cli_status ~observe:(fun () -> logout ~user:"former" ()));
  let empty_check = frame_path ~dir "empty-check" in
  check bool "checked whether any login remained on the endpoint" true (Sys.file_exists empty_check);
  Sys.remove api_down;
  Sys.remove empty_check;
  Sys.remove (frame_path ~dir "remove-former");
  (match logout ~user:"former" () with
   | Error detail -> fail detail
   | Ok observed ->
     check (option string) "the other account stays signed in" (Some probe_login) observed.stored.login);
  check bool "legacy CLI removed just the selected user" true
    (Sys.file_exists (frame_path ~dir "remove-former"));
  Sys.remove legacy;
  (match logout () with
   | Error detail -> fail detail
   | Ok observed ->
     check string "same endpoint directory" expected_gh_dir observed.config_dir;
     check bool "the next probe observes the removal" false observed.stored.authenticated);
  check bool "endpoint received the logout" true (Sys.file_exists (frame_path ~dir "logout"));
  check bool "the last login left a confirmed empty mapping" true (Sys.file_exists empty_check);
  check bool "no host fallback" false
    (Sys.file_exists (Keeper_github_identity.config_dir ~config ~keeper_name));
  List.iter (fun tag ->
    check bool ("no bootstrap " ^ tag) false (Sys.file_exists (frame_path ~dir tag)))
    [ "mkdir"; "mkdir-root"; "login" ]
;;

(* A probe that never reached the endpoint is not a logged-out endpoint. Read
   as an exit status it became "unauthenticated", and the tab told an operator
   with a working login to log in again. *)
let test_remote_observe_names_an_unreachable_endpoint () =
  with_eio
  @@ fun () ->
  let base_path = temp_dir () in
  let dir = temp_dir () in
  write_runtime_toml ~base_path;
  write_keeper_toml ~base_path;
  save (Filename.concat dir "fail-transport") "fail";
  with_stub_ssh ~dir
  @@ fun () ->
  let config = workspace ~base_path in
  match
    Keeper_github_login_lane.observe
      ~config
      ~meta:(meta ~sandbox:Keeper_types_profile_sandbox.Remote_ssh)
      ~hostname
  with
  | Ok _ -> fail "an unreachable endpoint was read as an identity"
  | Error error ->
    check bool "the probe was attempted" true (Sys.file_exists (frame_path ~dir "probe"));
    check
      bool
      "the refusal names the unreachable endpoint"
      true
      (String.starts_with ~prefix:"remote_ssh_github_endpoint_unreachable: endpoint " error)
;;

(* A Keeper with no meta declares no endpoint, so the only place its login can
   be is this host, and the token read goes there as it always has. *)

(* The identity preflight is skipped only when the endpoint answered that
   it holds no login. A probe that never reached it cannot say so (#38890):
   before, the transport failure read as [test]'s exit 1 and the preflight
   was skipped with the keeper left identity-blind. *)
let test_an_unanswered_login_probe_does_not_skip_identity () =
  with_eio
  @@ fun () ->
  let base_path = temp_dir () in
  let dir = temp_dir () in
  write_runtime_toml ~base_path;
  write_keeper_toml ~base_path;
  with_stub_ssh ~dir
  @@ fun () ->
  let config = workspace ~base_path in
  (match
     Keeper_github_login_lane.for_keeper
       ~config
       ~meta:(meta ~sandbox:Keeper_types_profile_sandbox.Remote_ssh)
       ~hostname
   with
   | Error error -> failf "remote lane was not built: %s" error
   | Ok _ -> ());
  let endpoint =
    match Keeper_sandbox_ssh.resolve_endpoint ~base_path ~keeper_name with
    | Error error -> failf "remote endpoint did not resolve: %s" error
    | Ok endpoint ->
      (match Keeper_sandbox_ssh.create ~base_path ~keeper_name ~endpoint () with
       | Error error -> failf "remote endpoint was not built: %s" error
       | Ok endpoint -> endpoint)
  in
  let identity_ran () = Sys.file_exists (frame_path ~dir "preflight-identity") in
  check (result unit string) "admission passes without a configured login" (Ok ())
    (Keeper_sandbox_remote.check_admission_preflight endpoint);
  check bool "an endpoint that answered 'no login' skips the identity preflight" false
    (identity_ran ());
  save (Filename.concat dir "fail-identity-file-transport") "fail";
  check (result unit string) "admission falls back to checking the login" (Ok ())
    (Keeper_sandbox_remote.check_admission_preflight endpoint);
  check bool "an endpoint that did not answer does not" true (identity_ran ())
;;

let test_stored_token_without_meta_reads_the_host () =
  with_eio
  @@ fun () ->
  let base_path = temp_dir () in
  let config = workspace ~base_path in
  let config_dir =
    match Keeper_github_identity.ensure_config_dir ~config ~keeper_name with
    | Error error -> failf "gh config dir: %s" error
    | Ok path -> path
  in
  let hosts = Filename.concat config_dir "hosts.yml" in
  save hosts "github.com:\n  oauth_token: gho_host\n";
  Unix.chmod hosts 0o600;
  match Keeper_github_login_lane.credential ~config ~keeper_name ~hostname with
  | Ok (Keeper_github_login_lane.Host_token token) ->
    check string "the host login is read" "gho_host" token
  | Ok (Keeper_github_login_lane.Endpoint_login _) ->
    fail "a Keeper with no meta was sent to an endpoint"
  | Error error ->
    failf
      "a Keeper with no meta was refused: %s"
      (Keeper_github_login_lane.credential_error_to_string error)
;;

(* A Remote_ssh Keeper's gh login lives on its endpoint, so its credential is
   that endpoint and not a token read on this host. *)
let test_a_remote_keeper_credential_is_its_endpoint_login () =
  with_eio
  @@ fun () ->
  let base_path = temp_dir () in
  write_runtime_toml ~base_path;
  write_keeper_toml ~base_path;
  let config = workspace ~base_path in
  (match
     Keeper_meta_store.replace_snapshot
       config
       (meta ~sandbox:Keeper_types_profile_sandbox.Remote_ssh)
   with
   | Ok () -> ()
   | Error detail -> failf "keeper meta persistence failed: %s" detail);
  let dir = temp_dir () in
  with_stub_ssh ~dir
  @@ fun () ->
  match Keeper_github_login_lane.credential ~config ~keeper_name ~hostname with
  | Ok (Keeper_github_login_lane.Endpoint_login endpoint) ->
    let bind ~host ~login =
      Keeper_github_login_lane.bind_endpoint_login ~config ~expected:{ host; login } endpoint
    in
    check bool "a different declared host cannot be selected" true
      (Option.is_none (bind ~host:"another.invalid" ~login:probe_login));
    check bool "a different account cannot be selected" true
      (Option.is_none (bind ~host:hostname ~login:"not-the-observed-user"));
    let still_bound = match bind ~host:hostname ~login:probe_login with
      | None -> fail "the observed account should bind"
      | Some (_, current) -> current in
    (match Keeper_github_login_lane.watch_endpoint_login ~config endpoint with
     | None -> fail "expected a read-only GitHub observation"
     | Some current ->
       check bool "same resolved endpoint and login" true (current ());
       let changed = Filename.concat dir "changed-login" in
       save changed "yes";
       check bool "a changed account cannot publish a listing" false (still_bound ());
       check bool "login changed on the same endpoint" false (current ());
       Sys.remove changed;
       check bool "original login observed again" true (current ());
       save (Filename.concat dir "fail-transport") "yes";
       check bool "unreachable endpoint" false (current ()))
  | Ok (Keeper_github_login_lane.Host_token _) ->
    fail "a Remote_ssh Keeper's token was read on this host"
  | Error error ->
    failf
      "a Remote_ssh Keeper with a declared endpoint was refused: %s"
      (Keeper_github_login_lane.credential_error_to_string error)
;;

let () =
  if Array.length Sys.argv > 1 && String.equal Sys.argv.(1) "--ssh-stub"
  then stub_main ()
  else
    run
      "keeper_github_login_lane"
      [ ( "lane"
        , [ test_case "sandbox profile picks the lane" `Quick test_profile_picks_the_lane
          ; test_case
              "remote login runs and is observed on the endpoint"
              `Quick
              test_remote_login_runs_and_is_observed_on_the_endpoint
          ; test_case
              "remote observe reads the endpoint and writes nothing"
              `Quick
              test_remote_observe_reads_the_endpoint_and_writes_nothing
          ; test_case "logout uses only the endpoint and never revokes" `Quick
              test_logout_stays_on_endpoint
          ; test_case
              "remote observe names an unreachable endpoint"
              `Quick
              test_remote_observe_names_an_unreachable_endpoint
          ; test_case
              "stored token without meta reads the host"
              `Quick
              test_stored_token_without_meta_reads_the_host
          ; test_case
              "a remote keeper's credential is its endpoint login"
              `Quick
              test_a_remote_keeper_credential_is_its_endpoint_login
          ; test_case
              "an unanswered login probe does not skip identity"
              `Quick
              test_an_unanswered_login_probe_does_not_skip_identity
          ] )
      ]
;;
