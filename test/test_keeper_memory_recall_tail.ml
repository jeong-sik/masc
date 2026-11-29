(* The history tail readers of Keeper_memory_recall and the Fs_compat read
   they stand on.

   A path that is not a regular file is refused without being read and
   without waiting: a blocking open of a FIFO waits for a writer that may
   never come. A read that blocks must fail the test, not hang the suite, so
   the FIFO cases run in a forked child under a hang guard. *)
open Alcotest

module Class = Keeper_memory_recall_exn_class
module Recall = Masc.Keeper_memory_recall

(* How long the parent gives a forked scenario. A refusal is a matter of
   milliseconds, and the suite's own budget is 600 seconds, so twenty
   seconds is far past any legitimate answer and far inside that budget. *)
let hang_guard_seconds = 20.0

(* How often the parent looks for the forked scenario's exit. *)
let poll_seconds = 0.05

(* A reader that gave up after a timeout would come back too. The answers
   are therefore bounded in time as well. *)
let prompt_seconds = 2.0

let with_temp_dir prefix f =
  (* Filename.temp_dir makes the directory itself. *)
  let dir = Filename.temp_dir prefix "" in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote dir)))
    (fun () -> f dir)

let write path content =
  Out_channel.with_open_bin path (fun channel -> output_string channel content);
  path

let refused_as_io_error = function
  | Error Class.Io_error -> true
  | Ok _ -> false
  | Error class_ ->
    prerr_endline ("refused with another class: " ^ Class.to_label class_);
    false

let closed fd =
  match Unix.fstat fd with
  | _ -> false
  | exception Unix.Unix_error (Unix.EBADF, _, _) -> true

(* [read] is timed: an answer that is right but late is still a wait. *)
let at_once label read =
  let started = Unix.gettimeofday () in
  let answer = read () in
  check bool (label ^ ": the answer came at once") true
    (Unix.gettimeofday () -. started < prompt_seconds);
  answer

(* Run [scenario] in a forked child and fail when it has not exited after
   [hang_guard_seconds]. The child's exit code is its verdict: a failed check
   of its own exits 1. The wait is polled so a blocked child is killed by
   this test, not left to the runner's own hang guard. *)
let under_hang_guard label scenario =
  match Unix.fork () with
  | 0 ->
    (try scenario (); exit 0 with
     | exn ->
       prerr_endline (label ^ ": " ^ Printexc.to_string exn);
       exit 1)
  | pid ->
    let started = Unix.gettimeofday () in
    let reap () =
      let rec again () =
        match Unix.waitpid [] pid with
        | _ -> ()
        | exception Unix.Unix_error (Unix.EINTR, _, _) -> again ()
      in
      again ()
    in
    let rec wait () =
      match Unix.waitpid [ Unix.WNOHANG ] pid with
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait ()
      | 0, _ ->
        if Unix.gettimeofday () -. started > hang_guard_seconds then (
          (try Unix.kill pid Sys.sigkill with Unix.Unix_error _ -> ());
          reap ();
          fail (label ^ ": the read did not return within the hang guard, so the open waited"))
        else (
          (try ignore (Unix.select [] [] [] poll_seconds) with Unix.Unix_error (Unix.EINTR, _, _) -> ());
          wait ())
      | _, Unix.WEXITED 0 -> ()
      | _, Unix.WEXITED code ->
        fail (Printf.sprintf "%s: the forked scenario exited %d" label code)
      | _, (Unix.WSIGNALED signal | Unix.WSTOPPED signal) ->
        fail (Printf.sprintf "%s: the forked scenario ended with signal %d" label signal)
    in
    wait ()

let test_regular_file_is_read_from_its_end () =
  with_temp_dir "memory_recall_tail" (fun dir ->
      let path = write (Filename.concat dir "history.jsonl") "one\ntwo\nthree\n" in
      let read ~max_bytes ~max_lines =
        match Recall.read_file_tail_lines_with_completion path ~max_bytes ~max_lines with
        | Ok tail -> tail
        | Error class_ -> fail ("a regular file was refused: " ^ Class.to_label class_)
      in
      let whole = read ~max_bytes:1_000_000 ~max_lines:10 in
      check (list string) "the lines, oldest first" [ "one"; "two"; "three" ] whole.lines;
      check bool "the last line was terminated" true
        (whole.completion = Recall.Complete);
      check bool "the read began at the file's first byte" true whole.from_file_start;
      let last_two = read ~max_bytes:1_000_000 ~max_lines:2 in
      check (list string) "only the last lines asked for" [ "two"; "three" ] last_two.lines;
      check bool "a read that did not reach the first byte says so" false last_two.from_file_start;
      ignore (write path "one\ntwo");
      let unfinished = read ~max_bytes:1_000_000 ~max_lines:10 in
      check (list string) "the line still being written is returned" [ "one"; "two" ]
        unfinished.lines;
      check bool "and is reported as not terminated yet" true
        (unfinished.completion = Recall.Partial_last_line))

let test_a_byte_window_drops_the_piece_it_cut () =
  with_temp_dir "memory_recall_window" (fun dir ->
      let path = write (Filename.concat dir "history.jsonl") (String.concat "" (List.init 5 (fun _ -> "aaaa\n"))) in
      (* The last twelve bytes are "a\naaaa\naaaa\n": the first piece was cut
         by the window, and the whole line that held it goes with it. *)
      (match Recall.read_file_tail_lines_with_completion path ~max_bytes:12 ~max_lines:100 with
       | Ok tail ->
         check (list string) "the cut line is dropped whole" [ "aaaa"; "aaaa" ] tail.lines;
         check bool "the read did not begin at the first byte" false tail.from_file_start
       | Error class_ -> fail ("the window read was refused: " ^ Class.to_label class_)))

let test_an_absent_path_has_no_history () =
  with_temp_dir "memory_recall_absent" (fun dir ->
      let path = Filename.concat dir "absent.jsonl" in
      (match Recall.read_tail_of_file path ~max_bytes:100 ~max_lines:10 with
       | Ok Recall.No_file -> ()
       | Ok (Recall.Tail { lines; _ }) -> fail ("an absent path returned lines: " ^ String.concat "," lines)
       | Error class_ -> fail ("an absent path is an error: " ^ Class.to_label class_));
      (match Recall.read_file_tail_lines_with_completion path ~max_bytes:100 ~max_lines:10 with
       | Ok { Recall.lines = []; completion = Recall.Complete; from_file_start = true } -> ()
       | Ok _ -> fail "an absent path did not answer with no lines"
       | Error class_ -> fail ("an absent path is an error: " ^ Class.to_label class_));
      (match Recall.read_file_tail_lines_result path ~max_bytes:100 ~max_lines:10 with
       | Ok [] -> ()
       | Ok lines -> fail ("an absent path returned lines: " ^ String.concat "," lines)
       | Error class_ -> fail ("an absent path is an error: " ^ Class.to_label class_)))

(* Asked for no lines, the reader answers without opening the path at all:
   not even a FIFO there is looked at. *)
let test_no_lines_asked_opens_nothing () =
  with_temp_dir "memory_recall_no_lines" (fun dir ->
      let fifo = Filename.concat dir "history.jsonl" in
      Unix.mkfifo fifo 0o600;
      match Recall.read_file_tail_lines_with_completion fifo ~max_bytes:100 ~max_lines:0 with
      | Ok { Recall.lines = []; completion = Recall.Complete; from_file_start = false } -> ()
      | Ok _ -> fail "no lines asked, yet a tail came back"
      | Error class_ -> fail ("no lines asked, yet the path was read: " ^ Class.to_label class_))

let test_a_link_to_a_regular_file_is_read () =
  with_temp_dir "memory_recall_link" (fun dir ->
      let target = write (Filename.concat dir "target.jsonl") "linked\n" in
      let link = Filename.concat dir "history.jsonl" in
      Unix.symlink target link;
      match Recall.read_tail_of_file link ~max_bytes:100 ~max_lines:10 with
      | Ok (Recall.Tail { Recall.lines = [ "linked" ]; _ }) -> ()
      | Ok (Recall.Tail { lines; _ }) -> fail ("the link returned other lines: " ^ String.concat "," lines)
      | Ok Recall.No_file -> fail "a link to a regular file was answered as absent"
      | Error class_ -> fail ("a link to a regular file was refused: " ^ Class.to_label class_))

let test_a_directory_is_refused () =
  with_temp_dir "memory_recall_directory" (fun dir ->
      check bool "read_tail_of_file answers Io_error for a directory" true
        (refused_as_io_error (Recall.read_tail_of_file dir ~max_bytes:100 ~max_lines:10));
      check bool "read_file_tail_lines_with_completion answers Io_error for a directory" true
        (refused_as_io_error
           (Recall.read_file_tail_lines_with_completion dir ~max_bytes:100 ~max_lines:10)))

let fifo_scenario dir =
  let fifo = Filename.concat dir "history.jsonl" in
  Unix.mkfifo fifo 0o600;
  check bool "read_tail_of_file answers Io_error for a FIFO" true
    (refused_as_io_error
       (at_once "read_tail_of_file behind a FIFO" (fun () ->
            Recall.read_tail_of_file fifo ~max_bytes:1_000_000 ~max_lines:10)));
  check bool "read_file_tail_lines_with_completion answers Io_error for a FIFO" true
    (refused_as_io_error
       (at_once "read_file_tail_lines_with_completion behind a FIFO" (fun () ->
            Recall.read_file_tail_lines_with_completion fifo ~max_bytes:1_000_000 ~max_lines:10)));
  check bool "the FIFO is left as it was" true
    ((Unix.lstat fifo).Unix.st_kind = Unix.S_FIFO)

let test_a_fifo_is_refused_without_waiting () =
  under_hang_guard "history tail behind a FIFO" (fun () ->
      with_temp_dir "memory_recall_fifo" fifo_scenario)

(* From an Eio fiber, with the filesystem installed: the read is handed to a
   system thread there, and the answers are the same as outside Eio. *)
let inside_eio () =
  Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect
        ~finally:Fs_compat.clear_fs
        (fun () ->
           with_temp_dir "memory_recall_eio" (fun dir ->
               let regular = write (Filename.concat dir "history.jsonl") "one\ntwo\n" in
               (match Recall.read_tail_of_file regular ~max_bytes:1_000 ~max_lines:10 with
                | Ok (Recall.Tail { Recall.lines = [ "one"; "two" ]; _ }) -> ()
                | Ok Recall.No_file -> fail "inside Eio a regular file was answered as absent"
                | Ok (Recall.Tail { lines; _ }) ->
                  fail ("inside Eio other lines came back: " ^ String.concat "," lines)
                | Error class_ ->
                  fail ("inside Eio a regular file was refused: " ^ Class.to_label class_));
               (match
                  Recall.read_tail_of_file (Filename.concat dir "absent") ~max_bytes:1_000 ~max_lines:10
                with
                | Ok Recall.No_file -> ()
                | _ -> fail "inside Eio an absent path was not answered as absent");
               let fifo = Filename.concat dir "fifo" in
               Unix.mkfifo fifo 0o600;
               check bool "inside Eio a FIFO is refused at once" true
                 (refused_as_io_error
                    (at_once "inside Eio, read_tail_of_file behind a FIFO" (fun () ->
                         Recall.read_tail_of_file fifo ~max_bytes:1_000 ~max_lines:10))))))

let test_inside_eio_the_answers_are_the_same () =
  under_hang_guard "history tail inside Eio" inside_eio

(* The Fs_compat read the tail readers stand on. *)
let test_with_regular_file_opt_hands_the_descriptor_to_use () =
  with_temp_dir "fs_compat_regular" (fun dir ->
      let path = write (Filename.concat dir "file") "0123456789" in
      let opened = ref Unix.stdin in
      let read_at mark =
        Fs_compat.with_regular_file_opt path (fun fd ->
            opened := fd;
            ignore (Unix.LargeFile.lseek fd mark Unix.SEEK_SET);
            let buffer = Bytes.create 4 in
            let count = Unix.read fd buffer 0 4 in
            Bytes.sub_string buffer 0 count)
      in
      (match read_at 3L with
       | Ok (Some "3456") -> ()
       | Ok (Some other) -> fail ("use read something else: " ^ other)
       | Ok None -> fail "an existing file was answered as absent"
       | Error error -> fail (Fs_compat.regular_file_read_error_to_string error));
      check bool "the descriptor is closed after use" true (closed !opened);
      (match
         Fs_compat.with_regular_file_opt path (fun fd ->
             opened := fd;
             failwith "use failed")
       with
       | exception Failure message ->
         check string "what use raises is re-raised" "use failed" message
       | _ -> fail "what use raises must be re-raised");
      check bool "the descriptor is closed after use raised" true (closed !opened);
      (match Fs_compat.with_regular_file_opt (Filename.concat dir "absent") (fun _ -> fail "use ran") with
       | Ok None -> ()
       | _ -> fail "an absent path was not answered as absent");
      (match Fs_compat.with_regular_file_opt dir (fun _ -> fail "use ran on a directory") with
       | Error (Fs_compat.Not_a_regular_file Unix.S_DIR) -> ()
       | _ -> fail "a directory was not refused as not a regular file");
      (* /dev/null reads as empty and has no lines: without the kind check it
         would be taken for an empty history. *)
      (match Fs_compat.with_regular_file_opt "/dev/null" (fun _ -> fail "use ran on a device") with
       | Error (Fs_compat.Not_a_regular_file Unix.S_CHR) -> ()
       | _ -> fail "a character device was not refused as not a regular file"))

let fs_compat_fifo_scenario dir =
  let fifo = Filename.concat dir "fifo" in
  Unix.mkfifo fifo 0o600;
  match
    at_once "Fs_compat with_regular_file_opt behind a FIFO" (fun () ->
        Fs_compat.with_regular_file_opt fifo (fun _ -> fail "use ran on a FIFO"))
  with
  | Error (Fs_compat.Not_a_regular_file Unix.S_FIFO) -> ()
  | _ -> fail "a FIFO was not refused as not a regular file"

let test_with_regular_file_opt_refuses_a_fifo_without_waiting () =
  under_hang_guard "Fs_compat regular-file read behind a FIFO" (fun () ->
      with_temp_dir "fs_compat_fifo" fs_compat_fifo_scenario)

let () =
  run "keeper memory recall tail"
    [ ( "tail readers",
        [ test_case "a regular file is read from its end" `Quick test_regular_file_is_read_from_its_end
        ; test_case "a byte window drops the piece it cut" `Quick test_a_byte_window_drops_the_piece_it_cut
        ; test_case "an absent path has no history" `Quick test_an_absent_path_has_no_history
        ; test_case "no lines asked opens nothing" `Quick test_no_lines_asked_opens_nothing
        ; test_case "a link to a regular file is read" `Quick test_a_link_to_a_regular_file_is_read
        ; test_case "a directory is refused" `Quick test_a_directory_is_refused
        ; test_case "a FIFO is refused without waiting" `Quick test_a_fifo_is_refused_without_waiting
        ; test_case "from an Eio fiber the answers are the same" `Quick
            test_inside_eio_the_answers_are_the_same
        ] )
    ; ( "fs_compat with_regular_file_opt",
        [ test_case "hands the descriptor to use and closes it" `Quick
            test_with_regular_file_opt_hands_the_descriptor_to_use
        ; test_case "refuses a FIFO without waiting" `Quick
            test_with_regular_file_opt_refuses_a_fifo_without_waiting
        ] )
    ]
