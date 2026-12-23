(** The fleet events of {!Fleet_stream} as Server-Sent Events.

    [GET] {!Fleet_stream.stream_path} — the connection's first scan is the first
    frame ([Snapshot], or [Unavailable_snapshot] when that scan failed). After
    that a frame is sent when a later scan differs from what this connection
    was told. A frame's [id] is its position in the connection, from 1.

    The fleet is scanned only while a connection is open: once when it opens,
    then again when a source of the reading changes. Connections that ask at
    the same moment share one scan. The response writes its keepalive comment
    after a quiet interval ({!Server_sse_response.respond}), so a reader can
    tell a quiet fleet from a dead connection.

    The route takes the same read authorization as the other operator reads
    ({!Server_route.Read_auth}). A client that sends [expected_base_path] and
    [expected_masc_root] is refused before the first frame when the server
    holds another workspace, and a connection ends when its workspace is
    replaced. *)

val can_change_the_reading : Server_observation_input.t -> bool
(** The changes a connection scans again after. A shutdown fence raised or
    lifted is announced as a turn change, as every turn is, so it is read with
    the next row. *)

val follow :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  changes:unit Eio.Stream.t ->
  scan:(unit -> Fleet_stream.fleet) ->
  send:(string -> unit) ->
  unit
(** One connection: scans now and after each entry of [changes], and gives
    [send] the frames the outcomes owe it. A scan that raises or runs out of
    time is told once and retried. Runs as a daemon of [sw]. *)

val add_routes :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t ->
  Http_server_eio.Router.t
