(** A post to Slack before it is sent: its blocks, its files, and whether the
    request that was approved still stands. *)

val slack_post_team :
  slack_reach:Channel_gate_slack_state.reach ->
  continuation_channel:Keeper_continuation_channel.t option ->
  channel_id:string ->
  string option

val slack_files_held :
  base_path:string -> keeper:string -> Keeper_surface_post.slack_files -> (unit, string) result
(** The check a Slack post's files pass before approval: each id is readable
    by [keeper]. It changes no file. *)

val slack_files_promoted :
  base_path:string -> keeper:string -> Keeper_surface_post.slack_files -> (unit, string) result
(** Makes a Slack post's files durable right before the gate. [keeper] is
    asked for again, as in {!Keeper_discord_post_files.promoted}. *)

val slack_files_prepare :
  base_path:string ->
  approved:Keeper_post_uploads.t ->
  Keeper_surface_post.slack_files ->
  (Slack_rest_client.upload_file_spec list, string) result

val mentions_of_post : mention_user_ids:string list -> string -> (string list, string) result
(** Everyone a Slack post mentions: [mention_user_ids] and the people its
    content calls with [<@ID>] or [<!subteam^ID>], sorted, each once. The whole list is checked
    against the channel's people and shown to whoever approves the post. *)

val slack_question_blocks : string -> Yojson.Safe.t list
(** The blocks of a question without controls, drawn from the text on record,
    whose secrets are masked. A text over one message shows the part that fits,
    then says that the rest is on the dashboard. *)

val slack_post_blocks :
  mention_user_ids:string list ->
  content:string ->
  Keeper_surface_post.slack_files ->
  Keeper_surface_post.rich_block list option ->
  (Keeper_surface_post.rich_block list, string) result
(** The blocks a Slack post's approval pins, with secrets already masked in
    [content] and the custom blocks. Beside files, custom blocks follow the
    mentions and content as blocks; files alone carry none. [Error] says why
    one message cannot hold them, so nothing is left out in silence: only the
    pictures of [content] past Slack's block count are, and the last block
    says how many. A picture whose address is too long for a block keeps its
    link in the text. *)

val slack_post_check :
  string option ->
  keeper:string ->
  token:string ->
  Keeper_continuation_channel.t ->
  unit ->
  bool

type slack_post_review =
  | Ordinary_post
  | Reviewed_elsewhere of { reviewer : string; origin : Keeper_continuation_channel.t }
  | Review_without_registration
  | Review_mismatch

val slack_post_review :
  base_path:string ->
  keeper_name:string ->
  continuation_channel:Keeper_continuation_channel.t option ->
  channel_id:string ->
  ask_id:string option ->
  actual_input:(unit -> Yojson.Safe.t) ->
  Keeper_gate.authorization_source ->
  slack_post_review

val authorize_slack_post :
  keeper:string ->
  continuation_channel:Keeper_continuation_channel.t option ->
  ask_id:string option ->
  slack_post_review ->
  string ->
  bool
(** The last argument is the token of the app that posts. *)
