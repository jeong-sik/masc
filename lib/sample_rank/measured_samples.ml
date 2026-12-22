module Values = Float.Array
module Rank = Tool_rank_laws

type t =
  { mutable values : Values.t
  ; mutable count : int
  ; mutable minimum : float
  ; mutable maximum : float
  }

let empty = Values.create 0
let create () = { values = empty; count = 0; minimum = 0.; maximum = 0. }
let length t = t.count

(* A constant group needs no array. Its first distinct value materializes
   the preceding copies together, including a singleton's first sample. *)
let append t value =
  let n = t.count in
  if n = 0 then (
    t.minimum <- value;
    t.maximum <- value)
  else if Values.length t.values <> 0 || value <> t.minimum then (
    if n >= Values.length t.values then (
      let capacity = min Sys.max_floatarray_length (2 * n) in
      let grown =
        if Values.length t.values = 0 then Values.make capacity t.minimum
        else (
          let data = Values.create capacity in
          Values.blit t.values 0 data 0 n;
          data)
      in
      t.values <- grown);
    Values.set t.values n value;
    if value < t.minimum then t.minimum <- value
    else if value > t.maximum then t.maximum <- value);
  t.count <- n + 1

let valid value = Float.is_finite value && value >= 0.
let add t value = if valid value then append t value

type summary = { median : float; tail : float; maximum : float }

(* For nonnegative finite binary64 values, the bit pattern increases with
   the number. [abs_float] gives either sign of zero the same key. Split at
   the highest differing bit of the two observed extrema. The boundary is
   strictly above the minimum and no greater than the maximum. Both parts
   are nonempty and each step fixes at least one additional key bit. *)
let boundary low high =
  let key x = Int64.bits_of_float (abs_float x) in
  let a = key low and b = key high in
  let shift = 63 - Int64.leading_zeros (Int64.logxor a b) in
  Int64.float_of_bits (Int64.logand b (Int64.shift_left (-1L) shift))

(* The range is [start, stop). Both ranks are absolute array positions.
   A single scan partitions the current range and records the extrema
   needed by its children. Neither child has to scan for another pivot. *)
let rec select values start stop low high first second =
  if low = high || second = start then low, low
  else if first = stop - 1 then high, high
  else if first = start && second = stop - 1 then low, high
  else
    let pivot = boundary low high in
    let cut = ref start and lower_max = ref low and upper_min = ref high in
    for i = start to stop - 1 do
      let x = Values.get values i in
      if x < pivot then (
        if x > !lower_max then lower_max := x;
        if i <> !cut then (
          Values.set values i (Values.get values !cut);
          Values.set values !cut x);
        incr cut)
      else if x < !upper_min then upper_min := x
    done;
    match Rank.route first second !cut with
    | Lower -> select values start !cut low !lower_max first second
    | Upper -> select values !cut stop !upper_min high first second
    | Split ->
      let left, _ = select values start !cut low !lower_max first first in
      let _, right = select values !cut stop !upper_min high second second in
      left, right

let reader ~population =
  let buffer = ref empty in
  fun t ->
    let count = length t in
    let low = t.minimum and high = t.maximum in
    if count = 0 then None
    else if low = high then Some {median = low; tail = high; maximum = high}
    else
      match Rank.rank P50 count, Rank.rank P95 count with
      | Some first, Some second ->
        if Values.length !buffer < count then
          buffer := Values.create (max count (length population));
        let values = !buffer in
        Values.blit t.values 0 values 0 count;
        let median, tail = select values 0 count low high first second in
        Some { median; tail; maximum = high }
      | None, _ | _, None -> None
