open Runtime_codex_error.Shared_json
open Result.Syntax

type t =
  { counted : Runtime_codex_turn.frame_usage
  ; context_window : int option
  }

(* Codex copies the provider's Responses usage into a breakdown unchanged
   (rust-v0.156.1, codex-api/src/sse/responses.rs), and masc reads it as an
   [Agent_core.Types.api_usage], whose [input_tokens] includes the cache
   reads and writes. So its counts must nest: cache reads and writes are
   part of the input, reasoning is part of the output, and nothing is output
   without input. Measured 2026-09-25 over 64,410 breakdowns (62,946 with
   cache reads, 60,187 with reasoning, none with cache writes): none broke
   these. A breakdown that breaks them is a shape this reading does not know:
   an estimate or a fill that gained a count besides its total, or a provider
   that counts input apart from its cache. Read on, it would put a count
   nobody sent in the usage ledger. The whole frame is refused: its [total]
   was counted the same way. *)
let misnested (usage : Runtime_codex_turn.token_usage) =
  let partition =
    Prompt_cache_counts.make ~input:usage.input_tokens
      ~read:(Some usage.cached_input_tokens) ~write:usage.cache_write_input_tokens
  in
  if Option.is_none partition
  then Some "more cache reads and writes than input"
  else if usage.reasoning_output_tokens > usage.output_tokens
  then Some "more reasoning than output"
  else if usage.input_tokens = 0 && usage.output_tokens > 0
  then Some "output without input"
  else None
;;

let breakdown ~stage name usage =
  let* json = required_member stage name usage in
  let* fields = assoc_at stage json in
  let count field = Runtime_codex_error.required_count stage field fields in
  let* input_tokens = count "inputTokens" in
  let* cached_input_tokens = count "cachedInputTokens" in
  let* output_tokens = count "outputTokens" in
  let* reasoning_output_tokens = count "reasoningOutputTokens" in
  let* total_tokens = count "totalTokens" in
  let* cache_write_input_tokens =
    if List.mem_assoc "cacheWriteInputTokens" fields
    then Result.map Option.some (count "cacheWriteInputTokens")
    else Ok None
  in
  let counts : Runtime_codex_turn.token_usage =
    { input_tokens
    ; cached_input_tokens
    ; cache_write_input_tokens
    ; output_tokens
    ; reasoning_output_tokens
    ; total_tokens
    }
  in
  match misnested counts with
  | None -> Ok counts
  | Some why ->
    Runtime_codex_error.protocol_error stage (Printf.sprintf "%S counts %s" name why)
;;

let of_json ~stage json =
  let* usage = assoc_at stage json in
  let* last = breakdown ~stage "last" usage in
  let* thread_total = breakdown ~stage "total" usage in
  let+ context_window =
    match List.assoc_opt "modelContextWindow" usage with
    | None | Some `Null -> Ok None
    | Some (`Int window) when window > 0 -> Ok (Some window)
    | Some _ ->
      Runtime_codex_error.protocol_error
        stage
        "field \"modelContextWindow\" must be a positive integer or null"
  in
  { counted = Runtime_codex_turn.frame_usage_of_breakdowns ~last ~thread_total
  ; context_window
  }
;;
