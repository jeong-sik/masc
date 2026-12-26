(** What the channel may have seen of one turn's reply, and the one report of
    it.

    The evidence covers the complete conversation write, not only the final
    request: a rejected second page cannot retract a first page. Session
    status, approval controls and cleanup have their own results. A preview, a
    card and an empty stop are not evidence of a reply. *)

type t

val create :
  (answer:Ids.Turn_ref.t option -> (unit, Connector_laws.failed_reply) result -> unit) -> t
(** Given the reader of the report. [answer] is the turn whose answer the
    channel received in full. *)

(** {1 Evidence} *)

val remember : t -> Connector_laws.effect_evidence -> unit
val uploaded : t -> Connector_upload.t -> unit

val on_post : t -> Slack_rest_client.post_state -> unit
(** For the transport to call while one request of {!post} or {!stream} is under
    way. Cancelled in flight, that request may have been applied. *)

val post :
  t ->
  (unit -> ('a, Keeper_chat_slack_post.error) result) ->
  ('a, Keeper_chat_slack_post.error) result
(** Send a message of the reply, and remember what its result shows. *)

val stream :
  ?acknowledge:(unit -> unit) ->
  t ->
  chunks:Slack_chat_stream.chunk list ->
  blocks:Yojson.Safe.t list ->
  (unit -> ('a, Slack_chat_stream.error) result) ->
  ('a, Slack_chat_stream.error) result
(** The same for a stream call that carries [chunks] and [blocks]. One without
    text or blocks shows nothing of the reply. [acknowledge] stands in for
    remembering that the reply arrived. *)

(** {1 The visible receipt}

    Armed only for a terminal answer or an actual file result. A draft that
    matches can still be retracted by a confirmed deletion. *)

val pending : t -> Ids.Turn_ref.t option Connector_laws.pending_reply
val await : t -> Connector_laws.effect_evidence -> unit
val confirm : t -> Ids.Turn_ref.t option -> unit
val retract_preview : t -> unit

val settle : t -> answer:Ids.Turn_ref.t option -> (unit, 'error) result -> unit
(** Report the reply. A failure is reported by what the evidence shows. *)

val settle_interrupted : t -> unit
(** Report a reply that was awaited or confirmed when the turn was interrupted. *)
