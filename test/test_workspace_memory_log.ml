module Log = Masc.Workspace_memory_log

let temp_dir prefix =
  let dir = Filename.temp_file prefix "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let with_temp_dir prefix f =
  let dir = temp_dir prefix in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree dir with _ -> ())
    (fun () -> f dir)

(* The log names each batch itself, so the changes take the name it gives. *)
let append_batch ~path ~(header : Log.batch_header) ~changes ~committed_at =
  Result.bind
    (Log.prepare_batch
       ~path
       ~author:header.author
       ~started_at:header.started_at
       ~expected_changes:header.expected_changes)
    (fun (prepared : Log.prepared) ->
       let changes =
         List.map
           (fun (change : Log.change_entry) ->
              { change with batch_id = prepared.header.batch_id })
           changes
       in
       Log.commit_prepared_batch ~path prepared ~changes ~committed_at)

let make_change ~seq ~batch_id ~fact_id ~summary : Log.change_entry =
  { seq
  ; batch_id
  ; fact_id
  ; summary
  ; payload = `Assoc [ "fact_id", `String fact_id; "seq", `Int seq ]
  ; recorded_at = Printf.sprintf "2026-10-14T09:00:%02dZ" seq
  }

let test_codec_round_trip_and_errors () =
  let records : Log.log_record list =
    [ Log.Prepared
        { batch_id = "batch-1"
        ; author = "curator"
        ; started_at = "2026-10-14T09:00:00Z"
        ; expected_changes = 1
        }
    ; Log.Change
        (make_change
           ~seq:1
           ~batch_id:"batch-1"
           ~fact_id:"fact-1"
           ~summary:"Claim c1 created by writer")
    ; Log.Committed
        { batch_id = "batch-1"
        ; committed_at = "2026-10-14T09:00:02Z"
        ; final_seq = 1
        }
    ; Log.Aborted
        { batch_id = "batch-2"
        ; aborted_at = "2026-10-14T09:01:00Z"
        ; reason = "ledger_save_failed"
        }
    ]
  in
  List.iter
    (fun record ->
       match Result.bind (Log.record_to_json_line record) Log.record_of_json_line with
       | Ok decoded ->
         Alcotest.(check bool)
           "round-trip record equality"
           true
           (decoded = record)
       | Error err -> Alcotest.fail (Log.error_to_string err))
    records;
  (match Log.record_of_yojson (`Assoc [ "kind", `String "mystery" ]) with
   | Error (Log.Unknown_record_kind "mystery") -> ()
   | _ -> Alcotest.fail "expected Unknown_record_kind");
  (match Log.record_of_yojson (`Assoc [ "kind", `String "committed" ]) with
   | Error (Log.Missing_field "batch_id") -> ()
   | _ -> Alcotest.fail "expected Missing_field batch_id");
  (match
     Log.record_of_yojson
       (`Assoc
          [ "kind", `String "prepared"
          ; "batch_id", `String "b1"
          ; "author", `String "curator"
          ; "started_at", `String "2026-10-14T09:00:00Z"
          ; "expected_changes", `Int (-1)
          ])
   with
   | Error (Log.Invalid_field { field = "expected_changes"; _ }) -> ()
   | _ -> Alcotest.fail "expected Invalid_field expected_changes");
  match Log.record_of_json_line "{not valid json" with
  | Error (Log.Malformed_json _) -> ()
  | _ -> Alcotest.fail "expected Malformed_json"

let test_batch_visibility_and_isolation () =
  let c1 =
    make_change ~seq:1 ~batch_id:"b-commit-1" ~fact_id:"f1" ~summary:"line 1"
  in
  let c2 =
    make_change ~seq:2 ~batch_id:"b-commit-1" ~fact_id:"f2" ~summary:"line 2"
  in
  let c_aborted =
    make_change
      ~seq:3
      ~batch_id:"b-aborted"
      ~fact_id:"f3"
      ~summary:"aborted line"
  in
  let c_commit_2 =
    make_change ~seq:3 ~batch_id:"b-commit-2" ~fact_id:"f4" ~summary:"line 3"
  in
  let c_dangling =
    make_change
      ~seq:4
      ~batch_id:"b-incomplete"
      ~fact_id:"f5"
      ~summary:"dangling line"
  in
  let records : Log.log_record list =
    [ Log.Prepared
        { batch_id = "b-commit-1"
        ; author = "curator"
        ; started_at = "2026-10-14T09:00:00Z"
        ; expected_changes = 2
        }
    ; Log.Change c1
    ; Log.Change c2
    ; Log.Committed
        { batch_id = "b-commit-1"
        ; committed_at = "2026-10-14T09:00:05Z"
        ; final_seq = 2
        }
    ; Log.Prepared
        { batch_id = "b-aborted"
        ; author = "curator"
        ; started_at = "2026-10-14T09:01:00Z"
        ; expected_changes = 1
        }
    ; Log.Change c_aborted
    ; Log.Aborted
        { batch_id = "b-aborted"
        ; aborted_at = "2026-10-14T09:01:02Z"
        ; reason = "transient_failure"
        }
    ; Log.Prepared
        { batch_id = "b-commit-2"
        ; author = "curator"
        ; started_at = "2026-10-14T09:02:00Z"
        ; expected_changes = 1
        }
    ; Log.Change c_commit_2
    ; Log.Committed
        { batch_id = "b-commit-2"
        ; committed_at = "2026-10-14T09:02:05Z"
        ; final_seq = 3
        }
    ; Log.Prepared
        { batch_id = "b-incomplete"
        ; author = "curator"
        ; started_at = "2026-10-14T09:03:00Z"
        ; expected_changes = 2
        }
    ; Log.Change c_dangling
    ]
  in
  let report = Log.recover records in
  Alcotest.(check (list int))
    "only committed changes are visible"
    [ 1; 2; 3 ]
    (List.map (fun (c : Log.change_entry) -> c.seq) report.committed_changes);
  Alcotest.(check (list string))
    "committed summaries match b-commit-1 and b-commit-2 only"
    [ "line 1"; "line 2"; "line 3" ]
    (List.map
       (fun (c : Log.change_entry) -> c.summary)
       report.committed_changes);
  Alcotest.(check int) "last_committed_seq is 3" 3 report.last_committed_seq;
  Alcotest.(check (list string))
    "incomplete batch detected at EOF"
    [ "b-incomplete" ]
    (List.map
       (fun (h : Log.batch_header) -> h.batch_id)
       report.incomplete_batches);
  Alcotest.(check (list string))
    "aborted batch recorded"
    [ "b-aborted" ]
    report.aborted_batches

let test_file_crash_recovery_aborts_incomplete () =
  with_temp_dir "workspace-memory-log-test" (fun dir ->
    let path = Log.log_path ~base_path:dir in
    let header_ok : Log.batch_header =
      { batch_id = "batch-ok"
      ; author = "curator"
      ; started_at = "2026-10-14T09:00:00Z"
      ; expected_changes = 2
      }
    in
    let changes_ok =
      [ make_change ~seq:1 ~batch_id:"batch-ok" ~fact_id:"f1" ~summary:"s1"
      ; make_change ~seq:2 ~batch_id:"batch-ok" ~fact_id:"f2" ~summary:"s2"
      ]
    in
    (match
       append_batch
         ~path
         ~header:header_ok
         ~changes:changes_ok
         ~committed_at:"2026-10-14T09:00:10Z"
     with
     | Ok final_seq -> Alcotest.(check int) "final_seq is 2" 2 final_seq
     | Error err -> Alcotest.fail (Log.error_to_string err));
    (* Simulate writer crash after Prepared + 1 complete Change + a cut-off newline-less line (B2) *)
    let header_crash : Log.batch_header =
      { batch_id = "batch-crash"
      ; author = "curator"
      ; started_at = "2026-10-14T09:05:00Z"
      ; expected_changes = 2
      }
    in
    let dangling_change =
      make_change
        ~seq:3
        ~batch_id:"batch-crash"
        ~fact_id:"f3"
        ~summary:"uncommitted"
    in
    (match Log.append_record ~path (Log.Prepared header_crash) with
     | Ok () -> ()
     | Error err -> Alcotest.fail (Log.error_to_string err));
    (match Log.append_record ~path (Log.Change dangling_change) with
     | Ok () -> ()
     | Error err -> Alcotest.fail (Log.error_to_string err));
    (* Append a truncated newline-less JSON fragment simulating crash mid-write *)
    Test_file_fixture.append_bytes path "{\"kind\":\"change\",\"seq\":4,\"batch_id\":\"batch-crash";
    let before_abort =
      match Log.recover_file ~path with
      | Ok r -> r
      | Error err -> Alcotest.fail (Log.error_to_string err)
    in
    Alcotest.(check int)
      "2 committed changes before abort"
      2
      (List.length before_abort.committed_changes);
    Alcotest.(check (list string))
      "batch-crash is incomplete before abort despite cut-off tail"
      [ "batch-crash" ]
      (List.map
         (fun (h : Log.batch_header) -> h.batch_id)
         before_abort.incomplete_batches);
    let after_abort =
      match
        Log.abort_incomplete_batches
          ~path
          ~aborted_at:"2026-10-14T09:06:00Z"
          ~reason:"crash_recovery"
          before_abort
      with
      | Ok r -> r
      | Error err -> Alcotest.fail (Log.error_to_string err)
    in
    Alcotest.(check int)
      "incomplete_batches cleared in returned report"
      0
      (List.length after_abort.incomplete_batches);
    Alcotest.(check (list string))
      "aborted_batches contains batch-crash"
      [ "batch-crash" ]
      after_abort.aborted_batches;
    (* Reload from disk to verify the cut-off tail was truncated and Aborted record was durably appended *)
    let reloaded =
      match Log.recover_file ~path with
      | Ok r -> r
      | Error err -> Alcotest.fail (Log.error_to_string err)
    in
    Alcotest.(check int)
      "reloaded log has 0 incomplete batches"
      0
      (List.length reloaded.incomplete_batches);
    Alcotest.(check (list string))
      "reloaded log records batch-crash as aborted"
      [ "batch-crash" ]
      reloaded.aborted_batches;
    Alcotest.(check int)
      "reloaded log keeps last_committed_seq = 2"
      2
      reloaded.last_committed_seq;
    (* B1: Appending a batch with stale seq (<= last_committed_seq = 2) or duplicate batch_id is rejected *)
    let stale_header : Log.batch_header =
      { batch_id = "batch-stale"
      ; author = "curator"
      ; started_at = "2026-10-14T09:07:00Z"
      ; expected_changes = 1
      }
    in
    let stale_change =
      make_change ~seq:2 ~batch_id:"batch-stale" ~fact_id:"f-stale" ~summary:"stale"
    in
    (match
       append_batch
         ~path
         ~header:stale_header
         ~changes:[ stale_change ]
         ~committed_at:"2026-10-14T09:07:01Z"
     with
     | Error (Log.Invalid_batch _) -> ()
     | Ok seq ->
       Alcotest.fail (Printf.sprintf "expected stale seq to fail, got Ok %d" seq)
     | Error err -> Alcotest.fail (Log.error_to_string err))
  )

(* A curator claim, a conflict description or an abort reason may span lines.
   The log keeps them and reads the file back whole. *)
let test_free_text_line_breaks_read_back () =
  with_temp_dir "wm-log-free-text" (fun dir ->
    let path = Filename.concat dir "log.jsonl" in
    let header : Log.batch_header =
      { batch_id = "b-claim"
      ; author = "curator"
      ; started_at = "2026-12-07T03:00:00Z"
      ; expected_changes = 1
      }
    in
    let summary = "Created claim c1: first line\nsecond line" in
    let change =
      make_change ~seq:1 ~batch_id:"b-claim" ~fact_id:"claim:c1" ~summary
    in
    (match
       append_batch
         ~path
         ~header
         ~changes:[ change ]
         ~committed_at:"2026-12-07T03:00:01Z"
     with
     | Ok 1 -> ()
     | Ok seq -> Alcotest.fail (Printf.sprintf "expected final_seq 1, got %d" seq)
     | Error err -> Alcotest.fail (Log.error_to_string err));
    let reason = "every slot refused\r\nthe tick asks again" in
    let aborted =
      match
        Log.prepare_batch
          ~path
          ~author:"curator"
          ~started_at:"2026-12-07T03:00:00Z"
          ~expected_changes:0
      with
      | Ok prepared -> prepared
      | Error err -> Alcotest.fail (Log.error_to_string err)
    in
    (match
       Log.abort_prepared_batch
         ~path
         aborted
         ~aborted_at:"2026-12-07T03:00:02Z"
         ~reason
     with
     | Ok () -> ()
     | Error err -> Alcotest.fail (Log.error_to_string err));
    (match Log.load_log ~path with
     | Error err -> Alcotest.fail (Log.error_to_string err)
     | Ok records ->
       Alcotest.(check (list string))
         "the abort reason reads back whole"
         [ reason ]
         (List.filter_map
            (function
              | Log.Aborted { reason; _ } -> Some reason
              | Log.Prepared _ | Log.Change _ | Log.Committed _ -> None)
            records));
    match Log.recover_file ~path with
    | Error err -> Alcotest.fail (Log.error_to_string err)
    | Ok report ->
      Alcotest.(check (list string))
        "the claim summary reads back whole"
        [ summary ]
        (List.map (fun (c : Log.change_entry) -> c.summary) report.committed_changes);
      Alcotest.(check (list string))
        "the aborted batch reads back"
        [ aborted.header.batch_id ]
        report.aborted_batches)

let test_a_record_the_reader_refuses_is_not_written () =
  with_temp_dir "wm-log-refused" (fun dir ->
    let path = Filename.concat dir "log.jsonl" in
    let blank = make_change ~seq:1 ~batch_id:"b1" ~fact_id:"f1" ~summary:"  " in
    (match Log.append_record ~path (Log.Change blank) with
     | Error (Log.Invalid_field { field = "summary"; _ }) -> ()
     | Ok () -> Alcotest.fail "a blank summary was written"
     | Error err -> Alcotest.fail (Log.error_to_string err));
    Alcotest.(check bool) "nothing reached the file" false (Sys.file_exists path))

let get = function
  | Ok value -> value
  | Error err -> Alcotest.fail (Log.error_to_string err)

let prepare ~path =
  Log.prepare_batch
    ~path
    ~author:"curator"
    ~started_at:"2026-12-24T09:00:00Z"
    ~expected_changes:1

let commit ~path ~seq (prepared : Log.prepared) =
  Log.commit_prepared_batch
    ~path
    prepared
    ~changes:
      [ make_change ~seq ~batch_id:prepared.header.batch_id ~fact_id:"f1" ~summary:"s1" ]
    ~committed_at:"2026-12-24T09:00:01Z"

(* A new batch needs the last commit, not the log before it: a damaged line there
   is for [recover_file] to report. A damaged line after the last commit may be a
   later commit, so it stops the batch. *)
let test_a_new_batch_reads_back_to_the_last_commit () =
  with_temp_dir "wm-log-tail" (fun dir ->
    let path = Filename.concat dir "log.jsonl" in
    Test_file_fixture.append_bytes path "not a record\n";
    List.iter
      (fun record -> get (Log.append_record ~path record))
      [ Log.Prepared
          { batch_id = "b1"
          ; author = "curator"
          ; started_at = "2026-12-24T08:00:00Z"
          ; expected_changes = 1
          }
      ; Log.Change (make_change ~seq:7 ~batch_id:"b1" ~fact_id:"f0" ~summary:"s0")
      ; Log.Committed
          { batch_id = "b1"; committed_at = "2026-12-24T08:00:01Z"; final_seq = 7 }
      ; Log.Aborted
          { batch_id = "b2"; aborted_at = "2026-12-24T08:00:02Z"; reason = "stopped" }
      ];
    let prepared = get (prepare ~path) in
    Alcotest.(check int) "numbered after the last commit" 7 prepared.after_seq;
    Alcotest.(check int) "the batch commits" 8 (get (commit ~path ~seq:8 prepared));
    Alcotest.(check int) "the next one follows it" 8 (get (prepare ~path)).after_seq;
    Test_file_fixture.append_bytes path "not a record\n";
    match prepare ~path with
    | Error (Log.Malformed_json _) -> ()
    | Error err -> Alcotest.fail (Log.error_to_string err)
    | Ok (_ : Log.prepared) -> Alcotest.fail "a possible later commit was passed over")

(* What [prepare_batch] read holds only while nobody writes to the log. *)
let test_a_commit_in_between_is_noticed () =
  with_temp_dir "wm-log-between" (fun dir ->
    let path = Filename.concat dir "log.jsonl" in
    let first = get (prepare ~path) in
    let second = get (prepare ~path) in
    (* A writer that stopped half way through a line. *)
    Test_file_fixture.append_bytes path "{\"kind\":\"cha";
    Alcotest.(check int) "the second batch commits" 1 (get (commit ~path ~seq:1 second));
    (match commit ~path ~seq:1 first with
     | Error (Log.Invalid_batch _) -> ()
     | Error err -> Alcotest.fail (Log.error_to_string err)
     | Ok (_ : Log.seq) -> Alcotest.fail "two commits took the same number");
    get
      (Log.abort_prepared_batch
         ~path
         first
         ~aborted_at:"2026-12-24T09:00:02Z"
         ~reason:"another batch came first");
    let report = get (Log.recover_file ~path) in
    Alcotest.(check (list string))
      "only the second batch is visible"
      [ second.header.batch_id ]
      (List.map (fun (c : Log.change_entry) -> c.batch_id) report.committed_changes);
    Alcotest.(check (list string))
      "the first batch is aborted"
      [ first.header.batch_id ]
      report.aborted_batches;
    Alcotest.(check int)
      "no batch is left in flight"
      0
      (List.length report.incomplete_batches))

(* Two Keepers' facts made one claim in one batch, and the claim was retracted
   later. Each change of the batch holds the whole sentence and names its own
   Keeper only, and the last one names none. *)
let test_a_report_is_cut_for_its_reader () =
  let module Ledger = Masc.Workspace_memory_ledger in
  let mine = "Gantry seven opens at dawn."
  and theirs = "Basalt ledgers sleep under the pier."
  and joint = "Harbour lamps are lit by both crews." in
  let change ~seq ~claim_id ~summary payload : Log.change_entry =
    { seq
    ; batch_id = "b1"
    ; fact_id = "claim:" ^ claim_id
    ; summary
    ; payload = `Assoc payload
    ; recorded_at = "2026-12-26T09:00:00Z"
    }
  in
  let created ~seq ~keeper_id ~claim_id text =
    let fact = Ledger.Ordinary { keeper_id; claim_sha256 = String.make 64 'a' } in
    change ~seq ~claim_id
      ~summary:(Printf.sprintf "Created claim %s: %s" claim_id text)
      [ "kind", `String "claim_created"
      ; "claim_id", `String claim_id
      ; "fact", Ledger.fact_ref_to_json fact
      ; "claim", `String text
      ]
  in
  let of_kind ~seq kind =
    change ~seq ~claim_id:"joint" ~summary:"Claim joint changed"
      [ "kind", `String kind; "claim_id", `String "joint" ]
  in
  let changes =
    [ created ~seq:1 ~keeper_id:"writer" ~claim_id:"mine" mine
    ; created ~seq:2 ~keeper_id:"other" ~claim_id:"theirs" theirs
    ; created ~seq:3 ~keeper_id:"writer" ~claim_id:"joint" joint
    ; created ~seq:4 ~keeper_id:"other" ~claim_id:"joint" joint
    ; of_kind ~seq:5 "claim_retracted"
    ]
  in
  let report : Log.recovery_report =
    { committed_changes = changes
    ; incomplete_batches = []
    ; aborted_batches = []
    ; last_committed_seq = 5
    }
  in
  let answer reads_keeper =
    let encoded entry =
      match Log.record_to_json_line (Log.Change entry) with
      | Ok line -> line
      | Error err -> Alcotest.fail (Log.error_to_string err)
    in
    match Log.for_reader ~reads_keeper report with
    | Ok shown ->
      ( shown.last_committed_seq
      , List.map (fun (entry : Log.change_entry) -> entry.seq) shown.committed_changes
      , String.concat "\n" (List.map encoded shown.committed_changes) )
    | Error err -> Alcotest.fail (Log.error_to_string err)
  in
  let cut_last_seq, cut_seqs, cut = answer (String.equal "writer") in
  let whole_last_seq, (_ : int list), whole = answer (Fun.const true) in
  List.iter
    (fun sentence ->
       Alcotest.(check (pair bool bool))
         (sentence ^ " is told to a reader of both Keepers alone")
         (true, false)
         ( String_util.contains_substring whole sentence
         , String_util.contains_substring cut sentence ))
    [ theirs; joint ];
  Alcotest.(check (list int)) "a reader keeps the change of its own Keeper" [ 1 ] cut_seqs;
  Alcotest.(check (pair int int)) "last_committed_seq follows reader-visible changes"
    (1, 5) (cut_last_seq, whole_last_seq);
  let shrink fields =
    let entry = change ~seq:6 ~claim_id:"mine" ~summary:"support changed"
        (("kind", `String "claim_shrank") :: fields) in
    Log.for_reader ~reads_keeper:(String.equal "writer")
      { report with committed_changes = changes @ [ entry ]; last_committed_seq = 6 }
  in
  let gone names = "vanished_keepers", `List (List.map (fun name -> `String name) names) in
  let reduced = "reduced_keepers", `List [`String "other"] in
  let hidden fields =
    match shrink fields with
    | Ok result -> Alcotest.(check int) "withhold the whole claim, including its first line" 0 result.last_committed_seq
    | Error err -> Alcotest.fail (Log.error_to_string err)
  in
  hidden [gone ["other"]];
  hidden [gone ["writer"]; reduced];
  List.iter (fun fields ->
    match shrink fields with
    | Error (Log.Invalid_field _) -> ()
    | Ok _ | Error _ -> Alcotest.fail "ambiguous support loss could reveal a Keeper")
    [ [gone []; "reduced_keepers", `String "other"]
    ; [gone ["other"]; reduced]
    ; [gone []; "reduced_keepers", `List []; reduced] ];
  (* Nobody can say whose words a payload of an unknown kind holds. *)
  match
    Log.for_reader ~reads_keeper:(Fun.const true)
      { report with committed_changes = [ of_kind ~seq:1 "claim_renamed" ] }
  with
  | Error (Log.Unknown_record_kind "claim_renamed") -> ()
  | Ok (_ : Log.recovery_report) -> Alcotest.fail "a payload of an unknown kind was shown"
  | Error err -> Alcotest.fail (Log.error_to_string err)

let () =
  Alcotest.run
    "Workspace_memory_log"
    [ ( "log"
      , [ Alcotest.test_case
            "JSONL codec round-trip and strict error variants"
            `Quick
            test_codec_round_trip_and_errors
        ; Alcotest.test_case
            "committed batch visibility vs uncommitted and aborted isolation"
            `Quick
            test_batch_visibility_and_isolation
        ; Alcotest.test_case
            "file crash recovery aborts incomplete batches"
            `Quick
            test_file_crash_recovery_aborts_incomplete
        ; Alcotest.test_case
            "free text with line breaks reads back"
            `Quick
            test_free_text_line_breaks_read_back
        ; Alcotest.test_case
            "a record the reader refuses is not written"
            `Quick
            test_a_record_the_reader_refuses_is_not_written
        ; Alcotest.test_case
            "a new batch reads back to the last commit"
            `Quick
            test_a_new_batch_reads_back_to_the_last_commit
        ; Alcotest.test_case
            "a commit in between is noticed"
            `Quick
            test_a_commit_in_between_is_noticed
        ; Alcotest.test_case
            "a report is cut for its reader"
            `Quick
            test_a_report_is_cut_for_its_reader
        ] )
    ]
