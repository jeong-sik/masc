type connector_post_replay =
  | Replay_native_post of
      { input : Yojson.Safe.t; route : Keeper_native_origin_reply.t; content : string }
  | Replay_discord_post of
      { input : Yojson.Safe.t
      ; channel_id : string
      ; content : string
      ; mention_user_ids : string list
      ; files : Keeper_surface_post.discord_files
      ; reply_to_message_id : string option
      }
  | Replay_slack_post of
      { input : Yojson.Safe.t
      ; channel_id : string
      ; thread_ts : string option
      ; content : string
      ; blocks : Yojson.Safe.t list
      ; mention_user_ids : string list
      ; files : Keeper_surface_post.slack_files
      }

val connector_post_gate_input :
  connector:string -> channel_id:string -> content:string ->
  mention_user_ids:string list -> ?thread_ts:string ->
  ?blocks:Yojson.Safe.t list -> ?reply_to_message_id:string ->
  ?discord_files:Keeper_surface_post.discord_files ->
  ?slack_files:Keeper_surface_post.slack_files -> unit -> Yojson.Safe.t
(** The approved input of one connector post. [discord_files] / [slack_files]
    add the fields {!Keeper_surface_post.discord_files_to_fields} /
    {!Keeper_surface_post.slack_files_to_fields} name; a text-only post has
    none. *)
val connector_post_replay_of_gate_input :
  Yojson.Safe.t -> (connector_post_replay, string) result
val connector_post_replay_target :
  connector_post_replay -> Keeper_surface_post.post_target
val connector_post_call_summary : connector_post_replay -> string option
