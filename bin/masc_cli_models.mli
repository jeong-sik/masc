(** [masc models]: what the model screens do through the server, for [masc
    setup] (RFC models-are-accounts-and-orders, D10). Each command prints
    JSON under the names those screens use. While a server runs the workspace,
    it saves and it asks; without one the command does. *)

val ready_to_ask : base_path:string -> (unit, string list) result
(** What a command that asks accounts of the workspace does before the first,
    and once: it says that it asks as the single user of the workspace, and
    reads the prompts of this binary. The error is why it may not, as on a
    workspace set up for the accounts of several people (plan D2-2 to D2-4). *)

val cmd : base_path:string Cmdliner.Term.t -> port:int Cmdliner.Term.t -> int Cmdliner.Cmd.t
