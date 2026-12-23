(** Sends a channel fork's answer to the Slack thread or Discord channel that
    its message came from. *)

val channel :
  sw:Eio.Switch.t -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  config:Workspace.config -> Keeper_fork_service.channel
(** [reply] reads the model's decision, removes secrets and refuses an answer
    that does not fit in one message, so one receipt names the whole answer.
    An answer its conversation's cable holds is refused as well
    ({!Keeper_connector_answer.release_post}), and the message goes back to the
    Keeper's own turn.
    It uses the bot that an ordinary reply in the room uses. Every Slack
    attempt, including one after a rate limit, checks the reservation, the
    original writer's authority and the current app against that same token.
    Each Discord attempt checks the fork's workspace and channel recipient
    on both sides of the journal read.
    A refusal by the service proves that nothing was posted. A lost
    answer proves nothing, and that send is not repeated. The connector
    timeline records the send when it happens; a confirmed answer points
    at the transcript row that will hold its text.

    [settled] puts the final reaction on the Slack message. Discord messages
    carry none. *)

module For_testing : sig
  val compose :
    base_path:string -> keeper:string -> Keeper_fork_dialogue.address -> string ->
    (string * string, string) result
  (** The text that the journal records and the text that goes on the wire. *)

  val slack_failure : Slack_rest_client.error -> Keeper_fork_runner.effect_result
  val discord_failure : Channel_gate_discord_state.send_error -> Keeper_fork_runner.effect_result

  val authorize_slack :
    keeper:string -> token:string -> Keeper_continuation_channel.t -> unit -> bool
  (** The per-attempt app and writer check for a validated channel reply. *)

  val authorize_discord :
    base_path:string -> keeper:string -> parent:string option ->
    Keeper_fork_dialogue.address ->
    check:(binding:(unit -> (unit, Discord_rest_client.denial * string) result) ->
      (unit, Discord_rest_client.denial * string) result) ->
    unit -> (unit, Discord_rest_client.denial * string) result
  (** The Discord attempt with [check] standing in for the supervisor's
      profile, binding and journal checks. *)

  val send_discord :
    check:(unit -> (unit, Discord_rest_client.denial * string) result) ->
    (authorize:Discord_rest_client.authorization ->
       (string, Channel_gate_discord_state.send_error) result) ->
    (string, Keeper_fork_runner.effect_result) result

  val reply :
    base_path:string ->
    release:(Keeper_fork_store.row -> Keeper_chat_writer.release_post) ->
    send:(Keeper_fork_dialogue.address -> string -> (string, Keeper_fork_runner.effect_result) result) ->
    Keeper_fork_store.row -> Keeper_fork_dialogue.t -> Keeper_fork.draft ->
    (Keeper_fork.draft * (Keeper_fork_store.row -> Keeper_fork_runner.effect_result), string) result
  (** The channel's [reply] with [send] in place of the network step: for
      Slack the wait for the app's token and the request, for Discord the
      check that the channel is still bound to the Keeper and the request.
      Everything before and after them runs. *)
end
