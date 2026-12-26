(* Typed tool dispatch outcome.
   See dispatch_outcome.mli for the contract. *)

type t =
  | Handled
  | No_handler
[@@deriving show, eq]

let of_law = function
  | Tool_dispatch_laws.Outcome_handled -> Handled
  | Tool_dispatch_laws.Outcome_no_handler -> No_handler
;;

let to_string = function
  | Handled -> "handled"
  | No_handler -> "no_handler"
;;
