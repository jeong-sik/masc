(** What is wrong with one declared account.

    Each of these is a fault of the account and of no step: the runtime table
    keeps the account's runtimes, refuses their calls, and serves everything
    else. *)

(** Why there is nothing to call the account with. A key that an environment
    variable should hold is not here: that account has always stayed in the
    table without its key. *)
type unread =
  | Key_file of Runtime_api_key_file.read_error
      (** The file its credentials name gives no key. *)
  | Home_config of string
      (** The [config.toml] of its Codex home does not say which environment
          variables the client takes its keys from. The text names no path and
          repeats nothing of the file. *)

type t =
  | Unread of unread  (** Nothing can call the account. *)
  | Address of Agent_core.Exact_output.resolver_endpoint_error
      (** The registry of MASC's jobs takes no such address, and one refused
          address costs it every job. Chats are sent to the address as it is
          written. *)

val unread_to_string : unread -> string
val address_error_to_string : Agent_core.Exact_output.resolver_endpoint_error -> string

(** The fault, for a log and for the refusal of a configuration. It names
    neither a path nor an address. *)
val to_string : t -> string
