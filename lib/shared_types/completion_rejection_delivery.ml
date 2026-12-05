type t =
  | Awaiting_delivery
  | Delivered

let to_string = function
  | Awaiting_delivery -> "awaiting_delivery"
  | Delivered -> "delivered"

let of_string = function
  | "awaiting_delivery" -> Some Awaiting_delivery
  | "delivered" -> Some Delivered
  | _ -> None
