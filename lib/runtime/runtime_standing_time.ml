let lt a b = Float.compare a b < 0

let rate_rest_end ~rest_sec (limit : float Runtime_standing_laws.rate_limit) =
  (* The rounded deadline need not encode the exact original delay.
     Keep it intact for the provider bound in [rate_rest]. *)
  let noted_at = limit.rl_noted_at in
  let retry_after = Option.map (fun ends -> ends -. noted_at) limit.rl_retry_ends in
  noted_at +. rest_sec ~retry_after
