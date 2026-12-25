open Masc_tui_protocol

(* 2026-11-22 10:00 UTC. *)
let some_time = 1795341600.0

let range ?end_total ?from_rev ?to_rev ?from_unix ?to_unix () :
    Wire_memory_diff.memory_diff_range =
  { end_total; from_rev; to_rev; from_unix; to_unix }

let heat ?(warm = 0) ?(cold = 0) ?(never_retrieved = 0) ~total_events hot :
    Wire_memory_diff.retrieval_heat_summary =
  { hot; warm; cold; never_retrieved; total_events }

let fact ?(category = "fact") ?(first_seen_unix = some_time) ?retrieval ~id text :
    Wire_memory_diff.memory_fact_entry =
  { memory_id = id; category; origin = Origin_authored; text; first_seen_unix; retrieval }

let retraction ?(category = "fact") ?at_rev ?removed_by ?drop_reason
    ?missing_premise_ids ~id text : Wire_memory_diff.memory_retracted_fact =
  { memory_id = id; category; text; at_rev; at_unix = some_time; removed_by; drop_reason;
    missing_premise_ids }

let no_range = range ()

let keeper_diff ?(range = no_range) ?retrieval_heat ?(total_facts_now = 0)
    ?partial_history ?(revisions = [])
    ?(writer_status = Wire_memory_diff.Keeper_writer_none_in_process) changes :
    Wire_memory_diff.memory_diff =
  { range; retrieval_heat;
    body =
      Keeper_diff
        { total_facts_now; partial_history; revisions; changes; writer_status } }

let claim_change ?(actor = "alpha") ?(at_unix = Some some_time) ?before_text ~seq ~kind
    ~id text : Wire_memory_diff.world_claim_change =
  { seq; at_unix; kind; claim_id = id; actor; summary = text; text; before_text }

let world_diff ?(range = no_range) ?retrieval_heat ?(total_claims_now = 0) changes :
    Wire_memory_diff.memory_diff =
  { range; retrieval_heat;
    body =
      World_diff
        { total_claims_now; missing_evidence = 0; retained_from_seq = None; changes } }
