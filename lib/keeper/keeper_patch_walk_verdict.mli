(** The verdict tool of a walk's review stage (RFC
    a-patch-cable-runs-a-named-keeper-walk §3.7). A reviewer is offered it as
    {!Patch_walk_laws.Offer_verdict}, the first tool of
    {!Patch_walk_laws.stage_tools} for [Stage_review], and no other stage is.
    It is no {!Patch_walk_laws.walk_tool}, so no [[[walks]]] table can name
    it.

    Each review makes one of its own, so a verdict is on that review's draft
    and on no other. *)

type t

val name : string
(** ["patch_walk_verdict"]: the tool's name, and the name of its definition
    under [config/tools]. *)

val make : unit -> (t, Tool_bridge.schema_error) result

val tool : t -> Agent_core.Tool.t
(** A call with [{"verdict":"pass"}] records {!Patch_walk_laws.Pass}; one
    with [{"verdict":"block","reason":<name>}] records
    {!Patch_walk_laws.Block} of the reason {!Patch_walk_names} gives that
    name. Any other input records nothing and fails the call with what a
    call must hold: [reason] is required with [block] and refused with
    [pass], and no other member is read. *)

val run_failed : t -> unit
(** One model run of the review failed: a lane candidate's attempt, after
    which the lane may hand the review to its next candidate. If a verdict
    was recorded by then, the review is cut from here on, whatever a later
    run records or leaves out. A run that failed before any verdict changes
    nothing: the next run reviews from the start. *)

type reading =
  | Recorded of Patch_walk_laws.verdict list
      (** Every verdict recorded, in the order the calls came.
          {!Patch_walk_laws.verdict_outcome} decides over the whole list:
          one verdict decides, none or more than one fails the review. *)
  | Cut_after_a_verdict
      (** A run recorded a verdict and then failed ({!run_failed}). That
          verdict is no review's: the run that made it did not end, and no
          later run made it. *)

val read : t -> reading

val verdict_of_input : Yojson.Safe.t -> (Patch_walk_laws.verdict, string) result
(** What {!tool} reads of a call's input. *)
