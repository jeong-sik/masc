(* See the interface. *)

type t =
  | Private_read
  | Private_mutate
  | Sandbox_or_stop
  | Operator_admin

type column =
  | No_keeper
  | Names_keeper of
      { argument : string
      ; scope : t
      }
  | Resolves_keeper
  | Carries_keepers
  | Own_keepers
