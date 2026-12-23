(** Shared Memory OS current-health projection and alert engine. *)

type alert =
  { code : string
  ; severity : Keeper_memory_health_totals.alert_severity
  ; target : string
  ; label : string
  ; message : string
  }

type keeper_health =
  { keeper_id : string
  ; revision : int
  ; updated_at : float option
  ; facts : int
  ; observed_facts : int
  ; derived_facts : int
  ; support_invalidations : int
  ; snapshot_bytes : int
  ; added : int
  ; removed : int
  ; snapshot_present : bool
  ; first_seen : float list option
  ; facts_by_hour : Keeper_memory_journal_outcome.facts_at_hour list
  ; librarian_failures : int
  ; vision_ingest_errors : int
  ; vision_ingest_error_reasons : (string * int) list
  ; read_error : string option
  ; journal_skipped_rows : Keeper_memory_journal_outcome.skipped_rows option
  ; source_revision : int
  ; source_facts : int
  ; source_invalidations : int
  ; source_snapshot_bytes : int
  ; source_snapshot_present : bool
  ; source_read_error : string option
  }

type source_health =
  { revision : int
  ; facts : int
  ; invalidations : int
  ; snapshot_bytes : int
  ; snapshot_present : bool
  ; read_error : string option
  }

let schema = "keeper.memory_os.current_health.v19"

let librarian_failures_metric =
  Keeper_metrics.(to_string MemoryOsLibrarianFailures)
;;

let rendered_bytes facts =
  String.length (Keeper_memory_os_render.render_facts facts)
;;

let rendered_source_bytes ~facts ~invalidations =
  List.fold_left
    (fun total fact ->
       total + String.length (Keeper_memory_source_current.render_fact fact))
    0
    facts
  + List.fold_left
      (fun total invalidation ->
         total
         + String.length
             (Keeper_memory_source_current.render_invalidation invalidation))
      0
      invalidations
;;

let librarian_failures_for_keeper keeper_id =
  Otel_metric_store.metric_value_or_zero
    librarian_failures_metric
    ~labels:[ "keeper", keeper_id; "site", "memory_os_librarian" ]
    ()
  |> int_of_float
;;

(* A toml with an invalid body keeps its row, so a Keeper with a broken
   config stays visible. A toml whose file name is not a Keeper name declares
   no Keeper and has no row. *)
let configured_keeper_ids ~keepers_dir =
  Keeper_types_profile.discover_keepers_toml keepers_dir
  |> List.filter_map (fun discovery ->
    Option.map Keeper_id.Keeper_name.to_string
      (Keeper_types_profile.keeper_toml_discovery_name discovery))
;;

let health_keeper_ids ~keepers_dir =
  configured_keeper_ids ~keepers_dir
  @ List.concat_map
      (fun suffix -> Keeper_memory_os_current.list_present_keeper_ids ~keepers_dir ~suffix)
      [ Keeper_memory_os_current.suffix; Keeper_memory_source_current.suffix ]
  |> List.sort_uniq String.compare
;;

let vision_ingest_error_metric =
  Keeper_metrics.(to_string VisionIngestErrors)
;;

let vision_errors_for_keeper keeper_id =
  List.filter_map
    (fun reason ->
       let count =
         Otel_metric_store.metric_value_or_zero
           vision_ingest_error_metric
           ~labels:[ "keeper", keeper_id; "reason", reason ]
           ()
         |> int_of_float
       in
       if count > 0 then Some (reason, count) else None)
    Keeper_vision_ingest.error_reasons
;;

let source_health ~keepers_dir keeper_id =
  match
    Keeper_memory_source_current.read_for_keepers_dir ~keepers_dir ~keeper_id
  with
  | Ok None ->
    { revision = 0
    ; facts = 0
    ; invalidations = 0
    ; snapshot_bytes = 0
    ; snapshot_present = false
    ; read_error = None
    }
  | Ok (Some snapshot) ->
    { revision = snapshot.revision
    ; facts = List.length snapshot.facts
    ; invalidations = List.length snapshot.invalidations
    ; snapshot_bytes =
        rendered_source_bytes
          ~facts:snapshot.facts
          ~invalidations:snapshot.invalidations
    ; snapshot_present = true
    ; read_error = None
    }
  | Error message ->
    { revision = 0
    ; facts = 0
    ; invalidations = 0
    ; snapshot_bytes = 0
    ; snapshot_present = false
    ; read_error = Some message
    }
;;

let keeper_health ~config:(_ : Workspace.config) ~keepers_dir keeper_id =
  let source_health = source_health ~keepers_dir keeper_id in
  let journal = Keeper_memory_journal_outcome.read ~keepers_dir ~keeper_id in
  let journal_error =
    Option.map
      (fun error -> "memory commit log: " ^ error)
      journal.read_error
  in
  let vision_ingest_error_reasons = vision_errors_for_keeper keeper_id in
  let vision_ingest_errors =
    List.fold_left (fun total (_, count) -> total + count) 0
      vision_ingest_error_reasons
  in
  let librarian_failures = librarian_failures_for_keeper keeper_id in
  match
    Keeper_memory_os_current.read_for_keepers_dir ~keepers_dir ~keeper_id
  with
  | Ok None ->
    { keeper_id
    ; updated_at = None
    ; revision = 0
    ; facts = 0
    ; observed_facts = 0
    ; derived_facts = 0
    ; support_invalidations = 0
    ; snapshot_bytes = 0
    ; added = 0
    ; removed = 0
    ; snapshot_present = false
    ; first_seen = None
    ; facts_by_hour = journal.facts_by_hour
    ; journal_skipped_rows = journal.skipped_rows
    ; librarian_failures
    ; vision_ingest_errors
    ; vision_ingest_error_reasons
    ; read_error = journal_error
    ; source_revision = source_health.revision
    ; source_facts = source_health.facts
    ; source_invalidations = source_health.invalidations
    ; source_snapshot_bytes = source_health.snapshot_bytes
    ; source_snapshot_present = source_health.snapshot_present
    ; source_read_error = source_health.read_error
    }
  | Ok (Some snapshot) ->
    let observed_facts, derived_facts =
      List.fold_left
        (fun (observed, derived) fact ->
           match fact.Keeper_memory_os_types.basis with
           | Keeper_memory_os_types.Observed _ -> observed + 1, derived
           | Keeper_memory_os_types.Derived _ -> observed, derived + 1)
        (0, 0)
        snapshot.facts
    in
    { keeper_id
    ; updated_at = Some snapshot.updated_at
    ; revision = snapshot.revision
    ; facts = List.length snapshot.facts
    ; observed_facts
    ; derived_facts
    ; support_invalidations = List.length snapshot.change.invalidated
    ; snapshot_bytes = rendered_bytes snapshot.facts
    ; added = List.length snapshot.change.added
    ; removed = List.length snapshot.change.removed
    ; snapshot_present = true
    ; first_seen =
        (let times =
           List.map
             (fun (f : Keeper_memory_os_types.fact) -> f.first_seen)
             snapshot.facts
         in
         if List.for_all Keeper_memory_time.displayable times then Some times else None)
    ; facts_by_hour = journal.facts_by_hour
    ; journal_skipped_rows = journal.skipped_rows
    ; librarian_failures
    ; vision_ingest_errors
    ; vision_ingest_error_reasons
    ; read_error = journal_error
    ; source_revision = source_health.revision
    ; source_facts = source_health.facts
    ; source_invalidations = source_health.invalidations
    ; source_snapshot_bytes = source_health.snapshot_bytes
    ; source_snapshot_present = source_health.snapshot_present
    ; source_read_error = source_health.read_error
    }
  | Error message ->
    { keeper_id
    ; updated_at = None
    ; revision = 0
    ; facts = 0
    ; observed_facts = 0
    ; derived_facts = 0
    ; support_invalidations = 0
    ; snapshot_bytes = 0
    ; added = 0
    ; removed = 0
    ; snapshot_present = false
    ; first_seen = None
    ; facts_by_hour = journal.facts_by_hour
    ; journal_skipped_rows = journal.skipped_rows
    ; librarian_failures
    ; vision_ingest_errors
    ; vision_ingest_error_reasons
    ; read_error =
        Some (match journal_error with None -> message | Some journal -> message ^ "; " ^ journal)
    ; source_revision = source_health.revision
    ; source_facts = source_health.facts
    ; source_invalidations = source_health.invalidations
    ; source_snapshot_bytes = source_health.snapshot_bytes
    ; source_snapshot_present = source_health.snapshot_present
    ; source_read_error = source_health.read_error
    }
;;

let alerts (h : keeper_health) : alert list =
  let read_error_alert =
    match h.read_error with
    | None -> []
    | Some message ->
      [ { code = "snapshot_read_error"
        ; severity = Keeper_memory_health_totals.Alert_warn
        ; target = "snapshot_read_error"
        ; label = "읽기"
        ; message
        }
      ]
  in
  let journal_skip_alert =
    match h.journal_skipped_rows with
    | None -> []
    | Some skipped ->
      [ { code = "commit_log_rows_skipped"
        ; severity = Keeper_memory_health_totals.Alert_warn
        ; target = "commit_log_rows_skipped"
        ; label = "Memory commit log"
        ; message = Keeper_memory_journal_outcome.skipped_rows_message skipped
        }
      ]
  in
  let source_read_error_alert =
    match h.source_read_error with
    | None -> []
    | Some message ->
      [ { code = "source_snapshot_read_error"
        ; severity = Keeper_memory_health_totals.Alert_warn
        ; target = "source_snapshot_read_error"
        ; label = "소스 읽기"
        ; message
        }
      ]
  in
  let failure_alert =
    if h.librarian_failures <= 0
    then []
    else if h.snapshot_present
    then
      [ { code = "librarian_failures"
        ; severity = Keeper_memory_health_totals.Alert_warn
        ; target = "librarian_failures"
        ; label = "Librarian"
        ; message =
            "Librarian runs have failed since server start. The current-memory snapshot is available."
        }
      ]
    else
      [ { code = "librarian_starvation"
        ; severity = Keeper_memory_health_totals.Alert_error
        ; target = "librarian_starvation"
        ; label = "Librarian"
        ; message =
            (if h.source_snapshot_present
             then
               "Librarian runs failed and no ordinary current-memory snapshot exists. A source-bound snapshot remains available, but it does not demonstrate or repair Librarian selection."
             else
               "Librarian runs failed and no ordinary or source-bound current-memory snapshot exists; recall has no stored snapshot at this observation.")
        }
      ]
  in
  let vision_ingest_alert =
    if h.vision_ingest_errors <= 0
    then []
    else
      [ { code = "vision_ingest_errors"
        ; severity = Keeper_memory_health_totals.Alert_warn
        ; target = "vision_ingest_errors"
        ; label = "Vision"
        ; message =
            Printf.sprintf
              "Image ingestion failed %d times; those images reached the keeper as text placeholders. Reasons: %s."
              h.vision_ingest_errors
              (String.concat ", "
                 (List.map
                    (fun (reason, count) ->
                       Printf.sprintf "%s x%d" reason count)
                    h.vision_ingest_error_reasons))
        }
      ]
  in
  read_error_alert @ journal_skip_alert @ source_read_error_alert @ failure_alert @ vision_ingest_alert
;;

let alert_to_json (a : alert) =
  `Assoc
    [ "code", `String a.code
    ; "severity", `String (Keeper_memory_health_totals.alert_severity_to_wire a.severity)
    ; "target", `String a.target
    ; "label", `String a.label
    ; "message", `String a.message
    ]
;;

let totals_row (h : keeper_health) : Keeper_memory_health_totals.Row.t =
  { Keeper_memory_health_totals.Row.facts = h.facts
  ; observed_facts = h.observed_facts
  ; derived_facts = h.derived_facts
  ; support_invalidations = h.support_invalidations
  ; snapshot_bytes = h.snapshot_bytes
  ; added = h.added
  ; removed = h.removed
  ; source_facts = h.source_facts
  ; source_invalidations = h.source_invalidations
  ; source_snapshot_bytes = h.source_snapshot_bytes
  ; librarian_failures = h.librarian_failures
  ; vision_ingest_errors = h.vision_ingest_errors
  ; read_error = Option.is_some h.read_error
  ; source_read_error = Option.is_some h.source_read_error
  ; snapshot_present = h.snapshot_present
  ; alerts = List.map (fun (a : alert) -> a.severity) (alerts h)
  }
;;

let zero_pass_changes_json =
  `Assoc
    [ "added", `Int 0
    ; "absorbed", `Int 0
    ; "superseded", `Int 0
    ; "dropped", `Int 0
    ]
;;

let empty_changes_since_start_json =
  `Assoc
    [ "admission", zero_pass_changes_json
    ; "durable", zero_pass_changes_json
    ; "continuity", zero_pass_changes_json
    ; "cleanup", zero_pass_changes_json
    ; "keeper_write", zero_pass_changes_json
    ; "keeper_delete", zero_pass_changes_json
    ; "operator_delete", zero_pass_changes_json
    ]
;;

let keeper_health_entry_to_json ~now ~writer (h : keeper_health) =
  let age_bins_json =
    match h.first_seen with
    | None -> `Null
    | Some timestamps ->
      Keeper_memory_age_bins.to_json
        (Keeper_memory_age_bins.of_first_seen ~now timestamps)
  in
  `Assoc
    [ "keeper_id", `String h.keeper_id
    ; "revision", `Int h.revision
    ; "updated_at", (match h.updated_at with None -> `Null | Some ts -> `Float ts)
    ; "facts", `Int h.facts
    ; "observed_facts", `Int h.observed_facts
    ; "derived_facts", `Int h.derived_facts
    ; "support_invalidations", `Int h.support_invalidations
    ; "snapshot_bytes", `Int h.snapshot_bytes
    ; "added", `Int h.added
    ; "removed", `Int h.removed
    ; "snapshot_present", `Bool h.snapshot_present
    ; "age_bins", age_bins_json
    ; ( "facts_by_hour"
      , Keeper_memory_journal_outcome.(facts_by_hour_to_json (within ~now h.facts_by_hour)) )
    ; "changes_since_start", empty_changes_since_start_json
    ; "writer", writer h.keeper_id
    ; "librarian_failures", `Int h.librarian_failures
    ; "vision_ingest_errors", `Int h.vision_ingest_errors
    ; ( "vision_ingest_error_reasons"
      , `List
          (List.map
             (fun (reason, count) ->
                `Assoc [ ("reason", `String reason); ("count", `Int count) ])
             h.vision_ingest_error_reasons) )
    ; ( "read_error"
      , match h.read_error with
        | Some message -> `String message
        | None -> `Null )
    ; "source_revision", `Int h.source_revision
    ; "source_facts", `Int h.source_facts
    ; "source_invalidations", `Int h.source_invalidations
    ; "source_snapshot_bytes", `Int h.source_snapshot_bytes
    ; "source_snapshot_present", `Bool h.source_snapshot_present
    ; ( "source_read_error"
      , match h.source_read_error with
        | Some message -> `String message
        | None -> `Null )
    ; "alerts", `List (List.map alert_to_json (alerts h))
    ]
;;
