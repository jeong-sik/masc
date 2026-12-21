let stream_path = "/api/v1/models/metrics/stream"
let max_window_minutes = 7 * 24 * 60
let max_cached_windows = Model_inference_metrics_kept.max_cached_windows
let max_cached_staleness_s = Model_inference_metrics_kept.max_cached_staleness_s
let cost_24h_window_minutes = 24 * 60

type request = { window_minutes : int; bucket_minutes : int }

let request_of_ints ~window_minutes ~bucket_minutes =
  if window_minutes <= 0 || window_minutes > max_window_minutes
  then
    Error
      (Printf.sprintf "window must be between 1 and %d minutes" max_window_minutes)
  else if bucket_minutes < 0 || bucket_minutes > max_int / 60
  then Error "bucket width must be a non-negative number of minutes"
  else Ok { window_minutes; bucket_minutes }
;;

let request req =
  let open Result.Syntax in
  let integer name default = match Server_utils.query_param req name with
    | None -> Ok default
    | Some raw -> (match int_of_string_opt raw with
      | Some value -> Ok value
      | None -> Error (name ^ " must be an integer")) in
  let* window_minutes = integer "window" 30 in
  let* bucket_minutes = integer "bucket_min" 0 in
  request_of_ints ~window_minutes ~bucket_minutes
;;

type snapshot = {
  json : Yojson.Safe.t;
  aggregate : Model_inference_metrics.aggregate;
  next_change_at : float option;
  retry_read : bool;
}

let cost_usd_of_aggregate (agg : Model_inference_metrics.aggregate) : float option =
  match agg.cost_read with
  | Error _ -> None
  | Ok _ ->
    let sum, count =
      List.fold_left
        (fun (acc, n) (s : Model_inference_metrics.model_stats) ->
           match s.total_cost_usd with
           | Some v when Float.is_finite v && v >= 0.0 -> acc +. v, n + 1
           | Some _ | None -> acc, n)
        (0.0, 0)
        agg.models
    in
    if count > 0 then Some sum else None
;;

type cached_aggregate =
  { reading : Model_inference_metrics_kept.reading
  ; kept : Model_inference_metrics_kept.t
  ; observed_at : float
  ; aggregate : Model_inference_metrics.aggregate
  ; cost_opt : float option
  ; next_change_at : float option
  ; json : Yojson.Safe.t option Atomic.t
  }

let aggregate_cache_max_entries = 16
let aggregate_cache_mu = Stdlib.Mutex.create ()
let aggregate_cache : (string * int * int, cached_aggregate) Hashtbl.t =
  Hashtbl.create 8

(* Streams that wake on one write ask for the same answer at the same moment.
   The first computes it on a pool worker; the others wait here as fibers and
   find it in the cache. Each lane has a gate of its own because each has a
   pool of its own: a dashboard read never waits for background work that is
   queued on the shared pool. A caller that already holds a worker does not
   wait, because the job it would wait for may need that worker. *)
let read_gate = Cross_context_mutex.create ()
let background_gate = Cross_context_mutex.create ()

let one_aggregation_at_a_time f =
  let gate =
    match Pool_lane.current () with
    | Pool_lane.Read -> read_gate
    | Pool_lane.Background -> background_gate
  in
  if Executor_pool_ref.in_worker_context ()
  then
    match Cross_context_mutex.try_with_lock gate f with
    | Some answer -> answer
    | None -> f ()
  else Cross_context_mutex.with_lock gate f
;;

let aggregate_and_keep ~key ~(request : request) ~now ~kept
    (reading : Model_inference_metrics_kept.reading) =
  let result =
    Model_inference_metrics.aggregate_reading
      ~window_minutes:request.window_minutes
      ~bucket_minutes:request.bucket_minutes
      reading
  in
  let cost_opt =
    match result with
    | Ok agg -> cost_usd_of_aggregate agg
    | Error _ -> None
  in
  let retry_read = Result.is_error reading.cost_read in
  let answer =
    Result.map
      (fun aggregate ->
         let next_change_at =
           Model_inference_metrics_kept.next_change kept
             ~window_minutes:request.window_minutes ~after:now
         in
         let json_slot =
           if retry_read
           then None
           else (
             let json = Atomic.make None in
             let entry =
               { reading; kept; observed_at = now; aggregate; cost_opt; next_change_at; json }
             in
             Stdlib.Mutex.protect aggregate_cache_mu (fun () ->
               if not (Hashtbl.mem aggregate_cache key)
                  && Hashtbl.length aggregate_cache >= aggregate_cache_max_entries
               then Hashtbl.clear aggregate_cache;
               Hashtbl.replace aggregate_cache key entry);
             Some json)
         in
         aggregate, next_change_at, retry_read, json_slot)
      result
  in
  cost_opt, Result.map_error Model_inference_metrics.read_error_to_string answer
;;

(* An aggregation reads every inference row of the window, so it runs on a pool
   worker, or on the caller's domain while the process has no pool. *)
let aggregate_of_reading ~base_path ~(request : request) ~now ~kept reading =
  let key = base_path, request.window_minutes, request.bucket_minutes in
  let kept_answer () =
    Stdlib.Mutex.protect aggregate_cache_mu (fun () ->
      match Hashtbl.find_opt aggregate_cache key with
      | Some entry
        when entry.reading == reading
             && entry.kept == kept
             && now >= entry.observed_at
             && (match entry.next_change_at with
                 | None -> true
                 | Some at -> now < at) ->
        Some (entry.cost_opt, Ok (entry.aggregate, entry.next_change_at, false, Some entry.json))
      | Some _ | None -> None)
  in
  let compute () = aggregate_and_keep ~key ~request ~now ~kept reading in
  let on_a_worker () = Pool_work.submit (Pool_work.cpu ~name:__FUNCTION__ compute) in
  match kept_answer () with
  | Some answer -> answer
  | None ->
    (match reading.decision_read with
     | Error _ ->
       (* The answer is the read error: there is nothing to aggregate. *)
       compute ()
     | Ok () ->
       (* An answer whose cost read failed is not kept, so every caller
          computes its own, still one at a time: a stream per open dashboard
          would otherwise fill the shared pool at once. *)
       one_aggregation_at_a_time (fun () ->
         match kept_answer () with
         | Some answer -> answer
         | None -> on_a_worker ()))
;;

let json_of_aggregate aggregate json_slot =
  match json_slot with
  | None -> Model_inference_metrics.to_json aggregate
  | Some slot ->
    (match Atomic.get slot with
     | Some json -> json
     | None ->
       let json = Model_inference_metrics.to_json aggregate in
       if Atomic.compare_and_set slot None (Some json)
       then json
       else
         (match Atomic.get slot with
          | Some existing -> existing
          | None -> json))
;;

let snapshot_of_reading ~base_path ~(request : request) ~now ~kept reading =
  let cost_opt, result = aggregate_of_reading ~base_path ~request ~now ~kept reading in
  let snapshot =
    Result.map
      (fun (aggregate, next_change_at, retry_read, json_slot) ->
         { json = json_of_aggregate aggregate json_slot
         ; aggregate
         ; next_change_at
         ; retry_read
         })
      result
  in
  cost_opt, snapshot
;;

let read_snapshot_with_cost ~base_path ~(request : request) ~now kept =
  let next, reading = Model_inference_metrics_kept.refresh ~base_path ~now
      ~window_minutes:request.window_minutes kept in
  let cost_opt, snapshot = snapshot_of_reading ~base_path ~request ~now ~kept:next reading in
  next, cost_opt, snapshot
;;

let read_snapshot ~base_path ~(request : request) ~now kept =
  let next, _cost_opt, res = read_snapshot_with_cost ~base_path ~request ~now kept in
  next, res
;;

module Path_map = Map.Make (String)

type cached_cost_24h_entry =
  { kept_cost_usd : float option
  ; cost_access_seq : int
  ; cost_updated_at : float
  }

type cost_24h_cache_state =
  { entries : cached_cost_24h_entry Path_map.t
  ; next_seq : int
  }

(* Cached 24h provider cost observations for zero-I/O peeks. Kept separate from
   the shared cursor LRU in {!Model_inference_metrics_kept} so a transient read
   failure neither wipes the last good cost nor extends its staleness TTL. *)
let cost_24h_cache_state : cost_24h_cache_state Atomic.t =
  Atomic.make { entries = Path_map.empty; next_seq = 0 }

let rec update_cost_24h_cache_state f =
  let current = Atomic.get cost_24h_cache_state in
  let next, output = f current in
  if Atomic.compare_and_set cost_24h_cache_state current next
  then output
  else update_cost_24h_cache_state f
;;

let cost_entry_is_fresh ~now entry =
  now < entry.cost_updated_at
  || now -. entry.cost_updated_at <= max_cached_staleness_s
;;

let prune_stale_cost_24h ~now entries =
  Path_map.filter (fun _key entry -> cost_entry_is_fresh ~now entry) entries
;;

let oldest_cost_24h_key entries =
  Path_map.fold
    (fun key entry oldest ->
       match oldest with
       | None -> Some (key, entry.cost_access_seq)
       | Some (_oldest_key, oldest_seq) ->
         if entry.cost_access_seq < oldest_seq
         then Some (key, entry.cost_access_seq)
         else oldest)
    entries
    None
  |> Option.map fst
;;

let rec evict_excess_cost_24h entries =
  if Path_map.cardinal entries > max_cached_windows
  then (
    match oldest_cost_24h_key entries with
    | None -> entries
    | Some oldest_key ->
      evict_excess_cost_24h (Path_map.remove oldest_key entries))
  else entries
;;

let store_cached_cost_24h ~base_path ~now cost_usd =
  update_cost_24h_cache_state (fun state ->
    let entries = prune_stale_cost_24h ~now state.entries in
    match Path_map.find_opt base_path entries with
    | Some existing when existing.cost_updated_at > now ->
      { state with entries }, ()
    | Some _ | None ->
      let cost_access_seq = state.next_seq + 1 in
      let entries =
        Path_map.add
          base_path
          { kept_cost_usd = cost_usd; cost_access_seq; cost_updated_at = now }
          entries
        |> evict_excess_cost_24h
      in
      { entries; next_seq = cost_access_seq }, ())
;;

let snapshot_read_succeeded = function
  | Ok { retry_read = false; _ } -> true
  | Ok { retry_read = true; _ } | Error _ -> false
;;

let maybe_store_cost_24h ~base_path ~window_minutes ~now ~cost_usd result =
  if window_minutes = cost_24h_window_minutes && snapshot_read_succeeded result
  then store_cached_cost_24h ~base_path ~now cost_usd
;;

let read_cached_snapshot ~base_path ~(request : request) ~now =
  let shared =
    Model_inference_metrics_kept.refresh_shared
      ~name:__FUNCTION__ ~base_path ~window_minutes:request.window_minutes ~now ()
  in
  let observed_at = shared.Model_inference_metrics_kept.observed_at in
  let cost_usd, result =
    snapshot_of_reading ~base_path ~request ~now:observed_at
      ~kept:shared.Model_inference_metrics_kept.kept
      shared.Model_inference_metrics_kept.reading
  in
  maybe_store_cost_24h ~base_path ~window_minutes:request.window_minutes
    ~now:observed_at ~cost_usd result;
  result
;;

let read_cached_snapshot_now ~name ?fallback ~base_path ~(request : request) () =
  let shared =
    Model_inference_metrics_kept.refresh_shared_now
      ~name ?fallback ~base_path ~window_minutes:request.window_minutes ()
  in
  let observed_at = shared.Model_inference_metrics_kept.observed_at in
  let kept = shared.Model_inference_metrics_kept.kept in
  let cost_usd, result =
    snapshot_of_reading ~base_path ~request ~now:observed_at ~kept
      shared.Model_inference_metrics_kept.reading
  in
  maybe_store_cost_24h ~base_path ~window_minutes:request.window_minutes
    ~now:observed_at ~cost_usd result;
  observed_at, kept, result
;;

(* The value [Query.modelsMetrics] reads: the aggregate behind
   GET /api/v1/models/metrics, read through the same shared single-flight
   retained-row cursor. It arms no 24 h cost deadline: that registration
   belongs to the response writer of the REST route, and a GraphQL answer
   has none. *)
let models_metrics_view ~base_path ~window_minutes ~bucket_minutes =
  match request_of_ints ~window_minutes ~bucket_minutes with
  | Error detail -> Error detail
  | Ok request ->
    let shared =
      Model_inference_metrics_kept.refresh_shared_now
        ~name:__FUNCTION__ ~base_path ~window_minutes:request.window_minutes ()
    in
    let observed_at = shared.Model_inference_metrics_kept.observed_at in
    let kept = shared.Model_inference_metrics_kept.kept in
    let cost_usd, result =
      aggregate_of_reading ~base_path ~request ~now:observed_at ~kept
        shared.Model_inference_metrics_kept.reading
    in
    let succeeded =
      match result with
      | Ok (_, _, false, _) -> true
      | Ok (_, _, true, _) | Error _ -> false
    in
    if request.window_minutes = cost_24h_window_minutes && succeeded
    then store_cached_cost_24h ~base_path ~now:observed_at cost_usd;
    Result.map (fun (aggregate, _, _, _) -> aggregate) result
;;

type rest_snapshot =
  { response_json : Yojson.Safe.t
  ; expiry_24h : (Mcp_server.workspace_scope * float) option
  }

let rest_snapshot_of_snapshot ~(scope : Mcp_server.workspace_scope) ~(request : request) snapshot =
  let expiry_24h =
    match snapshot.retry_read, snapshot.next_change_at with
    | false, Some at when request.window_minutes = cost_24h_window_minutes ->
      Some (scope, at)
    | false, Some _ | false, None | true, (Some _ | None) -> None
  in
  { response_json = snapshot.json; expiry_24h }
;;

let read_workspace_rest_snapshot ~(scope : Mcp_server.workspace_scope) ~request ~now =
  read_cached_snapshot ~base_path:scope.config.base_path ~request ~now
  |> Result.map (rest_snapshot_of_snapshot ~scope ~request)
;;

let read_workspace_rest_snapshot_now ~(scope : Mcp_server.workspace_scope) ~request =
  let _observed_at, _kept, result =
    read_cached_snapshot_now ~name:__FUNCTION__ ~base_path:scope.config.base_path ~request ()
  in
  Result.map (rest_snapshot_of_snapshot ~scope ~request) result
;;

let respond_workspace_rest_snapshot ~state ~now ~respond snapshot =
  let is_current (scope : Mcp_server.workspace_scope) =
    Mcp_server.Workspace_scope_epoch.equal scope.epoch (Mcp_server.workspace_scope state).epoch
  in
  match respond snapshot.response_json, snapshot.expiry_24h with
  | Http_reqd.Accepted_by_writer, Some (scope, at) when is_current scope ->
    let admitted_at = now () in
    (match Mcp_server.remember_model_metrics_24h_deadline scope ~at ~admitted_at with
     | Awaiting_warmer -> ()
     | Warmer_sampled_past_expiry ->
       if is_current scope then
         Workspace_dataset_event.announce_dashboard_observation ~scope:`Workspace `Model_metrics)
  | Accepted_by_writer, (None | Some _) | Rejected_by_writer, (None | Some _) -> ()
;;

type cost_24h_observation =
  { cost_usd : float option
  ; read_failed : bool
  ; next_change_at : float option
  ; cache_was_absent : bool
  }

let peek_cached_cost_24h_usd ~base_path ~now =
  let state = Atomic.get cost_24h_cache_state in
  match Path_map.find_opt base_path state.entries with
  | Some entry when cost_entry_is_fresh ~now entry -> entry.kept_cost_usd
  | Some _ | None -> None
;;

let finish_cost_24h_observation ~base_path ~cache_was_absent shared =
  let request = { window_minutes = cost_24h_window_minutes; bucket_minutes = 0 } in
  let observed_at = shared.Model_inference_metrics_kept.observed_at in
  let cost_usd, result =
    snapshot_of_reading ~base_path ~request ~now:observed_at
      ~kept:shared.Model_inference_metrics_kept.kept
      shared.Model_inference_metrics_kept.reading
  in
  let read_failed, next_change_at =
    match result with
    | Error _ -> true, None
    | Ok snap -> snap.retry_read, snap.next_change_at
  in
  if not read_failed
  then store_cached_cost_24h ~base_path ~now:observed_at cost_usd;
  observed_at, { cost_usd; read_failed; next_change_at; cache_was_absent }
;;

let observe_cost_24h_usd ~base_path ~now =
  let cache_was_absent =
    Option.is_none (peek_cached_cost_24h_usd ~base_path ~now)
  in
  let shared =
    Model_inference_metrics_kept.refresh_shared
      ~name:__FUNCTION__ ~base_path ~window_minutes:cost_24h_window_minutes ~now ()
  in
  snd (finish_cost_24h_observation ~base_path ~cache_was_absent shared)
;;

let observe_cost_24h_usd_now ?(name = __FUNCTION__) ~base_path () =
  let cache_was_absent =
    Option.is_none
      (peek_cached_cost_24h_usd ~base_path ~now:(Time_compat.now ()))
  in
  let shared =
    Model_inference_metrics_kept.refresh_shared_now
      ~name ~base_path ~window_minutes:cost_24h_window_minutes ()
  in
  finish_cost_24h_observation ~base_path ~cache_was_absent shared
;;

let read_cost_24h_usd ~base_path ~now =
  (observe_cost_24h_usd ~base_path ~now).cost_usd
;;

let observation_dataset = Workspace_dataset_event.dataset_name
    (Workspace_dataset_event.Dashboard_observation { topic = `Model_metrics; scope = `Workspace })

let is_invalidation (event : Sse.external_event) =
  if Safe_ops.json_string_opt "type" event.ext_payload <> Some Workspace_dataset_event.event_type
     || Safe_ops.json_string_opt "dataset" event.ext_payload <> Some observation_dataset
  then false
  else match Sse_event.dashboard_observation_changed_payload_of_json event.ext_payload with
    | Error _ -> false
    | Ok payload -> payload.topic = `Model_metrics
;;

let response_headers owner =
  Server_observer_scope.response_headers ~instance:(Server_observer_scope.stream_instance owner)
;;

let serve ~sw ~clock ~owner ~request ~may_read reqd =
  let base_path = (Server_observer_scope.stream_config owner).base_path in
  let current () = Server_observer_scope.stream_is_current owner in
  let response = Httpun.Response.create ~headers:(response_headers owner) `OK in
  let output = Server_sse_response.respond ~sw ~clock
      ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
      ~flush_headers_immediately:true reqd response in
  Server_sse_response.serve ~sw output (fun () ->
    Eio.Switch.run (fun stream_sw ->
      let initial_now = Time_compat.now () in
      let kept =
        ref
          ( initial_now
          , Model_inference_metrics_kept.load_shared
              ~base_path ~window_minutes:request.window_minutes
              ~now:initial_now ~fallback:Model_inference_metrics_kept.empty )
      in
      let wake = Eio.Stream.create 1 in
      let wake_mu = Stdlib.Mutex.create () in
      let active = Atomic.make true in
      let id = "model-metrics:" ^ Random_id.uuid_v7 () in
      let callback event =
        if Atomic.get active && current () && is_invalidation event then
          Stdlib.Mutex.protect wake_mu (fun () ->
            if Eio.Stream.is_empty wake then Eio.Stream.add wake ()) in
      Server_bootstrap_http.with_cleanups_on_release ~sw:stream_sw
        [ (fun () -> Atomic.set active false; Sse.unsubscribe_external id) ];
      (* Subscribe before the first pool read. A concurrent committed source
         retains one trailing read, including while the first answer is sent. *)
      Sse.subscribe_external ~id ~may_read ~callback
        ~observer_instance_id:(Server_observer_scope.stream_instance owner)
        ~is_alive:(fun () -> Atomic.get active && current ()) ();
      let send frame = current () && (match Server_sse_response.send output frame with
        | Written -> true
        | Closed | Stalled -> false) in
      let rec deliver () =
        if current () && not (Server_sse_response.is_closed output) then (
          let next_at, next, result =
            read_cached_snapshot_now ~name:__FUNCTION__ ~fallback:(!kept)
              ~base_path ~request ()
          in
          kept := (next_at, next);
          match result with
          | Error detail -> ignore (send (Sse_wire.format_event_yojson (`Assoc ["error", `String detail])))
          | Ok snapshot ->
              if send (Sse_wire.format_event_yojson snapshot.json) && not snapshot.retry_read then wait snapshot.next_change_at)
      and wait deadline =
        (* With no deadline only a change or the end wakes the stream. *)
        let due () = match deadline with
          | None -> Eio.Fiber.await_cancel ()
          | Some at -> Eio.Time.sleep clock (max 0.0 (at -. Time_compat.now ())) in
        let action = Eio.Fiber.first
            (fun () -> Server_sse_response.await_closed output; `Closed)
            (fun () -> Eio.Fiber.first
              (fun () -> Eio.Stream.take wake; `Changed)
              (fun () -> due (); `Deadline)) in
        match action with
        | `Closed -> ()
        | `Changed | `Deadline -> deliver ()
      in
      Eio.Fiber.first
        (fun () -> Server_observer_scope.await_stream_replaced owner)
        deliver))
;;

let add_routes ~sw ~clock router =
  router |> Server_route.get Server_route.Read_auth stream_path (fun state req reqd ->
    Http_server_eio.Response.with_scoped_headers
      (Http_server_eio.Response.scoped_headers () @ Server_auth.public_read_cors_headers req) (fun () ->
    match request req with
    | Error detail -> Http_server_eio.Response.json_value ~status:`Bad_request
        (`Assoc ["error", `String detail]) reqd
    | Ok request ->
        (match Server_observer_scope.admit_stream ~state req with
         | Error error -> Server_observer_scope.refuse_stream error reqd
         | Ok owner ->
             (match Server_keeper_event_readers.current () with
             | None -> Server_auth_gate_wrappers.respond_request_authority_missing reqd
             | Some admission ->
               serve ~sw ~clock ~owner ~request
                 ~may_read:(Server_keeper_event_readers.may_read admission) reqd))))
;;
