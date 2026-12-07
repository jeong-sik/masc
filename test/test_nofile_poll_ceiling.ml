(* #54638. macOS poll(2) returns EINVAL when its descriptor count is above
   OPEN_MAX, whatever RLIMIT_NOFILE allows, and eio_posix ends its scheduler
   on that EINVAL. [Nofile_poll_ceiling.apply] lowers the soft limit to the
   ceiling, so the highest descriptor the process can hold is one that
   poll(2) still takes.

   The probe runs in a child whose soft limit the shell raised above the
   ceiling first. On macOS the child fills every free descriptor number,
   makes a pipe in the two highest, and waits on the highest one from an
   Eio fiber. Without the lowered limit the same wait ends the scheduler with
   [Unix_error (EINVAL, "poll", _)]. Elsewhere poll(2) has no ceiling below
   the soft limit, and the probe checks that the limit did not change. *)

external soft_limit : unit -> int option = "masc_nofile_soft_limit"

(* Twice macOS OPEN_MAX: a soft limit the server gets from a shell that
   raised it. *)
let raised_soft_limit = 20480
let probe_flag = "--poll-ceiling-probe"

let probe_failed message =
  prerr_endline ("poll ceiling probe: " ^ message);
  exit 1
;;

(* Duplicates [base] until the kernel refuses with EMFILE and returns the
   duplicates, highest descriptor first. *)
let fill_descriptor_table base =
  let rec fill held =
    match Unix.dup base with
    | fd -> fill (fd :: held)
    | exception Unix.Unix_error (Unix.EMFILE, _, _) -> held
  in
  fill []
;;

let wait_on_the_highest_descriptor () =
  Eio_main.run
  @@ fun _env ->
  let base = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
  match fill_descriptor_table base with
  | highest :: next :: _ ->
    Unix.close highest;
    Unix.close next;
    let _reader, writer = Unix.pipe () in
    (* The write end takes the highest free number. An empty pipe is
       writable at once, so the wait returns from the first poll(2). *)
    if writer <> highest
    then probe_failed "the pipe did not take the highest descriptor number";
    Eio_unix.await_writable writer
  | [] | [ _ ] -> probe_failed "the descriptor table held fewer than two free numbers"
;;

let probe () =
  let before = soft_limit () in
  match Nofile_poll_ceiling.apply () with
  | Nofile_poll_ceiling.No_poll_ceiling ->
    if soft_limit () <> before then probe_failed "the soft limit changed without a ceiling"
  | Nofile_poll_ceiling.Within_poll_ceiling ->
    probe_failed
      (Printf.sprintf "a soft limit of %d was left above the poll(2) ceiling" raised_soft_limit)
  | Nofile_poll_ceiling.Lowered_to_poll_ceiling { previous_soft; ceiling } ->
    if previous_soft <> raised_soft_limit
    then probe_failed (Printf.sprintf "previous soft limit %d, not %d" previous_soft raised_soft_limit);
    if soft_limit () <> Some ceiling
    then probe_failed (Printf.sprintf "the soft limit is not the ceiling %d" ceiling);
    wait_on_the_highest_descriptor ()
;;

let test_a_raised_soft_limit_stops_at_the_poll_ceiling () =
  let script =
    Printf.sprintf
      "if [ \"$(uname -s)\" = Darwin ]; then ulimit -S -n %d || exit 3; fi; exec %s %s"
      raised_soft_limit
      (Filename.quote (Unix.realpath Sys.executable_name))
      probe_flag
  in
  match Unix.system ("/bin/bash -c " ^ Filename.quote script) with
  | Unix.WEXITED 0 -> ()
  | Unix.WEXITED 3 -> Alcotest.failf "the shell could not raise the soft limit to %d" raised_soft_limit
  | Unix.WEXITED code -> Alcotest.failf "the probe exited with %d" code
  | Unix.WSIGNALED signal | Unix.WSTOPPED signal -> Alcotest.failf "the probe got signal %d" signal
;;

let () =
  match Sys.argv with
  | [| _; flag |] when String.equal flag probe_flag -> probe ()
  | _ ->
    Alcotest.run
      "nofile_poll_ceiling"
      [ ( "soft limit"
        , [ Alcotest.test_case
              "a raised soft limit stops at the poll(2) ceiling"
              `Quick
              test_a_raised_soft_limit_stops_at_the_poll_ceiling
          ] )
      ]
;;
