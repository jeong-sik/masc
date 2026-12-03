(** Token counts reported by ACP hosts and their canonical spend accounting. *)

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
  ; cached_read_tokens = None
  ; cached_write_tokens = None
  ; thought_tokens = 0
  ; total_tokens = 0
  ; context_used = None
  ; context_size = None
  }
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
