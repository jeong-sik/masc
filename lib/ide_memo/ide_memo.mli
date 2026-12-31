(** A line memo is a comment whose body follows one grammar:

    {v
    masc(AUTHOR): TEXT
    masc(AUTHOR) KIND: TEXT
    v}

    [AUTHOR] is one or more of [A-Za-z0-9_.-]. [KIND] is [decision],
    [question] or [bookmark]; its absence, or the word [comment], is a plain
    comment. [TEXT] is the rest of the line. The memo is the comment itself: it travels with the
    file into diffs, commits and reviews, and it moves with the line below
    it when the file is edited, which a line number stored elsewhere does
    not. This module is the one place the grammar is spelled. *)

type t =
  { author : string
  ; kind : Agent_observation.annotation_kind
  ; text : string
  }

(** How a language spells a comment: a pair that encloses one, or a
    prefix that runs to the end of the line. *)
type markers =
  | Block of
      { opens : string
      ; closes : string
      }
  | Line of string

val to_line : markers -> t -> string
(** The memo as one comment line in a language's syntax:
    ["// masc(alpha) question: why"] or ["(* masc(alpha): why *)"]. *)

val word_of_kind : Agent_observation.annotation_kind -> string
(** The grammar's word for every kind, the plain [comment] included. *)

val kind_words : string list
(** [word_of_kind] over every kind, in constructor order: what a schema
    enum lists and what [kind_of_word] accepts. *)

val kind_of_word : string -> Agent_observation.annotation_kind option
(** The kind a word names, [comment] included. [None] for any other word. *)

val make
  :  author:string
  -> kind:Agent_observation.annotation_kind
  -> text:string
  -> (t, string) result
(** A memo a writer can print. Refused with the reason when the author has
    a character outside [A-Za-z0-9_.-], or the text is empty or would not
    stay on one line: a C0 control other than tab (CR included), DEL, NEL,
    or the Unicode line and paragraph separators. *)

val contains : sub:string -> string -> bool
(** [contains ~sub text]: [sub] occurs in [text]. [false] for an empty [sub]. *)

val breaks_comment : markers -> t -> string option
(** Why the memo's text would not stay inside a comment spelled with
    [markers]: a block comment's closer ends it early, and its opener nests
    another one (OCaml) or reads as one. [None] when the text stays inside.
    {!to_line} prints what it is given; a writer asks this first. *)

val to_body : t -> string
(** The comment body, without markers: ["masc(alpha) question: why"]. A
    writer puts it inside the file's own comment syntax. *)

val kind_word : Agent_observation.annotation_kind -> string option
(** The grammar's word for a kind, and [None] for the plain comment, which
    the grammar spells by leaving the word out. *)

val known_markers : markers list
(** Comment syntaxes accepted when scanning source lines without an explicit
    language marker: [//], [#], [--], [(* ... *)], [<!-- ... -->], and
    [/* ... */]. *)

val parse_body : string -> t option
(** Parse a comment body produced by {!to_body} (or written with the explicit
    [comment] kind word). Returns [None] for any text outside the exact
    grammar, including unknown kind words, invalid author characters, blank
    text, or line-breaking control characters. *)

val parse_line : ?markers:markers -> string -> t option
(** Parse one source line as a memo comment. Leading and trailing horizontal
    whitespace and a trailing CR are stripped; multi-line inputs return [None].
    When [markers] is omitted, every syntax in {!known_markers} is tried.
    Block comments whose body fails {!breaks_comment} are rejected. *)

type located =
  { line : int  (** 1-based line number in the scanned text. *)
  ; memo : t
  }

type scan_result =
  { entries : located list  (** Matched memos in ascending line order. *)
  ; truncated : bool
      (** [true] when scanning stopped early because [max_bytes],
          [max_lines], or [max_entries] was reached before the end of input. *)
  }

val default_scan_max_bytes : int
(** Default byte cap for {!scan_content} (256 KiB). *)

val default_scan_max_lines : int
(** Default line cap for {!scan_content} (10,000 lines). *)

val default_scan_max_entries : int
(** Default memo count cap for {!scan_content} (200 entries). *)

val scan_content
  :  ?markers:markers
  -> ?max_bytes:int
  -> ?max_lines:int
  -> ?max_entries:int
  -> string
  -> scan_result
(** Bounded line-by-line scan of file content using {!parse_line}. Never splits
    past [max_bytes], never parses a trailing partial line cut off by
    [max_bytes], and sets [truncated = true] whenever any cap cuts off
    remaining input or memos. *)
