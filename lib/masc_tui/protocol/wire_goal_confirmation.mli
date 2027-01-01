(** The proof a person confirms a Goal with, read by [GET /graphql], and the
    confirmation itself, sent by [POST /graphql]. *)

type proof = {
  goal_node_id : string;  (** [Goal.id], the id the mutation takes. *)
  criterion_revision : string;
  request_id : string;
  verification_run_id : string;
  actor : string;
  recorded_at : string;  (** RFC 3339, as the server wrote it. *)
  evidence : string;
}

type standing =
  | Proven of proof
  | Confirmed_unfinished of proof
      (** The confirmation is recorded and the Goal still waits: the server
          stopped between the two. Confirming again finishes it. *)
  | Unproven  (** Nothing proves the Goal under the criterion it has now. *)
  | Not_waiting
      (** The Goal left the phase that waits for a confirmation, for example
          because another person confirmed it. *)

val read_path : node_id:string -> string
(** [GET /graphql] path for the proof of the Goal with this Node id. *)

val decode_standing : node_id:string -> Yojson.Safe.t -> (standing, string) result
(** A missing or different Node, an incomplete proof identity and an
    unreadable ledger cannot establish the standing of this Goal. *)

val confirm_body : proof -> Yojson.Safe.t
(** [POST /graphql] body of [Mutation.confirmGoal], naming exactly this proof.
    The server refuses it when the Goal has another proof by then. *)

val decode_confirmed : proof -> Yojson.Safe.t -> (unit, string) result
(** Accept only this Goal in the completed phase with the same human-confirmed
    proof. Preserve the server's own reason for a refusal. *)
