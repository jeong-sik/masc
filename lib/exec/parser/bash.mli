(** Public entry point for the Bash subset parser.

    [parse_string s] feeds [s] through the Menhir grammar and returns
    a [Shell_ir.t Parsed.t]. The subset accepts literal arguments with
    quote metadata, command substitutions in argument and assignment-value
    positions, pipelines, command sequences, literal environment assignments,
    fd-to-fd and file redirects, and quoted literal heredocs. Variable
    expansions are outside the accepted subset.

    A word in front of the command is an assignment when its name and its [=]
    stand outside quotes, as in the shell: [A="1" cmd] sets [A], and
    ["A=1" cmd] names a program [A=1].

    Each call owns its token/piece counter. Nested command substitutions
    share that counter and the existing 50,000 limit; a fresh public call
    starts a fresh counter.

    Lexer exclusions become [Parsed.Too_complex _], token-limit failures
    become [Parsed.Parse_aborted `Token_limit_50k], and Menhir syntax errors
    or lexer [Failure] become [Parsed.Parse_error _]. A nested substitution's
    refusal is returned unchanged. *)

val parse_string : string -> Masc_exec.Shell_ir.t Masc_exec.Parsed.t

(** One more word behind a source text. *)
type word_behind =
  | Literal of string * Masc_exec.Shell_ir.arg_meta
      (** Its text and mark, as a [Lit] holds them. *)
  | Unknown_text
      (** A word that holds a variable or a substitution: its text is not
          known when the line is read. *)

val parse_string_then_word :
  string -> word_behind -> Masc_exec.Shell_ir.t Masc_exec.Parsed.t
(** [parse_string_then_word s w] parses the tokens of [s] followed by one more
    word [w]. This is how ksh reads [s "$@"] for the first argument behind
    [s].

    A [Literal] is not split into tokens: a quote, a separator or a space
    inside it is a character of the word. It stands where a word may stand,
    as an argument, a program name or a redirect target, with one difference
    from ksh: where a program name may stand, a text of the form
    [NAME=value] whose mark puts no quote before the [=] is read as an
    assignment, which ksh does not do for a word of ["$@"].

    [Unknown_text] stands only as an argument behind a command of [s], and a
    [Parsed] answer says that it does. The word is not in the answer: the
    caller holds it. Where it would be a program name or a redirect target
    the answer is [Parse_error], as a variable is refused in those places in
    a source text. *)
