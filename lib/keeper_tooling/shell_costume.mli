(** A shell wearing an argv costume.

    [argv:["sh";"-c";"cd x && build"]] and [command:"cd x && build"] are the same
    text, but only the second crosses the gate: the first lowers to one opaque
    program with two literal arguments, so path scope, redirect policy, and the
    absence of [;] from {!Masc_exec.Shell_ir.connector} all stop applying inside
    those quotes.

    This module recognises the costume and says what the gate would have made of
    the text underneath.  It does not change what runs. *)

type t = private {
  shell : string;  (** [argv\[0\]], a bare shell name, e.g. ["sh"] *)
  script : string;  (** the command string the shell runs *)
  startup_file : bool;
      (** the shell may run a file of the home folder in front of it, as
          {!Masc_exec.Shell_invocation.reading} says *)
}

val ir_keeps_a_shell : Masc_exec.Shell_ir.t -> bool
(** Whether any stage of [ir] still invokes a shell.

    The tap asks this of the dispatch result to report whether the costume came
    off. Every stage answers, because lowering rewrites one costume and leaves a
    sibling stage's [bash -c] where it was.

    That sibling no longer arrives from Execute -- since #32662 its input
    lowers to a single [Simple] -- so in production this reads one stage.
    The multi-stage arms answer for the rest of [Shell_ir.t] and are covered
    by this module's own tests. *)

val of_argv : string list -> t option
(** [Some t] when {!Masc_exec.Shell_invocation.of_argv} reads [argv] as a shell
    running a command string.

    [None] covers two different things on purpose -- not a shell, and a shell
    whose arguments name no script that reading vouches for: no [-c], a script
    file, [-c] with nothing after it, or an option outside its table. A caller
    treats both as an ordinary program. *)

type finding =
  | Representable
      (** the gate would have lowered this text to IR and run it under policy *)
  | Refused_by_policy of string
      (** parses inside the subset, refused by the gate's own policy *)
  | Outside_the_subset of
      Masc_exec_command_gate.Shell_command_gate.too_complex_reason
      (** parses as bash, outside what the IR can represent *)
  | Unparsable of Masc_exec_command_gate.Shell_command_gate.parse_reason

val classify
  :  syntax_policy:Masc_exec_command_gate.Shell_command_gate.syntax_policy
  -> sandbox:Masc_exec_command_gate.Shell_command_gate.sandbox_context
  -> t
  -> finding
(** Classify without logging and without running anything.  Uses
    {!Masc_exec_command_gate.Shell_command_gate.decide_raw}, which logs
    nothing, so a shadow classification does not emit a line that reads like a
    real raw dispatch. *)

val finding_tag : finding -> string
(** Stable snake_case tag for aggregation.  Closed vocabulary: a new
    {!finding} arm cannot be added without choosing its tag. *)
