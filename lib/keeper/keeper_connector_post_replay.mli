type connector_post_replay =
  | Replay_native_post of
      { input : Yojson.Safe.t; route : Keeper_native_origin_reply.t; content : string }
  | Replay_discord_post of
      { input : Yojson.Safe.t
      ; channel_id : string
      ; content : string
      ; mention_user_ids : string list
      ; document : Discord_document.t option
      ; files : Keeper_surface_post.discord_files
      ; approved : Keeper_post_uploads.t
      ; reply_to_message_id : string option
      }
  | Replay_discord_ask_post of
      { input : Yojson.Safe.t
      ; ask_id : string
      ; channel_id : string
      ; content : string
      ; reply_to_message_id : string option
      }
      (** masc's post of a recorded question to the Discord conversation its
          answer returns to (RFC a-keeper-asks-in-discord-and-edits-its-own-post
          D2). It is not a Keeper's post: [ask_id] marks it, and only
          {!discord_ask_post_gate_input} writes that field. It mentions no one
          and carries no file. *)
  | Replay_slack_post of
      { input : Yojson.Safe.t
      ; ask_id : string option
      ; channel_id : string
      ; thread_ts : string option
      ; content : string
      ; blocks : Yojson.Safe.t list
      ; mention_user_ids : string list
      ; files : Keeper_surface_post.slack_files
      ; approved : Keeper_post_uploads.t
      }

val discord_document_of_args :
  surface:string -> content:string -> mention_user_ids:string list ->
  files:Keeper_surface_post.discord_files -> question:bool ->
  redact:(Yojson.Safe.t -> Yojson.Safe.t) ->
  Yojson.Safe.t -> (Discord_document.t option, string) result
(** Only an ordinary Discord message can use [components]. Validate the
    submitted structure and the redacted version sent to the gate.
    [None] preserves the existing Markdown, voice or host question path. *)

val connector_post_gate_input :
  connector:string -> channel_id:string -> content:string ->
  mention_user_ids:string list -> ?thread_ts:string -> ?ask_id:string ->
  ?blocks:Yojson.Safe.t list -> ?reply_to_message_id:string ->
  ?document:Discord_document.t -> ?approved:Keeper_post_uploads.t ->
  ?discord_files:Keeper_surface_post.discord_files ->
  ?slack_files:Keeper_surface_post.slack_files -> unit -> Yojson.Safe.t
(** The approved input of one connector post. [approved] binds ordinary
    upload names and attributes to the approved attachment order. [discord_files] / [slack_files]
    add the fields {!Keeper_surface_post.discord_files_to_fields} /
    {!Keeper_surface_post.slack_files_to_fields} name; a text-only post has
    none. [document] carries just the declared presentation. The wire
    layout is rebuilt from the approved text, mentions and ordered files. *)
val ask_id_field : string
(** The field that marks a question post's approved input. A Keeper's own
    post never carries it. *)

val discord_ask_post_gate_input :
  ask_id:string -> channel_id:string -> content:string ->
  ?reply_to_message_id:string -> ?question:Discord_question.t -> unit -> Yojson.Safe.t
(** The approved input of a question post: a Discord post with no mention and
    no file, the [ask_id] and any host-projected Components V2 controls. *)

val connector_post_replay_of_gate_input :
  Yojson.Safe.t -> (connector_post_replay, string) result
(** A Discord input with an [ask_id] is a question post and is read only in
    the {!discord_ask_post_gate_input} form. *)
val connector_post_replay_target :
  connector_post_replay -> Keeper_surface_post.post_target
val connector_post_call_summary : connector_post_replay -> string option
