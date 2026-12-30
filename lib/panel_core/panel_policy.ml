let valid_max_output_tokens = function
  | None -> true
  | Some n -> n > 0

let valid_timeout_s = function
  | None -> true
  | Some s -> Float.is_finite s && s > 0.0
