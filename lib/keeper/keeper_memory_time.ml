let utc seconds =
  if Float.is_finite seconds
  then
    (* gmtime previously truncated fractional seconds toward zero. Keep
       that behavior for readable pre-epoch observations as well. *)
    Result.to_option (Time_codec.rfc3339_of_unix_checked (Float.trunc seconds))
  else None
;;

(* History scans need the same date range without allocating a UTC string
   for every row. Time_codec's checked formatter uses Ptime.of_float_s. *)
let displayable seconds =
  Float.is_finite seconds && Option.is_some (Ptime.of_float_s (Float.trunc seconds))
;;

let valid seconds = seconds >= 0. && displayable seconds

let json seconds : Yojson.Safe.t =
  match utc seconds with
  | Some value -> `String value
  | None -> `Null
;;

let label seconds = Option.value ~default:"unavailable" (utc seconds)
;;
