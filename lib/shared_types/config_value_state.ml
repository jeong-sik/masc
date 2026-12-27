type t =
  | Optional_unset
  | Inherited
  | Written_as_shipped
  | Written_unlike_shipped
  | Written_unshipped
[@@deriving enumerate]

let to_string = function
  | Optional_unset -> "optional_unset"
  | Inherited -> "inherited"
  | Written_as_shipped -> "written_as_shipped"
  | Written_unlike_shipped -> "written_unlike_shipped"
  | Written_unshipped -> "written_unshipped"
;;

let of_string word = List.find_opt (fun state -> String.equal (to_string state) word) all
