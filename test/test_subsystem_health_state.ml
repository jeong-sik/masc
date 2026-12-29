open Alcotest
module Health = Masc.Subsystem_health
module State = Masc.Subsystem_health_state

let row name =
  Health.observations ()
  |> List.find (fun (r : State.observation) -> r.name = name)
;;

let wire name =
  Health.to_yojson (Health.observations ()) |> Yojson.Safe.Util.member (State.name name)
;;

let status name expected =
  check string (State.name name) expected Yojson.Safe.Util.(wire name |> member "status" |> to_string)
;;

let test_state () =
  let initial, a = State.register State.empty Session_cleanup ~at:1. in
  let running = State.apply initial a ~at:2. Start in
  let active = State.apply running a ~at:3. Progress in
  let dead = State.apply active a ~at:4. Crash in
  let stale = State.apply dead a ~at:5. Progress in
  let restarted, b = State.register stale Session_cleanup ~at:6. in
  let late = State.apply restarted a ~at:7. Crash in
  let fresh = State.apply late b ~at:8. Start in
  let both, _ = State.register fresh Discord_presence ~at:9. in
  let current s = List.hd (State.entries s) in
  check bool "registration does not start a fiber" true ((current initial).status = Registered);
  check bool "starting does not invent a pass" true ((current running).last_progress_at = None);
  check bool "completion is terminal" true (current stale = current dead);
  check (option (float 0.)) "last real progress" (Some 3.) (current dead).last_progress_at;
  check bool "old exception cannot stop new registration" true ((current fresh).status = Alive);
  check (option (float 0.)) "no previous pass retained" None (current fresh).last_progress_at;
  check (option (float 0.)) "no previous crash retained" None (current fresh).ended_at;
  check (list string) "ordered"
    ["discord_presence"; "session_cleanup"]
    (List.map (fun (r : State.observation) -> State.name r.name) (State.entries both))
;;

let enabled () = true

let test_boot () =
  let job = Health.register Keeper_autoboot in
  status Keeper_autoboot "registered";
  Health.run job ~enabled:(fun () -> false) (fun ~progress:_ -> fail "disabled job ran");
  status Keeper_autoboot "disabled";
  check bool "disabled never started" true ((row Keeper_autoboot).started_at = None);
  let recover = Health.register Keeper_shutdown_recovery in
  Health.run recover ~enabled (fun ~progress:_ -> Returned);
  status Keeper_shutdown_recovery "completed";
  check bool "empty recovery has no progress" true ((row Keeper_shutdown_recovery).last_progress_at = None);
  let retry = Health.register Keeper_shutdown_recovery in
  Health.run retry ~enabled (fun ~progress -> progress (); Failed_items 2);
  status Keeper_shutdown_recovery "completed_with_errors";
  check int "reports failed items" 2
    Yojson.Safe.Util.(wire Keeper_shutdown_recovery |> member "failed_items" |> to_int)
;;

let test_loop () =
  let observe perform = Health.run (Health.register Session_cleanup) ~enabled perform in
  observe (fun ~progress ->
    status Session_cleanup "alive";
    check bool "no invented progress" true ((row Session_cleanup).last_progress_at = None);
    progress ();
    check bool "pass observed" true (Option.is_some (row Session_cleanup).last_progress_at);
    Returned);
  status Session_cleanup "stopped";
  (match observe (fun ~progress:_ -> raise Exit) with
   | exception Exit -> ()
   | () -> fail "lost the exception");
  status Session_cleanup "dead";
  check bool "crash time retained" true
    Yojson.Safe.Util.(wire Session_cleanup |> member "crashed_at" |> to_number |> Float.is_finite);
  (match observe (fun ~progress:_ -> raise (Eio.Cancel.Cancelled Exit)) with
   | exception Eio.Cancel.Cancelled Exit -> ()
   | () -> fail "lost cancellation");
  status Session_cleanup "cancelled";
  check bool "cancel is not a crash" true Yojson.Safe.Util.(wire Session_cleanup |> member "crashed_at" = `Null)
;;

let () =
  run "subsystem health"
    [ "observations",
      [ test_case "timestamps and late callbacks" `Quick test_state
      ; test_case "disabled and completed boot jobs" `Quick test_boot
      ; test_case "return, exception, cancellation" `Quick test_loop
      ] ]
;;
