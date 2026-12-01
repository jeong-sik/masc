(* Goal task-634 / issue #26289 regression: the script lane's destination
   paths must be nameable by the same closed vocabulary the gate speaks.
   [Execute_script_paths.script_destinations] names what it can speak and
   leaves everything else to the box (Outside_vocabulary — see the
   module header for why that is fail-OPEN, not fail-closed): naming is
   partial, but every destination it DOES name is handed to the same
   judge the execute path already uses for cwd and redirects
   ([Exec_policy.validate_shell_ir_paths]'s own [validate_path_value]). *)

let dest_test name expected text =
  Alcotest.test_case name `Quick (fun () ->
      match Execute_script_paths.script_destinations ~limit:8 text with
      | Destinations ds ->
        Alcotest.(check (option (list string)))
          name (Some expected) (Some (List.map (fun d -> d.Execute_script_paths.raw) ds))
      | Outside_vocabulary ->
        Alcotest.failf "%s: expected destinations %s, got Outside_vocabulary" name
          (String.concat ", " expected))
;;

let outside_test name text =
  Alcotest.test_case name `Quick (fun () ->
      match Execute_script_paths.script_destinations ~limit:8 text with
      | Destinations ds ->
        Alcotest.failf "%s: expected Outside_vocabulary, got [%s]" name
          (String.concat "; " (List.map (fun d -> d.Execute_script_paths.raw) ds))
      | Outside_vocabulary -> ())
;;

let empty_test name text =
  Alcotest.test_case name `Quick (fun () ->
      match Execute_script_paths.script_destinations ~limit:8 text with
      | Destinations ds -> Alcotest.(check int) name 0 (List.length ds)
      | Outside_vocabulary ->
        Alcotest.fail (name ^ ": expected zero destinations, got Outside_vocabulary"))
;;

let is_cd_test name expected text =
  Alcotest.test_case name `Quick (fun () ->
      match Execute_script_paths.script_destinations ~limit:8 text with
      | Destinations [ d ] ->
        Alcotest.(check bool) name expected d.Execute_script_paths.is_cd
      | Destinations ds ->
        Alcotest.failf "%s: expected exactly one destination, got %d" name (List.length ds)
      | Outside_vocabulary -> Alcotest.fail (name ^ ": expected a destination, got Outside_vocabulary"))
;;

let suite =
  [ dest_test "cd literal target" [ "/tmp/t634/wt" ] "cd /tmp/t634/wt && dune build @runtest"
  ; dest_test "cd relative target" [ "/tmp/rel" ] "cd /tmp/rel && ls"
  ; is_cd_test "cd target is flagged is_cd" true "cd /tmp/t634/wt && ls"
  ; is_cd_test "mkdir target is not flagged is_cd" false "mkdir -p /tmp/t634/wt"
  ; outside_test "chained cd refused" "cd /tmp/a && cd /tmp/b && ls"
  ; outside_test "variable cd refused" "cd $HOME && ls"
  ; outside_test "concat destination refused" "cd /tmp/$x && ls"
  ; outside_test "substitution destination refused" "cd $(dirname /tmp/a/b) && ls"
  ; dest_test "git -C target" [ "/tmp/wt" ] "git -C /tmp/wt status --short"
  ; dest_test "git worktree add target" [ "/tmp/wt" ] "git worktree add /tmp/wt"
  ; dest_test "git worktree add target ignores the trailing commit-ish" [ "/tmp/wt" ]
      "git worktree add /tmp/wt my-branch"
  ; dest_test "git worktree remove target" [ "/tmp/wt" ] "git worktree remove /tmp/wt"
  ; empty_test "git without -C or worktree-add owns nothing" "git status --short"
  ; outside_test "git worktree add via variable refused" "git worktree add $DEST"
  ; outside_test "git worktree remove via variable refused" "git worktree remove $DEST"
  ; dest_test "mkdir literal targets" [ "/tmp/a"; "/tmp/b" ] "mkdir -p /tmp/a /tmp/b"
  ; dest_test "rm flags skipped" [ "/tmp/a" ] "rm -rf /tmp/a"
  ; dest_test "cp both operands" [ "/tmp/a"; "/tmp/b" ] "cp /tmp/a /tmp/b"
  ; dest_test "mv both operands" [ "/tmp/a"; "/tmp/b" ] "mv /tmp/a /tmp/b"
  ; outside_test "glob destination refused" "mkdir /tmp/t634-*"
  ; outside_test "variable in mkdir refused" "mkdir -p /tmp/$x"
  ; Alcotest.test_case "limit exceeded is a refusal, not truncation" `Quick (fun () ->
        match Execute_script_paths.script_destinations ~limit:1 "mkdir -p /a /b" with
        | Destinations _ -> Alcotest.fail "limit 1 must refuse two destinations"
        | Outside_vocabulary -> ())
  ; empty_test "non-owning commands own nothing" "echo hi | sort"
  ; empty_test "pipeline of non-owners" "printf 'x\\n' | grep x"
  ; empty_test "sequence of non-owners" "dune build @check; echo done"
  ]
;;

(* judge_operands: the naming pass wired to a fake judge, so the pass
   itself (walking argv/sh-costumed/pipeline/sequence IR, calling the
   judge on every named destination and requiring [is_cd] to flip
   [requires_existing_dir]) is exercised without touching the real
   filesystem whitelist. *)
let fake_judge ~allowed_prefix ~requires_existing_dir:_ path =
  if String.length path >= String.length allowed_prefix
     && String.sub path 0 (String.length allowed_prefix) = allowed_prefix
  then Ok ()
  else Error ("outside: " ^ path)
;;

let judge_test name ~expect_ok text =
  Alcotest.test_case name `Quick (fun () ->
      match Masc_exec_bash_parser.Bash.parse_string text with
      | Masc_exec.Parsed.Parsed ir ->
        let result =
          Execute_script_paths.judge_operands
            ~judge:(fake_judge ~allowed_prefix:"/tmp/")
            ~limit:8
            ir
        in
        (match result, expect_ok with
         | Ok (), true | Error _, false -> ()
         | Ok (), false -> Alcotest.fail (name ^ ": expected a rejection, got Ok")
         | Error detail, true -> Alcotest.failf "%s: expected Ok, got Error %s" name detail)
      | Masc_exec.Parsed.Too_complex _ | Masc_exec.Parsed.Parse_error _
      | Masc_exec.Parsed.Parse_aborted _ -> Alcotest.fail (name ^ ": text did not parse"))
;;

let judge_suite =
  [ judge_test "argv git worktree add inside allowed prefix" ~expect_ok:true
      "git worktree add /tmp/wt"
  ; judge_test "argv git worktree add outside allowed prefix is rejected" ~expect_ok:false
      "git worktree add /etc/wt"
  ; judge_test "argv git worktree remove inside allowed prefix" ~expect_ok:true
      "git worktree remove /tmp/wt"
  ; judge_test "argv git worktree remove outside allowed prefix is rejected" ~expect_ok:false
      "git worktree remove /etc/wt"
  ; judge_test "argv mkdir outside allowed prefix is rejected" ~expect_ok:false "mkdir /etc/x"
  ; judge_test "unnameable operand (glob) is left to the box, not rejected" ~expect_ok:true
      "mkdir /tmp/t634-*"
  ; judge_test "non-owning command is left alone" ~expect_ok:true "echo /etc/passwd"
  ; judge_test "a destination written as adjacent quoted pieces is judged" ~expect_ok:false
      "mkdir '/etc/'x"
  ; judge_test "the same, inside" ~expect_ok:true "mkdir '/tmp/'x"
  ; judge_test "a cd target written as adjacent quoted pieces is judged" ~expect_ok:false
      "cd '/e'tc && ls"
  ; judge_test "a command string written as adjacent quoted pieces is the script" ~expect_ok:false
      "bash -c 'mkdir '/etc/x"
  ; judge_test "a ksh operand written as adjacent quoted pieces is the line" ~expect_ok:false
      "ksh 'mkdir '/etc/x"
  ; judge_test "a word behind written as adjacent quoted pieces may be the program" ~expect_ok:false
      "ksh 'true;' 'mk'dir /etc/x"
  ; judge_test "a word of unknown text behind a ksh operand keeps its place among the arguments"
      ~expect_ok:false
      "ksh 'mkdir -m' $(echo 755) /etc/x"
  ; judge_test "an argument of unknown text behind an option outside the table may be -c"
      ~expect_ok:false
      "bash --rcfile /tmp/rc $(echo -c) 'mkdir /etc/x'"
  ; judge_test "the same, inside" ~expect_ok:true
      "bash --rcfile /tmp/rc $(echo -c) 'mkdir /tmp/x'"
  ; (* The bash subset refuses parameter expansion outright
       (`Parsed.Too_complex `Param_expansion`; lib/exec/test/test_bash_parser.ml
       asserts that on its own), so `$HOME` never reaches [judge_operands] and
       this case could not pass. A glob is the subset's own unnameable operand:
       it parses (the case above proves it) and the judge leaves it to the box,
       so it still stands in front of the escape this case is about. *)
    judge_test "unnameable operand in an earlier stage does not blind later rm escape"
      ~expect_ok:false
      "echo /tmp/t634-* && rm /etc/passwd"
  ; judge_test "absolute binary path /bin/rm is still judged" ~expect_ok:false
      "/bin/rm /etc/passwd"
  ; judge_test "absolute binary path /bin/mkdir inside prefix passes" ~expect_ok:true
      "/bin/mkdir -p /tmp/ok"
  ; judge_test "bash -ec nested script outside prefix is rejected" ~expect_ok:false
      "bash -ec 'rm -rf /etc/shadow'"
  ; judge_test "bash -ec nested script inside prefix passes" ~expect_ok:true
      "bash -ec 'mkdir -p /tmp/ok && cd /tmp/ok && ls'"
  ; (* A shell call the reader names no single script for. Every argument a
       shell may run is judged on what it does; the call is not refused for
       being unread. *)
    judge_test "an unread shell's script is judged: an escape is rejected" ~expect_ok:false
      "bash -o posix -c 'rm -rf /etc/shadow'"
  ; judge_test "an unread shell's script is judged: inside the prefix passes" ~expect_ok:true
      "bash -o posix -c 'echo hi'"
  ; judge_test "an unread nested shell's script is judged" ~expect_ok:false
      {|sh -c "bash -sc 'rm -rf /etc/shadow'"|}
  ; judge_test "-k in front of -c does not hide the script" ~expect_ok:false
      "bash -k -c 'rm -rf /etc/shadow'"
  ; (* ksh 93u+ runs a first operand that names no file as a command line,
       with the arguments behind it appended as words. *)
    judge_test "a first operand that is a command line is judged" ~expect_ok:false
      "ksh 'rm -rf /etc/shadow'"
  ; judge_test "a first operand is judged with the arguments behind it" ~expect_ok:false
      "ksh 'rm -rf' /etc/shadow"
  ; judge_test "a shell script file with a -c of its own passes" ~expect_ok:true
      "bash build.sh -c"
  ; judge_test "git attached -C/etc is rejected" ~expect_ok:false
      "git -C/etc status"
  ; judge_test "git --work-tree=/etc is rejected" ~expect_ok:false
      "git --work-tree=/etc status"
  ; judge_test "git --no-pager -C /tmp/wt status passes" ~expect_ok:true
      "git --no-pager -C /tmp/wt status"
  ; judge_test "cp -t /etc is rejected" ~expect_ok:false
      "cp -t /etc /tmp/src"
  ]
;;

(* ------------------------------------------------------------------ *)
(* The coupling pass (task-1565): the same judge validate_shell_ir_paths *)
(* itself uses, on the real allowlist, with workdir=None — the plain    *)
(* argv path that was a total no-op before 644c0ea.  Before that       *)
(* commit every one of the rejected cases below returned Ok () because  *)
(* the match on workdir short-circuited to Ok before any operand was    *)
(* named.  These tests pin the after side of that before/after table:   *)
(* a closed-table argv operand outside the allowlist (/tmp, the         *)
(* process cwd, the sandbox workspace root) is rejected by the same     *)
(* judge and the same message vocabulary as cwd and redirects.          *)
(* ------------------------------------------------------------------ *)

let program bin =
  match Masc_exec.Exec_program.of_string bin with
  | Ok p -> p
  | Error _ -> Alcotest.failf "literal %s executable must parse" bin
;;

let lit_arg value = Masc_exec.Shell_ir.Lit (value, Masc_exec.Shell_ir.default_meta) ;;

let argv_ir bin args =
  Masc_exec.Shell_ir.Simple
    { bin = program bin
    ; args = List.map lit_arg args
    ; env = []
    ; cwd = None
    ; redirects = []
    ; sandbox = Masc_exec.Sandbox_target.host ()
    }
;;

(* A real /tmp directory this suite creates, so the is_cd existence half
   of the judge is exercised against ground truth rather than assumed. *)
let with_tmp_scratch f =
  let root = Filename.temp_dir "masc_t1565" "" in
  Fun.protect ~finally:(fun () ->
      let rec rm_rf path =
        match Sys.is_directory path with
        | true ->
          Array.iter (fun e -> rm_rf (Filename.concat path e)) (Sys.readdir path);
          (try Sys.rmdir path with Sys_error _ -> ())
        | false -> (try Sys.remove path with Sys_error _ -> ())
        | exception Sys_error _ -> ()
      in
      rm_rf root)
    (fun () -> f root)
;;

let coupling_test name ?workdir ~expect_ok ir =
  Alcotest.test_case name `Quick (fun () ->
      match Exec_policy.validate_shell_ir_paths ~extra_roots:[] ?workdir ir with
      | Ok () -> if not expect_ok then Alcotest.fail (name ^ ": expected a rejection, got Ok")
      | Error msg ->
        if expect_ok then Alcotest.failf "%s: expected Ok, got Error %s" name msg)
;;

let coupling_suite =
  [ coupling_test "plain argv git -C outside allowlist is judged (workdir=None)"
      ~expect_ok:false
      (argv_ir "git" [ "-C"; "/etc"; "status" ])
  ; coupling_test "plain argv mkdir outside allowlist is judged (workdir=None)"
      ~expect_ok:false
      (argv_ir "mkdir" [ "/etc/never" ])
  ; coupling_test "plain argv cd outside allowlist is judged (workdir=None)"
      ~expect_ok:false
      (argv_ir "cd" [ "/etc" ])
  ; coupling_test "plain argv cd to a missing /tmp directory is cwd_not_directory"
      ~expect_ok:false
      (argv_ir "cd" [ "/tmp/masc-t1565-must-not-exist" ])
  ; coupling_test "plain argv cd to an existing /tmp directory passes (workdir=None)"
      ~expect_ok:true
      (argv_ir "cd" [ "/tmp" ])
  ; (* The script lane answers the same judge through the re-opened
       subscript — the cd_promote half of the coupling. *)
    Alcotest.test_case
      "sh -c cd outside allowlist is judged through the re-opened script (workdir=None)"
      `Quick
      (fun () ->
        match
          Exec_policy.validate_shell_ir_paths ~extra_roots:[] (argv_ir "sh" [ "-c"; "cd /etc && ls" ])
        with
        | Ok () -> Alcotest.fail "re-opened cd /etc must be rejected"
        | Error _ -> ())
  ; coupling_test "non-owning plain argv stays opaque (workdir=None)"
      ~expect_ok:true
      (argv_ir "cat" [ "/etc/passwd" ])
  ; coupling_test "unnameable operand (variable) is left to the box (workdir=None)"
      ~expect_ok:true
      (argv_ir "mkdir" [ "/tmp/$x" ])
  ; coupling_test "sh -c cd /tmp followed by relative parent escape is rejected"
      ~expect_ok:false
      (argv_ir "sh" [ "-c"; "cd /tmp && rm ../etc/passwd" ])
  ; (* The shell keeps reading options after -c, so the script is the first
       operand. The word right behind the flag used to be opened instead. *)
    coupling_test "an option behind -c does not hide the script"
      ~expect_ok:false
      (argv_ir "sh" [ "-c"; "-e"; "cd /tmp && rm ../etc/passwd" ])
  ; coupling_test "-- behind -c does not hide the script"
      ~expect_ok:false
      (argv_ir "sh" [ "-c"; "--"; "cd /tmp && rm ../etc/passwd" ])
  ; coupling_test "ksh is opened like the other shells"
      ~expect_ok:false
      (argv_ir "ksh" [ "-c"; "cd /tmp && rm ../etc/passwd" ])
  ; (* Argument lists the reader names no single script for. A shell still
       runs one of the arguments, so each is looked inside. *)
    coupling_test "+c: the argument a shell may run is still judged"
      ~expect_ok:false
      (argv_ir "sh" [ "+c"; "cd /tmp && rm ../etc/passwd" ])
  ; coupling_test "-s -c: the argument a shell may run is still judged"
      ~expect_ok:false
      (argv_ir "sh" [ "-s"; "-c"; "cd /tmp && rm ../etc/passwd" ])
  ; coupling_test "ksh -oc A B: A is the command line"
      ~expect_ok:false
      (argv_ir "ksh" [ "-oc"; "cd /tmp && rm ../etc/passwd"; "echo hi" ])
  ; coupling_test "bash -oc A B: every argument is judged"
      ~expect_ok:false
      (argv_ir "bash" [ "-oc"; "echo hi"; "cd /tmp && rm ../etc/passwd" ])
  ; coupling_test "a shell name behind a directory is still looked inside"
      ~expect_ok:false
      (argv_ir "/bin/sh" [ "-c"; "cd /tmp && rm ../etc/passwd" ])
  ; coupling_test "a shell running a script file with plain arguments passes"
      ~expect_ok:true
      (argv_ir "bash" [ "build.sh"; "--check"; "release notes" ])
  ]
;;

let judge_argv ?(judge = fake_judge ~allowed_prefix:"/tmp/") bin args =
  Execute_script_paths.judge_operands ~judge ~limit:8 (argv_ir bin args)
;;

let refused label bin args =
  match judge_argv bin args with
  | Error _ -> ()
  | Ok () -> Alcotest.failf "%s: expected a rejection, got Ok" label
;;

let passes label bin args =
  match judge_argv bin args with
  | Ok () -> ()
  | Error detail -> Alcotest.failf "%s: expected Ok, got Error %s" label detail
;;

let outside = "rm -rf /etc/shadow"
let files n = List.init n (fun i -> Printf.sprintf "/tmp/src/mod_%03d.ml" i)

let command_string_prefixes =
  [ [ "-c" ]; [ "-ec" ]; [ "-c"; "-e" ]; [ "-c"; "--" ]; [ "-o"; "errexit"; "-c" ]
  ; [ "-o"; "posix"; "-c" ]; [ "-k"; "-c" ]; [ "-s"; "-c" ]; [ "-sc" ]
  ]
;;

(* Options of one shell that take a value. ksh has none of them and exits on
   each with a usage error. *)
let value_option_prefixes =
  [ [ "-O"; "extglob"; "-c" ]; [ "--rcfile"; "ls"; "-c" ]; [ "--emulate"; "sh"; "-c" ] ]
;;

let test_a_command_string_is_judged_behind_any_options () =
  List.iter
    (fun shell ->
       List.iter
         (fun prefix ->
            let label = String.concat " " ((shell :: prefix) @ [ outside ]) in
            refused label shell (prefix @ [ outside ]);
            passes (label ^ " (inside)") shell (prefix @ [ "mkdir -p /tmp/ok" ]))
         command_string_prefixes)
    [ "sh"; "bash"; "zsh"; "dash"; "ksh"; "/bin/sh"; "/bin/ksh" ];
  List.iter
    (fun shell ->
       refused (shell ^ " +c") shell [ "+c"; outside ];
       List.iter
         (fun prefix -> refused (String.concat " " (shell :: prefix)) shell (prefix @ [ outside ]))
         value_option_prefixes)
    [ "sh"; "bash"; "zsh"; "dash"; "/bin/sh" ]
;;

let operand_prefixes =
  [ []; [ "-x" ]; [ "-k" ]; [ "-o"; "markdirs" ]; [ "-oxtrace" ]; [ "-T"; "0" ]; [ "+c" ]; [ "--" ]; [ "-" ]
  ; [ "+" ]; [ "--errexit" ] ]
;;

let test_ksh_runs_a_first_operand_as_a_command_line () =
  List.iter
    (fun shell ->
       List.iter
         (fun prefix ->
            let label = String.concat " " (shell :: prefix) in
            refused (label ^ ": the operand alone") shell (prefix @ [ outside ]);
            refused (label ^ ": split over two arguments") shell (prefix @ [ "rm -rf"; "/etc/shadow" ]);
            refused (label ^ ": behind a padding argument") shell
              (prefix @ [ "rm"; "/etc/x"; String.make 70_000 'a' ]);
            passes (label ^ ": inside") shell (prefix @ [ "rm -rf"; "/tmp/a"; "/tmp/b" ]))
         operand_prefixes)
    [ "ksh"; "/bin/ksh" ];
  (* where the words behind land *)
  refused "after a separator they are a new command" "ksh" [ "cd /tmp;"; "rm"; "/etc/x" ];
  refused "after && they are a new command" "ksh" [ "true &&"; "rm"; "/etc/x" ];
  refused "after | they are a new command" "ksh" [ "true |"; "rm"; "/etc/x" ];
  refused "after > the first is the redirect target" "ksh" [ "echo hi >"; "/etc/x" ];
  refused "after an assignment they are the command" "ksh" [ "A=1"; "rm"; "/etc/x" ];
  refused "a word with a quote in it stays one word" "ksh" [ "rm -rf"; "it's"; "/etc/x" ];
  refused "a word the subset does not read as a command leaves the operand" "ksh"
    [ "rm -rf /etc/x;"; "eval"; "true" ];
  passes "the same, inside" "ksh" [ "rm -rf /tmp/x;"; "eval"; "true" ];
  refused "behind a line the subset does not read, each word is judged as a text" "ksh"
    [ "true;"; "eval"; "rm -rf /etc/x" ];
  passes "the same, inside" "ksh" [ "true;"; "eval"; "rm -rf /tmp/x" ];
  refused "the same when the operand is what the subset does not read" "ksh"
    [ "echo $1"; "rm -rf /etc/x" ];
  passes "the words behind land on the last command of a sequence only" "ksh"
    [ "true; mkdir /tmp/ok; echo"; "a"; "/etc/x" ];
  passes "the words behind land on the last stage of a pipeline only" "ksh"
    [ "mkdir /tmp/ok | cat"; "a"; "/etc/x" ];
  passes "a word behind is a value: a ; inside it starts no command" "ksh" [ "rm"; "/tmp/a; rm /etc/x" ];
  passes "a word behind that reads NAME=value is a command name ksh does not find" "ksh"
    [ "true;"; "A=1"; "rm"; "/etc/x" ];
  refused "the operand may hold a slash" "ksh" [ "rm -rf /etc/x"; "y" ];
  passes "an argument of a script file is an argument" "ksh" [ "build.sh"; "mkdir /etc/x" ];
  passes "-c takes the first operand only" "ksh" [ "-c"; "echo hi"; "rm"; "/etc/x" ]
;;

(* [ksh OPERAND w...] and [ksh -c "OPERAND w..."] are the same text when
   every word behind is plain. *)
let test_a_command_line_is_judged_as_the_same_text () =
  let operands =
    [ "rm"; "rm -rf"; "mkdir -p"; "cd /tmp;"; "cd /etc;"; "true &&"; "true |"; "echo hi >"; "A=1"
    ; "cd /tmp && rm"; "git -C"; "ksh"; "ksh -x"; "bash -c"; "cp /tmp/a" ]
  in
  let words = [ "/etc/x"; "/tmp/a"; "../etc/x"; "rm"; "-rf"; "ksh"; "mkdir" ] in
  let rec lists n = if n = 0 then [ [] ] else List.concat_map (fun rest -> List.map (fun w -> w :: rest) words) (lists (n - 1)) in
  let behinds = lists 1 @ lists 2 @ lists 3 in
  let answer = function Ok () -> "passes" | Error _ -> "refused" in
  List.iter
    (fun operand ->
       List.iter
         (fun behind ->
            let text = String.concat " " (operand :: behind) in
            Alcotest.(check string)
              text
              (answer (judge_argv "ksh" [ "-c"; text ]))
              (answer (judge_argv "ksh" (operand :: behind)));
            List.iter
              (fun shell ->
                 Alcotest.(check string)
                   (shell ^ " " ^ text)
                   (answer (judge_argv "ksh" [ "-c"; text ]))
                   (answer (judge_argv shell (operand :: behind))))
              [ "sh"; "bash"; "/bin/sh"; "./bash" ])
         behinds)
    operands
;;

(* Which shell a name stands for is not known, so a call the table finds no
   command string in is read as the one shell that runs more reads it. *)
let test_a_shell_without_a_command_string_is_read_as_ksh_reads_it () =
  let option_lists = [ []; [ "-e" ]; [ "-x"; "-u" ]; [ "-n" ]; [ "-k" ]; [ "-p" ]; [ "--norc" ]; [ "-o"; "posix" ]; [ "--" ] ] in
  List.iter
    (fun shell ->
       List.iter
         (fun options ->
            let label = String.concat " " (shell :: options) in
            refused (label ^ ": the operand alone") shell (options @ [ outside ]);
            refused (label ^ ": split over two arguments") shell (options @ [ "rm -rf"; "/etc/shadow" ]);
            passes (label ^ ": inside") shell (options @ [ "rm -rf"; "/tmp/a"; "/tmp/b" ]);
            (* a script file and its arguments name nothing *)
            List.iter
              (fun file ->
                 List.iter
                   (fun arguments -> passes (label ^ " " ^ file) shell (options @ (file :: arguments)))
                   [ []; [ "--check"; "release notes" ]; [ outside ]; [ "/etc/x" ]; [ "cd /etc"; "mkdir /etc/x" ]
                   ; files 100; [ "--msg"; String.make 40_000 'a'; "x" ] ])
              [ "build.sh"; "scripts/run.sh" ])
         option_lists;
       passes (shell ^ " -s reads standard input") shell [ "-s"; outside ])
    [ "sh"; "bash"; "zsh"; "dash"; "/bin/sh"; "./bash" ]
;;

(* A substitution is expanded by the shell that wrote it, before the shell it
   is handed to starts: it is judged there, from that directory, once. *)
let judged_by text =
  match Masc_exec_bash_parser.Bash.parse_string text with
  | Masc_exec.Parsed.Parsed ir ->
    let seen = ref [] in
    let judge ~requires_existing_dir:_ path =
      seen := path :: !seen;
      Ok ()
    in
    (match Execute_script_paths.judge_operands ~judge ~limit:8 ir with
     | Ok () -> List.sort String.compare !seen
     | Error detail -> Alcotest.failf "%s: %s" text detail)
  | Masc_exec.Parsed.Too_complex _ | Masc_exec.Parsed.Parse_error _
  | Masc_exec.Parsed.Parse_aborted _ -> Alcotest.failf "%s: did not parse" text
;;

let test_a_substitution_is_judged_once_where_it_is_written () =
  let levels = 12 in
  let rec nested level =
    if level = 0
    then "mkdir /tmp/q0"
    else Printf.sprintf "ksh 'mkdir /tmp/q%d' $(%s)" level (nested (level - 1))
  in
  Alcotest.(check (list string))
    "each destination written once is judged once"
    (List.sort String.compare (List.init (levels + 1) (Printf.sprintf "/tmp/q%d")))
    (judged_by (nested levels));
  Alcotest.(check (list string))
    "from the directory of the stage that wrote it"
    [ "/tmp/a"; "/tmp/a/sub"; "/tmp/b" ]
    (judged_by "cd /tmp/a && ksh 'cd /tmp/b; echo' $(mkdir sub)")
;;

let judged_argv bin args =
  let seen = ref [] in
  let judge ~requires_existing_dir:_ path =
    seen := path :: !seen;
    Ok ()
  in
  match judge_argv ~judge bin args with
  | Ok () -> List.sort_uniq String.compare !seen
  | Error detail -> Alcotest.failf "%s: %s" (String.concat " " (bin :: args)) detail
;;

(* An option outside the table in front of an argument that may be [-c]. The
   file may be one of the four shells that run one argument as a command
   string, or ksh, which runs the first operand as a line. The name does not
   settle it, so both are judged under every name. *)
let test_an_option_outside_the_table_is_read_both_ways () =
  List.iter
    (fun shell ->
       refused (shell ^ ": the line ksh runs") shell [ "+c"; "rm -rf"; "/etc/x" ];
       refused (shell ^ ": the line, with the candidate behind it") shell
         [ "-k"; "rm -rf"; "/etc/x"; "-cx" ];
       passes (shell ^ ": the line, inside") shell [ "+c"; "rm -rf"; "/tmp/a" ];
       refused (shell ^ ": an argument as a command string") shell [ "+c"; "echo"; "rm -rf /etc/x" ];
       refused (shell ^ ": behind an option that takes a value") shell
         [ "-O"; "extglob"; "-c"; "rm -rf /etc/x" ];
       passes (shell ^ ": the command string, inside") shell
         [ "-O"; "extglob"; "-c"; "rm -rf /tmp/a" ])
    [ "sh"; "bash"; "zsh"; "dash"; "ksh"; "/bin/sh"; "./bash"; "/bin/ksh" ];
  List.iter
    (fun args -> passes (String.concat " " ("bash" :: args)) "bash" args)
    [ [ "--rcfile"; "/tmp/rc"; "-c"; "echo hi"; "a" ]
    ; [ "-O"; "extglob"; "build.sh"; "-c" ]
    ; [ "+x"; "-O"; "globstar"; "-c"; "make test" ]
    ]
;;

(* Shells that hand their words down. Only a call with two readings takes a
   name: the name is read both ways where such a call is first met, and each
   reading holds the name to the shell it took it for. A call with one
   reading ([sh -c S], a line with no option, the [ksh] in between below)
   takes no name. The lists are everything the judge is asked. *)
let test_both_readings_along_handed_words () =
  let paths = Alcotest.(check (list string)) in
  paths
    "the first shell handed words: the line too"
    [ "/tmp/w"; "/tmp/w/y" ]
    (judged_argv "ksh" [ "cd /tmp/w; /bin/sh"; "+c"; "rm -rf"; "y" ]);
  paths
    "the first shell handed words, named ksh: the command string too"
    [ "/tmp/w"; "/tmp/w/x" ]
    (judged_argv "sh" [ "cd /tmp/w; ksh"; "+c"; "true;"; "mkdir x" ]);
  paths
    "handed words are judged as command strings from the directory the line reached"
    [ "/tmp/w"; "/tmp/w/x" ]
    (judged_argv "ksh" [ "cd /tmp/w; sh"; "+c"; "a"; "mkdir x" ]);
  (* If sh runs an argument as a command string, the first sh runs one of
     its arguments: the four texts among them, each run from where it is
     written, reach /tmp/a, b, c and x. If sh runs a line, every sh on the
     chain does, and the last line runs from /tmp/a/b/c. A reading where the
     first sh runs a line and a later sh runs an argument, which would name
     /tmp/a/x, takes one name for two shells and is not followed. *)
  paths
    "sh below sh below sh"
    [ "/tmp/a"; "/tmp/a/b"; "/tmp/a/b/c"; "/tmp/a/b/c/x"; "b"; "c"; "x" ]
    (judged_argv "sh" [ "+c"; "cd /tmp/a; sh +c"; "cd b; sh +c"; "cd c; sh +c"; "mkdir x" ]);
  paths
    "ksh below ksh below ksh"
    [ "/tmp/a"; "/tmp/a/b"; "/tmp/a/b/c"; "/tmp/a/b/c/x"; "b"; "c"; "x" ]
    (judged_argv "ksh" [ "+c"; "cd /tmp/a; ksh +c"; "cd b; ksh +c"; "cd c; ksh +c"; "mkdir x" ]);
  paths
    "the same name five deep: the last line runs from the last directory"
    [ "/tmp/a"; "/tmp/a/b"; "/tmp/a/b/c"; "/tmp/a/b/c/d"; "/tmp/a/b/c/d/x"; "b"; "c"; "d"; "x" ]
    (judged_argv
       "bash"
       [ "+c"; "cd /tmp/a; bash +c"; "cd b; bash +c"; "cd c; bash +c"; "cd d; bash +c"; "mkdir x" ]);
  (* A shell in between that has one reading hands on what it was handed,
     and what the names were taken for: the last sh is the sh that ran a line
     above, so it runs [cd d; true 'mkdir x'], and [mkdir x] is not run from
     /tmp/a/b/c. *)
  paths
    "a shell with one reading in between"
    [ "/tmp/a"; "/tmp/a/b"; "/tmp/a/b/c"; "/tmp/a/b/c/d"; "b"; "c"; "d"; "x" ]
    (judged_argv
       "sh"
       [ "+c"; "cd /tmp/a; sh +c"; "cd b; ksh"; "cd c; sh +c"; "cd d; true"; "mkdir x" ]);
  (* zsh is first met at the third shell and is read both ways there, from
     /tmp/a/b. Where it is met again it has been taken for a shell that runs
     a line. *)
  paths
    "a name first met further down is read both ways there"
    [ "/tmp/a"; "/tmp/a/b"; "/tmp/a/b/c"; "/tmp/a/b/c/d"; "/tmp/a/b/c/d/x"; "/tmp/a/b/d"; "/tmp/a/b/x"
    ; "b"; "c"; "d"; "x" ]
    (judged_argv
       "sh"
       [ "+c"; "cd /tmp/a; sh +c"; "cd b; zsh +c"; "cd c; sh +c"; "cd d; zsh +c"; "mkdir x" ]);
  paths
    "a second name is not the first: ksh below sh is read both ways"
    [ "/tmp/a"; "/tmp/a/b"; "/tmp/a/x"; "b"; "x" ]
    (judged_argv "sh" [ "+c"; "cd /tmp/a; ksh +c"; "cd b; true"; "mkdir x" ]);
  (* The name is the base name: a second directory is the same name. *)
  paths
    "one base name in two directories is one name"
    [ "/tmp/a"; "/tmp/a/b"; "b"; "x" ]
    (judged_argv "/bin/sh" [ "+c"; "cd /tmp/a; /opt/x/sh +c"; "cd b; true"; "mkdir x" ]);
  (* [-cx] is handed to [sh -Z a], whose own words hold no candidate. *)
  paths
    "a handed argument that may be -c, behind written words that are not"
    [ "/tmp/w"; "/tmp/w/x" ]
    (judged_argv "ksh" [ "cd /tmp/w; sh -Z"; "a"; "mkdir x"; "-cx" ]);
  (* A single word handed down is handed down: the parser has placed it, and
     the shell it lands in is the first one below. *)
  paths
    "one word behind the operand at every level"
    [ "/tmp/a"; "/tmp/a/b"; "/tmp/a/b/c"; "x" ]
    (judged_argv
       "sh"
       [ "+c"; {|cd /tmp/a; sh +c 'cd b; sh +c "cd c; sh +c" w' v|}; "mkdir x" ])
;;

(* What a reading took a name for holds inside every text that reading opens:
   an argument read as a command string, the script of [-c], a substitution.
   In each case the first sh is read as a shell that runs an argument, and
   that reading alone opens the text; the sh inside is the same sh, so its
   line, which would name /tmp/a/x, is not followed. *)
let test_a_name_is_held_inside_the_texts_a_reading_opens () =
  let paths = Alcotest.(check (list string)) in
  paths
    "inside an argument read as a command string"
    [ "/tmp/a"; "/tmp/p" ]
    (judged_argv "sh" [ "+c"; "cd /tmp/p; true"; "sh +c 'cd /tmp/a; mkdir' x" ]);
  paths
    "another name inside is read both ways"
    [ "/tmp/a"; "/tmp/a/x"; "/tmp/p" ]
    (judged_argv "sh" [ "+c"; "cd /tmp/p; true"; "bash +c 'cd /tmp/a; mkdir' x" ]);
  paths
    "inside the script of -c"
    [ "/tmp/a"; "/tmp/p" ]
    (judged_argv "sh" [ "+c"; "cd /tmp/p; true"; {|sh -c 'sh +c "cd /tmp/a; mkdir" x'|} ]);
  paths
    "inside a substitution"
    [ "/tmp/a"; "/tmp/p" ]
    (judged_argv "sh" [ "+c"; "cd /tmp/p; true"; "echo $(sh +c 'cd /tmp/a; mkdir' x)" ]);
  paths
    "in a list, not last"
    [ "/tmp/a"; "/tmp/p" ]
    (judged_argv "sh" [ "+c"; "cd /tmp/p; true"; "sh +c 'cd /tmp/a; mkdir' x; true" ]);
  paths
    "last in a list"
    [ "/tmp/a"; "/tmp/p" ]
    (judged_argv "sh" [ "+c"; "cd /tmp/p; true"; "true; sh +c 'cd /tmp/a; mkdir' x" ]);
  paths
    "in a pipeline, not last"
    [ "/tmp/a"; "/tmp/p" ]
    (judged_argv "sh" [ "+c"; "cd /tmp/p; true"; "sh +c 'cd /tmp/a; mkdir' x | cat" ]);
  paths
    "last in a pipeline"
    [ "/tmp/a"; "/tmp/p" ]
    (judged_argv "sh" [ "+c"; "cd /tmp/p; true"; "cat f | sh +c 'cd /tmp/a; mkdir' x" ]);
  (* The second sh runs a line the parser does not read, so its words are
     judged as texts of their own from /tmp/p. The sh in the last word is
     the sh that ran a line: it does not run [mkdir x] from /tmp/p. *)
  paths
    "behind a line the parser does not read"
    [ "/tmp/a"; "/tmp/p"; "x" ]
    (judged_argv "sh" [ "+c"; "cd /tmp/p; sh +c"; "eval x"; "sh +c 'cd /tmp/a; true' 'mkdir x'" ]);
  (* The same for the operand of such a line: a word whose text is not
     known cannot follow [;], so the operand is judged as a text of its
     own. Each reading of the first sh asks for /tmp/p and /tmp/a; only the
     one that runs an argument asks for x. *)
  paths
    "the operand of a line the parser does not read"
    [ "/tmp/a"; "/tmp/a"; "/tmp/p"; "/tmp/p"; "x" ]
    (judged_by {|sh +c 'cd /tmp/p; sh +c' "sh +c 'cd /tmp/a; true' 'mkdir x';" $(true)|});
  (* Both readings of the first sh open the script here, each with its own
     reading of the sh inside. *)
  paths
    "a script both readings open is read under each"
    [ "/tmp/p"; "/tmp/p/q"; "/tmp/p/q/x" ]
    (judged_argv "sh" [ "+c"; {|cd /tmp/p; sh -c 'sh +c "cd q; mkdir" x'|}; "w" ]);
  (* Calls side by side do not hold each other's names. What the first sh is
     taken for does not reach the second, which is read both ways again: its
     line asks for /tmp/a, and its arguments ask for /tmp/a and for y. *)
  let both_ways_again = [ "/tmp/a"; "/tmp/a"; "y" ] in
  paths
    "calls side by side in a list"
    both_ways_again
    (judged_by "sh +c 'true' x; sh +c 'cd /tmp/a; true' 'mkdir y'");
  paths
    "calls side by side in a pipeline"
    both_ways_again
    (judged_by "sh +c 'true' x | sh +c 'cd /tmp/a; true' 'mkdir y'")
;;

(* The first word behind the operand goes to the parser as the text says it:
   pieces joined, a pattern as a pattern, a substitution as a word whose text
   is not known. *)
let test_the_first_word_behind_an_operand () =
  let paths = Alcotest.(check (list string)) in
  paths
    "an operand written in two pieces is one line"
    [ "/etc/x"; "/tmp/a" ]
    (judged_by "ksh 'mkdir '/tmp/a /etc/x");
  paths "a pattern behind the operand is no literal path" [] (judged_by "ksh 'rm -rf' /etc/*");
  paths
    "as in the same line written as one text"
    (judged_by "ksh -c 'rm -rf /etc/*'")
    (judged_by "ksh 'rm -rf' /etc/*");
  paths
    "a substitution behind a command is an argument, and so are the words behind it"
    [ "/tmp/a"; "/tmp/b" ]
    (judged_by "ksh 'rm -rf /tmp/a' $(echo x) /tmp/b");
  paths
    "behind a separator it would name the program: the words behind it are no arguments of the command in front"
    [ "/tmp/ok" ]
    (judged_by "ksh 'cd /tmp/ok;' $(echo x) /tmp/new");
  paths
    "and each is judged as a text of its own"
    [ "/tmp/ok"; "/tmp/q" ]
    (judged_by "ksh 'cd /tmp/ok;' $(echo x) 'mkdir /tmp/q'")
;;

let test_long_argument_lists () =
  passes "bash build.sh and 1,000 files" "bash" ("build.sh" :: files 1_000);
  passes "ksh build.sh and 1,000 files" "ksh" ("build.sh" :: files 1_000);
  passes "bash build.sh and 200 two-letter words" "bash" ("build.sh" :: List.init 200 (fun _ -> "aa"));
  passes "bash 26 times and a script" "bash" (List.init 25 (fun _ -> "bash") @ [ "mkdir /tmp/x" ]);
  refused "bash 26 times and a script outside" "bash" (List.init 25 (fun _ -> "bash") @ [ "mkdir /etc/x" ]);
  passes "ksh 40 times and a script inside" "ksh" (List.init 39 (fun _ -> "ksh") @ [ "mkdir /tmp/x" ]);
  refused "ksh 40 times and a script outside" "ksh" (List.init 39 (fun _ -> "ksh") @ [ "mkdir /etc/x" ]);
  refused "a command string among 4,000 arguments" "bash" (("-k" :: "-c" :: List.init 4_000 (fun _ -> "note")) @ [ "mkdir /etc/x" ]);
  passes "a working directory that changes at every level" "ksh"
    (("cd /tmp/w; ksh" :: List.init 25 (fun i -> Printf.sprintf "cd d%d; ksh" i)) @ [ "mkdir x" ]);
  refused "an escape under a working directory that changed" "ksh"
    (List.init 26 (fun _ -> "cd /tmp; ksh") @ [ "rm ../etc/x" ])
;;

let shells_suite =
  [ Alcotest.test_case "a command string is judged behind any options" `Quick
      test_a_command_string_is_judged_behind_any_options
  ; Alcotest.test_case "ksh runs a first operand as a command line" `Quick
      test_ksh_runs_a_first_operand_as_a_command_line
  ; Alcotest.test_case "a command line is judged as the same text" `Quick
      test_a_command_line_is_judged_as_the_same_text
  ; Alcotest.test_case "a shell without a command string is read as ksh reads it" `Quick
      test_a_shell_without_a_command_string_is_read_as_ksh_reads_it
  ; Alcotest.test_case "a substitution is judged once, where it is written" `Quick
      test_a_substitution_is_judged_once_where_it_is_written
  ; Alcotest.test_case "an option outside the table is read both ways" `Quick
      test_an_option_outside_the_table_is_read_both_ways
  ; Alcotest.test_case "both readings along handed words" `Quick
      test_both_readings_along_handed_words
  ; Alcotest.test_case "a name is held inside the texts a reading opens" `Quick
      test_a_name_is_held_inside_the_texts_a_reading_opens
  ; Alcotest.test_case "the first word behind an operand" `Quick
      test_the_first_word_behind_an_operand
  ; Alcotest.test_case "long argument lists" `Quick test_long_argument_lists
  ]
;;

let two_stage_suite =
  [ judge_test "the arguments of one stage do not hide the next: ksh" ~expect_ok:false
      ("ksh /tmp/ok " ^ String.concat " " (List.init 120 (fun _ -> "/tmp/aaaaaaaa")) ^ " ; ksh rm /etc/x")
  ; judge_test "the arguments of one stage do not hide the next: bash" ~expect_ok:false
      ("bash /tmp/build.sh " ^ String.concat " " (files 120) ^ " ; ksh rm /etc/x")
  ; judge_test "a long argument does not hide the next stage" ~expect_ok:false
      ("ksh /tmp/ok " ^ String.make 70_000 'a' ^ " | ksh rm /etc/x")
  ; judge_test "a script file with many arguments, then a command inside" ~expect_ok:true
      ("bash /tmp/build.sh " ^ String.concat " " (files 120) ^ " ; mkdir /tmp/out")
  ]
;;

let scratch_suite =
  [ Alcotest.test_case
      "cd to a suite-created /tmp directory passes the existence half"
      `Quick
      (fun () ->
        with_tmp_scratch (fun root ->
            match Exec_policy.validate_shell_ir_paths ~extra_roots:[] (argv_ir "cd" [ root ]) with
            | Ok () -> ()
            | Error msg -> Alcotest.failf "cd %s must pass, got: %s" root msg))
  ; Alcotest.test_case
      "mkdir destination under a suite-created /tmp directory is named and allowed"
      `Quick
      (fun () ->
        with_tmp_scratch (fun root ->
            let target = Filename.concat root "wt" in
            match
              Exec_policy.validate_shell_ir_paths ~extra_roots:[] (argv_ir "mkdir" [ target ])
            with
            | Ok () -> ()
            | Error msg -> Alcotest.failf "mkdir %s must pass, got: %s" target msg))
  ]
;;

let () =
  Alcotest.run "keeper_tool_execute_script_paths"
    [ "destinations", suite
    ; "judge_operands", judge_suite
    ; "coupling", coupling_suite
    ; "shells", shells_suite
    ; "two stages", two_stage_suite
    ; "tmp scratch", scratch_suite
    ]
;;
