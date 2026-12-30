(** The environment of a Claude Code child. *)

(** The variables that turn a cloud provider on: Bedrock, Vertex, Foundry and
    Mantle. *)
val provider_switches : string list

(** Whether Claude Code reads the value of a provider switch as on. *)
val switch_on : string -> bool

type account =
  | Declared
      (** The account is the declared directory, or the key of a file. *)
  | Undeclared of { server_value : string -> string option }
      (** The account is the one of the server. [server_value] reads a variable
          of the environment of the server. *)

(** The names a child takes from the environment of the server. A [Declared]
    account takes no credential name. An [Undeclared] one takes the names of a
    cloud provider, its credentials among them, only while the switch of that
    provider is on: an AWS key the server has for other work does not reach a
    child that signs in with a subscription. *)
val inherited_names : account -> string list

(** The environment of the child: [inherited] and the switches every child of
    MASC gets. For a declared [account_home] it also holds
    [CLAUDE_CONFIG_DIR=<account_home>] and
    [ANTHROPIC_CONFIG_DIR=<account_home>/anthropic]. The second is the
    directory where Claude Code keeps what it keeps outside
    [CLAUDE_CONFIG_DIR]: the profiles of the [ant] CLI and of workload
    identity federation, and a Console sign-in made without an API key. So
    the child reads no profile of the server's OS user and none of another
    declared account. [inherited] names neither variable when the account is
    [Declared] ({!inherited_names}). *)
val of_inherited : account_home:string option -> string list -> string array

(** [ANTHROPIC_API_KEY]: the variable a non-interactive Claude Code session
    takes its API key from, before the account signed in to its home. It is
    one of the names a child on a declared account does not inherit. *)
val api_key_variable : string
