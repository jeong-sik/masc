(** Explicit Shell IR path-scope contract.

    [Exec_policy] validates typed [cwd] and redirect targets. Positional argv
    remains opaque application data: command names, flags, and token shapes do
    not create an inferred filesystem authorization boundary.

    What is judged is where a path leads. Whether anything is there is not
    asked. *)

let rec rm_rf path =
  match Unix.lstat path with
  | exception Unix.Unix_error _ -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    (match Sys.readdir path with
     | entries -> Array.iter (fun e -> rm_rf (Filename.concat path e)) entries
     | exception Sys_error _ -> ());
    (try Unix.rmdir path with Unix.Unix_error _ -> ())
  | { Unix.st_kind =
        Unix.S_LNK | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } ->
    (try Unix.unlink path with Unix.Unix_error _ -> ())
;;

let with_temp_tree f =
  let root = Filename.temp_dir "masc_shell_ir_paths" "" in
  Fun.protect ~finally:(fun () -> rm_rf root) (fun () -> f root)
;;

let lit = Masc_exec.Shell_ir.argv_word

let shell_ir ?cwd ?(redirects = []) args =
  let cwd =
    Option.map (fun raw -> Masc_exec.Path_scope.of_raw raw) cwd
  in
  let bin =
    match Masc_exec.Exec_program.of_string "cat" with
    | Ok bin -> bin
    | Error _ -> Alcotest.fail "literal cat executable must be non-empty"
  in
  Masc_exec.Shell_ir.Simple
    { bin
    ; args = List.map lit args
    ; env = []
    ; cwd
    ; redirects
    ; sandbox = Masc_exec.Sandbox_target.host ()
    }
;;

let test_positional_argv_is_not_inferred_as_path () =
  with_temp_tree (fun workdir ->
    let ir = shell_ir [ "/etc/passwd"; "../../opaque-token" ] in
    Alcotest.(check bool)
      "argv is opaque to exec policy"
      true
      (Result.is_ok (Exec_policy.validate_shell_ir_paths ~extra_roots:[] ~workdir ir)))
;;

let test_explicit_cwd_outside_workdir_is_rejected () =
  with_temp_tree (fun workdir ->
    let ir = shell_ir ~cwd:"/etc" [] in
    Alcotest.(check bool)
      "typed cwd remains contained"
      true
      (Result.is_error (Exec_policy.validate_shell_ir_paths ~extra_roots:[] ~workdir ir)))
;;

let test_explicit_redirect_outside_workdir_is_rejected () =
  with_temp_tree (fun workdir ->
    let target = Masc_exec.Path_scope.of_raw "/etc/passwd" in
    let redirect =
      Masc_exec.Redirect_scope.File
        { fd = 1
        ; target = Masc_exec.Redirect_scope.In_command_namespace target
        ; mode = Masc_exec.Redirect_scope.Write
        }
    in
    let ir = shell_ir ~redirects:[ redirect ] [] in
    Alcotest.(check bool)
      "typed redirect remains contained"
      true
      (Result.is_error (Exec_policy.validate_shell_ir_paths ~extra_roots:[] ~workdir ir)))
;;

let test_cwd_that_is_not_there_is_judged_by_its_path () =
  with_temp_tree (fun workdir ->
    match
      Exec_policy.validate_shell_ir_paths
        ~extra_roots:[]
        ~workdir
        (shell_ir ~cwd:"repos/masc" [])
    with
    | Ok () -> ()
    | Error msg -> Alcotest.failf "a cwd inside the workdir must be allowed, got: %s" msg)
;;

(* The token a refusal opens with, taken from the module that defines it
   rather than spelled here.

   Matched case-insensitively: [message_prefix] is documented as a prefix of
   the lowercase form of [to_message], and [to_message] opens with a capital. *)
let outside_whitelist_prefix =
  Keeper_path_check_error.message_prefix
    (* Built the way exec_policy.ml builds it at the site under test; the
       prefix does not read the payload, the message around it does. *)
    (Keeper_path_check_error.Path_outside_whitelist
       { path = ""; for_keeper_command = true })
;;

let stage ~bin_name ~workdir args =
  let bin =
    match Masc_exec.Exec_program.of_string bin_name with
    | Ok bin -> bin
    | Error _ -> Alcotest.failf "literal %s executable must be non-empty" bin_name
  in
  ignore workdir;
  Masc_exec.Shell_ir.Simple
    { bin
    ; args = List.map lit args
    ; env = []
    ; cwd = None
    ; redirects = []
    ; sandbox = Masc_exec.Sandbox_target.host ()
    }
;;

(* A [cd] operand inside the command -- an argv [cd masc] stage, or the
   [cd masc && ...] a re-opened [sh -c] script opens with -- is judged by its
   path alone. The folder may be on a guest, or be made by the step in front:
   looking for it on this host refused both. *)
let test_cd_operand_is_judged_by_its_path () =
  with_temp_tree (fun workdir ->
    let validate = Exec_policy.validate_shell_ir_paths ~extra_roots:[] ~workdir in
    let script text = stage ~bin_name:"sh" ~workdir [ "-c"; text ] in
    (* From the workdir this is a folder of the root, and from a folder inside
       the workdir it is not. *)
    let etc_seen_from_the_workdir =
      String.split_on_char '/' (Unix.realpath workdir)
      |> List.filter_map (function
           | "" -> None
           | _ -> Some "..")
      |> fun up -> String.concat "/" (up @ [ "etc" ])
    in
    List.iter
      (fun (label, ir) ->
         match validate ir with
         | Ok () -> ()
         | Error msg -> Alcotest.failf "%s must be allowed, got: %s" label msg)
      [ "cd masc", stage ~bin_name:"cd" ~workdir [ "masc" ]
      ; "a folder git clone makes", script "git clone https://example.com/r.git r && cd r && ls"
      ; "a folder tar makes", script "tar xf a.tgz && cd a && rm build.log"
      ; "back to the folder before", script "cd a && cd - && ls"
      ; "a step behind a cd that ends the line when it fails", script "cd a || exit 1; rm ../build.log"
      ; ( "a folder made when the cd fails"
        , script "cd a || mkdir -p a && cd a && rm ../build.log" )
      ];
    List.iter
      (fun (label, ir) ->
         match validate ir with
         | Error msg ->
           Alcotest.(check bool)
             (label ^ " is refused for where it leads")
             true
             (String_util.contains_substring_ci msg outside_whitelist_prefix)
         | Ok () -> Alcotest.failf "%s must be refused" label)
      [ "cd /etc", stage ~bin_name:"cd" ~workdir [ "/etc" ]
      ; "a folder outside that is not there", script "cd /etc/masc-is-not-there && ls"
      ; ( "a path out of a folder made in the line"
        , script
            ("git clone https://example.com/r.git r && cd r && rm "
             ^ String.concat "/" (List.init 32 (fun _ -> ".."))
             ^ "/etc/passwd") )
      ; "a step that runs when the cd fails", script ("cd a || rm " ^ etc_seen_from_the_workdir ^ "/passwd")
      ; ( "a step behind a cd that did not run"
        , script ("true || cd a; rm " ^ etc_seen_from_the_workdir ^ "/passwd") )
      ; ( "a step behind a cd that runs when the one in front fails"
        , script "cd a && false || cd /tmp && rm ../etc/passwd" )
      ; ( "a step behind the one that runs when the cd fails"
        , script ("cd a || true && rm " ^ etc_seen_from_the_workdir ^ "/passwd") )
      ; ( "a path out of a folder that is entered after it was made"
        , script ("cd a || mkdir -p a && cd a && rm ../" ^ etc_seen_from_the_workdir ^ "/passwd") )
      ])
;;

let dummy_runner
      ~on_stdout_chunk:_
      ~on_stderr_chunk:_
      ~stdin_content:_
      ~argv:_
      ~env:_
      ~cwd:_
  =
  failwith "dummy runner is never invoked during path validation"
;;

let dummy_ssh_endpoint : Masc_exec.Sandbox_target.ssh_endpoint =
  { name = "test-endpoint"
  ; host = "test.internal"
  ; user = "masc"
  ; port = 22
  ; identity_file = "/base/.masc/ssh/test.key"
  ; known_hosts_file = "/base/.masc/ssh/known_hosts.d/test"
  ; remote_root = "/masc-work"
  ; workspace_root = "/masc-work/keeper"
  ; connect_timeout_sec = 10
  ; env_allowlist = [ "PATH" ]
  ; allowed_paths = []
  }
;;

(* Where a command runs does not change the question: a folder that is not on
   this host is no reason to refuse, and a path that leads out is one. *)
let test_execute_shell_ir_judges_every_target_by_the_path () =
  with_temp_tree (fun workdir ->
    List.iter
      (fun (name, sandbox) ->
         let validate cwd =
           Keeper_tooling.Execute_shell_ir.validate_paths ~sandbox ~workdir (shell_ir ~cwd [])
         in
         (match validate "repos/masc" with
          | Ok () -> ()
          | Error msg ->
            Alcotest.failf "%s: a cwd inside the workdir must be allowed, got: %s" name msg);
         match validate "/etc" with
         | Error msg ->
           Alcotest.(check bool)
             (name ^ ": a cwd outside the workdir is refused for where it leads")
             true
             (String_util.contains_substring_ci msg outside_whitelist_prefix)
         | Ok () -> Alcotest.failf "%s: a cwd outside the workdir must be refused" name)
      [ "host", Masc_exec.Sandbox_target.host ()
      ; ( "docker"
        , Masc_exec.Sandbox_target.docker
            ~image:"masc-test:latest"
            ~runner:dummy_runner
            () )
      ; ( "micro_vm"
        , Masc_exec.Sandbox_target.micro_vm
            ~image:"masc-test:latest"
            ~workspace_root:"/masc-work/keeper"
            ~runner:dummy_runner
            () )
      ; ( "ssh"
        , Masc_exec.Sandbox_target.ssh
            ~endpoint:dummy_ssh_endpoint
            ~runner:dummy_runner
            () )
      ])
;;

(* An ssh endpoint may declare extra roots its commands may name
   ([exec.ssh.endpoints.<name>] allowed_paths): a Terminal-Bench task lives
   in /app on the endpoint. The roots widen only the Ssh target, only by the
   roots declared, and compare lexically, so [..] cannot walk out of them. *)
let test_execute_shell_ir_ssh_allowed_paths_widen_only_the_ssh_target () =
  with_temp_tree (fun workdir ->
    let ssh_target allowed_paths =
      Masc_exec.Sandbox_target.ssh
        ~endpoint:{ dummy_ssh_endpoint with allowed_paths }
        ~runner:dummy_runner
        ()
    in
    let micro_vm_target =
      Masc_exec.Sandbox_target.micro_vm
        ~image:"masc-test:latest"
        ~workspace_root:"/masc-work/keeper"
        ~runner:dummy_runner
        ()
    in
    let validate sandbox ir =
      Keeper_tooling.Execute_shell_ir.validate_paths ~sandbox ~workdir ir
    in
    let expect_ok label sandbox ir =
      match validate sandbox ir with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "%s must be allowed, got: %s" label msg
    in
    let expect_outside label sandbox ir =
      match validate sandbox ir with
      | Error msg ->
        Alcotest.(check bool)
          (label ^ " surfaces path_outside_whitelist")
          true
          (String_util.contains_substring_ci msg outside_whitelist_prefix)
      | Ok () -> Alcotest.failf "%s must be rejected" label
    in
    let declared = ssh_target [ "/app" ] in
    expect_ok "ssh cd /app" declared (stage ~bin_name:"cd" ~workdir [ "/app" ]);
    expect_ok
      "ssh mkdir -p /app/output"
      declared
      (stage ~bin_name:"mkdir" ~workdir [ "-p"; "/app/output" ]);
    expect_ok
      "ssh sh -c cd /app"
      declared
      (stage ~bin_name:"sh" ~workdir [ "-c"; "cd /app && ls" ]);
    expect_outside "ssh cwd /etc" declared (shell_ir ~cwd:"/etc" []);
    expect_outside
      "ssh cd /app/../etc"
      declared
      (stage ~bin_name:"cd" ~workdir [ "/app/../etc" ]);
    expect_outside
      "ssh cd /application (a sibling, not a child, of /app)"
      declared
      (stage ~bin_name:"cd" ~workdir [ "/application" ]);
    expect_outside
      "ssh without allowed_paths cd /app"
      (ssh_target [])
      (stage ~bin_name:"cd" ~workdir [ "/app" ]);
    expect_outside
      "micro_vm cd /app"
      micro_vm_target
      (stage ~bin_name:"cd" ~workdir [ "/app" ]);
    expect_outside "micro_vm cwd /etc" micro_vm_target (shell_ir ~cwd:"/etc" []))
;;

(* An ssh or microVM command runs in the Keeper's own root on the endpoint
   or in the guest, and Execute reports its cwd under that root, so the
   Keeper names absolute paths there. The root admits only itself and what
   lies below it: not the shared [remote_root], not a sibling Keeper, and not
   a [..] walk out. A Docker target has no such root. *)
let test_execute_shell_ir_admits_the_keepers_own_endpoint_root () =
  with_temp_tree (fun workdir ->
    let ssh_target =
      Masc_exec.Sandbox_target.ssh ~endpoint:dummy_ssh_endpoint ~runner:dummy_runner ()
    in
    let micro_vm_target =
      Masc_exec.Sandbox_target.micro_vm
        ~image:"masc-test:latest"
        ~workspace_root:"/masc-work/keeper"
        ~runner:dummy_runner
        ()
    in
    let docker_target =
      Masc_exec.Sandbox_target.docker
        ~image:"masc-test:latest"
        ~runner:dummy_runner
        ()
    in
    let validate sandbox ir =
      Keeper_tooling.Execute_shell_ir.validate_paths ~sandbox ~workdir ir
    in
    let expect_ok label sandbox ir =
      match validate sandbox ir with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "%s must be allowed, got: %s" label msg
    in
    let expect_outside label sandbox ir =
      match validate sandbox ir with
      | Error msg ->
        Alcotest.(check bool)
          (label ^ " surfaces path_outside_whitelist")
          true
          (String_util.contains_substring_ci msg outside_whitelist_prefix)
      | Ok () -> Alcotest.failf "%s must be rejected" label
    in
    List.iter
      (fun (name, target) ->
        let label text = name ^ " " ^ text in
        expect_ok
          (label "cd /masc-work/keeper")
          target
          (stage ~bin_name:"cd" ~workdir [ "/masc-work/keeper" ]);
        expect_ok
          (label "mkdir -p /masc-work/keeper/out")
          target
          (stage ~bin_name:"mkdir" ~workdir [ "-p"; "/masc-work/keeper/out" ]);
        expect_ok
          (label "sh -c cp into /masc-work/keeper")
          target
          (stage ~bin_name:"sh" ~workdir [ "-c"; "cp a /masc-work/keeper/pin-overlay/" ]);
        expect_outside
          (label "cd /masc-work (the shared remote_root)")
          target
          (stage ~bin_name:"cd" ~workdir [ "/masc-work" ]);
        expect_outside
          (label "cd /masc-work/other (a sibling Keeper)")
          target
          (stage ~bin_name:"cd" ~workdir [ "/masc-work/other" ]);
        expect_outside
          (label "cd /masc-work/keeper-two (a sibling sharing the prefix)")
          target
          (stage ~bin_name:"cd" ~workdir [ "/masc-work/keeper-two" ]);
        expect_outside
          (label "cd /masc-work/keeper/../other")
          target
          (stage ~bin_name:"cd" ~workdir [ "/masc-work/keeper/../other" ]))
      [ "ssh", ssh_target; "micro_vm", micro_vm_target ];
    expect_outside
      "docker cd /masc-work/keeper"
      docker_target
      (stage ~bin_name:"cd" ~workdir [ "/masc-work/keeper" ]))
;;

let test_subst_child_redirect_is_jailed () =
  with_temp_tree (fun workdir ->
    (* The jail descends into a substitution's child stages: their cwd and
       redirects are exactly what it exists to validate. *)
    let parent_of child =
      match shell_ir [] with
      | Masc_exec.Shell_ir.Simple s ->
        Masc_exec.Shell_ir.Simple
          { s with Masc_exec.Shell_ir.args = [ Masc_exec.Shell_ir.Subst child ] }
      | _ -> Alcotest.fail "shell_ir helper builds a Simple"
    in
    let child_with raw =
      let target = Masc_exec.Path_scope.of_raw raw in
      let redirect =
        Masc_exec.Redirect_scope.File
          { fd = 1
          ; target = Masc_exec.Redirect_scope.In_command_namespace target
          ; mode = Masc_exec.Redirect_scope.Write
          }
      in
      shell_ir ~redirects:[ redirect ] []
    in
    Alcotest.(check bool)
      "subst child redirect inside workdir passes"
      true
      (Result.is_ok
         (Exec_policy.validate_shell_ir_paths ~extra_roots:[]
            ~workdir
            (parent_of (child_with "out.txt"))));
    Alcotest.(check bool)
      "subst child redirect outside workdir is rejected"
      true
      (Result.is_error
         (Exec_policy.validate_shell_ir_paths ~extra_roots:[]
            ~workdir
            (parent_of (child_with "/etc/passwd")))))
;;

let test_execute_shell_ir_extra_roots_allow_sibling_worktrees () =
  (* Allocate under cwd rather than default /tmp so Linux CI does not satisfy
     the /tmp default whitelist vacuously. Point the escape symlink at a
     dedicated sibling outside dir (never /etc). *)
  let outside_dir =
    Filename.temp_dir ~temp_dir:(Sys.getcwd ()) "masc_outside_root_" ""
  in
  let keeper_root =
    Filename.temp_dir ~temp_dir:(Sys.getcwd ()) "masc_keeper_root_" ""
  in
  Fun.protect
    ~finally:(fun () ->
      rm_rf keeper_root;
      rm_rf outside_dir)
    (fun () ->
      let outside_sub = Filename.concat outside_dir "sub" in
      let outside_secret = Filename.concat outside_dir "secret" in
      let repo_dir = Filename.concat keeper_root "masc" in
      let sibling_dir = Filename.concat keeper_root "wt-sibling" in
      let evil_link = Filename.concat keeper_root "evil-link" in
      Unix.mkdir outside_sub 0o755;
      Unix.mkdir outside_secret 0o755;
      Unix.mkdir repo_dir 0o755;
      Unix.mkdir sibling_dir 0o755;
      Unix.symlink outside_sub evil_link;
    let docker_target =
      Masc_exec.Sandbox_target.docker
        ~image:"masc-test:latest"
        ~runner:dummy_runner
        ()
    in
    let container_root = "/home/keeper/playground/test-keeper" in
    let host_mount_aliases =
      [ { Exec_policy.Paths.container_root; host_root = keeper_root } ]
    in
    let validate ?(host_extra_roots = []) ?(host_mount_aliases = []) ir =
      Keeper_tooling.Execute_shell_ir.validate_paths
        ~sandbox:docker_target
        ~host_extra_roots
        ~host_mount_aliases
        ~workdir:repo_dir
        ir
    in
    let redirect_to raw =
      let target = Masc_exec.Path_scope.of_raw raw in
      Masc_exec.Redirect_scope.File
        { fd = 1
        ; target = Masc_exec.Redirect_scope.In_command_namespace target
        ; mode = Masc_exec.Redirect_scope.Write
        }
    in
    (match
       validate ~host_extra_roots:[ keeper_root ]
         (stage ~bin_name:"git" ~workdir:repo_dir [ "worktree"; "add"; "../wt-sibling" ])
     with
     | Ok () -> ()
     | Error msg ->
       Alcotest.failf "sibling worktree under keeper_root must be allowed, got: %s" msg);
    (match
       validate
         (stage ~bin_name:"cd" ~workdir:repo_dir [ "../wt-sibling" ])
     with
     | Error _ -> ()
     | Ok () -> Alcotest.fail "without host_extra_roots, sibling worktree must stay rejected");
    (match
       validate ~host_extra_roots:[ keeper_root ]
         (stage ~bin_name:"cd" ~workdir:repo_dir [ "../wt-sibling" ])
     with
     | Ok () -> ()
     | Error msg ->
       Alcotest.failf "cd into sibling worktree under keeper_root must be allowed, got: %s" msg);
    (match
       validate ~host_extra_roots:[ keeper_root ]
         (stage ~bin_name:"cd" ~workdir:repo_dir [ "../evil-link" ])
     with
     | Error msg ->
       Alcotest.(check bool)
         "symlink inside keeper_root pointing outside is blocked"
         true
         (String_util.contains_substring_ci msg outside_whitelist_prefix)
     | Ok () -> Alcotest.fail "symlink escape through host_extra_roots must stay blocked");
    (match
       validate ~host_extra_roots:[ keeper_root ]
         (stage ~bin_name:"cd" ~workdir:repo_dir [ "../.." ])
     with
     | Error msg ->
       Alcotest.(check bool)
         "escape above keeper_root stays blocked"
         true
         (String_util.contains_substring_ci msg outside_whitelist_prefix)
     | Ok () -> Alcotest.fail "escape above keeper_root must stay rejected");
    (* Docker container-coordinate paths project onto host_root before host
       symlink resolution. *)
    (match
       validate ~host_extra_roots:[ keeper_root ] ~host_mount_aliases
         (stage ~bin_name:"cd" ~workdir:repo_dir [ container_root ^ "/wt-sibling" ])
     with
     | Ok () -> ()
     | Error msg ->
       Alcotest.failf "Docker container sibling worktree must be allowed, got: %s" msg);
    (match
       validate ~host_extra_roots:[ keeper_root ] ~host_mount_aliases
         (stage ~bin_name:"cd" ~workdir:repo_dir [ container_root ^ "/masc/../wt-sibling" ])
     with
     | Ok () -> ()
     | Error msg ->
       Alcotest.failf "Docker container ../ sibling worktree must be allowed, got: %s" msg);
    (match
       validate ~host_extra_roots:[ keeper_root ] ~host_mount_aliases
         (stage ~bin_name:"git" ~workdir:repo_dir
            [ "worktree"; "add"; container_root ^ "/wt-new" ])
     with
     | Ok () -> ()
     | Error msg ->
       Alcotest.failf "Docker container git worktree add must be allowed, got: %s" msg);
    (match
       validate ~host_extra_roots:[ keeper_root ] ~host_mount_aliases
         (shell_ir ~cwd:(container_root ^ "/wt-sibling") [])
     with
     | Ok () -> ()
     | Error msg ->
       Alcotest.failf "Docker container cwd in sibling worktree must be allowed, got: %s" msg);
    (match
       validate ~host_extra_roots:[ keeper_root ] ~host_mount_aliases
         (shell_ir ~redirects:[ redirect_to (container_root ^ "/out.txt") ] [])
     with
     | Ok () -> ()
     | Error msg ->
       Alcotest.failf "Docker container redirect inside mount must be allowed, got: %s" msg);
    (match
       validate ~host_extra_roots:[ keeper_root ]
         (stage ~bin_name:"cd" ~workdir:repo_dir [ container_root ^ "/wt-sibling" ])
     with
     | Error msg ->
       Alcotest.(check bool)
         "without host_mount_aliases, Docker container path stays blocked"
         true
         (String_util.contains_substring_ci msg outside_whitelist_prefix)
     | Ok () -> Alcotest.fail "Docker container path must require host_mount_aliases");
    (match
       validate ~host_extra_roots:[ keeper_root ] ~host_mount_aliases
         (stage ~bin_name:"cd" ~workdir:repo_dir [ container_root ^ "/evil-link" ])
     with
     | Error msg ->
       Alcotest.(check bool)
         "Docker container path through host symlink escape is blocked"
         true
         (String_util.contains_substring_ci msg outside_whitelist_prefix)
     | Ok () -> Alcotest.fail "Docker container symlink escape must stay blocked");
    (match
       validate ~host_extra_roots:[ keeper_root ] ~host_mount_aliases
         (shell_ir ~redirects:[ redirect_to (container_root ^ "/evil-link/pwn") ] [])
     with
     | Error msg ->
       Alcotest.(check bool)
         "Docker container redirect through host symlink escape is blocked"
         true
         (String_util.contains_substring_ci msg outside_whitelist_prefix)
     | Ok () -> Alcotest.fail "Docker container redirect symlink escape must stay blocked");
    (match
       validate ~host_extra_roots:[ keeper_root ] ~host_mount_aliases
         (stage ~bin_name:"cd" ~workdir:repo_dir [ container_root ^ "/evil-link/../secret" ])
     with
     | Error msg ->
       Alcotest.(check bool)
         "Docker container symlink/.. escape is blocked before lexical collapse"
         true
         (String_util.contains_substring_ci msg outside_whitelist_prefix)
     | Ok () ->
       Alcotest.fail "Docker container symlink/.. escape must not collapse back into host_root");
    (match
       validate ~host_extra_roots:[ keeper_root ] ~host_mount_aliases
         (shell_ir ~redirects:[ redirect_to (container_root ^ "/evil-link/../missing-secret") ] [])
     with
     | Error msg ->
       Alcotest.(check bool)
         "Docker container redirect symlink/.. escape (missing target) is blocked"
         true
         (String_util.contains_substring_ci msg outside_whitelist_prefix)
     | Ok () ->
       Alcotest.fail "Docker container redirect symlink/.. escape must stay blocked");
    (match
       validate ~host_extra_roots:[ keeper_root ] ~host_mount_aliases
         (stage ~bin_name:"cd" ~workdir:repo_dir [ container_root ^ "/../other-keeper" ])
     with
     | Error msg ->
       Alcotest.(check bool)
         "Docker container traversal outside mount stays blocked"
         true
         (String_util.contains_substring_ci msg outside_whitelist_prefix)
     | Ok () -> Alcotest.fail "Docker container traversal outside mount must stay blocked");
    (match
       validate ~host_extra_roots:[ keeper_root ] ~host_mount_aliases
         (stage ~bin_name:"cd" ~workdir:repo_dir [ container_root ^ "-other/secret" ])
     with
     | Error msg ->
       Alcotest.(check bool)
         "Docker container prefix-sharing sibling stays blocked"
         true
         (String_util.contains_substring_ci msg outside_whitelist_prefix)
     | Ok () -> Alcotest.fail "Docker container prefix-sharing sibling must stay blocked");
    (match
       validate ~host_extra_roots:[ keeper_root ] ~host_mount_aliases
         (stage ~bin_name:"cd" ~workdir:repo_dir [ container_root ^ "/not-there-yet" ])
     with
     | Ok () -> ()
     | Error msg ->
       Alcotest.failf
         "a Docker container cd target that is not there yet must be allowed, got: %s"
         msg))

let () =
  Alcotest.run
    "exec_policy_shell_ir_paths"
    [ ( "explicit path scopes"
      , [ Alcotest.test_case
            "positional argv is opaque"
            `Quick
            test_positional_argv_is_not_inferred_as_path
        ; Alcotest.test_case
            "cwd outside workdir is rejected"
            `Quick
            test_explicit_cwd_outside_workdir_is_rejected
        ; Alcotest.test_case
            "redirect outside workdir is rejected"
            `Quick
            test_explicit_redirect_outside_workdir_is_rejected
        ; Alcotest.test_case
            "a cwd that is not there is judged by its path"
            `Quick
            test_cwd_that_is_not_there_is_judged_by_its_path
        ; Alcotest.test_case
            "a cd operand is judged by its path"
            `Quick
            test_cd_operand_is_judged_by_its_path
        ; Alcotest.test_case
            "subst child redirect is jailed"
            `Quick
            test_subst_child_redirect_is_jailed
        ; Alcotest.test_case
            "execute_shell_ir judges every target by the path"
            `Quick
            test_execute_shell_ir_judges_every_target_by_the_path
        ; Alcotest.test_case
            "execute_shell_ir ssh allowed_paths widen only the ssh target"
            `Quick
            test_execute_shell_ir_ssh_allowed_paths_widen_only_the_ssh_target
        ; Alcotest.test_case
            "execute_shell_ir ssh and micro_vm admit the keeper's own root"
            `Quick
            test_execute_shell_ir_admits_the_keepers_own_endpoint_root
        ; Alcotest.test_case
            "execute_shell_ir extra_roots allow sibling worktrees inside keeper root"
            `Quick
            test_execute_shell_ir_extra_roots_allow_sibling_worktrees
        ] )
    ]
;;
