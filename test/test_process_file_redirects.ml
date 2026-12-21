(* A redirect is only real when the bytes land in the file. Every case here
   runs a genuine process and then reads the file back from disk. *)

let temp_dir = Filename.concat (Filename.get_temp_dir_name ()) "masc-process-file-redirects"

let path name = Filename.concat temp_dir name

let read_file p =
  let ic = open_in_bin p in
  Fun.protect
    ~finally:(fun () -> close_in ic)
    (fun () -> really_input_string ic (in_channel_length ic))
;;

let write_file p contents =
  let oc = open_out_bin p in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc contents)
;;

let remove_if_present p = if Sys.file_exists p then Sys.remove p

let with_runtime f =
  Eio_main.run @@ fun env ->
  Process_eio.init
    ~cwd_default:(Eio.Stdenv.fs env)
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  f ()
;;

let run ?(stdin = Process_eio.Plumbed) ?(stdout = Process_eio.Captured)
      ?(stderr = Process_eio.Captured) argv =
  Process_eio.run_argv_with_redirects ~stdin ~stdout ~stderr argv
;;

let exited_zero = function
  | Unix.WEXITED 0 -> true
  | _ -> false
;;

let test_stdout_reaches_the_file () =
  with_runtime (fun () ->
    let target = path "truncate.txt" in
    remove_if_present target;
    match run ~stdout:(Process_eio.Written_to { path = target; append = false })
            [ "printf"; "hello" ]
    with
    | Error message -> Alcotest.failf "redirect failed: %s" message
    | Ok (status, captured, _) ->
      Alcotest.(check bool) "the process ran" true (exited_zero status);
      Alcotest.(check string) "the bytes did not come back here" "" captured;
      Alcotest.(check string) "the bytes are in the file" "hello" (read_file target))
;;

let test_truncate_replaces_what_was_there () =
  with_runtime (fun () ->
    let target = path "replace.txt" in
    write_file target "stale contents that must not survive";
    match run ~stdout:(Process_eio.Written_to { path = target; append = false })
            [ "printf"; "fresh" ]
    with
    | Error message -> Alcotest.failf "redirect failed: %s" message
    | Ok _ -> Alcotest.(check string) "truncate replaced the file" "fresh" (read_file target))
;;

let test_append_keeps_what_was_there () =
  with_runtime (fun () ->
    let target = path "append.txt" in
    write_file target "first ";
    match run ~stdout:(Process_eio.Written_to { path = target; append = true })
            [ "printf"; "second" ]
    with
    | Error message -> Alcotest.failf "redirect failed: %s" message
    | Ok _ -> Alcotest.(check string) "append added to the file" "first second" (read_file target))
;;

(* The two streams are chosen independently, which a single flag could not
   express: stderr goes to a file while stdout still comes back. *)
let test_streams_are_chosen_independently () =
  with_runtime (fun () ->
    let target = path "stderr-only.txt" in
    remove_if_present target;
    match run ~stderr:(Process_eio.Written_to { path = target; append = false })
            [ "sh"; "-c"; "printf out; printf err >&2" ]
    with
    | Error message -> Alcotest.failf "redirect failed: %s" message
    | Ok (_, captured_stdout, captured_stderr) ->
      Alcotest.(check string) "stdout still comes back" "out" captured_stdout;
      Alcotest.(check string) "stderr did not" "" captured_stderr;
      Alcotest.(check string) "stderr is in the file" "err" (read_file target))
;;

let test_stdin_reads_the_file () =
  with_runtime (fun () ->
    let source = path "input.txt" in
    write_file source "from a file\n";
    match run ~stdin:(Process_eio.Read_from { path = source }) [ "cat" ] with
    | Error message -> Alcotest.failf "redirect failed: %s" message
    | Ok (status, captured, _) ->
      Alcotest.(check bool) "the process ran" true (exited_zero status);
      Alcotest.(check string) "the child read the file" "from a file\n" captured)
;;

(* A path that cannot be opened stops the command. Reporting it as an exit
   status would claim a process ran, which is the shape this surface exists to
   avoid. *)
let test_unopenable_target_is_an_error_not_an_exit_status () =
  with_runtime (fun () ->
    let target = Filename.concat (path "no-such-directory") "out.txt" in
    match run ~stdout:(Process_eio.Written_to { path = target; append = false })
            [ "printf"; "hello" ]
    with
    | Ok (status, _, _) ->
      Alcotest.failf
        "an unopenable target must not report an exit status, got %s"
        (match status with
         | Unix.WEXITED code -> Printf.sprintf "WEXITED %d" code
         | Unix.WSIGNALED code -> Printf.sprintf "WSIGNALED %d" code
         | Unix.WSTOPPED code -> Printf.sprintf "WSTOPPED %d" code)
    | Error message ->
      Alcotest.(check bool)
        "the message names the path"
        true
        (Astring.String.is_infix ~affix:"out.txt" message))
;;

let test_deadline_keeps_captured_streams () =
  with_runtime @@ fun () ->
  let argv = [ "/bin/sh"; "-c"; "printf out; printf err >&2; exec sleep 5" ] in
  match Process_eio.run_argv_with_redirects_observed ~timeout_sec:0.5
      ~stdin:Plumbed ~stdout:Captured ~stderr:Captured argv with
  | Ok (Deadline_expired Command, stdout, stderr) ->
    Alcotest.(check string) "partial stdout" "out" stdout;
    Alcotest.(check string) "partial stderr" "err" stderr
  | Ok _ -> Alcotest.fail "expected the command deadline"
  | Error message -> Alcotest.fail message
;;

let test_expired_setup_cannot_truncate () =
  with_runtime @@ fun () ->
  let target = path "existing.txt" in
  Fun.protect ~finally:(fun () -> remove_if_present target) @@ fun () ->
  write_file target "prior content";
  let stage = Process_eio.plumbed_stage ~argv:[ "/bin/echo"; "late" ] ~env:None ~cwd:None in
  let first = { stage with stdout = Process_eio.Written_to { path = target; append = false } } in
  let timeout_sec = 0.1 in
  Exec_tap.enable ~writer:(fun _ -> Unix.sleepf timeout_sec);
  Fun.protect ~finally:Exec_tap.disable @@ fun () ->
  match Process_eio.run_pipeline_observed ~timeout_sec ~first [] with
  | Ok (Deadline_expired Spawn, _, _) ->
    Alcotest.(check string) "expired setup does not open the output" "prior content" (read_file target)
  | Ok _ -> Alcotest.fail "expected the setup deadline"
  | Error message -> Alcotest.fail message
;;

let test_deadline_keeps_redirects_in_files () =
  with_runtime @@ fun () ->
  let target = path "deadline.txt" in
  Fun.protect ~finally:(fun () -> remove_if_present target) @@ fun () ->
  let argv = [ "/bin/sh"; "-c"; "printf diagnostic >&2; exec sleep 5" ] in
  let stderr = Process_eio.Written_to { path = target; append = false } in
  let check_file = function
    | Ok (Process_eio.Deadline_expired Command, stdout, stderr) ->
      Alcotest.(check string) "no stdout" "" stdout;
      Alcotest.(check string) "the file owns stderr" "" stderr;
      Alcotest.(check string) "partial stderr" "diagnostic" (read_file target)
    | Ok _ -> Alcotest.fail "expected the command deadline"
    | Error message -> Alcotest.fail message
  in
  check_file (Process_eio.run_argv_with_redirects_observed ~timeout_sec:0.5
    ~stdin:Plumbed ~stdout:Captured ~stderr argv);
  remove_if_present target;
  let stage = Process_eio.plumbed_stage ~argv ~env:None ~cwd:None in
  check_file (Process_eio.run_pipeline_observed ~timeout_sec:0.5 ~first:{ stage with stderr } [])
;;

let () =
  (try Sys.mkdir temp_dir 0o700 with Sys_error _ -> ());
  Alcotest.run
    "process file redirects"
    [ ( "redirects"
      , [ Alcotest.test_case "stdout_reaches_the_file" `Quick test_stdout_reaches_the_file
        ; Alcotest.test_case
            "truncate_replaces_what_was_there"
            `Quick
            test_truncate_replaces_what_was_there
        ; Alcotest.test_case
            "append_keeps_what_was_there"
            `Quick
            test_append_keeps_what_was_there
        ; Alcotest.test_case
            "streams_are_chosen_independently"
            `Quick
            test_streams_are_chosen_independently
        ; Alcotest.test_case "stdin_reads_the_file" `Quick test_stdin_reads_the_file
        ; Alcotest.test_case
            "unopenable_target_is_an_error_not_an_exit_status"
            `Quick
            test_unopenable_target_is_an_error_not_an_exit_status
        ; Alcotest.test_case "deadline retains both previews" `Quick test_deadline_keeps_captured_streams
        ; Alcotest.test_case "expired setup cannot truncate" `Quick test_expired_setup_cannot_truncate
        ; Alcotest.test_case "deadline leaves file output in the file" `Quick test_deadline_keeps_redirects_in_files
        ] )
    ]
;;
