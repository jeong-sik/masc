(** Private restart recovery and turn dispatch for one durable provider turn. *)

(** The identity of the provider turn about to run: what the durable turn
    frontier held, plus the one zero-based ordinal every producer for that turn
    reads (stage spans, hooks, events, tool invocations, the turn log line and
    the caller's [agent_turn] span). *)
type frontier

(** Resolve the next turn's identity. Consumes the one-shot resume flag, then
    classifies the durable turn frontier: a fresh turn takes the ordinal of the
    turn about to run from agent state; in-progress and already-settled resume
    boundaries both take their owning durable turn's ordinal. Called exactly
    once per turn, before any span or record names the turn. Fails closed on
    inconsistent restored topology. *)
val resolve : Agent_types.t -> (frontier, Error.t) result

val frontier_ordinal : frontier -> int

(** Dispatch one pipeline turn against the restored durable-execution scope under
    the identity {!resolve} produced: an in-progress turn/provider is resumed, an
    already-settled turn boundary is replayed ([tools_settled] for a completed
    tool turn, [terminal] receiving the exact persisted canonical response), and no
    resume runs [fresh]. [tools_settled_before_checkpoint] repairs only the
    crash window where every call of the response settled before the Agent
    checkpoint; its invocation and result authority comes exclusively from the
    journal. While a call has no durable result the batch goes on in [execute].
    [has_recorded_result] says that the journal already has the result of
    another call of that batch.
    [all_pre_tool_use_blocked] continues an exact checkpoint whose ToolUse and
    ToolResult identities match while the journal contains zero invocation
    nodes; that typed path never enters terminal recovery. [execute] and
    [fresh] receive the resolved turn identity ([turn]); no continuation
    re-derives it from mutable agent state. An in-progress provider with an
    exactly restored terminal response and collected turn counter
    runs [pending_terminal] before closing, without provider dispatch or
    AfterTurn replay. This continuation validates the stop reason and runs
    OnStop through the same output stage as a fresh response. The hook may
    repeat if interrupted before provider close; a successfully closed provider
    instead returns through [terminal] without repeating output.
    The persisted stop reason decides tool versus terminal recovery at both
    boundaries. Terminal reasons, including [MaxTokens], preserve any admitted
    ToolUse content without executing it. Unknown and unmatched stops remain
    rejected, even when the restored message contains tool blocks.
    Admission is frozen by the response producer before its checkpoint;
    recovery does not reinterpret it with the resumed agent's tool palette.
    [execute] and [pending_terminal] receive that frozen admission with the
    response: the source of every admitted ToolUse among the provider's tool
    calls and the calls admission refused (#30728, #32715).
    Any persisted invocation, content mismatch or stale terminal counter is
    rejected. Fails closed on inconsistent restored topology. Terminal validation
    materializes restored media; unavailable or invalid bytes fail. It compares
    the complete content through {!History.reference_of_wire_blocks}, so
    equivalent valid base64 spellings compare by raw-byte digest and length.
    Text, block order, media type, tool data and provenance remain exact, and
    [terminal] receives the untouched persisted response. *)
val dispatch
  :  Agent_types.t
  -> frontier
  -> execute:
       (turn:int
        -> response:Types.api_response
        -> admission:Execution_provider_response_snapshot.admission
        -> has_recorded_result:bool
        -> Llm_provider.Types.content_block Nonempty.t
        -> ('a, Error.t) result)
  -> tools_settled_before_checkpoint:
       (response:Types.api_response
        -> admission:Execution_provider_response_snapshot.admission
        -> turn:int
        -> invocations:Execution_agent_scope.invocation_authority list
        -> tool_results:Llm_provider.Types.content_block list
        -> Llm_provider.Types.content_block Nonempty.t
        -> ('a, Error.t) result)
  -> tools_settled:
       (response:Types.api_response
        -> turn:int
        -> invocations:Execution_agent_scope.invocation_authority list
        -> tool_results:Llm_provider.Types.content_block list
        -> Llm_provider.Types.content_block Nonempty.t
        -> ('a, Error.t) result)
  -> all_pre_tool_use_blocked:'a
  -> pending_terminal:
       (turn:int
        -> admission:Execution_provider_response_snapshot.admission
        -> Types.api_response
        -> ('a, Error.t) result)
  -> terminal:(Types.api_response -> 'a)
  -> fresh:(turn:int -> ('a, Error.t) result)
  -> ('a, Error.t) result
