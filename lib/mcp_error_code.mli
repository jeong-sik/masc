(** JSON-RPC 2.0 + MCP server-defined error code variant.

    Closed sum type. Adding a new variant requires RFC-level discussion;
    there is no [Other] escape hatch by design — the absence forces
    contributors to either reuse {!Internal_error} (and accept the lint
    comment requirement) or RFC the new code.

    Wire codes follow JSON-RPC 2.0 §5.1:
    - Well-known: -32700, -32600, -32601, -32602, -32603
    - Implementation-defined: -32000 to -32099 (server) *)

type t =
  | Parse_error           (** -32700 — JSON parse failed at the transport layer. *)
  | Invalid_request       (** -32600 — request was not a well-formed JSON-RPC object. *)
  | Method_not_found      (** -32601 — method/tool name unknown to the server. *)
  | Invalid_params        (** -32602 — params do not match the method schema. *)
  | Internal_error        (** -32603 — last-resort catch-all.  PRs MUST justify
                              in a code comment why no specific variant fits. *)
  | Auth_error            (** -32001 — unauthenticated or token rejected. *)
  | Not_ready             (** -32002 — server is starting up; [Retry-After] header
                              SHOULD be hinted by the response factory. *)
  | Provider_timeout      (** -32003 — upstream LLM/tool provider stalled past
                              the call-site budget. *)
  | Tool_dispatch_failure (** -32004 — tool exists and was dispatched but
                              execution failed at runtime. *)
  | Backpressure_shed     (** -32005 — mailbox / pool capacity exceeded;
                              client SHOULD resume via Last-Event-ID. *)
  | Session_evicted       (** -32006 — session lifecycle terminated by server
                              policy (oldest-eviction at cap, idle timeout). *)
  | Insufficient_scope    (** -32007 — the OAuth access token's role lacks the
                              permission the called tool needs, and a wider
                              scope would grant it. HTTP 403; the response
                              carries a [WWW-Authenticate] [insufficient_scope]
                              challenge (MCP 2026-07-28 Scope Challenge
                              Handling). *)
  | Header_mismatch
  | Missing_required_client_capability
        (** -32021 — the request needs a capability its own [_meta] does not
            declare. Fixed by MCP revision 2026-07-28; the response names what
            is missing in [data.requiredCapabilities]. *)
  | Unsupported_protocol_version
        (** -32022 — the request declared a protocol version this server does
            not implement.

            The code and the accompanying [data] shape are fixed by MCP
            revision 2026-07-28 (Versioning and Compatibility, Protocol
            Version Negotiation), which states the server MUST answer an
            unsupported version with this error listing the versions it does
            support. Build the body with
            {!unsupported_protocol_version_body} rather than
            {!jsonrpc_error_body} so the mandated [data.supported] and
            [data.requested] fields are present: a 4xx whose body carries no
            recognized modern error is what the same revision tells clients
            to read as a legacy (initialize-handshake) server. *)
  | Quiet of { reason : string ; recovered : bool }
        (** -32099 — last-resort silent-skip annotation.

            "Skipping is OK here" must be DECLARED — never inferred.
            [reason] is non-empty operator-visible text describing why the
            skip is intentional; [recovered] discriminates self-healed
            (true: a fallback succeeded) from data-loss (false: the
            failed operation produced no observable downstream effect). *)

val to_wire_code : t -> int
(** [to_wire_code t] returns the integer JSON-RPC error code that goes
    into the [error.code] slot of the response. Stable across releases
    — clients pin on these integers. *)

val of_wire_code : int -> t option
(** Inverse of {!to_wire_code} for well-known codes.

    [None] for codes outside the closed variant, including any
    [-32099 Quiet] response (the [reason]/[recovered] payload is not
    derivable from the integer alone). *)

val to_wire_message_default : t -> string
(** Default English [error.message] string. Callers may override by
    passing a more specific message to {!respond_mcp_error}; this is
    the fallback when the caller has nothing better to say.

    These strings are operator-visible in JSON bodies — keep them stable
    across builds so grep alerts remain valid (matches the existing
    {!Server_mcp_transport_http_respond} contract for [respond_not_ready]).
*)

val allows_null_request_id : t -> bool
(** Whether a response carrying this code may leave [id] null. True for
    [Parse_error], [Invalid_request] and [Unsupported_protocol_version],
    whose rejection happens before the request id can be read. Exhaustive
    over [t]: adding a code requires choosing its request-id policy. *)

val is_http_error_response : Yojson.Safe.t -> bool
(** Classify a transport error response by its explicit [id = null] and
    integer [error.code]. The code must be recognized by {!of_wire_code}
    and allow a null request id according to {!allows_null_request_id}.
    Missing or malformed fields, a non-null id and unknown codes return
    [false]. This classification does not validate the rest of the envelope. *)

val to_http_status : t -> Httpun.Status.t
(** Mapping from error code to HTTP status, colocated with the variant
    so the transport cannot drift from envelope semantics.

    [Quiet _] returns [`OK] — by definition a quiet skip is not a
    failure response, and embedding the [Quiet] envelope in a 200
    response body lets clients see the declaration without HTTP
    error-handling kicking in. *)

val all : t list
(** Enumerable list of every constructor, with a canonical exemplar for
    [Quiet] (reason = ["<exemplar>"], recovered = false). Used by
    [test/test_mcp_error_code.ml] to assert wire-code uniqueness. *)

val error_body :
  ?id:Yojson.Safe.t -> ?data:Yojson.Safe.t -> code:t -> string -> Yojson.Safe.t
(** A JSON-RPC 2.0 error response. [id] is null unless given (§5.1), and there
    is no [data] member unless given. *)

val jsonrpc_error_body : t -> message:string -> string
(** {!error_body} with a null id, as text. *)

val jsonrpc_error_body_with_id :
  t -> id:Yojson.Safe.t -> message:string -> string
(** {!error_body} with the caller's [id], as text.
    For a rejection raised after the request id has been read, which JSON-RPC
    2.0 §5 requires to echo it -- see {!allows_null_request_id}. *)

val unsupported_protocol_version_body :
  requested:string -> supported:string list -> string
(** [unsupported_protocol_version_body ~requested ~supported] returns the
    complete JSON-RPC 2.0 error response mandated by MCP revision 2026-07-28
    for a version the server does not implement: code [-32022], message
    ["Unsupported protocol version"], and a [data] object carrying
    [supported] (the versions this server accepts) and [requested] (the
    version the client asked for).

    [id] is null because the rejection happens at the transport header, before
    the JSON-RPC body — and therefore the request id — has been read. That is
    the JSON-RPC 2.0 §5 condition for a null id, and matches
    {!allows_null_request_id} for this code.

    [supported] is passed in rather than read here: this module sits below the
    transport that owns the version list, and inverting that would point the
    error vocabulary at the transport. *)

val pp : Format.formatter -> t -> unit
(** Pretty-printer for test failures and operator diagnostics. *)
