module Input = Server_observation_input
module String_map = Map.Make (String)
module String_set = Set.Make (String)

(* A queue commit announces the queue and its waiting rows
   ([Keeper_registry_event_queue]). *)
let can_wake : Input.t -> bool = function
  | Input.Keeper
      {
        keeper = _;
        change =
          ( Event_queue
          | Waiting_inventory Keeper_waiting_inventory_broadcast.Event_queue );
      } ->
      true
  | Keeper
      {
        keeper = _;
        change =
          ( Phase _ | Row | Composite | Turn | Turn_preview | Chat
          | Native_tasks | Child_content | Memory_journal | Async_requests
          | Asks | Tool_approval_waits | Tool_approval_mode
          | Waiting_inventory
              Keeper_waiting_inventory_broadcast.(
                Chat_operation | Approval_count | Approval_detail) );
      } ->
      false
  | Every_keeper_row | Dataset _ | Chat_operation _ | Gate _ | Connector _
  | Store _ | Board | Board_attention _ | Execution_invalidated | Agent_core _
  | Telemetry_sample | Transport_state | Telemetry_gap _ | Keeper_tool_call _
  | Keeper_approval_audit _ | Workspace_agent_signal _ | Workspace_messages _
  | Operator_judgment _ ->
      false

type reading = {
  gone : String_set.t String_map.t;
      (* For each Keeper whose queue was read, the event ids of the cable rows
         its queue no longer holds. *)
  unread : String_set.t;
      (* The Keepers a cable row names whose queue was not read. *)
}

let read ~masc_root ~now ~queue =
  match Patchbay_passage_store.delivered_rows ~masc_root ~now with
  | Error detail -> Error detail
  | Ok delivered ->
      let rows =
        Patchbay_passage.fold_delivered_rows delivered ~init:String_map.empty
          ~f:(fun rows ~keeper ~event_id ->
            String_map.update keeper
              (fun ids ->
                Some
                  (String_set.add event_id
                     (Option.value ids ~default:String_set.empty)))
              rows)
      in
      Ok
        (String_map.fold
           (fun keeper ids reading ->
             match queue keeper with
             | Ok held ->
                 {
                   reading with
                   gone =
                     String_map.add keeper
                       (String_set.diff ids (String_set.of_list held))
                       reading.gone;
                 }
             | Error detail ->
                 Log.Keeper.warn
                   "patchbay_cable_line_watch: keeper queue not read keeper=%s: %s"
                   keeper detail;
                 { reading with unread = String_set.add keeper reading.unread })
           rows
           { gone = String_map.empty; unread = String_set.empty })

type t = { mutable baseline : String_set.t String_map.t }

let create () = { baseline = String_map.empty }

let has_new_row baseline reading =
  String_map.exists
    (fun keeper ids ->
      match String_map.find_opt keeper baseline with
      | Some held -> not (String_set.subset ids held)
      | None -> not (String_set.is_empty ids))
    reading.gone

(* A Keeper whose queue was read takes this reading's rows; one whose queue
   was not read keeps its baseline; one no cable row names drops out. *)
let next_baseline baseline reading =
  String_set.fold
    (fun keeper next ->
      match String_map.find_opt keeper baseline with
      | Some held -> String_map.add keeper held next
      | None -> next)
    reading.unread reading.gone

let offer t reading ~announce : Last_announced.outcome =
  let next = next_baseline t.baseline reading in
  if has_new_row t.baseline reading then begin
    (* As [Last_announced.offer]: until the notice is out, there is no
       baseline, so a notice that does not go out goes out with the next
       computation. *)
    t.baseline <- String_map.empty;
    match announce () with
    | Ok () ->
        t.baseline <- next;
        Last_announced.Announced
    | Error exn -> Last_announced.Not_sent exn
  end
  else begin
    t.baseline <- next;
    Last_announced.Unchanged
  end

let queue_of ~base_path keeper =
  Result.map
    (List.map (fun (_keeper, event_id, _arrived_at) -> event_id))
    (Graphql_patchbay.pending_patchbay_rows ~base_path keeper)

(* The first computation after the server starts reads every day file of the
   record. A computation cut off by its timeout keeps nothing, so the next try
   starts cold again: like the 24h cost read
   ([Server_dashboard_snapshot_sources]), it gets a long timeout. *)
let cold_read_timeout_s = 120.0

let install ~state ~sw ~clock =
  Server_observation_refresh.install_scoped ~state ~sw
    ~install:(fun ~scope ~sw ~is_current ->
      let base_path = scope.Mcp_server.config.base_path in
      let masc_root = Workspace.masc_dir scope.Mcp_server.config in
      let changes = Eio.Stream.create 1 in
      let mutex = Stdlib.Mutex.create () in
      let signal () =
        Stdlib.Mutex.protect mutex (fun () ->
            if Eio.Stream.is_empty changes then Eio.Stream.add changes ())
      in
      Input.subscribe ~sw ~base_path
        ~observer_instance_id:(Server_observer_scope.instance_id scope)
        (fun input -> if can_wake input then signal ());
      let watch = create () in
      let interval_s = Server_observation_retry.initial_delay_s in
      let refresh =
        {
          (Proactive_refresh.default_config ~label:"patchbay cable lines"
             ~interval_s)
          with
          timeout_s = cold_read_timeout_s;
          change_read_spacing_s = interval_s;
        }
      in
      Proactive_refresh.start_on_change ~sw ~clock ~changes ~config:refresh
        ~compute:(fun () ->
          let now = Eio.Time.now clock in
          Pool_work.submit
            (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
                 match read ~masc_root ~now ~queue:(queue_of ~base_path) with
                 | Ok reading -> reading
                 | Error detail ->
                     (* The worker retries a computation that raises, with
                        its backoff, and changes no baseline. *)
                     failwith ("patchbay passage record not read: " ^ detail))))
        ~on_result:(fun reading ->
          match
            offer watch reading ~announce:(fun () ->
                if is_current () then
                  Workspace_dataset_event.try_announce
                    Workspace_dataset_event.Patchbay
                else Ok ())
          with
          | Last_announced.Announced | Unchanged | Not_sent (_ : exn) -> ()))
