(** Who wrote a text a Keeper reads, in the form it is stored: RFC
    a-turn-that-read-others-text-asks-before-acting-outward §3.1. A session
    record line and a queue row keep the same values. *)

type t = (Authz_types.User_id.t, string) Outside_text_laws.identity

val kind : t -> string
(** The [kind] of {!to_json}: where the text came from, without whose it is. *)

val to_json : t -> Yojson.Safe.t
(** An object whose [kind] names the constructor ([slack_account],
    [discord_account], [masc_person], [operator_console], [bot_app],
    [web_domain], [addon_output], [workspace], [unknown]) with the
    constructor's fields. A Slack account whose workspace is not known has
    [team] [null]. *)

val of_json : Yojson.Safe.t -> (t, string) result
(** The inverse of {!to_json}. An unknown [kind], a missing field or a person
    id {!Authz_types.User_id.of_string} refuses is an error, never
    [Unknown_writer]: a row that does not decode is not a row that says it
    does not know. *)
