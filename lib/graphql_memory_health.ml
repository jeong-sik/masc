open Result.Syntax

type server_memory_health_reader =
  { read_fleet : base_path:string -> Yojson.Safe.t
  ; read_row : base_path:string -> keeper:string -> Yojson.Safe.t
  }

let server_memory_health_reader_ref : server_memory_health_reader option Atomic.t
    =
  Atomic.make None

let install_server_memory_health_reader reader =
  Atomic.set server_memory_health_reader_ref reader

(* ========================================================================= *)
(* 7. Query.keeperMemoryHealth (/api/v1/dashboard/keeper-memory-health)      *)
(* ========================================================================= *)

let memory_health_schema = Keeper_memory_health_snapshot.schema

type pass_changes_view =
  { pc_added : int
  ; pc_absorbed : int
  ; pc_superseded : int
  ; pc_dropped : int
  }

type changes_since_start_view =
  { css_admission : pass_changes_view
  ; css_durable : pass_changes_view
  ; css_continuity : pass_changes_view
  ; css_cleanup : pass_changes_view
  ; css_keeper_write : pass_changes_view
  ; css_keeper_delete : pass_changes_view
  ; css_operator_delete : pass_changes_view
  }

type vision_error_reason_view =
  { ver_reason : string
  ; ver_count : int
  }

type memory_health_alert_view =
  { mha_code : string
  ; mha_severity : Keeper_memory_health_totals.alert_severity
  ; mha_target : string
  ; mha_label : string
  ; mha_message : string
  }

type memory_health_row_view =
  { mhr_keeper_id : string
  ; mhr_revision : int
  ; mhr_updated_at : float option
  ; mhr_facts : int
  ; mhr_observed_facts : int
  ; mhr_derived_facts : int
  ; mhr_support_invalidations : int
  ; mhr_snapshot_bytes : int
  ; mhr_added : int
  ; mhr_removed : int
  ; mhr_snapshot_present : bool
  ; mhr_age_bins : int list option
  ; mhr_facts_by_hour : Keeper_memory_journal_outcome.facts_at_hour list
  ; mhr_changes_since_start : changes_since_start_view
  ; mhr_writer_kind : string
  ; mhr_writer_json : string
  ; mhr_librarian_failures : int
  ; mhr_vision_ingest_errors : int
  ; mhr_vision_ingest_error_reasons : vision_error_reason_view list
  ; mhr_read_error : string option
  ; mhr_source_revision : int
  ; mhr_source_facts : int
  ; mhr_source_invalidations : int
  ; mhr_source_snapshot_bytes : int
  ; mhr_source_snapshot_present : bool
  ; mhr_source_read_error : string option
  ; mhr_alerts : memory_health_alert_view list
  }

type memory_health_view =
  { mh_schema : string
  ; mh_generated_at : float
  ; mh_keepers : memory_health_row_view list
  ; mh_keeper : memory_health_row_view option
  ; mh_totals : Keeper_memory_health_totals.t
  }

let zero_pass_changes =
  { pc_added = 0; pc_absorbed = 0; pc_superseded = 0; pc_dropped = 0 }

let empty_changes_since_start =
  { css_admission = zero_pass_changes
  ; css_durable = zero_pass_changes
  ; css_continuity = zero_pass_changes
  ; css_cleanup = zero_pass_changes
  ; css_keeper_write = zero_pass_changes
  ; css_keeper_delete = zero_pass_changes
  ; css_operator_delete = zero_pass_changes
  }

let totals_row_of_view (r : memory_health_row_view) :
    Keeper_memory_health_totals.Row.t =
  { Keeper_memory_health_totals.Row.facts = r.mhr_facts
  ; observed_facts = r.mhr_observed_facts
  ; derived_facts = r.mhr_derived_facts
  ; support_invalidations = r.mhr_support_invalidations
  ; snapshot_bytes = r.mhr_snapshot_bytes
  ; added = r.mhr_added
  ; removed = r.mhr_removed
  ; source_facts = r.mhr_source_facts
  ; source_invalidations = r.mhr_source_invalidations
  ; source_snapshot_bytes = r.mhr_source_snapshot_bytes
  ; librarian_failures = r.mhr_librarian_failures
  ; vision_ingest_errors = r.mhr_vision_ingest_errors
  ; read_error = Option.is_some r.mhr_read_error
  ; source_read_error = Option.is_some r.mhr_source_read_error
  ; snapshot_present = r.mhr_snapshot_present
  ; alerts = List.map (fun a -> a.mha_severity) r.mhr_alerts
  }

let decode_pass_changes json =
  let* pc_added = Graphql_json_fields.req_int "added" json in
  let* pc_absorbed = Graphql_json_fields.req_int "absorbed" json in
  let* pc_superseded = Graphql_json_fields.req_int "superseded" json in
  let* pc_dropped = Graphql_json_fields.req_int "dropped" json in
  Ok { pc_added; pc_absorbed; pc_superseded; pc_dropped }

let decode_changes_since_start json =
  let field k =
    match Graphql_json_fields.assoc_member k json with
    | Some v -> decode_pass_changes v
    | None -> Error (Printf.sprintf "missing changes_since_start.%s" k)
  in
  let* css_admission = field "admission" in
  let* css_durable = field "durable" in
  let* css_continuity = field "continuity" in
  let* css_cleanup = field "cleanup" in
  let* css_keeper_write = field "keeper_write" in
  let* css_keeper_delete = field "keeper_delete" in
  let* css_operator_delete = field "operator_delete" in
  Ok
    { css_admission
    ; css_durable
    ; css_continuity
    ; css_cleanup
    ; css_keeper_write
    ; css_keeper_delete
    ; css_operator_delete
    }

let decode_alert_severity = function
  | "warn" -> Ok Keeper_memory_health_totals.Alert_warn
  | "error" -> Ok Keeper_memory_health_totals.Alert_error
  | other -> Error (Printf.sprintf "unknown alert severity %S" other)

let decode_health_alert json =
  let* mha_code = Graphql_json_fields.req_string "code" json in
  let* sev_str = Graphql_json_fields.req_string "severity" json in
  let* mha_severity = decode_alert_severity sev_str in
  let* mha_target = Graphql_json_fields.req_string "target" json in
  let* mha_label = Graphql_json_fields.req_string "label" json in
  let* mha_message = Graphql_json_fields.req_string "message" json in
  Ok { mha_code; mha_severity; mha_target; mha_label; mha_message }

let decode_age_bins json =
  match Graphql_json_fields.assoc_member "age_bins" json with
  | None | Some `Null -> Ok None
  | Some (`List xs) ->
      let* bins =
        Masc_result_list.map
          (function
            | `Int n -> Ok n
            | `Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `List _
            | `Assoc _ ->
                Error "expected int in age_bins")
          xs
      in
      Ok (Some bins)
  | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) ->
      Error "expected list or null for age_bins"

let decode_facts_at_hour json =
  let* recorded_at = Graphql_json_fields.req_float "recorded_at" json in
  let* facts = Graphql_json_fields.req_int "facts" json in
  Ok { Keeper_memory_journal_outcome.recorded_at; facts }

let decode_vision_error_reason json =
  let* ver_reason = Graphql_json_fields.req_string "reason" json in
  let* ver_count = Graphql_json_fields.req_int "count" json in
  Ok { ver_reason; ver_count }

let writer_kind_of_json json =
  match Graphql_json_fields.assoc_member "kind" json with
  | Some (`String k) -> k
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _)
  | None ->
      "unknown"

let decode_memory_health_row json =
  let* mhr_keeper_id = Graphql_json_fields.req_string "keeper_id" json in
  let* mhr_revision = Graphql_json_fields.req_int "revision" json in
  let* mhr_updated_at = Graphql_json_fields.opt_float "updated_at" json in
  let* mhr_facts = Graphql_json_fields.req_int "facts" json in
  let* mhr_observed_facts = Graphql_json_fields.req_int "observed_facts" json in
  let* mhr_derived_facts = Graphql_json_fields.req_int "derived_facts" json in
  let* mhr_support_invalidations = Graphql_json_fields.req_int "support_invalidations" json in
  let* mhr_snapshot_bytes = Graphql_json_fields.req_int "snapshot_bytes" json in
  let* mhr_added = Graphql_json_fields.req_int "added" json in
  let* mhr_removed = Graphql_json_fields.req_int "removed" json in
  let* mhr_snapshot_present = Graphql_json_fields.req_bool "snapshot_present" json in
  let* mhr_age_bins = decode_age_bins json in
  let* raw_fbh = Graphql_json_fields.req_list "facts_by_hour" json in
  let* mhr_facts_by_hour = Masc_result_list.map decode_facts_at_hour raw_fbh in
  let* mhr_changes_since_start =
    match Graphql_json_fields.assoc_member "changes_since_start" json with
    | Some v -> decode_changes_since_start v
    | None -> Error "missing changes_since_start"
  in
  let* writer_val =
    match Graphql_json_fields.assoc_member "writer" json with
    | Some v -> Ok v
    | None -> Error "missing writer"
  in
  let mhr_writer_kind = writer_kind_of_json writer_val in
  let mhr_writer_json = Yojson.Safe.to_string writer_val in
  let* mhr_librarian_failures = Graphql_json_fields.req_int "librarian_failures" json in
  let* mhr_vision_ingest_errors = Graphql_json_fields.req_int "vision_ingest_errors" json in
  let* raw_reasons = Graphql_json_fields.req_list "vision_ingest_error_reasons" json in
  let* mhr_vision_ingest_error_reasons =
    Masc_result_list.map decode_vision_error_reason raw_reasons
  in
  let* mhr_read_error = Graphql_json_fields.opt_string "read_error" json in
  let* mhr_source_revision = Graphql_json_fields.req_int "source_revision" json in
  let* mhr_source_facts = Graphql_json_fields.req_int "source_facts" json in
  let* mhr_source_invalidations = Graphql_json_fields.req_int "source_invalidations" json in
  let* mhr_source_snapshot_bytes = Graphql_json_fields.req_int "source_snapshot_bytes" json in
  let* mhr_source_snapshot_present = Graphql_json_fields.req_bool "source_snapshot_present" json in
  let* mhr_source_read_error = Graphql_json_fields.opt_string "source_read_error" json in
  let* raw_alerts = Graphql_json_fields.req_list "alerts" json in
  let* mhr_alerts = Masc_result_list.map decode_health_alert raw_alerts in
  Ok
    { mhr_keeper_id
    ; mhr_revision
    ; mhr_updated_at
    ; mhr_facts
    ; mhr_observed_facts
    ; mhr_derived_facts
    ; mhr_support_invalidations
    ; mhr_snapshot_bytes
    ; mhr_added
    ; mhr_removed
    ; mhr_snapshot_present
    ; mhr_age_bins
    ; mhr_facts_by_hour
    ; mhr_changes_since_start
    ; mhr_writer_kind
    ; mhr_writer_json
    ; mhr_librarian_failures
    ; mhr_vision_ingest_errors
    ; mhr_vision_ingest_error_reasons
    ; mhr_read_error
    ; mhr_source_revision
    ; mhr_source_facts
    ; mhr_source_invalidations
    ; mhr_source_snapshot_bytes
    ; mhr_source_snapshot_present
    ; mhr_source_read_error
    ; mhr_alerts
    }

let decode_server_fleet_json json =
  let* schema = Graphql_json_fields.req_string "schema" json in
  let* generated_at = Graphql_json_fields.req_float "generated_at" json in
  let* raw_keepers = Graphql_json_fields.req_list "keepers" json in
  let* keepers = Masc_result_list.map decode_memory_health_row raw_keepers in
  Ok (schema, generated_at, keepers)

let decode_server_row_json json =
  let* schema = Graphql_json_fields.req_string "schema" json in
  let* generated_at = Graphql_json_fields.req_float "generated_at" json in
  let* row_opt =
    match Graphql_json_fields.assoc_member "keeper" json with
    | None | Some `Null -> Ok None
    | Some row_json ->
        let* row = decode_memory_health_row row_json in
        Ok (Some row)
  in
  Ok (schema, generated_at, row_opt)

(* Standalone fallback computation when no live [masc.server] reader is
   installed (e.g., offline unit tests). Delegates directly to the shared
   {!Keeper_memory_health_snapshot} SSOT so keeper discovery, snapshot reading,
   and alert rules never diverge from the REST route. *)

let compute_standalone_row ~config ~now ~keepers_dir ~writer keeper_id :
    memory_health_row_view =
  let h =
    Keeper_memory_health_snapshot.keeper_health ~config ~keepers_dir keeper_id
  in
  let alerts =
    Keeper_memory_health_snapshot.alerts h
    |> List.map (fun (a : Keeper_memory_health_snapshot.alert) ->
           { mha_code = a.code
           ; mha_severity = a.severity
           ; mha_target = a.target
           ; mha_label = a.label
           ; mha_message = a.message
           })
  in
  let age_bins =
    Option.map
      (fun timestamps ->
        let counts = Keeper_memory_age_bins.of_first_seen ~now timestamps in
        List.map (Keeper_memory_age_bins.count counts) Keeper_memory_age_bins.bins)
      h.first_seen
  in
  let writer_val = writer keeper_id in
  { mhr_keeper_id = h.keeper_id
  ; mhr_revision = h.revision
  ; mhr_updated_at = h.updated_at
  ; mhr_facts = h.facts
  ; mhr_observed_facts = h.observed_facts
  ; mhr_derived_facts = h.derived_facts
  ; mhr_support_invalidations = h.support_invalidations
  ; mhr_snapshot_bytes = h.snapshot_bytes
  ; mhr_added = h.added
  ; mhr_removed = h.removed
  ; mhr_snapshot_present = h.snapshot_present
  ; mhr_age_bins = age_bins
  ; mhr_facts_by_hour =
      Keeper_memory_journal_outcome.within ~now h.facts_by_hour
  ; mhr_changes_since_start = empty_changes_since_start
  ; mhr_writer_kind = writer_kind_of_json writer_val
  ; mhr_writer_json = Yojson.Safe.to_string writer_val
  ; mhr_librarian_failures = h.librarian_failures
  ; mhr_vision_ingest_errors = h.vision_ingest_errors
  ; mhr_vision_ingest_error_reasons =
      List.map
        (fun (ver_reason, ver_count) -> { ver_reason; ver_count })
        h.vision_ingest_error_reasons
  ; mhr_read_error = h.read_error
  ; mhr_source_revision = h.source_revision
  ; mhr_source_facts = h.source_facts
  ; mhr_source_invalidations = h.source_invalidations
  ; mhr_source_snapshot_bytes = h.source_snapshot_bytes
  ; mhr_source_snapshot_present = h.source_snapshot_present
  ; mhr_source_read_error = h.source_read_error
  ; mhr_alerts = alerts
  }

let read_keeper_memory_health ~(auth : Graphql_keeper_read_access.authorized) ~keeper :
    (memory_health_view, Gql_field_error.t) result =
  let* reads_keeper = Graphql_keeper_read_access.require_reads_keeper auth in
  let base_path = auth.Graphql_keeper_read_access.config.Workspace.base_path in
  match Option.map String.trim keeper with
  | Some "" -> Error (Gql_field_error.Failed "keeper is empty")
  | Some k -> (
      if not (reads_keeper k) then
        Error
          (Gql_field_error.Forbidden
             "caller is not authorized for this Keeper")
      else
        match Atomic.get server_memory_health_reader_ref with
        | Some reader -> (
            (* Runs directly on the caller's fiber so [Pool_work] / [Dashboard_cache]
               never touch the main-domain switch from a worker domain. *)
            let json = reader.read_row ~base_path ~keeper:k in
            match decode_server_row_json json with
            | Error detail ->
                Error
                  (Gql_field_error.Failed
                     ("keeper memory health row decode failed: " ^ detail))
            | Ok (schema, generated_at, row_opt) ->
                let rows =
                  match row_opt with None -> [] | Some r -> [ r ]
                in
                let totals =
                  Keeper_memory_health_totals.of_rows
                    (List.map totals_row_of_view rows)
                in
                Ok
                  { mh_schema = schema
                  ; mh_generated_at = generated_at
                  ; mh_keepers = rows
                  ; mh_keeper = row_opt
                  ; mh_totals = totals
                  })
        | None ->
            let generated_at, row_opt =
              Domain_pool_ref.submit_io_or_inline
                ~name:"Graphql_logs_and_keeper_memory.keeperMemoryHealth.row"
                (fun () ->
                  let now = Time_compat.now () in
                  let binding = Keeper_memory_writers.binding ~base_path in
                  let keepers_dir = binding.keepers_dir in
                  let row_opt =
                    if
                      List.exists (String.equal k)
                        (Keeper_memory_health_snapshot.health_keeper_ids ~keepers_dir)
                    then
                      let writer =
                        Keeper_memory_writer_health.keeper_rows_for_binding
                          ~config:auth.Graphql_keeper_read_access.config binding
                      in
                      Some
                        (compute_standalone_row ~config:auth.Graphql_keeper_read_access.config ~now
                           ~keepers_dir ~writer k)
                    else None
                  in
                  (now, row_opt))
            in
            let rows = match row_opt with None -> [] | Some r -> [ r ] in
            let totals =
              Keeper_memory_health_totals.of_rows
                (List.map totals_row_of_view rows)
            in
            Ok
              { mh_schema = memory_health_schema
              ; mh_generated_at = generated_at
              ; mh_keepers = rows
              ; mh_keeper = row_opt
              ; mh_totals = totals
              })
  | None -> (
      match Atomic.get server_memory_health_reader_ref with
      | Some reader -> (
          (* Runs directly on the caller's fiber so [Dashboard_cache] stale-while-revalidate
             may safely schedule on the root switch without crossing domains. *)
          let json = reader.read_fleet ~base_path in
          match decode_server_fleet_json json with
          | Error detail ->
              Error
                (Gql_field_error.Failed
                   ("keeper memory health fleet decode failed: " ^ detail))
          | Ok (schema, generated_at, all_rows) ->
              let visible_rows =
                List.filter (fun r -> reads_keeper r.mhr_keeper_id) all_rows
              in
              let totals =
                Keeper_memory_health_totals.of_rows
                  (List.map totals_row_of_view visible_rows)
              in
              Ok
                { mh_schema = schema
                ; mh_generated_at = generated_at
                ; mh_keepers = visible_rows
                ; mh_keeper = None
                ; mh_totals = totals
                })
      | None ->
          let generated_at, visible_rows =
            Domain_pool_ref.submit_io_or_inline
              ~name:"Graphql_logs_and_keeper_memory.keeperMemoryHealth.fleet"
              (fun () ->
                let now = Time_compat.now () in
                let binding = Keeper_memory_writers.binding ~base_path in
                let keepers_dir = binding.keepers_dir in
                let writer =
                  Keeper_memory_writer_health.keeper_rows_for_binding
                    ~config:auth.Graphql_keeper_read_access.config binding
                in
                let rows =
                  Keeper_memory_health_snapshot.health_keeper_ids ~keepers_dir
                  |> List.filter reads_keeper
                  |> List.map
                       (compute_standalone_row ~config:auth.Graphql_keeper_read_access.config ~now
                          ~keepers_dir ~writer)
                  |> List.sort (fun left right ->
                         compare
                           (right.mhr_snapshot_bytes
                            + right.mhr_source_snapshot_bytes)
                           (left.mhr_snapshot_bytes
                            + left.mhr_source_snapshot_bytes))
                in
                (now, rows))
          in
          let totals =
            Keeper_memory_health_totals.of_rows
              (List.map totals_row_of_view visible_rows)
          in
          Ok
            { mh_schema = memory_health_schema
            ; mh_generated_at = generated_at
            ; mh_keepers = visible_rows
            ; mh_keeper = None
            ; mh_totals = totals
            })
