type t =
  { text : string
  ; microseconds : int64
  }

let fraction_digits = 6
let microseconds_per_second = 1_000_000L
let is_digits text = text <> "" && String.for_all (fun c -> c >= '0' && c <= '9') text

(* Without a leading zero, one count of microseconds has one text, so two
   values that compare equal also print the same. *)
let is_seconds text = is_digits text && (text = "0" || text.[0] <> '0')

let of_string text =
  let not_a_ts () =
    Error (Printf.sprintf "%S is not a Slack message ts such as 1700000000.000100" text)
  in
  match String.split_on_char '.' text with
  | [ seconds; fraction ]
    when is_seconds seconds && is_digits fraction && String.length fraction = fraction_digits ->
    (match Int64.of_string_opt seconds, Int64.of_string_opt fraction with
     | Some seconds, Some fraction
       when seconds
            <= Int64.div (Int64.sub Int64.max_int fraction) microseconds_per_second ->
       Ok { text; microseconds = Int64.add (Int64.mul seconds microseconds_per_second) fraction }
     | (Some _ | None), (Some _ | None) ->
       Error (Printf.sprintf "Slack ts %S is too large to count in microseconds" text))
  | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ -> not_a_ts ()
;;

let to_string ts = ts.text
let microseconds ts = ts.microseconds
let compare left right = Int64.compare left.microseconds right.microseconds
let equal left right = compare left right = 0
