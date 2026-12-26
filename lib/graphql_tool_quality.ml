module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Tool_quality = Dashboard_http_tool_quality

type tool_quality_sampling_kind =
  | Tool_quality_recent_n
  | Tool_quality_window_hours

let tool_quality_sampling_kind_of = function
  | Tool_quality.Recent_n _ -> Tool_quality_recent_n
  | Tool_quality.Window_hours _ -> Tool_quality_window_hours

let tool_quality_sampling_typ =
  Schema.enum "ToolQualitySampling"
    ~values:
      [ Schema.enum_value "RECENT_N" ~value:Tool_quality_recent_n
      ; Schema.enum_value "WINDOW_HOURS" ~value:Tool_quality_window_hours
      ]

let tool_quality_rate_typ =
  Schema.obj "ToolQualityRate"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Tool_quality.Summary.rate_row) -> r.name)
      ; Schema.field "calls"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Tool_quality.Summary.rate_row) -> r.calls)
      ; Schema.field "successPct"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Tool_quality.Summary.rate_row) ->
            r.success_pct)
      ]

let tool_quality_tool_typ =
  Schema.obj "ToolQualityTool"
    ~fields:
      [ Schema.field "name"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Tool_quality.Summary.tool_row) -> t.rate.name)
      ; Schema.field "calls"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Tool_quality.Summary.tool_row) -> t.rate.calls)
      ; Schema.field "successPct"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Tool_quality.Summary.tool_row) ->
            t.rate.success_pct)
      ; Schema.field "avgMs"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Tool_quality.Summary.tool_row) -> t.avg_ms)
      ; Schema.field "outputTruncatedCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Tool_quality.Summary.tool_row) ->
            t.output_truncated_count)
      ; Schema.field "avgOutputChars"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (t : Tool_quality.Summary.tool_row) ->
            t.avg_output_chars)
      ]

let tool_quality_failure_category_typ =
  Schema.obj "ToolQualityFailureCategory"
    ~fields:
      [ Schema.field "category"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Tool_quality.Summary.failure_row) -> f.category)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Tool_quality.Summary.failure_row) -> f.count)
      ]

let tool_quality_typ =
  Schema.obj "ToolQuality"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.generated_at)
      ; Schema.field "sampling"
          ~typ:(Schema.non_null tool_quality_sampling_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) ->
            tool_quality_sampling_kind_of q.sampling)
      ; Schema.field "total"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.total)
      ; Schema.field "success"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.success)
      ; Schema.field "failure"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.failure)
      ; Schema.field "deferred"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.deferred)
      ; Schema.field "unsettled"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.unsettled)
      ; Schema.field "malformed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.malformed)
      ; Schema.field "successRate"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.success_rate)
      ; Schema.field "byTool"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null tool_quality_tool_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.by_tool)
      ; Schema.field "byKeeper"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null tool_quality_rate_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.by_keeper)
      ; Schema.field "byRuntime"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null tool_quality_rate_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) -> q.by_runtime)
      ; Schema.field "failureCategories"
          ~typ:
            (Schema.non_null
               (Schema.list
                  (Schema.non_null tool_quality_failure_category_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (q : Tool_quality.Summary.t) ->
            q.failure_categories)
      ]
