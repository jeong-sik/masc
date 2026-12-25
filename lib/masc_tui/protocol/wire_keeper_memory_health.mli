(** Keeper memory health wire codecs: one row per Keeper and the fleet totals. *)

val keeper_memory_health_path : ?keeper:string -> unit -> string
(** GraphQL [Query.keeperMemoryHealth] of [keeper], or
    [Query.keeperMemoryHealthFleet] without one. *)

type memory_health_alert_code = Keeper_memory_health_graphql_t.alert_code =
  | Snapshot_read_error
  | Commit_log_rows_skipped
  | Source_snapshot_read_error
  | Librarian_failures
  | Librarian_starvation
  | Vision_ingest_errors

type memory_health_alert_severity = Keeper_memory_health_graphql_t.alert_severity =
  | Alert_warn
  | Alert_error

type memory_health_alert = Keeper_memory_health_graphql_t.alert = {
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

val memory_health_alert_code_to_string : memory_health_alert_code -> string

val memory_health_alert_severity_to_string :
  memory_health_alert_severity -> string

val memory_health_fleet_totals :
  keeper_memory_health_row list -> int * int * int * int * int
(** Returns [(total_facts, total_invalidations, total_alerts, warn_alerts, error_alerts)]. *)

val decode_keeper_memory_health_fleet :
  Yojson.Safe.t -> (keeper_memory_health_row list, string) result

val decode_keeper_memory_health_single :
  Yojson.Safe.t -> (keeper_memory_health_row option, string) result
(** [None] when the fleet has no Keeper of the asked name. *)
