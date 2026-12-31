module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Status = Keeper_cleanup_status
module Step = Keeper_cleanup_step

type outcome =
  | Reclaimed
  | Deferred
  | Not_running
  | Failed
[@@deriving enumerate]

let outcome_name = function
  | Reclaimed -> "RECLAIMED"
  | Deferred -> "DEFERRED"
  | Not_running -> "NOT_RUNNING"
  | Failed -> "FAILED"
;;

let step_name = function
  | Step.Guest_builds -> "GUEST_BUILDS"
  | Step.Remote_workspace -> "REMOTE_WORKSPACE"
;;

(* A step's result with the counts it reports. A count the step does not take
   is [None], and so is every count of a payload that did not run. *)
type result_fields =
  { outcome : outcome
  ; reason : string option
  ; removed : int option
  ; not_removed : int option
  ; kept : int option
  ; freed_kib : int option
  ; available_kib : int option
  }

let without_counts outcome reason =
  { outcome
  ; reason
  ; removed = None
  ; not_removed = None
  ; kept = None
  ; freed_kib = None
  ; available_kib = None
  }
;;

let result_fields (attempt : Status.attempt) =
  let fields counts : _ Status.outcome -> result_fields = function
    | Reclaimed report -> counts (without_counts Reclaimed None) report
    | Deferred reason -> without_counts Deferred (Some reason)
    | Not_running -> without_counts Not_running None
    | Failed reason -> without_counts Failed (Some reason)
  in
  match attempt with
  | Guest_builds outcome ->
    fields
      (fun fields { Status.cleaned; failed } ->
         { fields with removed = Some cleaned; not_removed = Some failed })
      outcome
  | Remote_workspace outcome ->
    fields
      (fun fields { Status.removed; skipped; failed; freed_kib; available_kib } ->
         { fields with
           removed = Some removed
         ; not_removed = Some failed
         ; kept = Some skipped
         ; freed_kib = Some freed_kib
         ; available_kib = Some available_kib
         })
      outcome
;;

let needs_look (row : Status.row) = Status.needs_look row.attempt

let rows_to_show (status : Status.t) =
  List.sort
    (fun (left : Status.row) (right : Status.row) ->
       match Bool.compare (needs_look right) (needs_look left) with
       | 0 ->
         (match String.compare left.keeper right.keeper with
          | 0 ->
            String.compare
              (step_name (Status.step left.attempt))
              (step_name (Status.step right.attempt))
          | order -> order)
       | order -> order)
    status.rows
;;

let enum name value_name values =
  Schema.enum name
    ~values:(List.map (fun value -> Schema.enum_value (value_name value) ~value) values)
;;

let field name typ read =
  Schema.field name ~typ ~args:Arg.[] ~resolve:(fun _ value -> read value)
;;

let required name typ read = field name (Schema.non_null typ) read
let list_of typ = Schema.list (Schema.non_null typ)

(* Byte counts exceed GraphQL's 32-bit Int, so they travel as decimal strings. *)
let bytes_of_kib = Option.map (fun kib -> string_of_int (kib * 1024))

let result_typ ~step_enum =
  let count name read = field name Schema.int (fun row -> read (result_fields row.Status.attempt)) in
  let bytes name read =
    field name Schema.string (fun row -> bytes_of_kib (read (result_fields row.Status.attempt)))
  in
  Schema.obj "KeeperCleanupResult"
    ~fields:
      [ required "keeper" Schema.string (fun (row : Status.row) -> row.keeper)
      ; required "step" step_enum (fun (row : Status.row) -> Status.step row.attempt)
      ; required "outcome"
          (enum "KeeperCleanupOutcome" outcome_name all_of_outcome)
          (fun (row : Status.row) -> (result_fields row.attempt).outcome)
      ; field "reason" Schema.string (fun (row : Status.row) -> (result_fields row.attempt).reason)
      ; required "needsLook" Schema.bool needs_look
      ; count "removed" (fun result -> result.removed)
      ; count "notRemoved" (fun result -> result.not_removed)
      ; count "kept" (fun result -> result.kept)
      ; bytes "freedBytes" (fun result -> result.freed_kib)
      ; bytes "availableBytes" (fun result -> result.available_kib)
      ; required "finishedAt" Schema.float (fun (row : Status.row) -> row.finished_at)
      ; field "reclaimedAt" Schema.float (fun (row : Status.row) -> row.reclaimed_at)
      ]
;;

let step_pass_typ ~step_enum =
  Schema.obj "KeeperCleanupStepPass"
    ~fields:
      [ required "step" step_enum (fun (pass : Status.step_pass) -> pass.step)
      ; required "enabled" Schema.bool (fun (pass : Status.step_pass) -> pass.enabled)
      ; required "selected" Schema.int (fun (pass : Status.step_pass) -> pass.selected)
      ]
;;

let unreadable_typ () =
  Schema.obj "KeeperCleanupUnreadable"
    ~fields:
      [ required "keeper" Schema.string (fun (unreadable : Status.unreadable) -> unreadable.keeper)
      ; required "reason" Schema.string (fun (unreadable : Status.unreadable) -> unreadable.reason)
      ]
;;

let pass_typ ~step_enum =
  Schema.obj "KeeperCleanupPass"
    ~fields:
      [ required "startedAt" Schema.float (fun (pass : Status.pass) -> pass.started_at)
      ; required "owners" Schema.int (fun (pass : Status.pass) -> pass.owners)
      ; required "scheduled" Schema.int (fun (pass : Status.pass) -> pass.scheduled)
      ; required "notTheOperators" Schema.int (fun (pass : Status.pass) -> pass.not_the_operators)
      ; required "noStep" Schema.int (fun (pass : Status.pass) -> pass.no_step)
      ; required "switchedOff" Schema.int (fun (pass : Status.pass) -> pass.switched_off)
      ; required "withoutMeta" Schema.int (fun (pass : Status.pass) -> pass.without_meta)
      ; required "stillRunning" (list_of Schema.string)
          (fun (pass : Status.pass) -> pass.still_running)
      ; required "unreadable" (list_of (unreadable_typ ()))
          (fun (pass : Status.pass) -> pass.unreadable)
      ; required "steps" (list_of (step_pass_typ ~step_enum))
          (fun (pass : Status.pass) -> pass.steps)
      ]
;;

let make_field ~authorize =
  let step_enum = enum "KeeperCleanupStep" step_name Step.all in
  let cleanup =
    Schema.obj "KeeperCleanup"
      ~fields:
        [ field "pass" (pass_typ ~step_enum) (fun (status : Status.t) -> status.pass)
        ; required "results" (list_of (result_typ ~step_enum)) rows_to_show
        ]
  in
  Schema.io_field "keeperCleanup" ~typ:(Schema.non_null cleanup) ~args:Arg.[]
    ~resolve:(fun info () ->
      authorize info.Schema.ctx |> Result.map Status.Published.current)
;;
