module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Disk = Keeper_disk_pressure

type health = Disk.health_status =
  | Healthy
  | Low_space
  | Critical_space
  | Exhausted_enospc
  | Probe_unavailable
[@@deriving enumerate]

type reason = Disk.status_reason =
  | Low_disk_space
  | Critical_disk_space
  | Disk_probe_unavailable
  | Storage_space_exhausted_enospc
[@@deriving enumerate]

let health_name = function
  | Healthy -> "HEALTHY"
  | Low_space -> "LOW_SPACE"
  | Critical_space -> "CRITICAL_SPACE"
  | Exhausted_enospc -> "EXHAUSTED_ENOSPC"
  | Probe_unavailable -> "PROBE_UNAVAILABLE"

(* [status] is the same judgement in the words the health rollup uses. *)
let status_name = function
  | Healthy -> "OK"
  | Low_space -> "WARNING"
  | Critical_space -> "CRITICAL"
  | Exhausted_enospc -> "ERROR"
  | Probe_unavailable -> "UNAVAILABLE"

let reason_name = function
  | Low_disk_space -> "LOW_DISK_SPACE"
  | Critical_disk_space -> "CRITICAL_DISK_SPACE"
  | Disk_probe_unavailable -> "DISK_PROBE_UNAVAILABLE"
  | Storage_space_exhausted_enospc -> "STORAGE_SPACE_EXHAUSTED_ENOSPC"

let enum name value_name values =
  Schema.enum name
    ~values:(List.map (fun value -> Schema.enum_value (value_name value) ~value) values)

(* Byte counts exceed GraphQL's 32-bit Int, so they travel as decimal strings
   like SharedStorageVolume.{totalBytes,availableBytes} and
   RuntimeStoreComplete.bytes. *)
let measured_typ () =
  let field name typ read =
    Schema.field name ~typ:(Schema.non_null typ) ~args:Arg.[]
      ~resolve:(fun _ (disk : Disk.disk_snapshot) -> read disk)
  in
  let bytes name read = field name Schema.string (fun disk -> string_of_int (read disk)) in
  Schema.obj "DashboardShellDiskFilesystemMeasured"
    ~fields:
      [ field "path" Schema.string (fun disk -> disk.path)
      ; field "filesystem" Schema.string (fun disk -> disk.filesystem)
      ; field "mountedOn" Schema.string (fun disk -> disk.mounted_on)
      ; bytes "totalBytes" (fun disk -> disk.total_bytes)
      ; bytes "usedBytes" (fun disk -> disk.used_bytes)
      ; bytes "availableBytes" (fun disk -> disk.available_bytes)
      ; field "capacityPercent" Schema.float (fun disk -> disk.capacity_percent)
      ; field "availablePercent" Schema.float (fun disk -> disk.available_percent)
      ]

let probe_error_typ () =
  Schema.obj "DashboardShellDiskFilesystemProbeError"
    ~fields:
      [ Schema.field "error" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
          ~resolve:(fun _ (detail : string) -> detail)
      ]

let observation_typ () =
  let filesystem : (_, [ `DashboardShellDiskFilesystem ]) Schema.abstract_typ =
    Schema.union "DashboardShellDiskFilesystem"
  in
  let measured = Schema.add_type filesystem (measured_typ ()) in
  let probe_error = Schema.add_type filesystem (probe_error_typ ()) in
  let field name typ read =
    Schema.field name ~typ ~args:Arg.[]
      ~resolve:(fun _ (observation : Disk.observation) -> read observation)
  in
  let required name typ read = field name (Schema.non_null typ) read in
  Schema.obj "DashboardShellDiskObservation"
    ~fields:
      [ required "mascRoot" Schema.string (fun disk -> disk.masc_root)
      ; required "snapshotTtlSec" Schema.float (fun _ -> Disk.snapshot_ttl_sec)
      ; required "status"
          (enum "DashboardShellDiskStatus" status_name all_of_health)
          (fun disk -> disk.health)
      ; required "healthStatus"
          (enum "DashboardShellDiskHealthStatus" health_name all_of_health)
          (fun disk -> disk.health)
      ; required "statusReasons"
          (Schema.list
             (Schema.non_null
                (enum "DashboardShellDiskStatusReason" reason_name all_of_reason)))
          (fun disk -> disk.status_reasons)
      ; required "operatorActionRequired" Schema.bool (fun disk ->
          Disk.operator_action_required_of_health disk.health)
      ; required "exhaustionTotal" Schema.int (fun disk -> disk.enospc_total)
      ; field "lastExhaustionTs" Schema.float (fun disk -> disk.last_enospc_ts)
      ; required "filesystem" filesystem (fun disk ->
          match disk.filesystem with
          | Disk.Snapshot snapshot -> measured snapshot
          | Disk.Probe_error detail -> probe_error detail)
      ]

let make_field ~authorize =
  Schema.io_field "hostDisk" ~typ:(observation_typ ()) ~args:Arg.[]
    ~resolve:(fun info () ->
      authorize info.Schema.ctx
      |> Result.map (fun config ->
           Some (Disk.measure ~masc_root:(Workspace.masc_dir config) ())))
