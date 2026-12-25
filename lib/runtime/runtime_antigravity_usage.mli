(** Reading an Antigravity account's usage windows through the official CLI,
    without a turn.

    agy 1.1.11 and later answer [agy -p "/usage" --output-format json] in print
    mode without starting an agent turn or spending quota. The read runs in a
    disposable HOME seeded from the account's OAuth file, so it never shares a
    HOME, token refresh or conversation with a Keeper's turn. The HOME is
    removed when the read ends. *)

val read_timeout_s : float
(** The bound on each subprocess of one read: the version probe and the
    [/usage] command. *)

val minimum_version : int * int * int
(** The first agy release whose print mode answers [/usage] without a turn. *)

type error = Runtime_cli_usage_command.error

val error_to_string : error -> string

val parse_version : string -> (int * int * int) option
(** [MAJOR.MINOR.PATCH] after trimming, all three decimal; anything else is
    [None]. *)

val read
  :  host:Runtime_account_access.host_account
  -> cli_path:string
  -> oauth_source:string
  -> (Runtime_provider_usage_window.report, error) result
(** Look for the client command [cli_path] as a turn does, prepare a disposable
    HOME from [oauth_source], check the version, run [/usage], and decode its
    JSON with
    {!Runtime_provider_usage_window.decode_antigravity_usage}. Nothing is
    recorded here. *)
