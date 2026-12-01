(** Runtime counters and store observations at
    [/api/v1/dashboard/runtime-observables]. *)

let served_metric_names =
  [ Otel_metric_store.metric_console_sink_dropped
  ; Otel_metric_store.metric_console_sink_queue_depth
  ; Otel_metric_store.metric_transition_audit_queue_depth
  ; Otel_metric_store.metric_fd_open
  ; Otel_metric_store.metric_fd_limit
  ; Otel_metric_store.metric_fd_active_operations
  ; Otel_metric_store.metric_fd_resource_errors
  ; Otel_metric_store.metric_bus_subscribers
  ; Otel_metric_store.metric_bus_subscriber_depth
  ; Otel_metric_store.metric_bus_subscriber_dropped
  ; Otel_metric_store.metric_agent_core_bus_capacity
  ; Otel_metric_store.metric_pool_idle
  ; Otel_metric_store.metric_pool_inflight
  ; Otel_metric_store.metric_pool_reuse
  ; Otel_metric_store.metric_pool_evict
  ; Otel_metric_store.metric_pool_evict_failure
  ; Otel_metric_store.metric_pool_create
  ; Otel_metric_store.metric_runtime_observables_last_write_unixtime
  ]
;;

let served_metric_name_set : (string, unit) Hashtbl.t =
  let tbl = Hashtbl.create 32 in
  List.iter (fun name -> Hashtbl.replace tbl name ()) served_metric_names;
  tbl
;;

let index_metrics (metrics : Otel_metric_store.metric list) =
  let tbl : (string, Otel_metric_store.metric list) Hashtbl.t = Hashtbl.create 32 in
  List.iter
    (fun (m : Otel_metric_store.metric) ->
       if Hashtbl.mem served_metric_name_set m.name then
         let prev = Option.value ~default:[] (Hashtbl.find_opt tbl m.name) in
         Hashtbl.replace tbl m.name (m :: prev))
    metrics;
  tbl
;;

let rows by_name name =
  match Hashtbl.find_opt by_name name with
  | Some xs -> xs
  | None -> []
;;

let label (m : Otel_metric_store.metric) key = List.assoc_opt key m.labels

let unlabeled_value by_name name =
  List.find_map
    (fun (m : Otel_metric_store.metric) ->
       if m.labels = [] then Some m.value else None)
    (rows by_name name)
;;

(* Cells absent from the store (a process that never ran the writer) render
   as [null]: absence must stay distinguishable from a written zero. *)
let opt_int = function
  | Some v -> `Int (int_of_float v)
  | None -> `Null
;;

let console_sink_json metrics =
  `Assoc
    [ ( "queue_depth"
      , opt_int
          (unlabeled_value metrics Otel_metric_store.metric_console_sink_queue_depth) )
    ; ( "dropped_total"
      , opt_int (unlabeled_value metrics Otel_metric_store.metric_console_sink_dropped)
      )
    ]
;;

let transition_audit_json metrics =
  `Assoc
    [ ( "queue_depth"
      , opt_int
          (unlabeled_value
             metrics
             Otel_metric_store.metric_transition_audit_queue_depth) )
    ]
;;

let fd_json metrics =
  let active =
    rows metrics Otel_metric_store.metric_fd_active_operations
    |> List.filter_map (fun (m : Otel_metric_store.metric) ->
      match label m "kind" with
      | Some kind -> Some (kind, m.value)
      | None -> None)
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
    |> List.map (fun (kind, count) ->
      `Assoc [ "kind", `String kind; "count", `Int (int_of_float count) ])
  in
  let errors =
    rows metrics Otel_metric_store.metric_fd_resource_errors
    |> List.filter_map (fun (m : Otel_metric_store.metric) ->
      match label m "kind", label m "error" with
      | Some kind, Some error -> Some (kind, error, m.value)
      | _ -> None)
    |> List.sort (fun (ka, ea, _) (kb, eb, _) ->
      match String.compare ka kb with
      | 0 -> String.compare ea eb
      | c -> c)
    |> List.map (fun (kind, error, count) ->
      `Assoc
        [ "kind", `String kind
        ; "error", `String error
        ; "count", `Int (int_of_float count)
        ])
  in
  `Assoc
    [ "open", opt_int (unlabeled_value metrics Otel_metric_store.metric_fd_open)
    ; "limit", opt_int (unlabeled_value metrics Otel_metric_store.metric_fd_limit)
    ; "active_operations", `List active
    ; "resource_errors", `List errors
    ]
;;

let stores_json observations =
  let open Otel_runtime_observables in
  let bytes_json bytes =
    if Z.fits_int bytes then `Int (Z.to_int bytes) else `Intlit (Z.to_string bytes)
  in
  let row { store; observed_at; read } =
    let fields =
      match read with
      | Complete { bytes; files } ->
        [ "bytes", bytes_json bytes; "files", `Int files ]
      | Partial ({ bytes; files }, reasons) ->
        [ "observed_bytes", bytes_json bytes
        ; "observed_files", `Int files
        ; "reasons", `List (List.map (fun r -> `String (partial_reason_name r)) reasons)
        ]
      | Missing -> []
      | Unavailable reason -> [ "reason", `String (unavailable_reason_name reason) ]
    in
    `Assoc
      ([ "store", `String store
       ; "observed_at", `Float observed_at
       ; "status", `String (store_status read)
       ] @ fields)
  in
  `List
    (observations
     |> List.sort (fun a b -> String.compare a.store b.store)
     |> List.map row)
;;

let event_bus_json metrics =
  let compare_label_pair (k1, v1) (k2, v2) =
    let c = String.compare k1 k2 in
    if c <> 0 then c else String.compare v1 v2
  in
  let canon (m : Otel_metric_store.metric) =
    List.sort compare_label_pair m.labels
  in
  let find_by_labels rows_ canon_labels =
    List.find_map
      (fun (m : Otel_metric_store.metric) ->
         if List.equal (fun (k1, v1) (k2, v2) -> String.equal k1 k2 && String.equal v1 v2)
              (canon m) canon_labels
         then Some m.value
         else None)
      rows_
  in
  let depth_rows = rows metrics Otel_metric_store.metric_bus_subscriber_depth in
  let dropped_rows = rows metrics Otel_metric_store.metric_bus_subscriber_dropped in
  let capacity_rows = rows metrics Otel_metric_store.metric_agent_core_bus_capacity in
  rows metrics Otel_metric_store.metric_bus_subscribers
  |> List.filter_map (fun (m : Otel_metric_store.metric) ->
    match label m "bus" with
    | Some bus -> Some (bus, m.value)
    | None -> None)
  |> List.sort (fun (a, _) (b, _) -> String.compare a b)
  |> List.map (fun (bus, subscribers) ->
    let contracts =
      depth_rows
      |> List.filter (fun m -> label m "bus" = Some bus)
      |> List.sort (fun a b -> List.compare compare_label_pair (canon a) (canon b))
      |> List.map (fun (m : Otel_metric_store.metric) ->
        let canon_labels = canon m in
        (* The producer encodes an absent subscription purpose as
           "unspecified" (bus_samples_of); mirroring that encoding is a
           projection of the producer's own default, not a guess on
           unknown input. sound-partial: allow *)
        let purpose = Option.value (label m "purpose") ~default:"unspecified" in
        let overflow = Option.value (label m "overflow") ~default:"unspecified" in
        `Assoc
          [ "purpose", `String purpose
          ; ( "capacity"
            , match Option.bind (label m "capacity") int_of_string_opt with
              | Some capacity -> `Int capacity
              | None -> `Null )
          ; "overflow", `String overflow
          ; "depth", `Int (int_of_float m.value)
          ; "dropped_total", opt_int (find_by_labels dropped_rows canon_labels)
          ; "capacity_total", opt_int (find_by_labels capacity_rows canon_labels)
          ])
    in
    `Assoc
      [ "bus", `String bus
      ; "subscribers", `Int (int_of_float subscribers)
      ; "contracts", `List contracts
      ])
  |> fun entries -> `List entries
;;

let pool_json metrics =
  let v name = opt_int (unlabeled_value metrics name) in
  `Assoc
    [ "idle", v Otel_metric_store.metric_pool_idle
    ; "inflight", v Otel_metric_store.metric_pool_inflight
    ; "reuse_total", v Otel_metric_store.metric_pool_reuse
    ; "evict_total", v Otel_metric_store.metric_pool_evict
    ; "evict_failure_total", v Otel_metric_store.metric_pool_evict_failure
    ; "create_total", v Otel_metric_store.metric_pool_create
    ]
;;

let runtime_observables_json ~observations =
  let metrics = index_metrics (Otel_metric_store.snapshot ()) in
  let last_write =
    unlabeled_value
      metrics
      Otel_metric_store.metric_runtime_observables_last_write_unixtime
  in
  let last_write_json, age_json =
    (* NDT-OK: wall-clock feeds only the presented age of the freshness
       stamp; no deterministic branch depends on the value. *)
    let now = Unix.gettimeofday () in
    match last_write with
    | Some t -> `Float t, `Float (Float.max 0.0 (now -. t))
    | None -> `Null, `Null
  in
  `Assoc
    [ "last_write_unixtime", last_write_json
    ; "age_seconds", age_json
    ; "console_sink", console_sink_json metrics
    ; "transition_audit", transition_audit_json metrics
    ; "fd", fd_json metrics
    ; "stores", stores_json observations
    ; "event_bus", event_bus_json metrics
    ; "pool", pool_json metrics
    ]
;;

let runtime_observables_http_json () =
  runtime_observables_json ~observations:(Otel_runtime_observables.store_observations ())
;;

type cached_observables_http =
  { last_write : float option
  ; observations : Otel_runtime_observables.store_observation list
  ; built_at : float
  ; prepared : Server_cached_read_http.prepared_http
  }

let observables_http_cache_mu = Stdlib.Mutex.create ()
let observables_http_cache : cached_observables_http option ref = ref None
let observables_http_cache_ttl_s = 1.0

let runtime_observables_http_prepared () =
  let observations = Otel_runtime_observables.store_observations () in
  let last_write =
    Otel_metric_store.get_metric_value
      Otel_metric_store.metric_runtime_observables_last_write_unixtime
      ~labels:[]
      ()
  in
  let now = Unix.gettimeofday () in
  let hit =
    Stdlib.Mutex.protect observables_http_cache_mu (fun () ->
      match !observables_http_cache with
      | Some cached
        when cached.observations == observations
             && Option.equal Float.equal cached.last_write last_write
             && now -. cached.built_at >= 0.0
             && now -. cached.built_at < observables_http_cache_ttl_s ->
        Some cached.prepared
      | Some _ | None -> None)
  in
  match hit with
  | Some prepared -> prepared
  | None ->
    let json = runtime_observables_json ~observations in
    let prepared = Server_cached_read_http.prepare_json json in
    Stdlib.Mutex.protect observables_http_cache_mu (fun () ->
      observables_http_cache :=
        Some { last_write; observations; built_at = now; prepared });
    prepared
;;
