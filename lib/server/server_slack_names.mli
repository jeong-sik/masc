(** Names in a Slack event: the writer and their workspace, mentions, channels, and user groups. *)

val resolved_user_name : ?user_directory:Slack_user_directory.t -> user_id:string -> string option -> string option

val resolve_event_identity : ?user_directory:Slack_user_directory.t -> Slack_gateway_state.slack_event -> Slack_gateway_state.slack_event

val remembered_user_name : base_dir:string -> user_id:string -> string option -> string option

val render_text : app:Server_slack_gateway_app.gateway_app -> base_dir:string -> ?user_directory:Slack_user_directory.t -> ?bot_user_id:string -> string -> string

val render_event_text : app:Server_slack_gateway_app.gateway_app -> base_dir:string -> ?user_directory:Slack_user_directory.t -> ?bot_user_id:string -> Slack_gateway_state.slack_event -> Slack_gateway_state.slack_event

val remember_resolved_names : base_dir:string -> Slack_gateway_state.slack_event -> Slack_gateway_state.slack_event

val lookup_sender_team : clock:[> float Eio.Time.clock_ty ] Eio.Time.clock -> user_directory:Slack_user_directory.t option -> channel_id:string -> user_id:String.t -> (string option, Slack_gateway_state.ingress_refusal) result

val with_sender_team : clock:[> float Eio.Time.clock_ty ] Eio.Time.clock -> ?user_directory:Slack_user_directory.t -> Slack_gateway_state.slack_event -> (Slack_gateway_state.slack_event, Slack_gateway_state.ingress_refusal) result

val user_directory_of : clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> bot_token:string -> Slack_user_directory.t

val learn_channel_names : sw:Eio__core.Switch.t -> clock:[> float Eio.Time.clock_ty ] Eio.Time.clock -> keeper_name:string -> bot_token:string -> unit

val learn_usergroup_names : sw:Eio__core.Switch.t -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> base_dir:string -> keeper_name:string -> bot_token:string -> unit
