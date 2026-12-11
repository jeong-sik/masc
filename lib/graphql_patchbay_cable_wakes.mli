(** One patchbay cable's Keeper wakes ([Query.patchbayCableWakes]).

    A cable that wakes a Keeper now or at its next tick asks the schedule
    ledger for a one-shot wake, naming {!Patchbay_runtime.wake_requester_id}
    of its (patch, cable) pair as the requester. This field reads those
    schedules back, newest first. The ledger stays the only record: nothing is
    stored here.

    Cables that asked for the same wake share one schedule. Its routing
    receipt names each contributing cable. A standalone [carry] writes
    its receipt in the Keeper's carry file and has no schedule. The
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

val cable_requester_ids : Schedule_domain.schedule_request -> string list
(** Requester IDs to match against saved cables. A receipt must belong to the
    system schedule's actual primary requester. Each contributing cable shares
    the schedule. A system request without a receipt names only its requester. *)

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
