(** Private memory evidence in a captured request that generated a finalized
    visible Keeper reply. *)

val captured_search_tool_use_id :
  config:Workspace.config ->
  Keeper_provider_input_snapshot.manifest ->
  Keeper_provider_input_snapshot.part_content ->
  string option
(** Verify the result's owning assistant called [keeper.memory.search] in the
    same bound request. The manifest and result must already be resolved for
    an authorized Keeper and turn. Missing or unverified evidence yields [None]. *)

val handle_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** The mounted Keeper route validates workspace and Keeper read authority
    before calling this handler. An optional [reply_id] requires an exact
    captured reply on the supplied [turn_ref]. Successful exact responses
    echo [reply_id], while turn-only responses keep their existing shape.
    A tool lookup reads the named result and its owning assistant message.
    An [origin=automatic_digest] lookup reads the
    bound carrier and resolves its emitted facts together. An
    [origin=world_fact] lookup verifies a captured World Memory by-ID exchange
    and returns the observed fact version from the captured result.
    [origin=world_recall] reads the fresh bound System-context carrier and
    returns its selected World fact versions with their captured text. Either
    World origin accepts [view=history&fact_id=...] to read the dated ledger
    for one verified captured version and
    [view=source&fact_id=...&event_seq=...] to resolve the event's retained
    promotion sources. Current and event-time visibility apply to ledger
    rows. Independently verified private read access to the contributor is
    required before reading the receipt or the local Keeper history. An
    unproved ledger anchor returns unavailable coverage without rows.
    Invalid coordinates answer 400, absent captures or unavailable source
    receipts answer 404, and unreadable captures answer 503. Ordinary fact
    captures report retained formation coverage. *)
