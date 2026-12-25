module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Health = Keeper_memory_health
module Snapshot = Keeper_memory_health_snapshot

let alert_code_name : Snapshot.alert_code -> string = function
  | Snapshot_read_error -> "SNAPSHOT_READ_ERROR"
  | Commit_log_rows_skipped -> "COMMIT_LOG_ROWS_SKIPPED"
  | Source_snapshot_read_error -> "SOURCE_SNAPSHOT_READ_ERROR"
  | Librarian_failures -> "LIBRARIAN_FAILURES"
  | Librarian_starvation -> "LIBRARIAN_STARVATION"
  | Vision_ingest_errors -> "VISION_INGEST_ERRORS"

let alert_code_typ =
  Schema.enum "KeeperMemoryHealthAlertCode"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (alert_code_name v) ~value:v)
         Snapshot.all_of_alert_code)

let alert_severity_name : Snapshot.alert_severity -> string = function
  | Alert_warn -> "WARN"
  | Alert_error -> "ERROR"

let alert_severity_typ =
  Schema.enum "KeeperMemoryHealthAlertSeverity"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (alert_severity_name v) ~value:v)
         Snapshot.all_of_alert_severity)

let alert_typ =
  Schema.obj "KeeperMemoryHealthAlert"
    ~fields:
      [ Schema.field "code"
          ~typ:(Schema.non_null alert_code_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Snapshot.alert) -> a.code)
      ; Schema.field "severity"
          ~typ:(Schema.non_null alert_severity_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Snapshot.alert) -> a.severity)
      ; Schema.field "label"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Snapshot.alert) -> a.label)
      ; Schema.field "message"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Snapshot.alert) -> a.message)
      ]

let facts_at_hour_typ =
  Schema.obj "KeeperMemoryFactsAtHour"
    ~fields:
      [ Schema.field "recordedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_memory_journal_outcome.facts_at_hour) ->
            p.recorded_at)
      ; Schema.field "facts"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_memory_journal_outcome.facts_at_hour) ->
            p.facts)
      ]

let health_typ =
  Schema.obj "KeeperMemoryHealth"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.keeper_id)
      ; Schema.field "revision"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.revision)
      ; Schema.field "facts"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.facts)
      ; Schema.field "observedFacts"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.observed_facts)
      ; Schema.field "derivedFacts"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.derived_facts)
      ; Schema.field "supportInvalidations"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.support_invalidations)
      ; Schema.field "snapshotBytes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.snapshot_bytes)
      ; Schema.field "added"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.added)
      ; Schema.field "removed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.removed)
      ; Schema.field "snapshotPresent"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.snapshot_present)
      ; Schema.field "ageBins"
          ~typ:(Schema.list (Schema.non_null Schema.int))
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) ->
            Option.map Keeper_memory_age_bins.counts r.age_bins)
      ; Schema.field "factsByHour"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null facts_at_hour_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.facts_by_hour)
      ; Schema.field "librarianFailures"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.librarian_failures)
      ; Schema.field "visionIngestErrors"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.vision_ingest_errors)
      ; Schema.field "readError"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.read_error)
      ; Schema.field "sourceFacts"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.source_facts)
      ; Schema.field "sourceInvalidations"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.source_invalidations)
      ; Schema.field "sourceReadError"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> r.health.source_read_error)
      ; Schema.field "alerts"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null alert_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : Health.row) -> Snapshot.alerts r.health)
      ]

let read_one (live : Graphql_request_context.live_ctx) ~keeper =
  Graphql_keeper_waits.read_readable_keeper
    ~submit:Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ live keeper
    (fun () ->
      Health.read_row ~base_path:live.workspace_config.base_path ~keeper)

let health_field =
  Schema.io_field "keeperMemoryHealth"
    ~typ:health_typ
    ~args:Arg.[ Arg.arg "keeper" ~typ:(Arg.non_null Arg.string) ]
    ~resolve:(fun info () keeper ->
      Result.bind
        (Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query"
           ~field:"keeperMemoryHealth")
        (read_one ~keeper))

let fleet_field =
  Schema.io_field "keeperMemoryHealthFleet"
    ~typ:(Schema.non_null (Schema.list (Schema.non_null health_typ)))
    ~args:Arg.[]
    ~resolve:(fun info () ->
      Result.map
        (fun (live : Graphql_request_context.live_ctx) ->
          live.keeper_memory_health ())
        (Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query"
           ~field:"keeperMemoryHealthFleet"))
