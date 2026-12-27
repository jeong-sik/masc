(** Sending an SSE event that tells of something that has already happened.

    The event is not part of what it tells of, so a broadcast that raises does
    not fail the caller. It leaves one count on [keeper_sse_broadcast_failures],
    labelled with the event and the Keeper it is about, and one WARN line. *)

val send : event:string -> ?keeper_name:string -> (unit -> unit) -> unit
(** [send ~event broadcast] runs [broadcast], which sends the event of type
    [event]. {!Eio.Cancel.Cancelled} propagates. *)

val send_from_writer : event:string -> ?keeper_name:string -> (unit -> unit) -> unit
(** {!send} for a caller inside the write it tells of: under the write's lock,
    or with bookkeeping still to do. A cancellation raised there would skip
    that bookkeeping, so it is counted and logged like any failure. The
    caller's next suspension still sees it. *)

val report_failure : event:string -> ?keeper_name:string -> exn -> unit
(** The count and the line, for a caller that also answers with what was
    raised. *)
