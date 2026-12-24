module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module StringMap = Map.Make (String)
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

(* Aggregating a 24 hour window took 30 seconds on the REST route, so the
   result of a read is kept for as long as that route kept it. The key is the
   sampling alone: the tool-call ledger is one file set, not one per
   workspace. A client chooses the window, so the number of kept samplings is
   bounded and the oldest is dropped first. *)
let tool_quality_cache_ttl_s = 30.0
let tool_quality_cache_max_entries = 16

type tool_quality_cache_entry = {
  tq_cached_at : float;
  tq_summary : Tool_quality.Summary.t;
}

let tool_quality_cache : tool_quality_cache_entry StringMap.t Atomic.t =
  Atomic.make StringMap.empty

let tool_quality_cache_key = function
  | Tool_quality.Window_hours hours -> Printf.sprintf "window_hours:%h" hours
  | Tool_quality.Recent_n count -> Printf.sprintf "recent_n:%d" count

let is_tool_quality_entry_live ~now (entry : tool_quality_cache_entry) =
  now >= entry.tq_cached_at
  && now -. entry.tq_cached_at <= tool_quality_cache_ttl_s

let rec trim_tool_quality_cache ~keep entries =
  if StringMap.cardinal entries <= tool_quality_cache_max_entries then entries
  else
    let oldest =
      StringMap.fold
        (fun key (entry : tool_quality_cache_entry) best ->
          if String.equal key keep then best
          else
            match best with
            | Some (_, best_at)
              when Float.compare best_at entry.tq_cached_at <= 0 -> best
            | Some _ | None -> Some (key, entry.tq_cached_at))
        entries None
    in
    match oldest with
    | None -> entries
    | Some (key, _) -> trim_tool_quality_cache ~keep (StringMap.remove key entries)

(* [now] is the clock after the read finished, so an entry lives the whole TTL
   even when the read took as long as the TTL. Only expired entries are
   swept: an entry another reader stored after [now] is newer and stays, and a
   slower reader never overwrites a newer entry of its own key. *)
let rec store_tool_quality ~now ~key summary =
  let cur = Atomic.get tool_quality_cache in
  let live =
    StringMap.filter
      (fun _ (e : tool_quality_cache_entry) ->
        now -. e.tq_cached_at <= tool_quality_cache_ttl_s)
      cur
  in
  let kept =
    match StringMap.find_opt key live with
    | Some (existing : tool_quality_cache_entry)
      when Float.compare existing.tq_cached_at now > 0 ->
        live
    | Some _ | None ->
        StringMap.add key { tq_cached_at = now; tq_summary = summary } live
  in
  let next = trim_tool_quality_cache ~keep:key kept in
  if not (Atomic.compare_and_set tool_quality_cache cur next) then
    store_tool_quality ~now ~key summary

let read_tool_quality sampling =
  let key = tool_quality_cache_key sampling in
  let now = Time_compat.now () in
  match StringMap.find_opt key (Atomic.get tool_quality_cache) with
  | Some entry when is_tool_quality_entry_live ~now entry ->
      Ok entry.tq_summary
  | Some _ | None -> (
      match
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
            Tool_quality.aggregate_summary sampling)
      with
      | Ok summary ->
          store_tool_quality ~now:(Time_compat.now ()) ~key summary;
          Ok summary
      | Error (Keeper_tool_call_log.Index_unavailable detail) ->
          Error
            (Gql_field_error.Failed ("tool call ledger unavailable: " ^ detail)))
