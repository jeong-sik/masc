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
  | Store _ | Agent_core _ | Telemetry_sample | Telemetry_gap
  | Keeper_tool_call _ | Keeper_approval_audit _ | Workspace_agent_signal _ ->
      false

type reading = {
  delivered : Patchbay_passage.delivered_events list;
      (* The rows each day file says cables added, newest file first. *)
  held : String_set.t String_map.t;
      (* For each Keeper a cable row names whose queue was read, the event ids
         the queue holds. *)
  unread : String_set.t;
      (* The Keepers a cable row names whose queue was not read. *)
}

let nothing_read =
  { delivered = []; held = String_map.empty; unread = String_set.empty }

let keepers_of delivered =
  List.fold_left
    (fun keepers day ->
      String_map.fold
        (fun keeper (_ : String_set.t) -> String_set.add keeper)
        day keepers)
    String_set.empty delivered

let read ~masc_root ~now ~queue =
  Patchbay_passage_store.delivered_events ~masc_root ~now
  |> Result.map (fun delivered ->
         String_set.fold
           (fun keeper reading ->
             match queue keeper with
             | Ok held ->
                 {
                   reading with
                   held =
                     String_map.add keeper (String_set.of_list held) reading.held;
                 }
             | Error detail ->
                 Log.Keeper.warn
                   "patchbay_cable_line_watch: keeper queue not read keeper=%s: %s"
                   keeper detail;
                 { reading with unread = String_set.add keeper reading.unread })
           (keepers_of delivered)
           { nothing_read with delivered })

type t = { mutable baseline : reading option }

let create () = { baseline = Some nothing_read }

(* Whether a cable added the row and the Keeper's queue, which was read, no
   longer holds it. *)
let is_gone reading ~keeper event_id =
  (match String_map.find_opt keeper reading.held with
  | Some held -> not (String_set.mem event_id held)
  | None -> false)
  && List.exists
       (fun day ->
         match String_map.find_opt keeper day with
         | Some ids -> String_set.mem event_id ids
         | None -> false)
       reading.delivered

(* A row that is gone and was not gone in [last] was in its Keeper's queue
   then, or its line is in a day file that has grown since. A file that has
   not grown gives the same object, so its rows are not compared. *)
let has_new_row last reading =
  let any_new =
    String_map.exists (fun keeper ->
        String_set.exists (fun event_id ->
            is_gone reading ~keeper event_id
            && not (is_gone last ~keeper event_id)))
  in
  any_new last.held
  || List.exists
       (fun day -> (not (List.memq day last.delivered)) && any_new day)
       reading.delivered

(* The patchbay draws the Keepers whose queue it could not read, so a change
   in them is news too. A queue read again after it was not read also draws
   its rows again; that change announces whatever its rows. *)
let is_news baseline reading =
  match baseline with
  | None -> true
  | Some last ->
      (not (String_set.equal last.unread reading.unread))
      || has_new_row last reading

(* Judging compares the rows of a day file that grew, a day's worth, so it is
   pool work as the reading is. *)
let judge baseline reading =
  Pool_work.submit
    (Pool_work.cpu ~name:__FUNCTION__ (fun () -> is_news baseline reading))

let offer t reading ~announce : Last_announced.outcome =
  if judge t.baseline reading then begin
    (* As [Last_announced.offer]: until the notice is out, there is no
       baseline, so a notice that does not go out goes out with the next
       computation. *)
    t.baseline <- None;
    match announce () with
    | Ok () ->
        t.baseline <- Some reading;
        Last_announced.Announced
    | Error exn -> Last_announced.Not_sent exn
  end
  else begin
    t.baseline <- Some reading;
    Last_announced.Unchanged
  end

let queue_of ~base_path keeper =
  Result.map
    (List.map (fun (row : Patchbay_passage.queued_row) -> row.event_id))
    (Graphql_cable_passages.pending_patchbay_rows ~base_path keeper)

(* The first computation after the server starts reads every day file of the
   record. A computation cut off by its timeout keeps nothing, so the next try
   starts cold again: like the 24h cost read
   ([Server_cost_24h_refresh]), it gets a long timeout. *)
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
