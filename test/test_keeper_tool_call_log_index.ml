open Masc
open Test_keeper_tool_call_log_fixture

(* The read used to pay for its keeper filter with an over-scan and could not
   say what it had covered: 500 requested returned 454. Answered from the
   index it is exact - what comes back is what the store holds. *)
let write_rows store ~keeper ~count ~base_ts ~label =
  for i = 0 to count - 1 do
    Dated_jsonl.append
      store
      (`Assoc
         [ "ts", `Float (base_ts +. float_of_int i)
         ; "keeper", `String keeper
         ; "tool", `String (Printf.sprintf "%s-%s-%d" keeper label i)
         ; "wire_outcome", `String "ok"
         ])
  done
;;

let tool_names rows =
  List.filter_map
    (fun row ->
       match row with
       | `Assoc fields ->
         (match List.assoc_opt "tool" fields with
          | Some (`String name) -> Some name
          | _ -> None)
       | _ -> None)
    rows
;;

let test_read_recent_returns_every_row_the_store_holds () =
  with_tmp_log (fun () ->
    let store = log_store () in
    let base_ts = Unix.gettimeofday () in
    (* Interleave so a tail scan of [n] fleet rows could not hold [n] of one
       keeper's: the noisy keeper writes four rows for each quiet one. *)
    for i = 0 to 119 do
      let label = string_of_int i in
      write_rows store ~keeper:"noisy" ~count:4 ~label
        ~base_ts:(base_ts +. (float_of_int i *. 10.));
      write_rows store ~keeper:"quiet" ~count:1 ~label
        ~base_ts:(base_ts +. (float_of_int i *. 10.) +. 5.)
    done;
    let quiet = read_recent ~keeper_name:"quiet" ~n:120 () in
    Alcotest.(check int) "every quiet row comes back" 120 (List.length quiet);
    let fleet = read_recent ~n:600 () in
    Alcotest.(check int) "every fleet row comes back" 600 (List.length fleet);
    let short = read_recent ~keeper_name:"quiet" ~n:5 () in
    Alcotest.(check int) "a smaller request is honoured exactly" 5 (List.length short);
    Alcotest.(check (list string))
      "and it is the newest five, oldest first"
      [ "quiet-115-0"; "quiet-116-0"; "quiet-117-0"; "quiet-118-0"; "quiet-119-0" ]
      (tool_names short);
    let absent = read_recent ~keeper_name:"nobody" ~n:10 () in
    Alcotest.(check int) "a keeper with no rows answers empty" 0 (List.length absent))
;;

let test_read_recent_picks_up_rows_appended_between_reads () =
  with_tmp_log (fun () ->
    let store = log_store () in
    let base_ts = Unix.gettimeofday () in
    write_rows store ~keeper:"alice" ~count:3 ~base_ts ~label:"first";
    Alcotest.(check int) "the first read sees three" 3
      (List.length (read_recent ~keeper_name:"alice" ~n:50 ()));
    Alcotest.(check int) "reading again does not double them" 3
      (List.length (read_recent ~keeper_name:"alice" ~n:50 ()));
    write_rows store ~keeper:"alice" ~count:2 ~base_ts:(base_ts +. 100.) ~label:"second";
    Alcotest.(check int) "rows appended between reads appear" 5
      (List.length (read_recent ~keeper_name:"alice" ~n:50 ())))
;;

let test_read_recent_rebuilds_a_removed_index () =
  with_tmp_log (fun () ->
    let store = log_store () in
    write_rows store ~keeper:"alice" ~count:4 ~base_ts:(Unix.gettimeofday ()) ~label:"only";
    let before = read_recent ~keeper_name:"alice" ~n:50 () in
    Alcotest.(check int) "four before" 4 (List.length before);
    let ledger_dir =
      match Keeper_tool_call_log.store_dir () with
      | Some dir -> dir
      | None -> Alcotest.fail "the log has no store"
    in
    Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
    (try Sys.remove (Keeper_tool_call_index.database_path ~ledger_dir) with
     | Sys_error _ -> ());
    let after = read_recent ~keeper_name:"alice" ~n:50 () in
    Alcotest.(check int) "the same four after the index is deleted" 4 (List.length after))
;;

let index_rows store ?keeper_name () =
  match Keeper_tool_call_index.recent_rows ~store ?keeper_name ~n:50 () with
  | Ok rows -> rows
  | Error detail -> Alcotest.fail detail
;;

let execution_rows store ~keeper_name execution_ids =
  match Keeper_tool_call_index.by_execution_ids ~store ~keeper_name ~execution_ids with
  | Ok rows -> rows
  | Error detail -> Alcotest.fail detail
;;

let execution_row ~keeper ~execution_id ~tool ~ts =
  `Assoc [ "ts", `Float ts; "keeper", `String keeper
         ; "execution_id", `String execution_id; "tool", `String tool ]
;;

let test_index_includes_a_segment_rotated_during_enumeration () =
  with_tmp_log (fun () ->
    let store = log_store () in
    let row tool = execution_row ~keeper:"alice" ~execution_id:"same-execution"
      ~tool ~ts:(Unix.gettimeofday ()) in
    Dated_jsonl.append store (row "before-rotation");
    let current = match Keeper_tool_call_log.current_log_path () with
      | Some path -> path | None -> Alcotest.fail "current ledger path missing" in
    let sentinel = Filename.remove_extension current ^ ".001.jsonl" in
    Fs_compat.append_jsonl sentinel
      (execution_row ~keeper:"bob" ~execution_id:"sentinel" ~tool:"sentinel"
        ~ts:(Unix.gettimeofday ()));
    let rotated = ref false in
    let before_scan ~path =
      if String.equal path sentinel && not !rotated then begin
        rotated := true;
        (* The current path was enumerated, but has not been inspected yet. *)
        let segment = Filename.remove_extension current ^ ".002.jsonl" in
        Fs_compat.invalidate_cached_writer current;
        Sys.rename current segment;
        Fs_compat.append_jsonl current (row "after-rotation")
      end in
    let rows = match Keeper_tool_call_index.For_testing.recent_rows
        ~before_scan ~store ~keeper_name:"alice" ~n:50 () with
      | Ok rows -> rows | Error detail -> Alcotest.fail detail in
    Alcotest.(check (list string)) "the successful snapshot includes both files"
      ["after-rotation"; "before-rotation"]
      (List.sort String.compare (tool_names rows));
    Alcotest.(check int) "rotation cannot hide duplicate execution evidence" 2
      (List.length (execution_rows store ~keeper_name:"alice" ["same-execution"])))
;;

let with_marked_index check =
  with_tmp_log (fun () ->
    let store = log_store () in
    (* One time for every row, so all of them land in one day's file even
       when the test runs across midnight. *)
    let ts = Unix.gettimeofday () in
    let row tool = execution_row ~keeper:"alice" ~execution_id:tool ~tool ~ts in
    Dated_jsonl.append_at store ~ts (row "before-rotation");
    ignore (index_rows store ~keeper_name:"alice" () : Yojson.Safe.t list);
    let ledger_dir = Dated_jsonl.base_dir store in
    let with_database f =
      Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
      let db = Sqlite3.db_open (Keeper_tool_call_index.database_path ~ledger_dir) in
      Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () -> f db) in
    with_database (fun db ->
      Alcotest.(check bool) "mark the index the read starts with" true
        (Sqlite3.Rc.is_success
           (Sqlite3.exec db "CREATE TABLE rotation_marker (kept INTEGER)")));
    let day = Jsonl_writer.day_key ~ts in
    let current = match Dated_jsonl.range_day_file_paths store ~since:day ~until:day with
      | [ path ] -> path
      | paths -> Alcotest.failf "one day file expected, found %d" (List.length paths) in
    check ~store ~current ~row;
    with_database (fun db ->
      let stmt = Sqlite3.prepare db
          "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'rotation_marker'" in
      Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t))
        (fun () ->
          match Sqlite3.step stmt with
          | Sqlite3.Rc.ROW ->
            Alcotest.(check int) "the index was kept, not deleted and rebuilt" 1
              (Sqlite3.column_int stmt 0)
          | rc -> Alcotest.fail (Sqlite3.Rc.to_string rc))))
;;

let test_index_keeps_its_database_when_the_current_file_rotates_during_its_scan () =
  with_marked_index @@ fun ~store ~current ~row ->
  Fs_compat.append_jsonl current (row "rotated-out");
  let rotated = ref false in
  let before_scan ~path =
    if String.equal path current && not !rotated then begin
      rotated := true;
      (* The writer's rotation, landing while this file is read: the file
         leaves under the next segment name and the next row starts a
         fresh file at its path. *)
      Fs_compat.invalidate_cached_writer current;
      Sys.rename current (Filename.remove_extension current ^ ".001.jsonl");
      Fs_compat.append_jsonl current (row "after-rotation")
    end in
  let rows = match Keeper_tool_call_index.For_testing.recent_rows
      ~before_scan ~store ~keeper_name:"alice" ~n:50 () with
    | Ok rows -> rows | Error detail -> Alcotest.fail detail in
  Alcotest.(check bool) "the rotation landed inside the scan" true !rotated;
  Alcotest.(check (list string)) "rows of the rotated-out file and of the fresh one"
    [ "after-rotation"; "before-rotation"; "rotated-out" ]
    (List.sort String.compare (tool_names rows))
;;

let test_index_rechecks_a_selected_segment () =
  with_marked_index @@ fun ~store ~current ~row ->
  let segment = Filename.remove_extension current ^ ".001.jsonl" in
  Fs_compat.append_jsonl segment (row "kept");
  Fs_compat.invalidate_cached_writer segment;
  let changed = ref false in
  let before_scan ~path =
    if String.equal path current && not !changed then begin
      changed := true;
      (* The segment was already scanned. Its pathname stays in both
         directory listings, but the selected offset is no longer valid. *)
      let replacement = segment ^ ".new" in
      (* The same first row still matches every field in the old index.
         The second becomes visible only if the reader catches replacement. *)
      Fs_compat.append_jsonl replacement (row "kept");
      Fs_compat.append_jsonl replacement (row "new-generation");
      Fs_compat.invalidate_cached_writer replacement;
      Sys.rename replacement segment
    end
  in
  match Keeper_tool_call_index.For_testing.recent_rows
      ~before_scan ~store ~keeper_name:"alice" ~n:50 () with
  | Error detail -> Alcotest.fail detail
  | Ok rows ->
    Alcotest.(check (list string)) "only the current rows, without rebuilding"
      [ "before-rotation"; "kept"; "new-generation" ] (List.sort String.compare (tool_names rows))
;;

let test_index_reads_the_first_row_after_a_rotation_gap () =
  with_marked_index @@ fun ~store ~current ~row ->
  let segment = Filename.remove_extension current ^ ".001.jsonl" in
  Fs_compat.invalidate_cached_writer current;
  Sys.rename current segment;
  (* One reader finishes while the old file has its new name and the
     writer has not yet created the current file. *)
  Alcotest.(check (list string)) "the segment stays readable between writes"
    [ "before-rotation" ] (tool_names (index_rows store ()));
  Fs_compat.append_jsonl current (row "after-rotation");
  Alcotest.(check (list string)) "the next read sees the new current file"
    [ "after-rotation"; "before-rotation" ]
    (List.sort String.compare (tool_names (index_rows store ())))
;;

let test_index_handles_retention_during_a_scan () =
  with_marked_index @@ fun ~store ~current ~row:_ ->
  let before_scan ~path =
    if String.equal path current then (
      Fs_compat.invalidate_cached_writer current;
      Unix.unlink current)
  in
  match Keeper_tool_call_index.For_testing.recent_rows ~before_scan ~store ~n:50 () with
  | Ok rows -> Alcotest.(check int) "the removed rows are gone" 0 (List.length rows)
  | Error detail -> Alcotest.fail detail
;;

let test_index_yields_a_moving_snapshot () =
  with_marked_index @@ fun ~store ~current ~row ->
  let rotate = ref [ "first"; "second" ] in
  let before_scan ~path =
    match !rotate with
    | tool :: rest when String.equal path current ->
      rotate := rest;
      let next = current ^ ".new" in
      Fs_compat.append_jsonl next (row tool);
      Fs_compat.invalidate_cached_writer next;
      Fs_compat.invalidate_cached_writer current;
      Sys.rename next current
    | _ :: _ | [] -> ()
  in
  (match Keeper_tool_call_index.For_testing.recent_rows ~before_scan ~store ~n:50 () with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a second moving snapshot must release the read lock");
  Alcotest.(check (list string)) "a new reader sees the settled file"
    [ "second" ] (tool_names (index_rows store ()))
;;

let test_execution_lookup_covers_complete_ledger () =
  with_tmp_log (fun () ->
    let store = log_store () in
    let base_ts = Unix.gettimeofday () -. 600. in
    let append ~keeper ~execution_id ~tool ~ts =
      Dated_jsonl.append store (execution_row ~keeper ~execution_id ~tool ~ts)
    in
    append ~keeper:"alice" ~execution_id:"exec-old" ~tool:"old-edit" ~ts:base_ts;
    append ~keeper:"bruce" ~execution_id:"exec-old" ~tool:"foreign-edit" ~ts:base_ts;
    append ~keeper:"bruce" ~execution_id:"exec-foreign" ~tool:"foreign-only" ~ts:base_ts;
    write_rows store ~keeper:"alice" ~count:300 ~base_ts:(base_ts +. 1.) ~label:"later";
    let recent = match Keeper_tool_call_index.recent_rows
        ~store ~keeper_name:"alice" ~n:200 () with
      | Ok rows -> rows | Error detail -> Alcotest.fail detail
    in
    Alcotest.(check bool) "old edit is outside the recent tail" false
      (List.mem "old-edit" (tool_names recent));
    Alcotest.(check (list string)) "exact lookup crosses the tail and isolates the keeper"
      [ "old-edit" ]
      (tool_names (execution_rows store ~keeper_name:"alice"
        [ "exec-old"; "exec-old"; "exec-foreign"; "exec-missing" ]));
    append ~keeper:"alice" ~execution_id:"exec-old" ~tool:"conflicting-edit"
      ~ts:(base_ts +. 400.);
    append ~keeper:"alice" ~execution_id:"exec-' OR 1=1 --" ~tool:"quoted-id"
      ~ts:(base_ts +. 401.);
    Alcotest.(check (list string)) "duplicate canonical identities remain visible"
      [ "old-edit"; "conflicting-edit" ]
      (tool_names (execution_rows store ~keeper_name:"alice" [ "exec-old"; "exec-old" ]));
    Alcotest.(check (list string)) "execution IDs are bound as data"
      [ "quoted-id" ]
      (tool_names (execution_rows store ~keeper_name:"alice" [ "exec-' OR 1=1 --" ]));
    Alcotest.(check int) "empty batch has no rows" 0
      (List.length (execution_rows store ~keeper_name:"alice" [])))
;;

let test_execution_lookup_orders_only_matches () =
  with_tmp_log (fun () ->
    let store = log_store () in
    let ts = Unix.gettimeofday () in
    List.iter (fun (execution_id, tool, delta) ->
      Dated_jsonl.append store
        (execution_row ~keeper:"alice" ~execution_id ~tool ~ts:(ts +. delta)))
      [ "exec-b", "b-first", -10.
      ; "exec-a", "a-last", 10.
      ; "exec-a", "a-tie-first", 0.
      ; "exec-a", "a-first", -5.
      ; "exec-a", "a-tie-second", 0. ];
    Alcotest.(check (list string)) "identity batches retain timestamp and offset ordering"
      [ "a-first"; "a-tie-first"; "a-tie-second"; "a-last"; "b-first" ]
      (tool_names (execution_rows store ~keeper_name:"alice"
        [ "exec-b"; "exec-a"; "exec-missing"; "exec-a" ])))
;;

let test_execution_lookup_uses_both_index_keys () =
  with_tmp_log (fun () ->
    let store = log_store () in
    write_rows store ~keeper:"alice" ~count:300
      ~base_ts:(Unix.gettimeofday ()) ~label:"plan";
    ignore (index_rows store () : Yojson.Safe.t list);
    let ledger_dir = Dated_jsonl.base_dir store in
    Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
    let db = Sqlite3.db_open (Keeper_tool_call_index.database_path ~ledger_dir) in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
      (fun () ->
        let stmt = Sqlite3.prepare db
          ("EXPLAIN QUERY PLAN " ^ Keeper_tool_call_index.For_testing.select_execution_sql) in
        Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t))
          (fun () ->
            let rec collect acc =
              match Sqlite3.step stmt with
              | Sqlite3.Rc.ROW -> collect (Sqlite3.column_text stmt 3 :: acc)
              | Sqlite3.Rc.DONE -> String.concat "\n" (List.rev acc)
              | rc -> Alcotest.fail (Sqlite3.Rc.to_string rc)
            in
            let plan = collect [] in
            let contains needle =
              let rec loop i =
                i + String.length needle <= String.length plan
                && (String.sub plan i (String.length needle) = needle || loop (i + 1))
              in loop 0
            in
            Alcotest.(check bool) ("exact composite lookup: " ^ plan) true
              (contains "rows_keeper_execution (keeper_name=? AND execution_id=?)"))))
;;

let test_execution_lookup_rebuilds_changed_ledger () =
  List.iter (fun mode ->
    with_tmp_log (fun () ->
      let store = log_store () in
      let ts = Unix.gettimeofday () in
      Dated_jsonl.append store
        (execution_row ~keeper:"alice" ~execution_id:"exec-old" ~tool:"old" ~ts);
      let path = match Dated_jsonl.range_day_file_paths store
          ~since:"1970-01-01" ~until:"9999-12-31" with
        | [ path ] -> path | _ -> Alcotest.fail "expected one ledger file"
      in
      Fs_compat.invalidate_cached_writer path;
      Unix.utimes path 1. 1.;
      Alcotest.(check int) "old execution is indexed" 1
        (List.length (execution_rows store ~keeper_name:"alice" [ "exec-old" ]));
      let replacement = Yojson.Safe.to_string
          (execution_row ~keeper:"alice" ~execution_id:"exec-new" ~tool:"new" ~ts) ^ "\n" in
      let target = match mode with
        | `Replace -> path ^ ".replacement" | `Same_inode -> path
      in
      let oc = open_out_bin target in
      Fun.protect ~finally:(fun () -> close_out_noerr oc)
        (fun () -> output_string oc replacement);
      (match mode with `Replace -> Unix.rename target path | `Same_inode -> ());
      Alcotest.(check (list string)) "rewritten identity replaces stale execution key"
        [ "new" ]
        (tool_names (execution_rows store ~keeper_name:"alice" [ "exec-old"; "exec-new" ]));
      let ledger_dir = Dated_jsonl.base_dir store in
      Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
      let db = Sqlite3.db_open (Keeper_tool_call_index.database_path ~ledger_dir) in
      Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
        (fun () ->
          let rc = Sqlite3.exec db
            "UPDATE rows SET execution_id = 'wrong'; PRAGMA user_version = 2" in
          Alcotest.(check bool) "seed obsolete schema" true (Sqlite3.Rc.is_success rc));
      Alcotest.(check (list string)) "obsolete schema rebuilds exact execution lookup"
        [ "new" ]
        (tool_names (execution_rows store ~keeper_name:"alice" [ "exec-new" ]))))
    [ `Replace; `Same_inode ]
;;

let test_execution_lookup_revalidates_indexed_identity () =
  with_tmp_log (fun () ->
    let store = log_store () in
    Dated_jsonl.append store
      (execution_row ~keeper:"alice" ~execution_id:"exec-real" ~tool:"real-edit"
         ~ts:(Unix.gettimeofday ()));
    Alcotest.(check int) "seed exact index" 1
      (List.length (execution_rows store ~keeper_name:"alice" [ "exec-real" ]));
    let ledger_dir = Dated_jsonl.base_dir store in
    Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
    let db = Sqlite3.db_open (Keeper_tool_call_index.database_path ~ledger_dir) in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
      (fun () ->
        let rc = Sqlite3.exec db "UPDATE rows SET execution_id = 'exec-fake'" in
        Alcotest.(check bool) "seed a stale execution identity" true
          (Sqlite3.Rc.is_success rc));
    Alcotest.(check int) "stale index never attributes real evidence to the wrong execution"
      0 (List.length (execution_rows store ~keeper_name:"alice" [ "exec-fake" ]));
    Alcotest.(check (list string)) "identity mismatch rebuild restores authoritative lookup"
      [ "real-edit" ]
      (tool_names (execution_rows store ~keeper_name:"alice" [ "exec-real" ])))
;;

let test_read_index_concurrent_fibers () =
  with_tmp_log (fun () ->
    let store = log_store () in
    write_rows store ~keeper:"alice" ~count:12 ~base_ts:(Unix.gettimeofday ()) ~label:"shared";
    let results =
      Eio.Fiber.List.map
        (fun _ ->
          match Keeper_tool_call_index.For_testing.recent_rows
                  ~before_scan:(fun ~path:_ ->
                    Alcotest.(check bool) "scan runs outside the Eio scheduler" true
                      (Fs_compat.execution_context () = Fs_compat.Non_eio))
                  ~store ~keeper_name:"alice" ~n:50 () with
          | Ok rows -> tool_names rows
          | Error detail -> Alcotest.fail detail)
        (List.init 8 Fun.id)
    in
    let expected = tool_names (index_rows store ~keeper_name:"alice" ()) in
    List.iter
      (Alcotest.(check (list string)) "concurrent readers see the complete ledger" expected)
      results)
;;

let test_read_index_rewritten_files () =
  List.iter
    (fun mode ->
      with_tmp_log (fun () ->
        let store = log_store () in
        write_rows store ~keeper:"alice" ~count:1 ~base_ts:(Unix.gettimeofday ()) ~label:"seed";
        let path =
          match Dated_jsonl.range_day_file_paths store ~since:"1970-01-01" ~until:"9999-12-31" with
          | [ path ] -> path
          | _ -> Alcotest.fail "expected one day file"
        in
        Fs_compat.invalidate_cached_writer path;
        let line keeper tool ts =
          Yojson.Safe.to_string
            (`Assoc [ "keeper", `String keeper; "tool", `String tool; "ts", `Int ts ]) ^ "\n"
        in
        let old = line "alice" "old" 1 ^ line "alice" "end" 2 in
        let replacement =
          match mode with
          | `Shrink -> line "bruce" "replacement-row-longer-than-an-old-row" 3
          | `Replace | `Same_inode -> line "bruce" "new" 3 ^ line "bruce" "end" 4
        in
        let write path bytes =
          let oc = open_out_bin path in
          Fun.protect ~finally:(fun () -> close_out_noerr oc)
            (fun () -> output_string oc bytes)
        in
        write path old;
        Unix.utimes path 1. 1.;
        Alcotest.(check int) "old keeper indexed" 2
          (List.length (index_rows store ~keeper_name:"alice" ()));
        (match mode with
         | `Replace ->
           let temporary = path ^ ".replacement" in
           write temporary replacement;
           Unix.rename temporary path
         | `Same_inode | `Shrink -> write path replacement);
        Alcotest.(check int) "old keeper cannot receive replacement rows" 0
          (List.length (index_rows store ~keeper_name:"alice" ()));
        let expected =
          match mode with
          | `Shrink -> [ "replacement-row-longer-than-an-old-row" ]
          | `Replace | `Same_inode -> [ "new"; "end" ]
        in
        Alcotest.(check (list string)) "replacement has exactly its own rows" expected
          (tool_names (index_rows store ~keeper_name:"bruce" ()))))
    [ `Replace; `Same_inode; `Shrink ]
;;

let test_read_index_rebuilds_wrong_schema_version () =
  with_tmp_log (fun () ->
    let store = log_store () in
    write_rows store ~keeper:"alice" ~count:2 ~base_ts:(Unix.gettimeofday ()) ~label:"version";
    let expected = tool_names (index_rows store ~keeper_name:"alice" ()) in
    let ledger_dir = Dated_jsonl.base_dir store in
    Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
    let db = Sqlite3.db_open (Keeper_tool_call_index.database_path ~ledger_dir) in
    Fun.protect
      ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
      (fun () ->
        let rc = Sqlite3.exec db
            "UPDATE rows SET keeper_name = 'wrong'; PRAGMA user_version = 0" in
        Alcotest.(check bool) "seed incompatible derived state" true
          (Sqlite3.Rc.is_success rc));
    Alcotest.(check (list string)) "version mismatch rebuilds from the ledger" expected
      (tool_names (index_rows store ~keeper_name:"alice" ())))
;;

let test_frontier_reads_only_new_positions_and_restores () =
  with_tmp_log (fun () ->
    let module Index = Keeper_tool_call_index in
    let store = log_store () in
    let read after = match Index.rows_after ~store ~keeper_name:"alice" ~after ~project:Option.some with
      | Ok batch -> batch | Error detail -> Alcotest.fail detail in
    let names batch = tool_names (List.map (fun (row : _ Index.positioned) -> row.value) batch.Index.rows) in
    let now = Unix.gettimeofday () in
    write_rows store ~keeper:"alice" ~count:205 ~base_ts:now ~label:"old";
    write_rows store ~keeper:"other" ~count:7 ~base_ts:now ~label:"foreign";
    let first = read Index.empty_frontier in
    Alcotest.(check int) "no sliding tail drops unjudged rows" 205 (List.length first.rows);
    let restored = match Index.frontier_of_json (Index.frontier_to_json first.frontier) with
      | Ok frontier -> frontier | Error detail -> Alcotest.fail detail in
    Alcotest.(check int) "same position does not replay old rows" 0 (List.length (read restored).rows);
    (* Observation times may go backwards; append offsets still move forward. *)
    write_rows store ~keeper:"alice" ~count:2 ~base_ts:(now -. 1000.) ~label:"new";
    let second = read restored in
    Alcotest.(check (list string)) "new rows remain newest-append-first despite older timestamps"
      ["alice-new-1"; "alice-new-0"] (names second);
    let source = Agent_core.Context.create_sync () in
    let target = Agent_core.Context.create_sync () in
    Keeper_repetition_judged.record source {history_generation = Keeper_repetition_judged.Initial; history_pairs = 7; ledger_frontier = first.frontier};
    Keeper_repetition_judged.record target {history_generation = Keeper_repetition_judged.Initial; history_pairs = 5; ledger_frontier = second.frontier};
    let restored = match Keeper_repetition_judged.restore ~source ~target with
      | Ok boundary -> boundary
      | Error error -> Alcotest.fail (Keeper_repetition_judged.error_to_string error) in
    Alcotest.(check int) "history count restores independently" 7 restored.history_pairs;
    Alcotest.(check bool) "later ledger position is not pulled back by older history" true
      (Index.equal_frontiers second.frontier restored.ledger_frontier);
    Alcotest.(check int) "restored position reads no already-judged calls" 0
      (List.length (read restored.ledger_frontier).rows))
;;

let test_frontier_restarts_replaced_and_truncated_files () =
  with_tmp_log (fun () ->
    let module Index = Keeper_tool_call_index in
    let store = log_store () in
    let read after = match Index.rows_after ~store ~keeper_name:"alice" ~after ~project:Option.some with
      | Ok batch -> batch | Error detail -> Alcotest.fail detail in
    write_rows store ~keeper:"alice" ~count:4 ~base_ts:(Unix.gettimeofday ()) ~label:"old";
    let first = read Index.empty_frontier in
    let path = match Keeper_tool_call_log.current_log_path () with
      | Some path -> path | None -> Alcotest.fail "missing fixture ledger path" in
    Fs_compat.save_file path "";
    write_rows store ~keeper:"alice" ~count:1 ~base_ts:(Unix.gettimeofday ()) ~label:"short";
    let short = read first.frontier in
    Alcotest.(check int) "truncation rereads the shorter file" 1 (List.length short.rows);
    Alcotest.(check bool) "truncation releases the old cached evidence" true
      (Index.equal_frontiers Index.empty_frontier short.retained);
    Unix.rename path (path ^ ".saved");
    write_rows store ~keeper:"alice" ~count:1 ~base_ts:(Unix.gettimeofday ()) ~label:"replacement";
    let replacement = read short.frontier in
    Alcotest.(check int) "replacement inode rereads from the beginning" 1 (List.length replacement.rows);
    Alcotest.(check bool) "replacement releases old cached evidence" true
      (Index.equal_frontiers Index.empty_frontier replacement.retained))
;;

(* Set the file's time apart from the write a test makes next. Two writes
   within one tick of the file clock that keep the size read as one. *)
let set_file_time_back path = Unix.utimes path 1. 1.

(* Who reads the file after the rewrite. *)
type second_reader =
  | The_first_reader
  | A_later_process  (** It took the file's recorded observation before the rewrite. *)
  | A_later_process_that_read_it_all

      (** The recorded observation no longer fit, so it read the file from its first byte. *)

(* A rewrite that keeps the inode and the byte length of every row leaves the
   old frontier's offsets valid for the new rows. Only the generation tells
   the two runs of the file apart. *)
let test_frontier_restarts_a_same_inode_rewrite ~reader ~grow ~rebuild () =
  with_tmp_log (fun () ->
    let module Index = Keeper_tool_call_index in
    let store = log_store () in
    let read after = match Index.rows_after ~store ~keeper_name:"alice" ~after ~project:Option.some with
      | Ok batch -> batch | Error detail -> Alcotest.fail detail in
    let names batch = tool_names (List.map (fun (row : _ Index.positioned) -> row.value) batch.Index.rows) in
    write_rows store ~keeper:"alice" ~count:4 ~base_ts:(Unix.gettimeofday ()) ~label:"aaa";
    let path = match Keeper_tool_call_log.current_log_path () with
      | Some path -> path | None -> Alcotest.fail "missing fixture ledger path" in
    set_file_time_back path;
    let first = read Index.empty_frontier in
    Alcotest.(check int) "first read sees every row" 4 (List.length first.rows);
    let read_in_a_later_process () =
      Index.forget_for_ledger ~ledger_dir:(Dated_jsonl.base_dir store);
      Alcotest.(check int) "the later process has nothing new to read" 0
        (List.length (read first.frontier).rows) in
    (match reader with
     | The_first_reader -> ()
     | A_later_process -> read_in_a_later_process ()
     | A_later_process_that_read_it_all ->
       Unix.utimes path 2. 2.;
       read_in_a_later_process ());
    let inode_before = (Unix.stat path).Unix.st_ino in
    let rewritten = String_util.replace_substring ~needle:"alice-aaa-" ~by:"alice-bbb-" (Fs_compat.load_file path) in
    let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
    Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
      ignore (Unix.write_substring fd rewritten 0 (String.length rewritten) : int));
    Alcotest.(check int) "the rewrite keeps the inode" inode_before (Unix.stat path).Unix.st_ino;
    if grow then (
      let row = String.split_on_char '\n' rewritten |> List.hd |> Yojson.Safe.from_string in
      Dated_jsonl.append store row);
    if rebuild then (
      let ledger_dir = Dated_jsonl.base_dir store in
      Index.forget_for_ledger ~ledger_dir;
      Unix.unlink (Index.database_path ~ledger_dir));
    let second = read first.frontier in
    Alcotest.(check (list string)) "the rewritten rows are all new evidence"
      ((if grow then ["alice-bbb-0"] else [])
       @ ["alice-bbb-3"; "alice-bbb-2"; "alice-bbb-1"; "alice-bbb-0"]) (names second);
    Alcotest.(check bool) "cached evidence of the old run is released" true
      (Index.equal_frontiers Index.empty_frontier second.retained);
    Alcotest.(check int) "the new run is read once" 0 (List.length (read second.frontier).rows))
;;

(* Write [text] over the start of the file at [path]. It keeps its inode and
   whatever lies past [text]. *)
let write_over_start path text =
  let fd = Unix.openfile path [ Unix.O_WRONLY ] 0o600 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
    ignore (Unix.write_substring fd text 0 (String.length text) : int))
;;

let edit_first_row path =
  write_over_start path
    (String_util.replace_substring ~needle:"alice-aaa-0" ~by:"alice-bbb-0" (Fs_compat.load_file path))
;;

(* The ledger is append-only, so a file that grew is checked from the last row
   scanned and not from its first byte. An edit of an earlier line that moves
   nothing is what tells the two apart: it is not looked for, and only the
   appended row is new. Without the append the file did not grow, so all of it
   is checked and every row is new. *)
let test_an_edited_line_in_an_append_only_file ~grow () =
  with_tmp_log (fun () ->
    let module Index = Keeper_tool_call_index in
    let store = log_store () in
    let read after = match Index.rows_after ~store ~keeper_name:"alice" ~after ~project:Option.some with
      | Ok batch -> batch | Error detail -> Alcotest.fail detail in
    write_rows store ~keeper:"alice" ~count:3 ~base_ts:(Unix.gettimeofday ()) ~label:"aaa";
    let path = match Keeper_tool_call_log.current_log_path () with
      | Some path -> path | None -> Alcotest.fail "missing fixture ledger path" in
    set_file_time_back path;
    let first = read Index.empty_frontier in
    Alcotest.(check int) "first read sees every row" 3 (List.length first.rows);
    edit_first_row path;
    if grow then
      write_rows store ~keeper:"alice" ~count:1 ~base_ts:(Unix.gettimeofday ()) ~label:"new";
    let second = read first.frontier in
    Alcotest.(check (list string)) "the rows handed over"
      (if grow then [ "alice-new-0" ] else [ "alice-aaa-2"; "alice-aaa-1"; "alice-bbb-0" ])
      (tool_names (List.map (fun (row : _ Index.positioned) -> row.value) second.rows)))
;;

(* A ledger line as the test below writes it. *)
type written_line =
  | Blank
  | Row of
      { name : string
      ; pad : int
      }

let text_of_written_line = function
  | Blank -> ""
  | Row { name; pad } ->
    Yojson.Safe.to_string
      (`Assoc
         [ "keeper", `String "alice"
         ; "tool", `String name
         ; "ts", `Int 1
         ; "pad", `String (String.make pad 'x')
         ])
;;

(* A row can land between the end of a read's scan and its last look at the
   file. That read does not have it, and the next one does. What the read
   proved still stands, so the next one starts from its last row: the edited
   first line, which it does not look for, is what shows that. *)
let test_a_row_that_lands_as_a_scan_ends_is_in_the_next_read () =
  with_tmp_log (fun () ->
    let module Index = Keeper_tool_call_index in
    let store = log_store () in
    let read after = match Index.rows_after ~store ~keeper_name:"alice" ~after ~project:Option.some with
      | Ok batch -> batch | Error detail -> Alcotest.fail detail in
    let names (batch : _ Index.batch) =
      tool_names (List.map (fun (row : _ Index.positioned) -> row.value) batch.rows) in
    write_rows store ~keeper:"alice" ~count:3 ~base_ts:(Unix.gettimeofday ()) ~label:"aaa";
    let path = match Keeper_tool_call_log.current_log_path () with
      | Some path -> path | None -> Alcotest.fail "missing fixture ledger path" in
    let read_while_a_row_lands name =
      let after_scan ~path:_ =
        Test_file_fixture.append_bytes path (text_of_written_line (Row { name; pad = 0 }) ^ "\n") in
      match
        Index.For_testing.recent_rows ~before_scan:(fun ~path:_ -> ()) ~after_scan ~store
          ~keeper_name:"alice" ~n:50 ()
      with
      | Error detail -> Alcotest.fail detail
      | Ok rows ->
        Alcotest.(check bool) (name ^ " is not in the read under way") false
          (List.mem name (tool_names rows)) in
    let first = read Index.empty_frontier in
    read_while_a_row_lands "late-0";
    let second = read first.frontier in
    Alcotest.(check (list string)) "the next read has the row" [ "late-0" ] (names second);
    read_while_a_row_lands "late-1";
    edit_first_row path;
    Alcotest.(check (list string)) "and starts from the last row read" [ "late-1" ]
      (names (read second.frontier)))
;;

(* What a read hands over is the rows the file gained, or every row when the
   lines already read were cut or all written over, however the file grew
   afterwards. A process that has not read the file answers as one that has. *)
let test_a_read_hands_over_what_the_file_gained () =
  with_tmp_log (fun () ->
    let module Index = Keeper_tool_call_index in
    let state = Random.State.make [| 20261222 |] in
    let pick n = Random.State.int state n in
    let store = log_store () in
    let ledger_dir = Dated_jsonl.base_dir store in
    (* The store makes the day file. What is in it is written here. *)
    write_rows store ~keeper:"alice" ~count:1 ~base_ts:(Unix.gettimeofday ()) ~label:"made";
    let path = match Keeper_tool_call_log.current_log_path () with
      | Some path -> path | None -> Alcotest.fail "missing fixture ledger path" in
    let serial = ref 0 in
    let new_name () = incr serial; Printf.sprintf "row-%06d" !serial in
    let new_row () = Row { name = new_name (); pad = (if pick 20 = 0 then 70_000 else 13 * pick 20) } in
    let new_lines () =
      List.init (pick 3) (fun _ -> if pick 4 = 0 then Blank else new_row ())
      @ [ new_row () ]
      @ List.init (if pick 4 = 0 then 1 + pick 2 else 0) (fun _ -> Blank) in
    let bytes_of lines = String.concat "" (List.map (fun line -> text_of_written_line line ^ "\n") lines) in
    let lines = ref [] in
    (* A row whose writer stopped half way. *)
    let torn = ref None in
    let halves row =
      let text = text_of_written_line row in
      let half = String.length text / 2 in
      String.sub text 0 half, String.sub text half (String.length text - half) in
    let cut_to kept =
      Unix.truncate path (String.length (bytes_of kept));
      lines := kept;
      torn := None in
    let append added =
      cut_to !lines;
      Test_file_fixture.append_bytes path (bytes_of added);
      lines := !lines @ added in
    let write_over () =
      let over = List.map (function
        | Blank -> Blank
        | Row { name = _; pad } -> Row { name = new_name (); pad }) !lines in
      write_over_start path (bytes_of over);
      lines := over in
    let change () =
      match pick 6 with
      | 0 ->
        (match !torn with
         | None ->
           let row = new_row () in
           Test_file_fixture.append_bytes path (fst (halves row));
           torn := Some row
         | Some row ->
           Test_file_fixture.append_bytes path (snd (halves row) ^ "\n");
           lines := !lines @ [ row ];
           torn := None)
      | 1 ->
        let held = List.length !lines in
        cut_to (List.take (if pick 4 = 0 then pick held else Int.max 0 (held - 1 - pick 3)) !lines);
        append (new_lines ())
      | 2 ->
        write_over ();
        if pick 2 = 0 then append (new_lines ())
      | _ -> append (new_lines ()) in
    (* Two changes within one tick of the file clock would read as one. *)
    let clock = ref 1_000_000. in
    let change () =
      change ();
      clock := !clock +. 1.;
      Unix.utimes path !clock !clock in
    let read after = match Index.rows_after ~store ~keeper_name:"alice" ~after ~project:Option.some with
      | Ok batch -> batch | Error detail -> Alcotest.fail detail in
    let check_rows what expected (batch : _ Index.batch) =
      Alcotest.(check (list string)) what
        (List.rev (List.filter_map (function Blank -> None | Row { name; pad = _ } -> Some name) expected))
        (tool_names (List.map (fun (row : _ Index.positioned) -> row.value) batch.rows)) in
    let rec gained ~seen now =
      match seen, now with
      | [], rest -> Some rest
      | line :: seen, held :: now when line = held -> gained ~seen now
      | _ :: _, ([] | _ :: _) -> None in
    let rec go turn ~seen ~frontier =
      if turn <= 200 then (
        for _ = 0 to pick 2 do change () done;
        (match pick 8 with
         | 0 -> Index.forget_for_ledger ~ledger_dir
         | 1 ->
           Index.forget_for_ledger ~ledger_dir;
           Unix.unlink (Index.database_path ~ledger_dir)
         | _ -> ());
        let batch = read frontier in
        let gained = gained ~seen !lines in
        check_rows (Printf.sprintf "turn %d" turn) (Option.value gained ~default:!lines) batch;
        Alcotest.(check bool) (Printf.sprintf "turn %d keeps what was read" turn)
          (Option.is_some gained)
          (not (Index.equal_frontiers Index.empty_frontier batch.retained));
        go (turn + 1) ~seen:!lines ~frontier:batch.frontier) in
    cut_to [];
    append (new_lines ());
    let first = read Index.empty_frontier in
    check_rows "the first read" !lines first;
    go 1 ~seen:!lines ~frontier:first.frontier)
;;

(* The same rewrite, landing after the index proved the prefix and before it
   finished scanning. The scan's own reading cannot vouch for a prefix that
   changed under it, so the read that saw the change must not move the
   continuity on, and the next read takes every rewritten row as new
   evidence. A row appended with the rewrite does not hide it, and neither do
   the rows appended before and after that read: had it moved the continuity
   on, the next read would start from the last row it scanned, find that row
   in place and hand over the last one alone. *)
let test_frontier_restarts_a_rewrite_during_the_scan ~grow () =
  with_tmp_log (fun () ->
    let module Index = Keeper_tool_call_index in
    let store = log_store () in
    let read after = match Index.rows_after ~store ~keeper_name:"alice" ~after ~project:Option.some with
      | Ok batch -> batch | Error detail -> Alcotest.fail detail in
    let names batch = tool_names (List.map (fun (row : _ Index.positioned) -> row.value) batch.Index.rows) in
    let write ~count ~label =
      write_rows store ~keeper:"alice" ~count ~base_ts:(Unix.gettimeofday ()) ~label in
    write ~count:4 ~label:"aaa";
    let first = read Index.empty_frontier in
    let path = match Keeper_tool_call_log.current_log_path () with
      | Some path -> path | None -> Alcotest.fail "missing fixture ledger path" in
    write ~count:1 ~label:"aaa-before";
    set_file_time_back path;
    let grown = ref false in
    let rewrite_in_place ~path:_ =
      let rewritten =
        String_util.replace_substring ~needle:"alice-aaa-" ~by:"alice-bbb-" (Fs_compat.load_file path) in
      let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
      Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
        ignore (Unix.write_substring fd rewritten 0 (String.length rewritten) : int));
      if grow && not !grown then (
        grown := true;
        Test_file_fixture.append_bytes path
          (text_of_written_line (Row { name = "alice-new-0"; pad = 0 }) ^ "\n")) in
    (match Index.For_testing.recent_rows ~before_scan:rewrite_in_place ~store ~keeper_name:"alice" ~n:50 () with
     | Ok _ | Error _ -> ());
    write ~count:1 ~label:"after";
    let second = read first.frontier in
    Alcotest.(check (list string)) "the rows rewritten during the scan are all new evidence"
      ([ "alice-after-0" ]
       @ (if grow then [ "alice-new-0" ] else [])
       @ [ "alice-bbb-before-0"; "alice-bbb-3"; "alice-bbb-2"; "alice-bbb-1"; "alice-bbb-0" ])
      (names second);
    Alcotest.(check bool) "cached evidence of the old run is released" true
      (Index.equal_frontiers Index.empty_frontier second.retained))
;;

let test_frontier_survives_disposable_index_rebuild ~schema_mismatch () =
  with_tmp_log (fun () ->
    let module Index = Keeper_tool_call_index in
    let store = log_store () in
    let read after = match Index.rows_after ~store ~keeper_name:"alice" ~after ~project:Option.some with
      | Ok batch -> batch | Error detail -> Alcotest.fail detail in
    write_rows store ~keeper:"alice" ~count:4 ~base_ts:(Unix.gettimeofday ()) ~label:"judged";
    let first = read Index.empty_frontier in
    let held = match Index.frontier_of_json (Index.frontier_to_json first.frontier) with
      | Ok held -> held | Error detail -> Alcotest.fail detail in
    let ledger_dir = Dated_jsonl.base_dir store in
    Index.forget_for_ledger ~ledger_dir;
    let path = Index.database_path ~ledger_dir in
    if schema_mismatch then (
      let db = Sqlite3.db_open path in
      Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
        Alcotest.(check bool) "invalidate only the disposable schema" true
          (Sqlite3.Rc.is_success (Sqlite3.exec db "PRAGMA user_version = 0"))))
    else Unix.unlink path;
    let rebuilt = read held in
    Alcotest.(check int) "rebuild does not rejudge durable calls" 0 (List.length rebuilt.rows);
    Alcotest.(check bool) "memo frontier survives unchanged file rebuild" true
      (Index.equal_frontiers held rebuilt.retained);
    write_rows store ~keeper:"alice" ~count:1 ~base_ts:(Unix.gettimeofday ()) ~label:"new";
    let appended = read held in
    Alcotest.(check (list string)) "ordinary append only supplies the new call"
      ["alice-new-0"]
      (tool_names (List.map (fun (row : _ Index.positioned) -> row.value) appended.rows)))
;;

let test_continuity_follows_ledger_retention () =
  with_tmp_log (fun () ->
    let module Index = Keeper_tool_call_index in
    let store = log_store () in
    let ledger_dir = Dated_jsonl.base_dir store in
    let old_path = List.fold_left Filename.concat ledger_dir [ "1970-01"; "01.jsonl" ] in
    Jsonl_writer.append_jsonl ~path:old_path
      (`Assoc ["keeper", `String "alice"; "tool", `String "expired"; "ts", `Float 0.]);
    let read after = match Index.rows_after ~store ~keeper_name:"alice" ~after ~project:Option.some with
      | Ok batch -> batch | Error detail -> Alcotest.fail detail in
    let first = read Index.empty_frontier in
    Alcotest.(check int) "expired file had a continuity record" 1 (List.length first.rows);
    ignore (Dated_jsonl.prune store ~days:1 : int);
    Alcotest.(check bool) "continuity does not prevent month removal" false
      (Sys.file_exists (Filename.dirname old_path));
    let retired = read first.frontier in
    Alcotest.(check bool) "retained frontier releases the retired file" true
      (Index.equal_frontiers Index.empty_frontier retired.retained);
    Alcotest.(check int) "expired continuity records are removed" 0
      (Array.length (Sys.readdir (Filename.concat ledger_dir ".continuity"))))
;;

let test_continuity_preserves_blank_and_incomplete_lines () =
  with_tmp_log (fun () ->
    let module Index = Keeper_tool_call_index in
    let store = log_store () in
    let read after = match Index.rows_after ~store ~keeper_name:"alice" ~after ~project:Option.some with
      | Ok batch -> batch | Error detail -> Alcotest.fail detail in
    write_rows store ~keeper:"alice" ~count:1 ~base_ts:(Unix.gettimeofday ()) ~label:"first";
    let path = match Keeper_tool_call_log.current_log_path () with
      | Some path -> path | None -> Alcotest.fail "missing ledger path" in
    let row = Yojson.Safe.to_string
      (`Assoc ["keeper", `String "alice"; "tool", `String "tail"; "ts", `Int 1]) in
    let split = String.length row / 2 in
    Test_file_fixture.append_bytes path ("\n" ^ String.sub row 0 split);
    let first = read Index.empty_frontier in
    Alcotest.(check int) "partial row is not evidence" 1 (List.length first.rows);
    let ledger_dir = Dated_jsonl.base_dir store in
    Index.forget_for_ledger ~ledger_dir;
    Unix.unlink (Index.database_path ~ledger_dir);
    let restored = read first.frontier in
    Alcotest.(check int) "blank-line witness survives rebuild" 0 (List.length restored.rows);
    Test_file_fixture.append_bytes path (String.sub row split (String.length row - split) ^ "\n");
    let completed = read restored.frontier in
    Alcotest.(check (list string)) "only the now-complete row becomes new evidence" ["tail"]
      (tool_names (List.map (fun (row : _ Index.positioned) -> row.value) completed.rows)))
;;

let test_rows_after_keeps_only_the_projection () =
  with_tmp_log (fun () ->
    let module Index = Keeper_tool_call_index in
    let store = log_store () in
    write_rows store ~keeper:"alice" ~count:5 ~base_ts:(Unix.gettimeofday ()) ~label:"p";
    let seen = ref 0 in
    let project row =
      incr seen;
      match Safe_ops.json_string_opt "tool" row with
      | Some name when not (String.equal name "alice-p-2") -> Some name
      | Some _ | None -> None in
    match Index.rows_after ~store ~keeper_name:"alice" ~after:Index.empty_frontier ~project with
    | Error detail -> Alcotest.fail detail
    | Ok batch ->
      Alcotest.(check int) "every row passes through the projection" 5 !seen;
      Alcotest.(check (list string)) "only projected values stay, newest append first"
        ["alice-p-4"; "alice-p-3"; "alice-p-1"; "alice-p-0"]
        (List.map (fun (row : string Index.positioned) -> row.value) batch.rows))
;;

let test_read_index_recovers_after_scan_io_failure () =
  with_tmp_log (fun () ->
    let store = log_store () in
    write_rows store ~keeper:"alice" ~count:2 ~base_ts:(Unix.gettimeofday ()) ~label:"recovery";
    let calls = Atomic.make 0 in
    let result = Keeper_tool_call_index.For_testing.recent_rows
        ~before_scan:(fun ~path:_ ->
          ignore (Atomic.fetch_and_add calls 1);
          raise (Sys_error "injected ledger read failure"))
        ~store ~keeper_name:"alice" ~n:50 () in
    (match result with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "failed ledger read was reported as success");
    Alcotest.(check int) "one fresh-index retry" 2 (Atomic.get calls);
    Alcotest.(check bool) "failure leaves no derived index" false
      (Sys.file_exists
         (Keeper_tool_call_index.database_path ~ledger_dir:(Dated_jsonl.base_dir store)));
    Alcotest.(check int) "later reads recover with all authoritative rows" 2
      (List.length (index_rows store ~keeper_name:"alice" ())))
;;

let test_read_index_rejects_unlistable_month () =
  with_tmp_log (fun () ->
    let store = log_store () in
    write_rows store ~keeper:"alice" ~count:2 ~base_ts:(Unix.gettimeofday ()) ~label:"listing";
    let expected = tool_names (index_rows store ~keeper_name:"alice" ()) in
    let month_path =
      match Dated_jsonl.range_day_file_paths_result store
              ~since:"1970-01-01" ~until:"9999-12-31" with
      | Ok [ path ] -> Filename.dirname path
      | Ok _ -> Alcotest.fail "expected one ledger month"
      | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)
    in
    (* Replace the directory with a regular file. Sys.readdir fails even
       when tests run as root, unlike a permission-bit-only fault. The
       permissive enumerator used to swallow this as an empty month. *)
    let saved = month_path ^ ".saved" in
    Unix.rename month_path saved;
    let oc = open_out_bin month_path in
    close_out oc;
    Fun.protect
      ~finally:(fun () -> Sys.remove month_path; Unix.rename saved month_path)
      (fun () ->
        (match Dated_jsonl.range_day_file_paths_result store
                 ~since:"1970-01-01" ~until:"9999-12-31" with
         | Error (Dated_jsonl.Not_a_directory { path }) ->
           Alcotest.(check string) "failure identifies the selected month" month_path path
         | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)
         | Ok _ -> Alcotest.fail "unlistable month became successful enumeration");
        match Keeper_tool_call_index.recent_rows ~store ~keeper_name:"alice" ~n:50 () with
        | Error _ -> ()
        | Ok _ -> Alcotest.fail "unlistable month became an empty or partial answer");
    Alcotest.(check (list string)) "read recovers after directory restoration" expected
      (tool_names (index_rows store ~keeper_name:"alice" ())))
;;

let test_read_window_result_rejects_unreadable_month_and_day_file () =
  with_tmp_log (fun () ->
    let store = log_store () in
    write_rows store ~keeper:"alice" ~count:2 ~base_ts:(Unix.gettimeofday ()) ~label:"winerr";
    let day_path =
      match Dated_jsonl.range_day_file_paths_result store
              ~since:"1970-01-01" ~until:"9999-12-31" with
      | Ok [ path ] -> path
      | Ok _ -> Alcotest.fail "expected one ledger day file"
      | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)
    in
    let month_path = Filename.dirname day_path in
    let expected =
      match Keeper_tool_call_log.read_window_result ~keeper_name:"alice" ~window_hours:1.0 () with
      | Ok rows -> List.length rows
      | Error (Keeper_tool_call_log.Index_unavailable detail) ->
        Alcotest.fail ("expected readable window before fault injection: " ^ detail)
    in
    Alcotest.(check int) "baseline window count" 2 expected;
    (* 1. Replace selected month directory with a regular file (fails even as root). *)
    let saved_month = month_path ^ ".saved" in
    Unix.rename month_path saved_month;
    let oc = open_out_bin month_path in
    close_out oc;
    Fun.protect
      ~finally:(fun () ->
        Sys.remove month_path;
        Unix.rename saved_month month_path)
      (fun () ->
        match Keeper_tool_call_log.read_window_result ~keeper_name:"alice" ~window_hours:1.0 () with
        | Error (Keeper_tool_call_log.Index_unavailable _) -> ()
        | Ok _ -> Alcotest.fail "unreadable month dir returned Ok [] instead of Index_unavailable");
    (* 2. Replace selected day file with a directory (Non_regular_file even as root). *)
    let saved_day = day_path ^ ".saved" in
    Unix.rename day_path saved_day;
    Unix.mkdir day_path 0o700;
    Fun.protect
      ~finally:(fun () ->
        Unix.rmdir day_path;
        Unix.rename saved_day day_path)
      (fun () ->
        match Keeper_tool_call_log.read_window_result ~keeper_name:"alice" ~window_hours:1.0 () with
        | Error (Keeper_tool_call_log.Index_unavailable _) -> ()
        | Ok _ -> Alcotest.fail "unreadable day file returned Ok [] instead of Index_unavailable");
    (* 3. Recovers cleanly once files are restored. *)
    match Keeper_tool_call_log.read_window_result ~keeper_name:"alice" ~window_hours:1.0 () with
    | Ok rows -> Alcotest.(check int) "window count recovers" 2 (List.length rows)
    | Error (Keeper_tool_call_log.Index_unavailable detail) ->
      Alcotest.fail ("window read did not recover after restore: " ^ detail))
;;

let sqlite_data_version db =
  let stmt = Sqlite3.prepare db "PRAGMA data_version" in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t)) (fun () ->
    match Sqlite3.step stmt with
    | Sqlite3.Rc.ROW ->
      (match Sqlite3.column stmt 0 with
       | Sqlite3.Data.INT value -> Int64.to_int value
       | _ -> Alcotest.fail "PRAGMA data_version did not return an integer")
    | rc -> Alcotest.fail ("PRAGMA data_version failed: " ^ Sqlite3.Rc.to_string rc))
;;

let test_read_index_skips_sqlite_writes_on_unchanged_files () =
  with_tmp_log (fun () ->
    let store = log_store () in
    let ledger_dir = Dated_jsonl.base_dir store in
    let old_path = List.fold_left Filename.concat ledger_dir [ "2026-01"; "01.jsonl" ] in
    Jsonl_writer.append_jsonl ~path:old_path
      (`Assoc [ "keeper", `String "alice"; "tool", `String "historical"; "ts", `Float 1.0 ]);
    write_rows store ~keeper:"alice" ~count:2 ~base_ts:(Unix.gettimeofday ()) ~label:"live";
    Alcotest.(check int) "initial read indexes all rows" 3
      (List.length (index_rows store ~keeper_name:"alice" ()));
    let observer = Sqlite3.db_open ~mode:`READONLY (Keeper_tool_call_index.database_path ~ledger_dir) in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close observer : bool)) (fun () ->
      let v0 = sqlite_data_version observer in
      Alcotest.(check int) "warm unchanged read sees all rows" 3
        (List.length (index_rows store ~keeper_name:"alice" ()));
      let v1 = sqlite_data_version observer in
      Alcotest.(check int) "warm unchanged read performs no SQLite writes" v0 v1;
      Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
      Alcotest.(check int) "cold unchanged read sees all rows" 3
        (List.length (index_rows store ~keeper_name:"alice" ()));
      let v2 = sqlite_data_version observer in
      Alcotest.(check int) "cold unchanged read performs no SQLite writes" v1 v2;
      write_rows store ~keeper:"alice" ~count:1 ~base_ts:(Unix.gettimeofday ()) ~label:"appended";
      Alcotest.(check int) "append is indexed on next read" 4
        (List.length (index_rows store ~keeper_name:"alice" ()));
      let v3 = sqlite_data_version observer in
      Alcotest.(check bool) "changed file does write to SQLite" true (v3 > v2)))
;;

let test_read_index_warm_fast_path_detects_tampered_continuity () =
  with_tmp_log (fun () ->
    let store = log_store () in
    let ledger_dir = Dated_jsonl.base_dir store in
    write_rows store ~keeper:"alice" ~count:2 ~base_ts:(Unix.gettimeofday ()) ~label:"tamper";
    Alcotest.(check int) "initial read populates warm observation" 2
      (List.length (index_rows store ~keeper_name:"alice" ()));
    let continuity_dir = Filename.concat ledger_dir ".continuity" in
    let json_records =
      Sys.readdir continuity_dir
      |> Array.to_list
      |> List.filter (fun name -> Filename.check_suffix name ".json")
    in
    Alcotest.(check int) "one continuity record exists" 1 (List.length json_records);
    let record_path = Filename.concat continuity_dir (List.hd json_records) in
    let saved_bytes = Fs_compat.load_file record_path in
    (* Corrupt the continuity file while the ledger file and warm cache stay intact. *)
    Fs_compat.save_file record_path "{not-json";
    (match Keeper_tool_call_index.recent_rows ~store ~keeper_name:"alice" ~n:50 () with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "warm fast path ignored corrupted continuity record");
    (* Removing the continuity file while a cursor exists must also fail closed. *)
    Sys.remove record_path;
    (match Keeper_tool_call_index.recent_rows ~store ~keeper_name:"alice" ~n:50 () with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "warm fast path ignored deleted continuity record");
    (* Replacing the continuity file with a symlink must also fail closed. *)
    let target_path = Filename.concat continuity_dir "symlink-target.tmp" in
    Fs_compat.save_file target_path saved_bytes;
    Unix.symlink target_path record_path;
    (match Keeper_tool_call_index.recent_rows ~store ~keeper_name:"alice" ~n:50 () with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "warm fast path accepted symlink continuity record");
    Sys.remove record_path;
    Sys.remove target_path;
    Fs_compat.save_file record_path saved_bytes;
    Alcotest.(check int) "restored continuity record recovers cleanly" 2
      (List.length (index_rows store ~keeper_name:"alice" ()));
    let frontier_before =
      match Keeper_tool_call_index.current_frontier ~store ~keeper_name:"alice" with
      | Ok frontier -> frontier
      | Error detail -> Alcotest.fail ("frontier before tamper failed: " ^ detail)
    in
    (* Mutating prefix_digest to another valid 64-hex digest while the ledger
       file stays unchanged must reject the warm observation and start a new
       generation rather than preserving the old frontier. *)
    let mutated_bytes =
      match Yojson.Safe.from_string saved_bytes with
      | `Assoc fields ->
        let replaced =
          List.map
            (fun (k, v) ->
              if String.equal k "prefix_digest" then
                let bogus =
                  match v with
                  | `String digest when String.length digest > 0 && digest.[0] = '0' ->
                    "1" ^ String.sub digest 1 (String.length digest - 1)
                  | `String digest when String.length digest > 0 ->
                    "0" ^ String.sub digest 1 (String.length digest - 1)
                  | _ -> String.make 64 '0'
                in
                k, `String bogus
              else k, v)
            fields
        in
        Yojson.Safe.to_string (`Assoc replaced)
      | _ -> Alcotest.fail "saved continuity record was not a JSON object"
    in
    (match Fs_compat.save_file_atomic_strict record_path mutated_bytes with
     | Ok () -> ()
     | Error detail -> Alcotest.fail ("failed to write mutated continuity: " ^ detail));
    Alcotest.(check int) "tampered prefix_digest rebuilds and returns all rows" 2
      (List.length (index_rows store ~keeper_name:"alice" ()));
    let frontier_after =
      match Keeper_tool_call_index.current_frontier ~store ~keeper_name:"alice" with
      | Ok frontier -> frontier
      | Error detail -> Alcotest.fail ("frontier after tamper failed: " ^ detail)
    in
    Alcotest.(check bool)
      "tampered prefix_digest starts a new generation"
      false
      (Keeper_tool_call_index.equal_frontiers frontier_before frontier_after))
;;

let suites =
  [ ( "read index"
    , [ eio_test "read_recent returns every row the store holds"
            test_read_recent_returns_every_row_the_store_holds
      ; eio_test "read_recent picks up rows appended between reads"
            test_read_recent_picks_up_rows_appended_between_reads
      ; eio_test "read_recent rebuilds a removed index"
            test_read_recent_rebuilds_a_removed_index
      ; eio_test "frontier reads only new append positions and restores independently"
            test_frontier_reads_only_new_positions_and_restores
      ; eio_test "frontier restarts replaced and truncated files"
            test_frontier_restarts_replaced_and_truncated_files
      ; eio_test "frontier restarts a same-inode rewrite"
            (test_frontier_restarts_a_same_inode_rewrite ~reader:The_first_reader ~grow:false
               ~rebuild:false)
      ; eio_test "frontier restarts a larger same-inode rewrite"
            (test_frontier_restarts_a_same_inode_rewrite ~reader:The_first_reader ~grow:true
               ~rebuild:false)
      ; eio_test "a later process restarts a larger same-inode rewrite"
            (test_frontier_restarts_a_same_inode_rewrite ~reader:A_later_process ~grow:true
               ~rebuild:false)
      ; eio_test "a later process that read it all restarts a larger same-inode rewrite"
            (test_frontier_restarts_a_same_inode_rewrite ~reader:A_later_process_that_read_it_all
               ~grow:true ~rebuild:false)
      ; eio_test "frontier sees larger rewrite even after index loss"
            (test_frontier_restarts_a_same_inode_rewrite ~reader:The_first_reader ~grow:true
               ~rebuild:true)
      ; eio_test "a grown file is checked from its last row"
            (test_an_edited_line_in_an_append_only_file ~grow:true)
      ; eio_test "a file that changed without growing is checked whole"
            (test_an_edited_line_in_an_append_only_file ~grow:false)
      ; eio_test "a row that lands as a scan ends is in the next read"
            test_a_row_that_lands_as_a_scan_ends_is_in_the_next_read
      ; eio_test "a read hands over what the file gained"
            test_a_read_hands_over_what_the_file_gained
      ; eio_test "frontier restarts a rewrite during the scan"
            (test_frontier_restarts_a_rewrite_during_the_scan ~grow:false)
      ; eio_test "frontier restarts a rewrite and an append during the scan"
            (test_frontier_restarts_a_rewrite_during_the_scan ~grow:true)
      ; eio_test "frontier survives index file deletion"
            (test_frontier_survives_disposable_index_rebuild ~schema_mismatch:false)
      ; eio_test "frontier survives schema replacement"
            (test_frontier_survives_disposable_index_rebuild ~schema_mismatch:true)
      ; eio_test "continuity metadata follows data retention"
            test_continuity_follows_ledger_retention
      ; eio_test "continuity includes blank lines and waits for complete rows"
            test_continuity_preserves_blank_and_incomplete_lines
      ; eio_test "rows_after keeps only what the projection returns"
            test_rows_after_keeps_only_the_projection
      ; eio_test "execution lookup covers history, keeper isolation and duplicate identities"
            test_execution_lookup_covers_complete_ledger
      ; eio_test "index includes a segment rotated during enumeration"
            test_index_includes_a_segment_rotated_during_enumeration
      ; eio_test "index keeps its database when the current file rotates during its scan"
            test_index_keeps_its_database_when_the_current_file_rotates_during_its_scan
      ; eio_test "selected segment replacement keeps the index" test_index_rechecks_a_selected_segment
      ; eio_test "new current file after a rotation gap" test_index_reads_the_first_row_after_a_rotation_gap
      ; eio_test "retention keeps the index" test_index_handles_retention_during_a_scan
      ; eio_test "a moving snapshot yields to the next reader" test_index_yields_a_moving_snapshot
      ; eio_test "execution lookup preserves unordered duplicate evidence ordering"
            test_execution_lookup_orders_only_matches
      ; eio_test "execution lookup uses both composite index keys"
            test_execution_lookup_uses_both_index_keys
      ; eio_test "execution lookup rebuilds changed files and obsolete schema"
            test_execution_lookup_rebuilds_changed_ledger
      ; eio_test "execution lookup revalidates indexed execution identity"
            test_execution_lookup_revalidates_indexed_identity
      ; eio_test "concurrent fibers read outside the scheduler"
            test_read_index_concurrent_fibers
      ; eio_test "replacement and shrink retire every old row"
            test_read_index_rewritten_files
      ; eio_test "wrong schema version rebuilds derived rows"
            test_read_index_rebuilds_wrong_schema_version
      ; eio_test "scan I/O failure closes and recovers the index"
            test_read_index_recovers_after_scan_io_failure
      ; eio_test "unlistable month is an error, not a deleted ledger"
            test_read_index_rejects_unlistable_month
      ; eio_test "read_window_result rejects unreadable month dir and day file"
            test_read_window_result_rejects_unreadable_month_and_day_file
      ; eio_test "unchanged warm and cold reads skip SQLite write transactions"
            test_read_index_skips_sqlite_writes_on_unchanged_files
      ; eio_test "warm fast path still rejects tampered or missing continuity records"
            test_read_index_warm_fast_path_detects_tampered_continuity
      ] )
  ]
