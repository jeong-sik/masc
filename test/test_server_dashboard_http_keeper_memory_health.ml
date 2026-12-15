(** Regression tests for current Memory OS fleet-health projection. *)

module Types = Masc.Keeper_memory_os_types
module Current = Masc.Keeper_memory_os_current
module SourceCurrent = Masc.Keeper_memory_source_current
module Metrics = Masc.Otel_metric_store
module KeeperMetrics = Keeper_metrics
module Health = Server_dashboard_http_keeper_memory_health

let test_now = 1_700_000_000.0
let fresh_dir prefix = Filename.temp_dir prefix ""

(* Install the server's durable-commit subscription so the next read after a
   write sees the updated Keeper row. *)
let () = Health.install ()

let fact claim : Types.fact =
  Types.observed ~claim ~category:Types.Fact ~now:test_now
    ~origin:{ kind = Types.Authored; trace_id = "" }
;;

let derived_fact ~claim ~premise =
  match
    Types.derived
      ~claim
      ~category:Types.Fact
      ~now:test_now
      ~origin:{ kind = Types.Authored; trace_id = "health-test" }
      ~derivations:
        [ { rule_id = "health_support"; premise_ids = [ Types.memory_id premise ] } ]
  with
  | Ok fact -> fact
  | Error detail -> Alcotest.fail detail
;;

let source =
  { Current.kind = Current.Librarian
  ; trace_id = "health-test"
  }
;;

let require_ok = function
  | Ok value -> value
  | Error detail -> Alcotest.fail detail
;;

let write_snapshot ?(now = test_now) ?(invalidated = []) ~keepers_dir ~keeper_id facts =
  Fs_compat.mkdir_p keepers_dir;
  let previous =
    match Current.read_for_keepers_dir ~keepers_dir ~keeper_id with
    | Ok snap -> snap
    | Error detail -> Alcotest.fail detail
  in
  let revision, prev_facts =
    match previous with
    | None -> 1, []
    | Some snapshot -> snapshot.revision + 1, snapshot.facts
  in
  let prev_ids = List.map Types.memory_id prev_facts in
  let next_ids = List.map Types.memory_id facts in
  let added =
    List.filter (fun f -> not (List.mem (Types.memory_id f) prev_ids)) facts
  in
  let removed =
    List.filter (fun f -> not (List.mem (Types.memory_id f) next_ids)) prev_facts
  in
  let retained = List.length facts - List.length added in
  let snap : Current.t =
    { revision
    ; updated_at = now
    ; source
    ; facts
    ; change = { added; removed; retained; invalidated }
    }
  in
  let snap_bytes = Yojson.Safe.pretty_to_string (Current.to_json snap) ^ "\n" in
  Fs_compat.save_file_atomic_strict
    (Current.path_for_keepers_dir ~keepers_dir ~keeper_id)
    snap_bytes
  |> require_ok;
  let log_path =
    Masc.Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id
  in
  let at_end =
    match Masc.Librarian_log_store.read_tail log_path with
    | Ok Masc.Librarian_log_store.Nothing_written -> 0
    | Ok (Masc.Librarian_log_store.Written { rows_end; _ }) -> rows_end
    | Error _ -> 0
  in
  let digest = Agent_core.Checkpoint_objects.digest_of_bytes snap_bytes in
  let qid =
    match
      Masc.Librarian_question_id.of_halves
        ~front:(String.make Masc.Librarian_question_id.half_length 'a')
        ~back:(String.make Masc.Librarian_question_id.half_length 'b')
    with
    | Some id -> id
    | None -> Alcotest.fail "question id"
  in
  let commit : Masc.Librarian_log.commit =
    { seq = revision
    ; at = now
    ; basis =
        (if List.is_empty added && List.is_empty removed then digest
         else
           match previous with
           | Some prior -> Masc.Librarian_envelope.digest prior
           | None -> Agent_core.Checkpoint_objects.digest_of_bytes "0")
    ; after = digest
    ; revision
    ; cause =
        Masc.Librarian_log.Read
          { question = qid
          ; shown = Masc.Librarian_log.With_memory
          ; slot = "health-test"
          ; trace = source.trace_id
          ; missing = []
          }
    ; effects =
        { Masc.Librarian_effects.empty with
          added
        ; removed =
            List.map
              (fun f -> f, Masc.Librarian_effects.Dropped { reason = "replaced" })
              removed
        }
    ; turn_log = Masc.Keeper_turn_log.Log_id.fresh ()
    ; turn_log_offset = revision + 1
    ; covers_through = Masc.Librarian_log.Through { line = revision; within = Whole }
    ; covered =
        { Masc.Keeper_turn_log.trace = ""
        ; closed_messages = 0
        ; session = ""
        ; history_bytes = 0
        ; internal_bytes = 0
        ; chat_bytes = 0
        ; external_rows = 0
        }
    ; working_state = None
    }
  in
  (match
     Masc.Librarian_log_store.append
       ~path:log_path
       ~at_end
       (Masc.Librarian_log.Committed commit)
   with
   | Ok _ -> ()
   | Error _ -> Alcotest.fail "commit log append failed");
  Masc.Keeper_memory_commit_notifications.notify_committed
    { keepers_dir = Unix.realpath keepers_dir
    ; keeper_id
    ; store = Masc.Keeper_memory_commit_notifications.Ordinary
    ; revision
    };
  snap
;;

let source_sha256 = "sha256:" ^ String.make 64 'a'

let write_source_snapshot ~keepers_dir ~keeper_id ~facts ~invalidations =
  Fs_compat.mkdir_p keepers_dir;
  let snapshot : SourceCurrent.t =
    { revision = 3
    ; updated_at = test_now
    ; trace_id = "source-health-test"
    ; facts
    ; invalidations
    }
  in
  Fs_compat.save_file
    (SourceCurrent.path_for_keepers_dir ~keepers_dir ~keeper_id)
    (Yojson.Safe.pretty_to_string (SourceCurrent.to_json snapshot) ^ "\n")
;;

let assoc_field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None
;;

let int_field name json =
  match assoc_field name json with
  | Some (`Int n) -> n
  | _ -> Alcotest.failf "expected int field %S" name
;;

let float_field name json =
  match assoc_field name json with
  | Some (`Float f) -> f
  | Some (`Int n) -> float_of_int n
  | _ -> Alcotest.failf "expected float field %S" name
;;

let string_field name json =
  match assoc_field name json with
  | Some (`String s) -> s
  | _ -> Alcotest.failf "expected string field %S" name
;;

let bool_field name json =
  match assoc_field name json with
  | Some (`Bool b) -> b
  | _ -> Alcotest.failf "expected bool field %S" name
;;

let list_field name json =
  match assoc_field name json with
  | Some (`List xs) -> xs
  | _ -> Alcotest.failf "expected list field %S" name
;;

let member name json =
  match assoc_field name json with
  | Some value -> value
  | None -> Alcotest.failf "expected field %S" name
;;

let is_null = function
  | `Null -> true
  | _ -> false
;;

let totals json =
  match assoc_field "totals" json with
  | Some value -> value
  | None -> Alcotest.fail "expected totals object"
;;

let alert_summary json =
  match assoc_field "alert_summary" json with
  | Some value -> value
  | None -> Alcotest.fail "expected alert_summary object"
;;

let keeper_ids json =
  list_field "keepers" json
  |> List.filter_map (fun keeper ->
    match assoc_field "keeper_id" keeper with
    | Some (`String id) -> Some id
    | _ -> None)
;;

let keeper_obj id json =
  match
    list_field "keepers" json
    |> List.find_opt (fun keeper ->
      match assoc_field "keeper_id" keeper with
      | Some (`String candidate) -> String.equal id candidate
      | _ -> false)
  with
  | Some keeper -> keeper
  | None -> Alcotest.failf "keeper %S missing" id
;;

let with_env name value f =
  let old = Sys.getenv_opt name in
  Unix.putenv name value;
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv name (Option.value old ~default:"");
      Config_dir_resolver.reset ())
    f
;;

let test_uses_explicit_base_path_not_ambient_resolver () =
  let target_base = fresh_dir "masc-memory-health-target" in
  let ambient_base = fresh_dir "masc-memory-health-ambient" in
  let target_keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:target_base
  in
  let ambient_keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:ambient_base
  in
  ignore
    (write_snapshot
       ~keepers_dir:target_keepers_dir
       ~keeper_id:"target"
       [ fact "target fact" ]);
  ignore
    (write_snapshot
       ~keepers_dir:ambient_keepers_dir
       ~keeper_id:"ambient"
       [ fact "ambient fact" ]);
  Masc_test_deps.with_workspace ambient_base (fun () ->
    let json = Health.keeper_memory_health_http_json ~base_path:target_base in
    Alcotest.(check (list string)) "explicit base path" [ "target" ] (keeper_ids json))
;;

let test_reports_revision_snapshot_bytes_and_latest_delta () =
  let base = fresh_dir "masc-memory-health-current" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  let first = fact "A" in
  let changed = fact "A revised" in
  let second = fact "B" in
  ignore (write_snapshot ~keepers_dir ~keeper_id:"solo" [ first ]);
  ignore (write_snapshot ~keepers_dir ~keeper_id:"solo" [ changed; second ]);
  let json = Health.keeper_memory_health_http_json ~base_path:base in
  let keeper = keeper_obj "solo" json in
  Alcotest.(check string)
    "schema"
    "keeper.memory_os.current_health.v19"
    (string_field "schema" json);
  Alcotest.(check int) "revision" 2 (int_field "revision" keeper);
  Alcotest.(check int) "facts" 2 (int_field "facts" keeper);
  Alcotest.(check int) "observed facts" 2 (int_field "observed_facts" keeper);
  Alcotest.(check int) "derived facts" 0 (int_field "derived_facts" keeper);
  Alcotest.(check int) "support invalidations" 0
    (int_field "support_invalidations" keeper);
  Alcotest.(check bool) "snapshot bytes" true (int_field "snapshot_bytes" keeper > 0);
  Alcotest.(check int) "added" 2 (int_field "added" keeper);
  Alcotest.(check int) "removed" 1 (int_field "removed" keeper);
  (* The facts were first seen at [test_now], years before the wall clock the
     handler reads, so both are in the oldest of the 24 bins. *)
  Alcotest.(check (list int))
    "age_bins"
    (List.init 23 (fun _ -> 0) @ [ 2 ])
    (List.map Yojson.Safe.Util.to_int (list_field "age_bins" keeper));
  Alcotest.(check int) "no alerts" 0 (List.length (list_field "alerts" keeper));
  Alcotest.(check int) "total facts" 2 (int_field "facts" (totals json));
  Alcotest.(check int) "total observed facts" 2
    (int_field "observed_facts" (totals json));
  Alcotest.(check bool) "generated_at" true (float_field "generated_at" json >= 0.0)
;;

let test_reports_derived_facts_and_support_invalidations () =
  let base = fresh_dir "masc-memory-health-support" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  let premise = fact "dependency is healthy" in
  let conclusion = derived_fact ~claim:"rollout can proceed" ~premise in
  ignore (write_snapshot ~keepers_dir ~keeper_id:"support" [ premise; conclusion ]);
  let supported = Health.keeper_memory_health_http_json ~base_path:base in
  let supported_keeper = keeper_obj "support" supported in
  Alcotest.(check int) "one observed fact" 1
    (int_field "observed_facts" supported_keeper);
  Alcotest.(check int) "one derived fact" 1
    (int_field "derived_facts" supported_keeper);
  ignore
    (write_snapshot
       ~invalidated:
         [ { Current.fact = conclusion; missing_premise_ids = [ Types.memory_id premise ] } ]
       ~keepers_dir
       ~keeper_id:"support"
       []);
  let invalidated = Health.keeper_memory_health_http_json ~base_path:base in
  let invalidated_keeper = keeper_obj "support" invalidated in
  Alcotest.(check int) "unsupported conclusion is absent" 0
    (int_field "facts" invalidated_keeper);
  Alcotest.(check int) "support retraction is visible" 1
    (int_field "support_invalidations" invalidated_keeper);
  Alcotest.(check int) "fleet total includes support retraction" 1
    (int_field "support_invalidations" (totals invalidated))
;;

let test_source_only_snapshot_is_enumerated_and_counted () =
  let base = fresh_dir "masc-memory-health-source-only" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  let facts : SourceCurrent.fact list =
    [ { claim = "source-backed current fact"
      ; first_seen = test_now
      ; source = { path = "evidence/current.txt"; sha256 = source_sha256 }
      }
    ]
  in
  let invalidations : SourceCurrent.invalidation list =
    [ { source_path = "evidence/old.txt"
      ; invalidated_at = test_now
      ; reason = SourceCurrent.Source_changed
      }
    ]
  in
  write_source_snapshot
    ~keepers_dir
    ~keeper_id:"source-only"
    ~facts
    ~invalidations;
  Metrics.inc_counter
    KeeperMetrics.(to_string MemoryOsLibrarianFailures)
    ~labels:[ "keeper", "source-only"; "site", "memory_os_librarian" ]
    ~delta:1.0
    ();
  let json = Health.keeper_memory_health_http_json ~base_path:base in
  Alcotest.(check (list string))
    "source snapshot contributes identity"
    [ "source-only" ]
    (keeper_ids json);
  let keeper = keeper_obj "source-only" json in
  Alcotest.(check bool) "ordinary absent" false (bool_field "snapshot_present" keeper);
  Alcotest.(check bool)
    "source present"
    true
    (bool_field "source_snapshot_present" keeper);
  Alcotest.(check int) "source revision" 3 (int_field "source_revision" keeper);
  Alcotest.(check int) "source facts" 1 (int_field "source_facts" keeper);
  Alcotest.(check int)
    "source invalidations"
    1
    (int_field "source_invalidations" keeper);
  Alcotest.(check bool)
    "source bytes"
    true
    (int_field "source_snapshot_bytes" keeper > 0);
  Alcotest.(check int) "total source facts" 1 (int_field "source_facts" (totals json));
  Alcotest.(check int)
    "total source invalidations"
    1
    (int_field "source_invalidations" (totals json));
  let alerts = list_field "alerts" keeper in
  Alcotest.(check (list string))
    "ordinary starvation remains explicit"
    [ "librarian_starvation" ]
    (List.map (string_field "code") alerts);
  Alcotest.(check string)
    "alert acknowledges remaining source-bound memory"
    "Librarian runs failed and no ordinary current-memory snapshot exists. A source-bound snapshot remains available, but it does not demonstrate or repair Librarian selection."
    (string_field "message" (List.hd alerts))
;;

let test_corrupt_source_snapshot_is_visible () =
  let base = fresh_dir "masc-memory-health-source-corrupt" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  let path =
    SourceCurrent.path_for_keepers_dir ~keepers_dir ~keeper_id:"source-broken"
  in
  Fs_compat.mkdir_p keepers_dir;
  Fs_compat.save_file path {|{"schema":"wrong"}|};
  let json = Health.keeper_memory_health_http_json ~base_path:base in
  let keeper = keeper_obj "source-broken" json in
  Alcotest.(check (list string))
    "source read alert"
    [ "source_snapshot_read_error" ]
    (list_field "alerts" keeper |> List.map (string_field "code"));
  Alcotest.(check int)
    "source read errors"
    1
    (int_field "source_read_errors" (totals json));
  Alcotest.(check int)
    "source read error keepers"
    1
    (int_field "source_snapshot_read_error_keepers" (alert_summary json))
;;

let test_journal_outcome_distinguishes_unreadable_from_empty () =
  let module Outcome = Masc.Keeper_memory_journal_outcome in
  let base = fresh_dir "masc-memory-health-journal-unreadable" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  let keeper_id = "unreadable" in
  Fs_compat.mkdir_p keepers_dir;
  let read () = Outcome.read ~keepers_dir ~keeper_id in
  let missing = read () in
  Alcotest.(check bool) "a confirmed missing journal is not a read error" true
    (Option.is_none missing.read_error && missing.facts_by_hour = []);
  let path = Masc.Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  Unix.mkdir path 0o700;
  Fun.protect ~finally:(fun () -> Unix.rmdir path) (fun () ->
    let unavailable = read () in
    Alcotest.(check bool) "an unreadable first journal is not an empty success" true
      (Option.is_some unavailable.read_error && unavailable.facts_by_hour = []));
  Fs_compat.save_file path "";
  let empty = read () in
  Alcotest.(check bool) "an actual empty journal clears the read error" true
    (Option.is_none empty.read_error && empty.facts_by_hour = [])
;;

let test_journal_failure_keeps_evidence_and_recovers_without_another_commit () =
  let base = fresh_dir "masc-memory-health-journal-recovery" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  let keeper_id = "journal-recovery" in
  let write facts =
    ignore (write_snapshot ~now:(Unix.gettimeofday ()) ~keepers_dir ~keeper_id facts)
  in
  let row () =
    Health.keeper_memory_health_row_http_json ~base_path:base ~keeper:keeper_id
    |> member "keeper"
  in
  let latest_facts row =
    match List.rev (list_field "facts_by_hour" row) with
    | point :: _ -> int_field "facts" point
    | [] -> Alcotest.fail "the journal trend has no retained commit"
  in
  write [ fact "one" ];
  let first = row () in
  Alcotest.(check int) "the first journal observation has one fact" 1 (latest_facts first);
  Alcotest.(check bool) "the first journal read is healthy" true
    (is_null (member "read_error" first));
  (* A real commit invalidates the cached row before its journal is read. *)
  write [ fact "one"; fact "two" ];
  let path = Masc.Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let held = path ^ ".held" in
  Unix.rename path held;
  Unix.mkdir path 0o700;
  Fun.protect
    ~finally:(fun () -> Unix.rmdir path; Unix.rename held path)
    (fun () ->
      let unavailable = row () in
      Alcotest.(check int) "the independently readable snapshot stays visible" 2
        (int_field "facts" unavailable);
      Alcotest.(check int) "the last successful journal evidence is retained" 1
        (latest_facts unavailable);
      Alcotest.(check bool) "retained journal points are marked incomplete" false
        (is_null (member "read_error" unavailable));
      let fleet = Health.keeper_memory_health_http_json ~base_path:base in
      Alcotest.(check int) "the journal failure contributes to the read-error total" 1
        (int_field "read_errors" (totals fleet)));
  let recovered = row () in
  Alcotest.(check bool) "an error row is reread after recovery without a new commit" true
    (is_null (member "read_error" recovered));
  Alcotest.(check int) "the previously unread append is now visible" 2
    (latest_facts recovered)
;;

let test_legacy_times_preserve_the_trend () =
  let module Outcome = Masc.Keeper_memory_journal_outcome in
  let base = fresh_dir "masc-memory-health-historical-times" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  let keeper_id = "old-clock" in
  let now = Unix.gettimeofday () in
  let one = fact "one" and two = fact "two" and three = fact "three" in
  let first = now -. 7200. in
  ignore (write_snapshot ~now:first ~keepers_dir ~keeper_id [ one ]);
  ignore (write_snapshot ~now:(now -. 3600.) ~keepers_dir ~keeper_id [ one; two ]);
  let path = Masc.Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let replace_at revision at =
    let rows = String.split_on_char '\n' (Fs_compat.load_file path) in
    let change i row =
      if i <> revision - 1 then row
      else
        let fields = Yojson.Safe.from_string row |> Yojson.Safe.Util.to_assoc in
        Yojson.Safe.to_string (`Assoc (("at", `Float at) :: List.remove_assoc "at" fields))
    in
    Fs_compat.save_file path (String.concat "\n" (List.mapi change rows))
  in
  replace_at 2 1e18;
  let snapshot = Current.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let previous = Fs_compat.load_file snapshot and earlier_log = Fs_compat.load_file path in
  let before = Outcome.read ~keepers_dir ~keeper_id in
  Alcotest.(check (option (float 0.))) "last usable success survives" (Some first)
    before.last_success_at;
  ignore (write_snapshot ~now ~keepers_dir ~keeper_id [ one; two; three ]);
  let check_points () =
    let observed = Outcome.read ~keepers_dir ~keeper_id in
    Alcotest.(check bool) "readable historical deltas are not skipped" true
      (Option.is_none observed.skipped_rows && Option.is_none observed.read_error);
    let points = Outcome.within ~now observed.facts_by_hour in
    Alcotest.(check (list int)) "the undated change contributes to the next count" [ 1; 3 ]
      (List.map (fun (point : Outcome.facts_at_hour) -> point.facts) points);
    Alcotest.(check bool) "no period with an unusable current time" true
      (List.is_empty (Outcome.within ~now:1e18 points))
  in
  check_points ();
  let next = Fs_compat.load_file snapshot and complete_log = Fs_compat.load_file path in
  (* The append reached disk, but the writer stopped before the snapshot.
     An unrelated image with the same revision is not a replay base. *)
  Fs_compat.save_file snapshot previous;
  check_points ();
  Fs_compat.save_file snapshot (previous ^ " ");
  let mismatch = Outcome.read ~keepers_dir ~keeper_id in
  Alcotest.(check bool) "an unconfirmed base cannot date the balance" true
    (List.is_empty mismatch.facts_by_hour && Option.is_some mismatch.last_success_at);
  Fs_compat.save_file snapshot next;
  (* The snapshot advanced once between scanning the log and reading it. *)
  Fs_compat.save_file path earlier_log;
  let ahead = Outcome.read ~keepers_dir ~keeper_id in
  Alcotest.(check (list int)) "the next snapshot is not the count at the scanned tail" [ 1 ]
    (List.map (fun (point : Outcome.facts_at_hour) -> point.facts) ahead.facts_by_hour);
  Fs_compat.save_file path complete_log;
  let old = { one with first_seen = 1e18 } in
  let current = Option.get (require_ok (Current.read_for_keepers_dir ~keepers_dir ~keeper_id)) in
  Fs_compat.save_file snapshot
    (Yojson.Safe.to_string (Current.to_json { current with facts = [ old; two; three ] }));
  let row = Health.keeper_memory_health_row_http_json ~base_path:base ~keeper:keeper_id
            |> member "keeper" in
  Alcotest.(check int) "no missing claims" 3 (int_field "facts" row);
  Alcotest.(check bool) "no complete age histogram can be claimed" true
    (is_null (member "age_bins" row));
  Alcotest.(check (list int)) "valid hours remain visible" [1;3]
    (List.map (int_field "facts") (list_field "facts_by_hour" row));
  Unix.unlink snapshot;
  check_points ();
  let first_line, tail =
    match String.split_on_char '\n' complete_log with
    | [ first_line; _; tail; "" ] -> first_line, tail
    | _ -> Alcotest.fail "expected three complete journal rows"
  in
  (* A partial tail is not a row. A complete tail with its prefix gone
     cannot be counted from zero, even if its clock is usable. *)
  let check_journal name contents expected =
    Fs_compat.save_file path contents;
    let observed = Outcome.read ~keepers_dir ~keeper_id in
    Alcotest.(check (list int)) name expected
      (List.map (fun (p : Outcome.facts_at_hour) -> p.facts) observed.facts_by_hour)
  in
  check_journal "incomplete tail" (earlier_log ^ tail) [ 1 ];
  check_journal "missing prefix" (tail ^ "\n") [];
  check_journal "missing middle" (first_line ^ "\n" ^ tail ^ "\n") [];
  Fs_compat.save_file snapshot next;
  check_journal "a missing middle cannot move its change to an earlier hour"
    (first_line ^ "\n{}\n" ^ tail ^ "\n") [ 3 ];
  Unix.unlink snapshot;
  let checkpoint =
    match Masc.Librarian_log_store.decode tail with
    | Ok (Committed c) ->
      let initial =
        Masc.Librarian_log_codec.to_json (Committed { c with seq = 1 })
        |> Yojson.Safe.to_string
      in
      check_journal "a fresh sequence does not imply an empty starting snapshot"
        (initial ^ "\n") [];
      let cause = Masc.Librarian_log.Checkpoint
          { compacted_lines = 3; archived_entries = 0; formation_segment = None } in
      Masc.Librarian_log_codec.to_json
        (Committed { c with cause; basis = c.after; effects = Masc.Librarian_effects.empty })
      |> Yojson.Safe.to_string
    | Ok (Started _) | Error _ -> Alcotest.fail "missing checkpoint source"
  in
  Fs_compat.save_file path (checkpoint ^ "\n");
  let compacted = Outcome.read ~keepers_dir ~keeper_id in
  Alcotest.(check bool) "a checkpoint without a snapshot has no known opening count" true
    (Option.is_none compacted.skipped_rows && List.is_empty compacted.facts_by_hour)
;;

let test_journal_skips_reported_rows_and_keeps_valid_commits () =
  let base = fresh_dir "masc-memory-health-journal-skips" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  let keeper_id = "journal-skips" in
  let now = Unix.gettimeofday () in
  ignore (write_snapshot ~now:(now -. 3600.) ~keepers_dir ~keeper_id [ fact "one" ]);
  ignore (write_snapshot ~now ~keepers_dir ~keeper_id [ fact "one"; fact "two" ]);
  let path = Masc.Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let good_log = Fs_compat.load_file path in
  let first_bad_offset = String.index good_log '\n' + 1 in
  let first = String.sub good_log 0 first_bad_offset in
  let rest =
    String.sub good_log first_bad_offset (String.length good_log - first_bad_offset)
  in
  let row () =
    Health.keeper_memory_health_row_http_json ~base_path:base ~keeper:keeper_id
    |> member "keeper"
  in
  let invalid_read = match Masc.Librarian_log_store.decode first with
    | Ok (Committed c) ->
      Masc.Librarian_log_codec.to_json (Committed { c with covers_through = Before_first })
      |> Yojson.Safe.to_string
    | Ok (Started _) | Error _ -> Alcotest.fail "invalid reference read"
  in
  Fs_compat.save_file_atomic_strict path
    (first ^ "{not JSON}\n{}\n" ^ invalid_read ^ "\n" ^ rest) |> require_ok;
  let partial = row () in
  Alcotest.(check (list int)) "valid commits before and after the invalid rows stay visible"
    [ 1; 2 ]
    (list_field "facts_by_hour" partial |> List.map (int_field "facts"));
  let expected =
    Printf.sprintf
      "skipped 3 unreadable rows (first at byte %d, invalid JSON)"
      first_bad_offset
  in
  Alcotest.(check bool) "a partial scan is distinct from a failed read" true
    (is_null (member "read_error" partial));
  let alerts = list_field "alerts" partial in
  Alcotest.(check (list string)) "the warning identifies skipped commit rows"
    [ "commit_log_rows_skipped" ] (List.map (string_field "code") alerts);
  Alcotest.(check (list string)) "the warning reports count, offset and category"
    [ expected ] (List.map (string_field "message") alerts)
;;

let test_corrupt_snapshot_is_visible_as_read_error () =
  let base = fresh_dir "masc-memory-health-corrupt" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  ignore (write_snapshot ~keepers_dir ~keeper_id:"good" [ fact "good fact" ]);
  let broken_path =
    Current.path_for_keepers_dir ~keepers_dir ~keeper_id:"broken"
  in
  Fs_compat.save_file broken_path {|{"schema":"wrong"}|};
  let json = Health.keeper_memory_health_http_json ~base_path:base in
  Alcotest.(check (list string))
    "both keepers stay visible"
    [ "broken"; "good" ]
    (keeper_ids json |> List.sort String.compare);
  let broken = keeper_obj "broken" json in
  Alcotest.(check (list string))
    "read alert"
    [ "snapshot_read_error" ]
    (list_field "alerts" broken |> List.map (string_field "code"));
  Alcotest.(check int) "total read errors" 1 (int_field "read_errors" (totals json))
;;

let test_sorts_by_snapshot_bytes_and_handles_empty_store () =
  let base = fresh_dir "masc-memory-health-sort" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  ignore (write_snapshot ~keepers_dir ~keeper_id:"small" [ fact "x" ]);
  ignore
    (write_snapshot
       ~keepers_dir
       ~keeper_id:"large"
       [ fact "a much longer current memory claim"
       ; fact "another much longer current memory claim"
       ]);
  let json = Health.keeper_memory_health_http_json ~base_path:base in
  Alcotest.(check (list string))
    "largest snapshot first"
    [ "large"; "small" ]
    (keeper_ids json);
  let empty_base = fresh_dir "masc-memory-health-empty" in
  let empty = Health.keeper_memory_health_http_json ~base_path:empty_base in
  Alcotest.(check (list string)) "empty keepers" [] (keeper_ids empty);
  Alcotest.(check int) "empty facts" 0 (int_field "facts" (totals empty));
  Alcotest.(check int) "empty bytes" 0 (int_field "snapshot_bytes" (totals empty))
;;

(* Canonical identity comes from [keeper.name] with a file-basename fallback
   (Keeper_types_profile_toml.inspect_keeper_toml). [name] defaults to the
   basename because that is the fleet norm;
   [test_toml_name_override_uses_canonical_identity] exercises the split. *)
let write_keeper_config ?name ~keepers_dir ~keeper_id () =
  Fs_compat.mkdir_p keepers_dir;
  let canonical = Option.value name ~default:keeper_id in
  Fs_compat.save_file
    (Filename.concat keepers_dir (keeper_id ^ ".toml"))
    (Printf.sprintf "[keeper]\nname = %S\n" canonical)
;;

(* A keeper that has a config but never committed memory is exactly the case
   the endpoint must not hide: it needs a row even with no snapshot file. *)
let test_configured_keeper_without_snapshot_gets_row () =
  let base = fresh_dir "masc-memory-health-configured" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  let keeper_id = "configured-" ^ Filename.basename base in
  write_keeper_config ~keepers_dir ~keeper_id ();
  let json = Health.keeper_memory_health_http_json ~base_path:base in
  let keeper = keeper_obj keeper_id json in
  Alcotest.(check bool) "snapshot_present" false (bool_field "snapshot_present" keeper);
  Alcotest.(check int) "facts" 0 (int_field "facts" keeper);
  Alcotest.(check int)
    "no alerts without failures"
    0
    (List.length (list_field "alerts" keeper))
;;

let test_librarian_starvation_is_error_alert () =
  let base = fresh_dir "masc-memory-health-starve" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  let keeper_id = "starving-" ^ Filename.basename base in
  write_keeper_config ~keepers_dir ~keeper_id ();
  Metrics.inc_counter
    KeeperMetrics.(to_string MemoryOsLibrarianFailures)
    ~labels:[ "keeper", keeper_id; "site", "memory_os_librarian" ]
    ~delta:4.0
    ();
  let json = Health.keeper_memory_health_http_json ~base_path:base in
  let keeper = keeper_obj keeper_id json in
  Alcotest.(check int) "failures" 4 (int_field "librarian_failures" keeper);
  let alerts = list_field "alerts" keeper in
  Alcotest.(check (list string))
    "starvation code"
    [ "librarian_starvation" ]
    (List.map (string_field "code") alerts);
  Alcotest.(check (list string))
    "error severity"
    [ "error" ]
    (List.map (string_field "severity") alerts);
  Alcotest.(check int)
    "summary error alerts"
    1
    (int_field "error_alerts" (alert_summary json));
  Alcotest.(check int)
    "summary starving keepers"
    1
    (int_field "librarian_starving_keepers" (alert_summary json))
;;

let test_librarian_failures_with_snapshot_is_warn_alert () =
  let base = fresh_dir "masc-memory-health-failwarn" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  let keeper_id = "failing-" ^ Filename.basename base in
  ignore (write_snapshot ~keepers_dir ~keeper_id [ fact "existing memory" ]);
  Metrics.inc_counter
    KeeperMetrics.(to_string MemoryOsLibrarianFailures)
    ~labels:[ "keeper", keeper_id; "site", "memory_os_librarian" ]
    ~delta:2.0
    ();
  let json = Health.keeper_memory_health_http_json ~base_path:base in
  let keeper = keeper_obj keeper_id json in
  Alcotest.(check bool) "snapshot_present" true (bool_field "snapshot_present" keeper);
  let alerts = list_field "alerts" keeper in
  Alcotest.(check (list string))
    "failures code"
    [ "librarian_failures" ]
    (List.map (string_field "code") alerts);
  Alcotest.(check (list string))
    "warn severity"
    [ "warn" ]
    (List.map (string_field "severity") alerts);
  Alcotest.(check int)
    "summary error alerts"
    0
    (int_field "error_alerts" (alert_summary json))
;;

(* Metrics and snapshots are keyed by the canonical [name] in the toml, not
   by the file basename; enumeration must surface the canonical identity or
   a renamed keeper's starvation stays invisible behind a ghost row. *)
let test_toml_name_override_uses_canonical_identity () =
  let base = fresh_dir "masc-memory-health-rename" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  let canonical = "actual-" ^ Filename.basename base in
  write_keeper_config ~name:canonical ~keepers_dir ~keeper_id:"alias" ();
  Metrics.inc_counter
    KeeperMetrics.(to_string MemoryOsLibrarianFailures)
    ~labels:[ "keeper", canonical; "site", "memory_os_librarian" ]
    ~delta:1.0
    ();
  let json = Health.keeper_memory_health_http_json ~base_path:base in
  Alcotest.(check (list string)) "canonical row only" [ canonical ] (keeper_ids json);
  let keeper = keeper_obj canonical json in
  Alcotest.(check int) "failures visible" 1 (int_field "librarian_failures" keeper);
  Alcotest.(check (list string))
    "starvation on canonical row"
    [ "librarian_starvation" ]
    (list_field "alerts" keeper |> List.map (string_field "code"))
;;

let test_workspace_context_path_errors_and_source_snapshot () =
  let base = fresh_dir "workspace-memory-context-paths" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
    write_keeper_config ~keepers_dir ~keeper_id:"loop" ();
    let ordinary_path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:"loop" in
    let source_path = SourceCurrent.path_for_keepers_dir ~keepers_dir ~keeper_id:"loop" in
    Unix.symlink (Filename.basename ordinary_path) ordinary_path;
    Unix.symlink (Filename.basename source_path) source_path;
    write_source_snapshot ~keepers_dir ~keeper_id:"source-only"
      ~facts:[ { SourceCurrent.claim = "Keep the source attribution"
               ; first_seen = test_now
               ; source = { path = "evidence/current.txt"; sha256 = source_sha256 } } ]
      ~invalidations:[ { SourceCurrent.source_path = "evidence/old.txt"
                       ; invalidated_at = test_now
                       ; reason = SourceCurrent.Source_changed } ];
    let expected_source =
      Fs_compat.load_file (SourceCurrent.path_for_keepers_dir ~keepers_dir ~keeper_id:"source-only")
      |> Yojson.Safe.from_string
    in
    let context = Health.workspace_memory_context_http_json ~base_path:base in
    let field = Yojson.Safe.Util.member in
    List.iter (fun store ->
      let unavailable = keeper_obj "loop" context |> field store in
      Alcotest.(check string) (store ^ " loop is unavailable") "unavailable"
        (string_field "status" unavailable);
      Alcotest.(check bool) "failure detail retained" true
        (String.length (string_field "detail" unavailable) > 0)) [ "ordinary"; "source_bound" ];
    let source = keeper_obj "source-only" context |> field "source_bound" in
    Alcotest.(check string) "source snapshot available" "available" (string_field "status" source);
    Alcotest.(check string) "all source bindings and invalidations preserved"
      (Yojson.Safe.to_string expected_source)
      (Yojson.Safe.to_string (field "snapshot" source));
    (* Remove the deliberately malformed links before recursive cleanup. *)
    Unix.unlink ordinary_path;
    Unix.unlink source_path)
;;

let test_workspace_context_discovery_not_directory () =
  let base = fresh_dir "workspace-memory-context-directory" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
    Fs_compat.mkdir_p (Filename.dirname keepers_dir);
    Fs_compat.save_file keepers_dir "not a directory";
    let context = Health.workspace_memory_context_http_json ~base_path:base in
    Alcotest.(check string) "invalid discovery path is unavailable" "unavailable"
      (Yojson.Safe.Util.member "discovery" context |> string_field "status");
    Alcotest.(check (list string)) "no invented owners" [] (keeper_ids context))
;;

let test_curator_inventory_canonical_owner_discovery () =
  let module Inventory = Masc.Workspace_memory_context in
  let base = fresh_dir "workspace-curator-owners" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
    write_keeper_config ~name:"actual" ~keepers_dir ~keeper_id:"alias" ();
    ignore (write_snapshot ~keepers_dir ~keeper_id:"actual" [fact "Keep canonical attribution"]);
    Fs_compat.save_file (Filename.concat keepers_dir "broken.toml") "[keeper\n";
    let inventory = Inventory.collect ~base_path:base |> require_ok |> Inventory.keepers in
    Alcotest.(check (list string)) "canonical owner is not duplicated under filename alias"
      ["actual"; "broken"] (List.map (fun (row : Inventory.keeper) -> row.keeper_id) inventory);
    Alcotest.(check (list string)) "invalid config basename remains visible in missing-store gaps"
      ["broken"] (inventory |> List.filter_map (fun (row : Inventory.keeper) ->
        match row.ordinary, row.source_bound with
        | Inventory.Missing, Inventory.Missing -> Some row.keeper_id
        | _ -> None)))
;;

let test_curator_inventory_binds_actual_commits () =
  let module Inventory = Masc.Workspace_memory_context in
  let module Ledger = Masc.Workspace_memory_ledger in
  let base = fresh_dir "workspace-curator-inventory" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
    ignore (write_snapshot ~keepers_dir ~keeper_id:"writer" [fact "Draft has three criteria"]);
    ignore (write_snapshot ~keepers_dir ~keeper_id:"reviewer" [fact "Criteria are not files"]);
    let before = Inventory.collect ~base_path:base |> require_ok in
    let unchanged = Inventory.collect ~base_path:base |> require_ok in
    let before_identity = Inventory.fingerprint before in
    Alcotest.(check string) "observation time does not change captured inventory identity"
      before_identity (Inventory.fingerprint unchanged);
    let captured = Ledger.reconcile Ledger.empty (Inventory.keepers before) in
    Alcotest.(check int) "both current facts are pending" 2 (List.length captured.new_facts);
    ignore (write_snapshot ~keepers_dir ~keeper_id:"writer" []);
    let changed = Inventory.collect ~base_path:base |> require_ok in
    Alcotest.(check string) "the captured identity does not reread changed stores"
      before_identity (Inventory.fingerprint before);
    Alcotest.(check bool) "actual retraction changes the inventory" true
      (Inventory.fingerprint before <> Inventory.fingerprint changed);
    Alcotest.(check int) "in-flight facts stay captured" 2 (List.length captured.current_facts);
    Alcotest.(check int) "writer retraction removes one current fact" 1
      (List.length (Ledger.reconcile Ledger.empty (Inventory.keepers changed)).current_facts);
    Fs_compat.save_file (Current.path_for_keepers_dir ~keepers_dir ~keeper_id:"reviewer") "{broken";
    let unavailable = Inventory.collect ~base_path:base |> require_ok |> Inventory.keepers in
    Alcotest.(check bool) "corruption remains an unavailable store" true
      (List.exists (fun (row : Inventory.keeper) ->
        row.keeper_id = "reviewer" && match row.ordinary with
        | Inventory.Unavailable _ -> true | _ -> false) unavailable))
;;

(* One Keeper's row is the element the fleet answer carries for it, and a
   name the fleet does not list, a path-shaped one included, answers [null]. *)
let test_one_keepers_row_is_its_fleet_row () =
  let base = fresh_dir "masc-memory-health-one-row" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  ignore (write_snapshot ~keepers_dir ~keeper_id:"solo" [ fact "A"; fact "B" ]);
  ignore (write_snapshot ~keepers_dir ~keeper_id:"other" [ fact "C" ]);
  let fleet = Health.keeper_memory_health_http_json ~base_path:base in
  let answer = Health.keeper_memory_health_row_http_json ~base_path:base ~keeper:"solo" in
  Alcotest.(check string) "the row answer names the fleet schema"
    "keeper.memory_os.current_health.v19" (string_field "schema" answer);
  Alcotest.(check bool) "the row is the fleet's row for the Keeper" true
    (Yojson.Safe.equal (keeper_obj "solo" fleet) (member "keeper" answer));
  let row_of keeper =
    member "keeper" (Health.keeper_memory_health_row_http_json ~base_path:base ~keeper)
  in
  Alcotest.(check bool) "an unlisted Keeper answers no row" true
    (Yojson.Safe.equal `Null (row_of "absent"));
  Alcotest.(check bool) "a path-shaped name answers no row" true
    (Yojson.Safe.equal `Null (row_of "../solo"))
;;

(* The totals count the rows and the alert summary counts each severity. *)
let test_totals_count_the_rows () =
  let module Totals = Masc.Keeper_memory_health_totals in
  let row ?(alerts = []) ?(failures = 0)
      ?(snapshot_present = true) ?(read_error = false) facts : Totals.Row.t =
    { Totals.Row.facts
    ; observed_facts = facts
    ; derived_facts = 0
    ; support_invalidations = 0
    ; snapshot_bytes = 10
    ; added = 1
    ; removed = 0
    ; source_facts = 0
    ; source_invalidations = 0
    ; source_snapshot_bytes = 0
    ; librarian_failures = failures
    ; vision_ingest_errors = 0
    ; read_error
    ; source_read_error = false
    ; snapshot_present
    ; alerts
    }
  in
  let measured = Totals.of_rows [ row 2; row 3 ] in
  Alcotest.(check int) "facts are summed" 5 measured.Totals.facts;
  let mixed =
    Totals.of_rows
      [ row 1 ~failures:1 ~snapshot_present:false ~read_error:true
          ~alerts:[ Totals.Alert_warn; Totals.Alert_error ]
      ; row 1
      ]
  in
  Alcotest.(check int) "warn alerts" 1 mixed.Totals.warn_alerts;
  Alcotest.(check int) "error alerts" 1 mixed.Totals.error_alerts;
  Alcotest.(check int) "every alert" 2 mixed.Totals.total_alerts;
  Alcotest.(check int) "Keepers with alerts" 1 mixed.Totals.keepers_with_alerts;
  Alcotest.(check int) "read errors" 1 mixed.Totals.read_errors;
  Alcotest.(check int) "a Keeper with failures and no snapshot starves" 1
    mixed.Totals.librarian_starving_keepers;
  Alcotest.(check int) "empty rows have zero facts" 0 (Totals.of_rows []).Totals.facts
;;

let test_a_merged_row_is_the_fleet_read_after_the_write () =
  let base = fresh_dir "masc-memory-health-merge" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  ignore (write_snapshot ~keepers_dir ~keeper_id:"alpha" [ fact "A" ]);
  ignore (write_snapshot ~keepers_dir ~keeper_id:"beta" [ fact "B1"; fact "B2" ]);
  let fleet_before = Health.keeper_memory_health_http_json ~base_path:base in
  Alcotest.(check int) "initial alpha facts" 1 (int_field "facts" (keeper_obj "alpha" fleet_before));
  ignore (write_snapshot ~keepers_dir ~keeper_id:"alpha" [ fact "A"; fact "A2"; fact "A3" ]);
  let row_answer = Health.keeper_memory_health_row_http_json ~base_path:base ~keeper:"alpha" in
  let fleet_after = Health.keeper_memory_health_http_json ~base_path:base in
  Alcotest.(check int) "single-keeper row reflects updated facts" 3
    (int_field "facts" (member "keeper" row_answer));
  Alcotest.(check int) "fleet answer reflects updated facts" 3
    (int_field "facts" (keeper_obj "alpha" fleet_after));
  Alcotest.(check bool) "unlisted keeper returns null row" true
    (is_null (member "keeper" (Health.keeper_memory_health_row_http_json ~base_path:base ~keeper:"absent")))
;;

let test_health_uses_one_writer_binding () =
  let base_path = Unix.realpath (fresh_dir "masc-memory-health-binding") in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  with_env "MASC_CONFIG_DIR" (Filename.concat base_path "config") @@ fun () ->
  Eio_main.run @@ fun _ ->
  Eio.Switch.run @@ fun sw ->
  let config = Masc.Workspace.default_config base_path in
  let link = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let a = Filename.concat base_path "a" and b = Filename.concat base_path "b" in
  let keeper_id = "solo" in
  ignore (write_snapshot ~keepers_dir:a ~keeper_id [ fact "first" ]);
  ignore (write_snapshot ~keepers_dir:a ~keeper_id [ fact "second" ]);
  ignore (write_snapshot ~keepers_dir:b ~keeper_id [ fact "replacement" ]);
  Fs_compat.mkdir_p (Filename.dirname link);
  Unix.symlink a link;
  let start ?(sw = sw) () =
    ignore (Masc.Keeper_memory_writers.start ~config ~sw
      ~ask:(fun _ -> failwith "health asked")
      ~ask_room:(fun _ -> failwith "health made room")
      ~start_turn_log:(fun _ -> Error "health started a writer"))
  in
  let started = ref false in
  let keeper_health ~config ~keepers_dir name =
    if not !started then (started := true; start ());
    Health.For_testing.keeper_health ~config ~keepers_dir name
  in
  let fleet () = keeper_obj keeper_id (Health.keeper_memory_health_http_json ~base_path) in
  let row () = member "keeper" (Health.keeper_memory_health_row_http_json ~base_path ~keeper:keeper_id) in
  let check revision writer json =
    Alcotest.(check int) "revision belongs to the captured directory" revision (int_field "revision" json);
    Alcotest.(check string) "table captured with the directory" writer (string_field "kind" (member "writer" json))
  in
  Health.For_testing.with_runtime ~keeper_health @@ fun () ->
  let config_keepers_dir = Unix.realpath link in
  let runtime_keepers_dir = Masc.Workspace.keepers_runtime_dir config in
  let invalidate = Health.watch_fleet ~base_path ~config_keepers_dir ~runtime_keepers_dir in
  let cached (key, read) =
    Dashboard_cache.get_or_compute key ~ttl:60.0 (Pool_work.cpu ~name:__FUNCTION__ read)
    |> keeper_obj keeper_id
  in
  let offline = Health.fleet_cache_key ~base_path in
  check 2 "none_in_process" (fleet ());
  let owner = Health.fleet_cache_key ~base_path in
  Alcotest.(check bool) "starting the table drops the offline answer" false (String.equal offline owner);
  Unix.unlink link;
  Unix.symlink b link;
  check 2 "no_writer" (row ());
  check 2 "no_writer" (fleet ());
  Alcotest.(check string) "alias change keeps the active key" owner (Health.fleet_cache_key ~base_path);
  let delayed = Health.fleet_request ~base_path in
  start ();
  let next = Health.fleet_cache_key ~base_path in
  Alcotest.(check bool) "new store before the first write" false (String.equal owner next);
  check 1 "no_writer" (cached (Health.fleet_request ~base_path));
  check 2 "no_writer" (cached delayed);
  check 1 "no_writer" (row ());
  check 1 "no_writer" (fleet ());
  let empty () = Option.is_none (Dashboard_cache.peek next) in
  Alcotest.(check bool) "retired root cannot announce for B" false
    (invalidate ~keepers_dir:a ~keeper_id);
  Alcotest.(check bool) "B still cached" false (empty ());
  Alcotest.(check bool) "a runtime change reaches the latest store" true
    (invalidate ~keepers_dir:runtime_keepers_dir ~keeper_id);
  Alcotest.(check bool) "runtime notice drops B" true (empty ());
  check 1 "no_writer" (cached (Health.fleet_request ~base_path));
  ignore (write_snapshot ~keepers_dir:b ~keeper_id [ fact "new commit" ]);
  Alcotest.(check bool) "subscriber follows the installed table" true
    (invalidate ~keepers_dir:b ~keeper_id);
  Alcotest.(check bool) "new fleet is gone before publication" true (empty ());
  check 2 "no_writer" (cached (Health.fleet_request ~base_path));
  Eio.Switch.run (fun sw ->
    start ~sw ();
    Alcotest.(check bool) "even a same-path restart has a new table" false
      (String.equal next (Health.fleet_cache_key ~base_path)));
  let after_release () =
    let request = Health.fleet_request ~base_path in
    check 2 "none_in_process" (cached request);
    fst request
  in
  let no_owner = after_release () in
  Alcotest.(check bool) "offline B still follows runtime notices" true
    (invalidate ~keepers_dir:runtime_keepers_dir ~keeper_id);
  Alcotest.(check bool) "offline B no longer cached" true
    (Option.is_none (Dashboard_cache.peek no_owner));
  ignore (after_release ());
  Alcotest.(check bool) "offline B can announce source writes" true
    (invalidate ~keepers_dir:b ~keeper_id);
  Alcotest.(check bool) "offline B source update evicts the payload" true
    (Option.is_none (Dashboard_cache.peek no_owner))
;;

let test_memory_health_reloads_only_the_changed_keeper () =
  let base = fresh_dir "masc-memory-health-incremental" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  ignore (write_snapshot ~keepers_dir ~keeper_id:"alpha" [fact "alpha one"]);
  ignore (write_snapshot ~keepers_dir ~keeper_id:"beta" [fact "beta one"]);
  let reads = Hashtbl.create 2 in
  let count keeper_id =
    Hashtbl.replace reads keeper_id (1 + Option.value ~default:0 (Hashtbl.find_opt reads keeper_id))
  in
  let read_count keeper_id = Option.value ~default:0 (Hashtbl.find_opt reads keeper_id) in
  Health.For_testing.with_runtime
    ~keeper_health:(fun ~config ~keepers_dir keeper_id ->
      count keeper_id;
      Health.For_testing.keeper_health ~config ~keepers_dir keeper_id)
    (fun () ->
      ignore (Health.keeper_memory_health_http_json ~base_path:base);
      ignore (Health.keeper_memory_health_http_json ~base_path:base);
      Alcotest.(check int) "alpha is cold once" 1 (read_count "alpha");
      Alcotest.(check int) "beta is cold once" 1 (read_count "beta");
      ignore (write_snapshot ~keepers_dir ~keeper_id:"alpha" [fact "alpha one"; fact "alpha two"]);
      let json = Health.keeper_memory_health_http_json ~base_path:base in
      Alcotest.(check int) "only alpha is refreshed" 2 (read_count "alpha");
      Alcotest.(check int) "beta is not reloaded" 1 (read_count "beta");
      Alcotest.(check int) "the committed alpha revision is visible" 2
        (int_field "revision" (keeper_obj "alpha" json));
      ignore (Health.keeper_memory_health_http_json ~base_path:base);
      Alcotest.(check int) "alpha is warm too" 2 (read_count "alpha");
      Alcotest.(check int) "beta remains warm" 1 (read_count "beta"))
;;

let test_row_health_reads_use_cache_and_invalidate () =
  let base = fresh_dir "masc-memory-health-row-cache" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  ignore (write_snapshot ~keepers_dir ~keeper_id:"alpha" [fact "alpha one"]);
  let attempts = ref 0 in
  Health.For_testing.with_runtime
    ~keeper_health:(fun ~config ~keepers_dir keeper_id ->
      incr attempts;
      Health.For_testing.keeper_health ~config ~keepers_dir keeper_id)
    (fun () ->
      ignore (Health.keeper_memory_health_row_http_json ~base_path:base ~keeper:"alpha");
      ignore (Health.keeper_memory_health_row_http_json ~base_path:base ~keeper:"alpha");
      Alcotest.(check int) "the row is cold once and then warm" 1 !attempts;
      ignore (write_snapshot ~keepers_dir ~keeper_id:"alpha" [fact "alpha one"; fact "alpha two"]);
      ignore (Health.keeper_memory_health_row_http_json ~base_path:base ~keeper:"alpha");
      Alcotest.(check int) "only the committed row is refreshed" 2 !attempts;
      ignore (Health.keeper_memory_health_row_http_json ~base_path:base ~keeper:"alpha");
      Alcotest.(check int) "the refreshed row is warm" 2 !attempts)
;;

let test_cold_health_read_and_commit_do_not_deadlock () =
  let base = fresh_dir "masc-memory-health-lock-order" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  ignore (write_snapshot ~keepers_dir ~keeper_id:"alpha" [fact "before commit"]);
  let cold_health = Health.For_testing.keeper_health
      ~config:(Masc.Workspace.default_config base) ~keepers_dir "alpha" in
  let read_started = Atomic.make false in
  let allow_return = Atomic.make false in
  let writer_finished = Atomic.make false in
  let attempts = ref 0 in
  let wait_for_commit () =
    let deadline = Unix.gettimeofday () +. 2.0 in
    let rec wait () =
      if Atomic.get writer_finished then true
      else if Unix.gettimeofday () >= deadline then false
      else (Unix.sleepf 0.005; wait ())
    in
    wait ()
  in
  Health.For_testing.with_runtime
    ~keeper_health:(fun ~config ~keepers_dir keeper_id ->
      incr attempts;
      if !attempts = 1 then begin
        Atomic.set read_started true;
        while not (Atomic.get allow_return) do Unix.sleepf 0.001 done;
        cold_health
      end else
        Health.For_testing.keeper_health ~config ~keepers_dir keeper_id)
    (fun () ->
      let reader = Domain.spawn (fun () ->
        Health.keeper_memory_health_http_json ~base_path:base)
      in
      while not (Atomic.get read_started) do Unix.sleepf 0.001 done;
      let writer = Domain.spawn (fun () ->
        Fun.protect
          ~finally:(fun () -> Atomic.set writer_finished true)
          (fun () ->
            ignore (write_snapshot ~keepers_dir ~keeper_id:"alpha"
              [fact "before commit"; fact "after commit"])))
      in
      let finished_before_return = wait_for_commit () in
      Atomic.set allow_return true;
      Domain.join writer;
      let json = Domain.join reader in
      Alcotest.(check bool) "commit finished before the cold read resumed" true finished_before_return;
      Alcotest.(check int) "the newer commit wins over the cold read" 2
        (int_field "revision" (keeper_obj "alpha" json));
      Alcotest.(check int) "the superseded read was retried" 2 !attempts)
;;

let () =
  Alcotest.run
    "server_dashboard_http_keeper_memory_health"
    [ ( "current snapshot"
      , [ Alcotest.test_case "a write reloads only its own Keeper" `Quick
            test_memory_health_reloads_only_the_changed_keeper
        ; Alcotest.test_case "row reads use cache and invalidate on writes" `Quick
            test_row_health_reads_use_cache_and_invalidate
        ; Alcotest.test_case "cold health read and commit do not deadlock" `Quick
            test_cold_health_read_and_commit_do_not_deadlock
        ; Alcotest.test_case "one directory and table per response" `Quick test_health_uses_one_writer_binding
        ; Alcotest.test_case "one Keeper's row is its fleet row" `Quick
            test_one_keepers_row_is_its_fleet_row
        ; Alcotest.test_case "the totals count the rows" `Quick test_totals_count_the_rows
        ; Alcotest.test_case "a merged row is the fleet read after the write" `Quick
            test_a_merged_row_is_the_fleet_read_after_the_write
        ; Alcotest.test_case "curator canonical owners and malformed config" `Quick
            test_curator_inventory_canonical_owner_discovery
        ; Alcotest.test_case "curator inventory binds committed sources and retractions" `Quick
            test_curator_inventory_binds_actual_commits
        ; Alcotest.test_case "workspace context malformed paths and source snapshot" `Quick
            test_workspace_context_path_errors_and_source_snapshot
        ; Alcotest.test_case "workspace context discovery not directory" `Quick
            test_workspace_context_discovery_not_directory
        ; Alcotest.test_case "explicit base path" `Quick
            test_uses_explicit_base_path_not_ambient_resolver
        ; Alcotest.test_case "revision bytes and delta" `Quick
            test_reports_revision_snapshot_bytes_and_latest_delta
        ; Alcotest.test_case "derived facts and support invalidations" `Quick
            test_reports_derived_facts_and_support_invalidations
        ; Alcotest.test_case "journal unreadable is not empty" `Quick
            test_journal_outcome_distinguishes_unreadable_from_empty
        ; Alcotest.test_case "journal failure retains evidence and recovers" `Quick
            test_journal_failure_keeps_evidence_and_recovers_without_another_commit
        ; Alcotest.test_case "historical times preserve trend deltas" `Quick
            test_legacy_times_preserve_the_trend
        ; Alcotest.test_case "journal reports skipped rows and retains valid commits" `Quick
            test_journal_skips_reported_rows_and_keeps_valid_commits
        ; Alcotest.test_case "corrupt snapshot visible" `Quick
            test_corrupt_snapshot_is_visible_as_read_error
        ; Alcotest.test_case "sort and empty store" `Quick
            test_sorts_by_snapshot_bytes_and_handles_empty_store
        ; Alcotest.test_case "configured keeper without snapshot" `Quick
            test_configured_keeper_without_snapshot_gets_row
        ; Alcotest.test_case "librarian starvation error alert" `Quick
            test_librarian_starvation_is_error_alert
        ; Alcotest.test_case "librarian failures warn alert" `Quick
            test_librarian_failures_with_snapshot_is_warn_alert
        ; Alcotest.test_case "toml name override canonical identity" `Quick
            test_toml_name_override_uses_canonical_identity
        ; Alcotest.test_case "source-only snapshot counted" `Quick
            test_source_only_snapshot_is_enumerated_and_counted
        ; Alcotest.test_case "corrupt source snapshot visible" `Quick
            test_corrupt_source_snapshot_is_visible
        ] )
    ]
;;
