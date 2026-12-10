(** One patchbay cable's Keeper wakes ([Query.patchbayCableWakes]).

    A cable that wakes a Keeper now or at its next tick asks the schedule
    ledger for a one-shot wake, naming {!Patchbay_runtime.wake_requester_id}
    of its (patch, cable) pair as the requester. This field reads those
    schedules back, newest first. The ledger stays the only record: nothing is
    stored here.

    A cable whose wake the engine merged into another cable's wake for the
    same Keeper and event has no schedule of its own, and a [carry] cable
    writes a receipt instead of a schedule. Neither shows a wake here. The
    ledger drops a finished schedule after [schedule.terminal_retention_days],
    so a wake older than that is gone from here too.

    @stability Evolving *)

type wake =
  { schedule_id : string
  ; keeper_name : string option
      (** [None] when the stored payload names no Keeper it can read. *)
  ; requested_at : float
  ; due_at : float
  ; status : Schedule_domain.schedule_status
  }

type wakes =
  { newest : wake list
      (** At most the [limit] asked for, newest [requested_at] first. *)
  ; total : int  (** Every wake the ledger still holds for the cable. *)
  }

type outcome =
  | Wakes of wakes
  | Ledger_unreadable of string
      (** The ledger's bytes yield no state. The detail says why. *)

val wakes_of_state :
  Schedule_store.state -> patch_id:string -> cable_id:string -> limit:int -> wakes
(** The cable's wakes in [state]. Schedules of the same cable id in another
    patch are not its wakes. Ties in [requested_at] fall back to
    [schedule_id], so the order does not depend on the ledger's. *)

val read :
  Workspace_utils.config -> patch_id:string -> cable_id:string -> limit:int -> outcome

val make_field :
  read:('ctx -> patch_id:string -> cable_id:string -> limit:int -> (outcome, string) result) ->
  ('ctx, unit) Graphql.Schema.field
(** [limit] below one is answered with a GraphQL error, as is a [read] that
    returns [Error]. Must be called once: it registers union members. *)
