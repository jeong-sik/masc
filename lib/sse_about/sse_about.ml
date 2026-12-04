(* See the interface. *)

type t =
  | Workspace
  | Keeper of Authz_types.Engine_name.t
  | Operators
