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

let request_input (usage : Turn_record.usage) =
  match usage.scope, usage.input_provenance with
  | Per_request, Some Measured_request ->
      (match usage.input_tokens with Some n when n >= 0 -> Some n | Some _ | None -> None)
  | Per_request, (None | Some (Context_estimate | Agent_held_context))
  | (Turn_total | Conversation_cumulative | Usage_scope_unavailable), _ -> None

let cache_hit_ratio (usage : Turn_record.usage) =
  let denominator =
    match usage.scope, usage.input_provenance with
    | Per_request, _ -> request_input usage
    (* Earlier writers attached request provenance to client turn totals. *)
    | Turn_total, (None | Some Measured_request) -> usage.input_tokens
    | Turn_total, Some (Context_estimate | Agent_held_context)
    | (Conversation_cumulative | Usage_scope_unavailable), _ -> None
  in
  match denominator, usage.cache_read_input_tokens with
  | Some input, Some read when input > 0 && read >= 0 && read <= input ->
      (match usage.cache_creation_input_tokens with
       | Some writes when writes < 0 || writes > input - read -> None
       | Some _ | None -> Some (float_of_int read /. float_of_int input))
  | (Some _ | None), _ -> None

let plain_rate_counts (usage : Turn_record.usage) =
  match request_input usage, usage.output_tokens,
        usage.cache_read_input_tokens, usage.cache_creation_input_tokens with
  | Some input, Some output, Some 0, Some 0 when output >= 0 -> Some (input, output)
  | _ -> None

type input_bytes = { prompt : int; tools : int; messages : int }

let input_bytes (record : Turn_record.t) =
  match record.input_components with
  | Some components ->
      List.fold_left
        (fun sum (part : Turn_record.input_component) ->
          match part.component with
          | Turn_record.Prompt_block _ -> { sum with prompt = sum.prompt + part.bytes }
          | Turn_record.Tool_schemas -> { sum with tools = sum.tools + part.bytes }
          | Turn_record.Message_user
          | Turn_record.Message_system
          | Turn_record.Message_assistant_text
          | Turn_record.Message_thinking
          | Turn_record.Message_redacted_thinking
          | Turn_record.Message_tool_use
          | Turn_record.Message_tool_result
          | Turn_record.Message_image
          | Turn_record.Message_document
          | Turn_record.Message_audio ->
              { sum with messages = sum.messages + part.bytes })
        { prompt = 0; tools = 0; messages = 0 }
        components
  | None ->
      let prompt =
        List.fold_left
          (fun sum (block : Turn_record.prompt_block) -> sum + block.bytes)
          0 record.blocks
      in
      { prompt; tools = 0; messages = 0 }

let input_bytes_total { prompt; tools; messages } = prompt + tools + messages

let input_bytes_segments { prompt; tools; messages } =
  [
    (Say.make ~ko:"프롬프트" ~en:"Prompt", float_of_int prompt, Theme.Status_active);
    (Say.make ~ko:"도구 스키마" ~en:"Tools", float_of_int tools, Theme.Status_ai);
    (Say.make ~ko:"메시지" ~en:"Messages", float_of_int messages, Theme.Status_ok);
  ]

type coverage = { reads : int; other : int; unknown : int }

let coverage ~total ~paired_input ~paired_read =
  match paired_input, paired_read with
  | Some input, Some reads when input > 0 && input <= total && reads >= 0 && reads <= input ->
      Some { reads; other = input - reads; unknown = total - input }
  | _ -> None
