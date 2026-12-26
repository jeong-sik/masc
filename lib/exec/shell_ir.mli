(** Shell_ir — subset AST produced by the Menhir bash grammar (A1).

    The arm set is closed.  What the lexer refuses is rejected at parse time
    as [Parsed.Too_complex _], and bash_lexer.mll is the list: parameter
    expansion ([$NAME], [${NAME}], [${X:-y}], [$1]), arithmetic expansion
    ([$((...))]), backtick command substitution, here-strings, a heredoc
    whose tag is unquoted, process substitution, the redirect forms the
    grammar does not spell ([&>], [>|], [<>], [>&-]), backgrounding,
    subshell parentheses, and braces.  [$(cmd)] is no longer refused: it is
    read into [Subst], whose child is a complete [t].

    Three things this sentence used to name are inside the subset. [&&],
    [||] and [;] are connectors the IR holds. A heredoc with a quoted tag
    ([<<'TAG'], [<<"TAG"]) is read, because a quoted tag means the body is
    literal and needs no expansion pass. An unquoted [*] is not refused at
    all — it survives as a literal argv token, so the same text means one
    thing through a shell and another through here, and {!literal_text} does
    not answer for it.

    Control flow and a function definition have no rule of their own: [for],
    [while] and [if] lex as words, and a function definition is refused only
    because it reaches a [(].  So a loop is reported by whatever excluded
    lexeme it happens to contain, which is a tag that names a construct and
    not the loop. A [case] inside a substitution is the one exception.

    test/test_shell_costume.ml holds this as a measured table. *)

type arg_meta = { quoted : bool }
(** Whether the piece stood in quotes or behind a backslash. The shell reads
    a pattern, a home folder sign and an assignment only from what is not
    quoted, so a word keeps its pieces apart. *)

val default_meta : arg_meta
(** Not quoted. *)

(** How the next command depends on the one before it. *)
type connector =
  | And_if  (** run the next command only if the one before it exited zero *)
  | Or_if  (** run the next command only if the one before it did not *)
  | Seq  (** run the next command regardless of exit status (semicolon ;) *)

type arg =
  | Lit of string * arg_meta      (** literal text, quoted or not *)
  | Concat of arg list            (** adjacent arg pieces: [foo"bar"$X] *)
  | Var of string * arg_meta
      (** Unresolved variable syntax. Parsing and execution refuse it until
          an execution-target environment can own its interpretation. *)
  | Subst of t
      (** Command substitution: the child is a complete IR — pipes,
          sequences and nested substitutions use the same grammar. The
          child's stdout becomes exactly one argv element of the parent;
          there is no word splitting or glob after it. *)

and simple = {
  bin : Exec_program.t;
  args : arg list;
  env : (string * arg) list;      (** [FOO=bar] env prefix on the command *)
  cwd : Path_scope.t option;
  redirects : Redirect_scope.t list;
  sandbox : Sandbox_target.t;
  (** Dispatch target — defaults to [Sandbox_target.host ()].  Keeper
      callers override with a guest or SSH runner closure over the
      keeper-side runtime (Docker via [Keeper_turn_sandbox_runtime]). *)
}

and t =
  | Simple of simple
  | Pipeline of t list            (** length >= 2 — head | middle* | tail *)
  | Sequence of {
      head : t;
      tail : (connector * t) list;
    }
      (** [a && b || c] as [head = a], [tail = [And_if, b; Or_if, c]]. The
          first command is a separate field, so an empty sequence cannot be
          written down. Evaluation is left to right: each connector looks only
          at the status of whatever ran last. *)

val with_sandbox : Sandbox_target.t -> t -> t
(** [with_sandbox target ir] rebuilds [ir] with every stage's dispatch
    target set to [target], recursively — [Subst] children included, which
    is how a substitution inherits its parent's dispatch target. A
    [Delegated] stage keeps its own: it names a masc tool call whose routing
    is the delegation's. Execution reads the target from the IR
    ({!Exec_dispatch.dispatch} takes none), so a caller re-running a command
    under a different target must pass a rewritten IR — the observation
    stage does exactly this. *)

val with_sandbox_cwd : Sandbox_target.t -> Path_scope.t option -> t -> t
(** [with_sandbox_cwd target parent_cwd ir] is {!with_sandbox} with the
    parent's cwd inherited: a stage that declares no cwd of its own runs in
    [parent_cwd] — the gate already jailed that directory, so the child
    stays inside it instead of dropping to the dispatcher's default
    directory. A stage's own cwd always wins. *)

val has_variable_expansion : t -> bool
(** Includes argument concatenations, environment prefixes and every stage.
    A variable has no execution-target environment authority in this IR. *)

val argv_word : string -> arg
(** A word no shell reads: an element of an argv, or what a substitution
    printed. Every character of it stands for itself. *)

val word_text : arg -> string option
(** The text of a word as written, quotes taken off and its pieces joined.
    [None] when it holds a variable or a substitution. *)

val is_pattern : arg -> bool
(** Whether the shell may read the word as a file name pattern: it holds an
    unquoted [*] or [?], or unquoted brackets with a member between them. *)

val literal_text : arg -> string option
(** The text the shell hands over for this word when that text is on the
    line: {!word_text} of a word that {!is_pattern} does not name
    (['mkdir '/tmp/x] is [mkdir /tmp/x], [my\ file] is [my file]). A home
    folder sign stays as written: see {!may_hold_a_home}. *)

val may_hold_a_home : arg -> bool
(** Whether the shell may put a folder in place of a [~] of the word: it holds
    an unquoted one. Every shell does so in front of a word ([~/x], [~+]), and
    bash also behind the [=] or [:] of a word that looks like an assignment
    ([x=~+]). An unquoted [~] elsewhere ([HEAD~1]) counts too, although it
    stays as it is. *)

val subst_children_of_arg : arg -> t list
(** Direct [Subst] children of one arg, [Concat] flattened; children of
    children are reached by recursing on the result. *)

val has_command_substitution : t -> bool
(** Anywhere: arguments, environment prefixes, and every stage, recursively
    through nested substitutions. *)

val pp : Format.formatter -> t -> unit
