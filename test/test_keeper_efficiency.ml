(** Tests for the per-Keeper month aggregation over the cost ledger and the
    tool-call ledger.

    The contract under test ([Keeper_efficiency]):
      - turns are distinct (agent, keeper_turn_id) pairs over cost rows
      - token/cost sums add only Resolved_delta / Resolved_attempt_delta rows
      - raw observations count a turn but never add spend
      - tool rows: record_kind = tool_call only, typed disposition classes
      - the per-day boundary cache is exact: appended rows appear on the
        next call, a rewritten (shrunk) day file is recomputed from zero,
        and a corrupt cache rebuilds
      - the record_kind strings stay pinned to Keeper_tool_call_log's own
        classifier, since this module decodes that ledger without
        depending on the [masc] library *)

open Alcotest

module KE = Keeper_efficiency
module CL = Cost_ledger

let counter = ref 0

let tmpdir prefix =
  incr counter;
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "%s_%d_%d_%.0f" prefix !counter (Unix.getpid ()) (Unix.time ()))
  in
  Unix.mkdir dir 0o755;
  dir
;;

let with_masc_root f =
  let dir = tmpdir "keeper_efficiency" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree dir with _ -> ())
    (fun () -> f dir)
;;

let costs_store root = CL.store_of_masc_root root

let tool_store root =
  Dated_jsonl.open_store
    Dated_jsonl.Store.(at (root_of_masc_dir root) Root.Tool_calls)
;;

type projection = Resolved | Resolved_attempt | Raw_turn_total | Raw_per_request

let cost_row ~agent ~turn ~input_tokens ~output_tokens ~cost_usd projection : CL.t =
  let identity : CL.inference_identity =
    { trace_id = "trace-test"; keeper_turn_id = turn; agent_core_turn_ordinal = 0 }
  in
  let usage_projection =
    match projection with
    | Resolved -> CL.Resolved_delta
    | Resolved_attempt ->
      CL.Resolved_attempt_delta
        { routing_run_id = "run-test"
        ; lane_attempt_index = 0
        ; runtime_id = "runtime-test"
        ; reading_index = 0
        }
    | Raw_turn_total -> CL.Raw_observation Runtime_usage_scope.Turn_total
    | Raw_per_request -> CL.Raw_observation Runtime_usage_scope.Per_request
  in
  { CL.agent = agent
  ; task_id = None
  ; model = "test-model"
  ; usage = CL.Usage_reported { input_tokens; output_tokens; cost_usd }
  ; usage_projection
  ; timestamp = "2026-10-03T00:00:00Z"
  ; ts_unix = 1791000000.0
  ; source = CL.Auto_trajectory identity
  }
;;

let tool_row ?(record_kind = "tool_call") ?(keeper = "polisher") ?(disposition = "completed")
    ?(duration_ms = 10.0) () =
  `Assoc
    ([ ("ts", `Float 1791000000.0)
     ; ("record_kind", `String record_kind)
     ; ("keeper", `String keeper)
     ; ("tool", `String "Execute")
     ; ("duration_ms", `Float duration_ms)
     ]
    @
    match disposition with
    | "none" -> []
    | d -> [ ("disposition", `String d) ])
;;

(* [Dated_jsonl.append] files rows under the wall clock's own month and day,
   so the fixtures land in today's day file and every query below uses the
   wall clock's month rather than a hard-coded one. *)
let today_month () =
  let t = Unix.gmtime (Unix.time ()) in
  Printf.sprintf "%04d-%02d" (t.Unix.tm_year + 1900) (t.Unix.tm_mon + 1)
;;

let today_day_file store_dir =
  let t = Unix.gmtime (Unix.time ()) in
  Filename.concat store_dir
    (Printf.sprintf "%04d-%02d/%02d.jsonl" (t.Unix.tm_year + 1900) (t.Unix.tm_mon + 1) t.Unix.tm_mday)
;;

let keeper_row view name =
  List.find_opt (fun (k : KE.keeper_month) -> String.equal k.keeper name) view.KE.keepers
;;

let near label expected actual =
  check bool label true (Float.abs (expected -. actual) < 1e-9)
;;

let month_tests =
  [ ( "aggregates resolved spend, distinct turns, and tool classes"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          Dated_jsonl.append costs
            (CL.to_json (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:100
                           ~output_tokens:50 ~cost_usd:0.5 Resolved));
          (* The same turn under a resolved attempt reading: the turn stays
             counted once; the attempt's spend adds. *)
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:10 ~output_tokens:5
                  ~cost_usd:0.1 Resolved_attempt));
          (* A raw turn_total observation: turn 2 counts, its tokens do not. *)
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"polisher" ~turn:2 ~input_tokens:999 ~output_tokens:999
                  ~cost_usd:9.9 Raw_turn_total));
          (* Malformed rows are skipped, as ledger reads skip them. *)
          Dated_jsonl.append costs (`String "not-an-object");
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"quiet-fixture" ~turn:7 ~input_tokens:1 ~output_tokens:2
                  ~cost_usd:0.0 Resolved));
          let tools = tool_store root in
          Dated_jsonl.append tools (tool_row ~keeper:"polisher" ~duration_ms:100.0 ());
          Dated_jsonl.append tools
            (tool_row ~keeper:"polisher" ~disposition:"failed" ~duration_ms:50.0 ());
          Dated_jsonl.append tools (tool_row ~record_kind:"composition_run" ~keeper:"polisher" ());
          Dated_jsonl.append tools (tool_row ~record_kind:"lifecycle_event" ~keeper:"polisher" ());
          Dated_jsonl.append tools (tool_row ~keeper:"quiet-fixture" ~disposition:"deferred" ());
          Dated_jsonl.append tools (tool_row ~keeper:"quiet-fixture" ~disposition:"none" ());
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check int "days_covered" 1 view.KE.days_covered;
          let polisher = keeper_row view "polisher" |> Option.get in
          check int "polisher turns" 2 polisher.KE.turns;
          check int "polisher input_tokens" 110 polisher.KE.input_tokens;
          check int "polisher output_tokens" 55 polisher.KE.output_tokens;
          near "polisher cost_usd" 0.6 polisher.KE.cost_usd;
          check int "polisher calls" 2 polisher.KE.calls;
          check int "polisher failed" 1 polisher.KE.failed;
          check int "polisher deferred" 0 polisher.KE.deferred;
          near "polisher tool_ms" 150.0 polisher.KE.tool_ms;
          let quiet = keeper_row view "quiet-fixture" |> Option.get in
          check int "quiet-fixture turns" 1 quiet.KE.turns;
          check int "quiet-fixture calls" 2 quiet.KE.calls;
          check int "quiet-fixture deferred" 1 quiet.KE.deferred;
          check int "fleet turns_total" 3 view.KE.fleet.KE.turns_total;
          near "fleet calls_per_turn" (4.0 /. 3.0) view.KE.fleet.KE.calls_per_turn) )
  ; ( "a cost of zero that the row names as reported is complete; an unreported one is not"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ "cost_status_reason", `String "agent_core_reported_cost" ]
               (cost_row ~agent:"free-keeper" ~turn:1 ~input_tokens:100
                  ~output_tokens:10 ~cost_usd:0.0 Resolved));
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ "cost_status_reason", `String "agent_core_cost_unreported" ]
               (cost_row ~agent:"silent-keeper" ~turn:1 ~input_tokens:100
                  ~output_tokens:10 ~cost_usd:0.0 Resolved));
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check bool "reported zero cost is complete" true
            (keeper_row view "free-keeper" |> Option.get).KE.cost_complete;
          check bool "unreported cost is incomplete" false
            (keeper_row view "silent-keeper" |> Option.get).KE.cost_complete))
  ; ( "appended rows count once across calls; a shrunk day file rebuilds"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          Dated_jsonl.append costs
            (CL.to_json (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:1
                           ~output_tokens:1 ~cost_usd:0.0 Resolved));
          let tools = tool_store root in
          Dated_jsonl.append tools (tool_row ~keeper:"polisher" ());
          let first = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check int "first turns" 1 ((keeper_row first "polisher" |> Option.get).KE.turns);
          check int "first calls" 1 ((keeper_row first "polisher" |> Option.get).KE.calls);
          (* Growth: the second call reads only the appended tail. *)
          Dated_jsonl.append costs
            (CL.to_json (cost_row ~agent:"polisher" ~turn:2 ~input_tokens:1
                           ~output_tokens:1 ~cost_usd:0.0 Resolved));
          Dated_jsonl.append tools (tool_row ~keeper:"polisher" ());
          let second = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check int "second turns" 2 ((keeper_row second "polisher" |> Option.get).KE.turns);
          check int "second calls" 2 ((keeper_row second "polisher" |> Option.get).KE.calls);
          (* Rewrite: the day file shrinks below the cached boundary, so the
             day is recomputed from zero instead of double-counting. *)
          Fs_compat.save_file
            (today_day_file (Filename.concat root "costs"))
            (Yojson.Safe.to_string
               (CL.to_json
                  (cost_row ~agent:"polisher" ~turn:9 ~input_tokens:1 ~output_tokens:1
                     ~cost_usd:0.0 Resolved))
             ^ "\n");
          Fs_compat.save_file
            (today_day_file (Filename.concat root "tool_calls"))
            (Yojson.Safe.to_string (tool_row ~keeper:"polisher" ()) ^ "\n");
          let third = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check int "after rewrite turns" 1
            ((keeper_row third "polisher" |> Option.get).KE.turns);
          check int "after rewrite calls" 1
            ((keeper_row third "polisher" |> Option.get).KE.calls);
          (* Removal: deleting the day file invalidates the cached day
             boundary and recomputes the day from the remaining files. *)
          Sys.remove (today_day_file (Filename.concat root "costs"));
          Sys.remove (today_day_file (Filename.concat root "tool_calls"));
          let fourth = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check int "after removal days_covered" 0 fourth.KE.days_covered;
          check int "after removal keepers" 0 (List.length fourth.KE.keepers)) )
  ; ( "unchanged observations keep the projection file; new rows publish"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let month = today_month () in
          let read () = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          let empty = read () in
          check int "initial empty projection" 0 empty.KE.days_covered;
          let path = KE.cache_path ~masc_root:root ~month |> Result.get_ok in
          (* Hold the old inode open so replacement cannot reuse its number. *)
          let channel = open_in_bin path in
          Fun.protect ~finally:(fun () -> close_in channel) (fun () ->
              let original = Unix.fstat (Unix.descr_of_in_channel channel) in
              let unchanged = read () in
              check int "unchanged empty totals" 0 unchanged.KE.days_covered;
              let after_read = Unix.stat path in
              check bool "unchanged cache is not replaced" true
                (original.st_dev = after_read.st_dev && original.st_ino = after_read.st_ino);
              Dated_jsonl.append (tool_store root) (tool_row ~keeper:"polisher" ());
              let updated = read () in
              check int "new call appears" 1 ((keeper_row updated "polisher" |> Option.get).KE.calls);
              let after_append = Unix.stat path in
              check bool "new boundary publishes cache" true
                (original.st_dev <> after_append.st_dev || original.st_ino <> after_append.st_ino));
          let channel = open_in_bin path in
          Fun.protect ~finally:(fun () -> close_in channel) (fun () ->
              let original = Unix.fstat (Unix.descr_of_in_channel channel) in
              let unchanged = read () in
              check int "call is not counted again" 1 ((keeper_row unchanged "polisher" |> Option.get).KE.calls);
              let after_read = Unix.stat path in
              check bool "populated cache is not replaced" true
                (original.st_dev = after_read.st_dev && original.st_ino = after_read.st_ino))) )
  ; ( "a corrupt cache rebuilds from the ledgers"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          Dated_jsonl.append costs
            (CL.to_json (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:5
                           ~output_tokens:6 ~cost_usd:0.25 Resolved));
          let tools = tool_store root in
          Dated_jsonl.append tools (tool_row ~keeper:"polisher" ~duration_ms:10.0 ());
          let (_ : KE.month_view) = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          let cache = KE.cache_path ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          Fs_compat.save_file cache "{ not json";
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          let row = keeper_row view "polisher" |> Option.get in
          check int "rebuilt turns" 1 row.KE.turns;
          check int "rebuilt input_tokens" 5 row.KE.input_tokens;
          check int "rebuilt calls" 1 row.KE.calls;
          (* A structurally partial cache (valid turn_ids and today's day, but
             corrupted or missing cursor lists for a ledger whose totals are
             present) must rebuild from zero rather than folding from offset 0
             on top of the cached keeper totals. *)
          let day_num = (Unix.gmtime (Unix.time ())).Unix.tm_mday in
          let tool_path = today_day_file (Filename.concat root "tool_calls") in
          let tool_size = (Unix.stat tool_path).Unix.st_size in
          let broken_cursors =
            Printf.sprintf
              {|{"schema":"masc.keeper-efficiency-cache/v3","month":%S,"days":[{"day":%d,"section":{"day":%d,"costs_cursors":"corrupt","tool_cursors":[{"path":%S,"boundary":%d}],"turn_ids":[{"agent":"polisher","turn":1}],"keepers":[{"keeper":"polisher","turns":1,"input_tokens":5,"output_tokens":6,"cost_usd":0.25,"calls":1,"failed":0,"deferred":0,"tool_ms":10.0}]}}]}|}
              (today_month ()) day_num day_num tool_path tool_size
          in
          Fs_compat.save_file cache broken_cursors;
          let view_after_corrupt =
            KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok
          in
          let row_after_corrupt = keeper_row view_after_corrupt "polisher" |> Option.get in
          check int "corrupt cursor does not double-count input_tokens" 5
            row_after_corrupt.KE.input_tokens;
          (* Missing only one ledger's cursor list while retaining both ledgers'
             totals must also be rejected and rebuilt instead of replaying the
             cursorless ledger on top of cached totals. *)
          let missing_cost_cursor_only =
            Printf.sprintf
              {|{"schema":"masc.keeper-efficiency-cache/v3","month":%S,"days":[{"day":%d,"section":{"day":%d,"costs_cursors":[],"tool_cursors":[{"path":%S,"boundary":%d}],"turn_ids":[{"agent":"polisher","turn":1}],"keepers":[{"keeper":"polisher","turns":1,"input_tokens":5,"output_tokens":6,"cost_usd":0.25,"calls":1,"failed":0,"deferred":0,"tool_ms":10.0}]}}]}|}
              (today_month ()) day_num day_num tool_path tool_size
          in
          Fs_compat.save_file cache missing_cost_cursor_only;
          let view_after_missing_one =
            KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok
          in
          let row_after_missing_one =
            keeper_row view_after_missing_one "polisher" |> Option.get
          in
          check int "empty cost cursor with cost state does not double-count" 5
            row_after_missing_one.KE.input_tokens;
          check int "tool calls stay single-counted" 1
            row_after_missing_one.KE.calls;
          (* A section with positive cost cursors and keepers[].turns = 1 whose
             turn_ids were corrupted to [] must also be rejected and rebuilt so
             a subsequent attempt for turn 1 does not double-count turns. *)
          let cost_path = today_day_file (Filename.concat root "costs") in
          let cost_size = (Unix.stat cost_path).Unix.st_size in
          let empty_turn_ids_with_turn =
            Printf.sprintf
              {|{"schema":"masc.keeper-efficiency-cache/v3","month":%S,"days":[{"day":%d,"section":{"day":%d,"costs_cursors":[{"path":%S,"boundary":%d}],"tool_cursors":[{"path":%S,"boundary":%d}],"turn_ids":[],"keepers":[{"keeper":"polisher","turns":1,"input_tokens":5,"output_tokens":6,"cost_usd":0.25,"calls":1,"failed":0,"deferred":0,"tool_ms":10.0}]}}]}|}
              (today_month ()) day_num day_num cost_path cost_size tool_path tool_size
          in
          Fs_compat.save_file cache empty_turn_ids_with_turn;
          Dated_jsonl.append costs
            (CL.to_json (cost_row ~agent:"polisher" ~turn:1
                           ~input_tokens:3 ~output_tokens:4 ~cost_usd:0.15 Resolved_attempt));
          let view_after_turn_id_mismatch =
            KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok
          in
          let row_after_turn_id_mismatch =
            keeper_row view_after_turn_id_mismatch "polisher" |> Option.get
          in
          check int "rebuilt turn_ids deduplicates same turn across attempts" 1
            row_after_turn_id_mismatch.KE.turns;
          check int "both attempts' input_tokens summed" 8
            row_after_turn_id_mismatch.KE.input_tokens;
          (* Duplicate cursor paths ([boundary=0; boundary=size]) must be rejected
             so fold_day_store does not use the first (0) boundary and replay
             already-counted rows on top of cached totals. *)
          let cost_size_now = (Unix.stat cost_path).Unix.st_size in
          let dup_tool_cursors =
            Printf.sprintf
              {|{"schema":"masc.keeper-efficiency-cache/v3","month":%S,"days":[{"day":%d,"section":{"day":%d,"costs_cursors":[{"path":%S,"boundary":%d}],"tool_cursors":[{"path":%S,"boundary":0},{"path":%S,"boundary":%d}],"turn_ids":[{"agent":"polisher","turn":1}],"keepers":[{"keeper":"polisher","turns":1,"input_tokens":8,"output_tokens":10,"cost_usd":0.40,"calls":1,"failed":0,"deferred":0,"tool_ms":10.0}]}}]}|}
              (today_month ()) day_num day_num cost_path cost_size_now
              tool_path tool_path tool_size
          in
          Fs_compat.save_file cache dup_tool_cursors;
          let view_after_dup =
            KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok
          in
          let row_after_dup = keeper_row view_after_dup "polisher" |> Option.get in
          check int "duplicate tool cursor paths do not double-count calls" 1
            row_after_dup.KE.calls;
          (* A multi-file day (DD.001.jsonl + DD.jsonl) whose cached totals
             already include both files (calls=2) but whose cache lost one cursor
             must rebuild the day rather than replaying the untracked file into
             calls=3. *)
          let rotated_tool_path =
            Filename.concat (Filename.dirname tool_path)
              (Printf.sprintf "%02d.001.jsonl" day_num)
          in
          Fs_compat.save_file rotated_tool_path
            (Yojson.Safe.to_string (tool_row ~keeper:"polisher" ~duration_ms:10.0 ()) ^ "\n");
          let rotated_size = (Unix.stat rotated_tool_path).Unix.st_size in
          let missing_second_tool_cursor =
            Printf.sprintf
              {|{"schema":"masc.keeper-efficiency-cache/v3","month":%S,"days":[{"day":%d,"section":{"day":%d,"costs_cursors":[{"path":%S,"boundary":%d}],"tool_cursors":[{"path":%S,"boundary":%d}],"turn_ids":[{"agent":"polisher","turn":1}],"keepers":[{"keeper":"polisher","turns":1,"input_tokens":8,"output_tokens":10,"cost_usd":0.40,"calls":2,"failed":0,"deferred":0,"tool_ms":20.0}]}}]}|}
              (today_month ()) day_num day_num cost_path cost_size_now
              rotated_tool_path rotated_size
          in
          Fs_compat.save_file cache missing_second_tool_cursor;
          let view_after_multi_file =
            KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok
          in
          let row_after_multi_file =
            keeper_row view_after_multi_file "polisher" |> Option.get
          in
          check int "multi-file missing cursor rebuilds to 2 calls instead of 3" 2
            row_after_multi_file.KE.calls;
          (* A dangling symlink replacing a day file must return Error and
             preserve the cached file rather than folding 0 bytes and discarding
             cached totals. *)
          let saved_cache_before_symlink = Fs_compat.load_file cache in
          Sys.remove rotated_tool_path;
          Unix.symlink (Filename.concat root "missing-target.jsonl") rotated_tool_path;
          Fun.protect
            ~finally:(fun () -> try Unix.unlink rotated_tool_path with _ -> ())
            (fun () ->
               check bool "dangling day-file symlink returns Error" true
                 (Result.is_error
                    (KE.read_month ~masc_root:root ~month:(today_month ())));
               check string "cache preserved across symlink error"
                 saved_cache_before_symlink (Fs_compat.load_file cache))) )
  ; ( "negative or overflowing tool duration is clamped so TUI decoder accepts month_view_to_json"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let tools = tool_store root in
          Dated_jsonl.append tools (tool_row ~keeper:"polisher" ~duration_ms:(-25.0) ());
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          let row = keeper_row view "polisher" |> Option.get in
          near "negative duration clamped to 0" 0.0 row.KE.tool_ms;
          check bool "view json is a valid object" true
            (match KE.month_view_to_json view with `Assoc _ -> true | _ -> false);
          Dated_jsonl.append tools (tool_row ~keeper:"polisher" ~duration_ms:1e308 ());
          Dated_jsonl.append tools (tool_row ~keeper:"polisher" ~duration_ms:1e308 ());
          let view_overflow =
            KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok
          in
          let row_overflow = keeper_row view_overflow "polisher" |> Option.get in
          check bool "overflowing tool_ms saturates to finite float" true
            (Float.is_finite row_overflow.KE.tool_ms);
          check bool "saturated view json serializes cleanly" true
            (String.length (Yojson.Safe.to_string (KE.month_view_to_json view_overflow)) > 0)) )
  ; ( "invalid month is an error; empty ledgers are an empty view"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          check bool "invalid month errors" true
            (Result.is_error (KE.read_month ~masc_root:root ~month:"2026-13"));
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          check int "empty view keepers" 0 (List.length view.KE.keepers);
          check int "empty view days" 0 view.KE.days_covered;
          check int "empty fleet turns" 0 view.KE.fleet.KE.turns_total) )
  ; ( "view json carries the response schema"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          match KE.month_view_to_json view with
          | `Assoc fields ->
            (match List.assoc_opt "schema" fields with
             | Some (`String schema) ->
               check string "view schema" "masc.keeper-efficiency/v1" schema
             | other ->
               Alcotest.failf "unexpected schema member: %s"
                 (Yojson.Safe.to_string (Option.value other ~default:`Null)))
          | other ->
            Alcotest.failf "unexpected view json: %s" (Yojson.Safe.to_string other)) )
  ; ( "record_kind strings stay pinned to the ledger's own classifier"
    , `Quick
    , fun () ->
      let classified s expected =
        match (Masc.Keeper_tool_call_log.record_kind_of_string s, expected) with
        | Some Masc.Keeper_tool_call_log.Tool_call, "tool_call" -> true
        | Some Masc.Keeper_tool_call_log.Composition_run, "composition_run" -> true
        | Some Masc.Keeper_tool_call_log.Lifecycle_event, "lifecycle_event" -> true
        | _ -> false
      in
      check bool "tool_call" true (classified "tool_call" "tool_call");
      check bool "composition_run" true (classified "composition_run" "composition_run");
      check bool "lifecycle_event" true (classified "lifecycle_event" "lifecycle_event") )
  ]

(* The server runs [read_month] as a job of an executor-pool worker, where
   several jobs are fibers of one domain. A read from a fiber suspends while
   it holds the lock -- its cache write runs as a system-thread job -- so the
   next read on that domain starts while the first still holds it (#52360).
   The test installs an Eio filesystem as the server does, which adds a
   suspension at each day file. *)
let overlap_tests =
  [ ( "reads that overlap on one domain all answer"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          Dated_jsonl.append (costs_store root)
            (CL.to_json (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:1
                           ~output_tokens:1 ~cost_usd:0.0 Resolved));
          Dated_jsonl.append (tool_store root) (tool_row ~keeper:"polisher" ());
          Eio_main.run @@ fun env ->
          Fs_compat.set_fs (Eio.Stdenv.fs env);
          Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
              let read () = KE.read_month ~masc_root:root ~month:(today_month ()) in
              let answers = Eio.Fiber.List.map read [ (); (); () ] in
              List.iteri
                (fun index answer ->
                  match answer with
                  | Error detail -> Alcotest.failf "read %d: %s" (index + 1) detail
                  | Ok view ->
                    let polisher = keeper_row view "polisher" |> Option.get in
                    check int (Printf.sprintf "read %d turns" (index + 1)) 1
                      polisher.KE.turns;
                    check int (Printf.sprintf "read %d calls" (index + 1)) 1
                      polisher.KE.calls)
                answers)) )
  ]

(* RFC a-fiber-that-suspends-while-holding-an-os-mutex-fails-at-unlock §6.1
   case 8. Before #52362 one Stdlib.Mutex covered all of [read_month]. An
   Os_mutex over the same span fails a single read on every run, with
   nothing overlapping it. The backend is posix, the one masc pins (D6). *)
let os_mutex_tests =
  [ ( "one read under an Os_mutex fails without an overlap"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          Dated_jsonl.append (costs_store root)
            (CL.to_json (cost_row ~agent:"polisher" ~turn:1 ~input_tokens:1
                           ~output_tokens:1 ~cost_usd:0.0 Resolved));
          Dated_jsonl.append (tool_store root) (tool_row ~keeper:"polisher" ());
          Eio_posix.run @@ fun env ->
          Fs_compat.set_fs (Eio.Stdenv.fs env);
          Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
              let month_lock = Os_mutex.create ~name:"keeper-efficiency-month" () in
              match
                Os_mutex.protect month_lock (fun () ->
                    KE.read_month ~masc_root:root ~month:(today_month ()))
              with
              | Ok _ -> Alcotest.fail "the read ran to the end"
              | Error detail -> Alcotest.failf "the read ran to the end: %s" detail
              | exception Os_mutex.Held_across_suspension { body_raised = None; _ } -> ()
              | exception
                  Os_mutex.Held_across_suspension { body_raised = Some (exn, _); _ } ->
                Alcotest.failf "the read raised %s" (Printexc.to_string exn))) )
  ]

let cache_and_window_tests =
  [ ( "emits nullable cache telemetry, MTD window bounds, and registered/active_only filtering"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          (* Active keeper with cache tokens reported on turn 1 (75% hit) and absent on turn 2 *)
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:
                 [ "cache_read_tokens", `Int 750
                 ; "cache_creation_tokens", `Int 100
                 ]
               (cost_row ~agent:"active-keeper" ~turn:1 ~input_tokens:1000
                  ~output_tokens:100 ~cost_usd:0.50 Resolved));
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"active-keeper" ~turn:2 ~input_tokens:500
                  ~output_tokens:50 ~cost_usd:0.25 Resolved));
          (* Retired keeper with no cache telemetry reported at all *)
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"retired-keeper" ~turn:1 ~input_tokens:400
                  ~output_tokens:40 ~cost_usd:0.10 Resolved));
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:
                 [ "cost_status_reason", `String "agent_core_cost_unreported" ]
               (cost_row ~agent:"retired-keeper" ~turn:2 ~input_tokens:400
                  ~output_tokens:40 ~cost_usd:0.0 Resolved));
          let month = today_month () in
          let view = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          let active_row = keeper_row view "active-keeper" |> Option.get in
          check (option int) "active cache_read_tokens" (Some 750)
            active_row.KE.cache_read_tokens;
          check (option int) "active cache_creation_tokens" (Some 100)
            active_row.KE.cache_creation_tokens;
          (* Paired input is 1000 (not 1500), so cache_hit_pct = 75.0 *)
          near "active cache_hit_pct" 75.0 (Option.get active_row.KE.cache_hit_pct);
          check int "active paired read" 750 active_row.KE.cache_paired_read_tokens;
          check int "active paired input" 1000 active_row.KE.cache_paired_input_tokens;
          let retired_row = keeper_row view "retired-keeper" |> Option.get in
          check (option int) "retired cache_read_tokens stays None" None
            retired_row.KE.cache_read_tokens;
          check (option int) "retired cache_creation_tokens stays None" None
            retired_row.KE.cache_creation_tokens;
          check bool "retired cache_hit_pct stays None" true
            (Option.is_none retired_row.KE.cache_hit_pct);
          check bool "active cost is complete" true active_row.KE.cost_complete;
          check bool "retired cost is incomplete" false retired_row.KE.cost_complete;
          check bool "unpriced row makes fleet cost incomplete" false view.KE.fleet.KE.cost_complete;
          let open Yojson.Safe.Util in
          (* Full JSON with registered_keepers *)
          let full_json =
            KE.month_view_to_json ~registered_keepers:[ "active-keeper" ] view
          in
          check bool "fleet cost completeness is on the wire" false
            (full_json |> member "fleet" |> member "cost_complete" |> to_bool);
          check string "window_kind" "month_mtd" (full_json |> member "window_kind" |> to_string);
          check string "window_start" (month ^ "-01T00:00:00Z")
            (full_json |> member "window_start" |> to_string);
          check bool "window_end non-empty ISO" true
            (String.length (full_json |> member "window_end" |> to_string) >= 20);
          check bool "active_only false" false (full_json |> member "active_only" |> to_bool);
          let rows = full_json |> member "keepers" |> to_list in
          check int "both keepers present when active_only=false" 2 (List.length rows);
          let find_json name =
            List.find (fun r -> String.equal (r |> member "keeper" |> to_string) name) rows
          in
          check bool "active registered=true" true
            (find_json "active-keeper" |> member "registered" |> to_bool);
          check bool "retired registered=false" false
            (find_json "retired-keeper" |> member "registered" |> to_bool);
          check bool "retired cache_hit_pct serialized as null" true
            (find_json "retired-keeper" |> member "cache_hit_pct" = `Null);
          check int "active paired read in wire" 750
            (find_json "active-keeper" |> member "cache_paired_read_tokens" |> to_int);
          check int "active paired input in wire" 1000
            (find_json "active-keeper" |> member "cache_paired_input_tokens" |> to_int);
          (* Filtered JSON with active_only=true *)
          let filtered_json =
            KE.month_view_to_json
              ~registered_keepers:[ "active-keeper" ]
              ~active_only:true
              view
          in
          check bool "active_only true" true (filtered_json |> member "active_only" |> to_bool);
          let filtered_rows = filtered_json |> member "keepers" |> to_list in
          check int "only active keeper returned" 1 (List.length filtered_rows);
          check int "fleet turns_total recomputed for active_only" 2
            (filtered_json |> member "fleet" |> member "turns_total" |> to_int);
          near "fleet cache_hit_pct" 75.0
            (filtered_json |> member "fleet" |> member "cache_hit_pct" |> to_float)) )
  ; ( "invalid cache_read pairs never inflate cache_hit_pct across cache reload"
    , `Quick
    , fun () ->
        with_masc_root (fun root ->
          let costs = costs_store root in
          (* Turn 1: paired 200/1000 = 20.0% *)
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ "cache_read_tokens", `Int 200 ]
               (cost_row ~agent:"paired-keeper" ~turn:1 ~input_tokens:1000
                  ~output_tokens:100 ~cost_usd:0.50 Resolved));
          (* Turn 2: input_tokens=0 with cache_read_tokens=800 must NOT inflate cache_hit_pct to 100% *)
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ "cache_read_tokens", `Int 800 ]
               (cost_row ~agent:"paired-keeper" ~turn:2 ~input_tokens:0
                  ~output_tokens:50 ~cost_usd:0.10 Resolved));
          (* Turn 3: cache_read exceeding inclusive input is not a valid pair either. *)
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ "cache_read_tokens", `Int 150 ]
               (cost_row ~agent:"paired-keeper" ~turn:3 ~input_tokens:100
                  ~output_tokens:50 ~cost_usd:0.10 Resolved));
          let month = today_month () in
          let check_view label view =
            let row = keeper_row view "paired-keeper" |> Option.get in
            check (option int) (label ^ " total cache_read_tokens") (Some 1150)
              row.KE.cache_read_tokens;
            check int (label ^ " cache_paired_read_tokens") 200
              row.KE.cache_paired_read_tokens;
            check int (label ^ " cache_paired_input_tokens") 1000
              row.KE.cache_paired_input_tokens;
            near (label ^ " keeper cache_hit_pct stays 20.0") 20.0
              (Option.get row.KE.cache_hit_pct);
            near (label ^ " fleet cache_hit_pct stays 20.0") 20.0
              (Option.get view.KE.fleet.KE.cache_hit_pct)
          in
          let view1 = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          check_view "fresh" view1;
          (* Second read exercises v3 boundary cache round-trip *)
          let view2 = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          check_view "cached" view2) )
  ; ( "resolved Usage_missing makes keeper and fleet cost incomplete"
    , `Quick
    , fun () ->
        with_masc_root (fun root ->
          let costs = costs_store root in
          let missing =
            { (cost_row ~agent:"missing-keeper" ~turn:1 ~input_tokens:0
                 ~output_tokens:0 ~cost_usd:0.0 Resolved) with
              CL.usage = CL.Usage_missing
            }
          in
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ "cost_status_reason", `String "usage_missing" ]
               missing);
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          let row = keeper_row view "missing-keeper" |> Option.get in
          check bool "missing usage keeper cost is incomplete" false row.KE.cost_complete;
          check bool "missing usage fleet cost is incomplete" false view.KE.fleet.KE.cost_complete) )
  ; ( "completed past month emits window_kind = month_complete while current month emits month_mtd"
    , `Quick
    , fun () ->
        let open Yojson.Safe.Util in
        let nov_2026_unix = 1795254000.0 (* 2026-11-22 UTC *) in
        let empty_fleet : KE.fleet =
          { turns_total = 0
          ; calls_per_turn = 0.0
          ; tool_s_per_turn = 0.0
          ; output_tokens_per_turn = 0.0
          ; input_tokens_per_turn = 0.0
          ; cost_usd_per_turn = 0.0
          ; cost_complete = true
          ; cache_hit_pct = None
          }
        in
        let past_view : KE.month_view =
          { month = "2026-10"
          ; generated_at = nov_2026_unix
          ; days_covered = 31
          ; keepers = []
          ; fleet = empty_fleet
          }
        in
        let past_json = KE.month_view_to_json past_view in
        check string "past month window_kind" "month_complete"
          (past_json |> member "window_kind" |> to_string);
        check string "past month window_start" "2026-10-01T00:00:00Z"
          (past_json |> member "window_start" |> to_string);
        check string "past month window_end" "2026-10-31T23:59:59Z"
          (past_json |> member "window_end" |> to_string);
        let current_view : KE.month_view =
          { past_view with month = KE.month_of_unix_time nov_2026_unix; days_covered = 22 }
        in
        let current_json = KE.month_view_to_json current_view in
        check string "current month window_kind" "month_mtd"
          (current_json |> member "window_kind" |> to_string);
        check string "current month window_start" "2026-11-01T00:00:00Z"
          (current_json |> member "window_start" |> to_string);
        check bool "current month window_end uses generated_at, not end-of-month" true
          (not (String.ends_with ~suffix:"-30T23:59:59Z"
                  (current_json |> member "window_end" |> to_string))) )
  ; ( "in-memory month cache hits warm reads and invalidates on append or cache edit"
    , `Quick
    , fun () ->
        with_masc_root (fun root ->
          let costs = costs_store root in
          let month = today_month () in
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"warm-keeper" ~turn:1 ~input_tokens:100
                  ~output_tokens:25 ~cost_usd:0.05 Resolved));
          let view1 = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          let view2 = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          check bool "unchanged month reuses cached keepers" true
            (view1.KE.keepers == view2.KE.keepers);
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"warm-keeper" ~turn:2 ~input_tokens:200
                  ~output_tokens:50 ~cost_usd:0.10 Resolved));
          let view3 = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          check int "appended turn is reflected immediately" 2 view3.KE.fleet.KE.turns_total;
          let cache_file =
            Filename.concat root (Filename.concat "keeper-efficiency" (month ^ ".json"))
          in
          Out_channel.with_open_bin cache_file (fun oc -> output_string oc "{corrupt");
          let view4 = KE.read_month ~masc_root:root ~month |> Result.get_ok in
          check int "corrupted cache file triggers rebuild" 2 view4.KE.fleet.KE.turns_total) )
  ]

(* A per-request row of a gateway that reports its own spend. *)
let append_gateway_row costs ~agent ~turn ?(cost_usd = 0.0) ?billing_source ?list_cost_usd
    ?allowance_usd projection =
  Dated_jsonl.append costs
    (CL.to_json
       ~extra_fields:
         (Gateway_spend_fields.to_fields
            (Some { Gateway_spend_fields.billing_source; list_cost_usd; allowance_usd }))
       (cost_row ~agent ~turn ~input_tokens:10 ~output_tokens:5 ~cost_usd projection))
;;

let gateway_row (window : KE.Gateway_spend.window) ~keeper ~billing_source =
  List.find_opt
    (fun (row : KE.Gateway_spend.row) ->
       String.equal row.KE.Gateway_spend.keeper keeper
       && Option.equal String.equal row.KE.Gateway_spend.billing_source billing_source)
    window.KE.Gateway_spend.rows
;;

let utc_day time =
  let tm = Unix.gmtime time in
  Printf.sprintf "%04d-%02d-%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
;;

let gateway_spend_tests =
  [ ( "sums per-request gateway spend per Keeper and label and keeps month spend apart"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          append_gateway_row costs ~agent:"keeper-a" ~turn:1 ~billing_source:"go-plus"
            ~list_cost_usd:0.20 ~allowance_usd:0.25 Raw_per_request;
          append_gateway_row costs ~agent:"keeper-a" ~turn:1 ~billing_source:"go-plus"
            ~allowance_usd:0.50 Raw_per_request;
          (* Reported a label and a list price but no allowance. *)
          append_gateway_row costs ~agent:"keeper-a" ~turn:2 ~billing_source:"go-plus"
            ~list_cost_usd:0.10 Raw_per_request;
          (* A label this code has never seen is grouped as written. *)
          append_gateway_row costs ~agent:"keeper-a" ~turn:3 ~billing_source:"future-plan"
            ~allowance_usd:1.0 Raw_per_request;
          append_gateway_row costs ~agent:"keeper-b" ~turn:1 ~billing_source:"go" Raw_per_request;
          (* Rows that are not one request's own spend never add to the window. *)
          append_gateway_row costs ~agent:"keeper-a" ~turn:4 ~billing_source:"go-plus"
            ~allowance_usd:0.99 Raw_turn_total;
          append_gateway_row costs ~agent:"keeper-a" ~turn:4 ~cost_usd:0.4
            ~billing_source:"go-plus" ~allowance_usd:7.0 Resolved;
          (* A request of a provider that reports no gateway spend. *)
          Dated_jsonl.append costs
            (CL.to_json
               (cost_row ~agent:"keeper-a" ~turn:5 ~input_tokens:10 ~output_tokens:5
                  ~cost_usd:0.0 Raw_per_request));
          (* A damaged value skips its row. *)
          Dated_jsonl.append costs
            (CL.to_json
               ~extra_fields:[ Gateway_spend_fields.allowance_usd_key, `Float (-1.0) ]
               (cost_row ~agent:"keeper-a" ~turn:6 ~input_tokens:10 ~output_tokens:5
                  ~cost_usd:0.0 Raw_per_request));
          let window =
            KE.read_gateway_spend_window ~masc_root:root ~now:(Unix.time ()) ~days:1
            |> Result.get_ok
          in
          check int "one day carries spend" 1 window.KE.Gateway_spend.days_with_rows;
          check
            (list (pair string (option string)))
            "one row per Keeper and label, sorted"
            [ "keeper-a", Some "future-plan"; "keeper-a", Some "go-plus"; "keeper-b", Some "go" ]
            (List.map
               (fun (row : KE.Gateway_spend.row) ->
                  row.KE.Gateway_spend.keeper, row.KE.Gateway_spend.billing_source)
               window.KE.Gateway_spend.rows);
          let go_plus =
            gateway_row window ~keeper:"keeper-a" ~billing_source:(Some "go-plus") |> Option.get
          in
          check int "go-plus requests" 3 go_plus.KE.Gateway_spend.requests;
          check int "go-plus requests with an allowance" 2
            go_plus.KE.Gateway_spend.requests_with_allowance;
          near "go-plus allowance" 0.75 go_plus.KE.Gateway_spend.allowance_usd;
          let future =
            gateway_row window ~keeper:"keeper-a" ~billing_source:(Some "future-plan")
            |> Option.get
          in
          check int "unknown label requests" 1 future.KE.Gateway_spend.requests;
          near "unknown label allowance" 1.0 future.KE.Gateway_spend.allowance_usd;
          let go = gateway_row window ~keeper:"keeper-b" ~billing_source:(Some "go") |> Option.get in
          check int "label without allowance: requests" 1 go.KE.Gateway_spend.requests;
          check int "label without allowance: with allowance" 0
            go.KE.Gateway_spend.requests_with_allowance;
          near "label without allowance: sum" 0.0 go.KE.Gateway_spend.allowance_usd;
          (* The month view still adds only resolved spend. *)
          let view = KE.read_month ~masc_root:root ~month:(today_month ()) |> Result.get_ok in
          near "month cost is the resolved row alone" 0.4
            (keeper_row view "keeper-a" |> Option.get).KE.cost_usd) )
  ; ( "a window that ends after the rows' day leaves them out"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          append_gateway_row costs ~agent:"keeper-a" ~turn:1 ~billing_source:"go-plus"
            ~allowance_usd:0.25 Raw_per_request;
          let now = Unix.time () +. (3.0 *. 86_400.0) in
          let read days =
            KE.read_gateway_spend_window ~masc_root:root ~now ~days |> Result.get_ok
          in
          check int "two days ending three days on: today is outside" 0
            (List.length (read 2).KE.Gateway_spend.rows);
          let four = read 4 in
          check int "four days ending three days on: today is the oldest day" 1
            (List.length four.KE.Gateway_spend.rows);
          check string "window starts today" (utc_day (Unix.time ()))
            four.KE.Gateway_spend.first_day;
          check string "window ends at now's day" (utc_day now) four.KE.Gateway_spend.last_day) )
  ; ( "rows appended after a read show up on the next read"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          let requests () =
            let window =
              KE.read_gateway_spend_window ~masc_root:root ~now:(Unix.time ()) ~days:1
              |> Result.get_ok
            in
            match gateway_row window ~keeper:"keeper-a" ~billing_source:(Some "go-plus") with
            | Some row -> row.KE.Gateway_spend.requests
            | None -> 0
          in
          append_gateway_row costs ~agent:"keeper-a" ~turn:1 ~billing_source:"go-plus"
            ~allowance_usd:0.25 Raw_per_request;
          check int "first read" 1 (requests ());
          append_gateway_row costs ~agent:"keeper-a" ~turn:2 ~billing_source:"go-plus"
            ~allowance_usd:0.25 Raw_per_request;
          check int "after an append" 2 (requests ())) )
  ; ( "a cache that repeats a Keeper and label is recomputed from the ledger"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          let costs = costs_store root in
          append_gateway_row costs ~agent:"keeper-a" ~turn:1 ~billing_source:"go-plus"
            ~allowance_usd:0.25 Raw_per_request;
          let requests () =
            let window =
              KE.read_gateway_spend_window ~masc_root:root ~now:(Unix.time ()) ~days:1
              |> Result.get_ok
            in
            match gateway_row window ~keeper:"keeper-a" ~billing_source:(Some "go-plus") with
            | Some row -> row.KE.Gateway_spend.requests
            | None -> 0
          in
          check int "ledger read" 1 (requests ());
          (* Write the day's gateway row twice into the cache file. A section
             that names one (Keeper, label) twice cannot be trusted, so the
             day is rebuilt from the ledger instead of read as two rows. *)
          let cache_file =
            KE.cache_path ~masc_root:root ~month:(today_month ()) |> Result.get_ok
          in
          let doubled =
            match Yojson.Safe.from_file cache_file with
            | `Assoc fields ->
              let day_entry = function
                | `Assoc entry ->
                  let section = function
                    | `Assoc section_fields ->
                      `Assoc
                        (List.map
                           (fun (key, value) ->
                              match key, value with
                              | "gateway", `List rows -> key, `List (rows @ rows)
                              | _ -> key, value)
                           section_fields)
                    | other -> other
                  in
                  `Assoc
                    (List.map
                       (fun (key, value) ->
                          if String.equal key "section" then key, section value else key, value)
                       entry)
                | other -> other
              in
              `Assoc
                (List.map
                   (fun (key, value) ->
                      match key, value with
                      | "days", `List days -> key, `List (List.map day_entry days)
                      | _ -> key, value)
                   fields)
            | other -> other
          in
          Yojson.Safe.to_file cache_file doubled;
          check int "a repeated row does not double the count" 1 (requests ())) )
  ; ( "a window needs at least one day and a real time"
    , `Quick
    , fun () ->
      with_masc_root (fun root ->
          check bool "zero days is an error" true
            (Result.is_error
               (KE.read_gateway_spend_window ~masc_root:root ~now:(Unix.time ()) ~days:0));
          check bool "a time that is not finite is an error" true
            (Result.is_error
               (KE.read_gateway_spend_window ~masc_root:root ~now:Float.nan ~days:1));
          check bool "a time outside the calendar is an error" true
            (Result.is_error
               (KE.read_gateway_spend_window ~masc_root:root ~now:1e300 ~days:1));
          check int "an empty ledger is an empty window" 0
            (List.length
               (KE.read_gateway_spend_window ~masc_root:root ~now:(Unix.time ()) ~days:1
                |> Result.get_ok)
                 .KE.Gateway_spend.rows)) )
  ]

let () =
  run "Keeper_efficiency"
    [ ("month", month_tests)
    ; ("cache_and_window", cache_and_window_tests)
    ; ("overlap", overlap_tests)
    ; ("os_mutex", os_mutex_tests)
    ; ("gateway_spend", gateway_spend_tests)
    ]
