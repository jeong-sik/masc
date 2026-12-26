(** What the typed Execute arguments mean: which calls
    [Keeper_tool_execute_typed_input.of_json] accepts, and the process an
    accepted call becomes. *)

open Masc
module Execute_input = Keeper_tool_execute_typed_input

let argv_call argv : Yojson.Safe.t =
  `Assoc [ "argv", `List (List.map (fun token -> `String token) argv) ]
;;

let parse_json_exn json =
  match Execute_input.of_json json with
  | Ok input -> input
  | Error msg -> Alcotest.failf "of_json failed: %s" msg
;;

let parse_json_error json =
  match Execute_input.of_json json with
  | Ok _ -> Alcotest.fail "of_json unexpectedly succeeded"
  | Error msg -> msg
;;

(* The process an accepted call becomes, as the vector it runs. *)
let lowered call =
  match
    Execute_input.to_shell_ir
      ~sandbox:(Masc_exec.Sandbox_target.host ())
      ~cwd:"/tmp"
      (parse_json_exn call)
  with
  | Masc_exec.Shell_ir.Simple simple ->
    Masc_exec.Exec_program.to_string simple.Masc_exec.Shell_ir.bin
    :: List.map Masc_exec.Exec_dispatch.resolve_arg simple.Masc_exec.Shell_ir.args
  | Masc_exec.Shell_ir.Pipeline _ | Masc_exec.Shell_ir.Sequence _ ->
    Alcotest.fail "a call lowers to one process"
;;

let test_of_json_timeout_is_optional_and_preserved () =
  let without_timeout =
    parse_json_exn (`Assoc [ "argv", `List [ `String "sleep" ] ])
  in
  let with_timeout =
    parse_json_exn
      (`Assoc
        [ "argv", `List [ `String "sleep" ]; "timeout_sec", `Float 12.5
        ])
  in
  let timeout = function
    | { Execute_input.timeout_sec; _ } ->
      timeout_sec
  in
  Alcotest.(check (option (float 0.0)))
    "a caller who named no budget is recorded as having named none"
    None
    (timeout without_timeout);
  Alcotest.(check (option (float 0.0)))
    "explicit timeout is preserved"
    (Some 12.5)
    (timeout with_timeout)
;;

(* The parsed record above says what the caller wrote. This says what the call
   actually runs under: absence is resolved once, here, so nothing downstream
   is handed [None] and left to decide that it means forever. *)
let test_absent_timeout_resolves_to_the_default () =
  let without_timeout =
    parse_json_exn (`Assoc [ "argv", `List [ `String "sleep" ] ])
  in
  let with_timeout =
    parse_json_exn
      (`Assoc [ "argv", `List [ `String "sleep" ]; "timeout_sec", `Float 12.5 ])
  in
  Alcotest.(check (float 0.0))
    "an unnamed budget becomes the default rather than forever"
    Keeper_tool_execute_input.default_timeout_sec
    (Keeper_tool_execute_input.typed_input_timeout_sec without_timeout);
  Alcotest.(check (float 0.0))
    "a named budget is what runs"
    12.5
    (Keeper_tool_execute_input.typed_input_timeout_sec with_timeout);
  Alcotest.(check bool)
    "the default sits inside the range callers already ask for"
    true
    (Keeper_tool_execute_input.default_timeout_sec > 0.
     && Keeper_tool_execute_input.default_timeout_sec <= 900.);
  (* A run stopped at 600s exits 124, which Process_eio documents as
     indistinguishable from a program that exits 124 by itself. The result can
     only say which limit stopped it if the number arrives with its source. *)
  Alcotest.(check bool)
    "an unnamed budget is marked as one the caller did not choose"
    true
    (match Keeper_tool_execute_input.typed_input_timeout_budget without_timeout with
     | Keeper_tool_execute_input.Default seconds ->
       Float.equal seconds Keeper_tool_execute_input.default_timeout_sec
     | Keeper_tool_execute_input.Named_by_caller _ -> false);
  Alcotest.(check bool)
    "a named budget is marked as the caller's own"
    true
    (match Keeper_tool_execute_input.typed_input_timeout_budget with_timeout with
     | Keeper_tool_execute_input.Named_by_caller seconds -> Float.equal seconds 12.5
     | Keeper_tool_execute_input.Default _ -> false)
;;

let test_of_json_rejects_invalid_explicit_timeout () =
  List.iter
    (fun timeout ->
      let message =
        parse_json_error
          (`Assoc
            [ "argv", `List [ `String "sleep" ]; "timeout_sec", timeout
            ])
      in
      Alcotest.(check bool)
        "invalid timeout is rejected explicitly"
        true
        (String_util.contains_substring_ci
           message
           "finite and greater than zero"))
    [ `Float 0.0; `Float (-1.0) ]
;;

(* [run_in_background] is read in one place. A caller who left it out has
   named the schema's default, and anything that is not a boolean is refused
   with the field's name. *)
let test_of_json_run_in_background_is_a_boolean_defaulting_to_false () =
  let argv = `List [ `String "sleep" ] in
  let background fields =
    (parse_json_exn (`Assoc (("argv", argv) :: fields))).Execute_input.background
  in
  Alcotest.(check bool) "omitted is the foreground" false (background []);
  Alcotest.(check bool)
    "false is the foreground"
    false
    (background [ "run_in_background", `Bool false ]);
  Alcotest.(check bool)
    "true is the background"
    true
    (background [ "run_in_background", `Bool true ]);
  Alcotest.(check bool)
    "requests_background reads the same field"
    true
    (Execute_input.requests_background
       (`Assoc [ "argv", argv; "run_in_background", `Bool true ]));
  let message =
    parse_json_error
      (`Assoc [ "argv", argv; "run_in_background", `String "yes" ])
  in
  Alcotest.(check bool)
    "a string is refused with the field's name"
    true
    (String_util.contains_substring_ci message "run_in_background must be boolean");
  Alcotest.(check bool)
    "arguments of_json refuses are not a background request"
    false
    (Execute_input.requests_background
       (`Assoc [ "argv", argv; "run_in_background", `String "yes" ]))
;;

(* [endpoint] names where one call runs. The parser owns its shape only: a
   name, or nothing. A blank name is refused rather than read as "the Keeper's
   own", which would run the command somewhere the caller did not say. *)
let test_endpoint_is_a_name_or_absent () =
  let argv = `List [ `String "uname" ] in
  let endpoint fields =
    (parse_json_exn (`Assoc (("argv", argv) :: fields))).Execute_input.endpoint
  in
  Alcotest.(check (option string)) "omitted is the Keeper's own" None (endpoint []);
  Alcotest.(check (option string))
    "null is the Keeper's own"
    None
    (endpoint [ "endpoint", `Null ]);
  Alcotest.(check (option string))
    "a name is carried trimmed"
    (Some "mac-builder")
    (endpoint [ "endpoint", `String " mac-builder " ]);
  let blank = parse_json_error (`Assoc [ "argv", argv; "endpoint", `String "  " ]) in
  Alcotest.(check bool)
    "a blank name is refused with the field's name"
    true
    (String_util.contains_substring_ci blank "$.endpoint must name an endpoint");
  let number = parse_json_error (`Assoc [ "argv", argv; "endpoint", `Int 3 ]) in
  Alcotest.(check bool)
    "a number is refused with the field's name"
    true
    (String_util.contains_substring_ci number "endpoint");
  (* The dispatcher reads this field before it parses the rest, so the two
     readers have to agree, and the early one must not refuse what only the
     full parser can judge. *)
  let early json =
    match Execute_input.requested_endpoint json with
    | Ok endpoint -> endpoint
    | Error message -> Alcotest.failf "requested_endpoint failed: %s" message
  in
  Alcotest.(check (option string))
    "requested_endpoint reads the same field"
    (Some "mac-builder")
    (early (`Assoc [ "argv", argv; "endpoint", `String " mac-builder " ]));
  Alcotest.(check (option string))
    "requested_endpoint leaves an unknown field to of_json"
    None
    (early (`Assoc [ "cmd", `String "uname" ]));
  Alcotest.(check bool)
    "requested_endpoint refuses a blank name"
    true
    (Result.is_error
       (Execute_input.requested_endpoint
          (`Assoc [ "argv", argv; "endpoint", `String "" ])))
;;

(* [stdin_result] names a stored result by its hash. The parser owns the form
   only: a marker, a prefixed hash or a cut one is refused with the field's
   name instead of reaching the store as an id nothing has. *)
let test_stdin_result_is_a_sha256_or_absent () =
  let argv = `List [ `String "wc" ] in
  let sha256 = String.make 64 'a' in
  let stdin_result fields =
    (parse_json_exn (`Assoc (("argv", argv) :: fields))).Execute_input.stdin_result
    |> Option.map Agent_core_sha256.to_hex
  in
  Alcotest.(check (option string)) "omitted is an empty input" None (stdin_result []);
  Alcotest.(check (option string))
    "null is an empty input"
    None
    (stdin_result [ "stdin_result", `Null ]);
  Alcotest.(check (option string))
    "a sha256 is carried as written"
    (Some sha256)
    (stdin_result [ "stdin_result", `String sha256 ]);
  List.iter
    (fun value ->
      let message = parse_json_error (`Assoc [ "argv", argv; "stdin_result", value ]) in
      Alcotest.(check bool)
        (Yojson.Safe.to_string value ^ " is refused with the field's name")
        true
        (String_util.contains_substring_ci message "$.stdin_result must be"))
    [ `String ""
    ; `String ("sha256:" ^ sha256)
    ; `String (String.sub sha256 0 12)
    ; `String (String.uppercase_ascii sha256)
    ; `Int 3
    ]
;;

(* [cwd] is read before the rest of the arguments, by the folder resolver. What
   it cannot take as a path is refused there, instead of running the command in
   the Keeper's root. *)
let test_cwd_is_a_path_or_absent () =
  let cwd fields =
    Execute_input.requested_cwd (`Assoc (("argv", `List [ `String "ls" ]) :: fields))
  in
  Alcotest.(check (result (option string) string)) "omitted" (Ok None) (cwd []);
  Alcotest.(check (result (option string) string))
    "null is omitted"
    (Ok None)
    (cwd [ "cwd", `Null ]);
  Alcotest.(check (result (option string) string))
    "carried as written"
    (Ok (Some " src "))
    (cwd [ "cwd", `String " src " ]);
  List.iter
    (fun value ->
      Alcotest.(check bool)
        (Yojson.Safe.to_string value ^ " is no path")
        true
        (Result.is_error (cwd [ "cwd", value ])))
    [ `Int 5; `List [ `String "/tmp" ]; `String "/tmp\000/elsewhere" ]
;;

let test_of_json_rejects_retired_executable_field () =
  let msg =
    parse_json_error
      (`Assoc
        [ "executable", `String "cat"
        ; "argv", `List [ `String "cat"; `String "README.md" ]
        ])
  in
  Alcotest.(check bool)
    "retired duplicate command field is explicit"
    true
    (String_util.contains_substring_ci msg "$.executable is not a supported")
;;

let test_of_json_rejects_argv_and_command () =
  let msg =
    parse_json_error
      (`Assoc
          [ "argv", `List [ `String "echo"; `String "hello" ]
          ; "command", `String "echo hello"
          ])
  in
  Alcotest.(check bool)
    "error names both forms"
    true
    (String_util.contains_substring_ci msg "one form")
;;

let test_command_goes_to_a_shell_whole () =
  (* 83% of the shell escapes measured over 2026-08-21..23 used a logic
     operator. The shell the line runs in is what reads it, so nothing here
     takes the line apart. *)
  List.iter
    (fun line ->
       Alcotest.(check (list string))
         (Printf.sprintf "%S goes to sh whole" line)
         [ "sh"; "-c"; line ]
         (lowered (`Assoc [ "command", `String line ])))
    [ "cat a.txt | wc -l"
    ; "test -w /tmp && echo ok"
    ; "grep x f || echo none"
    ; "a; b"
    ; "ls docs 2>/dev/null; echo done"
    ];
  Alcotest.(check (list string))
    "the caller names another shell"
    [ "bash"; "-c"; "ls *.ml && echo $(pwd)" ]
    (lowered
       (`Assoc
         [ "command", `String "ls *.ml && echo $(pwd)"; "shell", `String "bash" ]))
;;

(* Every token of an argv is literal execve data, whether or not it looks like
   shell syntax, and the call runs the vector the caller wrote. *)
let test_argv_runs_as_written () =
  let body =
    "Replace self-shadowing `match sandbox_root with | Some _ -> sandbox_root \
     | ...` with `Option.first_some sandbox_root ctx.sandbox_root`.\n\
     \n\
     No behavioral change. Single commit."
  in
  List.iter
    (fun argv ->
       Alcotest.(check (list string))
         (String.concat " " argv)
         argv
         (lowered (argv_call argv)))
    ([ [ "pwd" ]
     ; [ "ls"; "-la" ]
     ; [ "cat"; "README.md" ]
     ; [ "rg"; "pattern"; "lib/" ]
     ; [ "git"; "log"; "--oneline"; "-5" ]
     ; [ "grep"; "-rn"; "try_acquire"; "repos/masc/lib"; "--include=*.ml" ]
       (* any program: what it may do is the Gate's question *)
     ; [ "unknown_cmd"; "foo" ]
       (* a name that merely holds the letters of [cd] *)
     ; [ "cdparanoia"; "--version" ]
       (* the first argument may equal the program *)
     ; [ "cat"; "cat"; "README.md" ]
     ; [ "git"; "git"; "status" ]
     ; [ "echo"; "echo" ]
     ; [ " ls "; "-la" ]
     ; [ "echo"; "foo|bar" ]
     ; [ "tail"; "-n"; "200"; "/tmp/keeper.log"; "|"; "head"; "-80" ]
     ; [ "tail"; "-f"; "/tmp/keeper.log"; "|&"; "head"; "-80" ]
     ; [ "gh"; "pr"; "create"; "--body"; body ]
       (* #39692: an argv-shaped shell keeps every token. Rebuilding it as
          [shell; "-c"; script] from the recognised costume dropped the options
          before [-c], the positional arguments after the script, and the
          program's directory, so [sh -n -c S] ran S instead of only checking
          it. *)
     ; [ "sh"; "-n"; "-c"; "printf MASC_NOEXEC_PROBE" ]
     ; [ "bash"; "-ec"; "echo hi" ]
     ; [ "sh"; "-c"; "echo $0 $1"; "zero"; "one" ]
     ; [ "/bin/sh"; "-c"; "echo hi" ]
     ]
     (* A costume is not taken apart, whatever the IR could make of the text:
        the caller asked for a shell. [$HOME] would be answered from this
        process's environment here and from the child's filtered one there. *)
     @ List.map
         (fun script -> [ "sh"; "-c"; script ])
         [ "echo hi"
         ; "false; echo hi"
         ; "cat $(echo foo)"
         ; "cat `echo foo`"
         ; "cat <<'EOF'\nx\nEOF"
         ; "echo $HOME"
         ; "echo ${HOME}"
         ]
     @ List.map
         (fun token -> [ "find"; "."; "-name"; token ])
         [ "*.ml"
         ; "$HOME"
         ; ";abc"
         ; "|abc"
         ; "a>b"
         ; "a<b"
         ; "a&b"
         ; "X>foo"
         ; "&"
         ; "foo\nbar"
         ; "foo\rbar"
         ; "2>/dev/null"
         ; ">"
         ; ">>"
         ; "2>"
         ; "2>&1"
         ; ">&2"
         ; "<"
         ; "0<"
         ; "<&0"
         ; "&1"
         ; ">>/tmp/out"
         ; ">./relative.log"
         ])
;;

(* A call that no process can start from is refused, and so is [cd]: run as a
   program it changes the directory of a child that exits at once, so the call
   reported success with no output. An absolute path to it is the same program.
   The refusal names what in the call is wrong. *)
let test_a_refusal_names_what_is_wrong () =
  List.iter
    (fun (call, named) ->
       let message = parse_json_error call in
       Alcotest.(check bool)
         (Printf.sprintf "%S is named in: %s" named message)
         true
         (String_util.contains_substring message named))
    [ argv_call [], "argv is empty"
    ; argv_call [ ""; "ls"; "-la" ], "argv[0]"
    ; argv_call [ "echo"; "foo\000bar" ], "argv[1]"
    ; `Assoc [ "command", `String "find . -delete\000" ], "command contains NUL"
    ; argv_call [ "cd"; "/tmp"; "&&"; "git"; "log" ], "cd /tmp && git log"
    ; argv_call [ "/usr/bin/cd"; "/tmp" ], "/usr/bin/cd /tmp"
    ]
;;

(* An unknown shell is a program name, so the closed list is the answer. *)
let test_an_unknown_shell_is_refused () =
  match
    Execute_input.of_json
      (`Assoc [ "command", `String "true"; "shell", `String "python3" ])
  with
  | Ok _ -> Alcotest.fail "python3 is not a shell this tool runs"
  | Error message ->
    Alcotest.(check bool)
      "the message names what is allowed"
      true
      (Astring.String.is_infix ~affix:"sh, bash, zsh, dash, ksh" message);
    (* The Gate reads [command] as a script that a shell runs, so a shell name
       behind a directory would run whatever file sits there on that text. *)
    (match
       Execute_input.of_json
         (`Assoc [ "command", `String "true"; "shell", `String "/tmp/bash" ])
     with
     | Ok _ -> Alcotest.fail "a shell is named without a directory"
     | Error _ -> ())
;;

let test_the_process_starts_in_the_resolved_folder () =
  match
    Execute_input.to_shell_ir
      ~sandbox:(Masc_exec.Sandbox_target.host ())
      ~cwd:"/tmp"
      (parse_json_exn (`Assoc [ "command", `String "ls"; "cwd", `String "src" ]))
  with
  | Masc_exec.Shell_ir.Simple { cwd; _ } ->
    Alcotest.(check (option string)) "the folder of the process" (Some "/tmp")
      (Option.map Masc_exec.Path_scope.raw cwd)
  | Masc_exec.Shell_ir.Pipeline _ | Masc_exec.Shell_ir.Sequence _ ->
    Alcotest.fail "a call lowers to one process"
;;

(* [$( )] is inside the subset now, so the judge classifies the script
   Representable rather than naming a refusal. *)
let test_a_substitution_is_representable () =
  match
    Execute_input.hidden_script_findings
      ~sandbox:(Masc_exec.Sandbox_target.host ())
      (parse_json_exn (`Assoc [ "command", `String "cat $(echo foo)" ]))
  with
  | [ (_, Keeper_tooling.Shell_costume.Representable) ] -> ()
  | findings ->
    Alcotest.failf
      "a substitution classifies representable; got %d finding(s)"
      (List.length findings)
;;

(* The sentence a caller acts on names the construct their script contains.

   a live keeper sent this on 2026-08-30 and was told the script "uses a redirection,
   which this tool does not run. use the stdin field". Every redirect in it is
   one the subset takes; the [$?] is what the lexer stopped on. The script runs
   now, so nobody is sent to rewrite four working redirects — but the advice
   that rides back still has to name the expansion rather than the redirect. *)
let test_the_advice_names_the_construct_the_script_contains () =
  let script =
    "echo cmd=build > ev.txt && git rev-parse HEAD >> ev.txt 2>&1; dune build \
     >> ev.txt 2>&1; echo exit=$? >> ev.txt"
  in
  let input = parse_json_exn (`Assoc [ "command", `String script ]) in
  match
    Execute_input.hidden_script_findings
      ~sandbox:(Masc_exec.Sandbox_target.host ())
      input
  with
  | [ (_, Keeper_tooling.Shell_costume.Outside_the_subset (Masc_exec_command_gate.Shell_command_gate.Unsupported_construct `Redirect)) ] ->
    Alcotest.fail
      "the redirects in this script are all ones the subset takes; naming one \
       sends the caller to rewrite working code"
  | [ (_, Keeper_tooling.Shell_costume.Outside_the_subset (Masc_exec_command_gate.Shell_command_gate.Unsupported_construct `Param_expansion)) ] ->
    let msg =
      Keeper_tooling.Subset_rewrite.to_string
        (Keeper_tooling.Subset_rewrite.of_reason
           (Masc_exec_command_gate.Shell_command_gate.Unsupported_construct
              `Param_expansion))
    in
    Alcotest.(check bool)
      (Printf.sprintf "does not send an expansion to the stdin field: %S" msg)
      false
      (String_util.contains_substring_ci msg "stdin")
  | findings ->
    Alcotest.failf
      "expected the expansion to be named; got %d finding(s)"
      (List.length findings)
;;

let test_command_and_argv_together_are_refused () =
  let msg =
    parse_json_error
      (`Assoc
        [ "command", `String "ls"
        ; "argv", `List [ `String "ls" ]
        ])
  in
  Alcotest.(check bool)
    "one call names one form"
    true
    (String_util.contains_substring_ci msg "one form")
;;

(* The shell form is [command]. A call that still says [script] is refused
   like any other unknown field, and the refusal lists [command]. *)
let test_of_json_refuses_the_script_field () =
  let msg = parse_json_error (`Assoc [ "script", `String "ls" ]) in
  Alcotest.(check bool)
    "script is not a field"
    true
    (String_util.contains_substring_ci msg "$.script is not a supported");
  Alcotest.(check bool)
    "the refusal names the shell form"
    true
    (String_util.contains_substring_ci msg "command")
;;

let test_of_json_rejects_cmd_string_only () =
  let msg =
    parse_json_error (`Assoc [ "cmd", `String "rg pattern lib/" ])
  in
  (* [cmd] is not a field. The refusal lists the accepted fields, and the
     shell form among them is [command]. *)
  Alcotest.(check bool)
    "the refusal names the field that does exist"
    true
    (String_util.contains_substring_ci msg "command")
;;

let test_of_json_rejects_cmd_string_with_argv () =
  let msg =
    parse_json_error
      (`Assoc
        [ "cmd", `String "rg pattern lib/"
        ; "argv", `List [ `String "rg"; `String "pattern"; `String "lib/" ]
        ])
  in
  (* [cmd] is not a field. The refusal lists the accepted fields, and the
     shell form among them is [command]. *)
  Alcotest.(check bool)
    "the refusal names the field that does exist"
    true
    (String_util.contains_substring_ci msg "command")
;;

let test_of_json_rejects_non_string_argv () =
  let msg =
    parse_json_error
      (`Assoc
          [ "argv", `List [ `String "echo"; `Int 1 ] ])
  in
  Alcotest.(check bool)
    "error mentions argv[1]"
    true
    (String_util.contains_substring_ci msg "$.argv[1]")
;;

let test_of_json_rejects_stages_alias () =
  let msg =
    parse_json_error
      (`Assoc [ "stages", `List [ `Assoc [ "argv", `List [] ] ] ])
  in
  Alcotest.(check bool)
    "error rejects stages field"
    true
    (String_util.contains_substring_ci msg "$.stages is not a supported typed Execute field")
;;

(* A script inside argv is counted as
   nothing at all on this path, and these pin that it is now counted. *)
let host = Masc_exec.Sandbox_target.host ()

let findings_of json =
  List.map
    (fun (shell, finding) ->
       shell, Keeper_tooling.Shell_costume.finding_tag finding)
    (Execute_input.hidden_script_findings ~sandbox:host (parse_json_exn json))
;;

let test_hidden_script_findings_sees_the_costume () =
  match
    findings_of
      (`Assoc
          [ "argv", `List [ `String "sh"; `String "-c"; `String "ls {a,b}.txt" ] ])
  with
  | [ ("sh", "glob_brace") ] -> ()
  | other ->
    Alcotest.failf
      "expected one sh/glob_brace finding, got [%s]"
      (String.concat "; " (List.map (fun (s, f) -> s ^ "/" ^ f) other))
;;

let test_hidden_script_findings_reads_the_argv_costume () =
  (* A shell hidden in argv is what this finds; a line the caller means as a
     line is written as a script and judged there. *)
  match
    findings_of
      (`Assoc
          [ ( "argv"
            , `List [ `String "bash"; `String "-c"; `String "sleep 5 &" ] )
          ])
  with
  | [ ("bash", "background") ] -> ()
  | other ->
    Alcotest.failf
      "expected one bash/background finding, got [%s]"
      (String.concat "; " (List.map (fun (s, f) -> s ^ "/" ^ f) other))
;;

let test_hidden_script_findings_ignores_what_hides_nothing () =
  (* An ordinary program is not a costume. *)
  Alcotest.(check int)
    "plain argv"
    0
    (List.length (findings_of (`Assoc [ "argv", `List [ `String "rg"; `String "x" ] ])))
;;

(* A script source used to yield
   nothing here, on the grounds that it had already crossed the gate. It no
   longer crosses one — it goes to a shell — so this is the only place its
   construct gets named, and the advice that rides back is the whole of what
   the judge is for. *)
let test_hidden_script_findings_judges_the_command_field () =
  Alcotest.(check (list (pair string string)))
    "the command field is judged, and the construct is named"
    [ "sh", "glob_brace" ]
    (findings_of (`Assoc [ "command", `String "ls {a,b}.txt" ]))
;;

(* The tap hands back the typed finding, because a caller that wants to tell
   the writer what to do needs the reason and not its name.

   The script is a substitution in program position. [cat $(echo foo)] used to
   serve here and no longer does: the $( ) series parses a substituted
   *argument* into [Shell_ir.Subst], so that script is now representable and
   this case read "got 1" while the count was never the problem. A substituted
   program name is the arm bash.ml documents as staying refused, so it is the
   one that does not move under the same series. *)
let test_a_finding_carries_its_rewrite () =
  let module Costume = Keeper_tooling.Shell_costume in
  let module Rewrite = Keeper_tooling.Subset_rewrite in
  match
    Execute_input.hidden_script_findings
      ~sandbox:host
      (parse_json_exn
         (`Assoc
             (* `$( )` used to sit outside the subset and carried this test.
                It is representable now (RFC shell-ir typed command
                substitution), so the case moved to a construct the IR still
                has no node for. *)
             [ "argv"
             , `List [ `String "sh"; `String "-c"; `String "cat <(echo foo)" ]
             ]))
  with
  | [ (_, Costume.Outside_the_subset reason) ] ->
    let advice = Rewrite.to_string (Rewrite.of_reason reason) in
    Alcotest.(check bool)
      ("the advice is produced -- got: " ^ advice)
      true
      (String.length advice > 0)
  | other ->
    (* Naming the findings, not counting them: "got 1" was the whole message
       when `$( )` moved inside the subset, and it does not say which of the
       four this became. *)
    let name = function
      | Costume.Representable -> "representable"
      | Costume.Refused_by_policy reason -> "refused_by_policy: " ^ reason
      | Costume.Outside_the_subset _ -> "outside_the_subset"
      | Costume.Unparsable _ -> "unparsable"
    in
    Alcotest.failf
      "expected one outside-the-subset finding, got [%s]"
      (String.concat "; " (List.map (fun (_, finding) -> name finding) other))
;;

let test_a_representable_costume_has_nothing_to_say () =
  let module Costume = Keeper_tooling.Shell_costume in
  match
    Execute_input.hidden_script_findings
      ~sandbox:host
      (parse_json_exn
         (`Assoc [ "argv", `List [ `String "sh"; `String "-c"; `String "echo hi" ] ]))
  with
  | [ (_, Costume.Representable) ] -> ()
  | _ -> Alcotest.fail "a representable costume has no rewrite to offer"
;;

let test_execute_intent_is_typed_and_defaults_to_auto () =
  let parse fields = parse_json_exn (`Assoc (("argv", `List [ `String "ls" ]) :: fields)) in
  Alcotest.(check bool) "default is Auto" true ((parse []).intent = Execute_input.Auto);
  Alcotest.(check bool) "effect request survives parsing" true
    ((parse [ "intent", `String "request_effect" ]).intent = Execute_input.Request_effect);
  Alcotest.(check bool) "unknown intent is refused" true
    (Result.is_error (Execute_input.of_json
      (`Assoc [ "argv", `List [ `String "ls" ]; "intent", `String "allow" ])))
;;

let suite =
  ( "typed tool_execute argv schema",
      [ Alcotest.test_case "of_json_timeout_is_optional_and_preserved" `Quick test_of_json_timeout_is_optional_and_preserved
      ; Alcotest.test_case "absent_timeout_resolves_to_the_default" `Quick test_absent_timeout_resolves_to_the_default
      ; Alcotest.test_case "of_json_rejects_invalid_explicit_timeout" `Quick test_of_json_rejects_invalid_explicit_timeout
      ; Alcotest.test_case "of_json_run_in_background_is_a_boolean_defaulting_to_false" `Quick test_of_json_run_in_background_is_a_boolean_defaulting_to_false
      ; Alcotest.test_case "of_json_endpoint_is_a_name_or_absent" `Quick test_endpoint_is_a_name_or_absent
      ; Alcotest.test_case "of_json_stdin_result_is_a_sha256_or_absent" `Quick test_stdin_result_is_a_sha256_or_absent
      ; Alcotest.test_case "cwd_is_a_path_or_absent" `Quick test_cwd_is_a_path_or_absent
      ; Alcotest.test_case "of_json_rejects_retired_executable_field" `Quick test_of_json_rejects_retired_executable_field
      ; Alcotest.test_case "of_json_rejects_argv_and_command" `Quick test_of_json_rejects_argv_and_command
      ; Alcotest.test_case "command_goes_to_a_shell_whole" `Quick test_command_goes_to_a_shell_whole
      ; Alcotest.test_case "argv_runs_as_written" `Quick test_argv_runs_as_written
      ; Alcotest.test_case "a_refusal_names_what_is_wrong" `Quick test_a_refusal_names_what_is_wrong
      ; Alcotest.test_case "an_unknown_shell_is_refused" `Quick test_an_unknown_shell_is_refused
      ; Alcotest.test_case "the_process_starts_in_the_resolved_folder" `Quick test_the_process_starts_in_the_resolved_folder
      ; Alcotest.test_case "a_substitution_is_representable" `Quick test_a_substitution_is_representable
      ; Alcotest.test_case "the_advice_names_the_construct_the_script_contains" `Quick test_the_advice_names_the_construct_the_script_contains
      ; Alcotest.test_case "command_and_argv_together_are_refused" `Quick test_command_and_argv_together_are_refused
      ; Alcotest.test_case "of_json_rejects_cmd_string_only" `Quick test_of_json_rejects_cmd_string_only
      ; Alcotest.test_case "of_json_refuses_the_script_field" `Quick test_of_json_refuses_the_script_field
      ; Alcotest.test_case "of_json_rejects_cmd_string_with_argv" `Quick test_of_json_rejects_cmd_string_with_argv
      ; Alcotest.test_case "of_json_rejects_non_string_argv" `Quick test_of_json_rejects_non_string_argv
      ; Alcotest.test_case "of_json_rejects_stages_alias" `Quick test_of_json_rejects_stages_alias
      ; Alcotest.test_case "hidden_script_findings sees the costume" `Quick test_hidden_script_findings_sees_the_costume
      ; Alcotest.test_case "hidden_script_findings reads the argv costume" `Quick test_hidden_script_findings_reads_the_argv_costume
      ; Alcotest.test_case "hidden_script_findings ignores what hides nothing" `Quick test_hidden_script_findings_ignores_what_hides_nothing
      ; Alcotest.test_case "hidden_script_findings_judges_the_command_field" `Quick test_hidden_script_findings_judges_the_command_field
      ; Alcotest.test_case "a finding carries its rewrite" `Quick test_a_finding_carries_its_rewrite
      ; Alcotest.test_case "a representable costume has nothing to say" `Quick test_a_representable_costume_has_nothing_to_say
      ] )
;;

let () = Alcotest.run "Keeper_tool_execute_typed_input typed"
  [ suite; "intent", [ Alcotest.test_case "explicit intent never means permission" `Quick
      test_execute_intent_is_typed_and_defaults_to_auto ] ]
