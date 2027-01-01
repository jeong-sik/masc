(** MASC MCP Types - Domain Model (facade) *)
include Ids
include Types_core
include Types_auth

(** Automatic claims carry the same typed error as explicit claims.
    Scheduling depends on both the task types and the domain errors. *)
type claim_next_result =
  | Claim_next_claimed of {
      task_id : string;
      title : string;
      priority : int;
      description : string;
      contract : task_contract option;
      released_rejection_verification_id : string option;
      message : string;
    }
  | Claim_next_no_unclaimed
  | Claim_next_error of masc_error
