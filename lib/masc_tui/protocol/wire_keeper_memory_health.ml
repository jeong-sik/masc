open Result.Syntax
open Json_decode_fields
open Wire_common

let keeper_memory_health_path ?keeper () =
  match keeper with
  | None -> "/api/v1/dashboard/keeper-memory-health"
  | Some k ->
      "/api/v1/dashboard/keeper-memory-health?keeper=" ^ percent_encode k

(* {1 Fleet Keeper Memory Health ([/api/v1/dashboard/keeper-memory-health])} *)

type memory_health_alert_severity =
  | Alert_warn
  | Alert_error

type memory_health_alert = {
  code : string;
  severity : memory_health_alert_severity;
  target : string;
  label : string;
  message : string;
}

type keeper_memory_health_row = {
  keeper_id : string;
  revision : int;
  updated_at_unix : float option;
  facts : int;
  observed_facts : int;
  derived_facts : int;
  support_invalidations : int;
  snapshot_bytes : int;
  added : int;
  removed : int;
  snapshot_present : bool;
  age_bins : int array option;
  facts_by_hour : (float * int) list;
  librarian_failures : int;
  vision_ingest_errors : int;
  read_error : string option;
  source_revision : int;
  source_facts : int;
  source_invalidations : int;
  source_snapshot_bytes : int;
  source_snapshot_present : bool;
  source_read_error : string option;
  alerts : memory_health_alert list;
}

type keeper_memory_health_fleet = {
  schema : string;
  generated_at_unix : float;
  keepers : keeper_memory_health_row list;
}

let memory_health_alert_severity_of_string = function
  | "warn" -> Some Alert_warn
  | "error" -> Some Alert_error
  | _ -> None

let decode_memory_health_alert json =
  let* code = required_nonblank_string json "code" in
  let* severity =
    decode_enum ~field:"severity" memory_health_alert_severity_of_string json
  in
  let* target = required_nonblank_string json "target" in
  let* label = required_string_field json "label" in
  let* message = required_string_field json "message" in
  Ok { code; severity; target; label; message }

let decode_age_bins_opt json =
  let* raw = required_member json "age_bins" in
  match raw with
  | `Null -> Ok None
  | `List xs ->
      if List.length xs <> 24 then
        Error
          (Printf.sprintf "field \"age_bins\" must have 24 bins, got %d"
             (List.length xs))
      else
        let* vals =
          decode_list "age_bins"
            (function
              | `Int n when n >= 0 -> Ok n
              | `Int n ->
                  Error (Printf.sprintf "age_bins entry must be >= 0, got %d" n)
              | other -> field_type_error "age_bins" "non-negative int" other)
            xs
        in
        Ok (Some (Array.of_list vals))
  | other -> field_type_error "age_bins" "array of 24 ints or null" other

let decode_facts_by_hour_point json =
  let* recorded_at = required_finite_float json "recorded_at" in
  let* facts = required_nonnegative_int_field json "facts" in
  Ok (recorded_at, facts)

let decode_keeper_memory_health_row json =
  let* keeper_id = required_nonblank_string json "keeper_id" in
  let* revision = required_nonnegative_int_field json "revision" in
  let* updated_at_unix = required_nullable_float_field json "updated_at" in
  let* () =
    match updated_at_unix with
    | Some t when not (Float.is_finite t) ->
        Error "field \"updated_at\" must be finite"
    | Some _ | None -> Ok ()
  in
  let* facts = required_nonnegative_int_field json "facts" in
  let* observed_facts = required_nonnegative_int_field json "observed_facts" in
  let* derived_facts = required_nonnegative_int_field json "derived_facts" in
  let* support_invalidations =
    required_nonnegative_int_field json "support_invalidations"
  in
  let* snapshot_bytes = required_nonnegative_int_field json "snapshot_bytes" in
  let* added = required_nonnegative_int_field json "added" in
  let* removed = required_nonnegative_int_field json "removed" in
  let* snapshot_present = required_bool_field json "snapshot_present" in
  let* age_bins = decode_age_bins_opt json in
  let* raw_fbh = required_list_field json "facts_by_hour" in
  let* facts_by_hour =
    decode_list "facts_by_hour" decode_facts_by_hour_point raw_fbh
  in
  let* librarian_failures =
    required_nonnegative_int_field json "librarian_failures"
  in
  let* vision_ingest_errors =
    required_nonnegative_int_field json "vision_ingest_errors"
  in
  let* read_error = required_nullable_nonblank_string_field json "read_error" in
  let* source_revision = required_nonnegative_int_field json "source_revision" in
  let* source_facts = required_nonnegative_int_field json "source_facts" in
  let* source_invalidations =
    required_nonnegative_int_field json "source_invalidations"
  in
  let* source_snapshot_bytes =
    required_nonnegative_int_field json "source_snapshot_bytes"
  in
  let* source_snapshot_present =
    required_bool_field json "source_snapshot_present"
  in
  let* source_read_error =
    required_nullable_nonblank_string_field json "source_read_error"
  in
  let* raw_alerts = required_list_field json "alerts" in
  let* alerts = decode_list "alerts" decode_memory_health_alert raw_alerts in
  Ok
    {
      keeper_id;
      revision;
      updated_at_unix;
      facts;
      observed_facts;
      derived_facts;
      support_invalidations;
      snapshot_bytes;
      added;
      removed;
      snapshot_present;
      age_bins;
      facts_by_hour;
      librarian_failures;
      vision_ingest_errors;
      read_error;
      source_revision;
      source_facts;
      source_invalidations;
      source_snapshot_bytes;
      source_snapshot_present;
      source_read_error;
      alerts;
    }

let memory_health_alert_severity_to_string = function
  | Alert_warn -> "warn"
  | Alert_error -> "error"

let memory_health_fleet_totals (fleet : keeper_memory_health_fleet) =
  List.fold_left
    (fun (tf, ti, ta, tw, te) (row : keeper_memory_health_row) ->
      let w, e =
        List.fold_left
          (fun (w, e) (al : memory_health_alert) ->
            match al.severity with
            | Alert_warn -> (w + 1, e)
            | Alert_error -> (w, e + 1))
          (0, 0) row.alerts
      in
      ( tf + row.facts
      , ti + row.support_invalidations
      , ta + List.length row.alerts
      , tw + w
      , te + e ))
    (0, 0, 0, 0, 0) fleet.keepers

let decode_keeper_memory_health_fleet json =
  let* _, body = unwrap_v2_or_raw json in
  let* schema = required_nonblank_string body "schema" in
  let* () =
    if String.equal schema "keeper.memory_os.current_health.v19" then Ok ()
    else
      Error
        (Printf.sprintf
           "unsupported keeper memory health schema %S (expected \
            \"keeper.memory_os.current_health.v19\")"
           schema)
  in
  let* generated_at_unix = required_finite_float body "generated_at" in
  let* keepers =
    if has_field body "keepers" then
      let* raw_rows = required_list_field body "keepers" in
      decode_list "keepers" decode_keeper_memory_health_row raw_rows
    else if has_field body "keeper" then
      match required_member body "keeper" with
      | Error _ as err -> err
      | Ok `Null -> Ok []
      | Ok row_json ->
          let* row = decode_keeper_memory_health_row row_json in
          Ok [ row ]
    else missing_field "keepers"
  in
  Ok { schema; generated_at_unix; keepers }

let decode_keeper_memory_health_single json =
  let* fleet = decode_keeper_memory_health_fleet json in
  Ok (List.nth_opt fleet.keepers 0)
