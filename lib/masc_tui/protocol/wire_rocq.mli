type problem = Verification_specs_graphql_t.rocq_problem =
  | NO_REGISTRY
  | INVALID_REGISTRY
  | UNREADABLE_SOURCE
  | INVALID_REPORT
  | INVENTORY_CHANGED
  | INPUTS_CHANGED

type suite =
  { name : string
  ; namespace : string
  ; proof : string
  ; extraction : string
  ; listed : int
  }

type t =
  | Unavailable of problem
  | Not_run of suite list
  | Stale of problem * suite list
  | Verified of
      { verified_at : string
      ; coqc : string
      ; ocaml : string
      ; inputs_sha256 : string
      ; results : (suite * int) list
      }

val decode : Verification_specs_graphql_t.rocq_snapshot -> (t, string) result
(** Only a complete matching run may carry closure counts. A recorded
    failure is distinct from an absent or inconsistent GraphQL field. *)
