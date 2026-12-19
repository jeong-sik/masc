type t = { seconds : float; whole : int; micro : int }

(* 0001-01-01T00:00:00 and 9999-12-31T23:59:59 UTC. *)
let earliest = -62_135_596_800
let latest = 253_402_300_799
let seconds_per_day = 86_400
let micro_per_second = 1e6

(* _PyTime_RoundHalfEven. *)
let round_half_even x =
  let rounded = Float.round x in
  if Float.equal (Float.abs (x -. rounded)) 0.5 then 2.0 *. Float.round (x /. 2.0) else rounded

(* _PyTime_DoubleToDenominator: the fractional part times 1e6, rounded; a
   result of 1e6 or below zero carries into the whole seconds. *)
let of_seconds seconds =
  if not (Float.is_finite seconds) then None
  else begin
    let fraction, integral = Float.modf seconds in
    let micro = round_half_even (fraction *. micro_per_second) in
    let integral, micro =
      if micro >= micro_per_second then (integral +. 1., micro -. micro_per_second)
      else if micro < 0. then (integral -. 1., micro +. micro_per_second)
      else (integral, micro) in
    if integral < Float.of_int earliest || integral > Float.of_int latest then None
    else Some { seconds; whole = Float.to_int integral; micro = Float.to_int micro }
  end

let seconds time = time.seconds

(* Days since 1970-01-01 as a proleptic Gregorian date (H. Hinnant's
   civil_from_days). *)
let civil days =
  let z = days + 719_468 in
  let era = (if z >= 0 then z else z - 146_096) / 146_097 in
  let day_of_era = z - (era * 146_097) in
  let year_of_era = (day_of_era - (day_of_era / 1460) + (day_of_era / 36_524) - (day_of_era / 146_096)) / 365 in
  let day_of_year = day_of_era - ((365 * year_of_era) + (year_of_era / 4) - (year_of_era / 100)) in
  let shifted_month = ((5 * day_of_year) + 2) / 153 in
  let day = day_of_year - (((153 * shifted_month) + 2) / 5) + 1 in
  let month = if shifted_month < 10 then shifted_month + 3 else shifted_month - 9 in
  let year = year_of_era + (era * 400) + if month <= 2 then 1 else 0 in
  (year, month, day)

let isoformat_utc time =
  let of_day = ((time.whole mod seconds_per_day) + seconds_per_day) mod seconds_per_day in
  let days = (time.whole - of_day) / seconds_per_day in
  let year, month, day = civil days in
  let fraction = if time.micro = 0 then "" else Printf.sprintf ".%06d" time.micro in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d%s+00:00" year month day (of_day / 3600) (of_day / 60 mod 60)
    (of_day mod 60) fraction
