open Alcotest
open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
module Fixture = Tui_memory_diff_fixture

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

let world_flow () =
  let added seq at_unix =
    Wire_memory_diff.Claim_changed
      (Fixture.claim_change ~seq ~kind:Claim_added ~at_unix ~id:(string_of_int seq) "claim") in
  let diff = Fixture.world_diff [added 1 (Some 100.); added 2 None; added 3 (Some 300.)] in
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
  let input ?end_total () =
    let tick rev : Wire_memory_diff.memory_revision_tick =
      { rev; at_unix = 100. *. Float.of_int rev; added = 1; removed = 0 } in
    let range = Fixture.range ?end_total ~from_rev:1 ~to_rev:2 () in
    Knowledge_memory_store.memory_flow_input_of_diff
      (Fixture.keeper_diff ~range ~total_facts_now:3 ~revisions:[tick 1; tick 2] [])
      (Window_revs {from_rev = 1; to_rev = 2}) in
  check int "two verified balances" 2 (flow_count Net_total (input ~end_total:2 ()));
  let unanchored = input () in
  check int "unanchored changes remain" 2 (flow_count Flow_io unanchored);
  check int "no fallback to current stock" 0 (flow_count Net_total unanchored)
;;

let world_endpoint () =
  let project second =
    let change seq kind at_unix =
      Wire_memory_diff.Claim_changed (Fixture.claim_change ~seq ~kind ~at_unix ~id:"a" "claim") in
    let range = Fixture.range ~end_total:0 ~from_rev:1 ~to_rev:2 () in
    Knowledge_memory_store.memory_flow_input_of_diff
      (Fixture.world_diff ~range ~total_claims_now:7
         [change 1 Claim_added (Some 100.); change 2 Claim_retracted second])
      (Window_revs {from_rev = 1; to_rev = 2}) in
  check int "two transitions end at zero" 2 (flow_count Net_total (project (Some 200.)));
  let input = project None in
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
             ; test_case "age coverage" `Quick coverage]
    ; "health", [test_case "a Keeper's pane follows the list" `Quick pane_follows_the_list]]
;;
