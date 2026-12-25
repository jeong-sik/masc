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

let enum name value_name values =
  Schema.enum name
    ~values:(List.map (fun value -> Schema.enum_value (value_name value) ~value) values)

let measured_typ () =
  Schema.obj "DashboardShellDiskFilesystemMeasured"
    ~fields:
      [ Schema.field "capacityPercent" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
          ~resolve:(fun _ (disk : Disk.disk_snapshot) -> disk.capacity_percent)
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
  let required name typ read =
    Schema.field name ~typ:(Schema.non_null typ) ~args:Arg.[]
      ~resolve:(fun _ (observation : Disk.observation) -> read observation)
  in
  Schema.obj "DashboardShellDiskObservation"
    ~fields:
      [ required "status"
          (enum "DashboardShellDiskStatus" status_name all_of_health)
          (fun disk -> disk.health)
      ; required "healthStatus"
          (enum "DashboardShellDiskHealthStatus" health_name all_of_health)
          (fun disk -> disk.health)
      ; required "exhaustionTotal" Schema.int (fun disk -> disk.enospc_total)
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
