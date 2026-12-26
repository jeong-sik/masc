type t =
  | Composed of { transmitted_bytes : int }
  | Scope_probe_only
  | Not_composed

let to_string = function
  | Composed { transmitted_bytes } -> string_of_int transmitted_bytes
  | Scope_probe_only | Not_composed -> "not_composed"
;;
