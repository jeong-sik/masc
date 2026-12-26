(** Explicit turn-local causal evidence for contextual Gate judgment.

    The cell is created once by the outer Keeper turn and threaded through the
    AGENT_CORE tool bundle. Each completed Tool appends its exact typed input and
    what it gave back. A pending row can retain calls for either setting.
    Each question presents just the newest calls that fit its budget. No global,
    string-keyed, or fiber-local carrier is used. *)

type t

val evidence_budget_bytes : int
(** Byte ceiling applied to the rendered ["completed_tool_calls"] of one
    {!snapshot}. Shared with {!Keeper_run_tools_setup.gate_history_budget_bytes}
    and with the results that {!for_judge} adds, so the evidence axes of the judge
    bundle stay one declared number instead of independently tuned ones. *)

val create :
  turn_id:int option -> origin:Keeper_approval_origin.t -> initial:Yojson.Safe.t -> t
(** [origin] describes this turn's admitted context. A mixed HITL/Board turn
    keeps that context for new requests; an exact resumed grant retains its
    own original durable origin independently. *)

val fork : t -> t
(** Capture the currently completed calls in a fresh invocation-owned cell.
    Later records in the parent or a sibling do not change this cell. Its
    own records still extend the captured causal history. *)

type completed_call

val completed_call :
  operation:string ->
  input:Yojson.Safe.t ->
  returned:string ->
  ('completed, 'deferred, 'failed) Tool_result.disposition ->
  completed_call
(** One finished call of the turn. [returned] is the text the tool gave back, or the
    message of its failure. *)

val answered_call :
  ?whole_text:string ->
  operation:string ->
  input:Yojson.Safe.t ->
  Agent_core.Types.tool_result ->
  ('completed, 'deferred, 'failed) Tool_result.disposition ->
  completed_call
(** A Skill, listing, or attached tool that writes the model's answer itself.
    Only a judge given the additional evidence can read this call. The
    disposition is asked for besides, because a call that waits for an approval
    answers the model with [Ok]. [whole_text] is for an answer that is stored and
    holds only its beginning. *)

val record : t -> completed_call -> unit
(** The cell keeps every call, and what the newest gave back as far as {!for_judge}
    has room for it. *)

val snapshot : t -> Keeper_gate.causal_context
(** Selects ordinary calls newest-first within
    {!evidence_budget_bytes} and reports how many calls that left
    out as ["completed_tool_calls_omitted"]. The calls are shown in turn order.
    The cell keeps every recorded call. See the implementation comment for
    the #26081 measurement behind this limit.

    What the calls gave back is not in it: {!Keeper_tools_agent_core_bundle} sends
    this rendering to a service outside the host. *)

val for_judge :
  base_path:string ->
  keeper_name:string ->
  ?tool_description:string ->
  t ->
  Keeper_gate.causal_context
(** Evidence for a judge allowed to see the additional calls. Each shown call has a ["returned"]:
    the text it gave back, without the secret values of the Keeper and those that
    {!Secret_key_name.mask_read_text} finds by their name, and without its middle when it
    is long. The newest results share a room of {!evidence_budget_bytes} beside the
    calls, counted as the tools wrote them, and an older one is left out. Where text is
    left out stands how many bytes it was.

    [tool_description] is what the tool of the next call says of itself, as the turn
    was offered it. *)

val for_media : t -> unit -> Keeper_gate.causal_context
(** Capture the ordinary calls at reader setup. The reader can include later calls
    only with the operator's permission. The original never holds returned text. *)
