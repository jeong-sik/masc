open Runtime_acp_driver

let nonneg n = if n < 0 then 0 else n

let sat_add a b =
  let a = nonneg a in
  let b = nonneg b in
  if a > max_int - b then max_int else a + b
;;

type usage =
  { input_tokens : int
  ; output_tokens : int
  ; input_reported : bool
  ; output_reported : bool
  ; cached_read_tokens : int option
  ; cached_write_tokens : int option
  ; thought_tokens : int
  ; total_tokens : int
  ; context_used : int option
  ; context_size : int option
  }

let empty_usage =
  { input_tokens = 0
  ; output_tokens = 0
  ; input_reported = false
  ; output_reported = false
  ; cached_read_tokens = None
  ; cached_write_tokens = None
  ; thought_tokens = 0
  ; total_tokens = 0
  ; context_used = None
  ; context_size = None
  }
;;

let at_completion ~(streamed : usage) ~(terminal : usage) =
  let positive (u : usage) =
    u.input_tokens > 0 || u.output_tokens > 0 || u.total_tokens > 0
    || u.thought_tokens > 0 || Option.exists ((<) 0) u.cached_read_tokens
    || Option.exists ((<) 0) u.cached_write_tokens in
  if positive terminal then terminal
  else if positive streamed then streamed
  else if terminal.input_reported || terminal.output_reported then terminal
  else streamed
;;

type normalized_usage =
  { input_tokens : int
  ; output_tokens : int
  ; cache_creation_input_tokens : int
  ; cache_read_input_tokens : int
  }

let normalize_usage driver (u : usage) : normalized_usage =
  let profile = Runtime_acp_profile.profile_of_driver driver in
  let in_tok = nonneg u.input_tokens in
  let out_tok = nonneg u.output_tokens in
  (* Spend counts a cache count the client left out as none. *)
  let cached_read = nonneg (Option.value u.cached_read_tokens ~default:0) in
  let cached_write = nonneg (Option.value u.cached_write_tokens ~default:0) in
  let thought = nonneg u.thought_tokens in
  let input_tokens =
    match profile.input_accounting with
    | Inclusive_of_cached -> max in_tok (sat_add cached_read cached_write)
    | Exclusive_of_cached -> sat_add in_tok (sat_add cached_read cached_write)
  in
  let output_tokens =
    match profile.output_accounting with
    | Inclusive_of_thought -> max out_tok thought
    | Exclusive_of_thought -> sat_add out_tok thought
  in
  { input_tokens
  ; output_tokens
  ; cache_creation_input_tokens = cached_write
  ; cache_read_input_tokens = cached_read
  }
;;

let valid_usage_counts span input output =
  match span, input, output with
  | Counts_per_prompt, _, _ -> true
  | Counts_per_session, Some input, Some output -> input >= 0 && output >= 0
  | Counts_per_session, _, _ -> false
;;

(* Publishing a negative cumulative count as zero would reset the spend cursor. *)
let stream_primary_count ~span:_ = function
  | Some n when n < 0 -> None
  | count -> count
;;

let decode_payload ~channel ~span fields =
  let count key = Json_util.get_int fields key in
  let input = count "inputTokens" in
  let output = count "outputTokens" in
  if not (valid_usage_counts span input output) then empty_usage
  else
    let nonnegative_or_zero n = nonneg (Option.value n ~default:0) in
    let input_tokens = nonnegative_or_zero input in
    let output_tokens = nonnegative_or_zero output in
    let optional_count key = Option.map nonneg (count key) in
    let cached_read_tokens = optional_count "cachedReadTokens" in
    let write_key, thought_key =
      match channel with
      | Usage_over_acp | Usage_in_muse_session_journal -> "cachedWriteTokens", "thoughtTokens"
      | Usage_in_grok_prompt_meta -> "cacheCreationTokens", "reasoningTokens"
    in
    let cached_write_tokens = optional_count write_key in
    let thought_tokens = nonnegative_or_zero (count thought_key) in
    let total_tokens =
      match count "totalTokens" with
      | Some total -> nonneg total
      | None ->
        let input_output = sat_add input_tokens output_tokens in
        match channel with
        | Usage_in_grok_prompt_meta -> input_output
        | Usage_over_acp | Usage_in_muse_session_journal ->
          let cached =
            sat_add
              (Option.value cached_read_tokens ~default:0)
              (Option.value cached_write_tokens ~default:0)
          in
          sat_add (sat_add input_output cached) thought_tokens
    in
    { input_tokens
    ; output_tokens
    ; input_reported = Option.exists (fun n -> n >= 0) input
    ; output_reported = Option.exists (fun n -> n >= 0) output
    ; cached_read_tokens
    ; cached_write_tokens
    ; thought_tokens
    ; total_tokens
    ; context_used = None
    ; context_size = None
    }
;;
