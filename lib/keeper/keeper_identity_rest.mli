(** [keeper_identity_rest]: the REST reads a service's declaration offers,
    sent by masc with a key out of the Keeper's own secrets
    (docs/rfc/RFC-a-keeper-reads-a-services-rest-api-with-a-key-of-its-own.md,
    sections 2.2 to 2.5 and 2.8).

    A REST read is not a tool call and not an MCP call. It changes nothing on
    the service, so it asks for no approval. The model names the service, the
    read and the read's arguments, and chooses no address and no header: the
    address is built from the declaration, with each argument
    percent-encoded into its place ({!Keeper_rest_address}), and the one
    header masc adds is the declared key. The key is the entry of this
    Keeper's secrets the declaration names, read once. An entry of the
    Keeper's own is read on every runtime, because it is the Keeper's own. An
    entry of the shared scope is read only when the commands of this Keeper's
    runtime receive it ({!Keeper_identity_rest_key}). The value in the header
    is the value scrubbed from the answer.

    The call is admitted when it is made ({!Keeper_identity_rest_call.admit}):
    the service is declared with a [rest] table, the switch store reads and
    an operator has not switched the service off for this Keeper, and for a
    read the read is declared and the arguments fit. Each is decided before
    any request is sent. A [list] passes the first two and sends nothing.

    The key is read after these and once the read has a way to the service,
    so a secret is read only when a request is about to be sent.

    What the service answers first loses every field its read does not
    declare, when the read declares any ({!Keeper_rest_answer.outcome_of}).
    It is then redacted, the Keeper's other secrets first and the key second,
    and only after that is it cut, stored or shown through
    {!Keeper_identity_tools.project} as an attached service's answer is. The
    body of a failure is redacted the same way and then cut
    ({!Keeper_rest_answer}). No response header reaches the model. Two
    things are read from a header and handed on reduced: a byte answer is
    named by the type and subtype of its content type alone
    ({!Keeper_rest_answer.media_type}), and a 429's Retry-After is told only
    when it is delay-seconds, digits alone. An answer whose body the service
    compressed is refused ({!Keeper_rest_answer.Compressed}): the client
    decodes only what the request asked for, and this read does not ask.

    Every failure is recorded as proving no effect, and no exception leaves
    [handle]: one is caught inside and recorded at the same place. A
    cancellation is not a failure and still unwinds the fiber, as it does
    everywhere in masc. *)

type failure = { message : string; later : bool }
(** How a failure of a read reaches the model and how it is recorded: what
    it says, and whether the same read may answer later. [later] is the
    model's [recoverable], and decides the class the execution is recorded
    under: a dependency that did not answer when the same read may answer
    later, and a runtime failure when it cannot. A rate limit, a server
    error, a timeout and a connection failure may answer later. 401, 403,
    any other 4xx, any 3xx and a body over the limit cannot. *)

val failure_of : Keeper_rest_answer.failure -> shown:string option -> failure
(** The words of a failure. [shown] is the start of the service's own body,
    redacted and cut by the caller; [None] when nothing of it is to be
    shown. This redacts nothing itself. *)

val exception_words : redacted:(string -> string) -> exn -> string
(** The words an exception caught inside [handle] is recorded with: the
    exception's own text through [redacted], cut as a failure's body is.
    Should [redacted] raise, the exception is named and its words left out,
    since they may hold the key: a second exception must not leave
    [handle]. *)

type transport =
  url:string ->
  headers:(string * string) list ->
  timeout_sec:float ->
  (Masc_http_client.response, Masc_http_client.failure) result
(** The read's own way to a service: one request's address, headers and
    timeout in, and the typed result of {!Masc_http_client.request} out. The
    attached services' transports are not widened for it. A test injects
    one that records, and nothing in a test reaches a network. *)

type 'clock http_request =
  ?clock:([> float Eio.Time.clock_ty ] as 'clock) Eio.Resource.t ->
  ?timeout_sec:float ->
  ?max_body_bytes:int ->
  ?resolved_addresses:Eio.Net.Ipaddr.v4v6 list ->
  ?path_encoding:[ `Default | `Unreserved ] ->
  method_:Masc_http_client.Pool.http_method ->
  url:string ->
  headers:(string * string) list ->
  ?body:string ->
  unit ->
  (Masc_http_client.response, Masc_http_client.failure) result
(** {!Masc_http_client.request} as a type, so that the production transport
    can take the function as a parameter. *)

val production :
  clock:([> float Eio.Time.clock_ty ] as 'clock) Eio.Resource.t ->
  request:'clock http_request ->
  unit ->
  transport
(** The transport of a running server. It sends one GET with [path_encoding]
    [`Unreserved], so an argument's escaped [%2B] is not turned into [+] on
    the way, and bounds the body by {!Tool_blob_store.max_served_bytes}. It
    takes the request function as a parameter so that a test can put a
    recording one there and see what this passes. *)

val handle :
  config:Workspace.config ->
  keeper_name:string ->
  ?transport:transport ->
  ?clock:float Eio.Time.clock_ty Eio.Resource.t ->
  inline_ceiling_bytes:(unit -> int) ->
  args:Yojson.Safe.t ->
  unit ->
  Keeper_tool_execution.t
(** One call of the tool. [transport] is a test's; without one the read goes
    through {!production} on [clock], or the process's clock. A process with
    no clock makes no request and says so. The request runs under
    [keeper_oauth.request_timeout_sec], as the attached services' requests
    do.

    A call that fails a check is refused before anything is sent, as a
    policy rejection. A read that answers returns the answer in the
    execution's blocks: text inline, its beginning and a marker when it is
    over [inline_ceiling_bytes], and bytes as an artifact the model reads by
    address. A read that does not answer is recorded as a dependency that
    did not answer when the same read may answer later, and as a runtime
    failure when it cannot. *)
