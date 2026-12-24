(** Pure operator-facing wire projection of Keeper questions.
    Kept separate from HTTP, persistence and answer delivery. *)

val ask_row_is_open : Keeper_ask.resolution -> bool

val ask_question_json : Keeper_ask.question -> Yojson.Safe.t
val ask_resolution_json : Keeper_ask.resolution -> Yojson.Safe.t
(** A question and its resolution as an installation's questions reach the
    operator. Every question offers a free-text alternative. *)
