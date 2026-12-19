open Json_decode_fields
open Wire_common

let ( let* ) = Result.bind

let keeper_turn_records_path ~keeper ?(limit = 50) ?turn_ref () =
  let base =
    Printf.sprintf "/api/v1/keepers/%s/turn-records" (percent_encode keeper)
  in
  match turn_ref with
  | Some tr when not (String.equal (String.trim tr) "") ->
      base ^ "?turn_ref=" ^ percent_encode (String.trim tr)
  | Some _ | None -> Printf.sprintf "%s?limit=%d" base (max 1 limit)

let keeper_provider_input_path ~keeper ~turn_ref =
  Printf.sprintf "/api/v1/keepers/%s/provider-input?turn_ref=%s"
    (percent_encode keeper) (percent_encode turn_ref)

let keeper_provider_input_part_path ~keeper ~turn_ref ~index =
  Printf.sprintf "/api/v1/keepers/%s/provider-input/part?turn_ref=%s&index=%d"
    (percent_encode keeper) (percent_encode turn_ref) (max 0 index)

let keeper_cache_outcome_path ~keeper ~turn_ref =
  Printf.sprintf "/api/v1/keepers/%s/cache-outcome?turn_ref=%s"
    (percent_encode keeper) (percent_encode turn_ref)

let keeper_next_request_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/next-request" (percent_encode keeper)

let keeper_prompt_captures_path ~keeper ~limit =
  Prompt_captures_graphql_query.get_path ~keeper ~limit:(max 1 limit)

let keeper_prompt_capture_path ~keeper ~turn_ref =
  Printf.sprintf "/api/v1/keepers/%s/prompt-capture?turn_ref=%s"
    (percent_encode keeper) (percent_encode turn_ref)

let keeper_prompt_diff_path ~keeper ~from_ref ~to_ref =
  Printf.sprintf "/api/v1/keepers/%s/prompt-diff?from=%s&to=%s"
    (percent_encode keeper) (percent_encode from_ref) (percent_encode to_ref)

let keeper_turn_transcript_path ~keeper ~turn_ref =
  Printf.sprintf "/api/v1/keepers/%s/turn-transcript?turn_ref=%s"
    (percent_encode keeper) (percent_encode turn_ref)

let keeper_tool_stats_path ~keeper ?(window_hours = 24) () =
  Keeper_tool_stats_graphql_query.get_path ~keeper:(String.trim keeper)
    ~window_hours:(max 1 (min 168 window_hours))

let tool_call_lookup_ids = function
  | None -> None
  | Some ids ->
      let rec loop seen acc = function
        | [] -> List.rev acc
        | id :: rest ->
            let s = String.trim id in
            if String.equal s "" || List.mem s seen then loop seen acc rest
            else loop (s :: seen) (s :: acc) rest
      in
      (match loop [] [] ids with [] -> None | deduped -> Some deduped)

let keeper_tool_calls_path ~keeper ?(limit = 50) ?execution_ids () =
  match tool_call_lookup_ids execution_ids with
  | Some execution_ids ->
      Keeper_tool_call_lookup_graphql_query.get_path
        ~keeper:(String.trim keeper) ~execution_ids
  | None ->
      Keeper_tool_calls_graphql_query.get_path ~keeper:(String.trim keeper)
        ~limit:(max 1 (min 200 limit))

let keeper_tool_result_path ~keeper ~execution_id ?offset ?max_bytes ?source_id
    () =
  let params =
    [ "execution_id=" ^ percent_encode execution_id ]
    @ (match offset with
       | Some n when n > 0 -> [ Printf.sprintf "offset=%d" n ]
       | Some _ | None -> [])
    @ (match max_bytes with
       | Some n when n > 0 -> [ Printf.sprintf "max_bytes=%d" n ]
       | Some _ | None -> [])
    @
    match source_id with
    | Some s when not (String.equal (String.trim s) "") ->
        [ "source_id=" ^ percent_encode (String.trim s) ]
    | Some _ | None -> []
  in
  Printf.sprintf "/api/v1/keepers/%s/tool-result?%s" (percent_encode keeper)
    (String.concat "&" params)

(* --- Turn Records --- *)

type turn_block_diff = {
  added : Turn_record.prompt_block list;
  removed : Turn_record.prompt_block list;
  changed : (Turn_record.prompt_block * Turn_record.prompt_block) list;
}

type turn_record_entry = {
  record : Turn_record.t;
  diff_vs_prev : turn_block_diff option;
}

type memory_os_fact_item = {
  memory_id : string;
  claim : string;
  category : string;
  first_seen : float;
  current : bool;
}

type memory_os_change = {
  added : memory_os_fact_item list;
  removed : memory_os_fact_item list;
  retained : int;
  invalidated_count : int;
}

type memory_os_turn_snapshot = {
  recall_enabled : bool;
  revision : int;
  updated_at : float option;
  update_source_kind : string option;
  update_source_trace_id : string option;
  facts_shown : int;
  facts_current : int;
  facts : memory_os_fact_item list;
  change : memory_os_change;
  read_errors : string list;
}

type turn_records_page = {
  keeper : string;
  count : int;
  skipped_rows : int;
  health : string option;
  stale_reason : string option;
  live_turn_in_progress : bool;
  memory_os : memory_os_turn_snapshot option;
  entries : turn_record_entry list;
}

let decode_memory_os_fact_item json =
  let* memory_id = required_nonblank_string json "memory_id" in
  let* claim = required_string_field json "claim" in
  let* category_opt = optional_nonblank_string json "category" in
  let category = Option.value ~default:"fact" category_opt in
  let* first_seen_opt = optional_finite_float json "first_seen" in
  let first_seen = Option.value ~default:0.0 first_seen_opt in
  let* current_opt = optional_bool_field json "current" in
  let current = Option.value ~default:true current_opt in
  Ok { memory_id; claim; category; first_seen; current }

let decode_memory_os_turn_snapshot json =
  let* recall_opt = optional_bool_field json "recall_enabled" in
  let recall_enabled = Option.value ~default:false recall_opt in
  let* rev_opt = optional_int_field json "revision" in
  let revision = Option.value ~default:0 rev_opt in
  let* updated_at = optional_finite_float json "updated_at" in
  let* src_opt = optional_object_field json "update_source" in
  let* update_source_kind, update_source_trace_id =
    match src_opt with
    | None -> Ok (None, None)
    | Some s ->
        let* k = optional_nonblank_string s "kind" in
        let* tid = optional_nonblank_string s "trace_id" in
        Ok (k, tid)
  in
  let* err_list = optional_list_field json "read_errors" in
  let read_errors =
    List.filter_map
      (fun item ->
        match optional_nonblank_string item "error" with
        | Ok (Some e) -> Some e
        | Ok None | Error _ -> (
            match item with `String s when String.trim s <> "" -> Some s | _ -> None))
      err_list
  in
  let* facts_obj = optional_object_field json "facts" in
  let* facts_shown, facts_current, facts =
    match facts_obj with
    | None -> Ok (0, 0, [])
    | Some fo ->
        let* shown = optional_int_field fo "shown" in
        let* cur = optional_int_field fo "current" in
        let* raw_items = optional_list_field fo "items" in
        let* items = decode_list "facts.items" decode_memory_os_fact_item raw_items in
        Ok
          ( Option.value ~default:(List.length items) shown,
            Option.value ~default:(List.length items) cur,
            items )
  in
  let* ch_obj = optional_object_field json "change" in
  let* change =
    match ch_obj with
    | None -> Ok { added = []; removed = []; retained = 0; invalidated_count = 0 }
    | Some ch ->
        let* raw_add = optional_list_field ch "added" in
        let* raw_rem = optional_list_field ch "removed" in
        let* raw_inv = optional_list_field ch "invalidated" in
        let* ret = optional_int_field ch "retained" in
        let* added = decode_list "change.added" decode_memory_os_fact_item raw_add in
        let* removed =
          decode_list "change.removed" decode_memory_os_fact_item raw_rem
        in
        Ok
          {
            added;
            removed;
            retained = Option.value ~default:0 ret;
            invalidated_count = List.length raw_inv;
          }
  in
  Ok
    {
      recall_enabled;
      revision;
      updated_at;
      update_source_kind;
      update_source_trace_id;
      facts_shown;
      facts_current;
      facts;
      change;
      read_errors;
    }

let decode_prompt_block json =
  let* block_str = required_nonblank_string json "block" in
  let* block =
    match Prompt_block_id.of_string block_str with
    | Ok b -> Ok b
    | Error err -> Error ("unknown prompt block id (" ^ block_str ^ "): " ^ err)
  in
  let* bytes = required_nonnegative_int_field json "bytes" in
  let* digest = required_string_field json "digest" in
  Ok ({ Turn_record.block; bytes; digest } : Turn_record.prompt_block)

let decode_changed_pair json =
  let* prev_json = required_object_field json "prev" in
  let* next_json = required_object_field json "next" in
  let* prev_b = decode_prompt_block prev_json in
  let* next_b = decode_prompt_block next_json in
  Ok (prev_b, next_b)

let decode_block_diff json =
  match json with
  | `Null -> Ok None
  | `Assoc _ ->
      let* added_raw = optional_list_field json "added" in
      let* removed_raw = optional_list_field json "removed" in
      let* changed_raw = optional_list_field json "changed" in
      let* added = decode_list "added" decode_prompt_block added_raw in
      let* removed = decode_list "removed" decode_prompt_block removed_raw in
      let* changed = decode_list "changed" decode_changed_pair changed_raw in
      Ok (Some { added; removed; changed })
  | bad -> field_type_error "diff_vs_prev" "an object or null" bad

let decode_turn_record_entry json =
  let* rec_json = required_object_field json "record" in
  let* record = Turn_record.of_json rec_json in
  let* diff_vs_prev =
    if has_field json "diff_vs_prev" then
      decode_block_diff (member "diff_vs_prev" json)
    else Ok None
  in
  Ok { record; diff_vs_prev }

let decode_turn_records json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* skipped_opt = optional_int_field body "skipped_rows" in
  let skipped_rows = Option.value ~default:0 skipped_opt in
  let* health = optional_nonblank_string body "health" in
  let* stale_reason = optional_nonblank_string body "stale_reason" in
  let* live_opt = optional_bool_field body "live_turn_in_progress" in
  let live_turn_in_progress = Option.value ~default:false live_opt in
  let* raw_entries = required_list_field body "entries" in
  let* entries_oldest_first =
    decode_list "entries" decode_turn_record_entry raw_entries
  in
  let entries =
    List.sort
      (fun (a : turn_record_entry) (b : turn_record_entry) ->
        match Float.compare b.record.ts a.record.ts with
        | 0 -> Int.compare b.record.absolute_turn a.record.absolute_turn
        | c -> c)
      entries_oldest_first
  in
  let* count_opt = optional_int_field body "count" in
  let count = Option.value ~default:(List.length entries) count_opt in
  let* memory_os_obj = optional_object_field body "memory_os" in
  let* memory_os =
    match memory_os_obj with
    | None -> Ok None
    | Some mo -> Result.map Option.some (decode_memory_os_turn_snapshot mo)
  in
  Ok
    {
      keeper;
      count;
      skipped_rows;
      health;
      stale_reason;
      live_turn_in_progress;
      memory_os;
      entries;
    }

(* --- Provider Input Manifest & Part --- *)

type provider_part_kind =
  | Part_system_prompt
  | Part_message of { role : string }
  | Part_tool_schema of { name : string }

type provider_input_part = {
  part_index : int;
  part_kind : provider_part_kind;
  part_bytes : int;
  part_sha256 : string;
}

type provider_input_manifest = {
  keeper : string;
  trace_id : string;
  absolute_turn : int;
  turn_ref : string;
  runtime_profile : string;
  captured_at_unix : float;
  wire_body_bytes : int option;
  wire_endpoint : string option;
  wire_phase : string option;
  wire_capture_id : string option;
  wire_provider : string option;
  wire_model : string option;
  wire_http_codec : string option;
  wire_stream : bool option;
  wire_body_sha256 : string option;
  parts : provider_input_part list;
}

type provider_input_part_content = {
  keeper : string;
  turn_ref : string;
  part : provider_input_part;
  text : string;
}

let decode_provider_part json =
  let* part_index = required_nonnegative_int_field json "index" in
  let* kind = required_nonblank_string json "kind" in
  let* part_kind =
    match kind with
    | "system_prompt" -> Ok Part_system_prompt
    | "message" ->
        let* role = required_nonblank_string json "role" in
        Ok (Part_message { role })
    | "tool_schema" ->
        let* name = required_nonblank_string json "name" in
        Ok (Part_tool_schema { name })
    | other -> Error ("unknown provider-input part kind: " ^ other)
  in
  let* part_bytes = required_nonnegative_int_field json "bytes" in
  let* part_sha256 = required_nonblank_string json "sha256" in
  Ok { part_index; part_kind; part_bytes; part_sha256 }

let decode_provider_input_manifest json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* trace_id = required_nonblank_string body "trace_id" in
  let* absolute_turn = required_nonnegative_int_field body "absolute_turn" in
  let* turn_ref = required_nonblank_string body "turn_ref" in
  let* runtime_profile = required_nonblank_string body "runtime_profile" in
  let* captured_at_unix = required_finite_float body "captured_at" in
  let* wire_opt = optional_object_field body "wire" in
  let* ( wire_body_bytes,
         wire_endpoint,
         wire_phase,
         wire_capture_id,
         wire_provider,
         wire_model,
         wire_http_codec,
         wire_stream,
         wire_body_sha256 ) =
    match wire_opt with
    | None -> Ok (None, None, None, None, None, None, None, None, None)
    | Some w ->
        let* bb = optional_int_field w "body_bytes" in
        let* ep = optional_nonblank_string w "endpoint" in
        let* phase = optional_nonblank_string w "phase" in
        let* capture_id = optional_nonblank_string w "capture_id" in
        let* provider = optional_nonblank_string w "provider" in
        let* model = optional_nonblank_string w "model" in
        let* http_codec = optional_nonblank_string w "http_codec" in
        let* stream = optional_bool_field w "stream" in
        let* body_sha256 = optional_nonblank_string w "body_sha256" in
        Ok
          ( bb,
            ep,
            phase,
            capture_id,
            provider,
            model,
            http_codec,
            stream,
            body_sha256 )
  in
  let* raw_parts = required_list_field body "parts" in
  let* parts = decode_list "parts" decode_provider_part raw_parts in
  Ok
    {
      keeper;
      trace_id;
      absolute_turn;
      turn_ref;
      runtime_profile;
      captured_at_unix;
      wire_body_bytes;
      wire_endpoint;
      wire_phase;
      wire_capture_id;
      wire_provider;
      wire_model;
      wire_http_codec;
      wire_stream;
      wire_body_sha256;
      parts;
    }

let decode_provider_input_part json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* turn_ref = required_nonblank_string body "turn_ref" in
  let* part_json = required_object_field body "part" in
  let* part = decode_provider_part part_json in
  let* text = required_string_field body "text" in
  Ok { keeper; turn_ref; part; text }

(* --- Cache Outcome --- *)

let decode_cache_outcome json =
  let* _, body = unwrap_v2_or_raw json in
  Keeper_cache_outcome_reading.of_json body

(* --- Next-Request Forecast --- *)

type forecast_rest =
  | Forecast_serving
  | Forecast_resting of { release_at_unix : float; release_basis : string }

type forecast_place = {
  walks_at : int;
  declared_at : int option;
  rest : forecast_rest;
}

type forecast_lane =
  | Forecast_agent_core
  | Forecast_not_applicable of string

type forecast_measured_parts = {
  reserved_measured_on_turn : int;
  reserved_bytes : int;
  instructions_bytes : int;
  schemas_bytes : int;
  pinned_measured_on_turn : int;
  pinned_measured_on_runtime : string;
  pinned_bytes : int;
  pinned_blocks : (string * int) list;
}

type forecast_parts =
  | Forecast_parts_ok of forecast_measured_parts
  | Forecast_parts_error of string

type forecast_carried = {
  first_atom : int;
  kept_atoms : int;
  transmitted_bytes : int;
  preamble_bytes : int option;
  origin_label : string;
  counted_tokens : int option;
}

type forecast_slot =
  | Slot_system_prompt of { bytes : int }
  | Slot_tools of { bytes : int }
  | Slot_preamble of { bytes : int }
  | Slot_history of { atoms : int; of_atoms : int; bytes : int }
  | Slot_wake_line of { bytes : int }
  | Slot_system_context of { bytes : int; blocks : (string * int) list }

type forecast_candidate = {
  runtime_id : string;
  lane : forecast_lane;
  parts : forecast_parts;
  history_atoms : int;
  carried : forecast_carried option;
  assembly : forecast_slot list option;
  place : forecast_place;
}

type forecast_walk =
  | Walk_order of { lane_id : string; declared : string list }
  | Walk_refused of string

type next_request_forecast = {
  keeper : string;
  trace_id : string;
  checkpoint_messages : int;
  wake_line_bytes : int;
  walk : forecast_walk;
  candidates : forecast_candidate list;
}

let decode_block_byte_pair json =
  let* blk = required_nonblank_string json "block" in
  let* bytes = required_nonnegative_int_field json "bytes" in
  Ok (blk, bytes)

let decode_forecast_slot json =
  let* slot = required_nonblank_string json "slot" in
  match slot with
  | "system_prompt" ->
      let* bytes = required_nonnegative_int_field json "bytes" in
      Ok (Slot_system_prompt { bytes })
  | "tools" ->
      let* bytes = required_nonnegative_int_field json "bytes" in
      Ok (Slot_tools { bytes })
  | "preamble" ->
      let* bytes = required_nonnegative_int_field json "bytes" in
      Ok (Slot_preamble { bytes })
  | "history" ->
      let* atoms = required_nonnegative_int_field json "atoms" in
      let* of_atoms = required_nonnegative_int_field json "of_atoms" in
      let* bytes = required_nonnegative_int_field json "bytes" in
      Ok (Slot_history { atoms; of_atoms; bytes })
  | "wake_line" ->
      let* bytes = required_nonnegative_int_field json "bytes" in
      Ok (Slot_wake_line { bytes })
  | "system_context" ->
      let* bytes = required_nonnegative_int_field json "bytes" in
      let* raw_blocks = optional_list_field json "blocks" in
      let* blocks = decode_list "blocks" decode_block_byte_pair raw_blocks in
      Ok (Slot_system_context { bytes; blocks })
  | other -> Error ("unknown forecast assembly slot: " ^ other)

let origin_label_of_json = function
  | `String s -> s
  | `Assoc _ as obj -> (
      match optional_nonblank_string obj "kind" with
      | Ok (Some k) -> (
          match optional_int_field obj "turn" with
          | Ok (Some t) -> Printf.sprintf "%s (turn %d)" k t
          | Ok None | Error _ -> (
              match optional_int_field obj "end_atom" with
              | Ok (Some a) -> Printf.sprintf "%s (end_atom %d)" k a
              | Ok None | Error _ -> (
                  match optional_nonblank_string obj "reason" with
                  | Ok (Some r) -> Printf.sprintf "%s (%s)" k r
                  | Ok None | Error _ -> (
                      match optional_nonblank_string obj "source" with
                      | Ok (Some src) -> Printf.sprintf "%s (%s)" k src
                      | Ok None | Error _ -> k))))
      | Ok None | Error _ -> Yojson.Safe.to_string obj)
  | other -> Yojson.Safe.to_string other

let decode_forecast_carried json =
  let* first_atom = required_nonnegative_int_field json "first_atom" in
  let* kept_atoms = required_nonnegative_int_field json "kept_atoms" in
  let* transmitted_bytes =
    required_nonnegative_int_field json "transmitted_bytes"
  in
  let* preamble_bytes = optional_int_field json "preamble_bytes" in
  let origin_label =
    if has_field json "origin" then origin_label_of_json (member "origin" json)
    else "unknown"
  in
  let* counted_tokens = optional_int_field json "counted_tokens" in
  Ok
    {
      first_atom;
      kept_atoms;
      transmitted_bytes;
      preamble_bytes;
      origin_label;
      counted_tokens;
    }

let decode_forecast_place json =
  let* walks_at = required_nonnegative_int_field json "walks_at" in
  let* declared_at = optional_int_field json "declared_at" in
  let* rest_obj = required_object_field json "rest" in
  let* kind = required_nonblank_string rest_obj "kind" in
  let* rest =
    match kind with
    | "serving" -> Ok Forecast_serving
    | "resting" ->
        let* release_at_unix = required_finite_float rest_obj "release_at" in
        let* release_basis =
          required_nonblank_string rest_obj "release_basis"
        in
        Ok (Forecast_resting { release_at_unix; release_basis })
    | other -> Error ("unknown forecast rest kind: " ^ other)
  in
  Ok { walks_at; declared_at; rest }

let decode_forecast_candidate json =
  let* runtime_id = required_nonblank_string json "runtime_id" in
  let* lane_obj = required_object_field json "lane" in
  let* lane =
    match optional_nonblank_string lane_obj "not_applicable" with
    | Ok (Some reason) -> Ok (Forecast_not_applicable reason)
    | Ok None -> Ok Forecast_agent_core
    | Error _ as err -> err
  in
  let* parts_obj = required_object_field json "parts" in
  let* parts =
    match optional_nonblank_string parts_obj "error" with
    | Ok (Some err) -> Ok (Forecast_parts_error err)
    | Ok None ->
        let* reserved_measured_on_turn =
          required_nonnegative_int_field parts_obj "reserved_measured_on_turn"
        in
        let* reserved_bytes =
          required_nonnegative_int_field parts_obj "reserved_bytes"
        in
        let* instructions_bytes =
          required_nonnegative_int_field parts_obj "instructions_bytes"
        in
        let* schemas_bytes =
          required_nonnegative_int_field parts_obj "schemas_bytes"
        in
        let* pinned_measured_on_turn =
          required_nonnegative_int_field parts_obj "pinned_measured_on_turn"
        in
        let* pinned_measured_on_runtime =
          required_nonblank_string parts_obj "pinned_measured_on_runtime"
        in
        let* pinned_bytes =
          required_nonnegative_int_field parts_obj "pinned_bytes"
        in
        let* raw_blocks = optional_list_field parts_obj "pinned_blocks" in
        let* pinned_blocks =
          decode_list "pinned_blocks" decode_block_byte_pair raw_blocks
        in
        Ok
          (Forecast_parts_ok
             {
               reserved_measured_on_turn;
               reserved_bytes;
               instructions_bytes;
               schemas_bytes;
               pinned_measured_on_turn;
               pinned_measured_on_runtime;
               pinned_bytes;
               pinned_blocks;
             })
    | Error _ as err -> err
  in
  let* history_atoms = required_nonnegative_int_field json "history_atoms" in
  let* carried_opt = optional_object_field json "carried" in
  let* carried =
    match carried_opt with
    | None -> Ok None
    | Some obj -> Result.map Option.some (decode_forecast_carried obj)
  in
  let* assembly =
    match member "assembly" json with
    | `Null -> Ok None
    | `List items ->
        Result.map Option.some (decode_list "assembly" decode_forecast_slot items)
    | bad -> field_type_error "assembly" "a list or null" bad
  in
  let* place_obj = required_object_field json "place" in
  let* place = decode_forecast_place place_obj in
  Ok { runtime_id; lane; parts; history_atoms; carried; assembly; place }

let decode_next_request_forecast json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* trace_id = required_nonblank_string body "trace_id" in
  let* checkpoint_messages =
    required_nonnegative_int_field body "checkpoint_messages"
  in
  let* wake_line_bytes = required_nonnegative_int_field body "wake_line_bytes" in
  let* walk_obj = required_object_field body "walk" in
  let* walk =
    match optional_nonblank_string walk_obj "refusal" with
    | Ok (Some msg) -> Ok (Walk_refused msg)
    | Ok None ->
        let* lane_id = required_nonblank_string walk_obj "lane_id" in
        let* declared = optional_string_list walk_obj "declared" in
        Ok (Walk_order { lane_id; declared })
    | Error _ as err -> err
  in
  let* raw_cands = optional_list_field body "candidates" in
  let* candidates =
    decode_list "candidates" decode_forecast_candidate raw_cands
  in
  Ok { keeper; trace_id; checkpoint_messages; wake_line_bytes; walk; candidates }

(* --- Turn Transcript --- *)

type transcript_line = {
  role : string;
  content : string;
  ts_unix : float;
}

type turn_transcript = {
  keeper : string;
  turn_ref : string;
  found : bool;
  user : transcript_line list;
  assistant : transcript_line list;
}

let decode_transcript_line json =
  let* role = required_nonblank_string json "role" in
  let* content = required_string_field json "content" in
  let* ts_unix =
    if has_field json "ts" then required_finite_float json "ts" else Ok 0.0
  in
  Ok { role; content; ts_unix }

let decode_turn_transcript json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* turn_ref = required_nonblank_string body "turn_ref" in
  let* found = required_bool_field body "found" in
  let* user_raw = optional_list_field body "user" in
  let* asst_raw = optional_list_field body "assistant" in
  let* user = decode_list "user" decode_transcript_line user_raw in
  let* assistant = decode_list "assistant" decode_transcript_line asst_raw in
  Ok { keeper; turn_ref; found; user; assistant }

(* --- Per-Keeper Tool Stats, Calls & Result --- *)

type keeper_tool_stat_row = {
  name : string;
  call_count : int;
  success_count : int;
  failure_count : int;
  avg_duration_ms : int;
  p95_duration_ms : int;
  max_duration_ms : int;
  last_used_at : string;
}

type keeper_tool_hourly_bucket = {
  hour : string;
  call_count : int;
  error_count : int;
}

type keeper_tool_stats = {
  keeper : string;
  window_hours : int;
  total_entries : int;
  health : string option;
  stale_reason : string option;
  tools : keeper_tool_stat_row list;
  timeline : keeper_tool_hourly_bucket list;
}

let nonnegative ~what n =
  if n < 0 then Error (Printf.sprintf "%s must not be negative" what) else Ok n

let required_text ~what text =
  if String.equal (String.trim text) "" then
    Error (Printf.sprintf "%s must not be blank" what)
  else Ok text

let decode_tool_stat_row (t : Keeper_tool_stats_graphql_t.tool) =
  let* name = required_text ~what:"keeperToolStats tool name" t.name in
  let* call_count =
    nonnegative ~what:"keeperToolStats callCount" t.call_count
  in
  let* success_count =
    nonnegative ~what:"keeperToolStats successCount" t.success_count
  in
  let* failure_count =
    nonnegative ~what:"keeperToolStats failureCount" t.failure_count
  in
  let* avg_duration_ms =
    nonnegative ~what:"keeperToolStats avgDurationMs" t.avg_duration_ms
  in
  let* p95_duration_ms =
    nonnegative ~what:"keeperToolStats p95DurationMs" t.p95_duration_ms
  in
  let* max_duration_ms =
    nonnegative ~what:"keeperToolStats maxDurationMs" t.max_duration_ms
  in
  Ok
    {
      name;
      call_count;
      success_count;
      failure_count;
      avg_duration_ms;
      p95_duration_ms;
      max_duration_ms;
      last_used_at = t.last_used_at;
    }

let decode_hourly_bucket (b : Keeper_tool_stats_graphql_t.bucket) =
  let* hour = required_text ~what:"keeperToolStats hour" b.hour in
  let* call_count =
    nonnegative ~what:"keeperToolStats bucket callCount" b.call_count
  in
  let* error_count =
    nonnegative ~what:"keeperToolStats errorCount" b.error_count
  in
  Ok { hour; call_count; error_count }

let nonblank_text text =
  match String.trim text with "" -> None | trimmed -> Some trimmed

let decode_keeper_tool_stats json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_tool_stats_graphql_t.query_root) =
    try
      Ok
        (Keeper_tool_stats_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper tool stats GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper tool stats GraphQL JSON error: " ^ msg)
  in
  let stats = root.keeper_tool_stats in
  let* keeper = required_text ~what:"keeperToolStats keeper" stats.keeper in
  let* window_hours =
    nonnegative ~what:"keeperToolStats windowHours" stats.window_hours
  in
  let* total_entries =
    nonnegative ~what:"keeperToolStats totalEntries" stats.total_entries
  in
  let* tools = decode_list "tools" decode_tool_stat_row stats.tools in
  let* timeline = decode_list "timeline" decode_hourly_bucket stats.timeline in
  Ok
    {
      keeper;
      window_hours;
      total_entries;
      health = nonblank_text stats.health;
      stale_reason = Option.bind stats.stale_reason nonblank_text;
      tools;
      timeline;
    }

type tool_file_target = {
  path : string;  (** Relative to the Keeper's workspace root. *)
  lines : (int * int) option;  (** Touched lines, 1-based inclusive. *)
}

type tool_call_outcome =
  | Succeeded
  | Deferred
  | Failed
  | Unsettled
  | Malformed

type tool_failure_class =
  | Dependency_unavailable
  | Policy_rejection
  | Runtime_failure
  | Workflow_rejection
  | Operator_cancelled

type tool_execution_mode =
  | Concurrent
  | Serial

type tool_call_entry = {
  ts_unix : float;
  tool : string;
  execution_id : string option;
  tool_use_id : string option;
  turn_kind : string option;
  duration_ms : float option;
  outcome : tool_call_outcome;
  failure_class : tool_failure_class option;
  execution_mode : tool_execution_mode option;
  batch_index : int option;
  batch_size : int option;
  definition_source : string option;
  input : Yojson.Safe.t;
  output : string;
  original_bytes : int option;
  truncated_to : int option;
  file_target : tool_file_target option;
      (** The file a filesystem tool resolved when it ran; [None] for other
          tools. *)
}

type keeper_tool_calls_page = {
  keeper : string;
  count : int;
  health : string option;
  stale_reason : string option;
  entries : tool_call_entry list;
}

let tool_call_outcome_label = function
  | Succeeded -> "completed"
  | Deferred -> "deferred"
  | Failed -> "failed"
  | Unsettled -> "unsettled"
  | Malformed -> "malformed"

let tool_failure_class_label = function
  | Dependency_unavailable -> "dependency_unavailable"
  | Policy_rejection -> "policy_rejection"
  | Runtime_failure -> "runtime_failure"
  | Workflow_rejection -> "workflow_rejection"
  | Operator_cancelled -> "operator_cancelled"

let tool_execution_mode_label = function
  | Concurrent -> "concurrent"
  | Serial -> "serial"

let tool_call_outcome_of_graphql = function
  | Keeper_tool_calls_graphql_t.SUCCEEDED -> Succeeded
  | Keeper_tool_calls_graphql_t.DEFERRED -> Deferred
  | Keeper_tool_calls_graphql_t.FAILED -> Failed
  | Keeper_tool_calls_graphql_t.UNSETTLED -> Unsettled
  | Keeper_tool_calls_graphql_t.MALFORMED -> Malformed

let tool_failure_class_of_graphql = function
  | Keeper_tool_calls_graphql_t.DEPENDENCY_UNAVAILABLE -> Dependency_unavailable
  | Keeper_tool_calls_graphql_t.POLICY_REJECTION -> Policy_rejection
  | Keeper_tool_calls_graphql_t.RUNTIME_FAILURE -> Runtime_failure
  | Keeper_tool_calls_graphql_t.WORKFLOW_REJECTION -> Workflow_rejection
  | Keeper_tool_calls_graphql_t.OPERATOR_CANCELLED -> Operator_cancelled

let tool_execution_mode_of_graphql = function
  | Keeper_tool_calls_graphql_t.CONCURRENT -> Concurrent
  | Keeper_tool_calls_graphql_t.SERIAL -> Serial

let tool_call_outcome_of_lookup = function
  | Keeper_tool_call_lookup_graphql_t.SUCCEEDED -> Succeeded
  | Keeper_tool_call_lookup_graphql_t.DEFERRED -> Deferred
  | Keeper_tool_call_lookup_graphql_t.FAILED -> Failed
  | Keeper_tool_call_lookup_graphql_t.UNSETTLED -> Unsettled
  | Keeper_tool_call_lookup_graphql_t.MALFORMED -> Malformed

let tool_failure_class_of_lookup = function
  | Keeper_tool_call_lookup_graphql_t.DEPENDENCY_UNAVAILABLE -> Dependency_unavailable
  | Keeper_tool_call_lookup_graphql_t.POLICY_REJECTION -> Policy_rejection
  | Keeper_tool_call_lookup_graphql_t.RUNTIME_FAILURE -> Runtime_failure
  | Keeper_tool_call_lookup_graphql_t.WORKFLOW_REJECTION -> Workflow_rejection
  | Keeper_tool_call_lookup_graphql_t.OPERATOR_CANCELLED -> Operator_cancelled

let tool_execution_mode_of_lookup = function
  | Keeper_tool_call_lookup_graphql_t.CONCURRENT -> Concurrent
  | Keeper_tool_call_lookup_graphql_t.SERIAL -> Serial

let tool_file_target_of_lines ~path ~lines =
  let* path = required_text ~what:"keeperToolCalls fileTarget.path" path in
  let* lines =
    match lines with
    | None -> Ok None
    | Some (start_line, end_line) ->
        if start_line >= 1 && end_line >= start_line then
          Ok (Some (start_line, end_line))
        else
          Error
            (Printf.sprintf "file_target lines %d..%d are not a 1-based range"
               start_line end_line)
  in
  Ok { path; lines }

(* The two reads select the same call fields from two atdgen modules, so each
   record type is its own; this builds the one entry both decode to. *)
let tool_call_entry_of_fields ~ts ~tool ~execution_id ~tool_use_id ~turn_kind
    ~duration_ms ~outcome ~failure_class ~execution_mode ~batch_index
    ~batch_size ~definition_source ~input_json ~output ~result_bytes
    ~truncated_to ~file_target =
  let* tool = required_text ~what:"keeperToolCalls tool" tool in
  let* input =
    try Ok (Yojson.Safe.from_string input_json)
    with Yojson.Json_error msg ->
      Error ("keeperToolCalls inputJson is not JSON: " ^ msg)
  in
  Ok
    {
      ts_unix = ts;
      tool;
      execution_id = Option.bind execution_id nonblank_text;
      tool_use_id = Option.bind tool_use_id nonblank_text;
      turn_kind = Option.bind turn_kind nonblank_text;
      duration_ms;
      outcome;
      failure_class;
      execution_mode;
      batch_index;
      batch_size;
      definition_source = Option.bind definition_source nonblank_text;
      input;
      output;
      original_bytes = result_bytes;
      truncated_to;
      file_target;
    }

let decode_page_call (c : Keeper_tool_calls_graphql_t.call) =
  let* file_target =
    match c.file_target with
    | None -> Ok None
    | Some target ->
        Result.map Option.some
          (tool_file_target_of_lines ~path:target.path
             ~lines:
               (Option.map
                  (fun (l : Keeper_tool_calls_graphql_t.line_range) ->
                    (l.start_line, l.end_line))
                  target.lines))
  in
  tool_call_entry_of_fields ~ts:c.ts ~tool:c.tool ~execution_id:c.execution_id
    ~tool_use_id:c.tool_use_id ~turn_kind:c.turn_kind
    ~duration_ms:c.duration_ms
    ~outcome:(tool_call_outcome_of_graphql c.outcome)
    ~failure_class:(Option.map tool_failure_class_of_graphql c.failure_class)
    ~execution_mode:(Option.map tool_execution_mode_of_graphql c.execution_mode)
    ~batch_index:c.batch_index ~batch_size:c.batch_size
    ~definition_source:c.definition_source ~input_json:c.input_json
    ~output:c.output ~result_bytes:c.result_bytes ~truncated_to:c.truncated_to
    ~file_target

let decode_lookup_call (c : Keeper_tool_call_lookup_graphql_t.call) =
  let* file_target =
    match c.file_target with
    | None -> Ok None
    | Some target ->
        Result.map Option.some
          (tool_file_target_of_lines ~path:target.path
             ~lines:
               (Option.map
                  (fun (l : Keeper_tool_call_lookup_graphql_t.line_range) ->
                    (l.start_line, l.end_line))
                  target.lines))
  in
  tool_call_entry_of_fields ~ts:c.ts ~tool:c.tool ~execution_id:c.execution_id
    ~tool_use_id:c.tool_use_id ~turn_kind:c.turn_kind
    ~duration_ms:c.duration_ms
    ~outcome:(tool_call_outcome_of_lookup c.outcome)
    ~failure_class:(Option.map tool_failure_class_of_lookup c.failure_class)
    ~execution_mode:(Option.map tool_execution_mode_of_lookup c.execution_mode)
    ~batch_index:c.batch_index ~batch_size:c.batch_size
    ~definition_source:c.definition_source ~input_json:c.input_json
    ~output:c.output ~result_bytes:c.result_bytes ~truncated_to:c.truncated_to
    ~file_target

(* Newest first, so the latest calls appear at the top. *)
let newest_first entries =
  List.sort
    (fun (a : tool_call_entry) (b : tool_call_entry) ->
      Float.compare b.ts_unix a.ts_unix)
    entries

let decode_keeper_tool_calls json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_tool_calls_graphql_t.query_root) =
    try
      Ok
        (Keeper_tool_calls_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper tool calls GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper tool calls GraphQL JSON error: " ^ msg)
  in
  let page = root.keeper_tool_calls in
  let* keeper = required_text ~what:"keeperToolCalls keeper" page.keeper in
  let* count = nonnegative ~what:"keeperToolCalls count" page.count in
  let* entries = decode_list "calls" decode_page_call page.calls in
  Ok
    {
      keeper;
      count;
      health = nonblank_text page.health;
      stale_reason = Option.bind page.stale_reason nonblank_text;
      entries = newest_first entries;
    }

(* The lookup answers the calls of the named execution ids and nothing about
   the Keeper's source, so the page carries no health. *)
let decode_keeper_tool_call_lookup ~keeper json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_tool_call_lookup_graphql_t.query_root) =
    try
      Ok
        (Keeper_tool_call_lookup_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper tool call lookup GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper tool call lookup GraphQL JSON error: " ^ msg)
  in
  let* entries =
    decode_list "calls" decode_lookup_call root.keeper_tool_calls_by_execution_ids
  in
  Ok
    {
      keeper;
      count = List.length entries;
      health = None;
      stale_reason = None;
      entries = newest_first entries;
    }

type tool_result_unavailable =
  | Turn_untraced
  | Original_not_retained

let tool_result_unavailable_say = function
  | Turn_untraced ->
      Masc_tui_core.Say.make ~ko:"이 호출이 든 턴이 원본 기록 없이 끝났습니다"
        ~en:"The call's turn ended without a raw trace"
  | Original_not_retained ->
      Masc_tui_core.Say.make ~ko:"저장소에 이 원본이 더 이상 없습니다"
        ~en:"The stored original is no longer retained"

type tool_result_response =
  | Tool_result_pending
  | Tool_result_unavailable of tool_result_unavailable
  | Tool_result_page of {
      keeper : string;
      execution_id : string;
      source_id : string;
      body_sha256 : string;
      recorded_bytes : int;
      is_error : bool;
      offset : int;
      next_offset : int;
      total_bytes : int;
      eof : bool;
      content : string;
      encoding : string;
    }

let decode_tool_result json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* execution_id = required_nonblank_string body "execution_id" in
  let* state = required_nonblank_string body "state" in
  match state with
  | "pending" -> Ok Tool_result_pending
  | "unavailable" -> (
      let* reason = required_string_field body "reason" in
      match reason with
      | "turn_untraced" -> Ok (Tool_result_unavailable Turn_untraced)
      | "original_not_retained" ->
          Ok (Tool_result_unavailable Original_not_retained)
      | other -> Error ("unknown tool result unavailable reason: " ^ other))
  | "page" ->
      let* source_id = required_nonblank_string body "source_id" in
      let* body_sha256 = required_nonblank_string body "body_sha256" in
      let* recorded_bytes =
        required_nonnegative_int_field body "recorded_bytes"
      in
      let* is_error = required_bool_field body "is_error" in
      let* page = required_object_field body "page" in
      let* offset = required_nonnegative_int_field page "offset" in
      let* next_offset = required_nonnegative_int_field page "next_offset" in
      let* total_bytes = required_nonnegative_int_field page "total_bytes" in
      let* eof = required_bool_field page "eof" in
      let* content = required_string_field page "content" in
      let* encoding = required_nonblank_string page "encoding" in
      Ok
        (Tool_result_page
           {
             keeper;
             execution_id;
             source_id;
             body_sha256;
             recorded_bytes;
             is_error;
             offset;
             next_offset;
             total_bytes;
             eof;
             content;
             encoding;
           })
  | other -> Error ("unknown tool-result state: " ^ other)

let max_unfold_depth = 4
let max_unfold_string_bytes = 131_072
let max_unfold_calls = 64

let unfold_json_strings (json : Yojson.Safe.t) : Yojson.Safe.t =
  let remaining = ref max_unfold_calls in
  let rec go ~depth (node : Yojson.Safe.t) : Yojson.Safe.t =
    if depth <= 0 || !remaining <= 0 then node
    else
      match node with
      | `Assoc fields ->
          `Assoc (List.map (fun (k, v) -> (k, go ~depth:(depth - 1) v)) fields)
      | `List items -> `List (List.map (go ~depth:(depth - 1)) items)
      | `String text ->
          let trimmed = String.trim text in
          let len = String.length trimmed in
          if
            len >= 2
            && len <= max_unfold_string_bytes
            && !remaining > 0
            && (Char.equal trimmed.[0] '{' || Char.equal trimmed.[0] '[')
          then begin
            decr remaining;
            match Yojson.Safe.from_string trimmed with
            | (`Assoc _ | `List _) as doc -> go ~depth:(depth - 1) doc
            | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
                node
            | exception Yojson.Json_error _ -> node
          end
          else node
      | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> node
  in
  go ~depth:max_unfold_depth json

(* --- Wave 3: Keeper Logs/Metrics & OAuth/GitHub Identity --- *)

let keeper_metrics_path ~keeper =
  Keeper_metrics_graphql_query.get_path ~keeper:(String.trim keeper)

let keeper_sandbox_logs_path ~keeper ?(tail = 200) () =
  Printf.sprintf "/api/v1/gate/keeper-sandbox-logs?name=%s&tail=%d"
    (percent_encode keeper) (max 1 tail)

let oauth_providers_path = "/api/v1/keepers/oauth/providers"

let oauth_attached_tools_path ~keeper =
  "/api/v1/keepers/oauth/attached-tools?keeper=" ^ percent_encode keeper

let oauth_attempt_status_path ~keeper ~provider ~attempt_id =
  Printf.sprintf
    "/api/v1/keepers/oauth/attempt-status?keeper=%s&provider=%s&attempt_id=%s"
    (percent_encode keeper) (percent_encode provider) (percent_encode attempt_id)

let oauth_login_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/oauth-login" (percent_encode keeper)

let oauth_identity_refresh_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/identity-refresh" (percent_encode keeper)

let oauth_identity_switch_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/identity-switch" (percent_encode keeper)

let oauth_disconnect_path = "/api/v1/keepers/oauth/disconnect"

let github_identity_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/github-identity" (percent_encode keeper)

let github_login_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/github-login" (percent_encode keeper)

let github_token_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/github-token" (percent_encode keeper)

type keeper_metrics_point = {
  ts_unix : float;
  trace_id : string;
  channel : string;
  latency_ms : int;
  cost_usd : float option;
  work_kind : string;
  tool_call_count : int;
  tools_used : string list;
  message_count : int option;
}

type keeper_metrics_snapshot = {
  keeper : string;
  sample_points : int;
  turn_points : int;
  heartbeat_points : int;
  proactive_points : int;
  tool_call_count : int;
  scanned_rows : int;
  skipped_rows : int;
  top_tools : (string * int) list;
  series : keeper_metrics_point list;
}

type sandbox_log_instance = {
  instance_id : string;
  instance_name : string;
  running : bool option;
  stdout : string;
  stderr : string;
  error : string option;
}

type keeper_sandbox_logs = {
  keeper : string;
  backend : string option;
  state : string;
  reason : string option;
  tail : int;
  instances : sandbox_log_instance list;
}

type oauth_provider_row = {
  id : string;
  label : string;
  app_state_kind : string;
  problem : string option;
  callback_url : string option;
}

type oauth_providers_snapshot = {
  providers : oauth_provider_row list;
  callback_url : string option;
  callback_problem : string option;
}

(** One account of a service a Keeper holds a catalog for. *)
type oauth_attached_account =
  | Account_held of { account : string; tool_count : int }
  | Account_unreadable of { account : string; problem : string }

(** A service's accounts, or why its account folders could not be listed: an
    unlisted service may hold accounts besides [default]. *)
type oauth_attached_accounts =
  | Accounts_listed of oauth_attached_account list
  | Accounts_unlisted of string

type oauth_attached_provider = {
  provider : string;
  provider_label : string;
  attached : bool;
      (** Whether the [default] account is attached; [tools] are its. *)
  accounts : oauth_attached_accounts;
      (** Every account holding a catalog, [default] first. A row of a
          service that keeps one login lists none. *)
  app_state_kind : string;
  enabled : bool option;
  switch_problem : string option;
  also_on : string list;
  discovered_at : float option;
  tools : string list;
  problem : string option;
}

type oauth_attached_tools_snapshot = {
  keeper : string;
  providers : oauth_attached_provider list;
}

type oauth_attempt_state =
  | Oauth_completed
  | Oauth_active
  | Oauth_settled_other
  | Oauth_other of string

let classify_oauth_attempt_kind kind =
  match String.lowercase_ascii (String.trim kind) with
  | "completed" | "complete" -> Oauth_completed
  | "awaiting_consent" | "callback_admitted" -> Oauth_active
  | "failed"
  | "canceled"
  | "cancelled"
  | "expired"
  | "error"
  | "denied"
  | "unavailable"
  | "superseded"
  | "credential_publication_incomplete" ->
      Oauth_settled_other
  | other -> Oauth_other other

type oauth_attempt_status = {
  kind : string;
  expires_in : float option;
  detail : string option;
}

type oauth_login_result =
  | Oauth_login_exchange of {
      provider : string;
      provider_label : string;
      authorize_url : string;
      attempt_id : string;
      expires_in : float option;
    }
  | Oauth_login_direct of {
      provider : string;
      provider_label : string;
      tool_count : int;
      message : string;
    }

type github_auth_probe = {
  authenticated : bool;
  login : string option;
  scopes : string list;
  error : string option;
}

type github_identity_observation = {
  keeper : string;
  hostname : string;
  config_dir : string;
  projected_token_env_names : string list;
  stored : github_auth_probe;
  effective : github_auth_probe;
  effective_probe_scope : string;
  checked_at_unix : float;
}

let int_or_0_kc json key =
  match optional_int_field json key with Ok (Some n) -> n | Ok None | Error _ -> 0

let float_or_0_kc json key =
  match optional_finite_float json key with
  | Ok (Some f) -> f
  | Ok None | Error _ -> 0.0

(* The strings the metrics screen shows for a turn point's channel. *)
let keeper_metrics_channel_token : Keeper_metrics_graphql_t.channel -> string =
  function
  | Reactive -> "turn"
  | Scheduled_autonomous -> "scheduled_autonomous"

let decode_keeper_metrics_point (p : Keeper_metrics_graphql_t.point) =
  let* trace_id = required_text ~what:"keeperMetrics traceId" p.trace_id in
  let* latency_ms = nonnegative ~what:"keeperMetrics latencyMs" p.latency_ms in
  let* tool_call_count =
    nonnegative ~what:"keeperMetrics toolCallCount" p.tool_call_count
  in
  let* message_count =
    match p.message_count with
    | None -> Ok None
    | Some n ->
        Result.map Option.some (nonnegative ~what:"keeperMetrics messageCount" n)
  in
  Ok
    {
      ts_unix = p.ts_unix;
      trace_id;
      channel = keeper_metrics_channel_token p.channel;
      latency_ms;
      cost_usd = p.cost_usd;
      work_kind = p.work_kind;
      tool_call_count;
      tools_used = p.tools_used;
      message_count;
    }

let decode_keeper_metrics_tool (t : Keeper_metrics_graphql_t.tool_count) =
  let* tool = required_text ~what:"keeperMetrics topTools tool" t.tool in
  let* count = nonnegative ~what:"keeperMetrics topTools count" t.count in
  Ok (tool, count)

let decode_keeper_metrics json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_metrics_graphql_t.query_root) =
    try
      Ok
        (Keeper_metrics_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper metrics GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper metrics GraphQL JSON error: " ^ msg)
  in
  let metrics = root.keeper_metrics in
  let summary = metrics.summary in
  let* keeper = required_text ~what:"keeperMetrics keeper" metrics.keeper in
  let* sample_points =
    nonnegative ~what:"keeperMetrics samplePoints" summary.sample_points
  in
  let* turn_points =
    nonnegative ~what:"keeperMetrics turnPoints" summary.turn_points
  in
  let* heartbeat_points =
    nonnegative ~what:"keeperMetrics heartbeatPoints" summary.heartbeat_points
  in
  let* proactive_points =
    nonnegative ~what:"keeperMetrics proactivePoints" summary.proactive_points
  in
  let* tool_call_count =
    nonnegative ~what:"keeperMetrics toolCallCount" summary.tool_call_count
  in
  let* scanned_rows =
    nonnegative ~what:"keeperMetrics scannedRows" metrics.scanned_rows
  in
  let* skipped_rows =
    nonnegative ~what:"keeperMetrics skippedRows" metrics.skipped_rows
  in
  let* top_tools =
    decode_list "topTools" decode_keeper_metrics_tool summary.top_tools
  in
  let* series =
    decode_list "series" decode_keeper_metrics_point metrics.series
  in
  Ok
    {
      keeper;
      sample_points;
      turn_points;
      heartbeat_points;
      proactive_points;
      tool_call_count;
      scanned_rows;
      skipped_rows;
      top_tools;
      series;
    }

let decode_sandbox_log_instance json =
  let instance_id =
    match optional_string_field json "instance_id" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let instance_name =
    match optional_string_field json "instance_name" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> instance_id
  in
  let* running = optional_bool_field json "running" in
  let stdout =
    match optional_string_field json "stdout" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let stderr =
    match optional_string_field json "stderr" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let* error = optional_nonblank_string json "error" in
  Ok { instance_id; instance_name; running; stdout; stderr; error }

let decode_keeper_sandbox_logs json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* backend = optional_nonblank_string body "backend" in
  let state =
    match optional_nonblank_string body "state" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> "no_instance"
  in
  let* reason = optional_nonblank_string body "reason" in
  let tail = int_or_0_kc body "tail" in
  let* inst_items = optional_list_field body "instances" in
  let* instances =
    decode_list "instances" decode_sandbox_log_instance inst_items
  in
  Ok { keeper; backend; state; reason; tail; instances }

let extract_app_state json =
  match optional_object_field json "app_state" with
  | Ok (Some a) ->
      let kind =
        match optional_nonblank_string a "kind" with
        | Ok (Some s) -> s
        | Ok None | Error _ -> "none"
      in
      let prob =
        match optional_nonblank_string a "problem" with Ok v -> v | Error _ -> None
      in
      (kind, prob)
  | Ok None | Error _ -> ("none", None)

let decode_oauth_provider_row json =
  let* id = required_nonblank_string json "id" in
  let label =
    match optional_nonblank_string json "label" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> id
  in
  let app_state_kind, app_problem = extract_app_state json in
  let top_problem =
    match optional_nonblank_string json "problem" with Ok v -> v | Error _ -> None
  in
  let problem =
    match top_problem with Some _ as p -> p | None -> app_problem
  in
  let callback_url =
    match optional_object_field json "callback" with
    | Ok (Some cb) -> (
        match optional_nonblank_string cb "url" with Ok v -> v | Error _ -> None)
    | Ok None | Error _ -> None
  in
  Ok { id; label; app_state_kind; problem; callback_url }

let decode_oauth_providers json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = optional_list_field body "providers" in
  let* providers = decode_list "providers" decode_oauth_provider_row items in
  let callback_url, callback_problem =
    match optional_object_field body "callback" with
    | Ok (Some cb) ->
        let u =
          match optional_nonblank_string cb "url" with Ok v -> v | Error _ -> None
        in
        let p =
          match optional_nonblank_string cb "problem" with
          | Ok v -> v
          | Error _ -> None
        in
        (u, p)
    | Ok None | Error _ -> (None, None)
  in
  Ok { providers; callback_url; callback_problem }

let default_account = "default"

let oauth_account_name = function
  | Account_held { account; _ } | Account_unreadable { account; _ } -> account

let accounts_apart = function
  | Accounts_unlisted _ -> []
  | Accounts_listed accounts ->
      let apart = function
        | Account_unreadable _ -> true
        | Account_held { account; _ } -> not (String.equal account default_account)
      in
      if List.exists apart accounts then accounts else []

let account_scoped ~provider ~account =
  if String.equal account default_account then provider else provider ^ " · " ^ account

let decode_oauth_attached_account json =
  let* account = required_nonblank_string json "account" in
  let* problem = optional_nonblank_string json "problem" in
  match problem with
  | Some problem -> Ok (Account_unreadable { account; problem })
  | None ->
      let* tool_count = required_nonnegative_int_field json "tool_count" in
      Ok (Account_held { account; tool_count })

let decode_oauth_attached_provider json =
  let* provider = required_nonblank_string json "provider" in
  let provider_label =
    match optional_nonblank_string json "provider_label" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> provider
  in
  let attached =
    match optional_bool_field json "attached" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> false
  in
  let app_state_kind, app_prob = extract_app_state json in
  let* enabled = optional_bool_field json "enabled" in
  let* switch_problem = optional_nonblank_string json "switch_problem" in
  let* also_on = optional_string_list json "also_on" in
  let* discovered_at = optional_finite_float json "discovered_at" in
  let* tools = optional_string_list json "tools" in
  let* accounts_problem = optional_nonblank_string json "accounts_problem" in
  let* accounts =
    match accounts_problem with
    | Some problem -> Ok (Accounts_unlisted problem)
    | None ->
        let* items = optional_list_field json "accounts" in
        let* accounts = decode_list "accounts" decode_oauth_attached_account items in
        Ok (Accounts_listed accounts)
  in
  let top_prob =
    match optional_nonblank_string json "problem" with Ok v -> v | Error _ -> None
  in
  let problem = match top_prob with Some _ as p -> p | None -> app_prob in
  Ok
    {
      provider;
      provider_label;
      attached;
      accounts;
      app_state_kind;
      enabled;
      switch_problem;
      also_on;
      discovered_at;
      tools;
      problem;
    }

let decode_oauth_attached_tools json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* items = optional_list_field body "providers" in
  let* providers = decode_list "providers" decode_oauth_attached_provider items in
  Ok { keeper; providers }

let decode_oauth_attempt_status json =
  let* _, body = unwrap_v2_or_raw json in
  let* kind = required_nonblank_string body "kind" in
  let* expires_in = optional_finite_float body "expires_in" in
  let detail =
    match optional_nonblank_string body "error" with
    | Ok (Some s) -> Some s
    | Ok None | Error _ -> (
        match optional_nonblank_string body "detail" with
        | Ok v -> v
        | Error _ -> None)
  in
  Ok { kind; expires_in; detail }

let decode_oauth_login_result json =
  let* _, body = unwrap_v2_or_raw json in
  let* provider = required_nonblank_string body "provider" in
  let provider_label =
    match optional_nonblank_string body "provider_label" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> provider
  in
  match optional_nonblank_string body "authorize_url" with
  | Ok (Some authorize_url) ->
      let* attempt_id = required_nonblank_string body "attempt_id" in
      let* expires_in = optional_finite_float body "expires_in" in
      Ok
        (Oauth_login_exchange
           { provider; provider_label; authorize_url; attempt_id; expires_in })
  | Ok None | Error _ ->
      let tool_count = int_or_0_kc body "tool_count" in
      let message =
        match optional_string_field body "message" with
        | Ok (Some s) -> s
        | Ok None | Error _ -> "Connected"
      in
      Ok (Oauth_login_direct { provider; provider_label; tool_count; message })

let decode_github_auth_probe json =
  let authenticated =
    match optional_bool_field json "authenticated" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> false
  in
  let* login = optional_nonblank_string json "login" in
  let* scopes = optional_string_list json "scopes" in
  let* error = optional_nonblank_string json "error" in
  Ok { authenticated; login; scopes; error }

let decode_github_identity json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let hostname =
    match optional_nonblank_string body "hostname" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> "github.com"
  in
  let config_dir =
    match optional_string_field body "config_dir" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let* projected_token_env_names =
    optional_string_list body "projected_token_env_names"
  in
  let* stored_obj = required_object_field body "stored" in
  let* stored = decode_github_auth_probe stored_obj in
  let* eff_obj = required_object_field body "effective" in
  let* effective = decode_github_auth_probe eff_obj in
  let effective_probe_scope =
    match optional_string_field body "effective_probe_scope" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let checked_at_unix = float_or_0_kc body "checked_at_unix" in
  Ok
    {
      keeper;
      hostname;
      config_dir;
      projected_token_env_names;
      stored;
      effective;
      effective_probe_scope;
      checked_at_unix;
    }

let account_fields account =
  if String.equal account default_account then [] else [ ("account", `String account) ]

let encode_oauth_provider_body ~provider ~account =
  `Assoc (("provider", `String provider) :: account_fields account)

let encode_oauth_switch_body ~provider ~enabled =
  `Assoc [ ("provider", `String provider); ("enabled", `Bool enabled) ]

let encode_oauth_disconnect_body ~keeper ~provider ~account =
  `Assoc
    ([ ("keeper", `String keeper); ("provider", `String provider) ]
    @ account_fields account)

let encode_github_token_body ~token ?hostname () =
  `Assoc
    (("token", `String token)
    ::
    (match hostname with
    | Some h when not (String.equal (String.trim h) "") ->
        [ ("hostname", `String (String.trim h)) ]
    | Some _ | None -> []))

(* --- Wave 4 Layer 1: Per-Turn Flow, Checkpoints, Operator Note & Control --- *)

let keeper_turn_flow_path ~keeper ~trace_id ~turn_id ?cursor ?(limit = 500) () =
  let path = Printf.sprintf "/api/v1/keepers/%s/runtime-trace?trace_id=%s&turn_id=%d&limit=%d"
    (percent_encode keeper) (percent_encode trace_id) turn_id
    (max 1 (min 500 limit)) in
  match cursor with None -> path | Some token -> path ^ "&cursor=" ^ percent_encode token

let keeper_checkpoints_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/checkpoints" (percent_encode keeper)

let keeper_checkpoints_read_path ~keeper =
  Keeper_checkpoints_graphql_query.get_path ~keeper:(String.trim keeper)

let keeper_operator_note_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/operator-note" (percent_encode keeper)

let keeper_boot_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/boot" (percent_encode keeper)

let keeper_up_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/up" (percent_encode keeper)

let keeper_shutdown_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/shutdown" (percent_encode keeper)

let keeper_reset_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/reset" (percent_encode keeper)

let keeper_clear_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/clear" (percent_encode keeper)

let keeper_directive_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/directive" (percent_encode keeper)

let keeper_run_next_path = "/api/v1/keepers/turn/run-next"

type turn_intake_source = {
  stimulus_id : string;
  source_kind : string option;
  snapshot_ref : string;
  admitted_revision : string;
  first_admitted_at : float option;
}

type turn_intake_state =
  | Intake_observed of {
      channel : string option;
      sources : turn_intake_source list;
    }
  | Intake_not_recorded of string
  | Intake_unavailable of string
  | Intake_ambiguous of int

type turn_source_receipt = {
  transition_id : string;
  event_id : string;
  applied_at : float;
  kind : string;
}

type turn_source_outcome = {
  stimulus_id : string;
  snapshot_ref : string;
  admitted_revision : string;
  receipts : turn_source_receipt list;
}

type turn_source_outcomes =
  | Outcomes_observed of {
      observed_at : float;
      coverage_state : string;
      rows_inspected : int;
      sources : turn_source_outcome list;
    }
  | Outcomes_unavailable of string

type turn_flow_status =
  | Flow_ok of string
  | Flow_failed of string
  | Flow_active of string

let turn_flow_status_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "ok" | "completed" | "succeeded" -> Flow_ok raw
  | "error" | "failed" -> Flow_failed raw
  | _ -> Flow_active raw

let turn_flow_status_to_string = function
  | Flow_ok s | Flow_failed s | Flow_active s -> s

type turn_flow_event = {
  event : string;
  status : turn_flow_status;
  runtime_id : string option;
  routing_action : string option;
  routing_reason : string option;
}

type turn_flow = {
  keeper : string;
  trace_id : string;
  turn_id : int;
  intake : turn_intake_state;
  outcomes : turn_source_outcomes;
  older_cursor : string option;
  events : turn_flow_event list;
}

let decode_turn_intake_source json =
  let* stimulus_id = required_nonblank_string json "stimulus_id" in
  let* source_kind = optional_nonblank_string json "source_kind" in
  let* snapshot_ref = required_nonblank_string json "source_snapshot_ref" in
  let* admitted_revision = required_nonblank_string json "admitted_revision" in
  let* first_admitted_at = optional_finite_float json "first_admitted_at" in
  Ok { stimulus_id; source_kind; snapshot_ref; admitted_revision; first_admitted_at }

let decode_turn_source_receipt json =
  let* transition_id = required_nonblank_string json "transition_id" in
  let* event_id = required_nonblank_string json "event_id" in
  let* applied_at = required_finite_float json "applied_at" in
  let* kind = required_nonblank_string json "kind" in
  Ok { transition_id; event_id; applied_at; kind }

let decode_turn_source_outcome json =
  let* stimulus_id = required_nonblank_string json "stimulus_id" in
  let* snapshot_ref = required_nonblank_string json "source_snapshot_ref" in
  let* admitted_revision = required_nonblank_string json "admitted_revision" in
  let* raw_receipts = required_list_field json "receipts" in
  let* receipts = decode_list "receipts" decode_turn_source_receipt raw_receipts in
  Ok { stimulus_id; snapshot_ref; admitted_revision; receipts }

let decode_turn_source_outcomes raw =
  match raw with
  | `Null -> Outcomes_unavailable "source_outcomes not recorded on this server"
  | `Assoc _ -> (
      match optional_nonblank_string raw "state" with
      | Ok (Some "unavailable") ->
          let reason =
            match optional_nonblank_string raw "reason" with
            | Ok (Some r) -> r
            | Ok None | Error _ -> "unavailable"
          in
          Outcomes_unavailable reason
      | Ok (Some "observed") -> (
          let res =
            let* observed_at = required_finite_float raw "observed_at" in
            let* cov = required_object_field raw "coverage" in
            let* coverage_state = required_nonblank_string cov "state" in
            let* rows_inspected = required_nonnegative_int_field cov "rows_inspected" in
            let* raw_sources = required_list_field raw "sources" in
            let* sources =
              decode_list "source_outcomes.sources" decode_turn_source_outcome
                raw_sources
            in
            Ok (Outcomes_observed { observed_at; coverage_state; rows_inspected; sources })
          in
          match res with Ok o -> o | Error e -> Outcomes_unavailable e)
      | Ok (Some other) -> Outcomes_unavailable ("unknown outcomes state: " ^ other)
      | Ok None | Error _ -> Outcomes_unavailable "malformed source_outcomes")
  | _ -> Outcomes_unavailable "malformed source_outcomes"

let decode_turn_flow ~keeper ~trace_id ~turn_id json =
  let* _, body = unwrap_v2_or_raw json in
  let* resp_keeper = required_nonblank_string body "keeper" in
  let* resp_trace = required_nonblank_string body "trace_id" in
  let* resp_turn = optional_int_field body "turn_id" in
  if
    not
      (String.equal resp_keeper keeper
       && String.equal resp_trace trace_id
       && Option.equal Int.equal resp_turn (Some turn_id))
  then
    Error
      (Printf.sprintf "runtime-trace mismatch: expected %s %s#%d" keeper
         trace_id turn_id)
  else
    let* manifest_total_rows_exact =
      optional_bool_field body "manifest_total_rows_exact"
    in
    let* older_cursor = optional_nonblank_string body "older_cursor" in
    let* raw_rows = optional_list_field body "manifest_rows" in
    let* row_checks =
      decode_list "manifest_rows"
        (fun row ->
          let* rk = optional_nonblank_string row "keeper_name" in
          let* rt = optional_nonblank_string row "trace_id" in
          let* rturn = optional_int_field row "keeper_turn_id" in
          let mismatch =
            (match rk with Some k -> not (String.equal k keeper) | None -> false)
            || (match rt with Some t -> not (String.equal t trace_id) | None -> false)
            || (match rturn with Some n -> not (Int.equal n turn_id) | None -> false)
          in
          if mismatch then Error "runtime-trace contains a row for another keeper turn"
          else
            let* event = required_nonblank_string row "event" in
            let* status_opt = optional_nonblank_string row "status" in
            let status =
              turn_flow_status_of_string
                (Option.value ~default:"unknown" status_opt)
            in
            let* runtime_id = optional_nonblank_string row "runtime_id" in
            let* dec_opt = optional_object_field row "decision" in
            let* routing_action, routing_reason =
              match dec_opt with
              | None -> Ok (None, None)
              | Some d ->
                  let* act = optional_nonblank_string d "routing_action" in
                  let* rsn = optional_nonblank_string d "routing_reason" in
                  Ok (act, rsn)
            in
            Ok
              ( { event; status; runtime_id; routing_action; routing_reason },
                dec_opt ))
        raw_rows
    in
    let events = List.map fst row_checks in
    let starts =
      List.filter (fun (ev, _) -> String.equal ev.event "turn_started") row_checks
    in
    let scanned_starts =
      match optional_object_field body "runtime_lens" with
      | Ok (Some lens) -> (
          match optional_object_field lens "axes" with
          | Ok (Some axes) -> (
              match optional_object_field axes "lifecycle" with
              | Ok (Some lc) -> (
                  match optional_int_field lc "turn_started_count" with
                  | Ok (Some n) when n >= 0 -> Some n
                  | Ok _ | Error _ -> None)
              | Ok None | Error _ -> None)
          | Ok None | Error _ -> None)
      | Ok None | Error _ -> None
    in
    let observed_starts =
      Int.max (List.length starts) (Option.value ~default:0 scanned_starts)
    in
    let diag_ok =
      match optional_object_field body "manifest_scan_diagnostics" with
      | Ok (Some d) -> (
          let schema_ok =
            match optional_nonblank_string d "schema" with
            | Ok (Some s) ->
                String.equal s "keeper.runtime_manifest_scan_diagnostics.v1"
            | Ok None | Error _ -> false
          in
          match
            ( required_nonnegative_int_field d "invalid_manifest_row_count",
              required_nonnegative_int_field d "invalid_json_row_count",
              required_nonnegative_int_field d
                "unsupported_event_unattributed_count" )
          with
          | Ok bad1, Ok bad2, Ok bad3 ->
              schema_ok && bad1 = 0 && bad2 = 0 && bad3 = 0
          | (Error _, _, _) | (_, Error _, _) | (_, _, Error _) -> false)
      | Ok None | Error _ -> false
    in
    let* intake =
      if observed_starts > 1 then Ok (Intake_ambiguous observed_starts)
      else if manifest_total_rows_exact <> Some true then
        Ok
          (Intake_unavailable
             (if manifest_total_rows_exact = Some false then
                "partial manifest scan: cannot prove single turn start"
              else "manifest scan completeness unrecorded"))
      else if not diag_ok then
        Ok (Intake_unavailable "manifest scan diagnostics report unreadable rows")
      else
        match scanned_starts with
        | Some n when not (Int.equal n (List.length starts)) ->
            Ok (Intake_unavailable "scanned start count mismatches returned rows")
        | Some _ | None -> (
            match starts with
            | [] -> Ok (Intake_not_recorded "no turn_started row in scan range")
            | (_, None) :: _ ->
                Ok (Intake_not_recorded "turn_started decision missing")
            | (_, Some dec) :: _ ->
                if not (has_field dec "intake_sources") then
                  Ok (Intake_not_recorded "no intake_sources recorded")
                else
                  let* raw_srcs = required_list_field dec "intake_sources" in
                  let* sources =
                    decode_list "intake_sources" decode_turn_intake_source raw_srcs
                  in
                  let* channel = optional_nonblank_string dec "channel" in
                  Ok (Intake_observed { channel; sources }))
    in
    let outcomes =
      match intake with
      | Intake_observed _ ->
          if has_field body "source_outcomes" then
            decode_turn_source_outcomes (member "source_outcomes" body)
          else Outcomes_unavailable "source_outcomes not recorded"
      | Intake_not_recorded _ | Intake_unavailable _ | Intake_ambiguous _ ->
          Outcomes_unavailable "exact turn intake required to join outcomes"
    in
    Ok
      {
        keeper;
        trace_id;
        turn_id;
        intake;
        outcomes;
        older_cursor;
        events;
      }

type checkpoint_summary = {
  snapshot_id : string;
  source_kind : string;
  is_current : bool;
  status : string;
  created_at : float option;
  message_count : int option;
  system_prompt_present : bool option;
  latest_preview : string option;
  size_bytes : int option;
  error_kind : string option;
  error_detail : string option;
}

type keeper_checkpoints_inventory = {
  keeper : string;
  trace_id : string;
  current_status : string;
  current : checkpoint_summary option;
  current_error_kind : string option;
  current_error_detail : string option;
  history : checkpoint_summary list;
  history_errors : checkpoint_summary list;
}

type checkpoint_purge_report = {
  messages_before : int;
  messages_after : int;
  bytes_before : int;
  bytes_after : int;
  bytes_removed : int;
  reasoning_blocks_stripped : int;
  tool_results_cleared : int;
  messages_dropped_at_structural_break : int;
}

type checkpoint_purge_result = {
  action : string;
  keeper : string;
  trace_id : string;
  apply_allowed : bool;
  applied : bool;
  backup_path : string option;
  report : checkpoint_purge_report;
  warnings : string list;
  inventory : keeper_checkpoints_inventory option;
}

type checkpoint_delete_result = {
  deleted : string list;
  missing : string list;
  refused : string list;
  failed : string list;
  inventory : keeper_checkpoints_inventory option;
}

type keeper_operator_note = {
  keeper : string;
  pending : bool;
  text : string;
  created_at : float;
  created_by : string;
  consumed_at : float option;
  consumed_turn : int option;
}

type keeper_directive =
  | Directive_pause
  | Directive_wakeup
  | Directive_resume of { operator_operation_id : string }

let string_or_json_opt json key =
  match member key json with
  | `Null -> None
  | `String s ->
      let t = String.trim s in
      if String.equal t "" then None else Some t
  | other -> Some (Yojson.Safe.to_string other)

let decode_checkpoint_summary json =
  let* snapshot_id = required_nonblank_string json "snapshot_id" in
  let* source_kind_opt = optional_nonblank_string json "source_kind" in
  let source_kind = Option.value ~default:"unknown" source_kind_opt in
  let* is_current_opt = optional_bool_field json "is_current" in
  let is_current = Option.value ~default:false is_current_opt in
  let* status_opt = optional_nonblank_string json "status" in
  let status = Option.value ~default:"unknown" status_opt in
  let* created_at = optional_finite_float json "created_at" in
  let* message_count = optional_int_field json "message_count" in
  let* system_prompt_present = optional_bool_field json "system_prompt_present" in
  let* latest_preview = optional_nonblank_string json "latest_preview" in
  let* file_stat = optional_object_field json "file_stat" in
  let* size_bytes =
    match file_stat with
    | Some st -> optional_int_field st "size_bytes"
    | None -> Ok None
  in
  let* error_kind = optional_nonblank_string json "error_kind" in
  let error_detail = string_or_json_opt json "error_detail" in
  Ok
    {
      snapshot_id;
      source_kind;
      is_current;
      status;
      created_at;
      message_count;
      system_prompt_present;
      latest_preview;
      size_bytes;
      error_kind;
      error_detail;
    }

let decode_keeper_checkpoints_inventory json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* trace_id_opt = optional_nonblank_string body "trace_id" in
  let trace_id = Option.value ~default:"" trace_id_opt in
  let* current_status_opt = optional_nonblank_string body "current_status" in
  let current_status = Option.value ~default:"missing" current_status_opt in
  let* current_obj = optional_object_field body "current" in
  let* current =
    match current_obj with
    | None -> Ok None
    | Some c -> Result.map Option.some (decode_checkpoint_summary c)
  in
  let* cur_err = optional_object_field body "current_error" in
  let current_error_kind, current_error_detail =
    match cur_err with
    | None -> (None, None)
    | Some e ->
        let k =
          match optional_nonblank_string e "kind" with
          | Ok v -> v
          | Error _ -> None
        in
        let d = string_or_json_opt e "detail" in
        (k, d)
  in
  let* raw_hist = optional_list_field body "history" in
  let* history = decode_list "history" decode_checkpoint_summary raw_hist in
  let* raw_errs = optional_list_field body "history_errors" in
  let* history_errors =
    decode_list "history_errors" decode_checkpoint_summary raw_errs
  in
  Ok
    {
      keeper;
      trace_id;
      current_status;
      current;
      current_error_kind;
      current_error_detail;
      history;
      history_errors;
    }

(* The names a checkpoint row shows, as the route spelled them. *)
let checkpoint_source_kind_token :
    Keeper_checkpoints_graphql_t.source_kind -> string = function
  | Agent_core_current -> "agent_core_current"
  | Agent_core_history -> "agent_core_history"

let checkpoint_status_token : Keeper_checkpoints_graphql_t.status -> string =
  function
  | Available -> "available"
  | Missing -> "missing"
  | Unavailable -> "unavailable"

let checkpoint_error_kind_token :
    Keeper_checkpoints_graphql_t.error_kind -> string = function
  | Kind_not_found -> "not_found"
  | Kind_superseded_version -> "superseded_version"
  | Kind_store_error -> "store_error"
  | Kind_parse_error -> "parse_error"
  | Kind_io_error -> "io_error"
  | Kind_agent_core_error -> "agent_core_error"
  | Kind_objects_invalid -> "objects_invalid"

let decode_checkpoint_wire_summary (s : Keeper_checkpoints_graphql_t.summary) =
  let* snapshot_id =
    required_text ~what:"keeperCheckpoints snapshotId" s.snapshot_id
  in
  let* message_count =
    nonnegative ~what:"keeperCheckpoints messageCount" s.message_count
  in
  let* size_bytes =
    match s.size_bytes with
    | None -> Ok None
    | Some n ->
        Result.map Option.some (nonnegative ~what:"keeperCheckpoints sizeBytes" n)
  in
  Ok
    {
      snapshot_id;
      source_kind = checkpoint_source_kind_token s.source_kind;
      is_current =
        (match s.source_kind with
        | Agent_core_current -> true
        | Agent_core_history -> false);
      status = checkpoint_status_token Keeper_checkpoints_graphql_t.Available;
      created_at = Some s.created_at;
      message_count = Some message_count;
      system_prompt_present = Some s.system_prompt_present;
      latest_preview = Option.bind s.latest_preview nonblank_text;
      size_bytes;
      error_kind = None;
      error_detail = None;
    }

let decode_checkpoint_wire_failure (f : Keeper_checkpoints_graphql_t.failure) =
  let* snapshot_id =
    required_text ~what:"keeperCheckpoints historyErrors snapshotId"
      f.snapshot_id
  in
  let* size_bytes =
    match f.size_bytes with
    | None -> Ok None
    | Some n ->
        Result.map Option.some
          (nonnegative ~what:"keeperCheckpoints historyErrors sizeBytes" n)
  in
  Ok
    {
      snapshot_id;
      source_kind =
        checkpoint_source_kind_token Keeper_checkpoints_graphql_t.Agent_core_history;
      is_current = false;
      status = checkpoint_status_token f.error.status;
      created_at = None;
      message_count = None;
      system_prompt_present = None;
      latest_preview = None;
      size_bytes;
      error_kind = Some (checkpoint_error_kind_token f.error.kind);
      error_detail = Option.bind f.error.detail nonblank_text;
    }

let decode_keeper_checkpoints json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_checkpoints_graphql_t.query_root) =
    try
      Ok
        (Keeper_checkpoints_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper checkpoints GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper checkpoints GraphQL JSON error: " ^ msg)
  in
  let inventory = root.keeper_checkpoints in
  let* keeper = required_text ~what:"keeperCheckpoints keeper" inventory.keeper in
  let* current =
    match inventory.current with
    | None -> Ok None
    | Some c -> Result.map Option.some (decode_checkpoint_wire_summary c)
  in
  let* history =
    decode_list "history" decode_checkpoint_wire_summary inventory.history
  in
  let* history_errors =
    decode_list "historyErrors" decode_checkpoint_wire_failure
      inventory.history_errors
  in
  Ok
    {
      keeper;
      trace_id = String.trim inventory.trace_id;
      current_status = checkpoint_status_token inventory.current_status;
      current;
      current_error_kind =
        Option.map
          (fun (e : Keeper_checkpoints_graphql_t.load_error) ->
            checkpoint_error_kind_token e.kind)
          inventory.current_error;
      current_error_detail =
        Option.bind inventory.current_error
          (fun (e : Keeper_checkpoints_graphql_t.load_error) ->
            Option.bind e.detail nonblank_text);
      history;
      history_errors;
    }

let decode_checkpoint_purge_result json =
  let* _, body = unwrap_v2_or_raw json in
  let* action_opt = optional_nonblank_string body "action" in
  let action = Option.value ~default:"preview_purge" action_opt in
  let* keeper = required_nonblank_string body "keeper" in
  let* trace_id_opt = optional_nonblank_string body "trace_id" in
  let trace_id = Option.value ~default:"" trace_id_opt in
  let* apply_allowed_opt = optional_bool_field body "apply_allowed" in
  let apply_allowed = Option.value ~default:false apply_allowed_opt in
  let* applied_opt = optional_bool_field body "applied" in
  let applied = Option.value ~default:false applied_opt in
  let* backup_path = optional_nonblank_string body "backup_path" in
  let* rpt = required_object_field body "report" in
  let report =
    {
      messages_before = int_or_0_kc rpt "messages_before";
      messages_after = int_or_0_kc rpt "messages_after";
      bytes_before = int_or_0_kc rpt "bytes_before";
      bytes_after = int_or_0_kc rpt "bytes_after";
      bytes_removed = int_or_0_kc rpt "bytes_removed";
      reasoning_blocks_stripped = int_or_0_kc rpt "reasoning_blocks_stripped";
      tool_results_cleared = int_or_0_kc rpt "tool_results_cleared";
      messages_dropped_at_structural_break =
        int_or_0_kc rpt "messages_dropped_at_structural_break";
    }
  in
  let* warnings = optional_string_list body "warnings" in
  let* inv_obj = optional_object_field body "inventory" in
  let inventory =
    match inv_obj with
    | None -> None
    | Some inv -> (
        match decode_keeper_checkpoints_inventory inv with
        | Ok i -> Some i
        | Error _ -> None)
  in
  Ok
    {
      action;
      keeper;
      trace_id;
      apply_allowed;
      applied;
      backup_path;
      report;
      warnings;
      inventory;
    }

let decode_checkpoint_delete_result json =
  let* _, body = unwrap_v2_or_raw json in
  let* deleted = optional_string_list body "deleted_snapshot_ids" in
  let* missing = optional_string_list body "missing_snapshot_ids" in
  let* refused = optional_string_list body "refused_snapshot_ids" in
  let* failed = optional_string_list body "failed_snapshot_ids" in
  let* inv_obj = optional_object_field body "inventory" in
  let inventory =
    match inv_obj with
    | None -> None
    | Some inv -> (
        match decode_keeper_checkpoints_inventory inv with
        | Ok i -> Some i
        | Error _ -> None)
  in
  Ok { deleted; missing; refused; failed; inventory }

let decode_keeper_operator_note ~keeper:expected_keeper json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* () =
    if String.equal keeper expected_keeper then Ok ()
    else Error "operator note response belongs to a different Keeper"
  in
  let* note = required_object_field body "note" in
  let* text = required_string_field note "text" in
  let* created_at = required_finite_float note "created_at" in
  let* created_by_opt = optional_nonblank_string note "created_by" in
  let created_by = Option.value ~default:"operator" created_by_opt in
  let* consumed_at = optional_finite_float note "consumed_at" in
  let* consumed_turn = optional_int_field note "consumed_turn" in
  let* pending_opt = optional_bool_field body "pending" in
  let pending = Option.value ~default:(Option.is_none consumed_at) pending_opt in
  Ok { keeper; pending; text; created_at; created_by; consumed_at; consumed_turn }

let expected_workspace_json (ws : Wire_work.expected_workspace) =
  `Assoc
    [
      ("base_path", `String ws.base_path);
      ("masc_root", `String ws.masc_root);
    ]

let encode_keeper_up_body ?expected_workspace () =
  match expected_workspace with
  | None -> `Assoc []
  | Some ws -> `Assoc [ ("expected_workspace", expected_workspace_json ws) ]

let encode_keeper_clear_body ~reason ~preserve_system_prompt =
  `Assoc
    [
      ("reason", `String (String.trim reason));
      ("preserve_system_prompt", `Bool preserve_system_prompt);
    ]

let encode_keeper_directive_body ~expected_workspace directive =
  let base =
    match directive with
    | Directive_pause -> [ ("action", `String "pause") ]
    | Directive_wakeup -> [ ("action", `String "wakeup") ]
    | Directive_resume { operator_operation_id } ->
        [
          ("action", `String "resume");
          ("operator_operation_id", `String operator_operation_id);
        ]
  in
  `Assoc (base @ [ ("expected_workspace", expected_workspace_json expected_workspace) ])

let encode_checkpoint_purge_body ~apply =
  `Assoc [ ("action", `String (if apply then "apply_purge" else "preview_purge")) ]

let encode_checkpoint_delete_history_body ~snapshot_ids =
  `Assoc
    [
      ("action", `String "delete_history");
      ("snapshot_ids", `List (List.map (fun s -> `String s) snapshot_ids));
    ]

let encode_operator_note_body ~text = `Assoc [ ("text", `String text) ]

let encode_keeper_run_next_body ~keeper ~request_id ?interrupt_token () =
  let base =
    [ ("name", `String keeper); ("request_id", `String request_id) ]
  in
  let extra =
    match interrupt_token with
    | Some tok when not (String.equal (String.trim tok) "") ->
        [ ("interrupt_token", `String (String.trim tok)) ]
    | Some _ | None -> []
  in
  `Assoc (base @ extra)


(* --- Multi-Turn Prompt & Context Captures --- *)

type prompt_block_destination =
  | Dest_system_prompt
  | Dest_extra_context

let equal_prompt_block_destination a b =
  match (a, b) with
  | Dest_system_prompt, Dest_system_prompt -> true
  | Dest_extra_context, Dest_extra_context -> true
  | Dest_system_prompt, Dest_extra_context
  | Dest_extra_context, Dest_system_prompt ->
      false

let decode_prompt_block_destination ~field json =
  let* raw = required_nonblank_string json field in
  match raw with
  | "system_prompt" -> Ok Dest_system_prompt
  | "extra_context" -> Ok Dest_extra_context
  | other ->
      Error (Printf.sprintf "unknown %s: %S" field other)

let is_lower_hex_char = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false

let validate_sha256_hex ~field raw =
  if
    Int.equal (String.length raw) 64
    && String.for_all is_lower_hex_char raw
  then Ok raw
  else
    Error
      (Printf.sprintf "invalid %s: expected 64 lowercase hex chars, got %S"
         field raw)

let required_sha256_field json field =
  let* raw = required_nonblank_string json field in
  validate_sha256_hex ~field raw

let required_positive_int_field json field =
  let* n = required_int_field json field in
  if n >= 1 then Ok n
  else Error (Printf.sprintf "field %s must be >= 1, got %d" field n)

let require_schema json expected =
  let* actual = required_nonblank_string json "schema" in
  if String.equal actual expected then Ok ()
  else
    Error
      (Printf.sprintf "unexpected schema: expected %S, got %S" expected actual)

let parse_turn_ref_string ~field raw =
  match Ids.Turn_ref.of_string raw with
  | Some tr -> Ok tr
  | None -> Error (Printf.sprintf "invalid %s: %S" field raw)

let require_turn_ref_matches ~field ~raw_turn_ref ~trace_id ~absolute_turn =
  let* parsed = parse_turn_ref_string ~field raw_turn_ref in
  let expected = Ids.Turn_ref.make ~trace_id ~absolute_turn in
  if Ids.Turn_ref.equal parsed expected then Ok ()
  else
    Error
      (Printf.sprintf "%s %S does not match %s" field raw_turn_ref
         (Ids.Turn_ref.to_string expected))

type prompt_index_block = {
  pib_id : Prompt_block_id.t;
  pib_bytes : int;
  pib_sha256 : string;
  pib_destination : prompt_block_destination;
}

type prompt_index_entry = {
  pie_turn_ref : string;
  pie_trace_id : string;
  pie_absolute_turn : int;
  pie_captured_at_unix : float;
  pie_total_block_bytes : int;
  pie_assembled_bytes : int;
  pie_has_assembled : bool;
  pie_system_prompt_bytes : int;
  pie_has_system_prompt : bool;
  pie_ordinary_memory_ids : string list option;
  pie_blocks : prompt_index_block list;
}

type prompt_capture_index = {
  pci_keeper : string;
  pci_skipped_rows : int;
  pci_entries : prompt_index_entry list;
}

let prompt_capture_nonblank field value =
  match String.trim value with
  | "" ->
      Error (Printf.sprintf "keeperPromptCaptures %s must not be blank" field)
  | trimmed -> Ok trimmed

let decode_prompt_index_block (row : Prompt_captures_graphql_t.block) =
  let* raw_id = prompt_capture_nonblank "blocks[].id" row.id in
  let* pib_id = Prompt_block_id.of_string raw_id in
  let* pib_bytes = nonnegative ~what:"keeperPromptCaptures blocks[].bytes" row.bytes in
  let* raw_sha256 = prompt_capture_nonblank "blocks[].sha256" row.sha256 in
  let* pib_sha256 = validate_sha256_hex ~field:"sha256" raw_sha256 in
  let pib_destination =
    match row.destination with
    | Prompt_captures_graphql_t.Block_dest_system_prompt -> Dest_system_prompt
    | Prompt_captures_graphql_t.Block_dest_extra_context -> Dest_extra_context
  in
  Ok { pib_id; pib_bytes; pib_sha256; pib_destination }

let decode_prompt_index_entry (row : Prompt_captures_graphql_t.entry) =
  let* pie_turn_ref = prompt_capture_nonblank "entries[].turnRef" row.turn_ref in
  let* pie_trace_id = prompt_capture_nonblank "entries[].traceId" row.trace_id in
  let* pie_absolute_turn =
    nonnegative ~what:"keeperPromptCaptures entries[].absoluteTurn" row.absolute_turn
  in
  let* () =
    require_turn_ref_matches ~field:"turn_ref" ~raw_turn_ref:pie_turn_ref
      ~trace_id:pie_trace_id ~absolute_turn:pie_absolute_turn
  in
  let* pie_captured_at_unix =
    if Float.is_finite row.captured_at then Ok row.captured_at
    else Error "keeperPromptCaptures entries[].capturedAt must be finite"
  in
  let* pie_total_block_bytes =
    nonnegative ~what:"keeperPromptCaptures entries[].totalBlockBytes" row.total_block_bytes
  in
  let* pie_assembled_bytes =
    nonnegative ~what:"keeperPromptCaptures entries[].assembledBytes" row.assembled_bytes
  in
  let* pie_system_prompt_bytes =
    nonnegative ~what:"keeperPromptCaptures entries[].systemPromptBytes"
      row.system_prompt_bytes
  in
  let* pie_blocks = decode_list "blocks" decode_prompt_index_block row.blocks in
  Ok
    {
      pie_turn_ref;
      pie_trace_id;
      pie_absolute_turn;
      pie_captured_at_unix;
      pie_total_block_bytes;
      pie_assembled_bytes;
      pie_has_assembled = row.has_assembled;
      pie_system_prompt_bytes;
      pie_has_system_prompt = row.has_system_prompt;
      pie_ordinary_memory_ids = row.ordinary_memory_ids;
      pie_blocks;
    }

let decode_prompt_capture_index json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Prompt_captures_graphql_t.query_root) =
    try
      Ok
        (Prompt_captures_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeperPromptCaptures GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeperPromptCaptures GraphQL JSON error: " ^ msg)
  in
  let index = root.Prompt_captures_graphql_t.keeper_prompt_captures in
  let* pci_keeper = prompt_capture_nonblank "keeper" index.keeper in
  let* pci_skipped_rows =
    nonnegative ~what:"keeperPromptCaptures skippedRows" index.skipped_rows
  in
  let* pci_entries =
    decode_list "entries" decode_prompt_index_entry index.entries
  in
  Ok { pci_keeper; pci_skipped_rows; pci_entries }

type prompt_captured_block = {
  pcb_id : Prompt_block_id.t;
  pcb_bytes : int;
  pcb_sha256 : string;
  pcb_destination : prompt_block_destination;
  pcb_text : string;
}

type prompt_capture = {
  pc_keeper : string;
  pc_turn_ref : string;
  pc_trace_id : string;
  pc_absolute_turn : int;
  pc_captured_at_unix : float;
  pc_blocks : prompt_captured_block list;
  pc_assembled : string option;
  pc_assembled_bytes : int;
  pc_system_prompt : string option;
  pc_system_prompt_partition : Yojson.Safe.t option;
}

let decode_prompt_captured_block json =
  let* raw_id = required_nonblank_string json "id" in
  let* pcb_id = Prompt_block_id.of_string raw_id in
  let* pcb_text = required_string_field json "text" in
  let* pcb_bytes = required_nonnegative_int_field json "bytes" in
  let* pcb_sha256 = required_sha256_field json "sha256" in
  let* pcb_destination =
    decode_prompt_block_destination ~field:"destination" json
  in
  if not (Int.equal pcb_bytes (String.length pcb_text)) then
    Error
      (Printf.sprintf "prompt-capture block %s: bytes %d != text length %d"
         raw_id pcb_bytes (String.length pcb_text))
  else
    let computed = Agent_core_sha256.(digest_string pcb_text |> to_hex) in
    if not (String.equal pcb_sha256 computed) then
      Error
        (Printf.sprintf "prompt-capture block %s: sha256 mismatch" raw_id)
    else Ok { pcb_id; pcb_bytes; pcb_sha256; pcb_destination; pcb_text }

let decode_nullable_partition json =
  let* raw = required_member json "system_prompt_partition" in
  match raw with
  | `Null -> Ok None
  | `Assoc _ -> Ok (Some raw)
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      field_type_error "system_prompt_partition" "object or null" raw

let decode_prompt_capture json =
  let* _, body = unwrap_v2_or_raw json in
  let* () = require_schema body "masc.prompt-capture.v1" in
  let* pc_keeper = required_nonblank_string body "keeper" in
  let* pc_turn_ref = required_nonblank_string body "turn_ref" in
  let* pc_trace_id = required_nonblank_string body "trace_id" in
  let* pc_absolute_turn = required_nonnegative_int_field body "absolute_turn" in
  let* () =
    require_turn_ref_matches ~field:"turn_ref" ~raw_turn_ref:pc_turn_ref
      ~trace_id:pc_trace_id ~absolute_turn:pc_absolute_turn
  in
  let* pc_captured_at_unix = required_finite_float body "captured_at" in
  let* raw_blocks = required_list_field body "blocks" in
  let* pc_blocks =
    decode_list "blocks" decode_prompt_captured_block raw_blocks
  in
  let* pc_assembled = required_nullable_string_field body "assembled" in
  let* pc_assembled_bytes =
    required_nonnegative_int_field body "assembled_bytes"
  in
  let expected_assembled_bytes =
    match pc_assembled with None -> 0 | Some s -> String.length s
  in
  if not (Int.equal pc_assembled_bytes expected_assembled_bytes) then
    Error
      (Printf.sprintf "prompt-capture assembled_bytes %d != %d"
         pc_assembled_bytes expected_assembled_bytes)
  else
    let* pc_system_prompt =
      required_nullable_string_field body "system_prompt"
    in
    let* pc_system_prompt_partition = decode_nullable_partition body in
    match (pc_system_prompt, pc_system_prompt_partition) with
    | None, Some _ ->
        Error
          "prompt-capture: system_prompt_partition present without system_prompt"
    | Some _, None ->
        Error
          "prompt-capture: system_prompt present without system_prompt_partition"
    | None, None | Some _, Some _ ->
        Ok
          {
            pc_keeper;
            pc_turn_ref;
            pc_trace_id;
            pc_absolute_turn;
            pc_captured_at_unix;
            pc_blocks;
            pc_assembled;
            pc_assembled_bytes;
            pc_system_prompt;
            pc_system_prompt_partition;
          }

type prompt_diff_line =
  | Diff_context of { old_line : int; new_line : int; text : string }
  | Diff_removed of { old_line : int; text : string }
  | Diff_added of { new_line : int; text : string }

type prompt_diff_hunk = {
  pdh_old_start : int;
  pdh_old_count : int;
  pdh_new_start : int;
  pdh_new_count : int;
  pdh_lines : prompt_diff_line list;
}

type prompt_block_diff =
  | Block_diff_added of {
      id : Prompt_block_id.t;
      to_bytes : int;
      to_sha256 : string;
      to_destination : prompt_block_destination;
      added_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Block_diff_removed of {
      id : Prompt_block_id.t;
      from_bytes : int;
      from_sha256 : string;
      from_destination : prompt_block_destination;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Block_diff_changed of {
      id : Prompt_block_id.t;
      from_bytes : int;
      to_bytes : int;
      delta_bytes : int;
      from_sha256 : string;
      to_sha256 : string;
      from_destination : prompt_block_destination;
      to_destination : prompt_block_destination;
      added_lines : int;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Block_diff_unchanged of {
      id : Prompt_block_id.t;
      bytes : int;
      sha256 : string;
      destination : prompt_block_destination;
    }

type prompt_carrier_diff =
  | Carrier_both_absent
  | Carrier_same of { bytes : int; sha256 : string }
  | Carrier_added of {
      to_bytes : int;
      to_sha256 : string;
      added_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Carrier_removed of {
      from_bytes : int;
      from_sha256 : string;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Carrier_changed of {
      from_bytes : int;
      to_bytes : int;
      delta_bytes : int;
      from_sha256 : string;
      to_sha256 : string;
      added_lines : int;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }

type prompt_diff_summary = {
  pds_from_total_bytes : int;
  pds_to_total_bytes : int;
  pds_delta_bytes : int;
  pds_blocks_added : int;
  pds_blocks_removed : int;
  pds_blocks_changed : int;
  pds_blocks_unchanged : int;
}

type prompt_diff = {
  pd_keeper : string;
  pd_from_turn_ref : string;
  pd_to_turn_ref : string;
  pd_from_captured_at_unix : float;
  pd_to_captured_at_unix : float;
  pd_summary : prompt_diff_summary;
  pd_blocks : prompt_block_diff list;
  pd_system_prompt : prompt_carrier_diff;
  pd_assembled : prompt_carrier_diff;
}

let decode_prompt_diff_line json =
  let* kind = required_nonblank_string json "kind" in
  match kind with
  | "context" ->
      let* old_line = required_positive_int_field json "old_line" in
      let* new_line = required_positive_int_field json "new_line" in
      let* text = required_string_field json "text" in
      Ok (Diff_context { old_line; new_line; text })
  | "removed" ->
      let* old_line = required_positive_int_field json "old_line" in
      let* text = required_string_field json "text" in
      Ok (Diff_removed { old_line; text })
  | "added" ->
      let* new_line = required_positive_int_field json "new_line" in
      let* text = required_string_field json "text" in
      Ok (Diff_added { new_line; text })
  | other -> Error (Printf.sprintf "unknown prompt diff line kind: %S" other)

let decode_prompt_diff_hunk json =
  let* pdh_old_start = required_nonnegative_int_field json "old_start" in
  let* pdh_old_count = required_nonnegative_int_field json "old_count" in
  let* pdh_new_start = required_nonnegative_int_field json "new_start" in
  let* pdh_new_count = required_nonnegative_int_field json "new_count" in
  let* raw_lines = required_list_field json "lines" in
  let* pdh_lines = decode_list "lines" decode_prompt_diff_line raw_lines in
  Ok { pdh_old_start; pdh_old_count; pdh_new_start; pdh_new_count; pdh_lines }

let decode_hunks_field json =
  let* raw = required_list_field json "hunks" in
  decode_list "hunks" decode_prompt_diff_hunk raw

let decode_prompt_block_diff json =
  let* status = required_nonblank_string json "status" in
  let* raw_id = required_nonblank_string json "id" in
  let* id = Prompt_block_id.of_string raw_id in
  match status with
  | "added" ->
      let* to_bytes = required_nonnegative_int_field json "to_bytes" in
      let* to_sha256 = required_sha256_field json "to_sha256" in
      let* to_destination =
        decode_prompt_block_destination ~field:"to_destination" json
      in
      let* added_lines = required_nonnegative_int_field json "added_lines" in
      let* hunks = decode_hunks_field json in
      Ok
        (Block_diff_added
           { id; to_bytes; to_sha256; to_destination; added_lines; hunks })
  | "removed" ->
      let* from_bytes = required_nonnegative_int_field json "from_bytes" in
      let* from_sha256 = required_sha256_field json "from_sha256" in
      let* from_destination =
        decode_prompt_block_destination ~field:"from_destination" json
      in
      let* removed_lines = required_nonnegative_int_field json "removed_lines" in
      let* hunks = decode_hunks_field json in
      Ok
        (Block_diff_removed
           {
             id;
             from_bytes;
             from_sha256;
             from_destination;
             removed_lines;
             hunks;
           })
  | "changed" ->
      let* from_bytes = required_nonnegative_int_field json "from_bytes" in
      let* to_bytes = required_nonnegative_int_field json "to_bytes" in
      let* delta_bytes = required_int_field json "delta_bytes" in
      if not (Int.equal delta_bytes (to_bytes - from_bytes)) then
        Error
          (Printf.sprintf "block diff %s: delta_bytes %d != %d" raw_id
             delta_bytes (to_bytes - from_bytes))
      else
        let* from_sha256 = required_sha256_field json "from_sha256" in
        let* to_sha256 = required_sha256_field json "to_sha256" in
        let* from_destination =
          decode_prompt_block_destination ~field:"from_destination" json
        in
        let* to_destination =
          decode_prompt_block_destination ~field:"to_destination" json
        in
        let* added_lines = required_nonnegative_int_field json "added_lines" in
        let* removed_lines =
          required_nonnegative_int_field json "removed_lines"
        in
        let* hunks = decode_hunks_field json in
        Ok
          (Block_diff_changed
             {
               id;
               from_bytes;
               to_bytes;
               delta_bytes;
               from_sha256;
               to_sha256;
               from_destination;
               to_destination;
               added_lines;
               removed_lines;
               hunks;
             })
  | "unchanged" ->
      let* bytes = required_nonnegative_int_field json "bytes" in
      let* sha256 = required_sha256_field json "sha256" in
      let* destination =
        decode_prompt_block_destination ~field:"destination" json
      in
      Ok (Block_diff_unchanged { id; bytes; sha256; destination })
  | other ->
      Error (Printf.sprintf "unknown prompt block diff status: %S" other)

let decode_prompt_carrier_diff json =
  let* status = required_nonblank_string json "status" in
  match status with
  | "both_absent" -> Ok Carrier_both_absent
  | "same" ->
      let* bytes = required_nonnegative_int_field json "bytes" in
      let* sha256 = required_sha256_field json "sha256" in
      Ok (Carrier_same { bytes; sha256 })
  | "added" ->
      let* to_bytes = required_nonnegative_int_field json "to_bytes" in
      let* to_sha256 = required_sha256_field json "to_sha256" in
      let* added_lines = required_nonnegative_int_field json "added_lines" in
      let* hunks = decode_hunks_field json in
      Ok (Carrier_added { to_bytes; to_sha256; added_lines; hunks })
  | "removed" ->
      let* from_bytes = required_nonnegative_int_field json "from_bytes" in
      let* from_sha256 = required_sha256_field json "from_sha256" in
      let* removed_lines = required_nonnegative_int_field json "removed_lines" in
      let* hunks = decode_hunks_field json in
      Ok (Carrier_removed { from_bytes; from_sha256; removed_lines; hunks })
  | "changed" ->
      let* from_bytes = required_nonnegative_int_field json "from_bytes" in
      let* to_bytes = required_nonnegative_int_field json "to_bytes" in
      let* delta_bytes = required_int_field json "delta_bytes" in
      if not (Int.equal delta_bytes (to_bytes - from_bytes)) then
        Error
          (Printf.sprintf "carrier diff delta_bytes %d != %d" delta_bytes
             (to_bytes - from_bytes))
      else
        let* from_sha256 = required_sha256_field json "from_sha256" in
        let* to_sha256 = required_sha256_field json "to_sha256" in
        let* added_lines = required_nonnegative_int_field json "added_lines" in
        let* removed_lines =
          required_nonnegative_int_field json "removed_lines"
        in
        let* hunks = decode_hunks_field json in
        Ok
          (Carrier_changed
             {
               from_bytes;
               to_bytes;
               delta_bytes;
               from_sha256;
               to_sha256;
               added_lines;
               removed_lines;
               hunks;
             })
  | other -> Error (Printf.sprintf "unknown prompt carrier diff status: %S" other)

let decode_prompt_diff_summary json =
  let* pds_from_total_bytes =
    required_nonnegative_int_field json "from_total_bytes"
  in
  let* pds_to_total_bytes =
    required_nonnegative_int_field json "to_total_bytes"
  in
  let* pds_delta_bytes = required_int_field json "delta_bytes" in
  if not (Int.equal pds_delta_bytes (pds_to_total_bytes - pds_from_total_bytes))
  then
    Error
      (Printf.sprintf "prompt diff summary delta_bytes %d != %d" pds_delta_bytes
         (pds_to_total_bytes - pds_from_total_bytes))
  else
    let* pds_blocks_added =
      required_nonnegative_int_field json "blocks_added"
    in
    let* pds_blocks_removed =
      required_nonnegative_int_field json "blocks_removed"
    in
    let* pds_blocks_changed =
      required_nonnegative_int_field json "blocks_changed"
    in
    let* pds_blocks_unchanged =
      required_nonnegative_int_field json "blocks_unchanged"
    in
    Ok
      {
        pds_from_total_bytes;
        pds_to_total_bytes;
        pds_delta_bytes;
        pds_blocks_added;
        pds_blocks_removed;
        pds_blocks_changed;
        pds_blocks_unchanged;
      }

let decode_prompt_diff json =
  let* _, body = unwrap_v2_or_raw json in
  let* () = require_schema body "masc.prompt-diff.v1" in
  let* pd_keeper = required_nonblank_string body "keeper" in
  let* pd_from_turn_ref = required_nonblank_string body "from_turn_ref" in
  let* _ = parse_turn_ref_string ~field:"from_turn_ref" pd_from_turn_ref in
  let* pd_to_turn_ref = required_nonblank_string body "to_turn_ref" in
  let* _ = parse_turn_ref_string ~field:"to_turn_ref" pd_to_turn_ref in
  let* pd_from_captured_at_unix = required_finite_float body "from_captured_at" in
  let* pd_to_captured_at_unix = required_finite_float body "to_captured_at" in
  let* raw_summary = required_object_field body "summary" in
  let* pd_summary = decode_prompt_diff_summary raw_summary in
  let* raw_blocks = required_list_field body "blocks" in
  let* pd_blocks = decode_list "blocks" decode_prompt_block_diff raw_blocks in
  let added_n, removed_n, changed_n, unchanged_n =
    List.fold_left
      (fun (a, r, c, u) -> function
        | Block_diff_added _ -> (a + 1, r, c, u)
        | Block_diff_removed _ -> (a, r + 1, c, u)
        | Block_diff_changed _ -> (a, r, c + 1, u)
        | Block_diff_unchanged _ -> (a, r, c, u + 1))
      (0, 0, 0, 0) pd_blocks
  in
  if
    not
      (Int.equal pd_summary.pds_blocks_added added_n
       && Int.equal pd_summary.pds_blocks_removed removed_n
       && Int.equal pd_summary.pds_blocks_changed changed_n
       && Int.equal pd_summary.pds_blocks_unchanged unchanged_n)
  then
    Error "prompt diff summary block counts do not match blocks list"
  else
    let* raw_sys = required_object_field body "system_prompt" in
    let* pd_system_prompt = decode_prompt_carrier_diff raw_sys in
    let* raw_asm = required_object_field body "assembled" in
    let* pd_assembled = decode_prompt_carrier_diff raw_asm in
    Ok
      {
        pd_keeper;
        pd_from_turn_ref;
        pd_to_turn_ref;
        pd_from_captured_at_unix;
        pd_to_captured_at_unix;
        pd_summary;
        pd_blocks;
        pd_system_prompt;
        pd_assembled;
      }
