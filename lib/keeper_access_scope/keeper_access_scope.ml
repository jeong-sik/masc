(* See the interface. *)

type t =
  | Private_read
  | Private_mutate
  | Sandbox_or_stop
  | Operator_admin
