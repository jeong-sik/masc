let openai_max_length = 40
let anthropic_max_length = 64
let digest_hex_length = 16

let is_anthropic_safe_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> true
  | _ -> false
;;

let is_openai_passthrough_char c =
  let code = Char.code c in
  code >= 0x21 && code <= 0x7e
;;

let is_nonempty_within ~max_len ~pred id =
  let len = String.length id in
  len >= 1 && len <= max_len && String.for_all pred id
;;

let strip_trailing_underscores s =
  let rec last_non_underscore i =
    if i < 0 then -1
    else if s.[i] = '_' then last_non_underscore (i - 1)
    else i
  in
  let last = last_non_underscore (String.length s - 1) in
  if last < 0 then "" else String.sub s 0 (last + 1)
;;

let remap_with_digest ~max_len id =
  let full_hex = Agent_core_sha256.hex id in
  let digest = String.sub full_hex 0 digest_hex_length in
  let prefix_budget = max_len - 1 - digest_hex_length in
  let take_len = Int.min (String.length id) prefix_budget in
  let raw_prefix =
    String.init take_len (fun i ->
      let c = id.[i] in
      if is_anthropic_safe_char c then c else '_')
    |> strip_trailing_underscores
  in
  let prefix = if String.equal raw_prefix "" then "tc" else raw_prefix in
  prefix ^ "_" ^ digest
;;

let wire_id_for_openai id =
  if is_nonempty_within ~max_len:openai_max_length ~pred:is_openai_passthrough_char id
  then id
  else remap_with_digest ~max_len:openai_max_length id
;;

let wire_id_for_anthropic id =
  if is_nonempty_within ~max_len:anthropic_max_length ~pred:is_anthropic_safe_char id
  then id
  else remap_with_digest ~max_len:anthropic_max_length id
;;
