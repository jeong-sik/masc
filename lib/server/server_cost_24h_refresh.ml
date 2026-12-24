module Input = Server_observation_input
module Metrics = Server_model_metrics_stream

(* A first 24h scan can read hundreds of MB of decision rows and cost logs
   before its cursor is stored, so it gets a long timeout. Later reads are
   incremental: they are spaced so that busy turns share one, and repeated
   often enough that the cursor is never dropped as stale. *)
let read_timeout_s = 120.0
let change_read_spacing_s = 30.0
let keepalive_interval_s = Metrics.max_cached_staleness_s *. 0.5

(* The cost is summed from the rows the model metrics read. *)
let may_move_the_cost input =
  Server_dashboard_observation_broadcast.observations input
  |> List.exists (fun payload -> payload.Sse_event.Types.topic = `Model_metrics)
;;

(* A Shell read after the cached cost expired answered [null], even if the
   value this read restored is the same as before. *)
let shows_a_new_cost
    (previous : Metrics.cost_24h_observation option) (obs : Metrics.cost_24h_observation) =
  (obs.cache_was_absent && Option.is_some obs.cost_usd)
  || not (Option.equal Float.equal
       (Option.bind previous (fun prev -> prev.cost_usd)) obs.cost_usd)
;;

let next_deadline ~now (obs : Metrics.cost_24h_observation) =
  let keepalive = now +. keepalive_interval_s in
  match obs.cost_usd, obs.next_change_at with
  | None, None -> None
  | _, Some edge -> Some (Float.min edge keepalive)
  | Some _, None -> Some keepalive
;;

exception Read_failed

type reader = now:float -> Workspace.config -> Metrics.cost_24h_observation

let test_reader : reader option Atomic.t = Atomic.make None

let read (config : Workspace.config) clock () =
  match Atomic.get test_reader with
  | None ->
    (* Joins a 24h read already running for a screen, before taking a worker. *)
    Metrics.observe_cost_24h_usd_now ~name:__FUNCTION__ ~base_path:config.base_path ()
  | Some reader ->
    let observed_at = Eio.Time.now clock in
    observed_at, reader ~now:observed_at config
;;

let install ~state ~sw ~clock =
  Server_observation_refresh.install_scoped ~state ~sw
    ~install:(fun ~scope ~sw ~is_current ->
      let config = scope.Mcp_server.config in
      let mutex = Stdlib.Mutex.create () in
      let changes = Eio.Stream.create 1 in
      let signal () =
        Stdlib.Mutex.protect mutex (fun () ->
          if Eio.Stream.is_empty changes then Eio.Stream.add changes ())
      in
      Input.subscribe ~sw ~base_path:config.base_path
        ~observer_instance_id:(Server_observer_scope.instance_id scope)
        (fun input -> if may_move_the_cost input then signal ());
      let announce topic =
        if is_current ()
        then Workspace_dataset_event.announce_dashboard_observation ~scope:`Workspace topic
      in
      let last = ref None in
      Proactive_refresh.start_on_change_or_deadline ~sw ~clock ~changes
        ~config:
          { (Proactive_refresh.default_config ~label:"dashboard 24h cost"
               ~interval_s:Server_observation_retry.initial_delay_s)
            with
            timeout_s = read_timeout_s
          ; change_read_spacing_s
          ; live_deadline = Some (fun () -> Mcp_server.observe_model_metrics_24h_deadline scope)
          }
        ~compute:(read config clock)
        ~next_deadline:(fun (_, obs) -> next_deadline ~now:(Eio.Time.now clock) obs)
        ~on_result:(fun (observed_at, (obs : Metrics.cost_24h_observation)) ->
          if is_current () then (
            if obs.read_failed then raise Read_failed;
            let previous = !last in
            last := Some obs;
            if shows_a_new_cost previous obs then announce `Shell;
            (* The read must have sampled the window at or past the previous
               edge. A read that finished past it may still include the old
               row. *)
            let previous_warmer_deadline =
              Option.bind previous (fun prev -> prev.next_change_at)
            in
            if Mcp_server.settle_model_metrics_24h_deadlines scope
                 ~now:observed_at ~previous_warmer_deadline
            then announce `Model_metrics)))
;;

module For_testing = struct
  let with_reader reader f =
    let previous = Atomic.exchange test_reader (Some reader) in
    Fun.protect ~finally:(fun () -> Atomic.set test_reader previous) f
  ;;
end
