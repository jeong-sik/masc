(** A stream that answers one query: the whole answer at once, then again each
    time the answer may have changed. *)

type answer =
  | Refused of string
  (** The query cannot be read. The reason is sent as [{"error": …}] and the
      stream ends. *)
  | Last of string
  (** The frame is sent and the stream ends, so that the client connects
      again. For an answer that part of a read is missing from. *)
  | Until_change of
      { frame : string
      ; next_change_at : float option
      (** When the answer changes with nothing written, in Unix time. *)
      }

val add_route :
  sw:Eio.Switch.t ->
  clock:_ Eio.Time.clock ->
  path:string ->
  topics:Sse_event.Types.dashboard_observation_topic list ->
  request:(Httpun.Request.t -> ('request, string) result) ->
  reader:(config:Masc.Workspace.config -> 'request -> unit -> answer) ->
  Http_server_eio.Router.t ->
  Http_server_eio.Router.t
(** [GET path]. [request] reads the query of the HTTP request, and an [Error]
    is a 400. The request must name this run of the server
    ({!Server_observer_instance.admit}).

    [reader ~config request] is made once for a connection. It is called at
    once, after a change of one of [topics] the caller may read, and at
    [next_change_at]. A change during a read or a send is read again.

    The subscription and the timer end with the response. *)

val concerns :
  topics:Sse_event.Types.dashboard_observation_topic list -> Masc.Sse.external_event -> bool
(** Whether the event says that one of [topics] changed. *)

val subscription_prefix : string -> string
(** The prefix of the {!Masc.Sse} subscriptions of the open streams of a path. *)
