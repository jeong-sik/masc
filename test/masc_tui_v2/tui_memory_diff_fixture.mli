(** What changed in memory, as the TUI holds it once the answer is read. A test
    names the values it looks at; the rest are empty. *)

open Masc_tui_protocol

val range :
  ?end_total:int ->
  ?from_rev:int ->
  ?to_rev:int ->
  ?from_unix:float ->
  ?to_unix:float ->
  unit ->
  Wire_memory_diff.memory_diff_range

val heat :
  ?warm:int ->
  ?cold:int ->
  ?never_retrieved:int ->
  total_events:int ->
  int ->
  Wire_memory_diff.retrieval_heat_summary
(** Takes the number of hot facts last. *)

val fact :
  ?category:string ->
  ?first_seen_unix:float ->
  ?retrieval:Wire_memory_diff.fact_retrieval ->
  id:string ->
  string ->
  Wire_memory_diff.memory_fact_entry

val retraction :
  ?category:string ->
  ?at_rev:int ->
  ?removed_by:Wire_memory_diff.removal_source ->
  ?drop_reason:string ->
  ?missing_premise_ids:string list ->
  id:string ->
  string ->
  Wire_memory_diff.memory_retracted_fact

val keeper_diff :
  ?range:Wire_memory_diff.memory_diff_range ->
  ?retrieval_heat:Wire_memory_diff.retrieval_heat_summary ->
  ?total_facts_now:int ->
  ?partial_history:Wire_memory_diff.partial_history ->
  ?revisions:Wire_memory_diff.memory_revision_tick list ->
  ?writer_status:Wire_memory_diff.keeper_writer_status ->
  Wire_memory_diff.keeper_change list ->
  Wire_memory_diff.memory_diff

val claim_change :
  ?actor:string ->
  ?at_unix:float option ->
  ?before_text:string ->
  seq:int ->
  kind:Wire_memory_diff.claim_change_kind ->
  id:string ->
  string ->
  Wire_memory_diff.world_claim_change

val world_diff :
  ?range:Wire_memory_diff.memory_diff_range ->
  ?retrieval_heat:Wire_memory_diff.retrieval_heat_summary ->
  ?total_claims_now:int ->
  Wire_memory_diff.world_change list ->
  Wire_memory_diff.memory_diff
