(** Tool_local_runtime core — a parse helper. *)

let parse_int_opt value =
  Stdlib.int_of_string_opt ((String.trim value))
