(** Private memory evidence in a captured request that generated a finalized
    visible Keeper reply. *)

val captured_search_tool_use_id :
  config:Workspace.config ->
  Keeper_provider_input_snapshot.manifest ->
  Keeper_provider_input_snapshot.part_content ->
  string option
(** Bind one successful result to the assistant call, its search scope and
    its page in the same request. This does not open a retrieval receipt.
    The manifest and part must already be resolved for an authorized Keeper
    and turn. Missing or inconsistent evidence yields [None]. *)

val handle_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** The mounted Keeper route validates workspace and Keeper read authority
    before calling this handler. An optional [reply_id] requires an exact
    captured reply on the supplied [turn_ref]. Successful exact responses
    echo [reply_id], while turn-only responses keep their existing shape.
    A tool lookup reads the named result and its owning assistant message.
    Ordinary formation requires a unique returned claim with the exact
    identity and version, and a matching search or browse receipt.
    An [origin=automatic_digest] lookup reads the
    bound carrier and resolves its emitted facts together. An
    [origin=world_fact] lookup verifies a captured World Memory by-ID exchange
    and returns the observed fact version from the captured result.
    [origin=world_search] verifies the query and returns just the World facts
    on the captured page, in result order. [origin=world_question] verifies
    the original question and its answer. It returns the observed counts
    and fact versions without asking another model. [origin=world_recall] reads the
    bound System-context carrier and its recorded versions. Every World
    origin accepts [view=history&fact_id=...] to read the dated ledger
    for one verified captured version and
    [view=source&fact_id=...&event_seq=...] to resolve the event's retained
    promotion sources. Current and event-time visibility apply to ledger
    rows. Independently verified private read access to the contributor is
    required before reading the receipt or the local Keeper history. An
    unproved ledger anchor returns unavailable coverage without rows.
    Invalid coordinates answer 400, absent captures or unavailable source
    receipts answer 404, and unreadable captures answer 503. Ordinary fact
    captures report retained formation coverage. *)
