(** Read-only stream of the shared machine's completed screen publications.
    [GET /api/v1/machines/stream?machine=...] requires a [CanPlayMachine]
    bearer and stays scoped to the admitted workspace generation. The
    response includes its [X-Masc-Sse-Instance-Id]. A reconnect can supply
    that instance in the request. A retired instance is refused with 409.
    The stream cannot
    advance a machine, call a worker, or join a Play room.

    A connection first sends the latest available sample and follows its
    publication changes. Each [machine_frame] event carries the live route's
    JSON: the screen's format, size and blob reference, not its pixels. A
    view reads the PNG from [GET /api/v1/lane-addons/live/screen.png]
    (#49804). No attached worker or loaded machine yields
    [no_machine]. [unavailable] carries no frame and a further publication
    can recover the stream. When a read refused, the [unavailable] that opens
    the stretch carries the refusal's text as [detail], and the server logs it
    once for that connection; later refusals in the same stretch send nothing.
    The text is the same one the live route answers with in its 503 body. The
    [unavailable] that ends the stream of a replaced workspace has no detail.
    A viewer whose credential ended gets no last event.
    Reconnection starts with the latest sample. *)

val add_routes :
  sw:Eio.Switch.t -> clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t -> Http_server_eio.Router.t
