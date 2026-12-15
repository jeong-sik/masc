(** Server_routes_http_routes_artifacts — HTTP surface for the
    tool blob store.

    Tool outputs externalised by [Tool_bridge.maybe_externalize]
    live in [<workspace-base-path>/.masc/tool_blobs/<sha[0..1]>/<sha>];
    the dashboard UI displays the marker preview by
    default and lazy-fetches the full bytes via:

    {v GET /api/v1/artifacts/<sha256> v}

    Response (200): JSON envelope
    {[
      { "sha256": ..., "bytes": <int>, "mime": "text/plain",
        "content": "<the bytes>" }
    ]}

    Errors:
    - 400 — malformed sha256 (not 64 lowercase hex chars)
    - 404 — sha256 not in store
    - 413 — artifact exceeds the 32 MiB whole-response limit
    - 503 — stored artifact unreadable

    The JSON route is HTTP/1 only; the H2 gateway serves only the raw-bytes
    [GET /api/v1/artifact-bytes/<sha256>]. *)

val blob_response :
  base_path:string -> sha256:string -> Yojson.Safe.t * Httpun.Status.t
(** Look up [sha256] in the on-disk blob store
    ([<base_path>/.masc/tool_blobs/]) and return the
    JSON envelope plus the HTTP status code:

    - [`OK] when the blob is present (envelope contains the
      [content] bytes verbatim);
    - [`Not_found] when the sha is well-formed but absent
      from the store.

    Oversized artifacts return [`Payload_too_large]. Store inspection, read,
    and integrity failures return [`Service_unavailable]. Cancellation
    propagates. *)

val artifact_read_permission : Masc_domain.permission
(** Operator-only authority required to dereference exact tool-output bytes. *)

val maximum_artifact_response_bytes : int
(** Upper bound for either whole-body HTTP artifact response. *)

val too_large_response : int -> int -> Yojson.Safe.t
(** Typed JSON body for an artifact exceeding the HTTP response bound. *)

val artifact_bytes :
  base_path:string ->
  sha256:string ->
  (string option, Tool_blob_store.fetch_error) result
(** Exact validated bytes shared by the HTTP/1 and HTTP/2 authenticated raw
    download routes. The blocking file read runs in an Eio system thread and
    rejects files above {!maximum_artifact_response_bytes} before allocating
    their full content. *)

val add_routes :
  Http_server_eio.Router.t ->
  Http_server_eio.Router.t
(** Register the [GET /api/v1/artifacts/<sha256>] route on
    [router], plus binary-safe [GET /api/v1/artifact-bytes/<sha256>]. Exact
    bytes require a token-bound operator credential; a content digest is not
    an authorization capability. Also registers
    [GET /api/v1/keeper-tool-result-artifacts/<keeper>?execution_id=…], which
    pages the artifact a Keeper's recorded tool result names, without a digest
    in the request. It needs the operator permission and also the right to
    read that Keeper's private records ([Private_read]), because the body is
    not redacted. The response is [private, no-store]. Returns the augmented
    router. *)
