module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module String_map = Map.Make (String)

let metric_names : string list =
  [ Otel_metric_store.metric_provider_diag_delivery_failures
  ; Otel_metric_store.metric_console_sink_dropped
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

type runtime_console_sink_metrics = {
  cs_queue_depth : int option;
  cs_dropped_total : int option;
}

type runtime_transition_audit_metrics = {
  ta_queue_depth : int option;
}

type runtime_fd_operation_count = {
  fd_op_kind : string;
  fd_op_count : int;
}

type runtime_fd_resource_error_count = {
  fd_err_kind : string;
  fd_err_error : string;
  fd_err_count : int;
}

type runtime_fd_metrics = {
  fd_open : int option;
  fd_limit : int option;
  fd_active_operations : runtime_fd_operation_count list;
  fd_resource_errors : runtime_fd_resource_error_count list;
}

type runtime_event_bus_contract = {
  ebc_purpose : string;
  ebc_capacity : int option;
  ebc_overflow : string;
  ebc_depth : int;
  ebc_dropped_total : int option;
  ebc_capacity_total : int option;
}

type runtime_event_bus_metrics = {
  eb_bus : string;
  eb_subscribers : int;
  eb_contracts : runtime_event_bus_contract list;
}

type runtime_pool_metrics = {
  pool_idle : int option;
  pool_inflight : int option;
  pool_reuse_total : int option;
  pool_evict_total : int option;
  pool_evict_failure_total : int option;
  pool_create_total : int option;
}

type snapshot = {
  ro_last_write_unixtime : float option;
  ro_age_seconds : float option;
  ro_provider_diagnostic_failures_total : string option;
  ro_console_sink : runtime_console_sink_metrics;
  ro_transition_audit : runtime_transition_audit_metrics;
  ro_fd : runtime_fd_metrics;
  ro_stores : Otel_runtime_observables.store_observation list;
  ro_event_bus : runtime_event_bus_metrics list;
  ro_pool : runtime_pool_metrics;
}

let metric_label (m : Otel_metric_store.metric) key = List.assoc_opt key m.labels

let count = function
  | Some n when Float.is_finite n && Float.is_integer n && n >= 0. -> Some n
  | Some _ | None -> None

(* Nullable GraphQL Int fields cannot transport larger counts. New
   process-lifetime totals use decimal text, as store byte counts do. *)
let opt_int value =
  match count value with
  | Some n when n <= Int32.to_float Int32.max_int -> Some (int_of_float n)
  | Some _ | None -> None

let decimal_count value =
  Option.map (fun n -> if n = 0. then "0" else Printf.sprintf "%.0f" n) (count value)


let compare_label_pair (k1, v1) (k2, v2) =
  match String.compare k1 k2 with
  | 0 -> String.compare v1 v2
  | order -> order

module Contract_key = struct
  type t = Otel_metric_store.label list
  let compare = List.compare compare_label_pair
end

module Contract_map = Map.Make (Contract_key)

let canonical (m : Otel_metric_store.metric) = List.sort compare_label_pair m.labels

(* Compare the complete set of labels. Two subscriptions can have the same
   bus and purpose but different capacities, overflow policies or other labels.
   Reverse once so the first matching row still wins on repeated keys. *)
let values_by_contract metrics =
  List.fold_left
    (fun acc m -> Contract_map.add (canonical m) m.value acc)
    Contract_map.empty (List.rev metrics)

let add_row key row map =
  String_map.update key
    (function None -> Some [ row ] | Some rows -> Some (row :: rows))
    map

let lookup map key = Option.value ~default:[] (String_map.find_opt key map)

let event_bus_metrics rows =
  let values name = values_by_contract (rows name) in
  let dropped = values Otel_metric_store.metric_bus_subscriber_dropped in
  let capacity = values Otel_metric_store.metric_agent_core_bus_capacity in
  let depths =
    List.fold_left
      (fun acc m ->
        match metric_label m "bus" with
        | None -> acc
        | Some bus -> add_row bus (canonical m, m) acc)
      String_map.empty (List.rev (rows Otel_metric_store.metric_bus_subscriber_depth))
  in
  let contract (labels, m) =
    (* The producer [bus_samples_of] uses "unspecified" for a missing purpose. *)
    {
      ebc_purpose = Option.value (metric_label m "purpose") ~default:"unspecified";
      ebc_capacity = Option.bind (metric_label m "capacity") int_of_string_opt;
      ebc_overflow = Option.value (metric_label m "overflow") ~default:"unspecified";
      ebc_depth = int_of_float m.value;
      ebc_dropped_total = opt_int (Contract_map.find_opt labels dropped);
      ebc_capacity_total = opt_int (Contract_map.find_opt labels capacity);
    }
  in
  rows Otel_metric_store.metric_bus_subscribers
  |> List.filter_map (fun (m : Otel_metric_store.metric) ->
         Option.map (fun bus -> bus, m.value) (metric_label m "bus"))
  |> List.sort (fun (a, _) (b, _) -> String.compare a b)
  |> List.map (fun (bus, subscribers) ->
         let contracts =
           lookup depths bus
           |> List.stable_sort (fun (a, _) (b, _) -> Contract_key.compare a b)
           |> List.map contract
         in
         { eb_bus = bus; eb_subscribers = int_of_float subscribers; eb_contracts = contracts })

let fd_metrics rows unlabeled_value =
  let fd_active_operations =
    rows Otel_metric_store.metric_fd_active_operations
    |> List.filter_map (fun (m : Otel_metric_store.metric) ->
           match metric_label m "kind" with
           | Some kind -> Some (kind, m.value)
           | None -> None)
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
    |> List.map (fun (kind, count) ->
           { fd_op_kind = kind; fd_op_count = int_of_float count })
  in
  let fd_resource_errors =
    rows Otel_metric_store.metric_fd_resource_errors
    |> List.filter_map (fun (m : Otel_metric_store.metric) ->
           match metric_label m "kind", metric_label m "error" with
           | Some kind, Some error -> Some (kind, error, m.value)
           | Some _, None | None, Some _ | None, None -> None)
    |> List.sort (fun (ka, ea, _) (kb, eb, _) ->
           match String.compare ka kb with
           | 0 -> String.compare ea eb
           | c -> c)
    |> List.map (fun (kind, error, count) ->
           {
             fd_err_kind = kind;
             fd_err_error = error;
             fd_err_count = int_of_float count;
           })
  in
  {
    fd_open = opt_int (unlabeled_value Otel_metric_store.metric_fd_open);
    fd_limit = opt_int (unlabeled_value Otel_metric_store.metric_fd_limit);
    fd_active_operations;
    fd_resource_errors;
  }

let project ~now ~stores metrics =
  let by_name =
    List.fold_left
      (fun acc (m : Otel_metric_store.metric) -> add_row m.name m acc)
      String_map.empty metrics
  in
  let rows = lookup by_name in
  let unlabeled_value name =
    List.find_map
      (fun (m : Otel_metric_store.metric) ->
        match m.labels with
        | [] -> Some m.value
        | _ :: _ -> None)
      (rows name)
  in
  (* Absent store cells stay None (GraphQL null), distinct from a written 0. *)
  let last_write =
    unlabeled_value
      Otel_metric_store.metric_runtime_observables_last_write_unixtime
  in
  let age_seconds =
    Option.map (fun t -> Float.max 0.0 (now -. t)) last_write
  in
  let ro_console_sink =
    {
      cs_queue_depth =
        opt_int (unlabeled_value Otel_metric_store.metric_console_sink_queue_depth);
      cs_dropped_total =
        opt_int (unlabeled_value Otel_metric_store.metric_console_sink_dropped);
    }
  in
  let ro_transition_audit =
    {
      ta_queue_depth =
        opt_int
          (unlabeled_value Otel_metric_store.metric_transition_audit_queue_depth);
    }
  in
  let ro_stores =
    stores
    |> List.sort
         (fun (a : Otel_runtime_observables.store_observation)
              (b : Otel_runtime_observables.store_observation) ->
           String.compare a.store b.store)
  in
  let pool_val name = opt_int (unlabeled_value name) in
  let ro_pool =
    {
      pool_idle = pool_val Otel_metric_store.metric_pool_idle;
      pool_inflight = pool_val Otel_metric_store.metric_pool_inflight;
      pool_reuse_total = pool_val Otel_metric_store.metric_pool_reuse;
      pool_evict_total = pool_val Otel_metric_store.metric_pool_evict;
      pool_evict_failure_total =
        pool_val Otel_metric_store.metric_pool_evict_failure;
      pool_create_total = pool_val Otel_metric_store.metric_pool_create;
    }
  in
  {
    ro_last_write_unixtime = last_write;
    ro_age_seconds = age_seconds;
    ro_provider_diagnostic_failures_total =
      decimal_count (unlabeled_value Otel_metric_store.metric_provider_diag_delivery_failures);
    ro_console_sink;
    ro_transition_audit;
    ro_fd = fd_metrics rows unlabeled_value;
    ro_stores;
    ro_event_bus = event_bus_metrics rows;
    ro_pool;
  }

type runtime_store_partial_reason =
  | Rspr_depth_limit
  | Rspr_entry_limit
  | Rspr_scan_read_failed
[@@deriving enumerate]

let runtime_store_partial_reason_of = function
  | Otel_runtime_observables.Depth_limit -> Rspr_depth_limit
  | Otel_runtime_observables.Entry_limit -> Rspr_entry_limit
  | Otel_runtime_observables.Scan_read_failed -> Rspr_scan_read_failed

let runtime_store_partial_reason_name = function
  | Rspr_depth_limit -> "DEPTH_LIMIT"
  | Rspr_entry_limit -> "ENTRY_LIMIT"
  | Rspr_scan_read_failed -> "SCAN_READ_FAILED"

type runtime_store_unavailable_reason =
  | Rsur_not_a_directory
  | Rsur_root_read_failed
[@@deriving enumerate]

let runtime_store_unavailable_reason_of = function
  | Otel_runtime_observables.Not_a_directory -> Rsur_not_a_directory
  | Otel_runtime_observables.Root_read_failed -> Rsur_root_read_failed

let runtime_store_unavailable_reason_name = function
  | Rsur_not_a_directory -> "NOT_A_DIRECTORY"
  | Rsur_root_read_failed -> "ROOT_READ_FAILED"

let runtime_console_sink_metrics_typ () =
  Schema.obj "RuntimeConsoleSinkMetrics"
    ~fields:
      [ Schema.field "queueDepth"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (m : runtime_console_sink_metrics) -> m.cs_queue_depth)
      ; Schema.field "droppedTotal"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (m : runtime_console_sink_metrics) ->
            m.cs_dropped_total)
      ]

let runtime_transition_audit_metrics_typ () =
  Schema.obj "RuntimeTransitionAuditMetrics"
    ~fields:
      [ Schema.field "queueDepth"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (m : runtime_transition_audit_metrics) ->
            m.ta_queue_depth)
      ]

let runtime_fd_metrics_typ () =
  let runtime_fd_operation_count_typ =
    Schema.obj "RuntimeFdOperationCount"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (op : runtime_fd_operation_count) -> op.fd_op_kind)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (op : runtime_fd_operation_count) -> op.fd_op_count)
        ]
  in
  let runtime_fd_resource_error_count_typ =
    Schema.obj "RuntimeFdResourceErrorCount"
      ~fields:
        [ Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : runtime_fd_resource_error_count) -> e.fd_err_kind)
        ; Schema.field "error"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : runtime_fd_resource_error_count) ->
              e.fd_err_error)
        ; Schema.field "count"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (e : runtime_fd_resource_error_count) ->
              e.fd_err_count)
        ]
  in
  Schema.obj "RuntimeFdMetrics"
    ~fields:
      [ Schema.field "open"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (m : runtime_fd_metrics) -> m.fd_open)
      ; Schema.field "limit"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (m : runtime_fd_metrics) -> m.fd_limit)
      ; Schema.field "activeOperations"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_fd_operation_count_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (m : runtime_fd_metrics) -> m.fd_active_operations)
      ; Schema.field "resourceErrors"
          ~typ:
            (Schema.non_null
               (Schema.list
                  (Schema.non_null runtime_fd_resource_error_count_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (m : runtime_fd_metrics) -> m.fd_resource_errors)
      ]

let runtime_store_observation_typ () =
  let runtime_store_partial_reason_typ =
    Schema.enum "RuntimeStorePartialReason"
      ~values:
        (List.map
           (fun v ->
             Schema.enum_value (runtime_store_partial_reason_name v) ~value:v)
           all_of_runtime_store_partial_reason)
  in
  let runtime_store_unavailable_reason_typ =
    Schema.enum "RuntimeStoreUnavailableReason"
      ~values:
        (List.map
           (fun v ->
             Schema.enum_value (runtime_store_unavailable_reason_name v) ~value:v)
           all_of_runtime_store_unavailable_reason)
  in
  let runtime_store_complete_typ =
    Schema.obj "RuntimeStoreComplete"
      ~fields:
        [ Schema.field "bytes"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (totals : Otel_runtime_observables.store_totals) ->
              Z.to_string totals.bytes)
        ; Schema.field "files"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (totals : Otel_runtime_observables.store_totals) ->
              totals.files)
        ]
  in
  let runtime_store_partial_typ =
    Schema.obj "RuntimeStorePartial"
      ~fields:
        [ Schema.field "observedBytes"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _
                ((totals : Otel_runtime_observables.store_totals), _reasons) ->
              Z.to_string totals.bytes)
        ; Schema.field "observedFiles"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _
                ((totals : Otel_runtime_observables.store_totals), _reasons) ->
              totals.files)
        ; Schema.field "reasons"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null runtime_store_partial_reason_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (_totals, reasons) -> reasons)
        ]
  in
  let runtime_store_missing_typ =
    Schema.obj "RuntimeStoreMissing"
      ~fields:
        [ Schema.field "missing"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let runtime_store_unavailable_typ =
    Schema.obj "RuntimeStoreUnavailable"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null runtime_store_unavailable_reason_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : runtime_store_unavailable_reason) -> reason)
        ]
  in
  let runtime_store_read_typ :
      (_, [ `RuntimeStoreRead ]) Schema.abstract_typ =
    Schema.union "RuntimeStoreRead"
  in
  let store_read_as_complete =
    Schema.add_type runtime_store_read_typ runtime_store_complete_typ
  in
  let store_read_as_missing =
    Schema.add_type runtime_store_read_typ runtime_store_missing_typ
  in
  let store_read_as_partial =
    Schema.add_type runtime_store_read_typ runtime_store_partial_typ
  in
  let store_read_as_unavailable =
    Schema.add_type runtime_store_read_typ runtime_store_unavailable_typ
  in
  Schema.obj "RuntimeStoreObservation"
    ~fields:
      [ Schema.field "store"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (obs : Otel_runtime_observables.store_observation) ->
            obs.store)
      ; Schema.field "observedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (obs : Otel_runtime_observables.store_observation) ->
            obs.observed_at)
      ; Schema.field "read"
          ~typ:(Schema.non_null runtime_store_read_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (obs : Otel_runtime_observables.store_observation) ->
            match obs.read with
            | Otel_runtime_observables.Complete totals ->
                store_read_as_complete totals
            | Otel_runtime_observables.Partial (totals, reasons) ->
                store_read_as_partial
                  (totals, List.map runtime_store_partial_reason_of reasons)
            | Otel_runtime_observables.Missing -> store_read_as_missing ()
            | Otel_runtime_observables.Unavailable reason ->
                store_read_as_unavailable
                  (runtime_store_unavailable_reason_of reason))
      ]

let runtime_event_bus_metrics_typ () =
  let runtime_event_bus_contract_typ =
    Schema.obj "RuntimeEventBusContract"
      ~fields:
        [ Schema.field "purpose"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : runtime_event_bus_contract) -> c.ebc_purpose)
        ; Schema.field "capacity"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : runtime_event_bus_contract) -> c.ebc_capacity)
        ; Schema.field "overflow"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : runtime_event_bus_contract) -> c.ebc_overflow)
        ; Schema.field "depth"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : runtime_event_bus_contract) -> c.ebc_depth)
        ; Schema.field "droppedTotal"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : runtime_event_bus_contract) ->
              c.ebc_dropped_total)
        ; Schema.field "capacityTotal"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : runtime_event_bus_contract) ->
              c.ebc_capacity_total)
        ]
  in
  Schema.obj "RuntimeEventBusMetrics"
    ~fields:
      [ Schema.field "bus"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (b : runtime_event_bus_metrics) -> b.eb_bus)
      ; Schema.field "subscribers"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (b : runtime_event_bus_metrics) -> b.eb_subscribers)
      ; Schema.field "contracts"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_event_bus_contract_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (b : runtime_event_bus_metrics) -> b.eb_contracts)
      ]

let runtime_pool_metrics_typ () =
  Schema.obj "RuntimePoolMetrics"
    ~fields:
      [ Schema.field "idle"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (p : runtime_pool_metrics) -> p.pool_idle)
      ; Schema.field "inflight"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (p : runtime_pool_metrics) -> p.pool_inflight)
      ; Schema.field "reuseTotal"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (p : runtime_pool_metrics) -> p.pool_reuse_total)
      ; Schema.field "evictTotal"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (p : runtime_pool_metrics) -> p.pool_evict_total)
      ; Schema.field "evictFailureTotal"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (p : runtime_pool_metrics) ->
            p.pool_evict_failure_total)
      ; Schema.field "createTotal"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (p : runtime_pool_metrics) -> p.pool_create_total)
      ]

let make_field ~read =
  let snapshot_typ =
    Schema.obj "RuntimeObservablesSnapshot"
      ~fields:
        [ Schema.field "lastWriteUnixtime"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) ->
              s.ro_last_write_unixtime)
        ; Schema.field "ageSeconds"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) ->
              s.ro_age_seconds)
        ; Schema.field "providerDiagnosticFailuresTotal"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) ->
              s.ro_provider_diagnostic_failures_total)
        ; Schema.field "consoleSink"
            ~typ:(Schema.non_null (runtime_console_sink_metrics_typ ()))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) ->
              s.ro_console_sink)
        ; Schema.field "transitionAudit"
            ~typ:(Schema.non_null (runtime_transition_audit_metrics_typ ()))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) ->
              s.ro_transition_audit)
        ; Schema.field "fd"
            ~typ:(Schema.non_null (runtime_fd_metrics_typ ()))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ro_fd)
        ; Schema.field "stores"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null (runtime_store_observation_typ ()))))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ro_stores)
        ; Schema.field "eventBus"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null (runtime_event_bus_metrics_typ ()))))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ro_event_bus)
        ; Schema.field "pool"
            ~typ:(Schema.non_null (runtime_pool_metrics_typ ()))
            ~args:Arg.[]
            ~resolve:(fun _ (s : snapshot) -> s.ro_pool)
        ]
  in
  Schema.io_field "runtimeObservables"
    ~typ:(Schema.non_null snapshot_typ)
    ~args:Arg.[]
    ~resolve:(fun info () -> read info.Schema.ctx)
