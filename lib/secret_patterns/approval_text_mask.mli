(** Masks a text that a person reads to approve a call.

    {!Secret_patterns.redact_text} is made for logs. It takes a sensitive header
    to the end of its line, a private key with no end to the end of the text, and
    [$(..)] as part of a URL's password. In a command that hides what runs behind
    the secret, and the person allows what they did not see. These functions run
    the same redaction and hold it to the value itself.

    Of a header they mask the credential ([Bearer x] keeps its scheme) and the value of
    each [name=value] behind it: up to the end of the quoted text or of the line it is in,
    and with no quote around it behind a [,] only. The header can also be a name in a
    program that a command is given ([node -e "f({Authorization:'Bearer x'})"]). With no
    header name they mask the token of a [Bearer x1] that is a value, as in
    [AUTH="Bearer x1"] and [send.py Bearer x1], when it holds a digit. No mask holds a
    space, a line end, a quote sign or a shell sign, except one over a whole key
    block.

    What [curl] is given it sends, and nothing runs it
    ({!Command_secret_mask.sent_arguments}). An argument that is a header from its start
    is masked as one in a text that is only read ({!Prose_text_mask}):
    [curl -H 'Cookie: a=1; b=x&y' h] shows [curl -H 'Cookie: [REDACTED]' h].
    This includes [curl -sSLH' Cookie: a|b' h]. A header name
    further on can be a user in a URL, and what is behind it the host:
    [curl https://cookie:x1@h/up] shows [curl https[REDACTED]h/up].

    Where the end of a value is in doubt the text is shown, so these stay in view: what
    follows a [&], a [|] or a [;] in a header outside a direct [curl] call
    (including [sudo curl] and [wget]) and is no [name=value],
    as the [x] of [tool -H 'Authorization: Bearer 1|x'], for [bash -c 'Cookie: a&run'] runs
    [run]; a [$] or [{] and what follows it in a value ([x$IFS/tmp/run],
    [x${IFS:0:1}/tmp/run], [x{-o,/tmp/pwn}]); a
    [Bearer x1] whose second word is what runs ([A=bearer run1]); the path in a
    [; name=/path]; what follows a [;] behind a header with no quote around it; a URL's
    password with [$(], two of [;] and [&], or one of them and a [$] in it; a key block's
    lines of less than 40 characters when it holds anything else; and the header in
    [A=Cookie: x], [> Cookie: x] and [sudo -p Cookie: x], where [x] is what runs.

    One plain word can still be what runs, which this does not see:
    [Cookie: a=b; T=run; $T] on a line of its own. *)

val redact : redact_text:(string -> string) -> string -> string
(** [redact_text] is {!Secret_patterns.redact_text}, or one that also masks a
    Keeper's own values. The text is cut before it, so a value of the Keeper that
    crosses a cut is not found: mask those first
    ({!Keeper_secret_redaction.redact_approval_text}). A second pass hides
    no command, but it can mask one more word in front of a value. *)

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
