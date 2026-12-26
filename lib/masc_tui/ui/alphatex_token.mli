(** alphaTex text cut into tokens. *)

type directive =
  | Title
  | Subtitle
  | Artist
  | Other_text  (** [\album], [\copyright] and the other texts about a song *)
  | Capo
  | Track
  | Staff
  | Instrument
  | Key_signature
  | Clef
  | Section
  | Tempo
  | Time_signature
  | Tuning
  | Repeat_open
  | Repeat_close
  | Alternate_endings

type t =
  | Directive of { kind : directive; name : string }  (** [name] as written *)
  | Unknown_directive of string
  | Quoted of string  (** with its escapes resolved *)
  | Effect of string  (** what is between the braces of [{…}] *)
  | Chord of { members : string; length : Alphatex_rhythm.length option }
      (** what is between the brackets of [(…)], and the [.dur] after them *)
  | Bar
  | Word of string  (** anything else between whitespace; never empty *)

val read : string -> (t list, Alphatex_failure.t) result
(** Comments are dropped. A comment, string, group or chord that never closes
    is a failure: a guess at where it ends would move every beat after it. *)

(** {1 The argument at the head of the tokens}

    Each is the argument and the tokens after it; [None] when another token
    stands there. *)

val word : t list -> (string * t list) option
val quoted : t list -> (string * t list) option
val group : t list -> (string * t list) option
val chord : t list -> ((string * Alphatex_rhythm.length option) * t list) option

val skip_quoted : t list -> t list
(** The tokens after one quoted string, or all of them when none is there. *)

val take_words : (string -> 'a option) -> t list -> 'a list * t list
(** What the function makes of the words at the head, up to the first token it
    does not take, and the tokens from there on. *)
