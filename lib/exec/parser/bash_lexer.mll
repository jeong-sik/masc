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

  (* Where a text is read: on the line, or behind a [$(], where the [)] that
     closes it is its end. *)
  type place =
    | Line
    | Substitution

  (* Inside a [$( )], bash also ends a heredoc at a line that goes on behind
     the tag and holds a [)]. The other shells read that line as text. *)
  let ends_a_heredoc_in_bash place tag line =
    match place with
    | Line -> false
    | Substitution ->
      String.starts_with ~prefix:tag line
      && String.contains_from line (String.length tag) ')'
  ;;

  let descriptor digit = Char.code digit - Char.code '0'

  (* Carries an inner refusal out of [subst_piece] unchanged: the same
     rules, the same reasons.
     Never [Parsed _] — that arm returns the child IR directly. *)
  exception Subst_inner_refusal of Shell_ir.t Parsed.t

  let unquoted = Shell_ir.default_meta
  let quoted = { Shell_ir.quoted = true }

  (* The pieces of a word in the order of the line, from the last one first. A
     backslash in front of a newline leaves no trace in the word, so the
     unquoted text on both sides of it is one piece: [LA\] and [NG=C] on the
     next line assign [LANG]. *)
  let in_order rev_pieces =
    let join texts pieces =
      match texts with
      | [] -> pieces
      | _ :: _ -> Shell_ir.Lit (String.concat "" texts, unquoted) :: pieces
    in
    let rec go texts pieces = function
      | [] -> join texts pieces
      | Shell_ir.Lit (text, { Shell_ir.quoted = false }) :: rest -> go (text :: texts) pieces rest
      | ((Shell_ir.Lit _ | Shell_ir.Var _ | Shell_ir.Subst _ | Shell_ir.Concat _) as piece) :: rest ->
        go [] (piece :: join texts pieces) rest
    in
    go [] [] rev_pieces
  ;;

  (* A word is one or more adjacent pieces, and only the lexer can see
     adjacency: whitespace produces no token, so a grammar-side piece
     sequence cannot tell [ls -la] from [FOO=$BAR].  Menhir recorded
     exactly that as a shift/reduce conflict on WORD/PARAM lookahead,
     and the shift glued every argv word into one Concat — every
     multi-word command line parsed as a single word and was refused.
     The pieces are assembled here instead, so the grammar reads one
     token per word.  A word whose text is on the line is a WORD and
     carries that text; the redirect-target rule accepts only WORD, which
     keeps [> $OUT] failing to parse rather than passing unchecked. *)
  let word_token rev_pieces =
    let word =
      match in_order rev_pieces with
      | [ piece ] -> piece
      | pieces -> Shell_ir.Concat pieces
    in
    match Shell_ir.word_text word with
    | Some text -> WORD (text, word)
    | None -> MIXED_WORD word
  ;;
}

(* WORD class: printable ASCII minus shell metacharacters that the
   parser must see structurally. *)
let digit = ['0'-'9']

(* The descriptor behind [>&]. In front of a redirect one digit is one: to
   dash and ksh two are a word, as in [echo 12>out]. *)
let fd = digit+

let word_char = [^ ' ' '\t' '\n' '\r' '|' '<' '>' '&' ';' '(' ')'
                   '\'' '"' '$' '`' '{' '}' '!' '\\']
let word = word_char+

(* What makes [1x] and not [1] of the digits in front of it: anything but a
   digit, a blank or a character that ends a word. *)
let word_goes_on = [^ ' ' '\t' '\n' '|' '<' '>' '&' ';' '(' ')' '0'-'9']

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

rule token place token_count parse_subst = parse
  | [' ' '\t']+    { token place token_count parse_subst lexbuf }
  (* A [#] where a word would start opens a comment up to the end of the
     line. Inside a word it is a letter, and [word_tail] reads it. *)
  | '#' [^ '\n']*  { token place token_count parse_subst lexbuf }
  (* The shell takes a backslash and the newline behind it out of the text
     before it looks for words. *)
  | '\\' '\n'      { Lexing.new_line lexbuf; token place token_count parse_subst lexbuf }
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
  | (digit as src) ">&" (fd as dst)
                    { incr_tokens token_count; FD_REDIRECT (descriptor src, int_of_string dst) }
  | ">&" (fd as dst)
                    { incr_tokens token_count; FD_REDIRECT (1, int_of_string dst) }
  | (digit as src) "<&" (fd as dst)
                    { incr_tokens token_count; FD_REDIRECT (descriptor src, int_of_string dst) }
  | "<&" (fd as dst)
                    { incr_tokens token_count; FD_REDIRECT (0, int_of_string dst) }
  | (digit as fd) ">>"
                    { incr_tokens token_count; FILE_REDIRECT_OP (descriptor fd, Masc_exec.Redirect_scope.Append) }
  | ">>"
                    { incr_tokens token_count; FILE_REDIRECT_OP (1, Masc_exec.Redirect_scope.Append) }
  | (digit as fd) ">"
                    { incr_tokens token_count; FILE_REDIRECT_OP (descriptor fd, Masc_exec.Redirect_scope.Write) }
  | ">"
                    { incr_tokens token_count; FILE_REDIRECT_OP (1, Masc_exec.Redirect_scope.Write) }
  | (digit as fd) "<"
                    { incr_tokens token_count; FILE_REDIRECT_OP (descriptor fd, Masc_exec.Redirect_scope.Read) }
  | "<"
                    { incr_tokens token_count; FILE_REDIRECT_OP (0, Masc_exec.Redirect_scope.Read) }

  (* Constructs outside the subset, each named by the rule that matches it.
     Longest match orders these against the operators above: [<<<] beats [<<]
     beats [<] without anyone writing that order down. Text that matches
     none of them is not given the name of a neighbouring character; it
     reaches the catch-all at the bottom and becomes a parse error. *)
  | "$(("           { excluded `Arith_expansion }
  | "$("            { word_tail token_count parse_subst [ subst_piece token_count parse_subst lexbuf ] lexbuf }
  (* Simple parameter expansion — [$NAME] and [${NAME}] open a word
     whose adjacent pieces [word_tail] collects into one token.  Both
     forms come before the bare ['\$'] exclusion so a name that does
     not follow [param_name] (["\${NAME:-x}"], ["\$1"], ["\$" ...])
     still falls through to it and is refused as Param_expansion,
     keeping the excluded vocabulary closed. *)
  | '$' (param_name as name) {
      incr_tokens token_count;
      word_tail token_count parse_subst [ Shell_ir.Var (name, unquoted) ] lexbuf
    }
  | "${" (param_name as name) "}" {
      incr_tokens token_count;
      word_tail token_count parse_subst [ Shell_ir.Var (name, unquoted) ] lexbuf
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
      heredoc_body place token_count tag (Buffer.create 256) lexbuf
    }
  | "<<" '"' (heredoc_tag as tag) '"' [' ' '\t']* '\n' {
      incr_tokens token_count;
      Lexing.new_line lexbuf;
      heredoc_body place token_count tag (Buffer.create 256) lexbuf
    }
  | "<<"            { excluded `Heredoc }
  | "<("            { excluded `Proc_subst }
  | ">("            { excluded `Proc_subst }
  (* The redirect forms the grammar above does not spell. [&>] and [&>>] join
     two streams in one operator, [>|] overrides noclobber, [<>] opens for
     both, and [>&] with no descriptor behind it closes one ([>&-]) or opens
     a file ([>&out]). Digits that go on are the start of such a name and no
     descriptor: [>&1x] opens the file [1x] in bash and zsh, and is an error
     to dash and ksh. In front of a redirect, shells take more than one digit
     apart, and all of them but zsh join a digit to the redirect on the next
     line. *)
  | "&>>"           { excluded `Redirect }
  | "&>"            { excluded `Redirect }
  | ">|"            { excluded `Redirect }
  | "<>"            { excluded `Redirect }
  | digit? (">&" | "<&") (fd word_goes_on)?
                    { excluded `Redirect }
  | digit (digit | '\\' '\n')+ ['<' '>']
                    { excluded `Redirect }
  | '&'             { excluded `Background }
  | '('             { excluded `Subshell }
  | ')'             {
      match place with
      | Line -> excluded `Subshell
      | Substitution -> EOF
    }
  | '{'             { excluded `Glob_brace }
  | '}'             { excluded `Glob_brace }
  | '\'' (sq_body as s) '\'' { incr_tokens token_count; word_tail token_count parse_subst [ Shell_ir.Lit (s, quoted) ] lexbuf }
  | '"' (dq_body as s) '"' { incr_tokens token_count; word_tail token_count parse_subst [ Shell_ir.Lit (s, quoted) ] lexbuf }
  (* A double-quoted body the rule above could not close in one piece —
     it holds a [$] or a backtick.  [dq_pieces] reads it piece by piece:
     simple expansions become quoted [Var]s, and the constructs bash
     would run in there keep their named refusals. *)
  | '"' { dq_pieces token_count parse_subst [] lexbuf }
  | word as w      { incr_tokens token_count; word_tail token_count parse_subst [ Shell_ir.Lit (w, unquoted) ] lexbuf }
  (* A backslash quotes the one character behind it. *)
  | '\\' (_ as c)  { incr_tokens token_count; word_tail token_count parse_subst [ Shell_ir.Lit (String.make 1 c, quoted) ] lexbuf }
  | eof            {
      match place with
      | Line -> EOF
      | Substitution -> raise (Failure "unterminated $( )")
    }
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
and word_tail token_count parse_subst rev_pieces = parse
  | "$((" { excluded `Arith_expansion }
  | "$(" {
      word_tail token_count parse_subst (subst_piece token_count parse_subst lexbuf :: rev_pieces) lexbuf
    }
  | '$' (param_name as name) {
      incr_tokens token_count;
      word_tail token_count parse_subst (Shell_ir.Var (name, unquoted) :: rev_pieces) lexbuf
    }
  | "${" (param_name as name) "}" {
      incr_tokens token_count;
      word_tail token_count parse_subst (Shell_ir.Var (name, unquoted) :: rev_pieces) lexbuf
    }
  | '\'' (sq_body as s) '\'' {
      incr_tokens token_count;
      word_tail token_count parse_subst (Shell_ir.Lit (s, quoted) :: rev_pieces) lexbuf
    }
  | '"' (dq_body as s) '"' {
      incr_tokens token_count;
      word_tail token_count parse_subst (Shell_ir.Lit (s, quoted) :: rev_pieces) lexbuf
    }
  | word as w {
      incr_tokens token_count;
      word_tail token_count parse_subst (Shell_ir.Lit (w, unquoted) :: rev_pieces) lexbuf
    }
  | '\\' '\n' {
      Lexing.new_line lexbuf;
      word_tail token_count parse_subst rev_pieces lexbuf
    }
  | '\\' (_ as c) {
      incr_tokens token_count;
      word_tail token_count parse_subst (Shell_ir.Lit (String.make 1 c, quoted) :: rev_pieces) lexbuf
    }
  | '"' { dq_pieces token_count parse_subst rev_pieces lexbuf }
  | "" { word_token rev_pieces }

(* Inside a double-quoted body, read pieces instead of requiring one
   closed literal: chunks stay Lit, [$NAME] and [${NAME}] become Var —
   quoted, so the expansion is one argv element and never re-split — and
   [$( )] becomes a [Subst] piece, one argv element quoted or not.  What bash
   would run differently in there stays refused by name ([$((], backtick),
   and a dollar that opens neither a name nor a brace form keeps the
   Param_expansion refusal.  The closing quote hands the collected pieces
   back to [word_tail]: a word may continue after it, as in a quoted dir
   followed by /sub.  [rev_pieces] is empty only while the quote opened the
   word and no piece has been read yet; an empty pair of quotes that closes
   in that state is bash's empty argument, one empty Lit. *)
and dq_pieces token_count parse_subst rev_pieces = parse
  | dq_char+ as s {
      incr_tokens token_count;
      dq_pieces token_count parse_subst (Shell_ir.Lit (s, quoted) :: rev_pieces) lexbuf
    }
  | '$' (param_name as name) {
      incr_tokens token_count;
      dq_pieces token_count parse_subst (Shell_ir.Var (name, quoted) :: rev_pieces) lexbuf
    }
  | "${" (param_name as name) "}" {
      incr_tokens token_count;
      dq_pieces token_count parse_subst (Shell_ir.Var (name, quoted) :: rev_pieces) lexbuf
    }
  | "$((" { excluded `Arith_expansion }
  | "$(" {
      dq_pieces token_count parse_subst (subst_piece token_count parse_subst lexbuf :: rev_pieces) lexbuf
    }
  | '`'   { excluded `Cmd_subst }
  | '$'   { excluded `Param_expansion }
  | '"' {
      let pieces =
        match rev_pieces with
        | [] -> [ Shell_ir.Lit ("", quoted) ]
        | _ :: _ -> rev_pieces
      in
      word_tail token_count parse_subst pieces lexbuf
    }
  | eof  { raise (Failure "unterminated double quote") }
  | _ as c { raise (Failure (Printf.sprintf "unexpected char %c in double quotes" c)) }

(* One [$( )] piece. [parse_subst] reads on in the same text up to the [)] that
   closes it, with these rules, so a comment, a quote or a heredoc in there is
   what it is everywhere. It shares the token budget. A refusal in there is the
   answer for the whole line.

   bash 3.2, the [/bin/sh] of macOS, looks for that [)] before it reads the
   text, and takes one in a heredoc, or in a comment between double quotes,
   for the end. What it runs behind such a [)] is not in the IR. *)
and subst_piece token_count parse_subst = parse
  | "" {
      incr_tokens token_count;
      match parse_subst lexbuf with
      | Parsed.Parsed ir -> Shell_ir.Subst ir
      | (Parsed.Parse_error _ | Parsed.Parse_aborted _ | Parsed.Too_complex _)
        as refusal -> raise (Subst_inner_refusal refusal)
    }

(* Body lines of the heredoc opened in [token], collected literally.
   The terminator line is matched without its newline, so the line end
   that closes the whole command surfaces as an ordinary NEWLINE token
   and the next line starts a fresh command instead of joining this
   argv. *)
and heredoc_body place token_count tag buf = parse
  | [^ '\n']* as line {
      incr_tokens token_count;
      if String.equal line tag then HEREDOC_LITERAL (Buffer.contents buf)
      else if ends_a_heredoc_in_bash place tag line then excluded `Heredoc
      else begin
        Buffer.add_string buf line;
        heredoc_line_end place token_count tag buf lexbuf
      end
    }

and heredoc_line_end place token_count tag buf = parse
  | '\n' {
      Lexing.new_line lexbuf;
      Buffer.add_char buf '\n';
      heredoc_body place token_count tag buf lexbuf
    }
  | eof { raise (Failure "unterminated heredoc") }
