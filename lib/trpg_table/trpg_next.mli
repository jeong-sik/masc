(** The story of the campaign that follows one that ended. *)

val request : system:string -> fits:(Yojson.Safe.t -> bool) -> tallies:Trpg_tally.t list -> Trpg_state.t ->
  Yojson.Safe.t option
(** While the ended campaign asks for it: {!Trpg_state.next_request}.
    [tallies]: the last campaigns, newest first. The oldest are left out until
    the request fits. *)

type written = {
  premise : string;
  goal : string;
  ruleset : Trpg_ruleset.t;  (** One of the package, played by the numbers that the answer narrowed. *)
}

val written : Yojson.Safe.t -> (written, string) result
(** The answer, or why no campaign opens from it. *)
