(** Masks a text that a person or a model reads and nothing runs: a question, an answer,
    a file, a message for a reviewer.

    {!Secret_patterns.redact_text} is made for logs and takes a sensitive header to the
    end of its line, and a private key with no end to the end of the text. The words
    behind the secret go with it, and a question loses what it asks. *)

val redact : string -> string
(** The text with [[REDACTED]] for each secret that {!Secret_patterns.redact_text} finds,
    and the words around it as they were.

    In the place of a header value every word with a letter or a digit of ASCII goes, for
    that is what such a value is written with, and words next to each other go as one:
    [Cookie: a=b; c=d] becomes [Cookie: [REDACTED]]. The value ends with the quoted text
    or the argument it is in ([curl -H X-Api-Key:x h.test/v1]), or else with its line. In
    doubt it ends later.

    These stay in that place:
    - a word of another script, as in [Cookie: 작은 파일];
    - the name of a scheme, as in [Authorization: Bearer [REDACTED]];
    - what only names a value: [$TOKEN], [${{ secrets.TOKEN }}], [<token>], [{token}],
      [%TOKEN%], and a mask.

    Of a URL's password the same names stay ([https://bot:$TOKEN@h]). A private key goes
    from the line that starts it to the one that ends it. With no such end it goes to the
    end of the text. Where no key stands between or behind them, the lines are only named
    and stay.

    A text in which [redact_text] finds nothing comes back whole, and so does a text that
    is masked already. *)

val redact_named : names_secret:(string -> bool) -> string -> string
(** The text with [[REDACTED]] for each value behind a name that [names_secret] says is one
    of a secret, on the line of that name: [DB_PASSWORD=x], [password: x], ["password": "x"],
    [token => x], [--password x], and the same in JSON that was printed once more
    ([\\"password\\":\\"x\\"]). The name can stand out as Slack and Markdown write it
    ([*password*: x], [**password:** x]). The value is what comes next behind the sign: of
    [const password: string = "x"] that is the type.

    A value in quote signs goes up to the one that closes it, or else to the end of its line.
    One without is a word, and in a query it ends with the parameter ([?token=x&page=2]). It
    goes on to the end of the line where it can hold blanks: on a line that begins with the
    name, as in [.env] and in YAML, and as an object or a list. Where the word holds the next
    such name, it goes on to the end of that value, as in [{"token":null,"password":"x y"].
    Of the value the same stay as in {!redact}: a word of another script, the name of a
    scheme and what only names a value.

    A key of many lines goes only as far as the line of its name, and a secret that is known
    by its value can go in part. So {!redact} and that value come first. *)

(** {1 For {!Approval_text_mask}} *)

val starts_at : string -> int -> string -> bool

val skip : string -> int -> stop:int -> (char -> bool) -> int
(** The first place from there up to [stop] whose character is not one of these. *)

val slashes_before : string -> int -> int
(** Where the backslashes start that end there. *)

val past_written_line_ends : string -> int -> stop:int -> int
(** The end of the line ends that are written there as [\n] or [\r], as in printed JSON.
    The place itself when none is. *)

val offsets : Re.re -> string -> (int * int) list

val cover : string -> (int * int) list -> string
(** The text with a mask over each of these places, which are in order. One that starts in
    another is left out. *)

type header =
  { name : int
  ; name_stop : int
  ; value : int  (** behind the colon and the blanks around it *)
  }

val headers : string -> header list
(** The names of {!Secret_patterns.sensitive_header_names} that have a colon. *)

val names_scheme : string -> bool
(** [Bearer], [Basic] and the like, in any case. *)

val header_words : string -> (int * int) list
(** What {!redact} masks for the headers of the text. *)

val shortest_quoted_past : string -> int -> stop:int -> sign:string -> around:char list -> int
(** The end of the shell word whose quoted text goes on there, in front of the sign that
    closes it: a shell joins the parts of ['a'\''b'"c"]. [sign] is the quote sign that
    opened it, with the backslashes in front of it. [around] are the signs of the texts it
    is in, and one of these behind it ends it. When it is not known whether a backslash
    takes the meaning of [sign] away, the nearer end. *)

val around : string -> char list -> char list
(** The open quote signs without this one. *)

val word_at : string -> int -> stop:int -> int * bool
(** The end of the word there, and whether more than such names is in it. *)

val key_begin : Re.re
val key_end : Re.re

val key_line : int
(** The characters that a line of a private key has at least, all but the last one. *)

val is_path : string -> first:int -> past:int -> bool
(** Whether a run of the characters of a key is the path of a file. *)
