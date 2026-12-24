(** Periodic runtime health samples and filesystem store observations. *)

(* Keep the selected runtime stores anchored to the same location definitions
   as their writers. These are logical regular-file sizes, not disk blocks. *)
let watched_stores ~masc_root =
  let module Root = Dated_jsonl.Store.Root in
  let dated =
    List.map Root.relative_path
      [ Root.Tool_calls; Agent_core_events; Telemetry; Transition_audit ]
  in
  List.map
    (fun relative -> Filename.basename relative, Filename.concat masc_root relative)
    (dated
     @ [ Common.keeper_runtime_store_dirname Common.Keeper_trajectories
       ; Common.logs_dirname
       ; Tool_blob_store.dirname
       ; Keeper_execute_output_files.capture_dirname
       ; Common.keepers_runtime_dirname
       ; Playground_paths.dirname
       ])
;;

(* The walk is one job for every store that is due, and asks the disk about
   one entry at a time. The entries of a store are bounded, and between groups
   of them the other reads on the same worker go on. *)
let max_walk_depth = 32
let max_walk_entries_per_store = 50_000
let walk_entries_per_turn = 64
let store_walk_small_interval_sec = 60.0
let store_walk_medium_interval_sec = 300.0
let store_walk_heavy_interval_sec = 900.0
let medium_store_entry_threshold = 5_000

type store_totals = { bytes : Z.t; files : int }
type partial_reason = Depth_limit | Entry_limit | Scan_read_failed
type unavailable_reason = Not_a_directory | Root_read_failed

type store_read =
  | Complete of store_totals
  | Partial of store_totals * partial_reason list
  | Missing
  | Unavailable of unavailable_reason

type store_observation =
  { store : string
  ; observed_at : float
  ; read : store_read
  }

let status = function
  | Complete _ -> `Complete
  | Partial _ -> `Partial
  | Missing -> `Missing
  | Unavailable _ -> `Unavailable
;;

let status_name = function
  | `Complete -> "complete"
  | `Partial -> "partial"
  | `Missing -> "missing"
  | `Unavailable -> "unavailable"
;;

let observe_directory root =
  let totals = ref { bytes = Z.zero; files = 0 } in
  let visited = ref 1 in
  let turns = Eio_guard.create_yield_meter ~interval:walk_entries_per_turn () in
  let reasons = ref [] in
  let mark reason =
    if not (List.mem reason !reasons) then reasons := reason :: !reasons
  in
  let rec children ~depth dir =
    match Unix.opendir dir with
    | exception (Unix.Unix_error _ | Sys_error _) -> Error ()
    | handle ->
      Fun.protect
        ~finally:(fun () -> try Unix.closedir handle with Unix.Unix_error _ -> ())
        (fun () ->
           let rec read_next () =
             match Unix.readdir handle with
             | exception End_of_file -> Ok ()
             | exception (Unix.Unix_error _ | Sys_error _) -> Error ()
             | "." | ".." -> read_next ()
             | _ when depth > max_walk_depth -> mark Depth_limit; Ok ()
             | _ when !visited >= max_walk_entries_per_store -> mark Entry_limit; Ok ()
             | name ->
               incr visited;
               Eio_guard.yield_step turns;
               visit ~depth (Filename.concat dir name);
               read_next ()
           in
           read_next ())
  and visit ~depth path =
    match Unix.LargeFile.lstat path with
    | exception (Unix.Unix_error _ | Sys_error _) -> mark Scan_read_failed
    | { st_kind = Unix.S_REG; st_size; _ } ->
      let { bytes; files } = !totals in
      totals := { bytes = Z.add bytes (Z.of_int64 st_size); files = files + 1 }
    | { st_kind = Unix.S_DIR; _ } ->
      (match children ~depth:(depth + 1) path with
       | Ok () -> ()
       | Error () -> mark Scan_read_failed)
    | { st_kind = (Unix.S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK); _ } -> ()
  in
  let observed () =
    match !reasons with
    | [] -> Complete !totals
    | _ :: _ -> Partial (!totals, List.sort compare !reasons)
  in
  let read =
    match children ~depth:1 root with
    | Ok () -> observed ()
    | Error () when !visited = 1 -> Unavailable Root_read_failed
    | Error () ->
      mark Scan_read_failed;
      observed ()
  in
  read, !visited
;;

let observe_store path =
  match Unix.LargeFile.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Missing, 0
  | exception (Unix.Unix_error _ | Sys_error _) -> Unavailable Root_read_failed, 0
  | { st_kind = Unix.S_DIR; _ } -> observe_directory path
  | { st_kind = (Unix.S_REG | S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK); _ } ->
    Unavailable Not_a_directory, 0
;;

type cached_store = { observation : store_observation; expires_at : float }

type store_snapshot =
  { root : string
  ; cache : cached_store list
  ; observations : store_observation list
  }

(* Only the periodic writer publishes. Readers take one immutable snapshot. *)
let current_stores : store_snapshot option Atomic.t = Atomic.make None

let store_observations () =
  match Atomic.get current_stores with
  | None -> []
  | Some snapshot -> snapshot.observations
;;

(* A GraphQL reader must not pair one refresh's freshness stamp with the
   next refresh's directory walks. Always take this mutex before the metric
   store lock. Filesystem work, clocks and notifications run outside both. *)
let publication = Stdlib.Mutex.create ()

let read ~names =
  Stdlib.Mutex.protect publication (fun () ->
    Otel_metric_store.snapshot_names names, store_observations ())
;;

let ttl read visited =
  match read with
  | Missing | Unavailable _ -> store_walk_small_interval_sec
  | Partial (_, reasons) when List.mem Entry_limit reasons -> store_walk_heavy_interval_sec
  | Complete _ | Partial _ when visited >= medium_store_entry_threshold ->
    store_walk_medium_interval_sec
  | Complete _ | Partial _ -> store_walk_small_interval_sec
;;

let read_stores ~elapsed ~wall_time ~masc_root =
  let now = elapsed () in
  let current = Atomic.get current_stores in
  let previous =
    match current with
    | Some { root; cache; _ } when String.equal root masc_root ->
      List.map (fun entry -> entry.observation.store, entry) cache
    | Some _ | None -> []
  in
  let selected =
    List.map
      (fun (store, path) ->
         let cached =
           match List.assoc_opt store previous with
           | Some entry when now < entry.expires_at -> Some entry
           | Some _ | None -> None
         in
         store, path, cached)
      (watched_stores ~masc_root)
  in
  if List.exists (fun (_, _, cached) -> Option.is_none cached) selected
  then (
    let entries =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        List.map
          (function
            | _, _, Some entry -> entry
            | store, path, None ->
              let read, visited = observe_store path in
              let observed_at = wall_time () in
              { observation = { store; observed_at; read }
              ; expires_at = elapsed () +. ttl read visited
              })
          selected)
    in
    let observations = List.map (fun entry -> entry.observation) entries in
    Some { root = masc_root; cache = entries; observations })
  else current
;;

let counter ?(labels = []) name value =
  { Otel_metric_store.name; help = name; value; labels; metric_type = Counter }
;;

let gauge ?(labels = []) name value =
  { Otel_metric_store.name; help = name; value; labels; metric_type = Gauge }
;;

let store_metrics () =
  let gauge ~labels name value =
    { Otel_metrics.name; value; labels; kind = Gauge }
  in
  List.concat_map
    (fun { store; observed_at; read } ->
       let labels = ["store", store] in
       let open Otel_runtime_metric_names in
       let states =
         List.map
           (fun state ->
              gauge ~labels:(("status", status_name state) :: labels)
                metric_store_observation_status
                (if state = status read then 1.0 else 0.0))
           [`Complete; `Partial; `Missing; `Unavailable]
       in
       let observations =
         gauge ~labels metric_store_observed_at_unixtime observed_at :: states
       in
       match read with
       | Complete { bytes; files } ->
         gauge ~labels metric_store_bytes (Z.to_float bytes)
         :: gauge ~labels metric_store_files (Float.of_int files)
         :: observations
       | Partial _ | Missing | Unavailable _ -> observations)
    (store_observations ())
;;

let fd_samples () =
  let snap = Fd_accountant.fd_snapshot () in
  let open_limit =
    List.concat
      [ (match snap.Fd_accountant.fd_open with
         | Some value -> [ gauge Otel_core_metric_names.metric_fd_open (Float.of_int value) ]
         | None -> [])
      ; (match snap.Fd_accountant.fd_limit with
         | Some value -> [ gauge Otel_core_metric_names.metric_fd_limit (Float.of_int value) ]
         | None -> [])
      ]
  in
  let per_kind =
    List.map
      (fun (kind, n) ->
        gauge
          ~labels:[ "kind", Fd_accountant.kind_to_string kind ]
          Otel_metric_store.metric_fd_active_operations
          (Float.of_int n))
      snap.Fd_accountant.per_kind
  in
  let resource_errors =
    List.map
      (fun (kind, error, count) ->
        counter
          ~labels:
            [ "kind", Fd_accountant.kind_to_string kind
            ; "error", Fd_accountant.resource_error_to_string error
            ]
          Otel_metric_store.metric_fd_resource_errors
          (Float.of_int count))
      snap.Fd_accountant.resource_errors
  in
  open_limit @ per_kind @ resource_errors
;;

(* Event-bus health: each subscriber owns a non-blocking queue contract.
   Labels identify the bus, purpose, capacity, and overflow behavior. *)
let bus_samples_of ~bus_label bus =
  let stats = Agent_core.Event_bus.stats bus in
  let by_contract =
    (* Aggregate identical contracts so label sets stay unique. *)
    List.fold_left
      (fun acc (s : Agent_core.Event_bus.subscription_stats) ->
        let purpose = Option.value s.purpose ~default:"unspecified" in
        let overflow =
          match s.overflow with
          | Agent_core.Event_bus.Drop_oldest -> "drop_oldest"
          | Agent_core.Event_bus.Drop_newest -> "drop_newest"
        in
        let key = purpose, s.capacity, overflow in
        let count, depth, dropped =
          match List.assoc_opt key acc with
          | Some (n, d, dr) -> n + 1, d + s.depth, dr + s.dropped_total
          | None -> 1, s.depth, s.dropped_total
        in
        (key, (count, depth, dropped)) :: List.remove_assoc key acc)
      []
      stats.subscriptions
  in
  let base = [ "bus", bus_label ] in
  gauge ~labels:base Otel_metric_store.metric_bus_subscribers (Float.of_int stats.subscriber_count)
  :: List.concat_map
       (fun ((purpose, capacity, overflow), (count, depth, dropped)) ->
         let labels =
           [ "bus", bus_label
           ; "purpose", purpose
           ; "capacity", string_of_int capacity
           ; "overflow", overflow
           ]
         in
         [ gauge
             ~labels
             Otel_metric_store.metric_agent_core_bus_capacity
             (Float.of_int (count * capacity))
         ; gauge ~labels Otel_metric_store.metric_bus_subscriber_depth (Float.of_int depth)
         ; gauge ~labels Otel_metric_store.metric_bus_subscriber_dropped (Float.of_int dropped)
         ])
       by_contract
;;

let bus_samples ?masc_bus () =
  let masc_bus =
    match masc_bus with Some _ -> masc_bus | None -> Event_bus_slots.get_masc ()
  in
  List.concat
    [ (match masc_bus with
       | Some bus -> bus_samples_of ~bus_label:"masc_domain" bus
       | None -> [])
    ; (match Event_bus_slots.get_keeper () with
       | Some bus -> bus_samples_of ~bus_label:"agent_core_runtime" bus
       | None -> [])
    ]
;;

(* Counts are summed over currently registered pools. The sum can decrease
   when a domain releases its pool, just as subscriber drops decrease when
   the subscriber leaves. Only process-lifetime totals are counters. *)
let pool_samples () =
  match Pool_metrics.current_snapshot () with
  | None -> []
  | Some s ->
    [ gauge Otel_metric_store.metric_pool_idle (Float.of_int s.Masc_http_client.Pool.total_idle)
    ; gauge Otel_metric_store.metric_pool_inflight (Float.of_int s.Masc_http_client.Pool.total_inflight)
    ; gauge Otel_metric_store.metric_pool_reuse (Float.of_int s.Masc_http_client.Pool.reuse_count_total)
    ; gauge Otel_metric_store.metric_pool_evict (Float.of_int s.Masc_http_client.Pool.evict_count_total)
    ; gauge
        Otel_metric_store.metric_pool_evict_failure
        (Float.of_int s.Masc_http_client.Pool.evict_failure_count_total)
    ; gauge Otel_metric_store.metric_pool_create (Float.of_int s.Masc_http_client.Pool.create_count_total)
    ]
;;

let samples ?masc_bus () =
  List.concat
    [ [ counter
          Otel_metric_store.metric_provider_diag_delivery_failures
          (Float.of_int (Llm_provider.Diag.delivery_failure_count ()))
      ; counter Otel_metric_store.metric_console_sink_dropped (Float.of_int (Console_sink.dropped_count ()))
      ; gauge Otel_metric_store.metric_console_sink_queue_depth (Float.of_int (Console_sink.queue_depth ()))
      ; gauge
          Otel_metric_store.metric_transition_audit_queue_depth
          (Float.of_int (Keeper_transition_audit.queue_depth ()))
      ]
    ; fd_samples ()
    ; bus_samples ?masc_bus ()
    ; pool_samples ()
    ]
;;

let elapsed_seconds () = Int64.to_float (Mtime_clock.elapsed_ns ()) /. 1e9

let write_samples_to_store ?(elapsed = elapsed_seconds) ?(wall_time = Unix.gettimeofday)
      ?masc_bus ~masc_root () =
  let stores = read_stores ~elapsed ~wall_time ~masc_root in
  let rows = samples ?masc_bus () in
  let stamp = gauge Otel_metric_store.metric_runtime_observables_last_write_unixtime (wall_time ()) in
  let result = Stdlib.Mutex.protect publication (fun () ->
    match Otel_metric_store_core.replace_runtime_observations (stamp :: rows) with
    | Error _ as error -> error
    | Ok () -> Atomic.set current_stores stores; Ok ()) in
  match result with
  | Error detail ->
    Log.Metrics.warn "could not publish runtime observations: %s" detail;
    0
  | Ok () ->
    Dashboard_observation_commit.process_written `Runtime_observables;
    List.length rows
;;

let source_registered = Atomic.make false

(* One refresh per half minute keeps queue-depth and byte-size surfaces
   near-live while the directory walks stay amortized behind their own
   per-store intervals (60s / 300s / 900s). *)
let store_writer_interval_s = 30.0

let start_store_writer ~sw ~clock ~masc_root () =
  if Atomic.compare_and_set source_registered false true
  then Otel_metrics.register_source store_metrics;
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec loop () =
      (* An exception that left this fiber would fail the server's switch. *)
      Cancel_safe.observe
        ~on_exn:(fun exn ->
          Log.Metrics.error "runtime observations were not sampled: %s"
            (Printexc.to_string exn))
        (fun () ->
          (* Named per iteration so a tracer attached later still sees it. *)
          Eio.Switch.run ~name:"otel-store-writer" (fun _ ->
            (* fire-and-forget: the count only serves callers that log it *)
            ignore (write_samples_to_store ~masc_root () : int)));
      Eio.Time.sleep clock store_writer_interval_s;
      loop ()
    in
    loop ())
;;

module For_testing = struct
  let samples () = List.map Otel_metric_store.otel_sample (samples ())
  let store_metrics = store_metrics
  let write_samples_to_store = write_samples_to_store
  let reset_store_cache () =
    Stdlib.Mutex.protect publication (fun () -> Atomic.set current_stores None)
end
