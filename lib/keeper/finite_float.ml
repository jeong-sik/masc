type t = float

let of_float value = if Float.is_finite value then Some value else None

let ratio ~numerator ~denominator =
  if denominator > 0 then Some (float_of_int numerator /. float_of_int denominator) else None
