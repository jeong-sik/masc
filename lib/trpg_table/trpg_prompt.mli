(** A prompt of the package. It leaves words to the package or to a table's
    ruleset, each at a token such as [{{rules}}]. *)

type t

val read : string -> string list -> (t, [> Trpg_json.log_error ]) result
(** The prompt with this text. It must name each of these tokens, and no
    other: a token that stands for nothing would reach the model, and so
    would one that lost a brace. *)

val fill : t -> (string -> string) -> string
(** One pass: what fills a token is not read for tokens. *)
