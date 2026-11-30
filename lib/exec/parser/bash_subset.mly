%{
open Masc_exec

type stage_part =
  | Arg of Masc_exec.Shell_ir.arg
  | Redirect of Redirect_scope.t

let file_redirect fd target mode =
  (* A parsed command writes paths as it sees them. Nothing here knows which
     filesystem that is, so the target stays untranslated and a sandboxed
     dispatch refuses it rather than opening whatever this host has. *)
  Redirect_scope.File
    { fd
    ; target = Redirect_scope.In_command_namespace (Path_scope.of_raw target)
    ; mode
    }
;;
%}

/* Bash subset grammar — Menhir LR(1).

   Productions now cover simple commands, pipelines, env prefixes
   (recognized in bash.ml from leading WORD tokens), fd-to-fd redirects,
   file redirects, and && / || between pipelines. Subsequent PRs extend
   to subset guards that mint Parsed.Too_complex rather than matching.

   The grammar emits a head pipeline plus connector-joined tails, each
   pipeline a list of raw (bin, args, redirects) triples. bash.ml adapts
   a lone stage to Shell_ir.Simple, several to Shell_ir.Pipeline, and a
   non-empty tail to Shell_ir.Sequence. */

%token <string * Masc_exec.Shell_ir.arg_meta> WORD
%token <Masc_exec.Shell_ir.arg> MIXED_WORD
/* A word whose text is not known and that is not in the source: the lexer
   never makes one. [Bash.parse_string_then_word] puts it in front of EOF. */
%token UNKNOWN_WORD
%token <string> HEREDOC_LITERAL
%token DEV_NULL
%token <int * int> FD_REDIRECT
%token <int * Masc_exec.Redirect_scope.mode> FILE_REDIRECT_OP
%token PIPE
%token AND_IF
%token OR_IF
%token SEMICOLON
%token NEWLINE
%token EOF

(* A stage is a word sequence plus redirects.  Words are already
   assembled args ([Lit] / [Var] / [Concat]) — the [bin] is decided in
   bash.ml after env prefixes are split off, because whether a word is
   the program or a binding ([FOO=$BAR cmd]) is a fact about the whole
   word, not about a token. *)
%start <(Masc_exec.Shell_ir.arg list * Masc_exec.Redirect_scope.t list) list * (Masc_exec.Shell_ir.connector * (Masc_exec.Shell_ir.arg list * Masc_exec.Redirect_scope.t list) list) list> command

%%

literal_word:
  | value = WORD { value }
  | DEV_NULL { "/dev/null", Masc_exec.Shell_ir.default_meta }

(* One shell word is one token: the lexer assembles adjacent pieces
   ([prefix=$DIR] → Concat [Lit "prefix="; Var "DIR"]) because only it
   sees adjacency — whitespace reaches the grammar as nothing at all,
   so a grammar-side piece sequence could not tell [ls -la] from
   [FOO=$BAR] and menhir's shift preference glued them alike.  A word
   holding any expansion arrives as MIXED_WORD, which the redirect
   target below does not accept. *)
word:
  | value = literal_word { let text, meta = value in Masc_exec.Shell_ir.Lit (text, meta) }
  | arg = MIXED_WORD { arg }

part:
  | arg = word { Arg arg }
  | pair = FD_REDIRECT {
      let src, dst = pair in
      Redirect (Redirect_scope.Fd_to_fd { src; dst })
    }
  (* The redirect target stays a literal, so the path policy checks the path
     the command will open. A substituted path has no value at parse time.
     [> $OUT] therefore fails to parse rather than passing unchecked. *)
  | item = FILE_REDIRECT_OP target = literal_word {
      let fd, mode = item in
      Redirect (file_redirect fd (fst target) mode)
    }
  (* A quoted heredoc arrives as its collected body: bash spells [<<] as
     a redirection whose source is content, and Redirect_scope.Literal
     is exactly that — dispatch feeds the bytes to the child's stdin. *)
  | body = HEREDOC_LITERAL {
      Redirect (Redirect_scope.Literal { bytes = body })
    }

(* [UNKNOWN_WORD] may stand behind the parts of a stage and nowhere else, so
   a line where it would be a program name or a redirect target does not
   parse. It adds nothing to the stage: the caller holds the word. A stage
   of assignments or redirects alone is refused in bash.ml with or without
   it. *)
stage:
  | head = part parts = list(part) option(UNKNOWN_WORD) {
      let args, redirects =
        List.fold_left
          (fun (args, redirects) -> function
             | Arg arg -> arg :: args, redirects
             | Redirect redirect -> args, redirect :: redirects)
          ([], [])
          (head :: parts)
      in
      (List.rev args, List.rev redirects)
    }

(* Newlines read the way bash reads them: after [|], [&&], [||] (and
   after [;]) a line break is continuation; between pipelines it is the
   same separator [;] is.  POSIX calls these [linebreak] and
   [newline_list]; [opt_newlines] is the former. *)
opt_newlines:
  | /* empty */ { () }
  | opt_newlines NEWLINE { () }

pipeline:
  | s = stage { [ s ] }
  | p = pipeline PIPE opt_newlines s = stage { p @ [ s ] }

(* One [;] may be followed by line breaks; bare line breaks separate on
   their own.  Doubled [;;] stays a parse error, as in bash. *)
seq_sep:
  | SEMICOLON opt_newlines { () }
  | NEWLINE opt_newlines { () }

command:
  | opt_newlines head = pipeline rest = command_rest EOF
    { (head, rest) }

command_rest:
  | /* empty */ { [] }
  | seq_sep { [] }
  | seq_sep head = pipeline rest = command_rest {
      (Masc_exec.Shell_ir.Seq, head) :: rest
    }
  | AND_IF opt_newlines head = pipeline rest = command_rest {
      (Masc_exec.Shell_ir.And_if, head) :: rest
    }
  | OR_IF opt_newlines head = pipeline rest = command_rest {
      (Masc_exec.Shell_ir.Or_if, head) :: rest
    }
