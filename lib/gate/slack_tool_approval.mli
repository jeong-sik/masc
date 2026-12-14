(** Slack_tool_approval — interactive Approve/Deny tool approval prompts in Slack.

    Builds Slack Block Kit prompts with unique [action_id]s per button, encodes
    and strictly decodes compact button [value] payloads, renders buttonless
    settled replacements for [chat.update], enforces fail-closed operator
    authorization (requiring an explicit [User_only] Slack operator AND an
    Operator Keeper), and tracks in-flight and recently-timed-out Slack
    approval prompts in memory so clicks are verified against the exact posted
    message and settled with a single [chat.update] owner. *)

(** Closed sum of operator decisions from Slack tool approval buttons. *)
type decision =
  | Approve
  | Deny

val decision_to_string : decision -> string
(** ["approve"] or ["deny"]. *)

val decision_of_string : string -> decision option
(** Strict parser: accepts only ["approve"] and ["deny"]; anything else is
    [None]. *)

(** Distinct [action_id] per button within an [actions] block (Slack requires
    unique [action_id]s inside a single [actions] block). *)
val approve_action_id : string
val deny_action_id : string

(** Closed sum classifying a recognized tool-approval button [action_id]. *)
type button_kind =
  | Approve_button
  | Deny_button

val button_kind_of_action_id : string -> button_kind option
(** Strict classifier for {!approve_action_id} and {!deny_action_id}. Any other
    [action_id] returns [None]. *)

(** Decoded button [value] payload. *)
type action =
  { keeper_name : string
  ; approval_id : string
  ; decision : decision
  }

val max_value_length : int
(** Slack's 2,000-character limit on a Block Kit button [value]. *)

val of_value : string -> (action, string) result
(** Strictly decode a button [value] JSON object carrying [keeper],
    [approval_id], and [decision]. Rejects non-objects, missing/empty/duplicate
    fields, unexpected keys, and unknown decisions. *)

val prompt_blocks :
  keeper_name:string ->
  approval_id:string ->
  tool_call_name:string ->
  args:string ->
  question:string ->
  because:string ->
  Yojson.Safe.t list option
(** Build the interactive Block Kit prompt ([section] + [actions] with primary
    [승인] and danger [거절] buttons). Secret-shaped values in [args],
    [question], [because], and [tool_call_name] are redacted before UTF-8
    codepoint truncation and mrkdwn escaping. Returns [None] when [keeper_name]
    or [approval_id] is empty or either button's serialized [value] would exceed
    {!max_value_length}. *)

val prompt_fallback_text : tool_call_name:string -> question:string -> string
(** Redacted plain-text fallback for [chat.postMessage]'s [text] field
    (notifications and accessibility). *)

val settled_blocks :
  tool_call_name:string ->
  outcome_label:string ->
  actor:string option ->
  Yojson.Safe.t list
(** Build the replacement Block Kit blocks for [chat.update] once an approval
    has settled or been cancelled. Contains no [actions] block so buttons cannot
    be clicked after settlement. When [actor] is [Some id] matching a Slack user
    ID, renders a Slack mention; otherwise escapes plain text. [None] omits the
    actor label (e.g. timeout or non-Slack settlement). *)

val settled_fallback_text :
  tool_call_name:string ->
  outcome_label:string ->
  actor:string option ->
  string
(** Plain-text fallback matching {!settled_blocks} for [chat.update]'s [text]
    field. *)

(** {1 Authorization guard} *)

(** Result of checking whether a clicking Slack user may settle an approval
    prompt. Strictly fail-closed: requires an Operator Keeper
    ([operator_keeper_authorized = true]), and a presser that the Slack link
    of their account allows or, where links are not in force, the explicitly
    configured [User_only] Slack operator. *)
type refusal =
  | Not_an_operator_keeper
      (** A Person Keeper, or an authorization zone that could not be read:
          Slack settles tool approvals of Operator Keepers only. *)
  | No_clicking_user  (** The payload named no clicking user. *)
  | Presser_not_allowed of string
      (** Links are in force and the presser's account does not act for a
          person who may change the Keeper; the text is a code for the log. *)
  | No_user_only_operator
      (** Links are not in force and no [User_only] operator is configured. *)
  | Blank_user_only_operator  (** The configured [User_only] id is blank. *)
  | Not_the_user_only_operator of { clicking : string; operator_id : string }

type authorization =
  | Authorized
  | Unauthorized of refusal

(** The refusal for a log line. *)
val refusal_to_string : refusal -> string

(** Who pressed the button, as the host judged their Slack account against
    the Slack links of the installation (user decision 2026-12-14). *)
type presser =
  | Links_not_in_force
      (** The installation does not link Slack accounts: the configured
          [User_only] operator decides. *)
  | Linked_and_allowed
      (** A live link names the presser's account, and its masc person may
          change this Keeper. *)
  | Not_allowed of string
      (** Links are in force and the presser is not such a person; the text
          is a code for the log. *)

val authorize_actor :
  presser:presser ->
  only_user_id:string option ->
  operator_keeper_authorized:bool ->
  clicking_user_id:string ->
  authorization
(** Enforce fail-closed operator authority:
    - If [operator_keeper_authorized] is [false] (Person Keeper or unresolved
      authz zone), returns [Unauthorized].
    - [Linked_and_allowed] is [Authorized] and [Not_allowed] is not,
      whatever [only_user_id] says.
    - Under [Links_not_in_force], if [only_user_id] is [None] (default
      [Mention_or_thread], [Mention_only], or [All]), returns [Unauthorized]
      so external Slack users can never self-approve held tool calls; when
      [only_user_id = Some op], only [op] is [Authorized]. *)

(** {1 In-process active prompt registry} *)

(** Prompt lifecycle state shared between {!Server_slack_in_process_gateway}
    and {!Keeper_chat_slack}:
    - [Open]: posted in Slack and awaiting settlement.
    - [Timed_out_pending_late]: wait timed out and buttons were removed, but
      coordinates remain retained until [expires_at] so a racing late click can
      be verified and remembered once via {!Keeper_late_approval}.
    - [Settled_via_slack]: claimed atomically by the Slack gateway BEFORE
      waking {!Keeper_tool_approval_registry.settle}, making the gateway the
      sole [chat.update] owner so {!Keeper_chat_slack} skips duplicate updates
      and never overwrites the Slack actor mention. *)
type prompt_settlement =
  | Open
  | Timed_out_pending_late of { expires_at : float }
  | Settled_via_slack of
      { actor : string
      ; outcome_label : string
      }

(** Binding recorded when MASC posts an interactive tool-approval prompt into
    Slack. Keyed by immutable [approval_id]. *)
type active_prompt =
  { approval_id : string
  ; tool_call_id : string
  ; keeper_name : string
  ; tool_call_name : string
  ; channel_id : string
  ; thread_ts : string option
  ; message_ts : string option
      (** [None] only while the initial [chat.postMessage] HTTP call is still
          in flight; attached immediately once Slack returns [ts]. *)
  ; settlement : prompt_settlement
  }

val register_prompt :
  approval_id:string ->
  tool_call_id:string ->
  keeper_name:string ->
  tool_call_name:string ->
  channel_id:string ->
  ?thread_ts:string ->
  ?message_ts:string ->
  ?now:float ->
  unit ->
  unit
(** Register an active prompt before (or upon) posting to Slack. When [now] is
    supplied, expired [Timed_out_pending_late] entries are reaped first. *)

val attach_message_ts : approval_id:string -> message_ts:string -> unit
(** Attach Slack's returned [ts] to an already-registered prompt. No-op if the
    prompt was already removed. *)

val find_prompt : now:float -> approval_id:string -> active_prompt option
(** Look up a registered prompt by [approval_id]. Returns [None] for expired
    [Timed_out_pending_late] entries ([now > expires_at]). *)

val claim_slack_settlement :
  approval_id:string ->
  actor:string ->
  outcome_label:string ->
  bool
(** Atomically transition an [Open] prompt to [Settled_via_slack] before
    calling {!Keeper_tool_approval_registry.settle}. Returns [true] iff this
    call won the [Open -> Settled_via_slack] transition (preventing double
    settlement and duplicate concurrent [chat.update] calls). *)

val update_slack_settlement :
  approval_id:string ->
  actor:string ->
  outcome_label:string ->
  unit
(** Update the recorded [actor] and [outcome_label] on an already-claimed
    [Settled_via_slack] prompt (e.g., when a racing click transitions into a
    remembered late approval). No-op if absent or not [Settled_via_slack]. *)

val mark_timed_out :
  now:float ->
  ttl_sec:float ->
  approval_id:string ->
  active_prompt option
(** Called when [Tool_approval_settled { outcome = Timed_out }] arrives:
    - Reaps expired [Timed_out_pending_late] entries at [now].
    - If [Open] and [ttl_sec > 0.0], transitions to
      [Timed_out_pending_late { expires_at = now +. ttl_sec }] and returns the
      prior [Open] entry so the adapter removes the buttons while keeping
      coordinates available for a racing late click.
    - If [Settled_via_slack _], removes the entry and returns it so the adapter
      skips overwriting the gateway's [chat.update]. *)

val claim_late_settlement : now:float -> approval_id:string -> bool
(** Atomically consume a non-expired [Timed_out_pending_late] prompt (reaping
    expired entries at [now]). Returns [true] iff this call claimed the single
    late-approval attempt. *)

val take_prompt : approval_id:string -> active_prompt option
(** Atomically remove and return the registered prompt for [approval_id], or
    [None] if absent. *)

val remove_prompt : approval_id:string -> unit
(** Remove any registered prompt for [approval_id]. *)
