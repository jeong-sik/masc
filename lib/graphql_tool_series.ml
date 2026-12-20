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

let stat_fields failure_classes (project : 'row -> Tool_metrics_series.stat) =
  let field name typ read =
    Schema.field name ~typ ~args:Arg.[]
      ~resolve:(fun _ row -> read (project row))
  in
  let count = Schema.non_null Schema.int in
  [ field "callCount" count (fun s -> s.call_count)
  ; field "failureCount" count (fun s -> s.failure_count)
  ; field "failureClasses" (Schema.non_null failure_classes)
      (fun s -> s.failure_classes)
  ; field "failureUnclassifiedCount" count (fun s -> s.failure_unclassified_count)
  ; field "deferredCount" count (fun s -> s.deferred_count)
  ; field "totalMs" (Schema.non_null Schema.float) (fun s -> s.total_ms)
  ; field "p50Ms" Schema.float (fun s -> s.p50_ms)
  ; field "p95Ms" Schema.float (fun s -> s.p95_ms)
  ; field "maxMs" Schema.float (fun s -> s.max_ms)
  ]

let tool_usage stat =
  Schema.obj "ToolSeriesToolUsage"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Tool_metrics_series.tool_usage) -> u.name)
      ; Schema.field "usage"
          ~typ:(Schema.non_null stat)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Tool_metrics_series.tool_usage) -> u.usage)
      ]

let bucket failure_classes =
  let start =
    Schema.field "start" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
      ~resolve:(fun _ (b : Tool_metrics_series.bucket) -> b.start)
  in
  Schema.obj "ToolSeriesBucket"
    ~fields:(start :: stat_fields failure_classes
                       (fun (b : Tool_metrics_series.bucket) -> b.summary))

let series ~bucket ~stat ~usage =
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
      ; Schema.field "topByTime"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null usage)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tool_metrics_series.t) -> s.top_by_time)
      ]

let make () =
  let classes = failure_classes () in
  let stat = Schema.obj "ToolSeriesStat" ~fields:(stat_fields classes Fun.id) in
  let series = series ~bucket:(bucket classes) ~stat ~usage:(tool_usage stat) in
  { stat; series }
