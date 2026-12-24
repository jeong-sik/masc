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
  base_path:string -> Keeper_surface_post.slack_files -> (unit, string) result
(** Makes a Slack post's files durable right before the gate. *)

val slack_files_prepare :
  base_path:string ->
  approved:Keeper_post_uploads.t ->
  Keeper_surface_post.slack_files ->
  (Slack_rest_client.upload_file_spec list, string) result

val slack_text_blocks : mention_user_ids:string list -> string -> Yojson.Safe.t list

val slack_post_blocks :
  mention_user_ids:string list ->
  content:string ->
  Keeper_surface_post.slack_files ->
  Keeper_surface_post.rich_block list option ->
  Keeper_surface_post.rich_block list
(** The blocks a Slack post's approval pins. Beside files, custom blocks
    follow the mentions and content as blocks; files alone carry none. *)

val slack_post_blocks_fit :
  mention_user_ids:string list ->
  content:string ->
  Keeper_surface_post.slack_files ->
  Keeper_surface_post.rich_block list option ->
  (unit, string) result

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
