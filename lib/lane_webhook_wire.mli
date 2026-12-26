(** Wire protocols on a declared webhook connection. The direction, signing key
    and permitted protocol come from the installation. Only the signed event
    identity and application payload cross into the source journal. *)
(** The sender's name for a delivery. A retry under the same name is the same
    delivery. A sender that names none sends a new delivery every time, unless
    the connection says what makes two of them one ({!Lane_webhook_event_key}). *)
type delivery = Named of string | Unnamed
(** What a protocol carries outside its body. A CloudEvent's context, or the
    event a GitHub-style sender names in [X-GitHub-Event]; nothing for the
    other protocols. *)
type context =
  | Plain
  | Cloud_event of Lane_webhook_cloudevent.t
  | Github_event of Lane_webhook_github_event.t
type accepted = {
  delivery : delivery;
  payload : Yojson.Safe.t;
  context : context;
}
type request = Slack_ssl_check | Delivery of accepted
type error = Invalid_authentication | Invalid_payload of string
type message = { body : string; headers : (string * string) list }

val authenticate_http :
  inbound:Lane_webhook_binding.inbound -> now:float -> headers:(string * string) list ->
  body:string -> (request, error) result
(** A verified SSL check never carries an event or a delivery ID. *)

val authenticate :
  inbound:Lane_webhook_binding.inbound -> now:float -> headers:(string * string) list ->
  body:string -> (accepted, error) result
(** Pass all request headers, including repetitions, and the unmodified body. *)

val payload : protocol:Lane_webhook_config.protocol -> body:string -> (Yojson.Safe.t, string) result
(** Decode a body-only protocol after authentication. A CloudEvents
    delivery requires the retained context in the source journal. *)

val slack_form : protocol:Lane_webhook_config.protocol -> body:string -> bool
(** Slack commands and actions carry credentials in form fields. Keep
    their raw bytes private and return only a decoded projection. *)

val slack_challenge : protocol:Lane_webhook_config.protocol -> Yojson.Safe.t -> string option
(** Return the challenge string when an authenticated [Slack_v1] payload is a
    Slack Events API [url_verification] handshake. *)

val encode :
  outbound:Lane_webhook_binding.outbound -> now:float -> delivery_id:string ->
  payload:Yojson.Safe.t -> (message, string) result
(** Signs the bytes in [body]. The destination comes from the same resolved
    outbound binding. The HTTP client must transmit these exact bytes. *)
