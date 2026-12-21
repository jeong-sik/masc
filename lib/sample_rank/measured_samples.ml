module Values = Float.Array
module Rank = Tool_rank_laws

type t =
  { mutable values : Values.t
  ; mutable count : int
  ; mutable minimum_count : int
  ; mutable minimum : float
  ; mutable maximum : float
  }

let empty = Values.create 0
let create () =
  { values = empty; count = 0; minimum_count = 0; minimum = 0.; maximum = 0. }
let length t = t.count

(* With at most two distinct measurements, the ordered population is
   exactly [minimum_count] copies of the minimum followed by the maximum.
   Materialize these runs only when a third value arrives. *)
let materialize t capacity =
  let values = Values.make capacity t.maximum in
  Values.fill values 0 t.minimum_count t.minimum;
  values

let append t value =
  let n = t.count in
  if n = 0 then (
    t.minimum <- value;
    t.maximum <- value;
    t.minimum_count <- 1)
  else if Values.length t.values = 0 && (value = t.minimum || value = t.maximum)
  then (
    if value = t.minimum then t.minimum_count <- t.minimum_count + 1)
  else if t.minimum = t.maximum then (
    if value < t.minimum then (
      t.minimum <- value;
      t.minimum_count <- 1)
    else t.maximum <- value)
  else (
    if n >= Values.length t.values then (
      let capacity = min Sys.max_floatarray_length (2 * n) in
      let grown =
        if Values.length t.values = 0 then materialize t capacity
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

type rule = Tool_rank_laws.rule = Rounded | Nearest_rank | Linear

let pair t values first second =
  if Values.length t.values > 0 then
    select values 0 t.count t.minimum t.maximum first second
  else
    match Rank.route first second t.minimum_count with
    | Lower -> t.minimum, t.minimum
    | Upper -> t.maximum, t.maximum
    | Split -> t.minimum, t.maximum

(* The caller has already established a nonempty collection. These
   extracted functions take the last valid index and return an index in
   range. No per-rank option or interpolation bracket is needed here. *)
let single t values i =
  if Values.length t.values = 0 then
    if i < t.minimum_count then t.minimum else t.maximum
  else fst (select values 0 t.count t.minimum t.maximum i i)

let linear t values p last =
  let first = Rank.linear_lower p last in
  let weight = Rank.fraction p last in
  if weight = 0 then single t values first
  else
    let a, b = pair t values first (first + 1) in
    Float.fma (b -. a) (Float.of_int weight /. Float.of_int Rank.scale) a

let percentile_in_place rule p t =
  if t.count = 0 then None
  else
    let last = t.count - 1 in
    Some (match rule with
      | Rounded -> single t t.values (Rank.rounded p last)
      | Nearest_rank -> single t t.values (Rank.coverage p last)
      | Linear -> linear t t.values p last)

let discrete t values last index tail =
  let median, tail = pair t values (index Rank.P50 last) (index tail last) in
  Some { median; tail; maximum = t.maximum }

let summarize rule tail t values =
  if t.count = 0 then None
  else if t.minimum = t.maximum then
    Some { median = t.minimum; tail = t.maximum; maximum = t.maximum }
  else
    let last = t.count - 1 in
    match rule with
    | Rounded -> discrete t values last Rank.rounded tail
    | Nearest_rank -> discrete t values last Rank.coverage tail
    | Linear ->
      let median = linear t values P50 last in
      let tail = linear t values tail last in
      Some { median; tail; maximum = t.maximum }

let summary_in_place rule ~tail t = summarize rule tail t t.values

let reader ~population =
  let buffer = ref empty in
  fun t ->
    if Values.length t.values = 0 then summary_in_place Rounded ~tail:P95 t
    else (
      let count = length t in
      if Values.length !buffer < count then
        buffer := Values.create (max count (length population));
      let values = !buffer in
      Values.blit t.values 0 values 0 count;
      summarize Rounded P95 t values)
