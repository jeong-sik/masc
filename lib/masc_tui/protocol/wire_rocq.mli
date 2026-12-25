type problem = Verification_rocq_graphql_t.rocq_problem =
  | NO_REGISTRY
  | INVALID_REGISTRY
  | UNREADABLE_SOURCE
  | INVALID_REPORT
  | INVENTORY_CHANGED
  | INPUTS_CHANGED

type suite = Rocq_registry.suite

type t =
  | Unavailable of problem
  | Not_run of suite list
  | Stale of problem * suite list
  | Verified of
      { verified_at : string
      ; prover : string
      ; ocaml : string
      ; inputs_sha256 : Agent_core_sha256.t
      ; results : (suite * int) list
      }

val decode :
  observed_at:float -> Verification_rocq_graphql_t.rocq_snapshot -> (t, string) result
(** Only a complete matching run may carry closure counts. A recorded
    failure is distinct from an absent or inconsistent GraphQL field. *)
