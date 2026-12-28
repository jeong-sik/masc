(** Masks a text that a person or a model reads and nothing runs: a question, an answer,
    a file, a message for a reviewer.

    {!Secret_patterns.redact_text} is made for logs. It hides a header to the end of its
    line, and a private key with no end to the end of the text, so a question loses the
    words that ask it. Here the words around a secret stay. *)

val redact : string -> string
(** The text with [[REDACTED]] for each secret in it.

    Behind the name of a header the value goes, and the sentence goes on:
    [Authorization: Bearer x1, then call /v2] becomes
    [Authorization: Bearer [REDACTED], then call /v2]. In quotes the value is all of the
    quoted text: [-H 'Cookie: a=b; c=d'] becomes [-H 'Cookie: [REDACTED]']. The token of a
    [Bearer x1] goes with no header name too, and so do a private key, a token of a known
    shape, and the user and the password in a URL.

    What only names a value is no secret and stays: [$TOKEN], [<token>], [{token}], [%s],
    [$(cat t)], the [Bearer] itself, and a name that is made of words, as [sk-prod].

    With no quotes the word behind a header name can also be the next one of the sentence, as
    in [Cookie: see https://h.test/v1] and [Authorization: 401]. A key header has no
    scheme. Its first word goes even if made of letters alone. This can hide an ordinary
    word in [X-Api-Key: rotate now]. These secrets can stay in view:
    - a short one behind another word: [X-Api-Key: is pw12];
    - one in a header that is not written as [Name: value]: [HTTP_COOKIE=a=b],
      [{"name":"Cookie","value":"a=b"}] and [{Authorization: a || 'x1'}]. *)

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

(** {1 For {!Approval_text_mask} and {!Command_secret_mask}}

    A place is an offset in the text. A run goes from [first] to [past], the place behind
    its last character. *)

val starts_at : string -> int -> string -> bool

val skip : string -> int -> stop:int -> (char -> bool) -> int
(** The first place from there up to [stop] whose character is not one of these. *)

val holds : string -> int -> stop:int -> (char -> bool) -> bool
(** Whether a character from there up to [stop] is one of these. *)

val line_past : string -> int -> stop:int -> int
(** The end of the line that goes on there, or [stop]. A [\n] and a [\r] as they are written
    in printed JSON end it too. *)

val is_behind_a_line_end : string -> int -> bool
(** Whether a line end that is written in this way ends there. *)

val offsets : Re.re -> string -> (int * int) list

val cover : string -> (int * int) list -> string
(** The text with a mask over each of these runs, which are in order. One that starts in
    another is left out. *)

type header =
  { name : int
  ; name_stop : int
  ; value : int  (** behind the colon and the blanks around it *)
  ; is_closed : bool  (** a quote sign ends the name, as in [{"Cookie": "a=b"}] *)
  }

val opening_sign : string -> int -> stop:int -> (int * int) option
(** The quote sign that opens a text there, with its slashes: where it starts and ends. *)

val sign_letters : string
(** Up to two of these can stand in front of it in a program, as in [rb"x"]. *)

val headers : string -> header list
(** The names of {!Secret_patterns.sensitive_header_names} that have a colon. *)

val header_words : string -> (int * int) list
(** The words that {!redact} hides behind the names of headers. *)

val names_scheme : string -> bool
(** [Bearer], [Basic] and the like, in any case. *)

val name_past : string -> int -> stop:int -> int option
(** The end of what only names a value there: [$TOKEN], [<token>], [%s]. *)

val equals_at : string -> int -> stop:int -> int option
(** The [=] of the [name=] that starts there. *)

val holds_a_value : string -> first:int -> past:int -> bool
(** Whether the first word of the run holds more than what only names a value, as
    [$TOKEN] does. *)

val is_identifier : string -> first:int -> past:int -> bool
(** Whether a person writes the run in a program, as [authHeader] and [K8S_TOKEN]. *)

val is_credential : string -> first:int -> past:int -> bool
(** Whether the run looks as if a machine made it: letters behind digits, or a long one
    with a digit. *)

type bearer =
  { scheme : int
  ; token : int
  ; token_past : int
  }

val bearers : string -> bearer list
(** Each {!Secret_patterns.bearer_token_re} in the text. *)

val is_token : string -> bearer -> bool
(** Whether it is a token, and not a path or a version behind the word [bearer]. *)

val sk_names : string -> int list
(** Where the names start that {!Secret_patterns.redact_text} takes for a key, for their
    [sk-], and that are made of words: [sk-prod]. *)

val key_begin : Re.re
val key_end : Re.re

val key_end_past : string -> int -> int option
(** The end of the line that ends a private key, when that line starts there. *)

val key_line : int
(** The characters that a line of a private key has at least, all but the last one. *)

val key_part : int
(** Fewer are enough for the last line, and for a token behind another value. *)

val is_key_char : char -> bool

val is_path : string -> first:int -> past:int -> bool
(** Whether a run of the characters of a key is the path of a file. *)
