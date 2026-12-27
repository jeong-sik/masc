(** Wires the approval policy, the wait, and the chat stream into the two
    pieces AGENT_CORE needs to hold a tool call for an operator.

    A gate takes two of them, and each is useless alone:

    - a [pre_tool_use] hook, which decides {i whether} to ask — from
      {!Keeper_tool_approval_policy}
    - a [tool_approval] callback, which {i does} the asking — handing the
      question to [publish] and parking on {!Keeper_tool_approval_registry}
      until an answer or the timeout

    [publish] takes an event rather than a stream so the caller decides where
    it goes: the chat handler already owns one path for the events it sends a
    reader, and a second stream would need a fiber to drain it into the
    first.

    Built together here so a caller cannot install one without the other. A
    hook that asks with no callback to answer rejects every call it stops; a
    callback with no hook is never reached. *)

type review_handler = Keeper_outside_text.review -> Agent_core.Hooks.hook_decision

type t =
  { for_session :
      t -> Keeper_outside_text.t -> identity_tool_index:Keeper_identity_tool_index.t ->
      on_review:review_handler -> t
      (** Prepare the original route for a selected Patchbay effect. *)
  ; pre_tool_use : identity_tool_index:Keeper_identity_tool_index.t -> Agent_core.Hooks.hook
  ; tool_approval : Agent_core.Hooks.tool_approval_callback
  ; identity_tool_index : Keeper_identity_tool_index.t
      (** Empty at stream creation; agent setup copies the gate with the exact
          admitted offering before dispatch. Retained gates are unaffected. *)
  }

type origin =
  | Non_slack
  | Slack of { registration : string option; authorize : unit -> bool }
      (** The original turn's verified registration and a fresh authority
          check for that exact route. A missing binding permits no reuse. *)

val origin_of_channel : keeper_name:string -> Keeper_continuation_channel.t -> origin
(** Capture the source once. Recheck that the original writer still has
    permission when the gate opens a wait, consumes a remembered answer or
    releases an approval. An admitted guest or a current owner observation
    can request dashboard review.
    Slack buttons and their recipients are governed separately by
    {!Slack_sender_access.may_post_approval}.
    A verification in progress can suspend these checks, never a denial.
    The wait is cancellable and uses the Slack request timeout or a shorter
    configured approval timeout. A timeout here cannot create a late ask. *)

val create :
  occurrence_for:(Agent_core.Tool_contract.Invocation.t -> Keeper_chat_events.tool_stream_occurrence option) ->
  origin:origin ->
  registry:Keeper_tool_approval_registry.t ->
  late_approvals:Keeper_late_approval.t ->
  publish:(Keeper_chat_events.keeper_chat_event -> unit) ->
  redact_text:(string -> string) ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  base_path:string ->
  keeper_name:string ->
  timeout_sec:(unit -> float option) ->
  t
(** A gate for one keeper's turn on one chat stream.

    [redact_text] is the turn's secret redaction for a text a person approves
    ({!Keeper_secret_redaction.redact_approval_text}: the one for logs hides what
    runs behind a secret), applied to each string of the arguments and to the
    question and reason of every [Tool_approval_requested] before it is
    published, and to the call's argument before the question shortens it:
    the bus feeds the canonical journal, so what is
    published is what is kept. The wait registered for the same ask carries
    the same three redacted texts, so {!Keeper_tool_approval_registry.pending}
    lists what the event was published with.

    A live question is published only after its exact waiter is registered.
    The registry's [asked_at] is captured at registration, before publication;
    the approval timeout starts after publication completes.

    Every [Tool_approval_requested] the gate tries to publish is followed by
    one resolution of the same approval via [Tool_approval_settled], also
    when the question's publication raised: [failed], or [cancelled] under
    cancellation. The question may have reached a reader before the
    failure, and the settlement stops it showing as open. The question is
    not published again. If the final check after an approval was published
    prevents release, the same ID receives a terminal [Stopped_after_approval]
    update. This neither resolves another wait nor restores a spent answer.
    Nothing is published between a successful final check and returning it.

    [timeout_sec] is read at each wait. For an ordinary live chat question,
    [None] parks the call until an operator answers, a duplicate call id
    displaces it, or the owning fiber is cancelled. [Some sec] races a
    wall-clock timeout. {!attach} keeps an unbounded Patchbay question
    for a person out of this registry.

    A wait that ends without an answer — timed out, or displaced by a second
    call claiming the same id — denies the call. Denial goes back to the model
    as a failure it can respond to, so the turn continues and the keeper can
    say it was refused. Admitting on silence would run the call this exists to
    hold.

    [late_approvals] bridges one gap in that: a timed-out ask is recorded
    there, and an operator's answer arriving after the wait is gone settles
    the identical retried call once instead of being dropped. The callback
    consults it before opening a new wait, so a remembered answer still
    publishes the requested/settled pair without registering a live waiter — the stream shows the question was
    raised and settled from the operator's earlier word. The memory is
    bounded by the window fixed at timeout: an answer too old to still
    be the operator's moment is reaped, and the call is asked about again.
    A remembered decision is consumed before publishing this pair. If
    publication fails, it remains spent: it is never reinserted, registered
    under the same ID or automatically acknowledged. A journaled Deliver is
    delivery intent, not evidence of a completed tool effect; consume-only
    uncertainty keeps its existing acknowledgement contract. *)

val attach :
  t -> Keeper_outside_text.t -> identity_tool_index:Keeper_identity_tool_index.t ->
  on_review:review_handler -> t
(** Attach the current turn and its own tool index before any pre-tool call.
    Calls outside the patch still go through the supplied policy. If it
    asks, only the registered owner of the original Slack request can answer.
    An ordinary question retains its reason and has its own replay scope.
    For a Patchbay question requiring a person and no live deadline, [on_review]
    hands the call to the turn's Gate, including any grants it holds.
    A finite live wait keeps its existing registry and late-answer workflow. *)

type protection =
  { chat : t option
  ; unattended : Agent_core.Hooks.hook
  }
(** Choose one pre-tool hook per attempt. Official clients and native
    attempts without a chat stream always use [unattended]. A native
    attempt with a chat stream uses the attached gate alone. *)
