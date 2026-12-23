open Alcotest
module Commit = Masc.Dashboard_observation_commit

let fixture f = Eio_main.run (fun env ->
  let previous = Fs_compat.get_fs_opt () in
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base = Masc_test_deps.setup_test_workspace () in
  let config = Masc.Workspace.default_config base in
  Fun.protect ~finally:(fun () ->
    Masc_test_deps.cleanup_test_workspace base;
    match previous with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
    (fun () -> f config))

let goal_events config =
  let path = Goal_store.goal_events_path config in
  if not (Sys.file_exists path) then 0
  else Fs_compat.load_file path |> String.split_on_char '\n' |> List.filter (( <> ) "") |> List.length

let test_original_writers_notify_their_store () = fixture (fun config ->
  let commits = ref [] and goal_owners = ref [] in
  let remove = Commit.subscribe (fun change -> commits := change :: !commits) in
  let remove_goal = Goal_event_observation.subscribe (fun ~base_path ->
    goal_owners := base_path :: !goal_owners) in
  Fun.protect ~finally:(fun () -> remove (); remove_goal ()) (fun () ->
    let before = goal_events config in
    Masc.Telemetry_eio.track_agent_session_bound config ~agent_id:"source-fixture" ();
    Masc.Tool_usage_log.init ~base_path:config.base_path ();
    Masc.Tool_usage_log.log_call ~on_io_failure:(fun ~site:_ exn -> raise exn)
      ~tool_name:"source-fixture" ~disposition:(Tool_result.Completed ()) ~caller:None;
    let result = Goal_store.append_audit_event config
        (`Assoc ["ts", `Float (Time_compat.now ()); "event", `String "verified"]) in
    check bool "original goal transaction succeeds" true (Result.is_ok result);
    check int "the goal ledger gained one row" (before + 1) (goal_events config);
    check bool "actual flat-store writes reach the existing workspace Commit consumer" true
      (List.length (List.filter (function
        | Commit.Workspace {base_path; payload} ->
            base_path = config.base_path && payload.topic = `Telemetry && payload.scope = `Workspace
        | Commit.Process _ -> false) !commits) >= 2);
    check (list string) "goal leaf retains its actual workspace owner" [config.base_path] !goal_owners))

let test_goal_callback_cancellation_preserves_result () = fixture (fun config ->
  let before = goal_events config in
  let returned = ref false and failed = Goal_event_observation.failed_notifications () in
  let reason = Failure "source observer cancels its writer owner" in
  (match Eio.Cancel.sub (fun cancellation ->
    let remove = Goal_event_observation.subscribe (fun ~base_path:_ ->
      Eio.Cancel.cancel cancellation reason;
      raise (Eio.Cancel.Cancelled Exit)) in
    Fun.protect ~finally:remove (fun () ->
      let result = Goal_store.append_audit_event config
          (`Assoc ["ts", `Float (Time_compat.now ()); "event", `String "verified"]) in
      returned := Result.is_ok result;
      Eio.Fiber.check ())) with
  | () -> fail "actual owner cancellation disappeared"
  | exception Eio.Cancel.Cancelled actual when actual == reason -> ()
  | exception exn -> raise exn);
  check bool "the ledger returned its original successful result" true !returned;
  check int "failed observer is recorded" (failed + 1) (Goal_event_observation.failed_notifications ());
  check int "cancellation neither lost nor replayed the actual event" (before + 1) (goal_events config))

let test_cadence_handshake_notifies_both_transitions () =
  Eio_mock.Backend.run (fun () ->
    let clock = Eio_mock.Clock.make () and sleeping = Atomic.make false in
    let observed = ref [] in
    let failures = Masc.Keeper_keepalive_signal.failed_cadence_notifications () in
    let result = Masc.Keeper_keepalive_signal.interruptible_sleep
      ~cadence_sleeping:sleeping
      ~on_cadence_sleeping_changed:(fun () ->
        observed := Atomic.get sleeping :: !observed;
        raise Exit)
      ~clock ~stop:(Atomic.make false) ~wakeup:(Masc.Keeper_wake_flag.create ~base_path:"/sleep-test" ~keeper:"sleep-test") (fun () -> 0.0) in
    check bool "the original zero-duration sleep result is preserved" true
      (result = Masc.Keeper_keepalive_signal.Timeout);
    check (list bool) "actual entry and cleanup transitions both notify" [false; true] !observed;
    check bool "the handshake cleanup is committed" false (Atomic.get sleeping);
    check int "metadata failures do not replace either transition" (failures + 2)
      (Masc.Keeper_keepalive_signal.failed_cadence_notifications ());
    check bool "there is no healthy observation timer" false (Eio_mock.Clock.try_advance clock))

let () = run "telemetry authoritative source writes"
  ["source", [test_case "original writers and scoped metadata" `Quick test_original_writers_notify_their_store;
              test_case "observer cancellation preserves ledger result" `Quick test_goal_callback_cancellation_preserves_result;
              test_case "cadence entry and cleanup notify" `Quick test_cadence_handshake_notifies_both_transitions]]
