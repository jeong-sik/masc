type t =
  | Awaiting_delivery
  | Delivered
[@@deriving enumerate]

let to_string = function
  | Awaiting_delivery -> "awaiting_delivery"
  | Delivered -> "delivered"

(* Read back through [to_string], so each word is spelled once. *)
let of_string word = List.find_opt (fun delivery -> String.equal (to_string delivery) word) all
