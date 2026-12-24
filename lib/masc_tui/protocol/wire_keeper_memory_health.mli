(** Keeper memory health wire codecs: one row per Keeper and the fleet totals. *)

val keeper_memory_health_path : ?keeper:string -> unit -> string

(** {1 Fleet Keeper Memory Health ([/api/v1/dashboard/keeper-memory-health])} *)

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
  age_bins : Keeper_memory_age_bins.t option;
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

val memory_health_alert_severity_to_string :
  memory_health_alert_severity -> string

val memory_health_fleet_totals :
  keeper_memory_health_fleet -> int * int * int * int * int
(** Returns [(total_facts, total_invalidations, total_alerts, warn_alerts, error_alerts)]. *)

val decode_keeper_memory_health_fleet :
  Yojson.Safe.t -> (keeper_memory_health_fleet, string) result

val decode_keeper_memory_health_single :
  Yojson.Safe.t -> (keeper_memory_health_row option, string) result
