(* The history tail readers of Keeper_memory_recall and the Fs_compat read
   they stand on.

   A path that is not a regular file is refused without being read and
   without waiting: a blocking open of a FIFO waits for a writer that may
   never come. A read that blocks must fail its case, not hang the suite, so
   every case that puts a FIFO under a reader runs in a fresh process
   through Masc_test_deps.Fresh_process, under its own alarm. In that
   process a failed [check] raises and ends the process with exit 2, which
   the parent reports under its one contract text. So that a failure names
   what was missed, a fresh case states its verdict as an exception of its
   own ([demand], [fail], [failf]). *)
open Alcotest

module Class = Keeper_memory_recall_exn_class
module Recall = Masc.Keeper_memory_recall
module Fresh_process = Masc_test_deps.Fresh_process

(* How late an answer may be and still count as at once. A reader that gave up
   after a timeout would come back too, so the answers are bounded in time as
   well. Five seconds is far past a refusal, which takes milliseconds, and far
   inside the watchdog. It is loose on purpose: a shared runner can be
   seconds late with a thread hand-off, and a healthy child must not fail
   for that. *)
let prompt_seconds = 5.

(* The alarm is a hang watchdog, not a timing oracle: a refusal takes
   milliseconds, and only an open that waits should fire it. Under a loaded
   runner a tight window ends healthy processes. *)
let child_watchdog_seconds = 20

(* How long the parent gives the fresh process. It sits past the child's own
   alarm, so a blocked read is reported by the alarm and the parent only ends
   a process the alarm did not end. *)
let parent_bound_seconds = 30.

let nanoseconds_per_second = 1e9

let with_temp_dir prefix f =
  (* Filename.temp_dir makes the directory itself. A directory that cannot
     be removed is said on stderr, not passed over in silence. *)
  let dir = Filename.temp_dir prefix "" in
  Fun.protect
    ~finally:(fun () ->
      try Fs_compat.remove_tree dir with
      | Sys_error reason | Unix.Unix_error (_, _, reason) ->
        prerr_endline ("could not remove the test's directory " ^ dir ^ ": " ^ reason))
    (fun () -> f dir)

let write path content =
  Out_channel.with_open_bin path (fun channel -> output_string channel content);
  path

let refused_as_io_error = function
  | Error Class.Io_error -> true
  | Ok _ | Error _ -> false

let closed fd =
  match Unix.fstat fd with
  | _ -> false
  | exception Unix.Unix_error (Unix.EBADF, _, _) -> true

(* In a fresh process only an exception is a verdict. *)
let demand label ok = if not ok then fail label

(* [read] is timed on a monotonic clock: an answer that is right but late is
   still a wait. *)
let at_once label read =
  let started = Mtime_clock.counter () in
  let answer = read () in
  let elapsed = Mtime.Span.to_float_ns (Mtime_clock.count started) /. nanoseconds_per_second in
  demand (Printf.sprintf "%s: the answer came after %.2f s" label elapsed)
    (elapsed < prompt_seconds);
  answer

(* The cases that run in a fresh process. The process gets a scratch TMPDIR
   from Fresh_process, which removes it afterwards, with the FIFOs. *)

let history_fifo () =
  let dir = Filename.temp_dir "memory_recall_fifo" "" in
  let fifo = Filename.concat dir "history.jsonl" in
  Unix.mkfifo fifo 0o600;
  demand "read_tail_of_file must answer Io_error for a FIFO" @@
    refused_as_io_error
      (at_once "read_tail_of_file behind a FIFO" (fun () ->
           Recall.read_tail_of_file fifo ~max_bytes:1_000_000 ~max_lines:10));
  demand "read_file_tail_lines_with_completion must answer Io_error for a FIFO" @@
    refused_as_io_error
      (at_once "read_file_tail_lines_with_completion behind a FIFO" (fun () ->
           Recall.read_file_tail_lines_with_completion fifo ~max_bytes:1_000_000 ~max_lines:10));
  demand "the FIFO is left as it was" ((Unix.lstat fifo).Unix.st_kind = Unix.S_FIFO)

(* Asked for no lines, the reader answers at once without waiting on the
   path, and without finding out what is there. A FIFO is not waited for. An
   absent path is not reported missing and a directory is not refused, which
   is how a reader that opened the path first would answer. (The open of a
   FIFO there would not block, so the FIFO alone shows only that nothing
   waits.) The directory is removed afterwards, like every other's. *)
let no_lines_asked () =
  with_temp_dir "memory_recall_no_lines" (fun dir ->
      let fifo = Filename.concat dir "history.jsonl" in
      Unix.mkfifo fifo 0o600;
      let empty_tail = { Recall.lines = []; completion = Recall.Complete; from_file_start = false } in
      let answers_nothing label path =
        match
          at_once ("read_file_tail_lines_with_completion asked for no lines, " ^ label)
            (fun () -> Recall.read_file_tail_lines_with_completion path ~max_bytes:100 ~max_lines:0)
        with
        | Ok tail -> demand (label ^ ": no lines asked, yet a tail came back") (tail = empty_tail)
        | Error class_ ->
          failf "%s: no lines asked, yet the path was refused: %s" label (Class.to_label class_)
      in
      answers_nothing "a FIFO" fifo;
      answers_nothing "an absent path" (Filename.concat dir "absent.jsonl");
      answers_nothing "a directory" dir)

let descriptor_fifo () =
  let dir = Filename.temp_dir "fs_compat_fifo" "" in
  let fifo = Filename.concat dir "fifo" in
  Unix.mkfifo fifo 0o600;
  (match
     at_once "Fs_compat with_regular_file_opt behind a FIFO" (fun () ->
         Fs_compat.with_regular_file_opt fifo (fun _ -> (fail "use ran on a FIFO" : unit)))
   with
   | Error (Fs_compat.Not_a_regular_file Unix.S_FIFO) -> ()
   | Ok _ -> fail "a FIFO was handed to use"
   | Error error ->
     failf "a FIFO was refused for another reason: %s"
       (Fs_compat.regular_file_read_error_to_string error))

(* From an Eio fiber, with the filesystem installed: the read is handed off
   the fiber, and the answers are the same as outside Eio. *)
let in_eio () =
  Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect
        ~finally:Fs_compat.clear_fs
        (fun () ->
           let dir = Filename.temp_dir "memory_recall_eio" "" in
           let regular = write (Filename.concat dir "history.jsonl") "one\ntwo\n" in
           (match
              at_once "inside Eio, read_tail_of_file of a regular file" (fun () ->
                  Recall.read_tail_of_file regular ~max_bytes:1_000 ~max_lines:10)
            with
            | Ok (Recall.Tail { Recall.lines = [ "one"; "two" ]; _ }) -> ()
            | Ok Recall.No_file -> fail "inside Eio a regular file was answered as absent"
            | Ok (Recall.Tail { lines; _ }) ->
              failf "inside Eio %d lines came back, not two" (List.length lines)
            | Error class_ ->
              failf "inside Eio a regular file was refused: %s" (Class.to_label class_));
           (match
              Recall.read_tail_of_file (Filename.concat dir "absent") ~max_bytes:1_000 ~max_lines:10
            with
            | Ok Recall.No_file -> ()
            | Ok (Recall.Tail _) -> fail "inside Eio an absent path returned lines"
            | Error class_ ->
              failf "inside Eio an absent path was refused: %s" (Class.to_label class_));
           let fifo = Filename.concat dir "fifo" in
           Unix.mkfifo fifo 0o600;
           demand "inside Eio a FIFO is answered Io_error" @@
             refused_as_io_error
               (at_once "inside Eio, read_tail_of_file behind a FIFO" (fun () ->
                    Recall.read_tail_of_file fifo ~max_bytes:1_000 ~max_lines:10));
           (* The other side of the shared open reads the same file. *)
           (match Fs_compat.load_regular_file_opt regular with
            | Ok (Some "one\ntwo\n") -> ()
            | Ok (Some other) ->
              failf "inside Eio load_regular_file_opt read %d bytes, not eight"
                (String.length other)
            | Ok None -> fail "inside Eio load_regular_file_opt answered absent for a regular file"
            | Error error ->
              failf "inside Eio load_regular_file_opt was refused: %s"
                (Fs_compat.regular_file_read_error_to_string error));
           (* [use] runs off the calling fiber. Asking a fiber whether it is
              cancelled raises where there is none; that is how the
              repository's fs_compat/execution_context.ml tells the two
              apart. *)
           (match
              Fs_compat.with_regular_file_opt regular (fun _ ->
                  ignore (Eio.Fiber.is_cancelled ());
                  false)
            with
            | exception Effect.Unhandled _ -> ()
            | Ok _ | Error _ -> fail "inside Eio, use ran on the calling fiber")))

type fresh_case =
  | History_fifo
  | No_lines_asked
  | Descriptor_fifo
  | In_eio

let fresh_cases =
  {
    Fresh_process.all = [ History_fifo; No_lines_asked; Descriptor_fifo; In_eio ];
    name =
      (function
        | History_fifo -> "history-fifo"
        | No_lines_asked -> "no-lines-asked"
        | Descriptor_fifo -> "descriptor-fifo"
        | In_eio -> "in-eio");
    run =
      (fun case ->
        Sys.set_signal Sys.sigalrm Sys.Signal_default;
        let _previous_alarm_seconds = Unix.alarm child_watchdog_seconds in
        (match case with
         | History_fifo -> history_fifo ()
         | No_lines_asked -> no_lines_asked ()
         | Descriptor_fifo -> descriptor_fifo ()
         | In_eio -> in_eio ()));
  }

let check_fresh case contract =
  Fresh_process.check fresh_cases case ~within_s:parent_bound_seconds ~contract

(* The cases that run in this process. *)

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
      check bool "the last line was terminated" true (whole.completion = Recall.Complete);
      check bool "the read began at the file's first byte" true whole.from_file_start;
      let last_two = read ~max_bytes:1_000_000 ~max_lines:2 in
      check (list string) "only the last lines asked for" [ "two"; "three" ] last_two.lines;
      check bool "a read that did not reach the first byte says so" false last_two.from_file_start;
      ignore (write path "one\ntwo");
      let unfinished = read ~max_bytes:1_000_000 ~max_lines:10 in
      check (list string) "the line still being written is returned" [ "one"; "two" ] unfinished.lines;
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

(* The Fs_compat reads the tail readers stand on. *)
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
      (match Fs_compat.with_regular_file_opt path (fun fd -> opened := fd; failwith "use failed") with
       | exception Failure message -> check string "what use raises is re-raised" "use failed" message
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

let test_load_regular_file_opt_reads_a_regular_file () =
  with_temp_dir "fs_compat_load" (fun dir ->
      let path = write (Filename.concat dir "file") "0123456789" in
      (match Fs_compat.load_regular_file_opt path with
       | Ok (Some "0123456789") -> ()
       | Ok (Some other) ->
         failf "the whole-file read returned %d bytes, not ten" (String.length other)
       | Ok None -> fail "an existing file was answered as absent"
       | Error error -> fail (Fs_compat.regular_file_read_error_to_string error));
      (match Fs_compat.load_regular_file_opt (Filename.concat dir "absent") with
       | Ok None -> ()
       | Ok (Some _) -> fail "an absent path was read"
       | Error error ->
         failf "an absent path was refused: %s" (Fs_compat.regular_file_read_error_to_string error));
      (match Fs_compat.load_regular_file_opt dir with
       | Error (Fs_compat.Not_a_regular_file Unix.S_DIR) -> ()
       | _ -> fail "a directory was not refused as not a regular file");
      (match Fs_compat.load_regular_file_opt "/dev/null" with
       | Error (Fs_compat.Not_a_regular_file Unix.S_CHR) -> ()
       | _ -> fail "a character device was not refused as not a regular file"))

let () =
  Fresh_process.run_requested_case fresh_cases;
  run "keeper memory recall tail"
    [ ( "tail readers",
        [ test_case "a regular file is read from its end" `Quick test_regular_file_is_read_from_its_end
        ; test_case "a byte window drops the piece it cut" `Quick test_a_byte_window_drops_the_piece_it_cut
        ; test_case "an absent path has no history" `Quick test_an_absent_path_has_no_history
        ; test_case "a link to a regular file is read" `Quick test_a_link_to_a_regular_file_is_read
        ; test_case "a directory is refused" `Quick test_a_directory_is_refused
        ; test_case "no lines asked answers without reading the path" `Quick (fun () ->
              check_fresh No_lines_asked
                "a reader asked for no lines waited on a FIFO or answered something else")
        ; test_case "a FIFO is refused without waiting" `Quick (fun () ->
              check_fresh History_fifo
                "a history tail reader waited on a FIFO or answered something else")
        ; test_case "from an Eio fiber the answers are the same" `Quick (fun () ->
              check_fresh In_eio
                "inside Eio a reader waited, answered something else, or ran on the calling fiber") ] )
    ; ( "fs_compat with_regular_file_opt",
        [ test_case "hands the descriptor to use and closes it" `Quick
            test_with_regular_file_opt_hands_the_descriptor_to_use
        ; test_case "reads a whole regular file" `Quick
            test_load_regular_file_opt_reads_a_regular_file
        ; test_case "refuses a FIFO without waiting" `Quick (fun () ->
              check_fresh Descriptor_fifo "Fs_compat waited on a FIFO or answered something else") ] )
    ]
