let schema_version = 3
let stream_path = "/api/v1/stream/fleet"

type fleet =
  { status : Keeper_fleet_grade.t
  ; operator_action_required : bool
  ; bootable_count : int
  ; running_count : int
  ; executable_count : int
  ; failing_count : int
  ; recovering_count : int
  ; paused_count : int
  }

type degraded_reason =
  | Scan_timed_out
  | Scan_failed

type degradation =
  { since : float
  ; reason : degraded_reason
  }

type event =
  | Snapshot of
      { measured_at : float
      ; fleet : fleet
      }
  | Unavailable_snapshot of degradation
  | Changed of
      { measured_at : float
      ; fleet : fleet
      }
  | Degraded of degradation

type told =
  | Nothing
  | Unavailable
  | Reading of
      { fleet : fleet
      ; degraded : bool
      }

let nothing_told = Nothing
let equal_fleet (left : fleet) (right : fleet) = left = right

let tell told ~at outcome =
  let reading fleet = Reading { fleet; degraded = false } in
  match told, outcome with
  | Nothing, Ok fleet -> Some (reading fleet, Snapshot { measured_at = at; fleet })
  | Reading { fleet = last; degraded = false }, Ok fleet when equal_fleet last fleet -> None
  | (Unavailable | Reading _), Ok fleet ->
    Some (reading fleet, Changed { measured_at = at; fleet })
  | Nothing, Error reason ->
    Some (Unavailable, Unavailable_snapshot { since = at; reason })
  | Reading { fleet; degraded = false }, Error reason ->
    Some (Reading { fleet; degraded = true }, Degraded { since = at; reason })
  | (Unavailable | Reading { degraded = true; _ }), Error (Scan_timed_out | Scan_failed) ->
    None
;;

let fleet_to_json fleet : Yojson.Safe.t =
  `Assoc
    [ "status", `String (Keeper_fleet_grade.wire_name fleet.status)
    ; "operator_action_required", `Bool fleet.operator_action_required
    ; "bootable_count", `Int fleet.bootable_count
    ; "running_count", `Int fleet.running_count
    ; "executable_count", `Int fleet.executable_count
    ; "failing_count", `Int fleet.failing_count
    ; "recovering_count", `Int fleet.recovering_count
    ; "paused_count", `Int fleet.paused_count
    ]
;;

let degraded_reason_to_word = function
  | Scan_timed_out -> "scan_timed_out"
  | Scan_failed -> "scan_failed"
;;

let encode ~revision event : Yojson.Safe.t =
  let first = [ "schema", `Int schema_version ] in
  let reading measured_at fleet =
    [ "measured_at", `Float measured_at; "fleet", fleet_to_json fleet ]
  in
  let outage { since; reason } =
    [ "since", `Float since; "reason", `String (degraded_reason_to_word reason) ]
  in
  let name, fields =
    match event with
    | Snapshot { measured_at; fleet } -> "snapshot", first @ reading measured_at fleet
    | Unavailable_snapshot degradation ->
      "unavailable_snapshot", first @ outage degradation
    | Changed { measured_at; fleet } -> "changed", reading measured_at fleet
    | Degraded degradation -> "degraded", outage degradation
  in
  `Assoc (("event", `String name) :: ("revision", `Int revision) :: fields)
;;
