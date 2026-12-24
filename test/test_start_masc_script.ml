open Alcotest

let source_root () =
  match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root -> root
  | None -> Sys.getcwd ()

let source_file path = Filename.concat (source_root ()) path

let script_path () =
  source_file "start-masc.sh"

let quote = Filename.quote

let read_file path =
  In_channel.with_open_bin path In_channel.input_all

let canonical_path path =
  try Unix.realpath path with _ -> path

let write_file path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let write_executable path content =
  write_file path content;
  Unix.chmod path 0o755

let rec mkdir_p path =
  if path = "" || path = "." || path = "/" then
    ()
  else if Sys.file_exists path then
    ()
  else begin
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o755
  end

let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path
      |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path
    end else
      Sys.remove path

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)

let scrubbed_env_names =
    [
      "MASC_KEEPER_AUTONOMOUS_ENABLED";
      "MASC_HTTP_PORT";
      "MASC_HOST";
    ]

let env_array overrides =
  let overrides =
    if List.mem_assoc "MASC_ALLOW_PORT_REUSE" overrides then overrides
    else ("MASC_ALLOW_PORT_REUSE", "1") :: overrides
  in
  let env = Hashtbl.create 64 in
  Unix.environment ()
  |> Array.iter (fun binding ->
         match String.index_opt binding '=' with
         | Some index ->
             let key = String.sub binding 0 index in
             if not (List.mem key scrubbed_env_names) then
               Hashtbl.replace env key
                 (String.sub binding (index + 1)
                    (String.length binding - index - 1))
         | None -> ());
  List.iter (fun (key, value) -> Hashtbl.replace env key value) overrides;
  Hashtbl.fold
    (fun key value acc -> Printf.sprintf "%s=%s" key value :: acc)
    env []
  |> Array.of_list

let process_exit_code = function
  | Unix.WEXITED code -> code
  | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> 255

let run_process ?(env = []) ~cwd prog argv =
  let out = Filename.temp_file "start-masc-out" ".txt" in
  let err = Filename.temp_file "start-masc-err" ".txt" in
  let out_fd =
    Unix.openfile out [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600
  in
  Fun.protect
    ~finally:(fun () -> Unix.close out_fd)
    (fun () ->
      let err_fd =
        Unix.openfile err [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600
      in
      Fun.protect
        ~finally:(fun () -> Unix.close err_fd)
        (fun () ->
          let original_cwd = Sys.getcwd () in
          let code =
            Fun.protect
              ~finally:(fun () -> Sys.chdir original_cwd)
              (fun () ->
                Sys.chdir cwd;
                let pid =
                  Unix.create_process_env prog argv (env_array env) Unix.stdin
                    out_fd err_fd
                in
                let _, status = Safe_ops.waitpid_nointr pid in
                process_exit_code status)
          in
          let stdout = read_file out in
          let stderr = read_file err in
          Sys.remove out;
          Sys.remove err;
          (code, stdout, stderr)))

let run_script ?env ~cwd script args =
  run_process ?env ~cwd "/bin/bash"
    (Array.of_list ("/bin/bash" :: script :: args))

let copy_script src dst =
  write_executable dst (read_file src)

let make_config_root root =
  let config = Filename.concat root "config" in
  mkdir_p (Filename.concat config "prompts");
  mkdir_p (Filename.concat config "keepers");
  write_file (Filename.concat config "runtime.toml") "# repo runtime seed\n";
  config

let write_fake_eio_exe exe_path ~marker =
  mkdir_p (Filename.dirname exe_path);
  let content =
    Printf.sprintf
      {|
#!/bin/sh
set -eu
capture="${FAKE_CAPTURE_FILE:?}"
{
  printf 'FAKE_EXE_MARKER=%s\n' '%s'
  printf 'PWD=%%s\n' "$(pwd)"
  printf 'MASC_KEEPER_AUTONOMOUS_ENABLED=%%s\n' "${MASC_KEEPER_AUTONOMOUS_ENABLED:-}"
  printf 'ARGS=%%s\n' "$*"
} >"$capture"
exit 0
|} "%s" marker
  in
  write_file exe_path content;
  Unix.chmod exe_path 0o755

let write_dune_local repo_root content =
  let scripts_dir = Filename.concat repo_root "scripts" in
  mkdir_p scripts_dir;
  write_executable (Filename.concat scripts_dir "dune-local.sh") content

(* An executable that is current: Dune has nothing to build for it. *)
let make_fake_eio_exe repo_root =
  let exe_path = Filename.concat repo_root "_build/default/bin/main_eio.exe" in
  write_fake_eio_exe exe_path ~marker:"local";
  write_dune_local repo_root "#!/bin/sh\nexit 0\n"

let write_failing_dashboard_build_helper repo_root marker =
  let scripts_dir = Filename.concat repo_root "scripts" in
  mkdir_p scripts_dir;
  write_executable
    (Filename.concat scripts_dir "build-dashboard-if-needed.sh")
    (Printf.sprintf
       {|
#!/bin/sh
set -eu
echo ran > %s
echo dashboard build failed >&2
exit 17
|}
       (quote marker))

let write_fake_dune_stale_then_success ~path ~state_file ~clean_marker =
  write_executable path
    (Printf.sprintf
       {|
#!/bin/sh
set -eu
state=%s
clean_marker=%s
cmd="${1:-}"
case "$cmd" in
  build)
    count=0
    if [ -f "$state" ]; then
      count="$(cat "$state")"
    fi
    if [ "$count" = "0" ]; then
      echo 1 > "$state"
      echo "Error: Files lib/.masc.objs/native/masc__Keeper_context_core.cmx" >&2
      echo "       and lib/.masc.objs/native/masc__Inference_utils.cmx" >&2
      echo "       make inconsistent assumptions over implementation Agent_core__Streaming" >&2
      exit 1
    fi
    mkdir -p _build/default/bin
    cat > _build/default/bin/main_eio.exe <<'EXE'
#!/bin/sh
set -eu
{
  printf 'FAKE_EXE_MARKER=eio-after-stale-retry\n'
  printf 'PWD=%%s\n' "$(pwd)"
  printf 'ARGS=%%s\n' "$*"
} >"${FAKE_CAPTURE_FILE:?}"
exit 0
EXE
    chmod +x _build/default/bin/main_eio.exe
    echo "fake dune build recovered" >&2
    ;;
  clean)
    echo clean > "$clean_marker"
    rm -rf _build
    ;;
  *)
    echo "unexpected dune command: $*" >&2
    exit 2
    ;;
esac
|}
       (quote state_file) (quote clean_marker))

let write_fake_dune_cache_temp_then_success ~path ~state_file ~clean_marker =
  write_executable path
    (Printf.sprintf
       {|
#!/bin/sh
set -eu
state=%s
clean_marker=%s
cmd="${1:-}"
case "$cmd" in
  build)
    count=0
    if [ -f "$state" ]; then
      count="$(cat "$state")"
    fi
    if [ "$count" = "0" ]; then
      echo 1 > "$state"
      echo "Error:" >&2
      echo "rmdir(/Users/test/.cache/dune/db/temp/dune_6eb519_artifacts): Directory not empty" >&2
      exit 1
    fi
    if [ "${DUNE_CACHE:-}" != "disabled" ]; then
      echo "expected DUNE_CACHE=disabled on cache-temp retry, got ${DUNE_CACHE:-<unset>}" >&2
      exit 3
    fi
    mkdir -p _build/default/bin
    cat > _build/default/bin/main_eio.exe <<'EXE'
#!/bin/sh
set -eu
{
  printf 'FAKE_EXE_MARKER=eio-after-cache-temp-retry\n'
  printf 'PWD=%%s\n' "$(pwd)"
  printf 'ARGS=%%s\n' "$*"
} >"${FAKE_CAPTURE_FILE:?}"
exit 0
EXE
    chmod +x _build/default/bin/main_eio.exe
    echo "fake dune build recovered with cache disabled" >&2
    ;;
  clean)
    echo clean > "$clean_marker"
    ;;
  *)
    echo "unexpected dune command: $*" >&2
    exit 2
    ;;
esac
|}
       (quote state_file) (quote clean_marker))

let write_fake_dune_local ~path ~log_file =
  write_executable path
    (Printf.sprintf
       {|
#!/bin/sh
set -eu
printf 'dune-local %%s DUNE_JOBS=%%s DUNE_CACHE=%%s\n' "$*" "${DUNE_JOBS:-}" "${DUNE_CACHE:-}" >> %s
exec dune "$@"
|}
       (quote log_file))

let make_fake_stdio_eio_exe repo_root =
  let exe_path =
    Filename.concat repo_root "_build/default/bin/main_stdio_eio.exe"
  in
  write_fake_eio_exe exe_path ~marker:"stdio"

(* Exercise the actual shell launcher under a PTY. The selected executable
   records its invocation instead of starting a server. A discoverable TUI
   and default host reproduce the front-door conditions of issue #33600;
   the script must explicitly select the existing [start] command. *)
let test_http_terminal_selects_explicit_server () =
  let fixture = {python|
import errno
import os
from pathlib import Path
import pty
import shutil
import subprocess
import sys
import tempfile

with tempfile.TemporaryDirectory(prefix="masc-start-pty-") as tmp:
    root = Path(tmp).resolve()
    script = root / "start-masc.sh"
    shutil.copyfile(sys.argv[1], script)
    config = root / ".masc/config"
    config.mkdir(parents=True)
    (config / "runtime.toml").write_text("# isolated launch fixture\n")
    commands = root / "commands"
    commands.mkdir()
    capture = root / "argv"
    build = root / "build-attempt"
    tui = root / "tui-attempt"

    def executable(path, content):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
        path.chmod(0o755)

    # Avoid local opam, listener discovery, Git and all build execution.
    for name in ("opam", "lsof", "git"):
        executable(commands / name, "#!/bin/sh\nexit 1\n")
    executable(commands / "dune",
               '#!/bin/sh\ntouch "$BUILD_ATTEMPT"\nexit 99\n')
    executable(root / "scripts/dune-local.sh", "#!/bin/sh\nexit 0\n")
    executable(commands / "masc-tui",
               '#!/bin/sh\ntouch "$TUI_ATTEMPT"\nexit 98\n')
    executable(root / "_build/default/bin/main_eio.exe", '''#!/bin/sh
set -eu
[ -t 0 ] && [ -t 1 ] || exit 97
command -v masc-tui >/dev/null || exit 96
printf '%s\n' "$@" > "$CAPTURE"
''')
    env = {
        "PATH": str(commands) + os.pathsep + os.defpath,
        "MASC_HOST": "127.0.0.1",
        "MASC_SKIP_DASHBOARD_BUILD": "1",
        "CAPTURE": str(capture),
        "BUILD_ATTEMPT": str(build),
        "TUI_ATTEMPT": str(tui),
    }
    master, slave = pty.openpty()
    try:
        # Redirect only stderr to a file; stdin and stdout must stay terminals.
        with (root / "stderr").open("wb") as stderr:
            with subprocess.Popen(
                ["/bin/bash", str(script), "--http", "--port", "9951",
                 "--base-path", str(root)],
                cwd=root, env=env, stdin=slave, stdout=slave, stderr=stderr,
            ) as process:
                os.close(slave)
                slave = None
                while True:
                    try:
                        if not os.read(master, 65536):
                            break
                    except OSError as error:
                        if error.errno != errno.EIO:
                            raise
                        break
                code = process.wait()
        assert code == 0, (code, (root / "stderr").read_text())
        assert not build.exists(), "the launch fixture attempted a build"
        assert not tui.exists(), "the launch fixture opened the TUI"
        assert capture.read_text().splitlines() == [
            "start", "--host=127.0.0.1", "--port=9951", "--base-path=" + str(root)
        ], "HTTP launch must explicitly select the server on a terminal"
    finally:
        if slave is not None:
            os.close(slave)
        os.close(master)
print("PTY HTTP launch selected start; no server, TUI or build executed")
|python} in
  let code, stdout, stderr =
    run_process ~cwd:(source_root ()) "/usr/bin/env"
      [| "env"; "python3"; "-c"; fixture; script_path () |]
  in
  if code <> 0 then
    failf "PTY launch fixture failed (%d)\nstdout:\n%s\nstderr:\n%s"
      code stdout stderr

let test_explicit_env_overrides_repo_env_files () =
  with_temp_dir "start-masc-script" (fun dir ->
      let script = Filename.concat dir "start-masc.sh" in
      copy_script (script_path ()) script;
      write_file (Filename.concat dir ".env.local")
        "MASC_KEEPER_AUTONOMOUS_ENABLED=0\n";
      make_fake_eio_exe dir;
      let capture = Filename.concat dir "captured-env.txt" in
      let code, stdout, stderr =
        run_script ~cwd:dir script
          ~env:
            [
              ("FAKE_CAPTURE_FILE", capture);
              ("MASC_KEEPER_AUTONOMOUS_ENABLED", "1");
            ]
          [ "--http"; "--port"; "9955"; "--base-path"; dir ]
      in
      if code <> 0 then
        failf "start script failed (%d)\nstdout:\n%s\nstderr:\n%s" code stdout
          stderr;
      let captured = read_file capture in
      check bool "explicit env wins over env file" true
        (String_util.contains_substring captured "MASC_KEEPER_AUTONOMOUS_ENABLED=1");
      check bool "base path passed as the flag" true
        (String_util.contains_substring captured
           ("--base-path=" ^ canonical_path dir)))

let test_env_file_may_end_with_a_false_condition () =
  with_temp_dir "start-masc-script-false-condition" (fun dir ->
      let script = Filename.concat dir "start-masc.sh" in
      copy_script (script_path ()) script;
      write_file (Filename.concat dir ".env.local")
        "MASC_KEEPER_AUTONOMOUS_ENABLED=0\n[ -n \"$NOT_SET\" ] && SOME_NAME=1\n";
      make_fake_eio_exe dir;
      let capture = Filename.concat dir "captured-false-condition.txt" in
      let code, stdout, stderr =
        run_script ~cwd:dir script
          ~env:[ ("FAKE_CAPTURE_FILE", capture) ]
          [ "--http"; "--port"; "9955"; "--base-path"; dir ]
      in
      if code <> 0 then
        failf "start script failed (%d)\nstdout:\n%s\nstderr:\n%s" code stdout
          stderr;
      check bool "server has the setting of the file" true
        (String_util.contains_substring (read_file capture)
           "MASC_KEEPER_AUTONOMOUS_ENABLED=0"))

let test_broken_env_file_stops_the_start () =
  with_temp_dir "start-masc-script-broken-env" (fun dir ->
      let script = Filename.concat dir "start-masc.sh" in
      copy_script (script_path ()) script;
      make_fake_eio_exe dir;
      let capture = Filename.concat dir "captured-broken-env.txt" in
      let check_stops kind broken_line =
        write_file (Filename.concat dir ".env.local")
          (broken_line ^ "\nMASC_KEEPER_AUTONOMOUS_ENABLED=0\n");
        let code, _stdout, stderr =
          run_script ~cwd:dir script
            ~env:[ ("FAKE_CAPTURE_FILE", capture) ]
            [ "--http"; "--port"; "9955"; "--base-path"; dir ]
        in
        check bool (kind ^ ": start script fails") true (code <> 0);
        check bool (kind ^ ": server is not started without the settings") false
          (Sys.file_exists capture);
        check bool (kind ^ ": stderr names the file") true
          (String_util.contains_substring stderr ".env.local")
      in
      check_stops "a word that is no command" "SOME_NAME=two words";
      check_stops "an open quote" "SOME_NAME=\"two words";
      check_stops "a name the shell cannot expand" "SOME_URL=http://${some.host}/")

let test_config_dir_defaults_to_base_path_config () =
  with_temp_dir "start-masc-script" (fun dir ->
      let script = Filename.concat dir "start-masc.sh" in
      copy_script (script_path ()) script;
      ignore (make_config_root dir);
      make_fake_eio_exe dir;
      let ignored_dir = Filename.concat dir "ignored" in
      mkdir_p (Filename.concat ignored_dir "config/prompts");
      write_file (Filename.concat ignored_dir "config/runtime.toml") "";
      let bootstrapped_config =
        Filename.concat (canonical_path dir) ".masc/config"
      in
      let capture_default = Filename.concat dir "captured-default.txt" in
      let code_default, stdout_default, stderr_default =
        run_script ~cwd:dir script
          ~env:
            [
              ("FAKE_CAPTURE_FILE", capture_default);
              ("HOME", ignored_dir);
            ]
          [ "--http"; "--port"; "9956"; "--base-path"; dir ]
      in
      if code_default <> 0 then
        failf "start script failed (%d)\nstdout:\n%s\nstderr:\n%s"
          code_default stdout_default stderr_default;
      check bool "base path config bootstrapped" true
        (Sys.file_exists (Filename.concat bootstrapped_config "runtime.toml")))

let test_bootstraps_base_path_config_from_repo () =
  with_temp_dir "start-masc-script" (fun dir ->
      let script = Filename.concat dir "start-masc.sh" in
      copy_script (script_path ()) script;
      ignore (make_config_root dir);
      make_fake_eio_exe dir;
      let bootstrapped_config =
        Filename.concat (canonical_path dir) ".masc/config"
      in
      let capture = Filename.concat dir "captured-fallback.txt" in
      let code, stdout, stderr =
        run_script ~cwd:dir script
          ~env:
            [
              ("FAKE_CAPTURE_FILE", capture);
              ("HOME", Filename.concat dir "empty-home");
            ]
          [ "--http"; "--port"; "9959"; "--base-path"; dir ]
      in
      if code <> 0 then
        failf "start script failed (%d)\nstdout:\n%s\nstderr:\n%s"
          code stdout stderr;
      check bool "repo config copied to base path config" true
        (Sys.file_exists (Filename.concat bootstrapped_config "runtime.toml")))

let test_default_base_path_requires_explicit_base_path () =
  with_temp_dir "start-masc-script-no-home-default" (fun dir ->
      let script = Filename.concat dir "start-masc.sh" in
      copy_script (script_path ()) script;
      ignore (make_config_root dir);
      make_fake_eio_exe dir;
      let home_dir = Filename.concat dir "home" in
      let home_workspace = Filename.concat home_dir "workspace" in
      mkdir_p home_workspace;
      let capture = Filename.concat dir "captured-no-home-default.txt" in
      let code, stdout, stderr =
        run_script ~cwd:dir script
          ~env:
            [
              ("FAKE_CAPTURE_FILE", capture);
              ("HOME", home_dir);
            ]
          [ "--http"; "--port"; "9969" ]
      in
      check int "start script fails without explicit base path" 2 code;
      check bool "does not invoke server executable" false
        (Sys.file_exists capture);
      check bool "stderr names the flag as the only way" true
        (String_util.contains_substring stderr
           "MASC base path is required; pass --base-path PATH.");
      check bool "stderr rejects HOME inference" true
        (String_util.contains_substring stderr "Refusing to infer a runtime root from HOME");
      ignore stdout)

let test_worktree_prefers_local_build_over_workspace_build () =
  with_temp_dir "start-masc-script" (fun dir ->
      let repo_root = Filename.concat dir "repo-root" in
      let worktree = Filename.concat repo_root ".worktrees/fix-transport" in
      mkdir_p worktree;
      let script = Filename.concat worktree "start-masc.sh" in
      copy_script (script_path ()) script;
      let workspace_exe =
        Filename.concat repo_root "_build/default/masc/bin/main_eio.exe"
      in
      make_fake_eio_exe worktree;
      write_fake_eio_exe workspace_exe ~marker:"workspace";
      let capture = Filename.concat dir "captured-pref.txt" in
      let code, stdout, stderr =
        run_script ~cwd:worktree script
          ~env:
            [
              ("FAKE_CAPTURE_FILE", capture);
            ]
          [ "--http"; "--port"; "9958"; "--base-path"; repo_root ]
      in
      if code <> 0 then
        failf "start script failed (%d)\nstdout:\n%s\nstderr:\n%s" code stdout
          stderr;
      let captured = read_file capture in
      check bool "local build wins in worktree" true
        (String_util.contains_substring captured "FAKE_EXE_MARKER=local"))

let test_explicit_base_path_execs_from_base_path () =
  with_temp_dir "start-masc-script" (fun dir ->
      let parent = Filename.concat dir "parent-root" in
      let repo = Filename.concat parent "workspace/yousleepwhen/masc" in
      let home_dir = Filename.concat dir "empty-home" in
      mkdir_p repo;
      mkdir_p home_dir;
      mkdir_p (Filename.concat parent Common.masc_dirname);
      mkdir_p (Filename.concat repo Common.masc_dirname);
      let script = Filename.concat repo "start-masc.sh" in
      copy_script (script_path ()) script;
      make_fake_eio_exe repo;
      let capture = Filename.concat dir "captured-explicit-cwd.txt" in
      let code, stdout, stderr =
        run_script ~cwd:repo script
          ~env:
            [
              ("FAKE_CAPTURE_FILE", capture);
              ("HOME", home_dir);
            ]
          [ "--http"; "--port"; "9966"; "--base-path"; parent ]
      in
      if code <> 0 then
        failf "start script failed (%d)\nstdout:\n%s\nstderr:\n%s" code stdout
          stderr;
      let captured = read_file capture in
      let expected_root = canonical_path parent in
      check bool "exec cwd matches explicit base path" true
        (String_util.contains_substring captured ("PWD=" ^ expected_root)))

let test_named_folder_is_served_inside_a_git_repository () =
  with_temp_dir "start-masc-script-named-folder" (fun dir ->
      let checkout = Filename.concat dir "checkout" in
      let project = Filename.concat dir "project" in
      let workspace = Filename.concat project "workspace" in
      mkdir_p checkout;
      mkdir_p project;
      let script = Filename.concat checkout "start-masc.sh" in
      copy_script (script_path ()) script;
      make_fake_eio_exe checkout;
      (match
         run_process ~cwd:project "/usr/bin/env"
           [| "env"; "git"; "init"; "-q" |]
       with
       | 0, _, _ -> ()
       | code, _, stderr -> failf "git init failed (%d): %s" code stderr);
      let capture = Filename.concat dir "captured-named-folder.txt" in
      let check_served name base_path =
        let code, stdout, stderr =
          run_script ~cwd:project script
            ~env:[ ("FAKE_CAPTURE_FILE", capture) ]
            [ "--http"; "--port"; "9967"; "--base-path"; base_path ]
        in
        if code <> 0 then
          failf "start script failed (%d)\nstdout:\n%s\nstderr:\n%s" code stdout
            stderr;
        check bool name true
          (String_util.contains_substring (read_file capture)
             ("--base-path=" ^ canonical_path workspace ^ "\n"))
      in
      check_served "a new folder relative to the caller" "workspace";
      check_served "the same folder once it exists" workspace)

let test_stale_dune_artifacts_are_cleaned_and_retried () =
  with_temp_dir "start-masc-script-stale-dune" (fun dir ->
      with_temp_dir "start-masc-stale-dune-fake-bin" (fun fake_bin ->
          let script = Filename.concat dir "start-masc.sh" in
          let scripts_dir = Filename.concat dir "scripts" in
          let dune_state = Filename.concat dir "dune-build-count.txt" in
          let clean_marker = Filename.concat dir "dune-clean-ran.txt" in
          let dune_local_log = Filename.concat dir "dune-local-calls.txt" in
          let capture = Filename.concat dir "captured-stale-dune.txt" in
          copy_script (script_path ()) script;
          ignore (make_config_root dir);
          mkdir_p scripts_dir;
          mkdir_p fake_bin;
          write_executable (Filename.concat fake_bin "opam")
            "#!/bin/sh\nexit 0\n";
          write_fake_dune_stale_then_success
            ~path:(Filename.concat fake_bin "dune")
            ~state_file:dune_state ~clean_marker;
          write_fake_dune_local
            ~path:(Filename.concat scripts_dir "dune-local.sh")
            ~log_file:dune_local_log;
          let code, stdout, stderr =
            run_script ~cwd:dir script
              ~env:
                [
                  ("FAKE_CAPTURE_FILE", capture);
                  ("MASC_DUNE_JOBS", "2");
                  ("PATH", fake_bin ^ ":" ^ Sys.getenv "PATH");
                ]
              [ "--http"; "--port"; "9971"; "--base-path"; dir ]
          in
          if code <> 0 then
            failf "start script failed (%d)\nstdout:\n%s\nstderr:\n%s"
              code stdout stderr;
          let captured = read_file capture in
          check bool "server started from retry-built executable" true
            (String_util.contains_substring captured
               "FAKE_EXE_MARKER=eio-after-stale-retry");
          check bool "dune clean ran before retry" true
            (Sys.file_exists clean_marker);
          let dune_local_calls = read_file dune_local_log in
          check bool "startup build uses dune-local wrapper" true
            (String_util.contains_substring dune_local_calls
               "dune-local build bin/main_eio.exe");
          check bool "startup forwards DUNE_JOBS into wrapper under CI" true
            (String_util.contains_substring dune_local_calls
               "DUNE_JOBS=2");
          check bool "stale cleanup uses dune-local wrapper" true
            (String_util.contains_substring dune_local_calls "dune-local clean");
          check bool "original stale artifact error preserved" true
            (String_util.contains_substring stderr
               "make inconsistent assumptions over implementation Agent_core__Streaming");
          check bool "retry is explained" true
            (String_util.contains_substring stderr
               "Stale Dune artifacts detected while building main_eio.exe");
          check bool "retry output preserved" true
            (String_util.contains_substring stderr "fake dune build recovered")))

let test_dune_cache_temp_error_retries_with_cache_disabled () =
  with_temp_dir "start-masc-script-cache-temp-dune" (fun dir ->
      with_temp_dir "start-masc-cache-temp-fake-bin" (fun fake_bin ->
          let script = Filename.concat dir "start-masc.sh" in
          let scripts_dir = Filename.concat dir "scripts" in
          let dune_state = Filename.concat dir "dune-build-count.txt" in
          let clean_marker = Filename.concat dir "dune-clean-ran.txt" in
          let dune_local_log = Filename.concat dir "dune-local-calls.txt" in
          let capture = Filename.concat dir "captured-cache-temp-dune.txt" in
          copy_script (script_path ()) script;
          ignore (make_config_root dir);
          mkdir_p scripts_dir;
          mkdir_p fake_bin;
          write_executable (Filename.concat fake_bin "opam")
            "#!/bin/sh\nexit 0\n";
          write_fake_dune_cache_temp_then_success
            ~path:(Filename.concat fake_bin "dune")
            ~state_file:dune_state ~clean_marker;
          write_fake_dune_local
            ~path:(Filename.concat scripts_dir "dune-local.sh")
            ~log_file:dune_local_log;
          let code, stdout, stderr =
            run_script ~cwd:dir script
              ~env:
                [
                  ("FAKE_CAPTURE_FILE", capture);
                  ("MASC_DUNE_JOBS", "2");
                  ("PATH", fake_bin ^ ":" ^ Sys.getenv "PATH");
                ]
              [ "--http"; "--port"; "9972"; "--base-path"; dir ]
          in
          if code <> 0 then
            failf "start script failed (%d)\nstdout:\n%s\nstderr:\n%s"
              code stdout stderr;
          let captured = read_file capture in
          check bool "server started from cache-disabled retry executable" true
            (String_util.contains_substring captured
               "FAKE_EXE_MARKER=eio-after-cache-temp-retry");
          check bool "dune clean was not used for cache temp retry" false
            (Sys.file_exists clean_marker);
          let dune_local_calls = read_file dune_local_log in
          check bool "initial startup build used cache default" true
            (String_util.contains_substring dune_local_calls
               "dune-local build bin/main_eio.exe DUNE_JOBS=2 DUNE_CACHE=");
          check bool "retry disabled Dune cache" true
            (String_util.contains_substring dune_local_calls
               "dune-local build bin/main_eio.exe DUNE_JOBS=2 DUNE_CACHE=disabled");
          check bool "original cache temp error preserved" true
            (String_util.contains_substring stderr
               "rmdir(/Users/test/.cache/dune/db/temp/dune_6eb519_artifacts): Directory not empty");
          check bool "cache retry is explained" true
            (String_util.contains_substring stderr
               "Dune cache temp cleanup failed while building main_eio.exe");
          check bool "cache retry output preserved" true
            (String_util.contains_substring stderr
               "fake dune build recovered with cache disabled")))

let test_http_start_runs_what_dune_builds_now () =
  with_temp_dir "start-masc-script-current-build" (fun dir ->
      with_temp_dir "start-masc-current-build-fake-bin" (fun fake_bin ->
          let script = Filename.concat dir "start-masc.sh" in
          let rebuilt = Filename.concat dir "rebuilt.exe" in
          let capture = Filename.concat dir "captured-current-build.txt" in
          copy_script (script_path ()) script;
          make_fake_eio_exe dir;
          write_fake_eio_exe rebuilt ~marker:"rebuilt";
          write_dune_local dir
            (Printf.sprintf
               "#!/bin/sh\nset -eu\n[ \"$*\" = \"build bin/main_eio.exe\" ]\ncp %s _build/default/bin/main_eio.exe\n"
               (quote rebuilt));
          write_executable (Filename.concat fake_bin "dune")
            "#!/bin/sh\nexit 99\n";
          let code, stdout, stderr =
            run_script ~cwd:dir script
              ~env:
                [
                  ("FAKE_CAPTURE_FILE", capture);
                  ("PATH", fake_bin ^ ":" ^ Sys.getenv "PATH");
                ]
              [ "--http"; "--port"; "9968"; "--base-path"; dir ]
          in
          if code <> 0 then
            failf "start script failed (%d)\nstdout:\n%s\nstderr:\n%s"
              code stdout stderr;
          check bool "the executable of this build is started" true
            (String_util.contains_substring (read_file capture)
               "FAKE_EXE_MARKER=rebuilt")))

let test_held_build_lock_stops_the_start () =
  with_temp_dir "start-masc-script-build-lock" (fun dir ->
      with_temp_dir "start-masc-build-lock-fake-bin" (fun fake_bin ->
          let script = Filename.concat dir "start-masc.sh" in
          let lock_dir = Filename.concat dir "masc-build.lock" in
          let capture = Filename.concat dir "captured-stale-lock.txt" in
          copy_script (script_path ()) script;
          ignore (make_config_root dir);
          make_fake_eio_exe dir;
          mkdir_p lock_dir;
          write_file (Filename.concat lock_dir "pid") (string_of_int (Unix.getpid ()));
          mkdir_p fake_bin;
          write_executable (Filename.concat fake_bin "dune")
            "#!/bin/sh\necho 'dune should not run while build lock is held' >&2\nexit 99\n";
          let code, _stdout, stderr =
            run_script ~cwd:dir script
              ~env:
                [
                  ("FAKE_CAPTURE_FILE", capture);
                  ("MASC_BUILD_LOCK_PATH", lock_dir);
                  ("PATH", fake_bin ^ ":" ^ Sys.getenv "PATH");
                ]
              [ "--http"; "--port"; "9972"; "--base-path"; dir ]
          in
          check bool "start script fails while another build holds the lock" true
            (code <> 0);
          check bool "earlier executable is not started" false
            (Sys.file_exists capture);
          check bool "lock holder is reported" true
            (String_util.contains_substring stderr "Another MASC build in progress");
	          check bool "stale executable refusal is explicit" true
	            (String_util.contains_substring stderr
	               "refusing to continue with a stale or missing executable")))

let test_stdio_skips_dashboard_build_and_http_preflight () =
  with_temp_dir "start-masc-script-stdio" (fun dir ->
      let script = Filename.concat dir "start-masc.sh" in
      let scripts_dir = Filename.concat dir "scripts" in
      let fake_bin = Filename.concat dir "fake-bin" in
      let dashboard_marker = Filename.concat dir "dashboard-build-ran.txt" in
      let capture = Filename.concat dir "captured-stdio.txt" in
      copy_script (script_path ()) script;
      ignore (make_config_root dir);
      mkdir_p scripts_dir;
      mkdir_p fake_bin;
      write_executable
        (Filename.concat scripts_dir "build-dashboard-if-needed.sh")
        (Printf.sprintf
           {|
#!/bin/sh
set -eu
echo ran > %s
exit 0
|} (quote dashboard_marker));
      write_executable (Filename.concat fake_bin "lsof")
        {|
#!/bin/sh
echo "4242"
exit 0
|};
      make_fake_stdio_eio_exe dir;
      let code, stdout, stderr =
        run_script ~cwd:dir script
          ~env:
            [
              ("FAKE_CAPTURE_FILE", capture);
              ("PATH", fake_bin ^ ":" ^ Sys.getenv "PATH");
            ]
          [ "--stdio"; "--base-path"; dir ]
      in
      if code <> 0 then
        failf "start script failed (%d)\nstdout:\n%s\nstderr:\n%s" code stdout
          stderr;
      let captured = read_file capture in
      check bool "stdio executable selected without HTTP build" true
        (String_util.contains_substring captured "FAKE_EXE_MARKER=stdio");
      check bool "dashboard helper not invoked in stdio mode" false
        (Sys.file_exists dashboard_marker);
      check bool "stderr explains stdio dashboard skip" true
        (String_util.contains_substring stderr "Skipping SPA build in stdio mode."))

let test_http_dashboard_build_failure_is_non_blocking_by_default () =
  with_temp_dir "start-masc-script-dashboard-nonblocking" (fun dir ->
      let script = Filename.concat dir "start-masc.sh" in
      let dashboard_marker = Filename.concat dir "dashboard-build-ran.txt" in
      let capture = Filename.concat dir "captured-http.txt" in
      copy_script (script_path ()) script;
      ignore (make_config_root dir);
      make_fake_eio_exe dir;
      write_failing_dashboard_build_helper dir dashboard_marker;
      let code, stdout, stderr =
        run_script ~cwd:dir script
          ~env:[ ("FAKE_CAPTURE_FILE", capture) ]
          [ "--http"; "--port"; "9956"; "--base-path"; dir ]
      in
      if code <> 0 then
        failf "start script failed (%d)\nstdout:\n%s\nstderr:\n%s" code stdout
          stderr;
      let captured = read_file capture in
      check bool "HTTP server starts despite dashboard helper failure" true
        (String_util.contains_substring captured "FAKE_EXE_MARKER=local");
      check bool "dashboard build is non-blocking by default" true
        (String_util.contains_substring stderr "Background SPA build started"))

let test_http_dashboard_build_blocking_mode_fails_closed () =
  with_temp_dir "start-masc-script-dashboard-blocking" (fun dir ->
      let script = Filename.concat dir "start-masc.sh" in
      let dashboard_marker = Filename.concat dir "dashboard-build-ran.txt" in
      let capture = Filename.concat dir "captured-http.txt" in
      copy_script (script_path ()) script;
      ignore (make_config_root dir);
      make_fake_eio_exe dir;
      write_failing_dashboard_build_helper dir dashboard_marker;
      let code, _stdout, stderr =
        run_script ~cwd:dir script
          ~env:
            [
              ("FAKE_CAPTURE_FILE", capture);
              ("MASC_DASHBOARD_BUILD_BLOCKING", "1");
            ]
          [ "--http"; "--port"; "9957"; "--base-path"; dir ]
      in
      check bool "blocking dashboard build failure stops startup" true
        (code <> 0);
      check bool "HTTP server is not launched after blocking build failure" false
        (Sys.file_exists capture);
      check bool "blocking dashboard build is explicit in stderr" true
        (String_util.contains_substring stderr "Building SPA before server start");
      check bool "helper failure is surfaced in blocking mode" true
        (String_util.contains_substring stderr "dashboard build failed"))

let test_http_preflight_waits_for_port_to_clear_before_build () =
  with_temp_dir "start-masc-script-port-wait" (fun dir ->
      let script = Filename.concat dir "start-masc.sh" in
      let fake_bin = Filename.concat dir "fake-bin" in
      let lsof_seen = Filename.concat dir "lsof-seen" in
      let capture = Filename.concat dir "captured-port-wait.txt" in
      copy_script (script_path ()) script;
      ignore (make_config_root dir);
      mkdir_p fake_bin;
      write_executable (Filename.concat fake_bin "lsof")
        (Printf.sprintf
           {|
#!/bin/sh
case "$*" in
  *9954*)
    if [ ! -f %s ]; then
      echo "4242"
      : > %s
      exit 0
    fi
    ;;
esac
exit 1
|}
           (quote lsof_seen) (quote lsof_seen));
      make_fake_eio_exe dir;
      let code, stdout, stderr =
        run_script ~cwd:dir script
          ~env:
            [
              ("FAKE_CAPTURE_FILE", capture);
              ("MASC_ALLOW_PORT_REUSE", "0");
              ("MASC_PORT_PREFLIGHT_WAIT_MAX_SEC", "1");
              ("PATH", fake_bin ^ ":" ^ Sys.getenv "PATH");
            ]
          [ "--http"; "--port"; "9954"; "--base-path"; dir ]
      in
      if code <> 0 then
        failf "start script failed (%d)\nstdout:\n%s\nstderr:\n%s" code stdout
          stderr;
      let captured = read_file capture in
      check bool "server started after transient port conflict" true
        (String_util.contains_substring captured "FAKE_EXE_MARKER=local");
      check bool "port was taken when the script first looked" true
        (Sys.file_exists lsof_seen))

(* quickstart.sh with start-masc.sh. The build takes a second, the server only
   leaves a mark, and curl answers whether that mark is there. *)
let test_quickstart_asks_for_readiness_after_the_build () =
  with_temp_dir "quickstart-first-build" (fun dir ->
      let checkout = Filename.concat dir "checkout" in
      let fake_bin = Filename.concat dir "fake-bin" in
      let server = Filename.concat dir "server" in
      let started = Filename.concat dir "started" in
      let asked = Filename.concat dir "asked" in
      let asked_during_build = Filename.concat dir "asked-during-build" in
      let client_env =
        Filename.concat dir "workspace/.masc/config/mcp-client.env"
      in
      let quickstart = Filename.concat checkout "quickstart.sh" in
      mkdir_p (Filename.concat checkout "config");
      mkdir_p fake_bin;
      copy_script (source_file "quickstart.sh") quickstart;
      copy_script (script_path ()) (Filename.concat checkout "start-masc.sh");
      write_file (Filename.concat checkout "config/runtime.toml") "";
      write_dune_local checkout
        (Printf.sprintf
           {|#!/bin/sh
set -eu
exe=_build/default/bin/main_eio.exe
if [ ! -x "$exe" ]; then
  sleep 1
  [ ! -f %s ] || : > %s
  mkdir -p _build/default/bin
  cp %s "$exe"
fi
|}
           (quote asked) (quote asked_during_build) (quote server));
      write_executable server
        (Printf.sprintf
           {|#!/bin/sh
set -eu
case "$1" in
  start)
    : > %s
    tries=0
    while [ ! -f %s ] && [ "$tries" -lt 100 ]; do
      sleep 0.1
      tries=$((tries + 1))
    done
    ;;
  mcp-config)
    echo "export MASC_TOKEN=test"
    ;;
esac
|}
           (quote started) (quote client_env));
      write_executable (Filename.concat fake_bin "curl")
        (Printf.sprintf "#!/bin/sh\n: > %s\n[ -f %s ]\n" (quote asked)
           (quote started));
      write_executable (Filename.concat fake_bin "dune") "#!/bin/sh\nexit 99\n";
      write_executable (Filename.concat fake_bin "opam") "#!/bin/sh\nexit 0\n";
      write_executable (Filename.concat fake_bin "lsof") "#!/bin/sh\nexit 1\n";
      let code, stdout, stderr =
        run_script ~cwd:dir quickstart
          ~env:
            [
              ("HOME", dir);
              ("PATH", fake_bin ^ ":" ^ Sys.getenv "PATH");
              ("MASC_QUICKSTART_HEALTH_TIMEOUT", "20");
            ]
          [ "--no-open"; "--port"; "9973"; "--base-path"; "workspace" ]
      in
      if code <> 0 then
        failf "quickstart failed (%d)\nstdout:\n%s\nstderr:\n%s" code stdout
          stderr;
      check bool "readiness is not asked while the server is built" false
        (Sys.file_exists asked_during_build);
      check bool "client token is written under the caller's folder" true
        (Sys.file_exists client_env))

let () =
  run "start_masc_script"
    [
      ( "script",
        [
          test_case "HTTP terminal selects the explicit server command" `Quick
            test_http_terminal_selects_explicit_server;
          test_case "explicit env overrides repo env files" `Quick
            test_explicit_env_overrides_repo_env_files;
          test_case "env file may end with a false condition" `Quick
            test_env_file_may_end_with_a_false_condition;
          test_case "broken env file stops the start" `Quick
            test_broken_env_file_stops_the_start;
          test_case "config dir defaults to base path config" `Quick
            test_config_dir_defaults_to_base_path_config;
          test_case "bootstraps base path config from repo" `Quick
            test_bootstraps_base_path_config_from_repo;
          test_case "default base path requires explicit base path" `Quick
            test_default_base_path_requires_explicit_base_path;
          test_case "explicit base path execs from base path" `Quick
            test_explicit_base_path_execs_from_base_path;
          test_case "named folder is served inside a Git repository" `Quick
            test_named_folder_is_served_inside_a_git_repository;
          test_case "stale Dune artifacts are cleaned and retried" `Quick
            test_stale_dune_artifacts_are_cleaned_and_retried;
          test_case "Dune cache temp errors retry with cache disabled" `Quick
            test_dune_cache_temp_error_retries_with_cache_disabled;
          test_case "HTTP start runs what Dune builds now" `Quick
            test_http_start_runs_what_dune_builds_now;
          test_case "held build lock stops the start" `Quick
            test_held_build_lock_stops_the_start;
	          test_case "stdio skips dashboard build and HTTP preflight" `Quick
            test_stdio_skips_dashboard_build_and_http_preflight;
          test_case
            "dashboard build failure is non-blocking by default in HTTP mode"
            `Quick
            test_http_dashboard_build_failure_is_non_blocking_by_default;
          test_case
            "dashboard build failure stops startup in explicit blocking mode"
            `Quick test_http_dashboard_build_blocking_mode_fails_closed;
          test_case "HTTP preflight waits for transient port conflict" `Quick
            test_http_preflight_waits_for_port_to_clear_before_build;
          test_case "worktree prefers local build over workspace build" `Quick
            test_worktree_prefers_local_build_over_workspace_build;
          test_case "quickstart asks for readiness after the build" `Quick
            test_quickstart_asks_for_readiness_after_the_build;
        ] );
    ]
