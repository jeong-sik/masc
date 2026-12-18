(** The host programs native Add-ons run through, and how MASC finds them.

    The server starts native workers with these programs, and
    [masc browser-lane-setup] reports which of them it finds, so both read the
    names and the lookup here. *)

type t =
  | Launcher  (** Starts every native Add-on worker inside its admission. *)

val all : t list
(** Every program, in declaration order. *)

val name : t -> string
(** The executable name, e.g. ["masc-native-addon-launcher"]. *)

val locate : t -> (string, string) result
(** The real path of the first executable [name] beside the running MASC
    executable (its real path, then the path it was started as), then on
    [PATH]. [Error] names the program when it is in none of those places. *)

val command_ready : package_directory:string -> string -> bool
(** Whether a package's worker command can be started: a relative command
    containing [/] is read from [package_directory]; any other is looked up
    as a command on [PATH]. *)

val find_beside : directories:string list -> string -> (string, string) result
(** The real path of the first executable [command] in [directories], read in
    order; [PATH] is not read. [command] must be a bare name: one with a [/],
    [.] or [..] is refused. *)

val executable :
  package_directory:string -> Lane_addon_types.command_lookup -> string -> (string, string) result
(** The executable a [host_process] worker starts from its command's first
    word. [As_written] answers the word as written once {!command_ready}
    holds. [Beside_masc] answers {!find_beside} the MASC executable (its real
    directory, then the one it was started from); [Error] then names the word
    as not installed beside MASC. *)
