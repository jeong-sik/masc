(** Signals that the open background runs of a Keeper changed: a record was
    written to or removed from the active inventory. Signal-only: consumers
    ask [Query.asyncRequests] again. A broadcast exception is counted and logged;
    {!Eio.Cancel.Cancelled} propagates. *)

val requests_changed_event : string

val requests_changed : keeper_name:string -> unit
(** [keeper_async_requests_changed]: the record of an open run of the Keeper
    was written or removed, or may have been (a write whose publication is
    uncertain). *)
