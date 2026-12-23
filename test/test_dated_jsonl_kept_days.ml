(* A kept day range reads a day file whole once and afterwards only the bytes
   it gained, re-reads a rotated file without counting it twice, and drops the
   files of days it is no longer asked for. *)

open Alcotest
open Masc
module Kept = Dated_jsonl_kept_days

(* Noon UTC, so the day before is a different day file whatever the clock. *)
let fixed_now = 1_789_992_000.0

let rec mkdir_p dir =
  if not (Sys.file_exists dir) then (
    mkdir_p (Filename.dirname dir);
    Unix.mkdir dir 0o755)

let with_store f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base = Filename.temp_dir "dated-jsonl-kept-days-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base)
    (fun () ->
      let config = Workspace.default_config base in
      let location =
        Dated_jsonl.Store.at (Workspace_utils.dated_store_root config) Provider_usage_history
      in
      f location (Dated_jsonl.open_store location))

let write_line location ~ts line =
  let dated = Dated_jsonl.Store.dated_path location ~ts in
  mkdir_p (Filename.dirname dated.path);
  Out_channel.with_open_gen [ Open_append; Open_creat; Open_binary ] 0o644 dated.path (fun oc ->
    output_string oc line;
    output_char oc '\n')

(* Each file's rows, newest first, as [f] saw them. *)
let collect rows = function
  | Dated_jsonl.Parsed json -> Yojson.Safe.to_string json :: rows
  | Dated_jsonl.Malformed_json _ -> "malformed" :: rows

let refresh store ~days kept =
  match Kept.refresh store ~days ~init:[] ~f:collect kept with
  | Ok kept -> kept
  | Error error -> fail (Dated_jsonl.read_error_to_string error)

let rows kept = Kept.fold kept ~init:[] ~f:(fun acc _day rows -> acc @ List.rev rows)

let test_sides_of_midnight () =
  with_store (fun location store ->
    let since = -86_400.5 in
    let until = 0. in
    let days = Kept.days_between ~since ~until in
    check (list string) "same UTC days on both sides of the epoch"
      [ "1969-12-30"; "1969-12-31"; "1970-01-01" ]
      (List.map (fun (d : Kept.day) -> d.date) days);
    List.iteri (fun i ts ->
      let d = Kept.day_of ts in
      check bool "day contains instant" true
        (d.starts_at <= ts && ts < d.starts_at +. Kept.seconds_per_day);
      write_line location ~ts (string_of_int i))
      [ since; -86_400.; -1.; -0.1; 0. ];
    check (list string) "writer and kept rows agree" [ "0"; "1"; "2"; "3"; "4" ]
      (rows (refresh store ~days Kept.empty)))

let test_sparse_days_and_replacements () =
  with_store (fun location store ->
    let day = Kept.seconds_per_day in
    let t = fixed_now in
    let at n = t +. Float.of_int n *. day in
    let path n = (Dated_jsonl.Store.dated_path location ~ts:(at n)).path in
    let days = List.map (fun n -> Kept.day_of (at n)) [ 0; 2; 90 ] in
    List.iter (fun n -> write_line location ~ts:(at n) (string_of_int n)) [ 0; 2; 90 ];
    (* The omitted day and month are not readable logs. *)
    Unix.mkdir (path 1) 0o755;
    Out_channel.with_open_bin (Filename.dirname (path 45)) (fun _ -> ());
    let first = refresh store ~days Kept.empty in
    check (list string) "selected files only" [ "0"; "2"; "90" ] (rows first);
    let again = refresh store ~days first in
    check bool "unchanged cursors reuse the kept value" true (again == first);
    let replacement = path 2 ^ ".new" in
    Out_channel.with_open_bin replacement (fun oc -> output_string oc "3\n");
    Unix.rename replacement (path 2);
    let changed = refresh store ~days again in
    check (list string) "same-length replacement" [ "0"; "3"; "90" ] (rows changed);
    Sys.remove (path 0);
    check (list string) "removed file dropped" [ "3"; "90" ]
      (rows (refresh store ~days changed)))

let test_nonfinite_times () =
  List.iter
    (fun time ->
      let rejects f =
        match f () with
        | exception Invalid_argument _ -> ()
        | _ -> fail "nonfinite time accepted"
      in
      rejects (fun () -> Kept.day_of time);
      rejects (fun () -> Kept.days_between ~since:time ~until:fixed_now);
      rejects (fun () -> Kept.days_between ~since:fixed_now ~until:time))
    [ Float.nan; Float.infinity; Float.neg_infinity ]

let test_days_between () =
  let today = Kept.day_of fixed_now in
  let yesterday = Kept.day_of (fixed_now -. Kept.seconds_per_day) in
  check (float 0.) "a day starts on its UTC midnight" (fixed_now -. (Kept.seconds_per_day /. 2.0))
    today.starts_at;
  check (list string) "a day back and today" [ yesterday.date; today.date ]
    (List.map
       (fun (day : Kept.day) -> day.date)
       (Kept.days_between ~since:(fixed_now -. Kept.seconds_per_day) ~until:fixed_now));
  check int "a start after the end is no day" 0
    (List.length (Kept.days_between ~since:(fixed_now +. 1.0) ~until:fixed_now))

let test_a_file_is_read_whole_once_then_only_what_it_gained () =
  with_store (fun location store ->
    let days = [ Kept.day_of fixed_now ] in
    check (list string) "a store that does not exist is empty" [] (rows (refresh store ~days Kept.empty));
    write_line location ~ts:fixed_now {|{"n":1}|};
    write_line location ~ts:fixed_now "{broken";
    let first = refresh store ~days Kept.empty in
    check (list string) "the first read takes every row, a malformed one included"
      [ {|{"n":1}|}; "malformed" ] (rows first);
    (* Rewriting the first row in place and growing the file: a read of the
       whole file would see the rewrite, a read of what it gained does not. *)
    let path = (Dated_jsonl.Store.dated_path location ~ts:fixed_now).path in
    Out_channel.with_open_gen [ Open_wronly; Open_binary ] 0o644 path (fun oc ->
      output_string oc {|{"n":7}|});
    write_line location ~ts:fixed_now {|{"n":2}|};
    let second = refresh store ~days first in
    check (list string) "the next read folds only the appended row"
      [ {|{"n":1}|}; "malformed"; {|{"n":2}|} ] (rows second);
    check (list string) "the value it was given is left as it was"
      [ {|{"n":1}|}; "malformed" ] (rows first))

let test_a_rotated_file_is_not_counted_twice () =
  with_store (fun _location store ->
    let days = [ Kept.day_of (Unix.gettimeofday ()) ] in
    let append n =
      match
        Dated_jsonl.append_rotating store ~max_current_file_bytes:1 (`Assoc [ "n", `Int n ])
      with
      | Dated_jsonl.Appended_to_current | Dated_jsonl.Appended_after_rotation _ -> ()
      | Dated_jsonl.Skipped_by_append_guard | Dated_jsonl.Skipped_rotation_exhausted _ ->
        fail "the append did not land"
    in
    append 1;
    let first = refresh store ~days Kept.empty in
    append 2;
    let second = refresh store ~days first in
    check (list string) "the rotated rows and the new current row, each once"
      [ {|{"n":1}|}; {|{"n":2}|} ]
      (List.sort String.compare (rows second)))

let check_rotation_while_folding ~warm () =
  with_store (fun location store ->
    let earlier = fixed_now -. Kept.seconds_per_day in
    write_line location ~ts:fixed_now "2";
    let days = Kept.days_between ~since:earlier ~until:fixed_now in
    let previous =
      if warm then (
        write_line location ~ts:earlier "0";
        refresh store ~days Kept.empty)
      else Kept.empty
    in
    write_line location ~ts:earlier "1";
    let current = Dated_jsonl.Store.dated_path location ~ts:fixed_now in
    let day_prefix = Dated_jsonl.Layout.day_number_of_day_file_name current.day_file in
    let segment = Dated_jsonl.Layout.rotated_segment_name ~day_prefix ~sequence:1 in
    let segment_path = Filename.concat (Filename.dirname current.path) segment in
    let folded_first = ref 0 in
    let rotate rows entry =
      (match entry with
       | Dated_jsonl.Parsed (`Int 1) -> incr folded_first
       | Dated_jsonl.Parsed _ | Dated_jsonl.Malformed_json _ -> ());
      if not (Sys.file_exists segment_path) then (
        Unix.rename current.path segment_path;
        write_line location ~ts:fixed_now "3");
      collect rows entry
    in
    let complete = if warm then [ "0"; "1"; "2"; "3" ] else [ "1"; "2"; "3" ] in
    (match Kept.refresh store ~days ~init:[] ~f:rotate previous with
     | Ok _ -> fail "the read must detect the changed list of day files"
     | Error (Dated_jsonl.Io_error { operation = Dated_jsonl.Check_selection; _ }) -> ()
     | Error err -> fail (Dated_jsonl.read_error_to_string err));
    check int "the fold is not replayed on failure" 1 !folded_first;
    check (list string) "earlier result stays immutable"
      (if warm then [ "0"; "2" ] else []) (rows previous);
    check (list string) "a new read sees the complete sequence" complete
      (rows (refresh store ~days previous)))

let test_earlier_file_replaced_during_fold () =
  with_store (fun location store ->
    let earlier = fixed_now -. Kept.seconds_per_day in
    write_line location ~ts:earlier "1";
    write_line location ~ts:fixed_now "2";
    let days = Kept.days_between ~since:earlier ~until:fixed_now in
    let first = (Dated_jsonl.Store.dated_path location ~ts:earlier).path in
    let replace rows entry =
      (match entry with
       | Dated_jsonl.Parsed (`Int 2) ->
         let tmp = first ^ ".new" in
         Out_channel.with_open_bin tmp (fun oc -> output_string oc "4\n");
         Unix.rename tmp first
       | Dated_jsonl.Parsed _ | Dated_jsonl.Malformed_json _ -> ());
      collect rows entry
    in
    (match Kept.refresh store ~days ~init:[] ~f:replace Kept.empty with
     | Error (Dated_jsonl.Io_error { operation = Dated_jsonl.Check_selection; _ }) -> ()
     | Error err -> fail (Dated_jsonl.read_error_to_string err)
     | Ok _ -> fail "file replacement must invalidate the earlier cursor");
    check (list string) "replacement visible on a new read" [ "4"; "2" ]
      (rows (refresh store ~days Kept.empty)))

(* A write gives a file its new times before its new length. The writer here
   stops between the two, still holding the append mutex, until the reader has
   inspected the file. [starts_at] is the row whose fold starts the writer. *)
let check_append_while_reading ~starts_at () =
  with_store (fun location store ->
    let earlier = fixed_now -. Kept.seconds_per_day in
    write_line location ~ts:earlier "1";
    write_line location ~ts:fixed_now "2";
    let days = Kept.days_between ~since:earlier ~until:fixed_now in
    let path = (Dated_jsonl.Store.dated_path location ~ts:earlier).path in
    let times_changed = Semaphore.Binary.make false in
    let inspected = Semaphore.Binary.make false in
    let append () =
      Storage_lock_path.(Append.with_canonical (canonical path)) (fun () ->
        let before = Unix.stat path in
        Unix.utimes path before.st_atime (before.st_mtime +. 1.);
        Semaphore.Binary.release times_changed;
        Semaphore.Binary.acquire inspected;
        write_line location ~ts:earlier "3")
    in
    let writer = ref None in
    let start_append rows entry =
      (match entry, !writer with
       | Dated_jsonl.Parsed (`Int row), None when row = starts_at ->
         writer := Some (Thread.create append ());
         Semaphore.Binary.acquire times_changed
       | (Dated_jsonl.Parsed _ | Dated_jsonl.Malformed_json _), _ -> ());
      collect rows entry
    in
    let release_writer () =
      if Option.is_some !writer then Semaphore.Binary.release inspected
    in
    let result =
      Fun.protect
        ~finally:(fun () -> release_writer (); Option.iter Thread.join !writer)
        (fun () ->
          Dated_jsonl.For_testing.with_after_inspection ~path ~inspected:release_writer (fun () ->
            Kept.refresh store ~days ~init:[] ~f:start_append Kept.empty))
    in
    match result with
    | Error error ->
      fail ("an append during the read refused it: " ^ Dated_jsonl.read_error_to_string error)
    | Ok kept ->
      check (list string) "the rows the read started with" [ "1"; "2" ] (rows kept);
      check (list string) "the next read takes the appended row" [ "1"; "3"; "2" ]
        (rows (refresh store ~days kept)))

(* What an append never does to a file: change bytes and leave its length, or
   make it shorter. *)
let check_edit_while_reading edit () =
  with_store (fun location store ->
    write_line location ~ts:fixed_now "1";
    let path = (Dated_jsonl.Store.dated_path location ~ts:fixed_now).path in
    let edit_once = lazy (edit path) in
    let fold rows entry = Lazy.force edit_once; collect rows entry in
    match Kept.refresh store ~days:[ Kept.day_of fixed_now ] ~init:[] ~f:fold Kept.empty with
    | Error (Dated_jsonl.Io_error { operation = Dated_jsonl.Check_selection; _ }) -> ()
    | Error error -> fail (Dated_jsonl.read_error_to_string error)
    | Ok _ -> fail "a changed file was read as if rows had been appended")

let rewrite_same_length path =
  let before = Unix.stat path in
  Out_channel.with_open_gen [ Open_wronly; Open_binary ] 0o644 path (fun oc ->
    output_string oc "9\n");
  Unix.utimes path before.st_atime (before.st_mtime +. 1.)

let cut_short path = Unix.truncate path 0

let test_selected_and_direct_errors () =
  with_store (fun location _ ->
    let path = (Dated_jsonl.Store.dated_path location ~ts:fixed_now).path in
    let read load =
      load path ~cursor:None ~init:[] ~f:collect
    in
    let operation label expected = function
      | Error (Dated_jsonl.Io_error { operation; _ }) ->
          check bool label true (operation = expected)
      | Error error -> fail (Dated_jsonl.read_error_to_string error)
      | Ok _ -> fail "missing data was accepted"
    in
    operation "direct missing path" Dated_jsonl.Inspect
      (read Dated_jsonl.fold_file_appended_entries_result);
    operation "missing since selection" Dated_jsonl.Check_selection
      (read Dated_jsonl.fold_selected_file_appended_entries_result);
    mkdir_p path;
    match read Dated_jsonl.fold_selected_file_appended_entries_result with
    | Error (Dated_jsonl.Non_regular_file { kind = Directory; _ }) -> ()
    | Error error -> fail (Dated_jsonl.read_error_to_string error)
    | Ok _ -> fail "a directory became readable as a day file")

let test_days_left_out_are_dropped () =
  with_store (fun location store ->
    let yesterday = fixed_now -. Kept.seconds_per_day in
    write_line location ~ts:yesterday {|{"day":"yesterday"}|};
    write_line location ~ts:fixed_now {|{"day":"today"}|};
    let both =
      refresh store ~days:(Kept.days_between ~since:yesterday ~until:fixed_now) Kept.empty
    in
    check (list string) "both days, oldest first"
      [ {|{"day":"yesterday"}|}; {|{"day":"today"}|} ] (rows both);
    let today = refresh store ~days:[ Kept.day_of fixed_now ] both in
    check (list string) "a day no longer asked for is dropped" [ {|{"day":"today"}|} ] (rows today))

let () =
  run "dated_jsonl_kept_days"
    [ ( "kept days"
      , [ test_case "UTC midnight and negative fractions" `Quick test_sides_of_midnight
        ; test_case "sparse days and replacements" `Quick test_sparse_days_and_replacements
        ; test_case "reject nonfinite times before walking days" `Quick test_nonfinite_times
        ; test_case "days between" `Quick test_days_between
        ; test_case "a file is read whole once, then only what it gained" `Quick
            test_a_file_is_read_whole_once_then_only_what_it_gained
        ; test_case "a rotated file is not counted twice" `Quick
            test_a_rotated_file_is_not_counted_twice
        ; test_case "rotation between two days" `Quick (check_rotation_while_folding ~warm:false)
        ; test_case "rotation with retained days" `Quick (check_rotation_while_folding ~warm:true)
        ; test_case "distinguish a moved selection from path and kind errors" `Quick
            test_selected_and_direct_errors
        ; test_case "a later fold replaces an earlier file" `Quick test_earlier_file_replaced_during_fold
        ; test_case "an append to the file being read" `Quick (check_append_while_reading ~starts_at:1)
        ; test_case "an append to a file already read" `Quick (check_append_while_reading ~starts_at:2)
        ; test_case "a same-length edit still ends the read" `Quick
            (check_edit_while_reading rewrite_same_length)
        ; test_case "a cut file still ends the read" `Quick (check_edit_while_reading cut_short)
        ; test_case "days left out are dropped" `Quick test_days_left_out_are_dropped
        ] )
    ]
