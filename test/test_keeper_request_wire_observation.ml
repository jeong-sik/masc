(** The admitted request-body size is recorded per keeper.

    These tests pin that a record keeps the exact [body_bytes] AGENT_CORE
    reports after provider-specific serialization, attributes it to the right
    keeper and runtime, and emits byte-scale histogram buckets. Typed body-size
    refusals are projected separately at the provider-attempt result
    boundary. *)

open Alcotest

module Observation = Masc.Keeper_request_wire_observation

let metric_name = Keeper_metrics.to_string Observation.metric

type metric_series =
  { keeper_name : string
  ; runtime_id : string
  }

let observe series body_bytes =
  Observation.record
    ~keeper_name:series.keeper_name
    ~runtime_id:series.runtime_id
    ~body_bytes
;;

(* [observe_histogram] accumulates the observed sum under the bare metric key
   and the observation count under [name ^ "_count"]. *)
let labels series =
  [ "keeper", series.keeper_name
  ; "runtime_id", series.runtime_id
  ]
;;

let recorded series =
  Otel_metric_store_core.metric_value_or_zero
    metric_name
    ~labels:(labels series)
    ()
;;

let observation_count series =
  Otel_metric_store_core.metric_value_or_zero
    (metric_name ^ "_count")
    ~labels:(labels series)
    ()
;;

let test_records_admitted_bytes_for_the_keeper () =
  let series =
    { keeper_name = "wire-observation-alpha"
    ; runtime_id = "wire-runtime-alpha"
    }
  in
  let before = recorded series in
  observe series 524_288;
  check
    (float 0.5)
    "the exact admitted byte count is recorded"
    (before +. 524_288.)
    (recorded series);
  observe series 1_730_708;
  check
    (float 0.5)
    "observations accumulate"
    (before +. 524_288. +. 1_730_708.)
    (recorded series);
  check
    (float 0.5)
    "both observations are counted"
    2.
    (observation_count series)
;;

let test_attributes_bytes_to_the_observing_keeper () =
  let alpha =
    { keeper_name = "wire-observation-attribution-alpha"
    ; runtime_id = "wire-runtime-attribution"
    }
  in
  let beta =
    { alpha with keeper_name = "wire-observation-attribution-beta" }
  in
  let beta_before = recorded beta in
  observe alpha 262_144;
  check
    (float 0.5)
    "another keeper's histogram is untouched"
    beta_before
    (recorded beta)
;;

let test_separates_runtimes_for_the_same_keeper () =
  let alpha =
    { keeper_name = "wire-observation-runtime-attribution"
    ; runtime_id = "wire-runtime-attribution-alpha"
    }
  in
  let beta = { alpha with runtime_id = "wire-runtime-attribution-beta" } in
  let alpha_before = recorded alpha in
  let beta_before = recorded beta in
  observe alpha 262_144;
  check
    (float 0.5)
    "the observing runtime receives the exact byte count"
    (alpha_before +. 262_144.)
    (recorded alpha);
  check
    (float 0.5)
    "another runtime's histogram is untouched"
    beta_before
    (recorded beta)
;;

let test_records_byte_scale_histogram_buckets () =
  let series =
    { keeper_name = "wire-observation-buckets"
    ; runtime_id = "wire-runtime-buckets"
    }
  in
  let bucket le =
    Otel_metric_store_core.metric_value_or_zero
      (metric_name ^ "_bucket")
      ~labels:(("le", le) :: labels series)
      ()
  in
  let before_524288 = bucket "524288" in
  let before_1048576 = bucket "1048576" in
  let before_rounded_1048576 = bucket "1.04858e+06" in
  let before_inf = bucket "+Inf" in
  observe series 1_048_576;
  check
    (float 0.5)
    "smaller bucket excludes observation"
    before_524288
    (bucket "524288");
  check
    (float 0.5)
    "exact MiB bucket includes observation"
    (before_1048576 +. 1.)
    (bucket "1048576");
  check
    (float 0.5)
    "rounded MiB label is not emitted"
    before_rounded_1048576
    (bucket "1.04858e+06");
  check
    (float 0.5)
    "+Inf bucket includes observation"
    (before_inf +. 1.)
    (bucket "+Inf")
;;

let test_metric_name_is_stable () =
  check
    string
    "dashboards and alerts key off this name"
    "masc_keeper_runtime_request_wire_bytes"
    metric_name
;;

let () =
  run
    "keeper request wire observation"
    [ ( "admitted bytes"
      , [ test_case
            "records the admitted byte count"
            `Quick
            test_records_admitted_bytes_for_the_keeper
        ; test_case
            "attributes bytes to the observing keeper"
            `Quick
            test_attributes_bytes_to_the_observing_keeper
        ; test_case
            "separates runtimes for the same keeper"
            `Quick
            test_separates_runtimes_for_the_same_keeper
        ; test_case
            "records byte-scale histogram buckets"
            `Quick
            test_records_byte_scale_histogram_buckets
        ; test_case "metric name is stable" `Quick test_metric_name_is_stable
        ] )
    ]
;;
