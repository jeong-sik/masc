(* Bash subset lexer.

   Current token set covers literal argv words, quote-preserving
   words, command substitutions ([$( )], read into [Shell_ir.Subst]),
   pipelines, fd-to-fd redirects, and file redirect operators.
   Unsupported shell forms still fail closed through Parsed.Too_complex
   or Parse_error. *)

{
  open Bash_subset
  open Masc_exec

  (* Each public parse supplies one counter, shared with its recursive child
     parser. Every emitted simple lexeme and adjacent word piece materialized
     by [word_tail] spends it before an oversized list can be built. *)
  let token_limit = 50_000
  exception Token_limit_exceeded

  (* Raised by the rule that matched a construct outside the subset, carrying
     the name of what that rule matched.

     This used to be inferred instead: the parser failed, and a separate pass
     scanned the whole source for the first metacharacter off an ordered list.
     That pass had no case for [$], so every script that combined an expansion
     with a redirect was reported as a redirect -- and told to use the [stdin]
     field, which is not an answer for [>] under any reading. Naming the
     construct here makes the reason a fact about the lexeme that stopped the
     lex, and lets ocamllex's longest match settle [<<<] against [<<] against
     [<], which the ordered list was hand-simulating. *)
  exception Excluded_construct of Parsed.reason_too_complex

  let excluded reason = raise (Excluded_construct reason)
  let incr_tokens token_count =
    incr token_count;
    if !token_count > token_limit then raise Token_limit_exceeded
  ;;

  (* Carries an inner refusal out of [subst_piece] unchanged: the same
     rules, the same reasons.
     Never [Parsed _] — that arm returns the child IR directly. *)
  exception Subst_inner_refusal of Shell_ir.t Parsed.t
  let meta_of_string w =
    let has_star = String.contains w '*' in
    let has_qmark = String.contains w '?' in
    { Shell_ir.quoted_from = None
    ; glob = has_star || has_qmark
    ; shell_reads =
        String.contains w '\\'
        || String.contains w '['
        || String.starts_with ~prefix:"#" w
    }
  ;;

  (* A quoted piece and the unquoted text in front of it, in one literal. The
     mark keeps where the quote opened, which the joined text does not show. *)
  let meta_of_prefix prefix =
    { (meta_of_string prefix) with
      Shell_ir.quoted_from = Some (String.length prefix)
    ; glob = false
    }
  ;;

  (* A word is one or more adjacent pieces, and only the lexer can see
     adjacency: whitespace produces no token, so a grammar-side piece
     sequence cannot tell [ls -la] from [FOO=$BAR].  Menhir recorded
     exactly that as a shift/reduce conflict on WORD/PARAM lookahead,
     and the shift glued every argv word into one Concat — every
     multi-word command line parsed as a single word and was refused.
     The pieces are assembled here instead, so the grammar reads one
     token per word.  A word that is a single literal stays WORD; the
     redirect-target rule accepts only WORD, which keeps [> $OUT]
     failing to parse rather than passing unchecked. *)
  let assemble_word first rev_rest =
    match List.rev rev_rest with
    | [] ->
      (match first with
       | Shell_ir.Lit (s, meta) -> WORD (s, meta)
       | (Shell_ir.Concat _ | Shell_ir.Var _ | Shell_ir.Subst _) as piece ->
         MIXED_WORD piece)
    | rest -> MIXED_WORD (Shell_ir.Concat (first :: rest))
  ;;
}

(* WORD class: printable ASCII minus shell metacharacters that the
   parser must see structurally. *)
let digit = ['0'-'9']
let fd = digit+
let fd_attached = [^ '0'-'9' ' ' '\t' '\n' '\r' '|' '<' '>' '&' ';' '(' ')']

let word_char = [^ ' ' '\t' '\n' '\r' '|' '<' '>' '&' ';' '(' ')'
                   '\'' '"' '$' '`' '{' '}' '!']
let word = word_char+

(* Parameter names for the simple expansion forms [$NAME] and [${NAME}].
   A name must start with a letter or underscore — [\$1] is a positional
   parameter, not an environment lookup, so it stays excluded by failing
   to match rather than by being listed somewhere else. *)
let param_start = ['a'-'z' 'A'-'Z' '_']
let param_char = param_start | ['0'-'9']
let param_name = param_start param_char*

(* Heredoc terminator tags.  Only the quoted forms [<<'TAG'] and
   [<<"TAG"] are read — bash treats a quoted tag as "the body is
   literal, expand nothing", which is the only heredoc this subset can
   honor without an expansion pass.  The corpus shape is inline
   python: [python3 - <<'EOF' ... EOF]. *)
let heredoc_tag = ['A'-'Z' 'a'-'z' '0'-'9' '_']+

(* Prefix for a single shell word that continues with quoted literal
   content, e.g. [--include="*.ml"].  This keeps common argv-shaped
   options inside the typed parser without accepting glob metachars in
   unquoted positions. *)
let word_prefix_char = [^ ' ' '\t' '\n' '\r' '|' '<' '>' '&' ';' '(' ')'
                          '\'' '"' '$' '`' '{' '}' '!' '*' '?' '\\']
let word_prefix = word_prefix_char+

(* Single-quote string: literal, no escape processing, no nested
   single quote allowed (bash semantics — there is no way to embed
   a single quote inside a '...' string).  Matched content becomes
   a single WORD token so the existing grammar accepts it in any
   WORD position without change.  Spaces inside quotes are preserved
   verbatim, so arguments like 'commit message' arrive at
   [Exec_program.of_string] / args list as one element. *)
let sq_body = [^ '\'' '\n']*

(* Double-quote string.  A body made only of these chars closes in one
   WORD (the common [rg "pattern"] shape); a body holding [$] or a
   backtick is read piece by piece in [dq_pieces], where [$NAME] and
   [${NAME}] become quoted [Var]s and [$( )] becomes a [Subst] piece.
   Backslash stays rejected except for [\|], a common
   regex literal in rg/grep patterns that is still literal under bash
   double quotes; embedded newlines stay out of the subset. *)
let dq_char = [^ '"' '\n' '\\' '$' '`'] | "\\|"
let dq_body = dq_char*

rule token token_count parse_subst = parse
  | [' ' '\t']+    { token token_count parse_subst lexbuf }
  (* A newline separates commands the way [;] does (bash's own reading).
     Swallowing it as whitespace glued the next line's words into the
     previous command's argv — silent wrong argv, not a refusal.  The
     grammar owns where a NEWLINE may sit (after separators and [&&],
     [||], [|] it reads as continuation). *)
  | '\n'           { incr_tokens token_count; Lexing.new_line lexbuf; NEWLINE }
  (* Before [PIPE] and the fd-redirect rules so the two-character
     operators win their own lexemes. A lone [&] stays out of the subset
     and is named `Background by its own rule below. *)
  | "&&"           { incr_tokens token_count; AND_IF }
  | "||"           { incr_tokens token_count; OR_IF }
  | ';'            { incr_tokens token_count; SEMICOLON }
  | '|'            { incr_tokens token_count; PIPE }
  (* A descriptor is spelled without a leading zero, and the one a redirect
     joins ends its word. *)
  | '0' digit+ ("<" | ">" | ">>" | "<&" fd | ">&" fd)
                    { excluded `Redirect }
  | fd? ("<&" | ">&") fd fd_attached
                    { excluded `Redirect }
  | (fd as src) ">&" (fd as dst)
                    { incr_tokens token_count; FD_REDIRECT (int_of_string src, int_of_string dst) }
  | ">&" (fd as dst)
                    { incr_tokens token_count; FD_REDIRECT (1, int_of_string dst) }
  | (fd as src) "<&" (fd as dst)
                    { incr_tokens token_count; FD_REDIRECT (int_of_string src, int_of_string dst) }
  | "<&" (fd as dst)
                    { incr_tokens token_count; FD_REDIRECT (0, int_of_string dst) }
  | (fd as fd) ">>"
                    { incr_tokens token_count; FILE_REDIRECT_OP (int_of_string fd, Masc_exec.Redirect_scope.Append) }
  | ">>"
                    { incr_tokens token_count; FILE_REDIRECT_OP (1, Masc_exec.Redirect_scope.Append) }
  | (fd as fd) ">"
                    { incr_tokens token_count; FILE_REDIRECT_OP (int_of_string fd, Masc_exec.Redirect_scope.Write) }
  | ">"
                    { incr_tokens token_count; FILE_REDIRECT_OP (1, Masc_exec.Redirect_scope.Write) }
  | (fd as fd) "<"
                    { incr_tokens token_count; FILE_REDIRECT_OP (int_of_string fd, Masc_exec.Redirect_scope.Read) }
  | "<"
                    { incr_tokens token_count; FILE_REDIRECT_OP (0, Masc_exec.Redirect_scope.Read) }

  (* Constructs outside the subset, each named by the rule that matches it.
     Longest match orders these against the operators above: [<<<] beats [<<]
     beats [<] without anyone writing that order down. Text that matches
     none of them is not given the name of a neighbouring character; it
     reaches the catch-all at the bottom and becomes a parse error. *)
  | "$(("           { excluded `Arith_expansion }
  | "$("            { word_tail token_count parse_subst (subst_piece token_count parse_subst lexbuf) [] lexbuf }
  (* Simple parameter expansion — [$NAME] and [${NAME}] open a word
     whose adjacent pieces [word_tail] collects into one token.  Both
     forms come before the bare ['\$'] exclusion so a name that does
     not follow [param_name] (["\${NAME:-x}"], ["\$1"], ["\$" ...])
     still falls through to it and is refused as Param_expansion,
     keeping the excluded vocabulary closed. *)
  | '$' (param_name as name) {
      incr_tokens token_count;
      word_tail token_count parse_subst (Shell_ir.Var (name, meta_of_string name)) [] lexbuf
    }
  | "${" (param_name as name) "}" {
      incr_tokens token_count;
      word_tail token_count parse_subst
        (Shell_ir.Var
           (name, { Shell_ir.quoted_from = None; glob = false; shell_reads = false }))
        []
        lexbuf
    }
  | '`'             { excluded `Cmd_subst }
  | '$'             { excluded `Param_expansion }
  | "<<<"           { excluded `Here_string }
  (* Quoted heredoc: the operator must end its line (spaces aside) so the
     body begins on the next one — bash's deferred-body rule collapses to
     "nothing else on the line" in this subset, and any other placement
     stays refused below.  The body is collected literally by
     [heredoc_body] and lands as Redirect_scope.Literal, which dispatch
     already feeds to the child's stdin. *)
  | "<<" '\'' (heredoc_tag as tag) '\'' [' ' '\t']* '\n' {
      incr_tokens token_count;
      Lexing.new_line lexbuf;
      heredoc_body token_count tag (Buffer.create 256) lexbuf
    }
  | "<<" '"' (heredoc_tag as tag) '"' [' ' '\t']* '\n' {
      incr_tokens token_count;
      Lexing.new_line lexbuf;
      heredoc_body token_count tag (Buffer.create 256) lexbuf
    }
  | "<<"            { excluded `Heredoc }
  | "<("            { excluded `Proc_subst }
  | ">("            { excluded `Proc_subst }
  (* The redirect forms the grammar above does not spell. [&>] and [&>>] join
     two streams in one operator, [>|] overrides noclobber, [<>] opens for
     both, and [>&-] closes. *)
  | "&>>"           { excluded `Redirect }
  | "&>"            { excluded `Redirect }
  | ">|"            { excluded `Redirect }
  | "<>"            { excluded `Redirect }
  | ">&-"           { excluded `Redirect }
  | "<&-"           { excluded `Redirect }
  | '&'             { excluded `Background }
  | '('             { excluded `Subshell }
  | ')'             { excluded `Subshell }
  | '{'             { excluded `Glob_brace }
  | '}'             { excluded `Glob_brace }
  | (word_prefix as prefix) '\'' (sq_body as s) '\'' { incr_tokens token_count; word_tail token_count parse_subst (Shell_ir.Lit (prefix ^ s, meta_of_prefix prefix)) [] lexbuf }
  | (word_prefix as prefix) '"' (dq_body as s) '"' { incr_tokens token_count; word_tail token_count parse_subst (Shell_ir.Lit (prefix ^ s, meta_of_prefix prefix)) [] lexbuf }
  | '\'' (sq_body as s) '\'' { incr_tokens token_count; word_tail token_count parse_subst (Shell_ir.Lit (s, { Shell_ir.quoted_from = Some 0; glob = false; shell_reads = false })) [] lexbuf }
  | '"' (dq_body as s) '"' { incr_tokens token_count; word_tail token_count parse_subst (Shell_ir.Lit (s, { Shell_ir.quoted_from = Some 0; glob = false; shell_reads = false })) [] lexbuf }
  (* A double-quoted body the rule above could not close in one piece —
     it holds a [$] or a backtick.  [dq_pieces] reads it piece by piece:
     simple expansions become quoted [Var]s, and the constructs bash
     would run in there keep their named refusals. *)
  | '"' { dq_pieces token_count parse_subst None [] lexbuf }
  | word as w      { incr_tokens token_count; word_tail token_count parse_subst (Shell_ir.Lit (w, meta_of_string w)) [] lexbuf }
  | eof            { EOF }
  (* No rule matched. This is not [`Unknown_construct]: the rules above each
     name a shell feature the tool does not implement, and what arrives here
     is text that is not a command line -- [echo 'unterminated] reaches it on
     a quote the subset does take, just never closed. Saying "this tool does
     not run [']" would be false. [Parse_error] carries the position. *)
  | _ as c         { raise (Failure (Printf.sprintf "unexpected char %c" c)) }

(* Adjacent pieces of the word opened in [token].  Each arm mirrors a
   word-forming rule above; anything else — whitespace, an operator,
   eof, an excluded construct's first char — matches the empty pattern,
   which closes the word without consuming, and [token] reads on from
   the boundary.  [$( )] is word-forming like a quote: [foo$(bar)] is one
   word whose pieces include the [Subst], as bash reads it.  An excluded
   construct glued to a word ([foo`bar`]) still reaches its own rule and
   is refused by name. *)
and word_tail token_count parse_subst first rev_rest = parse
  | "$((" { excluded `Arith_expansion }
  | "$(" {
      word_tail token_count parse_subst first (subst_piece token_count parse_subst lexbuf :: rev_rest) lexbuf
    }
  | '$' (param_name as name) {
      incr_tokens token_count;
      word_tail token_count parse_subst first (Shell_ir.Var (name, meta_of_string name) :: rev_rest) lexbuf
    }
  | "${" (param_name as name) "}" {
      incr_tokens token_count;
      word_tail token_count parse_subst
        first
        (Shell_ir.Var
           (name, { Shell_ir.quoted_from = None; glob = false; shell_reads = false })
         :: rev_rest)
        lexbuf
    }
  | '\'' (sq_body as s) '\'' {
      incr_tokens token_count;
      word_tail token_count parse_subst
        first
        (Shell_ir.Lit (s, { Shell_ir.quoted_from = Some 0; glob = false; shell_reads = false })
         :: rev_rest)
        lexbuf
    }
  | '"' (dq_body as s) '"' {
      incr_tokens token_count;
      word_tail token_count parse_subst
        first
        (Shell_ir.Lit (s, { Shell_ir.quoted_from = Some 0; glob = false; shell_reads = false })
         :: rev_rest)
        lexbuf
    }
  | word as w {
      incr_tokens token_count;
      word_tail token_count parse_subst first (Shell_ir.Lit (w, meta_of_string w) :: rev_rest) lexbuf
    }
  | '"' { dq_pieces token_count parse_subst (Some first) rev_rest lexbuf }
  | "" { assemble_word first rev_rest }

(* Inside a double-quoted body, read pieces instead of requiring one
   closed literal: chunks stay Lit, [$NAME] and [${NAME}] become Var —
   quoted, so the expansion is one argv element and never re-split — and
   [$( )] becomes a [Subst] piece, one argv element quoted or not.  What bash
   would run differently in there stays refused by name ([$((], backtick),
   and a dollar that opens neither a name nor a brace form keeps the
   Param_expansion refusal.  The closing quote hands the collected pieces
   back to [word_tail]: a word may continue after it, as in a quoted dir
   followed by /sub.  [first_opt] is [None] only while the quote opened the
   word and no piece has been read yet; an empty pair of quotes that closes
   in that state is bash's empty argument, one empty Lit. *)
and dq_pieces token_count parse_subst first_opt rev_rest = parse
  | dq_char+ as s {
      incr_tokens token_count;
      let piece =
        Shell_ir.Lit (s, { Shell_ir.quoted_from = Some 0; glob = false; shell_reads = false })
      in
      (match first_opt with
       | None -> dq_pieces token_count parse_subst (Some piece) rev_rest lexbuf
       | Some first -> dq_pieces token_count parse_subst (Some first) (piece :: rev_rest) lexbuf)
    }
  | '$' (param_name as name) {
      incr_tokens token_count;
      let piece =
        Shell_ir.Var (name, { Shell_ir.quoted_from = Some 0; glob = false; shell_reads = false })
      in
      (match first_opt with
       | None -> dq_pieces token_count parse_subst (Some piece) rev_rest lexbuf
       | Some first -> dq_pieces token_count parse_subst (Some first) (piece :: rev_rest) lexbuf)
    }
  | "${" (param_name as name) "}" {
      incr_tokens token_count;
      let piece =
        Shell_ir.Var (name, { Shell_ir.quoted_from = Some 0; glob = false; shell_reads = false })
      in
      (match first_opt with
       | None -> dq_pieces token_count parse_subst (Some piece) rev_rest lexbuf
       | Some first -> dq_pieces token_count parse_subst (Some first) (piece :: rev_rest) lexbuf)
    }
  | "$((" { excluded `Arith_expansion }
  | "$(" {
      let piece = subst_piece token_count parse_subst lexbuf in
      (match first_opt with
       | None -> dq_pieces token_count parse_subst (Some piece) rev_rest lexbuf
       | Some first -> dq_pieces token_count parse_subst (Some first) (piece :: rev_rest) lexbuf)
    }
  | '`'   { excluded `Cmd_subst }
  | '$'   { excluded `Param_expansion }
  | '"' {
      match first_opt with
      | Some first -> word_tail token_count parse_subst first rev_rest lexbuf
      | None ->
        word_tail token_count parse_subst
          (Shell_ir.Lit
             ("", { Shell_ir.quoted_from = Some 0; glob = false; shell_reads = false }))
          rev_rest
          lexbuf
    }
  | eof  { raise (Failure "unterminated double quote") }
  | _ as c { raise (Failure (Printf.sprintf "unexpected char %c in double quotes" c)) }

(* One [$( )] piece: balanced-scan the body, re-parse it through the callback
   (which shares the token budget and never resets it), and hand the child
   IR up as a [Subst].  An inner refusal rides out unchanged — the same
   rules, the same reasons.
   The re-parse target is the source the user wrote, never execution
   output. *)
and subst_piece token_count parse_subst = parse
  | "" {
      incr_tokens token_count;
      let body = subst_body 1 (Buffer.create 256) lexbuf in
      match parse_subst body with
      | Parsed.Parsed ir -> Shell_ir.Subst ir
      | (Parsed.Parse_error _ | Parsed.Parse_aborted _ | Parsed.Too_complex _)
        as refusal -> raise (Subst_inner_refusal refusal)
    }

(* Balanced scan from just after a [$(] to the paren that closes it,
   quote-aware.  [depth] counts unclosed parens, the opening [$(]
   included; the closing [)] of the outermost substitution is consumed but
   not copied, so [subst_piece]'s caller sees exactly the body.  A nested
   [$(] counts like any [(] — the [$] is inert for balance — so [$(( )]
   stays balanced without a rule of its own and the inner parse refuses it
   as [`Arith_expansion].  Quoted regions and backticks are copied verbatim
   by the sub-rules so a [)] inside one cannot miscount.

   Known limitation (plan risk 4): plain paren counting mis-cuts a [case]
   item's [)], as in [$(case x in a) f;; esac)].  The mis-cut is
   fail-closed — the remainder reaches [;;] (Parse_error) or [)]
   ([`Subshell]) — and the corpus shapes are simple commands; a
   [case]-in-substitution is new scope, not silent wrong output. *)
and subst_body depth buf = parse
  | "$(" { Buffer.add_string buf "$("; subst_body (depth + 1) buf lexbuf }
  | '(' { Buffer.add_char buf '('; subst_body (depth + 1) buf lexbuf }
  | ')' {
      if depth = 1
      then Buffer.contents buf  (* closer of the opening [$(]: consumed, not copied *)
      else (Buffer.add_char buf ')'; subst_body (depth - 1) buf lexbuf)
    }
  | '\'' { Buffer.add_char buf '\''; subst_sq buf lexbuf; subst_body depth buf lexbuf }
  | '"' { Buffer.add_char buf '"'; subst_dq buf lexbuf; subst_body depth buf lexbuf }
  | '`' { Buffer.add_char buf '`'; subst_backtick buf lexbuf; subst_body depth buf lexbuf }
  | '\\' '\n' {
      Lexing.new_line lexbuf;
      Buffer.add_string buf "\\\n";
      subst_body depth buf lexbuf
    }
  | '\\' (_ as c) {
      Buffer.add_char buf '\\';
      Buffer.add_char buf c;
      subst_body depth buf lexbuf
    }
  | '\n' { Lexing.new_line lexbuf; Buffer.add_char buf '\n'; subst_body depth buf lexbuf }
  | eof { raise (Failure "unterminated $( )") }
  | _ as c { Buffer.add_char buf c; subst_body depth buf lexbuf }

(* Single-quoted region inside a substitution body: literal, no escapes —
   bash has no way to embed a quote in one, so the first ['] closes it. *)
and subst_sq buf = parse
  | '\'' { Buffer.add_char buf '\'' }
  | '\n' { Lexing.new_line lexbuf; Buffer.add_char buf '\n'; subst_sq buf lexbuf }
  | eof { raise (Failure "unterminated single quote inside $( )") }
  | _ as c { Buffer.add_char buf c; subst_sq buf lexbuf }

(* Double-quoted region inside a substitution body.  A nested [$(] must
   still count toward the balance — its body may itself hold quotes — so
   it is scanned by [subst_body] and its closing [)] re-added here. *)
and subst_dq buf = parse
  | '"' { Buffer.add_char buf '"' }
  | "$(" {
      Buffer.add_string buf "$(";
      ignore (subst_body 1 buf lexbuf);
      Buffer.add_char buf ')';
      subst_dq buf lexbuf
    }
  | '`' { Buffer.add_char buf '`'; subst_backtick buf lexbuf; subst_dq buf lexbuf }
  | '\\' '\n' {
      Lexing.new_line lexbuf;
      Buffer.add_string buf "\\\n";
      subst_dq buf lexbuf
    }
  | '\\' (_ as c) {
      Buffer.add_char buf '\\';
      Buffer.add_char buf c;
      subst_dq buf lexbuf
    }
  | '\n' { Lexing.new_line lexbuf; Buffer.add_char buf '\n'; subst_dq buf lexbuf }
  | eof { raise (Failure "unterminated double quote inside $( )") }
  | _ as c { Buffer.add_char buf c; subst_dq buf lexbuf }

(* Backtick region inside a substitution body: copied verbatim to its
   closing backtick; the inner parse then refuses it by name
   ([`Cmd_subst]). *)
and subst_backtick buf = parse
  | '`' { Buffer.add_char buf '`' }
  | '\\' (_ as c) {
      Buffer.add_char buf '\\';
      Buffer.add_char buf c;
      subst_backtick buf lexbuf
    }
  | '\n' { Lexing.new_line lexbuf; Buffer.add_char buf '\n'; subst_backtick buf lexbuf }
  | eof { raise (Failure "unterminated backtick inside $( )") }
  | _ as c { Buffer.add_char buf c; subst_backtick buf lexbuf }

(* Body lines of the heredoc opened in [token], collected literally.
   The terminator line is matched without its newline, so the line end
   that closes the whole command surfaces as an ordinary NEWLINE token
   and the next line starts a fresh command instead of joining this
   argv. *)
and heredoc_body token_count tag buf = parse
  | [^ '\n']* as line {
      incr_tokens token_count;
      if String.equal line tag then HEREDOC_LITERAL (Buffer.contents buf)
      else begin
        Buffer.add_string buf line;
        heredoc_line_end token_count tag buf lexbuf
      end
    }

and heredoc_line_end token_count tag buf = parse
  | '\n' {
      Lexing.new_line lexbuf;
      Buffer.add_char buf '\n';
      heredoc_body token_count tag buf lexbuf
    }
  | eof { raise (Failure "unterminated heredoc") }
