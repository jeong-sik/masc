open Alcotest
open Masc

module F = Rocq_fixture
module R = Dashboard_rocq
module Source = Server_rocq_source_events
module Plan = Server_rocq_source_plan

let write path bytes =
  Out_channel.with_open_bin path (fun out -> output_string out bytes)
;;

let with_checkout f =
  let base = Filename.temp_dir "rocq-source-events-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
  let root = Filename.concat base "checkout" in
  Masc_test_deps.with_process_env "MASC_LAUNCH_SOURCE_ROOT" (Some root) @@ fun () ->
  f root
;;

let prepare root =
  Unix.mkdir root 0o700;
  F.create ~root;
  write (Filename.concat root "proofs/suites.tsv") F.registry
;;

let publish root =
  let file = Filename.concat root in
  let mkdir dir = if not (Sys.file_exists (file dir)) then Unix.mkdir (file dir) 0o700 in
  mkdir "artifacts";
  mkdir "artifacts/rocq";
  let stage = file "artifacts/rocq/pending" in
  write stage F.report;
  Unix.rename stage (R.report_path ~root)
;;

let ready () = Yojson.Safe.Util.member "status" (Source.health_json ()) = `String "ok"

(* Count only notifications received under confirmed coverage. Read the
   actual observation after each change without assuming event multiplicity. *)
let observe f =
  Eio_main.run @@ fun env ->
  let signal = Eio.Condition.create () in
  let deliveries = ref 0 in
  let unsubscribe = Dashboard_observation_commit.subscribe (function
    | Process `Verification_rocq when ready () ->
      incr deliveries; Eio.Condition.broadcast signal
    | _ -> ()) in
  Fun.protect ~finally:unsubscribe @@ fun () ->
  let update action =
    let before = !deliveries in
    action ();
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
      while !deliveries = before do Eio.Condition.await_no_mutex signal done);
    R.snapshot ()
  in
  Eio.Switch.run (fun sw ->
    let start () =
      Source.start ~sw ~mono_clock:(Eio.Stdenv.mono_clock env)
    in
    f (update start) update);
  check bool "stopped observation" false (ready ())
;;

let verified = function
  | R.Verified { inputs_sha256; results = [_, 3]; _ } ->
    check string "actual receipt" F.digest (Agent_core_sha256.to_hex inputs_sha256)
  | Stale (_, reason) | Unavailable reason -> fail (R.problem_code reason)
  | _ -> fail "expected verified receipt"
;;

let pending = function R.Not_run [_] -> () | _ -> fail "expected only a registry"
let stale why = function
  | R.Stale ([_], reason) when reason = why -> ()
  | _ -> fail ("expected " ^ R.problem_code why)
;;

let publication () =
  with_checkout @@ fun root ->
  prepare root;
  let report = R.report_path ~root and registry = Filename.concat root "proofs/suites.tsv" in
  observe @@ fun initial update ->
  pending initial;
  verified (update (fun () -> publish root));
  stale Invalid_report (update (fun () -> write report "{"));
  verified (update (fun () -> publish root));
  (match update (fun () -> write registry "") with
   | Unavailable Invalid_registry -> () | _ -> fail "invalid registry");
  verified (update (fun () -> write registry F.registry));
  pending (update (fun () -> Unix.unlink report));
  verified (update (fun () -> publish root))
;;

let inputs () =
  with_checkout @@ fun root ->
  prepare root;
  publish root;
  let file = Filename.concat root in
  observe @@ fun initial update ->
  verified initial;
  List.iter (fun name ->
    stale Inputs_changed (update (fun () -> write (file name) (String.uppercase_ascii name)));
    verified (update (fun () -> write (file name) name))) F.files;
  let replace bytes =
    write (file "temporary") bytes;
    Unix.rename (file "temporary") (file "proofs/demo/Demo.v")
  in
  stale Inputs_changed (update (fun () -> replace "new proof"));
  verified (update (fun () -> replace "proofs/demo/Demo.v"));
  let nested = file "lib/new" and extra = file "lib/new/extra_laws.mli" in
  stale Inventory_changed (update (fun () -> Unix.mkdir nested 0o700; write extra "val a : int"));
  verified (update (fun () -> Unix.unlink extra));
  let blocker = file "lib/new/blocked" in
  stale Inventory_changed (update (fun () -> Unix.mkfifo blocker 0o600));
  verified (update (fun () -> Unix.unlink blocker))
;;

let checkout () =
  with_checkout @@ fun root ->
  let missing = function R.Unavailable No_registry -> () | _ -> fail "expected missing checkout" in
  observe @@ fun initial update ->
  missing initial;
  pending (update (fun () -> prepare root));
  verified (update (fun () -> publish root));
  let old = root ^ "-old" in
  missing (update (fun () -> Unix.rename root old));
  verified (update (fun () -> Unix.rename old root));
  stale Inputs_changed (update (fun () -> write (Filename.concat root "proofs/verify.sh") ""))
;;

let scan () = match Plan.scan () with
  | Ok plan -> plan
  | Error error -> fail (Unix.error_message error)
;;

let guards () =
  with_checkout @@ fun root ->
  let file = Filename.concat root in
  prepare root;
  let inventory = scan () in
  let watched plan name =
    let stat = Unix.stat (file name) in
    List.exists (fun (t : Native_file_change.target) ->
      t.device = stat.st_dev && t.inode = stat.st_ino) (Plan.targets plan)
  in
  check bool "skip the library without a receipt" false (watched inventory "lib");
  publish root;
  let plan = scan () in
  check bool "observe composition verifier" true (watched plan "proofs/composition_report.py");
  check bool "include extraction after publication" true (watched plan "lib/demo/demo_laws.ml");
  write (file "lib/demo/other.ml") "ordinary source";
  write (file "artifacts/rocq/next") "not published";
  check bool "no drift for unrelated output" true
    (Plan.drift plan (Plan.targets plan) = Ok false);
  let outside = file "outside" in
  Unix.mkdir outside 0o700;
  write (file "outside/New.v") "external";
  Unix.symlink outside (file "proofs/link");
  check bool "link invalidates the inventory" true
    (Plan.drift plan (Plan.targets plan) = Ok true);
  let blocked = scan () in
  check bool "do not register symlink destinations" false (watched blocked "outside");
  check bool "do not register files behind links" false (watched blocked "outside/New.v");
  Unix.unlink (file "proofs/link");
  Unix.rename (file "artifacts/rocq") (file "old");
  Unix.symlink (file "old") (file "artifacts/rocq");
  check bool "do not follow a substituted report parent" false (watched (scan ()) "old/verified.json")
;;

let control_spelling () =
  with_checkout @@ fun root ->
  prepare root;
  publish root;
  let fixed = Filename.concat root "proofs/verify.sh" in
  let renamed = Filename.concat root "proofs/VERIFY.sh" in
  Unix.rename fixed renamed;
  observe @@ fun initial update ->
  if Sys.file_exists fixed then (
    (* The fixed name still resolves on a case-insensitive checkout. *)
    verified initial;
    stale Inputs_changed (update (fun () -> write renamed "new verifier")))
  else (
    stale Unreadable_source initial;
    verified (update (fun () -> Unix.rename renamed fixed)))
;;

let aliases () =
  with_checkout @@ fun root ->
  prepare root;
  publish root;
  let file = Filename.concat root in
  let original = file "proofs/demo/Demo.v" and alias = file "proofs/demo/Also.v" in
  Unix.link original alias;
  observe @@ fun initial update ->
  stale Inventory_changed initial;
  verified (update (fun () -> Unix.unlink alias));
  stale Inputs_changed (update (fun () -> write original "different"))
;;

let overlapping () =
  with_checkout @@ fun root ->
  prepare root;
  publish root;
  Eio_main.run @@ fun env ->
  let mono_clock = Eio.Stdenv.mono_clock env in
  let bind sw =
    let live, mark = Eio.Promise.create () in
    let remove = Dashboard_observation_commit.subscribe (function
      | Process `Verification_rocq when ready () && not (Eio.Promise.is_resolved live) ->
        Eio.Promise.resolve mark ()
      | _ -> ()) in
    Fun.protect ~finally:remove @@ fun () ->
    Source.start ~sw ~mono_clock;
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () -> Eio.Promise.await live)
  in
  Eio.Switch.run (fun newest ->
    Eio.Switch.run (fun oldest ->
      bind oldest;
      bind newest);
    check bool "retiring the old owner preserves the new one" true (ready ());
    let changed, deliver = Eio.Promise.create () in
    let remove = Dashboard_observation_commit.subscribe (function
      | Process `Verification_rocq when ready () && not (Eio.Promise.is_resolved changed) ->
        Eio.Promise.resolve deliver ()
      | _ -> ()) in
    Fun.protect ~finally:remove @@ fun () ->
    write (R.report_path ~root) "{";
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
      Eio.Promise.await changed);
    stale Invalid_report (R.snapshot ()));
  check bool "last owner stopped" false (ready ())
;;

let recovery () =
  with_checkout @@ fun parent ->
  Unix.symlink parent parent;
  let root = Filename.concat parent "current" in
  Masc_test_deps.with_process_env "MASC_LAUNCH_SOURCE_ROOT" (Some root) @@ fun () ->
  Eio_main.run @@ fun env ->
  let signal = Eio.Condition.create () and recovered = ref false in
  let changed () = Eio.Condition.broadcast signal in
  let remove = Dashboard_observation_commit.subscribe (function
    | Process `Verification_rocq -> if ready () then recovered := true; changed ()
    | _ -> ()) in
  Fun.protect ~finally:remove @@ fun () ->
  let await predicate =
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
      while not (predicate ()) do Eio.Condition.await_no_mutex signal done) in
  let health () =
    Server_health_rollup.operator_summary
      ~sections:[ "rocq_source_observation", Source.health_json () ]
      ~keeper_config_schema_status:"ok"
      ~keeper_config_schema_blocking:false ~keeper_config_schema_terminal_reason:""
      ~keeper_config_operator_action_required:false in
  Eio.Switch.run @@ fun sw ->
  Source.start ~sw ~mono_clock:(Eio.Stdenv.mono_clock env);
  await (fun () -> (health ()).operator_action_required);
  check bool "failed observer has no confirmed coverage" false !recovered;
  Unix.unlink parent;
  Unix.mkdir parent 0o700;
  prepare root;
  publish root;
  await (fun () -> !recovered);
  check bool "recovery clears operator action" false (health ()).operator_action_required;
  verified (R.snapshot ())
;;

let () =
  run "rocq_source_events"
    [ "observation",
      [ test_case "publish, supersede, invalidate and recreate" `Quick publication
      ; test_case "proof, extraction, verifier, roster and special files" `Quick inputs
      ; test_case "missing and replaced checkout" `Quick checkout
      ; test_case "guard scope, unrelated writes and symlink barriers" `Quick guards
      ; test_case "the fixed verifier path follows filesystem name resolution" `Quick control_spelling
      ; test_case "one native binding per inode retains path coverage" `Quick aliases
      ; test_case "old switch exit cannot stop newer coverage" `Quick overlapping
      ; test_case "coverage failure reaches health and recovery reissues" `Quick recovery ] ]
;;
