module Github = Keeper_github_identity
module Secret_projection = Keeper_secret_projection

let process_status_to_string = function
  | Unix.WEXITED n -> Printf.sprintf "WEXITED %d" n
  | Unix.WSIGNALED n -> Printf.sprintf "WSIGNALED %d" n
  | Unix.WSTOPPED n -> Printf.sprintf "WSTOPPED %d" n
;;

let process_status_testable =
  Alcotest.testable
    (fun fmt s -> Format.pp_print_string fmt (process_status_to_string s))
    (fun a b -> a = b)
;;

let rec mkdir_p path =
  if Sys.file_exists path
  then ()
  else begin
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o700
  end
;;

let write_file path content =
  mkdir_p (Filename.dirname path);
  let channel = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr channel)
    (fun () -> output_string channel content)
;;

let read_file path =
  let channel = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr channel)
    (fun () -> In_channel.input_all channel)
;;

let with_temp_base run =
  let base_path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-keeper-github-%d-%.0f" (Unix.getpid ()) (Unix.gettimeofday () *. 1_000_000.))
  in
  mkdir_p base_path;
  mkdir_p (Common.keepers_runtime_dir_of_base ~base_path);
  let config = Workspace.default_config base_path in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () -> run base_path config)
;;

let env_value name env =
  let prefix = name ^ "=" in
  Array.to_list env
  |> List.find_map (fun entry ->
    if String.starts_with ~prefix entry
    then Some (String.sub entry (String.length prefix) (String.length entry - String.length prefix))
    else None)
;;

let test_pure_environment_contract () =
  let input =
    [| "PATH=/bin"
     ; "GH_CONFIG_DIR=/host/default"
     ; "GH_TOKEN=one"
     ; "GITHUB_TOKEN=two"
     ; "GH_ENTERPRISE_TOKEN=three"
     ; "GITHUB_ENTERPRISE_TOKEN=four"
     ; "KEEP=value"
    |]
  in
  let configured = Github.overlay_config_env ~config_dir:"/keeper/github" input in
  Alcotest.(check (option string)) "keeper config wins" (Some "/keeper/github")
    (env_value "GH_CONFIG_DIR" configured);
  Alcotest.(check (option string)) "unrelated env preserved" (Some "value")
    (env_value "KEEP" configured);
  Alcotest.(check (list string)) "projected token names are exact"
    [ "GH_TOKEN"; "GITHUB_TOKEN"; "GH_ENTERPRISE_TOKEN"; "GITHUB_ENTERPRISE_TOKEN" ]
    (Github.projected_token_env_names configured)
;;

let fake_gh_script =
  {|#!/bin/sh
set -eu
if [ -n "${KEEP_SECRET-}" ]; then
  echo "unrelated Keeper secret leaked into GitHub CLI" >&2
  exit 42
fi
case "${1-}:${2-}" in
  --version:) echo "gh version 2.106.0 (2026-11-25)" ;;
  auth:logout)
    [ "$3" = "--no-revoke" ] && [ "$4" = "--hostname" ] && [ "$5" = "github.com" ] || exit 63
    [ "$GIT_CONFIG_KEY_0" = credential.helper ] && [ "$GIT_CONFIG_VALUE_0" = "" ] || exit 62
    if [ "${6-}" = "--user" ] && [ "${7-}" = "former" ]; then
      printf '%s\n' "removed" > "$GH_CONFIG_DIR/former-removed"
      exit 0
    fi
    printf '{}\n' > "$GH_CONFIG_DIR/hosts.yml"
    rm "$GH_CONFIG_DIR/stored-login"
    ;;
  auth:login)
    if [ -n "${GH_TOKEN-}${GITHUB_TOKEN-}${GH_ENTERPRISE_TOKEN-}${GITHUB_ENTERPRISE_TOKEN-}" ]; then
      echo "token leaked into login" >&2
      exit 41
    fi
    printf '%s\n' "$@" > "$GH_CONFIG_DIR/login-args"
    for arg in "$@"; do
      if [ "$arg" = "--with-token" ]; then
        cat > "$GH_CONFIG_DIR/received-token"
      fi
    done
    printf '%s\n' "stored-user" > "$GH_CONFIG_DIR/stored-login"
    printf '%s\n' "github.com:" "  user: stored-user" "  oauth_token: fixture-token" > "$GH_CONFIG_DIR/hosts.yml"
    ;;
  api:--hostname)
    if [ -f "$GH_CONFIG_DIR/probe-error" ]; then
      echo "GitHub unavailable" >&2
      exit 1
    fi
    # [--include] puts the status line and headers first, as real gh does.
    # The projected token answers like a fine-grained PAT: no scopes header.
    if [ -n "${GH_TOKEN-}" ]; then
      printf 'HTTP/2.0 200 OK\r\nContent-Type: application/json\r\n\r\n%s\n' "token-user"
    elif [ -f "$GH_CONFIG_DIR/stored-login" ]; then
      printf 'HTTP/2.0 200 OK\r\nX-Oauth-Scopes: gist, read:org, repo, workflow\r\n\r\n'
      cat "$GH_CONFIG_DIR/stored-login"
    else
      echo "not authenticated" >&2
      exit 4
    fi
    ;;
  *)
    echo "unexpected fake gh argv: $*" >&2
    exit 64
    ;;
esac
|}
;;

let test_fake_gh_login_and_effective_identity () =
  with_temp_base @@ fun base_path config ->
  let keeper_name = "github-test-keeper" in
  let fake_bin = Filename.concat base_path "fake-bin" in
  let fake_gh = Filename.concat fake_bin "gh" in
  write_file fake_gh fake_gh_script;
  Unix.chmod fake_gh 0o700;
  let secret_root = Secret_projection.secret_root ~base_path ~keeper_name in
  write_file (Filename.concat (Filename.concat secret_root "env") "GH_TOKEN") "projected-token\n";
  write_file
    (Filename.concat (Filename.concat secret_root "env") "KEEP_SECRET")
    "must-not-reach-github-cli\n";
  write_file
    (Filename.concat (Filename.concat secret_root "env") "PATH")
    "/keeper-controlled-path-must-not-run-gh\n";
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (fake_bin ^ ":" ^ previous_path);
  Fun.protect
    ~finally:(fun () -> Unix.putenv "PATH" previous_path)
    (fun () ->
       (match Github.local_lane ~config ~keeper_name ~hostname:"github.com" with
        | Error message -> Alcotest.fail message
        | Ok lane ->
          Alcotest.(check int) "a projected account masks the new login" 1
            (Github.run_cli_login ~lane ~scopes:[]));
       let keeper_config = Github.config_dir ~config ~keeper_name in
       let login_args = read_file (Filename.concat keeper_config "login-args") in
       Alcotest.(check bool) "web login argv reached fake gh" true
         (String.contains login_args '\n'
          && String.ends_with ~suffix:"--insecure-storage\n" login_args);
       match Github.observe ~config ~keeper_name ~hostname:"github.com" with
       | Error message -> Alcotest.fail message
       | Ok observation ->
         Alcotest.(check (option string)) "stored identity uses Keeper config"
           (Some "stored-user") observation.stored.login;
         Alcotest.(check (option string)) "effective identity uses projected token"
           (Some "token-user") observation.effective.login;
         Alcotest.(check (option (list string))) "stored token scopes come from the header"
           (Some [ "gist"; "read:org"; "repo"; "workflow" ]) observation.stored.scopes;
         Alcotest.(check (option (list string)))
           "a token GitHub lists no scopes for is not given an empty list"
           None observation.effective.scopes;
         Alcotest.(check (list string)) "effective token source is observable by name"
           [ "GH_TOKEN" ] observation.projected_token_env_names;
         Alcotest.(check string) "effective probe is explicitly host-scoped"
           "host_process_credential_only"
           (match observation.effective_probe_scope with
            | `Host_process_credential_only -> "host_process_credential_only"
            | `Endpoint_process_only -> "endpoint_process_only"))
;;

let test_fake_gh_set_token () =
  with_temp_base @@ fun base_path config ->
  let keeper_name = "github-token-keeper" in
  let fake_bin = Filename.concat base_path "fake-bin" in
  let fake_gh = Filename.concat fake_bin "gh" in
  write_file fake_gh fake_gh_script;
  Unix.chmod fake_gh 0o700;
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (fake_bin ^ ":" ^ previous_path);
  Fun.protect
    ~finally:(fun () -> Unix.putenv "PATH" previous_path)
    (fun () ->
       let expected_argv =
         Github.login_with_token_argv ~hostname:"github.com"
       in
       Alcotest.(check (list string)) "login_with_token_argv structure"
         [ "gh"; "auth"; "login"; "--hostname"; "github.com"; "--git-protocol"; "https"; "--insecure-storage"; "--with-token" ]
         expected_argv;
       match Github.local_lane ~config ~keeper_name ~hostname:"github.com" with
       | Error message -> Alcotest.fail message
       | Ok lane ->
         (match Github.set_token ~lane ~token:"github_pat_fixture_secret" with
          | Error message -> Alcotest.fail message
          | Ok observation ->
            let keeper_config = Github.config_dir ~config ~keeper_name in
            let login_args = read_file (Filename.concat keeper_config "login-args") in
            Alcotest.(check bool) "--with-token passed in argv" true
              (String.contains login_args '\n'
               && String.ends_with ~suffix:"--with-token\n" login_args);
            let received_token = read_file (Filename.concat keeper_config "received-token") in
            Alcotest.(check string) "token passed via stdin" "github_pat_fixture_secret" received_token;
            Alcotest.(check (option string)) "stored identity updated"
              (Some "stored-user") observation.stored.login);
         Alcotest.(check int) "run_cli_set_token exits 0" 0
           (Github.run_cli_set_token ~lane ~token:"github_pat_second_secret"))
;;

let test_local_logout_preserves_other_logins () =
  with_temp_base @@ fun base_path config ->
  let fake_bin = Filename.concat base_path "fake-bin" in
  let fake_gh = Filename.concat fake_bin "gh" in
  write_file fake_gh fake_gh_script;
  Unix.chmod fake_gh 0o700;
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (fake_bin ^ ":" ^ previous_path);
  Fun.protect ~finally:(fun () -> Unix.putenv "PATH" previous_path) (fun () ->
    let hostname = "github.com" in
    let first = "first-user" and other = "other-user" in
    let require = function Ok v -> v | Error detail -> Alcotest.fail detail in
    List.iter (fun keeper_name ->
      let lane = require (Github.local_lane ~config ~keeper_name ~hostname) in
      let status, _, _ = lane.run_login ~scopes:[] ~on_stdout_chunk:ignore ~on_stderr_chunk:ignore in
      Alcotest.check process_status_testable "fixture signed in" (Unix.WEXITED 0) status;
      require (lane.secure_after_login ())) [first; other];
    let dir = Github.config_dir ~config ~keeper_name:first in
    let outage = Filename.concat dir "probe-error" in
    write_file outage "offline";
    Alcotest.(check int) "an unverified remaining login fails the CLI" 1
      (Github.run_cli_status ~observe:(fun () ->
         Github.local_logout ~config ~keeper_name:first ~hostname ~user:(Some "former")));
    Alcotest.(check bool) "the removal itself succeeded" true
      (Sys.file_exists (Filename.concat dir "former-removed"));
    Sys.remove outage;
    let remaining = require (Github.observe ~config ~keeper_name:first ~hostname) in
    Alcotest.(check bool) "the next status reads the remaining login" true
      remaining.stored.authenticated;
    let observed = require (Github.local_logout ~config ~keeper_name:first ~hostname ~user:None) in
    Alcotest.(check bool) "selected login is gone" false observed.stored.authenticated;
    let unchanged = require (Github.observe ~config ~keeper_name:other ~hostname) in
    Alcotest.(check bool) "other Keeper stays signed in" true unchanged.stored.authenticated)
;;

let test_config_dir_does_not_chmod_ancestor () =
  with_temp_base @@ fun base_path config ->
  Unix.chmod base_path 0o755;
  (match Github.ensure_config_dir ~config ~keeper_name:"mode-test" with
   | Error message -> Alcotest.fail message
   | Ok _ -> ());
  let mode = (Unix.stat base_path).Unix.st_perm land 0o777 in
  Alcotest.(check int) "workspace mode is unchanged" 0o755 mode
;;

let test_config_dir_rejects_symlink () =
  with_temp_base @@ fun base_path config ->
  let keeper_name = "directory-symlink-test" in
  let keeper_root =
    Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name
  in
  mkdir_p keeper_root;
  let target = Filename.concat base_path "redirected-config" in
  mkdir_p target;
  Unix.symlink target (Github.config_dir ~config ~keeper_name);
  match Github.ensure_config_dir ~config ~keeper_name with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "symbolic-link GitHub config directory was accepted"
;;

let test_config_dir_rejects_credential_symlink () =
  with_temp_base @@ fun base_path config ->
  let keeper_name = "credential-symlink-test" in
  let config_dir =
    match Github.ensure_config_dir ~config ~keeper_name with
    | Error message -> Alcotest.fail message
    | Ok path -> path
  in
  let target = Filename.concat base_path "redirected-hosts.yml" in
  write_file target "oauth_token: do-not-touch\n";
  Unix.symlink target (Filename.concat config_dir "hosts.yml");
  match Github.ensure_config_dir ~config ~keeper_name with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "symbolic-link GitHub credential file was accepted"
;;

let docker_projection ~config ~keeper_name =
  Github.docker_args_for_tool
    ~config
    ~keeper_name
    ~container_masc_dir:"/tmp/masc-runtime/.masc"
;;

let test_tool_projection_is_nonblocking_without_identity () =
  with_temp_base @@ fun _base_path config ->
  let keeper_name = "missing-identity" in
  let docker_projection =
    match
      Github.docker_args_for_tool
        ~config
        ~keeper_name
        ~container_masc_dir:"/tmp/masc-runtime/.masc"
    with
    | Error message -> Alcotest.fail message
    | Ok projection -> projection
  in
  (match docker_projection.identity_state with
   | Github.Unconfigured -> ()
   | Configured _ -> Alcotest.fail "missing Docker identity reported configured");
  let host_dir = Github.config_dir ~config ~keeper_name in
  let first_snapshot = docker_projection.host_snapshot_dir in
  Alcotest.(check bool) "read-only empty snapshot exists" true
    (Sys.file_exists first_snapshot && Sys.is_directory first_snapshot);
  Alcotest.(check bool) "missing host identity remains unprovisioned" false
    (Sys.file_exists host_dir);
  Alcotest.(check (list string))
    "an unconfigured keeper still commits under its name; config is read-only"
    [ "--env"
    ; "GIT_AUTHOR_NAME=missing-identity"
    ; "--env"
    ; "GIT_COMMITTER_NAME=missing-identity"
    ; "--env"
    ; "GH_CONFIG_DIR=/tmp/masc-runtime/.masc/keepers/missing-identity/github-cli"
    ; "-v"
    ; first_snapshot
      ^ ":/tmp/masc-runtime/.masc/keepers/missing-identity/github-cli:ro"
    ]
    docker_projection.args;
  Alcotest.(check (list (pair string string)))
    "an unconfigured microvm keeper gets no GIT_CONFIG_GLOBAL"
    []
    (Github.microvm_git_credential_env
       ~config
       ~keeper_name
       ~container_config_dir:
         "/tmp/masc-runtime/.masc/keepers/missing-identity/github-cli");
  let host_dir =
    match Github.ensure_config_dir ~config ~keeper_name with
    | Error message -> Alcotest.fail message
    | Ok path -> path
  in
  let hosts = Filename.concat host_dir "hosts.yml" in
  write_file hosts "github.com:\n  user: first-login\n  oauth_token: first-token\n";
  Unix.chmod hosts 0o600;
  Alcotest.(check bool) "running snapshot cannot see later login" false
    (Sys.file_exists (Filename.concat first_snapshot "hosts.yml"));
  let after_login_projection =
    match
      Github.docker_args_for_tool
        ~config
        ~keeper_name
        ~container_masc_dir:"/tmp/masc-runtime/.masc"
    with
    | Error message -> Alcotest.fail message
    | Ok projection -> projection
  in
  (match after_login_projection.identity_state with
   | Github.Configured path ->
     Alcotest.(check string) "next dispatch observes the host identity" host_dir path
   | Unconfigured -> Alcotest.fail "first login remained unconfigured");
  let after_login_snapshot = after_login_projection.host_snapshot_dir in
  Alcotest.(check bool) "next dispatch gets a distinct snapshot" true
    (not (String.equal first_snapshot after_login_snapshot));
  Alcotest.(check string) "next snapshot contains the login state"
    "github.com:\n  user: first-login\n  oauth_token: first-token\n"
    (read_file (Filename.concat after_login_snapshot "hosts.yml"));
  Alcotest.(check (list (pair string string)))
    "a configured microvm keeper gets GIT_CONFIG_GLOBAL pointing at its mounted gitconfig"
    [ ( "GIT_CONFIG_GLOBAL"
      , "/tmp/masc-runtime/.masc/keepers/missing-identity/github-cli/gitconfig" ) ]
    (Github.microvm_git_credential_env
       ~config
       ~keeper_name
       ~container_config_dir:
         "/tmp/masc-runtime/.masc/keepers/missing-identity/github-cli");
  docker_projection.cleanup ();
  after_login_projection.cleanup ();
  Alcotest.(check bool) "empty Docker snapshot is cleaned" false
    (Sys.file_exists first_snapshot);
  Alcotest.(check bool) "configured Docker snapshot is cleaned" false
    (Sys.file_exists after_login_snapshot)
;;

(* What gh leaves when the account in use keeps its token in the machine's
   keyring: the only token in the file is the other account's, and gh sends
   none of it. *)
let other_account_hosts =
  "github.com:\n\
  \    users:\n\
  \        other-user:\n\
  \            oauth_token: gho_other\n\
  \        user-in-use:\n\
  \    git_protocol: https\n\
  \    user: user-in-use\n"
;;

let test_empty_existing_identity_remains_unconfigured () =
  with_temp_base @@ fun _base_path config ->
  let keeper_name = "empty-existing-identity" in
  let host_dir =
    match Github.ensure_config_dir ~config ~keeper_name with
    | Error message -> Alcotest.fail message
    | Ok path -> path
  in
  let hosts = Filename.concat host_dir "hosts.yml" in
  let assert_unconfigured label content =
    write_file hosts content;
    Unix.chmod hosts 0o600;
    let projection =
      match docker_projection ~config ~keeper_name with
      | Error message -> Alcotest.fail message
      | Ok projection -> projection
    in
    Fun.protect ~finally:projection.Github.cleanup @@ fun () ->
    match projection.Github.identity_state with
    | Github.Unconfigured -> ()
    | Configured _ -> Alcotest.fail (label ^ " reported configured")
  in
  assert_unconfigured "zero-byte hosts.yml" "";
  assert_unconfigured "post-logout empty mapping" "{}\n";
  assert_unconfigured
    "host metadata without a credential"
    "github.com:\n  user: logged-out-user\n  git_protocol: https\n";
  assert_unconfigured
    "empty account credential"
    "github.com:\n  users:\n    logged-out-user:\n      oauth_token: \"\"\n";
  assert_unconfigured "the token of an account that is not in use" other_account_hosts
;;

let test_malformed_hosts_yaml_is_rejected () =
  with_temp_base @@ fun _base_path config ->
  let keeper_name = "malformed-hosts-yaml" in
  let host_dir =
    match Github.ensure_config_dir ~config ~keeper_name with
    | Error message -> Alcotest.fail message
    | Ok path -> path
  in
  let hosts = Filename.concat host_dir "hosts.yml" in
  write_file hosts "github.com\n";
  Unix.chmod hosts 0o600;
  match docker_projection ~config ~keeper_name with
  | Error _ -> ()
  | Ok projection ->
    projection.Github.cleanup ();
    Alcotest.fail "malformed hosts.yml was collapsed into unconfigured state"
;;

let test_local_snapshot_cleanup_does_not_follow_replacement_symlink () =
  with_temp_base @@ fun base_path config ->
  let projection =
    match docker_projection ~config ~keeper_name:"cleanup-symlink" with
    | Error message -> Alcotest.fail message
    | Ok projection -> projection
  in
  let cleanup = projection.Github.cleanup in
  let snapshot = projection.Github.host_snapshot_dir in
  let target = Filename.concat base_path "cleanup-target" in
  Unix.mkdir target 0o755;
  Unix.chmod snapshot 0o700;
  Unix.rmdir snapshot;
  Unix.symlink target snapshot;
  cleanup ();
  Alcotest.(check int) "replacement target mode is unchanged" 0o755
    ((Unix.stat target).Unix.st_perm land 0o777);
  Alcotest.(check bool) "replacement symlink is removed" false
    (match Unix.lstat snapshot with
     | _ -> true
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false)
;;

let test_observe_does_not_provision_missing_identity () =
  with_temp_base @@ fun _base_path config ->
  let keeper_name = "observe-missing-identity" in
  let config_dir = Github.config_dir ~config ~keeper_name in
  Alcotest.(check bool) "identity starts absent" false (Sys.file_exists config_dir);
  (match Github.observe ~config ~keeper_name ~hostname:"github.com" with
   | Error message -> Alcotest.fail message
   | Ok observation ->
     Alcotest.(check bool) "stored identity is unconfigured" false
       observation.stored.authenticated;
     Alcotest.(check bool) "effective identity is unconfigured" false
       observation.effective.authenticated);
  Alcotest.(check bool) "observation remains read-only" false
    (Sys.file_exists config_dir)
;;

let commit_name_args keeper_name =
  [ "--env"
  ; "GIT_AUTHOR_NAME=" ^ keeper_name
  ; "--env"
  ; "GIT_COMMITTER_NAME=" ^ keeper_name
  ]
;;

let test_persistent_container_commits_under_the_keeper_name_without_login () =
  with_temp_base @@ fun _base_path config ->
  let keeper_name = "persistent-unconfigured" in
  match
    Github.docker_args_persistent
      ~config
      ~keeper_name
      ~container_masc_dir:"/tmp/masc-runtime/.masc"
  with
  | Error message -> Alcotest.fail message
  | Ok args ->
    Alcotest.(check (list string))
      "a keeper with no GitHub login gets only its commit names"
      (commit_name_args keeper_name)
      args
;;

let test_persistent_container_commits_under_the_keeper_name_with_login () =
  with_temp_base @@ fun _base_path config ->
  let keeper_name = "persistent-configured" in
  let host_dir =
    match Github.ensure_config_dir ~config ~keeper_name with
    | Error message -> Alcotest.fail message
    | Ok path -> path
  in
  let container_masc_dir = "/tmp/masc-runtime/.masc" in
  let container_dir = Github.container_config_dir ~container_masc_dir ~keeper_name in
  let expected_args =
    commit_name_args keeper_name
    @ [ "--env"
      ; "GH_CONFIG_DIR=" ^ container_dir
      ; "-v"
      ; host_dir ^ ":" ^ container_dir ^ ":ro"
      ; "--env"
      ; "GIT_CONFIG_GLOBAL=" ^ Filename.concat container_dir "gitconfig"
      ]
  in
  let hosts = Filename.concat host_dir "hosts.yml" in
  write_file hosts "github.com:\n  user: stored-user\n  oauth_token: stored-token\n";
  Unix.chmod hosts 0o600;
  match Github.docker_args_persistent ~config ~keeper_name ~container_masc_dir with
  | Error message -> Alcotest.fail message
  | Ok args ->
    Alcotest.(check (list string))
      "commit names, then the live config mount and its git wiring"
      expected_args
      args
;;

let github_credential_wiring host =
  Printf.sprintf
    "[credential \"https://%s\"]\n\thelper = \n\thelper = !gh auth git-credential\n"
    host
;;

(* A persistent container with a live login: the stable directory, its
   hosts.yml, and the gitconfig the container's creation wrote into it. *)
let with_persistent_login ~keeper_name run =
  with_temp_base @@ fun _base_path config ->
  let host_dir =
    match Github.ensure_config_dir ~config ~keeper_name with
    | Error message -> Alcotest.fail message
    | Ok path -> path
  in
  let hosts = Filename.concat host_dir "hosts.yml" in
  write_file hosts "github.com:\n  user: stored-user\n  oauth_token: first-token\n";
  Unix.chmod hosts 0o600;
  (match
     Github.docker_args_persistent
       ~config
       ~keeper_name
       ~container_masc_dir:"/tmp/masc-runtime/.masc"
   with
   | Error message -> Alcotest.fail message
   | Ok _ -> ());
  let adopt () =
    match Github.refresh_git_credential_config ~config ~keeper_name with
    | Error message -> Alcotest.fail message
    | Ok has_git_wiring ->
      Alcotest.(check bool) "the login gives git a credential helper" true has_git_wiring
  in
  run ~hosts ~gitconfig:(Filename.concat host_dir "gitconfig") ~adopt
;;

(* #31874: every turn adopts the running container and refreshes the
   gitconfig its git reads through the read-only mount. A token rotation
   changes hosts.yml but not the hosts it names, so the mounted file must
   stay the same file rather than be swapped under a running git. *)
let test_persistent_gitconfig_survives_adoption_and_token_rotation () =
  with_persistent_login ~keeper_name:"persistent-rotation"
  @@ fun ~hosts ~gitconfig ~adopt ->
  let created = Unix.lstat gitconfig in
  adopt ();
  adopt ();
  write_file hosts "github.com:\n  user: stored-user\n  oauth_token: rotated-token\n";
  adopt ();
  let after = Unix.lstat gitconfig in
  Alcotest.(check int)
    "adoptions and a token rotation leave the mounted gitconfig in place"
    created.Unix.st_ino
    after.Unix.st_ino;
  Alcotest.(check string) "the wiring still names the logged-in hosts"
    (github_credential_wiring "github.com" ^ github_credential_wiring "gist.github.com")
    (read_file gitconfig);
  Alcotest.(check int) "the gitconfig stays owner read-only" 0o400
    (after.Unix.st_perm land 0o777)
;;

let test_persistent_gitconfig_follows_a_host_change () =
  with_persistent_login ~keeper_name:"persistent-host-change"
  @@ fun ~hosts ~gitconfig ~adopt ->
  write_file
    hosts
    "github.com:\n  user: stored-user\n  oauth_token: first-token\n\
     ghe.example.com:\n  user: stored-user\n  oauth_token: enterprise-token\n";
  adopt ();
  Alcotest.(check string) "a newly logged-in host gets its wiring"
    (github_credential_wiring "github.com"
     ^ github_credential_wiring "ghe.example.com"
     ^ github_credential_wiring "gist.github.com")
    (read_file gitconfig);
  Unix.chmod gitconfig 0o600;
  adopt ();
  Alcotest.(check int) "a loosened mode is put back to owner read-only" 0o400
    ((Unix.lstat gitconfig).Unix.st_perm land 0o777)
;;

let test_tool_projection_uses_safe_existing_identity () =
  with_temp_base @@ fun _base_path config ->
  let keeper_name = "configured-identity" in
  let host_dir =
    match Github.ensure_config_dir ~config ~keeper_name with
    | Error message -> Alcotest.fail message
    | Ok path -> path
  in
  let hosts = Filename.concat host_dir "hosts.yml" in
  write_file
    hosts
    "github.com:\n  user: stored-user\n  users:\n    stored-user:\n      oauth_token: stored-token\n";
  Unix.chmod hosts 0o600;
  let container_masc_dir = "/tmp/masc-runtime/.masc" in
  let container_dir = Github.container_config_dir ~container_masc_dir ~keeper_name in
  let docker_projection =
    match Github.docker_args_for_tool ~config ~keeper_name ~container_masc_dir with
    | Error message -> Alcotest.fail message
    | Ok projection -> projection
  in
  (match docker_projection.identity_state with
   | Github.Configured path -> Alcotest.(check string) "mounted path" host_dir path
   | Unconfigured -> Alcotest.fail "existing Docker identity reported unconfigured");
  let docker_snapshot = docker_projection.host_snapshot_dir in
  Alcotest.(check bool) "Docker never receives the operator-owned path" true
    (not (String.equal docker_snapshot host_dir));
  Alcotest.(check (list string))
    "commit names are the keeper's; safe identity snapshot is mounted read-only"
    [ "--env"
    ; "GIT_AUTHOR_NAME=" ^ keeper_name
    ; "--env"
    ; "GIT_COMMITTER_NAME=" ^ keeper_name
    ; "--env"
    ; "GH_CONFIG_DIR=" ^ container_dir
    ; "-v"
    ; docker_snapshot ^ ":" ^ container_dir ^ ":ro"
    ; "--env"
    ; "GIT_CONFIG_GLOBAL=" ^ Filename.concat container_dir "gitconfig"
    ]
    docker_projection.args;
  (* task-847: the snapshot carries the wiring [gh auth setup-git] would
     write, derived from the hosts this identity holds — git alone never
     reads hosts.yml, and without a helper an https push dies prompting for
     a username no sandbox terminal can answer. *)
  Alcotest.(check string) "the snapshot wires git to the gh credential helper"
    ("[credential \"https://github.com\"]\n\thelper = \n\thelper = !gh auth git-credential\n"
     ^ "[credential \"https://gist.github.com\"]\n\thelper = \n\thelper = !gh auth git-credential\n")
    (read_file (Filename.concat docker_snapshot "gitconfig"));
  write_file
    hosts
    "github.com:\n  user: changed-after-dispatch\n  users:\n    changed-after-dispatch:\n      oauth_token: changed-token\n";
  Alcotest.(check string) "Docker snapshot is immutable across host login changes"
    "github.com:\n  user: stored-user\n  users:\n    stored-user:\n      oauth_token: stored-token\n"
    (read_file (Filename.concat docker_snapshot "hosts.yml"));
  docker_projection.cleanup ();
  Alcotest.(check bool) "Docker snapshot is cleaned" false
    (Sys.file_exists docker_snapshot)
;;

let with_published_capture ~base_path captured use =
  let directory = Filename.concat base_path "captured-identity" in
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists directory then Unix.chmod directory 0o700)
    (fun () -> Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      let fs = Eio.Stdenv.fs env in
      Eio.Path.with_open_dir Eio.Path.(fs / base_path) (fun parent ->
        let stat = Eio.Path.stat ~follow:true parent in
        let target = match Fs_compat.capability_publication_target
            ~allowed_root_path:(Unix.realpath base_path)
            ~allowed_root_device:stat.dev ~allowed_root_inode:stat.ino
            ~parent_components:[] ~target_leaf:"captured-identity" ~permissions:0o500 with
          | Ok target -> target
          | Error error -> Alcotest.fail (Fs_compat.capability_publication_target_error_to_string error) in
        let registry = match Fs_compat.Publication_recovery.open_registry ~sw ~fs ~registry_root:parent with
          | Ok registry -> registry
          | Error error -> Alcotest.fail (Fs_compat.Publication_recovery.registry_error_to_string error) in
        match Fs_compat.Publication_recovery.with_lane ~registry ~owner:"capture-test" (fun recovery ->
          match Fs_compat.create_capability_directory_exclusive ~recovery ~parent ~target
              (Github.captured_payload captured) with
          | Ok () -> use directory
          | Error error -> Alcotest.fail (Fs_compat.capability_write_error_to_string error)) with
        | Ok (Fs_compat.Publication_recovery.Lane_released ()) -> ()
        | Ok (Fs_compat.Publication_recovery.Lane_release_failed _) ->
          Alcotest.fail "capture publication lane failed to release"
        | Error error -> Alcotest.fail (Fs_compat.Publication_recovery.lane_open_error_to_string error)))))
;;

let test_capture_publishes_the_same_bytes_after_login_changes () =
  with_temp_base @@ fun base_path config ->
  let keeper_name = "captured-identity" in
  let host_dir = match Github.ensure_config_dir ~config ~keeper_name with
    | Ok directory -> directory | Error error -> Alcotest.fail error in
  let hosts = "github.com:\n  oauth_token: captured-test-token\n" in
  let settings = "git_protocol: https\r\neditor: cat\r\n" in
  List.iter (fun (name, bytes) ->
    let path = Filename.concat host_dir name in
    write_file path bytes; Unix.chmod path 0o600)
    ["hosts.yml", hosts; "config.yml", settings];
  let captured = match Github.capture_tool_identity ~config ~keeper_name with
    | Ok captured -> captured | Error error -> Alcotest.fail error in
  let original_revision = match Github.current_tool_identity_revision ~config ~keeper_name with
    | Ok revision -> revision | Error error -> Alcotest.fail error in
  Alcotest.(check string) "capture retains the existing revision schema"
    original_revision (Github.captured_revision captured);
  let original_environment = Github.captured_environment captured
    ~keeper_name ~container_config_dir:"/guest/github" in
  write_file (Filename.concat host_dir "hosts.yml") "example.org:\n  oauth_token: later-test-token\n";
  write_file (Filename.concat host_dir "config.yml") "git_protocol: ssh\n";
  with_published_capture ~base_path captured (fun directory ->
    Alcotest.(check int) "directory is sealed" 0o500 (Unix.stat directory).st_perm;
    let files = Sys.readdir directory |> Array.to_list |> List.sort String.compare in
    Alcotest.(check (list string)) "exact canonical file set"
      ["config.yml"; "gitconfig"; "hosts.yml"] files;
    List.iter (fun leaf -> Alcotest.(check int) "each file is read-only" 0o400
      (Unix.stat (Filename.concat directory leaf)).st_perm) files;
    Alcotest.(check string) "published hosts retain captured bytes" hosts
      (read_file (Filename.concat directory "hosts.yml"));
    Alcotest.(check string) "published config retains captured CRLF bytes" settings
      (read_file (Filename.concat directory "config.yml"));
    let reloaded = match Github.captured_tool_identity_of_files
        (List.map (fun leaf -> leaf, read_file (Filename.concat directory leaf)) files) with
      | Ok captured -> captured | Error error -> Alcotest.fail error in
    Alcotest.(check string) "reload uses original bytes for revision" original_revision
      (Github.captured_revision reloaded);
    Alcotest.(check (list (pair string string))) "guest wiring ignores later central login"
      original_environment
      (Github.captured_environment reloaded ~keeper_name ~container_config_dir:"/guest/github");
    Alcotest.(check (option string)) "captured GitHub wiring is present"
      (Some "/guest/github/gitconfig")
      (List.assoc_opt Github.git_config_global_env_name original_environment))
;;

let test_unconfigured_capture_does_not_provision_identity () =
  with_temp_base @@ fun base_path config ->
  let keeper_name = "absent-capture" in
  let source_dir = Github.config_dir ~config ~keeper_name in
  let captured = match Github.capture_tool_identity ~config ~keeper_name with
    | Ok captured -> captured | Error error -> Alcotest.fail error in
  Alcotest.(check bool) "capture creates no source identity directory" false (Sys.file_exists source_dir);
  let empty = match Github.captured_tool_identity_of_files [] with
    | Ok captured -> captured | Error error -> Alcotest.fail error in
  Alcotest.(check string) "unconfigured revision is stable"
    (Github.captured_revision empty) (Github.captured_revision captured);
  with_published_capture ~base_path captured (fun directory ->
    Alcotest.(check (list string)) "unconfigured published payload is empty" []
      (Sys.readdir directory |> Array.to_list);
    Alcotest.(check (option string)) "unconfigured wiring has no git helper" None
      (Github.captured_environment captured ~keeper_name ~container_config_dir:"/guest/empty"
       |> List.assoc_opt Github.git_config_global_env_name))
;;

let test_captured_file_set_rejects_incomplete_or_changed_wiring () =
  let hosts = "github.com:\n  oauth_token: captured-test-token\n" in
  List.iter (fun files ->
    match Github.captured_tool_identity_of_files files with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "invalid immutable identity file set was accepted")
    [ ["hosts.yml", hosts]
    ; ["hosts.yml", hosts; "gitconfig", "stale wiring"]
    ; ["hosts.yml", hosts; "hosts.yml", hosts]
    ; ["config.yml", "git_protocol: https\n"]
    ; ["unexpected", "bytes"]
    ; ["../hosts.yml", hosts]
    ; ["hosts.yml", "{}\n"]
    ; ["hosts.yml", "github.com:\n\toauth_token: test\n"]
    ]
;;

let test_snapshot_cleanup_removes_credentials_from_a_cancelled_caller () =
  with_temp_base @@ fun _ config ->
  let keeper_name = "cancelled-snapshot" in
  let host_dir = match Github.ensure_config_dir ~config ~keeper_name with
    | Ok directory -> directory | Error error -> Alcotest.fail error in
  let hosts = "github.com:\n  oauth_token: cancelled-test-token\n" in
  let source = Filename.concat host_dir "hosts.yml" in
  write_file source hosts;
  Unix.chmod source 0o600;
  let projection = match Github.docker_args_for_tool ~config ~keeper_name
      ~container_masc_dir:"/guest/.masc" with
    | Ok projection -> projection | Error error -> Alcotest.fail error in
  Fun.protect ~finally:projection.cleanup (fun () ->
    Eio_main.run (fun env ->
      let previous_fs = Fs_compat.get_fs_opt () in
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect
        ~finally:(fun () -> match previous_fs with
          | None -> Fs_compat.clear_fs () | Some fs -> Fs_compat.set_fs fs)
        (fun () ->
          let cancelled = try
            Eio.Cancel.sub (fun context ->
              Eio.Cancel.cancel context Exit;
              projection.cleanup ();
              Eio.Fiber.check ());
            false
          with Eio.Cancel.Cancelled _ -> true in
          Alcotest.(check bool) "original cancellation remains visible" true cancelled;
          Alcotest.(check bool) "cancelled release removed the credential snapshot" false
            (Sys.file_exists projection.host_snapshot_dir);
          Alcotest.(check string) "cleanup preserved central credentials" hosts (read_file source))))
;;

let test_tool_projection_rejects_malformed_identity () =
  with_temp_base @@ fun base_path config ->
  let keeper_name = "malformed-identity" in
  let keeper_root =
    Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name
  in
  mkdir_p keeper_root;
  let target = Filename.concat base_path "redirected-tool-config" in
  mkdir_p target;
  Unix.symlink target (Github.config_dir ~config ~keeper_name);
  match
    Github.docker_args_for_tool
      ~config
      ~keeper_name
      ~container_masc_dir:"/tmp/masc-runtime/.masc"
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "malformed Docker identity was collapsed into absence"
;;

let test_tool_projection_rejects_permissive_identity () =
  with_temp_base @@ fun _base_path config ->
  let keeper_name = "permissive-identity" in
  let config_dir =
    match Github.ensure_config_dir ~config ~keeper_name with
    | Error message -> Alcotest.fail message
    | Ok path -> path
  in
  Unix.chmod config_dir 0o755;
  (match docker_projection ~config ~keeper_name with
   | Error _ -> ()
   | Ok projection ->
     projection.Github.cleanup ();
     Alcotest.fail "world-readable config directory was accepted");
  Unix.chmod config_dir 0o700;
  let hosts = Filename.concat config_dir "hosts.yml" in
  write_file hosts "github.com:\n  oauth_token: fixture\n";
  Unix.chmod hosts 0o644;
  match
    Github.docker_args_for_tool
      ~config
      ~keeper_name
      ~container_masc_dir:"/tmp/masc-runtime/.masc"
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "world-readable credential file was accepted"
;;

let write_hosts ~config ~keeper_name content =
  let config_dir =
    match Github.ensure_config_dir ~config ~keeper_name with
    | Error message -> Alcotest.fail message
    | Ok path -> path
  in
  let hosts = Filename.concat config_dir "hosts.yml" in
  write_file hosts content;
  Unix.chmod hosts 0o600
;;

(* The shape `gh auth login --insecure-storage` writes: the token sits under
   the host. *)
let test_stored_token_reads_the_host_scalar () =
  with_temp_base @@ fun _base_path config ->
  let keeper_name = "token-host" in
  write_hosts ~config ~keeper_name "github.com:\n  oauth_token: gho_fixture\n";
  match Github.stored_token ~config ~keeper_name ~hostname:"github.com" with
  | Error message -> Alcotest.fail message
  | Ok token -> Alcotest.(check string) "host scalar is the token" "gho_fixture" token
;;

let test_stored_token_refuses_an_account_that_is_not_in_use () =
  with_temp_base @@ fun _base_path config ->
  let keeper_name = "token-other-account" in
  write_hosts ~config ~keeper_name other_account_hosts;
  match Github.stored_token ~config ~keeper_name ~hostname:"github.com" with
  | Ok token -> Alcotest.fail ("an account that is not in use answered with " ^ token)
  | Error _ -> ()
;;

(* gh reads each of these as one login. The git in a sandbox has only the
   gitconfig written from the same file, and a Keeper's GitHub tools have only
   the token read from it. *)
let test_a_login_edited_by_hand_reads_as_gh_reads_it () =
  with_temp_base @@ fun _base_path config ->
  let reads (keeper_name, contents) =
    let label what = Printf.sprintf "%s: %s" keeper_name what in
    write_hosts ~config ~keeper_name contents;
    (match Github.stored_token ~config ~keeper_name ~hostname:"github.com" with
     | Error message -> Alcotest.fail (label message)
     | Ok token -> Alcotest.(check string) (label "the token") "gho_edited" token);
    (match Github.refresh_git_credential_config ~config ~keeper_name with
     | Error message -> Alcotest.fail (label message)
     | Ok has_git_wiring ->
       Alcotest.(check bool) (label "git gets a credential helper") true has_git_wiring);
    Alcotest.(check string) (label "the helper is for the host that is logged in")
      (github_credential_wiring "github.com" ^ github_credential_wiring "gist.github.com")
      (read_file (Filename.concat (Github.config_dir ~config ~keeper_name) "gitconfig"))
  in
  List.iter reads
    [ "space-after-the-host", "github.com: \n    user: someone\n    oauth_token: gho_edited\n"
    ; "windows-line-ends", "github.com:\r\n    user: someone\r\n    oauth_token: gho_edited\r\n"
    ; ( "comments"
      , "# work\ngithub.com: # the public one\n    # someone\n    oauth_token: gho_edited # new\n" )
    ; "quotes", "\"github.com\":\n    user: 'someone'\n    oauth_token: \"gho_edited\"\n"
    ; ( "listed-under-users-alone"
      , "github.com:\n\
        \    user: someone\n\
        \    users:\n\
        \        someone-else:\n\
        \            oauth_token: gho_other\n\
        \        someone:\n\
        \            oauth_token: gho_edited\n" )
    ]
;;

(* Two hosts in one file is ordinary once an enterprise remote is added. The
   caller named one, so the other must not answer for it. *)
let test_stored_token_is_scoped_to_the_named_host () =
  with_temp_base @@ fun _base_path config ->
  let keeper_name = "token-two-hosts" in
  write_hosts
    ~config
    ~keeper_name
    "github.com:\n  oauth_token: gho_public\n\
     ghe.example.com:\n  oauth_token: gho_enterprise\n";
  (match Github.stored_token ~config ~keeper_name ~hostname:"ghe.example.com" with
   | Error message -> Alcotest.fail message
   | Ok token -> Alcotest.(check string) "enterprise host" "gho_enterprise" token);
  match Github.stored_token ~config ~keeper_name ~hostname:"unlisted.example" with
  | Ok token -> Alcotest.fail ("an unlisted host answered with " ^ token)
  | Error _ -> ()
;;

(* Logged out, gh leaves `{}`. Reading that as a credential would send an
   empty bearer and read the provider's 401 as the provider being down. *)
let test_stored_token_refuses_a_logged_out_identity () =
  with_temp_base @@ fun _base_path config ->
  let keeper_name = "token-logged-out" in
  write_hosts ~config ~keeper_name "{}\n";
  match Github.stored_token ~config ~keeper_name ~hostname:"github.com" with
  | Ok token -> Alcotest.fail ("a logged-out identity answered with " ^ token)
  | Error _ -> ()
;;

let test_stored_token_refuses_a_keeper_with_no_identity () =
  with_temp_base @@ fun _base_path config ->
  match Github.stored_token ~config ~keeper_name:"never-logged-in" ~hostname:"github.com" with
  | Ok token -> Alcotest.fail ("a keeper with no identity answered with " ^ token)
  | Error _ -> ()
;;

(* The reason masc keeps no copy: gh rewrites this file, and the next read has
   to be the new token rather than the one that was current at attach time. *)
let test_stored_token_follows_a_relogin () =
  with_temp_base @@ fun _base_path config ->
  let keeper_name = "token-relogin" in
  write_hosts ~config ~keeper_name "github.com:\n  oauth_token: gho_first\n";
  (match Github.stored_token ~config ~keeper_name ~hostname:"github.com" with
   | Error message -> Alcotest.fail message
   | Ok token -> Alcotest.(check string) "first login" "gho_first" token);
  write_hosts ~config ~keeper_name "github.com:\n  oauth_token: gho_second\n";
  match Github.stored_token ~config ~keeper_name ~hostname:"github.com" with
  | Error message -> Alcotest.fail message
  | Ok token -> Alcotest.(check string) "second login is what is read" "gho_second" token
;;

(* The token read and the redaction file list name the directory the login
   wrote through [config_dir], or the login reads as absent and its token
   goes unredacted. *)
let test_stored_token_reads_the_login_directory () =
  with_temp_base @@ fun base_path config ->
  mkdir_p (Workspace.keepers_runtime_dir config);
  let keeper_name = "token-keeper" in
  write_hosts ~config ~keeper_name "github.com:\n  oauth_token: gho_login\n";
  (match Github.stored_token ~config ~keeper_name ~hostname:"github.com" with
   | Error message -> Alcotest.fail message
   | Ok token -> Alcotest.(check string) "the login is read" "gho_login" token);
  Alcotest.(check (list string)) "the redaction file is the one the login wrote"
    [ Filename.concat (Github.config_dir ~config ~keeper_name) "hosts.yml" ]
    (Github.secret_files_of_base_path ~base_path ~keeper_name)
;;

let test_run_inherited_returns_child_exit_status () =
  let status = Github.run_inherited ~timeout_sec:10.0 ~env:[||] [ "sh"; "-c"; "exit 7" ] in
  Alcotest.(check process_status_testable)
    "child exit status is propagated" (Unix.WEXITED 7) status
;;

let test_run_inherited_times_out_hung_subprocess () =
  let started_at = Unix.gettimeofday () in
  let status = Github.run_inherited ~timeout_sec:0.3 ~env:[||] [ "sh"; "-c"; "sleep 30" ] in
  let elapsed = Unix.gettimeofday () -. started_at in
  Alcotest.(check process_status_testable)
    "hung subprocess is killed and reported as timed out" (Unix.WEXITED 124) status;
  Alcotest.(check bool) "timeout is enforced promptly" true (elapsed < 10.0)
;;

let test_run_inherited_empty_argv_is_127 () =
  let status = Github.run_inherited ~timeout_sec:10.0 ~env:[||] [] in
  Alcotest.(check process_status_testable)
    "empty argv yields 127" (Unix.WEXITED 127) status
;;

(* Without a chosen scope the argv is the one every login ran before scopes
   existed, so gh asks for its own minimum. A chosen scope becomes one
   [--scopes] argument, named once however often it was asked for. *)
let test_login_argv_carries_only_chosen_scopes () =
  let has_scopes argv = List.mem "--scopes" argv in
  Alcotest.(check bool)
    "no scope asks gh for nothing extra"
    false
    (has_scopes (Github.login_argv ~hostname:"github.com" ~scopes:[]));
  let argv =
    Github.login_argv ~hostname:"github.com" ~scopes:[ Github.Workflow; Github.Workflow ]
  in
  let rec after = function
    | "--scopes" :: value :: _ -> Some value
    | _ :: rest -> after rest
    | [] -> None
  in
  Alcotest.(check (option string)) "workflow is named once" (Some "workflow") (after argv);
  Alcotest.(check (option string))
    "two scopes are one argument, in the offered order"
    (Some "workflow,write:packages")
    (after
       (Github.login_argv
          ~hostname:"github.com"
          ~scopes:[ Github.Write_packages; Github.Workflow ]));
  Alcotest.(check (option string))
    "every offered scope is one argument, in the offered order"
    (Some
       (String.concat ","
          (List.map Github.login_scope_to_string Github.all_login_scopes)))
    (after
       (Github.login_argv
          ~hostname:"github.com"
          ~scopes:Github.all_login_scopes))
;;

(* The request names scopes by string. Every offered scope reads back as
   itself, and a name nobody offered is refused rather than dropped, so a
   surface that asked for it is told. *)
let test_login_scopes_of_query () =
  let names = function
    | Ok scopes -> Ok (List.map Github.login_scope_to_string scopes)
    | Error _ as e -> e
  in
  let result = Alcotest.(result (list string) string) in
  Alcotest.check result "absent is none" (Ok []) (names (Github.login_scopes_of_query None));
  Alcotest.check result "empty is none" (Ok []) (names (Github.login_scopes_of_query (Some "")));
  Alcotest.check
    result
    "workflow"
    (Ok [ "workflow" ])
    (names (Github.login_scopes_of_query (Some " workflow ")));
  List.iter
    (fun scope ->
      Alcotest.(check bool)
        "an offered scope reads back as itself"
        true
        (Github.login_scope_of_string (Github.login_scope_to_string scope) = Some scope))
    Github.all_login_scopes;
  match Github.login_scopes_of_query (Some "workflow,admin:org") with
  | Ok _ -> Alcotest.fail "an unoffered scope must be refused"
  | Error message ->
    Alcotest.(check bool)
      "the refusal names the scope"
      true
      (let needle = "admin:org" in
       let n = String.length needle in
       let rec go i =
         i + n <= String.length message
         && (String.equal (String.sub message i n) needle || go (i + 1))
       in
       go 0)
;;

(* The probe's stdout read on its own, over the shapes gh can hand back. Only
   the login and the scopes header leave the parser, and header text never
   becomes a login. *)
let test_probe_output_shapes () =
  let dir = Filename.temp_dir "masc-gh-probe-" "" in
  let read stdout =
    Github.auth_result_of_probe ~base_path:dir ~keeper_name:"probe"
      (Unix.WEXITED 0, stdout, "")
  in
  let scopes = Alcotest.(option (list string)) in
  let crlf = read "HTTP/2.0 200 OK\r\nX-Oauth-Scopes: repo, workflow\r\n\r\noctocat\n" in
  Alcotest.(check (option string)) "CRLF login" (Some "octocat") crlf.login;
  Alcotest.check scopes "CRLF scopes" (Some [ "repo"; "workflow" ]) crlf.scopes;
  let lf = read "HTTP/2.0 200 OK\nx-oauth-scopes: gist\n\noctocat\n" in
  Alcotest.(check (option string)) "LF login" (Some "octocat") lf.login;
  Alcotest.check scopes "header name in any case" (Some [ "gist" ]) lf.scopes;
  let empty = read "HTTP/2.0 200 OK\r\nX-Oauth-Scopes: \r\n\r\noctocat\n" in
  Alcotest.check scopes "an empty header is an empty list, not an absent one" (Some []) empty.scopes;
  let accepted =
    read "HTTP/2.0 200 OK\r\nX-Accepted-Oauth-Scopes: admin:org\r\n\r\noctocat\n"
  in
  Alcotest.check scopes "the accepted-scopes header is not the token's" None accepted.scopes;
  let headers_only = read "HTTP/2.0 200 OK\r\nX-Oauth-Scopes: repo\r\n" in
  Alcotest.(check bool) "headers with no body are not a login" false headers_only.authenticated;
  let plain = read "octocat\n" in
  Alcotest.(check (option string)) "output without headers is the login" (Some "octocat") plain.login;
  Alcotest.check scopes "and names no scopes" None plain.scopes
;;

(* The device-flow login as the dashboard runs it, on a lane whose stages the
   test holds. [closed] stands for the response: the operator closing the
   window turns it true, as [Server_sse_response.is_closed] does. *)
type login_stage =
  | Shaping
  | Login
  | Securing
  | Observation

let login_stage_name = function
  | Shaping -> "lane shaping"
  | Login -> "login process"
  | Securing -> "securing"
  | Observation -> "observation"
;;

let login_stage_testable =
  Alcotest.testable
    (fun fmt stage -> Format.pp_print_string fmt (login_stage_name stage))
    ( = )
;;

let unauthenticated : Github.auth_result =
  { authenticated = false; login = None; scopes = None; error = None }
;;

let observation_fixture keeper : Github.observation =
  { keeper
  ; hostname = Github.default_hostname
  ; config_dir = "/endpoint/github-cli"
  ; projected_token_env_names = []
  ; stored = unauthenticated
  ; effective = unauthenticated
  ; effective_probe_scope = `Endpoint_process_only
  ; checked_at_unix = 0.0
  }
;;

(* Bounds a test that would otherwise hang on a stage nothing stops. It is a
   fixture bound, not a login policy. *)
let login_patience_sec = 5.0

let with_login_clock run =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw
    (fun () -> run (Eio.Stdenv.clock env))
;;

let test_login_must_verify_both_accounts () =
  with_temp_base @@ fun _ config ->
  with_login_clock @@ fun _ ->
  let keeper_name = "checked-identity" in
  let account login : Github.auth_result =
    { authenticated = true; login = Some login; scopes = None; error = None }
  in
  let token = "fixture-private-input" in
  let refused = { unauthenticated with error = Some token } in
  let saved = account "saved" in
  let make_lane stored effective : Github.login_lane =
    let secured = ref false in
    { run_login = (fun ~scopes:_ ~on_stdout_chunk:_ ~on_stderr_chunk:_ -> Unix.WEXITED 0, "", "")
    ; run_login_with_token = (fun ~token:_ -> Unix.WEXITED 0, "", "")
    ; secure_after_login = (fun () -> secured := true; Ok ())
    ; observe_after_login = (fun () ->
        if not !secured then Alcotest.fail "observation preceded file protections";
        secured := false;
        Ok { (observation_fixture keeper_name) with stored; effective })
    }
  in
  let assert_private text =
    Alcotest.(check bool) "no credential in write result" false
      (Astring.String.is_infix ~affix:token text)
  in
  let check_pair (stored, effective, accepted) =
    let lane = make_lane stored effective in
    (match Github.set_token ~lane ~token with
     | Ok _ -> Alcotest.(check bool) "token confirmed" true accepted
     | Error message ->
       assert_private message;
       Alcotest.(check bool) "unverified token rejected" false accepted);
    Alcotest.(check int) "CLI device login"
      (if accepted then 0 else 1) (Github.run_cli_login ~lane ~scopes:[]);
    let events = ref [] in
    Alcotest.(check (result unit string)) "device flow reports its result on the open stream"
      (Ok ())
      (Github.stream_login ~config ~keeper_name ~scopes:[] ~make_lane:(fun () -> Ok lane)
         ~is_closed:(fun () -> false) ~send_event:(fun event json ->
           assert_private (Yojson.Safe.to_string json);
           events := event :: !events));
    Alcotest.(check (list string)) "only verified logins may trigger attachment"
      [if accepted then "complete" else "error"] !events
  in
  List.iter check_pair
    [ refused, saved, false; saved, refused, false; refused, refused, false
    ; saved, account "another", false; saved, account "", false
    ; saved, account "SAVED", true ];
  let lane = { (make_lane saved saved) with
    run_login_with_token = (fun ~token -> Unix.WEXITED 1, token, token);
    secure_after_login = (fun () -> Alcotest.fail "unsuccessful command entered securing") }
  in
  match Github.set_token ~lane ~token with
  | Ok _ -> Alcotest.fail "a failed write reported success"
  | Error detail -> assert_private detail
;;

(* The stages a closed response stops, with every stage that has run once the
   stopped one started. Securing is not among them: see the next test. *)
type watched_stage =
  | Watched_shaping
  | Watched_login
  | Watched_observation

let stages_run_until = function
  | Watched_shaping -> [ Shaping ]
  | Watched_login -> [ Shaping; Login ]
  | Watched_observation -> [ Shaping; Login; Securing; Observation ]
;;

let login_stage_of_watched = function
  | Watched_shaping -> Shaping
  | Watched_login -> Login
  | Watched_observation -> Observation
;;

(* #32910: on a Remote_ssh lane every stage before and after the login process
   is a round trip to the endpoint that holds one of its sessions. A response
   closed during any of them has to stop that stage, and nothing after it may
   start. *)
let test_closed_response_stops_the_running_stage () =
  with_temp_base
  @@ fun _ config ->
  List.iter
    (fun watched ->
       let blocked = login_stage_of_watched watched in
       let name = login_stage_name blocked in
       with_login_clock
       @@ fun clock ->
       let closed = ref false in
       let blocked_started, signal_blocked_started = Eio.Promise.create () in
       let blocked_cancelled = ref false in
       let ran = ref [] in
       let events = ref [] in
       let stage current result =
         ran := current :: !ran;
         if current = blocked
         then (
           Eio.Promise.resolve signal_blocked_started ();
           try Eio.Fiber.await_cancel () with
           | Eio.Cancel.Cancelled _ as exn ->
             blocked_cancelled := true;
             raise exn)
         else result
       in
       let keeper_name = "closed-response" in
       let lane : Github.login_lane =
         { run_login =
             (fun ~scopes:_ ~on_stdout_chunk:_ ~on_stderr_chunk:_ ->
               stage Login (Unix.WEXITED 0, "", ""))
         ; run_login_with_token =
             (fun ~token:_ -> Alcotest.fail "a device-flow login sent a token")
         ; secure_after_login = (fun () -> stage Securing (Ok ()))
         ; observe_after_login =
             (fun () -> stage Observation (Ok (observation_fixture keeper_name)))
         }
       in
       let outcome =
         Eio.Time.with_timeout clock login_patience_sec (fun () ->
           let result, () =
             Eio.Fiber.pair
               (fun () ->
                  Github.stream_login
                    ~config
                    ~keeper_name
                    ~scopes:[]
                    ~make_lane:(fun () -> stage Shaping (Ok lane))
                    ~is_closed:(fun () -> !closed)
                    ~send_event:(fun event _ -> events := event :: !events))
               (fun () ->
                  Eio.Promise.await blocked_started;
                  closed := true)
           in
           Ok result)
       in
       match outcome with
       | Error `Timeout ->
         Alcotest.failf "closing the response left the %s running" name
       | Ok result ->
         Alcotest.(check (result unit string))
           (name ^ ": a closed response ends the login quietly")
           (Ok ())
           result;
         Alcotest.(check bool) (name ^ ": the running stage was cancelled") true
           !blocked_cancelled;
         Alcotest.(check (list login_stage_testable))
           (name ^ ": nothing after the running stage started")
           (stages_run_until watched)
           (List.rev !ran);
         Alcotest.(check (list string)) (name ^ ": no event reached a closed response")
           []
           !events)
    [ Watched_shaping; Watched_login; Watched_observation ]
;;

(* Longer than the response's watch takes to see a close, as the endpoint's
   chmod round trips are. *)
let securing_round_trip_sec = 0.5

(* A login that exited 0 has written its credential. The operator leaving
   while it is secured must not leave it unsecured, and the observation that
   only the operator would read is not taken. *)
let test_closed_response_still_secures_a_finished_login () =
  with_temp_base
  @@ fun _ config ->
  with_login_clock
  @@ fun clock ->
  let closed = ref false in
  let ran = ref [] in
  let events = ref [] in
  let keeper_name = "secured-after-close" in
  let lane : Github.login_lane =
    { run_login =
        (fun ~scopes:_ ~on_stdout_chunk:_ ~on_stderr_chunk:_ ->
          ran := Login :: !ran;
          Unix.WEXITED 0, "", "")
    ; run_login_with_token =
        (fun ~token:_ -> Alcotest.fail "a device-flow login sent a token")
    ; secure_after_login =
        (fun () ->
          closed := true;
          Eio.Time.sleep clock securing_round_trip_sec;
          ran := Securing :: !ran;
          Ok ())
    ; observe_after_login =
        (fun () ->
          ran := Observation :: !ran;
          Ok (observation_fixture keeper_name))
    }
  in
  match
    Eio.Time.with_timeout clock login_patience_sec (fun () ->
      Ok
        (Github.stream_login
           ~config
           ~keeper_name
           ~scopes:[]
           ~make_lane:(fun () -> Ok lane)
           ~is_closed:(fun () -> !closed)
           ~send_event:(fun event _ -> events := event :: !events)))
  with
  | Error `Timeout -> Alcotest.fail "a login closed while it was secured did not end"
  | Ok result ->
    Alcotest.(check (result unit string)) "the login ends quietly" (Ok ()) result;
    Alcotest.(check (list login_stage_testable))
      "securing finished and the observation was not taken"
      [ Login; Securing ]
      (List.rev !ran);
    Alcotest.(check (list string)) "no event reached a closed response" [] !events
;;

(* Where a close lands on a login whose gh exits 0. An HTTP/2 stream reset
   cancels the whole fiber the response runs in, as well as turning the
   response closed; an HTTP/1.1 close found by a keepalive only turns it
   closed. *)
type close_at_exit =
  | Reset_while_securing
  | Reset_as_login_exits
  | Output_after_close

let close_at_exit_name = function
  | Reset_while_securing -> "stream reset while securing"
  | Reset_as_login_exits -> "stream reset as gh exits 0"
  | Output_after_close -> "gh output after the close"
;;

exception Stream_reset_fixture

(* A login that exited 0 has written its credential, wherever the close lands
   and whichever transport carried it: securing runs to its end, and the
   observation that only the operator would read is not taken. *)
let test_close_never_skips_securing_an_exit_zero () =
  with_temp_base
  @@ fun _ config ->
  List.iter
    (fun close_at ->
       let name = close_at_exit_name close_at in
       with_login_clock
       @@ fun clock ->
       let closed = ref false in
       let ran = ref [] in
       let events = ref [] in
       let keeper_name = "closed-at-exit" in
       let result =
         Eio.Time.with_timeout clock login_patience_sec (fun () ->
           Eio.Cancel.sub (fun response_fiber ->
             let reset () =
               closed := true;
               Eio.Cancel.cancel response_fiber Stream_reset_fixture
             in
             let lane : Github.login_lane =
               { run_login =
                   (fun ~scopes:_ ~on_stdout_chunk ~on_stderr_chunk:_ ->
                     ran := Login :: !ran;
                     (match close_at with
                      | Reset_as_login_exits -> reset ()
                      | Output_after_close ->
                        closed := true;
                        on_stdout_chunk "Logged in as octocat\n"
                      | Reset_while_securing -> ());
                     Unix.WEXITED 0, "", "")
               ; run_login_with_token =
                   (fun ~token:_ -> Alcotest.fail "a device-flow login sent a token")
               ; secure_after_login =
                   (fun () ->
                     (match close_at with
                      | Reset_while_securing -> reset ()
                      | Reset_as_login_exits | Output_after_close -> ());
                     Eio.Time.sleep clock securing_round_trip_sec;
                     ran := Securing :: !ran;
                     Ok ())
               ; observe_after_login =
                   (fun () ->
                     ran := Observation :: !ran;
                     Ok (observation_fixture keeper_name))
               }
             in
             Ok
               (Github.stream_login
                  ~config
                  ~keeper_name
                  ~scopes:[]
                  ~make_lane:(fun () -> Ok lane)
                  ~is_closed:(fun () -> !closed)
                  ~send_event:(fun event _ -> events := event :: !events))))
       in
       match result with
       | Error `Timeout -> Alcotest.failf "%s: the login did not end" name
       | Ok result ->
         Alcotest.(check (result unit string))
           (name ^ ": the login ends quietly")
           (Ok ())
           result;
         Alcotest.(check (list login_stage_testable))
           (name ^ ": securing finished and the observation was not taken")
           [ Login; Securing ]
           (List.rev !ran);
         Alcotest.(check (list string))
           (name ^ ": no event reached a closed response")
           []
           !events)
    [ Reset_while_securing; Reset_as_login_exits; Output_after_close ]
;;

let () =
  Alcotest.run
    "keeper GitHub identity"
    [ ( "contract"
      , [ Alcotest.test_case "environment isolation" `Quick test_pure_environment_contract
        ; Alcotest.test_case
            "login argv carries only chosen scopes"
            `Quick
            test_login_argv_carries_only_chosen_scopes
        ; Alcotest.test_case "login scopes from the query" `Quick test_login_scopes_of_query
        ; Alcotest.test_case "probe output shapes" `Quick test_probe_output_shapes
        ; Alcotest.test_case
            "fake gh login and effective identity"
            `Quick
            test_fake_gh_login_and_effective_identity
        ; Alcotest.test_case
            "fake gh set token and argv"
            `Quick
            test_fake_gh_set_token
        ; Alcotest.test_case "login requires both accounts" `Quick
            test_login_must_verify_both_accounts
        ; Alcotest.test_case
            "logout changes only the Keeper's directory" `Quick test_local_logout_preserves_other_logins
        ; Alcotest.test_case
            "config directory keeps ancestor mode"
            `Quick
            test_config_dir_does_not_chmod_ancestor
        ; Alcotest.test_case
            "config directory rejects symlink"
            `Quick
            test_config_dir_rejects_symlink
        ; Alcotest.test_case
            "credential file rejects symlink"
            `Quick
            test_config_dir_rejects_credential_symlink
        ; Alcotest.test_case
            "tool projection is nonblocking without identity"
            `Quick
            test_tool_projection_is_nonblocking_without_identity
        ; Alcotest.test_case
            "empty existing identity remains unconfigured"
            `Quick
            test_empty_existing_identity_remains_unconfigured
        ; Alcotest.test_case
            "malformed hosts yaml is rejected"
            `Quick
            test_malformed_hosts_yaml_is_rejected
        ; Alcotest.test_case
            "local snapshot cleanup does not follow replacement symlink"
            `Quick
            test_local_snapshot_cleanup_does_not_follow_replacement_symlink
        ; Alcotest.test_case
            "observation does not provision missing identity"
            `Quick
            test_observe_does_not_provision_missing_identity
        ; Alcotest.test_case
            "tool projection uses safe existing identity"
            `Quick
            test_tool_projection_uses_safe_existing_identity
        ; Alcotest.test_case
            "tool projection rejects malformed identity"
            `Quick
            test_tool_projection_rejects_malformed_identity
        ; Alcotest.test_case "capture publishes original bytes after login changes" `Quick
            test_capture_publishes_the_same_bytes_after_login_changes
        ; Alcotest.test_case "unconfigured capture does not provision identity" `Quick
            test_unconfigured_capture_does_not_provision_identity
        ; Alcotest.test_case "captured file set rejects incomplete or changed wiring" `Quick
            test_captured_file_set_rejects_incomplete_or_changed_wiring
        ; Alcotest.test_case "cancelled caller removes credential snapshot" `Quick
            test_snapshot_cleanup_removes_credentials_from_a_cancelled_caller
        ; Alcotest.test_case
            "tool projection rejects permissive identity"
            `Quick
            test_tool_projection_rejects_permissive_identity
        ; Alcotest.test_case
            "run_inherited propagates child exit status"
            `Quick
            test_run_inherited_returns_child_exit_status
        ; Alcotest.test_case
            "run_inherited times out a hung subprocess"
            `Quick
            test_run_inherited_times_out_hung_subprocess
        ; Alcotest.test_case
            "run_inherited empty argv yields 127"
            `Quick
            test_run_inherited_empty_argv_is_127
        ; Alcotest.test_case
            "stored_token reads the host scalar"
            `Quick
            test_stored_token_reads_the_host_scalar
        ; Alcotest.test_case
            "stored_token refuses an account that is not in use"
            `Quick
            test_stored_token_refuses_an_account_that_is_not_in_use
        ; Alcotest.test_case
            "a login edited by hand reads as gh reads it"
            `Quick
            test_a_login_edited_by_hand_reads_as_gh_reads_it
        ; Alcotest.test_case
            "stored_token is scoped to the named host"
            `Quick
            test_stored_token_is_scoped_to_the_named_host
        ; Alcotest.test_case
            "stored_token refuses a logged-out identity"
            `Quick
            test_stored_token_refuses_a_logged_out_identity
        ; Alcotest.test_case
            "stored_token refuses a keeper with no identity"
            `Quick
            test_stored_token_refuses_a_keeper_with_no_identity
        ; Alcotest.test_case
            "stored_token follows a relogin"
            `Quick
            test_stored_token_follows_a_relogin
        ; Alcotest.test_case
            "stored_token reads the login directory"
            `Quick
            test_stored_token_reads_the_login_directory
        ; Alcotest.test_case
            "persistent container commits under the keeper name without login"
            `Quick
            test_persistent_container_commits_under_the_keeper_name_without_login
        ; Alcotest.test_case
            "persistent container commits under the keeper name with login"
            `Quick
            test_persistent_container_commits_under_the_keeper_name_with_login
        ; Alcotest.test_case
            "persistent gitconfig survives adoption and token rotation"
            `Quick
            test_persistent_gitconfig_survives_adoption_and_token_rotation
        ; Alcotest.test_case
            "persistent gitconfig follows a host change"
            `Quick
            test_persistent_gitconfig_follows_a_host_change
        ] )
    ; ( "login stream"
      , [ Alcotest.test_case
            "a closed response stops the running stage"
            `Quick
            test_closed_response_stops_the_running_stage
        ; Alcotest.test_case
            "a closed response still secures a finished login"
            `Quick
            test_closed_response_still_secures_a_finished_login
        ; Alcotest.test_case
            "no close skips securing a login that exited 0"
            `Quick
            test_close_never_skips_securing_an_exit_zero
        ] )
    ]
;;
