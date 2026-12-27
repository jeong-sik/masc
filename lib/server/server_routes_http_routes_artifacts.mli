(** Server_routes_http_routes_artifacts — HTTP surface for the
    tool blob store.

    Tool outputs externalised by [Tool_bridge.maybe_externalize]
    live in [<workspace-base-path>/.masc/tool_blobs/<sha[0..1]>/<sha>];
    the dashboard UI displays the marker preview by
    default and fetches the exact bytes on demand via:

    {v GET /api/v1/artifact-bytes/<sha256> v}

    Errors:
    - 400 — malformed sha256 (not 64 lowercase hex chars)
    - 404 — sha256 not in store
    - 413 — artifact exceeds the 32 MiB whole-response limit
    - 503 — stored artifact unreadable *)

val artifact_read_permission : Masc_domain.permission
(** Operator-only authority required to dereference exact tool-output bytes. *)

val maximum_artifact_response_bytes : int
(** Upper bound for a whole-body HTTP artifact response. *)

val too_large_response : int -> int -> Yojson.Safe.t
(** Typed JSON body for an artifact exceeding the HTTP response bound. *)

val artifact_bytes :
  base_path:string ->
  sha256:Agent_core_sha256.t ->
  (string option, Tool_blob_store.fetch_error) result
(** Exact validated bytes shared by the HTTP/1 and HTTP/2 authenticated raw
    download routes. The blocking file read runs in an Eio system thread and
    rejects files above {!maximum_artifact_response_bytes} before allocating
    their full content. *)

val add_routes :
  Http_server_eio.Router.t ->
  Http_server_eio.Router.t
(** Register the binary-safe [GET /api/v1/artifact-bytes/<sha256>] route on
    [router]. Exact bytes require a token-bound operator credential; a content
    digest is not an authorization capability. Also registers
    [GET /api/v1/keeper-tool-result-artifacts/<keeper>?execution_id=…], which
    pages the artifact a Keeper's recorded tool result names, without a digest
    in the request. It needs the operator permission and also the right to
    read that Keeper's private records ([Private_read]), because the body is
    not redacted. The response is [private, no-store]. Returns the augmented
    router. *)
