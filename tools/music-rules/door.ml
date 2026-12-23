(* Numbers and refusals on their way between JavaScript and the rules. *)

module Js = Jsoo_runtime.Js

exception Not_a_number of string

let field o name = Js.get o (Js.string name)

(* A page has 32-bit integers, so [most] is asked for every number. *)
let whole ~most name v =
  let f = Js.float_of_number v in
  if Float.is_integer f && f >= 0. && f <= float_of_int most then
    int_of_float f
  else raise (Not_a_number name)

let number n = Js.number_of_float (float_of_int n)
let refuse reason = Js.obj [| ("refused", Js.string reason) |]
let not_a_number name = refuse (name ^ " is not a whole number in range")
