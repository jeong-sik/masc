(** Durable native calls belonging to one direct Keeper operation. This
    adapter is for the outer native dispatch only. Nested Agent calls inherit
    Core's ambient child scope and must not receive an explicit store. *)

type binding =
  { base_path : string
  ; keeper_name : string
  ; operation_id : Keeper_chat_operation.Operation_id.t
  ; execution_digest : string
  ; session_dir : string
  ; session_id : string
  }

type input =
  | New_input of
      { blocks : Agent_core.Types.content_block list
      ; metadata : Agent_core.Types.metadata
      }
  | Continue_from_checkpoint

type resumed

type admission =
  | No_pending
  | Resume of resumed
  | Terminal_pending of
      Keeper_native_call.t * Agent_core.Agent.execution_terminal_disposition

val load : binding:binding -> (admission, string) result
(** Read Owner authority and exact retained checkpoints. An Active Owner call
    whose Core journal already terminated is reconciled to an unacknowledged
    terminal receipt, without fabricating its lost response. When an exited
    process ended the call with a result it never used, the call is resumed
    instead: {!prepare} returns its recorded answer without another provider
    request, or continues in a new call when the run stopped at a Tool boundary.
    A terminal pending call is not a restartable provider attempt. No canonical-history fallback
    is used for missing or inconsistent retained evidence. *)

val journal_terminal :
  runtime:Agent_core.Agent.execution_runtime ->
  base_path:string -> keeper_name:string -> session_root:string ->
  Keeper_chat_operation_settlement.restart_native_call ->
  (Agent_core.Agent.execution_terminal_disposition option, string) result
(** Read the supplied exact call's canonical terminal using the application's
    runtime in Eio context. Never looks up an Owner or mutates either journal.
    The binding digest comes from the observed operation, not from the call
    itself. Store settlement separately revalidates the complete observation.
    None means no journal terminal; read failures remain Error. *)

val complete_restart_settlements :
  runtime:Agent_core.Agent.execution_runtime -> base_path:string ->
  (int, Keeper_owner_registry.install_error) result
(** Bind the canonical reader to the installed Owner inventory. Production
    bootstrap and standalone compositions call this after their application
    runtime is ready and before Keeper execution starts. The BasePath pool
    retains that reader for later Owner creation under the same application
    switch; a missing metadata snapshot does not skip journal settlement. *)

val reconcile_after_dispatch : binding -> (unit -> 'a) -> 'a
(** Run the native dispatch. When it ends, by return or by exception, and the
    Owner call is still Active, copy the Core journal's terminal disposition,
    when one exists, into the Owner receipt under cancellation protection. The
    result or exception then continues unchanged. A journal without a terminal,
    or one that cannot be read, leaves the call Active. *)

val runtime_id : resumed -> string
val runtime_for_candidate : resumed -> runtime_id:string -> string option
(** The runtime that a candidate with [runtime_id] must be, or [None] when any
    may take it. A call that is still open runs only on its own runtime. One that
    ended ({!Keeper_native_call.Goes_on}) lets every candidate go on from its
    checkpoint; its own runtime keeps it. *)
val system_prompt : resumed -> string
val checkpoint : resumed -> Agent_core.Checkpoint.t
(** Exact retained checkpoint with in-memory reconciliation of this native
    call's missing repetition observations from canonical settled results.
    Stored checkpoint artifacts/references are not rewritten by loading. *)
val restored_context : resumed -> Agent_core.Context.t
(** A fresh Eio context containing the reconciled checkpoint entries.
    Restore once before constructing tools, hooks or context injectors, then
    pass this same object in [Runtime_agent.config.context]. [prepare]
    preserves an explicitly supplied context, including setup mutations. *)
val initial_messages : resumed -> Agent_core.Types.message list
type turn = { first_message : int; name : Ids.Turn_id.t }

val turn : resumed -> turn option
(** The turn the call is part of, from the last message of its history that
    names one: the input of the turn. An earlier call of the same turn can have
    added that input, so this is not where the call itself started. *)

val messages_of_turn : resumed -> int
(** How many messages the history holds of {!turn}: its input and everything
    after it. When no message names a turn, what the call added. *)

val input : resumed -> input
val accepted_receipt_waits : resumed -> string list
(** The ids of the receipts this call's [keeper_receipt_wait] calls were
    accepted for, read from its settled results. An accepted wait ends the run
    at the end of its tool batch, so a call that is still open was cut before
    that point, and the run that goes on still has to end there. *)

type prepared

type retired_history_cut

val authorize_incomplete_response_cut :
  binding:binding -> front:Keeper_turn_history.front ->
  checkpoint:Agent_core.Checkpoint.t -> unit ->
  (retired_history_cut, string) result
(** [checkpoint]'s messages are a list from [front] on; what comes before it
    is read, as the cut is proven on whole histories.
    For the host's typed [Retry_without_thinking] decision only. Witness that
    this checkpoint removes exactly the last incomplete Assistant message
    from the current Retire receipt, preserving every earlier message and
    every other checkpoint field except its observation timestamp. The
    removed message cannot contain a settled ToolResult. Pending input must be
    absent. Preparation reads input authority against the original source;
    actual scope publication retains the cut and atomically binds its input
    reference with the next native call, using the actual next seed. The proof
    cannot be reused for an edited checkpoint. This is neither
    acknowledgement nor an execution-journal mutation. *)

val prepare :
  binding:binding -> front:Keeper_turn_history.front ->
  runtime_id:string -> config:Runtime_agent.config ->
  agent_core_checkpoint:Agent_core.Checkpoint.t option -> input:input ->
  agent_ref:Agent_core.Agent.t option ref -> ?retired_history_cut:retired_history_cut ->
  unit -> (prepared, string) result
(** Call immediately before each actual native Agent API invocation.

    [front] is where the turn's list starts in its history. The messages of
    [agent_core_checkpoint], [config.initial_messages] and every checkpoint
    the invocation emits are lists from there on, and so are the ones this
    returns. What is retained for the call is the whole history they
    continue: a restart loads it without the turn that wrote it.

    Active
    scopes restore their exact seed/input and checkpoint. When the Owner proves
    that an Active call's writer exited in a turn without a collected answer,
    the Owner first records that the operation goes on from the call's retained
    checkpoint ({!Keeper_native_call.Goes_on}) and the call is closed with
    [Agent.retire_uncollected_turn]; a new call then continues from that
    checkpoint, unchanged. A process that ends anywhere between leaves that
    record, and the next one closes what is open and continues the same way.
    A known Retire
    receipt is atomically replaced only when the next scope publishes its
    locator; unknown effects cannot be replaced. The host must select the
    saved runtime before preparing a recovered call. Recovery validates its
    runtime ID, Agent name and model; this receipt grants no credential or
    endpoint authority. Existing runtime materialization owns those checks.
    Replacing a retired call preserves every canonically settled root
    ToolResult. After Tool-attempt admission it also preserves its exact
    transcript; the sole cut exception is an exact, still-current
    [retired_history_cut] witness. Provider-only calls admit the host's existing
    media projection when no Tool attempt was admitted.

    Input checkpoint candidates advance the retained Owner before the optional
    canonical sink. Until a subsequent ordinary checkpoint succeeds, terminal
    disposition preserves the actual retained reference instead of publishing
    an older in-memory Agent snapshot. A failed/uncertain sink is not a retry
    permission and terminal handling does not replay that checkpoint write. *)

val config : prepared -> Runtime_agent.config
val prepared_checkpoint : prepared -> Agent_core.Checkpoint.t option
val prepared_input : prepared -> input
val binding_effect_observation : binding:binding -> Keeper_provider_attempt_effect.t
(** Owner/journal read failure, an active scope, an unknown-effect terminal,
    or a retained checkpoint missing canonically settled ToolResults keeps
    provider fallback fenced. A known Retire receipt permits the existing
    checkpoint-based continuation path; it does not claim zero historical
    tool effects. *)



(** Read the current matching call's root provider attempts after dispatch.
    No matching call is distinct from unavailable/corrupt journal evidence. *)
type request_boundary
val capture_request_boundary : binding -> (request_boundary, string) result
val request_evidence : binding -> boundary:request_boundary -> runtime_id:string -> Request_observation.evidence

val unreported_request_evidence :
  binding:binding option ->
  dispatch:Keeper_attempt_dispatch.t ->
  checkpoint_owner:Runtime_execution.checkpoint_owner option ->
  Request_observation.evidence
(** Evidence for an attempt that reported none. A refused attempt is
    [Not_dispatched]. An official client sends its provider requests itself
    and no MASC journal holds them, so its attempt is [No_durable_scope] with
    or without a [binding]. An Agent Core attempt under a [binding] reports
    {!request_evidence}; one that did not is [Read_failed], and without a
    [binding] it is [No_durable_scope]. [checkpoint_owner] is [None] for a
    candidate that never resolved to a runtime. The walk refuses such a
    candidate before dispatch; a dispatched one takes the Agent Core rows. *)
