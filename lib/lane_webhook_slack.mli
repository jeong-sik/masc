(** Slack signs the original bytes of both form and JSON requests. Only
    decode a form after authenticating it or reading a retained observation. *)

val is_form : string -> bool
(** Identifies form bodies without consulting mutable transport headers.
    The same discriminator protects retained bytes on the evidence route. *)

type form = {
  payload : Yojson.Safe.t;
  has_occurrence : bool;
}

type input = Ssl_check | Submission of form

val decode_form : string -> (input, string) result
(** Keep slash commands and user actions. Exclude callback credentials,
    response URLs, one-use triggers and the original message or view. *)
