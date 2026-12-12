open Masc_tui_core

let scope_label (scope : Runtime_usage_scope.t) =
  match scope with
  | Per_request -> Say.make ~ko:"요청" ~en:"Request"
  | Turn_total -> Say.make ~ko:"턴 합계" ~en:"Turn total"
  | Conversation_cumulative -> Say.make ~ko:"대화 누계" ~en:"Session total"
  | Usage_scope_unavailable -> Say.make ~ko:"범위 미상" ~en:"Unknown scope"

let window_counts ~provider_window ~configured_window (usage : Turn_record.usage) =
  let window = match provider_window with Some _ -> provider_window | None -> configured_window in
  match usage.scope, usage.input_provenance, usage.input_tokens, window with
  | Per_request, Some _, Some used, Some limit when limit > 0 && used >= 0 && used <= limit ->
      Some (used, limit)
  | (Per_request | Turn_total | Conversation_cumulative | Usage_scope_unavailable), _, _, _ ->
      None

type gauge = {
  used : float Observed.t;
  limit : float Observed.t;
  hint : Say.t option;
  estimated : bool;
}

let gauge (record : Turn_record.t) =
  let counts =
    window_counts ~provider_window:record.provider_context_window
      ~configured_window:record.context_window record.usage
  in
  match counts, record.usage.input_provenance with
  | Some (used, limit), Some source ->
      let observed n = Observed.known ~observed_at:Clock.Mono.zero (float_of_int n) in
      let hint, estimated =
        match source with
        | Turn_input_provenance.Measured_request ->
            Say.make ~ko:"실측 요청" ~en:"dispatched", false
        | Agent_held_context -> Say.make ~ko:"에이전트 집계" ~en:"agent count", false
        | Context_estimate -> Say.make ~ko:"추정치" ~en:"estimate", true
      in
      { used = observed used; limit = observed limit; hint = Some hint; estimated }
  | None, _ | Some _, None ->
      { used = Observed.unreported; limit = Observed.unreported; hint = None; estimated = false }

let measured_input (usage : Turn_record.usage) =
  match usage.input_provenance with
  | Some Measured_request ->
      (match usage.input_tokens with Some n when n >= 0 -> Some n | Some _ | None -> None)
  | Some (Context_estimate | Agent_held_context) | None -> None

let request_input (usage : Turn_record.usage) =
  match usage.scope with
  | Per_request -> measured_input usage
  | Turn_total | Conversation_cumulative | Usage_scope_unavailable -> None

let cache_hit_ratio (usage : Turn_record.usage) =
  match usage.scope, measured_input usage, usage.cache_read_input_tokens with
  | (Per_request | Turn_total), Some input, Some read
    when input > 0 && read >= 0 && read <= input ->
      (match usage.cache_creation_input_tokens with
       | Some writes when writes < 0 || writes > input - read -> None
       | Some _ | None -> Some (float_of_int read /. float_of_int input))
  | (Per_request | Turn_total | Conversation_cumulative | Usage_scope_unavailable), _, _ -> None

let plain_rate_counts (usage : Turn_record.usage) =
  match request_input usage, usage.output_tokens,
        usage.cache_read_input_tokens, usage.cache_creation_input_tokens with
  | Some input, Some output, Some 0, Some 0 when output >= 0 -> Some (input, output)
  | _ -> None

type coverage = { reads : int; other : int; unknown : int }

let coverage ~total ~paired_input ~paired_read =
  match paired_input, paired_read with
  | Some input, Some reads when input > 0 && input <= total && reads >= 0 && reads <= input ->
      Some { reads; other = input - reads; unknown = total - input }
  | _ -> None
