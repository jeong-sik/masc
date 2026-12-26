(** [argv:["sh";"-c";S]] and [command:S] are the same text, but only the second
    crosses the gate.  These tests pin what the recogniser accepts and what the
    classifier calls the text underneath, because the distribution of those
    tags over live traffic is what decides which constructs the subset resolves
    next. *)

module Costume = Keeper_tooling.Shell_costume
module Gate = Masc_exec_command_gate.Shell_command_gate

let syntax_policy : Gate.syntax_policy =
  { Gate.redirect_allowed = true; allow_pipes = true }
;;

let sandbox = Gate.host_sandbox

let shows argv expected_script =
  match Costume.of_argv argv with
  | Some t ->
    Alcotest.(check string) (String.concat " " argv) expected_script t.Costume.script
  | None ->
    Alcotest.failf "expected a shell costume for [%s]" (String.concat "; " argv)
;;

let hides argv =
  match Costume.of_argv argv with
  | None -> ()
  | Some t ->
    Alcotest.failf
      "expected no costume for [%s], got script %S"
      (String.concat "; " argv)
      t.Costume.script
;;

let test_recognises_the_costume () =
  shows [ "sh"; "-c"; "echo hi" ] "echo hi";
  (* bundled flags reach for the same thing *)
  shows [ "bash"; "-ec"; "echo hi" ] "echo hi";
  shows [ "zsh"; "-lc"; "echo hi" ] "echo hi";
  (* the shell keeps reading options after [-c]: the script is the first
     operand, not the word that follows the flag *)
  shows [ "sh"; "-c"; "-x"; "echo hi" ] "echo hi";
  shows [ "sh"; "-c"; "--"; "echo hi" ] "echo hi";
  (* [-o] takes the next word as an option name *)
  shows [ "bash"; "-o"; "pipefail"; "-c"; "echo hi" ] "echo hi";
  shows [ "bash"; "-euo"; "pipefail"; "-c"; "echo hi" ] "echo hi";
  shows [ "bash"; "-co"; "errexit"; "echo hi" ] "echo hi";
  shows [ "bash"; "--login"; "-c"; "echo hi" ] "echo hi";
  (* what follows the script is its $0 and its arguments *)
  shows [ "sh"; "-c"; "echo hi"; "-x" ] "echo hi";
  shows [ "ksh"; "-c"; "echo hi" ] "echo hi"
;;

let test_leaves_everything_else_alone () =
  hides [];
  hides [ "sh" ];
  (* -c with nothing after it carries no script *)
  hides [ "sh"; "-c" ];
  (* a shell running a file, not a string *)
  hides [ "sh"; "script.sh" ];
  (* not a shell, even though it took a -c flag *)
  hides [ "gcc"; "-c"; "main.c" ];
  (* a shell name behind a directory is whatever file sits at that path *)
  hides [ "/bin/bash"; "-c"; "echo hi" ];
  hides [ "./bash"; "-c"; "echo hi" ];
  (* -- ends option parsing, so this -c is an argument *)
  hides [ "sh"; "--"; "-c"; "echo hi" ];
  (* an option outside the table that takes a value: the word after it is
     that value, and the shell runs the script behind the [-c]. Reading past
     such an option would have to know every option of every shell. *)
  hides [ "bash"; "--rcfile"; "ls"; "-c"; "echo hi" ];
  hides [ "bash"; "--init-file"; "ls"; "-c"; "echo hi" ];
  hides [ "bash"; "-O"; "extglob"; "-c"; "echo hi" ];
  hides [ "zsh"; "--emulate"; "sh"; "-c"; "echo hi" ];
  (* given [-oc A B], ksh runs A, bash and dash run B *)
  hides [ "ksh"; "-oc"; "echo hi"; "echo there" ];
  (* an option outside the table may change how the script's words are read *)
  hides [ "bash"; "-o"; "keyword"; "-c"; "echo hi" ];
  hides [ "bash"; "-k"; "-c"; "echo hi" ];
  hides [ "ksh"; "-k"; "-c"; "echo hi" ];
  (* under -s dash runs the script and then standard input *)
  hides [ "dash"; "-s"; "-c"; "echo hi" ];
  (* -n checks the script and runs nothing *)
  hides [ "sh"; "-n"; "-c"; "echo hi" ]
;;

module Invocation = Masc_exec.Shell_invocation

let reading_name = function
  | Invocation.Not_a_shell -> "not a shell"
  | Invocation.Script { script; shell; startup_file } ->
    Printf.sprintf "%s runs %S%s" shell script (if startup_file then " after a startup file" else "")
  | Invocation.Shell (Invocation.Command_string script) ->
    Printf.sprintf "a shell, command string %S" script
  | Invocation.Shell (Invocation.Command_line { operand; behind }) ->
    Printf.sprintf "a shell, command line %S with %d behind" operand (List.length (Invocation.arguments behind))
  | Invocation.Shell (Invocation.Command_string_among args) ->
    Printf.sprintf "a shell, command string among %d" (List.length (Invocation.arguments args))
  | Invocation.Shell (Invocation.Command_string_among_or_line { shell; args; operand; behind }) ->
    Printf.sprintf
      "a shell called %s, command string among %d, or command line %S with %d behind"
      (match shell with
       | Invocation.Sh -> "sh"
       | Invocation.Bash -> "bash"
       | Invocation.Zsh -> "zsh"
       | Invocation.Dash -> "dash"
       | Invocation.Ksh -> "ksh")
      (List.length (Invocation.arguments args))
      operand
      (List.length (Invocation.arguments behind))
  | Invocation.Shell Invocation.No_text -> "a shell, no text"
;;

let reads label expected reading = Alcotest.(check string) label expected (reading_name reading)

let test_reading_of_a_shell_that_is_no_script () =
  reads "a program" "not a shell" (Invocation.of_argv [ "gcc"; "-c"; "main.c" ]);
  reads
    "a shell running a file: the line ksh would run"
    {|a shell, command line "build.sh" with 0 behind|}
    (Invocation.of_argv [ "bash"; "build.sh" ]);
  reads
    "an argument whose text is not known, in front of the script"
    "a shell, command string among 3"
    (Invocation.read ~program:"sh" ~text:Fun.id ~handed:Invocation.no_words [ None; Some "-c"; Some "echo hi" ]);
  reads
    "an argument behind -c whose text is not known: an option or the script"
    "a shell, command string among 2"
    (Invocation.read ~program:"sh" ~text:Fun.id ~handed:Invocation.no_words [ Some "-c"; None ]);
  reads
    "an option name outside the table in front of the command string"
    "a shell, command string among 4"
    (Invocation.of_argv [ "bash"; "-o"; "posix"; "-c"; "echo hi" ]);
  reads
    "an option outside the table and no -c: the line ksh would run"
    {|a shell, command line "build.sh" with 1 behind|}
    (Invocation.of_argv [ "bash"; "-n"; "build.sh"; "cd /etc" ]);
  reads
    "+c is a command string to sh"
    "a shell, command string among 2"
    (Invocation.of_argv [ "sh"; "+c"; "echo hi" ]);
  reads
    "+c and two arguments: a command string to sh, a line to ksh"
    {|a shell called sh, command string among 3, or command line "rm -rf" with 1 behind|}
    (Invocation.of_argv [ "sh"; "+c"; "rm -rf"; "/etc/x" ]);
  reads
    "the same behind a directory"
    {|a shell called sh, command string among 3, or command line "rm -rf" with 1 behind|}
    (Invocation.of_argv [ "/bin/sh"; "+c"; "rm -rf"; "/etc/x" ]);
  reads
    "the candidate may stand behind the operand"
    {|a shell called bash, command string among 4, or command line "rm -rf" with 2 behind|}
    (Invocation.of_argv [ "./bash"; "-k"; "rm -rf"; "/etc/x"; "-cx" ]);
  reads
    "an option of one shell that takes a value: ksh takes the value as the operand"
    {|a shell called bash, command string among 4, or command line "extglob" with 2 behind|}
    (Invocation.of_argv [ "bash"; "-O"; "extglob"; "-c"; "echo hi" ]);
  reads
    "no argument that may be -c: the line alone"
    {|a shell, command line "rm -rf" with 1 behind|}
    (Invocation.of_argv [ "bash"; "-k"; "rm -rf"; "/etc/x" ]);
  reads
    "a shell name behind a directory"
    {|a shell, command string "echo hi"|}
    (Invocation.of_argv [ "/bin/sh"; "-c"; "echo hi" ]);
  Alcotest.(check bool) "a bare name" true (Invocation.is_shell_name "zsh");
  Alcotest.(check bool) "a name behind a directory" false (Invocation.is_shell_name "/bin/zsh");
  reads
    "arguments behind the script may be anything"
    {|sh runs "echo hi"|}
    (Invocation.read ~program:"sh" ~text:Fun.id ~handed:Invocation.no_words [ Some "-c"; Some "echo hi"; None ])
;;

(* sh, bash 3.2, bash 5.3, dash, zsh and ksh were run with one file of each
   name in the home folder. What each read in front of the script is what
   these say. *)
let test_a_startup_file_in_front_of_the_script () =
  let runs argv expected = reads (String.concat " " argv) expected (Invocation.of_argv argv) in
  let alone shell = Printf.sprintf {|%s runs "ls"|} shell in
  let after shell = alone shell ^ " after a startup file" in
  List.iter
    (fun shell ->
      runs [ shell; "-c"; "ls" ] (alone shell);
      runs [ shell; "-euo"; "pipefail"; "-c"; "ls" ] (alone shell);
      runs [ shell; "-lc"; "ls" ] (after shell);
      runs [ shell; "-c"; "-i"; "ls" ] (after shell);
      runs [ shell; "-l"; "-o"; "errexit"; "-c"; "--"; "ls" ] (after shell);
      runs [ shell; "--login"; "-c"; "ls" ] (after shell))
    [ "sh"; "bash"; "dash"; "ksh" ];
  runs [ "zsh"; "-c"; "ls" ] (after "zsh");
  runs [ "zsh"; "-lc"; "ls" ] (after "zsh")
;;

(* ksh 93u+ on its own option letters. *)
let test_reading_of_ksh () =
  let ksh label expected args = reads label expected (Invocation.of_argv ("ksh" :: args)) in
  let line = {|a shell, command line "rm -rf" with 1 behind|} in
  ksh "an operand" line [ "rm -rf"; "/etc/x" ];
  ksh "behind a plain letter" line [ "-x"; "rm -rf"; "/etc/x" ];
  ksh "behind a letter outside the table" line [ "-k"; "rm -rf"; "/etc/x" ];
  ksh "-o takes the next argument" line [ "-o"; "markdirs"; "rm -rf"; "/etc/x" ];
  (* An option outside the table and an argument that may be -c: the file
     may be one of the other four, which run one argument as a command
     string. *)
  let line_or_among = {|a shell called ksh, command string among 3, or command line "rm -rf" with 1 behind|} in
  ksh "-o takes the rest of its cluster" line_or_among [ "-oxtrace"; "rm -rf"; "/etc/x" ];
  ksh "o in the middle takes the rest of the cluster" line_or_among [ "-oc"; "rm -rf"; "/etc/x" ];
  ksh "-T takes the next argument" line [ "-T"; "0"; "rm -rf"; "/etc/x" ];
  ksh "-R takes the next argument" line [ "-R"; "names"; "rm -rf"; "/etc/x" ];
  ksh "+c is no command string to ksh" line_or_among [ "+c"; "rm -rf"; "/etc/x" ];
  ksh "a long option takes no argument" line [ "--errexit"; "rm -rf"; "/etc/x" ];
  ksh "behind --" line [ "--"; "rm -rf"; "/etc/x" ];
  ksh
    "a lone + ends the options"
    {|a shell called ksh, command string among 3, or command line "-c" with 1 behind|}
    [ "+"; "-c"; "echo hi" ];
  (* Where ksh itself runs a command string, it is one of the arguments. *)
  ksh "-c behind a letter outside the table" "a shell, command string among 4" [ "-k"; "-c"; "echo hi"; "x" ];
  ksh "-c in one cluster with it" "a shell, command string among 3" [ "-kc"; "echo hi"; "x" ];
  ksh "-s reads standard input" "a shell, no text" [ "-s"; "rm -rf"; "/etc/x" ];
  ksh "-s gives way to -c" "a shell, command string among 3" [ "-s"; "-c"; "echo hi" ];
  ksh "no operand" "a shell, no text" [ "-x" ];
  reads
    "a word whose text is not known, where ksh reads options"
    "a shell, command string among 3"
    (Invocation.read ~program:"ksh" ~text:Fun.id ~handed:Invocation.no_words [ None; Some "rm -rf"; Some "/etc/x" ]);
  reads
    "an operand whose text is not known"
    "a shell, command string among 3"
    (Invocation.read ~program:"ksh" ~text:Fun.id ~handed:Invocation.no_words [ Some "-x"; None; Some "rm -rf /etc/x" ]);
  reads
    "the value of -o need not be known, and may be -c to another shell"
    {|a shell called ksh, command string among 4, or command line "rm -rf" with 1 behind|}
    (Invocation.read ~program:"ksh" ~text:Fun.id ~handed:Invocation.no_words [ Some "-o"; None; Some "rm -rf"; Some "/etc/x" ]);
  reads
    "ksh behind a directory is read the same way"
    line
    (Invocation.of_argv [ "/bin/ksh"; "rm -rf"; "/etc/x" ])
;;

(* The words behind an operand know, at every place, whether a word there or
   behind it may be [-c]. A shell they are handed to reads that off the first
   of them. *)
let test_reading_of_handed_arguments () =
  let handed words =
    match Invocation.of_argv ("ksh" :: "true" :: words) with
    | Invocation.Shell (Invocation.Command_line { behind; operand = _ }) -> behind
    | reading -> Alcotest.failf "expected a command line, got %s" (reading_name reading)
  in
  let sh_z handed = Invocation.read ~program:"sh" ~text:Option.some ~handed [ "-Z" ] in
  reads
    "a handed argument that may be -c, behind a written option outside the table"
    {|a shell called sh, command string among 4, or command line "a" with 2 behind|}
    (sh_z (handed [ "a"; "mkdir x"; "-cx" ]));
  reads
    "no handed argument may be -c"
    {|a shell, command line "a" with 1 behind|}
    (sh_z (handed [ "a"; "mkdir x" ]));
  reads
    "the candidate is the handed operand's neighbour in front"
    {|a shell called sh, command string among 4, or command line "a" with 1 behind|}
    (sh_z (handed [ "+c"; "a"; "b" ]));
  let texts_asked words =
    let handed = handed words in
    let asked = ref 0 in
    let text arg =
      incr asked;
      Some arg
    in
    ignore (Invocation.read ~program:"sh" ~text ~handed [ "-Z" ]);
    !asked
  in
  Alcotest.(check int)
    "a longer tail of handed arguments asks for no more texts"
    (texts_asked [ "a"; "b" ])
    (texts_asked ("a" :: List.init 500 (fun _ -> "b")))
;;

let tag_of script =
  match Costume.of_argv [ "sh"; "-c"; script ] with
  | None -> Alcotest.failf "the recogniser missed %S" script
  | Some t -> Costume.finding_tag (Costume.classify ~syntax_policy ~sandbox t)
;;

let test_names_what_the_gate_would_have_said () =
  (* Text the IR can hold: nothing is hidden by the costume. *)
  Alcotest.(check string) "plain command" "representable" (tag_of "echo hi");
  Alcotest.(check string) "connector" "representable" (tag_of "true && echo hi");
  (* [;] is a Shell_ir connector now, so the costume hides nothing
     the typed path could not have said. *)
  Alcotest.(check string) "separator" "representable" (tag_of "false; echo hi");
  (* Brace expansion builds argv before exec -- category A in the RFC. *)
  Alcotest.(check string) "brace" "glob_brace" (tag_of "ls {a,b}.txt")
;;

(* Measured 2026-08-24, then pinned.  Read as a table of what the raw gate
   already does, because the RFC's staging depends on it and two of these were
   the opposite of what the author assumed.

   [ls *.ml] is the one that matters: a wildcard is *not* refused, it survives
   as a literal argv token.  So the same text means two different things
   depending on which field it arrived in -- the shell expands it, the typed
   path passes it through -- and routing one to the other changes what runs. *)
let test_measured_dispositions () =
  let case script expected = Alcotest.(check string) script expected (tag_of script) in
  case "ls *.ml" "representable";
  case "echo hi > out.txt" "representable";
  (* $( ) parses and executes now;
     the cmd_subst tag survives for backticks only. *)
  case "echo $(date)" "representable";
  case "echo `date`" "cmd_subst";
  case "sleep 5 &" "background";
  (* A quoted tag means the body is literal, so the subset can hold it
     without an expansion pass (bash_lexer.mll:87-92) and the costume hides
     nothing. Measured "heredoc" on 2026-08-24, before the lexer read the
     quoted forms. The unquoted tag beside it is what still leaves the
     subset, and having both here is what says where the line is. *)
  case "cat <<'EOF'\nbody\nEOF" "representable";
  case "cat <<EOF\nbody\nEOF" "heredoc";
  (* A loop has no rule of its own -- [for], [while] and [if] lex as words --
     so it is reported by the excluded lexeme it does reach, here the [$f].
     Only a [case] inside a substitution is told as [`Control_flow], so a
     count grouped by tag does not see the loops; what changed is that the tag
     now names a construct the text contains. *)
  case "for f in a b; do echo $f; done" "param_expansion"
;;

(* The tag names what the lexer refused, not the first metacharacter someone
   found by scanning the source.

   Every case here was reported as [redirect] before — the scan checked the
   metacharacters in an order that found [>] first. The advice attached to
   [redirect] told the caller to move the script into the [stdin]
   field, which is not an answer for [>] under any reading, and it pointed at
   redirects that were all fine. The expansion beside them was not, and that
   is now what the tag says. *)
let test_a_tag_names_the_refused_lexeme_not_a_neighbour () =
  let case script expected = Alcotest.(check string) script expected (tag_of script) in
  case "echo $HOME > out.txt" "param_expansion";
  case "echo exit=$? >> out.txt" "param_expansion";
  case "echo \"$HOME\" > out.txt" "param_expansion";
  case "echo `date` > out.txt" "cmd_subst";
  (* $( ) with a redirect parses and runs now -- nothing is refused. *)
  case "echo $(date) > out.txt" "representable";
  (* The witness, as the keeper sent it. *)
  case
    "echo cmd=build > ev.txt && git rev-parse HEAD >> ev.txt 2>&1; dune build \
     >> ev.txt 2>&1; echo exit=$? >> ev.txt"
    "param_expansion"
;;

(* [redirect] survives as a tag, and now means only what it says: the redirect
   operators the grammar does not spell. Everything the subset does spell --
   [>], [>>], [<], [n>&m] -- parses. *)
let test_redirect_now_means_only_the_forms_the_subset_lacks () =
  let case script expected = Alcotest.(check string) script expected (tag_of script) in
  case "echo hi > out.txt" "representable";
  case "echo hi >> out.txt" "representable";
  case "dune build >> out.txt 2>&1" "representable";
  case "dune build &> out.txt" "redirect";
  case "echo hi >| out.txt" "redirect"
;;

(* The tap reports [lowered] from the dispatch result, and both of its readings
   said a costume had come off when it had not.  Live records on 2026-08-29
   carried [finding=cmd_subst lowered=true] for [/bin/zsh -lc "x=$(...)"]: the
   script was outside the subset, so nothing lowered it, and the shell was
   still there under a path the predicate did not recognise. *)
let simple bin =
  match Masc_exec.Exec_program.of_string bin with
  | Ok program ->
    Masc_exec.Shell_ir.Simple
      { bin = program
      ; args = []
      ; env = []
      ; cwd = None
      ; redirects = []
      ; sandbox = Masc_exec.Sandbox_target.host ()
      }
  | Error _ -> Alcotest.fail ("not a program: " ^ bin)
;;

let test_a_shell_by_path_is_still_a_shell () =
  Alcotest.(check bool) "zsh" true (Invocation.names_a_shell "zsh");
  Alcotest.(check bool) "/bin/zsh" true (Invocation.names_a_shell "/bin/zsh");
  Alcotest.(check bool) "/usr/local/bin/bash" true (Invocation.names_a_shell "/usr/local/bin/bash");
  Alcotest.(check bool) "/usr/bin/git" false (Invocation.names_a_shell "/usr/bin/git")
;;

let test_one_lowered_stage_does_not_lower_its_sibling () =
  Alcotest.(check bool)
    "a lowered simple keeps no shell"
    false
    (Costume.ir_keeps_a_shell (simple "ls"));
  Alcotest.(check bool)
    "a pipeline whose second stage is still a shell"
    true
    (Costume.ir_keeps_a_shell
       (Masc_exec.Shell_ir.Pipeline [ simple "ls"; simple "/bin/bash" ]));
  Alcotest.(check bool)
    "a sequence whose tail is still a shell"
    true
    (Costume.ir_keeps_a_shell
       (Masc_exec.Shell_ir.Sequence
          { head = simple "ls"; tail = [ Masc_exec.Shell_ir.And_if, simple "sh" ] }));
  Alcotest.(check bool)
    "a sequence of ordinary programs"
    false
    (Costume.ir_keeps_a_shell
       (Masc_exec.Shell_ir.Sequence
          { head = simple "ls"; tail = [ Masc_exec.Shell_ir.And_if, simple "dune" ] }))
;;

let () =
  Alcotest.run
    "shell_costume"
    [ ( "recogniser"
      , [ Alcotest.test_case "recognises the costume" `Quick test_recognises_the_costume
        ; Alcotest.test_case
            "leaves everything else alone"
            `Quick
            test_leaves_everything_else_alone
        ; Alcotest.test_case
            "reading of a shell that is no script"
            `Quick
            test_reading_of_a_shell_that_is_no_script
        ; Alcotest.test_case
            "a startup file in front of the script"
            `Quick
            test_a_startup_file_in_front_of_the_script
        ; Alcotest.test_case "reading of ksh" `Quick test_reading_of_ksh
        ; Alcotest.test_case "reading of handed arguments" `Quick test_reading_of_handed_arguments
        ] )
    ; ( "tags name the refused lexeme"
      , [ Alcotest.test_case
            "a tag names the refused lexeme, not a neighbour"
            `Quick
            test_a_tag_names_the_refused_lexeme_not_a_neighbour
        ; Alcotest.test_case
            "redirect means only the forms the subset lacks"
            `Quick
            test_redirect_now_means_only_the_forms_the_subset_lacks
        ] )
    ; ( "lowered is a fact about every stage"
      , [ Alcotest.test_case
            "a shell by path is still a shell"
            `Quick
            test_a_shell_by_path_is_still_a_shell
        ; Alcotest.test_case
            "one lowered stage does not lower its sibling"
            `Quick
            test_one_lowered_stage_does_not_lower_its_sibling
        ] )
    ; ( "classifier"
      , [ Alcotest.test_case
            "names what the gate would have said"
            `Quick
            test_names_what_the_gate_would_have_said
        ; Alcotest.test_case
            "measured dispositions stay put"
            `Quick
            test_measured_dispositions
        ] )
    ]
;;
