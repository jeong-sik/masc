(** One named check a Keeper group defines, [[check.<name>]] in its group file
    (RFC a-production-template-brings-qualified-desks-and-typed-checks D3).

    The five fields are the whole definition: which checker box runs it,
    which harness bundle in the config folder's check-harnesses it unpacks,
    how long it may run, the command, and the failure steps it may report. A
    member picks a definition by name; it does not pick the command or the
    harness.

    The type is private so a value always holds what {!make} checked: a
    reader of a group file and a write of one apply the same rule. *)

type t = private {
  name : Patchbay_first_class.slug;
      (** The table key, with the group id's grammar. *)
  runner : string option;
      (** The checker box: a name from runtime.toml's
          [[exec.ssh.endpoints.<name>]], not blank. [None] when the file names
          none, as a template ships it: a template cannot know the operator's
          boxes. Whether the name is declared, and whether a Keeper calls that
          box its own, are questions for the run, not for the file. *)
  harness_sha256 : string option;
      (** The harness bundle's 64 lowercase hex SHA-256. [None] when the file
          names none, as a template ships it: the definition then cannot run,
          and the run says so instead of filling the place with a blank. *)
  timeout_sec : int option;
      (** Seconds after which masc cuts the run, from 1 to the largest
          GraphQL [Int] (2147483647): the exec shim
          runs nothing without a limit. [None] when the file names none; the
          run then refuses instead of picking a limit for the operator. *)
  argv : string list;
      (** The command, as given. Not empty, and its first word is not blank.
          The other words are kept exactly, blank ones included. *)
  steps : string list;
      (** The failure steps this check may report: not empty, each trimmed,
          not blank and named once. *)
}

val make :
  name:string ->
  runner:string option ->
  harness_sha256:string option ->
  timeout_sec:int option ->
  argv:string list ->
  steps:string list ->
  (t, string) result
(** The one rule for a definition. The error names the table, such as
    [[check.page].steps]. *)

val validate_list : t list -> (t list, string) result
(** A group's definitions: each name once. The order is kept. *)
