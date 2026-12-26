(** The names of a JSON field that say its value is a secret, wider than
    {!Secret_patterns.is_sensitive_key}: a name that only holds such a word counts
    too ([db_password], [github_token], [signing_key]).

    [password_command] counts as well. Only {!mask_json} leaves its value, for an
    approval has to show what the call runs. The dashboard's [isSecretJsonKey]
    is the same rule; [test/fixtures/secret-display.json] holds both to it. *)

val is_secret : string -> bool
(** Any case, trimmed. The words of a name can stand apart as in [access_token],
    [access-token], [access.token] or [accessToken]. A count of LLM tokens ([input_tokens],
    [maxTokens]) and a name that points at a secret ([api_key_env], [token_file],
    [secret_path]) are no secrets. *)

val is_secret_as_written : string -> bool
(** {!is_secret} without finding the words of a name: [access_token], but not [accessToken].
    For a walk over a text that takes what stands behind such a name for its value, also on
    the next line, and shows the rest. *)

val mask_json : Yojson.Safe.t -> Yojson.Safe.t
(** For an approval. Every string, number, boolean and null at or below such a name as
    [[REDACTED]]. The names, the objects and the lists stay, and so does every
    other string: a command can read as JSON and still run what is in it. The
    text a name of a command holds, alone or in a list, stays too, also below the
    name of a secret ([{"db_credentials":{"command":"./run"}}]):
    {!Command_secret_mask.redact_json} masks the secrets that command is given. An
    object there is no command ([{"db_credentials":{"args":{"value":...}}}]). *)

val mask_json_text : string -> string
(** {!mask_json} and {!Command_secret_mask.redact_json} of the JSON a text holds.
    A text with nothing to mask, or that
    is no JSON, stays as written. Only for a text the server printed from JSON
    itself. In a command it would hide what runs: the parser drops comments, and
    in [{"db_password":1} // ; ./run.sh] the shell runs what is behind one. *)

val mask_read_text : redact:(string -> string) -> string -> string
(** For a text that is read and that nothing runs, as what a tool gave back. [redact] is
    {!Prose_text_mask.redact}, or one that also masks a Keeper's own values.

    JSON is masked as by {!mask_json_text}. A string in it can be JSON again
    ([{"output":"{\"db_password\":1}"}]), and so can a line of a text that is no JSON. What
    holds a mask then is printed again, on one line and without comments. All other text
    goes through [redact] and then, for the names of {!is_secret}, through
    {!Prose_text_mask.redact_named}.

    Not found is a value that stands apart from its name: on the next line, as in a block of
    YAML, in another field ([{"name":"DB_PASSWORD","value":"x"}]) or cell of a table
    ([| password | x |]), with no sign between them ([password x],
    [<password>x</password>]), or with more than the sign ([const password: string = "x"],
    [env["DB_PASSWORD"] = "x"], [set("DB_PASSWORD", "x")]). So is one whose name a cut took
    away, or whose name is none of {!is_secret} ([API key: x]).

    JSON nested too deep to read is masked whole, and so is JSON that holds a secret and a
    NaN or an infinity, for that cannot be printed again. *)
