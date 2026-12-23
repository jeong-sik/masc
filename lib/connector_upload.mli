(** The file groups of one connector reply, in attempt order. The caller
    decides whether each group carries the answer or supplements its text.
    No filenames, captions, URLs, channel ids, bytes or diagnostics are kept. *)

type provider = Slack | Discord
type t = private
  { provider : provider
  ; required : bool
  ; count : int
  ; status : string list option Connector_laws.upload_status }

val slack :
  required:bool -> files:('a * 'a list) ->
  (string list, Slack_rest_client.upload_failure) result -> t
(** One confirmation per file in request order. A failure before the
    completion step cannot have posted to the conversation. *)

val discord :
  required:bool -> files:('a * 'a list) ->
  (string, Discord_rest_client.error) result -> t
(** One message id for the entire request, even after a rate-limit wait. *)

val discord_reports :
  required:bool -> files:'a list -> string Connector_laws.upload_status -> t list
(** The document or voice message that carries these files can follow
    several text-only writes. An empty list produces no file receipt. *)

val before_post : provider -> files:'a list -> t list
(** Files an explicit post must deliver as a unit, before dispatch. *)

val refused : provider -> required:bool -> t
(** One local file that could not be included in a request. *)

val interrupted :
  provider -> required:bool -> files:('a * 'a list) -> in_flight:bool -> t

val unprepared_slack : required:bool -> count:int -> t list
(** Accepted local files whose names could not be prepared. No request
    started. Count only the readable files, excluding earlier refusals. *)

val record : Connector_laws.reply_receipt -> t -> Connector_laws.reply_receipt
(** Only a required group can change the answer receipt. A supplementary file
    cannot complete the answer or invalidate text already delivered. *)

val record_visibility :
  Connector_laws.effect_evidence -> t -> Connector_laws.effect_evidence
(** Accumulate evidence for the whole conversation write. If a later request
    fails, even a supplementary file may already be visible. This evidence
    alone cannot establish that the answer succeeded. *)

val checked_references : provider -> count:int -> string list -> string list option
(** Only service identifiers of the expected kind and quantity. This
    display check cannot promote or revoke a transport confirmation. *)
