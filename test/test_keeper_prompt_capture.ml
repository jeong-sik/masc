(* Logical prompt history, including repeated preparations of one turn,
   exact lookup and the distinction between absent and malformed captures. *)

module Capture = Masc.Keeper_prompt_capture
module Client_cache = Masc.Keeper_prompt_client_cache
module Memory = Masc.Keeper_memory_os_types
module Block_id = Prompt_block_id

let extra blocks =
  Masc.Keeper_context_assembly.assemble ~dynamic_context_partition:None
    ~existing_extra_system_context:None ~blocks
;;

let keeper = "test-keeper"

let temp_dir () =
  let path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-capture-%d-%d" (Unix.getpid ()) (Random.bits ()))
  in
  Unix.mkdir path 0o700;
  path
;;

let rec rm_rf path =
  match Unix.lstat path with
  | { st_kind = Unix.S_DIR; _ } ->
    Sys.readdir path |> Array.iter (fun e -> rm_rf (Filename.concat path e));
    (try Unix.rmdir path with Unix.Unix_error _ -> ())
  | _ -> (try Unix.unlink path with Unix.Unix_error _ -> ())
  | exception Unix.Unix_error _ -> ()
;;

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = temp_dir () in
  Eio.Switch.run
  @@ fun sw ->
  Eio.Switch.on_release sw (fun () -> rm_rf dir);
  let config = Workspace_core.default_config dir in
  ignore (Workspace_core.init config ~agent_name:(Some "test"));
  f config
;;

let latest_store_file store =
  match Dated_jsonl.month_dir_paths_newest_first_result store with
  | Ok (month_dir :: _) ->
    (match Dated_jsonl.day_file_paths_newest_first_result month_dir with
     | Ok (day_path :: _) -> day_path
     | Ok [] | Error _ -> Alcotest.fail "no day file")
  | Ok [] | Error _ -> Alcotest.fail "no month dir"
;;

let latest_day_file config keeper =
  latest_store_file (Masc.Keeper_types_support.keeper_prompt_capture_store config keeper)
;;

let read_single_row_json config keeper =
  let path = latest_day_file config keeper in
  match Fs_compat.load_file_opt path with
  | None -> Alcotest.fail "capture day file was not written"
  | Some contents ->
    (match Yojson.Safe.from_string (String.trim contents) with
     | `Assoc fields -> path, fields
     | _ -> Alcotest.fail "persisted capture row must be a JSON object")
;;

let write_single_row_fields path fields =
  let line = Yojson.Safe.to_string (`Assoc fields) ^ "\n" in
  match Fs_compat.save_file_atomic path line with
  | Ok () -> ()
  | Error detail -> Alcotest.failf "rewrite failed: %s" detail
;;

let test_capture_membership_requires_a_recall_block () =
  with_workspace (fun config ->
    let id = Memory.memory_id_of_claim "unrelated" in
    let write ordinary_memory_ids =
      Capture.write ~ordinary_memory_ids ~config ~keeper ~trace_id:"capture-membership" ~absolute_turn:1
        ~assembly:(extra [Block_id.Dynamic_context, "turn context"])
    in
    write (Some [id]);
    (match Capture.read ~config ~keeper with
     | Error Capture.Not_captured -> ()
     | Ok _ | Error _ -> Alcotest.fail "a membership claim without a recall block was written");
    write (Some []);
    let path, fields = read_single_row_json config keeper in
    let without_membership = List.remove_assoc "ordinary_memory_ids" fields in
    write_single_row_fields path without_membership;
    (match Capture.list_recent ~config ~keeper ~limit:1 with
     | Ok { ip_entries = [{ ie_ordinary_memory_ids = None; _ }]; ip_skipped_rows = 0; _ } -> ()
     | Ok _ | Error _ -> Alcotest.fail "a pre-membership capture must report unknown membership");
    write_single_row_fields path (("ordinary_memory_ids", `List [`String id]) :: without_membership);
    (match Capture.read ~config ~keeper with
     | Error (Capture.Malformed _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "a persisted membership without a recall block was read"))
;;

let test_digest_membership_and_text_share_the_same_render () =
  with_workspace (fun config ->
    let module Digest = Masc.Keeper_memory_digest in
    let origin : Memory.origin = { kind = Authored; trace_id = "digest-membership" } in
    let first = Memory.observed ~claim:"remember this" ~category:Fact ~now:0. ~origin in
    let large = Memory.observed ~claim:(String.make (Digest.max_rendered_bytes ()) 'x')
        ~category:Preference ~now:0. ~origin in
    let keepers_dir = Masc.Workspace.keepers_runtime_dir config in
    let project () = Digest.load_or_compile ~keepers_dir ~keeper_id:keeper ~revision:1 ~facts:[first; large] in
    let original = project () in
    Alcotest.(check (list string)) "only the fact fitting the prompt is included"
      [Memory.memory_id first] original.inline_memory_ids;
    let path = Digest.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper in
    let fields = Fs_compat.load_file path |> Yojson.Safe.from_string |> Yojson.Safe.Util.to_assoc in
    let forged = ("inline_memory_ids", `List [`String (Memory.memory_id large)])
      :: ("rendered", `String large.claim)
      :: List.remove_assoc "inline_memory_ids" (List.remove_assoc "rendered" fields) in
    Fs_compat.save_file path (Yojson.Safe.to_string (`Assoc forged));
    let repaired = project () in
    Alcotest.(check string) "source render survives a damaged cache" original.rendered repaired.rendered;
    Alcotest.(check (list string)) "the cache cannot add an omitted fact to a turn"
      original.inline_memory_ids repaired.inline_memory_ids)
;;

(* A recall block with the shape a live keeper writes, including the newlines
   and the leading rule that a naive JSON round trip would be tempted to trim. *)
let recall_text =
  "--- Memory OS Recall ---\n\
   LLM-selected current memory, revision 223, updated 2026-08-06T00:00:00Z.\n\
   [blocker] task-195 is blocked by the openssl link drift.\n"
;;

let test_text_survives_the_round_trip () =
  with_workspace (fun config ->
    Capture.write ~ordinary_memory_ids:None
      ~config
      ~keeper
      ~trace_id:"trace-a"
      ~absolute_turn:17534
      ~assembly:(extra [ Block_id.Dynamic_context, "board: 4 unclaimed\n"
        ; Block_id.Memory_os_recall, recall_text
        ]);
    match Capture.read ~config ~keeper with
    | Error error -> Alcotest.failf "read failed: %s" (Capture.read_error_to_string error)
    | Ok capture ->
      Alcotest.(check string) "trace id" "trace-a" capture.trace_id;
      Alcotest.(check int) "turn" 17534 capture.absolute_turn;
      Alcotest.(check (list string))
        "blocks keep assembly order"
        [ "dynamic_context"; "memory_os_recall" ]
        (List.map
           (fun (b : Capture.block) -> Block_id.to_string b.id)
           capture.blocks);
      (match capture.blocks with
       | [ _; recall ] ->
         Alcotest.(check string) "recall text is byte-identical" recall_text recall.text
       | _ -> Alcotest.fail "expected two blocks");
      Alcotest.(check (option string))
        "assembled text is byte-identical"
        (Some ("board: 4 unclaimed\n\n\n" ^ recall_text))
        capture.assembled)
;;

(* Turns accumulate in the dated history store; [read] returns the latest,
   [read_turn] addresses any prior turn by [turn_ref], and [list_recent]
   enumerates turns newest-first with shared content-addressed digests. *)
let test_multi_turn_history_and_read_turn () =
  with_workspace (fun config ->
    let fact = Memory.observed ~claim:"included" ~category:Fact ~now:0.
        ~origin:{ kind = Authored; trace_id = "trace-a" } in
    let recall = Masc.Keeper_memory_digest.compile ~keeper_id:keeper ~revision:1 ~facts:[fact] in
    Capture.write ~ordinary_memory_ids:None ~config ~keeper ~trace_id:"trace-a" ~absolute_turn:1
      ~assembly:(extra [ Block_id.Keeper_instructions, "shared" ]);
    (* A superseded preparation of the same turn must neither win over the
       captured recall nor push turn 1 out of the three-turn window. *)
    Capture.write ~ordinary_memory_ids:(Some []) ~config ~keeper
      ~trace_id:"trace-a" ~absolute_turn:2
      ~assembly:(extra [Block_id.Dynamic_context, "prior preparation"]);
    Capture.write ~ordinary_memory_ids:(Some recall.inline_memory_ids) ~config ~keeper ~trace_id:"trace-a" ~absolute_turn:2
      ~assembly:(extra [ Block_id.Keeper_instructions, "shared"
        ; Block_id.Memory_os_recall, recall.rendered
        ]);
    Capture.write ~ordinary_memory_ids:None ~config ~keeper ~trace_id:"trace-b" ~absolute_turn:3
      ~assembly:(extra [ Block_id.Keeper_instructions, "third" ]);
    (match Capture.read ~config ~keeper with
     | Error error -> Alcotest.failf "read failed: %s" (Capture.read_error_to_string error)
     | Ok latest ->
       Alcotest.(check string) "latest trace" "trace-b" latest.trace_id;
       Alcotest.(check int) "latest turn" 3 latest.absolute_turn;
       Alcotest.(check (option string)) "latest text" (Some "third") latest.assembled);
    let ref_1 = Ids.Turn_ref.make ~trace_id:"trace-a" ~absolute_turn:1 in
    let ref_2 = Ids.Turn_ref.make ~trace_id:"trace-a" ~absolute_turn:2 in
    let ref_missing = Ids.Turn_ref.make ~trace_id:"trace-a" ~absolute_turn:99 in
    (match Capture.read_turn ~config ~keeper ~turn_ref:ref_1 with
     | Error error -> Alcotest.failf "read_turn 1 failed: %s" (Capture.read_error_to_string error)
     | Ok c1 -> Alcotest.(check (option string)) "turn 1 preserved" (Some "shared") c1.assembled);
    (match Capture.read_turn ~config ~keeper ~turn_ref:ref_2 with
     | Error error -> Alcotest.failf "read_turn 2 failed: %s" (Capture.read_error_to_string error)
     | Ok c2 ->
       Alcotest.(check int) "turn 2 has two blocks" 2 (List.length c2.blocks);
       let wire = Capture.capture_response_to_json ~keeper c2 in
       Alcotest.(check string) "capture response schema" Capture.capture_schema
         (Yojson.Safe.Util.(wire |> member "schema" |> to_string)));
    (match Capture.read_turn ~config ~keeper ~turn_ref:ref_missing with
     | Error (Capture.Turn_not_captured missing) ->
       Alcotest.(check bool) "matches requested ref" true (Ids.Turn_ref.equal missing ref_missing)
     | Ok _ | Error _ -> Alcotest.fail "expected Turn_not_captured");
    match Capture.list_recent ~config ~keeper ~limit:3 with
    | Error error -> Alcotest.failf "list_recent failed: %s" (Capture.read_error_to_string error)
    | Ok page ->
      Alcotest.(check int) "no skipped rows" 0 page.ip_skipped_rows;
      Alcotest.(check (list int)) "newest first" [ 3; 2; 1 ]
        (List.map (fun (e : Capture.index_entry) -> e.ie_absolute_turn) page.ip_entries);
      (match page.ip_entries with
       | [ _; e2; e1 ] ->
         Alcotest.(check (option (list string))) "included fact identity belongs to turn 2"
           (Some [Memory.memory_id fact]) e2.ie_ordinary_memory_ids;
         Alcotest.(check (option (list string))) "unrecorded membership stays unknown"
           None e1.ie_ordinary_memory_ids;
         let sha_of entry id =
           match List.find_opt (fun (b : Capture.index_block) -> Block_id.equal b.ib_id id) entry.Capture.ie_blocks with
           | Some b -> b.ib_sha256
           | None -> Alcotest.fail "missing expected index block"
         in
         Alcotest.(check bool) "unchanged block reuses identical sha256" true
           (Agent_core_sha256.equal
              (sha_of e1 Block_id.Keeper_instructions) (sha_of e2 Block_id.Keeper_instructions))
       | _ -> Alcotest.fail "expected three index entries");
      let index_json = Capture.index_page_to_json page in
      Alcotest.(check string) "index schema" Capture.index_schema
        (Yojson.Safe.Util.(index_json |> member "schema" |> to_string)))
;;

(* Exercise both strict readers with a pre-change row, a queue reading,
   and a reading that also carries metered usage. The persisted block ids
   and both readers are identical to those on the previous server. *)
let test_queue_readings_in_mixed_history () =
  with_workspace (fun config ->
    let module Turns = Masc.Server_keeper_turn_records in
    let module Waiting = Masc.Keeper_waiting_operations in
    let original =
      In_channel.with_open_text "../dashboard/src/api/fixtures/turn-record-writer.jsonl"
        input_line
      |> Yojson.Safe.from_string
    in
    let old =
      match Turn_record.of_json original with
      | Ok row -> row
      | Error detail -> Alcotest.fail detail
    in
    let keeper = old.keeper and trace_id = old.trace_id in
    let store = Masc.Keeper_types_support.keeper_turn_record_store config keeper in
    Dated_jsonl.append store original;
    Capture.write ~ordinary_memory_ids:None ~config ~keeper ~trace_id
      ~absolute_turn:old.absolute_turn ~assembly:(extra [Block_id.Keeper_instructions, "prior"]);
    let next absolute_turn usage_line =
      let blocks =
        Masc.Keeper_run_tools_hooks.request_readings (Waiting.create_tracker ())
          ~checkpoint_owner:Runtime_execution.Masc_agent_core ~request_only_context:true
          ~post_tool_round:false ~arrived:(fun () -> Alcotest.fail "first round reread events")
          ~usage_line ~read:(fun () -> Ok (Waiting.Waiting { queued = 2 }))
          ~on_unavailable:(fun detail -> Alcotest.fail detail)
      in
      let assembled =
        match blocks with
        | [Block_id.Meter, text] -> Some text
        | _ -> Alcotest.fail "the readings must share one host block"
      in
      Capture.write ~ordinary_memory_ids:None ~config ~keeper ~trace_id
        ~absolute_turn ~assembly:(extra blocks);
      let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn in
      let blocks =
        List.map (fun (block, text) ->
          { Turn_record.block; bytes = String.length text; digest = Agent_core_sha256.hex text })
          blocks
      in
      Dated_jsonl.append store (Turn_record.to_json { old with absolute_turn; turn_ref; blocks });
      turn_ref, assembled
    in
    let count = next (old.absolute_turn + 1) None in
    let both = next (old.absolute_turn + 2) (Some "usage") in
    let expected = [both; count; old.turn_ref, Some "prior"] in
    let check_refs label actual =
      Alcotest.(check (list string)) label
        (List.map (fun (turn_ref, _) -> Ids.Turn_ref.to_string turn_ref) expected)
        (List.map Ids.Turn_ref.to_string actual)
    in
    (match Turns.read ~store ~limit:3 with
     | Ok (records, 0) ->
       check_refs "turn list (chronological)" (List.rev_map (fun row -> row.Turn_record.turn_ref) records)
     | Ok _ | Error _ -> Alcotest.fail "turn list dropped a row");
    (match Capture.list_recent ~config ~keeper ~limit:3 with
     | Ok page ->
       Alcotest.(check int) "no capture skipped" 0 page.ip_skipped_rows;
       check_refs "capture list" (List.map (fun entry ->
         Ids.Turn_ref.make ~trace_id ~absolute_turn:entry.Capture.ie_absolute_turn) page.ip_entries)
     | Error error -> Alcotest.fail (Capture.read_error_to_string error));
    List.iter (fun (turn_ref, assembled) ->
      (match Turns.read_exact ~store ~keeper ~turn_ref with
       | Ok (Some row, 0) ->
         Alcotest.(check bool) "direct turn" true (Ids.Turn_ref.equal row.turn_ref turn_ref)
       | Ok _ | Error _ -> Alcotest.fail "direct turn unavailable");
      match Capture.read_turn ~config ~keeper ~turn_ref with
      | Ok row -> Alcotest.(check (option string)) "direct capture" assembled row.assembled
      | Error error -> Alcotest.fail (Capture.read_error_to_string error)) expected)
;;

let preparation ?(capture_id = String.make 64 'a') turn_ref captured_at : Client_cache.preparation =
  { turn_ref; captured_at; capture_id }
;;

(* A skipped write can leave exactly one row in the file even though the
   runtime tried two preparations. A record of the first can never be a
   receipt for the second. *)
let test_capture_receipt_follows_the_final_attempt () =
  with_workspace (fun config ->
    let module Spend = Masc.Keeper_turn_spend in
    let trace_id = "trace-preparations" and absolute_turn = 14 in
    let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn in
    let store = Masc.Keeper_types_support.keeper_metrics_store config keeper in
    let append text =
      Capture.write_with_receipt ~config ~keeper ~trace_id ~absolute_turn ~ordinary_memory_ids:None
        ~assembly:(extra [ Block_id.Dynamic_context, text ])
    in
    let attempt n spend =
      Spend.start_attempt spend ~routing_run_id:"run" ~runtime_id:"client" ~lane_attempt_index:n
    in
    let record spend receipt = Spend.record_prompt_capture spend receipt |> Result.get_ok in
    let final spend = Spend.final_prompt_capture (Spend.attempts spend) in
    let first = append "first" in
    let initial = record (attempt 0 Spend.empty) first in
    let id = Agent_core_sha256.to_hex (Option.get (final initial)) in
    let from_store () =
      let selected = Result.get_ok (Capture.read_turn ~config ~keeper ~turn_ref) in
      let page = Result.get_ok (Capture.list_recent ~config ~keeper ~limit:1) in
      let entry = List.hd page.ip_entries in
      Alcotest.(check string) "detail and index name the same preparation"
        entry.ie_capture_id selected.capture_id;
      preparation ~capture_id:selected.capture_id turn_ref selected.captured_at
    in
    let first_row = from_store () in
    Alcotest.(check string) "the committed row is the receipt" id first_row.capture_id;
    let second = attempt 1 initial in
    Alcotest.(check bool) "the new attempt begins without a receipt" true
      (Option.is_none (final second));
    Dated_jsonl.set_append_guard (fun _ -> ());
    let skipped =
      Fun.protect ~finally:(fun () -> Dated_jsonl.set_append_guard (fun append -> append ()))
        (fun () -> append "lost")
    in
    Alcotest.(check bool) "the guard did not attest to a skipped row" true (Option.is_none skipped);
    Alcotest.(check bool) "a lost repeat preparation supersedes the first receipt" true
      (Option.is_none (final (record initial skipped)));
    let latest = from_store () in
    Alcotest.(check string) "the older capture remains on disk" id latest.capture_id;
    let module R = Masc.Keeper_usage_resolution in
    let usage : R.sample =
      { input_tokens = 200; output_tokens = 50; cache_read_input_tokens = Some 190
      ; cache_creation_input_tokens = None; cost_usd = None }
    in
    let resolution, _ = R.resolve ~cursor:None ~basis:R.Turn_total ~observation:(Some usage)
        ~observed_at:(Time_compat.now ()) in
    let publish fields =
      Dated_jsonl.append store
        (`Assoc (Masc.Keeper_metrics_record.fields Turn @ fields @
          [ "name", `String keeper; "trace_id", `String trace_id; "keeper_turn_id", `Int absolute_turn
          ; "ts_unix", `Float (Time_compat.now ()); "usage_trust", `String "trusted"
          ; "runtime", `Assoc [ "runtime_id", `String "client" ]
          ; "usage", Masc.Keeper_metric_usage.projection resolution
          ; "usage_resolution", R.to_json resolution ]))
    in
    let compare_readers selected =
      let page = Client_cache.read_page ~store ~keeper [selected] in
      let listed = Client_cache.find page turn_ref |> Client_cache.to_json in
      let detail = Client_cache.read ~store ~keeper selected |> Client_cache.to_json in
      Alcotest.(check bool) "same result in both readers" true (Yojson.Safe.equal listed detail);
      detail
    in
    let open Yojson.Safe.Util in
    let reject selected =
      let result = compare_readers selected in
      Alcotest.(check string) "unlinked" "capture_unmatched" (member "state" result |> to_string);
      Alcotest.(check bool) "no borrowed input" true (member "input_tokens" result = `Null)
    in
    let link receipt =
      "prompt_capture_id",
      (match receipt with None -> `Null | Some d -> `String (Agent_core_sha256.to_hex d))
    in
    publish [];
    Alcotest.(check string) "old settlements describe the turn only" "turn"
      (member "capture_link" (compare_readers latest) |> to_string);
    publish [link (final (record second skipped))];
    reject latest;
    publish [link first; link first];
    reject latest;
    let retried = record second (append "replacement") in
    let replacement = from_store () in
    publish [link (final retried)];
    reject latest;
    reject { latest with captured_at = replacement.captured_at };
    let result = compare_readers replacement in
    Alcotest.(check string) "exact receipt" "exact" (member "capture_link" result |> to_string);
    Alcotest.(check int) "reads from this preparation" 190
      (member "cache_read_input_tokens" result |> to_int);
    let ambiguous = Client_cache.read_page ~store ~keeper
        [replacement; { latest with captured_at = replacement.captured_at }] in
    Alcotest.(check string) "same turn and time but different captures" "unreadable"
      (Client_cache.find ambiguous turn_ref |> Client_cache.to_json |> member "state" |> to_string))
;;

let test_captured_client_cache () =
  with_workspace (fun config ->
    let module R = Masc.Keeper_usage_resolution in
    let module Metrics = Masc.Keeper_metrics_record in
    let store = Masc.Keeper_types_support.keeper_metrics_store config keeper in
    let trace_id = "trace-captured" and runtime_id = "client" and conversation_id = "session-a" in
    let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:7 in
    let captured_at = Time_compat.now () in
    let read ?(since = captured_at) () =
      Client_cache.read ~store ~keeper (preparation turn_ref since) |> Client_cache.to_json
    in
    let sample input_tokens cache_read_input_tokens : R.sample =
      { input_tokens; cache_read_input_tokens; output_tokens = 1
      ; cache_creation_input_tokens = None; cost_usd = None }
    in
    let append ?(at = captured_at) ?(name = keeper) ?(trace = trace_id) ?(turn = 7)
        ?(trust = "trusted") ?(runtime = runtime_id) ?extras ?cursor basis observation =
      let resolution, _ = R.resolve ~cursor ~basis ~observation:(Some observation) ~observed_at:1. in
      let extras = match extras with
        | Some fields -> fields
        | None -> [ "usage", Masc.Keeper_metric_usage.projection resolution ]
      in
      Dated_jsonl.append_at store ~ts:at
        (`Assoc (Metrics.fields Turn @ extras @
          [ "name", `String name; "trace_id", `String trace; "keeper_turn_id", `Int turn
          ; "ts_unix", `Float at
          ; "runtime", `Assoc [ "runtime_id", `String runtime ]
          ; "usage_trust", `String trust
          ; "usage_resolution", R.to_json resolution ]))
    in
    let basis = R.Conversation_counter { runtime_id; conversation_id; position = Resumed } in
    let cursor : R.cursor = { runtime_id; conversation_id; cumulative = sample 900 (Some 850) } in
    let total = sample 1000 (Some 925) in
    let open Yojson.Safe.Util in
    let previous_day = captured_at -. Masc_time_constants.day in
    append ~at:previous_day R.Turn_total (sample 50 (Some 40));
    let older_path = latest_store_file store in
    Alcotest.(check string) "a prior day cannot supply a new preparation's reading"
      "unreported" (read () |> member "state" |> to_string);
    let check_unresolved reason =
      let reading = read () in
      Alcotest.(check string) "why this counter cannot supply a denominator"
        reason (reading |> member "reason" |> to_string);
      Alcotest.(check bool) "no input count is inferred" true (member "input_tokens" reading = `Null)
    in
    append basis total;
    check_unresolved "baseline_missing";
    append ~cursor basis (sample 800 (Some 750));
    check_unresolved "counter_regressed";
    append R.Turn_total (sample (-1) None);
    check_unresolved "invalid_observation";
    append R.Unavailable total;
    check_unresolved "scope_unavailable";
    append ~cursor basis total;
    append ~trace:"other-trace" R.Turn_total (sample 123 (Some 5));
    append ~name:"other-keeper" R.Turn_total (sample 124 (Some 6));
    append ~turn:8 R.Turn_total (sample 125 (Some 7));
    (* The lower turn is appended later, so both the one-turn lookup
       and the reverse page walk encounter it first. *)
    append ~turn:6 R.Turn_total (sample 42 (Some 4));
    let ref_for absolute_turn = Ids.Turn_ref.make ~trace_id ~absolute_turn in
    let page_for turns =
      Client_cache.read_page ~store ~keeper (List.map (fun n -> preparation (ref_for n) captured_at) turns)
    in
    let result_for page n =
      Client_cache.find page (ref_for n) |> Client_cache.to_json
    in
    let page = page_for [9;8;7;6] in
    List.iter (fun (n, expected) ->
      Alcotest.(check int) "a late lower turn does not hide a different settlement"
        expected (result_for page n |> member "cache_read_input_tokens" |> to_int))
      [6,4;7,75;8,7];
    Alcotest.(check string) "a genuinely missing turn has no reading"
      "unreported" (result_for page 9 |> member "state" |> to_string);
    let different_times = [preparation turn_ref captured_at; preparation turn_ref (captured_at -. 1.)] in
    List.iter (fun lookups ->
      let conflicting = Client_cache.read_page ~store ~keeper lookups in
      Alcotest.(check string) "one turn reference cannot identify two preparations"
        "unreadable" (result_for conflicting 7 |> member "state" |> to_string))
      [different_times; List.rev different_times];
    Dated_jsonl.append_at store ~ts:captured_at (`Assoc (Metrics.fields Heartbeat));
    let reading = read () in
    Alcotest.(check string) "the reading names its scope"
      "conversation_delta" (reading |> member "scope" |> to_string);
    Alcotest.(check string) "a historical delta alone cannot identify a turn"
      "unverified" (reading |> member "turn_boundary" |> to_string);
    Alcotest.(check int) "only this conversation's incremental input"
      100 (reading |> member "input_tokens" |> to_int);
    Alcotest.(check int) "paired reads from the same increment"
      75 (reading |> member "cache_read_input_tokens" |> to_int);
    Alcotest.(check int) "settlement after the capture day wins across midnight"
      75 (read ~since:previous_day () |> member "cache_read_input_tokens" |> to_int);
    append ~cursor ~runtime:"other-client" basis total;
    Alcotest.(check string) "a cursor from another client cannot supply this reading"
      "unreadable" (read () |> member "state" |> to_string);
    append ~cursor ~extras:[] basis total;
    Alcotest.(check string) "a missing projection does not expose an earlier trusted sample"
      "unreadable" (read () |> member "state" |> to_string);
    let projection ?(extra = []) ?(output = 1) ?(total = 51) trust reads =
      "usage", `Assoc ([
        "input_tokens", `Int 50; "output_tokens", `Int output; "total_tokens", `Int total;
        "cache_read_tokens", `Int reads; "cache_creation_tokens", `Null;
        "usage_scope", `String "turn_total"; "resolution_status", `String "exact_cost_unavailable";
        "usage_trust", `String trust
      ] @ extra)
    in
    let settled = sample 50 (Some 30) in
    let projected = projection "trusted" 30 in
    List.iter (fun trust ->
      append ~trust ~extras:[projected] R.Turn_total settled;
      Alcotest.(check int) "independently settled reads survive a missing terminal report"
        30 (read () |> member "cache_read_input_tokens" |> to_int))
      ["missing"; "untrusted"];
    List.iter (fun extras ->
      append ~extras R.Turn_total settled;
      Alcotest.(check string) "terminal trust cannot certify damaged or denied usage"
        "unreadable" (read () |> member "state" |> to_string))
      [ ["cache_window", `Null]; [projection "untrusted" 30]; [projection "trusted" 31]
      ; [projection ~output:2 ~total:52 "trusted" 30]; [projection ~total:52 "trusted" 30]
      ; [projection ~extra:["usage_anomaly", `Bool true] "trusted" 30]
      ; [projection ~extra:["cache_read_tokens", `Int 30] "trusted" 30]
      ; [projected; projected]; [projected; "usage_resolution", `Null]
      ; [projected; "cache_window", `Null; "cache_window", `Null] ];
    List.iter (fun field ->
      append ~extras:[projected] R.Turn_total settled;
      append ~extras:[projected; field] R.Turn_total settled;
      Alcotest.(check string) "ambiguous identity cannot expose either a new or older reading"
        "unreadable" (read () |> member "state" |> to_string))
      [ "schema", `String "other"; "record_kind", `String "heartbeat";
        "name", `String "other-keeper"; "trace_id", `String "other-trace";
        "keeper_turn_id", `Int 8; "ts_unix", `Float captured_at ];
    append ~extras:[projected; "keeper_turn_id", `Int 8] R.Turn_total settled;
    let page = page_for [6;7;8] in
    List.iter (fun n ->
      Alcotest.(check string) "a contradictory key cannot identify either turn" "unreadable"
        (result_for page n |> member "state" |> to_string)) [7;8];
    Alcotest.(check int) "no other turn is affected by those keys" 4
      (result_for page 6 |> member "cache_read_input_tokens" |> to_int);
    append R.Per_request (sample 50 (Some 48));
    Alcotest.(check string) "a request cannot stand in for the client total"
      "unreported" (read () |> member "state" |> to_string);
    append R.Turn_total (sample 50 (Some 0));
    Alcotest.(check int) "explicit zero reads survive"
      0 (read () |> member "cache_read_input_tokens" |> to_int);
    append R.Turn_total (sample 50 None);
    Alcotest.(check string) "absent reads do not borrow a prior result"
      "unreported" (read () |> member "state" |> to_string);
    append R.Turn_total (sample 50 (Some 51));
    Alcotest.(check string) "impossible readings cannot become full hits"
      "unreadable" (read () |> member "state" |> to_string);
    append ~at:(captured_at -. 1.) R.Turn_total (sample 51 (Some 2));
    Alcotest.(check string) "earlier settlement of the same turn cannot explain a retry"
      "unreported" (read () |> member "state" |> to_string);
    (match Fs_compat.save_file_atomic (latest_store_file store) "{broken\n" with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let damaged = Client_cache.read ~store ~keeper (preparation turn_ref captured_at) in
    Alcotest.(check string) "an invalid row remains visible as damaged"
      "unreadable" (Client_cache.to_json damaged |> member "state" |> to_string);
    Alcotest.(check bool) "unchanged damage can be kept until the file changes"
      true (Client_cache.cacheable damaged);
    append ~cursor basis total;
    Alcotest.(check int) "a later valid row restores the same turn's measurement"
      75 (read () |> member "cache_read_input_tokens" |> to_int);
    let path = latest_store_file store in
    let replace text =
      match Fs_compat.save_file_atomic path text with
      | Ok () -> ()
      | Error detail -> Alcotest.fail detail
    in
    let refresh = Client_cache.prepare_page ~store ~keeper
        [preparation turn_ref captured_at; preparation (ref_for 6) captured_at] in
    let current n = result_for (refresh ()) n in
    let count n = current n |> member "cache_read_input_tokens" |> to_int in
    replace "";
    append R.Turn_total (sample 32 (Some 17));
    Alcotest.(check int) "cold page reads a settlement" 17 (count 7);
    let opened = ref false in
    let repeated = Dated_jsonl.For_testing.with_before_file_open ~path
        ~before_open:(fun () -> opened := true) (fun () -> count 7) in
    Alcotest.(check int) "the same selection still has the settlement" 17 repeated;
    Alcotest.(check bool) "an unchanged metrics file was not reopened" false !opened;
    append ~turn:6 R.Turn_total (sample 22 (Some 8));
    Alcotest.(check int) "a late append fills the missing turn" 8 (count 6);
    Alcotest.(check int) "other settled rows survive the append" 17 (count 7);
    append R.Turn_total (sample 32 (Some 12));
    Alcotest.(check int) "newest occurrence of the same key" 12 (count 7);
    replace "";
    append ~turn:6 R.Turn_total (sample 25 (Some 0));
    Alcotest.(check int) "replacement resets the old file and preserves zero" 0 (count 6);
    Alcotest.(check string) "a removed row is no longer reported" "unreported"
      (current 7 |> member "state" |> to_string);
    replace "{pending";
    Alcotest.(check bool) "a partial write must not publish a new cursor" false
      (Client_cache.page_cacheable (refresh ()));
    replace "";
    append R.Turn_total (sample 19 (Some 7));
    Alcotest.(check int) "recovery after a failed refresh" 7 (count 7);
    Fs_compat.save_file_atomic older_path "{pending" |> Result.get_ok;
    let refresh_with_older = Client_cache.prepare_page ~store ~keeper
        [preparation turn_ref captured_at; preparation (ref_for 6) previous_day] in
    let check_refresh () =
      let page = refresh_with_older () in
      Alcotest.(check int) "latest file still answers the settled turn" 7
        (result_for page 7 |> member "cache_read_input_tokens" |> to_int);
      Alcotest.(check string) "the missing turn has no measurement" "unreadable"
        (result_for page 6 |> member "state" |> to_string);
      Alcotest.(check bool) "the page with the missing turn remains retryable" false
        (Client_cache.page_cacheable page)
    in
    check_refresh ();
    opened := false;
    Dated_jsonl.For_testing.with_before_file_open ~path
      ~before_open:(fun () -> opened := true) check_refresh;
    Alcotest.(check bool) "older read failure does not reopen the latest file"
      false !opened)
;;

let test_timeline_cache_windows () =
  with_workspace (fun config ->
    let open Masc in
    let module S = Keeper_turn_spend in
    let module R = Keeper_usage_resolution in
    let module Window = Keeper_prompt_cache_window in
    let module O = Runtime_observation in
    let store = Keeper_types_support.keeper_metrics_store config keeper in
    let now = Time_compat.now () in
    let trace_id = "cache-turns" and runtime_id = "runtime-a" in
    let ref_of n = Ids.Turn_ref.make ~trace_id ~absolute_turn:n in
    let sample ?(output = 2) ?write input read : R.sample =
      { input_tokens = input; output_tokens = output; cache_creation_input_tokens = write
      ; cache_read_input_tokens = read; cost_usd = None }
    in
    let start run t =
      S.start_attempt t ~routing_run_id:run ~lane_attempt_index:0 ~runtime_id
    in
    let response t ordinal value =
      S.observe_agent_core_response t ~response_id:(Int.to_string ordinal)
        ~ordinal ~model:"probe" value |> Result.get_ok
    in
    let save ?opening_request ?client_session ?(source = "fixture") ?(extra_runtime = [])
        ?(encode_window = Window.to_json) ?(cursor = R.empty_cursors) n observations =
      let attempts = S.attempts observations in
      let resolved = S.resolve_turn ~cursor ~observed_at:now attempts in
      let winner = Option.get resolved.turn_reading in
      let runtime = O.runtime_observation_of_capture
          ~selected_model:(Some "probe") ~capture:(O.create_attempt_capture ~runtime_id ())
          ~attempt_details_source:source ?opening_request ?client_session () in
      let window = Window.capture ~starting_cursor:cursor ~attempt_count:(List.length attempts) ~resolved
          ~runtime:(Some runtime) |> Option.get in
      let runtime =
        Keeper_unified_metrics_json_support.redacted_runtime_observation_to_json runtime
        |> Yojson.Safe.Util.to_assoc
      in
      Dated_jsonl.append_at store ~ts:now
        (`Assoc (Keeper_metrics_record.fields Turn @
          [ "name", `String keeper; "trace_id", `String trace_id; "keeper_turn_id", `Int n
          ; "ts_unix", `Float now
          ; "runtime", `Assoc (extra_runtime @ runtime)
          ; "usage_trust", `String "trusted"; "usage_resolution", R.to_json winner.resolution
          ; "usage", Keeper_metric_usage.projection winner.resolution
          ; "cache_window", encode_window window ]))
    in
    (* Same runtime and lane index, different routing run. No losing usage
       enters the three-request window. One unknown write stays unknown. *)
    let lost = response (start "previous" S.empty) 1 (Some (sample 5000 (Some 4900))) in
    let initial = response (start "winner" lost) 1 (Some (sample ~write:85 100 (Some 0))) in
    let finish value =
      let next = response initial 2 value in
      response next 3 (Some (sample ~write:0 400 (Some 398)))
    in
    save 1 (finish (Some (sample 200 (Some 180))));
    save 2 (finish (Some (sample 200 None)));
    save 3 (finish (Some (sample ~write:9 200 (Some 195))));
    let module Session = Keeper_official_client_session_store in
    let settlement turn_id : Session.t =
      { client_kind = Codex; runtime_id; phase = Settled { session_id = "session"; turn_id }
      ; turn_count = 1; tool_surface_sha256 = Agent_core_sha256.digest_string "tools"
      ; context_frontier = None; last_recovery_resolution = None; last_transient_release = None
      ; updated_at = now }
    in
    let previous = settlement "previous" in
    let previous_checkpoint = Session.counter_checkpoint previous in
    let client ?(position = R.Resumed) ?(response_id = "response") observation t =
      S.observe_client_report t
        { Keeper_client_usage_report.official_turn = 1; response_id
        ; model = "probe"; conversation_id = "session"; position
        ; usage_scope = Runtime_usage_scope.Conversation_cumulative
        ; count = Running_count observation; vendor_total_tokens = None }
      |> Result.get_ok
    in
    let settled ?(binding = previous) observed terminal_usage =
      let spend = start "old" S.empty |> client ~position:Fresh ~response_id:"previous" observed in
      let turn = S.resolve_turn ~observed_at:now ~cursor:R.empty_cursors (S.attempts spend) in
      S.confirm_counter turn ~settlement:(Some binding) ~terminal_usage
      |> R.cursors_to_json |> R.cursors_of_json |> Result.get_ok
    in
    let verified observed = settled observed (Some (R.spend_usage observed)) in
    let prior = sample 1000 (Some 600) in
    let cursor = verified prior in
    let conversation =
      start "client" S.empty
      |> client (sample ~output:3 1120 (Some 600)) |> client (sample ~output:3 1120 (Some 600))
      |> client (sample ~output:4 1620 (Some 1100))
    in
    let opening ?(conversation_id = "session") ?(response_id = "response")
        ?(at_output = 3) ?at_write ?write ?(at_read = 600) ?(previous_input = 120) ?next at_input =
      let request : O.request_context =
        { input_tokens = 120; output_tokens = Some 1; provenance = Measured_request
        ; cache = Some { cache_read_input_tokens = Some 0; cache_creation_input_tokens = write } }
      in
      O.Counter_request
        { conversation_id; response_id; previous_checkpoint
        ; first = { request = { request with input_tokens = previous_input }
                  ; at_input; at_read; at_write; at_output }
        ; next_distinct = Option.map (fun at_input ->
            { O.request; at_input; at_read = 600; at_write; at_output = 3 }) next }
    in
    save ~source:"codex_app_server" ~cursor ~client_session:(O.Codex_start Binding_changed) ~opening_request:(opening 1120) 4 conversation;
    save ~cursor ~opening_request:(opening ~at_output:2 1000) 5 conversation;
    save ~cursor ~opening_request:(opening 1320) 6 conversation;
    let fresh = start "new" S.empty |> client ~position:Fresh (sample 900 (Some 800)) in
    save ~source:"codex_app_server" ~client_session:(O.Codex_start Binding_changed) 8 fresh;
    save 9 fresh;
    let delivery : Runtime_prompt_delivery.t =
      { system_refresh = Observations_only
      ; blocks = [ Memory_os_recall, Held; Dynamic_context, Partial; Temporal_summary, Whole ] }
    in
    let resumed = O.Codex_resume delivery in
    save ~source:"codex_app_server" ~cursor ~client_session:resumed ~opening_request:(opening ~at_output:2 ~next:1120 1000) 10 conversation;
    save ~source:"codex_app_server" ~client_session:resumed 11 fresh;
    let duplicate = { delivery with blocks = delivery.blocks @ delivery.blocks } in
    save ~source:"codex_app_server" ~cursor ~client_session:(O.Codex_resume duplicate) 12 conversation;
    save ~cursor ~opening_request:(opening ~at_output:2 ~next:1120 ~at_read:599 1000) 13 conversation;
    save ~cursor ~opening_request:(opening ~at_output:2 ~next:1320 1000) 14 conversation;
    save ~cursor ~opening_request:(opening ~at_output:2 ~next:1120 1020) 15 conversation;
    save ~cursor ~opening_request:(opening ~at_output:2 ~next:1120 ~previous_input:1200 1000) 16 conversation;
    let claude blocks : Runtime_prompt_delivery.claude =
      { mode = Resume blocks; compacted = true }
    in
    let client_session = O.Claude_code_session (claude delivery.blocks) in
    let turn =
      S.observe_client_report (start "claude" S.empty)
        { Keeper_client_usage_report.official_turn = 2; response_id = "answer"
        ; model = "probe"; conversation_id = "session"; position = Resumed
        ; usage_scope = Runtime_usage_scope.Turn_total
        ; count = Running_count (sample 120 (Some 64)); vendor_total_tokens = None }
      |> Result.get_ok
    in
    save ~source:"claude_code" ~client_session 17 turn;
    save ~source:"claude_code" ~client_session:(O.Claude_code_session (claude duplicate.blocks)) 18 turn;
    save ~source:"claude_code" ~client_session ~cursor 19 conversation;
    save ~source:"other_client" ~client_session 20 turn;
    save ~source:"claude_code" ~client_session:resumed 21 turn;
    save ~cursor ~opening_request:(opening ~conversation_id:"other" 1120) 22 conversation;
    save ~cursor ~opening_request:(opening ~response_id:"earlier" 1120) 23 conversation;
    save ~cursor ~opening_request:(opening ~at_output:4 1120) 24 conversation;
    let with_writes = start "client" S.empty |> client (sample ~write:16 ~output:4 1620 (Some 1100)) in
    let writing_cursor = verified (sample ~write:10 1000 (Some 600)) in
    save ~cursor:writing_cursor ~opening_request:(opening ~write:6 ~at_write:16 1120) 25 with_writes;
    save ~cursor:writing_cursor ~opening_request:(opening ~write:6 ~at_write:15 1120) 26 with_writes;
    (* The prior counter, opening request and simultaneous reading all
       report writes, or none of them do. A missing write is not zero. *)
    let unverified (window : Window.t) =
      (match window.source with
       | Counter Unverified -> ()
       | _ -> Alcotest.fail "incomplete writes attributed a first request at capture");
      Window.to_json window
    in
    let partial ~cursor request n usage =
      save ~cursor ~opening_request:request ~encode_window:unverified n usage
    in
    partial ~cursor:writing_cursor (opening ~at_write:16 1120) 52 with_writes;
    partial ~cursor:writing_cursor (opening ~write:6 1120) 53 with_writes;
    partial ~cursor:writing_cursor (opening 1120) 54 with_writes;
    partial ~cursor (opening 1120) 55 with_writes;
    partial ~cursor:writing_cursor (opening 1120) 56 conversation;
    partial ~cursor (opening ~write:0 ~at_write:0 1120) 57 conversation;
    (* Even if the next frame fits, a missing write on the echoed cursor
       leaves the opening unverified. *)
    let echo ?write ?at_write () =
      match opening ?write ?at_write ~at_output:2 1000, opening ~write:6 ~at_write:16 1120 with
      | O.Counter_request before, O.Counter_request next ->
        O.Counter_request { before with next_distinct = Some next.first }
      | Client_request _, _ | Counter_request _, Client_request _ ->
        Alcotest.fail "expected an opening counter"
    in
    partial ~cursor:writing_cursor (echo ~write:6 ()) 58 with_writes;
    partial ~cursor:writing_cursor (echo ~at_write:10 ()) 62 with_writes;
    save ~cursor:writing_cursor ~opening_request:(echo ~write:6 ~at_write:10 ()) 63 with_writes;
    save ~cursor:writing_cursor ~opening_request:(echo ~write:6 ~at_write:9 ()) 64 with_writes;
    let writing_zero = start "client" S.empty |> client (sample ~write:10 ~output:4 1620 (Some 1100)) in
    save ~cursor:writing_cursor ~opening_request:(opening ~write:0 ~at_write:10 1120) 59 writing_zero;
    (* A previous host stop left a cursor short of the session counter.
       Nothing here establishes how many requests belonged to that stop. *)
    let lower = sample ~output:7524 5_474_494 (Some 5_274_776) in
    let short = settled lower None in
    let interrupted = start "resume" S.empty
        |> client (sample ~output:7957 5_944_408 (Some 5_710_705)) in
    let frame : O.counter_request =
      { request = { input_tokens = 251_771; output_tokens = Some 119; provenance = Measured_request
                  ; cache = Some { cache_read_input_tokens = Some 218_140
                                 ; cache_creation_input_tokens = None } }
      ; at_input = 5_944_408; at_read = 5_710_705; at_write = None; at_output = 7957 }
    in
    save ~source:"codex_app_server" ~cursor:short ~client_session:resumed
      ~opening_request:(O.Counter_request { conversation_id = "session"; response_id = "response"
                                         ; previous_checkpoint; first = frame; next_distinct = None })
      27 interrupted;
    (* Exactly one outstanding request reappears as the first frame of
       this turn. Its arithmetic alone reconciles perfectly. *)
    let replay : O.counter_request =
      { request = { input_tokens = 218_143; output_tokens = Some 314; provenance = Measured_request
                  ; cache = Some { cache_read_input_tokens = Some 217_789
                                 ; cache_creation_input_tokens = None } }
      ; at_input = 5_692_637; at_read = 5_492_565; at_write = None; at_output = 7838 }
    in
    let resumed_after prior = O.Counter_request
        { conversation_id = "session"; response_id = "response"
        ; previous_checkpoint = Session.counter_checkpoint prior
        ; first = replay; next_distinct = Some frame } in
    save ~cursor:short ~opening_request:(resumed_after previous) 28 interrupted;
    save ~cursor:(verified lower) ~opening_request:(resumed_after (settlement "interrupted")) 29 interrupted;
    let restored = { previous with last_transient_release =
        Some { failure = Owner_stopped_turn; owner_epoch = "process"; released_at = now } } in
    save ~cursor:(verified lower) ~opening_request:(resumed_after restored) 30 interrupted;
    let older = R.set_cursor R.empty_cursors
        { runtime_id; conversation_id = "session"; cumulative = prior } in
    save ~cursor:older ~opening_request:(opening 1120) 31 conversation;
    save ~cursor:(settled prior (Some (R.spend_usage lower))) ~opening_request:(opening 1120) 32 conversation;
    save ~cursor:(settled ~binding:(settlement "other") prior (Some (R.spend_usage prior)))
      ~opening_request:(opening 1120) 33 conversation;
    save ~opening_request:(opening ~at_read:0 ~at_output:1 120) 34
      (start "fresh" S.empty |> client ~position:Fresh (sample ~output:1 120 (Some 0)));
    let acp = O.Acp_session (Acp_resume delivery.blocks) in
    let opening = O.Acp_session Acp_start in
    let save_acp = save ~source:"acp_antigravity" in
    save_acp ~client_session:acp 35 turn;
    save_acp ~client_session:opening 36 turn;
    save ~source:"acp_mistral_vibe" ~client_session:acp ~cursor 37 conversation;
    save ~source:"acp_mistral_vibe" ~client_session:opening 38 fresh;
    save_acp ~client_session:acp ~cursor 39 conversation;
    save ~source:"acp_mistral_vibe" ~client_session:acp 40 fresh;
    save ~source:"acp_mistral_vibe" ~client_session:opening ~cursor 41 conversation;
    save ~source:"acp_unknown" ~client_session:acp 42 turn;
    save_acp ~client_session:(O.Acp_session (Acp_resume duplicate.blocks)) 43 turn;
    save_acp ~client_session:acp ~extra_runtime:[O.client_session_field client_session] 44 turn;
    save_acp ~client_session:acp ~extra_runtime:[O.client_session_field acp] 45 turn;
    save_acp ~client_session:acp ~extra_runtime:["attempt_details_source", `String "acp_antigravity"] 46 turn;
    save_acp ~client_session:resumed ~cursor 47 conversation;
    save ~source:"acp_mistral_vibe" ~client_session:acp 48 turn;
    (* A legacy receipt gives a candidate without an opening counter. Even
       an exact fit is insufficient for a session. A directly reported
       client turn still has its own first root reading. *)
    let legacy candidate _window =
      `Assoc [ "kind", `String "client"; "excluded_attempts", `Int 1
             ; "excluded_readings", `Int 2
             ; "first", `Assoc [ "input_tokens", `Int candidate
                               ; "cache_read_input_tokens", `Int 0
                               ; "cache_creation_input_tokens", `Null ] ]
    in
    save ~cursor ~encode_window:(legacy 120) ~source:"codex_app_server" ~client_session:resumed
      49 conversation;
    save ~cursor ~encode_window:(legacy 800) 50 conversation;
    let root =
      O.Client_request { input_tokens = 24; output_tokens = None; provenance = Measured_request
                       ; cache = Some { cache_read_input_tokens = Some 12
                                      ; cache_creation_input_tokens = None } }
    in
    save ~source:"claude_code" ~client_session ~opening_request:root 51 turn;
    (* Older writers could declare an aligned opening whose write count
       was absent on just one side of the stored receipt. *)
    let older_counter write _window =
      `Assoc [ "kind", `String "counter"; "turn_boundary", `String "aligned"
             ; "excluded_attempts", `Int 0; "excluded_readings", `Int 0
             ; "first", `Assoc [ "input_tokens", `Int 120; "cache_read_input_tokens", `Int 0
                               ; "cache_creation_input_tokens", write ] ]
    in
    save ~cursor:writing_cursor ~encode_window:(older_counter `Null) 60 with_writes;
    save ~cursor ~encode_window:(older_counter (`Int 0)) 61 conversation;
    let page = Client_cache.read_page ~store ~keeper
        (List.init 64 (fun i -> preparation (ref_of (i + 1)) (now -. 1.))) in
    let read n = Client_cache.find page (ref_of n) |> Client_cache.to_json in
    let field n = Client_cache.find page (ref_of n) |> Client_cache.response_field |> fst in
    Alcotest.(check string) "response sums do not change client usage decoding" "request_cache" (field 1);
    Alcotest.(check string) "incomplete series use the same separate field" "request_cache" (field 2);
    Alcotest.(check string) "session increases belong to the client" "client_cache" (field 4);
    let open Yojson.Safe.Util in
    let check label expected row field =
      Alcotest.(check int) label expected (row |> member field |> to_int)
    in
    check "responses in this attempt" 3 (read 1) "request_count";
    check "other run excluded" 1 (read 1) "excluded_attempts";
    check "inclusive inputs summed once" 700 (read 1) "input_tokens";
    check "read tokens summed once" 578 (read 1) "cache_read_input_tokens";
    check "a real cold opening" 0 (read 1 |> member "first_request") "cache_read_input_tokens";
    Alcotest.(check bool) "unknown write leaves the total write unknown" true
      (read 1 |> member "cache_creation_input_tokens" = `Null);
    List.iter (fun n ->
      Alcotest.(check string) "a gap or impossible partition invalidates the sum"
        "incomplete_requests" (read n |> member "reason" |> to_string)) [ 2; 3 ];
    check "first measured request survives repeated reports" 120
      (read 4 |> member "first_request") "input_tokens";
    Alcotest.(check string) "a fresh session reports the host's reason without inferring a miss"
      "binding_changed" (read 8 |> member "codex_start" |> to_string);
    List.iter (fun n -> check "the start decision leaves counts intact" 800 (read n)
        "cache_read_input_tokens") [8; 9];
    List.iter (fun n ->
      Alcotest.(check bool) "a resumed, direct or older turn cannot acquire a start reason"
        true (read n |> member "codex_start" = `Null)) [1; 4; 9];
    check "after an exact echo the first measured increase is retained" 120
      (read 10 |> member "first_request") "input_tokens";
    check "zero cached input on that first request is measured" 0
      (read 10 |> member "first_request") "cache_read_input_tokens";
    let receipt = read 10 |> member "codex_resume" in
    Alcotest.(check bool) "a resume keeps its actual refresh and three different block actions"
      true (Runtime_prompt_delivery.of_json receipt = Ok delivery);
    List.iter (fun n ->
      Alcotest.(check bool) "no invented, mismatched or ambiguous resume decisions"
        true (read n |> member "codex_resume" = `Null)) [1; 4; 8; 9; 11; 12];
    check "a bad receipt cannot erase the verified delta" 620 (read 12) "input_tokens";
    let boundaries state rows =
      List.iter (fun n ->
        Alcotest.(check string) ("counter start at " ^ string_of_int n) state
          (read n |> member "turn_boundary" |> to_string)) rows
    in
    boundaries "aligned" [ 4; 10; 25; 34; 59; 63 ];
    check "the measured request follows a complete echo" 6
      (read 63 |> member "first_request") "cache_creation_input_tokens";
    check "measured zero writes" 0 (read 59 |> member "first_request") "cache_creation_input_tokens";
    check "measured writes" 6 (read 25 |> member "first_request") "cache_creation_input_tokens";
    let partial = [ 52; 53; 54; 55; 56; 57; 58; 60; 61; 62 ] in
    boundaries "unverified" partial;
    List.iter (fun n ->
        let row = read n in
        check "session input survives" 620 row "input_tokens";
        check "session reads survive" 500 row "cache_read_input_tokens";
        let write = if List.mem n [ 52; 53; 54; 58; 60; 62 ] then `Int 6 else `Null in
        let single =
          Client_cache.read ~store ~keeper (preparation (ref_of n) (now -. 1.))
          |> Client_cache.to_json
        in
        List.iter (fun view ->
            Alcotest.(check bool) "preserve the available delta without a first request" true
              (member "cache_creation_input_tokens" view = write
               && member "first_request" view = `Null
               && member "turn_boundary" view = `String "unverified"))
          [ row; single ])
      partial;
    boundaries "discontinuous" [ 6; 13; 14; 15; 16; 24; 26; 27; 64 ];
    boundaries "unverified" [ 5; 8; 9; 11; 12; 22; 23; 28; 29; 30; 31; 32; 33 ];
    boundaries "unverified" [49; 50];
    List.iter (fun n ->
      let row = read n in
      check "the session increase survives an unbound candidate" 620 row "input_tokens";
      check "the session read survives an unbound candidate" 500 row "cache_read_input_tokens";
      check "an excluded attempt remains visible" 1 row "excluded_attempts";
      check "excluded readings remain visible" 2 row "excluded_readings";
      Alcotest.(check bool) "an unverified session cannot assert a first request" true
        (member "first_request" row = `Null);
      let single =
        Client_cache.read ~store ~keeper (preparation (ref_of n) (now -. 1.))
        |> Client_cache.to_json
      in
      Alcotest.(check bool) "timeline and detail agree on ownership" true
        (member "first_request" single = `Null && member "turn_boundary" single = `String "unverified"))
      [49; 50];
    check "client turn opening is independent of session boundaries" 12
      (read 51 |> member "first_request") "cache_read_input_tokens";
    check "a replay does not remove the session increase" 469_914 (read 28) "input_tokens";
    check "unattributed input is retained as session spend" 469_914 (read 27) "input_tokens";
    check "unattributed reads are retained once" 435_929 (read 27) "cache_read_input_tokens";
    Alcotest.(check bool) "delivery survives a counter gap" true
      (Runtime_prompt_delivery.of_json (member "codex_resume" (read 27)) = Ok delivery);
    Alcotest.(check bool) "a turn total cannot acquire a session boundary" true
      (member "turn_boundary" (read 17) = `Null);
    let decode_boundary state first =
      Window.of_json (`Assoc [ "kind", `String "counter"; "excluded_readings", `Int 0
        ; "excluded_attempts", `Int 0; "turn_boundary", `String state; "first", first ])
    in
    List.iter (fun result ->
      Alcotest.(check bool) "an inconsistent counter receipt is rejected" true (Result.is_error result))
      [ decode_boundary "aligned" `Null; decode_boundary "other" `Null
      ; decode_boundary "discontinuous" (member "first_request" (read 4)) ];
    let claude_row = read 17 in
    Alcotest.(check bool) "Claude User decisions and the later compaction survive settlement" true
      (Runtime_prompt_delivery.claude_of_json (member "claude_code_delivery" claude_row)
       = Ok (claude delivery.blocks));
    List.iter (fun n ->
      Alcotest.(check bool) "no receipt leaks into another client or an ambiguous measurement" true
        (member "claude_code_delivery" (read n) = `Null && member "codex_resume" (read n) = `Null))
      [ 18; 19; 20; 21 ];
    List.iter (fun n ->
      check "a separate client total remains readable" 64 (read n) "cache_read_input_tokens")
      [ 17; 18; 20; 21 ];
    List.iter (fun n ->
      Alcotest.(check bool) "ACP decisions survive both supported usage scopes" true
        (Runtime_prompt_delivery.acp_of_json (member "acp_delivery" (read n))
         = Ok (if n = 35 || n = 37 then Acp_resume delivery.blocks else Acp_start)))
      [35; 36; 37; 38];
    List.iter (fun n ->
      let row = read n in
      Alcotest.(check bool) "conflicting source, scope, position or decisions keep counts only" true
        (member "acp_delivery" row = `Null && member "codex_resume" row = `Null
         && member "claude_code_delivery" row = `Null && member "state" row = `String "measured"))
      [39; 40; 41; 42; 43; 44; 45; 46; 47; 48];
    List.iter (fun n ->
      check "only the final counter minus the baseline" 620 (read n) "input_tokens";
      check "paired reads" 500 (read n) "cache_read_input_tokens") [ 4; 5; 6 ];
    List.iter (fun n ->
      Alcotest.(check bool) "a lone echo, mismatched cursor or skipped update leaves no opening" true
        (read n |> member "first_request" = `Null)) [ 5; 6; 13; 14; 15; 16; 22; 23; 24; 26; 27; 28; 29; 30; 31; 32; 33 ];
    Alcotest.(check string) "a missing turn stays unknown" "unreported"
      (read 7 |> member "state" |> to_string);
    let path = latest_store_file store in
    let saved = path ^ ".kept" in
    let fetch () = Client_cache.read_page ~store ~keeper [ preparation (ref_of 1) (now -. 1.) ] in
    Unix.rename path saved;
    Unix.mkdir path 0o700;
    let failed = Fun.protect ~finally:(fun () -> Unix.rmdir path; Unix.rename saved path) fetch in
    Alcotest.(check bool) "failed store access must be retried on the next read"
      false (Client_cache.page_cacheable failed);
    let restored = Client_cache.find (fetch ()) (ref_of 1) |> Client_cache.to_json in
    check "restored access to the same measurements" 578 restored "cache_read_input_tokens")
;;

(* [None] is a turn that assembled no blocks. An empty string would be a block
   that rendered to nothing — a different observation. *)
let test_no_blocks_is_none_not_empty_string () =
  with_workspace (fun config ->
    Capture.write ~ordinary_memory_ids:None ~config ~keeper ~trace_id:"trace-a" ~absolute_turn:1 ~assembly:(extra []);
    Capture.write ~ordinary_memory_ids:None ~config ~keeper ~trace_id:"trace-a" ~absolute_turn:2
      ~assembly:(extra [ Block_id.Dynamic_context, "" ]);
    let ref_1 = Ids.Turn_ref.make ~trace_id:"trace-a" ~absolute_turn:1 in
    let ref_2 = Ids.Turn_ref.make ~trace_id:"trace-a" ~absolute_turn:2 in
    (match Capture.read_turn ~config ~keeper ~turn_ref:ref_1 with
     | Error error -> Alcotest.failf "read 1 failed: %s" (Capture.read_error_to_string error)
     | Ok capture ->
       Alcotest.(check (option string)) "assembled is absent" None capture.assembled;
       Alcotest.(check int) "no blocks" 0 (List.length capture.blocks));
    match Capture.read_turn ~config ~keeper ~turn_ref:ref_2 with
    | Error error -> Alcotest.failf "read 2 failed: %s" (Capture.read_error_to_string error)
    | Ok capture ->
      Alcotest.(check (option string)) "empty string distinct from None" (Some "") capture.assembled;
      Alcotest.(check int) "one empty block" 1 (List.length capture.blocks))
;;

let test_never_captured_is_its_own_error () =
  with_workspace (fun config ->
    match Capture.read ~config ~keeper:"never-ran" with
    | Ok _ -> Alcotest.fail "a keeper that never assembled must not read as captured"
    | Error Capture.Not_captured -> ()
    | Error error ->
      Alcotest.failf "expected Not_captured, got %s" (Capture.read_error_to_string error))
;;

let test_diff_turns_structural_and_line_hunks () =
  with_workspace (fun config ->
    let module A = Masc.Keeper_context_assembly in
    let base_memory =
      String.concat "\n"
        (List.init 15 (fun i -> Printf.sprintf "line-%02d: stable content" (i + 1)))
      ^ "\n"
    in
    let updated_memory =
      String.concat "\n"
        (List.init 15 (fun i ->
           match i + 1 with
           | 2 -> "line-02: updated early"
           | 13 -> "line-13: updated late"
           | n -> Printf.sprintf "line-%02d: stable content" n))
      ^ "\n"
    in
    let extra_1 =
      A.assemble ~dynamic_context_partition:None ~existing_extra_system_context:None
        ~blocks:[ Block_id.Memory_os_recall, base_memory; Block_id.Dynamic_context, "turn 10 dynamic\n" ]
    in
    let issued_1 =
      A.with_system_observations ~base_text:"system v1"
        ~observations:[ A.Active_goals "goal-1: pending" ] extra_1
    in
    let extra_2 =
      A.assemble ~dynamic_context_partition:None ~existing_extra_system_context:None
        ~blocks:[ Block_id.Memory_os_recall, updated_memory; Block_id.Recalled_memory, "new recall hit\n" ]
    in
    let issued_2 =
      A.with_system_observations ~base_text:"system v1"
        ~observations:[ A.Active_goals "goal-1: done" ] extra_2
    in
    Capture.write ~ordinary_memory_ids:None ~config ~keeper ~trace_id:"trace-diff" ~absolute_turn:10
      ~assembly:issued_1;
    Capture.write ~ordinary_memory_ids:None ~config ~keeper ~trace_id:"trace-diff" ~absolute_turn:11
      ~assembly:issued_2;
    let from_ref = Ids.Turn_ref.make ~trace_id:"trace-diff" ~absolute_turn:10 in
    let to_ref = Ids.Turn_ref.make ~trace_id:"trace-diff" ~absolute_turn:11 in
    let diff =
      match Capture.diff_turns ~config ~keeper ~from_ref ~to_ref with
      | Ok d -> d
      | Error error -> Alcotest.fail (Capture.read_error_to_string error)
    in
    Alcotest.(check int) "delta matches total bytes difference"
      (diff.pd_to_total_bytes - diff.pd_from_total_bytes) diff.pd_delta_bytes;
    let find_block target =
      List.find_opt
        (function
          | Capture.Block_added { id; _ }
          | Capture.Block_removed { id; _ }
          | Capture.Block_changed { id; _ }
          | Capture.Block_unchanged { id; _ } -> Block_id.equal id target)
        diff.pd_blocks
    in
    (match find_block Block_id.Keeper_instructions with
     | Some (Capture.Block_unchanged _) -> ()
     | _ -> Alcotest.fail "expected Keeper_instructions to be Block_unchanged");
    (match find_block Block_id.Memory_os_recall with
     | Some (Capture.Block_changed { added_lines; removed_lines; hunks; _ }) ->
       Alcotest.(check int) "two added lines" 2 added_lines;
       Alcotest.(check int) "two removed lines" 2 removed_lines;
       Alcotest.(check int) "two disjoint hunks" 2 (List.length hunks)
     | _ -> Alcotest.fail "expected Memory_os_recall to be Block_changed");
    (match find_block Block_id.Recalled_memory with
     | Some (Capture.Block_added { added_lines; hunks; _ }) ->
       Alcotest.(check int) "one added line" 1 added_lines;
       Alcotest.(check int) "one hunk" 1 (List.length hunks)
     | _ -> Alcotest.fail "expected Recalled_memory to be Block_added");
    (match find_block Block_id.Dynamic_context with
     | Some (Capture.Block_removed { removed_lines; hunks; _ }) ->
       Alcotest.(check int) "one removed line" 1 removed_lines;
       Alcotest.(check int) "one hunk" 1 (List.length hunks)
     | _ -> Alcotest.fail "expected Dynamic_context to be Block_removed");
    (match diff.pd_system_prompt with
     | Capture.Carrier_changed { added_lines; removed_lines; _ } ->
       Alcotest.(check int) "system prompt added 1 line" 1 added_lines;
       Alcotest.(check int) "system prompt removed 1 line" 1 removed_lines
     | _ -> Alcotest.fail "expected system_prompt Carrier_changed");
    let diff_json = Capture.prompt_diff_to_json diff in
    let prefix key = Yojson.Safe.Util.(diff_json |> member key |> member "common_prefix_bytes" |> to_int) in
    Alcotest.(check int) "System prefix includes its separator and part of the Goal"
      (String.length "system v1\n\ngoal-1: ") (prefix "system_prompt");
    Alcotest.(check int) "extra input counts its own shared bytes within a changed line"
      (String.length "line-01: stable content\nline-02: ") (prefix "assembled");
    Alcotest.(check string) "diff schema" Capture.diff_schema
      (Yojson.Safe.Util.(diff_json |> member "schema" |> to_string)))
;;

let test_carrier_prefix_with_unchanged_blocks () =
  with_workspace (fun config ->
    let module A = Masc.Keeper_context_assembly in
    let trace_id = "trace-order" in
    let save absolute_turn blocks =
      let assembly = A.assemble ~dynamic_context_partition:None
          ~existing_extra_system_context:None ~blocks in
      Capture.write ~ordinary_memory_ids:None ~config ~keeper ~trace_id ~absolute_turn
        ~assembly;
      Ids.Turn_ref.make ~trace_id ~absolute_turn
    in
    let diff from_ref to_ref =
      match Capture.diff_turns ~config ~keeper ~from_ref ~to_ref with
      | Ok d -> d
      | Error error -> Alcotest.fail (Capture.read_error_to_string error)
    in
    let prefix d =
      match d.Capture.pd_assembled with
      | Capture.Carrier_changed { common_prefix_bytes; _ } -> common_prefix_bytes
      | Carrier_same _ | Carrier_added _ | Carrier_removed _ | Carrier_both_absent ->
        Alcotest.fail "expected a change to the assembled text"
    in
    let start = Block_id.Memory_os_recall, "앞" in
    let a = Block_id.Librarian_working_context, "가" in
    let b = Block_id.Dynamic_context, "각" in
    let one = save 1 [ start ] in
    let two = save 2 [ start; a; b ] in
    let three = save 3 [ start; b; a ] in
    let four = save 4 [ Block_id.Dynamic_context, "a" ] in
    let reordered = diff two three in
    Alcotest.(check bool) "block payloads and destinations survived reordering" true
      (List.for_all
         (function
           | Capture.Block_unchanged _ -> true
           | Block_added _ | Block_changed _ | Block_removed _ -> false)
         reordered.pd_blocks);
    (* 가 and 각 share the first two bytes of their UTF-8 encodings. *)
    Alcotest.(check int) "the common bytes can stop within a character"
      (String.length "앞\n\n" + 2) (prefix reordered);
    Alcotest.(check int) "extension" (String.length "앞") (prefix (diff one two));
    Alcotest.(check int) "truncation" (String.length "앞") (prefix (diff two one));
    Alcotest.(check int) "different at byte zero" 0 (prefix (diff three four)))
;;

let test_system_observation_has_a_separate_physical_capture () =
  with_workspace (fun config ->
    let module A = Masc.Keeper_context_assembly in
    let extra = A.assemble ~dynamic_context_partition:None
        ~existing_extra_system_context:None
        ~blocks:[Block_id.Completion_authority, "Approved task-1; verification vrf-1"] in
    List.iter (fun previous ->
      let unchanged = A.with_system_observations ~base_text:(Option.value ~default:"base" previous)
          ~observations:[] extra in
      Alcotest.(check (option string)) "no Goal preserves None versus an empty override"
        previous (A.system_prompt_override ~previous unchanged)) [None;Some "";Some "prior override"];
    let issued = A.with_system_observations ~base_text:"prior override"
        ~observations:[A.Active_goals "Goal observation: 1/3"] extra in
    Capture.write ~ordinary_memory_ids:None ~config ~keeper ~trace_id:"trace-system" ~absolute_turn:2
      ~assembly:issued;
    let capture = match Capture.read ~config ~keeper with
      | Ok capture -> capture | Error error -> Alcotest.fail (Capture.read_error_to_string error) in
    Alcotest.(check (option string)) "the authority rides in the extra carrier"
      (Some "Approved task-1; verification vrf-1") capture.assembled;
    Alcotest.(check (option string)) "system suffix survives capture without reclassification"
      (Some "prior override\n\nGoal observation: 1/3") capture.system_prompt;
    Alcotest.(check (list string)) "instructions, Goal and authority are attributed exactly once"
      ["keeper_instructions";"active_goals";"completion_authority"]
      (List.map (fun (block : Capture.block) -> Block_id.to_string block.id) capture.blocks);
    Alcotest.(check bool) "the retained partition explicitly names its physical carrier" true
      (match capture.system_prompt_partition with
       | Some json -> Yojson.Safe.Util.member "carrier" json = `String "system_prompt"
       | None -> false);
    let path, row_fields = read_single_row_json config keeper in
    let replace_field key value fields = (key, value) :: List.remove_assoc key fields in
    let placements (c : Capture.capture) =
      List.map (fun (b : Capture.block) -> b.destination) c.blocks
    in
    let index_placements () =
      match Capture.list_recent ~config ~keeper ~limit:1 with
      | Ok { ip_entries = [ { ie_blocks; _ } ]; ip_skipped_rows = 0; _ } ->
        List.map (fun (b : Capture.index_block) -> b.ib_destination) ie_blocks
      | _ -> Alcotest.fail "the prompt index lost an intact historical row"
    in
    let expected = [ Capture.System_prompt; System_prompt; Extra_context ] in
    let unknown = List.map (fun _ -> Capture.Unverified) expected in
    Alcotest.(check bool) "the issued layout reaches the index" true (index_placements () = expected);
    Alcotest.(check bool) "and the same layout reaches the body" true (placements capture = expected);
    let fields = match List.assoc "blocks" row_fields with
      | `List blocks ->
        List.map (function `Assoc b -> b | _ -> Alcotest.fail "malformed block") blocks
      | _ -> Alcotest.fail "missing blocks"
    in
    let with_blocks blocks =
      replace_field "blocks" (`List (List.map (fun b -> `Assoc b) blocks)) row_fields
    in
    let unstamped = List.map (List.remove_assoc "destination") fields in
    let historical = with_blocks unstamped in
    let read () =
      match Capture.read ~config ~keeper with
      | Ok body -> body
      | Error err -> Alcotest.fail (Capture.read_error_to_string err)
    in
    write_single_row_fields path historical;
    Alcotest.(check bool) "no placement guess from the partition or the block id" true
      (index_placements () = unknown);
    Alcotest.(check bool) "the exact two rendered carriers can establish placement" true
      (placements (read ()) = expected);
    let rename position id =
      write_single_row_fields path
        (with_blocks (List.mapi (fun i fields ->
           if i = position then replace_field "id" (`String (Block_id.to_string id)) fields
           else fields) unstamped));
      Alcotest.(check bool) "identical bytes under another source do not verify placement"
        true (placements (read ()) = unknown)
    in
    rename 0 Block_id.Dynamic_context;
    rename 1 Block_id.Direct_input_source;
    write_single_row_fields path (with_blocks (List.rev unstamped));
    Alcotest.(check bool) "matching block identities in a different order are insufficient" true
      (placements (read ()) = unknown);
    let malformed label fields =
      write_single_row_fields path fields;
      match Capture.read ~config ~keeper with
      | Error (Capture.Malformed _) -> ()
      | Ok _ | Error _ -> Alcotest.fail label
    in
    malformed "a partially stamped layout cannot borrow the remaining positions"
      (with_blocks (List.hd fields :: List.tl unstamped));
    malformed "a carrier ordered after the extra context is not the issued layout"
      (with_blocks (List.rev fields));
    malformed "a missing System cannot hold a stamped System block"
      (row_fields |> replace_field "system_prompt" `Null
       |> replace_field "system_prompt_partition" `Null);
    write_single_row_fields path
      (historical
       |> replace_field "system_prompt" `Null
       |> replace_field "system_prompt_partition" `Null);
    let earlier_capture = match Capture.read ~config ~keeper with
      | Ok capture -> capture | Error error -> Alcotest.fail (Capture.read_error_to_string error) in
    Alcotest.(check (option string)) "both-null system fields mean system unrecorded" None
      earlier_capture.system_prompt;
    Alcotest.(check bool) "missing System does not imply every block went to extra" true
      (placements earlier_capture = unknown);
    write_single_row_fields path (replace_field "system_prompt_partition" `Null row_fields);
    (match Capture.read ~config ~keeper with
     | Error (Capture.Malformed _) -> ()
     | Ok _ | Error _ -> Alcotest.fail "a half-present system carrier must be malformed");
    write_single_row_fields path
      (replace_field "system_prompt_partition"
         (`Assoc [ "carrier", `String "extra_system_context" ]) row_fields);
    match Capture.read ~config ~keeper with
    | Error (Capture.Malformed _) -> ()
    | Ok _ | Error _ -> Alcotest.fail "a system receipt must not claim another carrier")
;;

let test_empty_system_base () =
  let module A = Masc.Keeper_context_assembly in
  List.iter (fun (observations, expected) ->
    with_workspace (fun config ->
      let assembly = extra [Block_id.Dynamic_context, "context"]
        |> A.with_system_observations ~base_text:"" ~observations in
      Capture.write ~ordinary_memory_ids:None ~config ~keeper
        ~trace_id:"empty-system" ~absolute_turn:1 ~assembly;
      let placements () =
        let body = Capture.read ~config ~keeper |> Result.get_ok in
        List.map (fun (b : Capture.block) -> b.destination) body.blocks
      in
      Alcotest.(check bool) "an empty base does not invent an instruction block" true
        (placements () = expected);
      let path, fields = read_single_row_json config keeper in
      let blocks = List.assoc "blocks" fields |> Yojson.Safe.Util.to_list
        |> List.map (fun b -> `Assoc (List.remove_assoc "destination" (Yojson.Safe.Util.to_assoc b))) in
      write_single_row_fields path (("blocks", `List blocks) :: List.remove_assoc "blocks" fields);
      Alcotest.(check bool) "an explicit empty prefix span verifies the same layout" true
        (placements () = expected)))
    [ [], [Capture.Extra_context]
    ; [A.Active_goals "current goal"], [Capture.System_prompt; Capture.Extra_context] ]
;;

let test_placement_changes_need_two_sources () =
  with_workspace (fun config ->
    let module A = Masc.Keeper_context_assembly in
    let trace_id = "trace-placement" in
    let save absolute_turn ~system =
      let text = "same goal" in
      let blocks, observations =
        if system then [], [ A.Active_goals text ]
        else [ Block_id.Active_goals, text ], []
      in
      let assembly =
        A.assemble ~dynamic_context_partition:None
          ~existing_extra_system_context:(Some "unlisted extra prefix") ~blocks
        |> A.with_system_observations ~base_text:"instructions" ~observations
      in
      Capture.write ~config ~keeper ~trace_id ~absolute_turn ~ordinary_memory_ids:None ~assembly;
      Ids.Turn_ref.make ~trace_id ~absolute_turn
    in
    let duplicate =
      A.with_system_observations ~base_text:"instructions" ~observations:[ A.Active_goals "one" ]
        (extra [ Block_id.Active_goals, "two" ])
    in
    Capture.write ~config ~keeper ~trace_id ~absolute_turn:0 ~ordinary_memory_ids:None ~assembly:duplicate;
    (match Capture.read ~config ~keeper with
     | Error Capture.Not_captured -> ()
     | Ok _ | Error _ -> Alcotest.fail "a repeated id cannot poison the index");
    let older = save 1 ~system:false in
    let path, fields = read_single_row_json config keeper in
    let blocks = match List.assoc "blocks" fields with
      | `List entries -> List.map
          (function `Assoc b -> `Assoc (List.remove_assoc "destination" b)
           | _ -> Alcotest.fail "not a block") entries
      | _ -> Alcotest.fail "not an array of blocks"
    in
    write_single_row_fields path (("blocks", `List blocks) :: List.remove_assoc "blocks" fields);
    let same = save 2 ~system:false in
    let moved = save 3 ~system:true in
    let goal from_ref to_ref =
      let result = Capture.diff_turns ~config ~keeper ~from_ref ~to_ref |> Result.get_ok in
      List.find (function
        | Capture.Block_added { id; _ } | Block_removed { id; _ }
        | Block_changed { id; _ } | Block_unchanged { id; _ } ->
          Block_id.equal id Block_id.Active_goals) result.pd_blocks
    in
    (match goal older same with
     | Block_unchanged { destination; _ } ->
       Alcotest.(check bool) "the shared placement is not known" true
         (destination = Capture.Unverified)
     | Block_added _ | Block_removed _ | Block_changed _ ->
       Alcotest.fail "an observation gap is not a move");
    match goal same moved with
    | Block_changed { from_destination; to_destination; hunks; delta_bytes; _ } ->
      Alcotest.(check bool) "only the carrier changed" true
        (from_destination = Capture.Extra_context && to_destination = Capture.System_prompt
         && hunks = [] && delta_bytes = 0)
    | Block_unchanged _ | Block_added _ | Block_removed _ ->
      Alcotest.fail "a verified move must survive identical contents")
;;

let test_invalid_keeper_name_is_refused () =
  with_workspace (fun config ->
    match Capture.read ~config ~keeper:"../escape" with
    | Ok _ -> Alcotest.fail "an invalid keeper name must not resolve"
    | Error (Capture.Unknown_keeper _) -> ()
    | Error error ->
      Alcotest.failf "expected Unknown_keeper, got %s" (Capture.read_error_to_string error))
;;

(* A block id this build does not know is rejected, not dropped. Dropping it
   would make a capture written by a wider build read as a shorter one, and the
   operator comparing block counts is the one who would be misled. *)
let test_unknown_block_id_is_malformed_not_dropped () =
  with_workspace (fun config ->
    Capture.write ~ordinary_memory_ids:None ~config ~keeper ~trace_id:"trace-a" ~absolute_turn:1
      ~assembly:(extra [ Block_id.Keeper_instructions, "text" ]);
    let path = latest_day_file config keeper in
    let contents =
      match Fs_compat.load_file_opt path with
      | Some c -> c
      | None -> Alcotest.fail "capture was not written"
    in
    let widened =
      Str.global_replace (Str.regexp_string {|"id":"keeper_instructions"|}) {|"id":"future_block"|} contents
    in
    (match Fs_compat.save_file_atomic path widened with
     | Ok () -> ()
     | Error detail -> Alcotest.failf "rewrite failed: %s" detail);
    (match Capture.read ~config ~keeper with
     | Ok capture ->
       Alcotest.failf
         "an unknown block id must not decode; got %d blocks"
         (List.length capture.blocks)
     | Error (Capture.Malformed detail) ->
       Alcotest.(check bool)
         "the reason quotes the unknown id"
         true
         (Astring.String.is_infix ~affix:"future_block" detail)
     | Error error ->
       Alcotest.failf "expected Malformed, got %s" (Capture.read_error_to_string error));
    match Capture.list_recent ~config ~keeper ~limit:5 with
    | Error error -> Alcotest.failf "list_recent failed: %s" (Capture.read_error_to_string error)
    | Ok page ->
      Alcotest.(check int) "malformed row is counted as skipped" 1 page.ip_skipped_rows;
      Alcotest.(check int) "malformed row is never emitted" 0 (List.length page.ip_entries))
;;

(* The assembly is a cached prefix, so its order decides what gets re-billed.
   Two blocks sharing a rank would leave that order to whichever producer ran
   first, which is the accident the rank exists to remove. *)
let test_every_block_ranks_apart () =
  let ranks = List.map Block_id.cache_rank Block_id.all_known in
  Alcotest.(check int)
    "every block has a rank of its own"
    (List.length Block_id.all_known)
    (List.length (List.sort_uniq Int.compare ranks))
;;

(* The measured fix: over 386 fixture_worker turns the 51,518 B memory block changed
   65 times while the 81 B clock line ahead of it changed 306, so every turn
   re-billed the memory block. Whatever else moves, the rarely-changing blocks
   stay in front of the two that change nearly every turn. *)
let test_rarely_changing_blocks_come_first () =
  let before a b =
    Alcotest.(check bool)
      (Printf.sprintf
         "%s is assembled before %s"
         (Block_id.to_string a)
         (Block_id.to_string b))
      true
      (Block_id.cache_rank a < Block_id.cache_rank b)
  in
  before Block_id.Constitution_amendments Block_id.Available_skills;
  before Block_id.Available_skills Block_id.Memory_os_recall;
  before Block_id.Memory_os_recall Block_id.Dynamic_context;
  before Block_id.Memory_os_recall Block_id.Librarian_working_context;
  before Block_id.Librarian_working_context Block_id.Dynamic_context;
  before Block_id.Memory_os_recall Block_id.Temporal_summary
;;

(* The recall body changes only when the set of carried memories does, so it
   comes before the context that changes on nearly every turn. Its status line
   names the turn, so it comes after that context and before the clock. The
   canary measures how often each really changes; until then this is the order
   the RFC gives (keeper-recall-reaches-the-turn, section 4.4). *)
let test_the_recall_blocks_sit_around_the_dynamic_context () =
  let before a b =
    Alcotest.(check bool)
      (Printf.sprintf "%s is assembled before %s" (Block_id.to_string a) (Block_id.to_string b))
      true
      (Block_id.cache_rank a < Block_id.cache_rank b)
  in
  before Block_id.Memory_os_recall Block_id.Recalled_memory;
  before Block_id.Recalled_memory Block_id.Dynamic_context;
  before Block_id.Dynamic_context Block_id.Recalled_memory_status;
  before Block_id.Recalled_memory_status Block_id.Temporal_summary
;;

(* The source of an admitted direct operation is issued behind the Goal
   snapshot and in front of the proof and Task decisions that change within
   a turn. *)
let test_the_direct_input_source_follows_the_goal_snapshot () =
  let before a b =
    Alcotest.(check bool)
      (Printf.sprintf "%s is assembled before %s" (Block_id.to_string a) (Block_id.to_string b))
      true
      (Block_id.cache_rank a < Block_id.cache_rank b)
  in
  before Block_id.Active_goals Block_id.Direct_input_source;
  before Block_id.Direct_input_source Block_id.Goals_awaiting_proof
;;

(* [Operator_note] is someone speaking mid-turn. It follows the retained Goal
   snapshot and every other block, so it stays last in the assembly. *)
let test_the_operator_note_stays_last () =
  let latest =
    List.fold_left
      (fun best block -> max best (Block_id.cache_rank block))
      min_int
      Block_id.all_known
  in
  Alcotest.(check int)
    "no block is assembled after an operator note"
    latest
    (Block_id.cache_rank Block_id.Operator_note)
;;

(* The meter changes on every request, so a block behind it would be re-billed
   on every request too. Only the operator speaking comes after it. *)
let test_the_meter_sits_behind_every_block_but_the_operator_note () =
  List.iter
    (fun block ->
      match block with
      | Block_id.Meter | Block_id.Operator_note -> ()
      | Block_id.Keeper_instructions | Block_id.Dynamic_context | Block_id.Active_goals
      | Block_id.Direct_input_source | Block_id.Completion_authority
      | Block_id.Goals_awaiting_proof | Block_id.Constitution_amendments
      | Block_id.Available_skills | Block_id.Temporal_summary | Block_id.Memory_os_recall
      | Block_id.Librarian_working_context | Block_id.Recalled_memory
      | Block_id.Recalled_memory_status | Block_id.Arrived_stimuli ->
        Alcotest.(check bool)
          (Printf.sprintf "%s is assembled before the meter" (Block_id.to_string block))
          true
          (Block_id.cache_rank block < Block_id.cache_rank Block_id.Meter))
    Block_id.all_known;
  Alcotest.(check bool)
    "the meter is assembled before an operator note"
    true
    (Block_id.cache_rank Block_id.Meter < Block_id.cache_rank Block_id.Operator_note)
;;

let test_secrets_are_redacted_before_persistence () =
  with_workspace (fun config ->
    let synthetic_token = "ghp_" ^ String.make 36 'a' in
    let body = "Authorization: Bearer " ^ synthetic_token ^ "\n" in
    Capture.write ~ordinary_memory_ids:None ~config ~keeper ~trace_id:"trace-secret" ~absolute_turn:3
      ~assembly:(extra [ Block_id.Dynamic_context, body ]);
    match Capture.read ~config ~keeper with
    | Error error -> Alcotest.failf "read failed: %s" (Capture.read_error_to_string error)
    | Ok capture ->
      let assembled = Option.value ~default:"" capture.assembled in
      Alcotest.(check bool)
        "assembled text does not persist raw token"
        false
        (Astring.String.is_infix ~affix:synthetic_token assembled);
      List.iter
        (fun (b : Capture.block) ->
           Alcotest.(check bool)
             "block text does not persist raw token"
             false
             (Astring.String.is_infix ~affix:synthetic_token b.text))
        capture.blocks)
;;

let () =
  Random.self_init ();
  Alcotest.run
    "keeper prompt capture"
    [ ( "round trip"
      , [ Alcotest.test_case "text survives the round trip" `Quick
            test_text_survives_the_round_trip
        ; Alcotest.test_case "secrets are redacted before persistence" `Quick
            test_secrets_are_redacted_before_persistence
        ; Alcotest.test_case "system Goal observations retain a separate carrier" `Quick
            test_system_observation_has_a_separate_physical_capture
        ; Alcotest.test_case "empty base still needs a System receipt" `Quick test_empty_system_base
        ; Alcotest.test_case "placement changes require evidence on both sides" `Quick
            test_placement_changes_need_two_sources
        ; Alcotest.test_case "no blocks is None, not empty string" `Quick
            test_no_blocks_is_none_not_empty_string
        ] )
    ; ( "multi-turn history"
      , [ Alcotest.test_case "turns accumulate and read back by turn_ref" `Quick
            test_multi_turn_history_and_read_turn
        ; Alcotest.test_case "queue readings coexist with prior turns" `Quick
            test_queue_readings_in_mixed_history
        ; Alcotest.test_case "structural and line-level diff across turns" `Quick
            test_diff_turns_structural_and_line_hunks
        ; Alcotest.test_case "compare bytes through reordered and extended blocks" `Quick
            test_carrier_prefix_with_unchanged_blocks
        ; Alcotest.test_case "only a committed final preparation can own the settlement" `Quick
            test_capture_receipt_follows_the_final_attempt
        ; Alcotest.test_case "pair a capture with resolved client usage only" `Quick
            test_captured_client_cache
        ; Alcotest.test_case "timeline separates first reports and complete request series" `Quick
            test_timeline_cache_windows
        ] )
    ; ( "boundaries"
      , [ Alcotest.test_case "never captured is its own error" `Quick
            test_never_captured_is_its_own_error
        ; Alcotest.test_case "capture membership requires a recall block" `Quick
            test_capture_membership_requires_a_recall_block
        ; Alcotest.test_case "digest membership agrees with rendered facts on cache reuse" `Quick
            test_digest_membership_and_text_share_the_same_render
        ; Alcotest.test_case "invalid keeper name is refused" `Quick
            test_invalid_keeper_name_is_refused
        ; Alcotest.test_case "unknown block id is malformed, not dropped" `Quick
            test_unknown_block_id_is_malformed_not_dropped
        ] )
    ; ( "assembly order"
      , [ Alcotest.test_case "every block ranks apart" `Quick
            test_every_block_ranks_apart
        ; Alcotest.test_case "rarely changing blocks come first" `Quick
            test_rarely_changing_blocks_come_first
        ; Alcotest.test_case "the recall blocks sit around the dynamic context" `Quick
            test_the_recall_blocks_sit_around_the_dynamic_context
        ; Alcotest.test_case "the direct input source follows the Goal snapshot" `Quick
            test_the_direct_input_source_follows_the_goal_snapshot
        ; Alcotest.test_case "the operator note stays last" `Quick
            test_the_operator_note_stays_last
        ; Alcotest.test_case "the meter sits behind every block but the operator note" `Quick
            test_the_meter_sits_behind_every_block_but_the_operator_note
        ] )
    ]
;;
