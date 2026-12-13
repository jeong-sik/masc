(* Exclusive start of year 10000. Keep fractions in the last second
   of 9999, before converting any calendar field to an integer. *)
let upper = 253_402_300_800.
let lower = -62_167_219_200.

let utc_seconds at =
  let whole = Float.trunc at in
  if whole >= lower && whole < upper then Some whole else None

let known at = at > 0. && at < upper
let observed at = if known at then Some at else None

let local_date ~tz_offset_sec at =
  known at &&
  let local = Float.floor at +. Float.of_int tz_offset_sec in
  local >= lower && local < upper

let latest fallback at = if known at then Float.max fallback at else fallback

let age ~now_unix at =
  if known now_unix && known at then Format_val.format_age_short ~now_unix at
  else Glyph.to_utf8 Glyph.Missing_absent
