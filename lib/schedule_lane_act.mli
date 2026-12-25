(** The Lane act of a schedule's current occurrence, for the two that settle or
    replace the occurrence: the runner's consumer and the schedule tools. *)

val request_id : Schedule_domain.schedule_request -> string option
(** The request id of every receipt that the occurrence's act gets, which is the
    occurrence's id. [None] when the schedule hands over no Lane act. *)

val may_have_begun : Workspace_utils.config -> Schedule_domain.schedule_request -> bool
(** Whether a worker may have been called with the occurrence's act. Receipts
    that could not be read say nothing, so then it may have. [false] when the
    schedule hands over no Lane act. *)

val acts_as : Schedule_domain.actor -> Lane_addon_sources.access * Keeper_access.caller
(** Whom the acts of a schedule with this scheduler are judged as, by what they
    may do now. A row names its scheduler and no credential. An operator's row
    names a person, also when a Keeper bears the same name. Any other row names
    the Keeper whose turn made it, or else the person or service whose call
    did. *)
