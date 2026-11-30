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
  ; coupling_test "-oc A B: both arguments are judged, whichever the shell runs"
      ~expect_ok:false
      (argv_ir "ksh" [ "-oc"; "cd /tmp && rm ../etc/passwd"; "echo hi" ])
  ; coupling_test "a shell name behind a directory is still looked inside"
      ~expect_ok:false
      (argv_ir "/bin/sh" [ "-c"; "cd /tmp && rm ../etc/passwd" ])
  ; coupling_test "a shell running a script file with plain arguments passes"
      ~expect_ok:true
      (argv_ir "bash" [ "build.sh"; "--check"; "release notes" ])
  ]
;;

(* An unread shell lists every text it may run from its arguments. When an
   argument is a shell again, its command line opens the texts behind it, and
   those are texts the enclosing shell listed already. *)
let counting_judge calls ~requires_existing_dir path =
  incr calls;
  fake_judge ~allowed_prefix:"/tmp/" ~requires_existing_dir path
;;

let unread_shell_suite =
  let shells = List.init 40 (fun _ -> "bash") in
  let judge_argv ?(judge = fake_judge ~allowed_prefix:"/tmp/") bin args =
    Execute_script_paths.judge_operands ~judge ~limit:8 (argv_ir bin args)
  in
  [ Alcotest.test_case
      "a text behind repeated shell names is judged once for each depth it is reached at"
      `Quick
      (fun () ->
        let calls = ref 0 in
        match judge_argv ~judge:(counting_judge calls) "bash" (shells @ [ "mkdir /tmp/x" ]) with
        | Error detail -> Alcotest.failf "expected Ok, got Error %s" detail
        | Ok () ->
          Alcotest.(check bool)
            (Printf.sprintf "%d judgments of the one destination" !calls)
            true
            (!calls >= 1 && !calls <= Execute_script_paths.max_nested_script_depth))
  ; Alcotest.test_case
      "a destination behind repeated shell names is still refused"
      `Quick
      (fun () ->
        match judge_argv "bash" (shells @ [ "mkdir /etc/x" ]) with
        | Error _ -> ()
        | Ok () -> Alcotest.fail "mkdir /etc/x must be refused")
  ; Alcotest.test_case
      "command lines past the budget are refused for ksh"
      `Quick
      (fun () ->
        (* [ksh /tmp/rm /tmp/a /tmp/rm /tmp/a ...]: read as a command line,
           every [/tmp/rm] names all the words behind it as destinations. *)
        let args = List.concat (List.init 2_000 (fun _ -> [ "/tmp/rm"; "/tmp/a" ])) in
        let calls = ref 0 in
        (match judge_argv ~judge:(counting_judge calls) "ksh" args with
         | Error detail ->
           Alcotest.(check string) "refused for the budget, not a destination" "Shell command lines exceed the path validation budget" detail
         | Ok () -> Alcotest.fail "ksh command lines past the budget must be refused");
        (* A destination is a quoted word of an opened line, four bytes or
           more of it. The line that crosses the budget is opened whole. *)
        let longest_line =
          String.length (String.concat " " (List.map Filename.quote args))
        in
        Alcotest.(check bool)
          (Printf.sprintf "%d judgments" !calls)
          true
          (!calls >= 1
           && !calls <= (Execute_script_paths.command_line_budget + longest_line) / 4))
  ; Alcotest.test_case
      "a command string is judged when the lines fit the budget"
      `Quick
      (fun () ->
        (* No line of these names a destination: [note] is no program this
           pass knows. The last argument is refused as a command string. *)
        let args = List.init 20 (fun _ -> "note") in
        Alcotest.(check bool)
          "the lines alone pass"
          true
          (Result.is_ok (judge_argv "ksh" (args @ [ "mkdir /tmp/x" ])));
        match judge_argv "ksh" (args @ [ "mkdir /etc/x" ]) with
        | Error _ -> ()
        | Ok () -> Alcotest.fail "mkdir /etc/x must be refused")
  ; Alcotest.test_case
      "command lines past the budget are refused before the last command string"
      `Quick
      (fun () ->
        (* The same long list as the previous case: the appended lines
           exhaust the budget, so the call is refused for the budget even
           though the last argument alone names no bad destination. *)
        let args = List.init 4_000 (fun _ -> "note") in
        match judge_argv "ksh" (args @ [ "mkdir /tmp/x" ]) with
        | Error detail ->
          Alcotest.(check string) "refused for the budget" "Shell command lines exceed the path validation budget" detail
        | Ok () -> Alcotest.fail "ksh command lines past the budget must be refused")
  ; Alcotest.test_case
      "bash with many script arguments is not refused for budget"
      `Quick
      (fun () ->
        (* A bare bash exits at a first operand, so it builds no command
           lines: an ordinary script call with many arguments must pass. *)
        let files = List.init 100 (fun i -> Printf.sprintf "/tmp/src/mod_%03d.ml" (i + 1)) in
        (match judge_argv "bash" ([ "build.sh" ] @ files) with
        | Ok () -> ()
        | Error detail -> Alcotest.failf "expected Ok, got Error %s" detail);
        let words = List.init 200 (fun _ -> "aa") in
        match judge_argv "bash" ([ "build.sh" ] @ words) with
        | Ok () -> ()
        | Error detail -> Alcotest.failf "expected Ok, got Error %s" detail)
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
    ; "unread shells", unread_shell_suite
    ; "tmp scratch", scratch_suite
    ]
;;
