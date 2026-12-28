open Result.Syntax

let memory_diff_path ~keeper ~window ~from_rev ~to_rev =
  match keeper with
  | Some keeper ->
      Keeper_memory_diff_graphql_query.get_path ~keeper ~window ~from_rev ~to_rev
  | None -> World_memory_diff_graphql_query.get_path ~window ~from_rev ~to_rev

type memory_diff_range = World_memory_graphql_t.memory_diff_range = {
  end_total : int option;
  from_rev : int option;
  to_rev : int option;
  from_unix : float option;
  to_unix : float option;
}

type retrieval_heat_summary = World_memory_graphql_t.retrieval_heat_summary = {
  hot : int;
  warm : int;
  cold : int;
  never_retrieved : int;
  total_events : int;
}

type memory_heat = World_memory_graphql_t.memory_heat =
  | Heat_hot
  | Heat_warm
  | Heat_cold
  | Heat_never_retrieved

type fact_retrieval = World_memory_graphql_t.fact_retrieval = {
  retrieval_count : int;
  heat : memory_heat;
}

type fact_origin = World_memory_graphql_t.fact_origin =
  | Origin_authored
  | Origin_injected

let fact_origin_to_string = function
  | Origin_authored -> "authored"
  | Origin_injected -> "injected"

type memory_fact_entry = World_memory_graphql_t.memory_fact_entry = {
  memory_id : string;
  category : string;
  origin : fact_origin;
  text : string;
  first_seen_unix : float;
  retrieval : fact_retrieval option;
}

type memory_added_fact = World_memory_graphql_t.memory_added_fact = {
  fact : memory_fact_entry;
}

type modification_relation = World_memory_graphql_t.modification_relation =
  | Revision
  | Program_revision
  | Program_absorption

type successor_body_source = World_memory_graphql_t.successor_body_source =
  | Same_commit
  | Held_before
  | Current_snapshot
  | Archived_fact

type memory_updated_fact = World_memory_graphql_t.memory_updated_fact = {
  relation : modification_relation;
  at_rev : int option;
  at_unix : float;
  before : memory_fact_entry;
  after : memory_fact_entry;
  after_source : successor_body_source;
}

type removal_source = World_memory_graphql_t.removal_source =
  | Removed_by_librarian
  | Removed_by_explicit_write
  | Removed_by_explicit_retract

let removal_source_to_string = function
  | Removed_by_librarian -> "librarian"
  | Removed_by_explicit_write -> "explicit_write"
  | Removed_by_explicit_retract -> "explicit_retract"

type memory_retracted_fact = World_memory_graphql_t.memory_retracted_fact = {
  memory_id : string;
  category : string;
  text : string;
  at_rev : int option;
  at_unix : float;
  removed_by : removal_source option;
  drop_reason : string option;
  missing_premise_ids : string list option;
}

type keeper_change = World_memory_graphql_t.keeper_change =
  | Fact_added of memory_added_fact
  | Fact_updated of memory_updated_fact
  | Fact_retracted of memory_retracted_fact

type memory_revision_tick = World_memory_graphql_t.memory_revision_tick = {
  rev : int;
  at_unix : float;
  added : int;
  removed : int;
}

type history_limit = World_memory_graphql_t.history_limit =
  | Live_rows
  | Live_bytes
  | Archive_rows
  | Archive_bytes
  | Result_rows
  | Result_bytes

type sequence_gap = World_memory_graphql_t.sequence_gap = {
  first : int;
  last : int;
}

type partial_history = World_memory_graphql_t.partial_history = {
  folded_through_seq : int option;
  limit_causes : history_limit list;
  archive_inconsistent : bool;
  conflicting_sequences : int;
  missing_sequences : sequence_gap list;
  unreadable_lines : int;
  unplaced_changes : int;
  unresolved_successors : int;
  snapshot_ahead : bool;
  snapshot_behind : bool;
}

type keeper_writer_status =
  | Keeper_writer_none_in_process
  | Keeper_writer_none
  | Keeper_writer_active of Wire_world_memory.librarian_writer_row

type claim_change_kind = World_memory_graphql_t.claim_change_kind =
  | Claim_added
  | Claim_updated
  | Claim_retracted

type world_claim_change = World_memory_graphql_t.world_claim_change = {
  seq : int;
  at_unix : float option;
  kind : claim_change_kind;
  claim_id : string;
  actor : string;
  summary : string;
  text : string;
  before_text : string option;
}

type world_other_change = World_memory_graphql_t.world_other_change = {
  seq : int;
  at_unix : float option;
}

type world_change = World_memory_graphql_t.world_change =
  | Claim_changed of world_claim_change
  | Edge_added of world_other_change
  | Index_updated of world_other_change

let world_claim_changes changes =
  List.filter_map
    (function
      | Claim_changed change -> Some change
      | Edge_added _ | Index_updated _ -> None)
    changes

type memory_diff_body =
  | Keeper_diff of {
      total_facts_now : int;
      partial_history : partial_history option;
      revisions : memory_revision_tick list;
      changes : keeper_change list;
      writer_status : keeper_writer_status;
    }
  | World_diff of {
      total_claims_now : int;
      missing_evidence : int;
      retained_from_seq : int option;
      changes : world_change list;
    }

type memory_diff = {
  range : memory_diff_range;
  retrieval_heat : retrieval_heat_summary option;
  body : memory_diff_body;
}

type memory_diff_read =
  | Memory_diff_ready of memory_diff
  | Memory_diff_unavailable of { detail : string }

(* The [data] of an answer to the root field [field], as [read] takes it. *)
let read_answer ~field ~read json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  try Ok (read (Yojson.Safe.to_string data)) with
  | Atdgen_runtime.Oj_run.Error msg ->
      Error (field ^ " GraphQL decode failed: " ^ msg)
  | Yojson.Json_error msg -> Error (field ^ " GraphQL JSON error: " ^ msg)

let keeper_writer_status : World_memory_graphql_t.writer_status -> _ = function
  | KeeperMemoryWriterAbsence { absence_reason = None_in_process } ->
      Ok Keeper_writer_none_in_process
  | KeeperMemoryWriterAbsence { absence_reason = Keeper_not_registered } ->
      Ok Keeper_writer_none
  | WorldMemoryWriter writer ->
      Result.map
        (fun row -> Keeper_writer_active row)
        (Wire_world_memory.decode_world_memory_writer writer)

let decode_keeper_memory_diff json =
  let* (root : World_memory_graphql_t.keeper_memory_diff_query_root) =
    read_answer ~field:"keeperMemoryDiff"
      ~read:World_memory_graphql_j.keeper_memory_diff_query_root_of_string json
  in
  match root.keeper_memory_diff with
  | KeeperMemoryDiffUnavailable { detail } -> Ok (Memory_diff_unavailable { detail })
  | KeeperMemoryDiff
      {
        range;
        total_facts_now;
        retrieval_heat;
        partial_history;
        revisions;
        changes;
        writer_status;
      } ->
      let* writer_status = keeper_writer_status writer_status in
      Ok
        (Memory_diff_ready
           {
             range;
             retrieval_heat;
             body =
               Keeper_diff
                 { total_facts_now; partial_history; revisions; changes; writer_status };
           })

let decode_world_memory_diff json =
  let* (root : World_memory_graphql_t.world_memory_diff_query_root) =
    read_answer ~field:"worldMemoryDiff"
      ~read:World_memory_graphql_j.world_memory_diff_query_root_of_string json
  in
  match root.world_memory_diff with
  | WorldMemoryDiffUnavailable { detail } -> Ok (Memory_diff_unavailable { detail })
  | WorldMemoryDiff
      {
        range;
        total_claims_now;
        retrieval_heat;
        missing_evidence;
        retained_from_seq;
        changes;
      } ->
      Ok
        (Memory_diff_ready
           {
             range;
             retrieval_heat;
             body =
               World_diff
                 { total_claims_now; missing_evidence; retained_from_seq; changes };
           })
