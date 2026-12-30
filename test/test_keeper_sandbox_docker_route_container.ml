open Test_keeper_sandbox_docker_route_fixture

module Workspace = Masc.Workspace

module Keeper_sandbox_runtime = Masc.Keeper_sandbox_runtime
module Keeper_turn_sandbox_runtime = Masc.Keeper_turn_sandbox_runtime

let with_docker_selection scenario =
  let script = {|#!/bin/sh
state_dir="$(dirname "$0")"
printf '%s\n' "$*" >> "$MASC_KEEPER_TEST_DOCKER_LOG"
case "$1" in
  info) printf '[]\n'; exit 0 ;;
  image) printf '[]\n'; exit 0 ;;
  inspect)
    for arg do name="$arg"; done
    retry="$MASC_KEEPER_TEST_DOCKER_LOG.retry"
    if [ -f "$retry" ]; then
      mv "$retry" "$retry.observed"
      printf 'inspection interrupted\n' >&2; exit 1
    fi
    if [ ! -f "$state_dir/$name" ]; then
      printf 'no such container\n' >&2; exit 1
    fi
    case "$3" in *State.Running*) printf 'true\n';; *) printf 'fixture-id\n';; esac
    exit 0 ;;
  run)
    shift
    while [ "$#" -gt 0 ]; do
      case "$1" in --name) name="$2"; shift 2;; *) shift;; esac
    done
    touch "$state_dir/$name"
    printf 'fixture-id\n'; exit 0 ;;
  ps) exit 0 ;;
  rm|stop) printf 'unexpected destructive action\n' >&2; exit 2 ;;
  *) printf 'unexpected fixture command\n' >&2; exit 2 ;;
esac
|} in
  with_fake_docker script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  let log_path = Filename.concat config.Workspace.base_path "docker-adoption.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_CLEANUP_ENABLED" "false" @@ fun () ->
  let sentinel = Filename.concat playground "existing-work.txt" in
  write_file sentinel "preserved workspace";
  let runtime image =
    Keeper_turn_sandbox_runtime.create ~config ~meta ~image:(Ok image) () in
  let select runtime =
    match Keeper_turn_sandbox_runtime.exec_argv ~validate_cached_container:true
      runtime ~cwd:playground ~command_argv:["printf"; "probe"] with
    | Error detail -> Alcotest.fail detail
    | Ok argv ->
      let name = match Keeper_turn_sandbox_runtime.For_testing.get_state runtime with
        | Running {container_name} -> container_name
        | Not_started -> Alcotest.fail "real Docker route never started" in
      Alcotest.(check bool) "exec targets selected persistent container" true
        (List.mem name argv);
      name in
  scenario ~runtime ~select ~log_path ~sentinel
;;

let test_image_change_selects_distinct_persistent_container () =
  with_docker_selection @@ fun ~runtime ~select ~log_path ~sentinel ->
  let old = runtime "fixture:old" in
  let first = select old in
  let same = select (runtime "fixture:old") in
  Alcotest.(check string) "same image adopts existing container" first same;
  let next = runtime "fixture:documents" in
  let second = select next in
  Alcotest.(check bool) "new image selects another container" false (first = second);
  Alcotest.(check string) "same new image adopts" second
    (select (runtime "fixture:documents"));
  Alcotest.(check string) "existing turn retains its container" first (select old);
  Alcotest.(check string) "workspace root survives image change"
    (Keeper_turn_sandbox_runtime.host_root old)
    (Keeper_turn_sandbox_runtime.host_root next);
  Alcotest.(check string) "workspace contents retained" "preserved workspace" (read_file sentinel);
  let lines = String.split_on_char '\n' (read_file log_path) in
  let runs = List.filter (String.starts_with ~prefix:"run ") lines in
  Alcotest.(check int) "only two actual Docker create subprocesses" 2 (List.length runs);
  List.iter (fun image ->
    Alcotest.(check bool) "creation uses requested image" true
      (List.exists (fun line -> List.mem image (String.split_on_char ' ' line)) runs))
    ["fixture:old"; "fixture:documents"];
  Alcotest.(check bool) "old container is never stopped or removed" false
    (List.exists (fun line -> String.starts_with ~prefix:"rm " line
                          || String.starts_with ~prefix:"stop " line) lines)

let test_reuse_depends_on_effective_limits () =
  let module Limits = Env_config_sandbox.Hardening in
  with_env Limits.memory_env "2g" @@ fun () ->
  with_env Limits.pids_limit_env "32" @@ fun () ->
  with_env Limits.nofile_limit_env "1024" @@ fun () ->
  with_env Limits.tmpfs_size_env "256m" @@ fun () ->
  with_docker_selection @@ fun ~runtime ~select ~log_path ~sentinel ->
  let fresh () = runtime "fixture:limits" in
  let first = fresh () in
  let original = select first in
  let current () = select (fresh ()) in
  let equivalent key value =
    with_env key value @@ fun () ->
    Alcotest.(check string) "the effective floor is unchanged" original (current ())
  in
  equivalent Limits.pids_limit_env "31";
  equivalent Limits.nofile_limit_env "512";
  let change (key, value, flag, expected) =
    let selected =
      with_env key value @@ fun () ->
      let name = current () in
      Alcotest.(check bool) "a changed limit selects a different guest" false (name = original);
      Alcotest.(check string) "matching turn adopts it" name (current ());
      Alcotest.(check string) "existing turn keeps its guest" original (select first);
      let retry = log_path ^ ".retry" in
      write_file retry flag;
      Alcotest.(check string) "same guest after a failed cached inspection" original (select first);
      Alcotest.(check string) "the fixture failed that probe" flag (read_file (retry ^ ".observed"));
      name
    in
    Alcotest.(check string) "restoring the settings reuses the first guest" original (current ());
    selected, flag, expected
  in
  let changes = List.map change
    [ Limits.memory_env, "512m", "--memory", "512m"
    ; Limits.pids_limit_env, "96", "--pids-limit", "96"
    ; Limits.nofile_limit_env, "4096", "--ulimit", "nofile=4096:4096"
    ; Limits.tmpfs_size_env, "64m", "--tmpfs", "/tmp:rw,nosuid,nodev,noexec,size=64m"
    ] in
  let rec argument flag = function
    | key :: value :: _ when key = flag -> Some value
    | _ :: rest -> argument flag rest
    | [] -> None
  in
  let starts = read_file log_path |> String.split_on_char '\n'
    |> List.filter_map (fun line -> match String.split_on_char ' ' line with
         | "run" :: args -> Some args
         | ("stop" | "rm") :: _ -> Alcotest.fail "a previous turn still owns that guest"
         | _ -> None)
  in
  Alcotest.(check int) "one start per effective configuration"
    (1 + List.length changes) (List.length starts);
  List.iter (fun (name, flag, expected) ->
    let observed = List.find_map (fun args ->
      if argument "--name" args = Some name then argument flag args else None) starts in
    Alcotest.(check (option string)) flag (Some expected) observed) changes;
  Alcotest.(check string) "workspace survives limit changes" "preserved workspace" (read_file sentinel)
;;

(* [docker run] exits 0 and the daemon is then asked about the container it
   made. The fake's [run] creates nothing it can later inspect; with the
   stall file present it also makes every later inspect and [ps] fail, as a
   daemon that stopped answering does. *)
let fake_docker_after_run_script = {|#!/bin/sh
state_dir="$(dirname "$0")"
printf '%s\n' "$*" >> "$MASC_KEEPER_TEST_DOCKER_LOG"
if [ -f "$state_dir/stalled" ]; then
  case "$1" in
    inspect|ps)
      printf 'Cannot connect to the Docker daemon: context deadline exceeded\n' >&2
      exit 1 ;;
  esac
fi
case "$1" in
  info) printf '[]\n'; exit 0 ;;
  image) printf '[]\n'; exit 0 ;;
  inspect)
    if [ -f "$state_dir/guest-created" ]; then
      printf 'true\n'
      if [ -f "$state_dir/inspect-always-times-out" ]; then exec sleep 10; fi
      if [ ! -f "$state_dir/inspect-attempted" ]; then
        touch "$state_dir/inspect-attempted"
        exec sleep 10
      fi
      exit 0
    fi
    printf 'no such container\n' >&2; exit 1 ;;
  run)
    if [ -f "$state_dir/stall-after-run" ]; then touch "$state_dir/stalled"; fi
    if [ -f "$state_dir/inspect-timeout" ]; then touch "$state_dir/guest-created"; fi
    printf 'fixture-id\n'; exit 0 ;;
  ps)
    if [ -f "$state_dir/guest-created" ]; then
      for arg do
        case "$arg" in name=*) printf '"%s"\n' "${arg#name=}" ;; esac
      done
    fi
    exit 0 ;;
  rm) exit 0 ;;
  *) printf 'unexpected fixture command\n' >&2; exit 2 ;;
esac
|}

type inspect_timeouts = Once | Always

let start_after_run ?inspect_timeouts ~stall_after_run () =
  with_fake_docker fake_docker_after_run_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  let log_path = Filename.concat config.Workspace.base_path "after-run.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_CLEANUP_ENABLED" "false" @@ fun () ->
  let mark name =
    write_file
      (Filename.concat (Filename.dirname (Sys.getenv "MASC_TEST_FAKE_DOCKER_PATH")) name)
      ""
  in
  if stall_after_run then mark "stall-after-run";
  let timeout_sec =
    match inspect_timeouts with
    | None -> None
    | Some timeouts ->
      mark "inspect-timeout";
      (match timeouts with Once -> () | Always -> mark "inspect-always-times-out");
      Some 0.5
  in
  let runtime =
    Keeper_turn_sandbox_runtime.create ~config ~meta ~image:(Ok "fixture:after-run") ()
  in
  let result =
    Keeper_turn_sandbox_runtime.exec_argv ?timeout_sec ~validate_cached_container:true runtime
      ~cwd:playground ~command_argv:[ "printf"; "probe" ]
  in
  let started =
    match Keeper_turn_sandbox_runtime.For_testing.get_state runtime with
    | Running _ -> true
    | Not_started -> false
  in
  result, started, String.split_on_char '\n' (read_file log_path)
;;

let ran_and_removed lines =
  ( List.exists (String.starts_with ~prefix:"run ") lines
  , List.exists (String.starts_with ~prefix:"rm ") lines )
;;

(* The daemon stalled after the run, so nobody can say whether the container
   is up. It is not removed; the next start probes the stable name again. *)
let test_a_stall_after_docker_run_does_not_remove_the_container () =
  let result, started, lines = start_after_run ~stall_after_run:true () in
  (match result with
   | Ok _ -> Alcotest.fail "a container nobody could ask about was used"
   | Error _ -> ());
  let ran, removed = ran_and_removed lines in
  Alcotest.(check bool) "the container was created" true ran;
  Alcotest.(check bool) "no rm after the run" false removed;
  Alcotest.(check bool) "the start is not recorded as running" false started
;;

(* The daemon answered and does not list the container: removed, as before. *)
let test_a_container_missing_after_docker_run_is_removed () =
  let result, started, lines = start_after_run ~stall_after_run:false () in
  (match result with
   | Ok _ -> Alcotest.fail "a container the daemon does not list was used"
   | Error _ -> ());
  let ran, removed = ran_and_removed lines in
  Alcotest.(check bool) "the container was created" true ran;
  Alcotest.(check bool) "the name is removed" true removed;
  Alcotest.(check bool) "the start is not recorded as running" false started
;;

let check_inspect_timeout_after_run ~inspect_timeouts () =
  let result, started, lines =
    start_after_run ~inspect_timeouts ~stall_after_run:false ()
  in
  let after_run =
    lines
    |> List.drop_while (fun line -> not (String.starts_with ~prefix:"run " line))
  in
  let inspections =
    List.filter (String.starts_with ~prefix:"inspect ") after_run
  in
  Alcotest.(check int) "one post-run retry" 2 (List.length inspections);
  let runs = List.filter (String.starts_with ~prefix:"run ") lines in
  Alcotest.(check int) "container created once" 1 (List.length runs);
  let _, removed = ran_and_removed lines in
  Alcotest.(check bool) "container preserved" false removed;
  match inspect_timeouts with
  | Once ->
    (match result with Ok _ -> () | Error detail -> Alcotest.fail detail);
    Alcotest.(check bool) "running after successful inspect" true started
  | Always ->
    (match result with
     | Ok _ -> Alcotest.fail "accepted stdout from a timed-out inspect"
     | Error detail ->
       Alcotest.(check bool) "the timeout survives captured stdout" true
         (message_mentions "docker inspect state probe timed out" detail));
    Alcotest.(check bool) "running state was not recorded" false started
;;

(* A stopped guest has its own work. Model what the daemon did separately
   from the reply the CLI could deliver. Moving the guest away also takes
   its work out of reach, even if [run] recreates the same name. *)
let fake_docker_guest_not_up_script = {|#!/bin/sh
state_dir="$(dirname "$0")"
printf '%s\n' "$*" >> "$MASC_KEEPER_TEST_DOCKER_LOG"
daemon_answers() {
  if [ -f "$state_dir/daemon-down" ]; then
    printf 'cannot reach the daemon\n' >&2; exit 1
  fi
}
case "$1" in
  info) printf '[]\n'; exit 0 ;;
  image) printf '[]\n'; exit 0 ;;
  inspect)
    daemon_answers
    if [ -f "$state_dir/guest-exists" ]; then
      case "$*" in
        *State.Running*)
          if [ -f "$state_dir/guest-up" ]; then printf 'true\n'; else printf 'false\n'; fi
          exit 0 ;;
        *) printf 'fixture-id\n'; exit 0 ;;
      esac
    fi
    printf 'no such container\n' >&2; exit 1 ;;
  run)
    touch "$state_dir/guest-exists"
    if [ -f "$state_dir/start-fails" ]; then touch "$state_dir/guest-up"; fi
    printf 'fixture-id\n'; exit 0 ;;
  start)
    if [ -f "$state_dir/start-brings-it-up" ]; then touch "$state_dir/guest-up"; fi
    if [ -f "$state_dir/start-loses-it" ]; then
      mv "$state_dir/guest-exists" "$state_dir/gone"
      mv "$state_dir/work" "$state_dir/lost"
    fi
    if [ -f "$state_dir/start-stops-the-daemon" ]; then touch "$state_dir/daemon-down"; fi
    if [ -f "$state_dir/start-fails" ]; then printf 'lost reply\n' >&2; exit 1; fi
    exit 0 ;;
  ps) daemon_answers; exit 0 ;;
  rm)
    if [ -f "$state_dir/work" ]; then mv "$state_dir/work" "$state_dir/removed"; fi
    exit 0 ;;
  *) printf 'unexpected fixture command\n' >&2; exit 2 ;;
esac
|}

(* What the daemon leaves behind after trying to start the stopped guest. *)
type after_docker_start =
  | Still_stopped
  | Up
  | Gone
  | Daemon_not_answering

type guest_before_start =
  | No_guest
  | Stopped_guest of after_docker_start

let start_with_guest_not_up ?(start_fails = false) ?(retry = false) guest =
  with_fake_docker fake_docker_guest_not_up_script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  let log_path = Filename.concat config.Workspace.base_path "guest-not-up.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_CLEANUP_ENABLED" "false" @@ fun () ->
  let file = Filename.concat (Filename.dirname (Sys.getenv "MASC_TEST_FAKE_DOCKER_PATH")) in
  let mark name = write_file (file name) "" in
  if start_fails then mark "start-fails";
  (match guest with
   | No_guest -> ()
   | Stopped_guest after_start ->
     mark "guest-exists";
     mark "work";
     (match after_start with
      | Still_stopped -> ()
      | Up -> mark "start-brings-it-up"
      | Gone -> mark "start-loses-it"
      | Daemon_not_answering -> mark "start-stops-the-daemon"));
  let runtime =
    Keeper_turn_sandbox_runtime.create ~config ~meta ~image:(Ok "fixture:guest-not-up") ()
  in
  let run () =
    Keeper_turn_sandbox_runtime.exec_argv ~validate_cached_container:true runtime
      ~cwd:playground ~command_argv:[ "printf"; "probe" ]
  in
  let result = run () in
  let result =
    if retry then (
      Alcotest.(check bool) "the first attempt failed" true (Result.is_error result);
      run ())
    else result
  in
  let started =
    match Keeper_turn_sandbox_runtime.For_testing.get_state runtime with
    | Running _ -> true
    | Not_started -> false
  in
  result, started, String.split_on_char '\n' (read_file log_path), Sys.file_exists (file "work")
;;

let docker_calls lines verb =
  List.exists (String.starts_with ~prefix:(verb ^ " ")) lines
;;

(* #52999: [docker run -d] exits 0 for a guest whose process ended at once.
   The start used to record it as running, and the failure surfaced later as
   the exit status of the first command. *)
let test_a_guest_stopped_after_docker_run_fails_the_start () =
  let result, started, lines, _ = start_with_guest_not_up No_guest in
  (match result with
   | Ok _ -> Alcotest.fail "a container whose process had ended was used"
   | Error detail ->
     Alcotest.(check bool)
       "the failure names the stopped guest"
       true
       (message_mentions "docker_container_stopped_after_run" detail));
  Alcotest.(check bool) "the container was created" true (docker_calls lines "run");
  Alcotest.(check bool) "it is kept for the next start" false (docker_calls lines "rm");
  Alcotest.(check bool) "the start is not recorded as running" false started
;;

(* The same for a guest that was already there, stopped: [docker start] exits
   0 and the guest is still not running. Whatever the probe then says, the
   guest is neither adopted nor recreated, and nothing is removed: a stopped
   one keeps its filesystem layer, and one whose state could not be read may
   be up. *)
let refused_restart after_start ~reason () =
  let result, started, lines, _ = start_with_guest_not_up (Stopped_guest after_start) in
  (match result with
   | Ok _ -> Alcotest.fail "a guest that is not running was adopted"
   | Error detail ->
     Alcotest.(check bool) ("the failure says " ^ reason) true
       (message_mentions reason detail));
  Alcotest.(check bool) "the guest was started" true (docker_calls lines "start");
  Alcotest.(check bool) "no second container is made" false (docker_calls lines "run");
  Alcotest.(check bool) "nothing is removed" false (docker_calls lines "rm");
  Alcotest.(check bool) "the start is not recorded as running" false started
;;

let test_a_guest_stopped_after_docker_start_fails_the_start =
  refused_restart Still_stopped ~reason:"docker_container_stopped_after_start"
;;

let test_a_guest_gone_after_docker_start_fails_the_start =
  refused_restart Gone ~reason:"docker_container_absent_after_start"
;;

let test_an_unread_state_after_docker_start_fails_the_start =
  refused_restart Daemon_not_answering
    ~reason:"docker_container_state_unknown_after_start"
;;

(* The path the refusals above leave open: a stopped guest that
   [docker start] does bring up is adopted. *)
let test_a_stopped_guest_that_comes_up_is_adopted () =
  let result, started, lines, work = start_with_guest_not_up (Stopped_guest Up) in
  (match result with
   | Ok _ -> ()
   | Error detail -> Alcotest.failf "a guest that came up was refused: %s" detail);
  Alcotest.(check bool) "the guest was started" true (docker_calls lines "start");
  Alcotest.(check bool) "no second container is made" false (docker_calls lines "run");
  Alcotest.(check bool) "the start is recorded as running" true started;
  Alcotest.(check bool) "the guest still has its work" true work
;;

let test_lost_docker_start_reply after_start () =
  let result, started, lines, work =
    start_with_guest_not_up ~start_fails:true ~retry:(after_start = Still_stopped)
      (Stopped_guest after_start)
  in
  let ready, recreate =
    match after_start with
    | Up -> true, false
    | Gone -> true, true
    | Still_stopped | Daemon_not_answering -> false, false
  in
  let attempts = List.filter (String.starts_with ~prefix:"start ") lines in
  Alcotest.(check int) "restart attempts" (if after_start = Still_stopped then 2 else 1)
    (List.length attempts);
  (match after_start, result with
   | Still_stopped, Error detail ->
     Alcotest.(check bool) "an operator can find the recovery tool" true
       (message_mentions "masc_keeper_sandbox_stop" detail);
     Alcotest.(check bool) "the recovery selects Docker containers too" true
       (message_mentions "container_kind=all" detail)
   | Up, _ | Gone, _ | Daemon_not_answering, _ | Still_stopped, Ok _ -> ());
  Alcotest.(check bool) "never force-remove after a failed reply" false (docker_calls lines "rm");
  Alcotest.(check bool) "only replace a confirmed missing guest" recreate (docker_calls lines "run");
  Alcotest.(check bool) "the guest keeps its work unless it vanished" (not recreate) work;
  Alcotest.(check bool) "only dispatch to a running guest" ready (Result.is_ok result);
  Alcotest.(check bool) "only remember a running guest" ready started
;;

(* The sandbox image declares VOLUME ["/tmp/keeper-creds"], so Docker mints a
   fresh anonymous volume for every container it starts. A removal that omits
   -v leaves that volume behind unnamed and unreferenced; 9,563 such orphans
   were observed in the daemon metadata index, and 4,795 again on 2026-09-01
   because only one of the five removal sites carried the flag. The flag now
   lives in the argv, so this pins the argv rather than each call site. *)
let test_container_removal_reclaims_anonymous_volumes () =
  let argv = Keeper_sandbox_runtime.docker_remove_argv "keeper-sandbox-probe" in
  let n = List.length argv in
  let tail = List.filteri (fun i _ -> i >= n - 4) argv in
  Alcotest.(check (list string))
    "removal argv ends in rm -f -v <container>"
    [ "rm"; "-f"; "-v"; "keeper-sandbox-probe" ]
    tail
;;

(* A container [earlier_of name] that an earlier version made under the same
   settings stays as it was, and the Keeper gets a new one, [name]. Answers the
   arguments of the [docker run] that made it. *)
let check_an_earlier_container_is_not_used ~earlier_runs ~network_mode ~earlier_of =
  let script = {|#!/bin/sh
state_dir="$(dirname "$0")"
printf '%s\n' "$*" >> "$MASC_KEEPER_TEST_DOCKER_LOG"
case "$1" in
  info) printf '[]\n'; exit 0 ;;
  image) printf '[]\n'; exit 0 ;;
  inspect)
    for arg do name="$arg"; done
    if [ -f "$state_dir/$name" ]; then cat "$state_dir/$name"; exit 0; fi
    printf 'no such container\n' >&2; exit 1 ;;
  ps)
    for container in "$state_dir"/masc-keeper-docker-*; do
      if [ -f "$container" ]; then printf '"%s"\n' "${container##*/}"; fi
    done
    exit 0 ;;
  run)
    while [ "$1" != --name ]; do shift; done
    printf 'true\n' > "$state_dir/$2"
    printf 'fixture-id\n'; exit 0 ;;
  *) printf 'unexpected fixture command\n' >&2; exit 2 ;;
esac
|} in
  with_fake_docker script @@ fun () ->
  setup ~sandbox:Keeper_types_profile_sandbox.Docker
  @@ fun ~config ~meta ~playground ->
  let log_path = Filename.concat config.Workspace.base_path "earlier-version.log" in
  with_env "MASC_KEEPER_TEST_DOCKER_LOG" log_path @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_CLEANUP_ENABLED" "false" @@ fun () ->
  let image = "fixture:earlier-version" in
  let runtime =
    Keeper_turn_sandbox_runtime.create ~config ~meta ~image:(Ok image) ~network_mode ()
  in
  let name = Keeper_turn_sandbox_runtime.For_testing.keeper_docker_container_name runtime in
  let earlier = earlier_of ~base_path:config.Workspace.base_path ~image name in
  Alcotest.(check bool) "the two have different names" false (String.equal earlier name);
  let earlier_container =
    Filename.concat (Filename.dirname (Sys.getenv "MASC_TEST_FAKE_DOCKER_PATH")) earlier
  in
  let earlier_state = string_of_bool earlier_runs ^ "\n" in
  write_file earlier_container earlier_state;
  (match
     Keeper_turn_sandbox_runtime.exec_argv ~validate_cached_container:true runtime
       ~cwd:playground ~command_argv:[ "printf"; "probe" ]
   with
   | Error detail -> Alcotest.failf "the Keeper got no container: %s" detail
   | Ok argv ->
     Alcotest.(check bool) "the command goes to the new container" true (List.mem name argv));
  let log = read_file log_path in
  Alcotest.(check bool) "a new container is made" true
    (docker_calls (String.split_on_char '\n' log) "run");
  Alcotest.(check bool) "no command names the earlier one" false
    (String_util.contains_substring log earlier);
  Alcotest.(check string) "it is as it was" earlier_state (read_file earlier_container);
  List.find_map
    (fun line ->
      match String.split_on_char ' ' line with
      | "run" :: arguments -> Some arguments
      | _ -> None)
    (String.split_on_char '\n' log)
  |> Option.value ~default:[]
;;

(* An earlier version mounted the account files from the tree that the Keeper
   writes, and Docker looks a mount up again, by its name, at each start. Its
   container has this version's name without the folder of those files. *)
let test_a_container_of_an_earlier_version_is_not_used ~earlier_runs () =
  let (_ : string list) =
    check_an_earlier_container_is_not_used ~earlier_runs
      ~network_mode:Keeper_types_profile_sandbox.Network_none
      ~earlier_of:(fun ~base_path:_ ~image name ->
        String.sub name 0 (String.rindex name '-' + 1) ^ Agent_core_sha256.hex image)
  in
  ()
;;

(* An earlier version mounted the server's configuration folder, and a container
   keeps its mounts. Its name covered the image and the folder of the account
   files, but not the shared parts of [.masc]. *)
let test_a_container_with_the_config_folder_is_not_used ~earlier_runs () =
  let (_ : string list) =
    check_an_earlier_container_is_not_used ~earlier_runs
      ~network_mode:Keeper_types_profile_sandbox.Network_none
      ~earlier_of:(fun ~base_path ~image name ->
        let identity_dir =
          Keeper_sandbox_runtime.docker_user_identity_dir ~base_path
            ~uid:(Unix.getuid ()) ~gid:(Unix.getgid ())
        in
        String.sub name 0 (String.rindex name '-' + 1)
        ^ Agent_core_sha256.hex (String.concat "\000" [ Agent_core_sha256.hex image; identity_dir ]))
  in
  ()
;;

(* An earlier version put [inherit] on the network of the host and named the
   container by the mode. A container keeps the network it was created on, so
   using that one would leave the Keeper on the network of the host. *)
let test_a_container_on_the_host_network_is_not_used ~earlier_runs () =
  let arguments =
    check_an_earlier_container_is_not_used ~earlier_runs
      ~network_mode:Keeper_types_profile_sandbox.Network_inherit
      ~earlier_of:(fun ~base_path:_ ~image:_ name ->
        String.concat "-"
          (List.map
             (function "bridge" -> "inherit" | segment -> segment)
             (String.split_on_char '-' name)))
  in
  let rec network = function
    | "--network" :: value :: _ -> Some value
    | _ :: rest -> network rest
    | [] -> None
  in
  Alcotest.(check (option string)) "the new one is on Docker's bridge" (Some "bridge")
    (network arguments)
;;

let suites =
  [ ( "container start, adoption and removal"
    , [ Alcotest.test_case
            "image change preserves old container and adopts matching image"
            `Quick test_image_change_selects_distinct_persistent_container
      ; Alcotest.test_case
            "a limit change selects a new guest and leaves the running turn intact"
            `Quick test_reuse_depends_on_effective_limits
      ; Alcotest.test_case
            "a stall after docker run does not remove the container"
            `Quick test_a_stall_after_docker_run_does_not_remove_the_container
      ; Alcotest.test_case "present container recovers after one inspect timeout"
            `Quick (check_inspect_timeout_after_run ~inspect_timeouts:Once)
      ; Alcotest.test_case "repeated inspect timeouts preserve the unknown state"
            `Quick (check_inspect_timeout_after_run ~inspect_timeouts:Always)
      ; Alcotest.test_case
            "a container missing after docker run is removed"
            `Quick test_a_container_missing_after_docker_run_is_removed
      ; Alcotest.test_case
            "a guest stopped after docker run fails the start"
            `Quick test_a_guest_stopped_after_docker_run_fails_the_start
      ; Alcotest.test_case
            "a guest stopped after docker start fails the start"
            `Quick test_a_guest_stopped_after_docker_start_fails_the_start
      ; Alcotest.test_case
            "a guest gone after docker start fails the start"
            `Quick test_a_guest_gone_after_docker_start_fails_the_start
      ; Alcotest.test_case
            "an unread state after docker start fails the start"
            `Quick test_an_unread_state_after_docker_start_fails_the_start
      ; Alcotest.test_case
            "a stopped guest that comes up is adopted"
            `Quick test_a_stopped_guest_that_comes_up_is_adopted
      ; Alcotest.test_case
            "lost start reply with a running guest"
            `Quick (test_lost_docker_start_reply Up)
      ; Alcotest.test_case
            "lost start reply with a stopped guest"
            `Quick (test_lost_docker_start_reply Still_stopped)
      ; Alcotest.test_case
            "lost start reply without a daemon answer"
            `Quick (test_lost_docker_start_reply Daemon_not_answering)
      ; Alcotest.test_case
            "lost start reply after removal by another party"
            `Quick (test_lost_docker_start_reply Gone)
      ; Alcotest.test_case
            "a stopped container of an earlier version is not started"
            `Quick (test_a_container_of_an_earlier_version_is_not_used ~earlier_runs:false)
      ; Alcotest.test_case
            "a running container of an earlier version is not adopted"
            `Quick (test_a_container_of_an_earlier_version_is_not_used ~earlier_runs:true)
      ; Alcotest.test_case
            "a stopped container with the configuration folder is not used"
            `Quick (test_a_container_with_the_config_folder_is_not_used ~earlier_runs:false)
      ; Alcotest.test_case
            "a running container with the configuration folder is not used"
            `Quick (test_a_container_with_the_config_folder_is_not_used ~earlier_runs:true)
      ; Alcotest.test_case
            "a stopped container on the host network is not used"
            `Quick (test_a_container_on_the_host_network_is_not_used ~earlier_runs:false)
      ; Alcotest.test_case
            "a running container on the host network is not used"
            `Quick (test_a_container_on_the_host_network_is_not_used ~earlier_runs:true)
      ; Alcotest.test_case
            "container removal reclaims anonymous volumes"
            `Quick
            test_container_removal_reclaims_anonymous_volumes
      ] )
  ]
