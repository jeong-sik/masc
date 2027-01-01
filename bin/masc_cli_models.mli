(** [masc models]: what the model screens do through the server, for [masc
    setup] (RFC models-are-accounts-and-orders, D10). Each command prints
    JSON under the names those screens use. While a server runs the workspace,
    it saves and it asks; without one the command does. *)

val ready_to_ask : base_path:string -> (unit, string list) result
(** What a command that asks accounts of the workspace does before the first,
    and once: it says that it asks as the single user of the workspace, and
    reads the prompts of this binary. The error is why it may not, as on a
    workspace set up for the accounts of several people (plan D2-2 to D2-4). *)

val last_check : base_path:string -> port:int -> (unit, Masc_cli_setup.check_failure) result
(** What [masc setup] does before it goes on: ask the accounts that Keepers
    call, in turn, until one can work, by the rule of [masc models check]. It
    reports a model failure separately from an unavailable check. On a running
    server it asks each account on the file read by setup. An unconfirmed
    check stops the sequence. Only an unowned workspace may check through
    clients in the setup process. Failure to identify or reach its owner
    stops the check before any account is asked. A starting owner is awaited. *)

val load_saved : config_root:string -> base_path:string -> port:int -> int
(** The last step of [masc setup]: the server that runs the workspace loads the
    file of [config_root], which setup checked. It prints what came of it and
    returns the exit status. A server that reads another folder is refused. *)

val cmd : int Cmdliner.Cmd.t
