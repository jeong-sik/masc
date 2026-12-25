(** Masks a text that a person reads to approve a call.

    {!Secret_patterns.redact_text} is made for logs. It takes a sensitive header
    to the end of its line, a private key with no end to the end of the text, and
    [$(..)] as part of a URL's password. In a command that hides what runs behind
    the secret, and the person allows what they did not see. These functions run
    the same redaction and hold it to the value itself.

    Of a header they mask the credential ([Bearer x] keeps its scheme) and the
    values of the [; name=value] and [, name=value] behind it. With no header
    name they mask the token of a [Bearer x1] that opens a quoted text, as in
    [AUTH="Bearer x1"], when it holds a digit. No mask holds a
    space, a line end, a quote sign or a shell sign, except one over a whole key
    block. Where the end of a value is in doubt the text is shown, so these stay
    in view: a value that holds [$], any other [Bearer x1] with no header name
    ([A=bearer run1] runs [run1]), the path in a [; name=/path], what follows a
    [;] behind a header with no quote around it, a URL's password with [$(], two of
    [;] and [&], or one of them and a [$] in it, a key block's lines of less than 40 characters when it
    holds anything else, and the header in [A=Cookie: x] and [> Cookie: x], where
    [x] is what runs.

    One plain word can still be what runs, which this does not see:
    [Cookie: a=b; T=run; $T] on a line of its own. *)

val redact : redact_text:(string -> string) -> string -> string
(** [redact_text] is {!Secret_patterns.redact_text}, or one that also masks a
    Keeper's own values. The text is cut before it, so a value of the Keeper that
    crosses a cut is not found: mask those first
    ({!Keeper_secret_redaction.redact_approval_text}). A second pass hides
    no command, but it can mask one more [name=value] behind a value. *)

val redact_prose : redact_text:(string -> string) -> string -> string
(** {!redact} for a text that is read and not run: a question, an answer, a file.
    No word is a program there, so more of them is a secret: the word behind a
    header name wherever that stands ([> Cookie: x] of a log, [(Cookie: x)]), the
    next one when it can be the credential of a scheme ([Authorization: KakaoAK
    1a2b]), the [; name=value] behind it, the token of each [Bearer x1], and all of
    a URL's password. All else stays, and so does what only names a secret or a
    scheme: [Authorization: Bearer $TOKEN], [Authorization: Bearer <token>],
    [https://bot:$TOKEN@h], [Cookie: 작은 파일]. A plain word right behind a header
    name goes with its mask, as in [{Authorization: value}].

    A text that [redact_text] leaves whole comes back whole. *)

val redact_strings : on_string:(string -> string) -> Yojson.Safe.t -> Yojson.Safe.t
(** {!Secret_patterns.redact_json_with} for an approval. Below a sensitive key it
    masks each value and not the whole, so a command there still shows
    ([{"credentials":{"command":"./run"}}], {!Command_secret_mask.mask_values}). *)

val redact_json : redact_text:(string -> string) -> Yojson.Safe.t -> Yojson.Safe.t
(** {!redact_strings} with {!redact}, on the arguments before they are printed as
    one line. *)

val redact_arguments : redact_text:(string -> string) -> string -> string
(** {!redact_json} for arguments already printed as JSON; {!redact} for a text
    that is not JSON. *)
