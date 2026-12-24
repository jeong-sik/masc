(** masc talking to somebody else's MCP server.

    The rest of masc answers MCP; this is the one direction that was
    missing. A Keeper's runtime does not have to be an MCP client for this
    to be worth anything -- masc connects, asks what tools are there, and
    offers them on its own surface, so a runtime that speaks no MCP at all
    reaches the same tools.

    It knows JSON-RPC over streamable HTTP and nothing about Keepers, OAuth,
    or where a token came from. A bearer string is handed in.

    Streamable HTTP means one POST can be answered two ways: a JSON body, or
    an event stream carrying the same message. Both are read here, because
    which one arrives is the server's choice and not something a caller
    should have to know. *)

type tool = {
  name : string;
  description : string;
  input_schema : Yojson.Safe.t;
  output : Mcp_output_contract.t;
  read_only : bool option;
      (** The server's own [annotations.readOnlyHint]. This is descriptive
          metadata, not independent authority for an external call or retry. *)
}

type tool_result = {
  is_error : bool;
      (** The server's own [isError], which is a tool that failed rather than
          a call that did not happen. A caller has to keep those apart: the
          first is an answer to show a model, the second is not. *)
  text : string;
      (** The content blocks joined. A block that is not text is named by its
          type rather than dropped, so a model is not shown a shorter answer
          than the one that arrived. *)
  contract : Mcp_output_contract.t;
      (** From the catalog used for this invocation, never result metadata.
          A direct legacy call with no discovery has no declaration. *)
  content : Yojson.Safe.t;  (** the blocks as they came, nothing removed *)
  structured_content : Yojson.Safe.t option;
      (** The server's [structuredContent], if supplied. Its JSON value can
          have any shape; it is not necessarily an object. *)
}

(** Why a {!post} has no response to give. The three differ in whether the
    request can have reached the server, which decides whether sending it
    again is safe and whether it can succeed. *)
type send_error =
  | Uncertain of string
      (** The request may have reached the server. Every failure of
          {!http_post} is this. *)
  | Unsent of string
      (** The request did not leave. The same request may succeed later. *)
  | Unsendable of string
      (** The request did not leave, and will not until the endpoint that
          sends it is fixed: a program or login it lacks, or a request it
          refuses to carry. *)

(** Text the server chose, kept in an error value. The server decides how
    long its error body or message is, and an error value goes on to logs,
    screens and a model's input, so it is cut once, here, at a UTF-8
    character boundary. The type is private: a value is made only by
    {!Server_text.of_string}, so no error carries a server's text uncut. *)
module Server_text : sig
  type t = private String_util.truncation

  val max_bytes : int
  (** 4096: the most bytes a value holds, the note on a cut included. *)

  val of_string : string -> t
  (** [s] unchanged when it fits; otherwise its first bytes, ending on a
      character boundary, and a note of how many bytes [s] had. *)

  val to_string : t -> string
end

type error =
  | Transport of string
      (** The answer was not read: an [Uncertain] send, or an operation
          deadline that had passed before the request. *)
  | Unsent of string
      (** An [Unsent] send: nothing was sent, and a later attempt may work. *)
  | Unsendable of string
      (** An [Unsendable] send: nothing was sent, and sending again fails the
          same way. *)
  | Unauthorized of { resource_metadata : string option }
      (** The server reported that it refused the token. [resource_metadata] is what its
          [WWW-Authenticate] pointed at, which is where an OAuth client goes
          to find out how to get a token this server would accept (RFC
          9728). Kept rather than folded into a status code because that
          pointer is the only part worth acting on. *)
  | Http of
      { status : int
      ; body : Server_text.t
      ; www_authenticate : string list
      ; bearer_error : string option
      ; required_scope : string option
      ; resource_metadata : string option
      }
      (** A non-401 HTTP failure. A 403 can carry an insufficient-scope
          challenge; retain it without treating it as a refreshable token. *)
  | Rpc of
      { code : int
      ; message : Server_text.t
      ; data : Yojson.Safe.t option
      ; http_status : int option
      }
      (** The server answered, and said no. *)
  | Input_required of
      { input_requests : Yojson.Safe.t option
      ; request_state : string option
      }
      (** The operation has not completed. The opaque request state and
          server input requests are retained; this client does not replay the
          operation or claim that it succeeded. *)
  | Tool_schema_changed
      (** The current catalog's input schema or read-only annotation differs
          from the bound one. Reported as a cause of [Before_tool_call]. *)
  | Tool_not_in_catalog
      (** The requested tool is absent from the live catalog checked before
          sending. Reported as a cause of [Before_tool_call]. *)
  | Before_tool_call of error
      (** Catalog discovery, binding validation or header preparation failed
          before the tool request was sent. The inner error preserves the cause. *)
  | Malformed of Server_text.t
      (** What was wrong with the answer. It can quote what the server sent,
          such as a version string or a parser's view of the body. *)

val error_to_string : error -> string

type scope_challenge = { required_scope : string option }

val insufficient_scope_challenge : error -> scope_challenge option
(** [Some { required_scope }] when [error] is an HTTP 403 carrying an RFC 6750
    Bearer [error="insufficient_scope"] challenge; [None] otherwise.
    Does not unwrap {!Before_tool_call}, so callers keep pre-send and
    post-send failure phases distinct. *)

(** How a request reaches the server. Injected so the wire contract can be
    exercised against recorded answers: a test that needs network is a test
    that does not run. *)
type post = {
  deadline_s : float;
  send :
    deadline:Monotonic_deadline.t ->
    url:string ->
    headers:(string * string) list ->
    body:string ->
    (Masc_http_client.response, send_error) result;
}
(** [deadline_s] bounds one catalog enumeration or tool operation. [send]
    must honor the supplied absolute deadline, including its remaining
    fractional seconds, and must not start a request after it expires.
    Recorded transports may supply their own sender without a network. *)

val http_post
  :  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t
  -> deadline_s:float
  -> post
(** The production transport for a caller that has a clock. Each tool
    operation shares [deadline_s] between its catalog discovery and tool
    request. A standalone {!list_tools} gets one enumeration window.
    Handshake requests each retain their own window. It
    cannot be built without a clock and a deadline: a tools/call is work a
    keeper turn is waiting on with the attempt watchdog off, so a server
    that accepts the connection and never answers is ended by this deadline
    or not at all. A caller with no clock (the web search tool, which runs
    curl as its other providers do) supplies a {!post} of its own, under the
    same rule: it must honor the supplied monotonic deadline. *)

type t

type catalog_binding =
  { input_schema : Yojson.Safe.t
  ; read_only : bool option
  }

type catalog_authority =
  | Unbound
  | Bound of catalog_binding option
      (** The schema and read-only hint bound to the caller's offer or
          approval. [None] means an older approval did not record them;
          bound calls then fail before sending in either protocol era. *)

val default_client_name : string
(** Default [clientInfo.name] used when a caller does not pass [?client_name]. *)

val default_client_title : string
(** Default [clientInfo.title] used when a caller does not pass [?client_title]. *)

val connect :
  ?client_name:string ->
  ?client_title:string ->
  ?user_agent:string ->
  post:post -> url:string -> access_token:string -> unit -> (t, error) result
(** Probe the stateless protocol with [server/discover], falling back to the
    older [initialize] handshake when the peer does not recognize the probe.
    Conflicting version declarations cannot select a protocol or trigger a
    second handshake. A well-formed legacy offer can still select initialization.
    A legacy session id, if the server minted one, is carried on later
    requests. Modern requests carry their version, client capabilities and
    [clientInfo] in each request instead. When [user_agent] is supplied and
    non-blank, every request sends it in the [User-Agent] header. *)

val connect_authorized_by_transport :
  ?client_name:string ->
  ?client_title:string ->
  ?user_agent:string ->
  post:post -> url:string -> unit -> (t, error) result
(** {!connect} for a [post] that writes the [Authorization] header itself,
    such as one that sends from the endpoint where the login lives. Requests
    on this connection carry no [Authorization] of their own: sent through
    {!http_post}, they reach the server without one and it refuses them. *)

val connect_anonymous :
  ?client_name:string ->
  ?client_title:string ->
  ?user_agent:string ->
  post:post -> url:string -> unit -> (t, error) result
(** {!connect} for a server that takes no credential, such as the one a
    desktop app opens on a loopback address. No request on this connection
    carries [Authorization], and nothing on it can be renewed: a 401 from
    such a server means it wants a credential this declaration does not
    hold. *)

val negotiated_protocol_version : t -> string
(** The version the {e server} named, not the one this offered. A server
    that names one this build does not speak is refused at {!connect}
    rather than being talked to in a dialect neither side agreed on. *)

val session_id : t -> string option

val discover_changes :
  ?client_name:string ->
  ?client_title:string ->
  ?user_agent:string ->
  post:post -> url:string -> access_token:string -> unit -> (t option, error) result
(** The same stateless discovery probe as {!connect}. [Ok None] means the
    peer would need legacy initialization. No session is opened for it. *)

val listen :
  transport:Mcp_client_listen.transport ->
  max_frame_bytes:int ->
  resources:string list ->
  on_closing:(unit -> unit) ->
  on_event:(Mcp_client_listen.event -> bool) ->
  t -> Mcp_client_listen.ending
(** One subscription on a discovered stateless connection. Only explicit
    resource identifiers and advertised list changes are requested. No tool
    calls, credential renewal or automatic resubscription. A legacy or
    transport-authorized connection never starts an outbound subscription.
    The owner must bound the wait for completion after [on_closing] signals
    a matching server cancellation. *)

type listing = {
  usable : tool list;
  refused : (string option * string) list;
      (** Tools the service lists and masc cannot use, each with why. [None]
          is a tool whose name does not read. A tool the service shows only
          in its own app is in neither list. *)
}

val cached_tools : t -> listing option
(** The complete catalog most recently returned by {!list_tools} on this
    session, if any. A tools change clears the cache before delivery and
    supersedes older enumerations. Never holds a partial page. *)

val list_tools : post:post -> t -> (listing, error) result
(** Read every page, treating cursors as opaque, including empty strings. A
    single deadline covers the entire enumeration. Expiry returns [Transport]
    without caching a partial catalog. Ambiguous tool declarations, including
    repeated schema fields and conflicting read-only hints, are [refused] and
    cannot be called. Header paths and name lookups belong to this catalog
    generation. *)

val offers : t -> Mcp_client_offer.features
(** Which of resources and prompts the server declared when the session
    opened. The four requests below send whatever this says; a caller that
    shows them to a model offers only what the server declared. *)

val list_resources : post:post -> t -> (Mcp_client_offer.resource list, error) result
(** Every page of [resources/list] under one deadline. A row that does not
    read refuses the whole answer as [Malformed]. Resource, prompt and
    tool listings all pass cursors through unchanged, including repeated
    and empty strings. *)

val read_resource :
  post:post -> t -> uri:string -> (Mcp_client_offer.contents list, error) result

val list_prompts : post:post -> t -> (Mcp_client_offer.prompt list, error) result
(** Every page of [prompts/list], as {!list_resources}. *)

val get_prompt :
  post:post ->
  t ->
  name:string ->
  arguments:string Mcp_client_offer.Prompt_arguments.t ->
  (Mcp_client_offer.prompt_result, error) result
(** [arguments] is left out of the request when empty. *)

val call_tool :
  post:post ->
  ?catalog_authority:catalog_authority ->
  t ->
  name:string ->
  arguments:Yojson.Safe.t ->
  (tool_result, error) result
(** Catalog discovery and the tool request share one [post.deadline_s]
    window. Discovery and deadline checks before the send claim report
    [Before_tool_call]. *)

type state_only_continuation
(** In-memory, single-use continuation of one modern tools/call. It binds
    the original client, tool, arguments, catalog authority and deadline.
    Server state is opaque and is not exposed to the caller. *)

type state_only_step =
  | Tool_completed of tool_result
  | Tool_continuation of state_only_continuation

type continuation_error =
  | Continuation_consumed
  | Continuation_failed of error

val start_tool_with_continuation :
  post:post ->
  ?catalog_authority:catalog_authority ->
  t ->
  name:string ->
  arguments:Yojson.Safe.t ->
  (state_only_step, error) result
(** Execute once and retain a modern [input_required] response containing
    only [requestState]. Server input requests are not handled by this API
    and remain an {!Input_required} error. The actual offered schema and hint
    are captured even for an unbound initial call. The continuation is not
    durable. The initial catalog and tool request start one shared deadline. *)

val resume_tool_with_state :
  post:post -> state_only_continuation -> (state_only_step, continuation_error) result
(** Retry exactly the bound request with the server's opaque state and a new
    JSON-RPC ID. Refresh and compare the live tool catalog before sending.
    Validation happens before a single caller claims the
    continuation; once claimed for transmission it cannot be reused, even
    if the response is lost. A failed continuation does not prove the
    original operation had no effect. The original deadline also covers
    catalog refresh and all later continuations; resuming does not renew it. *)

type interactive_error =
  | Initial_failure of error
  | Interrupted of Mcp_client_input.stop
      (** The initial call reached the service. A later pre-send error or
          refusal never grants permission to repeat the first call. *)

val call_tool_interactive :
  post:post ->
  catalog_authority:catalog_authority ->
  handler:Mcp_client_input.handler ->
  t ->
  name:string ->
  arguments:Yojson.Safe.t ->
  (tool_result, interactive_error) result
(** Opt in to form elicitation for these modern [tools/call] requests only.
    A handler must validate the schema, collect explicit user input and
    confirm the same connection. Even a state-only round needs an explicit
    [Resume]. The same deadline and single-use binding govern all rounds,
    with a new JSON-RPC id and a fresh catalog check on each continuation.
    Legacy sessions do not advertise or fulfill server input requests. *)
