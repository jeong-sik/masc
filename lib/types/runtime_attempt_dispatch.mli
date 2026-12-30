(** Whether a runtime-lane candidate attempt reached its provider or client.

    The runtime walk refuses some candidates before invoking anything (a
    candidate missing from the runtime table, a tool surface the candidate
    cannot carry, a provider config it cannot dispatch under). Those refusals
    are typed attempt errors like any other, but the error is the walk's own
    verdict, not the candidate's answer. Consumers that attribute an error to
    the runtime that produced it read this value; the error alone cannot tell
    the two apart.

    Lives in [masc_types] so both the keeper walk (library [masc]) and the
    task-side reviewer hook ([masc.task_handlers], which [masc] depends on)
    name the same closed sum. [Keeper_attempt_dispatch] in the keeper layer
    re-exports it. *)

type t =
  | Dispatched
      (** The candidate's provider was invoked or its client began writing
          the turn input. An interrupted write still counts. An error may be a
          complete refusal or an unknown outcome; invocation alone does not
          prove that a response was received. *)
  | Rejected_before_dispatch
      (** The provider was not invoked or the official client never began
          writing this turn input. Client setup alone is not a turn. *)

(** Log rendering: ["dispatched"] or ["rejected_before_dispatch"]. *)
val to_string : t -> string

type continuation = Next_may_dispatch | Original_must_resolve
(** Host request disposition after a typed attempt failure, checked by the
    runtime walk before admitting another candidate. It does not reclassify
    whether the failed candidate reached its provider. *)
