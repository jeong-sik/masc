type t =
  | Fast
  | Ultrafast
[@@deriving show, eq, enumerate]

let to_string = function
  | Fast -> "fast"
  | Ultrafast -> "ultrafast"
;;

let of_string raw = List.find_opt (fun speed -> String.equal raw (to_string speed)) all

let not_above = function
  | Fast -> [ Fast ]
  | Ultrafast -> [ Ultrafast; Fast ]
;;
