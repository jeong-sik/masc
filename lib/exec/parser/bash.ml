(* Bash subset parser — wraps Menhir grammar + lexer with explicit
   failure translation to Parsed.t arms. *)

open Masc_exec

let make_parse_error (lexbuf : Lexing.lexbuf) : Parsed.parse_error =
  let pos = Lexing.lexeme_start_p lexbuf in
  let token = Lexing.lexeme lexbuf in
  { pos; token; expected = [] (* populated in later PR *) }

let is_env_name_start = function
  | 'A' .. 'Z' | 'a' .. 'z' | '_' -> true
  | _other -> false

let is_env_name_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true
  | _other -> false

(* An env binding is a fact about a whole word, so it is read from the
   assembled [Shell_ir.arg], not from a token.  A literal word keeps the
   original [NAME=value] reading; a concatenated word ([FOO=$BAR],
   [FOO=bar$BAZ]) splits at the first [=] of its leading literal piece,
   which is where the lexer ended the word it had and started the
   expansion. *)
let binding_of_literal_name_value name (value : Shell_ir.arg) =
  if String.length name > 0
     && is_env_name_start name.[0]
     && String.for_all is_env_name_char name
  then Some (name, value)
  else None

(* The name and the [=] of an assignment stand outside quotes, as in the shell:
   [A="1"] assigns, ["A=1"] is a word like any other. The value keeps the mark
   of the word, with its first quote counted from the value's own start. *)
let split_at_unquoted_equals word (meta : Shell_ir.arg_meta) =
  match String.index_opt word '=' with
  | None | Some 0 -> None
  | Some idx ->
    let split quoted_from =
      Some
        ( String.sub word 0 idx
        , String.sub word (idx + 1) (String.length word - idx - 1)
        , { meta with Shell_ir.quoted_from } )
    in
    (match meta.Shell_ir.quoted_from with
     | None -> split None
     | Some before when before > idx -> split (Some (before - idx - 1))
     | Some _ -> None)

let value_of_pieces (pieces : Shell_ir.arg list) : Shell_ir.arg =
  match pieces with
  | [ single ] -> single
  | many -> Shell_ir.Concat many

let arg_as_assignment (arg : Shell_ir.arg) :
    (string * Shell_ir.arg) option =
  match arg with
  | Shell_ir.Var _ -> None
  | Shell_ir.Subst _ -> None
  | Shell_ir.Lit (word, meta) -> (
    match split_at_unquoted_equals word meta with
    | None -> None
    | Some (name, value, meta) ->
      binding_of_literal_name_value name (Shell_ir.Lit (value, meta)))
  | Shell_ir.Concat (Shell_ir.Lit (word, meta) :: rest) -> (
    match split_at_unquoted_equals word meta with
    | None -> None
    | Some (name, value_literal, meta) ->
      let pieces =
        if String.length value_literal = 0 then rest
        else Shell_ir.Lit (value_literal, meta) :: rest
      in
      binding_of_literal_name_value name (value_of_pieces pieces))
  | Shell_ir.Concat [] -> None
  | Shell_ir.Concat ((Shell_ir.Var _ | Shell_ir.Concat _ | Shell_ir.Subst _) :: _) ->
    (* A binding name is literal text. [$FOO=bar] assigns nothing in bash
       either — it runs the expansion as a program, and [$(x)=1] is the
       same shape. Spelled out rather than left to a catch-all so a new
       [arg] constructor has to decide here. *)
    None

let split_env_prefix (args : Shell_ir.arg list) =
  let rec loop env = function
    | [] ->
      Error { Parsed.pos = Lexing.dummy_pos; token = ""; expected = [ "command" ] }
    | arg :: rest ->
      (match arg_as_assignment arg with
       | Some binding -> loop (binding :: env) rest
       | None -> Ok (List.rev env, arg, rest))
  in
  loop [] args

(* A stage refused before there was a [Shell_ir.simple] to talk about:
   either the tokens never formed a command, or they formed one whose
   program position is an expansion — the subset reads [$CMD args] as
   outside itself rather than guessing a program at run time. *)
type stage_error =
  | Stage_parse_error of Parsed.parse_error
  | Stage_outside_subset of Parsed.reason_too_complex

(* [eval]/[source]/[.] are not programs; they are the running shell
   re-parsing text.  The execution surface for a script is [<shell> -c
   <script>], where these genuinely re-parse, so the IR — which has no
   re-parse step — refuses them by name.  This refusal predates the opening
   of [$(...)]: a substitution that reaches one must meet the same closed
   vocabulary as any other construct.

   Deliberately at the parser's bin position rather than in
   [Exec_program.of_string]: the typed argv lane spawns argv directly (no
   shell), where [eval] already fails as ENOENT and needs no refusal of
   its own. *)
let shell_builtins = [ "eval"; "source"; "." ]

let raw_to_simple
      ((args, redirects) : Shell_ir.arg list * Redirect_scope.t list)
    : (Shell_ir.simple, stage_error) result =
  match split_env_prefix args with
  | Error e -> Error (Stage_parse_error e)
  | Ok (env, bin_arg, arg_words) -> (
    let bin_word =
      match bin_arg with
      | Shell_ir.Lit (value, _) -> `Word value
      | Shell_ir.Var _ | Shell_ir.Concat _ -> `Expansion
      | Shell_ir.Subst _ -> `Substituted
    in
    match bin_word with
    | `Expansion -> Error (Stage_outside_subset `Param_expansion)
    | `Substituted ->
      (* A substituted program name is not opened: [$(cmd) args] stays
         refused. *)
      Error (Stage_outside_subset `Cmd_subst)
    | `Word bin_str -> (
      if List.mem bin_str shell_builtins
      then Error (Stage_outside_subset (`Shell_builtin bin_str))
      else
      match Exec_program.of_string bin_str with
      | Error (`Unknown _) ->
        (* A0 guarantees Exec_program.of_string only errors on empty input.  That
           cannot happen downstream of the current grammar (the stage accepts
           at least one piece), so this branch is defensive. *)
        Error
          (Stage_parse_error
             { Parsed.pos = Lexing.dummy_pos; token = bin_str; expected = [] })
      | Ok bin -> Ok { Shell_ir.bin; args = arg_words; env; cwd = None
                     ; redirects; sandbox = Sandbox_target.host () }))

let rec map_stages = function
  | [] -> Ok []
  | stage :: rest ->
    (match raw_to_simple stage with
     | Error e -> Error e
     | Ok simple ->
       (match map_stages rest with
        | Error e -> Error e
        | Ok tail -> Ok (simple :: tail)))

let pipeline_to_ir
      (stages : (Shell_ir.arg list * Redirect_scope.t list) list)
    : (Shell_ir.t, stage_error) result =
  match map_stages stages with
  | Error e -> Error e
  | Ok [ single ] -> Ok (Shell_ir.Simple single)
  | Ok (_ :: _ :: _ as many) ->
    Ok (Shell_ir.Pipeline (List.map (fun s -> Shell_ir.Simple s) many))
  | Ok [] ->
    (* Unreachable: the grammar uses separated_nonempty_list so
       stages is always length >= 1.  Defensive. *)
    Error
      (Stage_parse_error
         { Parsed.pos = Lexing.dummy_pos; token = ""; expected = [ "command" ] })

let to_shell_ir
      ((head, tail) :
        (Shell_ir.arg list * Redirect_scope.t list) list
        * (Shell_ir.connector * (Shell_ir.arg list * Redirect_scope.t list) list)
          list)
    : Shell_ir.t Parsed.t =
  let open Result.Syntax in
  let parsed =
    let* head_ir = pipeline_to_ir head in
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | (connector, stages) :: rest ->
        let* ir = pipeline_to_ir stages in
        loop ((connector, ir) :: acc) rest
    in
    let* tail_irs = loop [] tail in
    match tail_irs with
    | [] -> Ok head_ir
    | _ :: _ -> Ok (Shell_ir.Sequence { head = head_ir; tail = tail_irs })
  in
  match parsed with
  | Ok ir when Shell_ir.has_variable_expansion ir -> Parsed.Too_complex `Param_expansion
  | Ok ir -> Parsed.Parsed ir
  | Error (Stage_parse_error e) -> Parsed.Parse_error e
  | Error (Stage_outside_subset reason) -> Parsed.Too_complex reason

(* Two ways to be outside the subset, told apart by which stage refused.

   The lexer refuses a lexeme it has no token for, and names the construct as
   it matches it ([Bash_lexer.Excluded_construct]). The parser refuses an
   arrangement of tokens that all lexed, and there is no construct to name --
   [echo hi | | grep x] is two pipes, not a shell feature -- so that is
   [Parse_error], carrying the position and token.

   Neither answer is inferred from the source text. An earlier version
   scanned the whole string for the first metacharacter off an ordered list
   after either failure; it had no case for [$], so an expansion next to a
   redirect was reported as the redirect. *)
let max_subst_depth = 64

type word_behind =
  | Literal of string * Shell_ir.arg_meta
  | Unknown_text

(* The word is handed to the grammar without a lexer pass, so a quote, a
   separator or a space inside it is a character of the word. No
   substitution comes in with it: a literal holds none, and a word whose
   text is not known comes as a token that holds nothing. *)
let parse ~(then_word : word_behind option) (source : string)
  : Shell_ir.t Parsed.t
  =
  (* One invocation owns the counter. Recursive source parses capture the
     same counter, so substitutions spend their parent's remaining budget,
     and nesting depth is capped to prevent O(D^2) copies / stack overflow. *)
  let token_count = ref 0 in
  let rec parse_source ~depth ~(then_word : word_behind option) (source : string)
    : Shell_ir.t Parsed.t
    =
    if depth > max_subst_depth
    then Parsed.Parse_aborted `Depth_limit
    else (
      let lexbuf = Lexing.from_string source in
      let lex =
        Bash_lexer.token token_count (parse_source ~depth:(depth + 1) ~then_word:None)
      in
      (* The word stands where the end of [source] was. The lexer answers
         [EOF] again on its next call, which then ends the command. *)
      let pending =
        ref
          (Option.map
             (function
               | Literal (text, meta) -> Bash_subset.WORD (text, meta)
               | Unknown_text -> Bash_subset.UNKNOWN_WORD)
             then_word)
      in
      let next lexbuf =
        match lex lexbuf with
        | Bash_subset.EOF as eof ->
          (match !pending with
           | Some word ->
             pending := None;
             word
           | None -> eof)
        | ( Bash_subset.WORD _
          | Bash_subset.MIXED_WORD _
          | Bash_subset.UNKNOWN_WORD
          | Bash_subset.HEREDOC_LITERAL _
          | Bash_subset.FD_REDIRECT _
          | Bash_subset.FILE_REDIRECT_OP _
          | Bash_subset.PIPE
          | Bash_subset.AND_IF
          | Bash_subset.OR_IF
          | Bash_subset.SEMICOLON
          | Bash_subset.NEWLINE ) as token -> token
      in
      try
        let raw = Bash_subset.command next lexbuf in
        to_shell_ir raw
      with
      | Bash_lexer.Token_limit_exceeded -> Parsed.Parse_aborted `Token_limit_50k
      | Bash_lexer.Excluded_construct reason -> Parsed.Too_complex reason
      | Bash_lexer.Subst_inner_refusal refusal ->
        (* An inner [$( )] body refused for its own reason; the refusal rides
           up unchanged — the same rules, the same reasons. *)
        refusal
      | Bash_subset.Error -> Parsed.Parse_error (make_parse_error lexbuf)
      (* [int_of_string] on a descriptor the rule matched but no machine has, as
         in [99999999999999999999>out]. The token is well formed and unusable,
         which is what a parse error says. *)
      | Failure _ -> Parsed.Parse_error (make_parse_error lexbuf))
  in
  parse_source ~depth:0 ~then_word source

let parse_string source = parse ~then_word:None source
let parse_string_then_word source word = parse ~then_word:(Some word) source
