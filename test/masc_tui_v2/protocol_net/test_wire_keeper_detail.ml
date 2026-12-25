open Masc_tui_core
open Masc_tui_protocol
open Test_protocol_net_fixture

let test_keeper_efficiency_wire () =
  let t0 = Clock.Mono.of_ns 5_000_000_000L in
  let row ~keeper ~cache_read ~cache_hit =
    Printf.sprintf
      {|{"keeper":"%s","turns":2,"inputTokens":10000,"outputTokens":200,
         "cacheReadTokens":%s,"cacheCreationTokens":null,
         "cachePairedReadTokens":400,"cachePairedInputTokens":1000,
         "cacheHitPct":%s,"costUsd":0.2,"costComplete":true,"calls":2,
         "failed":1,"deferred":0,"toolMs":1000.0}|}
      keeper cache_read cache_hit
  in
  let answer ~window_kind ~fleet_cache_hit ~rows =
    parse_json
      (Printf.sprintf
         {|{"data":{"keeperEfficiency":{"month":"2026-10","windowKind":"%s",
            "generatedAt":1795254000.0,"daysCovered":31,
            "fleet":{"turnsTotal":2,"callsPerTurn":1.0,"toolSPerTurn":0.5,
              "outputTokensPerTurn":100.0,"inputTokensPerTurn":5000.0,
              "costUsdPerTurn":0.1,"costComplete":true,"cacheHitPct":%s},
            "keepers":[%s]}}}|}
         window_kind fleet_cache_hit (String.concat "," rows))
  in
  (* A null cacheHitPct is an absent value, whatever the token counts say. *)
  let eff =
    expect_ok "decode a completed month"
      (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
         (answer ~window_kind:"MONTH_COMPLETE" ~fleet_cache_hit:"null"
            ~rows:[ row ~keeper:"alpha" ~cache_read:"500" ~cache_hit:"null" ]))
  in
  Alcotest.(check bool) "MONTH_COMPLETE reads as Efficiency_month_complete" true
    (eff.window_kind = Some Wire_keeper_efficiency.Efficiency_month_complete);
  Alcotest.(check string) "month" "2026-10" eff.month;
  Alcotest.(check int) "days covered" 31 eff.days_covered;
  Alcotest.(check bool) "no velocity samples" true (eff.velocity = []);
  Alcotest.(check bool) "fleet null cacheHitPct stays Absent" true
    (match eff.fleet.fleet_cache_hit_pct with
    | Observed.Absent -> true
    | Observed.Value _ | Observed.Unreported | Observed.Loading _
    | Observed.Failed _ -> false);
  (match eff.keepers with
  | [ r ] ->
      Alcotest.(check bool) "keeper null cacheHitPct stays Absent" true
        (match r.cache_hit_pct with
        | Observed.Absent -> true
        | Observed.Value _ | Observed.Unreported | Observed.Loading _
        | Observed.Failed _ -> false);
      Alcotest.(check (option int)) "cache read tokens are known" (Some 500)
        (Observed.to_option r.cache_read_tokens);
      Alcotest.(check bool) "null cacheCreationTokens is Absent" true
        (match r.cache_creation_tokens with
        | Observed.Absent -> true
        | Observed.Value _ | Observed.Unreported | Observed.Loading _
        | Observed.Failed _ -> false);
      Alcotest.(check (option int)) "paired read tokens"
        (Some 400) r.cache_paired_read_tokens;
      Alcotest.(check (option int)) "paired input tokens"
        (Some 1000) r.cache_paired_input_tokens;
      Alcotest.(check int) "failed calls" 1 r.failed;
      Alcotest.(check bool) "cost complete" true r.cost_complete
  | _ -> Alcotest.fail "expected 1 keeper efficiency row");
  (* A reported percent and the in-progress month. *)
  let mtd =
    expect_ok "decode an in-progress month"
      (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
         (answer ~window_kind:"MONTH_MTD" ~fleet_cache_hit:"40.0"
            ~rows:
              [ row ~keeper:"alpha" ~cache_read:"null" ~cache_hit:"40.0"
              ; row ~keeper:"beta" ~cache_read:"0" ~cache_hit:"0.0" ]))
  in
  Alcotest.(check bool) "MONTH_MTD reads as Efficiency_month_mtd" true
    (mtd.window_kind = Some Wire_keeper_efficiency.Efficiency_month_mtd);
  Alcotest.(check (option (float 0.01))) "fleet cacheHitPct" (Some 40.0)
    (Observed.to_option mtd.fleet.fleet_cache_hit_pct);
  Alcotest.(check (list string)) "rows keep the server's order"
    [ "alpha"; "beta" ]
    (List.map
       (fun (r : Wire_keeper_efficiency.keeper_efficiency_row) -> r.keeper)
       mtd.keepers);
  (match mtd.keepers with
  | a :: b :: _ ->
      Alcotest.(check bool) "null cacheReadTokens is Absent" true
        (match a.cache_read_tokens with
        | Observed.Absent -> true
        | Observed.Value _ | Observed.Unreported | Observed.Loading _
        | Observed.Failed _ -> false);
      Alcotest.(check (option (float 0.01))) "a zero percent is a value"
        (Some 0.0) (Observed.to_option b.cache_hit_pct)
  | _ -> Alcotest.fail "expected 2 keeper efficiency rows");
  (* What the server does not say is refused. *)
  ignore
    (expect_err "an unknown window kind is refused"
       (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
          (answer ~window_kind:"QUARTER_TO_DATE" ~fleet_cache_hit:"null"
             ~rows:[]))
      : string);
  ignore
    (expect_err "a blank keeper is refused"
       (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
          (answer ~window_kind:"MONTH_MTD" ~fleet_cache_hit:"null"
             ~rows:[ row ~keeper:"  " ~cache_read:"1" ~cache_hit:"null" ]))
      : string);
  ignore
    (expect_err "a negative count is refused"
       (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
          (parse_json
             {|{"data":{"keeperEfficiency":{"month":"2026-10","windowKind":"MONTH_MTD",
                "generatedAt":1.0,"daysCovered":-1,
                "fleet":{"turnsTotal":0,"callsPerTurn":0.0,"toolSPerTurn":0.0,
                  "outputTokensPerTurn":0.0,"inputTokensPerTurn":0.0,
                  "costUsdPerTurn":0.0,"costComplete":true,"cacheHitPct":null},
                "keepers":[]}}}|}))
      : string);
  ignore
    (expect_err "a GraphQL error is refused"
       (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
          (parse_json {|{"data":null,"errors":[{"message":"forbidden"}]}|}))
      : string)

let test_keeper_memory_facts_activity_and_health_decoders () =
  (* 1. Endpoint builders *)
  Alcotest.(check string) "memory-facts path"
    "/api/v1/keepers/e-masc-leader/memory-facts"
    (Wire_keeper_memory.keeper_memory_facts_path ~keeper:"e-masc-leader");
  Alcotest.(check string) "memory-activity path"
    "/api/v1/keepers/e-masc-leader/memory-journal?activity=1&limit=50"
    (Wire_keeper_memory.keeper_memory_activity_path ~keeper:"e-masc-leader" ());
  Alcotest.(check string) "memory-health fleet path"
    "/api/v1/dashboard/keeper-memory-health"
    (Wire_keeper_memory_health.keeper_memory_health_path ());
  Alcotest.(check string) "memory-health scoped path"
    "/api/v1/dashboard/keeper-memory-health?keeper=alpha%201"
    (Wire_keeper_memory_health.keeper_memory_health_path ~keeper:"alpha 1" ());

  (* 2. decode_keeper_memory_facts: present + observed/board/derived + retrieval + source_bound *)
  let facts_json =
    parse_json
      {|{
        "keeper": "alpha",
        "dashboard_surface": "keeper_memory_facts",
        "ordinary": {
          "present": true,
          "revision": 12,
          "snapshot_sha256": "abc123def456",
          "updated_at": 1795252000.0,
          "facts": [
            {
              "memory_id": "m-1",
              "claim": "Always run dune build @check",
              "category": "lesson",
              "origin": "authored",
              "first_seen": 1795200000.0,
              "last_seen": 1795251000.0,
              "basis": { "kind": "observed", "board": { "post_id": "p-42", "comment_id": "c-7" } },
              "merged_from": ["m-raw-1", "m-raw-2"],
              "events": {
                "retrieved_count": 5,
                "retrieved_distinct_days": 2,
                "last_retrieved_at": 1795251500.0,
                "retracted_count": 0,
                "revised_from": ["m-0"]
              }
            },
            {
              "memory_id": "m-2",
              "claim": "Derived synthesis rule",
              "category": "custom_topic",
              "origin": "injected",
              "first_seen": 1795200100.0,
              "last_seen": 1795251100.0,
              "basis": { "kind": "derived", "derivations": [{ "rule_id": "r-synth", "premise_ids": ["m-1"] }] },
              "events": {
                "retrieved_count": 0,
                "retrieved_distinct_days": 0,
                "last_retrieved_at": null,
                "retracted_count": 1,
                "revised_from": []
              }
            }
          ],
          "support_invalidations": [
            {
              "memory_id": "m-inv",
              "claim": "Stale derived claim",
              "basis": { "kind": "observed" },
              "missing_premise_ids": ["m-gone"]
            }
          ]
        },
        "source_bound": {
          "present": true,
          "revision": 3,
          "updated_at": 1795252000.0,
          "facts": [
            { "claim": "Config lives in runtime.toml", "first_seen": 1795210000.0, "path": "docs/README.md", "sha256": "deadbeef" }
          ],
          "invalidations": [
            { "source_path": "docs/OLD.md", "invalidated_at": 1795250000.0, "reason": "source_changed" }
          ]
        },
        "events_unreadable_lines": 0,
        "events_read_error": null
      }|}
  in
  let mf = expect_ok "memory facts present" (Wire_keeper_memory.decode_keeper_memory_facts facts_json) in
  Alcotest.(check string) "facts keeper" "alpha" mf.keeper;
  (match mf.ordinary with
  | Wire_keeper_memory.Memory_store_present ord ->
      Alcotest.(check int) "ordinary rev" 12 ord.revision;
      Alcotest.(check int) "2 ordinary facts" 2 (List.length ord.facts);
      Alcotest.(check int) "1 support invalidation" 1 (List.length ord.support_invalidations);
      let f0 = List.nth ord.facts 0 in
      let f1 = List.nth ord.facts 1 in
      Alcotest.(check string) "cat0" "lesson"
        (Wire_keeper_memory.memory_fact_category_to_string f0.category);
      Alcotest.(check string) "cat1 custom" "custom_topic"
        (Wire_keeper_memory.memory_fact_category_to_string f1.category);
      Alcotest.(check (list string)) "f0 merged_from decoded"
        [ "m-raw-1"; "m-raw-2" ] f0.merged_from;
      Alcotest.(check (list string)) "f1 absent merged_from defaults empty"
        [] f1.merged_from;
      (match f0.events.retrieval with
      | Wire_keeper_memory.Retrieved { count = 5; distinct_days = 2; _ } -> ()
      | Wire_keeper_memory.Retrieved _ | Wire_keeper_memory.Never_retrieved ->
          Alcotest.fail "expected Retrieved 5/2");
      (match f1.events.retrieval with
      | Wire_keeper_memory.Never_retrieved -> ()
      | Wire_keeper_memory.Retrieved _ -> Alcotest.fail "expected Never_retrieved")
  | Wire_keeper_memory.Memory_store_absent | Wire_keeper_memory.Memory_store_read_error _ ->
      Alcotest.fail "expected present ordinary memory");
  (match mf.source_bound with
  | Wire_keeper_memory.Memory_store_present sb ->
      Alcotest.(check int) "1 source fact" 1 (List.length sb.facts);
      Alcotest.(check int) "1 source invalidation" 1 (List.length sb.invalidations)
  | Wire_keeper_memory.Memory_store_absent | Wire_keeper_memory.Memory_store_read_error _ ->
      Alcotest.fail "expected present source_bound memory");
  (* Absent & read_error states *)
  let mf_states =
    expect_ok "absent + read_error"
      (Wire_keeper_memory.decode_keeper_memory_facts
         (parse_json
            {|{
              "keeper": "beta",
              "ordinary": { "present": false },
              "source_bound": { "read_error": "disk corrupt" },
              "events_unreadable_lines": 2,
              "events_read_error": "tail truncated"
            }|}))
  in
  (match mf_states.ordinary, mf_states.source_bound with
  | Wire_keeper_memory.Memory_store_absent, Wire_keeper_memory.Memory_store_read_error "disk corrupt" -> ()
  | _ -> Alcotest.fail "expected absent ordinary + read_error source_bound");
  (* Strict rejections on memory-facts *)
  ignore
    (expect_err "reject blank merged_from entry"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{
               "keeper": "alpha",
               "ordinary": {
                 "present": true, "revision": 1, "snapshot_sha256": "aa", "updated_at": 1.0,
                 "facts": [{
                   "memory_id": "m1", "claim": "x", "category": "fact", "origin": "authored",
                   "first_seen": 1.0, "last_seen": 2.0,
                   "basis": { "kind": "observed" },
                   "merged_from": ["  "],
                   "events": { "retrieved_count": 0, "retrieved_distinct_days": 0, "last_retrieved_at": null, "retracted_count": 0, "revised_from": [] }
                 }],
                 "support_invalidations": []
               },
               "source_bound": { "present": false },
               "events_unreadable_lines": 0,
               "events_read_error": null
             }|})));
  ignore
    (expect_err "reject forbidden category 'all'"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{
               "keeper": "alpha",
               "ordinary": {
                 "present": true, "revision": 1, "snapshot_sha256": "aa", "updated_at": 1.0,
                 "facts": [{
                   "memory_id": "m1", "claim": "x", "category": "all", "origin": "authored",
                   "first_seen": 1.0, "last_seen": 2.0, "basis": {"kind": "observed"},
                   "events": {"retrieved_count": 0, "retrieved_distinct_days": 0, "last_retrieved_at": null, "retracted_count": 0, "revised_from": []}
                 }],
                 "support_invalidations": []
               },
               "source_bound": { "present": false },
               "events_unreadable_lines": 0,
               "events_read_error": null
             }|}))
      : string);
  ignore
    (expect_err "reject inconsistent retrieval count=0 with timestamp"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{
               "keeper": "alpha",
               "ordinary": {
                 "present": true, "revision": 1, "snapshot_sha256": "aa", "updated_at": 1.0,
                 "facts": [{
                   "memory_id": "m1", "claim": "x", "category": "fact", "origin": "authored",
                   "first_seen": 1.0, "last_seen": 2.0, "basis": {"kind": "observed"},
                   "events": {"retrieved_count": 0, "retrieved_distinct_days": 0, "last_retrieved_at": 5.0, "retracted_count": 0, "revised_from": []}
                 }],
                 "support_invalidations": []
               },
               "source_bound": { "present": false },
               "events_unreadable_lines": 0,
               "events_read_error": null
             }|}))
      : string);

  (* 3. decode_keeper_memory_activity: all 8 closed kinds + shape rejections *)
  let act_json =
    parse_json
      {|{
        "keeper": "alpha",
        "returned": 8,
        "undecodable_lines": 1,
        "entries": [],
        "activity": {
          "limit": 50,
          "journal_lines": 8,
          "notes": ["oldest lines truncated"],
          "events": [
            {"identity":"e1","recorded_at":1795252001.0,"revision":1,"kind":"created","before":[],"after":[{"memory_id":"f1","claim":"c1"}],"reason":null},
            {"identity":"e2","recorded_at":1795252002.0,"revision":2,"kind":"reobserved","before":[{"memory_id":"f1","claim":"c1"}],"after":[{"memory_id":"f1","claim":"c1"}],"reason":null},
            {"identity":"e3","recorded_at":1795252003.0,"revision":3,"kind":"revised","before":[{"memory_id":"f1","claim":"c1"}],"after":[{"memory_id":"f2","claim":"c2"}],"reason":"refined"},
            {"identity":"e4","recorded_at":1795252004.0,"revision":4,"kind":"absorbed","before":[{"memory_id":"f2","claim":"c2"}],"after":[{"memory_id":"f3","claim":"c3"}],"reason":"merged"},
            {"identity":"e5","recorded_at":1795252005.0,"revision":5,"kind":"retracted","before":[{"memory_id":"f3","claim":"c3"}],"after":[],"reason":"superseded"},
            {"identity":"e6","recorded_at":1795252006.0,"revision":6,"kind":"removed","before":[{"memory_id":"f4","claim":"c4"}],"after":[],"reason":null},
            {"identity":"e7","recorded_at":1795252007.0,"revision":7,"kind":"invalidated","before":[{"memory_id":"f5","claim":"c5"}],"after":[],"reason":"missing premise"},
            {"identity":"e8","recorded_at":1795252008.0,"revision":8,"kind":"relation_unavailable","before":[{"memory_id":"f6","claim":"c6"}],"after":[],"reason":"legacy log missing link"}
          ]
        }
      }|}
  in
  let act = expect_ok "memory activity 8 kinds" (Wire_keeper_memory.decode_keeper_memory_activity act_json) in
  Alcotest.(check int) "8 events decoded" 8 (List.length act.events);
  Alcotest.(check int) "undecodable_lines" 1 act.undecodable_lines;
  Alcotest.(check bool) "kind 0 created" true
    (Wire_keeper_memory.equal_memory_activity_kind (List.nth act.events 0).kind
       Wire_keeper_memory.Activity_created);
  Alcotest.(check bool) "kind 7 relation_unavailable" true
    (Wire_keeper_memory.equal_memory_activity_kind (List.nth act.events 7).kind
       Wire_keeper_memory.Activity_relation_unavailable);
  ignore
    (expect_err "reject unknown activity kind"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":1,"notes":[],"events":[{"identity":"x","recorded_at":1.0,"revision":1,"kind":"teleported","before":[],"after":[{"memory_id":"f1","claim":"c1"}],"reason":null}]}}|}))
      : string);
  ignore
    (expect_err "reject created with non-empty before"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":1,"notes":[],"events":[{"identity":"x","recorded_at":1.0,"revision":1,"kind":"created","before":[{"memory_id":"f0","claim":"old"}],"after":[{"memory_id":"f1","claim":"c1"}],"reason":null}]}}|}))
      : string);
  ignore
    (expect_err "reject removed with null claim"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":1,"notes":[],"events":[{"identity":"x","recorded_at":1.0,"revision":1,"kind":"removed","before":[{"memory_id":"f0","claim":null}],"after":[],"reason":null}]}}|}))
      : string);
  ignore
    (expect_err "reject relation_unavailable with empty before"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":1,"notes":[],"events":[{"identity":"x","recorded_at":1.0,"revision":1,"kind":"relation_unavailable","before":[],"after":[{"memory_id":"f1","claim":"c1"}],"reason":"missing link"}]}}|}))
      : string);
  ignore
    (expect_err "reject activity event missing reason field"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":1,"notes":[],"events":[{"identity":"x","recorded_at":1.0,"revision":1,"kind":"created","before":[],"after":[{"memory_id":"f1","claim":"c1"}]}]}}|}))
      : string);
  ignore
    (expect_err "reject activity event with negative recorded_at"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":1,"notes":[],"events":[{"identity":"x","recorded_at":-5.0,"revision":1,"kind":"created","before":[],"after":[{"memory_id":"f1","claim":"c1"}],"reason":null}]}}|}))
      : string);
  ignore
    (expect_err "reject duplicate activity identities"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":2,"notes":[],"events":[{"identity":"dup","recorded_at":1.0,"revision":1,"kind":"created","before":[],"after":[{"memory_id":"f1","claim":"c1"}],"reason":null},{"identity":"dup","recorded_at":2.0,"revision":2,"kind":"created","before":[],"after":[{"memory_id":"f2","claim":"c2"}],"reason":null}]}}|}))
      : string);
  (* Additional strict memory-facts rejections: bad custom category, empty premise_ids, missing support_invalidations *)
  ignore
    (expect_err "reject consecutive underscore category a__b"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{"keeper":"alpha","ordinary":{"present":true,"revision":1,"snapshot_sha256":"aa","updated_at":1.0,"facts":[{"memory_id":"m1","claim":"x","category":"a__b","origin":"authored","first_seen":1.0,"last_seen":2.0,"basis":{"kind":"observed"},"events":{"retrieved_count":0,"retrieved_distinct_days":0,"last_retrieved_at":null,"retracted_count":0,"revised_from":[]}}],"support_invalidations":[]},"source_bound":{"present":false},"events_unreadable_lines":0,"events_read_error":null}|}))
      : string);
  ignore
    (expect_err "reject trailing underscore category a_"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{"keeper":"alpha","ordinary":{"present":true,"revision":1,"snapshot_sha256":"aa","updated_at":1.0,"facts":[{"memory_id":"m1","claim":"x","category":"a_","origin":"authored","first_seen":1.0,"last_seen":2.0,"basis":{"kind":"observed"},"events":{"retrieved_count":0,"retrieved_distinct_days":0,"last_retrieved_at":null,"retracted_count":0,"revised_from":[]}}],"support_invalidations":[]},"source_bound":{"present":false},"events_unreadable_lines":0,"events_read_error":null}|}))
      : string);
  ignore
    (expect_err "reject derived fact with empty premise_ids"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{"keeper":"alpha","ordinary":{"present":true,"revision":1,"snapshot_sha256":"aa","updated_at":1.0,"facts":[{"memory_id":"m1","claim":"x","category":"fact","origin":"authored","first_seen":1.0,"last_seen":2.0,"basis":{"kind":"derived","derivations":[{"rule_id":"r1","premise_ids":[]}]},"events":{"retrieved_count":0,"retrieved_distinct_days":0,"last_retrieved_at":null,"retracted_count":0,"revised_from":[]}}],"support_invalidations":[]},"source_bound":{"present":false},"events_unreadable_lines":0,"events_read_error":null}|}))
      : string);
  ignore
    (expect_err "reject ordinary present missing support_invalidations"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{"keeper":"alpha","ordinary":{"present":true,"revision":1,"snapshot_sha256":"aa","updated_at":1.0,"facts":[]},"source_bound":{"present":false},"events_unreadable_lines":0,"events_read_error":null}|}))
      : string);

  (* 4. decode_keeper_memory_health_fleet (v19): age_bins + facts_by_hour + strict rejections *)
  let bins_24_str =
    "[" ^ String.concat "," (List.init 24 (fun i -> string_of_int i)) ^ "]"
  in
  let health_json =
    parse_json
      (Printf.sprintf
         {|{
           "schema": "keeper.memory_os.current_health.v19",
           "generated_at": 1795252099.0,
           "keepers": [
             {
               "keeper_id": "alpha",
               "revision": 12,
               "updated_at": 1795252000.0,
               "facts": 276,
               "observed_facts": 200,
               "derived_facts": 76,
               "support_invalidations": 1,
               "snapshot_bytes": 40960,
               "added": 14,
               "removed": 3,
               "snapshot_present": true,
               "age_bins": %s,
               "facts_by_hour": [
                 {"recorded_at": 1795240000.0, "facts": 265},
                 {"recorded_at": 1795252000.0, "facts": 276}
               ],
               "librarian_failures": 0,
               "vision_ingest_errors": 0,
               "read_error": null,
               "source_revision": 3,
               "source_facts": 5,
               "source_invalidations": 0,
               "source_snapshot_bytes": 1024,
               "source_snapshot_present": true,
               "source_read_error": null,
               "alerts": [
                 {"code": "stale_derivation", "severity": "warn", "target": "alpha", "label": "Stale", "message": "1 invalidated"}
               ]
             },
             {
               "keeper_id": "beta",
               "revision": 0,
               "updated_at": null,
               "facts": 0,
               "observed_facts": 0,
               "derived_facts": 0,
               "support_invalidations": 0,
               "snapshot_bytes": 0,
               "added": 0,
               "removed": 0,
               "snapshot_present": false,
               "age_bins": null,
               "facts_by_hour": [],
               "librarian_failures": 0,
               "vision_ingest_errors": 0,
               "read_error": null,
               "source_revision": 0,
               "source_facts": 0,
               "source_invalidations": 0,
               "source_snapshot_bytes": 0,
               "source_snapshot_present": false,
               "source_read_error": null,
               "alerts": []
             }
           ]
         }|}
         bins_24_str)
  in
  let fleet = expect_ok "memory health v19" (Wire_keeper_memory_health.decode_keeper_memory_health_fleet health_json) in
  Alcotest.(check int) "2 health rows" 2 (List.length fleet.keepers);
  let h0 = List.nth fleet.keepers 0 in
  let h1 = List.nth fleet.keepers 1 in
  Alcotest.(check int) "alpha facts" 276 h0.facts;
  Alcotest.(check int) "alpha source_facts" 5 h0.source_facts;
  Alcotest.(check int) "alpha facts_by_hour len" 2 (List.length h0.facts_by_hour);
  (match h0.age_bins with
  | Some bins ->
      Alcotest.(check int) "facts of 30 days or older" 23
        (Keeper_memory_age_bins.count bins
           (Keeper_memory_age_bins.edge_bin Keeper_memory_age_bins.Month))
  | None -> Alcotest.fail "expected Some age_bins");
  Alcotest.(check bool) "beta absent age_bins is None" true (Option.is_none h1.age_bins);
  ignore
    (expect_err "reject wrong health schema"
       (Wire_keeper_memory_health.decode_keeper_memory_health_fleet
          (parse_json {|{"schema":"keeper.memory_os.current_health.v18","generated_at":1.0,"keepers":[]}|}))
      : string);
  ignore
    (expect_err "reject missing v19 source_* fields on health row"
       (Wire_keeper_memory_health.decode_keeper_memory_health_fleet
          (parse_json
             (Printf.sprintf
                {|{"schema":"keeper.memory_os.current_health.v19","generated_at":1.0,"keepers":[{"keeper_id":"a","revision":1,"updated_at":1.0,"facts":1,"observed_facts":1,"derived_facts":0,"support_invalidations":0,"snapshot_bytes":10,"added":0,"removed":0,"snapshot_present":true,"age_bins":%s,"facts_by_hour":[],"librarian_failures":0,"vision_ingest_errors":0,"read_error":null,"alerts":[]}]}|}
                bins_24_str)))
      : string);
  ignore
    (expect_err "reject blank source_read_error on health row"
       (Wire_keeper_memory_health.decode_keeper_memory_health_fleet
          (parse_json
             (Printf.sprintf
                {|{"schema":"keeper.memory_os.current_health.v19","generated_at":1.0,"keepers":[{"keeper_id":"a","revision":1,"updated_at":1.0,"facts":1,"observed_facts":1,"derived_facts":0,"support_invalidations":0,"snapshot_bytes":10,"added":0,"removed":0,"snapshot_present":true,"age_bins":%s,"facts_by_hour":[],"librarian_failures":0,"vision_ingest_errors":0,"read_error":null,"source_revision":0,"source_facts":0,"source_invalidations":0,"source_snapshot_bytes":0,"source_snapshot_present":false,"source_read_error":"   ","alerts":[]}]}|}
                bins_24_str)))
      : string);
  ignore
    (expect_err "reject 23-element age_bins"
       (Wire_keeper_memory_health.decode_keeper_memory_health_fleet
          (parse_json
             {|{"schema":"keeper.memory_os.current_health.v19","generated_at":1.0,"keepers":[{"keeper_id":"a","revision":1,"updated_at":1.0,"facts":1,"observed_facts":1,"derived_facts":0,"support_invalidations":0,"snapshot_bytes":10,"added":0,"removed":0,"snapshot_present":true,"age_bins":[0,0,0],"facts_by_hour":[],"librarian_failures":0,"vision_ingest_errors":0,"read_error":null,"source_revision":0,"source_facts":0,"source_invalidations":0,"source_snapshot_bytes":0,"source_snapshot_present":false,"source_read_error":null,"alerts":[]}]}|}))
      : string)

let test_keeper_turn_records_wire () =
  let variables ~keeper ~limit =
    "&variables="
    ^ Wire_common.percent_encode
        (Printf.sprintf {|{"keeper":"%s","limit":%d}|} keeper limit)
  in
  let path ~keeper ~limit = Wire_turn_context_fill.keeper_turn_records_path ~keeper ~limit in
  Alcotest.(check bool) "the read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" (path ~keeper:"alpha" ~limit:60));
  Alcotest.(check bool) "the trimmed Keeper and the limit travel as variables"
    true
    (String.ends_with ~suffix:(variables ~keeper:"alpha" ~limit:60)
       (path ~keeper:" alpha " ~limit:60));
  Alcotest.(check bool) "a limit above the server's 500 is clamped" true
    (String.ends_with ~suffix:(variables ~keeper:"alpha" ~limit:500)
       (path ~keeper:"alpha" ~limit:900));
  Alcotest.(check bool) "a limit below one is clamped" true
    (String.ends_with ~suffix:(variables ~keeper:"alpha" ~limit:1)
       (path ~keeper:"alpha" ~limit:0));
  let answer rows =
    parse_json
      (Printf.sprintf
         {|{"data":{"keeperTurnRecords":{"keeper":"alpha","skippedRows":2,"rows":[%s]}}}|}
         rows)
  in
  let row ~turn ~tokens ~scope ~provenance ~window ~provider =
    Printf.sprintf
      {|{"absoluteTurn":%d,"inputTokens":%s,"usageScope":"%s","inputProvenance":%s,"contextWindow":%s,"providerContextWindow":%s}|}
      turn tokens scope provenance window provider
  in
  let rows =
    String.concat ","
      [
        row ~turn:5 ~tokens:"40000" ~scope:"PER_REQUEST"
          ~provenance:{|"MEASURED_REQUEST"|} ~window:"200000" ~provider:"null";
        row ~turn:6 ~tokens:"null" ~scope:"TURN_TOTAL"
          ~provenance:{|"CONTEXT_ESTIMATE"|} ~window:"null" ~provider:"100000";
        row ~turn:7 ~tokens:"1" ~scope:"CONVERSATION_CUMULATIVE"
          ~provenance:{|"AGENT_HELD_CONTEXT"|} ~window:"200000" ~provider:"null";
        row ~turn:8 ~tokens:"null" ~scope:"UNAVAILABLE" ~provenance:"null"
          ~window:"null" ~provider:"null";
      ]
  in
  let decoded =
    expect_ok "decode_keeper_turn_records"
      (Wire_turn_context_fill.decode_keeper_turn_records (answer rows))
  in
  let expected : Wire_turn_context_fill.keeper_turn_records =
    {
      keeper = "alpha";
      skipped_rows = 2;
      rows =
        [
          {
            absolute_turn = 5;
            input_tokens = Some 40_000;
            usage_scope = Usage_per_request;
            input_provenance = Some Input_measured_request;
            context_window = Some 200_000;
            provider_context_window = None;
          };
          {
            absolute_turn = 6;
            input_tokens = None;
            usage_scope = Usage_turn_total;
            input_provenance = Some Input_context_estimate;
            context_window = None;
            provider_context_window = Some 100_000;
          };
          {
            absolute_turn = 7;
            input_tokens = Some 1;
            usage_scope = Usage_conversation_cumulative;
            input_provenance = Some Input_agent_held_context;
            context_window = Some 200_000;
            provider_context_window = None;
          };
          {
            absolute_turn = 8;
            input_tokens = None;
            usage_scope = Usage_scope_unavailable;
            input_provenance = None;
            context_window = None;
            provider_context_window = None;
          };
        ];
    }
  in
  Alcotest.(check bool) "the rows decode as the server answers them, in order"
    true (decoded = expected);
  let refuses name json =
    match Wire_turn_context_fill.decode_keeper_turn_records json with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (name ^ " must not decode")
  in
  refuses "a blank Keeper"
    (parse_json
       {|{"data":{"keeperTurnRecords":{"keeper":" ","skippedRows":0,"rows":[]}}}|});
  refuses "a negative skipped count"
    (parse_json
       {|{"data":{"keeperTurnRecords":{"keeper":"alpha","skippedRows":-1,"rows":[]}}}|});
  refuses "a usage scope the TUI does not know"
    (answer
       (row ~turn:1 ~tokens:"1" ~scope:"PER_TOKEN" ~provenance:"null"
          ~window:"null" ~provider:"null"));
  refuses "an input provenance the TUI does not know"
    (answer
       (row ~turn:1 ~tokens:"1" ~scope:"PER_REQUEST" ~provenance:{|"GUESSED"|}
          ~window:"null" ~provider:"null"));
  refuses "a row with no usage scope"
    (answer {|{"absoluteTurn":1,"inputTokens":null,"inputProvenance":null,"contextWindow":null,"providerContextWindow":null}|});
  refuses "an answer with no rows"
    (parse_json
       {|{"data":{"keeperTurnRecords":{"keeper":"alpha","skippedRows":0}}}|});
  refuses "an answer with errors and no data"
    (parse_json {|{"errors":[{"message":"caller is not authorized for this Keeper"}]}|})

let test_keeper_checkpoints_wire () =
  let path = Wire_keeper_checkpoints.keeper_checkpoints_read_path in
  Alcotest.(check bool) "the read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" (path ~keeper:"alpha"));
  Alcotest.(check bool) "the trimmed Keeper travels as a variable" true
    (String.ends_with
       ~suffix:
         ("&variables=" ^ Wire_common.percent_encode {|{"keeper":"alpha"}|})
       (path ~keeper:" alpha "));
  Alcotest.(check string) "a purge or delete still POSTs to the route"
    "/api/v1/keepers/alpha/checkpoints"
    (Wire_keeper_checkpoints.keeper_checkpoints_path ~keeper:"alpha");
  let summary ~id ~kind ~size =
    Printf.sprintf
      {|{"snapshotId":"%s","sourceKind":"%s","createdAt":1795252000.5,"messageCount":42,"systemPromptPresent":true,"latestPreview":"hello","sizeBytes":%s}|}
      id kind size
  in
  let load_error ~status ~kind ~detail =
    Printf.sprintf {|{"status":"%s","kind":"%s","detail":%s}|} status kind detail
  in
  let answer ~current_status ~current ~current_error ~history ~history_errors =
    parse_json
      (Printf.sprintf
         {|{"data":{"keeperCheckpoints":{"keeper":"alpha","traceId":" tr-1 ","currentStatus":"%s","current":%s,"currentError":%s,"history":[%s],"historyErrors":[%s]}}}|}
         current_status current current_error history history_errors)
  in
  let decoded =
    expect_ok "decode_keeper_checkpoints"
      (Wire_keeper_checkpoints.decode_keeper_checkpoints
         (answer ~current_status:"AVAILABLE"
            ~current:(summary ~id:"tr-1.json" ~kind:"AGENT_CORE_CURRENT" ~size:"8192")
            ~current_error:"null"
            ~history:
              (summary ~id:"tr-1-1795251000000.json" ~kind:"AGENT_CORE_HISTORY"
                 ~size:"null")
            ~history_errors:
              ({|{"snapshotId":"tr-1-1795250000000.json","sizeBytes":12,"error":|}
              ^ load_error ~status:"UNAVAILABLE" ~kind:"PARSE_ERROR"
                  ~detail:{|"invalid checkpoint"|}
              ^ "}")))
  in
  let expected : Wire_keeper_checkpoints.keeper_checkpoints_inventory =
    {
      keeper = "alpha";
      trace_id = "tr-1";
      current_status = "available";
      current =
        Some
          {
            snapshot_id = "tr-1.json";
            source_kind = "agent_core_current";
            is_current = true;
            status = "available";
            created_at = Some 1795252000.5;
            message_count = Some 42;
            system_prompt_present = Some true;
            latest_preview = Some "hello";
            size_bytes = Some 8192;
            error_kind = None;
            error_detail = None;
          };
      current_error_kind = None;
      current_error_detail = None;
      history =
        [
          {
            snapshot_id = "tr-1-1795251000000.json";
            source_kind = "agent_core_history";
            is_current = false;
            status = "available";
            created_at = Some 1795252000.5;
            message_count = Some 42;
            system_prompt_present = Some true;
            latest_preview = Some "hello";
            size_bytes = None;
            error_kind = None;
            error_detail = None;
          };
        ];
      history_errors =
        [
          {
            snapshot_id = "tr-1-1795250000000.json";
            source_kind = "agent_core_history";
            is_current = false;
            status = "unavailable";
            created_at = None;
            message_count = None;
            system_prompt_present = None;
            latest_preview = None;
            size_bytes = Some 12;
            error_kind = Some "parse_error";
            error_detail = Some "invalid checkpoint";
          };
        ];
    }
  in
  Alcotest.(check bool) "the rows decode as the server answers them" true
    (decoded = expected);
  let missing =
    expect_ok "an absent canonical"
      (Wire_keeper_checkpoints.decode_keeper_checkpoints
         (answer ~current_status:"MISSING" ~current:"null" ~current_error:"null"
            ~history:"" ~history_errors:""))
  in
  Alcotest.(check (triple string (option string) (option string)))
    "an absent canonical is missing and names no error"
    ("missing", None, None)
    (missing.current_status, missing.current_error_kind,
     missing.current_error_detail);
  let unavailable =
    expect_ok "an unreadable canonical"
      (Wire_keeper_checkpoints.decode_keeper_checkpoints
         (answer ~current_status:"UNAVAILABLE" ~current:"null"
            ~current_error:
              (load_error ~status:"UNAVAILABLE" ~kind:"SUPERSEDED_VERSION"
                 ~detail:{|"expected 3, found 2"|})
            ~history:"" ~history_errors:""))
  in
  Alcotest.(check (triple string (option string) (option string)))
    "an unreadable canonical keeps its kind and detail"
    ("unavailable", Some "superseded_version", Some "expected 3, found 2")
    (unavailable.current_status, unavailable.current_error_kind,
     unavailable.current_error_detail);
  let refuses name json =
    match Wire_keeper_checkpoints.decode_keeper_checkpoints json with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (name ^ " must not decode")
  in
  refuses "a status the TUI does not know"
    (answer ~current_status:"GONE" ~current:"null" ~current_error:"null"
       ~history:"" ~history_errors:"");
  refuses "a source kind the TUI does not know"
    (answer ~current_status:"AVAILABLE"
       ~current:(summary ~id:"tr-1.json" ~kind:"DISK" ~size:"1")
       ~current_error:"null" ~history:"" ~history_errors:"");
  refuses "an error kind the TUI does not know"
    (answer ~current_status:"UNAVAILABLE" ~current:"null"
       ~current_error:
         (load_error ~status:"UNAVAILABLE" ~kind:"BAD_DISK" ~detail:"null")
       ~history:"" ~history_errors:"");
  refuses "a blank snapshot id"
    (answer ~current_status:"AVAILABLE"
       ~current:(summary ~id:" " ~kind:"AGENT_CORE_CURRENT" ~size:"1")
       ~current_error:"null" ~history:"" ~history_errors:"");
  refuses "a negative size"
    (answer ~current_status:"AVAILABLE"
       ~current:(summary ~id:"tr-1.json" ~kind:"AGENT_CORE_CURRENT" ~size:"-1")
       ~current_error:"null" ~history:"" ~history_errors:"");
  refuses "an answer with no history"
    (parse_json
       {|{"data":{"keeperCheckpoints":{"keeper":"alpha","traceId":"t","currentStatus":"MISSING","current":null,"currentError":null,"historyErrors":[]}}}|});
  refuses "an answer with errors and no data"
    (parse_json {|{"errors":[{"message":"caller is not authorized for this Keeper"}]}|})

let test_keeper_metrics_wire () =
  let path = Wire_keeper_metrics.keeper_metrics_path in
  Alcotest.(check bool) "the read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" (path ~keeper:"alpha"));
  Alcotest.(check bool) "the trimmed Keeper travels as a variable" true
    (String.ends_with
       ~suffix:
         ("&variables=" ^ Wire_common.percent_encode {|{"keeper":"alpha"}|})
       (path ~keeper:" alpha "));
  let point ~channel ~cost ~message_count =
    Printf.sprintf
      {|{"tsUnix":1795254000.5,"traceId":"tr-9","channel":"%s","latencyMs":840,"costUsd":%s,"workKind":"turn","toolCallCount":2,"toolsUsed":["masc_board_post","tool_read"],"messageCount":%s}|}
      channel cost message_count
  in
  let answer ?(samples = 5) ?(top_tools = {|{"tool":"masc_board_post","count":4}|})
      ~series () =
    parse_json
      (Printf.sprintf
         {|{"data":{"keeperMetrics":{"keeper":"alpha","summary":{"samplePoints":%d,"turnPoints":3,"heartbeatPoints":2,"proactivePoints":1,"toolCallCount":9,"topTools":[%s]},"series":[%s],"scannedRows":50,"skippedRows":2}}}|}
         samples top_tools series)
  in
  let decoded =
    expect_ok "decode_keeper_metrics"
      (Wire_keeper_metrics.decode_keeper_metrics
         (answer
            ~series:
              (point ~channel:"REACTIVE" ~cost:"0.02" ~message_count:"7"
              ^ ","
              ^ point ~channel:"SCHEDULED_AUTONOMOUS" ~cost:"null"
                  ~message_count:"null")
            ()))
  in
  let expected : Wire_keeper_metrics.keeper_metrics_snapshot =
    {
      keeper = "alpha";
      sample_points = 5;
      turn_points = 3;
      heartbeat_points = 2;
      proactive_points = 1;
      tool_call_count = 9;
      scanned_rows = 50;
      skipped_rows = 2;
      top_tools = [ ("masc_board_post", 4) ];
      series =
        [
          {
            ts_unix = 1795254000.5;
            trace_id = "tr-9";
            channel = "turn";
            latency_ms = 840;
            cost_usd = Some 0.02;
            work_kind = "turn";
            tool_call_count = 2;
            tools_used = [ "masc_board_post"; "tool_read" ];
            message_count = Some 7;
          };
          {
            ts_unix = 1795254000.5;
            trace_id = "tr-9";
            channel = "scheduled_autonomous";
            latency_ms = 840;
            cost_usd = None;
            work_kind = "turn";
            tool_call_count = 2;
            tools_used = [ "masc_board_post"; "tool_read" ];
            message_count = None;
          };
        ];
    }
  in
  Alcotest.(check bool) "the window decodes as the server answers it" true
    (decoded = expected);
  let empty =
    expect_ok "an empty window"
      (Wire_keeper_metrics.decode_keeper_metrics
         (answer ~samples:0 ~top_tools:"" ~series:"" ()))
  in
  Alcotest.(check (triple int int int)) "an empty window has no points"
    (0, 0, 0)
    (empty.sample_points, List.length empty.series, List.length empty.top_tools);
  let refuses name json =
    match Wire_keeper_metrics.decode_keeper_metrics json with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (name ^ " must not decode")
  in
  refuses "a channel the TUI does not know"
    (answer
       ~series:(point ~channel:"PROACTIVE" ~cost:"null" ~message_count:"null")
       ());
  refuses "a negative sample count"
    (answer ~samples:(-1) ~series:"" ());
  refuses "a blank top tool name"
    (answer ~top_tools:{|{"tool":" ","count":1}|} ~series:"" ())

let test_keeper_tool_stats_wire () =
  let path = Wire_keeper_tool_calls.keeper_tool_stats_path ~keeper:" alpha " ~window_hours:500 () in
  Alcotest.(check bool) "the read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool) "the trimmed keeper name and the clamped window travel as variables" true
    (String.ends_with
       ~suffix:
         ("&variables="
          ^ Wire_common.percent_encode {|{"keeper":"alpha","windowHours":168}|})
       path);
  Alcotest.(check bool) "the window defaults to a day" true
    (String.ends_with
       ~suffix:
         ("&variables="
          ^ Wire_common.percent_encode {|{"keeper":"alpha","windowHours":24}|})
       (Wire_keeper_tool_calls.keeper_tool_stats_path ~keeper:"alpha" ()));
  let stats =
    expect_ok "decode_keeper_tool_stats"
      (Wire_keeper_tool_calls.decode_keeper_tool_stats
         (parse_json
            {|{"data":{"keeperToolStats":{"keeper":"alpha","windowHours":24,"totalEntries":18,"health":"fresh","staleReason":null,
               "tools":[{"name":"masc_board_post","callCount":10,"successCount":9,"failureCount":1,"avgDurationMs":42,"p95DurationMs":110,"maxDurationMs":200,"lastUsedAt":"2026-11-23T05:00:00Z"}],
               "timeline":[{"hour":"2026-11-23T05:00:00Z","callCount":6,"errorCount":1}]}}}|}))
  in
  let expected : Wire_keeper_tool_calls.keeper_tool_stats =
    { keeper = "alpha"
    ; window_hours = 24
    ; total_entries = 18
    ; health = Some "fresh"
    ; stale_reason = None
    ; tools =
        [ { name = "masc_board_post"
          ; call_count = 10
          ; success_count = 9
          ; failure_count = 1
          ; avg_duration_ms = 42
          ; p95_duration_ms = 110
          ; max_duration_ms = 200
          ; last_used_at = "2026-11-23T05:00:00Z"
          } ]
    ; timeline = [ { hour = "2026-11-23T05:00:00Z"; call_count = 6; error_count = 1 } ]
    }
  in
  Alcotest.(check bool) "the statistics decode as the server answers them" true
    (stats = expected);
  (match
     Wire_keeper_tool_calls.decode_keeper_tool_stats
       (parse_json
          {|{"data":{"keeperToolStats":{"keeper":"alpha","windowHours":1,"totalEntries":0,"health":"coverage_gap","staleReason":"store behind",
             "tools":[],"timeline":[]}}}|})
   with
   | Ok { health = Some "coverage_gap"; stale_reason = Some "store behind"; tools = []; _ } -> ()
   | Ok _ | Error _ -> Alcotest.fail "a stale source decodes with its reason");
  (match
     Wire_keeper_tool_calls.decode_keeper_tool_stats
       (parse_json
          {|{"data":{"keeperToolStats":{"keeper":"alpha","windowHours":1,"totalEntries":-1,"health":"fresh","staleReason":null,"tools":[],"timeline":[]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a negative total must not decode");
  (match
     Wire_keeper_tool_calls.decode_keeper_tool_stats
       (parse_json
          {|{"data":{"keeperToolStats":{"keeper":"alpha","windowHours":1,"totalEntries":1,"health":"fresh","staleReason":null,
             "tools":[{"name":" ","callCount":1,"successCount":1,"failureCount":0,"avgDurationMs":1,"p95DurationMs":1,"maxDurationMs":1,"lastUsedAt":""}],"timeline":[]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a blank tool name must not decode");
  (match
     Wire_keeper_tool_calls.decode_keeper_tool_stats
       (parse_json
          {|{"data":{"keeperToolStats":{"keeper":"alpha","windowHours":1,"totalEntries":1,"health":"fresh","staleReason":null,"tools":[]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a missing timeline must not read as an empty one");
  match
    Wire_keeper_tool_calls.decode_keeper_tool_stats
      (parse_json {|{"errors":[{"message":"caller is not authorized for this Keeper"}]}|})
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an answer with errors and no data must fail to decode"

let test_keeper_waiting_inventory_wire () =
  let path = Wire_keeper_waiting.keeper_waiting_inventory_path ~keeper:" alpha 1 " in
  Alcotest.(check bool) "the read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool) "the trimmed keeper name travels as a variable" true
    (String.ends_with
       ~suffix:
         ("&variables=" ^ Wire_common.percent_encode {|{"keeper":"alpha 1"}|})
       path);
  let inventory =
    expect_ok "decode_keeper_waiting_inventory"
      (Wire_keeper_waiting.decode_keeper_waiting_inventory
         (parse_json
            {|{"data":{"keeperWaitingInventory":{"keeperCount":2,"waitingKeeperCount":1,"rowCount":1,"totalRowCount":2,"oldestAgeSeconds":15.0,
               "rows":[{"keeperName":"alpha","source":"hitl_pending","waitingOn":"appr-1","what":"Waiting for approval","wakeProducer":"hitl_resolution_hook","since":1795250000.0,"dueAt":null,"nextAction":"resolve"},
                       {"keeperName":null,"source":"schedule_waiting","waitingOn":"sched-1","what":"","wakeProducer":"schedule_runner","since":null,"dueAt":1795260000.5,"nextAction":""}]}}}|}))
  in
  let expected : Wire_keeper_waiting.keeper_waiting_inventory =
    { keeper_count = 2
    ; waiting_keeper_count = 1
    ; row_count = 1
    ; total_row_count = 2
    ; oldest_age_seconds = Some 15.0
    ; rows =
        [ { keeper_name = Some "alpha"
          ; source = "hitl_pending"
          ; waiting_on = "appr-1"
          ; what = "Waiting for approval"
          ; wake_producer = "hitl_resolution_hook"
          ; since = Some 1795250000.0
          ; due_at = None
          ; next_action = "resolve"
          }
        ; { keeper_name = None
          ; source = "schedule_waiting"
          ; waiting_on = "sched-1"
          ; what = ""
          ; wake_producer = "schedule_runner"
          ; since = None
          ; due_at = Some 1795260000.5
          ; next_action = ""
          } ]
    }
  in
  Alcotest.(check bool) "the inventory decodes as the server answers it" true
    (inventory = expected);
  (match
     Wire_keeper_waiting.decode_keeper_waiting_inventory
       (parse_json
          {|{"data":{"keeperWaitingInventory":{"keeperCount":0,"waitingKeeperCount":0,"rowCount":0,"totalRowCount":0,"oldestAgeSeconds":null,"rows":[]}}}|})
   with
   | Ok { oldest_age_seconds = None; rows = []; _ } -> ()
   | Ok _ | Error _ -> Alcotest.fail "an empty inventory decodes with no oldest age");
  (match
     Wire_keeper_waiting.decode_keeper_waiting_inventory
       (parse_json
          {|{"data":{"keeperWaitingInventory":{"keeperCount":1,"waitingKeeperCount":0,"rowCount":-1,"totalRowCount":0,"oldestAgeSeconds":null,"rows":[]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a negative row count must not decode");
  (match
     Wire_keeper_waiting.decode_keeper_waiting_inventory
       (parse_json
          {|{"data":{"keeperWaitingInventory":{"keeperCount":1,"waitingKeeperCount":1,"rowCount":1,"totalRowCount":1,"oldestAgeSeconds":null,
             "rows":[{"keeperName":"alpha","source":" ","waitingOn":"appr-1","what":"w","wakeProducer":"p","since":null,"dueAt":null,"nextAction":"n"}]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a blank source must not decode");
  (match
     Wire_keeper_waiting.decode_keeper_waiting_inventory
       (parse_json
          {|{"data":{"keeperWaitingInventory":{"keeperCount":1,"waitingKeeperCount":1,"rowCount":0,"totalRowCount":0}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a missing rows list must not read as an empty one");
  match
    Wire_keeper_waiting.decode_keeper_waiting_inventory
      (parse_json {|{"errors":[{"message":"caller is not authorized for this Keeper"}]}|})
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an answer with errors and no data must fail to decode"

let suites =
  [ ( "keeper_detail"
    , [ Alcotest.test_case "keeper_efficiency_wire" `Quick
            test_keeper_efficiency_wire
      ; Alcotest.test_case "Keeper memory facts, activity (8 kinds) & v19 health fleet codecs" `Quick
            test_keeper_memory_facts_activity_and_health_decoders
      ; Alcotest.test_case "Keeper waiting inventory wire" `Quick
            test_keeper_waiting_inventory_wire
      ; Alcotest.test_case "Keeper tool stats wire" `Quick
            test_keeper_tool_stats_wire
      ; Alcotest.test_case "Keeper turn records wire" `Quick
            test_keeper_turn_records_wire
      ; Alcotest.test_case "Keeper checkpoints wire" `Quick
            test_keeper_checkpoints_wire
      ; Alcotest.test_case "Keeper metrics wire" `Quick
            test_keeper_metrics_wire
      ] )
  ]
