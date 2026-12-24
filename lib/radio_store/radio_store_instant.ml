(* A float from 2^30 on has steps of 2^-22. *)
let parts_in_a_second = 4194304.

let parts at = int_of_float (at *. parts_in_a_second)
let instant parts = float_of_int parts /. parts_in_a_second
let second at = int_of_float (Float.floor at)
