module Schema = Graphql.Schema
module Arg = Schema.Arg

type wake =
  { schedule_id : string
  ; keeper_name : string option
  ; requested_at : float
  ; due_at : float
  ; status : Schedule_domain.schedule_status
  }

type wakes =
  { newest : wake list
  ; total : int
  }

type outcome =
  | Wakes of wakes
  | Ledger_unreadable of string

let newest_first (a : wake) (b : wake) =
  match Float.compare b.requested_at a.requested_at with
  | 0 -> String.compare a.schedule_id b.schedule_id
  | order -> order

let cable_requester_ids (request : Schedule_domain.schedule_request) =
  let id (cable : Patchbay_engine.cable_ref) =
    Patchbay_runtime.wake_requester_id ~patch_id:cable.ref_patch_id ~cable_id:cable.ref_cable_id
  in
  match request.source, request.requested_by.kind with
  | Schedule_domain.System_request, System ->
      (match Schedule_payload_projection.patchbay_wake_receipt request with
       | Ok None -> [request.requested_by.id]
       | Ok (Some receipt) when String.equal request.requested_by.id (id receipt.primary) ->
           List.map id (receipt.primary :: receipt.also_via)
       | Ok (Some _) | Error _ -> [])
  | (Operator_request | Automated_request), _
  | System_request, (Human_operator | Automated_actor) -> []

let wakes_of_state (state : Schedule_store.state) ~patch_id ~cable_id ~limit =
  let requester = Patchbay_runtime.wake_requester_id ~patch_id ~cable_id in
  let mine =
    List.filter_map
      (fun (request : Schedule_domain.schedule_request) ->
        if List.mem requester (cable_requester_ids request) then
          Some
            { schedule_id = request.schedule_id
            ; keeper_name = Schedule_payload_projection.wake_keeper_name request
            ; requested_at = request.requested_at
            ; due_at = request.due_at
            ; status = request.status
            }
        else None)
      state.schedules
  in
  { newest = List.filteri (fun i _ -> i < limit) (List.sort newest_first mine)
  ; total = List.length mine
  }

let read config ~patch_id ~cable_id ~limit =
  match Schedule_store.read_state_result config with
  | Error err -> Ledger_unreadable (Schedule_store.read_error_to_string err)
  | Ok state -> Wakes (wakes_of_state state ~patch_id ~cable_id ~limit)

let status_name : Schedule_domain.schedule_status -> string = function
  | Schedule_domain.Scheduled -> "SCHEDULED"
  | Schedule_domain.Due -> "DUE"
  | Schedule_domain.Running -> "RUNNING"
  | Schedule_domain.Succeeded -> "SUCCEEDED"
  | Schedule_domain.Failed -> "FAILED"
  | Schedule_domain.Cancelled -> "CANCELLED"
  | Schedule_domain.Expired -> "EXPIRED"

let make_field ~read =
  let status_typ =
    Schema.enum "PatchbayCableWakeStatus"
      ~values:
        (List.map
           (fun status -> Schema.enum_value (status_name status) ~value:status)
           Schedule_domain.all_schedule_statuses)
  in
  let wake_typ =
    Schema.obj "PatchbayCableWake"
      ~fields:
        [ Schema.field "scheduleId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake) -> w.schedule_id)
        ; Schema.field "keeperName" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake) -> w.keeper_name)
        ; Schema.field "requestedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake) -> w.requested_at)
        ; Schema.field "dueAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake) -> w.due_at)
        ; Schema.field "status"
            ~typ:(Schema.non_null status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wake) -> w.status)
        ]
  in
  let wakes_typ =
    Schema.obj "PatchbayCableWakes"
      ~fields:
        [ Schema.field "newest"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null wake_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (w : wakes) -> w.newest)
        ; Schema.field "total"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (w : wakes) -> w.total)
        ]
  in
  let unreadable_typ =
    Schema.obj "PatchbayCableWakesUnreadable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let result_typ : (_, [ `PatchbayCableWakesResult ]) Schema.abstract_typ =
    Schema.union "PatchbayCableWakesResult"
  in
  let as_wakes = Schema.add_type result_typ wakes_typ in
  let as_unreadable = Schema.add_type result_typ unreadable_typ in
  Schema.io_field "patchbayCableWakes"
    ~doc:
      "The Keeper wakes one cable asked the schedule ledger for, newest first. \
       Nothing is stored."
    ~typ:(Schema.non_null result_typ)
    ~args:
      Arg.
        [ arg "patchId" ~typ:(non_null string)
        ; arg "cableId" ~typ:(non_null string)
        ; arg "limit" ~typ:(non_null int)
        ]
    ~resolve:(fun info () patch_id cable_id limit ->
      if limit < 1 then Error "limit must be at least 1"
      else
        Result.map
          (function
            | Wakes wakes -> as_wakes wakes
            | Ledger_unreadable detail -> as_unreadable detail)
          (read info.Schema.ctx ~patch_id ~cable_id ~limit))
