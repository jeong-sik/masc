(** Masks the secret values a shell command is given, for a person who has to
    judge the command.

    {!Secret_patterns.redact_text} finds a secret by its own shape. A password
    has none: it is known by the flag or the variable it is given to. This module
    reads those, and is kept apart from [redact_text] because that one also runs
    on logs and prose, where [token=] starts no assignment.

    The reader decides on what the command does, so what may be code is shown. A
    mask covers one run of characters that holds no space, no line end and no
    shell sign ([; & | < > ( )] and the backtick). These are shown too:
    - a value in quotes that holds one of those, as [ssh host deploy --password
      'a; run'] runs [run];
    - the name of a file ([TOKEN=/tmp/run.sh]);
    - a value that holds [*], a comma or a [\\], as [password=.*] in a search and
      [--secret id=key,src=/path];
    - a value that holds [$], as [$PASS] and [TOKEN=run$IFS/tmp/x];
    - the word after a line end, unless a [\\] carries the line on;
    - the word after a flag that is no word of its own, as in [> --password run],
      or that stands right behind a quote sign, unless that sign is the first of
      the text and starts a word: [eval A="--password run"] runs [run].

    Of [name: value] and [{"name":"value"}] the value goes when the name is one of
    a secret. These are shown:
    - a value that is what runs or code, as in [sudo -p password: run],
      [> password: run], [A=password: run] and [if token: run], also in a quoted
      text that a shell can read again;
    - a value behind a flag, as in [tool -n password: x], for the flag may take the
      name. The [-n], [-e] and [-E] of [echo] take none, so in
      [echo -n password: x] the value goes. It is shown there too when [echo] is
      not the first word of a command ([sudo echo -n password: x]), behind [!], [if],
      [A=1] or the [a)] of a [case], and behind a [<<], or a [$(] or a backtick in
      double quotes;
    - a name with no quote sign and no space behind it, as in
      [docker run token:v1];
    - an object, a list, and a value that starts with [%], or with [-] or [.]
      when it has no quote sign;
    - a value of more than one part, as in [echo password: 'v1'abc]. Behind a flag or
      a [=] all parts go: [--password 'v1'"v2"v3];
    - a value in a word that can name another before it, as in
      ['A=a\npassword: run'];
    - a text in [$'x'] that has another escape than [\n], [\t], [\\] and those of
      the quote signs: [\x3e] is a [>];
    - a name behind [<<] or behind a [$(] in double quotes, when only its quote
      sign says that a text starts there, or when its quote signs are not one on
      each side.

    The name of a header that is itself such a value stays, and what is behind its
    colon goes: in [token: Authorization: Basic x], {!Secret_patterns.redact_text}
    finds [Basic x] by that name, also when it is the next argument.

    What this does not find is still a secret in view: a value like the ones
    above, a value given to a flag of another name ([-p x]), and a value that
    starts with [-]. And one plain word can be what runs, which this does not
    see: [TOKEN=run; $TOKEN], [TOKEN=run.sh; sh $TOKEN], a word after a flag that
    takes no value ([dropdb --password production]) or that is a value itself
    ([exec -a --password run], [eval '>' --password run]), and the second name of
    an [alias a=b token=run]. Nor does it know a program that takes one argument
    and runs the next ([flock password: run]), or what a shell does with a word: a
    text behind [A=] can be the command of [bash -c] ([bash -c A="token: run"]),
    a [$(a)] can give no word ([sudo -p $(a) "password": run]), and [echo] can be a
    function that runs what it is given. Words can also become a part of another
    command: the texts that [eval] joins ([eval sudo -p 'password: run']), what a
    [$(b)] prints ([sudo -p $(echo password: run)]) and an array
    ([A=(password: run); "${A[@]:1}"]), and [echo -n password: run] in these places. A
    [>|] with a [\\] and a line end between its two signs is not seen as a redirect.
    Behind a [$(] in double quotes the quotes are not known, so a redirect can be
    missed: [sudo -p > "$(a) " "password": run]. *)

val is_secret_flag : string -> bool
(** Whether the word after this one is a secret: [--password], [--db-password],
    [--github-token], [--signing-key], [--encryption-key]. Any case. Not
    [--password=x], which holds its value, nor [--password-file],
    [--no-password], [--ask-password] and [--show-password]. *)

val redact_command : string -> string
(** Replace, with [[REDACTED]], the value after a secret flag
    ([--password x], [--password=x]) and after the name of a secret
    ([AWS_SECRET_ACCESS_KEY=x], [--env=API_TOKEN=x], [?token=x], [password: x],
    [{"password":"x"}]). Quote signs around the value stay. A name is
    one of {!Secret_patterns.sensitive_cli_flags},
    {!Secret_patterns.sensitive_cli_assignment_markers}, or ends in a word
    {!Secret_patterns.is_sensitive_key} knows (plus [signing_key] and
    [encryption_key]). [--no-password], [--ask-password] and [--show-password]
    take no value. *)

type reading
(** A command with its quotes read as a shell reads them. *)

val read_quotes : string -> reading

val starts_a_text : reading -> int -> bool
(** Whether the word that starts there is a value the command is given, and the word behind
    it is one too: in [echo Cookie: x] and in the quoted text of [send "Bearer x"] both
    are. In [sudo -p Cookie: run], [> Cookie: run] and [A=Cookie: run] the second word is
    what runs. Where the quotes are not known the answer can be [false] for a value. *)

val sent_arguments : string -> (int * int) list
(** The places of the words that a command [curl] is given, with their quote signs. It
    sends them, so nothing in such a word runs. None when the text also names [curl] in
    another place, for there it can say what the name runs: [curl() { eval "$2"; }]. None
    behind a [$(], a [${] or a backtick in double quotes, and behind a [<<]. A redirect
    target behind [<] or [>] and a word with an unquoted [$] or [{] are left out, for the
    shell writes that path, expands the word into more words, or runs a command behind
    it. *)

val names_command : string -> bool
(** Whether the value of a JSON key is what runs: [command], [cmd], [argv], [args],
    and a name that ends in [_command] or [_cmd], as [password_command]. Any case,
    trimmed, with [-] for [_]. *)

val mask_values : names_secret:(string -> bool) -> Yojson.Safe.t -> Yojson.Safe.t
(** Every string, number, boolean and null at or below a key that [names_secret]
    as [[REDACTED]]. The keys, the objects and the lists stay. So does the text a
    key that {!names_command} holds, alone or in a list: it is what runs, and
    {!redact_json} masks the secrets it is given. *)

val redact_json : Yojson.Safe.t -> Yojson.Safe.t
(** {!redact_command} on every string under a key that {!names_command}, at any
    depth. In a list, the argument after a secret flag is its
    value, and is masked under the same conditions. All other text is left as it
    is. *)

val redact_printed_arguments : redact_text:(string -> string) -> string -> string
(** The whole arguments of a call, printed as JSON, for a reader of the chat. A
    private key is masked in each string it goes through, the JSON is printed on one
    line, and [redact_text] reads the whole of that. In what it leaves come
    [redact_text] on each string and {!redact_json}. So it hides all that
    [redact_text] alone hides. Behind the name of a header all goes up to the line
    end, so of arguments on more than one line the later fields go too.
    Where these find nothing more, and in a text that is no JSON, that is all it
    does. Arguments that a stream cut off are read as far as they go, and stay cut
    off: a quote that is still open there counts as closed, for nothing of such a
    call runs. The parts of a call are not to be given one by one, for the value of
    [--password] can be in the next part. *)
