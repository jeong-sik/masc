open Result.Syntax
open Json_decode_fields
open Wire_common

let keeper_next_request_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/next-request" (percent_encode keeper)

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
