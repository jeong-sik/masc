(** Periodic OTel samples for runtime health surfaces that
    have no store cell: console-sink writer health (#20684), keeper
    transition-audit drain queue (#20677), fd accounting, and on-disk
    telemetry store sizes (#20682). The store writer computes them once at
    server bootstrap and then every half minute, so they are present from
    process start (no absence-vs-zero ambiguity). *)

(* Series names live in [Otel_runtime_metric_names] (via the
   [Otel_metric_store] facade): the dashboard runtime-observables endpoint
   reads the same cells this module writes, so producer and reader share
   one constant per series. *)

(* Stores implicated in the 2026-06 freeze incidents: unbounded JSONL growth
   in tool_calls / agent-core-events starved the telemetry readers (#20677), and
   trajectories reached 483MB (#20682). Sizes are per masc-root subdirectory;
   the label value is the directory name. *)
let watched_store_dirs =
  [ "tool_calls"
  ; "agent-core-events"
  ; "telemetry"
  ; "tool_usage"
  ; "trajectories"
  ; Keeper_transition_audit.store_dirname
  ; "logs"
  ; "tool_blobs"
  ; "execute_output"
  ; "keepers"
  ; "playground"
  ]
;;

(* Bound per-store traversal so large keeper playgrounds (e.g. build trees or
   package caches) cannot stall the background I/O pool. *)
let max_walk_depth = 32
let max_walk_entries_per_store = 50_000

(* Directory walks are not free on a 0.5s export tick; recompute each store
   at its own interval (60s small, 300s medium, 900s heavy) and serve the
   cached samples in between. The walk itself
   is one lstat per file and one readdir per directory over every watched
   store; on the live root it held the sampler's fiber, and with it the main
   domain, for about 200 ms per refresh (2026-09-05 stack sample, RFC
   main-domain-scheduler-latency §8.8). It runs as one job on the domain
   pool when one is installed and inline otherwise. *)
let store_walk_small_interval_sec = 60.0
let store_walk_medium_interval_sec = 300.0
let store_walk_heavy_interval_sec = 900.0
let medium_store_entry_threshold = 5_000

let is_pruned_workspace_subdir ~store name =
(String.equal store "playground" || String.equal store "keepers")
&& (String.equal name ".git"
|| String.equal name "_build"
|| String.equal name "node_modules"
|| String.equal name ".opam"
|| String.equal name "target"
|| String.equal name ".venv"
|| String.equal name "__pycache__")
;;

let is_hex2_shard name =
Int.equal (String.length name) 2
&& (let is_hex = function
| '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true
| _ -> false
in
is_hex name.[0] && is_hex name.[1])
;;

type immutable_shard_entry =
{ dev : int
; ino : int
; mtime : float
; ctime : float
; bytes : float
; files : int
}

type per_store_cache_entry =
{ expires_at : float
; samples : Otel_metrics.sample list
}

let store_cache_mu = Stdlib.Mutex.create ()
let per_store_cache : (string, per_store_cache_entry) Hashtbl.t = Hashtbl.create 16
let blob_shard_cache : (string, immutable_shard_entry) Hashtbl.t = Hashtbl.create 256

let counter name value =
{ Otel_metrics.name; value; labels = []; kind = Otel_metrics.Counter }
;;

let counter_labeled ~labels name value =
{ Otel_metrics.name; value; labels; kind = Otel_metrics.Counter }
;;

let gauge ?(labels = []) name value =
{ Otel_metrics.name; value; labels; kind = Otel_metrics.Gauge }
;;

type walk_totals =
{ bytes : float
; files : int
; visited : int
; truncated : bool
}

let walk_immutable_blob_shard ~remaining_budget shard_path (st : Unix.LargeFile.stats) =
let cached =
Stdlib.Mutex.protect store_cache_mu (fun () ->
Hashtbl.find_opt blob_shard_cache shard_path)
in
match cached with
| Some c
when Int.equal c.dev st.st_dev
&& Int.equal c.ino st.st_ino
&& Float.equal c.mtime st.st_mtime
&& Float.equal c.ctime st.st_ctime ->
c.bytes, c.files, 1, false
| Some _ | None ->
let s_bytes = ref 0.0 in
let s_files = ref 0 in
let s_entries = ref 1 in
let s_truncated = ref false in
let s_failed = ref false in
(match Unix.opendir shard_path with
| exception (Unix.Unix_error _ | Sys_error _) -> s_failed := true
| dh ->
Fun.protect
~finally:(fun () -> try Unix.closedir dh with Unix.Unix_error _ -> ())
(fun () ->
try
while not !s_truncated do
let name = Unix.readdir dh in
if not (String.equal name "." || String.equal name "..")
then
if !s_entries >= remaining_budget
then s_truncated := true
else (
incr s_entries;
let child = Filename.concat shard_path name in
match (Unix.LargeFile.lstat child : Unix.LargeFile.stats) with
| exception (Unix.Unix_error _ | Sys_error _) -> s_failed := true
| cst ->
(match cst.st_kind with
| Unix.S_REG ->
s_bytes := !s_bytes +. Int64.to_float cst.st_size;
incr s_files
| Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> ()))
done
with End_of_file -> ()));
if not !s_truncated && not !s_failed
then (
let entry =
{ dev = st.st_dev
; ino = st.st_ino
; mtime = st.st_mtime
; ctime = st.st_ctime
; bytes = !s_bytes
; files = !s_files
}
in
Stdlib.Mutex.protect store_cache_mu (fun () ->
Hashtbl.replace blob_shard_cache shard_path entry));
!s_bytes, !s_files, !s_entries, !s_truncated
;;

let walk_dir_totals ~store root =
let bytes = ref 0.0 in
let files = ref 0 in
let visited = ref 0 in
let truncated = ref false in
let rec go ~depth path =
if !visited >= max_walk_entries_per_store
then truncated := true
else if depth > max_walk_depth
then ()
else (
incr visited;
match (Unix.LargeFile.lstat path : Unix.LargeFile.stats) with
| exception (Unix.Unix_error _ | Sys_error _) -> ()
| st ->
(match st.st_kind with
| Unix.S_REG ->
bytes := !bytes +. Int64.to_float st.st_size;
incr files
| Unix.S_DIR ->
if Int.equal depth 1
&& String.equal store "tool_blobs"
&& is_hex2_shard (Filename.basename path)
then (
let remaining_budget = Int.max 1 (max_walk_entries_per_store - !visited + 1) in
let sb, sf, sv, st_trunc =
walk_immutable_blob_shard ~remaining_budget path st
in
bytes := !bytes +. sb;
files := !files + sf;
visited := !visited + (sv - 1);
if st_trunc then truncated := true)
else if depth >= max_walk_depth
then ()
else if !visited >= max_walk_entries_per_store
then truncated := true
else (
match Unix.opendir path with
| exception (Unix.Unix_error _ | Sys_error _) -> ()
| dh ->
Fun.protect
~finally:(fun () ->
try Unix.closedir dh with Unix.Unix_error _ -> ())
(fun () ->
try
while not !truncated do
let name = Unix.readdir dh in
if not (String.equal name "."
|| String.equal name ".."
|| is_pruned_workspace_subdir ~store name)
then
if !visited >= max_walk_entries_per_store
then truncated := true
else go ~depth:(depth + 1) (Filename.concat path name)
done
with End_of_file -> ()))
| Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> ()))
in
go ~depth:0 root;
{ bytes = !bytes; files = !files; visited = !visited; truncated = !truncated }
;;

let ttl_for_walk ~store (w : walk_totals) =
if w.truncated || String.equal store "playground"
then store_walk_heavy_interval_sec
else if w.visited >= medium_store_entry_threshold
then store_walk_medium_interval_sec
else store_walk_small_interval_sec
;;

let is_existing_dir path =
match (Unix.LargeFile.lstat path : Unix.LargeFile.stats) with
| { st_kind = Unix.S_DIR; _ } -> true
| { st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ } ->
false
| exception (Unix.Unix_error _ | Sys_error _) -> false
;;

let store_samples ~masc_root () =
let now = Unix.gettimeofday () in
let stale_stores =
Stdlib.Mutex.protect store_cache_mu (fun () ->
List.filter
(fun store ->
let key = Filename.concat masc_root store in
match Hashtbl.find_opt per_store_cache key with
| Some entry when now < entry.expires_at -> false
| Some _ | None -> true)
watched_store_dirs)
in
(match stale_stores with
| [] -> ()
| _ :: _ ->
let refreshed =
Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
List.map
(fun store ->
let dir = Filename.concat masc_root store in
if is_existing_dir dir
then (
let w = walk_dir_totals ~store dir in
let ttl = ttl_for_walk ~store w in
let s =
[ gauge ~labels:[ "store", store ] Otel_metric_store.metric_store_bytes w.bytes
; gauge
~labels:[ "store", store ]
Otel_metric_store.metric_store_files
(Float.of_int w.files)
]
in
dir, { expires_at = now +. ttl; samples = s })
else dir, { expires_at = now +. store_walk_small_interval_sec; samples = [] })
stale_stores)
in
Stdlib.Mutex.protect store_cache_mu (fun () ->
List.iter (fun (key, entry) -> Hashtbl.replace per_store_cache key entry) refreshed));
Stdlib.Mutex.protect store_cache_mu (fun () ->
List.concat_map
(fun store ->
let key = Filename.concat masc_root store in
match Hashtbl.find_opt per_store_cache key with
| Some entry -> entry.samples
| None -> [])
watched_store_dirs)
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
        counter_labeled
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
         ; counter_labeled ~labels Otel_metric_store.metric_bus_subscriber_dropped (Float.of_int dropped)
         ])
       by_contract
;;

let bus_samples () =
  List.concat
    [ (match Event_bus_slots.get_masc () with
       | Some bus -> bus_samples_of ~bus_label:"masc_domain" bus
       | None -> [])
    ; (match Event_bus_slots.get_keeper () with
       | Some bus -> bus_samples_of ~bus_label:"agent_core_runtime" bus
       | None -> [])
    ]
;;

let pool_samples () =
  match Pool_metrics.current_snapshot () with
  | None -> []
  | Some s ->
    [ gauge Otel_metric_store.metric_pool_idle (Float.of_int s.Masc_http_client.Pool.total_idle)
    ; gauge Otel_metric_store.metric_pool_inflight (Float.of_int s.Masc_http_client.Pool.total_inflight)
    ; counter Otel_metric_store.metric_pool_reuse (Float.of_int s.Masc_http_client.Pool.reuse_count_total)
    ; counter Otel_metric_store.metric_pool_evict (Float.of_int s.Masc_http_client.Pool.evict_count_total)
    ; counter
        Otel_metric_store.metric_pool_evict_failure
        (Float.of_int s.Masc_http_client.Pool.evict_failure_count_total)
    ; counter Otel_metric_store.metric_pool_create (Float.of_int s.Masc_http_client.Pool.create_count_total)
    ]
;;

let samples ~masc_root () =
  List.concat
    [ [ counter Otel_metric_store.metric_console_sink_dropped (Float.of_int (Console_sink.dropped_count ()))
      ; gauge Otel_metric_store.metric_console_sink_queue_depth (Float.of_int (Console_sink.queue_depth ()))
      ; gauge
          Otel_metric_store.metric_transition_audit_queue_depth
          (Float.of_int (Keeper_transition_audit.queue_depth ()))
      ]
    ; fd_samples ()
    ; bus_samples ()
    ; pool_samples ()
    ; store_samples ~masc_root ()
    ]
;;

(* masc#29023: these samples used to reach the world only through the
   OTLP export tick, and that tick fires only when a collector backend
   is installed — with no collector every surface above computed
   nothing. Sampling is now decoupled from export: the store writer
   lands the values in Otel_metric_store cells (read back by the
   dashboard runtime-observables endpoint), and the store's own registered
   OTLP source exports those cells when a collector exists — one
   writer, one exporter, no duplicate series. Cumulative readings land
   via [set_gauge] exactly like the GC sampler's
   monotonic-by-construction gauges. *)
let write_samples_to_store ~masc_root () =
  let samples = samples ~masc_root () in
  List.iter
    (fun { Otel_metrics.name; value; labels; kind = _ } ->
       Otel_metric_store_core.set_gauge name ~labels value)
    samples;
  (* NDT-OK: the wall-clock read is the datum itself — a freshness stamp
     cell for the read surface; no deterministic branch consumes it. *)
  let stamped_at = Unix.gettimeofday () in
  Otel_metric_store_core.set_gauge
    Otel_metric_store.metric_runtime_observables_last_write_unixtime
    stamped_at;
  Dashboard_observation_commit.process_written `Runtime_observables;
  List.length samples
;;

let registered = Atomic.make false
let registration_mu = Stdlib.Mutex.create ()

let register_once ~masc_root () =
  if not (Atomic.get registered)
  then
    Stdlib.Mutex.protect registration_mu (fun () ->
      if not (Atomic.get registered)
      then (
        (* One synchronous write keeps the property: every
           sample is present from process start, absence never reads as
           zero. *)
        (* fire-and-forget: the count only serves callers that log it *)
        ignore (write_samples_to_store ~masc_root () : int);
        Atomic.set registered true))
;;

(* One refresh per half minute keeps queue-depth and byte-size surfaces
   near-live while the directory walks stay amortized behind their own
   per-store intervals (60s / 300s / 900s). *)
let store_writer_interval_s = 30.0

let start_store_writer ~sw ~clock ~masc_root () =
  register_once ~masc_root ();
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec loop () =
      Eio.Time.sleep clock store_writer_interval_s;
      (* Named per iteration so a tracer attached later still sees it. *)
      Eio.Switch.run ~name:"otel-store-writer" (fun _ ->
        (* fire-and-forget: the count only serves callers that log it *)
        ignore (write_samples_to_store ~masc_root () : int));
      loop ()
    in
    loop ())
;;

module For_testing = struct
  let samples = samples
  let write_samples_to_store = write_samples_to_store
  let reset_store_cache () =
    Stdlib.Mutex.protect store_cache_mu (fun () ->
      Hashtbl.clear per_store_cache;
      Hashtbl.clear blob_shard_cache)
end
