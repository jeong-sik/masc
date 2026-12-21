(** Which of some Slack user ids are members of one conversation, read with
    [conversations.members]. {!Keeper_surface_post}'s mention check asks it
    about the ids that the Keeper's roster does not hold. *)

val among :
  fetch_page:
    (cursor:string option ->
    (Slack_rest_client.conversations_members_ok, Slack_rest_client.error) result) ->
  string list ->
  (string list, Slack_rest_client.error) result
(** The ids of [wanted] that are members, sorted. Pages are read from the
    first until every wanted id is seen or the last page ends; an empty
    [wanted] reads nothing. A failed page is the answer. *)
