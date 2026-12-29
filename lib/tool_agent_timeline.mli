
(** Tool_agent_timeline — Per-agent activity timeline + summary.

    Implements the [masc_agent_timeline] MCP tool: one agent's session, tasks,
    broadcasts, tool calls, turns and chat in one chronological list. *)

(** {1 Tool result + context} *)

type tool_result = Tool_result.result

val identity_matches : agent_name:string -> string -> bool
(** Whether [candidate] names the agent: its name as written, or the activity
    entity key [keeper:<name>]. Every source compares names through this. *)

type context = {
  config : Workspace.config;
  agent_name : string;
}
(** Per-call context.  Concrete record because callers
    construct it field-by-field at the dispatch site
    ([{ Tool_agent_timeline.config; agent_name }]). *)

(** {1 Timeline construction} *)

(** Who said a chat line. The keeper-aware caller drops the chat store's
    other roles (tool, system, request failure) before a line gets here. *)
type chat_role =
  | Chat_user
  | Chat_assistant
  | Chat_operator_reply
      (** A reply an operator wrote and the Keeper's account sent. *)

val chat_role_to_string : chat_role -> string
(** ["user"], ["assistant"], ["operator_reply"]: the [role] a chat timeline
    event carries. *)

type chat_line = {
  cl_role : chat_role;
  cl_content : string;
  cl_ts : float;
  cl_connector : string option;
  cl_conversation_id : string option;
}
(** Neutral projection of one keeper chat line (user or assistant) for the
    timeline. Constructed by a keeper-aware caller that reads the keeper
    chat store — this module must not reference that store directly. *)

type chat_failure =
  | Invalid_cursor
  | Stale_cursor
  | Invalid_row
  | Row_exceeds_window
  | Io_error

type chat_stop = Exhausted | More_history | Read_failed of chat_failure

type chat_observation =
  | Out_of_scope
  | Read of { lines : chat_line list; pages : int; stop : chat_stop }

type chat_reader = since:float -> until:float -> limit:int -> chat_observation

(** The caller reads consecutive physical pages until enough visible lines
    in the requested time interval are present or the store ends. An observed
    cursor or failure is distinct from an empty conversation. *)
val build_timeline :
  ?load_chat:(agent_name:string -> chat_reader) ->
  Workspace.config ->
  agent_name:string ->
  since_hours:float ->
  limit:int ->
  include_tasks:bool ->
  include_tool_calls:bool ->
  (Yojson.Safe.t, Dated_jsonl.read_error) result
(** The agent's newest [limit] events of the last [since_hours] hours, oldest
    first, with source metadata and a summary: how many of each kind are in the
    list, and the tokens and cost of its turns. A total is null unless every
    returned turn reported that field and the sum fits. [usage_coverage]
    includes measured subtotals and missing or invalid reading counts.
    [session_observation] reports the matching roster sources and public
    read failures. Only an agent record provides a session timestamp.
    [task_observation] describes the retained Task records read and the
    source of the separate backlog snapshot. Snapshot-only rows contribute
    neither events nor active time. A release or cancellation by an operator
    can affect this agent as an assignee. Verdicts identify the producer.
    [chat_observation] describes the transcript pages read, independently
    of [limit_exceeded], which reports extra observed events after merging.
    That field is null when the chat read stopped early or the Task ledger
    was incomplete without showing an excess. A false value covers the observed sources only.
    The chat cursor follows append order. Timestamps order the returned
    rows, not unread history.

    [include_tasks] and [include_tool_calls] leave those events out when false.
    [unreadable_activity_rows] counts the activity rows passed on the way that
    are not an event. An activity store that cannot be read is an [Error]. *)

(** Pre-resolved target supplied by the executor after partitioning Keeper vs
    ordinary agent names (RFC keeper-events-reach-their-readers D7). Keeper chat
    is loaded ONLY in the {!Keeper} branch using the judged name. *)
type target =
  | Keeper of
      { keeper_name : Keeper_id.Keeper_name.t
      ; load_chat : Keeper_id.Keeper_name.t -> chat_reader
      }
  | Agent of string

(** {1 Dispatch + schemas} *)

val dispatch :
  ?target:target ->
  context ->
  name:string ->
  args:Yojson.Safe.t ->
  Tool_result.result option
(** [dispatch ctx ~name ~args] routes by tool name.  Returns
    [None] when [name] is not [masc_agent_timeline] — caller
    treats that as "not my tool". *)

val schemas : Masc_domain.tool_schema list
(** [schemas] is the [Masc_domain.tool_schema list] registered with the
    MCP catalog (consumed by {!Config.visible_tool_schemas}).
    Used by the side-effect block at module load via
    {!Tool_spec.register}. *)
