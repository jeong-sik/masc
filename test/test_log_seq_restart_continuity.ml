(* Regression: [seq] stopped identifying a row in the daily JSONL.

   [Log.Ring.total] is process-local but the JSONL sink is per-UTC-day and
   append-only, so every restart used to resume the sequence at the number of
   rows it managed to restore — capped at [capacity] — and then re-issue
   numbers that rows already in the file carried. Measured on
   [.masc/logs/system_log_2026-08-21.jsonl]: 130,102 rows, 35,068 distinct
   [seq], twelve resets inside the one file, one value reused ten times. A
   dashboard cursor taken before a restart therefore pointed into the middle
   of the reissued range and silently skipped or replayed records.

   The file below reproduces the shape the resets leave behind — a row from a
   run that reached a high sequence, followed by rows from a run that resumed
   low — and pins two things: the next sequence this process hands out is
   above every sequence on disk, and the restored window still answers
   exactly the rows it holds rather than scanning ring slots this process
   never filled. *)

open Masc

let high_seq_on_disk = 90_000

let utc_day ~days_ago =
  let tm = Unix.gmtime (Unix.gettimeofday () -. (float_of_int days_ago *. 86400.0)) in
  Printf.sprintf
    "%04d-%02d-%02d"
    (tm.Unix.tm_year + 1900)
    (tm.Unix.tm_mon + 1)
    tm.Unix.tm_mday

let row ~seq ~message =
  Printf.sprintf
    {|{"seq":%d,"ts":"2026-08-22T00:00:00Z","level":"INFO","source":"structured","module":"Misc","keeper_name":"system","turn_id":null,"message":%s,"details":null,"category":null}|}
    seq
    (Yojson.Safe.to_string (`String message))

let rec rm_rf path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then begin
      Array.iter
        (fun name -> rm_rf (Filename.concat path name))
        (Sys.readdir path);
      Sys.rmdir path
    end
    else Sys.remove path

let write_day dir ~days_ago lines =
  let path =
    Filename.concat dir (Printf.sprintf "system_log_%s.jsonl" (utc_day ~days_ago))
  in
  Out_channel.with_open_bin path (fun oc ->
    List.iter (fun line -> output_string oc (line ^ "\n")) lines);
  path

let write_restart_shaped_log dir =
  rm_rf dir;
  Sys.mkdir dir 0o755;
  write_day dir ~days_ago:0
    [ row ~seq:0 ~message:"run-a first"
    ; row ~seq:1 ~message:"run-a second"
    ; row ~seq:high_seq_on_disk ~message:"run-a last before restart"
    ; row ~seq:2 ~message:"run-b reissued 2"
    ]

let restored_rows = 4

let open_file_sink ?identity_recheck_interval_s dir =
  match Log.Ring.init_file_sink ?identity_recheck_interval_s dir with
  | Ok () -> ()
  | Error error -> Alcotest.fail (Log.Ring.file_sink_error_to_string error)
;;

let test_next_sequence_clears_every_sequence_on_disk () =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      "masc-test-log-seq-restart-continuity"
  in
  let path = write_restart_shaped_log dir in
  open_file_sink dir;
  Log.Misc.info "seq-restart-continuity: first emit after restore";
  (match Log.Ring.recent ~limit:1 () with
   | [] -> Alcotest.fail "the emit after restore is not in the ring"
   | newest :: _ ->
     Alcotest.(check bool)
       "a sequence issued after restore is above every sequence on disk"
       true
       (newest.Log.Ring.seq > high_seq_on_disk));
  let bounds = Log.Ring.bounds () in
  Alcotest.(check int)
    "the live window starts at the first restored sequence"
    (high_seq_on_disk + 1)
    bounds.Log.Ring.start_seq;
  Alcotest.(check bool)
    "nothing was evicted from a window this small"
    false
    bounds.Log.Ring.dropped_before;
  (* Resuming the counter without moving the window lower bound would make
     [recent] scan [total - capacity, total), i.e. tens of thousands of ring
     slots this process never wrote. *)
  Alcotest.(check int)
    "the window answers the restored rows and the new one, nothing else"
    (restored_rows + 1)
    (List.length (Log.Ring.recent ~limit:Log.Ring.capacity ()));
  Alcotest.(check bool) "the daily file is still the sink" true (Sys.file_exists path);
  rm_rf dir

let restored_messages () =
  Log.Ring.recent ~limit:Log.Ring.capacity ()
  |> List.map (fun (entry : Log.Ring.entry) -> entry.message)

(* A day file grows to hundreds of thousands of rows. The first row here is
   JSON but no log entry, so a restore that decoded the whole file would refuse
   to start. The rows take several read blocks, so some of them lie across two. *)
let test_only_the_newest_rows_are_read () =
  let dir = Filename.temp_dir "masc-test-log-restore-tail" "" in
  let extra = 5 in
  let last = Log.Ring.capacity + extra - 1 in
  let message index = Printf.sprintf "row %d" index in
  let rows = List.init (last + 1) (fun index -> row ~seq:index ~message:(message index)) in
  ignore (write_day dir ~days_ago:0 ("{}" :: rows) : string);
  open_file_sink dir;
  let messages = restored_messages () in
  Alcotest.(check int) "the ring is full" Log.Ring.capacity (List.length messages);
  Alcotest.(check bool)
    "it holds the newest rows, each once and in their order"
    true
    (List.equal String.equal (List.init Log.Ring.capacity (fun i -> message (last - i))) messages);
  Alcotest.(check int)
    "the sequence resumes above the last row"
    (last + 1)
    (Log.Ring.bounds ()).Log.Ring.start_seq;
  rm_rf dir

let test_yesterday_fills_what_today_lacks () =
  let dir = Filename.temp_dir "masc-test-log-restore-two-days" "" in
  ignore
    (write_day dir ~days_ago:1
       [ row ~seq:7 ~message:"yesterday first"; row ~seq:8 ~message:"yesterday last" ]
     : string);
  ignore (write_day dir ~days_ago:0 [ row ~seq:9 ~message:"today" ] : string);
  open_file_sink dir;
  Alcotest.(check (list string))
    "today's rows follow yesterday's"
    [ "today"; "yesterday last"; "yesterday first" ]
    (restored_messages ());
  rm_rf dir

(* A row longer than a read block, in letters of three bytes each, lies across
   several blocks and is cut inside letters. A stop in the middle of a write
   leaves the last row without its line break, or a line that is no JSON. *)
let test_rows_cut_by_a_block_or_a_stop_are_whole () =
  let dir = Filename.temp_dir "masc-test-log-restore-cut" "" in
  let letters = 800_000 in
  let long = String.concat "" (List.init letters (fun _ -> "\xed\x95\x9c")) in
  ignore (write_day dir ~days_ago:1 [] : string);
  let path =
    write_day dir ~days_ago:0
      [ row ~seq:1 ~message:"before"; {|{"seq":2,"ts":|}; row ~seq:3 ~message:long ]
  in
  Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 path (fun oc ->
    output_string oc (row ~seq:4 ~message:"no line break"));
  open_file_sink dir;
  Alcotest.(check bool)
    "each row once, whole and in order"
    true
    (List.equal String.equal [ "no line break"; long; "before" ] (restored_messages ()));
  rm_rf dir

let () =
  Alcotest.run
    "log_seq_restart_continuity"
    [ ( "restart"
      , [ Alcotest.test_case
            "the sequence resumes above the file"
            `Quick
            test_next_sequence_clears_every_sequence_on_disk
        ; Alcotest.test_case
            "only the newest rows are read"
            `Quick
            test_only_the_newest_rows_are_read
        ; Alcotest.test_case
            "yesterday fills what today lacks"
            `Quick
            test_yesterday_fills_what_today_lacks
        ; Alcotest.test_case
            "rows cut by a block or a stop are whole"
            `Quick
            test_rows_cut_by_a_block_or_a_stop_are_whole
        ] )
    ]
