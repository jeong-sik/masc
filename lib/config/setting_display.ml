type t =
  | Bool of bool
  | Int of int
  | Float of float
  | Text of string
  | Withheld
  | Unset
  | Derived
  | Provider_default

(* Keep the short spelling when it preserves the number. File-backed floats are
   also serialized through this path for the boot readers, so add only as
   many digits as needed to recover the same binary value. *)
let float_to_string value =
  let rec find precision =
    let text = Printf.sprintf "%.*g" precision value in
    if precision = 17 || Option.fold ~none:false ~some:(Float.equal value) (float_of_string_opt text)
    then text
    else find (precision + 1)
  in
  find 6
;;

let to_string = function
  | Bool value -> string_of_bool value
  | Int value -> string_of_int value
  | Float value -> float_to_string value
  | Text text -> text
  | Withheld -> "(set)"
  | Unset -> "(none)"
  | Derived -> "(derived)"
  | Provider_default -> "unset (provider default)"
;;
