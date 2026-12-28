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
  | Names_keeper_or_agent of
      { argument : string
      ; scope : t
      }
  | Names_keeper_maybe_unregistered of
      { argument : string
      ; scope : t
      ; allowed_by : string
      }
  | Resolves_keeper
  | Carries_keepers
  | Own_keepers
