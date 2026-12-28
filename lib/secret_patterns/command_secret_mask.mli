(** Masks the secret values a shell command is given, for a person who has to
    judge the command, and reads its quotes for {!Approval_text_mask}.

    {!Secret_patterns.redact_text} finds a secret by its own shape. A password
    has none: it is known by the flag or the variable it is given to. This module
    reads those, and is kept apart from [redact_text] because that one also runs
    on logs and prose, where [token=] starts no assignment.

    The reader decides on what the command does, so what may be code is shown. A
    mask covers one run of characters behind the name of a secret. The run holds no
    space, no line end and no shell sign ([; & | < > ( )] and the backtick), and is
    where the name says: behind a flag or a [=] at once, behind a [name:] only where
    no program can stand.

    So a secret stays in view:
    - with one of these signs in it, as in [--password 'a; b'], or with a [*], a
      comma, a [\\] or a [$], for [password=.*] is a search and [TOKEN=x$IFS/tmp/run]
      runs something;
    - when it is written as the name of a file or starts with a [-];
    - behind a [name:] that a program can take, as in [sudo -p password: run] and
      [tool -n password: x], and where the quotes are not known ({!type-reading});
    - behind a flag that does not say so, as in [docker run -u me:x].

    And a program is hidden when it is one plain word and stands where a secret does:
    behind a flag that takes no value ([dropdb --password production]), in a variable
    ([TOKEN=run; $TOKEN]), behind a program that takes one argument and runs the next
    ([flock password: run]), and in words that another command puts together or runs
    ([bash -c A="token: run"], [eval sudo -p 'password: run']). *)

val is_secret_flag : string -> bool
(** Whether the word after this one is a secret: [--password], [--db-password],
    [--github-token], [--signing-key], [--encryption-key]. Any case. Not
    [--password=x], which holds its value, nor [--password-file],
    [--no-password], [--ask-password] and [--show-password]. *)

val redact_command : string -> string
(** Mask a literal curl login as in {!redact_http_login}. Replace, with
    [[REDACTED]], the value after a secret flag
    ([--password x], [--password=x]) and after the name of a secret
    ([AWS_SECRET_ACCESS_KEY=x], [--env=API_TOKEN=x], [?token=x], [password: x],
    [{"password":"x"}]). Quote signs around the value stay. A name is
    one of {!Secret_patterns.sensitive_cli_flags},
    {!Secret_patterns.sensitive_cli_assignment_markers}, or ends in a word
    {!Secret_patterns.is_sensitive_key} knows (plus [signing_key] and
    [encryption_key]). [--no-password], [--ask-password] and [--show-password]
    take no value.

    The name of a header that is itself such a value stays, and what is behind its
    colon goes: in [token: Authorization: Basic x], {!Secret_patterns.redact_text}
    finds [Basic x] by that name, also when it is the next argument. *)

val redact_http_login : in_prose:bool -> string -> string
(** The literal password portion of a curl login, leaving the user and
    subsequent arguments in view. Only prose may mention a command after
    arbitrary words. A program can use the same options for other purposes. *)

val redact_http_arguments : string list -> string list
(** Mask login options in one executable and its arguments. A new pipeline
    stage or a substitution starts with its own executable. *)

(** {1 The quotes of a command} *)

type reading
(** A command with its quotes read as a shell reads them: ['a'\''b'], [$'a'], ["$(a "b")"],
    backticks, comments and the text behind a [<<]. Where the reading does not know what a
    shell does, it stops: at a [case] in a [$(], and at a [$'a\'b'], which dash reads in
    another way than bash. The quotes behind that place are guessed, and only for the names
    of headers and for a [Bearer]. *)

val read_quotes : string -> reading

(** Where the value of a header stands. It says what is behind the value, and that can be
    what runs. *)
type place =
  | Text of int
  (** The rest of a quoted text, or of a line that starts with the name, up to there. *)
  | Next_word of { can_run : bool }
  (** With no quotes around the name, the word behind it. [echo Cookie: x] runs none. In
      [flock Cookie: x] the program can take the name alone and run the [x]. *)
  | Glued
  (** The rest of the word, which can also be no header at all: [docker run cookie:v2]. Or the
      word behind a line end that is written: for a shell that runs the text, the [\n] in
      [bash -c 'flock \nCookie: run'] is a letter. *)
  | Prose of int
  (** The rest of a line, up to there, in a text behind a [<<] that no shell can run: a quote
      in it opens a text that has no end, as the one of [don't] in a program text. *)

val past_sign_letters : string -> int -> int
(** The quote sign behind the letters of [f"x"], which a program knows and a shell does not. *)

val value_places : reading -> (int * int) list -> place option list
(** For each header the place of its value. A header is given as the places where its name
    and its value start, in the order of the text. None when the value is what runs, as in
    [sudo -p Cookie: run], [> Cookie: run] and [A=Cookie: run], when the quotes end in front
    of it, as in [flock 'Cookie': 'run'], and behind a name that the text gives a meaning of
    its own, as [alias Cookie:=''] does. *)

(** What the word behind a [Bearer] is. *)
type token_place =
  | Given  (** a value, as in ["Authorization: Bearer x"] and [echo Bearer x] *)
  | Can_run
  (** The command can take the [Bearer] alone and run the word behind it: [ssh Bearer x]. *)

val token_place : reading -> int -> token_place option
(** For the place of the [Bearer]. None when a shell runs it or what is behind it, as in
    [A=Bearer run] and in a text that says what [Bearer] is ([Bearer() { "$@"; }]). Never
    {!Given} where the quotes are guessed. *)

val defines_no_name : reading -> bool
(** Whether the text gives no name a meaning of its own: it has no function and no [alias]. *)

(** {1 JSON} *)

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
    Where these find nothing more, the original formatting stays. For a non-JSON
    command, {!redact_http_login} also masks a literal curl login.
    Arguments that a stream cut off are read as far as they go, and stay cut
    off: a quote that is still open there counts as closed, for nothing of such a
    call runs. The parts of a call are not to be given one by one, for the value of
    [--password] can be in the next part. *)
