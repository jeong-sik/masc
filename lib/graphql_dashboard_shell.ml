module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* ------------------------------------------------------------------------- *)
(* Closed GraphQL enums (payload-free 0-arg constructors for graphql 0.14.0) *)
(* ------------------------------------------------------------------------- *)

type shell_source =
  | Source_snapshot
  | Source_live_fallback
[@@deriving enumerate]

let shell_source_name = function
  | Source_snapshot -> "SNAPSHOT"
  | Source_live_fallback -> "LIVE_FALLBACK"

type config_source =
  | Cs_env
  | Cs_local_masc
  | Cs_invalid_env
  | Cs_missing
[@@deriving enumerate]

let config_source_name = function
  | Cs_env -> "ENV"
  | Cs_local_masc -> "LOCAL_MASC"
  | Cs_invalid_env -> "INVALID_ENV"
  | Cs_missing -> "MISSING"

let config_source_of_resolver = function
  | Config_dir_resolver.Env -> Cs_env
  | Config_dir_resolver.Local_masc -> Cs_local_masc
  | Config_dir_resolver.Invalid_env -> Cs_invalid_env
  | Config_dir_resolver.Missing -> Cs_missing

let config_source_of_wire = function
  | "env" -> Some Cs_env
  | "local_masc" -> Some Cs_local_masc
  | "invalid_env" -> Some Cs_invalid_env
  | "missing" -> Some Cs_missing
  | _ -> None

type config_status =
  | Cst_ready
  | Cst_warn
  | Cst_invalid_env
  | Cst_missing
[@@deriving enumerate]

let config_status_name = function
  | Cst_ready -> "READY"
  | Cst_warn -> "WARN"
  | Cst_invalid_env -> "INVALID_ENV"
  | Cst_missing -> "MISSING"

let config_status_of_resolver = function
  | Config_dir_resolver.Ready -> Cst_ready
  | Config_dir_resolver.Warn -> Cst_warn
  | Config_dir_resolver.Invalid_env_status -> Cst_invalid_env
  | Config_dir_resolver.Missing_status -> Cst_missing

let config_status_of_wire = function
  | "ready" -> Some Cst_ready
  | "warn" -> Some Cst_warn
  | "invalid_env" -> Some Cst_invalid_env
  | "missing" -> Some Cst_missing
  | _ -> None

type disk_status =
  | Dst_ok
  | Dst_warning
  | Dst_critical
  | Dst_error
  | Dst_unavailable
[@@deriving enumerate]

let disk_status_name = function
  | Dst_ok -> "OK"
  | Dst_warning -> "WARNING"
  | Dst_critical -> "CRITICAL"
  | Dst_error -> "ERROR"
  | Dst_unavailable -> "UNAVAILABLE"

let disk_status_of_wire = function
  | "ok" -> Some Dst_ok
  | "warning" -> Some Dst_warning
  | "critical" -> Some Dst_critical
  | "error" -> Some Dst_error
  | "unavailable" -> Some Dst_unavailable
  | _ -> None

type disk_health_status =
  | Dhs_healthy
  | Dhs_low_space
  | Dhs_critical_space
  | Dhs_exhausted_enospc
  | Dhs_probe_unavailable
[@@deriving enumerate]

let disk_health_status_name = function
  | Dhs_healthy -> "HEALTHY"
  | Dhs_low_space -> "LOW_SPACE"
  | Dhs_critical_space -> "CRITICAL_SPACE"
  | Dhs_exhausted_enospc -> "EXHAUSTED_ENOSPC"
  | Dhs_probe_unavailable -> "PROBE_UNAVAILABLE"

let disk_health_status_of_wire = function
  | "healthy" -> Some Dhs_healthy
  | "low_space" -> Some Dhs_low_space
  | "critical_space" -> Some Dhs_critical_space
  | "exhausted_enospc" -> Some Dhs_exhausted_enospc
  | "probe_unavailable" -> Some Dhs_probe_unavailable
  | _ -> None

type disk_status_reason =
  | Dsr_low_disk_space
  | Dsr_critical_disk_space
  | Dsr_disk_probe_unavailable
  | Dsr_storage_space_exhausted_enospc
[@@deriving enumerate]

let disk_status_reason_name = function
  | Dsr_low_disk_space -> "LOW_DISK_SPACE"
  | Dsr_critical_disk_space -> "CRITICAL_DISK_SPACE"
  | Dsr_disk_probe_unavailable -> "DISK_PROBE_UNAVAILABLE"
  | Dsr_storage_space_exhausted_enospc -> "STORAGE_SPACE_EXHAUSTED_ENOSPC"

let disk_status_reason_of_wire = function
  | "low_disk_space" -> Some Dsr_low_disk_space
  | "critical_disk_space" -> Some Dsr_critical_disk_space
  | "disk_probe_unavailable" -> Some Dsr_disk_probe_unavailable
  | "storage_space_exhausted_enospc" -> Some Dsr_storage_space_exhausted_enospc
  | _ -> None

(* ------------------------------------------------------------------------- *)
(* Internal projection records                                               *)
(* ------------------------------------------------------------------------- *)

type shell_status =
  { st_base_path : string
  ; st_workspace_root : string
  ; st_workspace_path : string
  ; st_workspace_differs : bool
  ; st_project : string
  ; st_tempo_interval_s : float option
  ; st_version : string option
  }

type shell_paths =
  { sp_process_cwd : string
  ; sp_effective_base_path : string
  ; sp_effective_masc_root : string
  ; sp_current_task_path : string
  ; sp_current_task_shape : string
  ; sp_current_task_error : string option
  ; sp_input_base_path : string option
  ; sp_env_masc_base_path : string option
  ; sp_resolution_source : string option
  ; sp_effective_has_masc_dir : bool
  ; sp_roots_diverge : bool
  ; sp_strict_mode_requested : bool
  ; sp_startup_rejected : bool
  ; sp_startup_abort_eligible : bool
  ; sp_warning : string option
  }

type shell_counts =
  { sc_agents : int
  ; sc_tasks : int
  ; sc_tasks_done_24h : int
  ; sc_keepers : int
  ; sc_persisted_keepers : int option
  ; sc_configured_keepers : int
  ; sc_total_runtimes : int
  }

type shell_scorecard =
  { sr_tasks_done_24h : int
  ; sr_tasks_done_total : int
  ; sr_tasks_in_progress : int
  ; sr_tasks_claimed : int
  ; sr_tasks_awaiting_verification : int
  ; sr_tasks_todo : int
  ; sr_tasks_cancelled : int
  ; sr_unanswered_rejections : int
  ; sr_oldest_unanswered_rejection_at : string option
  ; sr_turns_24h : int option
  ; sr_verifications_passed_24h : int option
  ; sr_verifications_rejected_24h : int option
  ; sr_board_posts_24h : int option
  ; sr_cost_24h_usd : float option
  ; sr_goals_completed_24h : int option
  }

type shell_group =
  { sg_group : string option
  ; sg_keeper_count : int
  ; sg_keepers : string list
  }

type config_path_item =
  { cpi_path : string
  ; cpi_exists : bool
  ; cpi_source : config_source
  }

type config_resolution =
  { cr_status : config_status
  ; cr_warnings : string list
  ; cr_config_root : config_path_item
  ; cr_prompts : config_path_item
  ; cr_keepers : config_path_item
  }

type disk_filesystem_measured =
  { dfm_path : string
  ; dfm_filesystem : string
  ; dfm_mounted_on : string
  ; dfm_total_bytes : string
  ; dfm_used_bytes : string
  ; dfm_available_bytes : string
  ; dfm_capacity_percent : float
  ; dfm_available_percent : float
  }

type disk_filesystem =
  | Df_measured of disk_filesystem_measured
  | Df_probe_error of string

type disk_observation =
  { do_masc_root : string
  ; do_snapshot_ttl_sec : float
  ; do_status : disk_status
  ; do_health_status : disk_health_status
  ; do_status_reasons : disk_status_reason list
  ; do_operator_action_required : bool
  ; do_exhaustion_total : int
  ; do_last_exhaustion_ts : float option
  ; do_filesystem : disk_filesystem
  }

type snapshot =
  { ds_generated_at : string
  ; ds_light : bool
  ; ds_source : shell_source
  ; ds_status : shell_status
  ; ds_paths : shell_paths
  ; ds_counts : shell_counts
  ; ds_scorecard_24h : shell_scorecard option
  ; ds_groups : shell_group list
  ; ds_capabilities : string list
  ; ds_config_resolution : config_resolution option
  ; ds_disk_observation : disk_observation option
  }

(* ------------------------------------------------------------------------- *)
(* Typed decoding of published Dashboard_snapshot JSON                       *)
(* ------------------------------------------------------------------------- *)

let ( let* ) = Option.bind

let opt_nonblank_string json key =
  match Json_util.get_string json key with
  | Some s ->
      let trimmed = String.trim s in
      if String.equal trimmed "" then None else Some trimmed
  | None -> None

let int_nonneg_with_default json key ~default =
  match Json_util.get_int json key with
  | Some n when n >= 0 -> n
  | Some _ | None -> default

let opt_nonneg_int json key =
  match Json_util.get_int json key with
  | Some n when n >= 0 -> Some n
  | Some _ | None -> None

let opt_finite_float json key =
  match Json_util.get_float json key with
  | Some f when Float.is_finite f -> Some f
  | Some _ | None -> None

let decimal_bytes_of_json json key =
  match Json_util.assoc_member_opt key json with
  | Some (`Int i) when i >= 0 -> Some (Int.to_string i)
  | Some (`Intlit s) ->
      let trimmed = String.trim s in
      if String.length trimmed > 0
         && String.for_all (fun c -> c >= '0' && c <= '9') trimmed
      then Some trimmed
      else None
  | Some (`Float f) when Float.is_finite f && f >= 0.0 ->
      let v = if Float.equal f (-0.0) then 0.0 else f in
      Some (Printf.sprintf "%.0f" v)
  | Some (`String s) ->
      let trimmed = String.trim s in
      if String.length trimmed > 0
         && String.for_all (fun c -> c >= '0' && c <= '9') trimmed
      then Some trimmed
      else None
  | Some (`Null | `Bool _ | `Int _ | `Float _ | `Assoc _ | `List _) | None ->
      None

let string_list_preserve_nonempty json key =
  match Json_util.assoc_member_opt key json with
  | Some (`List items) ->
      List.filter_map
        (function
          | `String s ->
              let trimmed = String.trim s in
              if String.equal trimmed "" then None else Some trimmed
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _
          | `List _ -> None)
        items
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _)
  | None -> []

let decode_disk_filesystem json =
  match opt_nonblank_string json "error" with
  | Some err -> Some (Df_probe_error err)
  | None ->
      let* dfm_path = opt_nonblank_string json "path" in
      let* dfm_filesystem = opt_nonblank_string json "filesystem" in
      let* dfm_mounted_on = opt_nonblank_string json "mounted_on" in
      let* dfm_total_bytes = decimal_bytes_of_json json "total_bytes" in
      let* dfm_used_bytes = decimal_bytes_of_json json "used_bytes" in
      let* dfm_available_bytes = decimal_bytes_of_json json "available_bytes" in
      let* dfm_capacity_percent = opt_finite_float json "capacity_percent" in
      let* dfm_available_percent = opt_finite_float json "available_percent" in
      Some
        (Df_measured
           { dfm_path
           ; dfm_filesystem
           ; dfm_mounted_on
           ; dfm_total_bytes
           ; dfm_used_bytes
           ; dfm_available_bytes
           ; dfm_capacity_percent
           ; dfm_available_percent
           })

let decode_disk_observation json =
  match json with
  | `Assoc _ ->
      let* do_masc_root = opt_nonblank_string json "masc_root" in
      let* status_raw = opt_nonblank_string json "status" in
      let* do_status = disk_status_of_wire status_raw in
      let* health_raw = opt_nonblank_string json "health_status" in
      let* do_health_status = disk_health_status_of_wire health_raw in
      let* fs_json = Json_util.get_object json "filesystem" in
      let* do_filesystem = decode_disk_filesystem fs_json in
      let do_snapshot_ttl_sec =
        match opt_finite_float json "snapshot_ttl_sec" with
        | Some ttl when ttl > 0.0 -> ttl
        | Some _ | None -> Keeper_disk_pressure.snapshot_ttl_sec ()
      in
      let do_status_reasons =
        string_list_preserve_nonempty json "status_reasons"
        |> List.filter_map disk_status_reason_of_wire
      in
      let do_operator_action_required =
        Option.value ~default:false
          (Json_util.get_bool json "operator_action_required")
      in
      let do_exhaustion_total =
        int_nonneg_with_default json
          "storage_space_exhaustion_observations_total" ~default:0
      in
      let do_last_exhaustion_ts =
        opt_finite_float json "last_storage_space_exhaustion_ts"
      in
      Some
        { do_masc_root
        ; do_snapshot_ttl_sec
        ; do_status
        ; do_health_status
        ; do_status_reasons
        ; do_operator_action_required
        ; do_exhaustion_total
        ; do_last_exhaustion_ts
        ; do_filesystem
        }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let decode_config_path_item json =
  let* cpi_path = Json_util.get_string json "path" in
  let* cpi_exists = Json_util.get_bool json "exists" in
  let* source_raw = opt_nonblank_string json "source" in
  let* cpi_source = config_source_of_wire source_raw in
  Some { cpi_path; cpi_exists; cpi_source }

let decode_config_resolution json =
  match json with
  | `Assoc _ ->
      let* status_raw = opt_nonblank_string json "status" in
      let* cr_status = config_status_of_wire status_raw in
      let* config_root_json = Json_util.get_object json "config_root" in
      let* cr_config_root = decode_config_path_item config_root_json in
      let* prompts_json = Json_util.get_object json "prompts" in
      let* cr_prompts = decode_config_path_item prompts_json in
      let* keepers_json = Json_util.get_object json "keepers" in
      let* cr_keepers = decode_config_path_item keepers_json in
      let cr_warnings = string_list_preserve_nonempty json "warnings" in
      Some
        { cr_status
        ; cr_warnings
        ; cr_config_root
        ; cr_prompts
        ; cr_keepers
        }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let decode_status ~(config : Workspace.config) json =
  let status_obj =
    Option.value ~default:(`Assoc []) (Json_util.get_object json "status")
  in
  let st_base_path =
    Option.value ~default:config.base_path
      (opt_nonblank_string status_obj "base_path")
  in
  let st_workspace_root =
    Option.value ~default:st_base_path
      (opt_nonblank_string status_obj "workspace_root")
  in
  let st_workspace_path =
    Option.value ~default:config.workspace_path
      (opt_nonblank_string status_obj "workspace_path")
  in
  let st_workspace_differs =
    Option.value
      ~default:(not (String.equal st_workspace_path st_base_path))
      (Json_util.get_bool status_obj "workspace_differs")
  in
  let st_project =
    match opt_nonblank_string status_obj "project" with
    | Some p -> p
    | None ->
        Option.value ~default:"default" (opt_nonblank_string json "project")
  in
  let st_tempo_interval_s = opt_finite_float status_obj "tempo_interval_s" in
  let st_version =
    match opt_nonblank_string status_obj "version" with
    | Some _ as v -> v
    | None -> opt_nonblank_string json "version"
  in
  { st_base_path
  ; st_workspace_root
  ; st_workspace_path
  ; st_workspace_differs
  ; st_project
  ; st_tempo_interval_s
  ; st_version
  }

let default_paths ~(config : Workspace.config) =
  let effective_masc_root = Workspace.masc_dir config in
  { sp_process_cwd = config.base_path
  ; sp_effective_base_path = config.base_path
  ; sp_effective_masc_root = effective_masc_root
  ; sp_current_task_path = ""
  ; sp_current_task_shape = "absent"
  ; sp_current_task_error = None
  ; sp_input_base_path = None
  ; sp_env_masc_base_path = None
  ; sp_resolution_source = None
  ; sp_effective_has_masc_dir = false
  ; sp_roots_diverge = false
  ; sp_strict_mode_requested = false
  ; sp_startup_rejected = false
  ; sp_startup_abort_eligible = false
  ; sp_warning = None
  }

let decode_paths ~(config : Workspace.config) json =
  match Json_util.get_object json "paths" with
  | None -> default_paths ~config
  | Some p ->
      let fallback = default_paths ~config in
      { sp_process_cwd =
          Option.value ~default:fallback.sp_process_cwd
            (opt_nonblank_string p "cwd")
      ; sp_effective_base_path =
          Option.value ~default:fallback.sp_effective_base_path
            (opt_nonblank_string p "effective_base_path")
      ; sp_effective_masc_root =
          Option.value ~default:fallback.sp_effective_masc_root
            (opt_nonblank_string p "effective_masc_root")
      ; sp_current_task_path =
          Option.value ~default:fallback.sp_current_task_path
            (Json_util.get_string p "current_task_path")
      ; sp_current_task_shape =
          Option.value ~default:fallback.sp_current_task_shape
            (opt_nonblank_string p "current_task_shape")
      ; sp_current_task_error = opt_nonblank_string p "current_task_error"
      ; sp_input_base_path = opt_nonblank_string p "input_base_path"
      ; sp_env_masc_base_path = opt_nonblank_string p "env_masc_base_path"
      ; sp_resolution_source = opt_nonblank_string p "resolution_source"
      ; sp_effective_has_masc_dir =
          Option.value ~default:false
            (Json_util.get_bool p "effective_has_masc_dir")
      ; sp_roots_diverge =
          Option.value ~default:false (Json_util.get_bool p "roots_diverge")
      ; sp_strict_mode_requested =
          Option.value ~default:false
            (Json_util.get_bool p "strict_mode_requested")
      ; sp_startup_rejected =
          Option.value ~default:false (Json_util.get_bool p "startup_rejected")
      ; sp_startup_abort_eligible =
          Option.value ~default:false
            (Json_util.get_bool p "startup_abort_eligible")
      ; sp_warning = opt_nonblank_string p "warning"
      }

let decode_counts json =
  let c =
    Option.value ~default:(`Assoc []) (Json_util.get_object json "counts")
  in
  let sc_agents = int_nonneg_with_default c "agents" ~default:0 in
  let sc_tasks = int_nonneg_with_default c "tasks" ~default:0 in
  let sc_tasks_done_24h =
    int_nonneg_with_default c "tasks_done_24h" ~default:0
  in
  let sc_keepers = int_nonneg_with_default c "keepers" ~default:0 in
  let sc_persisted_keepers =
    match opt_nonneg_int c "persisted_keepers" with
    | Some _ as v -> v
    | None -> opt_nonneg_int json "persisted_keepers"
  in
  let sc_configured_keepers =
    match opt_nonneg_int json "configured_keepers" with
    | Some n -> n
    | None -> int_nonneg_with_default c "configured_keepers" ~default:0
  in
  let sc_total_runtimes =
    int_nonneg_with_default c "total_runtimes"
      ~default:(sc_agents + sc_keepers)
  in
  { sc_agents
  ; sc_tasks
  ; sc_tasks_done_24h
  ; sc_keepers
  ; sc_persisted_keepers
  ; sc_configured_keepers
  ; sc_total_runtimes
  }

let decode_scorecard json =
  match Json_util.get_object json "scorecard_24h" with
  | None -> None
  | Some s ->
      Some
        { sr_tasks_done_24h =
            int_nonneg_with_default s "tasks_done_24h" ~default:0
        ; sr_tasks_done_total =
            int_nonneg_with_default s "tasks_done_total" ~default:0
        ; sr_tasks_in_progress =
            int_nonneg_with_default s "tasks_in_progress" ~default:0
        ; sr_tasks_claimed =
            int_nonneg_with_default s "tasks_claimed" ~default:0
        ; sr_tasks_awaiting_verification =
            int_nonneg_with_default s "tasks_awaiting_verification" ~default:0
        ; sr_tasks_todo = int_nonneg_with_default s "tasks_todo" ~default:0
        ; sr_tasks_cancelled =
            int_nonneg_with_default s "tasks_cancelled" ~default:0
        ; sr_unanswered_rejections =
            int_nonneg_with_default s "unanswered_rejections" ~default:0
        ; sr_oldest_unanswered_rejection_at =
            opt_nonblank_string s "oldest_unanswered_rejection_at"
        ; sr_turns_24h = opt_nonneg_int s "turns_24h"
        ; sr_verifications_passed_24h =
            opt_nonneg_int s "verifications_passed_24h"
        ; sr_verifications_rejected_24h =
            opt_nonneg_int s "verifications_rejected_24h"
        ; sr_board_posts_24h = opt_nonneg_int s "board_posts_24h"
        ; sr_cost_24h_usd = opt_finite_float s "cost_24h_usd"
        ; sr_goals_completed_24h = opt_nonneg_int s "goals_completed_24h"
        }

let decode_groups json =
  match Json_util.assoc_member_opt "groups" json with
  | Some (`List items) ->
      List.filter_map
        (function
          | `Assoc _ as item ->
              let sg_keepers = string_list_preserve_nonempty item "keepers" in
              let sg_keeper_count =
                int_nonneg_with_default item "keeper_count"
                  ~default:(List.length sg_keepers)
              in
              let sg_group = opt_nonblank_string item "group" in
              Some { sg_group; sg_keeper_count; sg_keepers }
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
          | `List _ -> None)
        items
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _)
  | None -> []

let decode_snapshot_json ~(config : Workspace.config) ~light json =
  match json with
  | `Assoc _ ->
      let ds_generated_at =
        match opt_nonblank_string json "generated_at" with
        | Some ts -> ts
        | None -> Masc_domain.now_iso ()
      in
      let ds_config_resolution =
        Option.bind
          (Json_util.get_object json "config_resolution")
          decode_config_resolution
      in
      let disk_json_opt =
        match
          Option.bind
            (Json_util.get_object json "runtime_resolution")
            (fun rt -> Json_util.get_object rt "disk_observation")
        with
        | Some _ as d -> d
        | None -> Json_util.get_object json "disk_observation"
      in
      let ds_disk_observation =
        Option.bind disk_json_opt decode_disk_observation
      in
      Some
        { ds_generated_at
        ; ds_light = light
        ; ds_source = Source_snapshot
        ; ds_status = decode_status ~config json
        ; ds_paths = decode_paths ~config json
        ; ds_counts = decode_counts json
        ; ds_scorecard_24h = decode_scorecard json
        ; ds_groups = decode_groups json
        ; ds_capabilities = string_list_preserve_nonempty json "capabilities"
        ; ds_config_resolution
        ; ds_disk_observation
        }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

(* ------------------------------------------------------------------------- *)
(* Physical-identity cache for decoded Dashboard_snapshot values             *)
(* ------------------------------------------------------------------------- *)

type decoded_slot =
  { slot_json : Yojson.Safe.t
  ; slot_base_path : string
  ; slot_workspace_path : string
  ; slot_masc_root : string
  ; slot_snapshot : snapshot
  }

type decoded_cache =
  { full_slot : decoded_slot option
  ; light_slot : decoded_slot option
  }

let empty_decoded_cache = { full_slot = None; light_slot = None }
let snapshot_decode_cache : decoded_cache Atomic.t =
  Atomic.make empty_decoded_cache
let snapshot_decode_hits_counter = Atomic.make 0
let snapshot_decode_misses_counter = Atomic.make 0

let published_shell_reader :
    (Workspace.config -> (Yojson.Safe.t * Yojson.Safe.t) option) Atomic.t =
  Atomic.make (fun _ -> None)

let install_published_shell_reader reader =
  Atomic.set published_shell_reader reader

let slot_matches ~(config : Workspace.config) ~masc_root ~json
    (slot : decoded_slot) =
  slot.slot_json == json
  && String.equal slot.slot_base_path config.base_path
  && String.equal slot.slot_workspace_path config.workspace_path
  && String.equal slot.slot_masc_root masc_root

let read_published_snapshot ~light (config : Workspace.config) :
    snapshot option =
  match (Atomic.get published_shell_reader) config with
  | None -> None
  | Some (full_json, light_json) ->
      let source_json = if light then light_json else full_json in
      let masc_root = Workspace.masc_dir config in
      let cache = Atomic.get snapshot_decode_cache in
      let existing = if light then cache.light_slot else cache.full_slot in
      (match existing with
       | Some slot when slot_matches ~config ~masc_root ~json:source_json slot ->
           Atomic.incr snapshot_decode_hits_counter;
           Some slot.slot_snapshot
       | Some _ | None ->
           (match decode_snapshot_json ~config ~light source_json with
            | None -> None
            | Some decoded ->
                Atomic.incr snapshot_decode_misses_counter;
                let next_slot =
                  Some
                    { slot_json = source_json
                    ; slot_base_path = config.base_path
                    ; slot_workspace_path = config.workspace_path
                    ; slot_masc_root = masc_root
                    ; slot_snapshot = decoded
                    }
                in
                Lockfree_atomic.update snapshot_decode_cache (fun prev ->
                  if light then { prev with light_slot = next_slot }
                  else { prev with full_slot = next_slot });
                Some decoded))

(* ------------------------------------------------------------------------- *)
(* Live fallback (cold startup / offline tests without Dashboard_snapshot)   *)
(* ------------------------------------------------------------------------- *)

let parse_rfc3339_unix (s : string) : float option =
  match Ptime.of_rfc3339 ~strict:false (String.trim s) with
  | Ok (t, _, _) -> Some (Ptime.to_float_s t)
  | Error _ -> None

let tasks_24h_rollup ~now (tasks : Masc_domain.task list) =
  let cutoff = now -. Masc_time_constants.day in
  let done_24h = ref 0 in
  let done_total = ref 0 in
  let in_progress = ref 0 in
  let claimed = ref 0 in
  let awaiting_verification = ref 0 in
  let todo = ref 0 in
  let cancelled = ref 0 in
  List.iter
    (fun (t : Masc_domain.task) ->
      match t.task_status with
      | Masc_domain.Todo -> incr todo
      | Masc_domain.Claimed _ -> incr claimed
      | Masc_domain.InProgress _ -> incr in_progress
      | Masc_domain.AwaitingVerification _ -> incr awaiting_verification
      | Masc_domain.Cancelled _ -> incr cancelled
      | Masc_domain.Done { completed_at; _ } ->
          incr done_total;
          (match parse_rfc3339_unix completed_at with
           | Some ts when ts >= cutoff && ts <= now +. 300.0 -> incr done_24h
           | Some _ | None -> ()))
    tasks;
  ( !done_24h
  , !done_total
  , !in_progress
  , !claimed
  , !awaiting_verification
  , !todo
  , !cancelled )

let oldest_unanswered_rejection_at rejections =
  List.fold_left
    (fun oldest rejection ->
      let at = (Workspace.rejection_of_unanswered rejection).committed_at in
      match parse_rfc3339_unix at, oldest with
      | None, _ -> oldest
      | Some time, Some (earliest, _) when Float.compare earliest time <= 0 ->
          oldest
      | Some time, (Some _ | None) -> Some (time, at))
    None rejections
  |> Option.map snd

let general_agent_count_light (config : Workspace.config) =
  if not (Workspace.is_initialized config) then 0
  else
    Workspace.list_dir config (Workspace.agents_dir config)
    |> List.fold_left
         (fun count name ->
           if String.equal name ""
              || String.contains name '/'
              || not (Filename.check_suffix name ".json")
           then count
           else
             let path = Filename.concat (Workspace.agents_dir config) name in
             match Workspace.read_json_doc config path with
             | Ok (Some json) ->
                 (match Json_util.assoc_string_opt "status" json with
                  | Some status ->
                      (match
                         Masc_domain.agent_status_of_string_opt
                           (String.lowercase_ascii (String.trim status))
                       with
                       | Some
                           ( Masc_domain.Active
                           | Masc_domain.Busy
                           | Masc_domain.Listening ) ->
                           let agent_type =
                             Json_util.assoc_string_opt "agent_type" json
                             |> Option.value ~default:"unknown"
                             |> String.trim
                             |> String.lowercase_ascii
                           in
                           if String.equal agent_type "keeper" then count
                           else count + 1
                       | Some Masc_domain.Inactive | None -> count)
                  | None -> count)
             | Ok None | Error _ -> count)
         0

let general_agent_count_full (config : Workspace.config) =
  Workspace.get_active_agents config
  |> List.fold_left
       (fun count (agent : Masc_domain.agent) ->
         let kind = String.lowercase_ascii (String.trim agent.agent_type) in
         if String.equal kind "keeper" then count else count + 1)
       0

let fleet_turns_24h_from_pulse ~now ~base_path keeper_names =
  let total = ref 0 in
  let seeded = ref 0 in
  List.iter
    (fun keeper_name ->
      match Keeper_turn_pulse.get ~base_path ~keeper_name with
      | None -> ()
      | Some pulse ->
          incr seeded;
          total := !total + Keeper_turn_pulse.turns_in_window ~now pulse)
    keeper_names;
  if !seeded > 0 then Some !total else None

let verifications_24h_of_events ~config ~now ~light =
  if light then None, None
  else
    match
      Dashboard_task_loop.read config
        ~window_start:(now -. Masc_time_constants.day)
        ~window_end:(now +. 300.0)
    with
    | Ok { Dashboard_task_loop.loop; unreadable_rows = 0 } ->
        Some loop.approved, Some loop.rejected
    | Ok { Dashboard_task_loop.unreadable_rows = _; loop = _ } | Error _ ->
        None, None

let board_posts_24h_in_process ~(config : Workspace.config) ~now ~light =
  if light || not (String.equal (Board_dispatch.backend_name ()) "jsonl") then
    None
  else
    try
      let store = Board_dispatch.backend () in
      match
        Board_dispatch.check_store_workspace ~base_path:config.base_path store
      with
      | Error _ -> None
      | Ok () ->
          Some
            (Board.count_posts_in_window store
               ~since:(now -. Masc_time_constants.day)
               ~until:(now +. 300.0))
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Sys_error _ | Unix.Unix_error _ | Failure _ | Invalid_argument _ -> None

let paths_of_diagnostics (d : Server_base_path_diagnostics.t) : shell_paths =
  { sp_process_cwd = d.process_cwd
  ; sp_effective_base_path = d.effective_base_path
  ; sp_effective_masc_root = d.effective_masc_root
  ; sp_current_task_path = d.current_task_path
  ; sp_current_task_shape = d.current_task_shape
  ; sp_current_task_error = d.current_task_error
  ; sp_input_base_path = d.input_base_path
  ; sp_env_masc_base_path = d.env_masc_base_path
  ; sp_resolution_source = d.resolution_source
  ; sp_effective_has_masc_dir = d.effective_has_masc_dir
  ; sp_roots_diverge = d.roots_diverge
  ; sp_strict_mode_requested = d.strict_mode_requested
  ; sp_startup_rejected = d.startup_rejected
  ; sp_startup_abort_eligible = d.startup_abort_eligible
  ; sp_warning = d.warning
  }

let config_path_item_of_resolver (item : Config_dir_resolver.path_item) :
    config_path_item =
  { cpi_path = item.path
  ; cpi_exists = item.exists
  ; cpi_source = config_source_of_resolver item.source
  }

let config_resolution_of_resolver (r : Config_dir_resolver.resolution) :
    config_resolution =
  { cr_status = config_status_of_resolver r.status
  ; cr_warnings = r.warnings
  ; cr_config_root = config_path_item_of_resolver r.config_root
  ; cr_prompts = config_path_item_of_resolver r.prompts
  ; cr_keepers = config_path_item_of_resolver r.keepers
  }

let read_live_fallback ~light (config : Workspace.config) : snapshot =
  let now = Unix.gettimeofday () in
  let workspace_state = Workspace.read_state config in
  let tempo = Tempo.get_tempo () in
  let build = Build_identity.current () in
  let masc_root = Workspace.masc_dir config in
  let path_diag =
    Server_base_path_diagnostics.detect
      ?input_base_path:(Server_startup_state.input_base_path ())
      ?env_masc_base_path:((Host_config.from_env ()).base_path_raw)
      ~effective_base_path:config.base_path
      ~effective_masc_root:masc_root
      ()
  in
  let general_agents =
    if light then general_agent_count_light config
    else general_agent_count_full config
  in
  let tasks, rejections =
    Workspace.get_tasks_with_unanswered_rejections_safe config
  in
  let ( done_24h
      , done_total
      , in_progress
      , claimed
      , awaiting_verification
      , todo
      , cancelled )
    =
    tasks_24h_rollup ~now tasks
  in
  let persisted_keepers =
    match Keeper_meta_store.keeper_names_result config with
    | Ok names -> Some (List.length names)
    | Error _ -> None
  in
  let profile_snapshot =
    Keeper_types_profile.read_keeper_profile_snapshot
      ~base_path:config.base_path
  in
  let configured_names =
    Keeper_types_profile.snapshot_configured_keeper_names profile_snapshot
  in
  let configured_keepers = List.length configured_names in
  let active_keepers =
    Keeper_registry.count_running ~base_path:config.base_path ()
  in
  let groups =
    Keeper_types_profile.snapshot_keeper_groups profile_snapshot
      configured_names
    |> List.map (fun (g : Keeper_types_profile.keeper_group) ->
         { sg_group = g.group_name
         ; sg_keeper_count = List.length g.keepers
         ; sg_keepers = g.keepers
         })
  in
  let turns_24h =
    fleet_turns_24h_from_pulse ~now ~base_path:config.base_path configured_names
  in
  let verifications_passed_24h, verifications_rejected_24h =
    verifications_24h_of_events ~config ~now ~light
  in
  let board_posts_24h = board_posts_24h_in_process ~config ~now ~light in
  let config_resolution =
    if light then None
    else
      Some
        (config_resolution_of_resolver
           (Config_dir_resolver.resolve_for_base_path
              ~base_path:config.base_path))
  in
  let disk_observation =
    Keeper_disk_pressure.snapshot_json ~now ~masc_root ()
    |> decode_disk_observation
  in
  { ds_generated_at = Masc_domain.now_iso ()
  ; ds_light = light
  ; ds_source = Source_live_fallback
  ; ds_status =
      { st_base_path = config.base_path
      ; st_workspace_root = config.base_path
      ; st_workspace_path = config.workspace_path
      ; st_workspace_differs =
          not (String.equal config.workspace_path config.base_path)
      ; st_project = workspace_state.project
      ; st_tempo_interval_s = Some tempo.current_interval_s
      ; st_version = Some build.release_version
      }
  ; ds_paths = paths_of_diagnostics path_diag
  ; ds_counts =
      { sc_agents = general_agents
      ; sc_tasks = List.length tasks
      ; sc_tasks_done_24h = done_24h
      ; sc_keepers = active_keepers
      ; sc_persisted_keepers = persisted_keepers
      ; sc_configured_keepers = configured_keepers
      ; sc_total_runtimes = general_agents + active_keepers
      }
  ; ds_scorecard_24h =
      Some
        { sr_tasks_done_24h = done_24h
        ; sr_tasks_done_total = done_total
        ; sr_tasks_in_progress = in_progress
        ; sr_tasks_claimed = claimed
        ; sr_tasks_awaiting_verification = awaiting_verification
        ; sr_tasks_todo = todo
        ; sr_tasks_cancelled = cancelled
        ; sr_unanswered_rejections = List.length rejections
        ; sr_oldest_unanswered_rejection_at =
            oldest_unanswered_rejection_at rejections
        ; sr_turns_24h = turns_24h
        ; sr_verifications_passed_24h = verifications_passed_24h
        ; sr_verifications_rejected_24h = verifications_rejected_24h
        ; sr_board_posts_24h = board_posts_24h
        ; sr_cost_24h_usd = None
        ; sr_goals_completed_24h = None
        }
  ; ds_groups = groups
  ; ds_capabilities = []
  ; ds_config_resolution = config_resolution
  ; ds_disk_observation = disk_observation
  }

let read ~light config =
  match read_published_snapshot ~light config with
  | Some snapshot -> snapshot
  | None ->
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        read_live_fallback ~light config)

(* ------------------------------------------------------------------------- *)
(* GraphQL schema builders (polymorphic in 'ctx)                             *)
(* ------------------------------------------------------------------------- *)

let shell_source_typ () =
  Schema.enum "DashboardShellSource"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (shell_source_name v) ~value:v)
         all_of_shell_source)

let shell_status_typ () =
  Schema.obj "DashboardShellStatus"
    ~fields:
      [ Schema.field "basePath"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_status) -> s.st_base_path)
      ; Schema.field "workspaceRoot"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_status) -> s.st_workspace_root)
      ; Schema.field "workspacePath"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_status) -> s.st_workspace_path)
      ; Schema.field "workspaceDiffers"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_status) -> s.st_workspace_differs)
      ; Schema.field "project"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_status) -> s.st_project)
      ; Schema.field "tempoIntervalS"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_status) -> s.st_tempo_interval_s)
      ; Schema.field "version"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_status) -> s.st_version)
      ]

let shell_paths_typ () =
  Schema.obj "DashboardShellPaths"
    ~fields:
      [ Schema.field "processCwd"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_process_cwd)
      ; Schema.field "effectiveBasePath"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_effective_base_path)
      ; Schema.field "effectiveMascRoot"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_effective_masc_root)
      ; Schema.field "currentTaskPath"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_current_task_path)
      ; Schema.field "currentTaskShape"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_current_task_shape)
      ; Schema.field "currentTaskError"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_current_task_error)
      ; Schema.field "inputBasePath"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_input_base_path)
      ; Schema.field "envMascBasePath"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_env_masc_base_path)
      ; Schema.field "resolutionSource"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_resolution_source)
      ; Schema.field "effectiveHasMascDir"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_effective_has_masc_dir)
      ; Schema.field "rootsDiverge"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_roots_diverge)
      ; Schema.field "strictModeRequested"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_strict_mode_requested)
      ; Schema.field "startupRejected"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_startup_rejected)
      ; Schema.field "startupAbortEligible"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_startup_abort_eligible)
      ; Schema.field "warning"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (p : shell_paths) -> p.sp_warning)
      ]

let shell_counts_typ () =
  Schema.obj "DashboardShellCounts"
    ~fields:
      [ Schema.field "agents"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : shell_counts) -> c.sc_agents)
      ; Schema.field "tasks"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : shell_counts) -> c.sc_tasks)
      ; Schema.field "tasksDone24h"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : shell_counts) -> c.sc_tasks_done_24h)
      ; Schema.field "keepers"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : shell_counts) -> c.sc_keepers)
      ; Schema.field "persistedKeepers"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (c : shell_counts) -> c.sc_persisted_keepers)
      ; Schema.field "configuredKeepers"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : shell_counts) -> c.sc_configured_keepers)
      ; Schema.field "totalRuntimes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : shell_counts) -> c.sc_total_runtimes)
      ]

let shell_scorecard_typ () =
  Schema.obj "DashboardShellScorecard"
    ~fields:
      [ Schema.field "tasksDone24h"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) -> s.sr_tasks_done_24h)
      ; Schema.field "tasksDoneTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) -> s.sr_tasks_done_total)
      ; Schema.field "tasksInProgress"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) -> s.sr_tasks_in_progress)
      ; Schema.field "tasksClaimed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) -> s.sr_tasks_claimed)
      ; Schema.field "tasksAwaitingVerification"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) ->
            s.sr_tasks_awaiting_verification)
      ; Schema.field "tasksTodo"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) -> s.sr_tasks_todo)
      ; Schema.field "tasksCancelled"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) -> s.sr_tasks_cancelled)
      ; Schema.field "unansweredRejections"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) -> s.sr_unanswered_rejections)
      ; Schema.field "oldestUnansweredRejectionAt"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) ->
            s.sr_oldest_unanswered_rejection_at)
      ; Schema.field "turns24h"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) -> s.sr_turns_24h)
      ; Schema.field "verificationsPassed24h"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) ->
            s.sr_verifications_passed_24h)
      ; Schema.field "verificationsRejected24h"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) ->
            s.sr_verifications_rejected_24h)
      ; Schema.field "boardPosts24h"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) -> s.sr_board_posts_24h)
      ; Schema.field "cost24hUsd"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) -> s.sr_cost_24h_usd)
      ; Schema.field "goalsCompleted24h"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (s : shell_scorecard) -> s.sr_goals_completed_24h)
      ]

let shell_group_typ () =
  Schema.obj "DashboardShellGroup"
    ~fields:
      [ Schema.field "group"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (g : shell_group) -> g.sg_group)
      ; Schema.field "keeperCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (g : shell_group) -> g.sg_keeper_count)
      ; Schema.field "keepers"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (g : shell_group) -> g.sg_keepers)
      ]

let config_resolution_typ () =
  let config_source_enum =
    Schema.enum "DashboardShellConfigSource"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (config_source_name v) ~value:v)
           all_of_config_source)
  in
  let config_status_enum =
    Schema.enum "DashboardShellConfigStatus"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (config_status_name v) ~value:v)
           all_of_config_status)
  in
  let path_item_typ =
    Schema.obj "DashboardShellConfigPathItem"
      ~fields:
        [ Schema.field "path"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (item : config_path_item) -> item.cpi_path)
        ; Schema.field "exists"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (item : config_path_item) -> item.cpi_exists)
        ; Schema.field "source"
            ~typ:(Schema.non_null config_source_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (item : config_path_item) -> item.cpi_source)
        ]
  in
  Schema.obj "DashboardShellConfigResolution"
    ~fields:
      [ Schema.field "status"
          ~typ:(Schema.non_null config_status_enum)
          ~args:Arg.[]
          ~resolve:(fun _ (r : config_resolution) -> r.cr_status)
      ; Schema.field "warnings"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : config_resolution) -> r.cr_warnings)
      ; Schema.field "configRoot"
          ~typ:(Schema.non_null path_item_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : config_resolution) -> r.cr_config_root)
      ; Schema.field "prompts"
          ~typ:(Schema.non_null path_item_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : config_resolution) -> r.cr_prompts)
      ; Schema.field "keepers"
          ~typ:(Schema.non_null path_item_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : config_resolution) -> r.cr_keepers)
      ]

let disk_observation_typ () =
  let disk_status_enum =
    Schema.enum "DashboardShellDiskStatus"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (disk_status_name v) ~value:v)
           all_of_disk_status)
  in
  let disk_health_enum =
    Schema.enum "DashboardShellDiskHealthStatus"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (disk_health_status_name v) ~value:v)
           all_of_disk_health_status)
  in
  let disk_reason_enum =
    Schema.enum "DashboardShellDiskStatusReason"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (disk_status_reason_name v) ~value:v)
           all_of_disk_status_reason)
  in
  (* Byte counts exceed GraphQL's 32-bit Int, so they travel as decimal
     strings like SharedStorageVolume.{totalBytes,availableBytes} and
     RuntimeStoreComplete.bytes. *)
  let measured_typ =
    Schema.obj "DashboardShellDiskFilesystemMeasured"
      ~fields:
        [ Schema.field "path"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : disk_filesystem_measured) -> m.dfm_path)
        ; Schema.field "filesystem"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : disk_filesystem_measured) -> m.dfm_filesystem)
        ; Schema.field "mountedOn"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : disk_filesystem_measured) -> m.dfm_mounted_on)
        ; Schema.field "totalBytes"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : disk_filesystem_measured) -> m.dfm_total_bytes)
        ; Schema.field "usedBytes"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : disk_filesystem_measured) -> m.dfm_used_bytes)
        ; Schema.field "availableBytes"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : disk_filesystem_measured) ->
              m.dfm_available_bytes)
        ; Schema.field "capacityPercent"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (m : disk_filesystem_measured) ->
              m.dfm_capacity_percent)
        ; Schema.field "availablePercent"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (m : disk_filesystem_measured) ->
              m.dfm_available_percent)
        ]
  in
  let probe_error_typ =
    Schema.obj "DashboardShellDiskFilesystemProbeError"
      ~fields:
        [ Schema.field "error"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (err : string) -> err)
        ]
  in
  let filesystem_union :
      (_, [ `DashboardShellDiskFilesystem ]) Schema.abstract_typ =
    Schema.union "DashboardShellDiskFilesystem"
  in
  let fs_as_measured = Schema.add_type filesystem_union measured_typ in
  let fs_as_probe_error = Schema.add_type filesystem_union probe_error_typ in
  Schema.obj "DashboardShellDiskObservation"
    ~fields:
      [ Schema.field "mascRoot"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (d : disk_observation) -> d.do_masc_root)
      ; Schema.field "snapshotTtlSec"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (d : disk_observation) -> d.do_snapshot_ttl_sec)
      ; Schema.field "status"
          ~typ:(Schema.non_null disk_status_enum)
          ~args:Arg.[]
          ~resolve:(fun _ (d : disk_observation) -> d.do_status)
      ; Schema.field "healthStatus"
          ~typ:(Schema.non_null disk_health_enum)
          ~args:Arg.[]
          ~resolve:(fun _ (d : disk_observation) -> d.do_health_status)
      ; Schema.field "statusReasons"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null disk_reason_enum)))
          ~args:Arg.[]
          ~resolve:(fun _ (d : disk_observation) -> d.do_status_reasons)
      ; Schema.field "operatorActionRequired"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (d : disk_observation) -> d.do_operator_action_required)
      ; Schema.field "exhaustionTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (d : disk_observation) -> d.do_exhaustion_total)
      ; Schema.field "lastExhaustionTs"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (d : disk_observation) -> d.do_last_exhaustion_ts)
      ; Schema.field "filesystem"
          ~typ:(Schema.non_null filesystem_union)
          ~args:Arg.[]
          ~resolve:(fun _ (d : disk_observation) ->
            match d.do_filesystem with
            | Df_measured m -> fs_as_measured m
            | Df_probe_error err -> fs_as_probe_error err)
      ]

let make_field ~authorize =
  let shell_typ =
    Schema.obj "DashboardShell"
      ~fields:
        [ Schema.field "generatedAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ds_generated_at)
        ; Schema.field "light"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ds_light)
        ; Schema.field "source"
            ~typ:(Schema.non_null (shell_source_typ ()))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ds_source)
        ; Schema.field "status"
            ~typ:(Schema.non_null (shell_status_typ ()))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ds_status)
        ; Schema.field "paths"
            ~typ:(Schema.non_null (shell_paths_typ ()))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ds_paths)
        ; Schema.field "counts"
            ~typ:(Schema.non_null (shell_counts_typ ()))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ds_counts)
        ; Schema.field "scorecard24h"
            ~typ:(shell_scorecard_typ ())
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ds_scorecard_24h)
        ; Schema.field "groups"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null (shell_group_typ ()))))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ds_groups)
        ; Schema.field "capabilities"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ds_capabilities)
        ; Schema.field "configResolution"
            ~typ:(config_resolution_typ ())
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ds_config_resolution)
        ; Schema.field "diskObservation"
            ~typ:(disk_observation_typ ())
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ds_disk_observation)
        ]
  in
  Schema.io_field "dashboardShell"
    ~typ:(Schema.non_null shell_typ)
    ~args:Arg.[ Arg.arg "light" ~typ:Arg.bool ]
    ~resolve:(fun info () light_opt ->
      match authorize info.Schema.ctx with
      | Error msg -> Error msg
      | Ok config ->
          let light = Option.value ~default:false light_opt in
          Ok (read ~light config))

module For_testing = struct
  let reset_decode_cache () =
    Atomic.set snapshot_decode_cache empty_decoded_cache;
    Atomic.set snapshot_decode_hits_counter 0;
    Atomic.set snapshot_decode_misses_counter 0

  let snapshot_decode_hits () = Atomic.get snapshot_decode_hits_counter
  let snapshot_decode_misses () = Atomic.get snapshot_decode_misses_counter
end
