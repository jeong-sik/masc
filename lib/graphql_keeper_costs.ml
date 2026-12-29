module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* The month the TUI Keepers and Runtime screens total per Keeper: turns,
   spend, tool calls, and the fleet row. The month is the server's current
   UTC month. *)
let keeper_efficiency_window_kind_name = function
  | Keeper_efficiency.Month_mtd -> "MONTH_MTD"
  | Keeper_efficiency.Month_complete -> "MONTH_COMPLETE"

let keeper_efficiency_window_kind_typ =
  Schema.enum "KeeperEfficiencyWindowKind"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (keeper_efficiency_window_kind_name v) ~value:v)
         Keeper_efficiency.all_of_window_kind)

let keeper_tool_timing_typ =
  let field name typ read =
    Schema.field name ~typ ~args:Arg.[]
      ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> read k.tool_timing)
  in
  let count name read = field name (Schema.non_null Schema.int) read in
  Schema.obj "KeeperEfficiencyToolTiming"
    ~fields:
      [ count "measured" (fun t -> t.measured)
      ; count "missing" (fun t -> t.missing)
      ; count "invalid" (fun t -> t.invalid)
      ; field "overflowed" (Schema.non_null Schema.bool) (fun t -> t.overflowed)
      ; field "subtotalMs" Schema.float (fun t -> t.subtotal_ms)
      ; Schema.field "rowsComplete" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.tool_rows_complete)
      ; Schema.field "totalMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ k -> Keeper_efficiency.tool_ms k)
      ]

let keeper_efficiency_row_typ =
  Schema.obj "KeeperEfficiencyRow"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.keeper)
      ; Schema.field "turns"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.turns)
      ; Schema.field "inputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.input_tokens)
      ; Schema.field "outputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.output_tokens)
      ; Schema.field "cacheReadTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.cache_read_tokens)
      ; Schema.field "cacheCreationTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.cache_creation_tokens)
      ; Schema.field "cachePairedReadTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.cache_paired_read_tokens)
      ; Schema.field "cachePairedInputTokens"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.cache_paired_input_tokens)
      ; Schema.field "cacheHitPct"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.cache_hit_pct)
      ; Schema.field "costUsd"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.cost_usd)
      ; Schema.field "costSubtotalUsd"
          ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ k -> Keeper_efficiency.cost_subtotal_usd k)
      ; Schema.field "costComplete"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.cost_complete)
      ; Schema.field "rawOnlyTurns"
          ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.usage_coverage.raw_only_turns)
      ; Schema.field "manualRows"
          ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.usage_coverage.manual_rows)
      ; Schema.field "inputTokensComplete"
          ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.usage_coverage.input_complete)
      ; Schema.field "outputTokensComplete"
          ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) ->
            k.usage_coverage.output_complete)
      ; Schema.field "calls"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.calls)
      ; Schema.field "failed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.failed)
      ; Schema.field "deferred"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Keeper_efficiency.keeper_month) -> k.deferred)
      ; Schema.field "unsettled"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Keeper_efficiency.keeper_month) -> row.unsettled)
      ; Schema.field "malformed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Keeper_efficiency.keeper_month) -> row.malformed)
      (* Deployed queries require a number here. Only answer a complete
         total. Readers that accept partial evidence can select toolTiming. *)
      ; Schema.io_field "toolMs"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ k ->
            Keeper_efficiency.tool_ms k
            |> Option.to_result ~none:(Gql_field_error.failed "Tool duration total unavailable"))
      ; Schema.field "toolTiming" ~typ:(Schema.non_null keeper_tool_timing_typ)
          ~args:Arg.[] ~resolve:(fun _ k -> k)
      ]

let keeper_efficiency_fleet_typ =
  let rates : (string * (Keeper_efficiency.fleet -> float option)) list =
    [ "callsPerTurn", (fun f -> f.calls_per_turn)
    ; "toolSPerTurn", (fun f -> f.tool_s_per_turn)
    ; "outputTokensPerTurn", (fun f -> f.output_tokens_per_turn)
    ; "inputTokensPerTurn", (fun f -> f.input_tokens_per_turn)
    ; "costUsdPerTurn", (fun f -> f.cost_usd_per_turn)
    ]
  in
  let rates_typ =
    Schema.obj "KeeperEfficiencyRates"
      ~fields:(List.map (fun (name, read) ->
        Schema.field name ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ f -> read f)) rates)
  in
  (* Published direct fields require a number. They must report a field
     error if the evidence is incomplete. Selecting rates lets clients
     retain all the other available measurements in the same response. *)
  let required (name, read) =
    Schema.io_field name ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
      ~resolve:(fun _ f ->
        read f |> Option.to_result ~none:(Gql_field_error.failed (name ^ " unavailable")))
  in
  Schema.obj "KeeperEfficiencyFleet"
    ~fields:
      (Schema.field "turnsTotal"
         ~typ:(Schema.non_null Schema.int)
         ~args:Arg.[]
         ~resolve:(fun _ (f : Keeper_efficiency.fleet) -> f.turns_total)
       :: List.map required rates
       @ [ Schema.field "costComplete"
             ~typ:(Schema.non_null Schema.bool)
             ~args:Arg.[]
             ~resolve:(fun _ (f : Keeper_efficiency.fleet) -> f.cost_complete)
         ; Schema.field "cacheHitPct"
             ~typ:Schema.float
             ~args:Arg.[]
             ~resolve:(fun _ (f : Keeper_efficiency.fleet) -> f.cache_hit_pct)
         ; Schema.field "rates" ~typ:(Schema.non_null rates_typ)
             ~args:Arg.[] ~resolve:(fun _ f -> f)
         ])

let keeper_efficiency_month_typ =
  Schema.obj "KeeperEfficiencyMonth"
    ~fields:
      [ Schema.field "month"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_efficiency.month_view) -> v.month)
      ; Schema.field "windowKind"
          ~typ:(Schema.non_null keeper_efficiency_window_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_efficiency.month_view) ->
            Keeper_efficiency.window_kind_of_view v)
      ; Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_efficiency.month_view) -> v.generated_at)
      ; Schema.field "daysCovered"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_efficiency.month_view) -> v.days_covered)
      ; Schema.field "toolRowsRejected"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Keeper_efficiency.month_view) -> row.tool_rows_rejected)
      ; Schema.field "costRowsDecoded"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Keeper_efficiency.month_view) -> row.cost_coverage.decoded)
      ; Schema.field "costRowsConflicting"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Keeper_efficiency.month_view) -> row.cost_rows_conflicting)
      ; Schema.field "costRowsRejected"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Keeper_efficiency.month_view) -> row.cost_coverage.rejected)
      ; Schema.field "costRowsUnattributed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Keeper_efficiency.month_view) -> row.cost_coverage.unattributed)
      ; Schema.field "costFieldsComplete"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Keeper_efficiency.month_view) -> row.cost_fields_complete)
      ; Schema.field "fleet"
          ~typ:(Schema.non_null keeper_efficiency_fleet_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_efficiency.month_view) -> v.fleet)
      ; Schema.field "keepers"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_efficiency_row_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_efficiency.month_view) -> v.keepers)
      ]

(* The cost window: one row per Keeper with the token, cache, latency and cost
   summaries and how many samples reported, gave null, or could not be read. A
   sum or percentile is null when no sample in the window reported it. *)
let keeper_cost_sample_counts_typ =
  Schema.obj "KeeperCostSampleCounts"
    ~fields:
      [ Schema.field "reported"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Keeper_cost_view.sample_counts) -> c.reported)
      ; Schema.field "unreported"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Keeper_cost_view.sample_counts) -> c.unreported)
      ; Schema.field "unread"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (c : Keeper_cost_view.sample_counts) -> c.unread)
      ]

type keeper_cost_records_read =
  | Records_complete
  | Records_partial
  | Records_failed

(* Why the store could not be read names a server path, so it goes to the
   server log and the answer says only that it happened. *)
let keeper_cost_records_read : Keeper_cost_view.metrics_read -> _ = function
  | Read { malformed_rows = 0; unread_turn_rows = 0 } -> Records_complete
  | Read { malformed_rows = _; unread_turn_rows = _ } -> Records_partial
  | Failed { reason = _ } -> Records_failed

let keeper_cost_records_read_typ =
  Schema.enum "KeeperCostRecordsRead"
    ~values:
      [ Schema.enum_value "COMPLETE" ~value:Records_complete
      ; Schema.enum_value "PARTIAL" ~value:Records_partial
      ; Schema.enum_value "FAILED" ~value:Records_failed
      ]

let keeper_cost_row_typ =
  Schema.obj "KeeperCostRow"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.keeper_name)
      ; Schema.field "recordsRead"
          ~typ:(Schema.non_null keeper_cost_records_read_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) ->
            keeper_cost_records_read r.metrics_read)
      ; Schema.field "sampleCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.sample_count)
      ; Schema.field "totalTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.total_tokens)
      ; Schema.field "totalCostUsd" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.total_cost_usd)
      ; Schema.field "tokensSamples"
          ~typ:(Schema.non_null keeper_cost_sample_counts_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.tokens_samples)
      ; Schema.field "costSamples"
          ~typ:(Schema.non_null keeper_cost_sample_counts_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.cost_samples)
      ; Schema.field "totalInputTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) ->
            r.total_input_tokens)
      ; Schema.field "totalOutputTokens" ~typ:Schema.int ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) ->
            r.total_output_tokens)
      ; Schema.field "p50LatencyMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) ->
            r.p50_latency_ms)
      ; Schema.field "p95LatencyMs" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) ->
            r.p95_latency_ms)
      ; Schema.field "cacheHitPct" ~typ:Schema.float ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_cost_view.keeper_row) -> r.cache_hit_pct)
      ]

let keeper_cost_window_typ =
  Schema.obj "KeeperCostWindow"
    ~fields:
      [ Schema.field "windowMinutes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_cost_view.t) -> v.window_minutes)
      ; Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_cost_view.t) -> v.generated_at)
      ; Schema.field "keepers"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_cost_row_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Keeper_cost_view.t) -> v.keepers)
      ]

(* What gateways said the requests of one Keeper spent, per billing label the
   gateway sent. [requestsWithAllowance] counts the requests that carried an
   allowance; this schema does not say which labels should. *)
(* A read of the dated ledger files can fail on a file that will not open. The
   field reports that as its error, as it reports the reader's own [Error]. *)
let ledger_read_result (read : unit -> ('a, string) result) =
  try read () |> Result.map_error Gql_field_error.failed with
  | Sys_error detail -> Error (Gql_field_error.Failed detail)
  | Unix.Unix_error (err, op, arg) ->
      Error
        (Gql_field_error.Failed
           (Printf.sprintf "%s(%s): %s" op arg (Unix.error_message err)))

let keeper_gateway_spend_row_typ =
  Schema.obj "KeeperGatewaySpendRow"
    ~fields:
      [ Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_efficiency.Gateway_spend.row) -> r.keeper)
      ; Schema.field "billingSource"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_efficiency.Gateway_spend.row) ->
            r.billing_source)
      ; Schema.field "requests"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_efficiency.Gateway_spend.row) ->
            r.requests)
      ; Schema.field "requestsWithAllowance"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_efficiency.Gateway_spend.row) ->
            r.requests_with_allowance)
      ; Schema.field "allowanceUsd"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Keeper_efficiency.Gateway_spend.row) ->
            r.allowance_usd)
      ]

let keeper_gateway_spend_window_typ =
  Schema.obj "KeeperGatewaySpendWindow"
    ~fields:
      [ Schema.field "firstDay"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_efficiency.Gateway_spend.window) ->
            w.first_day)
      ; Schema.field "lastDay"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_efficiency.Gateway_spend.window) ->
            w.last_day)
      ; Schema.field "daysWithRows"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_efficiency.Gateway_spend.window) ->
            w.days_with_rows)
      ; Schema.field "rows"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_gateway_spend_row_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (w : Keeper_efficiency.Gateway_spend.window) ->
            w.rows)
      ]
