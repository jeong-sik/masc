module Rank = Tool_rank_laws

(* OCaml floats are IEEE binary64. A finite nonnegative value is its
   significand times a power of two. Normal numbers have one hidden bit.
   Subnormals use the same unit as the smallest normal. *)
let fraction_bits = 52
let hidden = Int64.shift_left 1L fraction_bits
let mask = Int64.pred hidden
let exponent bits = Int64.to_int (Int64.shift_right_logical bits fraction_bits)
let significand bits exponent =
  let fraction = Int64.logand bits mask in
  if exponent = 0 then fraction else Int64.logor fraction hidden

let shift_down n bits =
  if bits >= 64 then 0L else Int64.shift_right_logical n bits

(* Round the exact weighted mean to nearest, breaking ties to even.
   Each weighted significand fits in 53 + 7 bits. Align to b's unit first.
   The result is at least b/100, so normalization shifts at most seven
   places. The normal threshold is divisible by all those powers of two:
   the discarded fraction cannot change the choice of unit. *)
let interpolate a b weight =
  if a = b then a
  else if weight = Rank.half then
    if b <= Float.max_float *. 0.5 then (a +. b) *. 0.5
    else (a *. 0.5) +. (b *. 0.5)
  else
    let x = Int64.bits_of_float (abs_float a) and y = Int64.bits_of_float b in
    let ex = exponent x and ey = exponent y in
    let left = Int64.mul (significand x ex) (Int64.of_int (Rank.scale - weight)) in
    let right = Int64.mul (significand y ey) (Int64.of_int weight) in
    let unit_y = max 1 ey in
    let gap = unit_y - max 1 ex in
    let scale = Int64.of_int Rank.scale in
    let threshold = Int64.mul scale hidden in
    let rec normalize e total =
      if e = 1 || Int64.compare total threshold >= 0 then e
      else normalize (e - 1) (Int64.shift_left total 1)
    in
    let e = normalize unit_y (Int64.add right (shift_down left gap)) in
    let shift = unit_y - e in
    let aligned =
      if gap <= shift then Int64.shift_left left (shift - gap)
      else shift_down left (gap - shift)
    in
    let numerator = Int64.add (Int64.shift_left right shift) aligned in
    let q = Int64.div numerator scale and r = Int64.rem numerator scale in
    (* The shifted-out fraction matters only for an apparent tie. *)
    let discarded = left <> 0L && gap - shift > Int64.trailing_zeros left in
    let round_up =
      Rank.round_up (Int64.to_int r) discarded (Int64.logand q 1L <> 0L)
    in
    let rounded = if round_up then Int64.succ q else q in
    (* Subtract one from the biased exponent to account for the hidden
       bit. Addition also carries into the next exponent when needed. *)
    Int64.float_of_bits
      (Int64.add (Int64.shift_left (Int64.of_int (e - 1)) fraction_bits) rounded)
