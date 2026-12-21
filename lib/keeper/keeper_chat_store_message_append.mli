(** The writers that append one message to a transcript.

    The writers whose names end in [_once] are idempotent. A delivery key and a
    transcript slot name the row, so a replay answers with the row that is
    already there.
    [append_terminal_message_once] writes the terminal row of a delivery. A
    [terminal_row] says which: a [Reply] is an assistant row in the
    [Terminal_result] slot, a [Failed_request] is a failed-request row in the
    same slot, and a [Settled_failure] is a failed-request row in its own
    slot unless the delivery already has a terminal failure.
    [append_assistant_message_once], [append_request_failure_once] and
    [append_settled_failure_once] are fixed to one of the three.
    [append_settled_failures_once] appends a list of failures, each a
    [Settled_failure.t], against one read of the transcript.
    [append_user_message_once] writes the user row of a delivery. Its
    [mention_policy] selects parsed, connector-supplied or no mentions.
    [disposition] marks the persisted row
    [Passive_row] for conversation the Keeper was not asked to answer, and a
    [Passive_row] never carries a mention, whatever [mention_policy] and
    [extra_mentions] say. The two are kept apart because a workspace message is
    passive context for mentions yet is read as conversation.
    [passive_quote] records on the row what the turn quoted. A [Passive_row]
    given one is refused with [Error] and nothing is written.
    [append_assistant_message] and [append_user_message] write one row with no
    delivery key, and count and log a write failure instead of returning it.
    [Keeper_chat_store] includes this module. *)
open Keeper_chat_store_append_once
open Keeper_chat_types

type terminal_row =
  | Reply of string
  | Failed_request of
      { content : string
      ; failure_kind : Keeper_request_failure.Failure_kind.t option
      }
  | Settled_failure of
      { content : string
      ; failure_kind : Keeper_request_failure.Failure_kind.t option
      }

val append_assistant_message_once :
  base_dir:string ->
  keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  content:string ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?tool_calls:tool_call list ->
  ?blocks:chat_block list ->
  ?turn_ref:Ids.Turn_ref.t ->
  ?reply_capture:Keeper_reply_capture.t ->
  ?stream_lifecycle:stream_lifecycle_event list ->
  unit ->
  (append_once_result, string) result

val append_operator_reply_once :
  base_dir:string ->
  keeper_name:string ->
  operation_id:Keeper_chat_delivery_identity.Request_id.t ->
  ?operator:Authz_types.User_id.t ->
  content:string ->
  surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?blocks:chat_block list ->
  unit ->
  (append_once_result, string) result
(** Append, once per [operation_id], the reply an operator wrote and sent to
    a Keeper's channel on the Keeper's account: an assistant row whose speaker
    is the [Owner] and whose delivery key is [Operator_reply]. [operator] is
    the person who wrote it; a service credential names none. It carries no
    turn, so it answers no pending line and opens no turn. A replay answers
    with the row already there. *)

val append_request_failure_once :
  base_dir:string -> keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key -> content:string ->
  ?failure_kind:Keeper_request_failure.Failure_kind.t ->
  ?route:Row_route.t Lazy.t -> ?tool_calls:tool_call list ->
  ?blocks:chat_block list -> ?turn_ref:Ids.Turn_ref.t ->
  ?stream_lifecycle:stream_lifecycle_event list -> unit ->
  (append_once_result, string) result

val append_settled_failure_once :
  base_dir:string -> keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key -> content:string ->
  ?failure_kind:Keeper_request_failure.Failure_kind.t ->
  ?turn_ref:Ids.Turn_ref.t ->
  route:Row_route.t Lazy.t -> unit -> (append_once_result, string) result

module Settled_failure :
  sig
    type t = {
      delivery_key : Keeper_chat_delivery_identity.delivery_key;
      content : string;
      failure_kind : Keeper_request_failure.Failure_kind.t option;
      turn_ref : Ids.Turn_ref.t option;
      route : Row_route.t lazy_t;
    }
  end

val append_settled_failures_once :
  base_dir:string -> keeper_name:string -> ('tag * Settled_failure.t) list ->
  (('tag * (append_once_result, string) result) list, string) result

val append_assistant_message :
  base_dir:string ->
  keeper_name:string ->
  content:string ->
  ?tool_calls:tool_call list ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?audio:audio_clip ->
  ?blocks:chat_block list ->
  ?turn_ref:Ids.Turn_ref.t ->
  ?stream_lifecycle:stream_lifecycle_event list ->
  unit ->
  unit

val project_user_input :
  base_dir:string -> keeper_name:string ->
  content:string -> attachments:attachment list ->
  string * attachment list

val append_user_message :
  base_dir:string ->
  keeper_name:string ->
  content:string ->
  ?attachments:attachment list ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?external_message_id:string ->
  ?speaker:speaker ->
  ?extra_mentions:Keeper_identity.Keeper_id.t list ->
  unit ->
  unit

type mention_policy = Parse_mentions | Supplied_mentions | Passive_context

val accepted_user_row_id :
  base_dir:string ->
  keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  (string option, string) result

val confirm_accepted_user_row :
  base_dir:string ->
  keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  (string option, string) result

val confirm_user_append :
  base_dir:string ->
  keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  append_once_result -> (unit, string) result
(** Before enqueuing or clearing a connector receipt, re-confirm the exact
    accepted row when an earlier writer may have stopped before fsync. *)

val user_row :
  base_dir:string ->
  keeper_name:string ->
  row_id:string ->
  (Keeper_chat_store_provenance_index.user_row option, string) result

val accepted_user_row :
  base_dir:string ->
  keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  (Keeper_chat_store_provenance_index.user_row option, string) result

val user_text_sha256 : base_dir:string -> keeper_name:string -> string -> string

val append_user_message_once :
  base_dir:string ->
  keeper_name:string ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  content:string ->
  ?attachments:attachment list ->
  ?surface:Surface_ref.t ->
  ?conversation_id:string ->
  ?external_message_id:string ->
  ?workspace_id:string ->
  ?sender_workspace_id:string ->
  ?dashboard_sender:Authz_types.User_id.t ->
  ?speaker:speaker ->
  ?mention_policy:mention_policy ->
  ?disposition:disposition ->
  ?passive_quote:passive_quote ->
  ?extra_mentions:Keeper_identity.Keeper_id.t list ->
  unit ->
  (append_once_result, string) result
