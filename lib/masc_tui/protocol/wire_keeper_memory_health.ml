open Result.Syntax
module Gql = Keeper_memory_health_graphql_t

let keeper_memory_health_path ?keeper () =
  match keeper with
  | None -> Keeper_memory_health_fleet_graphql_query.get_path
  | Some keeper -> Keeper_memory_health_graphql_query.get_path ~keeper

type memory_health_alert_code = Gql.alert_code =
  | Snapshot_read_error
  | Commit_log_rows_skipped
  | Source_snapshot_read_error
  | Librarian_failures
  | Librarian_starvation
  | Vision_ingest_errors

type memory_health_alert_severity = Gql.alert_severity =
  | Alert_warn
  | Alert_error

type memory_health_alert = Gql.alert = {
  code : memory_health_alert_code;
  severity : memory_health_alert_severity;
  label : string;
  message : string;
}

type keeper_memory_health_row = {
  keeper_id : string;
  revision : int;
  facts : int;
  observed_facts : int;
  derived_facts : int;
  support_invalidations : int;
  snapshot_bytes : int;
  added : int;
  removed : int;
  snapshot_present : bool;
  age_bins : Keeper_memory_age_bins.t option;
  facts_by_hour : (float * int) list;
  librarian_failures : int;
  vision_ingest_errors : int;
  read_error : string option;
  source_facts : int;
  source_invalidations : int;
  source_read_error : string option;
  alerts : memory_health_alert list;
}

let memory_health_alert_code_to_string = function
  | Snapshot_read_error -> "snapshot_read_error"
  | Commit_log_rows_skipped -> "commit_log_rows_skipped"
  | Source_snapshot_read_error -> "source_snapshot_read_error"
  | Librarian_failures -> "librarian_failures"
  | Librarian_starvation -> "librarian_starvation"
  | Vision_ingest_errors -> "vision_ingest_errors"

let memory_health_alert_severity_to_string = function
  | Alert_warn -> "warn"
  | Alert_error -> "error"

let memory_health_fleet_totals (rows : keeper_memory_health_row list) =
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
    (0, 0, 0, 0, 0) rows

let row_of_graphql (h : Gql.health) =
  let* age_bins =
    match h.age_bins with
    | None -> Ok None
    | Some counts ->
        Result.map Option.some (Keeper_memory_age_bins.of_counts counts)
  in
  Ok
    {
      keeper_id = h.keeper_name;
      revision = h.revision;
      facts = h.facts;
      observed_facts = h.observed_facts;
      derived_facts = h.derived_facts;
      support_invalidations = h.support_invalidations;
      snapshot_bytes = h.snapshot_bytes;
      added = h.added;
      removed = h.removed;
      snapshot_present = h.snapshot_present;
      age_bins;
      facts_by_hour =
        List.map
          (fun (p : Gql.facts_at_hour) -> (p.recorded_at, p.facts))
          h.facts_by_hour;
      librarian_failures = h.librarian_failures;
      vision_ingest_errors = h.vision_ingest_errors;
      read_error = h.read_error;
      source_facts = h.source_facts;
      source_invalidations = h.source_invalidations;
      source_read_error = h.source_read_error;
      alerts = h.alerts;
    }

let decode_root root_of_string json =
  let* data = Planning_graphql_normalize.extract_data json in
  try Ok (root_of_string (Yojson.Safe.to_string data)) with
  | Atdgen_runtime.Oj_run.Error msg ->
      Error ("keeper memory health GraphQL decode failed: " ^ msg)
  | Yojson.Json_error msg ->
      Error ("keeper memory health GraphQL JSON error: " ^ msg)

let decode_keeper_memory_health_fleet json =
  let* (root : Gql.keeper_memory_health_fleet_query_root) =
    decode_root
      Keeper_memory_health_graphql_j.keeper_memory_health_fleet_query_root_of_string
      json
  in
  Json_decode_fields.decode_list "keeperMemoryHealthFleet" row_of_graphql
    root.keeper_memory_health_fleet

let decode_keeper_memory_health_single json =
  let* (root : Gql.query_root) =
    decode_root Keeper_memory_health_graphql_j.query_root_of_string json
  in
  match root.keeper_memory_health with
  | None -> Ok None
  | Some health -> Result.map Option.some (row_of_graphql health)
