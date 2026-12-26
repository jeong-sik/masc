module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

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

let make_field ~read =
  let snapshot_typ =
    Schema.obj "RuntimeObservablesSnapshot"
      ~fields:
        [ Schema.field "stores"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null (runtime_store_observation_typ ()))))
            ~args:Arg.[]
            ~resolve:(fun _ stores ->
              List.sort
                (fun (a : Otel_runtime_observables.store_observation)
                     (b : Otel_runtime_observables.store_observation) ->
                  String.compare a.store b.store)
                stores)
        ]
  in
  Schema.io_field "runtimeObservables"
    ~typ:(Schema.non_null snapshot_typ)
    ~args:Arg.[]
    ~resolve:(fun info () -> read info.Schema.ctx)
