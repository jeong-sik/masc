open Alcotest
open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store

let fact memory_id last_seen_unix retrieval : Wire_keeper_memory.keeper_ordinary_fact =
  { memory_id; claim = memory_id; category = Cat_fact; origin = Origin_authored
  ; basis = Basis_observed; first_seen_unix = 100.; last_seen_unix; merged_from = []
  ; events = { retrieval; search_turns = []; retracted_count = 0; revised_from = [] } }
;;

let order () =
  let hot = fact "old" 1e18
      (Retrieved { count = 9; distinct_days = 1; last_at_unix = 1e18 }) in
  let valid = fact "seen" 200. Never_retrieved in
  let last = fact "end" 253402300799.75 Never_retrieved in
  let facts : Wire_keeper_memory.keeper_memory_facts =
    { keeper = "alpha"; source_bound = Memory_store_absent
    ; ordinary = Memory_store_present
        { revision = 1; snapshot_sha256 = "sha"; updated_at_unix = 300.
        ; facts = [ hot; valid; last ]; support_invalidations = [] }
    ; events_unreadable_lines = 0; search_history = None; events_read_error = None }
  in
  let state = Knowledge_memory_store.apply_keeper_memory_facts ~observed_at:Clock.Mono.zero
      facts Knowledge_state.empty in
  let ranked state =
    Knowledge_memory_store.filtered_memory_fact_rows ~keeper:"alpha" state
    |> List.filter_map (function
      | Knowledge_state.Fact_ordinary { fact; _ } -> Some (fact.memory_id, fact.last_seen_unix)
      | _ -> None)
  in
  check (list (pair string (float 0.))) "unknown dates rank last and retain their raw time"
    ["end", last.last_seen_unix; "seen", valid.last_seen_unix; "old", hot.last_seen_unix]
    (ranked state);
  check (list string) "retrieval counts remain available"
    ["old"; "end"; "seen"]
    (List.map fst (ranked (Knowledge_memory_store.toggle_memory_facts_sort state)))
;;

let timeline () =
  let event revision recorded_at_unix : Wire_keeper_memory.memory_activity_event =
    { identity = string_of_int revision; recorded_at_unix; revision; kind = Activity_revised
    ; before = []; after = [{ memory_id = "f"; claim = Some "fact" }]; reason = None }
  in
  let activity : Wire_keeper_memory.keeper_memory_activity =
    { keeper = "alpha"; limit = 10; journal_lines = 3; undecodable_lines = 0
    ; events = [event 3 253402300800.; event 2 100.; event 1 1e18]; notes = [] }
  in
  let latest = Memory_diagram.find_latest_event_for_fact ~memory_id:"f" activity in
  check (option int) "unknown hours cannot win a comparison" (Some 2)
    (Option.map (fun (e : Wire_keeper_memory.memory_activity_event) -> e.revision) latest);
  let series = Memory_diagram.merge_velocity_of_activity activity in
  check (pair (option (float 0.)) (option (float 0.))) "bounds reflect actual dates"
    (Some 100., Some 100.) (series.from_unix, series.to_unix);
  check int "one usable tick" 1 (List.length series.ticks)
;;

let range () =
  let absolute value expected =
    check (option (float 0.)) "absolute time" expected (Memory_instant.utc_seconds value)
  in
  absolute 0. (Some 0.);
  absolute (-1.) (Some (-1.));
  absolute (-0.5) (Some 0.);
  absolute 1e18 None;
  List.iter (fun t ->
    check (option (float 0.)) "unknown" None (Memory_instant.observed t))
    [Float.infinity; Float.nan; -1.; 0.; 253402300800.; 1e18];
  let end_of_calendar = 253402300799.75 in
  check (option (float 0.)) "the last second includes fractional times"
    (Some end_of_calendar) (Memory_instant.observed end_of_calendar);
  check bool "the offset can cross the calendar boundary" false
    (Memory_instant.local_date ~tz_offset_sec:3600 end_of_calendar);
  check bool "UTC instant still available" true
    (Memory_instant.local_date ~tz_offset_sec:0 end_of_calendar)
;;

let removals () =
  let diff : Wire_memory_diff.memory_diff =
    { scope = Scope_keeper "alpha"; retrieval_heat = None
    ; range = { window = None; from_rev = Some 1; to_rev = Some 2;
                end_total = None;
                from_unix = None; to_unix = None }
    ; body = Keeper_diff
        { counts = { total_facts_now = 0; added = 0; updated = 0; retracted = 1
                   ; invalidated = 1; journal_failures_in_window = 0
                   ; journal_quarantines_in_window = 0; undecodable_journal_lines = 0
                   ; history_coverage = Some Complete_history }
        ; revisions = [{rev = 2; at_unix = 200.; source = "librarian";
                        added = 0; removed = 2; invalidated = 1}]
        ; added = []; updated = []; retracted = []; invalidated = []; writer_status = None } }
  in
  let input = Knowledge_memory_store.memory_flow_input_of_diff diff
      (Window_revs { from_rev = 1; to_rev = 2 }) in
  check int "loss of support counted once" 2 (List.hd input.revisions).removed
;;

let world_flow () =
  let row rev recorded_at : Wire_memory_diff.world_revision_tick =
    { rev; recorded_at; batch_id = "b"; fact_id = string_of_int rev; op = World_op_added } in
  let diff : Wire_memory_diff.memory_diff =
    { scope = Scope_world; retrieval_heat = None
    ; range = { window = None; from_rev = Some 1; to_rev = Some 3;
                end_total = None;
                from_unix = None; to_unix = None }
    ; body = World_diff
        { counts = { total_claims_now = 3; added = 3; updated = 0; retracted = 0
                   ; incomplete_batches = 0; aborted_batches = 0 }
        ; history = None; unparseable_timestamps = 0
        ; revisions = [row 1 "2026-01-02T00:00:00Z"; row 2 "bad"; row 3 "2026-01-03T00:00:00Z"]
        ; added = []; updated = []; retracted = [] } }
  in
  let input = Knowledge_memory_store.memory_flow_input_of_diff diff
      (Window_revs { from_rev = 1; to_rev = 3 }) in
  check int "preserve every delta before reconstruction" 3 (List.length input.revisions);
  let dated (row : Masc_tui_ui.Memory_flow.revision_tick) =
    Memory_instant.known row.at_unix in
  check (list int) "only two placed events" [1; 3]
    (input.revisions |> List.filter dated
     |> List.map (fun (r : Masc_tui_ui.Memory_flow.revision_tick) -> r.rev));
  check int "preserve an undated addition" 1 (List.nth input.revisions 1).added
;;

let flow_count mode input =
  (Masc_tui_ui.Memory_flow.build ~now_unix:400. ~mode input).observed_count
;;

let endpoint () =
  let decode evidence =
    let tick rev = `Assoc
      ["rev", `Int rev; "at_unix", `Float (100. *. Float.of_int rev);
       "added", `Int 1; "removed", `Int 0; "invalidated", `Int 0; "source", `String "librarian"] in
    Wire_memory_diff.decode_memory_diff (`Assoc
      ["scope", `Assoc ["kind", `String "keeper"; "keeper", `String "alpha"];
       "range", `Assoc (["from_rev", `Int 1; "to_rev", `Int 2] @ evidence);
       "counts", `Assoc ["total_facts_now", `Int 3; "added", `Int 2; "updated", `Int 0;
          "retracted", `Int 0; "invalidated", `Int 0; "journal_failures_in_window", `Int 0;
          "journal_quarantines_in_window", `Int 0; "undecodable_journal_lines", `Int 0];
       "coverage", `Assoc ["status", `String "complete"];
       "retrieval_heat", `Assoc ["status", `String "incomplete"];
       "revisions", `List [tick 1; tick 2];
       "added", `List []; "updated", `List []; "retracted", `List []; "invalidated", `List []])
  in
  let input ?(to_rev = 2) data =
    Knowledge_memory_store.memory_flow_input_of_diff data (Window_revs {from_rev = 1; to_rev}) in
  let diff = Result.get_ok (decode ["end_total", `Int 2]) in
  let past = input diff in
  check (option int) "use the past endpoint" (Some 2) past.end_total;
  check int "two verified balances" 2 (flow_count Net_total past);
  check (option int) "other window" None (input ~to_rev:3 diff).end_total;
  List.iter (fun evidence ->
    let old = input (Result.get_ok (decode evidence)) in
    check int "unanchored changes remain" 2 (flow_count Flow_io old);
    check int "no fallback to current stock" 0 (flow_count Net_total old))
    [[]; ["end_total", `Null]];
  List.iter (fun field ->
    check bool "invalid endpoint type or sign" true (Result.is_error (decode ["end_total", field])))
    [`Int (-1); `Bool false; `String "2"; `Float 2.5];
  let missing = match diff.body with
    | Keeper_diff k -> Wire_memory_diff.Keeper_diff {k with counts =
        { k.counts with history_coverage = None }}
    | World_diff _ -> fail "wrong scope" in
  check (option int) "no coverage statement" None (input {diff with body = missing}).end_total
;;

let world_endpoint () =
  let tick rev at op = `Assoc
    ["rev", `Int rev; "batch_id", `String "b"; "fact_id", `String "a";
     "recorded_at", `String at; "op", `String op] in
  let project ?(missing = 0) ?(undated = 0) ?(second = "2026-01-02T00:00:00Z")
      ?(op = "retracted") () =
    let diff = Wire_memory_diff.decode_memory_diff (`Assoc
      ["scope", `Assoc ["kind", `String "world"];
       "range", `Assoc ["from_rev", `Int 1; "to_rev", `Int 2; "end_total", `Int 0];
       "counts", `Assoc ["total_claims_now", `Int 7; "added", `Int 1; "updated", `Int 0;
          "retracted", `Int 1; "incomplete_batches", `Int 0; "aborted_batches", `Int 0];
       "history", `Assoc ["edge_changes", `Int 0; "index_updates", `Int 0;
          "digest_commits", `Int 0; "missing_evidence", `Int missing; "retained_from_seq", `Int 1];
       "retrieval_heat", `Assoc ["status", `String "incomplete"];
       "unparseable_timestamps", `Int undated;
       "revisions", `List [tick 1 "2026-01-01T00:00:00Z" "added"; tick 2 second op];
       "added", `List []; "updated", `List []; "retracted", `List []])
      |> Result.get_ok in
    Knowledge_memory_store.memory_flow_input_of_diff diff (Window_revs {from_rev = 1; to_rev = 2})
  in
  check (option int) "zero is a verified endpoint" (Some 0) (project ()).end_total;
  check int "two transitions end at zero" 2 (flow_count Net_total (project ()));
  check (option int) "missing evidence" None (project ~missing:1 ()).end_total;
  check (option int) "unknown operation" None (project ~op:"other" ()).end_total;
  let input = project ~second:"" ~undated:1 () in
  check int "keep the row with an unavailable date" 2 (List.length input.revisions);
  check int "only the dated event contributes flow" 1 (flow_count Flow_io input);
  check int "undated cannot contribute a complete total" 0 (flow_count Net_total input)
;;

let health_row keeper_id facts age_bins : Wire_keeper_memory_health.keeper_memory_health_row =
  { keeper_id; revision = 1; facts; observed_facts = facts
  ; derived_facts = 0; support_invalidations = 0; snapshot_bytes = 40; added = 0; removed = 0
  ; snapshot_present = true; age_bins; facts_by_hour = []
  ; librarian_failures = 0; vision_ingest_errors = 0; read_error = None
  ; source_facts = 0; source_invalidations = 0; source_read_error = None; alerts = [] }
;;

(* A notice reads the list of every Keeper again. The pane of one Keeper shows
   that Keeper's row of it, not the older one the pane had asked for. *)
let pane_follows_the_list () =
  let opened =
    Knowledge_memory_store.apply_memory_health_keeper ~observed_at:Clock.Mono.zero
      ~keeper:"alpha" (Some (health_row "alpha" 2 None)) Knowledge_state.empty
  in
  let facts_after rows =
    Knowledge_memory_store.apply_keeper_memory_health ~observed_at:Clock.Mono.zero rows opened
    |> Knowledge_memory_store.memory_health_for_keeper ~keeper:"alpha"
    |> Option.map (fun (row : Wire_keeper_memory_health.keeper_memory_health_row) -> row.facts)
  in
  check (option int) "the newer row" (Some 3)
    (facts_after [health_row "beta" 9 None; health_row "alpha" 3 None]);
  check (option int) "a list without the Keeper" (Some 2)
    (facts_after [health_row "beta" 9 None])
;;

let coverage () =
  let bins n = Some (Keeper_memory_age_bins.of_first_seen ~now:100. (List.init n (fun _ -> 0.))) in
  let good = health_row "alpha" 2 (bins 2) in
  let empty = { (health_row "empty" 0 None) with snapshot_present = false } in
  let totals second =
    Memory_age_summary.fleet [good; empty; second]
    |> Option.map (fun (bins, (observed, derived)) -> Keeper_memory_age_bins.total bins, observed, derived)
  in
  let summary = option (triple int int int) in
  check summary "complete" (Some (5, 5, 0)) (totals (health_row "beta" 3 (bins 3)));
  check summary "unreported dates" None (totals (health_row "beta" 3 None));
  check summary "partial counts" None (totals (health_row "beta" 3 (bins 2)));
  check summary "unknown store" None (totals {empty with read_error = Some "unavailable"})
;;

let () =
  run "memory_observation_time"
    ["dates", [test_case "preserve facts and retrievals" `Quick order
             ; test_case "timeline bounds" `Quick timeline
             ; test_case "local and UTC range" `Quick range
             ; test_case "undated World change" `Quick world_flow
             ; test_case "Keeper range evidence" `Quick endpoint
             ; test_case "World range evidence" `Quick world_endpoint
             ; test_case "count support loss once" `Quick removals
             ; test_case "age coverage" `Quick coverage]
    ; "health", [test_case "a Keeper's pane follows the list" `Quick pane_follows_the_list]]
;;
