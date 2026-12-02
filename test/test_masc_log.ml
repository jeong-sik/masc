let find_entry ~module_name ~message =
  Log.Ring.recent ~limit:50 ~module_filter:module_name ()
  |> List.find_opt (fun (entry : Log.Ring.entry) -> String.equal entry.message message)

let latest_seq () =
  match Log.Ring.recent ~limit:1 () with
  | (entry : Log.Ring.entry) :: _ -> entry.seq
  | [] -> -1

let test_legacy_traceln_records_metadata () =
  let module_name = "TestLogLegacy" in
  let message =
    Printf.sprintf "[WARN] legacy warning %f" (Unix.gettimeofday ())
  in
  Log.legacy_traceln ~level:Log.Warn ~module_name message;
  match find_entry ~module_name ~message with
  | None -> Alcotest.fail "legacy traceln entry not found"
  | Some (entry : Log.Ring.entry) ->
      Alcotest.(check string)
        "source" "legacy_traceln"
        (Log.source_to_string entry.source);
      Alcotest.(check string)
        "level" "WARN"
        (Log.level_to_string entry.level)

let test_recent_since_seq_returns_only_new_entries () =
  let module_name = "TestLogDelta" in
  let baseline = latest_seq () in
  let info_message =
    Printf.sprintf "delta info %f" (Unix.gettimeofday ())
  in
  let warn_message =
    Printf.sprintf "delta warn %f" (Unix.gettimeofday ())
  in
  Log.info ~ctx:module_name "%s" info_message;
  Log.warn ~ctx:module_name "%s" warn_message;
  let entries =
    Log.Ring.recent ~limit:10 ~module_filter:module_name ~since_seq:baseline ()
  in
  Alcotest.(check (list string)) "delta messages"
    [ warn_message; info_message ]
    (List.map (fun (entry : Log.Ring.entry) -> entry.message) entries)

let test_recent_before_seq_returns_only_older_entries () =
  (* Backward "load older" paging: [before_seq] must return entries strictly
     older than the cursor, newest-first, respecting [limit], and compose with
     [since_seq] into a bounded window. *)
  let module_name = "TestLogBefore" in
  let baseline = latest_seq () in
  let messages =
    List.init 3 (fun i ->
      Printf.sprintf "before page msg %d %f" i (Unix.gettimeofday ()))
  in
  List.iter (fun m -> Log.info ~ctx:module_name "%s" m) messages;
  (* Newest-first within this module: [m2; m1; m0]. *)
  let scoped () =
    Log.Ring.recent ~limit:10 ~module_filter:module_name ~since_seq:baseline ()
  in
  let seqs =
    List.map (fun (entry : Log.Ring.entry) -> entry.seq, entry.message) (scoped ())
  in
  let seq_of message =
    match List.find_opt (fun (_, m) -> String.equal m message) seqs with
    | Some (seq, _) -> seq
    | None -> Alcotest.fail (Printf.sprintf "seq not found for %s" message)
  in
  let m0 = List.nth messages 0 in
  let m1 = List.nth messages 1 in
  let m2 = List.nth messages 2 in
  let names entries =
    List.map (fun (entry : Log.Ring.entry) -> entry.message) entries
  in
  (* Strictly older than m2 → m1, m0 (newest-first). *)
  Alcotest.(check (list string)) "before_seq excludes the cursor entry"
    [ m1; m0 ]
    (names
       (Log.Ring.recent ~limit:10 ~module_filter:module_name
          ~before_seq:(seq_of m2) ()));
  (* limit caps the page, keeping the newest of the older slice. *)
  Alcotest.(check (list string)) "before_seq respects limit"
    [ m1 ]
    (names
       (Log.Ring.recent ~limit:1 ~module_filter:module_name
          ~before_seq:(seq_of m2) ()));
  (* since_seq lower bound + before_seq upper bound → bounded window {m1}. *)
  Alcotest.(check (list string)) "before_seq composes with since_seq"
    [ m1 ]
    (names
       (Log.Ring.recent ~limit:10 ~module_filter:module_name
          ~since_seq:(seq_of m0) ~before_seq:(seq_of m2) ()))

let test_entry_to_json_keeper_name_none_serializes_system () =
  (* #18465: keeper_name=None must serialize as "system", not null *)
  let entry : Log.Ring.entry = {
    seq = 1;
    ts = "2026-05-26T00:00:00Z";
    level = Log.Info;
    source = Log.Structured;
    module_name = "test";
    keeper_name = None;
    turn_id = None;
    message = "test message";
    details = `Null;
    category = None;
    diagnostic_kind = None;
    diagnostic_recorded = true;
  } in
  let json = Log.Ring.entry_to_json entry in
  let keeper_name_val =
    Yojson.Safe.Util.member "keeper_name" json
    |> Yojson.Safe.Util.to_string
  in
  Alcotest.(check string) "keeper_name None → \"system\"" "system" keeper_name_val

let test_keeper_turn_identity_reaches_the_log_row () =
  let before = latest_seq () in
  let message = "retaining a Keeper turn in the log" in
  Log.Keeper.error ~keeper_name:"my-keeper" ~turn_id:17 "%s" message;
  let entries = Log.Ring.recent ~module_filter:"Keeper" ~since_seq:before () in
  match List.find_opt (fun (entry : Log.Ring.entry) -> String.equal entry.message message) entries with
  | None -> Alcotest.fail "Keeper event missing from the log"
  | Some entry ->
    let json = Log.Ring.entry_to_json entry in
    let open Yojson.Safe.Util in
    Alcotest.(check string) "emitting Keeper" "my-keeper" (member "keeper_name" json |> to_string);
    Alcotest.(check int) "emitting turn" 17 (member "turn_id" json |> to_int)

let test_entry_to_json_diagnostic_kind_wire_shape () =
  let base : Log.Ring.entry = {
    seq = 3;
    ts = "2026-05-26T00:00:00Z";
    level = Log.Warn;
    source = Log.Structured;
    module_name = "test";
    keeper_name = None;
    turn_id = None;
    message = "[MASC] Received SIGTERM, shutting down gracefully";
    details = `Null;
    category = None;
    diagnostic_kind = None;
    diagnostic_recorded = true;
  } in
  let json_none = Log.Ring.entry_to_json base in
  Alcotest.(check bool) "None always emits diagnostic_kind key on the wire" true
    (List.mem "diagnostic_kind" (Yojson.Safe.Util.keys json_none));
  Alcotest.(check string) "None diagnostic_kind wire shape is null"
    "null"
    (Yojson.Safe.to_string
       (Yojson.Safe.Util.member "diagnostic_kind" json_none));
  let json_sigterm =
    Log.Ring.entry_to_json
      { base with diagnostic_kind = Some (Log.External_signal Log.Sigterm) }
  in
  Alcotest.(check string) "External_signal Sigterm wire shape"
    {|{"kind":"external_signal","signal":"SIGTERM"}|}
    (Yojson.Safe.to_string
       (Yojson.Safe.Util.member "diagnostic_kind" json_sigterm));
  let json_sigint =
    Log.Ring.entry_to_json
      { base with diagnostic_kind = Some (Log.External_signal Log.Sigint) }
  in
  Alcotest.(check string) "External_signal Sigint wire shape"
    {|{"kind":"external_signal","signal":"SIGINT"}|}
    (Yojson.Safe.to_string
       (Yojson.Safe.Util.member "diagnostic_kind" json_sigint));
  let json_agent =
    Log.Ring.entry_to_json
      { base with diagnostic_kind = Some Log.Agent_decode_failure }
  in
  Alcotest.(check string) "Agent_decode_failure wire shape"
    {|{"kind":"agent_decode_failure"}|}
    (Yojson.Safe.to_string
       (Yojson.Safe.Util.member "diagnostic_kind" json_agent))

(* Local helper: this binary intentionally depends only on masc_log +
   alcotest-adjacent modules, so no String_util import. *)
let contains_substring haystack needle =
  let h = String.length haystack and n = String.length needle in
  let rec go i = i + n <= h && (String.sub haystack i n = needle || go (i + 1)) in
  n = 0 || go 0

let newest_entry ~module_name =
  match Log.Ring.recent ~limit:1 ~module_filter:module_name () with
  | entry :: _ -> entry
  | [] -> Alcotest.fail "no ring entry recorded"

(* #28925 gap 3: the recording path (ring + JSONL file sink render the same
   stored entry) must mask secret-shaped values at the sink, regardless of
   which emit wrapper produced the record. Token literals are concatenated
   synthetic values, not live credentials. *)
let test_push_masks_github_token_in_message () =
  let module_name = "TestLogRedactMsg" in
  let token = "ghp_" ^ "16C7e42F292c6912E7710c838347Ae178B4a" in
  Log.info ~ctx:module_name "deploy used %s" token;
  let entry = newest_entry ~module_name in
  Alcotest.(check bool) "token body absent from ring" false
    (contains_substring entry.message "16C7e42F292c6912");
  Alcotest.(check bool) "redaction marker present" true
    (contains_substring entry.message "[REDACTED]")

let test_push_masks_secrets_in_details () =
  let module_name = "TestLogRedactDetails" in
  let token = "github_pat_" ^ "11ABCDEFG0abcdefghijkl" in
  Log.emit Log.Info ~module_name
    ~details:
      (`Assoc
         [ ("note", `String ("auth via " ^ token))
         ; ("api_key", `String "plain-value-that-must-not-persist")
         ])
    "details redaction probe";
  let entry = newest_entry ~module_name in
  let rendered = Yojson.Safe.to_string entry.details in
  Alcotest.(check bool) "token absent from details leaf" false
    (contains_substring rendered "11ABCDEFG0abcdefghijkl");
  Alcotest.(check bool) "sensitive key value replaced" false
    (contains_substring rendered "plain-value-that-must-not-persist");
  Alcotest.(check bool) "marker present" true
    (contains_substring rendered "[REDACTED]")

(* A message assembled from external text can carry a multibyte character
   cut in half: a provider error body quoting the first 34 bytes of a token
   did exactly that, [Yojson.Safe.to_string] copied the bytes through, and
   the day file stopped decoding as UTF-8 for every reader
   (system_log_2026-09-11.jsonl seq 33886532). The sink owns the JSONL
   contract, so the sink is what keeps the line valid. *)
let open_file_sink ?identity_recheck_interval_s dir =
  match Log.Ring.init_file_sink ?identity_recheck_interval_s dir with
  | Ok () -> ()
  | Error error -> Alcotest.fail (Log.Ring.file_sink_error_to_string error)
;;

let test_sink_line_stays_valid_utf8_json () =
  let module_name = "TestLogUtf8Sink" in
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-log-utf8-%d-%d" (Unix.getpid ()) (Random.bits ()))
  in
  open_file_sink dir;
  (* 가 is EA B0 80; the last byte is missing, as after a byte-budget cut. *)
  let cut = "\xEA\xB0" in
  let message =
    Printf.sprintf
      "vision parse error: Invalid token '```json {\"text\": \"%s' %f"
      cut (Unix.gettimeofday ())
  in
  Log.emit Log.Error ~module_name
    ~details:(`Assoc [ ("raw", `String ("\xFF" ^ "tail")) ])
    message;
  let entry = newest_entry ~module_name in
  Alcotest.(check bool) "ring message is valid UTF-8" true
    (String.is_valid_utf_8 entry.message);
  Alcotest.(check bool) "the cut character became U+FFFD" true
    (contains_substring entry.message "\xEF\xBF\xBD");
  Alcotest.(check bool) "details leaf is valid UTF-8" true
    (String.is_valid_utf_8 (Yojson.Safe.to_string entry.details));
  let lines =
    Sys.readdir dir
    |> Array.to_list
    |> List.filter (fun name -> Filename.check_suffix name ".jsonl")
    |> List.concat_map (fun name ->
         In_channel.with_open_bin (Filename.concat dir name) In_channel.input_all
         |> String.split_on_char '\n')
    |> List.filter (fun line -> contains_substring line module_name)
  in
  match lines with
  | [] -> Alcotest.fail "the sink wrote no line for the entry"
  | line :: _ ->
    Alcotest.(check bool) "the persisted line is valid UTF-8" true
      (String.is_valid_utf_8 line);
    (match Yojson.Safe.from_string line with
     | exception Yojson.Json_error detail ->
       Alcotest.failf "the persisted line does not parse: %s" detail
     | json ->
       Alcotest.(check string) "the persisted message carries the entry"
         entry.message
         Yojson.Safe.Util.(json |> member "message" |> to_string))

let test_restore_preserves_serialized_diagnostics () =
  let module_name = "TestLogRestoreDiag" in
  let dir = Filename.temp_dir "masc-log-restore-diag-" "" in
  let cleanup () =
    (match Sys.readdir dir with
     | entries ->
       Array.iter
         (fun name ->
           try Sys.remove (Filename.concat dir name) with Sys_error _ -> ())
         entries
     | exception Sys_error _ -> ());
    try Unix.rmdir dir with Unix.Unix_error _ -> ()
  in
  Fun.protect ~finally:cleanup (fun () ->
    let today = Log.format_utc_date_of (Unix.gettimeofday ()) in
    let path = Filename.concat dir (Printf.sprintf "system_log_%s.jsonl" today) in
    let make_row seq diagnostic_kind message =
      Log.Ring.entry_to_json
        {
          seq;
          ts = "2026-11-27T00:00:00Z";
          level = Log.Warn;
          source = Log.Structured;
          module_name;
          keeper_name = None;
          turn_id = None;
          message;
          details = `Null;
          category = None;
          diagnostic_kind;
          diagnostic_recorded = true;
        }
      |> Yojson.Safe.to_string
    in
    let make_pre_upgrade_row seq message =
      `Assoc
        [
          ("seq", `Int seq);
          ("ts", `String "2026-11-27T00:00:00Z");
          ("level", `String "WARN");
          ("source", `String "structured");
          ("module", `String module_name);
          ("keeper_name", `String "system");
          ("turn_id", `Null);
          ("message", `String message);
          ("details", `Null);
          ("category", `Null);
        ]
      |> Yojson.Safe.to_string
    in
    let oc = open_out_bin path in
    Fun.protect
      ~finally:(fun () -> close_out_noerr oc)
      (fun () ->
        List.iter
          (fun line -> output_string oc line; output_char oc '\n')
          [
            make_pre_upgrade_row 1
              "[MASC] Received SIGTERM, pre-upgrade row without diagnostic_kind";
            make_row 2 (Some (Log.External_signal Log.Sigterm))
              "[MASC] Received SIGTERM, shutting down";
            make_row 3 (Some (Log.External_signal Log.Sigint))
              "[MASC] Received SIGINT, shutting down";
            make_row 4 (Some Log.Agent_decode_failure)
              "heartbeat: invalid agent JSON for alpha";
            make_row 5 None
              "[MASC] Received SIGTERM mentioned in prose without diagnostic tag";
            make_pre_upgrade_row 6
              "invalid agent JSON, pre-upgrade row without diagnostic_kind";
          ]);
    open_file_sink dir;
    Alcotest.(check int) "pre-upgrade unrecorded rows counted" 2
      (Log.Ring.unrecorded_diagnostic_count ());
    let restored =
      Log.Ring.recent ~limit:10 ~module_filter:module_name ~order:`Oldest_first ()
    in
    Alcotest.(check int) "six entries restored" 6 (List.length restored);
    let check_entry idx expected_kind expected_recorded =
      let (e : Log.Ring.entry) = List.nth restored idx in
      Alcotest.(check bool) (Printf.sprintf "entry %d diagnostic_kind" idx) true
        (e.diagnostic_kind = expected_kind);
      Alcotest.(check bool) (Printf.sprintf "entry %d diagnostic_recorded" idx)
        expected_recorded e.diagnostic_recorded
    in
    check_entry 0 None false;
    check_entry 1 (Some (Log.External_signal Log.Sigterm)) true;
    check_entry 2 (Some (Log.External_signal Log.Sigint)) true;
    check_entry 3 (Some Log.Agent_decode_failure) true;
    check_entry 4 None true;
    check_entry 5 None false;
    Log.emit Log.Info ~module_name "live post-restore entry";
    let live = newest_entry ~module_name in
    Alcotest.(check bool) "live entry has diagnostic_recorded=true" true
      live.diagnostic_recorded;
    Alcotest.(check int) "live push does not change unrecorded count" 2
      (Log.Ring.unrecorded_diagnostic_count ()))

let test_publication_hook_observes_actual_ring_overwrite () =
  Console_sink.For_testing.set_writer (Some (fun _ -> ()));
  let module_name = Masc.Failure_envelope.tool_host_log_module_name in
  let original = ref None and overwritten = ref [] and selected_overwrites = ref 0 in
  let unsubscribe = Log.Ring.subscribe_published (fun change ->
    if String.equal change.entry.module_name module_name
       && String.equal change.entry.message "original retained slot" then original := Some change.entry;
    match !original, change.overwritten with
    | Some original, Some previous when previous.seq = original.seq ->
        overwritten := (previous, change.entry,
          Operator_digest.tool_host_ring_change_affects_attention change) :: !overwritten
    | Some original, Some previous when previous.seq > original.seq
        && String.equal previous.module_name module_name
        && Operator_digest.tool_host_ring_change_affects_attention change ->
          incr selected_overwrites
    | (Some _ | None), (Some _ | None) -> ()) in
  Fun.protect ~finally:(fun () ->
    unsubscribe (); Console_sink.For_testing.set_writer None) (fun () ->
    (* Only the convenience console mirror is suppressed. The actual log
       producer and ring capacity/overwrite path remain in use. *)
    Log.legacy_stderr ~level:Log.Info ~module_name "original retained slot";
    let original = match !original with
      | Some original -> original | None -> Alcotest.fail "actual ring publication was not observed" in
    for _ = 1 to 12 do
      Log.legacy_stderr ~level:Log.Info ~module_name "newer module-window entry"
    done;
    for _ = 1 to Log.Ring.capacity - 12 do
      Log.legacy_stderr ~level:Log.Info ~module_name:"RingCapacityFill" "later ring entry"
    done;
    match !overwritten with
    | [previous, replacing, affects] ->
        Alcotest.(check int) "the source hook retains the exact overwritten incarnation" original.seq previous.seq;
        Alcotest.(check int) "the actual capacity wrap replaces this slot" (original.seq + Log.Ring.capacity) replacing.seq;
        Alcotest.(check bool) "overwriting an older unselected ToolHost row cannot feed back" false affects;
        for _ = 1 to 12 do
          Log.legacy_stderr ~level:Log.Info ~module_name:"RingCapacityFill" "overwrite selected module row"
        done;
        Alcotest.(check int) "the actual selected window overwrites retain source debt" 12 !selected_overwrites;
        Alcotest.(check int) "all overwritten module rows have actually left the retained ring" 0
          (List.length (Log.Ring.recent ~module_filter:module_name ()))
    | rows -> Alcotest.failf "expected one actual overwrite, got %d" (List.length rows))

let test_recent_filter_ci_categories_and_zero_alloc_miss () =
  Console_sink.For_testing.set_writer (Some (fun _ -> ()));
  Fun.protect
    ~finally:(fun () -> Console_sink.For_testing.set_writer None)
    (fun () ->
      let baseline = latest_seq () in
      let all_cats =
        [
          (Log.Fsm, "fsm-msg");
          (Log.Lifecycle, "lifecycle-msg");
          (Log.Directive, "directive-msg");
          (Log.Heartbeat, "heartbeat-msg");
          (Log.Tool, "tool-msg");
          (Log.Routine, "routine-msg");
          (Log.Boundary, "boundary-msg");
          (Log.Turn, "turn-msg");
          (Log.Broadcast, "broadcast-msg");
        ]
      in
      List.iter
        (fun (cat, msg) ->
          Log.emit Log.Warn ~module_name:"MixedCaseMod" ~category:cat msg)
        all_cats;
      Log.emit Log.Error ~module_name:"MixedCaseMod" "uncat-err";
      Log.emit Log.Info ~module_name:"MixedCaseMox" ~category:Log.Tool "same-len-other";
      Log.emit Log.Warn ~module_name:"Short" ~category:Log.Tool "diff-len-other";
      (* Case-insensitive ASCII matching with same-length and diff-length misses. *)
      let ci_hits =
        Log.Ring.recent ~limit:50 ~since_seq:baseline
          ~module_filter:"mIxEdCaSeMoD" ~order:`Oldest_first ()
      in
      Alcotest.(check int) "all 10 MixedCaseMod entries matched case-insensitively"
        10 (List.length ci_hits);
      (* Every closed category bit selects only its own entry. *)
      List.iter
        (fun (cat, expected_msg) ->
          let hits =
            Log.Ring.recent ~limit:10 ~since_seq:baseline
              ~module_filter:"mixedcasemod"
              ~categories:[ Log.Category cat ] ()
          in
          Alcotest.(check (list string))
            ("category bit " ^ expected_msg)
            [ expected_msg ]
            (List.map (fun (e : Log.Ring.entry) -> e.message) hits))
        all_cats;
      (* Uncategorized selector and exclude_categories composition. *)
      let uncat =
        Log.Ring.recent ~limit:10 ~since_seq:baseline
          ~module_filter:"MIXEDCASEMOD"
          ~min_level:(Log.level_to_int Log.Error)
          ~categories:[ Log.Uncategorized ] ()
      in
      Alcotest.(check (list string)) "uncategorized + Error filter"
        [ "uncat-err" ]
        (List.map (fun (e : Log.Ring.entry) -> e.message) uncat);
      (* Empty categories list and contradictory include/exclude both return []. *)
      Alcotest.(check int) "empty categories returns empty" 0
        (List.length
           (Log.Ring.recent ~limit:10 ~since_seq:baseline ~categories:[] ()));
      Alcotest.(check int) "disjoint include/exclude returns empty" 0
        (List.length
           (Log.Ring.recent ~limit:10 ~since_seq:baseline
              ~categories:[ Log.Category Log.Tool ]
              ~exclude_categories:[ Log.Category Log.Tool ] ()));
      Alcotest.(check int) "non-positive limit returns empty" 0
        (List.length
           (Log.Ring.recent ~limit:0 ~since_seq:baseline ()));
      (* Allocation regression guard: a full-ring scan on an absent module with
         category filters must allocate O(1) words, not O(capacity) strings. *)
      for _ = 1 to 2000 do
        Log.emit Log.Info ~module_name:"Keeper" ~category:Log.Routine "fill"
      done;
      let before_words = Gc.minor_words () in
      let miss =
        Log.Ring.recent ~limit:12 ~module_filter:"AbsentModuleFilter"
          ~categories:[ Log.Category Log.Tool; Log.Uncategorized ]
          ~exclude_categories:[ Log.Category Log.Routine ] ()
      in
      let alloc_words = Gc.minor_words () -. before_words in
      Alcotest.(check int) "absent module returns 0 entries" 0 (List.length miss);
      Alcotest.(check bool)
        (Printf.sprintf "scan allocated %.0f words (expected O(1) < 256)" alloc_words)
        true (alloc_words < 256.0))

let () =
  Alcotest.run "Masc_log" [
    ( "ring",
      [
        Alcotest.test_case "publication hook observes the actual capacity overwrite" `Quick
          test_publication_hook_observes_actual_ring_overwrite;
        Alcotest.test_case "recent filter case-insensitive module, bitmask categories, and O(1) miss alloc" `Quick
          test_recent_filter_ci_categories_and_zero_alloc_miss;
        Alcotest.test_case "legacy traceln records metadata" `Quick
          test_legacy_traceln_records_metadata;
        Alcotest.test_case "recent since_seq returns only new entries" `Quick
          test_recent_since_seq_returns_only_new_entries;
        Alcotest.test_case "recent before_seq returns only older entries" `Quick
          test_recent_before_seq_returns_only_older_entries;
        Alcotest.test_case
          "entry_to_json: keeper_name=None serializes as \"system\" (#18465)"
          `Quick test_entry_to_json_keeper_name_none_serializes_system;
        Alcotest.test_case
          "Keeper turn identity reaches the log row"
          `Quick test_keeper_turn_identity_reaches_the_log_row;
        Alcotest.test_case
          "entry_to_json: diagnostic_kind wire shape"
          `Quick test_entry_to_json_diagnostic_kind_wire_shape;
        Alcotest.test_case "push masks github token in message" `Quick
          test_push_masks_github_token_in_message;
        Alcotest.test_case "push masks secrets in details" `Quick
          test_push_masks_secrets_in_details;
        Alcotest.test_case "sink line stays valid UTF-8 JSON" `Quick
          test_sink_line_stays_valid_utf8_json;
        Alcotest.test_case "restore preserves serialized diagnostic kinds" `Quick
          test_restore_preserves_serialized_diagnostics;
      ] );
  ]
