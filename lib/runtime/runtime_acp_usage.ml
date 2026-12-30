open Runtime_acp_driver

let nonnegative = function
  | Some n when n >= 0 -> Some n
  | Some _ | None -> None
;;

type usage =
  { input_tokens : int option
  ; output_tokens : int option
  ; cached_read_tokens : int option
  ; cached_write_tokens : int option
  ; thought_tokens : int option
  ; total_tokens : int option
  ; context_used : int option
  ; context_size : int option
  }

let empty_usage =
  { input_tokens = None
  ; output_tokens = None
  ; cached_read_tokens = None
  ; cached_write_tokens = None
  ; thought_tokens = None
  ; total_tokens = None
  ; context_used = None
  ; context_size = None
  }
;;

let at_completion ~streamed ~terminal =
  let counted u =
    List.exists (Option.exists (fun n -> n > 0))
      [u.input_tokens; u.output_tokens; u.cached_read_tokens; u.cached_write_tokens]
  in
  match terminal.input_tokens, terminal.output_tokens with
  | None, None -> streamed
  | Some 0, Some 0 when not (counted terminal) && counted streamed -> streamed
  | _ -> terminal
;;

type normalized_usage =
  { input : int option
  ; output : int option
  ; cache_read : int option
  ; cache_write : int option
  }

(* A component may add to a reported exclusive count. It cannot supply
   the missing count, or establish a new baseline on overflow. *)
let add_component count component =
  match count, component with
  | Some n, Some m when m >= 0 && n <= max_int - m -> Some (n + m)
  | Some n, None -> Some n
  | Some _, Some _ | None, _ -> None
;;

let normalize_usage driver (u : usage) =
  let profile = Runtime_acp_profile.profile_of_driver driver in
  let read = nonnegative u.cached_read_tokens and write = nonnegative u.cached_write_tokens in
  let input = nonnegative u.input_tokens and output = nonnegative u.output_tokens in
  let input =
    match profile.input_accounting with
    | Inclusive_of_cached -> input
    | Exclusive_of_cached -> add_component (add_component input read) write
  in
  let output =
    match profile.output_accounting with
    | Inclusive_of_thought -> output
    | Exclusive_of_thought -> add_component output u.thought_tokens
  in
  let cache_read, cache_write =
    match input with
    | Some n when Option.for_all (fun r -> r <= n) read
                  && Option.for_all (fun w -> w <= n - Option.value read ~default:0) write ->
      read, write
    | None | Some _ -> None, None
  in
  { input; output; cache_read; cache_write }
;;

let valid_usage_counts span input output =
  match span, nonnegative input, nonnegative output with
  | (Counts_per_prompt | Counts_per_session), Some _, Some _ -> true
  | Counts_per_prompt, Some _, None
  | Counts_per_prompt, None, Some _ -> true
  | Counts_per_prompt, None, None | Counts_per_session, _, _ -> false
;;

let decode_payload ~channel ~span fields =
  let count key = nonnegative (Json_util.get_int fields key) in
  let input_tokens = count "inputTokens" and output_tokens = count "outputTokens" in
  if not (valid_usage_counts span input_tokens output_tokens) then empty_usage
  else
    let write_key, thought_key =
      match channel with
      | Usage_over_acp | Usage_in_muse_session_journal -> "cachedWriteTokens", "thoughtTokens"
      | Usage_in_grok_prompt_meta -> "cacheCreationTokens", "reasoningTokens"
    in
    { empty_usage with
      input_tokens
    ; output_tokens
    ; cached_read_tokens = count "cachedReadTokens"
    ; cached_write_tokens = count write_key
    ; thought_tokens = count thought_key
    ; total_tokens = count "totalTokens"
    }
;;
