(** Tests for Dated_jsonl date-split JSONL storage. *)

open Alcotest

let counter = ref 0

let tmpdir prefix =
  incr counter;
  let dir = Filename.concat
    (Filename.get_temp_dir_name ())
    (Printf.sprintf "%s_%d_%d_%.0f" prefix !counter (Unix.getpid ()) (Unix.gettimeofday ()))
  in
  Fs_compat.mkdir_p dir;
  dir

(* Every store here is a listed store under a fresh temporary root. The
   store's directory is [Dated_jsonl.Store.dir location]; it exists, as the
   temporary directory did before. *)
let store_under root = Dated_jsonl.Store.(at (root_of_masc_dir root) Root.Audit)

let temp_store prefix =
  let location = store_under (tmpdir prefix) in
  Fs_compat.mkdir_p (Dated_jsonl.Store.dir location);
  location

let make_json i =
  `Assoc [("i", `Int i); ("ts", `Float (Unix.gettimeofday ()))]

let json_i json = Yojson.Safe.Util.(json |> member "i" |> to_int)

(* ── append creates YYYY-MM/DD.jsonl ──────────────────── *)

let test_append_creates_dated_file () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_append" in
  let dir = Dated_jsonl.Store.dir location in
  let store = Dated_jsonl.open_store location in
  Dated_jsonl.append store (make_json 1);
  Dated_jsonl.append store (make_json 2);
  (* Verify directory structure exists *)
  let open Unix in
  let tm = gmtime (gettimeofday ()) in
  let month = Printf.sprintf "%04d-%02d" (tm.tm_year + 1900) (tm.tm_mon + 1) in
  let day = Printf.sprintf "%02d.jsonl" tm.tm_mday in
  let month_dir = Filename.concat dir month in
  let file = Filename.concat month_dir day in
  check bool "month dir exists" true (Sys.file_exists month_dir);
  check bool "day file exists" true (Sys.file_exists file);
  (* Verify file content *)
  let content = Fs_compat.load_file file in
  let lines = String.split_on_char '\n' content
    |> List.filter (fun l -> String.trim l <> "") in
  check int "two lines" 2 (List.length lines)

(* ── append_notifying_commit reports the commit point ─── *)

exception After_commit

let test_notifying_commit_reports_durable_row () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_commit" in
  let store = Dated_jsonl.open_store location in
  let committed = ref false in
  (match
     Dated_jsonl.append_notifying_commit store (make_json 1)
       ~on_committed:(fun () -> committed := true; raise After_commit)
   with
   | () -> fail "an exception after the commit must propagate"
   | exception After_commit -> ());
  check bool "commit was reported before the failure" true !committed;
  check (list int) "the row is durable" [1]
    (List.map json_i (Dated_jsonl.read_recent store 10))

(* ── read_recent returns newest N in chronological order ─ *)

let test_read_recent () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_recent" in
  let store = Dated_jsonl.open_store location in
  for i = 1 to 5 do
    Dated_jsonl.append store (make_json i)
  done;
  let result = Dated_jsonl.read_recent store 3 in
  check int "returns 3" 3 (List.length result);
  (* Should be chronological: 3, 4, 5 *)
  let values = List.map (fun j ->
    Yojson.Safe.Util.(j |> member "i" |> to_int)
  ) result in
  check (list int) "newest 3 chronological" [3; 4; 5] values

let test_read_recent_zero () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_zero" in
  let store = Dated_jsonl.open_store location in
  Dated_jsonl.append store (make_json 1);
  let result = Dated_jsonl.read_recent store 0 in
  check int "returns 0" 0 (List.length result)

let test_read_recent_more_than_exists () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_overflow" in
  let store = Dated_jsonl.open_store location in
  Dated_jsonl.append store (make_json 1);
  Dated_jsonl.append store (make_json 2);
  let result = Dated_jsonl.read_recent store 100 in
  check int "returns all 2" 2 (List.length result)

let write_dated_file dir month day lines =
  let month_dir = Filename.concat dir month in
  Fs_compat.mkdir_p month_dir;
  Fs_compat.append_lines
    (Filename.concat month_dir (day ^ ".jsonl"))
    (String.concat "\n" lines ^ "\n")

let require_recent_result label = function
  | Ok entries -> entries
  | Error error ->
    failf "%s: %s" label (Dated_jsonl.read_error_to_string error)
;;

let test_read_recent_skips_malformed_lines () =
  let location = temp_store "dated_jsonl_recent_malformed" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01"
    [ {|{"i":1}|}; "not-json"; {|{"i":2}|} ];
  let store = Dated_jsonl.open_store location in
  let values = Dated_jsonl.read_recent store 10 |> List.map json_i in
  check (list int) "read_recent skips malformed rows" [ 1; 2 ] values

(* ── filter_map_recent ───────────────────────────────────
   [read_recent] is now [filter_map_recent] with an identity projection, so
   comparing the two proves nothing. Every expectation below is absolute. *)

let test_filter_map_recent_is_chronological_across_day_files () =
  let location = temp_store "dated_jsonl_filter_map_order" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "31" [ {|{"i":1}|}; {|{"i":2}|} ];
  write_dated_file dir "2026-02" "01" [ {|{"i":3}|}; {|{"i":4}|} ];
  write_dated_file dir "2026-02" "02" [ {|{"i":5}|}; {|{"i":6}|} ];
  let store = Dated_jsonl.open_store location in
  let values = Dated_jsonl.filter_map_recent store 6 ~f:(fun j -> Some (json_i j)) in
  check (list int) "oldest first across months" [ 1; 2; 3; 4; 5; 6 ] values

let test_filter_map_recent_limit_counts_rows_read_not_rows_kept () =
  let location = temp_store "dated_jsonl_filter_map_limit" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01"
    [ {|{"i":1}|}; {|{"i":2}|}; {|{"i":3}|}; {|{"i":4}|}; {|{"i":5}|}; {|{"i":6}|} ];
  let store = Dated_jsonl.open_store location in
  (* The newest 4 rows are 3..6; the evens among *those* are 4 and 6. A reader
     that kept scanning until it had 4 selected rows would return [2;4;6]. *)
  let values =
    Dated_jsonl.filter_map_recent store 4 ~f:(fun j ->
      let i = json_i j in
      if i mod 2 = 0 then Some i else None)
  in
  check (list int) "n bounds rows read" [ 4; 6 ] values

let test_filter_map_recent_offset_skips_newest_rows () =
  let location = temp_store "dated_jsonl_filter_map_offset" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01"
    [ {|{"i":1}|}; {|{"i":2}|}; {|{"i":3}|}; {|{"i":4}|}; {|{"i":5}|} ];
  let store = Dated_jsonl.open_store location in
  let values =
    Dated_jsonl.filter_map_recent ~offset:2 store 2 ~f:(fun j -> Some (json_i j))
  in
  check (list int) "offset drops the two newest" [ 2; 3 ] values

let test_filter_map_recent_skips_malformed_rows () =
  let location = temp_store "dated_jsonl_filter_map_malformed" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01"
    [ {|{"i":1}|}; "not-json"; {|{"i":2}|} ];
  let store = Dated_jsonl.open_store location in
  let values = Dated_jsonl.filter_map_recent store 10 ~f:(fun j -> Some (json_i j)) in
  check (list int) "malformed row skipped" [ 1; 2 ] values

let test_filter_map_recent_calls_the_projection_newest_first () =
  (* The result is chronological, but the scan runs newest-first and prepends.
     A projection whose side effects depend on call order is therefore *not*
     interchangeable with [read_recent |> List.filter_map f]. Pinned because
     the remaining migration targets (rate-limited decode-error logging, drop
     reporting) are exactly that kind of projection. *)
  let location = temp_store "dated_jsonl_filter_map_visit_order" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|}; {|{"i":2}|} ];
  write_dated_file dir "2026-01" "02" [ {|{"i":3}|} ];
  let store = Dated_jsonl.open_store location in
  let visited = ref [] in
  let values =
    Dated_jsonl.filter_map_recent store 3 ~f:(fun j ->
      let i = json_i j in
      visited := i :: !visited;
      Some i)
  in
  check (list int) "result is chronological" [ 1; 2; 3 ] values;
  check (list int) "projection saw rows newest first" [ 3; 2; 1 ]
    (List.rev !visited)

let test_filter_map_recent_does_not_swallow_callback_failure () =
  (* The reader swallows [Yojson.Json_error] to skip malformed rows. A decoder
     that raises the same exception must still reach the caller, or a broken
     decoder reads as an empty store. Guards the [try] scope in the reader. *)
  let location = temp_store "dated_jsonl_filter_map_callback_raise" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|} ];
  let store = Dated_jsonl.open_store location in
  check_raises "decoder failure reaches the caller"
    (Yojson.Json_error "decoder rejected the row")
    (fun () ->
      ignore
        (Dated_jsonl.filter_map_recent store 10 ~f:(fun _ ->
           raise (Yojson.Json_error "decoder rejected the row"))))

(* ── recent views ─────────────────────────────────────── *)

let view_of_i n = Dated_jsonl.recent_view n ~f:(fun j -> Some (json_i j))

let day_path dir month day = Filename.concat (Filename.concat dir month) (day ^ ".jsonl")

let test_count_and_recent_view_follow_external_changes () =
  let location = temp_store "dated_jsonl_joint_summary" in
  let dir = Dated_jsonl.Store.dir location in
  let store = Dated_jsonl.open_store location in
  let projected = ref 0 in
  let view = Dated_jsonl.recent_view 2 ~f:(fun j -> incr projected; Some (json_i j)) in
  let check_read label expected_count expected_values =
    let count, values = Dated_jsonl.count_and_read_recent_view view store in
    check int (label ^ " count") expected_count count;
    check (list int) (label ^ " recent") expected_values values
  in
  check_read "empty" 0 [];
  write_dated_file dir "2026-01" "31" [ {|{"i":1}|}; {|{"i":2}|} ];
  write_dated_file dir "2026-02" "01" [ {|{"i":3}|} ];
  check_read "all history counted, recent window bounded" 3 [ 2; 3 ];
  let already_projected = !projected in
  check_read "warm view" 3 [ 2; 3 ];
  check int "warm count preserves cached recent projection" already_projected !projected;
  (* An external writer may still append to an old day; no directory-mtime
     or current-day-only shortcut may hide that change. *)
  write_dated_file dir "2026-01" "31" [ {|{"i":4}|} ];
  check_read "append to older file" 4 [ 4; 3 ];
  Sys.remove (day_path dir "2026-01" "31");
  check_read "retention removes old rows" 1 [ 3 ];
  write_dated_file dir "2026-03" "01" [ {|{"i":5}|} ];
  check_read "new month" 2 [ 3; 5 ];
  let newest = day_path dir "2026-03" "01" in
  Fs_compat.save_file (newest ^ ".replacement") "{\"i\":6}\n";
  Unix.rename (newest ^ ".replacement") newest;
  check_read "same-size replacement refreshes recent values" 2 [ 3; 6 ]
;;

let test_count_and_recent_view_preserve_listing_failure_fallback () =
  let location = temp_store "dated_jsonl_joint_listing_failure" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|}; "not-json"; {|{"i":2}|} ];
  (* This is an invalid layout name for the strict shared listing. The
     existing permissive readers still define the fallback result. *)
  Fs_compat.mkdir_p (Filename.concat dir "2026-99");
  let store = Dated_jsonl.open_store location in
  let expected_count = Dated_jsonl.count_entries store in
  let expected_values = Dated_jsonl.filter_map_recent store 2 ~f:(fun j -> Some (json_i j)) in
  let projected = ref 0 in
  let view = Dated_jsonl.recent_view 2 ~f:(fun j -> incr projected; Some (json_i j)) in
  let read () = Dated_jsonl.count_and_read_recent_view view store in
  check (pair int (list int)) "fallback matches both existing readers"
    (expected_count, expected_values) (read ());
  let first_projection = !projected in
  ignore (read ());
  check bool "a failed listing keeps no recent answer" true (!projected > first_projection)
;;

let test_count_and_recent_view_keep_hidden_jsonl_counts_across_fallback () =
  let location = temp_store "dated_jsonl_joint_hidden_count" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|} ];
  Fs_compat.save_file (day_path dir "2026-01" ".saved") "{\"i\":99}\n";
  let store = Dated_jsonl.open_store location in
  let view = view_of_i 2 in
  let read () = Dated_jsonl.count_and_read_recent_view view store in
  let expected_count = Dated_jsonl.count_entries store in
  check int "existing count includes the hidden JSONL" 2 expected_count;
  check (pair int (list int)) "successful listing keeps count and recent selections"
    (expected_count, [ 1 ]) (read ());
  let invalid_month = Filename.concat dir "2026-99" in
  Fs_compat.mkdir_p invalid_month;
  let count, recent = read () in
  check int "listing fallback keeps the unchanged hidden file in the count" expected_count count;
  check (list int) "fallback preserves the existing permissive recent reader"
    (Dated_jsonl.filter_map_recent store 2 ~f:(fun json -> Some (json_i json))) recent;
  Unix.rmdir invalid_month;
  check (pair int (list int)) "successful listing again keeps the same count"
    (expected_count, [ 1 ]) (read ())
;;

let test_recent_view_reads_like_filter_map_recent () =
  let location = temp_store "dated_jsonl_view_reads" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "31" [ {|{"i":1}|}; {|{"i":2}|} ];
  write_dated_file dir "2026-02" "01" [ {|{"i":3}|}; "not-json"; {|{"i":4}|} ];
  let store = Dated_jsonl.open_store location in
  check (list int) "newest three parsed rows across months" [ 2; 3; 4 ]
    (Dated_jsonl.read_recent_view (view_of_i 3) store)

let test_recent_view_keeps_the_answer_while_files_hold () =
  (* The projection runs once for every row read, so a kept answer shows as a
     second call that projects nothing. *)
  let location = temp_store "dated_jsonl_view_kept" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|}; {|{"i":2}|} ];
  let store = Dated_jsonl.open_store location in
  let projected = ref 0 in
  let view =
    Dated_jsonl.recent_view 2 ~f:(fun j ->
      incr projected;
      Some (json_i j))
  in
  check (list int) "first read" [ 1; 2 ] (Dated_jsonl.read_recent_view view store);
  let after_first_read = !projected in
  check (list int) "kept answer" [ 1; 2 ] (Dated_jsonl.read_recent_view view store);
  check int "no row read again" after_first_read !projected

let test_recent_view_reads_an_appended_row () =
  let location = temp_store "dated_jsonl_view_append" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|}; {|{"i":2}|} ];
  let store = Dated_jsonl.open_store location in
  let view = view_of_i 2 in
  check (list int) "first read" [ 1; 2 ] (Dated_jsonl.read_recent_view view store);
  write_dated_file dir "2026-01" "01" [ {|{"i":3}|} ];
  check (list int) "appended row" [ 2; 3 ] (Dated_jsonl.read_recent_view view store)

let test_recent_view_reads_a_new_day_file () =
  let location = temp_store "dated_jsonl_view_new_day" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "31" [ {|{"i":1}|}; {|{"i":2}|} ];
  let store = Dated_jsonl.open_store location in
  let view = view_of_i 2 in
  check (list int) "first read" [ 1; 2 ] (Dated_jsonl.read_recent_view view store);
  write_dated_file dir "2026-02" "01" [ {|{"i":3}|} ];
  check (list int) "new month's file" [ 2; 3 ] (Dated_jsonl.read_recent_view view store)

let test_recent_view_drops_a_removed_day_file () =
  let location = temp_store "dated_jsonl_view_removed" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|} ];
  write_dated_file dir "2026-01" "02" [ {|{"i":2}|} ];
  let store = Dated_jsonl.open_store location in
  let view = view_of_i 2 in
  check (list int) "first read" [ 1; 2 ] (Dated_jsonl.read_recent_view view store);
  Sys.remove (day_path dir "2026-01" "01");
  check (list int) "removed file's row is gone" [ 2 ]
    (Dated_jsonl.read_recent_view view store)

let test_recent_view_reads_the_first_file_of_an_empty_store () =
  (* An empty store's read opens no file, so only the day-file list can tell
     the next call that a file arrived. *)
  let location = temp_store "dated_jsonl_view_empty" in
  let dir = Dated_jsonl.Store.dir location in
  let store = Dated_jsonl.open_store location in
  let view = view_of_i 2 in
  check (list int) "empty store" [] (Dated_jsonl.read_recent_view view store);
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|} ];
  check (list int) "first file" [ 1 ] (Dated_jsonl.read_recent_view view store)

let test_recent_view_keeps_nothing_when_a_listed_month_is_gone_by_its_read () =
  (* The older month leaves after the newest row is read and comes back after
     the call, the way a month that a failed listing reads as empty would.
     The projection moves it, once, to put the change at that moment. That
     call's answer must not be kept, so the next call reads both months. *)
  let location = temp_store "dated_jsonl_view_month_gone" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "31" [ {|{"i":1}|} ];
  write_dated_file dir "2026-02" "01" [ {|{"i":2}|} ];
  let store = Dated_jsonl.open_store location in
  let older = Filename.concat dir "2026-01" in
  let aside = Filename.concat dir ".older-month-aside" in
  let moved = ref false in
  let view =
    Dated_jsonl.recent_view 2 ~f:(fun j ->
      if not !moved then begin
        moved := true;
        Sys.rename older aside
      end;
      Some (json_i j))
  in
  check (list int) "the older month was gone by its read" [ 2 ]
    (Dated_jsonl.read_recent_view view store);
  Sys.rename aside older;
  check (list int) "the next read sees both months" [ 1; 2 ]
    (Dated_jsonl.read_recent_view view store)

let test_recent_view_reads_a_file_replaced_with_the_same_size () =
  (* A day file replaced whole by a rename is another file at the same size;
     the size alone would keep the old answer. *)
  let location = temp_store "dated_jsonl_view_replaced" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|} ];
  let store = Dated_jsonl.open_store location in
  let view = view_of_i 1 in
  check (list int) "first read" [ 1 ] (Dated_jsonl.read_recent_view view store);
  let path = day_path dir "2026-01" "01" in
  let replacement = Filename.concat dir ".replacement" in
  Out_channel.with_open_bin replacement (fun oc -> output_string oc "{\"i\":7}\n");
  check int "same size" (Unix.stat path).Unix.st_size (Unix.stat replacement).Unix.st_size;
  Sys.rename replacement path;
  check (list int) "the replacement's row" [ 7 ] (Dated_jsonl.read_recent_view view store)

let test_recent_view_keeps_one_answer_per_store () =
  let location_a = temp_store "dated_jsonl_view_store_a" in
  let location_b = temp_store "dated_jsonl_view_store_b" in
  let dir_a = Dated_jsonl.Store.dir location_a in
  write_dated_file dir_a "2026-01" "01" [ {|{"i":1}|} ];
  write_dated_file (Dated_jsonl.Store.dir location_b) "2026-01" "01" [ {|{"i":2}|} ];
  let store_a = Dated_jsonl.open_store location_a in
  let store_b = Dated_jsonl.open_store location_b in
  let view = view_of_i 1 in
  check (list int) "store a" [ 1 ] (Dated_jsonl.read_recent_view view store_a);
  check (list int) "store b" [ 2 ] (Dated_jsonl.read_recent_view view store_b);
  write_dated_file dir_a "2026-01" "01" [ {|{"i":3}|} ];
  check (list int) "store a after its append" [ 3 ] (Dated_jsonl.read_recent_view view store_a);
  check (list int) "store b as it was" [ 2 ] (Dated_jsonl.read_recent_view view store_b)

let test_collect_matching_counts_selected_rows () =
  let location = temp_store "dated_jsonl_collect_matching" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file
    dir
    "2026-01"
    "01"
    [ {|{"i":1}|}; {|{"i":2}|}; {|{"i":3}|}; {|{"i":4}|}; {|{"i":5}|} ];
  let store = Dated_jsonl.open_store location in
  let values =
    Dated_jsonl.collect_matching store 2 ~f:(fun json ->
      let value = json_i json in
      if value mod 2 = 0 then Some value else None)
  in
  check (list int) "newest two matches stay chronological" [ 2; 4 ] values
;;

let test_collect_matching_range_skips_out_of_range_files () =
  let location = temp_store "dated_jsonl_collect_matching_range" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "31" [ {|{"i":1}|} ];
  write_dated_file dir "2026-02" "01" [ {|{"i":2}|} ];
  write_dated_file dir "2026-02" "02" [ {|{"i":3}|} ];
  let store = Dated_jsonl.open_store location in
  let visited = ref [] in
  let values =
    Dated_jsonl.collect_matching_range
      store
      ~since:"2026-02-01"
      ~until:"2026-02-01"
      10
      ~f:(fun json ->
        let value = json_i json in
        visited := value :: !visited;
        Some value)
  in
  check (list int) "only the requested day contributes" [ 2 ] values;
  check (list int) "out-of-range files were never parsed" [ 2 ] !visited
;;

let test_collect_matching_stops_without_loading_the_day () =
  let location = temp_store "dated_jsonl_collect_matching_bounded" in
  let dir = Dated_jsonl.Store.dir location in
  let month_dir = Filename.concat dir "2026-01" in
  Fs_compat.mkdir_p month_dir;
  let path = Filename.concat month_dir "01.jsonl" in
  let descriptor =
    Unix.openfile path [ Unix.O_CREAT; Unix.O_TRUNC; Unix.O_WRONLY ] 0o600
  in
  Fun.protect
    ~finally:(fun () -> Unix.close descriptor)
    (fun () ->
      let sparse_prefix_bytes = 64 * 1024 * 1024 in
      Unix.ftruncate descriptor sparse_prefix_bytes;
      ignore (Unix.lseek descriptor sparse_prefix_bytes Unix.SEEK_SET);
      let suffix = "\n{\"i\":2}\n" in
      ignore (Unix.write_substring descriptor suffix 0 (String.length suffix)));
  let store = Dated_jsonl.open_store location in
  let allocated_before = Gc.allocated_bytes () in
  let values =
    Dated_jsonl.collect_matching store 1 ~f:(fun json -> Some (json_i json))
  in
  let allocated = Gc.allocated_bytes () -. allocated_before in
  check (list int) "the newest match is returned" [ 2 ] values;
  check bool "reverse scan allocation stays below one whole-day load" true
    (allocated < Float.of_int (4 * 1024 * 1024))
;;

let test_collect_matching_skips_a_retained_file_pruned_mid_scan () =
  let location = temp_store "dated_jsonl_collect_matching_pruned" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|} ];
  write_dated_file dir "2026-01" "02" [ {|{"i":2}|} ];
  let older = Filename.concat (Filename.concat dir "2026-01") "01.jsonl" in
  let store = Dated_jsonl.open_store location in
  let values =
    Dated_jsonl.collect_matching store 2 ~f:(fun json ->
      let value = json_i json in
      if value = 2 then Unix.unlink older;
      Some value)
  in
  check (list int) "the vanished older day is skipped" [ 2 ] values
;;

let test_read_recent_result_counts_malformed_physical_row () =
  let location = temp_store "dated_jsonl_recent_result_malformed" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file
    dir
    "2026-01"
    "01"
    [ {|{"i":1}|}; {|{"i":2}|}; "not-json"; {|{"i":3}|} ];
  let path = Filename.concat (Filename.concat dir "2026-01") "01.jsonl" in
  let store = Dated_jsonl.open_store location in
  match
    Dated_jsonl.read_recent_result store 2
    |> require_recent_result "strict malformed recent read"
  with
  | [ Dated_jsonl.Malformed_json { path = malformed_path; line_number = None; _ }
    ; Dated_jsonl.Parsed json
    ] ->
    check string "malformed row path" path malformed_path;
    check int "newest parsed row" 3 (json_i json)
  | entries ->
    failf "expected malformed + parsed physical tail, got %d entries" (List.length entries)
;;

let test_read_recent_lines_result_preserves_physical_source () =
  let location = temp_store "dated_jsonl_recent_raw_source" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "31" [ {|{"i":1}|} ];
  write_dated_file dir "2026-02" "01"
    [ {|  {"i":2}  |}; " \t "; "not-json"; {|{"i":3}|} ];
  let path = Filename.concat (Filename.concat dir "2026-02") "01.jsonl" in
  let store = Dated_jsonl.open_store location in
  let rows = Dated_jsonl.read_recent_lines_result ~offset:1 store 2
    |> require_recent_result "strict raw physical read" in
  check (list (pair string string)) "raw rows preserve source, whitespace and malformed rows"
    [path, {|  {"i":2}  |}; path, "not-json"] rows
;;

let test_read_recent_result_offset_counts_malformed_physical_row () =
  let location = temp_store "dated_jsonl_recent_result_offset" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file
    dir
    "2026-01"
    "01"
    [ {|{"i":1}|}; {|{"i":2}|}; "not-json"; {|{"i":3}|} ];
  let store = Dated_jsonl.open_store location in
  match
    Dated_jsonl.read_recent_result ~offset:1 store 2
    |> require_recent_result "strict offset recent read"
  with
  | [ Dated_jsonl.Parsed json; Dated_jsonl.Malformed_json _ ] ->
    check int "oldest selected parsed row" 2 (json_i json)
  | entries ->
    failf "expected parsed + malformed offset window, got %d entries" (List.length entries)
;;

let test_read_recent_result_rejects_negative_offset () =
  let store = Dated_jsonl.open_store (temp_store "dated_jsonl_negative_offset") in
  match Dated_jsonl.read_recent_result ~offset:(-1) store 1 with
  | Error (Dated_jsonl.Invalid_offset { offset = -1 }) -> ()
  | Error error ->
    failf "unexpected negative-offset error: %s" (Dated_jsonl.read_error_to_string error)
  | Ok _ -> fail "negative strict recent-read offset was accepted"
;;

let test_read_recent_result_missing_store_is_empty () =
  let location = store_under (Filename.concat (tmpdir "dated_jsonl_missing_store") "absent") in
  let store = Dated_jsonl.open_store location in
  let entries =
    Dated_jsonl.read_recent_result store 4
    |> require_recent_result "missing strict store"
  in
  check int "missing store is empty" 0 (List.length entries)
;;

(* The store's directory removed with plain [unlink] and [rmdir], and no
   [prepare_for_directory_removal] before it: the next append makes the month
   directory again (#53279). *)
let test_append_after_the_directory_was_removed () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_removed_dir" in
  let store = Dated_jsonl.open_store location in
  Dated_jsonl.append store (make_json 1);
  let rec remove_with_plain_calls path =
    match (Unix.lstat path).Unix.st_kind with
    | Unix.S_DIR ->
      Array.iter
        (fun name -> remove_with_plain_calls (Filename.concat path name))
        (Sys.readdir path);
      Unix.rmdir path
    | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
      Unix.unlink path
  in
  remove_with_plain_calls (Dated_jsonl.Store.dir location);
  Dated_jsonl.directories_removed ();
  Dated_jsonl.append store (make_json 2);
  check (list int) "the row written after the removal" [ 2 ]
    (List.map json_i (Dated_jsonl.read_recent store 5))
;;

let test_read_recent_result_rejects_base_file () =
  let dir = tmpdir "dated_jsonl_base_file" in
  let location = store_under dir in
  let base_dir = Dated_jsonl.Store.dir location in
  Fs_compat.save_file base_dir "not-a-directory";
  let store = Dated_jsonl.open_store location in
  match Dated_jsonl.read_recent_result store 1 with
  | Error (Dated_jsonl.Not_a_directory { path }) ->
    check string "base file path" base_dir path
  | Error error ->
    failf "unexpected base-file error: %s" (Dated_jsonl.read_error_to_string error)
  | Ok _ -> fail "base file was treated as an empty strict store"
;;

let test_read_recent_result_rejects_month_file () =
  let location = temp_store "dated_jsonl_month_file" in
  let base_dir = Dated_jsonl.Store.dir location in
  let month_path = Filename.concat base_dir "2026-01" in
  Fs_compat.save_file month_path "not-a-directory";
  let store = Dated_jsonl.open_store location in
  match Dated_jsonl.read_recent_result store 1 with
  | Error (Dated_jsonl.Not_a_directory { path }) ->
    check string "month file path" month_path path
  | Error error ->
    failf "unexpected month-file error: %s" (Dated_jsonl.read_error_to_string error)
  | Ok _ -> fail "month file was treated as an empty strict store"
;;

let test_read_recent_result_rejects_month_symlink () =
  let dir = tmpdir "dated_jsonl_month_symlink" in
  let location = store_under dir in
  let base_dir = Dated_jsonl.Store.dir location in
  let external_dir = Filename.concat dir "external" in
  Fs_compat.mkdir_p base_dir;
  write_dated_file external_dir "2026-01" "01" [ {|{"outside":true}|} ];
  let month_path = Filename.concat base_dir "2026-01" in
  Unix.symlink (Filename.concat external_dir "2026-01") month_path;
  let store = Dated_jsonl.open_store location in
  match Dated_jsonl.read_recent_result store 1 with
  | Error
      (Dated_jsonl.Non_regular_file
        { path = error_path; kind = Dated_jsonl.Symbolic_link }) ->
    check string "month symlink path" month_path error_path
  | Error error ->
    failf
      "unexpected month-symlink error: %s"
      (Dated_jsonl.read_error_to_string error)
  | Ok _ -> fail "month symlink escaped the strict store boundary"
;;

let test_read_recent_result_rejects_day_symlink () =
  let location = temp_store "dated_jsonl_day_symlink" in
  let base_dir = Dated_jsonl.Store.dir location in
  let month_path = Filename.concat base_dir "2026-01" in
  Fs_compat.mkdir_p month_path;
  let path = Filename.concat month_path "01.jsonl" in
  Unix.symlink (Filename.concat base_dir "missing-target") path;
  let store = Dated_jsonl.open_store location in
  match Dated_jsonl.read_recent_result store 1 with
  | Error
      (Dated_jsonl.Non_regular_file
        { path = error_path; kind = Dated_jsonl.Symbolic_link }) ->
    check string "day symlink path" path error_path
  | Error error ->
    failf "unexpected day-symlink error: %s" (Dated_jsonl.read_error_to_string error)
  | Ok _ -> fail "day symlink was accepted as a strict store file"
;;

let test_read_recent_result_rejects_base_symlink () =
  let dir = tmpdir "dated_jsonl_dangling_base" in
  let location = store_under dir in
  let base_dir = Dated_jsonl.Store.dir location in
  Unix.symlink (Filename.concat dir "missing-target") base_dir;
  let store = Dated_jsonl.open_store location in
  match Dated_jsonl.read_recent_result store 1 with
  | Error
      (Dated_jsonl.Non_regular_file
        { path = error_path; kind = Dated_jsonl.Symbolic_link }) ->
    check string "base symlink path" base_dir error_path
  | Error error ->
    failf
      "unexpected base-symlink error: %s"
      (Dated_jsonl.read_error_to_string error)
  | Ok _ -> fail "base symlink was treated as an empty store"
;;

(* The environment writes dotfiles into any directory it touches — macOS puts
   .DS_Store beside the month directories. Failing the read on one of those
   would hide every row in the store, so they are skipped. A real layout
   violation still fails: that means a writer is wrong (see the test below). *)
let test_read_recent_result_skips_dot_entries () =
  let location = temp_store "dated_jsonl_dot_entries" in
  let base_dir = Dated_jsonl.Store.dir location in
  write_dated_file base_dir "2026-02" "01" [ {|{"i":1}|} ];
  Fs_compat.save_file (Filename.concat base_dir ".DS_Store") "not dated";
  Fs_compat.save_file
    (Filename.concat (Filename.concat base_dir "2026-02") ".DS_Store")
    "not dated";
  let store = Dated_jsonl.open_store location in
  match Dated_jsonl.read_recent_result store 10 with
  | Ok rows -> check int "the row is still readable" 1 (List.length rows)
  | Error error ->
    failf
      "a stray dotfile hid the whole store: %s"
      (Dated_jsonl.read_error_to_string error)
;;

(* {1 Side files}

   The owner of the tool call ledger keeps a SQLite read index in the
   ledger's own directory, beside the month directories. The ledger says so,
   and its strict reads pass over those names. The names are the ones an
   installed ledger holds. *)
let read_index_names =
  [ "read-index.sqlite3"
  ; "read-index.sqlite3-wal"
  ; "read-index.sqlite3-shm"
  ; "read-index.sqlite3-journal"
  ]
;;

let temp_tool_call_ledger prefix =
  let location =
    Dated_jsonl.Store.(at (root_of_masc_dir (tmpdir prefix)) Root.Tool_calls)
  in
  Fs_compat.mkdir_p (Dated_jsonl.Store.dir location);
  location
;;

let test_strict_reads_pass_over_the_ledgers_read_index () =
  let location = temp_tool_call_ledger "dated_jsonl_side_files" in
  let base_dir = Dated_jsonl.Store.dir location in
  write_dated_file base_dir "2026-02" "01" [ {|{"i":1}|} ];
  List.iter
    (fun name -> Fs_compat.save_file (Filename.concat base_dir name) "not dated")
    read_index_names;
  let store = Dated_jsonl.open_store location in
  let month = Filename.concat base_dir "2026-02" in
  check
    (list string)
    "the month listing holds the month and nothing else"
    [ month ]
    (require_recent_result
       "month listing"
       (Dated_jsonl.month_dir_paths_newest_first_result store));
  check
    int
    "the recent read returns the row"
    1
    (List.length
       (require_recent_result "recent read" (Dated_jsonl.read_recent_result store 10)));
  check
    (list (pair string string))
    "the raw recent read returns the row"
    [ Filename.concat month "01.jsonl", {|{"i":1}|} ]
    (require_recent_result
       "raw recent read"
       (Dated_jsonl.read_recent_lines_result store 10));
  check
    (option int)
    "the latest read returns the row"
    (Some 1)
    (require_recent_result
       "latest read"
       (Dated_jsonl.find_latest_entry_result store (function
          | Dated_jsonl.Parsed json -> Some (json_i json)
          | Dated_jsonl.Malformed_json _ -> None)))
;;

(* The telemetry summary counts a store's rows and reads its newest ones
   through one view, and keeps the answer while the day files hold. A listing
   that failed sent it to the readers that keep nothing, so the ledger's rows
   were read and projected again on every summary. *)
let test_the_ledgers_summary_keeps_its_answer_beside_the_read_index () =
  let location = temp_tool_call_ledger "dated_jsonl_side_files_summary" in
  let base_dir = Dated_jsonl.Store.dir location in
  write_dated_file base_dir "2026-02" "01" [ {|{"i":1}|}; {|{"i":2}|}; {|{"i":3}|} ];
  List.iter
    (fun name -> Fs_compat.save_file (Filename.concat base_dir name) "not dated")
    read_index_names;
  let store = Dated_jsonl.open_store location in
  let projected = ref 0 in
  let view = Dated_jsonl.recent_view 2 ~f:(fun j -> incr projected; Some (json_i j)) in
  let read () = Dated_jsonl.count_and_read_recent_view view store in
  check
    (pair int (list int))
    "the summary is the one the readers that keep nothing give"
    ( Dated_jsonl.count_entries store
    , Dated_jsonl.filter_map_recent store 2 ~f:(fun j -> Some (json_i j)) )
    (read ());
  check (pair int (list int)) "the rows are counted and the newest two read" (3, [ 2; 3 ]) (read ());
  let first_projection = !projected in
  ignore (read () : int * int list);
  check int "the second summary projects no row again" first_projection !projected;
  write_dated_file base_dir "2026-02" "01" [ {|{"i":4}|} ];
  check (pair int (list int)) "an appended row is seen" (4, [ 3; 4 ]) (read ())
;;

(* A store answers for its own side files. The ledger's read index is not a
   side file of any other store, so there it is still a wrong entry. *)
let test_a_side_file_name_fails_the_read_of_another_store () =
  let root = Dated_jsonl.Store.root_of_masc_dir (tmpdir "dated_jsonl_side_file_elsewhere") in
  let name = List.hd read_index_names in
  List.iter
    (fun (label, location) ->
      let base_dir = Dated_jsonl.Store.dir location in
      write_dated_file base_dir "2026-02" "01" [ {|{"i":1}|} ];
      Fs_compat.save_file (Filename.concat base_dir name) "not dated";
      match Dated_jsonl.read_recent_result (Dated_jsonl.open_store location) 1 with
      | Error
          (Dated_jsonl.Invalid_layout_entry
            { parent; entry; expected = Dated_jsonl.Month_directory }) ->
        check string (label ^ ": the store's directory") base_dir parent;
        check string (label ^ ": the entry") name entry
      | Error error ->
        failf "%s: unexpected error: %s" label (Dated_jsonl.read_error_to_string error)
      | Ok _ -> failf "%s: the read passed over an entry the store did not declare" label)
    [ "audit", Dated_jsonl.Store.(at root Root.Audit)
    ; "keeper metrics", Dated_jsonl.Store.(keeper root ~keeper:"side-file" Keeper.Metrics)
    ]
;;

(* Only the declared names are passed over, and only in the store's own
   directory. *)
let test_the_ledger_still_fails_on_what_it_did_not_declare () =
  let stray = "notes.txt" in
  let location = temp_tool_call_ledger "dated_jsonl_side_file_stray" in
  let base_dir = Dated_jsonl.Store.dir location in
  write_dated_file base_dir "2026-02" "01" [ {|{"i":1}|} ];
  Fs_compat.save_file (Filename.concat base_dir stray) "not dated";
  (match Dated_jsonl.read_recent_result (Dated_jsonl.open_store location) 1 with
   | Error
       (Dated_jsonl.Invalid_layout_entry
         { parent; entry; expected = Dated_jsonl.Month_directory }) ->
     check string "the ledger's directory" base_dir parent;
     check string "the stray entry" stray entry
   | Error error ->
     failf "unexpected error: %s" (Dated_jsonl.read_error_to_string error)
   | Ok _ -> fail "the ledger passed over an entry it did not declare");
  let name = List.hd read_index_names in
  let in_month = temp_tool_call_ledger "dated_jsonl_side_file_in_month" in
  let month = Filename.concat (Dated_jsonl.Store.dir in_month) "2026-02" in
  write_dated_file (Dated_jsonl.Store.dir in_month) "2026-02" "01" [ {|{"i":1}|} ];
  Fs_compat.save_file (Filename.concat month name) "not dated";
  match Dated_jsonl.read_recent_result (Dated_jsonl.open_store in_month) 1 with
  | Error
      (Dated_jsonl.Invalid_layout_entry
        { parent; entry; expected = Dated_jsonl.Day_file }) ->
    check string "the month directory" month parent;
    check string "the read index inside a month" name entry
  | Error error ->
    failf "unexpected error: %s" (Dated_jsonl.read_error_to_string error)
  | Ok _ -> fail "a read index inside a month directory was passed over"
;;

let test_read_recent_result_rejects_invalid_layout () =
  let location = temp_store "dated_jsonl_invalid_layout" in
  let base_dir = Dated_jsonl.Store.dir location in
  let invalid_month = "2026-aa" in
  Fs_compat.mkdir_p (Filename.concat base_dir invalid_month);
  let store = Dated_jsonl.open_store location in
  (match Dated_jsonl.read_recent_result store 1 with
   | Error
       (Dated_jsonl.Invalid_layout_entry
         { parent; entry; expected = Dated_jsonl.Month_directory }) ->
     check string "invalid layout parent" base_dir parent;
     check string "invalid month entry" invalid_month entry
   | Error error ->
     failf "unexpected layout error: %s" (Dated_jsonl.read_error_to_string error)
  | Ok _ -> fail "invalid month layout was silently ignored");
  let day_location = temp_store "dated_jsonl_invalid_day_layout" in
  let day_base_dir = Dated_jsonl.Store.dir day_location in
  let month_path = Filename.concat day_base_dir "2026-02" in
  Fs_compat.mkdir_p month_path;
  let invalid_day = "29.jsonl" in
  Fs_compat.append_lines (Filename.concat month_path invalid_day) "{}\n";
  let day_store = Dated_jsonl.open_store day_location in
  match Dated_jsonl.read_recent_result day_store 1 with
  | Error
      (Dated_jsonl.Invalid_layout_entry
        { parent; entry; expected = Dated_jsonl.Day_file }) ->
    check string "invalid day parent" month_path parent;
    check string "invalid day entry" invalid_day entry
  | Error error ->
    failf "unexpected day layout error: %s" (Dated_jsonl.read_error_to_string error)
  | Ok _ -> fail "invalid day layout was silently ignored"
;;

let test_read_recent_result_accepts_leap_day () =
  let location = temp_store "dated_jsonl_leap_day" in
  let base_dir = Dated_jsonl.Store.dir location in
  write_dated_file base_dir "2024-02" "29" [ {|{"i":29}|} ];
  let store = Dated_jsonl.open_store location in
  match
    Dated_jsonl.read_recent_result store 1
    |> require_recent_result "leap-day strict read"
  with
  | [ Dated_jsonl.Parsed row ] -> check int "leap day row" 29 (json_i row)
  | entries -> failf "unexpected leap-day entries: %d" (List.length entries)
;;

let test_read_recent_result_rejects_fifo_without_blocking () =
  let location = temp_store "dated_jsonl_fifo" in
  let base_dir = Dated_jsonl.Store.dir location in
  let month_path = Filename.concat base_dir "2026-01" in
  Fs_compat.mkdir_p month_path;
  let path = Filename.concat month_path "01.jsonl" in
  Unix.mkfifo path 0o600;
  let store = Dated_jsonl.open_store location in
  match Dated_jsonl.read_recent_result store 1 with
  | Error
      (Dated_jsonl.Non_regular_file
        { path = error_path; kind = Dated_jsonl.Fifo }) ->
    check string "FIFO path" path error_path
  | Error error ->
    failf "unexpected FIFO error: %s" (Dated_jsonl.read_error_to_string error)
  | Ok _ -> fail "FIFO day entry was accepted as a regular JSONL file"
;;

let test_read_recent_result_spans_months_and_physical_offset () =
  let location = temp_store "dated_jsonl_recent_result_cross_month" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "31" [ {|{"i":1}|}; {|{"i":2}|} ];
  write_dated_file dir "2026-02" "01" [ "not-json"; {|{"i":3}|} ];
  write_dated_file dir "2026-02" "02" [ {|{"i":4}|}; {|{"i":5}|} ];
  let store = Dated_jsonl.open_store location in
  match
    Dated_jsonl.read_recent_result ~offset:1 store 4
    |> require_recent_result "cross-month strict recent read"
  with
  | [ Dated_jsonl.Parsed oldest
    ; Dated_jsonl.Malformed_json _
    ; Dated_jsonl.Parsed middle
    ; Dated_jsonl.Parsed newest
    ] ->
    check int "cross-month oldest selected row" 2 (json_i oldest);
    check int "cross-month middle selected row" 3 (json_i middle);
    check int "cross-month newest selected row" 4 (json_i newest)
  | entries ->
    failf "unexpected cross-month strict window: %d entries" (List.length entries)
;;

let test_read_recent_result_keeps_unterminated_tail_row () =
  let location = temp_store "dated_jsonl_unterminated_tail" in
  let base_dir = Dated_jsonl.Store.dir location in
  let month_path = Filename.concat base_dir "2026-01" in
  Fs_compat.mkdir_p month_path;
  Fs_compat.save_file
    (Filename.concat month_path "01.jsonl")
    {|{"i":1}
{"i":2}|};
  let store = Dated_jsonl.open_store location in
  match
    Dated_jsonl.read_recent_result store 1
    |> require_recent_result "unterminated strict tail"
  with
  | [ Dated_jsonl.Parsed json ] -> check int "unterminated newest row" 2 (json_i json)
  | entries -> failf "unexpected unterminated tail: %d entries" (List.length entries)
;;

let test_find_latest_entry_result_scans_backwards_across_chunks () =
  let location = temp_store "dated_jsonl_find_latest" in
  let dir = Dated_jsonl.Store.dir location in
  let padding = String.make 9000 'x' in
  write_dated_file
    dir
    "2026-01"
    "01"
    [ {|{"kind":"turn","value":1}|}
    ; Printf.sprintf {|{"kind":"heartbeat","padding":"%s"}|} padding
    ; {|{"kind":"heartbeat","value":2}|}
    ];
  let store = Dated_jsonl.open_store location in
  match
    Dated_jsonl.find_latest_entry_result store (function
      | Dated_jsonl.Parsed json
        when Yojson.Safe.Util.(json |> member "kind" |> to_string) = "turn" ->
        Some Yojson.Safe.Util.(json |> member "value" |> to_int)
      | Dated_jsonl.Parsed _ | Dated_jsonl.Malformed_json _ -> None)
  with
  | Ok (Some value) -> check int "finds earlier typed row" 1 value
  | Ok None -> fail "latest typed row was not found"
  | Error error ->
    failf
      "latest typed row scan failed: %s"
      (Dated_jsonl.read_error_to_string error)
;;

(* Line shapes the backwards scan joins across reads: empty and
   whitespace-only lines, lines around a chunk long, lines many chunks long, a
   malformed row, and an unterminated newest row. The scan must hand the
   filter each non-empty line exactly once, newest first. Reads are counted
   from the end of the file, so these lengths do not put a newline on a read
   edge. *)
let test_a_backwards_scan_visits_every_line_once_newest_first () =
  let location = temp_store "dated_jsonl_scan_shapes" in
  let dir = Dated_jsonl.Store.dir location in
  let chunk = 8192 in
  let row index length =
    let prefix = Printf.sprintf {|{"i":%d,"p":"|} index in
    let suffix = {|"}|} in
    prefix ^ String.make (max 0 (length - String.length prefix - String.length suffix)) 'x' ^ suffix
  in
  let lines =
    [ row 0 (chunk - 1)
    ; ""
    ; row 1 chunk
    ; "   "
    ; row 2 (chunk + 1)
    ; "{not json"
    ; row 3 (5 * chunk)
    ; row 4 10
    ; row 5 (40 * chunk + 17)
    ; ""
    ; row 6 (2 * chunk)
    ]
  in
  let month_dir = Filename.concat dir "2026-01" in
  Fs_compat.mkdir_p month_dir;
  Fs_compat.save_file
    (Filename.concat month_dir "01.jsonl")
    (String.concat "\n" (lines @ [ row 7 (3 * chunk) ]));
  let store = Dated_jsonl.open_store location in
  let seen = ref [] in
  (match
     Dated_jsonl.find_latest_entry_result store (fun entry ->
       seen
       := (match entry with
          | Dated_jsonl.Parsed json -> string_of_int (json_i json)
          | Dated_jsonl.Malformed_json _ -> "malformed")
          :: !seen;
       None)
   with
   | Ok None -> ()
   | Ok (Some ()) -> fail "the filter never matches"
   | Error error -> failf "scan failed: %s" (Dated_jsonl.read_error_to_string error));
  check
    (list string)
    "each non-empty line once, newest first"
    [ "7"; "6"; "5"; "4"; "3"; "malformed"; "2"; "1"; "0" ]
    (List.rev !seen)
;;

(* A line longer than a read used to be joined to the next read on every
   step, so it was copied once per chunk: 52 MB for a 900 KB row. Reading it
   once and decoding it once allocates a few times its length. The budget
   sits between the two: the scan's own copies (two lengths) plus the decode
   (three), with room, and far under the per-chunk copies. *)
let allocation_budget_per_row_byte = 16

let test_a_long_row_is_copied_once_not_once_per_read () =
  let location = temp_store "dated_jsonl_scan_long_row" in
  let dir = Dated_jsonl.Store.dir location in
  let long_row =
    Printf.sprintf {|{"kind":"padding","padding":"%s"}|} (String.make (1 lsl 20) 'x')
  in
  write_dated_file
    dir
    "2026-01"
    "01"
    [ {|{"kind":"turn","value":1}|}; long_row; {|{"kind":"heartbeat","value":2}|} ];
  let store = Dated_jsonl.open_store location in
  let before = Gc.allocated_bytes () in
  let found =
    Dated_jsonl.find_latest_entry_result store (function
      | Dated_jsonl.Parsed json
        when Yojson.Safe.Util.(json |> member "kind" |> to_string) = "turn" ->
        Some Yojson.Safe.Util.(json |> member "value" |> to_int)
      | Dated_jsonl.Parsed _ | Dated_jsonl.Malformed_json _ -> None)
  in
  let allocated = Gc.allocated_bytes () -. before in
  (match found with
   | Ok (Some value) -> check int "the row past the long one is found" 1 value
   | Ok None -> fail "the row past the long one was not found"
   | Error error -> failf "scan failed: %s" (Dated_jsonl.read_error_to_string error));
  let budget = float_of_int (allocation_budget_per_row_byte * String.length long_row) in
  if allocated > budget
  then
    failf
      "scanning past a %d byte row allocated %.0f bytes, over the %.0f byte budget"
      (String.length long_row)
      allocated
      budget
;;

let test_load_tail_lines_drops_partial_chunk_prefix () =
  let dir = tmpdir "dated_jsonl_partial_tail" in
  let path = Filename.concat dir "tail.jsonl" in
  let expected = List.init 5 (fun i -> Printf.sprintf "{\"i\":%d}" (i + 1)) in
  let content =
    String.make 9000 'x' ^ "\n"
    ^ String.make 31 '\n'
    ^ String.concat "\n" expected
    ^ "\n"
  in
  Fs_compat.append_lines path content;
  let lines = Dated_jsonl.load_tail_lines path ~max_lines:5 in
  check (list string) "drops partial chunk prefix" expected lines

(* Keep original byte offsets, including blank lines before a retained row.
   The reference scans forwards from the start of the file. *)
let reference_tail_rows content ~max_lines =
  let _, physical_rows =
    String.split_on_char '\n' content
    |> List.fold_left_map (fun offset line ->
      offset + String.length line + 1, (offset, line)) 0
  in
  let rows = List.filter (fun (_, line) -> String.trim line <> "") physical_rows in
  let skip = List.length rows - max_lines in
  List.filteri (fun index _ -> index >= skip) rows

let test_load_tail_lines_matches_reference () =
  let dir = tmpdir "dated_jsonl_tail_differential" in
  let state = Random.State.make [| 0x7A11 |] in
  for case = 0 to 199 do
    let row_count = Random.State.int state 40 in
    let rows =
      List.init row_count (fun index ->
        match Random.State.int state 6 with
        | 0 -> ""
        | 1 -> "   "
        | 2 -> "\t \r"
        | 3 ->
          (* straddle the 8KB chunk boundary *)
          Printf.sprintf {|{"i":%d,"pad":"%s"}|} index
            (String.make (Random.State.int state 3000) 'x')
        | _ -> Printf.sprintf {|{"i":%d}|} index)
    in
    let content =
      String.concat "\n" rows
      ^ if Random.State.bool state then "\n" else ""
    in
    let path = Filename.concat dir (Printf.sprintf "case%d.jsonl" case) in
    Fs_compat.save_file path content;
    let max_lines = 1 + Random.State.int state 12 in
    check (list (pair int string))
      (Printf.sprintf "case %d (rows=%d, max_lines=%d)" case row_count max_lines)
      (reference_tail_rows content ~max_lines)
      (Dated_jsonl.map_tail_rows path ~max_lines ~f:(fun row -> row.offset, row.line))
  done

let test_load_tail_lines_missing_file_is_empty () =
  let path = Filename.concat (tmpdir "dated_jsonl_missing_tail") "missing.jsonl" in
  check
    (list string)
    "missing tail is empty"
    []
    (Dated_jsonl.load_tail_lines path ~max_lines:5)
;;

let test_load_tail_lines_counts_nonempty_rows_exactly () =
  let dir = tmpdir "dated_jsonl_exact_nonempty_tail" in
  let path = Filename.concat dir "tail.jsonl" in
  let blanks = List.init 40 (fun _ -> "") in
  let expected = [ {|{"i":1}|}; {|{"i":2}|}; {|{"i":3}|} ] in
  let lines =
    [ List.nth expected 0 ]
    @ blanks
    @ [ List.nth expected 1 ]
    @ blanks
    @ [ List.nth expected 2 ]
  in
  Fs_compat.append_lines path (String.concat "\n" lines ^ "\n");
  check (list string)
    "blank rows do not terminate the exact tail scan"
    expected
    (Dated_jsonl.load_tail_lines path ~max_lines:3)
;;

let test_load_tail_lines_counts_vertical_tab_as_physical_row () =
  let dir = tmpdir "dated_jsonl_vertical_tab_tail" in
  let path = Filename.concat dir "tail.jsonl" in
  let vertical_tab_row = String.make 9000 '\011' in
  Fs_compat.append_lines path ({|{"i":1}|} ^ "\n" ^ vertical_tab_row ^ "\n");
  check
    (list string)
    "vertical-tab row uses the same non-empty predicate as final selection"
    [ vertical_tab_row ]
    (Dated_jsonl.load_tail_lines path ~max_lines:1)
;;

let test_load_tail_lines_keeps_first_data_after_blank_prefix () =
  let dir = tmpdir "dated_jsonl_blank_partial_tail" in
  let path = Filename.concat dir "tail.jsonl" in
  let first = Printf.sprintf "{\"payload\":\"%s\"}" (String.make 8120 'a') in
  let rest = List.init 4 (fun i -> Printf.sprintf "{\"i\":%d}" (i + 1)) in
  let expected = first :: rest in
  let content =
    String.make 256 'x' ^ "\n"
    ^ String.make 40 '\n'
    ^ String.concat "\n" expected
    ^ "\n"
  in
  Fs_compat.append_lines path content;
  let lines = Dated_jsonl.load_tail_lines path ~max_lines:5 in
  check (list string) "keeps first data row after blank partial prefix" expected lines

let test_load_tail_lines_keeps_first_when_full_file_spans_chunks () =
  let dir = tmpdir "dated_jsonl_full_file_tail" in
  let path = Filename.concat dir "tail.jsonl" in
  let first = Printf.sprintf "{\"payload\":\"%s\"}" (String.make 9000 'a') in
  let rest = List.init 2 (fun i -> Printf.sprintf "{\"i\":%d}" (i + 1)) in
  let expected = first :: rest in
  Fs_compat.append_lines path (String.concat "\n" expected ^ "\n");
  let lines = Dated_jsonl.load_tail_lines path ~max_lines:10 in
  check (list string) "keeps first row when full file spans chunks" expected lines

(* ── read_recent_lines returns raw strings ─────────────── *)

let test_read_recent_lines () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_lines" in
  let store = Dated_jsonl.open_store location in
  for i = 1 to 4 do
    Dated_jsonl.append store (make_json i)
  done;
  let lines = Dated_jsonl.read_recent_lines store 2 in
  check int "returns 2 lines" 2 (List.length lines);
  (* Lines should be valid JSON *)
  List.iter (fun line ->
    check bool "parseable json" true
      (try ignore (Yojson.Safe.from_string line); true
       with Yojson.Json_error _ -> false)
  ) lines

let test_count_entries () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_count" in
  let dir = Dated_jsonl.Store.dir location in
  let store = Dated_jsonl.open_store location in
  for i = 1 to 3 do
    Dated_jsonl.append store (make_json i)
  done;
  let old_month = Filename.concat dir "2020-01" in
  Fs_compat.mkdir_p old_month;
  Fs_compat.append_lines (Filename.concat old_month "15.jsonl")
    "{\"i\":4}\n\n{\"i\":5}\n";
  check int "counts non-empty rows across dated files" 5
    (Dated_jsonl.count_entries store)

(* ── fold_range_appended reads only what was appended ──── *)

let today_utc () =
  let open Unix in
  let tm = gmtime (gettimeofday ()) in
  Printf.sprintf "%04d-%02d-%02d" (tm.tm_year + 1900) (tm.tm_mon + 1) tm.tm_mday
;;

(* The whole point is that the second call does not re-read the first call's
   rows. A fold that returns the right total by reading everything again would
   pass a total-only check, so the accumulator counts rows and the check is
   what the second fold saw, not what the store holds. *)
let test_fold_range_appended_sees_only_new_rows () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_fold_appended" in
  let store = Dated_jsonl.open_store location in
  let today = today_utc () in
  List.iter (fun i -> Dated_jsonl.append store (make_json i)) [ 1; 2; 3 ];
  let seen, cursors =
    Dated_jsonl.fold_range_appended store ~since:today ~until:today ~cursors:[]
      ~init:[] ~f:(fun acc json -> json_i json :: acc)
  in
  check (list int) "a first fold reads the file whole" [ 3; 2; 1 ] seen;
  let seen_again, cursors_again =
    Dated_jsonl.fold_range_appended store ~since:today ~until:today ~cursors
      ~init:[] ~f:(fun acc json -> json_i json :: acc)
  in
  check (list int) "nothing appended, nothing read" [] seen_again;
  check bool "the cursor did not move" true (cursors_again = cursors);
  List.iter (fun i -> Dated_jsonl.append store (make_json i)) [ 4; 5 ];
  let appended, cursors_after =
    Dated_jsonl.fold_range_appended store ~since:today ~until:today
      ~cursors:cursors_again ~init:[] ~f:(fun acc json -> json_i json :: acc)
  in
  check (list int) "only the rows appended since" [ 5; 4 ] appended;
  check bool "the cursor advanced" true (cursors_after <> cursors_again);
  let outside, _ =
    Dated_jsonl.fold_range_appended store ~since:"2099-01-01" ~until:"2099-12-31"
      ~cursors:[] ~init:[] ~f:(fun acc json -> json_i json :: acc)
  in
  check (list int) "a range with no files reads nothing" [] outside
;;

(* [range_day_file_paths] names files without opening them, and it must name
   exactly the files [iter_range] would read -- a path it omits is a row an
   incremental caller would never see again. *)
let test_observed_paths_follow_requested_dates () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let store = Dated_jsonl.open_store (temp_store "dated_jsonl_selected_days") in
  let root = Dated_jsonl.base_dir store in
  let put month name =
    let directory = Filename.concat root month in
    Fs_compat.mkdir_p directory;
    Out_channel.with_open_bin (Filename.concat directory name) (fun _ -> ())
  in
  put "2024-01" "02.jsonl";
  put "2024-03" "03.jsonl";
  put "2024-03" "03.002.jsonl";
  put "2024-03" "03.001.jsonl";
  Out_channel.with_open_bin (Filename.concat root "2024-02") (fun _ -> ());
  let dates = [ "2024-03-03"; "2024-01-01"; "2024-01-02"; "2024-03-03" ] in
  let paths, listing = Result.get_ok (Dated_jsonl.observe_day_file_paths store ~dates) in
  let march = [ "03.001.jsonl"; "03.002.jsonl"; "03.jsonl" ] in
  check (list (list string)) "requested order, empty dates, duplicate dates, rotation"
    [ march; []; [ "02.jsonl" ]; march ]
    (List.map (List.map Filename.basename) paths);
  check bool "matches immediately after reading" true
    (Dated_jsonl.directory_listing_unchanged listing);
  put "2024-01" "01.jsonl";
  check bool "new file invalidates membership" false
    (Dated_jsonl.directory_listing_unchanged listing);
  match Dated_jsonl.observe_day_file_paths store ~dates:[ "2024-02-29"; "2024-02-30" ] with
  | Error (Dated_jsonl.Invalid_date_range _) -> ()
  | Error error -> fail (Dated_jsonl.read_error_to_string error)
  | Ok _ -> fail "invalid day must fail before the broken month is consulted"
;;

let test_range_selects_valid_segments_in_numeric_order () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let store = Dated_jsonl.open_store (temp_store "dated_jsonl_range_rotation") in
  let directory = Filename.concat (Dated_jsonl.base_dir store) "2024-02" in
  Fs_compat.mkdir_p directory;
  let names =
    [ "29.jsonl"; "28.1000.jsonl"; "29.002.jsonl"; "29.001.jsonl"
    ; "28.999.jsonl"; "28.jsonl"; "28.0001.jsonl"; "27.jsonl"
    ; "29.000.jsonl"; "30.jsonl"; "other"; "29.1.jsonl" ]
  in
  List.iter (fun name ->
    Out_channel.with_open_bin (Filename.concat directory name) (fun _ -> ())) names;
  let selected =
    Dated_jsonl.range_day_file_paths_result store
      ~since:"2024-02-28" ~until:"2024-02-29"
    |> Result.get_ok |> List.map Filename.basename
  in
  check (list string) "valid segments then current file on each day"
    [ "28.999.jsonl"; "28.1000.jsonl"; "28.jsonl"
    ; "29.001.jsonl"; "29.002.jsonl"; "29.jsonl" ] selected
;;

let test_range_day_file_paths_matches_iter_range () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_range_paths" in
  let store = Dated_jsonl.open_store location in
  let today = today_utc () in
  Dated_jsonl.append store (make_json 1);
  let paths = Dated_jsonl.range_day_file_paths store ~since:today ~until:today in
  check int "today names one file" 1 (List.length paths);
  check bool "and it exists" true (List.for_all Sys.file_exists paths);
  let rows = ref 0 in
  Dated_jsonl.iter_range store ~since:today ~until:today (fun _ -> incr rows);
  check bool "the file iter_range read" true (!rows > 0);
  check (list string) "a future range names none" []
    (Dated_jsonl.range_day_file_paths store ~since:"2099-01-01" ~until:"2099-12-31");
  check (list string) "invalid dates name none" []
    (Dated_jsonl.range_day_file_paths store ~since:"bad" ~until:"dates");
  (* Multi-month and multi-day ranges must follow the oldest-first contract in
     [dated_jsonl.mli] and match [range_day_file_paths_result] and [iter_range]. *)
  let multi_loc = temp_store "dated_jsonl_range_paths_order" in
  let multi_base = Dated_jsonl.Store.dir multi_loc in
  write_dated_file multi_base "2026-01" "02" [ {|{"i":1}|} ];
  write_dated_file multi_base "2026-01" "15" [ {|{"i":2}|} ];
  write_dated_file multi_base "2026-02" "01" [ {|{"i":3}|} ];
  let multi_store = Dated_jsonl.open_store multi_loc in
  let multi_paths =
    Dated_jsonl.range_day_file_paths multi_store ~since:"2026-01-01" ~until:"2026-02-28"
  in
  let expected_paths =
    [ Filename.concat (Filename.concat multi_base "2026-01") "02.jsonl"
    ; Filename.concat (Filename.concat multi_base "2026-01") "15.jsonl"
    ; Filename.concat (Filename.concat multi_base "2026-02") "01.jsonl"
    ]
  in
  check (list string) "range_day_file_paths returns oldest-first across months and days"
    expected_paths multi_paths;
  let folded_rev, _ =
    Dated_jsonl.fold_range_appended multi_store ~since:"2026-01-01" ~until:"2026-02-28"
      ~cursors:[] ~init:[] ~f:(fun acc j -> json_i j :: acc)
  in
  check (list int) "fold_range_appended folds chronologically oldest-first"
    [ 1; 2; 3 ] (List.rev folded_rev)
;;

(* ── read_range filters by date ────────────────────────── *)

let test_read_range () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_range" in
  let store = Dated_jsonl.open_store location in
  Dated_jsonl.append store (make_json 1);
  (* Read today's range *)
  let open Unix in
  let tm = gmtime (gettimeofday ()) in
  let today = Printf.sprintf "%04d-%02d-%02d"
    (tm.tm_year + 1900) (tm.tm_mon + 1) tm.tm_mday in
  let result = Dated_jsonl.read_range store ~since:today ~until:today in
  check bool "non-empty for today" true (List.length result > 0);
  (* Far future range should be empty *)
  let result2 = Dated_jsonl.read_range store ~since:"2099-01-01" ~until:"2099-12-31" in
  check int "empty for future" 0 (List.length result2)

let test_read_range_malformed () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_badrange" in
  let store = Dated_jsonl.open_store location in
  let result = Dated_jsonl.read_range store ~since:"bad" ~until:"dates" in
  check int "malformed dates return empty" 0 (List.length result)

let test_read_range_recent () =
  let location = temp_store "dated_jsonl_range_recent" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|}; {|{"i":2}|}; {|{"i":3}|} ];
  write_dated_file dir "2026-01" "02" [ {|{"i":4}|}; {|{"i":5}|}; {|{"i":6}|} ];
  write_dated_file dir "2026-02" "01" [ {|{"i":7}|}; {|{"i":8}|}; {|{"i":9}|} ];
  let store = Dated_jsonl.open_store location in
  let ints r = List.map json_i r in
  (* newest 2 in window come from the tail of the newest in-range day-file *)
  check
    (list int)
    "newest 2 in window"
    [ 8; 9 ]
    (ints (Dated_jsonl.read_range_recent store ~since:"2026-01-02" ~until:"2026-02-01" 2));
  (* newest 5, spanning two in-range day-files, oldest-first within result *)
  check
    (list int)
    "newest 5 across range"
    [ 5; 6; 7; 8; 9 ]
    (ints (Dated_jsonl.read_range_recent store ~since:"2026-01-01" ~until:"2026-02-01" 5));
  (* a day outside the window is excluded; n larger than available returns all *)
  check
    (list int)
    "single in-range day returns its entries"
    [ 4; 5; 6 ]
    (ints (Dated_jsonl.read_range_recent store ~since:"2026-01-02" ~until:"2026-01-02" 100));
  check
    int
    "n=0 returns empty"
    0
    (List.length
       (Dated_jsonl.read_range_recent store ~since:"2026-01-01" ~until:"2026-02-01" 0))
;;

let test_iter_all_chronological_skips_malformed () =
  let location = temp_store "dated_jsonl_iter_all" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|}; "not-json" ];
  write_dated_file dir "2026-01" "02" [ {|{"i":2}|} ];
  write_dated_file dir "2026-02" "01" [ {|{"i":3}|} ];
  let store = Dated_jsonl.open_store location in
  let seen = ref [] in
  Dated_jsonl.iter_all store (fun json -> seen := json_i json :: !seen);
  check (list int) "iter_all chronological" [ 1; 2; 3 ] (List.rev !seen)

let test_iter_all_entries_result_continues_after_malformed () =
  let location = temp_store "dated_jsonl_iter_all_entries_result" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "31" [ {|{"i":1}|} ];
  write_dated_file
    dir
    "2026-02"
    "01"
    [ "not-json"; {|{"i":2}|} ];
  write_dated_file dir "2026-02" "02" [ {|{"i":3}|} ];
  Fs_compat.save_file (Filename.concat dir ".DS_Store") "not dated";
  Fs_compat.save_file
    (Filename.concat (Filename.concat dir "2026-02") ".DS_Store")
    "not dated";
  let path = Filename.concat (Filename.concat dir "2026-02") "01.jsonl" in
  let store = Dated_jsonl.open_store location in
  let seen = ref [] in
  (match
     Dated_jsonl.iter_all_entries_result store (fun entry -> seen := entry :: !seen)
   with
   | Ok () -> ()
   | Error error ->
     failf "strict entry iteration failed: %s" (Dated_jsonl.read_error_to_string error));
  match List.rev !seen with
  | [ Dated_jsonl.Parsed first
    ; Dated_jsonl.Malformed_json
        { path = malformed_path; line_number = Some 1; _ }
    ; Dated_jsonl.Parsed second
    ; Dated_jsonl.Parsed third
    ] ->
    check int "first parsed entry" 1 (json_i first);
    check string "stream malformed path" path malformed_path;
    check int "iteration continued after malformed" 2 (json_i second);
    check int "cross-month/day chronology" 3 (json_i third)
  | entries ->
    failf "expected parsed/malformed/parsed stream, got %d entries" (List.length entries)
;;

let test_iter_all_entries_result_surfaces_typed_io_error () =
  let dir = tmpdir "dated_jsonl_iter_entries_io" in
  let location = store_under dir in
  let base_dir = Dated_jsonl.Store.dir location in
  Fs_compat.save_file base_dir "not-a-directory";
  let store = Dated_jsonl.open_store location in
  match Dated_jsonl.iter_all_entries_result store ignore with
  | Error (Dated_jsonl.Not_a_directory { path }) ->
    check string "stream base file path" base_dir path
  | Error error ->
    failf "unexpected strict stream error: %s" (Dated_jsonl.read_error_to_string error)
  | Ok () -> fail "strict stream treated base file as an empty store"
;;

let test_iter_all_entries_with_path_rejects_rotation () =
  let location = temp_store "dated_jsonl_trace_read_rotation" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-02" "01" [ {|{"i":1}|} ];
  let result =
    Dated_jsonl.iter_all_entries_with_path_result (Dated_jsonl.open_store location)
      (fun ~path _ ->
         Unix.rename path (Filename.concat (Filename.dirname path) "01.001.jsonl");
         write_dated_file dir "2026-02" "01" [ {|{"i":2}|} ])
  in
  match result with
  | Error (Dated_jsonl.Io_error { operation = Read_file; _ }) -> ()
  | Error error -> fail (Dated_jsonl.read_error_to_string error)
  | Ok () -> fail "changed inventory accepted as a complete turn trace"
;;

let test_snapshot_file_reads_only_observed_identity_and_extent () =
  let location = temp_store "dated_jsonl_captured_file" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-02" "01" [ {|{"i":1}|} ];
  write_dated_file dir "2026-02" "02" [ {|{"i":2}|} ];
  let month = Filename.concat dir "2026-02" in
  let first = Filename.concat month "01.jsonl" and other = Filename.concat month "02.jsonl" in
  let captured = Unix.lstat first in
  let seen = ref [] in
  let read path = Dated_jsonl.fold_file_snapshot_entries_result path ~captured ~init:()
      ~f:(fun () -> function
        | Dated_jsonl.Parsed json -> seen := json_i json :: !seen
        | Dated_jsonl.Malformed_json _ -> fail "unexpected malformed row") in
  (match read other with
   | Error (Dated_jsonl.Io_error { operation = Read_file; _ }) -> ()
   | Error error -> fail (Dated_jsonl.read_error_to_string error)
   | Ok () -> fail "read a different file from the observed one");
  check (list int) "refuse the other file before visiting rows" [] !seen;
  Out_channel.with_open_gen [Open_append; Open_binary] 0 first
    (fun out -> output_string out {|{"i":3}|}; output_char out '\n');
  (match read first with
   | Ok () -> check (list int) "even a valid append is outside the observation" [1] !seen
   | Error error -> fail (Dated_jsonl.read_error_to_string error))
;;

let test_iter_range_entries_result_reads_only_requested_days () =
  let location = temp_store "dated_jsonl_iter_range_entries_result" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "31" [ {|{"i":1}|} ];
  write_dated_file
    dir
    "2026-02"
    "01"
    [ "not-json"; {|{"i":2}|} ];
  write_dated_file dir "2026-02" "02" [ {|{"i":3}|} ];
  let path = Filename.concat (Filename.concat dir "2026-02") "01.jsonl" in
  let store = Dated_jsonl.open_store location in
  let seen = ref [] in
  (match
     Dated_jsonl.iter_range_entries_result
       store
       ~since:"2026-02-01"
       ~until:"2026-02-01"
       (fun entry -> seen := entry :: !seen)
   with
   | Ok () -> ()
   | Error error ->
     failf
       "strict range iteration failed: %s"
       (Dated_jsonl.read_error_to_string error));
  match List.rev !seen with
  | [ Dated_jsonl.Malformed_json
        { path = malformed_path; line_number = Some 1; _ }
    ; Dated_jsonl.Parsed json
    ] ->
    check string "range malformed path" path malformed_path;
    check int "only requested day parsed" 2 (json_i json)
  | entries ->
    failf
      "expected malformed + parsed requested-day stream, got %d entries"
      (List.length entries)
;;

let test_committed_range_tail_and_lines () =
  let location = temp_store "dated_range_uncommitted" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-02" "01" [];
  let path = Filename.concat dir "2026-02/01.jsonl" in
  let store = Dated_jsonl.open_store location in
  Out_channel.with_open_bin path (fun ch ->
    output_string ch "\n{\"i\":1}\nnot-json\n{\"i\":2}");
  let read iter =
    let seen = ref [] in
    let accept = function
      | Dated_jsonl.Parsed row -> seen := json_i row :: !seen
      | Dated_jsonl.Malformed_json { line_number = Some n; _ } -> seen := -n :: !seen
      | Dated_jsonl.Malformed_json _ -> fail "missing physical line number"
    in
    match iter store ~since:"2026-02-01" ~until:"2026-02-01" accept with
    | Ok () -> List.rev !seen
    | Error error -> fail (Dated_jsonl.read_error_to_string error)
  in
  check (list int) "general iteration includes a valid final value" [1; -3; 2]
    (read Dated_jsonl.iter_range_entries_result);
  check (list int) "a window only accepts committed rows" [1; -3; -4]
    (read Dated_jsonl.iter_committed_range_entries_result);
  Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0 path
    (fun ch -> output_char ch '\n');
  check (list int) "the window sees the final row after commit" [1; -3; 2]
    (read Dated_jsonl.iter_committed_range_entries_result)
;;

let test_window_read_error_policy () =
  let open Dated_jsonl in
  let check_operation expected operation =
    let error = Io_error { operation; path = "day"; detail = "same detail" } in
    check bool "only selection and tail checks are repeatable" expected
      (needs_fresh_window error)
  in
  List.iter (check_operation true) [Check_selection; Check_terminator];
  List.iter (check_operation false) [Inspect; List_directory; Open_file; Read_file]
;;

let test_iter_range_entries_result_rejects_invalid_range () =
  let store =
    Dated_jsonl.open_store (temp_store "dated_jsonl_iter_range_invalid")
  in
  let rejects ~name ~since ~until =
    match Dated_jsonl.iter_range_entries_result store ~since ~until ignore with
    | Error (Dated_jsonl.Invalid_date_range _) -> ()
    | Error error ->
      failf
        "%s: unexpected strict range error: %s"
        name
        (Dated_jsonl.read_error_to_string error)
    | Ok () -> failf "%s: strict range accepted invalid dates" name
  in
  rejects
    ~name:"reversed"
    ~since:"2026-02-02"
    ~until:"2026-02-01";
  rejects
    ~name:"invalid calendar day"
    ~since:"2026-02-30"
    ~until:"2026-02-30"
;;

let test_iter_range_chronological () =
  let location = temp_store "dated_jsonl_iter_range" in
  let dir = Dated_jsonl.Store.dir location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|} ];
  write_dated_file dir "2026-01" "02" [ {|{"i":2}|} ];
  write_dated_file dir "2026-02" "01" [ {|{"i":3}|} ];
  let store = Dated_jsonl.open_store location in
  let seen = ref [] in
  Dated_jsonl.iter_range store ~since:"2026-01-02" ~until:"2026-02-01"
    (fun json -> seen := json_i json :: !seen);
  check (list int) "iter_range chronological" [ 2; 3 ] (List.rev !seen)

(* ── prune removes old files ───────────────────────────── *)

let test_prune () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_prune" in
  let dir = Dated_jsonl.Store.dir location in
  (* Create a fake old month dir with a day file *)
  let old_month = Filename.concat dir "2020-01" in
  Fs_compat.mkdir_p old_month;
  Fs_compat.append_lines (Filename.concat old_month "15.jsonl")
    "{\"old\":true}\n";
  (* Also add today's data *)
  let store = Dated_jsonl.open_store location in
  Dated_jsonl.append store (make_json 1);
  (* Prune data older than 30 days *)
  let deleted = Dated_jsonl.prune store ~days:30 in
  check bool "deleted at least 1" true (deleted >= 1);
  check bool "old file removed" false
    (Sys.file_exists (Filename.concat old_month "15.jsonl"));
  (* Today's data should survive *)
  let result = Dated_jsonl.read_recent store 10 in
  check bool "today survives prune" true (List.length result > 0)

(* The cutoff month and day used to be formatted here rather than asked of
   the writer, and the existing case only separates 2020 from today -- six
   years of slack hides any disagreement. These put a file on each side of
   the boundary and name the boundary through Dated_jsonl.Store.dated_path,
   which decides where rows land (#27143). *)
let test_prune_boundary_follows_the_writer_layout () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_prune_boundary" in
  let dir = Dated_jsonl.Store.dir location in
  let day = 86_400.0 in
  let now = Unix.gettimeofday () in
  let write_day ~ts =
    let dated = Dated_jsonl.Store.dated_path location ~ts in
    Fs_compat.mkdir_p (Filename.concat dir dated.Dated_jsonl.Store.month_dir);
    Fs_compat.append_lines dated.Dated_jsonl.Store.path "{\"probe\":true}\n";
    dated.Dated_jsonl.Store.path
  in
  (* One day past the cutoff and one day inside it. *)
  let outside = write_day ~ts:(now -. (31.0 *. day)) in
  let inside = write_day ~ts:(now -. (29.0 *. day)) in
  let store = Dated_jsonl.open_store location in
  ignore (Dated_jsonl.prune store ~days:30);
  check bool "the day past the cutoff is gone" false (Sys.file_exists outside);
  check bool "the day inside the cutoff is kept" true (Sys.file_exists inside)
;;

let test_prune_keeps_the_cutoff_day_itself () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_prune_cutoff_day" in
  let dir = Dated_jsonl.Store.dir location in
  let day = 86_400.0 in
  let now = Unix.gettimeofday () in
  let dated = Dated_jsonl.Store.dated_path location ~ts:(now -. (30.0 *. day)) in
  Fs_compat.mkdir_p (Filename.concat dir dated.Dated_jsonl.Store.month_dir);
  Fs_compat.append_lines dated.Dated_jsonl.Store.path "{\"probe\":true}\n";
  let store = Dated_jsonl.open_store location in
  ignore (Dated_jsonl.prune store ~days:30);
  check
    bool
    "the cutoff day is retained, not deleted"
    true
    (Sys.file_exists dated.Dated_jsonl.Store.path)
;;

(* Only removals that happened are counted. A folder named like a day file
   cannot be unlinked, as root too, so it is attempted and not counted; the
   two real day files go and are the two counted (#42891). *)
let test_prune_counts_only_removed_files () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_prune_counts" in
  let dir = Dated_jsonl.Store.dir location in
  let january = Filename.concat dir "2020-01" in
  let february = Filename.concat dir "2020-02" in
  List.iter Fs_compat.mkdir_p [ january; february ];
  let unremovable = Filename.concat january "14.jsonl" in
  Unix.mkdir unremovable 0o755;
  let removable = [ Filename.concat january "15.jsonl"; Filename.concat february "15.jsonl" ] in
  List.iter (fun path -> Fs_compat.append_lines path "{\"old\":true}\n") removable;
  let store = Dated_jsonl.open_store location in
  let deleted = Dated_jsonl.prune store ~days:30 in
  check int "only the removed files count" 2 deleted;
  check bool "the folder stays" true (Sys.file_exists unremovable);
  List.iter (fun path -> check bool path false (Sys.file_exists path)) removable

(* The pass reads and unlinks on a system thread, so another fiber runs while
   it is in flight. On the fiber, prune would finish before the second
   fiber of [Fiber.both] started (#42935). *)
let test_prune_leaves_the_fiber_free () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_prune_off_fiber" in
  let old_month = Filename.concat (Dated_jsonl.Store.dir location) "2020-01" in
  Fs_compat.mkdir_p old_month;
  Fs_compat.append_lines (Filename.concat old_month "15.jsonl") "{\"old\":true}\n";
  let store = Dated_jsonl.open_store location in
  let finished = ref false in
  let ran_during_prune = ref false in
  Eio.Fiber.both
    (fun () ->
       ignore (Dated_jsonl.prune store ~days:30 : int);
       finished := true)
    (fun () -> ran_during_prune := not !finished);
  check bool "another fiber ran during the prune" true !ran_during_prune;
  check bool "old file removed" false (Sys.file_exists (Filename.concat old_month "15.jsonl"))

let test_prune_zero_days () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_prune0" in
  let store = Dated_jsonl.open_store location in
  let deleted = Dated_jsonl.prune store ~days:0 in
  check int "zero days prunes nothing" 0 deleted

let test_max_bytes_prunes_oldest_completed_day_files () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_max_bytes" in
  let dir = Dated_jsonl.Store.dir location in
  let old_file_1 = Filename.concat (Filename.concat dir "2020-01") "01.jsonl" in
  let old_file_2 = Filename.concat (Filename.concat dir "2020-01") "02.jsonl" in
  write_dated_file dir "2020-01" "01"
    [ Printf.sprintf {|{"payload":"%s"}|} (String.make 80 'a') ];
  write_dated_file dir "2020-01" "02"
    [ Printf.sprintf {|{"payload":"%s"}|} (String.make 80 'b') ];
  let store = Dated_jsonl.open_store ~max_bytes:120 location in
  Dated_jsonl.append store (make_json 1);
  check bool "oldest file removed" false (Sys.file_exists old_file_1);
  check bool "second old file removed" false (Sys.file_exists old_file_2);
  check (list int) "current day survives" [ 1 ]
    (Dated_jsonl.read_recent store 10 |> List.map json_i)

let test_max_bytes_preserves_current_day_file () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_max_bytes_current" in
  let store = Dated_jsonl.open_store ~max_bytes:1 location in
  Dated_jsonl.append store
    (`Assoc [ ("payload", `String (String.make 128 'x')) ]);
  check int "current file row survives tiny cap" 1
    (List.length (Dated_jsonl.read_recent store 10))

(* ── concurrent append safety ──────────────────────────── *)

let test_concurrent_append () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_concurrent" in
  let store = Dated_jsonl.open_store location in
  let n = 50 in
  Eio.Fiber.all (
    List.init n (fun i ->
      fun () ->
        Dated_jsonl.append store (make_json i)
    )
  );
  let result = Dated_jsonl.read_recent store n in
  check int "all entries written" n (List.length result)

(* ── empty store ───────────────────────────────────────── *)

let test_empty_store () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_empty" in
  let store = Dated_jsonl.open_store location in
  let result = Dated_jsonl.read_recent store 10 in
  check int "empty read" 0 (List.length result);
  let lines = Dated_jsonl.read_recent_lines store 10 in
  check int "empty lines" 0 (List.length lines)

(* ── Test Suite ───────────────────────────────────────── *)

(* ── append_rotating: size-capped ring over intra-day segments ────
   (#29009) The previous cap contract dropped every row for the rest of
   the day once the current file was full. These pin the replacement:
   the full file rotates to [DD.NNN.jsonl], new rows keep landing, the
   store byte budget sheds the oldest segment first, and every reader
   sees segments as ordinary day files. *)

(* Fixed-size row: {"i":N} + newline = 8 bytes for single-digit N, so
   the caps below are exact row multiples. *)
let tiny_json i = `Assoc [ ("i", `Int i) ]
let tiny_row_bytes = String.length (Yojson.Safe.to_string (tiny_json 1)) + 1

let today_parts () =
  let tm = Unix.gmtime (Unix.gettimeofday ()) in
  let month = Printf.sprintf "%04d-%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) in
  let day = Printf.sprintf "%02d" tm.Unix.tm_mday in
  (month, day)

let segment_path dir ~sequence =
  let month, day = today_parts () in
  Filename.concat (Filename.concat dir month)
    (Printf.sprintf "%s.%03d.jsonl" day sequence)

let current_path dir =
  let month, day = today_parts () in
  Filename.concat (Filename.concat dir month) (day ^ ".jsonl")

let non_empty_lines file =
  Fs_compat.load_file file
  |> String.split_on_char '\n'
  |> List.filter (fun l -> String.trim l <> "")

let test_append_rotating_rotates_at_cap () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_rotate" in
  let dir = Dated_jsonl.Store.dir location in
  let store = Dated_jsonl.open_store location in
  (match
     Dated_jsonl.append_rotating store ~max_current_file_bytes:tiny_row_bytes
       (tiny_json 1)
   with
   | Dated_jsonl.Appended_to_current -> ()
   | _ -> fail "first row must land in the current file");
  (match
     Dated_jsonl.append_rotating store ~max_current_file_bytes:tiny_row_bytes
       (tiny_json 2)
   with
   | Dated_jsonl.Appended_after_rotation { segment } ->
     let _, day = today_parts () in
     check string "segment name" (Printf.sprintf "%s.001.jsonl" day) segment
   | _ -> fail "second row must rotate the full current file");
  check int "segment holds the first row" 1
    (List.length (non_empty_lines (segment_path dir ~sequence:1)));
  check int "current holds the second row" 1
    (List.length (non_empty_lines (current_path dir)));
  let values = List.map json_i (Dated_jsonl.read_recent store 10) in
  check (list int) "readers see both rows across the rotation" [ 1; 2 ] values

let test_append_rotating_range_reads_cross_segments () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_rotate_range" in
  let store = Dated_jsonl.open_store location in
  for i = 1 to 3 do
    ignore
      (Dated_jsonl.append_rotating store ~max_current_file_bytes:tiny_row_bytes
         (tiny_json i)
        : Dated_jsonl.append_outcome)
  done;
  let month, day = today_parts () in
  let today = month ^ "-" ^ day in
  let values =
    Dated_jsonl.read_range store ~since:today ~until:today |> List.map json_i
  in
  check (list int) "range read includes rotated segments" [ 1; 2; 3 ] values

let test_append_rotating_reports_commit_before_failure () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_rotating_commit" in
  let store = Dated_jsonl.open_store location in
  let committed = ref 0 in
  ignore (Dated_jsonl.append_rotating
    ~on_committed:(fun () -> incr committed)
    store ~max_current_file_bytes:tiny_row_bytes (tiny_json 1)
    : Dated_jsonl.append_outcome);
  (match Dated_jsonl.append_rotating
     ~on_committed:(fun () -> incr committed; raise After_commit)
     store ~max_current_file_bytes:tiny_row_bytes (tiny_json 2) with
   | _ -> fail "post-commit failure must propagate"
   | exception After_commit -> ());
  check int "each committed row is reported" 2 !committed;
  check (list int) "both rows survive the post-rotation failure" [1; 2]
    (List.map json_i (Dated_jsonl.read_recent store 10));
  Fun.protect
    ~finally:(fun () -> Dated_jsonl.set_append_guard (fun run -> run ()))
    (fun () ->
      Dated_jsonl.set_append_guard (fun _ -> ());
      (match Dated_jsonl.append_rotating
         ~on_committed:(fun () -> incr committed)
         store ~max_current_file_bytes:tiny_row_bytes (tiny_json 3) with
       | Dated_jsonl.Skipped_by_append_guard -> ()
       | _ -> fail "guard must refuse the append");
      check int "skipped row is not reported as committed" 2 !committed;
      check (list int) "skipped row was not written" [1; 2]
        (List.map json_i (Dated_jsonl.read_recent store 10)))

let test_append_rotating_ring_prunes_oldest_segment () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_rotate_ring" in
  let dir = Dated_jsonl.Store.dir location in
  let store =
    Dated_jsonl.open_store ~max_bytes:(2 * tiny_row_bytes) location
  in
  for i = 1 to 3 do
    ignore
      (Dated_jsonl.append_rotating store ~max_current_file_bytes:tiny_row_bytes
         (tiny_json i)
        : Dated_jsonl.append_outcome)
  done;
  (* Three rows at a two-row budget: the oldest completed segment is
     shed, the newest segment and the current file survive. *)
  check bool "oldest segment pruned" false
    (Sys.file_exists (segment_path dir ~sequence:1));
  check bool "newest segment survives" true
    (Sys.file_exists (segment_path dir ~sequence:2));
  let values = List.map json_i (Dated_jsonl.read_recent store 10) in
  check (list int) "ring keeps the newest rows" [ 2; 3 ] values

let test_append_rotating_oversized_row_lands_in_empty_current () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_rotate_oversized" in
  let store = Dated_jsonl.open_store location in
  let oversized = `Assoc [ ("i", `Int 1); ("pad", `String (String.make 64 'x')) ] in
  (match
     Dated_jsonl.append_rotating store ~max_current_file_bytes:tiny_row_bytes
       oversized
   with
   | Dated_jsonl.Appended_to_current -> ()
   | _ -> fail "an oversized row must land in an empty current file");
  (match
     Dated_jsonl.append_rotating store ~max_current_file_bytes:tiny_row_bytes
       (tiny_json 2)
   with
   | Dated_jsonl.Appended_after_rotation { segment = _ } -> ()
   | _ -> fail "the next row must rotate the oversized file out");
  let values = List.map json_i (Dated_jsonl.read_recent store 10) in
  check (list int) "both rows readable" [ 1; 2 ] values

let test_append_rotating_sequence_survives_restart () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_jsonl_rotate_restart" in
  let dir = Dated_jsonl.Store.dir location in
  let store = Dated_jsonl.open_store location in
  ignore
    (Dated_jsonl.append_rotating store ~max_current_file_bytes:tiny_row_bytes
       (tiny_json 1)
      : Dated_jsonl.append_outcome);
  ignore
    (Dated_jsonl.append_rotating store ~max_current_file_bytes:tiny_row_bytes
       (tiny_json 2)
      : Dated_jsonl.append_outcome);
  (* A fresh handle over the same directory derives the next sequence
     from the names on disk, not from in-process state. *)
  let reopened = Dated_jsonl.open_store location in
  (match
     Dated_jsonl.append_rotating reopened ~max_current_file_bytes:tiny_row_bytes
       (tiny_json 3)
   with
   | Dated_jsonl.Appended_after_rotation { segment } ->
     let _, day = today_parts () in
     check string "sequence continues after reopen"
       (Printf.sprintf "%s.002.jsonl" day) segment
   | _ -> fail "reopened store must rotate with the next sequence");
  check bool "first segment still present" true
    (Sys.file_exists (segment_path dir ~sequence:1))

let test_strict_incremental_read_keeps_complete_line_boundaries () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_strict_incremental" in
  let dir = Dated_jsonl.Store.dir location in
  let store = Dated_jsonl.open_store location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|} ];
  let path = Filename.concat dir "2026-01/01.jsonl" in
  let folded = ref 0 in
  let read cursor =
    Dated_jsonl.fold_range_appended_result store ~since:"2026-01-01"
      ~until:"2026-01-01" ~cursor ~init:[]
      ~f:(fun values row -> incr folded; json_i row :: values)
  in
  let require = function
    | Ok (Dated_jsonl.Appended (value, cursor)) -> value, cursor
    | Ok Dated_jsonl.Cursor_invalidated -> fail "unexpected cursor invalidation"
    | Error error -> fail (Dated_jsonl.read_error_to_string error)
  in
  let values, cursor = require (read None) in
  check (list int) "first read" [1] values;
  let repeated, cursor = require (read (Some cursor)) in
  check (list int) "unchanged bytes are not decoded again" [] repeated;
  check int "callback invoked only for original row" 1 !folded;
  Test_file_fixture.append_bytes path {|{"i":2|};
  let partial, cursor = require (read (Some cursor)) in
  check (list int) "incomplete appended row waits" [] partial;
  Test_file_fixture.append_bytes path "}\n";
  let completed, cursor = require (read (Some cursor)) in
  check (list int) "completed appended row is read once" [2] completed;
  check int "no prefix replay after append" 2 !folded;
  let replacement = path ^ ".replacement" in
  Out_channel.with_open_bin replacement (fun output ->
    output_string output "{\"i\":3}\n");
  Unix.rename replacement path;
  (match read (Some cursor) with
   | Ok Dated_jsonl.Cursor_invalidated -> ()
   | Ok (Dated_jsonl.Appended _) | Error _ -> fail "replaced file retained its cursor");
  check int "invalidation happens before caller mutation" 2 !folded

let test_strict_incremental_rejects_replacement_during_read () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location = temp_store "dated_strict_replacement" in
  let dir = Dated_jsonl.Store.dir location in
  let store = Dated_jsonl.open_store location in
  write_dated_file dir "2026-01" "01" [ {|{"i":1}|} ];
  let path = Filename.concat dir "2026-01/01.jsonl" in
  let replacement = path ^ ".replacement" in
  let replace () =
    Out_channel.with_open_bin replacement (fun output ->
      output_string output "{\"i\":2}\n");
    Unix.rename replacement path
  in
  let observed = ref 0 in
  (match Dated_jsonl.fold_range_appended_result store ~since:"2026-01-01"
           ~until:"2026-01-01" ~cursor:None ~init:()
           ~f:(fun () _ -> incr observed; replace ()) with
   | Error (Dated_jsonl.Io_error { operation = Read_file; _ }) -> ()
   | Error _ | Ok _ -> fail "replacement during fold returned a reusable cursor");
  check int "mutation can precede the typed read error" 1 !observed;
  let result = Dated_jsonl.fold_range_appended_result store ~since:"2026-01-01"
      ~until:"2026-01-01" ~cursor:None ~init:[] ~f:(fun acc row -> json_i row :: acc) in
  (match result with
   | Ok (Dated_jsonl.Appended (rows, _)) -> check (list int) "new handle sees replacement" [2] rows
   | Ok Dated_jsonl.Cursor_invalidated | Error _ -> fail "fresh read of replacement failed")

let test_strict_single_file_reports_malformed_and_torn_rows () =
  let path = Filename.temp_file "dated_strict_single" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
    Out_channel.with_open_bin path (fun oc -> output_string oc "{\"i\":1}\nmalformed\n");
    let read () = Dated_jsonl.fold_file_appended_entries_result path ~cursor:None
      ~init:(0,0) ~f:(fun (parsed,malformed) -> function
        | Dated_jsonl.Parsed _ -> parsed+1,malformed
        | Dated_jsonl.Malformed_json _ -> parsed,malformed+1) in
    (match read () with
     | Ok (Dated_jsonl.Appended ((parsed,malformed),_)) ->
       check int "valid physical row reported" 1 parsed;
       check int "malformed evidence is not skipped" 1 malformed
     | Ok Dated_jsonl.Cursor_invalidated | Error _ -> fail "complete cold read failed");
    Out_channel.with_open_gen [Open_wronly;Open_append;Open_binary] 0o600 path
      (fun oc -> output_string oc "{\"i\":2");
    match read () with
    | Error (Dated_jsonl.Io_error {operation=Read_file;_}) -> ()
    | Error _ | Ok _ -> fail "torn authority row was silently skipped")

let test_complete_entries_read_waits_for_a_torn_row () =
  let path = Filename.temp_file "dated_complete_single" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
    Out_channel.with_open_bin path (fun oc -> output_string oc "{\"i\":1}\n{\"i\":2");
    let read cursor = Dated_jsonl.fold_file_appended_complete_entries_result path ~cursor
      ~init:[] ~f:(fun rows -> function
        | Dated_jsonl.Parsed row -> row :: rows
        | Dated_jsonl.Malformed_json _ -> fail "a complete row was reported malformed") in
    let require = function
      | Ok (Dated_jsonl.Appended (rows, cursor)) -> List.length rows, cursor
      | Ok Dated_jsonl.Cursor_invalidated -> fail "unexpected cursor invalidation"
      | Error error -> fail (Dated_jsonl.read_error_to_string error)
    in
    let before, cursor = require (read None) in
    check int "only the complete row is read" 1 before;
    let unchanged, cursor = require (read (Some cursor)) in
    check int "the torn row is still not read" 0 unchanged;
    Out_channel.with_open_gen [Open_wronly;Open_append;Open_binary] 0o600 path
      (fun oc -> output_string oc "}\n");
    let completed, _ = require (read (Some cursor)) in
    check int "the row is read once it is complete" 1 completed)

let test_strict_incremental_large_utf8_row_and_captured_extent () =
  let path = Filename.temp_file "dated_strict_large_utf8" ".jsonl" in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
    let text = String.concat "" (List.init 24000 (fun _ -> "한글")) in
    let first = `Assoc ["i", `Int 1; "text", `String text] in
    Out_channel.with_open_bin path (fun oc ->
      output_string oc (Yojson.Safe.to_string first);
      output_string oc "\n \t\r\nmalformed\r\n");
    let appended = ref false in
    let read cursor =
      Dated_jsonl.fold_file_appended_entries_result path ~cursor ~init:[]
        ~f:(fun rows row ->
          if not !appended then begin
            appended := true;
            Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0o600 path
              (fun oc -> output_string oc "{\"i\":2}\n")
          end;
          row :: rows)
    in
    let require = function
      | Ok (Dated_jsonl.Appended (rows, cursor)) -> List.rev rows, cursor
      | Ok Dated_jsonl.Cursor_invalidated -> fail "unexpected cursor invalidation"
      | Error error -> fail (Dated_jsonl.read_error_to_string error)
    in
    let rows, cursor = require (read None) in
    (match rows with
     | [Dated_jsonl.Parsed actual; Dated_jsonl.Malformed_json _] ->
       check bool "large UTF-8 row is preserved exactly" true (actual = first)
     | _ -> fail "captured read changed physical row order or included a later append");
    let rows, cursor = require (read (Some cursor)) in
    (match rows with
     | [Dated_jsonl.Parsed actual] -> check int "later append arrives once" 2 (json_i actual)
     | _ -> fail "incremental read lost or replayed rows");
    let rows, _ = require (read (Some cursor)) in
    check int "unchanged complete extent has no rows" 0 (List.length rows))

(* Listings that tolerate foreign entries read the newest month first by
   reversing this order, so a name that is not a month directory has to land
   before every month here and after every month there. *)
let test_compare_month_entries () =
  let entries = [ "2026-11"; "notes"; "2026-13"; "2025-12"; ".keep"; "2026-01"; "2026-00" ] in
  check (list string) "months by calendar, foreign names first and by name"
    [ ".keep"; "2026-00"; "2026-13"; "notes"; "2025-12"; "2026-01"; "2026-11" ]
    (List.sort Dated_jsonl.Layout.compare_month_entries entries);
  check (list string) "reversed, the newest month leads and foreign names trail"
    [ "2026-11"; "2026-01"; "2025-12"; "notes"; "2026-13"; "2026-00"; ".keep" ]
    (List.sort (fun a b -> Dated_jsonl.Layout.compare_month_entries b a) entries);
  check int "equal names compare equal" 0
    (Dated_jsonl.Layout.compare_month_entries "2026-11" "2026-11")

(* ── facts in a process that does not write the stores ──── *)

(* This executable never says [Fact_cell.keep_in_this_process]: it stands
   for a process that reads stores another process appends to, as the TUI does.
   Each [read_fact] is the strict read, so a row that reached the file
   without this process's [append] is the next answer.

   The store is one whose facts the lease holder keeps ([Store.facts]), so
   the only thing that keeps them out of memory here is that this process
   said nothing. A store that is read from the files in every process, as
   the audit store of the other tests is, would pin nothing. *)
let test_a_process_that_does_not_write_the_stores_keeps_no_fact () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let location =
    Dated_jsonl.Store.(
      keeper
        (root_of_masc_dir (tmpdir "dated_jsonl_reader_process"))
        ~keeper:"reader"
        Keeper.Turn_records)
  in
  check bool "the lease holder keeps this store's facts" true
    (match Dated_jsonl.Store.(facts (Keeper Keeper.Turn_records)) with
     | Dated_jsonl.Store.Kept_by_the_lease_holder -> true
     | Dated_jsonl.Store.Read_from_the_files -> false);
  let store = Dated_jsonl.open_store location in
  Dated_jsonl.append store (`Assoc [ "i", `Int 1 ]);
  let newest () =
    match Dated_jsonl.read_fact store Dated_jsonl.last_row with
    | Fact_cell.Read_not_kept (Some (Dated_jsonl.Parsed json)) ->
      Printf.sprintf "read row %d" (json_i json)
    | Fact_cell.Read_not_kept (Some (Dated_jsonl.Malformed_json _)) ->
      "read a row that is not JSON"
    | Fact_cell.Read_not_kept None -> "read no row"
    | Fact_cell.Held _ -> "held"
    | Fact_cell.Read_and_kept _ -> "read and kept"
    | Fact_cell.Read_failed error -> "failed: " ^ Dated_jsonl.read_error_to_string error
  in
  check string "the files are read" "read row 1" (newest ());
  check string "and read again: nothing was kept" "read row 1" (newest ());
  let day_file =
    match Dated_jsonl.month_dir_paths_newest_first_result store with
    | Ok (month :: _) ->
      (match Dated_jsonl.day_file_paths_newest_first_result month with
       | Ok (day_file :: _) -> day_file
       | Ok [] | Error _ -> fail "the store has no day file")
    | Ok [] | Error _ -> fail "the store has no month directory"
  in
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 day_file
    (fun channel -> output_string channel "{\"i\":2}\n");
  check string "a row another process appended is the next answer" "read row 2" (newest ());
  (* An append of this process does not start the keeping either. *)
  Dated_jsonl.append store (`Assoc [ "i", `Int 3 ]);
  check string "after an append of this process" "read row 3" (newest ())

let test_strict_dir_cache_hit_invalidation_and_symlink_rejection () =
  let root = tmpdir "dated_jsonl_strict_dir_cache" in
  let loc =
    Dated_jsonl.Store.(
      keeper (root_of_masc_dir root) ~keeper:"strict-dir-cache" Keeper.Turn_records)
  in
  let store = Dated_jsonl.open_store loc in
  let base = Dated_jsonl.base_dir store in
  let m1 = Filename.concat base "2026-10" in
  let m2 = Filename.concat base "2026-11" in
  Fs_compat.mkdir_p m1;
  Fs_compat.mkdir_p m2;
  Out_channel.with_open_bin (Filename.concat m1 "01.jsonl") (fun oc ->
    output_string oc "{\"i\":1}\n");
  Out_channel.with_open_bin (Filename.concat m2 "01.jsonl") (fun oc ->
    output_string oc "{\"i\":2}\n");
  Dated_jsonl.directories_removed ();
  Unix.sleepf 0.08;
  let hits_before = Dated_jsonl.For_testing.strict_dir_cache_hits () in
  let months1 = Result.get_ok (Dated_jsonl.month_dir_paths_newest_first_result store) in
  let days1 = Result.get_ok (Dated_jsonl.day_file_paths_newest_first_result m2) in
  check (list string) "cold month listing" [ m2; m1 ] months1;
  check (list string) "cold day listing" [ Filename.concat m2 "01.jsonl" ] days1;
  check int "cold calls populate without hit" hits_before
    (Dated_jsonl.For_testing.strict_dir_cache_hits ());
  let months2 = Result.get_ok (Dated_jsonl.month_dir_paths_newest_first_result store) in
  let days2 = Result.get_ok (Dated_jsonl.day_file_paths_newest_first_result m2) in
  check (list string) "warm month listing matches" months1 months2;
  check (list string) "warm day listing matches" days1 days2;
  check int "both strict listings served from cache" (hits_before + 2)
    (Dated_jsonl.For_testing.strict_dir_cache_hits ());
  (* Mutating the month directory immediately invalidates its cached entry. *)
  let day2 = Filename.concat m2 "02.jsonl" in
  Out_channel.with_open_bin day2 (fun oc -> output_string oc "{\"i\":3}\n");
  let hits_before_mut = Dated_jsonl.For_testing.strict_dir_cache_hits () in
  let days3 = Result.get_ok (Dated_jsonl.day_file_paths_newest_first_result m2) in
  check (list string) "new day file visible immediately"
    [ day2; Filename.concat m2 "01.jsonl" ] days3;
  check int "mutated dir did not serve stale cache hit" hits_before_mut
    (Dated_jsonl.For_testing.strict_dir_cache_hits ());
  (* Replacing a cached month directory with a symlink fails closed via lstat. *)
  let symlink_target = tmpdir "dated_jsonl_symlink_target" in
  Fs_compat.remove_tree m1;
  Unix.symlink symlink_target m1;
  (match Dated_jsonl.day_file_paths_newest_first_result m1 with
   | Error (Dated_jsonl.Non_regular_file { kind = Dated_jsonl.Symbolic_link; _ }) -> ()
   | Error other ->
     fail ("expected Symbolic_link error, got: " ^ Dated_jsonl.read_error_to_string other)
   | Ok _ -> fail "symlinked month directory must be rejected even after dir cache warm");
  (* [directories_removed] clears strict dir cache entries as well. *)
  Unix.sleepf 0.08;
  ignore (Result.get_ok (Dated_jsonl.day_file_paths_newest_first_result m2));
  let hits_after_rewarm = Dated_jsonl.For_testing.strict_dir_cache_hits () in
  Dated_jsonl.directories_removed ();
  ignore (Result.get_ok (Dated_jsonl.day_file_paths_newest_first_result m2));
  check int "directories_removed forces fresh readdir" hits_after_rewarm
    (Dated_jsonl.For_testing.strict_dir_cache_hits ());
  ignore (Result.get_ok (Dated_jsonl.day_file_paths_newest_first_result m2));
  check int "repopulated after clear hits again" (hits_after_rewarm + 1)
    (Dated_jsonl.For_testing.strict_dir_cache_hits ())

let () =
  run "Dated_jsonl"
    [
      ( "append",
        [
          test_case "strict single file reports malformed and torn evidence" `Quick
            test_strict_single_file_reports_malformed_and_torn_rows;
          test_case "complete-entries read waits for a torn row" `Quick
            test_complete_entries_read_waits_for_a_torn_row;
          test_case "large UTF-8 row preserves captured extent" `Quick
            test_strict_incremental_large_utf8_row_and_captured_extent;
          test_case "creates dated file" `Quick test_append_creates_dated_file;
          test_case "appends after its directory was removed" `Quick
            test_append_after_the_directory_was_removed;
          test_case "append reports its commit point" `Quick
            test_notifying_commit_reports_durable_row;
        ] );
      ( "append_rotating",
        [
          test_case "rotates the full current file at the cap" `Quick
            test_append_rotating_rotates_at_cap;
          test_case "range reads cross rotated segments" `Quick
            test_append_rotating_range_reads_cross_segments;
          test_case "rotation reports committed rows before later failures" `Quick
            test_append_rotating_reports_commit_before_failure;
          test_case "byte budget sheds the oldest segment first" `Quick
            test_append_rotating_ring_prunes_oldest_segment;
          test_case "oversized single row lands in an empty file" `Quick
            test_append_rotating_oversized_row_lands_in_empty_current;
          test_case "rotation sequence survives a reopen" `Quick
            test_append_rotating_sequence_survives_restart;
        ] );
      ( "read_recent",
        [
          test_case "returns newest N chronological" `Quick test_read_recent;
          test_case "returns 0 for n=0" `Quick test_read_recent_zero;
          test_case "returns all when n > count" `Quick test_read_recent_more_than_exists;
          test_case "skips malformed rows" `Quick
            test_read_recent_skips_malformed_lines;
          test_case "strict read counts malformed physical row" `Quick
            test_read_recent_result_counts_malformed_physical_row;
          test_case "strict raw rows preserve physical source" `Quick
            test_read_recent_lines_result_preserves_physical_source;
          test_case "strict offset counts malformed physical row" `Quick
            test_read_recent_result_offset_counts_malformed_physical_row;
          test_case "strict read rejects negative offset" `Quick
            test_read_recent_result_rejects_negative_offset;
          test_case "strict missing store is empty" `Quick
            test_read_recent_result_missing_store_is_empty;
          test_case "strict read rejects base file" `Quick
            test_read_recent_result_rejects_base_file;
          test_case "strict read rejects month file" `Quick
            test_read_recent_result_rejects_month_file;
          test_case "strict read rejects month symlink" `Quick
            test_read_recent_result_rejects_month_symlink;
          test_case "strict read rejects day symlink" `Quick
            test_read_recent_result_rejects_day_symlink;
          test_case "strict read rejects base symlink" `Quick
            test_read_recent_result_rejects_base_symlink;
          test_case "strict read rejects invalid layout" `Quick
            test_read_recent_result_rejects_invalid_layout;
          test_case "strict read skips dot entries" `Quick
            test_read_recent_result_skips_dot_entries;
          test_case "strict reads pass over the ledger's read index" `Quick
            test_strict_reads_pass_over_the_ledgers_read_index;
          test_case "the ledger's summary keeps its answer beside the read index" `Quick
            test_the_ledgers_summary_keeps_its_answer_beside_the_read_index;
          test_case "a side file name fails the read of another store" `Quick
            test_a_side_file_name_fails_the_read_of_another_store;
          test_case "the ledger still fails on what it did not declare" `Quick
            test_the_ledger_still_fails_on_what_it_did_not_declare;
          test_case "strict read accepts leap day" `Quick
            test_read_recent_result_accepts_leap_day;
          test_case "strict read rejects FIFO without blocking" `Quick
            test_read_recent_result_rejects_fifo_without_blocking;
          test_case "strict read spans months and physical offset" `Quick
            test_read_recent_result_spans_months_and_physical_offset;
          test_case "strict read keeps unterminated tail row" `Quick
            test_read_recent_result_keeps_unterminated_tail_row;
          test_case "strict latest scan crosses chunks" `Quick
            test_find_latest_entry_result_scans_backwards_across_chunks;
          test_case "a backwards scan visits every line once, newest first" `Quick
            test_a_backwards_scan_visits_every_line_once_newest_first;
          test_case "a long row is copied once, not once per read" `Quick
            test_a_long_row_is_copied_once_not_once_per_read;
          test_case "drops partial chunk prefix" `Quick test_load_tail_lines_drops_partial_chunk_prefix;
          test_case "matches the pre-rewrite reference" `Quick
            test_load_tail_lines_matches_reference;
          test_case "missing tail is empty" `Quick
            test_load_tail_lines_missing_file_is_empty;
          test_case "counts nonempty tail rows exactly" `Quick
            test_load_tail_lines_counts_nonempty_rows_exactly;
          test_case "vertical tab is a physical tail row" `Quick
            test_load_tail_lines_counts_vertical_tab_as_physical_row;
          test_case "keeps first data row after blank partial prefix" `Quick
            test_load_tail_lines_keeps_first_data_after_blank_prefix;
          test_case "keeps first row when full file spans chunks" `Quick
            test_load_tail_lines_keeps_first_when_full_file_spans_chunks;
        ] );
      ( "filter_map_recent",
        [
          test_case "chronological across day files" `Quick
            test_filter_map_recent_is_chronological_across_day_files;
          test_case "n bounds rows read not rows kept" `Quick
            test_filter_map_recent_limit_counts_rows_read_not_rows_kept;
          test_case "offset skips newest rows" `Quick
            test_filter_map_recent_offset_skips_newest_rows;
          test_case "skips malformed rows" `Quick
            test_filter_map_recent_skips_malformed_rows;
          test_case "projection is called newest first" `Quick
            test_filter_map_recent_calls_the_projection_newest_first;
          test_case "callback failure is not swallowed" `Quick
            test_filter_map_recent_does_not_swallow_callback_failure;
        ] );
      ( "recent_view",
        [
          test_case "joint count and recent view follow external changes" `Quick
            test_count_and_recent_view_follow_external_changes;
          test_case "joint count and recent preserve listing failure fallback" `Quick
            test_count_and_recent_view_preserve_listing_failure_fallback;
          test_case "joint count keeps hidden JSONL across fallback" `Quick
            test_count_and_recent_view_keep_hidden_jsonl_counts_across_fallback;
          test_case "reads like filter_map_recent" `Quick
            test_recent_view_reads_like_filter_map_recent;
          test_case "keeps the answer while files hold" `Quick
            test_recent_view_keeps_the_answer_while_files_hold;
          test_case "reads an appended row" `Quick
            test_recent_view_reads_an_appended_row;
          test_case "reads a new day file" `Quick
            test_recent_view_reads_a_new_day_file;
          test_case "drops a removed day file" `Quick
            test_recent_view_drops_a_removed_day_file;
          test_case "reads the first file of an empty store" `Quick
            test_recent_view_reads_the_first_file_of_an_empty_store;
          test_case "keeps nothing when a listed month is gone by its read" `Quick
            test_recent_view_keeps_nothing_when_a_listed_month_is_gone_by_its_read;
          test_case "reads a file replaced with the same size" `Quick
            test_recent_view_reads_a_file_replaced_with_the_same_size;
          test_case "keeps one answer per store" `Quick
            test_recent_view_keeps_one_answer_per_store;
          test_case "strict dir cache hits, invalidates on mutation, and rejects symlinks" `Quick
            test_strict_dir_cache_hit_invalidation_and_symlink_rejection;
        ] );
      ( "collect_matching",
        [ test_case "n counts selected rows" `Quick
            test_collect_matching_counts_selected_rows;
          test_case "range skips out-of-range files" `Quick
            test_collect_matching_range_skips_out_of_range_files;
          test_case "reverse scan keeps day-file allocation bounded" `Quick
            test_collect_matching_stops_without_loading_the_day;
          test_case "retention may remove a later file during the scan" `Quick
            test_collect_matching_skips_a_retained_file_pruned_mid_scan;
        ] );
      ( "read_recent_lines",
        [
          test_case "returns raw strings" `Quick test_read_recent_lines;
          test_case "counts non-empty rows across files" `Quick test_count_entries;
        ] );
      ( "read_range",
        [
          test_case "strict incremental reads keep complete-line boundaries" `Quick
            test_strict_incremental_read_keeps_complete_line_boundaries;
          test_case "strict incremental reads reject mid-read replacement" `Quick
            test_strict_incremental_rejects_replacement_during_read;
          test_case "today range non-empty" `Quick test_read_range;
          test_case "fold_range_appended sees only new rows" `Quick
            test_fold_range_appended_sees_only_new_rows;
          test_case "selected days share the directory observation" `Quick
            test_observed_paths_follow_requested_dates;
          test_case "numeric segment selection across leap day" `Quick
            test_range_selects_valid_segments_in_numeric_order;
          test_case "range_day_file_paths matches iter_range" `Quick
            test_range_day_file_paths_matches_iter_range;
          test_case "malformed dates safe" `Quick test_read_range_malformed;
          test_case "range_recent returns newest n in window" `Quick test_read_range_recent;
          test_case "iter_all chronological" `Quick
            test_iter_all_chronological_skips_malformed;
          test_case "strict entry iteration continues after malformed" `Quick
            test_iter_all_entries_result_continues_after_malformed;
          test_case "strict entry iteration surfaces typed I/O" `Quick
            test_iter_all_entries_result_surfaces_typed_io_error;
          test_case "path-aware trace read rejects a concurrent rotation" `Quick
            test_iter_all_entries_with_path_rejects_rotation;
          test_case "a captured extent belongs to its original physical file" `Quick
            test_snapshot_file_reads_only_observed_identity_and_extent;
          test_case "strict range reads only requested days" `Quick
            test_iter_range_entries_result_reads_only_requested_days;
          test_case "committed range keeps line numbers and waits for a newline" `Quick
            test_committed_range_tail_and_lines;
          test_case "window retry uses the operation" `Quick test_window_read_error_policy;
          test_case "strict range rejects invalid range" `Quick
            test_iter_range_entries_result_rejects_invalid_range;
          test_case "iter_range chronological" `Quick test_iter_range_chronological;
        ] );
      ( "prune",
        [
          test_case "removes old files" `Quick test_prune;
          test_case "zero days safe" `Quick test_prune_zero_days;
          test_case "counts only removed files" `Quick
            test_prune_counts_only_removed_files;
          test_case "leaves the fiber free" `Quick
            test_prune_leaves_the_fiber_free;
          test_case "boundary follows the writer layout" `Quick
            test_prune_boundary_follows_the_writer_layout;
          test_case "cutoff day itself is kept" `Quick
            test_prune_keeps_the_cutoff_day_itself;
          test_case "max bytes prunes oldest completed day-files" `Quick
            test_max_bytes_prunes_oldest_completed_day_files;
          test_case "max bytes preserves current day-file" `Quick
            test_max_bytes_preserves_current_day_file;
        ] );
      ( "concurrent",
        [
          test_case "concurrent append" `Quick test_concurrent_append;
        ] );
      ( "empty",
        [
          test_case "empty store" `Quick test_empty_store;
        ] );
      ( "facts",
        [
          test_case "a process that does not write the stores keeps no fact" `Quick
            test_a_process_that_does_not_write_the_stores_keeps_no_fact;
        ] );
      ( "layout",
        [
          test_case "month entries sort oldest first, foreign names before them" `Quick
            test_compare_month_entries;
        ] );
    ]
