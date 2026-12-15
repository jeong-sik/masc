(** One outbound MCP notification stream. It never invokes a tool, reads a
    resource, or interprets a remote message as a business event. *)

type filter = Mcp_transport_protocol.subscription_filter
type capabilities
val none : capabilities
val offered : Yojson.Safe.t -> capabilities
(** Read the server/discover result. Missing or ambiguous capability flags
    do not authorize a notification type. *)

val select : capabilities -> resources:string list -> filter
(** All advertised list changes, plus only explicitly selected identifiers
    when the server offers per-resource subscriptions. *)

type event =
  | Acknowledged of filter
  | Tools_changed
  | Prompts_changed
  | Resources_changed
  | Resource_updated of string

type ending =
  | Unsupported
  | Refused of int
  | Invalid_stream
  | Frame_too_large
  | Disconnected
  | Cancelled
  | Completed
  | Stopped

type transport = {
  stream :
    url:string ->
    headers:(string * string) list ->
    body:string ->
    on_response:(status:int -> headers:(string * string) list -> unit) ->
    on_chunk:(string -> unit) ->
    unit;
}
(** The response callback precedes any body chunk. Returning without a
    matching completion signals a disconnect. Cancellation belongs to the
    owner of the stream. *)

val http :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  idle_timeout_sec:float -> transport

val run :
  transport:transport ->
  max_frame_bytes:int ->
  url:string ->
  headers:(string * string) list ->
  body:string ->
  id:int ->
  requested:filter ->
  on_closing:(unit -> unit) ->
  on_event:(event -> bool) ->
  ending
(** Called by [Mcp_client.listen]. A false callback result stops the
    stream. [on_closing] starts the owner’s deadline for a final response.
    Acknowledgement can narrow the request but cannot add a type
    or a resource. All notifications and completion refer to this id. *)
