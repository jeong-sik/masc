(** A person's emoji on a message the Keeper wrote, taken as a turn. *)

val default_reaction_reads : app:Server_slack_gateway_app.gateway_app -> clock:[> float Eio.Time.clock_ty ] Eio.Time.clock -> Server_slack_reaction_turn.reads

val submit_reaction : app:Server_slack_gateway_app.gateway_app -> team_id:String.t option -> user_directory:Slack_user_directory.t option -> reads:Server_slack_reaction_turn.reads -> dispatch_for_delivery:(Masc.Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) -> clock:[> float Eio.Time.clock_ty ] Eio.Time.clock -> base_dir:string -> conversation:Slack_gateway_state.conversation_kind option -> event_team_id:String.t option -> Server_slack_reaction_turn.t -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
