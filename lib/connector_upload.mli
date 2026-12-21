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

val refused : provider -> required:bool -> t
(** One local file that could not be included in a request. *)

val interrupted :
  provider -> required:bool -> files:('a * 'a list) -> in_flight:bool -> t

val evidence : t -> Connector_laws.effect_evidence
val record : Connector_laws.reply_receipt -> t -> Connector_laws.reply_receipt
(** Only a required group may change the receipt of the answer. *)

val checked_references : provider -> count:int -> string list -> string list option
(** Only service identifiers of the expected kind and quantity. This
    display check cannot promote or revoke a transport confirmation. *)
