(* Why a request of the Slack link routes is not answered as asked: one
   status and one sentence for each reason. *)

(** The reasons {!Slack_link_routes} refuses a request for. A page tells the
    person {!sentence}; a JSON answer has {!status}. Every typed refusal of
    the flow and of the zone maps to one of them, by an exhaustive match. *)
type t =
  | Bad_request
  | Not_finished
      (** The transaction, Slack, or the code did not prove an account. *)
  | Signed_out  (** The session that started the link does not act any more. *)
  | Another_person
      (** The browser came back signed in as another person than the one who
          started the link. *)
  | Several_sessions
      (** The browser came back with several session cookies, which name no
          one person. *)
  | Not_allowed
  | Not_configured  (** The server has no Slack client. *)
  | Not_found
  | Code_not_live
      (** A one-time link code was never issued, was used, was replaced, or
          is past its lifetime ({!Slack_account.Link_codes}). *)
  | Already_linked  (** The Slack account has a live link, the person's own included. *)
  | Internal_error
  | Bad_gateway
  | Unavailable

val status : t -> Login_routes.status

(** One sentence for the person, in Korean. It names no id, path or token. *)
val sentence : t -> string

(** What a refused link or unlink record means: the refusal of the state
    ({!Authz_zone.Refused}) by its reason, a zone that did not write a 503,
    and a record the route built wrong a 500. *)
val of_link_error : Authz_slack_link.error -> t

val of_callback_error : Slack_link_flow.callback_error -> t
