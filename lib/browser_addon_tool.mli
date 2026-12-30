(** Browser execution exposed through ordinary Add-on discovery and selected
    input/output middleware. The caller identity comes only from the private
    host-context envelope. Neither this tool nor its schemas grant authority. *)
val definition : Mcp_protocol.Mcp_types.tool
val command : Yojson.Safe.t -> (Browser_lane.route * Browser_lane.verb, string) result
(** Decode the route the host chose and the original command. No dispatch
    takes place. Shared with mandatory host artifact finalization, which runs
    before the host names the browser in the receipt. *)
val selection_failure : Browser_lane.selection_error ->
  Tool_result.tool_failure_class * Tool_result.failure_effect_disposition
(** A host lookup and a worker refusing the same target must agree. No
    selected browser received a command. [Ambiguous_clients] requires
    a choice, whereas a missing connection requires fresh discovery. *)

val failure_of_reply : Browser_addon_wire.reply ->
  (Tool_result.tool_failure_class * Tool_result.failure_effect_disposition) option
(** The failure class and effect disposition a worker reply carries, or [None]
    for a success. The class comes only from the reply's variant. A failure
    whose cause is only in its message (an answer from the browser or its
    executor, a worker refusal) is [Workflow_rejection]. A selection that
    finds no browser or a lane that is off, an absent lane and a reply that
    did not come are [Dependency_unavailable]; a reply that cannot be read is
    [Runtime_failure]. *)
val invoke : owner:Browser_addon_owner.t -> max_reply_bytes:int -> principal:Lane_addon_call_context.principal ->
  Yojson.Safe.t -> Mcp_protocol.Mcp_types.tool_result
(** Run the command once on the route the host chose. A route to a client that
    is not connected here, or to a browser this worker does not run, is refused
    before dispatch. The worker chooses nothing and states no browser identity;
    the host adds it to the receipt. Failed and partial receipts retain their
    payload and effect disposition. Their failure class is what the reply
    says (see [failure_of_reply]); an argument or permission the caller lacks
    is refused before dispatch. A workflow's pictures follow its receipt as MCP
    image blocks, as far as [max_reply_bytes], the installation's bound on one
    reply line, leaves room (see {!Browser_workflow_pictures.send}).
    Uploads consume a private host grant bound to the original caller/command.
    Completed owned downloads carry caller-bound grants for host finalization. *)
