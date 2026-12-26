(* A wrong [Script] answer lets the Gate classify a text other than the one
   the shell runs. A change to the table in [read] needs the comparison
   against real shells that the PR adding this file describes: every argument
   list the reader vouches for, run through each shell, with a marker script
   on standard input. *)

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
    text: {!Script}. The path judgment refuses on what a script does, so for
    any other call of a shell it is told which texts the shell may run, in the
    closed set of {!text}. *)

type 'arg words
(** Arguments in order. Every place knows whether the argument there, or one
    behind it, may be [-c], so a shell that is handed a long tail of
    arguments does not read them again to find out. *)

val no_words : 'arg words

val arguments : 'arg words -> 'arg list

val first : 'arg words -> ('arg * 'arg words) option
(** The first argument and the ones behind it. *)

type shell =
  | Sh
  | Bash
  | Zsh
  | Dash
  | Ksh
(** The five names a shell is called by, as the base name of the program. A
    name does not say which shell the file is. *)

type 'arg text =
  | Command_string of string  (** The shell runs this argument as its script. *)
  | Command_line of
      { operand : string
      ; behind : 'arg words
      }
      (** ksh runs [operand "$@"] unless [operand] names a file it can open:
          [operand] is parsed as shell text and each argument in [behind]
          follows it as one word. [behind] is the tail of the list given to
          {!read}. Given for any of {!shells}, because the name of a program
          does not say which shell the file is. *)
  | Command_string_among of 'arg words
      (** One of these arguments may be a command string and the reader
          cannot say which: an option outside its table, or an argument
          whose text is not known, stands in front. The list is the one
          given to {!read}. No argument is run with the arguments behind
          it. *)
  | Command_string_among_or_line of
      { shell : shell
      ; args : 'arg words
      ; operand : string
      ; behind : 'arg words
      }
      (** An option outside the table in front of an argument that may be
          [-c], under any of the five names. If the file is sh, bash, zsh or
          dash it runs one of [args] as a command string, as for
          {!Command_string_among}. If the file is ksh it runs [operand "$@"]
          instead, as for {!Command_line}, and [behind] is not empty. [args]
          is the list given to {!read}; [operand] is one of them and [behind]
          is the tail behind it. [shell] is the name the program is called
          by. A caller that takes one name for one shell can hold the name
          to the reading it follows; that misses two different shells called
          by the same name. *)
  | No_text
      (** The shell runs no argument as text: it reads standard input under
          [-s], or has no operand to run. *)

type 'arg reading =
  | Not_a_shell  (** The program's base name is not in {!shells}. *)
  | Script of
      { shell : string  (** the program, one of {!shells} *)
      ; script : string
      ; startup_file : bool
      }
      (** The program is written as a bare name from {!shells}, and every one
          of those shells, given these arguments, runs [script] as its command
          string under the option settings of the table below, or exits
          without running a command string.

          [startup_file] says that the shell may run a file of the home folder
          in front of [script]: under [-l], [-i] and [--login], and zsh under
          any options. The Gate classifies the call by [script] alone when it
          is [false]. Two more things make a shell read a file first and are
          outside this claim: the environment ([$BASH_ENV], [$ENV]), whose
          assignments the caller reads, and a network socket as standard
          input, where bash reads [.bashrc]. *)
  | Shell of 'arg text
      (** Any other call of a shell, bare or behind a directory. The Gate's
          read-only table leaves it unproven: under Auto Judge the Gate runs
          it in the observation box first, and asks the judge when the call
          requests effects or the box gives no result. The path judgment
          looks inside the text. *)

val shells : string list
(** [sh], [bash], [zsh], [dash], [ksh]. The one list: a caller that has to name
    the shells in a message or an enum reads it from here. *)

val is_shell_name : string -> bool
(** Whether a name is one of {!shells} exactly, with no directory. *)

val names_a_shell : string -> bool
(** Whether the base name of a program is one of {!shells}. A program written
    with a directory passes this and is still never read as a {!Script}. *)

val read
  :  program:string
  -> text:('arg -> string option)
  -> handed:'arg words
  -> 'arg list
  -> 'arg reading
(** [read ~program ~text ~handed written] reads the arguments of [program]:
    [written], and behind them [handed], the [behind] of the {!Command_line}
    whose last command [program] is, or {!no_words}. [text arg] is [None] for
    an argument whose value is not known before the shell runs (a glob, a
    substitution). Whether an argument of [handed] may be [-c] is read off
    [handed]: [text] is not asked for it again. So [handed] must come from a
    {!read} that used the same [text]; the type does not check this, and
    marks made with another [text] are used as they stand.

    What is read, in order, until the first operand:

    - [-] followed by letters from [a e f i l u v x], with [c] anywhere and
      [o] only as the last letter. [+] followed by the same letters without
      [c].
    - after a cluster ending in [o], one option name from [allexport],
      [errexit], [noglob], [nounset], [pipefail], [verbose], [xtrace].
    - [--login], [--norc], [--noprofile], [--posix].
    - [--] or [-], which ends the options.

    The first operand is the script when a [c] was seen. When the table finds
    no command string, the arguments are read by the options of ksh 93u+,
    the one shell of the five that runs an operand as text: [-o], [-R] and
    [-T] take a value, [-c] and [-s] count behind [-] only, and [--], [-] or
    [+] ends the options. A program whose base name is [ksh] is read that way
    from the start.

    An option outside the table in front of an argument that may be [-c]
    gives, under any of the five names, {!Command_string_among}, and with
    it the line ksh would run when that line has words behind its operand:
    {!Command_string_among_or_line}. *)

val of_argv : string list -> string reading
(** [of_argv (program :: args)] is
    [read ~program ~text:Option.some ~handed:no_words args].
    [of_argv []] is [Not_a_shell]. *)
