(** [Dated_jsonl.count_entries] incremental per-file cache tests.

    The boundary-keyed cache replaced the RFC-0162 §3.2 TTL layer:
    [count_entries] is exact (no staleness window) and O(appended bytes)
    per call. The contract is:
      - growth behind the cache is visible on the very next call
      - only '\n'-terminated lines are counted; [count_entries_uncached]
        also counts a trailing unterminated line
      - [reset_count_cache_for_testing] clears per-file state *)

open Alcotest

let counter = ref 0

let tmpdir prefix =
  incr counter;
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "%s_%d_%d_%.0f"
         prefix
         !counter
         (Unix.getpid ())
         (Unix.gettimeofday ()))
  in
  Unix.mkdir dir 0o755;
  dir
;;


(* Every store here is a listed store under a fresh temporary root. The
   store's directory is [Dated_jsonl.Store.dir location]; it exists, as the
   temporary directory did before. *)
let store_under root = Dated_jsonl.Store.(at (root_of_masc_dir root) Root.Audit)

let temp_store prefix =
  let location = store_under (tmpdir prefix) in
  Fs_compat.mkdir_p (Dated_jsonl.Store.dir location);
  location

let write_jsonl_line path line =
  let dir = Filename.dirname path in
  if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
  let oc =
    open_out_gen [ Open_append; Open_creat; Open_wronly ] 0o644 path
  in
  output_string oc (line ^ "\n");
  close_out oc
;;

let write_raw path content =
  let dir = Filename.dirname path in
  if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
  let oc =
    open_out_gen [ Open_append; Open_creat; Open_wronly ] 0o644 path
  in
  output_string oc content;
  close_out oc
;;

let today_day_path base_dir =
  let tm = Unix.gmtime (Unix.gettimeofday ()) in
  let month_dir =
    Printf.sprintf "%04d-%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1)
  in
  let day_file = Printf.sprintf "%02d.jsonl" tm.Unix.tm_mday in
  Filename.concat (Filename.concat base_dir month_dir) day_file
;;

(* Seed a Dated_jsonl store with [n] records on a single day so we
   have a deterministic count_entries baseline. *)
let seed_store base_dir n =
  let path = today_day_path base_dir in
  for i = 1 to n do
    write_jsonl_line path (Printf.sprintf "{\"seq\":%d}" i)
  done
;;

let test_growth_is_visible_immediately () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_incr_growth" in
  let base = Dated_jsonl.Store.dir location in
  seed_store base 10;
  let t = Dated_jsonl.open_store location in
  check int "first call counts 10" 10 (Dated_jsonl.count_entries t);
  (* Append behind the populated cache: the incremental scan must pick the
     delta up on the very next call — no TTL staleness window exists. *)
  seed_store base 5;
  check int "growth visible on next call" 15 (Dated_jsonl.count_entries t);
  check
    int
    "cached count equals uncached"
    (Dated_jsonl.count_entries_uncached t)
    (Dated_jsonl.count_entries t)
;;

let test_unterminated_trailing_line () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_incr_partial" in
  let base = Dated_jsonl.Store.dir location in
  seed_store base 2;
  let path = today_day_path base in
  (* Simulate a writer that flushed half a line: no trailing newline. *)
  write_raw path "{\"seq\":3";
  let t = Dated_jsonl.open_store location in
  check int "partial line not counted" 2 (Dated_jsonl.count_entries t);
  check int "uncached counts the partial tail" 3 (Dated_jsonl.count_entries_uncached t);
  (* Writer completes the line: both paths agree again. *)
  write_raw path "}\n";
  check int "completed line now counted" 3 (Dated_jsonl.count_entries t);
  check int "uncached agrees" 3 (Dated_jsonl.count_entries_uncached t)
;;

let test_shrunk_file_rescans () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_incr_shrink" in
  let base = Dated_jsonl.Store.dir location in
  seed_store base 6;
  let t = Dated_jsonl.open_store location in
  check int "baseline 6" 6 (Dated_jsonl.count_entries t);
  (* Rewrite the day-file smaller (prune/rotation shape): the cached
     boundary now exceeds the file size, forcing a full rescan. *)
  let path = today_day_path base in
  Sys.remove path;
  write_jsonl_line path "{\"seq\":1}";
  write_jsonl_line path "{\"seq\":2}";
  check int "shrunk file rescanned from zero" 2 (Dated_jsonl.count_entries t)
;;

let test_directory_recreation_forgets_old_file_identity () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_incr_recreated" in
  let base = Dated_jsonl.Store.dir location in
  seed_store base 2;
  let t = Dated_jsonl.open_store location in
  check int "old file counts 2" 2 (Dated_jsonl.count_entries t);
  Dated_jsonl.prepare_for_directory_removal t;
  Fs_compat.remove_tree base;
  Dated_jsonl.append
    t
    (`Assoc
      [ "payload", `String "new file is larger than the old cached byte boundary" ]);
  check
    int
    "recreated file count starts from zero"
    (Dated_jsonl.count_entries_uncached t)
    (Dated_jsonl.count_entries t);
  check int "recreated file counts 1" 1 (Dated_jsonl.count_entries t)
;;

let test_reset_clears_cache () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_incr_reset" in
  let base = Dated_jsonl.Store.dir location in
  seed_store base 3;
  let t = Dated_jsonl.open_store location in
  let _ = Dated_jsonl.count_entries t in
  seed_store base 2;
  Dated_jsonl.reset_count_cache_for_testing ();
  let after_reset = Dated_jsonl.count_entries t in
  check int "post-reset count reflects all 5 records" 5 after_reset
;;

let test_distinct_stores_have_independent_caches () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let base_a_location = temp_store "count_incr_a" in
  let base_a = Dated_jsonl.Store.dir base_a_location in
  let base_b_location = temp_store "count_incr_b" in
  let base_b = Dated_jsonl.Store.dir base_b_location in
  seed_store base_a 4;
  seed_store base_b 7;
  let ta = Dated_jsonl.open_store base_a_location in
  let tb = Dated_jsonl.open_store base_b_location in
  check int "store a counts 4" 4 (Dated_jsonl.count_entries ta);
  check int "store b counts 7 (no cross-key contamination)" 7 (Dated_jsonl.count_entries tb)
;;

let write_to_day base ~ym ~day n =
  let path =
    Filename.concat (Filename.concat base ym) (Printf.sprintf "%s.jsonl" day)
  in
  for i = 1 to n do
    write_jsonl_line path (Printf.sprintf "{\"seq\":%d}" i)
  done
;;

(* The per-file cache must produce the same total as a full uncached scan
   across many day-files — the realistic store shape it optimises — and a
   grown file must be reflected without any cache reset. *)
let test_per_file_cache_matches_uncached_across_days () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_incr_perfile" in
  let base = Dated_jsonl.Store.dir location in
  write_to_day base ~ym:"2026-05" ~day:"01" 4;
  write_to_day base ~ym:"2026-05" ~day:"02" 3;
  write_to_day base ~ym:"2026-06" ~day:"09" 2;
  let t = Dated_jsonl.open_store location in
  check
    int
    "multi-day cached count equals uncached"
    (Dated_jsonl.count_entries_uncached t)
    (Dated_jsonl.count_entries t);
  check int "multi-day total is 9" 9 (Dated_jsonl.count_entries t);
  write_to_day base ~ym:"2026-06" ~day:"09" 6;
  check
    int
    "after growth, cached count equals uncached without reset"
    (Dated_jsonl.count_entries_uncached t)
    (Dated_jsonl.count_entries t);
  check int "after growth total is 15" 15 (Dated_jsonl.count_entries t)
;;


(* The cache was process-memory only, so a restart re-counted every retained
   line of every dated store. Measured 2026-08-29: 24 bootstraps that day, and
   23 of 28 telemetry_summary "heavy refresh" warnings inside five minutes of
   one, worst 225.70s / 5,704MB. Persisting it makes a restart resume the
   incremental read. [reset_count_cache_for_testing] stands in for the
   restart: it is exactly the state a fresh process has. *)
let test_saved_cache_survives_a_restart () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_cache_persist" in
  let base = Dated_jsonl.Store.dir location in
  seed_store base 12;
  let t = Dated_jsonl.open_store location in
  check int "warm count" 12 (Dated_jsonl.count_entries t);
  let cache_file = Filename.concat (tmpdir "count_cache_file") "counts.json" in
  (match Dated_jsonl.save_count_cache ~path:cache_file with
   | Ok () -> ()
   | Error detail -> failf "save failed: %s" detail);
  Dated_jsonl.reset_count_cache_for_testing ();
  (match Dated_jsonl.load_count_cache ~path:cache_file with
   | Ok rows -> check bool "at least the seeded file was restored" true (rows >= 1)
   | Error detail -> failf "load failed: %s" detail);
  check int "the restored count is the same count" 12 (Dated_jsonl.count_entries t)
;;

let replace_saved_count path ~expected ~count =
  let module Json = Yojson.Safe in
  let update_field = function
    | "count", `Int actual when actual = expected -> "count", `Int count
    | "count", _ -> fail "unexpected saved count"
    | field -> field
  in
  let edited =
    match Json.from_file path with
    | `Assoc fields ->
      (match List.assoc_opt "rows" fields with
       | Some (`List [ `Assoc row ]) when List.mem_assoc "count" row ->
         let rows = `List [ `Assoc (List.map update_field row) ] in
         `Assoc (("rows", rows) :: List.remove_assoc "rows" fields)
       | _ -> fail "expected one saved count row")
    | _ -> fail "expected a versioned count cache"
  in
  Json.to_file path edited
;;

(* Growth after a restart requires a fresh count even if the device and
   inode numbers still match. An unrelated file can reuse those numbers. *)
let test_a_restored_entry_still_sees_growth () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_cache_growth" in
  let base = Dated_jsonl.Store.dir location in
  seed_store base 4;
  let t = Dated_jsonl.open_store location in
  check int "warm count" 4 (Dated_jsonl.count_entries t);
  let cache_file = Filename.concat (tmpdir "count_cache_file2") "counts.json" in
  (match Dated_jsonl.save_count_cache ~path:cache_file with
   | Ok () -> () | Error detail -> failf "save failed: %s" detail);
  replace_saved_count cache_file ~expected:4 ~count:4242;
  Dated_jsonl.reset_count_cache_for_testing ();
  seed_store base 3;
  (match Dated_jsonl.load_count_cache ~path:cache_file with
   | Ok _ -> () | Error detail -> failf "load failed: %s" detail);
  check int "growth behind a restored boundary is counted" 7
    (Dated_jsonl.count_entries t);
  check int "and it agrees with an uncached count"
    (Dated_jsonl.count_entries_uncached t)
    (Dated_jsonl.count_entries t)
;;

(* A restored boundary past the file's current size is the shrink case, which
   the existing rescan path already handles. It must not survive as a count. *)
let test_a_restored_entry_rescans_a_shrunk_file () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_cache_shrink" in
  let base = Dated_jsonl.Store.dir location in
  seed_store base 9;
  let t = Dated_jsonl.open_store location in
  check int "warm count" 9 (Dated_jsonl.count_entries t);
  let cache_file = Filename.concat (tmpdir "count_cache_file3") "counts.json" in
  (match Dated_jsonl.save_count_cache ~path:cache_file with
   | Ok () -> () | Error detail -> failf "save failed: %s" detail);
  Dated_jsonl.reset_count_cache_for_testing ();
  let path = today_day_path base in
  let oc = open_out path in
  output_string oc "{\"seq\":1}\n";
  close_out oc;
  (match Dated_jsonl.load_count_cache ~path:cache_file with
   | Ok _ -> () | Error detail -> failf "load failed: %s" detail);
  check int "a shrunk file is rescanned, not trusted" 1
    (Dated_jsonl.count_entries t)
;;

(* Absent and unreadable cache files are the cold-start path, which is
   correct -- just slower. Neither may fail a count. *)
let test_missing_and_corrupt_cache_files_are_survivable () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_cache_absent" in
  let base = Dated_jsonl.Store.dir location in
  seed_store base 5;
  let t = Dated_jsonl.open_store location in
  let missing = Filename.concat (tmpdir "count_cache_file4") "absent.json" in
  (match Dated_jsonl.load_count_cache ~path:missing with
   | Ok rows -> check int "a missing cache restores nothing" 0 rows
   | Error detail -> failf "a missing cache must not be an error: %s" detail);
  check int "and the count is still exact" 5 (Dated_jsonl.count_entries t);
  let corrupt = Filename.concat (tmpdir "count_cache_file5") "corrupt.json" in
  write_raw corrupt "{not json";
  (match Dated_jsonl.load_count_cache ~path:corrupt with
   | Ok _ -> fail "a corrupt cache must report the failure"
   | Error _ -> ());
  Dated_jsonl.reset_count_cache_for_testing ();
  check int "a corrupt cache leaves counting correct" 5
    (Dated_jsonl.count_entries t)
;;


(* The three tests above would pass even if [load_count_cache] installed
   nothing: recounting from scratch returns the same number. This one pins
   that the restored entry is actually consumed. The saved count is edited to
   a value the file cannot produce while its boundary is left alone, so a
   count that still matches the file proves the load did nothing. This is also
   the honest shape of the cache's risk: a boundary that matches is trusted,
   so a mismatch in the real file observation must force a fresh count. *)
let test_a_restored_entry_is_actually_used () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_cache_consumed" in
  let base = Dated_jsonl.Store.dir location in
  seed_store base 6;
  let t = Dated_jsonl.open_store location in
  check int "warm count" 6 (Dated_jsonl.count_entries t);
  let cache_file = Filename.concat (tmpdir "count_cache_file6") "counts.json" in
  (match Dated_jsonl.save_count_cache ~path:cache_file with
   | Ok () -> () | Error detail -> failf "save failed: %s" detail);
  replace_saved_count cache_file ~expected:6 ~count:4242;
  Dated_jsonl.reset_count_cache_for_testing ();
  (match Dated_jsonl.load_count_cache ~path:cache_file with
   | Ok _ -> () | Error detail -> failf "load failed: %s" detail);
  check int "the restored row is the one that answers" 4242
    (Dated_jsonl.count_entries t)
;;

(* Create the replacement while the current file still owns its inode.
   A later replacement may reuse the number of an older, removed file. *)
let replace_via_rename path content =
  let dir = Filename.dirname path in
  if not (Sys.file_exists dir) then Unix.mkdir dir 0o755;
  let tmp = path ^ ".replace-tmp" in
  let oc = open_out_gen [ Open_wronly; Open_creat; Open_trunc ] 0o644 tmp in
  output_string oc content;
  close_out oc;
  Sys.rename tmp path
;;

let test_replaced_file_same_or_larger_size_rescans () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_cache_replace_identity" in
  let base = Dated_jsonl.Store.dir location in
  let path = today_day_path base in
  let three_rows_24b = "{\"s\":1}\n{\"s\":2}\n{\"s\":3}\n" in
  check int "fixture is 24 bytes" 24 (String.length three_rows_24b);
  replace_via_rename path three_rows_24b;
  let t = Dated_jsonl.open_store location in
  check int "initial three rows" 3 (Dated_jsonl.count_entries t);
  let one_row_24b = "{\"aaaaaaaaaaaaaaaaa\":1}\n" in
  check int "replacement is also 24 bytes" 24 (String.length one_row_24b);
  replace_via_rename path one_row_24b;
  check int "same-size replaced file rescans to 1" 1 (Dated_jsonl.count_entries t);
  check int "matches uncached after same-size replace"
    (Dated_jsonl.count_entries_uncached t) (Dated_jsonl.count_entries t);
  let two_rows_42b = "{\"aaaaaaaaaaaaa\":1}\n{\"aaaaaaaaaaaaa\":2}\n" in
  check bool "larger replacement exceeds 24 bytes" true (String.length two_rows_42b > 24);
  replace_via_rename path two_rows_42b;
  check int "larger replaced file rescans to 2 (not 5)" 2 (Dated_jsonl.count_entries t);
  check int "matches uncached after larger replace"
    (Dated_jsonl.count_entries_uncached t) (Dated_jsonl.count_entries t)
;;

let test_count_cache_tracks_the_file_read () =
  let location = temp_store "dated_jsonl_count_replace" in
  let store = Dated_jsonl.open_store location in
  let dir = Dated_jsonl.Store.dir location in
  let path = today_day_path dir in
  let replace = replace_via_rename path in
  let check_replacement ~before ~after contents =
    let old_size = (Unix.stat path).Unix.st_size in
    check int "observed file's count" before
      (Dated_jsonl.For_testing.count_entries_after_read store ~after_read:(fun () ->
         replace contents;
         check int "same-size replacement" old_size (Unix.stat path).Unix.st_size));
    check int "current file's count" after (Dated_jsonl.count_entries store);
    check int "warm cache still describes the current file" after
      (Dated_jsonl.count_entries store)
  in
  replace "123\n\n";
  check_replacement ~before:1 ~after:2 "1\n22\n";
  write_raw path "3\n";
  check_replacement ~before:3 ~after:1 "123456\n"
;;

let test_two_rotations_keep_count_available () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_cache_two_rotations" in
  let path = today_day_path (Dated_jsonl.Store.dir location) in
  let store = Dated_jsonl.open_store location in
  let multi_chunk row =
    String.concat "" (List.init 1100 (fun _ -> String.make 1024 row ^ "\n"))
  in
  replace_via_rename path (multi_chunk '1');
  let replacements = ref [ multi_chunk '2'; "1\n22\n" ] in
  let scan ~path ~from =
    let ran = ref false in
    Fs_compat.fold_appended_lines_observed ~path ~from ~init:0
      ~f:(fun count _ ->
        if not !ran then (
          ran := true;
          match !replacements with
          | [] -> fail "unexpected third chunked scan"
          | next :: remaining ->
            replacements := remaining;
            replace_via_rename path next);
        count + 1)
  in
  check int "counts the single-descriptor snapshot after both rotations" 2
    (Dated_jsonl.For_testing.count_entries_with_scan store ~scan);
  check (list string) "both rotations happened" [] !replacements;
  let rescanned = ref false in
  check int "ordinary scan counts the settled file" 2
    (Dated_jsonl.For_testing.count_entries_after_read store
       ~after_read:(fun () -> rescanned := true));
  check bool "unstable read did not publish cache state" true !rescanned
;;

let test_restored_cache_rescans_replaced_file_identity () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_cache_restored_identity" in
  let base = Dated_jsonl.Store.dir location in
  let path = today_day_path base in
  replace_via_rename path "{\"s\":1}\n{\"s\":2}\n{\"s\":3}\n";
  let t = Dated_jsonl.open_store location in
  check int "warm count" 3 (Dated_jsonl.count_entries t);
  let cache_file = Filename.concat (tmpdir "count_cache_file7") "counts.json" in
  (match Dated_jsonl.save_count_cache ~path:cache_file with
   | Ok () -> () | Error detail -> failf "save failed: %s" detail);
  Dated_jsonl.reset_count_cache_for_testing ();
  replace_via_rename path "{\"aaaaaaaaaaaaaaaaa\":1}\n";
  (match Dated_jsonl.load_count_cache ~path:cache_file with
   | Ok _ -> () | Error detail -> failf "load failed: %s" detail);
  check int "restored cache rejects replaced same-size file" 1 (Dated_jsonl.count_entries t);
  replace_via_rename path "{\"aaaaaaaaaaaaa\":1}\n{\"aaaaaaaaaaaaa\":2}\n";
  Dated_jsonl.reset_count_cache_for_testing ();
  (match Dated_jsonl.load_count_cache ~path:cache_file with
   | Ok _ -> () | Error detail -> failf "load failed: %s" detail);
  check int "restored cache rejects replaced larger file" 2 (Dated_jsonl.count_entries t)
;;

let test_unversioned_cache_rows_are_ignored () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_cache_legacy" in
  let base = Dated_jsonl.Store.dir location in
  let path = today_day_path base in
  replace_via_rename path "{\"s\":1}\n";
  let cache_file = Filename.concat (tmpdir "count_cache_file8") "counts.json" in
  let st = Unix.stat path in
  let legacy_json =
    `List
      [ `Assoc
          [ "path", `String path
          ; "dev", `Int st.Unix.st_dev
          ; "ino", `Int st.Unix.st_ino
          ; "boundary", `Int st.Unix.st_size
          ; "count", `Int 99
          ]
      ]
  in
  Out_channel.with_open_bin cache_file (fun channel ->
    output_string channel (Yojson.Safe.to_string legacy_json));
  (match Dated_jsonl.load_count_cache ~path:cache_file with
   | Ok loaded -> check int "unversioned cache ignored" 0 loaded
   | Error detail -> failf "load failed: %s" detail);
  let t = Dated_jsonl.open_store location in
  check int "count matches actual file" 1 (Dated_jsonl.count_entries t)
;;

let test_prepare_for_directory_removal_evicts_older_day_files () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_cache_evict_all_days" in
  let base = Dated_jsonl.Store.dir location in
  let older_path = Filename.concat (Filename.concat base "2026-05") "01.jsonl" in
  replace_via_rename older_path "{\"s\":1}\n{\"s\":2}\n{\"s\":3}\n";
  seed_store base 2;
  let t = Dated_jsonl.open_store location in
  check int "warm count across older + today" 5 (Dated_jsonl.count_entries t);
  Dated_jsonl.prepare_for_directory_removal t;
  (* Truncate and overwrite the older day file in-place to the exact same byte
     length so its (dev, ino, size) remain unchanged; only cache eviction can
     force a rescan of the older day file. *)
  let oc = open_out_gen [ Open_wronly; Open_trunc ] 0o644 older_path in
  output_string oc "{\"aaaaaaaaaaaaaaaaa\":1}\n";
  close_out oc;
  check int "eviction covers older day files too" 3 (Dated_jsonl.count_entries t)
;;

let saved_count_rows path =
  match Yojson.Safe.from_file path with
  | `Assoc fields ->
    (match List.assoc_opt "rows" fields with
     | Some (`List rows) ->
       List.map
         (function
           | `Assoc row ->
             let row_path =
               match List.assoc_opt "path" row with
               | Some (`String p) -> p
               | _ -> fail "expected string path field"
             in
             let row_count =
               match List.assoc_opt "count" row with
               | Some (`Int c) -> c
               | _ -> fail "expected int count field"
             in
             row_path, row_count
           | _ -> fail "expected count row object")
         rows
     | _ -> fail "expected rows list")
  | _ -> fail "expected versioned count cache object"
;;

let replace_saved_count_for_path file ~target_path ~count =
  let updated =
    match Yojson.Safe.from_file file with
    | `Assoc fields ->
      (match List.assoc_opt "rows" fields with
       | Some (`List rows) ->
         let rows =
           List.map
             (function
               | `Assoc row
                 when List.assoc_opt "path" row = Some (`String target_path) ->
                 `Assoc
                   (("count", `Int count) :: List.remove_assoc "count" row)
               | other -> other)
             rows
         in
         `Assoc (("rows", `List rows) :: List.remove_assoc "rows" fields)
       | _ -> fail "expected rows list")
    | _ -> fail "expected versioned count cache object"
  in
  Yojson.Safe.to_file file updated
;;

let test_save_and_load_prune_deleted_files_and_write_0600 () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let location = temp_store "count_cache_prune" in
  let base = Dated_jsonl.Store.dir location in
  write_to_day base ~ym:"2026-05" ~day:"01" 3;
  write_to_day base ~ym:"2026-05" ~day:"02" 2;
  let day1 = Filename.concat (Filename.concat base "2026-05") "01.jsonl" in
  let day2 = Filename.concat (Filename.concat base "2026-05") "02.jsonl" in
  let t = Dated_jsonl.open_store location in
  check int "warm count across both days" 5 (Dated_jsonl.count_entries t);
  let cache_file = Filename.concat (tmpdir "count_cache_prune_file") "counts.json" in
  (match Dated_jsonl.save_count_cache ~path:cache_file with
   | Ok () -> ()
   | Error detail -> failf "save failed: %s" detail);
  check int "saved count cache mode is 0o600" 0o600
    ((Unix.stat cache_file).Unix.st_perm land 0o777);
  Sys.remove day2;
  Dated_jsonl.reset_count_cache_for_testing ();
  (match Dated_jsonl.load_count_cache ~path:cache_file with
   | Ok loaded -> check int "deleted row pruned on load" 1 loaded
   | Error detail -> failf "load failed: %s" detail);
  write_to_day base ~ym:"2026-05" ~day:"03" 4;
  let day3 = Filename.concat (Filename.concat base "2026-05") "03.jsonl" in
  check int "warm count across live day1 and day3" 7 (Dated_jsonl.count_entries t);
  Sys.remove day3;
  let cache_file2 = Filename.concat (tmpdir "count_cache_prune_file2") "counts.json" in
  (match Dated_jsonl.save_count_cache ~path:cache_file2 with
   | Ok () -> ()
   | Error detail -> failf "save pruned failed: %s" detail);
  check int "pruned count cache mode is 0o600" 0o600
    ((Unix.stat cache_file2).Unix.st_perm land 0o777);
  check (list (pair string int)) "deleted row pruned on save"
    [ day1, 3 ] (saved_count_rows cache_file2)
;;

let test_save_count_cache_preserves_valid_siblings_and_survives_corrupt_disk () =
  Dated_jsonl.reset_count_cache_for_testing ();
  let loc_a = temp_store "count_cache_sibling_a" in
  let base_a = Dated_jsonl.Store.dir loc_a in
  write_to_day base_a ~ym:"2026-05" ~day:"01" 4;
  write_to_day base_a ~ym:"2026-05" ~day:"02" 1;
  let day_a = Filename.concat (Filename.concat base_a "2026-05") "01.jsonl" in
  let dead_sibling = Filename.concat (Filename.concat base_a "2026-05") "02.jsonl" in
  let ta = Dated_jsonl.open_store loc_a in
  check int "store a warm count" 5 (Dated_jsonl.count_entries ta);
  let cache_file = Filename.concat (tmpdir "count_cache_sibling_file") "counts.json" in
  (match Dated_jsonl.save_count_cache ~path:cache_file with
   | Ok () -> ()
   | Error detail -> failf "initial save failed: %s" detail);
  Sys.remove dead_sibling;
  (* Simulate another process that never visited store a. *)
  Dated_jsonl.reset_count_cache_for_testing ();
  let loc_b = temp_store "count_cache_sibling_b" in
  let base_b = Dated_jsonl.Store.dir loc_b in
  write_to_day base_b ~ym:"2026-06" ~day:"01" 6;
  let day_b = Filename.concat (Filename.concat base_b "2026-06") "01.jsonl" in
  let tb = Dated_jsonl.open_store loc_b in
  check int "store b warm count" 6 (Dated_jsonl.count_entries tb);
  (match Dated_jsonl.save_count_cache ~path:cache_file with
   | Ok () -> ()
   | Error detail -> failf "sibling merge save failed: %s" detail);
  check int "merged count cache mode is 0o600" 0o600
    ((Unix.stat cache_file).Unix.st_perm land 0o777);
  let merged =
    saved_count_rows cache_file
    |> List.sort (fun (p1, _) (p2, _) -> String.compare p1 p2)
  in
  let expected =
    [ day_a, 4; day_b, 6 ]
    |> List.sort (fun (p1, _) (p2, _) -> String.compare p1 p2)
  in
  check (list (pair string int))
    "live unvisited sibling kept and deleted sibling pruned"
    expected merged;
  (* In-memory row wins when both disk and memory carry the same path. *)
  replace_saved_count_for_path cache_file ~target_path:day_b ~count:9999;
  (match Dated_jsonl.save_count_cache ~path:cache_file with
   | Ok () -> ()
   | Error detail -> failf "overwrite save failed: %s" detail);
  let rows_after_win = saved_count_rows cache_file in
  check (option int) "in-memory row wins on matching path" (Some 6)
    (List.assoc_opt day_b rows_after_win);
  (* Corrupt disk cache is ignored on save and replaced cleanly at 0o600. *)
  Out_channel.with_open_bin cache_file (fun oc -> output_string oc "{not json");
  (match Dated_jsonl.save_count_cache ~path:cache_file with
   | Ok () -> ()
   | Error detail -> failf "save over corrupt disk cache failed: %s" detail);
  check int "repaired count cache mode is 0o600" 0o600
    ((Unix.stat cache_file).Unix.st_perm land 0o777);
  check (list (pair string int)) "corrupt cache replaced with live memory row"
    [ day_b, 6 ] (saved_count_rows cache_file)
;;

let () =
  Alcotest.run
    "dated_jsonl_count_cache"
    [ ( "incremental_count"
      , [ test_case
            "growth behind the cache is visible immediately"
            `Quick
            test_growth_is_visible_immediately
        ; test_case
            "unterminated trailing line excluded until newline lands"
            `Quick
            test_unterminated_trailing_line
        ; test_case "shrunk file forces full rescan" `Quick test_shrunk_file_rescans
        ; test_case "a saved cache survives a restart" `Quick
            test_saved_cache_survives_a_restart
        ; test_case "a restored entry still sees growth" `Quick
            test_a_restored_entry_still_sees_growth
        ; test_case "a restored entry rescans a shrunk file" `Quick
            test_a_restored_entry_rescans_a_shrunk_file
        ; test_case "missing and corrupt cache files are survivable" `Quick
            test_missing_and_corrupt_cache_files_are_survivable
        ; test_case "a restored entry is actually used" `Quick
            test_a_restored_entry_is_actually_used
        ; test_case "replaced file at same or larger size rescans" `Quick
            test_replaced_file_same_or_larger_size_rescans
        ; test_case "restored cache rescans replaced file identity" `Quick
            test_restored_cache_rescans_replaced_file_identity
        ; test_case "count cache tracks the file read" `Quick
            test_count_cache_tracks_the_file_read
        ; test_case "two rotations keep count available" `Quick
            test_two_rotations_keep_count_available
        ; test_case "unversioned cache rows are ignored" `Quick
            test_unversioned_cache_rows_are_ignored
        ; test_case "prepare_for_directory_removal evicts older day files" `Quick
            test_prepare_for_directory_removal_evicts_older_day_files
        ; test_case "save and load prune deleted files and write 0o600" `Quick
            test_save_and_load_prune_deleted_files_and_write_0600
        ; test_case
            "save preserves valid sibling rows and survives corrupt disk"
            `Quick
            test_save_count_cache_preserves_valid_siblings_and_survives_corrupt_disk
        ; test_case
            "directory recreation forgets old file identity"
            `Quick
            test_directory_recreation_forgets_old_file_identity
        ; test_case "reset clears the cache" `Quick test_reset_clears_cache
        ; test_case
            "distinct stores have independent caches"
            `Quick
            test_distinct_stores_have_independent_caches
        ; test_case
            "per-file cache matches uncached across day-files"
            `Quick
            test_per_file_cache_matches_uncached_across_days
        ] )
    ]
;;
