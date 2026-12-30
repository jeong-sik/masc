(** Where a call leaves its words, as the host found out, for the judge that
    decides on the call (RFC a-turn-that-read-others-text-asks-before-acting-outward
    §3.7.1).

    The arguments name a channel by its id, or do not name it at all, so a judge
    cannot tell from them who will read the words. The host asks the service and
    writes the answer beside the arguments. It says only what it was told: what
    Slack left out of its answer is left out here too, by the laws of
    [proofs/slack_audience]. *)

type look = Keeper_gate_types.destination_look
(** Nothing is asked before the look is called. A Slack conversation costs a
    request, so the Gate calls it only for a judge that will read the answer. *)

(** {1 Looks} *)

val nowhere : look
(** For a call that leaves no words, or leaves them where the host knows
    nothing. *)

val post :
  base_path:string -> keeper_name:string -> Keeper_surface_post.delivery_target -> look

val slack : keeper_name:string -> channel_id:string -> look
(** Asks Slack with the Keeper's own app. If Slack does not answer, the app may
    not read the conversation, or the app or workspace changes during the
    lookup, the judge is told nothing and the log says why. *)

val discord : base_path:string -> channel_id:string -> look
(** The names that the host saw. Discord is not asked. *)

val question :
  base_path:string -> keeper_name:string -> Keeper_continuation_channel.t -> look
(** A question goes back to a Slack or Discord conversation, and to the
    Keeper's own list of questions for every other route. *)

val document : base_path:string -> keeper_name:string -> string option -> look
(** The published document that gets a new version, or a new one. *)

val speech : keeper_name:string -> look
(** A text that is spoken. It is told as [Speakers] if the voice settings let
    anybody hear it, and as [Masc] if only the clip in the Keeper's own
    conversation is left. *)

val mac_app : app:string -> window:string -> look
(** The window of an app on this Mac that the call works in, by its title. *)

(** {1 What is told} *)

type slack_conversation =
  { name : string option
  ; kind : Slack_audience_laws.kind option
  ; members : int option
  ; other_organizations : bool option
  ; with_owner : bool option
  }

type t =
  | Masc  (** A dashboard conversation, or the list of questions. *)
  | Speakers
      (** Of this host, or of the voice server that the operator named. The same
          text stays in the Keeper's own conversation. *)
  | Document of { open_link : bool option }
      (** Whether its link opens for somebody who has no account here. *)
  | Slack of slack_conversation
  | Discord of
      { server : string option
      ; name : string option
      }
  | Mac_app of
      { app : string
      ; window : string  (** Its title, as the app gives it. Empty when it has none. *)
      }

val slack_conversation :
  owner:(unit -> string option) ->
  Slack_rest_client.conversation_audience ->
  slack_conversation
(** [owner] is the account that the Keeper's owner registered, if the host knows
    one. It is asked for a direct message only, when Slack names the other
    side. *)

val to_yojson : t -> Yojson.Safe.t
(** What [judge.destination] explains to the judge. A fact that is not known has
    no field. *)

module For_testing : sig
  val slack :
    environment:(unit -> Runtime_account_access.keeper_access_environment) ->
    read:(token:string -> channel_id:string ->
      (Slack_rest_client.conversation_audience, Slack_rest_client.error) result) ->
    keeper_name:string -> channel_id:string -> look
end
