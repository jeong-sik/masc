type t = Seat_order_laws.seat_class =
  | Priority
  | Standard
  | Background

let to_string = function
  | Priority -> "priority"
  | Standard -> "standard"
  | Background -> "background"
;;
