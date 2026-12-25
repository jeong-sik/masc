(** Reads what is typed after a slash command. *)

module Say = Masc_tui_core.Say

type refusal =
  | Left_over of string  (** Text the command has no use for. *)
  | Expected of { expected : Say.t; got : string }

type 'a reader = string option -> ('a, refusal) result
(** [None] when nothing was typed. A typed text has no space around it. *)

val first_word : string -> string * string option
(** The first word and what follows it. *)

val pieces : int -> string option -> string list
(** At most this many: words, and as the last piece everything that is left.
    Empty when nothing was typed. *)

val expected : Say.t -> string option -> ('a, refusal) result
(** Refuses the whole text and says how it is written. *)

val nothing : 'a -> 'a reader
(** The value, when nothing was typed. *)

val word : Say.t -> (string -> 'a) -> 'a reader
(** Exactly one word. *)

val word_and_rest : Say.t -> (string -> string option -> 'a) -> 'a reader
(** One word, and the text after it as it was typed. *)

val text : Say.t -> (string -> 'a) -> 'a reader
(** Any text. *)

val one_of : string list -> (string -> 'a) -> 'a reader
(** One of these lowercase names, typed in any case. *)
