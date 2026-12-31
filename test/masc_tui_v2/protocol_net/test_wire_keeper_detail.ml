open Masc_tui_core
open Masc_tui_protocol
open Test_protocol_net_fixture

let test_keeper_efficiency_wire () =
  let t0 = Clock.Mono.of_ns 5_000_000_000L in
  let make_row ~complete ~total ~keeper ~cache_read ~cache_hit ~paired_read =
    Printf.sprintf
      {|{"keeper":"%s","turns":2,"inputTokens":10000,"outputTokens":200,
         "cacheReadTokens":%s,"cacheCreationTokens":null,
         "cachePairedReadTokens":%d,"cachePairedInputTokens":1000,
         "cacheHitPct":%s,"costSubtotalUsd":0.2,"costComplete":%b,"manualRows":1,"rawOnlyTurns":0,"calls":2,
         "failed":1,"deferred":0,"toolTiming":{"measured":1,"missing":1,"invalid":0,
           "overflowed":false,"rowsComplete":true,"subtotalMs":0.0,"totalMs":%s}}|}
      keeper cache_read paired_read cache_hit complete total
  in
  let row_with_total = make_row ~complete:true ~paired_read:400 in
  let row = row_with_total ~total:"null" in
  let answer_with ~conflicts ~window_kind ~rows =
    parse_json
      (Printf.sprintf
         {|{"data":{"keeperEfficiency":{"month":"2026-10","windowKind":"%s",
            "generatedAt":1795254000.0,"daysCovered":31,"toolRowsRejected":0,"costRowsRejected":0,"costRowsConflicting":%d,
            "keepers":[%s]}}}|}
         window_kind conflicts (String.concat "," rows))
  in
  let answer = answer_with ~conflicts:0 in
  let decode_conflict ?(complete = false) conflicts =
    Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
      (answer_with ~conflicts ~window_kind:"MONTH_MTD"
        ~rows:[make_row ~paired_read:400 ~complete ~total:"null" ~keeper:"first" ~cache_read:"null" ~cache_hit:"null"])
  in
  List.iter (fun n ->
    ignore (expect_err "a conflict needs at least two automatic rows" (decode_conflict n) : string))
    [-1;1];
  ignore (expect_err "conflicts contradict complete prices" (decode_conflict ~complete:true 2) : string);
  let shared = expect_ok "two conflicting claims" (decode_conflict 2) in
  Alcotest.(check int) "distinct from unread rows" 2 shared.cost_rows_conflicting;
  (* A null cacheHitPct is an absent value, whatever the token counts say. *)
  let eff =
    expect_ok "decode a completed month"
      (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
         (answer ~window_kind:"MONTH_COMPLETE"
            ~rows:[ row ~keeper:"alpha" ~cache_read:"500" ~cache_hit:"null" ]))
  in
  Alcotest.(check bool) "MONTH_COMPLETE reads as Efficiency_month_complete" true
    (eff.window_kind = Some Wire_keeper_efficiency.Efficiency_month_complete);
  Alcotest.(check string) "month" "2026-10" eff.month;
  Alcotest.(check int) "days covered" 31 eff.days_covered;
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
      Alcotest.(check (option (float 0.))) "observed zero" (Some 0.) r.tool_timing.subtotal_ms;
      Alcotest.(check (option (float 0.))) "incomplete duration" None r.tool_timing.total_ms;
      Alcotest.(check int) "failed calls" 1 r.failed;
      Alcotest.(check int) "unlinked row is preserved" 1 r.manual_rows;
      Alcotest.(check bool) "cost complete" true r.cost_complete
  | _ -> Alcotest.fail "expected 1 keeper efficiency row");
  (* A reported percent and the in-progress month. *)
  let invalid =
    expect_ok "cache conflicts preserve other monthly measurements"
      (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
         (answer ~window_kind:"MONTH_MTD"
            ~rows:[make_row ~complete:true ~total:"null" ~paired_read:1001
              ~keeper:"alpha" ~cache_read:"2000" ~cache_hit:"100.0"]))
  in
  let rejected = List.hd invalid.keepers in
  Alcotest.(check (option (float 0.))) "an invalid pair cannot claim 100 percent"
    None (Observed.to_option rejected.cache_hit_pct);
  Alcotest.(check (option int)) "an invalid pair cannot reach the group"
    None rejected.cache_paired_input_tokens;
  let mtd =
    expect_ok "decode an in-progress month"
      (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
         (answer ~window_kind:"MONTH_MTD"
            ~rows:
              [ row ~keeper:"alpha" ~cache_read:"null" ~cache_hit:"100.0"
              ; make_row ~complete:true ~total:"null" ~paired_read:0
                  ~keeper:"beta" ~cache_read:"0" ~cache_hit:"0.0" ]))
  in
  Alcotest.(check bool) "MONTH_MTD reads as Efficiency_month_mtd" true
    (mtd.window_kind = Some Wire_keeper_efficiency.Efficiency_month_mtd);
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
      Alcotest.(check (option (float 0.01))) "the pair supplies the denominator"
        (Some 40.) (Observed.to_option a.cache_hit_pct);
      Alcotest.(check (option (float 0.01))) "a zero percent is a value"
        (Some 0.0) (Observed.to_option b.cache_hit_pct)
  | _ -> Alcotest.fail "expected 2 keeper efficiency rows");
  ignore
    (expect_err "a subtotal cannot satisfy missing durations"
       (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
          (answer ~window_kind:"MONTH_MTD"
            ~rows:[row_with_total ~total:"0.0" ~keeper:"alpha" ~cache_read:"1" ~cache_hit:"null"]))
      : string);
  (* What the server does not say is refused. *)
  ignore
    (expect_err "an unknown window kind is refused"
       (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
          (answer ~window_kind:"QUARTER_TO_DATE" ~rows:[]))
      : string);
  ignore
    (expect_err "a blank keeper is refused"
       (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
          (answer ~window_kind:"MONTH_MTD"
             ~rows:[ row ~keeper:"  " ~cache_read:"1" ~cache_hit:"null" ]))
      : string);
  ignore
    (expect_err "a negative count is refused"
       (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
          (parse_json
             {|{"data":{"keeperEfficiency":{"month":"2026-10","windowKind":"MONTH_MTD",
                "generatedAt":1.0,"daysCovered":-1,"toolRowsRejected":0,"costRowsRejected":0,"costRowsConflicting":0,
                "keepers":[]}}}|}))
      : string);
  ignore
    (expect_err "a GraphQL error is refused"
       (Wire_keeper_efficiency.decode_efficiency_month ~observed_at:t0
          (parse_json {|{"data":null,"errors":[{"message":"forbidden"}]}|}))
      : string)

let test_keeper_memory_facts_and_activity_decoders () =
  (* 1. Endpoint builders *)
  Alcotest.(check string) "memory-facts path"
    "/api/v1/keepers/e-masc-leader/memory-facts"
    (Wire_keeper_memory.keeper_memory_facts_path ~keeper:"e-masc-leader");
  let activity_path =
    Wire_keeper_memory.keeper_memory_activity_path ~keeper:"e-masc-leader" ()
  in
  Alcotest.(check bool) "memory-activity path uses GraphQL" true
    (String.starts_with ~prefix:"/graphql?query=" activity_path);
  Alcotest.(check string) "memory-activity path matches query builder"
    (Keeper_memory_activity_graphql_query.get_path ~keeper:"e-masc-leader"
       ~limit:(Some 50))
    activity_path;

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

  (* 3. decode_keeper_memory_activity: all 8 closed kinds + GraphQL unions + shape rejections *)
  let act_envelope ~returned ~undecodable_lines ~events_json =
    parse_json
      (Printf.sprintf
         {|{
           "data": {
             "keeperMemoryJournal": {
               "__typename": "KeeperMemoryJournalSnapshot",
               "keeper": "alpha",
               "returned": %d,
               "undecodableLines": %d,
               "activity": {
                 "notes": ["oldest lines truncated"],
                 "events": [%s]
               }
             }
           }
         }|}
         returned undecodable_lines events_json)
  in
  let act_json =
    act_envelope ~returned:8 ~undecodable_lines:1
      ~events_json:
        {|
          {"identity":"e1","recordedAt":1795252001.0,"revision":1,"kind":"CREATED","before":[],"after":[{"memoryId":"f1","claim":"c1"}],"reason":null},
          {"identity":"e2","recordedAt":1795252002.0,"revision":2,"kind":"REOBSERVED","before":[{"memoryId":"f1","claim":"c1"}],"after":[{"memoryId":"f1","claim":"c1"}],"reason":null},
          {"identity":"e3","recordedAt":1795252003.0,"revision":3,"kind":"REVISED","before":[{"memoryId":"f1","claim":"c1"}],"after":[{"memoryId":"f2","claim":"c2"}],"reason":"refined"},
          {"identity":"e4","recordedAt":1795252004.0,"revision":4,"kind":"ABSORBED","before":[{"memoryId":"f2","claim":"c2"}],"after":[{"memoryId":"f3","claim":"c3"}],"reason":"merged"},
          {"identity":"e5","recordedAt":1795252005.0,"revision":5,"kind":"RETRACTED","before":[{"memoryId":"f3","claim":"c3"}],"after":[],"reason":"superseded"},
          {"identity":"e6","recordedAt":1795252006.0,"revision":6,"kind":"REMOVED","before":[{"memoryId":"f4","claim":"c4"}],"after":[],"reason":null},
          {"identity":"e7","recordedAt":1795252007.0,"revision":7,"kind":"INVALIDATED","before":[{"memoryId":"f5","claim":"c5"}],"after":[],"reason":"missing premise"},
          {"identity":"e8","recordedAt":1795252008.0,"revision":8,"kind":"RELATION_UNAVAILABLE","before":[{"memoryId":"f6","claim":"c6"}],"after":[],"reason":"legacy log missing link"}
        |}
  in
  let act =
    match
      expect_ok "memory activity 8 kinds"
        (Wire_keeper_memory.decode_keeper_memory_activity act_json)
    with
    | Wire_keeper_memory.Memory_activity_ready act -> act
    | Wire_keeper_memory.Memory_activity_read_error err ->
        Alcotest.fail ("unexpected activity read error: " ^ err)
  in
  Alcotest.(check int) "8 events decoded" 8 (List.length act.events);
  Alcotest.(check int) "journal_lines" 8 act.journal_lines;
  Alcotest.(check int) "undecodable_lines" 1 act.undecodable_lines;
  Alcotest.(check bool) "kind 0 created" true
    (Wire_keeper_memory.equal_memory_activity_kind (List.nth act.events 0).kind
       Wire_keeper_memory.Activity_created);
  Alcotest.(check bool) "kind 7 relation_unavailable" true
    (Wire_keeper_memory.equal_memory_activity_kind (List.nth act.events 7).kind
       Wire_keeper_memory.Activity_relation_unavailable);
  ignore
    (expect_err "reject unknown activity kind"
       (Wire_keeper_memory.decode_keeper_memory_activity ~limit:10
          (act_envelope ~returned:1 ~undecodable_lines:0
             ~events_json:
               {|{"identity":"x","recordedAt":1.0,"revision":1,"kind":"TELEPORTED","before":[],"after":[{"memoryId":"f1","claim":"c1"}],"reason":null}|}))
      : string);
  ignore
    (expect_err "reject created with non-empty before"
       (Wire_keeper_memory.decode_keeper_memory_activity ~limit:10
          (act_envelope ~returned:1 ~undecodable_lines:0
             ~events_json:
               {|{"identity":"x","recordedAt":1.0,"revision":1,"kind":"CREATED","before":[{"memoryId":"f0","claim":"old"}],"after":[{"memoryId":"f1","claim":"c1"}],"reason":null}|}))
      : string);
  ignore
    (expect_err "reject removed with null claim"
       (Wire_keeper_memory.decode_keeper_memory_activity ~limit:10
          (act_envelope ~returned:1 ~undecodable_lines:0
             ~events_json:
               {|{"identity":"x","recordedAt":1.0,"revision":1,"kind":"REMOVED","before":[{"memoryId":"f0","claim":null}],"after":[],"reason":null}|}))
      : string);
  ignore
    (expect_err "reject relation_unavailable with empty before"
       (Wire_keeper_memory.decode_keeper_memory_activity ~limit:10
          (act_envelope ~returned:1 ~undecodable_lines:0
             ~events_json:
               {|{"identity":"x","recordedAt":1.0,"revision":1,"kind":"RELATION_UNAVAILABLE","before":[],"after":[{"memoryId":"f1","claim":"c1"}],"reason":"missing link"}|}))
      : string);
  ignore
    (expect_err "reject activity event missing reason field"
       (Wire_keeper_memory.decode_keeper_memory_activity ~limit:10
          (act_envelope ~returned:1 ~undecodable_lines:0
             ~events_json:
               {|{"identity":"x","recordedAt":1.0,"revision":1,"kind":"CREATED","before":[],"after":[{"memoryId":"f1","claim":"c1"}]}|}))
      : string);
  ignore
    (expect_err "reject activity event with negative recordedAt"
       (Wire_keeper_memory.decode_keeper_memory_activity ~limit:10
          (act_envelope ~returned:1 ~undecodable_lines:0
             ~events_json:
               {|{"identity":"x","recordedAt":-5.0,"revision":1,"kind":"CREATED","before":[],"after":[{"memoryId":"f1","claim":"c1"}],"reason":null}|}))
      : string);
  ignore
    (expect_err "reject duplicate activity identities"
       (Wire_keeper_memory.decode_keeper_memory_activity ~limit:10
          (act_envelope ~returned:2 ~undecodable_lines:0
             ~events_json:
               {|{"identity":"dup","recordedAt":1.0,"revision":1,"kind":"CREATED","before":[],"after":[{"memoryId":"f1","claim":"c1"}],"reason":null},{"identity":"dup","recordedAt":2.0,"revision":2,"kind":"CREATED","before":[],"after":[{"memoryId":"f2","claim":"c2"}],"reason":null}|}))
      : string);
  ignore
    (expect_err "reject returned exceeding limit"
       (Wire_keeper_memory.decode_keeper_memory_activity ~limit:1
          (act_envelope ~returned:2 ~undecodable_lines:0 ~events_json:""))
      : string);
  ignore
    (expect_err "reject missing activity section"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"data":{"keeperMemoryJournal":{"__typename":"KeeperMemoryJournalSnapshot","keeper":"alpha","returned":0,"undecodableLines":0,"activity":null}}}|}))
      : string);
  Alcotest.(check bool) "KeeperMemoryJournalReadError decodes as typed read error" true
    (Wire_keeper_memory.decode_keeper_memory_activity
       (parse_json
          {|{"data":{"keeperMemoryJournal":{"__typename":"KeeperMemoryJournalReadError","keeper":"alpha","readError":"disk unreadable"}}}|})
     = Ok (Wire_keeper_memory.Memory_activity_read_error "disk unreadable"));
  ignore
    (expect_err "reject GraphQL error envelope"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json {|{"data":null,"errors":[{"message":"forbidden"}]}|}))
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
               "tools":[{"name":"masc_board_post","callCount":10,"successCount":6,"failureCount":1,"avgDurationMs":42,"p95DurationMs":110,"maxDurationMs":200,"lastUsedAt":"2026-11-23T05:00:00Z"}],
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
          ; success_count = 6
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
          {|{"data":{"keeperToolStats":{"keeper":"alpha","windowHours":1,"totalEntries":1,"health":"fresh","staleReason":null,
             "tools":[{"name":"send","callCount":1,"successCount":1,"failureCount":1,"avgDurationMs":0,"p95DurationMs":0,"maxDurationMs":0,"lastUsedAt":"2026-11-23T05:00:00Z"}],"timeline":[]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "more settlements than calls");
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

let test_keeper_turn_diagnostics_wire () =
  let keeper = "alpha" in
  let turn_ref = "trace-1#7" in
  List.iter
    (fun (label, path) ->
      Alcotest.(check bool) (label ^ " uses /graphql?query=") true
        (String.starts_with ~prefix:"/graphql?query=" path);
      Alcotest.(check bool) (label ^ " fits 7500B URL budget") true
        (String.length path <= 7500))
    [ ( "keeper_turn_transcript_path"
      , Wire_turn_records.keeper_turn_transcript_path ~keeper ~turn_ref )
    ; ( "keeper_cache_outcome_path"
      , Wire_turn_records.keeper_cache_outcome_path ~keeper ~turn_ref )
    ; ( "keeper_provider_input_path"
      , Wire_turn_records.keeper_provider_input_path ~keeper ~turn_ref )
    ; ( "keeper_provider_input_part_path"
      , Wire_turn_records.keeper_provider_input_part_path ~keeper ~turn_ref
          ~index:2 )
    ];
  (* 1. Turn transcript ready + unavailable + mismatch *)
  let tr_ready =
    parse_json
      {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#7","turnTranscript":{"__typename":"KeeperTurnTranscriptReady","found":true,"user":[{"role":"USER","content":"hi","ts":1781200000.0}],"assistant":[{"role":"ASSISTANT","content":"hello","ts":1781200001.0}]}}}}|}
  in
  (match
     expect_ok "decode_turn_transcript_read ready"
       (Wire_turn_records.decode_turn_transcript_read ~keeper ~turn_ref tr_ready)
   with
   | Wire_turn_records.Turn_transcript_ready tr ->
       Alcotest.(check bool) "found" true tr.found;
       Alcotest.(check int) "1 user" 1 (List.length tr.user);
       Alcotest.(check string) "user role" "user" (List.hd tr.user).role;
       Alcotest.(check int) "1 assistant" 1 (List.length tr.assistant);
       Alcotest.(check string) "assistant role" "assistant"
         (List.hd tr.assistant).role
   | Wire_turn_records.Turn_transcript_unavailable detail ->
       Alcotest.fail ("unexpected unavailable: " ^ detail));
  let tr_unavail =
    parse_json
      {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#7","turnTranscript":{"__typename":"KeeperTurnTranscriptUnavailable","detail":"disk busy"}}}}|}
  in
  (match
     expect_ok "decode_turn_transcript_read unavailable"
       (Wire_turn_records.decode_turn_transcript_read ~keeper ~turn_ref
          tr_unavail)
   with
   | Wire_turn_records.Turn_transcript_unavailable detail ->
       Alcotest.(check string) "unavailable detail" "disk busy" detail
   | Wire_turn_records.Turn_transcript_ready _ ->
       Alcotest.fail "expected unavailable");
  ignore
    (expect_err "turn transcript rejects found/rows contradiction"
       (Wire_turn_records.decode_turn_transcript_read ~keeper ~turn_ref
          (parse_json
             {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#7","turnTranscript":{"__typename":"KeeperTurnTranscriptReady","found":true,"user":[],"assistant":[]}}}}|}))
      : string);
  ignore
    (expect_err "turn transcript rejects wrong keeper envelope"
       (Wire_turn_records.decode_turn_transcript_read ~keeper:"beta" ~turn_ref
          tr_ready)
      : string);
  (* 2. Cache outcome ready + error codes *)
  let reading_payload =
    {|{"schema":"masc.keeper-cache-outcome.v1","keeper":"alpha","turn_ref":"trace-1#7","unattributed_rows":0,"outcome":{"kind":"turn_not_in_ledger"}}|}
  in
  let co_ready =
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "keeperTurnDiagnostics"
              , `Assoc
                  [ ("keeper", `String keeper)
                  ; ("turnRef", `String turn_ref)
                  ; ( "cacheOutcome"
                    , `Assoc
                        [ ("__typename", `String "KeeperCacheOutcomeReady")
                        ; ("readingJson", `String reading_payload)
                        ] )
                  ] )
            ] )
      ]
  in
  (match
     expect_ok "decode_cache_outcome_read ready"
       (Wire_turn_records.decode_cache_outcome_read ~keeper ~turn_ref co_ready)
   with
   | Wire_turn_records.Cache_outcome_ready reading ->
       Alcotest.(check string) "reading keeper" keeper reading.keeper
   | Wire_turn_records.Cache_outcome_error { message; _ } ->
       Alcotest.fail ("unexpected cache outcome error: " ^ message));
  (match
     expect_ok "decode_cache_outcome_read UNKNOWN_KEEPER"
       (Wire_turn_records.decode_cache_outcome_read ~keeper ~turn_ref
          (parse_json
             {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#7","cacheOutcome":{"__typename":"KeeperCacheOutcomeError","code":"UNKNOWN_KEEPER","message":"unknown keeper: alpha"}}}}|}
          ))
   with
   | Wire_turn_records.Cache_outcome_error
       { code = Wire_turn_records.Cache_outcome_unknown_keeper; _ } ->
       ()
   | Wire_turn_records.Cache_outcome_ready _
   | Wire_turn_records.Cache_outcome_error _ ->
       Alcotest.fail "expected Cache_outcome_unknown_keeper");
  (* 3. Provider input manifest ready + not_found + unavailable *)
  let text = "exact prompt" in
  let sha = Agent_core_sha256.to_hex (Agent_core_sha256.digest_string text) in
  let manifest_payload =
    Printf.sprintf
      {|{"schema":"masc.provider-input-manifest.v1","keeper":"alpha","trace_id":"trace-1","absolute_turn":7,"turn_ref":"trace-1#7","runtime_profile":"local","captured_at":1781200000.0,"parts":[{"index":0,"kind":"system_prompt","bytes":%d,"sha256":"%s"}]}|}
      (String.length text) sha
  in
  let pim_ready =
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "keeperTurnDiagnostics"
              , `Assoc
                  [ ("keeper", `String keeper)
                  ; ("turnRef", `String turn_ref)
                  ; ( "providerInputManifest"
                    , `Assoc
                        [ ( "__typename"
                          , `String "KeeperProviderInputManifestReady" )
                        ; ("manifestJson", `String manifest_payload)
                        ] )
                  ] )
            ] )
      ]
  in
  (match
     expect_ok "decode_provider_input_manifest_read ready"
       (Wire_turn_records.decode_provider_input_manifest_read ~keeper ~turn_ref
          pim_ready)
   with
   | Wire_turn_records.Provider_input_manifest_ready mf ->
       Alcotest.(check int) "1 manifest part" 1 (List.length mf.parts)
   | Wire_turn_records.Provider_input_manifest_not_found _
   | Wire_turn_records.Provider_input_manifest_unavailable _ ->
       Alcotest.fail "expected manifest ready");
  (match
     expect_ok "decode_provider_input_manifest_read not_found"
       (Wire_turn_records.decode_provider_input_manifest_read ~keeper ~turn_ref
          (parse_json
             {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#7","providerInputManifest":{"__typename":"KeeperProviderInputManifestNotFound","notFoundDetail":"absent"}}}}|}
          ))
   with
   | Wire_turn_records.Provider_input_manifest_not_found detail ->
       Alcotest.(check string) "notFoundDetail" "absent" detail
   | Wire_turn_records.Provider_input_manifest_ready _
   | Wire_turn_records.Provider_input_manifest_unavailable _ ->
       Alcotest.fail "expected manifest not_found");
  (* 4. Provider input part ready + invalid_index + not_found + unavailable *)
  let part_payload =
    Printf.sprintf
      {|{"schema":"masc.provider-input-part.v1","keeper":"alpha","turn_ref":"trace-1#7","part":{"index":0,"kind":"system_prompt","bytes":%d,"sha256":"%s"},"text":"%s"}|}
      (String.length text) sha text
  in
  let pip_ready =
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "keeperTurnDiagnostics"
              , `Assoc
                  [ ("keeper", `String keeper)
                  ; ("turnRef", `String turn_ref)
                  ; ( "providerInputPart"
                    , `Assoc
                        [ ( "__typename"
                          , `String "KeeperProviderInputPartReady" )
                        ; ("partJson", `String part_payload)
                        ] )
                  ] )
            ] )
      ]
  in
  (match
     expect_ok "decode_provider_input_part_read ready"
       (Wire_turn_records.decode_provider_input_part_read ~keeper ~turn_ref
          pip_ready)
   with
   | Wire_turn_records.Provider_input_part_ready pc ->
       Alcotest.(check string) "part text" text pc.text
   | Wire_turn_records.Provider_input_part_invalid_index _
   | Wire_turn_records.Provider_input_part_not_found _
   | Wire_turn_records.Provider_input_part_unavailable _ ->
       Alcotest.fail "expected part ready");
  match
    expect_ok "decode_provider_input_part_read invalid_index"
      (Wire_turn_records.decode_provider_input_part_read ~keeper ~turn_ref
         (parse_json
            {|{"data":{"keeperTurnDiagnostics":{"keeper":"alpha","turnRef":"trace-1#7","providerInputPart":{"__typename":"KeeperProviderInputPartInvalidIndex","invalidDetail":"invalid index: -1"}}}}|}
         ))
  with
  | Wire_turn_records.Provider_input_part_invalid_index detail ->
      Alcotest.(check string) "invalidDetail" "invalid index: -1" detail
  | Wire_turn_records.Provider_input_part_ready _
  | Wire_turn_records.Provider_input_part_not_found _
  | Wire_turn_records.Provider_input_part_unavailable _ ->
      Alcotest.fail "expected part invalid_index"

let suites =
  [ ( "keeper_detail"
    , [ Alcotest.test_case "keeper_efficiency_wire" `Quick
            test_keeper_efficiency_wire
      ; Alcotest.test_case "Keeper memory facts & activity (8 kinds) codecs" `Quick
            test_keeper_memory_facts_and_activity_decoders
      ; Alcotest.test_case "Keeper waiting inventory wire" `Quick
            test_keeper_waiting_inventory_wire
      ; Alcotest.test_case "Keeper tool stats wire" `Quick
            test_keeper_tool_stats_wire
      ; Alcotest.test_case "Keeper turn records wire" `Quick
            test_keeper_turn_records_wire
      ; Alcotest.test_case "Keeper turn diagnostics GraphQL wire" `Quick
            test_keeper_turn_diagnostics_wire
      ; Alcotest.test_case "Keeper checkpoints wire" `Quick
            test_keeper_checkpoints_wire
      ; Alcotest.test_case "Keeper metrics wire" `Quick
            test_keeper_metrics_wire
      ] )
  ]
