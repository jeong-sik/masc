(** What the channel has seen of one turn's reply. *)

type t

val create :
  (answer:Ids.Turn_ref.t option -> (unit, Connector_laws.failed_reply) result -> unit) -> t
(** Given the reader of the report. *)

val text_flight : t -> Keeper_chat_discord_calls.flight
(** For the calls that carry the reply's text. *)

val record : t -> Connector_laws.effect_evidence -> unit
(** One part of the text, or of a reply that has none. *)

val observe :
  ?may_exist:bool ->
  t ->
  (unit, Discord_rest_client.error) result ->
  (unit, Discord_rest_client.error) result
(** {!record} what this result shows. [may_exist]: the same text may already be
    on the channel, so a refusal proves nothing. *)

val unless_cancelled : t -> may_exist:bool -> (unit -> 'a) -> 'a
(** Record what a cancellation leaves of a required part, and propagate it. *)

val uploaded : t -> Connector_upload.t -> unit
(** One group of files. Only one that holds a part of the answer counts. *)

val text_complete : t -> bool
(** A table can put rows in a required file. Its upload contributes to the
    answer receipt, but only text, including any fallback rows, decides whether
    the channel has seen enough to explain a missing file. *)

val finish : t -> answer:Ids.Turn_ref.t option -> unit
(** Report the reply, if any part of it was attempted. *)
