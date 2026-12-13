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

let requester_id (cable : Patchbay_engine.cable_ref) =
  Patchbay_runtime.wake_requester_id ~patch_id:cable.ref_patch_id ~cable_id:cable.ref_cable_id

type contribution =
  | System_wake of Patchbay_engine.wake_receipt Patchbay_wake_laws.History.evidence
  | Scheduled_occurrences of { ids : string list; latest : wake }

let system_contributors ~prior (request : Schedule_domain.schedule_request) =
  let module H = Patchbay_wake_laws.History in
  match request.source, request.requested_by.kind with
  | Schedule_domain.System_request, System ->
      let edited = Option.is_some request.edited_at || request.prior_instance_ids <> [] in
      (match Keeper_schedule_input.original_receipt request with
       | Error _ -> []
       | Ok receipt ->
           match H.original edited receipt with
           | Some H.Legacy -> [request.requested_by.id, System_wake H.Legacy]
           | Some (H.Issued receipt as origin) ->
               List.map (fun cable -> requester_id cable, System_wake origin)
                 (receipt.primary :: receipt.also_via)
           | None -> Lazy.force prior)
  | (Operator_request | Automated_request), _
  | System_request, (Human_operator | Automated_actor) -> []

let cable_requester_ids request = List.map fst (system_contributors ~prior:(lazy []) request)

module String_map = Map.Make (String)

(* A recurring schedule can take different cables on successive ticks. Its
   current due time may already have advanced beyond the queued occurrence. *)
let scheduled_contributors state (request : Schedule_domain.schedule_request) instances =
  let keeper = Schedule_payload_projection.wake_keeper_name request in
  let current_digest = Schedule_domain.payload_digest request.payload in
  let record by_cable (wake : Schedule_domain.wake_record) =
    let payload_digest = wake.payload_digest in
    match wake.detail with
    | Some detail when wake.status = Wake_succeeded && wake.settlement_kind = Some Accepted
                       && (not (String.equal wake.schedule_instance_id request.schedule_instance_id)
                           || String.equal payload_digest current_digest) ->
        (match Schedule_dispatch_receipt.dispatch_receipt_of_detail detail with
         | Ok (Keeper_wake_enqueued
                 { schedule_id; schedule_instance_id; keeper_name; post_id; stimulus_id
                 ; patchbay_route = Some route; _ })
           when String.equal schedule_id request.schedule_id
                && String.equal schedule_instance_id wake.schedule_instance_id
                && keeper = Some keeper_name && stimulus_id = Some post_id
                && String.equal post_id
                     (Schedule_occurrence_id.make ~schedule_instance_id ~schedule_id
                        ~due_at:wake.due_at ~payload_digest |> Schedule_occurrence_id.to_string) ->
             let row =
               { schedule_id; keeper_name = keeper; requested_at = wake.started_at;
                 due_at = route.wake_at; status = Schedule_domain.Succeeded } in
             List.fold_left (fun acc cable ->
               String_map.update (requester_id cable)
                 (function
                   | None -> Some ([post_id], row)
                   | Some (ids, latest) ->
                       let latest = if newest_first row latest < 0 then row else latest in
                       Some (post_id :: ids, latest))
                 acc) by_cable (route.primary_cable :: route.other_cables)
         | Ok (Keeper_wake_enqueued _ | Keeper_receipt_delivered _
              | Lane_act_handed_over _ | Patchbay_tick_emitted _) | Error _ -> by_cable)
    | Some _ | None -> by_cable
  in
  (* An edit preserves prior accepted occurrences. Keep their original
     evidence only while the same Keeper is still the authorized target. *)
  List.fold_left (fun map schedule_instance_id ->
      Schedule_store.wakes_for_schedule_instance state ~schedule_id:request.schedule_id
        ~schedule_instance_id
      |> List.fold_left record map) String_map.empty instances
  |> String_map.bindings
  |> List.map (fun (id, (ids, latest)) -> id, Scheduled_occurrences { ids; latest })

let contributors ~readable state (request : Schedule_domain.schedule_request) =
  match Schedule_payload_projection.route_of_payload (Schedule_domain.payload_to_yojson request.payload) with
  | Error _ -> []
  | Ok Patchbay_route ->
      if readable request then
        scheduled_contributors state request (request.schedule_instance_id :: request.prior_instance_ids)
      else []
  | Ok (Queue_route | Receipt_route _) ->
      match request.source, request.requested_by.kind, request.prior_instance_ids with
      | System_request, System, prior ->
          (* A definition edit keeps the system actor. Earlier accepted
             Patchbay occurrences still belong to the same Keeper. *)
          if readable request then
            system_contributors ~prior:(lazy (scheduled_contributors state request prior)) request
          else []
      | (Operator_request | Automated_request), _, (_ :: _ as prior) ->
          if readable request then scheduled_contributors state request prior else []
      | System_request, (Human_operator | Automated_actor), _
      | (Operator_request | Automated_request), _, [] -> []

let wakes_of_state ~readable (state : Schedule_store.state) ~patch_id ~cable_id ~limit =
  let requester = Patchbay_runtime.wake_requester_id ~patch_id ~cable_id in
  let mine =
    List.filter_map
      (fun (request : Schedule_domain.schedule_request) ->
        match List.assoc_opt requester (contributors ~readable state request) with
        | None -> None
        | Some (Scheduled_occurrences { latest; _ }) -> Some latest
        | Some (System_wake _) ->
          Some
            { schedule_id = request.schedule_id
            ; keeper_name = Schedule_payload_projection.wake_keeper_name request
            ; requested_at = request.requested_at
            ; due_at = request.due_at
            ; status = request.status
            })
      state.schedules
  in
  { newest = List.filteri (fun i _ -> i < limit) (List.sort newest_first mine)
  ; total = List.length mine
  }

let read ~readable config ~patch_id ~cable_id ~limit =
  match Schedule_store.read_state_result config with
  | Error err -> Ledger_unreadable (Schedule_store.read_error_to_string err)
  | Ok state -> Wakes (wakes_of_state ~readable state ~patch_id ~cable_id ~limit)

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
