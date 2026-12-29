(* See the interface. *)

type t =
  | Workspace
  | State_readers
  | Keeper of Authz_types.Engine_name.t
  | Operators
