(** Keeper_chat_tool_trail — the tool calls of one keeper turn, rendered as one
    block of text a connector can carry on the reply it already sends.

    {!Keeper_chat_discord} keeps tool activity on Discord's native typing
    surface, because a message per call would bury the channel it posts to.
    What arrives is therefore a reply with no trace of the work behind it — a
    turn that read six files and edited two reads exactly like one answered
    from memory.

    This collects a turn's calls and renders them once, so the work is visible
    without a message per call. {!Keeper_chat_slack} shows the same calls as
    task cards on its streamed reply instead, titled by {!label}.
    {!Keeper_chat_failure_projection} reads the calls that ran from the journal
    of a request that was cut ({!executed_calls}). The next run of the request
    is told of the calls that were cut ({!cut_calls}).

    Channel trails never retain tool inputs. Only explicit operator
    projections may name a call by one argument ({!tool_subject}). *)

type t

val create : unit -> t
(** Detailed trail for the operator. *)

val for_channel : unit -> t
(** Discard tool input deltas and snapshots at ingestion. *)

val on_event : t -> Keeper_chat_events.keeper_chat_event -> unit
(** Feed one chat event. [Tool_call_start] opens a call, [Tool_call_args]
    appends an argument fragment to it, [Tool_call_args_snapshot] replaces the
    fragments accumulated so far (the provider sends a snapshot instead of, not
    in addition to, its deltas). [Tool_call_admitted] updates the same call
    after checking its original provider name and correlation.
    [Tool_result_ready] says that a call ran. Other events are ignored. Calls
    are keyed by the server-owned stream occurrence, which each run numbers
    from the first: [Run_started] ends the occurrences of the run before it
    and keeps its calls. Provider ids are optional correlation data and may
    repeat. An event for an occurrence that never opened is dropped: a row with
    no tool name would say less than no row. One of them is not. A run that goes
    on with a model call that the end of the process left open runs the calls of
    that answer that had no result, and publishes their results without opening
    them again. Such a result goes to the call of an earlier run that opened
    with its provider id, when that is the only call with the id and it has no
    result. *)

val call_count : t -> int
(** How many calls opened this turn, including ones whose arguments never
    arrived. *)

val executed_calls : t -> Keeper_chat_types.tool_call list
(** The calls that ran, each with the execution its result named, in the order
    they opened. On a trail made by {!create} they are the tool rows of the
    turn; a trail made by {!for_channel} has no arguments to give them. *)

type cut_call =
  { tool : string
  ; subject : string option
      (** The argument selected as in {!tool_subject}, redacted as in {!label}
          without display shortening or whitespace collapsing. [None] when
          its arguments name nothing, or had not arrived. *)
  }

val cut_calls : t -> cut_call list
(** On the trail of a request's journal, the calls that the end of the process
    cut, in the order they opened: their run has no end
    ({!Keeper_chat_run_signal.is_terminal}) and no run got their result. An
    open call says that it was requested, not that it ran: it may never have
    started, and it may already have had its effect. On the trail of a turn
    that is still running they are the calls it waits for. *)

val execution_of_provider_call : t -> call_id:string -> Ids.Execution_id.t option
(** The execution of the one call that opened with this provider id. [None]
    when that call has no result, and when the id is blank or no call or more
    than one opened with it: then the id does not say which call is meant. *)

val render : ?max_rows:int -> t -> string option
(** The turn's calls as one text block, or [None] when the turn called no tools.

    Rows past [max_rows] (default 8) are replaced by a count, because the block
    rides along with a reply that a channel may already be close to truncating
    and the reply is the part the reader asked for. Argument text is redacted
    through {!Observability_redact.redact_text} before it is rendered. *)

val fenced : ?max_rows:int -> t -> string option
(** {!render} inside a code fence, or [None] when the turn called no tools.
    A connector that splits a long reply keeps this block whole, so no
    message starts inside the fence. *)

val label : t -> Keeper_chat_events.tool_stream_occurrence -> string option
(** The call that opened at [occurrence] as one line: its name, then [" · "]
    and its {!tool_subject} redacted through
    {!Observability_redact.redact_text} once the arguments name one. [None]
    when no call opened there. Slack titles a task card with it. *)

val tool_subject :
  redact_text:(string -> string) -> args:string -> string option
(** The one argument a reader identifies a call by.

    [redact_text] sees the argument before it is shortened. Redacting the short
    text is too late: the cut can take the start of a URL's credentials or part
    of a known secret, and the rest is then not recognized.

    Three passes, in order: a known key at the top level, then the same keys
    (and [name]) one level inside an identity-shaped object, then the whole
    argument object. [None] only when nothing in it carries text — an empty
    object, or one whose every value is blank.

    The second pass exists for [keeper_skill], whose identity is
    {{i source_id, package_id, name}} one level down: the third pass reaches
    it but spends the width on the envelope, so two skills published from one
    source scrolled back as the same row.

    This doc said [None] "when the argument shape carries none of the known
    keys" for as long as the third pass has existed, which is longer than it
    was true.

    Public because the tool approval question names the call by it
    ([Keeper_tool_approval_policy.question_for]). *)
