module Schema = Graphql.Schema
module Arg = Schema.Arg
module String_map = Map.Make (String)

type queued_wake =
  { patch_id : string
  ; cable_id : string
  ; schedule_id : string
  ; keeper_name : string
  ; queued_at : float
  }

type unread_queue =
  { unread_keeper : string
  ; detail : string
  }

type reading =
  { queued : queued_wake list
  ; unread_queues : unread_queue list
  }

type outcome =
  | Reading of reading
  | Ledger_unreadable of string

(* One schedule instance: the public schedule id and the instance that owns
   it. A pruned request and a later one may share the id, never the pair. *)
module Instance_map = Map.Make (struct
    type t = string * string

    let compare (a_id, a_instance) (b_id, b_instance) =
      match String.compare a_id b_id with
      | 0 -> String.compare a_instance b_instance
      | order -> order
  end)

let longest_waiting_first (a : queued_wake) (b : queued_wake) =
  match Float.compare a.queued_at b.queued_at with
  | 0 -> String.compare a.schedule_id b.schedule_id
  | order -> order

(* When each pending [Schedule_due] wake of a queue arrived, by its schedule
   instance. The queue holds at most one pending wake per schedule; if it ever
   held two of one instance, the earlier arrival is how long it has waited. *)
let arrivals_by_instance (queue : Keeper_event_queue.t) =
  List.fold_left
    (fun arrivals (stimulus : Keeper_event_queue.stimulus) ->
      match Keeper_event_queue.scheduled_wake stimulus with
      | None -> arrivals
      | Some (wake : Keeper_event_queue.scheduled_wake) ->
          Instance_map.update
            (wake.Keeper_event_queue.schedule_id, wake.Keeper_event_queue.schedule_instance_id)
            (function
              | None -> Some stimulus.Keeper_event_queue.arrived_at
              | Some earlier ->
                  Some (Float.min earlier stimulus.Keeper_event_queue.arrived_at))
            arrivals)
    Instance_map.empty
    (Keeper_event_queue.to_list queue)

(* A cancelled schedule's wake left in a queue is a withdrawn remainder, not
   work the Keeper is yet to read. The schedule list reads it the same way
   ([Queue_retained_terminal_wake]). Every other status leaves the queue to
   answer: a schedule not dispatched yet has no pending wake to find. *)
let may_be_waiting : Schedule_domain.schedule_status -> bool = function
  | Schedule_domain.Cancelled -> false
  | Schedule_domain.Scheduled
  | Schedule_domain.Due
  | Schedule_domain.Running
  | Schedule_domain.Succeeded
  | Schedule_domain.Failed
  | Schedule_domain.Expired -> true

(* The patchbay writes its wake schedules as [System]. A person's or an
   automated actor's schedule is never a cable's wake, whatever id it names. *)
let asked_by_patchbay : Schedule_domain.actor_kind -> bool = function
  | Schedule_domain.System -> true
  | Schedule_domain.Human_operator | Schedule_domain.Automated_actor -> false

let queued_of_state ~cables ~read_queue (state : Schedule_store.state) =
  let cable_by_requester =
    List.fold_left
      (fun by_requester (patch_id, cable_id) ->
        String_map.add
          (Patchbay_runtime.wake_requester_id ~patch_id ~cable_id)
          (patch_id, cable_id) by_requester)
      String_map.empty cables
  in
  let candidates =
    List.filter_map
      (fun (request : Schedule_domain.schedule_request) ->
        if
          asked_by_patchbay request.requested_by.kind
          && may_be_waiting request.status
        then
          match String_map.find_opt request.requested_by.id cable_by_requester with
          | None -> None
          | Some (patch_id, cable_id) ->
              Option.map
                (fun keeper_name -> (request, patch_id, cable_id, keeper_name))
                (Schedule_payload_projection.wake_keeper_name request)
        else None)
      state.schedules
  in
  let keepers =
    List.sort_uniq String.compare
      (List.map (fun (_, _, _, keeper_name) -> keeper_name) candidates)
  in
  let arrivals_by_keeper, unread_rev =
    List.fold_left
      (fun (arrivals, unread) keeper_name ->
        match read_queue keeper_name with
        | Ok queue ->
            (String_map.add keeper_name (arrivals_by_instance queue) arrivals, unread)
        | Error detail ->
            (arrivals, { unread_keeper = keeper_name; detail } :: unread))
      (String_map.empty, []) keepers
  in
  let queued =
    List.filter_map
      (fun ((request : Schedule_domain.schedule_request), patch_id, cable_id, keeper_name) ->
        match String_map.find_opt keeper_name arrivals_by_keeper with
        | None -> None
        | Some arrivals ->
            Option.map
              (fun queued_at ->
                { patch_id
                ; cable_id
                ; schedule_id = request.schedule_id
                ; keeper_name
                ; queued_at
                })
              (Instance_map.find_opt
                 (request.schedule_id, request.schedule_instance_id)
                 arrivals))
      candidates
  in
  { queued = List.sort longest_waiting_first queued
  ; unread_queues = List.rev unread_rev
  }

let config_root_of (config : Workspace_utils.config) =
  (Config_dir_resolver.resolve_for_base_path ~base_path:config.base_path)
    .config_root
    .path

let read (config : Workspace_utils.config) =
  match Schedule_store.read_state_result config with
  | Error err -> Ledger_unreadable (Schedule_store.read_error_to_string err)
  | Ok state ->
      let scan = Patchbay_toml.scan_dir ~config_root:(config_root_of config) in
      let cables =
        List.concat_map
          (fun (patch : Patchbay_toml.patch_doc) ->
            List.map
              (fun (cable : Patchbay_signal.cable) -> (patch.id, cable.id))
              patch.cables)
          scan.active_patches
      in
      Reading
        (queued_of_state ~cables
           ~read_queue:
             (Keeper_registry_event_queue.snapshot_result
                ~base_path:config.base_path)
           state)

let make_field ~read =
  let wake_typ =
    Schema.obj "PatchbayQueuedWake"
      ~fields:
        [ Schema.field "patchId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : queued_wake) -> w.patch_id)
        ; Schema.field "cableId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : queued_wake) -> w.cable_id)
        ; Schema.field "scheduleId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : queued_wake) -> w.schedule_id)
        ; Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : queued_wake) -> w.keeper_name)
        ; Schema.field "queuedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (w : queued_wake) -> w.queued_at)
        ]
  in
  let unread_queue_typ =
    Schema.obj "PatchbayUnreadKeeperQueue"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : unread_queue) -> u.unread_keeper)
        ; Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : unread_queue) -> u.detail)
        ]
  in
  let wakes_typ =
    Schema.obj "PatchbayQueuedWakes"
      ~fields:
        [ Schema.field "wakes"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null wake_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : reading) -> r.queued)
        ; Schema.field "unreadQueues"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null unread_queue_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : reading) -> r.unread_queues)
        ]
  in
  let unreadable_typ =
    Schema.obj "PatchbayQueuedWakesUnreadable"
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let result_typ : (_, [ `PatchbayQueuedWakesResult ]) Schema.abstract_typ =
    Schema.union "PatchbayQueuedWakesResult"
  in
  let as_wakes = Schema.add_type result_typ wakes_typ in
  let as_unreadable = Schema.add_type result_typ unreadable_typ in
  Schema.io_field "patchbayQueuedWakes"
    ~doc:
      "The wakes the saved patches' cables asked for that are still in the \
       queue of the Keeper they name. Nothing is stored."
    ~typ:(Schema.non_null result_typ)
    ~args:Arg.[]
    ~resolve:(fun info () ->
      Result.map
        (function
          | Reading reading -> as_wakes reading
          | Ledger_unreadable detail -> as_unreadable detail)
        (read info.Schema.ctx))
