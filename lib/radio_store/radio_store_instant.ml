(* A float from 2^30 on has steps of 2^-22. *)
let parts_in_a_second = 4194304.

let rounded seconds =
  let below = Float.floor seconds in
  let rest = seconds -. below in
  let up = rest > 0.5 || (rest = 0.5 && Float.rem below 2. <> 0.) in
  int_of_float (if up then below +. 1. else below)

let parts at = int_of_float (at *. parts_in_a_second)
let instant parts = float_of_int parts /. parts_in_a_second
let second at = int_of_float (Float.floor at)

let scale = parts 1.

let exact name at =
  let units = at *. parts_in_a_second in
  if Float.is_finite units && units >= 0. && units < float_of_int max_int && Float.is_integer units
  then Ok (parts at)
  else Error (name ^ " is outside the exact range of the station clock")

let duration name seconds =
  let units = Float.ceil (seconds *. parts_in_a_second) in
  if Float.is_finite units && units > 0. && units < float_of_int max_int
  then Ok (int_of_float units)
  else Error (name ^ " is not a positive duration of the station clock")

let advance at span =
  if at < 0 || span < 0 || at > max_int - span then Error "The end lies outside the station clock"
  else Ok (at + span)
