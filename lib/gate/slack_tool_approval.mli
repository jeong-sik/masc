(** Slack_tool_approval — interactive Approve/Deny tool approval prompts in Slack.

    Builds Slack Block Kit prompts with unique [action_id]s per button, encodes
    and strictly decodes compact button [value] payloads, renders buttonless
    settled replacements for [chat.update], enforces requester/operator
    authorization against bystander clicks in shared channels, and tracks
    in-flight Slack approval prompts in memory so clicks are verified against
    the exact posted message and turn requester. *)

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
    prompt. Fail-closed: unattributed prompts cannot be approved by arbitrary
    channel members unless a [User_only] operator is configured. *)
type authorization =
  | Authorized
  | Unauthorized of string

val authorize_actor :
  only_user_id:string option ->
  requester_user_id:string option ->
  clicking_user_id:string ->
  authorization
(** Enforce bystander protection:
    - When [only_user_id = Some op] (from [User_only op]), only [op] is
      authorized.
    - Otherwise, [requester_user_id] must be [Some req] and equal
      [clicking_user_id]. Missing requester or mismatched user is
      [Unauthorized]. *)

(** {1 In-process active prompt registry} *)

(** Whether the Slack gateway already settled and updated the prompt message, so
    {!Keeper_chat_slack} avoids overwriting the actor label or issuing duplicate
    [chat.update] calls when [Tool_approval_settled] arrives. *)
type prompt_settlement =
  | Open
  | Settled_via_slack of
      { actor : string
      ; outcome_label : string
      ; message_updated : bool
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
  ; requester_user_id : string option
      (** The Slack user who initiated the turn, or [None] if unknown. *)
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
  ?requester_user_id:string ->
  unit ->
  unit
(** Register an active prompt before (or upon) posting to Slack. *)

val attach_message_ts : approval_id:string -> message_ts:string -> unit
(** Attach Slack's returned [ts] to an already-registered prompt. No-op if the
    prompt was already removed. *)

val find_prompt : approval_id:string -> active_prompt option
(** Look up a currently registered prompt by [approval_id]. *)

val record_slack_settlement :
  approval_id:string ->
  actor:string ->
  outcome_label:string ->
  message_updated:bool ->
  unit
(** Mark an active prompt as settled via Slack button click by [actor] with
    [outcome_label]. No-op if the prompt was already removed. *)

val take_prompt : approval_id:string -> active_prompt option
(** Atomically remove and return the registered prompt for [approval_id], or
    [None] if absent. *)

val remove_prompt : approval_id:string -> unit
(** Remove any registered prompt for [approval_id]. *)
