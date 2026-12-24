open Result.Syntax
open Json_decode_fields
open Wire_common

let memory_diff_path ~keeper ?window ?from_rev ?to_rev () =
  let params =
    (match keeper with
    | None -> [ "scope=world" ]
    | Some k -> [ "scope=keeper"; "keeper=" ^ percent_encode k ])
    @ (match window with
      | None -> []
      | Some w -> [ "window=" ^ percent_encode w ])
    @ (match from_rev with
      | None -> []
      | Some r -> [ Printf.sprintf "from_rev=%d" r ])
    @
    match to_rev with
    | None -> []
    | Some r -> [ Printf.sprintf "to_rev=%d" r ]
  in
  "/api/v1/memory/diff?" ^ String.concat "&" params

type memory_scope =
  | Scope_world
  | Scope_keeper of string

type memory_diff_range = {
  window : string option;
  end_total : int option;
  from_rev : int option;
  to_rev : int option;
  from_unix : float option;
  to_unix : float option;
}

type retrieval_heat_summary = {
  hot : int;
  warm : int;
  cold : int;
  never_retrieved : int;
  total_events : int;
  unreadable_event_lines : int;
}

type memory_heat =
  | Heat_hot
  | Heat_warm
  | Heat_cold
  | Heat_never_retrieved

type fact_retrieval = {
  retrieval_count : int;
  last_retrieved_at_unix : float option;
  heat : memory_heat;
}

type modification_relation =
  | Revision
  | Program_revision
  | Program_absorption

type memory_revision_tick = {
  rev : int;
  at_unix : float;
  source : string;
  added : int;
  removed : int;
  invalidated : int;
}

type memory_fact_entry = {
  event_order : int option;
  added_at_rev : int option;
  memory_id : string;
  category : string;
  origin : string;
  text : string;
  first_seen_unix : float;
  last_seen_unix : float option;
  retrieval : fact_retrieval option;
}

type successor_body_source = Same_commit | Held_before | Current_snapshot | Archived_fact

type memory_updated_fact = {
  event_order : int option;
  relation : modification_relation;
  at_rev : int option;
  at_unix : float option;
  before : memory_fact_entry;
  after : memory_fact_entry;
  after_source : successor_body_source option;
}

type memory_retracted_fact = {
  event_order : int option;
  memory_id : string;
  category : string;
  text : string;
  removed_at_rev : int option;
  at_unix : float option;
  removed_by : string option;
  drop_reason : string option;
}

type memory_invalidated_fact = {
  event_order : int option;
  memory_id : string;
  text : string;
  at_rev : int option;
  at_unix : float option;
  missing_premise_ids : string list;
}

type history_limit = Live_rows | Live_bytes | Archive_rows | Archive_bytes | Result_rows | Result_bytes

type folded_history =
  { through_seq : int; min_revision : int; max_revision : int; min_at : float; max_at : float }

type keeper_history_coverage =
  | Complete_history
  | Complete_with_retention of folded_history
  | Partial_history of
      { missing_sequences : (int * int) list
      ; unsequenced_in_window : int
      ; unplaced_in_revision_range : int
      ; folded_detail : folded_history option
      ; retention_applies : bool
      ; input_limited : bool
      ; output_limited : bool
      ; limit_causes : history_limit list
      ; conflicting_sequences : int
      ; unreadable_lines : int
      ; unresolved_successors : int
      ; snapshot_ahead : bool
      ; snapshot_behind : bool
      }

type keeper_diff_counts = {
  total_facts_now : int;
  added : int;
  updated : int;
  retracted : int;
  invalidated : int;
  journal_failures_in_window : int;
  journal_quarantines_in_window : int;
  undecodable_journal_lines : int;
  history_coverage : keeper_history_coverage option;
}

type keeper_writer_status =
  | Keeper_writer_none_in_process
  | Keeper_writer_none
  | Keeper_writer_active of {
      state : Wire_world_memory.writer_state;
      available_act_tokens : string list;
      snapshot_file : Wire_world_memory.snapshot_file_status option;
    }

type world_diff_counts = {
  total_claims_now : int;
  added : int;
  updated : int;
  retracted : int;
  incomplete_batches : int;
  aborted_batches : int;
}

type world_change_history = {
  edge_changes : int;
  index_updates : int;
  digest_commits : int;
  missing_evidence : int;
  retained_from_seq : int option;
}

type world_revision_op =
  | World_op_added
  | World_op_updated
  | World_op_retracted
  | World_op_edge_added
  | World_op_index_upserted
  | World_op_digest_committed
  | World_op_other of string

let classify_world_revision_op op =
  match String.lowercase_ascii (String.trim op) with
  | "added" -> World_op_added
  | "updated" -> World_op_updated
  | "retracted" -> World_op_retracted
  | "edge_added" -> World_op_edge_added
  | "index_upserted" -> World_op_index_upserted
  | "digest_committed" -> World_op_digest_committed
  | other -> World_op_other other

type world_revision_tick = {
  rev : int;
  batch_id : string;
  fact_id : string;
  recorded_at : string;
  op : world_revision_op;
}

type world_change_entry = {
  claim_id : string option;
  author_keeper : string option;
  seq : int;
  batch_id : string;
  fact_id : string;
  summary : string;
  recorded_at : string;
  claim_text : string option;
  payload : Yojson.Safe.t;
}

type world_updated_entry = {
  claim_id : string option;
  author_keeper : string option;
  seq : int;
  fact_id : string;
  summary : string;
  recorded_at : string;
  before_text : string option;
  claim_text : string option;
  before : Yojson.Safe.t;
  after : Yojson.Safe.t;
}

type memory_diff_body =
  | Keeper_diff of {
      counts : keeper_diff_counts;
      revisions : memory_revision_tick list;
      added : memory_fact_entry list;
      updated : memory_updated_fact list;
      retracted : memory_retracted_fact list;
      invalidated : memory_invalidated_fact list;
      writer_status : keeper_writer_status option;
    }
  | World_diff of {
      counts : world_diff_counts;
      history : world_change_history option;
      unparseable_timestamps : int;
      revisions : world_revision_tick list;
      added : world_change_entry list;
      updated : world_updated_entry list;
      retracted : world_change_entry list;
    }

type memory_diff = {
  scope : memory_scope;
  range : memory_diff_range;
  retrieval_heat : retrieval_heat_summary option;
  body : memory_diff_body;
}

let memory_heat_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "hot" -> Some Heat_hot
  | "warm" -> Some Heat_warm
  | "cold" -> Some Heat_cold
  | "never_retrieved" -> Some Heat_never_retrieved
  | _ -> None

let relation_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "revision" -> Some Revision
  | "program_revision" -> Some Program_revision
  | "program_absorption" -> Some Program_absorption
  | _ -> None

let decode_diff_range json =
  let* window = optional_nonblank_string json "window" in
  let* from_rev = optional_int_field json "from_rev" in
  let* to_rev = optional_int_field json "to_rev" in
  let* from_unix = optional_finite_float json "from_unix" in
  let* to_unix = optional_finite_float json "to_unix" in
  let* end_total = optional_nonnegative_count_field json "end_total" in
  Ok { window; end_total; from_rev; to_rev; from_unix; to_unix }

let decode_complete_retrieval_heat json =
  let* hot = required_nonnegative_int_field json "hot" in
  let* warm = required_nonnegative_int_field json "warm" in
  let* cold = required_nonnegative_int_field json "cold" in
  let* never_retrieved =
    required_nonnegative_int_field json "never_retrieved"
  in
  let* total_events = required_nonnegative_int_field json "total_events" in
  let* unreadable_event_lines =
    required_nonnegative_int_field json "unreadable_event_lines"
  in
  Ok { hot; warm; cold; never_retrieved; total_events; unreadable_event_lines }

let decode_retrieval_heat json =
  let* status = required_nonblank_string json "status" in
  match status with
  | "complete" -> Result.map Option.some (decode_complete_retrieval_heat json)
  | "incomplete" -> Ok None
  | other -> Error (Printf.sprintf "unknown retrieval heat status %S" other)

let decode_revision_tick json =
  let* rev = required_nonnegative_int_field json "rev" in
  let* at_unix = required_finite_float json "at_unix" in
  let* source = required_nonblank_string json "source" in
  let* added = required_nonnegative_int_field json "added" in
  let* removed = required_nonnegative_int_field json "removed" in
  let* invalidated = required_nonnegative_int_field json "invalidated" in
  Ok { rev; at_unix; source; added; removed; invalidated }

let decode_fact_entry json =
  let* event_order = optional_int_field json "order" in
  let* added_at_rev = optional_int_field json "added_at_rev" in
  let* memory_id = required_nonblank_string json "memory_id" in
  let* category = required_nonblank_string json "category" in
  let* origin = required_nonblank_string json "origin" in
  let* text = required_string_field json "text" in
  let* first_seen_unix = required_finite_float json "first_seen_unix" in
  let* last_seen_unix = optional_finite_float json "last_seen_unix" in
  let* retrieval_count = required_nullable_int_field json "retrieval_count" in
  let* last_retrieved_at_unix =
    required_nullable_float_field json "last_retrieved_at_unix"
  in
  let* raw_heat = required_nullable_nonblank_string_field json "heat" in
  let* retrieval =
    match retrieval_count, last_retrieved_at_unix, raw_heat with
    | None, None, None -> Ok None
    | Some retrieval_count, last_retrieved_at_unix, Some raw_heat
      when retrieval_count >= 0 ->
        (match memory_heat_of_string raw_heat with
         | Some heat -> Ok (Some { retrieval_count; last_retrieved_at_unix; heat })
         | None -> Error (Printf.sprintf "unknown memory heat %S" raw_heat))
    | _ -> Error "inconsistent fact retrieval observation"
  in
  Ok
    {
      event_order;
      added_at_rev;
      memory_id;
      category;
      origin;
      text;
      first_seen_unix;
      last_seen_unix;
      retrieval;
    }

let event_coordinates json key =
  let* revision = optional_int_field json key in
  let* at = optional_finite_float json "at_unix" in
  match revision, at with
  | Some rev, _ when rev < 0 -> Error ("negative revision in " ^ key)
  | None, None -> Error ("missing revision and event time in " ^ key)
  | Some _, _ | None, Some _ -> Ok (revision, at)

let decode_updated_fact json =
  let* relation = decode_enum ~field:"relation" relation_of_string json in
  let* event_order = optional_int_field json "order" in
  let* at_rev, at_unix = event_coordinates json "at_rev" in
  let* before_obj = required_object_field json "before" in
  let* before = decode_fact_entry before_obj in
  let* after_obj = required_object_field json "after" in
  let* after = decode_fact_entry after_obj in
  let* source = optional_nonblank_string json "after_source" in
  let* after_source = match source with
    | None -> Ok None | Some "same_commit" -> Ok (Some Same_commit)
    | Some "held_before" -> Ok (Some Held_before) | Some "current_snapshot" -> Ok (Some Current_snapshot)
    | Some "archived_fact" -> Ok (Some Archived_fact) | Some other -> Error ("unknown successor source: " ^ other)
  in
  Ok { event_order; relation; at_rev; at_unix; before; after; after_source }

let decode_retracted_fact json =
  let* memory_id = required_nonblank_string json "memory_id" in
  let* category = required_nonblank_string json "category" in
  let* text = required_string_field json "text" in
  let* event_order = optional_int_field json "order" in
  let* removed_at_rev, at_unix = event_coordinates json "removed_at_rev" in
  let* removed_by = optional_nonblank_string json "removed_by" in
  let* drop_reason = optional_nonblank_string json "drop_reason" in
  Ok { event_order; memory_id; category; text; removed_at_rev; at_unix; removed_by; drop_reason }

let decode_invalidated_fact json =
  let* memory_id = required_nonblank_string json "memory_id" in
  let* text = required_string_field json "text" in
  let* event_order = optional_int_field json "order" in
  let* at_rev, at_unix = event_coordinates json "at_rev" in
  let* missing_premise_ids = required_string_list json "missing_premise_ids" in
  Ok { event_order; memory_id; text; at_rev; at_unix; missing_premise_ids }

let decode_keeper_history_coverage data =
  let* object_ = optional_object_field data "coverage" in
  match object_ with
  | None -> Ok None
  | Some obj ->
    let* state = required_nonblank_string obj "status" in
    let* folded = optional_object_field obj "folded_detail" in
    let* folded_detail = match folded with
      | None -> Ok None
      | Some f ->
        let* through_seq = required_nonnegative_int_field f "through_seq" in
        let* min_revision = required_nonnegative_int_field f "min_revision" in
        let* max_revision = required_nonnegative_int_field f "max_revision" in
        let* min_at = required_finite_float f "min_at" in
        let* max_at = required_finite_float f "max_at" in
        if through_seq < 1 || min_revision > max_revision || min_at > max_at then Error "invalid folded history range"
        else Ok (Some { through_seq; min_revision; max_revision; min_at; max_at }) in
    (match state with
     | "complete" -> Ok (Some (match folded_detail with None -> Complete_history | Some f -> Complete_with_retention f))
     | "partial" ->
       let flag key = Result.map (Option.value ~default:false) (optional_bool_field obj key) in
       let* retention_applies = flag "retention_applies" in
       let* input_limited = flag "input_limited" in
       let* output_limited = flag "output_limited" in
       let* causes = optional_list_field obj "limit_causes" in
       let* limit_causes = decode_list "limit_causes" (function
         | `String "live_rows" -> Ok Live_rows | `String "live_bytes" -> Ok Live_bytes
         | `String "archive_rows" -> Ok Archive_rows | `String "archive_bytes" -> Ok Archive_bytes
         | `String "result_rows" -> Ok Result_rows | `String "result_bytes" -> Ok Result_bytes
         | _ -> Error "unknown memory history limit") causes in
       let* conflicting_sequences = optional_nonnegative_count obj "conflicting_sequences" in
       let* gaps = required_list_field obj "missing_sequences" in
       let* missing_sequences = decode_list "missing_sequences" (fun json ->
         let* first = required_nonnegative_int_field json "first" in
         let* last = required_nonnegative_int_field json "last" in
         if first < 1 || last < first then Error "invalid missing sequence range" else Ok (first, last)) gaps in
       let* unsequenced_in_window = required_nonnegative_int_field obj "unsequenced_in_window" in
       let* unplaced_in_revision_range = required_nonnegative_int_field obj "unplaced_in_revision_range" in
       let* unreadable_lines = required_nonnegative_int_field obj "unreadable_lines" in
       let* unresolved_successors = required_nonnegative_int_field obj "unresolved_successors" in
       let* snapshot_ahead = required_bool_field obj "snapshot_ahead" in
       let* snapshot_behind = required_bool_field obj "snapshot_behind" in
       Ok (Some (Partial_history { missing_sequences; unsequenced_in_window; unplaced_in_revision_range;
                                   folded_detail; retention_applies; input_limited; output_limited; limit_causes; conflicting_sequences;
                                   unreadable_lines; unresolved_successors; snapshot_ahead; snapshot_behind }))
     | other -> Error ("unknown keeper history coverage: " ^ other))

let decode_keeper_writer_status json =
  let* kind = required_nonblank_string json "kind" in
  match kind with
  | "none_in_process" -> Ok Keeper_writer_none_in_process
  | "no_writer" -> Ok Keeper_writer_none
  | "writer" ->
      let* row = required_object_field json "row" in
      let* state = Wire_world_memory.decode_writer_state_string row "state" in
      let* available_act_tokens = optional_string_list row "available_acts" in
      let* snapshot_file = Wire_world_memory.decode_snapshot_file_opt row in
      Ok (Keeper_writer_active { state; available_act_tokens; snapshot_file })
  | other -> Error (Printf.sprintf "unknown keeper writer_status kind %S" other)

let decode_world_revision_tick json =
  let* rev = required_nonnegative_int_field json "rev" in
  let* batch_id = required_nonblank_string json "batch_id" in
  let* fact_id = required_nonblank_string json "fact_id" in
  let* recorded_at = required_string_field json "recorded_at" in
  let* op = required_nonblank_string json "op" in
  Ok { rev; batch_id; fact_id; recorded_at; op = classify_world_revision_op op }

let decode_world_change_entry json =
  let* claim_id = optional_nonblank_string json "claim_id" in
  let* author_keeper = optional_nonblank_string json "author_keeper" in
  let* seq = required_nonnegative_int_field json "seq" in
  let* batch_id = required_nonblank_string json "batch_id" in
  let* fact_id = required_nonblank_string json "fact_id" in
  let* summary = required_string_field json "summary" in
  let* recorded_at = required_string_field json "recorded_at" in
  let* claim_text = optional_nonblank_string json "claim_text" in
  let payload = member "payload" json in
  Ok { seq; batch_id; fact_id; summary; recorded_at; claim_id; author_keeper; claim_text; payload }

let decode_world_updated_entry json =
  let* claim_id = optional_nonblank_string json "claim_id" in
  let* author_keeper = optional_nonblank_string json "author_keeper" in
  let* seq = required_nonnegative_int_field json "seq" in
  let* fact_id = required_nonblank_string json "fact_id" in
  let* summary = required_string_field json "summary" in
  let* recorded_at = required_string_field json "recorded_at" in
  let* before_text = optional_nonblank_string json "before_text" in
  let* claim_text = optional_nonblank_string json "claim_text" in
  let before = member "before" json in
  let after = member "after" json in
  Ok { seq; fact_id; summary; recorded_at; before_text; claim_id; author_keeper; claim_text; before; after }

let decode_world_change_history body =
  let* history = optional_object_field body "history" in
  match history with
  | None -> Ok None
  | Some history ->
      let* edge_changes = required_nonnegative_int_field history "edge_changes" in
      let* index_updates = required_nonnegative_int_field history "index_updates" in
      let* digest_commits = required_nonnegative_int_field history "digest_commits" in
      let* missing_evidence = required_nonnegative_int_field history "missing_evidence" in
      let* retained_from_seq = optional_int_field history "retained_from_seq" in
      Ok (Some { edge_changes; index_updates; digest_commits; missing_evidence; retained_from_seq })

let decode_memory_diff json =
  let* _, body = unwrap_v2_or_raw json in
  let* scope_obj = required_object_field body "scope" in
  let* scope_kind = required_nonblank_string scope_obj "kind" in
  let* scope =
    match scope_kind with
    | "world" -> Ok Scope_world
    | "keeper" ->
        let* keeper = required_nonblank_string scope_obj "keeper" in
        Ok (Scope_keeper keeper)
    | other -> Error (Printf.sprintf "unknown memory diff scope %S" other)
  in
  let* range_obj = required_object_field body "range" in
  let* range = decode_diff_range range_obj in
  let* heat_obj = required_object_field body "retrieval_heat" in
  let* retrieval_heat = decode_retrieval_heat heat_obj in
  let* counts_obj = required_object_field body "counts" in
  let* diff_body =
    match scope with
    | Scope_keeper _ ->
        let* total_facts_now =
          required_nonnegative_int_field counts_obj "total_facts_now"
        in
        let* added_c = required_nonnegative_int_field counts_obj "added" in
        let* updated_c = required_nonnegative_int_field counts_obj "updated" in
        let* retracted_c =
          required_nonnegative_int_field counts_obj "retracted"
        in
        let* invalidated_c =
          required_nonnegative_int_field counts_obj "invalidated"
        in
        let* journal_failures_in_window =
          required_nonnegative_int_field counts_obj "journal_failures_in_window"
        in
        let* journal_quarantines_in_window =
          required_nonnegative_int_field counts_obj
            "journal_quarantines_in_window"
        in
        let* history_coverage = decode_keeper_history_coverage body in
        let* undecodable_journal_lines =
          required_nonnegative_int_field counts_obj "undecodable_journal_lines"
        in
        let* rev_items = required_list_field body "revisions" in
        let* revisions =
          decode_list "revisions" decode_revision_tick rev_items
        in
        let* added_items = required_list_field body "added" in
        let* added = decode_list "added" decode_fact_entry added_items in
        let* updated_items = required_list_field body "updated" in
        let* updated = decode_list "updated" decode_updated_fact updated_items in
        let* retracted_items = required_list_field body "retracted" in
        let* retracted =
          decode_list "retracted" decode_retracted_fact retracted_items
        in
        let* inv_items = required_list_field body "invalidated" in
        let* invalidated =
          decode_list "invalidated" decode_invalidated_fact inv_items
        in
        let* writer_status =
          match optional_object_field body "writer_status" with
          | Ok None -> Ok None
          | Ok (Some ws) ->
              let* decoded = decode_keeper_writer_status ws in
              Ok (Some decoded)
          | Error _ as err -> err
        in
        Ok
          (Keeper_diff
             {
               counts =
                 {
                   total_facts_now;
                   added = added_c;
                   updated = updated_c;
                   retracted = retracted_c;
                   invalidated = invalidated_c;
                   journal_failures_in_window;
                   journal_quarantines_in_window;
                   undecodable_journal_lines;
                   history_coverage;
                 };
               revisions;
               added;
               updated;
               retracted;
               invalidated;
               writer_status;
             })
    | Scope_world ->
        let* history = decode_world_change_history body in
        let* total_claims_now =
          required_nonnegative_int_field counts_obj "total_claims_now"
        in
        let* added_c = required_nonnegative_int_field counts_obj "added" in
        let* updated_c = required_nonnegative_int_field counts_obj "updated" in
        let* retracted_c =
          required_nonnegative_int_field counts_obj "retracted"
        in
        let* incomplete_batches =
          required_nonnegative_int_field counts_obj "incomplete_batches"
        in
        let* aborted_batches =
          required_nonnegative_int_field counts_obj "aborted_batches"
        in
        let* unparseable_timestamps =
          optional_nonnegative_count body "unparseable_timestamps"
        in
        let* rev_items = required_list_field body "revisions" in
        let* revisions =
          decode_list "revisions" decode_world_revision_tick rev_items
        in
        let* added_items = required_list_field body "added" in
        let* added = decode_list "added" decode_world_change_entry added_items in
        let* updated_items = required_list_field body "updated" in
        let* updated =
          decode_list "updated" decode_world_updated_entry updated_items
        in
        let* retracted_items = required_list_field body "retracted" in
        let* retracted =
          decode_list "retracted" decode_world_change_entry retracted_items
        in
        Ok
          (World_diff
             {
               counts =
                 {
                   total_claims_now;
                   added = added_c;
                   updated = updated_c;
                   retracted = retracted_c;
                   incomplete_batches;
                   aborted_batches;
                 };
               history;
               unparseable_timestamps;
               revisions;
               added;
               updated;
               retracted;
             })
  in
  Ok { scope; range; retrieval_heat; body = diff_body }
