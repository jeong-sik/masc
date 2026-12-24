(* A Keeper's turn log on disk (RFC librarian-call-only-proposes §5.2): what
   the tail says after each kind of line, and what an append does when the
   end it names is not the end. *)

open Alcotest
module Log = Masc.Keeper_turn_log
module Codec = Masc.Keeper_turn_log_codec
module Store = Masc.Keeper_turn_log_store

let log_id =
  match Log.Log_id.of_string (String.make 32 'a') with
  | Some id -> id
  | None -> fail "the test log id is not 32 hexadecimal characters"
;;

let turn_ref = Ids.Turn_ref.make ~trace_id:"trace-1" ~absolute_turn:7

let mark closed_messages : Log.mark =
  { trace = "trace-1"
  ; closed_messages
  ; session = ""
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = 0
  ; external_rows = 0
  }
;;

let started = Log.Log_started { id = log_id; at = 100.0; mark = mark 4 }

let opened baseline =
  Log.Opened
    { at = 101.0
    ; turn_ref
    ; runtime = "glm-main"
    ; task = No_task
    ; stimuli = []
    ; baseline = mark baseline
    }
;;

let closed ?(outcome = Log.Completed) turn after =
  Log.Closed { turn; at = 102.0; outcome; after = mark after; unattributed = []; own = [] }
;;

let reset before after =
  Log.Reset
    { at = 103.0; cause = Unannounced; before = mark before; after = mark after; closed_before = [] }
;;

let new_path () =
  Store.path_for_keepers_dir ~keepers_dir:(Filename.temp_dir "turn-log" "") ~keeper_id:"keeper-a"
;;

let read_error_text : Store.read_error -> string = function
  | Read_failed { detail; _ } -> "read failed: " ^ detail
  | Row_undecodable { offset; reason = Not_json } -> Printf.sprintf "row at %d is not JSON" offset
  | Row_undecodable { offset; reason = Malformed error } ->
    Printf.sprintf "row at %d: %s" offset (Masc.Keeper_memory_os_types.wire_error_to_string error)
  | Log_start_missing -> "log start missing"
  | Moved_while_reading -> "moved while reading"
;;

let append_error_text : Store.append_error -> string = function
  | End_moved { expected; actual } -> Printf.sprintf "end moved from %d to %d" expected actual
  | Directory_unavailable { detail; _ } -> "directory unavailable: " ^ detail
  | Write_failed { detail; _ } -> "write failed: " ^ detail
;;

(* The tail as text: where to append, where the next unit starts, the open
   turn, and the kind of the last line. *)
let tail_text path =
  match Store.read_tail path with
  | Error error -> read_error_text error
  | Ok Nothing_written -> "nothing written"
  | Ok (Written { rows_end; point; open_turn; last }) ->
    Printf.sprintf "end %d, next unit from %d, %s, last %s" rows_end point.closed_messages
      (match open_turn with
       | None -> "no open turn"
       | Some { opened; baseline; reset_since; _ } ->
         Printf.sprintf "turn open at %d from %d%s" opened baseline.closed_messages
           (if reset_since then " and reset since" else ""))
      (match last with
       | Log_started _ -> "log_started"
       | Opened _ -> "opened"
       | Closed _ -> "closed"
       | Reset _ -> "reset")
;;

let appended_at path ~at_end lines =
  match Store.append ~path ~at_end lines with
  | Ok appended -> appended
  | Error error -> failf "append at %d: %s" at_end (append_error_text error)
;;

let appended path ~at_end lines = (appended_at path ~at_end lines).new_end

let length_of line = String.length (Yojson.Safe.to_string (Codec.to_json line)) + 1

let write_raw path text =
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_creat; Open_binary ] 0o600 path
    (fun channel -> Out_channel.output_string channel text)
;;

let file_bytes path = In_channel.with_open_bin path In_channel.input_all

let test_tail_after_each_line () =
  let path = new_path () in
  check string "no file" "nothing written" (tail_text path);
  let after_start = appended path ~at_end:0 (started, []) in
  check int "the append returns the new end" (length_of started) after_start;
  check string "a started log"
    (Printf.sprintf "end %d, next unit from 4, no open turn, last log_started" after_start)
    (tail_text path);
  let after_opened = appended path ~at_end:after_start (opened 5, []) in
  check string "an admitted turn: the point has not moved"
    (Printf.sprintf "end %d, next unit from 4, turn open at %d from 5, last opened" after_opened
       after_start)
    (tail_text path);
  let after_resets = appended path ~at_end:after_opened (reset 6 0, [ reset 0 2 ]) in
  check string "resets inside the turn move the point and leave the turn open"
    (Printf.sprintf "end %d, next unit from 2, turn open at %d from 5 and reset since, last reset"
       after_resets
       after_start)
    (tail_text path);
  let after_closed = appended path ~at_end:after_resets (closed after_start 9, []) in
  check string "a closed turn"
    (Printf.sprintf "end %d, next unit from 9, no open turn, last closed" after_closed)
    (tail_text path);
  let after_reset = appended path ~at_end:after_closed (reset 9 0, []) in
  check string "a reset between turns"
    (Printf.sprintf "end %d, next unit from 0, no open turn, last reset" after_reset)
    (tail_text path)
;;

let continuation_text = function
  | Store.Continues_a_rolled_over_turn -> "continues a rolled-over turn"
  | Store.No_rolled_over_turn -> "no rolled-over turn"
;;

let continuation_of ?(trace_id = "trace-1") path =
  match Store.read_tail_and_unit_end path with
  | Ok (tail, unit_end) -> continuation_text (Store.continuation ~trace_id tail unit_end)
  | Error error -> read_error_text error
;;

(* RFC turn-rolls-over-when-one-turn-overflows-the-window, D4: the tail
   carries the line that ended its last unit. A rolled-over [Closed] says the
   next turn continues it, an [Opened] after it does not change that, and a
   later [Closed] or [Reset] does. *)
let test_the_tail_names_the_line_that_ended_its_last_unit () =
  let path = new_path () in
  check string "nothing written" "no rolled-over turn" (continuation_of path);
  let after_start = appended path ~at_end:0 (started, []) in
  check string "a started log" "no rolled-over turn" (continuation_of path);
  let after_opened = appended path ~at_end:after_start (opened 4, []) in
  let after_rolled =
    appended path ~at_end:after_opened (closed ~outcome:Log.Rolled_over after_start 7, [])
  in
  check string "a rolled-over turn" "continues a rolled-over turn" (continuation_of path);
  check string "on another trace" "no rolled-over turn" (continuation_of ~trace_id:"trace-2" path);
  (match Store.read_tail_and_unit_end path with
   | Ok (Written { point; _ }, Some (Turn_closed Rolled_over)) ->
     check int "the point is the rolled-over turn's end" 7 point.closed_messages
   | Ok ((_ : Store.tail), (_ : Store.unit_end option)) ->
     fail "the tail does not end with a rolled-over Closed"
   | Error error -> fail (read_error_text error));
  let after_next_opened = appended path ~at_end:after_rolled (opened 7, []) in
  check string "the next turn admitted after it" "continues a rolled-over turn"
    (continuation_of path);
  let after_next_closed =
    appended path ~at_end:after_next_opened (closed after_rolled 9, [])
  in
  check string "the next turn closed" "no rolled-over turn" (continuation_of path);
  let after_second_roll =
    appended path ~at_end:after_next_closed
      (opened 9, [ closed ~outcome:Log.Rolled_over after_next_closed 11 ])
  in
  check string "a second rollover" "continues a rolled-over turn" (continuation_of path);
  let (_ : int) = appended path ~at_end:after_second_roll (reset 11 0, []) in
  check string "a reset after it" "no rolled-over turn" (continuation_of path)
;;

(* An admission that finds the last turn unclosed closes it and opens its own
   in one append. *)
let test_two_lines_in_one_append () =
  let path = new_path () in
  let after_start = appended path ~at_end:0 (started, []) in
  let after_opened = appended path ~at_end:after_start (opened 5, []) in
  let missing = closed ~outcome:Close_missing after_start 8 in
  let both = appended_at path ~at_end:after_opened (missing, [ opened 8 ]) in
  let after_both = both.new_end in
  check int "both lines landed" (after_opened + length_of missing + length_of (opened 8)) after_both;
  check int "the append says where its last line starts" (after_opened + length_of missing)
    both.last_at;
  check string "the second line is the open turn"
    (Printf.sprintf "end %d, next unit from 8, turn open at %d from 8, last opened" after_both
       (after_opened + length_of missing))
    (tail_text path)
;;

let test_stale_end_writes_nothing () =
  let path = new_path () in
  let after_start = appended path ~at_end:0 (started, []) in
  let after_opened = appended path ~at_end:after_start (opened 5, []) in
  let before = file_bytes path in
  (match Store.append ~path ~at_end:after_start (opened 5, []) with
   | Error (End_moved { expected; actual }) ->
     check (pair int int) "the append names both ends" (after_start, after_opened)
       (expected, actual)
   | Error other -> failf "expected End_moved, got %s" (append_error_text other)
   | Ok (_ : Store.appended) -> fail "an append at a stale end was written");
  check string "the file is as it was" before (file_bytes path)
;;

(* The file was replaced by one of the same length that ends in a fragment.
   The end that was read is its length, yet no row ends there. *)
let test_replaced_by_a_file_that_ends_in_a_fragment () =
  let path = new_path () in
  let after_start = appended path ~at_end:0 (started, []) in
  let replacement = String.make after_start 'x' in
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel replacement);
  (match Store.append ~path ~at_end:after_start (opened 5, []) with
   | Error (End_moved { expected; actual }) ->
     check (pair int int) "the caller is told to read the tail again" (after_start, after_start)
       (expected, actual)
   | Error other -> failf "expected End_moved, got %s" (append_error_text other)
   | Ok (_ : Store.appended) -> fail "an append after a fragment that was counted as rows");
  check string "the file is as it was" replacement (file_bytes path)
;;

(* A crash can leave the start of a line with no line break. It was never a
   line: the tail stops before it and the next append cuts it. *)
let test_torn_fragment () =
  let path = new_path () in
  let after_start = appended path ~at_end:0 (started, []) in
  write_raw path {|{"line":"opened","at":10|};
  check string "the tail stops before the fragment"
    (Printf.sprintf "end %d, next unit from 4, no open turn, last log_started" after_start)
    (tail_text path);
  let after_opened = appended path ~at_end:after_start (opened 5, []) in
  check int "the append wrote from the last line break" (after_start + length_of (opened 5))
    after_opened;
  check int "and the fragment is gone" after_opened (String.length (file_bytes path));
  let only_fragment = new_path () in
  Unix.mkdir (Filename.dirname only_fragment) 0o700;
  write_raw only_fragment {|{"line":"log_st|};
  check string "a file that holds only a fragment" "nothing written" (tail_text only_fragment);
  let landed = appended only_fragment ~at_end:0 (started, []) in
  check int "an append at 0 cuts it" (length_of started) landed
;;

let test_tail_that_cannot_be_read () =
  let path = new_path () in
  let after_start = appended path ~at_end:0 (started, []) in
  write_raw path "not json\n";
  check string "a line that is not JSON"
    (Printf.sprintf "row at %d is not JSON" after_start)
    (tail_text path);
  let other = new_path () in
  let after_start = appended other ~at_end:0 (started, []) in
  write_raw other "{\"line\":\"finished\"}\n";
  check string "a line of an unknown kind"
    (Printf.sprintf "row at %d: %s" after_start
       (Masc.Keeper_memory_os_types.wire_error_to_string
          { path = [ Wire_field "line" ]; reason = Unknown_token "finished" }))
    (tail_text other);
  let headless = new_path () in
  let (_ : int) = appended headless ~at_end:0 (reset 3 0, []) in
  check string "lines with no start" "log start missing" (tail_text headless)
;;

(* An undecodable line farther back than the tail needs is not read. *)
let start_text path =
  match Store.read_start path with
  | Error error -> read_error_text error
  | Ok None -> "nothing written"
  | Ok (Some { id; at; mark }) ->
    Printf.sprintf "%s at %.0f, %d closed" (Log.Log_id.to_string id) at mark.closed_messages
;;

let test_start () =
  let path = new_path () in
  check string "no file" "nothing written" (start_text path);
  let after_start = appended path ~at_end:0 (started, []) in
  let first = Printf.sprintf "%s at 100, 4 closed" (Log.Log_id.to_string log_id) in
  check string "the first line" first (start_text path);
  let (_ : int) = appended path ~at_end:after_start (opened 4, [ closed 0 9 ]) in
  check string "the first line, whatever follows it" first (start_text path);
  let fragment = new_path () in
  Unix.mkdir (Filename.dirname fragment) 0o700;
  write_raw fragment {|{"line":"log_st|};
  check string "a fragment is not a line" "nothing written" (start_text fragment);
  let garbage = new_path () in
  Unix.mkdir (Filename.dirname garbage) 0o700;
  write_raw garbage "not json\n";
  check string "a first line that does not decode" "row at 0 is not JSON" (start_text garbage);
  let headless = new_path () in
  let (_ : int) = appended headless ~at_end:0 (closed 0 9, []) in
  check string "a first line that does not start the log" "log start missing"
    (start_text headless)
;;

let test_reads_only_as_far_as_it_must () =
  let path = new_path () in
  Unix.mkdir (Filename.dirname path) 0o700;
  write_raw path "not json\n";
  let garbage = String.length "not json\n" in
  let after_closed = appended path ~at_end:garbage (closed 0 9, []) in
  check string "the walk stops at the closed line"
    (Printf.sprintf "end %d, next unit from 9, no open turn, last closed" after_closed)
    (tail_text path);
  (match Store.read_for_append ~new_log_id:log_id path with
   | Error (Store.Row_undecodable { offset = 0; _ }) -> ()
   | Error error -> fail (read_error_text error)
   | Ok _ -> fail "no file id can be issued from a bad first row");
  let started_path = new_path () in
  let begin_at = appended started_path ~at_end:0 (started, []) in
  write_raw started_path "not json\n";
  let (_ : int) = appended started_path ~at_end:(begin_at + garbage) (closed 0 9, []) in
  match Store.read_for_append ~new_log_id:(Log.Log_id.fresh ()) started_path with
  | Ok (id, Written _) ->
    check bool "use the existing id, without scanning the middle" true (Log.Log_id.equal id log_id)
  | Ok (_, Nothing_written) -> fail "the file has complete lines"
  | Error error -> fail (read_error_text error)
;;

(* #57923: the scan under the turn log decodes rows in chunks, small ones
   in place and larger ones in the CPU pool. *)
module Scan = Masc.Private_jsonl_scan

let reader path =
  match Store.read_for_scan path with
  | Ok (Some r) -> r
  | Ok None -> fail "the file was empty"
  | Error e -> fail (read_error_text e)
;;

let test_scan_pinned_to_first_row () =
  let path = new_path () in
  let first_end = appended path ~at_end:0 (started, []) in
  let at_end = appended path ~at_end:first_end (reset 4 0, []) in
  let source = reader path in
  let replace () =
    let other = Log.Log_started { id = Log.Log_id.fresh (); at = 100.0; mark = mark 4 } in
    Sys.remove path;
    let length = appended path ~at_end:0 (other, [ reset 4 0 ]) in
    check int "replacement length" at_end length
  in
  replace ();
  List.iter
    (fun from ->
       match Store.scan_from source ~from ~require_row:false ~init:()
               ~f:(fun () _ -> fail "the replacement reached the callback") with
       | Error (Scan.Scan_failed Moved) -> ()
       | _ -> failf "replacement accepted at %d" from)
    [ 0; first_end; first_end + 1; at_end; at_end + 1 ];
  let source = reader path in
  write_raw path "fragment";
  (match Store.scan_from source ~from:at_end ~require_row:true ~init:()
           ~f:(fun () _ -> fail "a fragment was delivered") with
   | Error (Not_a_row_start { from; length }) ->
     check (pair int int) "position and length in one locked window"
       (at_end, at_end + String.length "fragment") (from, length)
   | _ -> fail "an incomplete row cannot resume a unit");
  Sys.remove path;
  match Store.scan_from source ~from:0 ~require_row:false ~init:()
          ~f:(fun () _ -> fail "a missing file was read") with
  | Error (Scan_failed Moved) -> ()
  | _ -> fail "a missing pinned file is a move, even at zero"
;;

let test_a_refused_close_must_still_exist () =
  List.iter (fun cut ->
    let path = new_path () in
    let start = appended path ~at_end:0 (started, []) in
    let at = appended path ~at_end:start (opened 4, []) in
    let past = appended path ~at_end:at (closed start 5, []) in
    let source = reader path in
    let scan =
      Store.scan_from source ~from:at ~require_row:true ~init:()
        ~f:(fun () row ->
          let confirm () =
            Store.confirm_row source ~at ~past ~matches:(String.equal row.row)
          in
          check bool "the original row" true (Result.is_ok (confirm ()));
          Unix.truncate path (cut start at past);
          Scan.Stop (confirm ()))
    in
    match scan with
    | Ok (Stopped (Error Scan.Moved)) -> ()
    | _ -> fail "a vanished row must not become a skip")
    [ (fun start _ _ -> start); (fun _ at _ -> at); (fun _ _ past -> past - 1) ]
;;

let test_scan_across_windows () =
  let path = new_path () in
  let tail = List.init Store.scan_window_rows (fun _ -> reset 4 0) in
  let at_end = appended path ~at_end:0 (started, tail) in
  let source = reader path in
  let seen = ref 0 in
  let replace () =
    let other = Log.Log_started { id = Log.Log_id.fresh (); at = 100.0; mark = mark 4 } in
    Sys.remove path;
    check int "same length" at_end (appended path ~at_end:0 (other, tail))
  in
  let result =
    Store.scan_from source ~from:0 ~require_row:true ~init:()
      ~f:(fun () _ ->
        incr seen;
        if Int.equal !seen 1 then replace ();
        Scan.Continue ())
  in
  (match result with
   | Error (Scan_failed Moved) -> ()
   | _ -> fail "the next window read another file");
  check int "only rows of the pinned file" Store.scan_window_rows !seen;
  let source = reader path in
  ignore (appended path ~at_end (reset 4 0, []) : int);
  match Store.scan_from source ~from:at_end ~require_row:true ~init:0
          ~f:(fun n _ -> Scan.Continue (n + 1)) with
  | Ok (Reached_end n) -> check int "appending remains possible" 1 n
  | _ -> fail "an append did not replace the file"
;;

let rows_file lines =
  let path = Filename.concat (Filename.temp_dir "private-jsonl-scan" "") "rows.jsonl" in
  write_raw path (String.concat "" (List.map (fun line -> line ^ "\n") lines));
  path
;;

(* [count] rows of [width] bytes each, before the line break. *)
let wide_rows ~count ~width =
  List.init count (fun index ->
    let label = Printf.sprintf "row-%d-" index in
    label ^ String.make (width - String.length label) 'x')
;;

(* Pool jobs whose name ends with [suffix], over every lane: [Pool_wait]
   records a job when a worker takes it, so work run in place is not
   counted. *)
let pool_jobs_named suffix =
  let open Yojson.Safe.Util in
  let json = Pool_wait.to_json () in
  List.fold_left
    (fun acc lane ->
       match member lane json with
       | `Null -> acc
       | lane_json ->
         List.fold_left
           (fun acc entry ->
              if String.ends_with ~suffix (to_string (member "name" entry))
              then acc + to_int (member "count" entry)
              else acc)
           acc
           (to_list (member "by_name" lane_json)))
    0
    [ "read"; "background" ]
;;

let test_decoded_rows_keep_their_offsets () =
  let lines = [ "a"; "bb"; ""; "dddd"; "eeeee"; "f"; "gggggggg" ] in
  let path = rows_file lines in
  let expected =
    List.rev
      (snd
         (List.fold_left
            (fun (at, acc) line -> at + String.length line + 1, (at, line) :: acc)
            (0, [])
            lines))
  in
  match
    Scan.fold_decoded path ~rows_per_read:3 ~decode:(fun ~at row -> at, row) ~init:[]
      ~f:(fun acc row -> row :: acc)
  with
  | Ok acc ->
    check (list (pair int string)) "every row at the offset it starts at" expected (List.rev acc)
  | Error error -> failf "scan: %s" (Scan.error_to_string error)
;;

(* The window that reaches the last complete row ends the scan: the file is
   not read again to learn that nothing follows. A row appended before that
   window is read is in it. *)
let test_a_scan_ends_with_the_window_that_reaches_the_end () =
  let scan path ~rows_per_read ~at_first =
    match
      Scan.fold_decoded path ~rows_per_read ~decode:(fun ~at:(_ : int) row -> row) ~init:[]
        ~f:(fun seen row ->
          if List.is_empty seen then at_first ();
          row :: seen)
    with
    | Ok seen -> List.rev seen
    | Error error -> failf "scan: %s" (Scan.error_to_string error)
  in
  let rows = [ "a"; "b"; "c" ] in
  let whole = rows_file rows in
  check (list string) "one window held every row" rows
    (scan whole ~rows_per_read:3 ~at_first:(fun () -> Sys.remove whole));
  let growing = rows_file rows in
  check (list string) "a row appended before the last window" (rows @ [ "d" ])
    (scan growing ~rows_per_read:2 ~at_first:(fun () -> write_raw growing "d\n"))
;;

(* The scan back hands over what a forward scan does, the last row first,
   between the two ends it is given and however many rows a locked read takes. *)
let test_a_scan_back_is_the_scan_reversed () =
  let lines = [ "a"; "bb"; ""; "dddd"; String.make 70_000 'e'; "f"; "gggggggg" ] in
  let path = rows_file lines in
  let row_end, rows_rev =
    List.fold_left
      (fun (at, rows_rev) line -> at + String.length line + 1, (at, line) :: rows_rev)
      (0, [])
      lines
  in
  let rows = List.rev rows_rev in
  let back ~from ~row_end ~rows_per_read ~f =
    match
      Scan.fold_back_decoded ~from path ~prefix:"a\n" ~row_end ~rows_per_read
        ~decode:(fun ~at row -> at, row) ~init:[] ~f
    with
    | Ok folded -> folded
    | Error error -> failf "scan back: %s" (Scan.error_to_string error)
  in
  let starts = List.map fst rows in
  let inside_a_row = 1 + fst (List.find (fun (_, line) -> String.equal line "dddd") rows) in
  List.iter
    (fun rows_per_read ->
       List.iter
         (fun (from, row_end) ->
            match
              back ~from ~row_end ~rows_per_read ~f:(fun later row ->
                (Scan.Continue (row :: later) : (_, unit) Scan.step))
            with
            | Scan.Reached_end found ->
              check bool
                (Printf.sprintf "every row from %d to %d, %d a read" from row_end rows_per_read)
                true
                (found
                 = List.filter
                     (fun (at, line) -> at < row_end && at + String.length line + 1 > from)
                     rows)
            | Scan.Stopped () -> fail "nothing stopped the scan")
         (List.concat_map
            (fun from -> List.map (fun row_end -> from, row_end) (row_end :: starts))
            (inside_a_row :: starts));
       match
         back ~from:0 ~row_end ~rows_per_read ~f:(fun later ((_, line) as row) ->
           if String.equal line "dddd" then Scan.Stop (row :: later) else Scan.Continue (row :: later))
       with
       | Scan.Stopped found ->
         check int (Printf.sprintf "stopped at its row, %d a read" rows_per_read) 4 (List.length found)
       | Scan.Reached_end (_ : (int * string) list) -> fail "the scan went past the row that stops it")
    [ 1; 2; 3; 256 ]
;;

(* A reader names one file and one end. Lines appended since are not read,
   and a file cut below that end, put in its place or gone is a move. *)
let test_a_scan_back_reads_the_file_its_reader_saw () =
  let path = new_path () in
  let first_end = appended path ~at_end:0 (started, []) in
  let at_end = appended path ~at_end:first_end (reset 4 0, []) in
  let source = reader path in
  let back () =
    Store.scan_back source ~init:[] ~f:(fun later row ->
      (Scan.Continue (row.at :: later) : (_, unit) Scan.step))
  in
  let moved what =
    match back () with
    | Error Scan.Moved -> ()
    | Error (Scan.Read_failed { detail; _ }) -> failf "%s: %s" what detail
    | Ok (Scan.Reached_end _ | Scan.Stopped ()) -> failf "%s was read" what
  in
  let (_ : int) = appended path ~at_end (reset 4 0, []) in
  (match back () with
   | Ok (Scan.Reached_end offsets) ->
     check (list int) "the lines the reader saw" [ 0; first_end ] offsets
   | Ok (Scan.Stopped ()) -> fail "nothing stopped the scan"
   | Error error -> failf "scan back: %s" (Scan.error_to_string error));
  Unix.truncate path first_end;
  moved "a log cut below the reader's end";
  Sys.remove path;
  let other = Log.Log_started { id = Log.Log_id.fresh (); at = 100.0; mark = mark 4 } in
  check int "the replacement's length" at_end (appended path ~at_end:0 (other, [ reset 4 0 ]));
  moved "another log of the same length";
  Sys.remove path;
  moved "no log"
;;

let test_a_stop_decodes_one_chunk () =
  let width = 1000 in
  let path = rows_file (wide_rows ~count:300 ~width) in
  let decoded = Atomic.make 0 in
  let result =
    Scan.fold_from_decoded path ~from:0 ~rows_per_read:256
      ~decode:(fun ~at:(_ : int) row ->
        Atomic.incr decoded;
        row)
      ~init:0
      ~f:(fun seen (_ : string) ->
        if seen = 2 then Scan.Stop (seen + 1) else Scan.Continue (seen + 1))
  in
  (match result with
   | Ok (Scan.Stopped seen) -> check int "the stop came at the third row" 3 seen
   | Ok (Scan.Reached_end _) -> fail "the scan read past the row that stops it"
   | Error (Scan.Scan_failed error) -> failf "scan: %s" (Scan.error_to_string error)
   | Error (Scan.Not_a_row_start { from; length }) ->
     failf "offset %d is not a row start in %d bytes" from length);
  check int "only the first chunk was decoded"
    (Scan.inline_chunk_bytes / (width + 1))
    (Atomic.get decoded)
;;

let test_large_chunks_decode_in_the_pool () =
  let width = 1000 in
  let lines = wide_rows ~count:100 ~width in
  let path = rows_file lines in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Domain_pool_ref.set pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let before = pool_jobs_named "decode_chunk" in
  let rows =
    match
      Scan.fold_decoded path ~rows_per_read:256 ~decode:(fun ~at:(_ : int) row -> row) ~init:[]
        ~f:(fun acc row -> row :: acc)
    with
    | Ok acc -> List.rev acc
    | Error error -> failf "scan: %s" (Scan.error_to_string error)
  in
  check (list string) "every row, in order" lines rows;
  (* 16 rows fit the first chunk of 16 KiB and decode in place; the next 32
     and then the last 52 are larger chunks, one pool job each. *)
  check int "the two larger chunks were pool jobs" 2 (pool_jobs_named "decode_chunk" - before);
  let numbered = List.mapi (fun index line -> index + 1, line) lines in
  check (list (pair int string)) "decode_rows keeps the order through the pool" numbered
    (Scan.decode_rows ~decode:(fun number line -> number, line) numbered)
;;

(* A row over the in-place limit is a chunk of its own and one pool job, and
   the chunk limit grows across windows rather than starting again: with
   1,001-byte rows read 20 at a time, the first window decodes in place (16
   rows, then 4) and the second, under a 64 KiB limit, is one chunk of 20
   rows and one pool job. *)
let test_oversize_rows_and_windows_in_the_pool () =
  let big = String.make 20_000 'y' in
  let big_path = rows_file [ big ] in
  let lines = wide_rows ~count:40 ~width:1000 in
  let windows_path = rows_file lines in
  let all path ~rows_per_read =
    match
      Scan.fold_decoded path ~rows_per_read ~decode:(fun ~at:(_ : int) row -> row) ~init:[]
        ~f:(fun acc row -> row :: acc)
    with
    | Ok acc -> List.rev acc
    | Error error -> failf "scan: %s" (Scan.error_to_string error)
  in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Domain_pool_ref.set pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let before = pool_jobs_named "decode_chunk" in
  check (list string) "the one large row" [ big ] (all big_path ~rows_per_read:8);
  check int "a large first row is one pool job" 1 (pool_jobs_named "decode_chunk" - before);
  let before = pool_jobs_named "decode_chunk" in
  check (list string) "every row across both windows" lines (all windows_path ~rows_per_read:20);
  check int "only the second window was a pool job" 1 (pool_jobs_named "decode_chunk" - before)
;;

let () =
  run "keeper_turn_log_store"
    [ ( "tail"
      , [ test_case "after each kind of line" `Quick test_tail_after_each_line
        ; test_case "the tail names the line that ended its last unit" `Quick
            test_the_tail_names_the_line_that_ended_its_last_unit
        ; test_case "a torn fragment" `Quick test_torn_fragment
        ; test_case "a tail that cannot be read" `Quick test_tail_that_cannot_be_read
        ; test_case "reads only as far as it must" `Quick test_reads_only_as_far_as_it_must
        ; test_case "the line that starts the log" `Quick test_start
        ] )
    ; ( "decoding"
      , [ test_case "check the first row even at EOF" `Quick test_scan_pinned_to_first_row
        ; test_case "a refused close survives revalidation" `Quick test_a_refused_close_must_still_exist
        ; test_case "never continue into another file" `Quick test_scan_across_windows
        ; test_case "decoded rows keep their offsets" `Quick test_decoded_rows_keep_their_offsets
        ; test_case "a scan ends with the window that reaches the end" `Quick
            test_a_scan_ends_with_the_window_that_reaches_the_end
        ; test_case "a scan back is the scan reversed" `Quick test_a_scan_back_is_the_scan_reversed
        ; test_case "a scan back reads the file its reader saw" `Quick
            test_a_scan_back_reads_the_file_its_reader_saw
        ; test_case "a stop decodes one chunk" `Quick test_a_stop_decodes_one_chunk
        ; test_case "larger chunks decode in the pool" `Quick test_large_chunks_decode_in_the_pool
        ; test_case "oversize rows and windows in the pool" `Quick
            test_oversize_rows_and_windows_in_the_pool
        ] )
    ; ( "append"
      , [ test_case "two lines in one append" `Quick test_two_lines_in_one_append
        ; test_case "a stale end writes nothing" `Quick test_stale_end_writes_nothing
        ; test_case "a file replaced by one that ends in a fragment" `Quick
            test_replaced_by_a_file_that_ends_in_a_fragment
        ] )
    ]
;;
