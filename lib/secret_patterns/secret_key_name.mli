(** The names of a JSON field that say its value is a secret, wider than
    {!Secret_patterns.is_sensitive_key}: a name that only holds such a word counts
    too ([db_password], [github_token], [signing_key]).

    For a screen that can also show the original. [password_command] counts as
    well, and its value may be what a call runs. The dashboard's [isSecretJsonKey]
    is the same rule; [test/fixtures/secret-display.json] holds both to it. *)

val is_secret : string -> bool
(** Any case, trimmed. A count of LLM tokens ([input_tokens], [max_tokens]) and a
    name that points at a secret ([api_key_env], [token_file], [secret_path]) are
    no secrets. *)

val mask_json : Yojson.Safe.t -> Yojson.Safe.t
(** Every string, number, boolean and null at or below such a name as
    [[REDACTED]]. The names, the objects and the lists stay. A string that is
    itself the text of an object or a list is masked the same way inside. *)
