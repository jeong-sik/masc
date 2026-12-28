(** Masks a command, or the arguments of a tool, that a person or a judge has to approve.

    {!Secret_patterns.redact_text} is made for logs. It hides a header to the end of its
    line, a private key with no end to the end of the text, and [$(..)] as part of a URL's
    password. In a command that hides what runs behind the secret, and the person allows
    what they did not see.

    Here a mask covers a value that the command is given, and never what a shell can run.
    A literal curl password is masked first, keeping the quotes and the surrounding words.
    The header and bearer checks share one reading of the remaining quotes
    ({!Command_secret_mask.read_quotes}). No mask takes a quote sign.
    What can be either stays in view.

    A word looks as if a machine made it when it is no name, and has a digit in front of a
    letter, or 16 characters or more with a digit. With an [@] or a [/] in it it names a place,
    but a [/] can be in base64 that ends with a [=].

    So these go:
    - in the value of a header in quotes, on a line that starts with its name, and behind an
      [echo]: the credential, and the value of each [name=value] behind it, whichever program
      gets the header. [curl -H 'Cookie: a=b; c=d' h] becomes
      [curl -H 'Cookie: [REDACTED]; c=[REDACTED]' h]. A word of 16 characters or more goes right
      behind a [;], a [,], a [&] or a [|] too, when it looks as if a machine made it: a token
      can be [1|a7b..];
    - the value of a header that is one word and is written as headers are, with a capital letter
      or an [x-], as in [http h X-Api-Key:abc]. Not a file ([http h X-Api-Key:@key.txt]), and no
      word with an [@] or a [$] in it;
    - a word that a program can also run, when it looks as if a machine made it. It is the value
      in a word like [cookie:1a2b3c], which can also be the image of [docker run cookie:v2], and
      the word behind the name of a header or behind a [Bearer] with no quotes or in the middle of
      a text, as in [Use X-Api-Key: 1a2b3c for it];
    - a private key, a token of a known shape, the user and the password in a URL, and the
      password of a header in [$(echo user:x1 | base64)].

    A secret stays in view:
    - behind a blank or a sign of a shell in the value of a header, for a [bash -c] can run what
      is there: a [(], a [{], a [$] that can start the name of a variable, and a [;], a [&] or a
      [|] when what is behind it is no [name=value] and none of the words that go there;
    - behind the name of a header with no quotes or in the middle of a text, when it does not
      look as if a machine made it, for the next word can be the program: [flock Cookie: run].
      Behind an option it is, so each word stays there: [sudo -p Cookie: run1x7], and also
      [tool -H X-Api-Key: 1a2b3c];
    - in a header that is not written as one: [HTTP_COOKIE=a=b], [{"name":"Cookie","value":"a=b"}],
      [sed 's/.*/Cookie: a=b/'], ["Bearer ${TOKEN:-x1}"];
    - in a URL whose password has a comma or a quote sign in it.

    A program is hidden when its name looks like a secret and stands where one is expected:
    behind a [Bearer] or the name of a header with no quotes, and between the lines that start
    and end a private key. In a text after a [<<] that no shell can read to its end, such as a
    program with [// don't] in it, a digit in the name is enough.
    No mask knows of a program that takes a header apart and runs a piece of it. And
    {!Command_secret_mask.redact_command}, which comes behind this mask, takes the [run] of
    [flock 'Cookie': run], as it takes that of [flock 'password': run]. *)

val redact : redact_text:(string -> string) -> string -> string
(** [redact_text] is {!Secret_patterns.redact_text}, or one that also masks a
    Keeper's own values. The text is cut before it, so a value of the Keeper that
    crosses a cut is not found: mask those first
    ({!Keeper_secret_redaction.redact_approval_text}). *)

val redact_strings : on_string:(string -> string) -> Yojson.Safe.t -> Yojson.Safe.t
(** {!Secret_patterns.redact_json_by} for an approval. Below a sensitive key it
    masks each value and not the whole, so a command there still shows
    ([{"credentials":{"command":"./run"}}], {!Command_secret_mask.mask_values}). *)

val redact_json : redact_text:(string -> string) -> Yojson.Safe.t -> Yojson.Safe.t
(** {!redact_strings} with {!redact}, on the arguments before they are printed as
    one line. *)

val redact_arguments : redact_text:(string -> string) -> string -> string
(** {!redact_json} for arguments already printed as JSON; {!redact} for a text
    that is not JSON. *)
