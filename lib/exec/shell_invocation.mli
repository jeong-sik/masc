(* HIGH-RISK-UNREVIEWED: a wrong [Script] answer lets the Gate classify a text
   other than the one the shell runs. A change to the table in [read] needs a
   human review and the comparison against real shells that the PR adding this
   file describes: every argument list the reader vouches for, run through each
   shell, with a marker script on standard input. *)

(** Which text a shell invocation runs.

    [bash -lc S] is one program with two arguments to anything that reads argv,
    and the script [S] to the shell. Two judges need that script: the Gate's
    read-only table, which may let it run without a judge, and the path
    judgment, which looks inside it for destinations. Each used to find it by
    its own rule, and each rule named a text the shell does not run for some
    argument lists: an option that takes a value was read as [-c], and a word
    after [-c] was taken for the script while the shell was still reading
    options. This module is the one reading both use. *)

type reading =
  | Not_a_shell  (** the program is not one of {!shells} *)
  | Script of
      { shell : string  (** the program with any directory stripped *)
      ; script : string
      }
      (** Every shell in {!shells}, given these arguments, runs [script] as its
          command string under the option settings of the table below, or
          exits without running a command string. Files a login or interactive
          shell reads at startup are outside this claim. *)
  | Unread of { shell : string }
      (** An opaque shell invocation with no indication of a command string. *)
  | Unread_command_string of { shell : string }
      (** A command flag was seen or may be present, but the reader cannot
          identify its script. The path judge requires a readable command
          string for this case. *)

val shells : string list
(** [sh], [bash], [zsh], [dash], [ksh]. The one list: a caller that has to name
    the shells in a message or an enum reads it from here. *)

val names_a_shell : string -> bool
(** Whether a program, written with or without a directory, is one of
    {!shells}. *)

val read : program:string -> string option list -> reading
(** [read ~program args]. An argument is [None] when its text is not known
    until the command runs (a glob, a variable, a substitution).

    What is read, in order, until the first operand:

    - [-] followed by letters from [a e f i l u v x], with [c] anywhere and
      [o] only as the last letter. [+] followed by the same letters without
      [c].
    - after a cluster ending in [o], one option name from [allexport],
      [errexit], [noglob], [nounset], [pipefail], [verbose], [xtrace].
    - [--login], [--norc], [--noprofile], [--posix].
    - [--] or [-], which ends the options.

    The first operand is the script when a [c] was seen. Anything else before
    it is [Unread] or [Unread_command_string]. *)

val of_argv : string list -> reading
(** {!read} on a literal argv. The empty list is [Not_a_shell]. *)
