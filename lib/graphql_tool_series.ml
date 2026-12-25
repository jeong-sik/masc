module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

type 'ctx types = {
  stat : ('ctx, Tool_metrics_series.stat option) Schema.typ;
  series : ('ctx, Tool_metrics_series.t option) Schema.typ;
}

let width_name = function
  | Tool_metrics_series.Hour -> "HOUR"
  | Tool_metrics_series.Day -> "DAY"

let width_arg =
  Arg.enum "ToolSeriesWidth"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (width_name v) ~value:v)
         Tool_metrics_series.all_of_width)

let failure_classes () =
  Schema.obj "ToolSeriesFailureClasses"
    ~fields:
      [ Schema.field "dependencyUnavailable"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Tool_metrics_series.failure_class_counts) ->
            c.dependency_unavailable)
      ; Schema.field "policyRejection"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Tool_metrics_series.failure_class_counts) ->
            c.policy_rejection)
      ; Schema.field "runtimeFailure"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Tool_metrics_series.failure_class_counts) ->
            c.runtime_failure)
      ; Schema.field "workflowRejection"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Tool_metrics_series.failure_class_counts) ->
            c.workflow_rejection)
      ; Schema.field "operatorCancelled"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Tool_metrics_series.failure_class_counts) ->
            c.operator_cancelled)
      ]

let stat failure_classes =
  let field name typ read =
    Schema.field name ~typ ~args:Arg.[]
      ~resolve:(fun _ (s : Tool_metrics_series.stat) -> read s)
  in
  let count = Schema.non_null Schema.int in
  Schema.obj "ToolSeriesStat"
    ~fields:
      [ field "callCount" count (fun s -> s.call_count)
      ; field "failureCount" count (fun s -> s.failure_count)
      ; field "failureClasses" (Schema.non_null failure_classes)
          (fun s -> s.failure_classes)
      ; field "failureUnclassifiedCount" count
          (fun s -> s.failure_unclassified_count)
      ; field "deferredCount" count (fun s -> s.deferred_count)
      ; field "totalMs" (Schema.non_null Schema.float) (fun s -> s.total_ms)
      ; field "p50Ms" Schema.float (fun s -> s.p50_ms)
      ; field "p95Ms" Schema.float (fun s -> s.p95_ms)
      ; field "maxMs" Schema.float (fun s -> s.max_ms)
      ]

let bucket () =
  let field name typ read =
    Schema.field name ~typ ~args:Arg.[]
      ~resolve:(fun _ (b : Tool_metrics_series.bucket) -> read b)
  in
  let count = Schema.non_null Schema.int in
  Schema.obj "ToolSeriesBucket"
    ~fields:
      [ field "start" (Schema.non_null Schema.float) (fun b -> b.start)
      ; field "callCount" count (fun b -> b.summary.call_count)
      ; field "failureCount" count (fun b -> b.summary.failure_count)
      ; field "deferredCount" count (fun b -> b.summary.deferred_count)
      ; field "p95Ms" Schema.float (fun b -> b.summary.p95_ms)
      ]

let series ~bucket ~stat =
  Schema.obj "ToolSeries"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.t) ->
            snd (Tool_metrics_series.window_bounds s.window))
      ; Schema.field "buckets"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null bucket)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.t) -> s.buckets)
      ; Schema.field "windowSince"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.t) ->
            fst (Tool_metrics_series.window_bounds s.window))
      ; Schema.field "total"
          ~typ:(Schema.non_null stat)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.t) -> s.total)
      ]

let make () =
  let stat = stat (failure_classes ()) in
  { stat; series = series ~bucket:(bucket ()) ~stat }
