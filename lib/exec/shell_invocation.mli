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
    options. This module is the one reading both use.

    The two judges are wrong in opposite directions. The Gate allows on what
    the script is, so it is told a script only when every shell runs that
    text: {!Script}. The path judgment refuses on what a script does, so for a
    shell this module cannot read it is handed every text the shell might
    run: [may_run] of {!Unread}. *)

type candidate =
  { command_string : string
      (** One argument, read as the command string of a [-c]. *)
  ; command_line : string Lazy.t option
      (** The same argument read as a first operand that names no file, which
          ksh 93u+ runs as a command line with the arguments behind it
          appended: the argument, then each known argument behind it as a
          quoted word. [None] for the last argument, whose command line is
          its command string, and for a bare sh, bash, zsh or dash, which
          exits at such an operand. Lazy because the lines of one argument
          list are together as long as the square of its length. *)
  }
(** One argument of a shell this module does not read, as the texts the shell
    may run from it. *)

type reading =
  | Not_a_shell  (** the base name of the program is not one of {!shells} *)
  | Script of
      { shell : string  (** the program, one of {!shells} *)
      ; script : string
      }
      (** The program is written as a bare name from {!shells}, and every one
          of those shells, given these arguments, runs [script] as its command
          string under the option settings of the table below, or exits
          without running a command string. What a shell reads before the
          command string is outside this claim: the files its environment and
          options select ([$BASH_ENV], [$ENV], zsh's [.zshenv], a login
          shell's profile). *)
  | Unread of
      { shell : string  (** the base name of the program *)
      ; may_run : candidate list
      }
      (** A shell by its base name, and no one script this module vouches for:
          a program written with a directory, which is whatever file sits
          there; no [-c]; a script file; an option outside the table; or an
          argument whose text is not known.

          [may_run] holds one {!candidate} for every argument whose text is
          known, in order. A command line that one of the shells takes from
          these arguments is among their texts, under either reading. Most of
          the texts are ones no shell runs. *)

val shells : string list
(** [sh], [bash], [zsh], [dash], [ksh]. The one list: a caller that has to name
    the shells in a message or an enum reads it from here. *)

val is_shell_name : string -> bool
(** Whether a name is one of {!shells} exactly, with no directory. *)

val names_a_shell : string -> bool
(** Whether the base name of a program is one of {!shells}. A program written
    with a directory passes this and is still never read as a {!Script}. *)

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
    it is [Unread], and so is every argument list of a program that is not a
    bare name from {!shells}. *)

val of_argv : string list -> reading
(** {!read} on a literal argv. The empty list is [Not_a_shell]. *)
