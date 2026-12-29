(** Keeper prompt and provider-input reads for the dashboard: turn-indexed
    prompt captures, turn-to-turn diffs, and what one turn's request to the
    provider held. *)

val handle_prompt_captures_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/prompt-captures?limit=...] with the
    newest-first lightweight index of captured turns (reads no content blobs).
    The cache fields share one reverse scan of the Keeper's metrics.
    Missing or unreadable usage does not hide the index.
    An invalid keeper name or non-positive/non-numeric [limit] answers 400; a
    store read failure answers 503. The read runs on the CPU pool. *)

val handle_prompt_capture_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/prompt-capture?turn_ref=...] with one
    turn's hydrated prompt capture ([masc.prompt-capture.v1]). Its separate
    [client_cache] or [request_cache] reading is the matching resolved
    client or response series. A metrics
    failure is reported there without suppressing the capture. A missing or
    invalid [turn_ref] answers 400, an uncaptured turn 404, and a corrupt row
    or missing blob 503. The read runs on the CPU pool. *)

val handle_prompt_diff_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/prompt-diff?from=...&to=...] with the
    structural and line-level diff ([masc.prompt-diff.v1]) between two captured
    turns. Unchanged blocks are compared by SHA-256 without opening their blobs.
    Missing or invalid [from]/[to] answers 400, an uncaptured turn 404, and a
    corrupt row or missing blob 503. The read runs on the CPU pool. *)

val handle_provider_input_part_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/provider-input/part?turn_ref=...&index=...]
    with the content of one part of the turn's request. A missing, negative or
    non-numeric [index] answers 400. The two provider-input handlers name one
    keeper and one exact turn: an empty or invalid keeper name, or a missing or
    invalid [turn_ref], answers 400. A snapshot or part that does not exist
    answers 404, and a store that cannot be read or is inconsistent 503. The
    read runs on the CPU pool. *)

val handle_provider_input_manifest_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/provider-input?turn_ref=...] with the
    manifest of the parts of the turn's request. *)

val handle_reply_evidence_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/reply-evidence?reply_id=...] using the
    selected persisted assistant reply. Only a capture recorded on that reply
    can provide a manifest. An invalid query answers 400, an unknown or
    ineligible reply 404, and unreadable or ambiguous evidence 503. *)

val handle_reply_evidence_part_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/reply-evidence/part?reply_id=...&index=...]
    using the manifest bound to the selected assistant reply. A missing
    capture or part answers 404; an unreadable part answers 503. *)

val handle_cache_outcome_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/cache-outcome?turn_ref=...] with
    {!Keeper_cache_outcome_reading.to_json}: why the turn's first request read or
    rewrote the prompt cache. The name and [turn_ref] are checked as for the
    provider-input doors, and a Keeper without a readable creation time
    answers 400. A cost ledger that cannot be read answers 503.

    A runtime's default lifetime is the one the catalog declares for the
    provider that answers it in the running configuration. The read runs on
    the CPU pool. *)
