(** Parsed — four-way result of the bash subset parser.

    [Too_complex] is deliberately a polymorphic variant so the corpus
    tap can aggregate frequencies per construct type after the
    observation window (e.g. ["Cmd_subst > 30%"] -> promote in
    Phase B). Pure type-SSOT module; no value surface.

    A [Too_complex] arm is an observation, not a guess: each one is raised by
    the lexer rule that matched the offending lexeme, so the reason names the
    construct the input actually contains. Text that is not a command line at
    all — an unterminated quote, a stray character — is [Parse_error] instead,
    which carries where rather than naming a feature that is not there.

    [`Function_def] has no rule and so no producer, and [`Control_flow] has one
    for a [case] inside a [$( )] only. Both need grammar: [if] and [f()] lex as
    ordinary words, so a script using either is reported by whichever excluded
    lexeme it does reach. [`Unknown_construct] carries a word that is a program
    to one shell and an assignment to another, such as [X+=1]. *)

type reason_aborted =
  [ `Timeout_50ms | `Depth_limit | `Token_limit_50k ]

type reason_too_complex =
  [ `Heredoc
  | `Here_string
  | `Cmd_subst
  | `Shell_builtin of string
      (** [eval], [source], [.], [alias] in program position: the shell that
          runs the line parses their arguments again, which no IR node holds. *)
  | `Proc_subst
  | `Subshell
  | `Arith_expansion
  | `Param_expansion
  | `Control_flow
  | `Function_def
  | `Glob_brace
  | `Background
  | `Redirect
  | `Unknown_construct of string
  ]

type parse_error = {
  pos : Lexing.position;
  token : string;
  expected : string list;
}

type 'a t =
  | Parsed of 'a
  | Parse_error of parse_error
  | Parse_aborted of reason_aborted
  | Too_complex of reason_too_complex
