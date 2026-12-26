(** The run's last message: its answer, a status or links in place of one, or
    the notice of a failure.

    It goes on the open stream when there is one, on a new stream that carries
    the run's cards, or as plain messages. What Slack may already have applied is
    not sent again. *)

type t =
  { live : Keeper_chat_slack_live.t
  ; receipt : Keeper_chat_slack_receipt.t
  ; media : Keeper_chat_slack_media.t
  ; base_url : string option
  ; reviewing : bool
      (** The reader was approved for this text alone: it brings in no picture
          and calls no user group. *)
  ; send_plain : content:string -> (unit, Keeper_chat_slack_post.error) result
  ; send_blocks :
      content:string ->
      blocks:Yojson.Safe.t list ->
      (unit, Keeper_chat_slack_post.error) result
  }

val reply :
  t ->
  string ->
  event_blocks:Yojson.Safe.t list ->
  feedback:Yojson.Safe.t list ->
  answer:Ids.Turn_ref.t option ->
  selected:Keeper_chat_events.text_response option ->
  send_files:(Connector_laws.effect_evidence -> unit) ->
  (unit, Keeper_chat_slack_post.error) result
(** [feedback] goes under the answer's last piece. [selected] is the response
    whose streamed text may be the beginning of this answer. [send_files] runs
    before the first piece is sent, with what a failure there would leave of the
    text already on the stream. *)

val blocks : t -> Yojson.Safe.t list -> (unit, Keeper_chat_slack_post.error) result
(** A reply with no text: a status, or the links and media the turn made. *)

val notice : t -> string -> (unit, Keeper_chat_slack_post.error) result
(** The failure of the run. Its open cards end as errors. *)
