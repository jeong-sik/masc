(* A group check run on a checker box ({!Check_box_fixture}). *)

open Alcotest
open Masc
open Check_box_fixture

let refusal_text = function
  | Ok (endpoint : Exec_ssh_endpoint.t) -> "ok " ^ endpoint.name
  | Error (Keeper_sandbox_ssh.Check_box_registry_unread (_ : string)) -> "registry unread"
  | Error (Keeper_sandbox_ssh.Runner_unknown runner) -> "unknown " ^ runner
  | Error (Keeper_sandbox_ssh.Runner_open_to_keepers runner) -> "open " ^ runner
  | Error (Keeper_sandbox_ssh.Runner_shared_with_keeper { runner; keeper }) ->
    Printf.sprintf "%s shared with %s" runner keeper
  | Error (Keeper_sandbox_ssh.Runner_claim_unread { runner; keeper; detail = (_ : string) })
    -> Printf.sprintf "%s maybe used by %s" runner keeper
;;

let test_a_check_runs_only_where_no_keeper_reaches () =
  let base_path, _, _ = fixture () in
  let resolve runner =
    refusal_text (Keeper_sandbox_ssh.resolve_check_box ~base_path ~runner)
  in
  check string "a private account no Keeper runs on" "ok web-checker"
    (resolve "web-checker");
  check string "another name of the private account is private too" "ok checker-alias"
    (resolve "checker-alias");
  check string "an undeclared name" "unknown no-such-box" (resolve "no-such-box");
  check string "a shared account is open to every remote Keeper's call"
    "open open-box" (resolve "open-box");
  check string "another port is another account, and it is shared" "open other-port"
    (resolve "other-port");
  (* A Keeper that runs on the account under its other name makes the box
     that Keeper's, by account rather than by name. *)
  save_remote_keeper ~base_path "keeper-b" "checker-alias";
  check string "a Keeper on the account under another name"
    "web-checker shared with keeper-b" (resolve "web-checker");
  save_remote_keeper ~base_path "keeper-b" "build-box";
  check string "the Keeper moved off the account" "ok web-checker" (resolve "web-checker");
  (* A Keeper that names an endpoint the registry does not declare reaches
     no account. *)
  save_remote_keeper ~base_path "keeper-c" "gone-box";
  check string "a Keeper on an undeclared endpoint" "ok web-checker" (resolve "web-checker");
  save_keeper ~base_path "keeper-d" "[keeper\n";
  check string "a declaration that does not read may run there"
    "web-checker maybe used by keeper-d" (resolve "web-checker");
  save_remote_keeper ~base_path "keeper-e" "web-checker";
  check string "a Keeper known to run there is reported first"
    "web-checker shared with keeper-e" (resolve "web-checker")
;;

let run_id value =
  match Keeper_check_box_run.run_id_of_string value with
  | Ok id -> id
  | Error error -> fail error
;;

let test_run_ids_are_folder_names () =
  let accepted value =
    match Keeper_check_box_run.run_id_of_string value with
    | Ok id -> Keeper_check_box_run.run_id_to_string id = value
    | Error (_ : string) -> false
  in
  check bool "letters, digits and dashes" true (accepted "run-2026-12-16-a1");
  List.iter
    (fun value -> check bool ("refused: " ^ value) false (accepted value))
    [ ""; "-run"; "Run"; "run/1"; ".."; "run 1"; "run_1"; String.make 65 'a' ]
;;

let run_check ?(timeout_sec = 10) ?(runner = "web-checker") ~base_path ~ssh_bin ~id argv =
  Keeper_check_box_run.run ~ssh_bin ~base_path ~runner ~run_id:(run_id id) ~timeout_sec
    ~argv ~harness:"HARNESS-BYTES" ~deliverable:"DELIVERABLE-BYTES" ()
;;

let report_of = function
  | Ok (report : unit Keeper_check_box_run.report) -> report
  | Error refusal -> fail (Keeper_check_box_run.refusal_to_string refusal)
;;

let check_removed ~box_root ~id (report : unit Keeper_check_box_run.report) =
  let folder = run_folder ~box_root id in
  check string "the run's folder" folder report.run_root;
  (match report.cleanup with
   | Removed -> ()
   | Nothing_made -> fail "cleanup: nothing made"
   | Left detail -> fail ("cleanup: " ^ detail));
  check bool "the run's folder is removed" false (Sys.file_exists folder)
;;

let test_a_run_reads_its_two_files_in_its_own_folder () =
  with_eio_env
  @@ fun _ ->
  let base_path, box_root, ssh_bin = fixture () in
  let report =
    run_check ~base_path ~ssh_bin ~id:"run-1"
      [ "sh"; "-c"; "cat harness.tar; echo; cat deliverable.tar; echo; pwd" ]
    |> report_of
  in
  (match report.outcome with
   | Exited { status; stdout; stderr } ->
     check bool ("the command exited 0: " ^ stderr) true (status = Unix.WEXITED 0);
     check string "both files, read from the run's folder"
       (String.concat "\n"
          [ "HARNESS-BYTES"; "DELIVERABLE-BYTES"; report.run_root; "" ])
       stdout
   | Timed_out _ -> fail "timed out"
   | Box_failed { reason; _ } -> fail ("box failed: " ^ reason)
   | Command_unreached reason -> fail ("unreached: " ^ reason)
   | Stopped () -> fail "stopped"
   | Raised detail -> fail ("raised: " ^ detail));
  check string "the runner" "web-checker" report.runner;
  check_removed ~box_root ~id:"run-1" report;
  (* The folder is made and removed from the endpoint's root; the uploads
     and the command are jailed in the run's folder. *)
  let folder = run_folder ~box_root "run-1" in
  let at root program = Printf.sprintf "%s %s %s" root root program in
  check (list string) "where each request was rooted"
    [ at box_root "sh -c mkdir -p -- \"$1\" && mkdir -- \"$2\""
    ; at folder "sh -c cat > \"$1\""
    ; at folder "sh -c cat > \"$1\""
    ; at folder "sh -c cat harness.tar; echo; cat deliverable.tar; echo; pwd"
    ; at box_root "sh -c chmod -R u+rwX -- \"$1\" 2>/dev/null; rm -rf -- \"$1\""
    ]
    (List.filter
       (fun line -> not (String.ends_with ~suffix:"--probe" line))
       (requests base_path))
;;

let test_a_failing_command_is_its_own_result () =
  with_eio_env
  @@ fun _ ->
  let base_path, box_root, ssh_bin = fixture () in
  let report =
    run_check ~base_path ~ssh_bin ~id:"run-2" [ "sh"; "-c"; "echo partial; exit 3" ]
    |> report_of
  in
  (match report.outcome with
   | Exited { status; stdout; stderr = _ } ->
     check bool "the command's own exit 3" true (status = Unix.WEXITED 3);
     check string "its output" "partial\n" stdout
   | Timed_out _ | Box_failed _ | Command_unreached _ | Stopped () | Raised _ ->
     fail "expected the command's own exit 3");
  check_removed ~box_root ~id:"run-2" report
;;

let test_a_run_past_its_limit_is_timed_out () =
  with_eio_env
  @@ fun _ ->
  let base_path, box_root, ssh_bin = fixture () in
  let report =
    run_check ~timeout_sec:1 ~base_path ~ssh_bin ~id:"run-3"
      [ "sh"; "-c"; "echo started; exec sleep 30" ]
    |> report_of
  in
  (match report.outcome with
   | Timed_out { stdout; _ } -> check string "output before the limit" "started\n" stdout
   | Exited _ | Box_failed _ | Command_unreached _ | Stopped () | Raised _ ->
     fail "expected Timed_out");
  check_removed ~box_root ~id:"run-3" report
;;

(* A folder already there is another run's: the command does not run, and
   the folder is left as it was. *)
let test_a_folder_already_there_stops_the_run () =
  with_eio_env
  @@ fun _ ->
  let base_path, box_root, ssh_bin = fixture () in
  let checks = Filename.concat box_root Keeper_check_box_run.checks_dir in
  Unix.mkdir checks 0o700;
  Unix.mkdir (Filename.concat checks "run-4") 0o700;
  save (Filename.concat (Filename.concat checks "run-4") "other-run") "kept";
  let marker = Filename.concat base_path "command-ran" in
  let report =
    run_check ~base_path ~ssh_bin ~id:"run-4" [ "touch"; marker ] |> report_of
  in
  (match report.outcome with
   | Box_failed { step = Prepare; _ } -> ()
   | Box_failed { step = Upload_harness | Upload_deliverable; reason } ->
     fail ("failed at an upload: " ^ reason)
   | Exited _ | Timed_out _ | Command_unreached _ | Stopped () | Raised _ ->
     fail "expected Box_failed Prepare");
  check bool "the command did not run" false (Sys.file_exists marker);
  (match report.cleanup with
   | Nothing_made -> ()
   | Removed -> fail "another run's folder was removed"
   | Left detail -> fail ("cleanup: " ^ detail));
  check string "another run's file is still there" "kept"
    (read_file (Filename.concat (run_folder ~box_root "run-4") "other-run"))
;;

let test_signal_after_prepare_still_cleans_up () =
  with_eio_env
  @@ fun _ ->
  let base_path, box_root, ssh_bin = fixture () in
  let id = "signal-after-mkdir" in
  let report = run_check ~base_path ~ssh_bin ~id [ "true" ] |> report_of in
  (match report.outcome with
   | Box_failed { step = Prepare; _ } -> ()
   | Box_failed _ | Exited _ | Timed_out _ | Command_unreached _ | Stopped () | Raised _ ->
     fail "expected an interrupted prepare");
  check int "only prepare and removal" 2 (List.length (requests base_path));
  check_removed ~box_root ~id report
;;

(* The record, the Keeper's queue and a Task's evidence keep the reason. *)
let test_a_box_failure_keeps_a_bounded_reason () =
  with_eio_env
  @@ fun _ ->
  let base_path, _, ssh_bin = fixture () in
  let report = run_check ~base_path ~ssh_bin ~id:wordy_run [ "true" ] |> report_of in
  match report.outcome with
  | Box_failed { step = Prepare; reason } ->
    check string "how the step ended, the start of what the box said, and the cut"
      (Printf.sprintf "exit 1: %s (cut at 8192 bytes)" (String.make 8192 'x'))
      reason
  | Box_failed _ | Exited _ | Timed_out _ | Command_unreached _ | Stopped () | Raised _ ->
    fail "expected the box to fail at its first step"
;;

let test_a_refused_box_is_not_contacted () =
  with_eio_env
  @@ fun _ ->
  let base_path, _, ssh_bin = fixture () in
  let marker = Filename.concat base_path "box-contacted" in
  save ssh_bin (Printf.sprintf "#!/bin/sh\ntouch %s\nexit 255\n" (shell_quote marker));
  (match run_check ~runner:"open-box" ~base_path ~ssh_bin ~id:"run-5" [ "true" ] with
   | Error (Keeper_check_box_run.Box_refused (Keeper_sandbox_ssh.Runner_open_to_keepers runner))
     -> check string "the refused runner" "open-box" runner
   | Error refusal -> fail (Keeper_check_box_run.refusal_to_string refusal)
   | Ok _ -> fail "a shared account ran a check");
  (match run_check ~timeout_sec:0 ~base_path ~ssh_bin ~id:"run-6" [ "true" ] with
   | Error (Keeper_check_box_run.Timeout_invalid 0) -> ()
   | Error refusal -> fail (Keeper_check_box_run.refusal_to_string refusal)
   | Ok _ -> fail "a zero limit ran a check");
  check bool "nothing reached ssh" false (Sys.file_exists marker)
;;

(* The caller cancels while the command runs: the folder is removed anyway,
   and the cancellation goes on out of [run]. *)
let test_a_cancelled_run_still_removes_its_folder () =
  with_eio_env
  @@ fun env ->
  let base_path, box_root, ssh_bin = fixture () in
  let started = Filename.concat base_path "command-started" in
  let cancellation_raised = ref false in
  let finished =
    Eio.Fiber.first
      (fun () ->
        (try
           ignore
             (run_check ~base_path ~ssh_bin ~id:"run-7"
                [ "sh"; "-c"; Printf.sprintf "touch %s; exec sleep 10" (shell_quote started) ]
              : (unit Keeper_check_box_run.report, Keeper_check_box_run.refusal) result)
         with
         | Eio.Cancel.Cancelled _ as cancelled ->
           cancellation_raised := true;
           raise cancelled);
        `Run_finished)
      (fun () ->
        let rec until_started () =
          if not (Sys.file_exists started)
          then (
            Eio.Time.sleep (Eio.Stdenv.clock env) 0.05;
            until_started ())
        in
        until_started ();
        `Cancelled)
  in
  check bool "the caller cancelled the run" true (finished = `Cancelled);
  check bool "the cancellation came out of run" true !cancellation_raised;
  check bool "the run's folder is removed" false
    (Sys.file_exists (run_folder ~box_root "run-7"))
;;

let () =
  if Array.length Sys.argv > 1 && String.equal Sys.argv.(1) "--box-stub"
  then box_stub_main ()
  else
    run "keeper_check_box_run"
      [ ( "box"
        , [ test_case "a check runs only where no Keeper reaches" `Quick
              test_a_check_runs_only_where_no_keeper_reaches
          ; test_case "run ids are folder names" `Quick test_run_ids_are_folder_names
          ; test_case "a refused box is not contacted" `Quick
              test_a_refused_box_is_not_contacted
          ] )
      ; ( "run"
        , [ test_case "a run reads its two files in its own folder" `Quick
              test_a_run_reads_its_two_files_in_its_own_folder
          ; test_case "a failing command is its own result" `Quick
              test_a_failing_command_is_its_own_result
          ; test_case "a run past its limit is timed out" `Quick
              test_a_run_past_its_limit_is_timed_out
          ; test_case "a box failure keeps a bounded reason" `Quick
              test_a_box_failure_keeps_a_bounded_reason
          ; test_case "a folder already there stops the run" `Quick
              test_a_folder_already_there_stops_the_run
          ; test_case "prepare interrupted after mkdir still removes its folder" `Quick
              test_signal_after_prepare_still_cleans_up
          ; test_case "a cancelled run still removes its folder" `Quick
              test_a_cancelled_run_still_removes_its_folder
          ] )
      ]
;;
