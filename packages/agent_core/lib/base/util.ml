(** Shared utility functions. *)

let json_parse_error detail = Error.Serialization (JsonParseError { detail })

(** Append a single element to the tail of a list.
    This is [O(n)] in the length of [xs] because it copies [xs]. It is fine
    for one-off appends, but using it inside a loop to build a list yields
    quadratic cost; prefer cons-into-an-accumulator followed by [List.rev]. *)
let snoc xs x = xs @ [ x ]

let snoc_list xs ys = xs @ ys

(** Truncate string to [max_len] bytes on a UTF-8 character boundary,
    appending "..." if truncated. *)
let clip s max_len =
  if String.length s > max_len
  then Agent_core_strings.utf8_prefix ~max_bytes:max_len s ^ "..."
  else s
;;

let filter_non_empty = List.filter (fun s -> s <> "")

let json_of_int_opt = function
  | None -> `Null
  | Some v -> `Int v
;;

let json_of_float_opt = function
  | None -> `Null
  | Some v -> `Float v
;;

let json_of_bool_opt = function
  | None -> `Null
  | Some v -> `Bool v
;;

let json_of_string_opt = function
  | None -> `Null
  | Some v -> `String v
;;

