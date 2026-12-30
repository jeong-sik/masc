open Result.Syntax
open Json_decode_fields
open Wire_common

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

let keeper_turn_transcript_path ~keeper ~turn_ref =
  Printf.sprintf "/api/v1/keepers/%s/turn-transcript?turn_ref=%s"
    (percent_encode keeper) (percent_encode turn_ref)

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
  let* () =
    if List.for_all (fun (row : turn_record_entry) -> String.equal row.record.keeper keeper)
         entries_oldest_first
    then Ok ()
    else Error "turn record belongs to another Keeper"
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
  part_sha256 : Agent_core_sha256.t;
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

let equal_provider_input_part a b =
  Int.equal a.part_index b.part_index && a.part_kind = b.part_kind
  && Int.equal a.part_bytes b.part_bytes
  && Agent_core_sha256.equal a.part_sha256 b.part_sha256

let require_provider_schema body expected =
  let* schema = required_nonblank_string body "schema" in
  if String.equal schema expected then Ok ()
  else Error "unexpected provider-input schema"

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
  let* digest = required_nonblank_string json "sha256" in
  let* part_sha256 = Agent_core_sha256.of_hex digest
    |> Result.map_error (fun _ -> "invalid provider-input part sha256") in
  Ok { part_index; part_kind; part_bytes; part_sha256 }

let decode_provider_input_manifest json =
  let* _, body = unwrap_v2_or_raw json in
  let* () = require_provider_schema body "masc.provider-input-manifest.v1" in
  let* keeper = required_nonblank_string body "keeper" in
  let* trace_id = required_nonblank_string body "trace_id" in
  let* absolute_turn = required_nonnegative_int_field body "absolute_turn" in
  let* turn_ref = required_nonblank_string body "turn_ref" in
  let* () =
    let expected = Ids.Turn_ref.make ~trace_id ~absolute_turn in
    if String.equal turn_ref (Ids.Turn_ref.to_string expected) then Ok ()
    else Error "provider-input turn_ref disagrees with trace_id and absolute_turn"
  in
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
  let rec check_order index = function
    | [] -> Ok ()
    | p :: rest when Int.equal p.part_index index -> check_order (index + 1) rest
    | _ :: _ -> Error "invalid provider-input part order"
  in
  let* () = check_order 0 parts in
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
  let* () = require_provider_schema body "masc.provider-input-part.v1" in
  let* keeper = required_nonblank_string body "keeper" in
  let* turn_ref = required_nonblank_string body "turn_ref" in
  let* part_json = required_object_field body "part" in
  let* part = decode_provider_part part_json in
  let* text = required_string_field body "text" in
  if not (Int.equal part.part_bytes (String.length text)
          && Agent_core_sha256.equal part.part_sha256 (Agent_core_sha256.digest_string text))
  then Error "provider-input text differs from the reported part"
  else Ok { keeper; turn_ref; part; text }

(* --- Cache Outcome --- *)

let decode_cache_outcome json =
  let* _, body = unwrap_v2_or_raw json in
  Keeper_cache_outcome_reading.of_json body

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

(* --- The flow of one turn --- *)

let keeper_turn_flow_path ~keeper ~trace_id ~turn_id ?cursor ?(limit = 500) () =
  let path = Printf.sprintf "/api/v1/keepers/%s/runtime-trace?trace_id=%s&turn_id=%d&limit=%d"
    (percent_encode keeper) (percent_encode trace_id) turn_id
    (max 1 (min 500 limit)) in
  match cursor with None -> path | Some token -> path ^ "&cursor=" ^ percent_encode token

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
