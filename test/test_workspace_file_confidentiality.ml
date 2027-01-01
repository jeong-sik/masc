(** task-1734 / task-1735 — confidentiality guards for the workspace
    file read routes ([/api/v1/workspace/file], [/git/blame], [/git/diff]).

    Two axes, both routed through [resolve_workspace_file]:

    - B1 (secret denylist): a request whose path contains a confidential
      component ([.env], [.masc]*, [credentials]*, [.git], [.ssh]) is
      rejected instead of being served verbatim. The denylist is a single
      SSOT shared with the file tree, so anything blocked from a read is
      also hidden from the tree.
    - B2 (symlink escape): a committed symlink that resolves outside the
      workspace base is rejected. The pre-existing [safe_path] check only
      compared the lexical prefix, so [repo/evil -> /outside/secret]
      satisfied it and the file was read through the link. *)

open Alcotest

module W = Server_routes_http_routes_workspace

let rec rm_rf path =
  (* [lstat], not [stat]: never follow a symlink into the directory it
     targets — the escape tests create links pointing outside [base]. *)
  match Unix.lstat path with
  | exception _ -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
    (try Unix.rmdir path with _ -> ())
  | _ -> (try Sys.remove path with _ -> ())
;;

let with_temp_dir f =
  let path = Filename.temp_file "ide-file-conf" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  Fun.protect ~finally:(fun () -> rm_rf path) (fun () -> f path)
;;

let mkdir_p path =
  let rec loop p =
    if p = "" || p = "/" || (Sys.file_exists p && Sys.is_directory p)
    then ()
    else (
      loop (Filename.dirname p);
      try Unix.mkdir p 0o755 with
      | Unix.Unix_error (Unix.EEXIST, _, _) -> ())
  in
  loop path
;;

let touch path =
  mkdir_p (Filename.dirname path);
  let oc = open_out path in
  close_out oc
;;

let write_file path content =
  mkdir_p (Filename.dirname path);
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)
;;

let path_of_node = function
  | `Assoc fields ->
    (match List.assoc_opt "path" fields with
     | Some (`String s) -> s
     | _ -> failwith "node missing path")
  | _ -> failwith "node not an Assoc"
;;

let paths nodes = List.map path_of_node nodes

(* Alcotest testable for the resolution variant so failures print the
   actual constructor instead of an opaque bool. *)
let resolution_tag = function
  | Ok _ -> "ok"
  | Error W.Path_traversal -> "rejected:traversal"
  | Error (W.Confidential_component c) -> "rejected:confidential:" ^ c
  | Error W.Symlink_escape -> "rejected:symlink_escape"
;;

let is_ok = function Ok _ -> true | Error _ -> false
let is_confidential = function
  | Error (W.Confidential_component _) -> true
  | _ -> false
;;
let is_symlink_escape = function
  | Error W.Symlink_escape -> true
  | _ -> false
;;
let is_traversal = function
  | Error W.Path_traversal -> true
  | _ -> false
;;

(* --- B1: secret denylist rejects confidential reads --- *)

let confidential_examples =
  (* (requested path, human label). Each must be rejected even when the
     file exists on disk. *)
  [ ".env", "root .env";
    ".env.local", "prefixed .env.local";
    "src/.env.production", "nested .env.production";
    ".masc/config/credentials.toml", "the concrete leak from the report";
    ".masc/connectors/slack/bindings.json", "connector channel bindings";
    ".masc-owner/lease", "owner lease beside .masc";
    "credentials.toml", "root credentials file";
    "config/credentials", "nested credentials";
    ".git/config", "git config with credential URLs";
    ".ssh/id_rsa", "private key" ]
;;

let test_confidential_reads_rejected () =
  with_temp_dir (fun base ->
    (* Materialise each secret on disk so the guard — not a missing file —
       is what rejects the request. *)
    List.iter (fun (p, _) -> touch (Filename.concat base p)) confidential_examples;
    List.iter
      (fun (p, label) ->
        let got = W.For_testing.resolve_workspace_file base p in
        check bool ("confidential rejected: " ^ label) true (is_confidential got);
        check bool ("not accepted: " ^ label) false (is_ok got))
      confidential_examples)
;;

let test_confidential_case_insensitive () =
  (* A case-insensitive filesystem would serve [.ENV] as [.env]; the
     denylist must reject regardless of case rather than be bypassable. *)
  with_temp_dir (fun base ->
    List.iter
      (fun p ->
        check bool ("case-insensitive rejected: " ^ p) true
          (is_confidential (W.For_testing.resolve_workspace_file base p)))
      [ ".ENV"; ".Env.Local"; "Credentials.TOML"; ".SSH/id_rsa" ])
;;

let test_normal_source_file_allowed () =
  with_temp_dir (fun base ->
    List.iter (fun rel -> touch (Filename.concat base rel))
      [ "lib/main.ml"; "README.md"; "src/deep/nested/thing.ts" ];
    List.iter
      (fun rel ->
        let got = W.For_testing.resolve_workspace_file base rel in
        check
          string
          ("normal file allowed: " ^ rel)
          "ok" (resolution_tag got))
      [ "lib/main.ml"; "README.md"; "src/deep/nested/thing.ts" ])
;;

let test_parent_traversal_rejected () =
  with_temp_dir (fun base ->
    List.iter
      (fun p ->
        check bool ("traversal rejected: " ^ p) true
          (is_traversal (W.For_testing.resolve_workspace_file base p)))
      [ "../etc/passwd"; "a/../../b"; ".."; "lib/./../.." ])
;;

(* --- B2: symlink escape guard --- *)

let test_symlink_escape_rejected () =
  with_temp_dir (fun base ->
    (* Secret target lives OUTSIDE base (sibling temp file), reachable
       only by following the committed symlink. *)
    let outside = Filename.temp_file "ide-file-conf-secret" ".txt" in
    Fun.protect
      ~finally:(fun () -> try Sys.remove outside with _ -> ())
      (fun () ->
        let oc = open_out outside in
        output_string oc "TOP SECRET";
        close_out oc;
        let link = Filename.concat base "evil" in
        Unix.symlink outside link;
        let got = W.For_testing.resolve_workspace_file base "evil" in
        check
          string
          "escaping symlink rejected"
          "rejected:symlink_escape" (resolution_tag got);
        check bool "escaping symlink not accepted" false (is_ok got)))
;;

let test_symlink_escape_via_dir_rejected () =
  with_temp_dir (fun base ->
    (* A symlinked *directory* component must also be caught: base/link ->
       /outside, then base/link/secret escapes even though the leaf
       "secret" is innocuous. *)
    let outside_dir = Filename.temp_file "ide-file-conf-dir" "" in
    Sys.remove outside_dir;
    Unix.mkdir outside_dir 0o700;
    Fun.protect
      ~finally:(fun () -> rm_rf outside_dir)
      (fun () ->
        touch (Filename.concat outside_dir "secret");
        Unix.symlink outside_dir (Filename.concat base "link");
        let got = W.For_testing.resolve_workspace_file base "link/secret" in
        check bool "escape through symlinked dir rejected" true
          (is_symlink_escape got)))
;;

let test_symlink_to_confidential_target_rejected () =
  with_temp_dir (fun base ->
    touch (Filename.concat base ".env");
    Unix.symlink (Filename.concat base ".env") (Filename.concat base "public_link");
    let got = W.For_testing.resolve_workspace_file base "public_link" in
    check
      string
      "in-base symlink to confidential target rejected"
      "rejected:confidential:.env" (resolution_tag got))
;;

let test_internal_symlink_allowed () =
  with_temp_dir (fun base ->
    (* A symlink pointing back inside the workspace stays allowed: it is a
       legitimate editor scenario and does not escape the base. *)
    touch (Filename.concat base "real.ml");
    Unix.symlink (Filename.concat base "real.ml") (Filename.concat base "link.ml");
    let got = W.For_testing.resolve_workspace_file base "link.ml" in
    check
      string
      "internal symlink allowed"
      "ok" (resolution_tag got))
;;

let resolve_for_read base requested =
  match W.For_testing.resolve_workspace_file base requested with
  | Ok file -> file
  | Error W.Path_traversal -> failwith "unexpected traversal rejection"
  | Error (W.Confidential_component c) ->
    failwith ("unexpected confidential rejection: " ^ c)
  | Error W.Symlink_escape -> failwith "unexpected symlink escape rejection"
;;

let test_read_internal_symlink_uses_resolved_target () =
  with_temp_dir (fun base ->
    let real = Filename.concat base "real.ml" in
    write_file real "let safe = true\n";
    Unix.symlink real (Filename.concat base "link.ml");
    let file = resolve_for_read base "link.ml" in
    match W.For_testing.load_workspace_file_content file with
    | Ok content -> check string "reads resolved in-workspace target" "let safe = true\n" content
    | Error _ -> fail "expected internal symlink read to succeed")
;;

let test_read_rejects_post_resolution_symlink_swap () =
  with_temp_dir (fun base ->
    let victim = Filename.concat base "victim.txt" in
    write_file victim "safe";
    let file = resolve_for_read base "victim.txt" in
    let outside = Filename.temp_file "ide-file-conf-post-resolve" ".txt" in
    Fun.protect
      ~finally:(fun () -> try Sys.remove outside with _ -> ())
      (fun () ->
        write_file outside "TOP SECRET";
        Sys.remove victim;
        Unix.symlink outside victim;
        match W.For_testing.load_workspace_file_content file with
        | Error W.File_not_regular -> ()
        | Ok content -> fail ("unexpectedly read swapped symlink: " ^ content)
        | Error _ -> fail "expected swapped symlink to be rejected as non-regular"))
;;

let test_read_size_cap_rejects_large_file () =
  with_temp_dir (fun base ->
    let path = Filename.concat base "large.txt" in
    write_file path "1234";
    let file = resolve_for_read base "large.txt" in
    match W.For_testing.load_workspace_file_content ~max_bytes:3 file with
    | Error (W.File_too_large 4) -> ()
    | Ok content -> fail ("unexpectedly read oversized file: " ^ content)
    | Error _ -> fail "expected typed File_too_large error")
;;

(* --- (e) denylist SSOT is consistent with the tree listing --- *)

let test_denylist_matches_tree_hidden () =
  with_temp_dir (fun base ->
    (* Populate the tree with confidential entries + a legit file. Every
       confidential component the read guard blocks must also be absent
       from the tree, proving both consume the same SSOT. *)
    mkdir_p (Filename.concat base ".masc/config");
    touch (Filename.concat base ".masc/config/credentials.toml");
    touch (Filename.concat base ".masc/connectors/slack/bindings.json");
    touch (Filename.concat base ".masc-owner/lease");
    mkdir_p (Filename.concat base ".git");
    touch (Filename.concat base ".git/config");
    touch (Filename.concat base ".env");
    touch (Filename.concat base "credentials.toml");
    mkdir_p (Filename.concat base ".ssh");
    touch (Filename.concat base ".ssh/id_rsa");
    touch (Filename.concat base "lib/main.ml");
    let ps = paths (W.host_level ~base ~depth:0 ~max_nodes:500 base) in
    let top_components =
      [ ".masc"; ".masc-owner"; ".git"; ".env"; "credentials.toml"; ".ssh" ]
    in
    List.iter
      (fun name ->
        (* SSOT predicate agrees the component is confidential ... *)
        check bool (name ^ " is confidential") true (W.component_is_confidential name);
        (* ... and the tree hides it. *)
        check bool (name ^ " hidden from tree") false (List.mem name ps))
      top_components;
    check bool "a legit directory is listed" true (List.mem "lib" ps))
;;

let test_a_symlinked_directory_cannot_be_expanded () =
  with_temp_dir (fun base ->
    let outside_dir = Filename.temp_file "ide-file-conf-tree-dir" "" in
    Sys.remove outside_dir;
    Unix.mkdir outside_dir 0o700;
    Fun.protect
      ~finally:(fun () -> rm_rf outside_dir)
      (fun () ->
        touch (Filename.concat outside_dir "outside_secret_name");
        Unix.symlink outside_dir (Filename.concat base "link");
        match W.host_level ~base ~depth:0 ~max_nodes:500 base with
        | [ `Assoc link ] ->
          check bool "the symlink itself is listed" true
            (List.assoc_opt "path" link = Some (`String "link"));
          check bool "and offers nothing to open" true
            (List.assoc_opt "hasChildren" link = Some (`Bool false))
        | nodes -> Alcotest.failf "expected the link alone, got %d nodes" (List.length nodes)))
;;

let test_noise_dirs_not_confidential () =
  (* Noise dirs are hidden from the tree but are NOT secrets: a read under
     them is allowed, so [component_is_confidential] must stay false for
     them (guards the SSOT split against accidental over-blocking). *)
  List.iter
    (fun name ->
      check bool (name ^ " not confidential") false (W.component_is_confidential name))
    [ "node_modules"; "_build"; "dist"; "build"; ".worktrees"; ".cache" ]
;;

let catalog_git ~cwd args =
  match Repo_git.run_git ~cwd args with
  | Ok _ -> ()
  | Error detail -> Alcotest.fail detail

let catalog_or_fail ~base ~path =
  match W.For_testing.workspace_file_catalog ~base ~path with
  | Ok catalog -> catalog
  | Error W.Catalog_invalid_path -> Alcotest.fail "unexpected invalid catalog path"
  | Error W.Catalog_directory_unavailable -> Alcotest.fail "catalog directory unavailable"
  | Error W.Catalog_repository_unavailable -> Alcotest.fail "catalog repository unavailable"
  | Error (W.Catalog_scan_failed detail) -> Alcotest.fail detail

let test_catalog_lists_checkout_with_file_read_guards () =
  with_temp_dir (fun base ->
    with_temp_dir (fun outside ->
      catalog_git ~cwd:base [ "init"; "-b"; "main" ];
      write_file (Filename.concat base "src/selected.ml") "selected\n";
      write_file (Filename.concat base "elsewhere/새 파일\n이름.ml") "other\n";
      write_file (Filename.concat base ".gitignore") "*.ignored\n";
      write_file (Filename.concat base "hidden.ignored") "ignored\n";
      write_file (Filename.concat base "tracked.ignored") "tracked\n";
      write_file (Filename.concat base "deleted.ml") "gone\n";
      catalog_git ~cwd:base [ "add"; "--force"; "--"; "tracked.ignored"; "deleted.ml" ];
      Sys.remove (Filename.concat base "deleted.ml");
      write_file (Filename.concat base ".env") "secret\n";
      write_file (Filename.concat base "keys/credentials.json") "secret\n";
      write_file (Filename.concat base ".masc/state") "internal\n";
      write_file (Filename.concat outside "secret") "outside\n";
      Unix.symlink (Filename.concat outside "secret") (Filename.concat base "escape");
      Unix.symlink ".env" (Filename.concat base "alias-secret");
      Unix.symlink "src/selected.ml" (Filename.concat base "alias-source");
      (* Both files exist: a POSIX backslash name must not open the slash name. *)
      write_file (Filename.concat base "src\\selected.ml") "different\n";
      let catalog = catalog_or_fail ~base ~path:"src" in
      check string "root stays workspace relative" "" catalog.catalog_root;
      check (list string) "whole checkout obeys file read policy"
        (List.sort String.compare
           [ ".gitignore"; "alias-source"; "elsewhere/새 파일\n이름.ml"
           ; "src/selected.ml"; "tracked.ignored" ])
        catalog.catalog_paths;
      List.iter
        (fun path ->
          match W.For_testing.resolve_workspace_file base path with
          | Error _ -> Alcotest.fail "catalog selection cannot resolve for file reading"
          | Ok file ->
              match W.For_testing.load_workspace_file_content file with
              | Ok _ -> ()
              | Error _ -> Alcotest.fail "catalog selection cannot be read")
        catalog.catalog_paths))

let test_catalog_never_searches_above_workspace () =
  with_temp_dir (fun parent ->
    catalog_git ~cwd:parent [ "init"; "-b"; "main" ];
    let base = Filename.concat parent "keeper" in
    mkdir_p base;
    (match W.For_testing.workspace_file_catalog ~base ~path:"" with
     | Error W.Catalog_repository_unavailable -> ()
     | Ok _ -> Alcotest.fail "catalog borrowed the enclosing checkout"
     | Error _ -> Alcotest.fail "expected absence of an owned repository");
    let repo = Filename.concat base "repos/example" in
    mkdir_p (Filename.concat repo "src");
    catalog_git ~cwd:repo [ "init"; "-b"; "main" ];
    write_file (Filename.concat repo "src/one.ml") "one\n";
    write_file (Filename.concat repo "two.ml") "two\n";
    let catalog = catalog_or_fail ~base ~path:"repos/example/src" in
    check string "owning nested checkout" "repos/example" catalog.catalog_root;
    check (list string) "paths retain Keeper bundle prefix"
      [ "repos/example/src/one.ml"; "repos/example/two.ml" ] catalog.catalog_paths)

let test_catalog_distinguishes_empty_from_unavailable () =
  with_temp_dir (fun base ->
    catalog_git ~cwd:base [ "init"; "-b"; "main" ];
    let catalog = catalog_or_fail ~base ~path:"" in
    check (list string) "a genuine empty checkout" [] catalog.catalog_paths;
    (match W.For_testing.workspace_file_catalog ~base ~path:".env" with
     | Error W.Catalog_invalid_path -> ()
     | Ok _ | Error _ -> Alcotest.fail "confidential catalog directory was not rejected");
    (match W.For_testing.workspace_file_catalog ~base ~path:"missing" with
     | Error W.Catalog_directory_unavailable -> ()
     | Ok _ | Error _ -> Alcotest.fail "missing directory became an empty catalog");
    rm_rf (Filename.concat base ".git");
    write_file (Filename.concat base ".git") "gitdir: missing-git-dir\n";
    match W.For_testing.workspace_file_catalog ~base ~path:"" with
    | Error (W.Catalog_scan_failed _) -> ()
    | Ok _ | Error _ -> Alcotest.fail "Git failure became empty or missing checkout")

let commit_git ~cwd message =
  catalog_git ~cwd
    [ "-c"; "user.name=tester"; "-c"; "user.email=tester@example.com"; "commit"
    ; "--allow-empty"; "-m"; message ]

let branches_or_fail ~base ~path =
  match W.For_testing.workspace_branches ~base ~path with
  | Ok found -> found
  | Error W.Branches_invalid_path -> Alcotest.fail "unexpected invalid branches path"
  | Error W.Branches_directory_unavailable -> Alcotest.fail "branches directory unavailable"
  | Error W.Branches_repository_unavailable -> Alcotest.fail "branches repository unavailable"
  | Error (W.Branches_failed detail) -> Alcotest.fail detail

let test_branches_list_the_owning_checkout () =
  with_temp_dir (fun base ->
    catalog_git ~cwd:base [ "init"; "-b"; "main" ];
    commit_git ~cwd:base "first";
    catalog_git ~cwd:base [ "branch"; "feat/x" ];
    let found = branches_or_fail ~base ~path:"" in
    check string "root stays workspace relative" "" found.branches_root;
    let names =
      List.sort String.compare
        (List.map (fun (e : Repo_git.branch_entry) -> e.be_name)
           found.branches_list.bl_entries)
    in
    check (list string) "both branches" [ "feat/x"; "main" ] names;
    (match W.For_testing.workspace_branches_json found with
     | `Assoc fields ->
         check bool "answer is not truncated" true
           (List.assoc_opt "truncated" fields = Some (`Bool false));
         (match List.assoc_opt "branches" fields with
          | Some (`List rows) ->
              check int "one row per branch" 2 (List.length rows);
              List.iter
                (function
                  | `Assoc row ->
                      List.iter
                        (fun key ->
                          check bool ("row has " ^ key) true (List.mem_assoc key row))
                        [ "name"; "current"; "upstream"; "commit_epoch"; "subject" ];
                      check bool "a branch without upstream says null" true
                        (List.assoc_opt "upstream" row = Some `Null)
                  | _ -> Alcotest.fail "branch row is not an object")
                rows
          | Some _ | None -> Alcotest.fail "branches is not a list")
     | _ -> Alcotest.fail "answer is not an object"))

let test_branches_answer_decodes_in_the_tui () =
  with_temp_dir (fun base ->
    catalog_git ~cwd:base [ "init"; "-b"; "main" ];
    commit_git ~cwd:base "first";
    catalog_git ~cwd:base [ "checkout"; "-b"; "feat/x" ];
    commit_git ~cwd:base "second";
    catalog_git ~cwd:base [ "branch"; "--set-upstream-to=main" ];
    catalog_git ~cwd:base [ "branch"; "loose"; "main" ];
    let json = W.For_testing.workspace_branches_json (branches_or_fail ~base ~path:"") in
    let branches = Yojson.Safe.Util.(json |> member "branches" |> to_list) in
    check int "every branch is listed" 3 (List.length branches);
    let find name =
      List.find_opt
        (fun b -> String.equal Yojson.Safe.Util.(b |> member "name" |> to_string) name)
        branches
    in
    (match find "feat/x" with
     | Some branch ->
         check bool "the checked-out branch" true
           Yojson.Safe.Util.(branch |> member "current" |> to_bool);
         let upstream = Yojson.Safe.Util.member "upstream" branch in
         check string "upstream name" "main"
           Yojson.Safe.Util.(upstream |> member "name" |> to_string);
         check int "one commit ahead of main" 1
           Yojson.Safe.Util.(upstream |> member "ahead" |> to_int);
         check int "zero commits behind main" 0
           Yojson.Safe.Util.(upstream |> member "behind" |> to_int)
     | None -> Alcotest.fail "feat/x is missing");
    (match find "loose" with
     | Some branch ->
         check bool "no upstream serializes as null" true
           (Yojson.Safe.Util.member "upstream" branch = `Null)
     | None -> Alcotest.fail "loose is missing"))

let test_branches_stop_at_workspace_and_keep_nested_prefix () =
  with_temp_dir (fun parent ->
    catalog_git ~cwd:parent [ "init"; "-b"; "main" ];
    commit_git ~cwd:parent "outer";
    let base = Filename.concat parent "keeper" in
    mkdir_p base;
    (match W.For_testing.workspace_branches ~base ~path:"" with
     | Error W.Branches_repository_unavailable -> ()
     | Ok _ | Error _ -> Alcotest.fail "branches borrowed the enclosing checkout");
    let repo = Filename.concat base "repos/example" in
    mkdir_p (Filename.concat repo "src");
    catalog_git ~cwd:repo [ "init"; "-b"; "main" ];
    commit_git ~cwd:repo "inner";
    let found = branches_or_fail ~base ~path:"repos/example/src" in
    check string "owning nested checkout" "repos/example" found.branches_root;
    check int "one branch" 1 (List.length found.branches_list.bl_entries))

let test_branches_distinguish_empty_from_unavailable () =
  with_temp_dir (fun base ->
    catalog_git ~cwd:base [ "init"; "-b"; "main" ];
    let found = branches_or_fail ~base ~path:"" in
    check int "a checkout with no commit has no branch yet" 0
      (List.length found.branches_list.bl_entries);
    write_file (Filename.concat base "a.ml") "let a = 1\n";
    (match W.For_testing.workspace_branches ~base ~path:".env" with
     | Error W.Branches_invalid_path -> ()
     | Ok _ | Error _ -> Alcotest.fail "confidential directory was not rejected");
    (match W.For_testing.workspace_branches ~base ~path:"missing" with
     | Error W.Branches_directory_unavailable -> ()
     | Ok _ | Error _ -> Alcotest.fail "missing directory became an empty list");
    (match W.For_testing.workspace_branches ~base ~path:"a.ml" with
     | Error W.Branches_directory_unavailable -> ()
     | Ok _ | Error _ -> Alcotest.fail "a file was read as a directory");
    rm_rf (Filename.concat base ".git");
    write_file (Filename.concat base ".git") "gitdir: missing-git-dir\n";
    match W.For_testing.workspace_branches ~base ~path:"" with
    | Error (W.Branches_failed _) -> ()
    | Ok _ | Error _ -> Alcotest.fail "Git failure became an empty list")

let worktrees_or_fail ~base ~path =
  match W.For_testing.workspace_worktrees ~base ~path with
  | Ok found -> found
  | Error W.Worktrees_invalid_path -> Alcotest.fail "unexpected invalid worktrees path"
  | Error W.Worktrees_directory_unavailable -> Alcotest.fail "worktrees directory unavailable"
  | Error W.Worktrees_repository_unavailable -> Alcotest.fail "worktrees repository unavailable"
  | Error (W.Worktrees_failed detail) -> Alcotest.fail detail

let mentions text needle =
  match Str.search_forward (Str.regexp_string needle) text 0 with
  | _ -> true
  | exception Not_found -> false

(* A linked worktree outside the workspace is listed by its last name only: the
   answer reaches clients that must not learn the host's directory layout. *)
let test_worktrees_list_names_and_never_paths () =
  with_temp_dir (fun parent ->
    let base = Filename.concat parent "ws" in
    mkdir_p base;
    catalog_git ~cwd:base [ "init"; "-b"; "main" ];
    commit_git ~cwd:base "first";
    let linked = Filename.concat parent "linked-tree" in
    catalog_git ~cwd:base [ "worktree"; "add"; linked; "-b"; "linked-branch" ];
    catalog_git ~cwd:base [ "worktree"; "lock"; linked ];
    let found = worktrees_or_fail ~base ~path:"" in
    check string "root stays workspace relative" "" found.worktrees_root;
    let json = W.For_testing.workspace_worktrees_json found in
    check bool "no host path in the answer" false
      (mentions (Yojson.Safe.to_string json) parent);
    match json with
    | `Assoc fields ->
        check bool "answer is not truncated" true
          (List.assoc_opt "truncated" fields = Some (`Bool false));
        (match List.assoc_opt "worktrees" fields with
         | Some (`List [ `Assoc main; `Assoc second ]) ->
             check bool "the main worktree comes first" true
               (List.assoc_opt "name" main = Some (`String "ws")
                && List.assoc_opt "main" main = Some (`Bool true)
                && List.assoc_opt "state" main = Some (`String "branch")
                && List.assoc_opt "branch" main = Some (`String "main")
                && List.assoc_opt "locked" main = Some (`Bool false));
             check bool "the linked worktree keeps its name, branch and lock" true
               (List.assoc_opt "name" second = Some (`String "linked-tree")
                && List.assoc_opt "main" second = Some (`Bool false)
                && List.assoc_opt "branch" second = Some (`String "linked-branch")
                && List.assoc_opt "locked" second = Some (`Bool true)
                && List.assoc_opt "prunable" second = Some (`Bool false));
             (match List.assoc_opt "head" second with
              | Some (`String head) ->
                  check int "the full commit id" 40 (String.length head)
              | Some _ | None -> Alcotest.fail "linked worktree has no head")
         | Some _ | None -> Alcotest.fail "expected two worktree rows")
    | _ -> Alcotest.fail "answer is not an object")

let test_worktrees_answer_decodes_in_the_tui () =
  with_temp_dir (fun parent ->
    let base = Filename.concat parent "ws" in
    mkdir_p base;
    catalog_git ~cwd:base [ "init"; "-b"; "main" ];
    commit_git ~cwd:base "first";
    let linked = Filename.concat parent "linked-tree" in
    catalog_git ~cwd:base [ "worktree"; "add"; "--detach"; linked ];
    catalog_git ~cwd:base [ "worktree"; "lock"; linked ];
    let json = W.For_testing.workspace_worktrees_json (worktrees_or_fail ~base ~path:"") in
    match Yojson.Safe.Util.(json |> member "worktrees" |> to_list) with
    | [ main; second ] ->
        let open Yojson.Safe.Util in
        check string "main name" "ws" (main |> member "name" |> to_string);
        check bool "main is first and on its branch" true
          ((main |> member "main" |> to_bool)
           && (main |> member "state" |> to_string = "branch")
           && (main |> member "branch" |> to_string = "main"));
        check string "linked name" "linked-tree" (second |> member "name" |> to_string);
        check bool "a detached worktree serializes as detached and locked" true
          ((second |> member "state" |> to_string = "detached")
           && (second |> member "locked" |> to_bool)
           && not (second |> member "main" |> to_bool))
    | other ->
        Alcotest.fail
          (Printf.sprintf "expected two worktrees, got %d" (List.length other)))

let test_worktrees_of_a_checkout_without_commit () =
  with_temp_dir (fun base ->
    catalog_git ~cwd:base [ "init"; "-b"; "main" ];
    let found = worktrees_or_fail ~base ~path:"" in
    match found.worktrees_list.wl_entries with
    | [ only ] ->
        check bool "an unborn branch is still the named branch" true
          (only.wt_state = Repo_git.Worktree_branch "main");
        check bool "the main worktree is marked" true only.wt_main
    | other ->
        Alcotest.fail
          (Printf.sprintf "expected one worktree, got %d" (List.length other)))

let test_worktrees_stop_at_workspace_and_keep_nested_prefix () =
  with_temp_dir (fun parent ->
    catalog_git ~cwd:parent [ "init"; "-b"; "main" ];
    commit_git ~cwd:parent "outer";
    let base = Filename.concat parent "keeper" in
    mkdir_p base;
    (match W.For_testing.workspace_worktrees ~base ~path:"" with
     | Error W.Worktrees_repository_unavailable -> ()
     | Ok _ | Error _ -> Alcotest.fail "worktrees borrowed the enclosing checkout");
    let repo = Filename.concat base "repos/example" in
    mkdir_p (Filename.concat repo "src");
    catalog_git ~cwd:repo [ "init"; "-b"; "main" ];
    commit_git ~cwd:repo "inner";
    let found = worktrees_or_fail ~base ~path:"repos/example/src" in
    check string "owning nested checkout" "repos/example" found.worktrees_root;
    check int "one worktree" 1 (List.length found.worktrees_list.wl_entries))

let test_worktrees_distinguish_empty_from_unavailable () =
  with_temp_dir (fun base ->
    catalog_git ~cwd:base [ "init"; "-b"; "main" ];
    write_file (Filename.concat base "a.ml") "let a = 1\n";
    (match W.For_testing.workspace_worktrees ~base ~path:".env" with
     | Error W.Worktrees_invalid_path -> ()
     | Ok _ | Error _ -> Alcotest.fail "confidential directory was not rejected");
    (match W.For_testing.workspace_worktrees ~base ~path:"missing" with
     | Error W.Worktrees_directory_unavailable -> ()
     | Ok _ | Error _ -> Alcotest.fail "missing directory became an empty list");
    (match W.For_testing.workspace_worktrees ~base ~path:"a.ml" with
     | Error W.Worktrees_directory_unavailable -> ()
     | Ok _ | Error _ -> Alcotest.fail "a file was read as a directory");
    rm_rf (Filename.concat base ".git");
    write_file (Filename.concat base ".git") "gitdir: missing-git-dir\n";
    match W.For_testing.workspace_worktrees ~base ~path:"" with
    | Error (W.Worktrees_failed _) -> ()
    | Ok _ | Error _ -> Alcotest.fail "Git failure became an empty list")

let search_or_fail ?(ignore_case = false) ~base ~path query =
  match W.For_testing.workspace_search ~base ~path ~query ~ignore_case with
  | Ok found -> found
  | Error W.Search_invalid_query -> Alcotest.fail "unexpected invalid search query"
  | Error W.Search_invalid_path -> Alcotest.fail "unexpected invalid search path"
  | Error W.Search_directory_unavailable -> Alcotest.fail "search directory unavailable"
  | Error W.Search_repository_unavailable -> Alcotest.fail "search repository unavailable"
  | Error (W.Search_failed detail) -> Alcotest.fail detail

let search_paths (found : W.workspace_search) =
  List.sort_uniq String.compare
    (List.map (fun (m : W.workspace_search_match) -> m.sm_path) found.search_matches)

let test_search_reports_only_files_the_reader_serves () =
  with_temp_dir (fun base ->
    with_temp_dir (fun outside ->
      catalog_git ~cwd:base [ "init"; "-b"; "main" ];
      write_file (Filename.concat base "src/selected.ml") "let needle = 1\n";
      write_file (Filename.concat base "elsewhere/other.ml") "let needle = 2\n";
      (* Git prints the name verbatim, newline included. *)
      write_file (Filename.concat base "elsewhere/new\nline.ml") "let needle = 3\n";
      (* The file reader refuses this one as too large, so the search must too. *)
      write_file (Filename.concat base "big.log")
        ("needle\n" ^ String.make (4 * 1024 * 1024) 'x' ^ "\n");
      write_file (Filename.concat base ".gitignore") "*.ignored\n";
      write_file (Filename.concat base "hidden.ignored") "needle ignored\n";
      write_file (Filename.concat base "tracked.ignored") "needle tracked\n";
      catalog_git ~cwd:base [ "add"; "--force"; "--"; "tracked.ignored" ];
      write_file (Filename.concat base ".env") "needle secret\n";
      write_file (Filename.concat base "keys/credentials.json") "needle secret\n";
      write_file (Filename.concat base ".masc/state") "needle internal\n";
      write_file (Filename.concat outside "secret") "needle outside\n";
      Unix.symlink (Filename.concat outside "secret") (Filename.concat base "escape");
      (* Both files exist: a POSIX backslash name must not report the slash name. *)
      write_file (Filename.concat base "src\\selected.ml") "needle different\n";
      let found = search_or_fail ~base ~path:"" "needle" in
      check string "root stays workspace relative" "" found.search_root;
      check (list string) "only files the file reader serves"
        [ "elsewhere/new\nline.ml"; "elsewhere/other.ml"; "src/selected.ml"
        ; "tracked.ignored" ]
        (search_paths found);
      (match W.For_testing.resolve_workspace_file base "big.log" with
       | Error _ -> Alcotest.fail "big.log should resolve"
       | Ok file ->
           check bool "the reader does refuse big.log" true
             (Result.is_error (W.For_testing.load_workspace_file_content file)));
      check bool "not truncated" false found.search_truncated;
      List.iter
        (fun (m : W.workspace_search_match) ->
          match W.For_testing.resolve_workspace_file base m.sm_path with
          | Error _ -> Alcotest.fail "search result cannot resolve for file reading"
          | Ok file ->
              match W.For_testing.load_workspace_file_content file with
              | Ok _ -> ()
              | Error _ -> Alcotest.fail "search result cannot be read")
        found.search_matches;
      let scoped = search_or_fail ~base ~path:"src" "needle" in
      check (list string) "directory scope narrows the search" [ "src/selected.ml" ]
        (search_paths scoped)))

let test_search_scope_stops_at_workspace_and_keeps_nested_prefix () =
  with_temp_dir (fun parent ->
    catalog_git ~cwd:parent [ "init"; "-b"; "main" ];
    write_file (Filename.concat parent "keeper/note.ml") "needle\n";
    let base = Filename.concat parent "keeper" in
    (match W.For_testing.workspace_search ~base ~path:"" ~query:"needle" ~ignore_case:false with
     | Error W.Search_repository_unavailable -> ()
     | Ok _ | Error _ -> Alcotest.fail "search borrowed the enclosing checkout");
    let repo = Filename.concat base "repos/example" in
    mkdir_p repo;
    catalog_git ~cwd:repo [ "init"; "-b"; "main" ];
    write_file (Filename.concat repo "src/one.ml") "needle one\n";
    write_file (Filename.concat repo "two.ml") "needle two\n";
    let found = search_or_fail ~base ~path:"repos/example/src" "needle" in
    check string "owning nested checkout" "repos/example" found.search_root;
    check (list string) "paths keep the Keeper bundle prefix and the directory scope"
      [ "repos/example/src/one.ml" ] (search_paths found))

let test_search_rejects_bad_queries_and_directories () =
  with_temp_dir (fun base ->
    catalog_git ~cwd:base [ "init"; "-b"; "main" ];
    write_file (Filename.concat base "a.ml") "needle\n";
    List.iter
      (fun (label, query) ->
        match W.For_testing.workspace_search ~base ~path:"" ~query ~ignore_case:false with
        | Error W.Search_invalid_query -> ()
        | Ok _ | Error _ -> Alcotest.fail (label ^ " was not rejected"))
      [ "empty", ""
      ; "one byte", "n"
      ; "line break", "nee\ndle"
      ; "carriage return", "nee\rdle"
      ; "NUL", "nee\000dle"
      ; "DEL", "nee\127dle"
      ; "too long", String.make 201 'a'
      ; "invalid UTF-8", "\xff\xfe"
      ];
    ignore (search_or_fail ~base ~path:"" (String.make 200 'a'));
    ignore (search_or_fail ~base ~path:"" "ne");
    ignore (search_or_fail ~base ~path:"" "a\tb");
    (match W.For_testing.workspace_search ~base ~path:".env" ~query:"needle" ~ignore_case:false with
     | Error W.Search_invalid_path -> ()
     | Ok _ | Error _ -> Alcotest.fail "confidential search directory was not rejected");
    (match W.For_testing.workspace_search ~base ~path:"missing" ~query:"needle" ~ignore_case:false with
     | Error W.Search_directory_unavailable -> ()
     | Ok _ | Error _ -> Alcotest.fail "missing directory became an empty search");
    (match W.For_testing.workspace_search ~base ~path:"a.ml" ~query:"needle" ~ignore_case:false with
     | Error W.Search_directory_unavailable -> ()
     | Ok _ | Error _ -> Alcotest.fail "a file was searched as a directory");
    check (list string) "no match is an answer, not an error" []
      (search_paths (search_or_fail ~base ~path:"" "absent-text")))

let test_search_is_fixed_string_and_honours_ignore_case () =
  with_temp_dir (fun base ->
    catalog_git ~cwd:base [ "init"; "-b"; "main" ];
    write_file (Filename.concat base "a.ml") "Needle (x) .*\n";
    check (list string) "case sensitive by default" []
      (search_paths (search_or_fail ~base ~path:"" "needle"));
    check (list string) "ignore_case matches" [ "a.ml" ]
      (search_paths (search_or_fail ~ignore_case:true ~base ~path:"" "needle"));
    check (list string) "regex characters are literal" [ "a.ml" ]
      (search_paths (search_or_fail ~base ~path:"" "(x) .*"));
    check (list string) "a pattern is not interpreted" []
      (search_paths (search_or_fail ~base ~path:"" "Nee.le")))

let test_search_lines_are_valid_utf8_within_the_byte_limit () =
  with_temp_dir (fun base ->
    catalog_git ~cwd:base [ "init"; "-b"; "main" ];
    let repeat count piece = String.concat "" (List.init count (fun _ -> piece)) in
    write_file (Filename.concat base "wide.txt") ("needle" ^ repeat 200 "\xea\xb0\x80" ^ "\n");
    write_file (Filename.concat base "emoji.txt") ("needle" ^ repeat 100 "\xf0\x9f\x98\x80" ^ "\n");
    write_file (Filename.concat base "broken.txt") "needle \xff\xfe tail\n";
    let found = search_or_fail ~base ~path:"" "needle" in
    let text_of path =
      match
        List.find_opt (fun (m : W.workspace_search_match) -> String.equal m.sm_path path)
          found.search_matches
      with
      | Some m -> m.sm_text
      | None -> Alcotest.fail ("missing match in " ^ path)
    in
    check int "3-byte characters fill the limit exactly" 300
      (String.length (text_of "wide.txt"));
    check int "a 4-byte character is not cut in half" 298
      (String.length (text_of "emoji.txt"));
    check string "invalid bytes become U+FFFD" "needle \xef\xbf\xbd\xef\xbf\xbd tail"
      (text_of "broken.txt");
    List.iter
      (fun (m : W.workspace_search_match) ->
        check bool (m.sm_path ^ " is valid UTF-8") true (String.is_valid_utf_8 m.sm_text))
      found.search_matches)

let test_search_says_so_when_one_file_hit_the_per_file_cap () =
  with_temp_dir (fun base ->
    catalog_git ~cwd:base [ "init"; "-b"; "main" ];
    write_file (Filename.concat base "many.txt")
      (String.concat "" (List.init 25 (fun line -> Printf.sprintf "needle %d\n" line)));
    let found = search_or_fail ~base ~path:"" "needle" in
    check int "git stops reading the file at 20 rows" 20 (List.length found.search_matches);
    check bool "the per-file cap is reported" true found.search_truncated)

let test_search_caps_the_answer_and_says_so () =
  with_temp_dir (fun base ->
    catalog_git ~cwd:base [ "init"; "-b"; "main" ];
    (* git grep stops at 20 lines per file, so 11 files make 220 readable rows. *)
    for file = 1 to 11 do
      write_file (Filename.concat base (Printf.sprintf "f%02d.txt" file))
        (String.concat "" (List.init 25 (fun line -> Printf.sprintf "needle %d\n" line)))
    done;
    let found = search_or_fail ~base ~path:"" "needle" in
    check int "answer is capped" 200 (List.length found.search_matches);
    check bool "the cap is reported" true found.search_truncated)

let localhost_authority () =
  match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "invalid localhost test authority"

(* Use the production router and file reader: a surviving project file must
   never stand in for the selected scope after that scope was read. *)
let workspace_http_response ?(meth = "GET") ?(body = "") ?(headers = []) ~router target =
  Server_request_authority.with_current (localhost_authority ()) (fun () ->
    let output = Buffer.create 1024 in
    let connection = Httpun.Server_connection.create (fun reqd ->
      Masc.Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Masc.Http_reqd.of_httpun reqd)) in
    let extra_headers =
      List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
      |> String.concat ""
    in
    let raw = Printf.sprintf "%s %s HTTP/1.0\r\nHost: localhost:8935\r\n%sContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
        meth target extra_headers (String.length body) body in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw) raw in
    ignore (Httpun.Server_connection.read_eof connection input ~off:0
              ~len:(Bigstringaf.length input));
    let rec drain () =
      match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
          let written = List.fold_left (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
            Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
            total + iov.len) 0 iovecs in
          Httpun.Server_connection.report_write_result connection (`Ok written);
          drain ()
      | `Yield when Buffer.length output = 0 ->
          let ready, resolve = Eio.Promise.create () in
          Httpun.Server_connection.yield_writer connection
            (fun () -> Eio.Promise.resolve resolve ());
          Eio.Promise.await ready;
          drain ()
      | `Yield | `Close _ -> ()
    in
    drain ();
    let raw = Buffer.contents output in
    let boundary = Str.search_forward (Str.regexp_string "\r\n\r\n") raw 0 in
    let status = int_of_string (List.nth (String.split_on_char ' ' raw) 1) in
    status, Yojson.Safe.from_string
      (String.sub raw (boundary + 4) (String.length raw - boundary - 4)))

let docker_sandbox = "sandbox_profile = \"docker\"\nsandbox_image = \"base\"\n"

(* The folder of a Keeper called [name] on this host, with the declaration and
   the metadata the server finds it by. Each case registers whose Keeper it is. *)
let keeper_root ?(sandbox = docker_sandbox) ~(config : Masc.Workspace.config) name =
  let valid = function Ok value -> value | Error detail -> fail detail in
  write_file
    (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:config.base_path name)
    ("[keeper]\ninstructions = \"Scoped file read fixture\"\n" ^ sandbox);
  let meta = valid (Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String name])) in
  valid (Masc.Keeper_meta_store.replace_snapshot config meta);
  match Masc.Keeper_meta_store.read_effective_meta config name with
  | Ok (Some effective) ->
      let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config effective in
      mkdir_p root;
      root
  | Ok None -> fail "fixture Keeper metadata is unavailable"
  | Error detail -> failf "fixture Keeper configuration: %s" detail

type lost_file_scope =
  | Repository_scope of [ `Registration | `Directory ]
  | Keeper_scope of [ `Metadata | `Directory ]

let check_workspace_http_status label expected status body =
  if status <> expected then
    failf "%s: expected HTTP %d, received HTTP %d; body: %s"
      label expected status (Yojson.Safe.to_string body)

let test_file_read_rejects_lost_scope lost () =
  let old_state = Server_auth.For_testing.snapshot_server_state () in
  let old_startup = Masc.Server_startup_state.snapshot () in
  let old_fs = Fs_compat.get_fs_opt () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state old_state;
      Masc.Server_startup_state.For_testing.restore old_startup;
      match old_fs with
      | Some fs -> Fs_compat.set_fs fs
      | None -> Fs_compat.clear_fs ())
    (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio_context.with_test_env ~net:(Eio.Stdenv.net env)
        ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
        (fun () -> with_temp_dir (fun base_path ->
          Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
            let valid = function Ok value -> value | Error detail -> fail detail in
            Masc.Board.reset_global_for_test ();
            Masc.Board_dispatch.reset_for_test ();
            let state = Masc.Mcp_server.create_state_eio ~sw
              ~proc_mgr:(Eio.Stdenv.process_mgr env) ~fs:(Eio.Stdenv.fs env)
              ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env)
              ~net:(Eio.Stdenv.net env) ~base_path in
            let config = Masc.Mcp_server.workspace_config state in
            ignore (Masc.Workspace.init config ~agent_name:None);
            Masc.Mcp_server.For_testing.await_publication_recovery_initialization state;
            let admin_get = Masc_test_rbac_fixture.admin_headers fx in
            let admin_post =
              Masc_test_rbac_fixture.admin_headers ~origin:"http://localhost:8935" ~unsafe:true fx
            in
            Server_auth.For_testing.restore_server_state (Some state);
            Masc.Server_startup_state.mark_state_ready ();
            let path = "src/selected.ml" in
            let project_content = "let project_file = true\n" in
            let selected_content = "let selected_scope = true\n" in
            write_file (Filename.concat base_path path) project_content;
            let root, scope, withdraw =
              match lost with
              | Repository_scope removed ->
                  let root = Filename.concat base_path "checkout" in
                  mkdir_p root;
                  let repository : Repo_manager_types.repository =
                    { id = "selected"; name = "selected";
                      url = valid (Repo_manager_types.Git_url.of_string root);
                      local_path = root; aliases = [];
                      default_branch = None; keepers = [];
                      status = Repo_manager_types.Active; auto_sync = false;
                      sync_interval = Repo_manager_types.Sync_interval.zero;
                      created_at = Int64.zero; updated_at = Int64.zero } in
                  valid (Repo_store.save_all ~base_path [repository]);
                  let withdraw () = match removed with
                    | `Registration -> valid (Repo_store.remove ~base_path repository.id)
                    | `Directory -> rm_rf root in
                  root, "repo_id=selected", withdraw
              | Keeper_scope removed ->
                  let name = "selected" in
                  Masc_test_rbac_fixture.register_operator_keeper fx name;
                  let root = keeper_root ~config name in
                  let withdraw () = match removed with
                    | `Metadata -> valid (Masc.Keeper_meta_store.remove_snapshot config ~name)
                    | `Directory -> rm_rf root in
                  root, "keeper=" ^ name, withdraw
            in
            catalog_git ~cwd:root ["init"; "-b"; "main"];
            write_file (Filename.concat root path) selected_content;
            let encode = Uri.pct_encode ~component:`Query_value in
            let binding = "expected_base_path=" ^ encode (Unix.realpath base_path)
              ^ "&expected_masc_root=" ^ encode (Unix.realpath (Masc.Workspace.masc_dir config)) in
            let router = W.add_routes (Masc.Http_server_eio.Router.create ()) in
            let request route path = workspace_http_response ~headers:admin_get ~router
                (route ^ "?path=" ^ encode path ^ "&" ^ scope ^ "&" ^ binding) in
            let status, catalog = request "/api/v1/workspace/files" "" in
            (match lost with
             | Repository_scope _ ->
                 check_workspace_http_status "selected scope catalog succeeds" 200 status catalog;
                 check (list string) "catalog preserves selected file path" [path]
                   Yojson.Safe.Util.(catalog |> member "files" |> to_list |> List.map to_string)
             | Keeper_scope _ ->
                 (* The catalog lists files with git, and git does not run on
                    the host over a Keeper playground (#57172). The playground
                    is still read and written as files below. *)
                 check_workspace_http_status "Keeper scope catalog refuses host git" 501 status catalog;
                 check string "Keeper scope catalog says git did not run"
                   Server_refusal.Code.(to_string (Workspace Workspace_keeper_git_not_run))
                   Yojson.Safe.Util.(catalog |> member "code" |> to_string));
            let status, body = request "/api/v1/workspace/file" path in
            check_workspace_http_status "selected scope file succeeds" 200 status body;
            check string "reads the selected scope, not its project namesake" selected_content
              Yojson.Safe.Util.(body |> member "content" |> to_string);
            let expected_revision = Yojson.Safe.Util.(body |> member "revision" |> to_string) in
            let save content expected_revision =
              let body = Yojson.Safe.to_string (`Assoc ["path", `String path;
                "expected_revision", `String expected_revision; "content", `String content;
                "expected_workspace", `Assoc ["base_path", `String (Unix.realpath base_path);
                  "masc_root", `String (Unix.realpath (Masc.Workspace.masc_dir config))]]) in
              workspace_http_response ~meth:"POST" ~body ~headers:admin_post ~router ("/api/v1/workspace/file?" ^ scope) in
            let edited_content = "let selected_scope = \"edited\"\n" in
            let status, saved = save edited_content expected_revision in
            check_workspace_http_status "selected scope save succeeds" 200 status saved;
            let status, edited = request "/api/v1/workspace/file" path in
            check_workspace_http_status "saved selected file rereads" 200 status edited;
            check string "write reaches the selected scope" edited_content
              Yojson.Safe.Util.(edited |> member "content" |> to_string);
            withdraw ();
            let status, refused = save "must not reach project\n"
                Yojson.Safe.Util.(saved |> member "revision" |> to_string) in
            check_workspace_http_status "lost scope cannot write its project namesake" 404 status refused;
            let status, body = request "/api/v1/workspace/file" path in
            check_workspace_http_status "lost scope cannot read its project namesake" 404 status body;
            check bool "scope refusal carries no file content" true
              (Yojson.Safe.Util.member "content" body = `Null);
            let status, body = request "/api/v1/workspace/files" "" in
            check_workspace_http_status "catalog and selected file agree on unavailable scope" 404 status body;
            List.iter
              (fun route ->
                let status, body = request route path in
                check_workspace_http_status
                  (route ^ " refuses unavailable scope instead of falling back to project")
                  404 status body)
              [ "/api/v1/workspace/children"
              ; "/api/v1/git/blame"
              ; "/api/v1/git/log"
              ; "/api/v1/git/diff"
              ];
            let status, body = workspace_http_response ~headers:admin_get ~router
                ("/api/v1/workspace/file?path=" ^ encode path ^ "&" ^ binding) in
            check_workspace_http_status "explicit project reading remains available" 200 status body;
            check string "the same-named project file really exists" project_content
              Yojson.Safe.Util.(body |> member "content" |> to_string)))))

(* The production router over a fresh project workspace. [get ~headers route
   params] sends a GET with the workspace precondition bound. *)
let with_workspace_routes f =
  let old_state = Server_auth.For_testing.snapshot_server_state () in
  let old_startup = Masc.Server_startup_state.snapshot () in
  let old_fs = Fs_compat.get_fs_opt () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state old_state;
      Masc.Server_startup_state.For_testing.restore old_startup;
      match old_fs with
      | Some fs -> Fs_compat.set_fs fs
      | None -> Fs_compat.clear_fs ())
    (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio_context.with_test_env ~net:(Eio.Stdenv.net env)
        ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
        (fun () -> with_temp_dir (fun base_path ->
          Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
            Masc.Board.reset_global_for_test ();
            Masc.Board_dispatch.reset_for_test ();
            let state = Masc.Mcp_server.create_state_eio ~sw
              ~proc_mgr:(Eio.Stdenv.process_mgr env) ~fs:(Eio.Stdenv.fs env)
              ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env)
              ~net:(Eio.Stdenv.net env) ~base_path in
            let config = Masc.Mcp_server.workspace_config state in
            ignore (Masc.Workspace.init config ~agent_name:None);
            Masc.Mcp_server.For_testing.await_publication_recovery_initialization state;
            Server_auth.For_testing.restore_server_state (Some state);
            Masc.Server_startup_state.mark_state_ready ();
            let encode = Uri.pct_encode ~component:`Query_value in
            let binding = "expected_base_path=" ^ encode (Unix.realpath base_path)
              ^ "&expected_masc_root=" ^ encode (Unix.realpath (Masc.Workspace.masc_dir config)) in
            let router = W.add_routes (Masc.Http_server_eio.Router.create ()) in
            let get ~headers route params =
              workspace_http_response ~headers ~router
                (route ^ "?" ^ binding
                 ^ String.concat "" (List.map (fun (key, value) -> "&" ^ key ^ "=" ^ encode value) params))
            in
            f ~fx ~state ~get))))

(* The same routes, read as a Worker holding [CanReadState]. *)
let with_workspace_read_routes f =
  with_workspace_routes (fun ~fx ~state:(_ : Masc.Mcp_server.server_state) ~get ->
    f ~base_path:fx.base_path
      ~get:(get ~headers:(Masc_test_rbac_fixture.pat_headers fx.worker_pat)))

(* A Keeper's working files open to its owner and to an Admin session. Anyone
   else gets, on every route, the whole answer of a name no Keeper has, so the
   answer does not say that the Keeper exists. *)
let test_keeper_files_open_only_to_who_may_open_them () =
  with_workspace_routes (fun ~fx ~state ~get ->
    let config = Masc.Mcp_server.workspace_config state in
    let operator_keeper = "operator-keeper" in
    let admins_keeper = "admins-own-keeper" in
    let members_keeper = "members-own-keeper" in
    Masc_test_rbac_fixture.register_operator_keeper fx operator_keeper;
    List.iter
      (fun (owner, name) ->
        Masc_test_rbac_fixture.create_person_keeper fx ~owner ~keeper_id:name ~engine_name:name)
      [ fx.admin_user_id, admins_keeper; fx.worker_user_id, members_keeper ];
    let path = "src/notes.ml" in
    let content name = Printf.sprintf "let written_by = %S\n" name in
    List.iter
      (fun name -> write_file (Filename.concat (keeper_root ~config name) path) (content name))
      [ operator_keeper; admins_keeper; members_keeper ];
    let member_session = Masc_test_rbac_fixture.worker_headers fx in
    let admin_session = Masc_test_rbac_fixture.admin_headers fx in
    let read_state_pat =
      match
        Authz_pat.issue fx.zone ~user_id:fx.worker_user_id
          ~draw:(fun () -> "pat-workspace-read-state")
          ~scope:
            { Authz_types.Authorization_scope.all with
              allowed_effects =
                Authz_types.Effect_scope.only
                  (Authz_types.Effect.Set.singleton Authz_types.Effect.Read_state)
            }
          ~expires_at_ms:None
      with
      | Ok pat -> Masc_test_rbac_fixture.pat_headers pat
      | Error error -> fail (Authz_write.error_to_string error)
    in
    let refused who headers keeper =
      List.iter
        (fun (route, params) ->
          let read name = get ~headers route (("keeper", name) :: params) in
          let status, body = read "no-such-keeper" in
          check_workspace_http_status (route ^ ": a name no Keeper has") 404 status body;
          check (pair int (testable Yojson.Safe.pp Yojson.Safe.equal))
            (Printf.sprintf "%s: %s gets the answer of a name no Keeper has" route who)
            (status, body) (read keeper))
        [ "/api/v1/workspace/files", [ "path", "" ]
        ; "/api/v1/workspace/children", [ "path", "" ]
        ; "/api/v1/workspace/search", [ "path", ""; "q", "written_by" ]
        ; "/api/v1/workspace/file", [ "path", path ]
        ; "/api/v1/git/branches", [ "path", "" ]
        ; "/api/v1/git/worktrees", [ "path", "" ]
        ; "/api/v1/git/status", []
        ; "/api/v1/git/checkouts", []
        ; "/api/v1/git/changes", [ "path", "" ]
        ; "/api/v1/git/blame", [ "path", path ]
        ; "/api/v1/git/log", [ "path", path ]
        ; "/api/v1/git/diff", [ "path", path ]
        ]
    in
    let opens who headers keeper =
      let status, body =
        get ~headers "/api/v1/workspace/file" [ "keeper", keeper; "path", path ]
      in
      check_workspace_http_status (who ^ " opens the Keeper's file") 200 status body;
      check string (who ^ " reads the file of the Keeper that was named") (content keeper)
        Yojson.Safe.Util.(body |> member "content" |> to_string)
    in
    refused "a Member on an Operator Keeper" member_session operator_keeper;
    refused "a Member on another person's Keeper" member_session admins_keeper;
    refused "the owner's PAT without Manage_own_keeper" read_state_pat members_keeper;
    opens "the owner" member_session members_keeper;
    opens "the owner's PAT" (Masc_test_rbac_fixture.pat_headers fx.worker_pat) members_keeper;
    opens "an Admin session on a person's Keeper" admin_session members_keeper;
    opens "an Admin session on an Operator Keeper" admin_session operator_keeper;
    (* No gate bound a caller to this fiber. *)
    match
      W.resolve_workspace_base ~state
        ~uri:(Uri.of_string ("/api/v1/workspace/file?keeper=" ^ members_keeper))
    with
    | (_ : string), `KeeperUnknown (_ : string) -> ()
    | (_ : string), _ -> fail "a Keeper's folder opened with no caller")

(* The console lines logged while [f] runs. *)
let with_logged_lines f =
  let lines = ref [] in
  Console_sink.For_testing.reset ();
  Console_sink.For_testing.set_writer (Some (fun line -> lines := line :: !lines));
  Fun.protect ~finally:Console_sink.For_testing.reset (fun () ->
    f (fun () -> !lines))

let logged lines needle =
  List.exists (fun line -> String_util.contains_substring line needle) lines

let check_fixed_internal_error label status body =
  check_workspace_http_status label 500 status body;
  check (testable Yojson.Safe.pp Yojson.Safe.equal)
    (label ^ ": the body is the fixed sentence of every 500")
    (`Assoc [ ("ok", `Bool false)
            ; ("error", `String Masc.Http_error_body.internal_server_error) ])
    body

(* Git's own words about a failed read stay in the server log (#48500). The
   detail each route used to answer with is computed first, from the same
   checkout, so the case also proves the log keeps the reason the body drops. *)
let test_failed_git_reads_answer_a_fixed_500 () =
  with_workspace_read_routes (fun ~base_path ~get ->
    write_file (Filename.concat base_path ".git") "gitdir: missing-git-dir\n";
    let base = base_path in
    (* [base] is the project root the routes resolve for a request without
       [repo_id] or [keeper]. *)
    let failures =
      [ ( "/api/v1/workspace/files", [ ("path", "") ]
        , match W.For_testing.workspace_file_catalog ~base ~path:"" with
          | Error (W.Catalog_scan_failed detail) -> detail
          | Ok _ | Error _ -> fail "a broken checkout did not fail its file scan" )
      ; ( "/api/v1/git/branches", [ ("path", "") ]
        , match W.For_testing.workspace_branches ~base ~path:"" with
          | Error (W.Branches_failed detail) -> detail
          | Ok _ | Error _ -> fail "a broken checkout did not fail its branch list" )
      ; ( "/api/v1/git/worktrees", [ ("path", "") ]
        , match W.For_testing.workspace_worktrees ~base ~path:"" with
          | Error (W.Worktrees_failed detail) -> detail
          | Ok _ | Error _ -> fail "a broken checkout did not fail its worktree list" )
      ; ( "/api/v1/workspace/search", [ ("path", ""); ("q", "needle") ]
        , match W.For_testing.workspace_search ~base ~path:"" ~query:"needle" ~ignore_case:false with
          | Error (W.Search_failed detail) -> detail
          | Ok _ | Error _ -> fail "a broken checkout did not fail its search" )
      ; ( "/api/v1/git/status", []
        , match Repo_git.status_snapshot_at ~local_path:base () with
          | Error detail -> detail
          | Ok _ -> fail "a broken checkout did not fail its status" )
      ]
    in
    List.iter
      (fun (route, params, detail) ->
        with_logged_lines (fun lines ->
          let status, body = get route params in
          check_fixed_internal_error route status body;
          check bool (route ^ ": the withheld detail is logged") true
            (logged (lines ()) detail)))
      failures)

let test_file_attribution_requires_a_readable_history () =
  with_workspace_read_routes (fun ~base_path ~get ->
    let path = Filename.concat base_path "notes.txt" in
    let blame () = get "/api/v1/git/blame" [ "path", "notes.txt" ] in
    let spans () =
      let status, body = blame () in
      check_workspace_http_status "file attribution" 200 status body;
      Yojson.Safe.Util.to_list body
    in
    let run = catalog_git ~cwd:base_path in
    run [ "init"; "-b"; "main" ];
    write_file path "first\n";
    check int "no commit" 0 (List.length (spans ()));
    commit_git ~cwd:base_path "empty";
    check int "untracked" 0 (List.length (spans ()));
    let commit date =
      run [ "add"; "--"; "notes.txt" ];
      run [ "-c"; "user.name=Tester"; "-c"; "user.email=tester@example.com"
          ; "commit"; "--date=" ^ date; "-m"; "add a line" ]
    in
    commit "2023-01-01T00:00:00Z";
    write_file path "first\nsecond\n";
    commit "2024-01-01T00:00:00Z";
    write_file path "first\nsecond\nthird\n";
    (match spans () with
     | [ a; b; local ] ->
       let open Yojson.Safe.Util in
       check string "actual author" "Tester" (member "author" a |> to_string);
       check bool "the author is not a Keeper identity" false (List.mem_assoc "keeper_id" (to_assoc a));
       check bool "same author keeps each commit time" true
         (to_int (member "timestamp_ms" a) < to_int (member "timestamp_ms" b));
       check string "local change" "uncommitted" (member "kind" local |> to_string)
     | _ -> fail "expected one span for each version");
    write_file (Filename.concat base_path ".git/refs/heads/main") "not a commit\n";
    let status, body = blame () in
    check_fixed_internal_error "a broken checkout cannot report an empty blame" status body)

(* Git's log exits 128 for a branch with no commit yet and for one it cannot
   read. Only the first is an empty history. *)
let test_a_log_that_failed_is_not_an_empty_history () =
  with_workspace_read_routes (fun ~base_path ~get ->
    let log () = get "/api/v1/git/log" [ ("path", "notes.txt") ] in
    let check_commits label expected =
      let status, body = log () in
      check_workspace_http_status label 200 status body;
      check int label expected
        Yojson.Safe.Util.(member "commits" body |> to_list |> List.length)
    in
    catalog_git ~cwd:base_path [ "init"; "-b"; "main" ];
    write_file (Filename.concat base_path "notes.txt") "one\n";
    check_commits "before the first commit" 0;
    commit_git ~cwd:base_path "another file's";
    check_commits "a file no commit holds" 0;
    catalog_git ~cwd:base_path [ "add"; "--"; "notes.txt" ];
    catalog_git ~cwd:base_path
      [ "-c"; "user.name=tester"; "-c"; "user.email=tester@example.com"; "commit"
      ; "--author=Alpha\tBeta <author@example.com>"; "-m"; "two\twords" ];
    let status, body = log () in
    check_workspace_http_status "the file's history" 200 status body;
    (match Yojson.Safe.Util.(member "commits" body |> to_list) with
     | [ item ] ->
       check string "author's tab" "Alpha\tBeta" Yojson.Safe.Util.(member "author" item |> to_string);
       check string "subject's tab" "two\twords" Yojson.Safe.Util.(member "subject" item |> to_string)
     | _ -> fail "expected the file's one commit");
    write_file (Filename.concat base_path ".git/refs/heads/main") "not a commit\n";
    let status, body = log () in
    check_fixed_internal_error "a branch that names no commit" status body)

(* The runner a server starts with. Without it a program's output comes back
   as one that may be cut, and no guest can be read as absent from it. *)
let with_process_runner (state : Masc.Mcp_server.server_state) f =
  match state.proc_mgr, state.fs, state.clock with
  | Some proc_mgr, Some fs, Some clock ->
    let base_path = (Masc.Mcp_server.workspace_config state).base_path in
    Process_eio.init ~cwd_default:Eio.Path.(fs / base_path) ~proc_mgr ~clock;
    Fun.protect ~finally:Process_eio.reset_for_testing f
  | None, _, _ | _, None, _ | _, _, None -> fail "the fixture's server has its Eio handles"

(* A guest that is not running and one whose runtime does not answer are two
   facts, and every read of the Keeper's tree says which it met. *)
let test_a_stopped_sandbox_is_told_from_one_not_read () =
  with_workspace_routes (fun ~fx ~state ~get ->
    with_process_runner state @@ fun () ->
    let name = "guest-keeper" in
    Masc_test_rbac_fixture.register_operator_keeper fx name;
    let (_ : string) =
      keeper_root ~config:(Masc.Mcp_server.workspace_config state) name
        ~sandbox:
          "sandbox_profile = \"microvm\"\nmicrovm_backend = \"apple_container\"\nsandbox_image = \"base\"\n"
    in
    with_temp_dir (fun bin ->
      let runtime_answers = Filename.concat bin "runtime-answers" in
      let cli = Filename.concat bin "container" in
      write_file cli
        (Printf.sprintf
           "#!/bin/sh\nif [ \"$1\" = list ] && [ -e %s ]; then echo '[]'; exit 0; fi\nexit 1\n"
           (Filename.quote runtime_answers));
      Unix.chmod cli 0o755;
      let search_path = bin ^ ":" ^ Option.value ~default:"" (Sys.getenv_opt "PATH") in
      Masc_test_deps.with_process_env "PATH" (Some search_path) (fun () ->
        let check_each guest code =
          List.iter
            (fun (route, path) ->
              let label = guest ^ ", " ^ route in
              let status, body =
                get ~headers:(Masc_test_rbac_fixture.admin_headers fx) route
                  [ "keeper", name; "path", path ]
              in
              check_workspace_http_status label 503 status body;
              check string label
                (Server_refusal.Code.to_string (Server_refusal.Code.Workspace code))
                Yojson.Safe.Util.(member "code" body |> to_string))
            [ "/api/v1/workspace/children", ""
            ; "/api/v1/workspace/file", "repo/a.ml"
            ; "/api/v1/git/log", "repo/a.ml"
            ; "/api/v1/git/diff", "repo/a.ml"
            ; "/api/v1/git/checkouts", ""
            ; "/api/v1/git/changes", "repo"
            ]
        in
        check_each "a runtime that does not answer" Server_refusal.Code.Workspace_sandbox_not_read;
        write_file runtime_answers "";
        check_each "no such guest" Server_refusal.Code.Workspace_sandbox_not_running)))

(* A row of a diff does not say which file it is from, so a folder or a pattern
   as the path would show the lines of files the file reader refuses. *)
let test_a_diff_is_of_the_asked_file_alone () =
  with_workspace_read_routes (fun ~base_path ~get ->
    let write ~notes ~secret =
      write_file (Filename.concat base_path "notes.txt") notes;
      write_file (Filename.concat base_path "config/.env") secret
    in
    let commit message =
      catalog_git ~cwd:base_path [ "add"; "-f"; "--"; "notes.txt"; "config/.env" ];
      commit_git ~cwd:base_path message
    in
    catalog_git ~cwd:base_path [ "init"; "-b"; "main" ];
    write ~notes:"one\n" ~secret:"first\n";
    commit "base";
    write ~notes:"two\n" ~secret:"second\n";
    commit "change";
    let object_name revision =
      match Repo_git.run_git ~cwd:base_path [ "rev-parse"; revision ] with
      | Ok [ name ] -> name
      | Ok _ -> fail "one object name expected"
      | Error detail -> fail detail
    in
    let change = object_name "HEAD" in
    write ~notes:"three\n" ~secret:"third\n";
    let changed_lines body =
      Yojson.Safe.Util.(
        member "unified" body |> to_list
        |> List.filter_map (fun row ->
          Option.map
            (fun text -> to_string (member "kind" row) ^ " " ^ text)
            (to_string_option (member "text" row))))
    in
    List.iter
      (fun (comparison, params, expected) ->
        let diff path = get "/api/v1/git/diff" (("path", path) :: params) in
        let status, body = diff "notes.txt" in
        check_workspace_http_status comparison 200 status body;
        check (list string) comparison expected (changed_lines body);
        List.iter
          (fun folder ->
            let status, body = diff folder in
            check_workspace_http_status (comparison ^ ", folder " ^ folder) 400 status body)
          [ "config"; "config/" ];
        List.iter
          (fun pattern ->
            let label = comparison ^ ", pattern " ^ pattern in
            let status, body = diff pattern in
            check_workspace_http_status label 200 status body;
            check (list string) label [] (changed_lines body))
          [ "*"; ":/"; "[n]otes.txt" ])
      [ "the working tree", [], [ "delete two"; "add three" ]
      ; "the working tree since a revision", [ ("base_ref", "HEAD~1") ], [ "delete one"; "add three" ]
      ; "one commit", [ ("commit", change) ], [ "delete one"; "add two" ]
      ];
    (* What another path was committed with is no side of the comparison. *)
    let folder = object_name "HEAD:config" in
    List.iter
      (fun (label, base_ref) ->
        let status, body =
          get "/api/v1/git/diff" [ ("path", "notes.txt"); ("base_ref", base_ref) ]
        in
        check_workspace_http_status label 400 status body)
      [ "another file's contents", object_name "HEAD:config/.env"
      ; "a folder", folder
      ; "a range from a folder", folder ^ "..HEAD"
      ])

(* A tab opened before [Repository.id] became the GraphQL id sends that id as
   [repo_id]. It names no repository, and the project's status must not answer
   in its place. *)
let test_git_status_refuses_a_graphql_id () =
  with_workspace_read_routes (fun ~base_path ~get ->
    catalog_git ~cwd:base_path [ "init"; "-b"; "main" ];
    let repository : Repo_manager_types.repository =
      { id = "masc"; name = "masc"
      ; url =
          Result.get_ok
            (Repo_manager_types.Git_url.of_string "https://github.com/example/masc.git")
      ; local_path = base_path; aliases = []
      ; default_branch = None; keepers = []
      ; status = Repo_manager_types.Active; auto_sync = false
      ; sync_interval = Repo_manager_types.Sync_interval.zero
      ; created_at = 0L; updated_at = 0L }
    in
    (match Repo_store.save_all ~base_path [ repository ] with
     | Ok () -> ()
     | Error detail -> fail detail);
    let read label expected repo_id =
      let status, body = get "/api/v1/git/status" [ ("repo_id", repo_id) ] in
      check_workspace_http_status label expected status body
    in
    read "the repository id is read" 200 "masc";
    read "its GraphQL id is refused" 404
      Masc.Graphql_node_ref.(encode (Repository "masc")))

(* A stored row can name a Keeper's folder, which its sandbox writes: git does
   not work there on this host, and the tree is not the repository's to show. *)
let test_a_repository_in_a_keepers_folder_is_not_opened () =
  with_workspace_read_routes (fun ~base_path ~get ->
    let checkout = Filename.concat base_path ".masc/playground/docker/analyst/repos/masc" in
    mkdir_p checkout;
    catalog_git ~cwd:checkout [ "init"; "-b"; "main" ];
    write_file (Filename.concat checkout "notes.txt") "one\n";
    let repository : Repo_manager_types.repository =
      { id = "masc"; name = "masc"
      ; url =
          Result.get_ok
            (Repo_manager_types.Git_url.of_string "https://github.com/example/masc.git")
      ; local_path = checkout; aliases = []
      ; default_branch = None; keepers = []
      ; status = Repo_manager_types.Active; auto_sync = false
      ; sync_interval = Repo_manager_types.Sync_interval.zero
      ; created_at = 0L; updated_at = 0L }
    in
    (match Repo_store.save_all ~base_path [ repository ] with
     | Ok () -> ()
     | Error detail -> fail detail);
    List.iter
      (fun (route, params) ->
        let status, body = get route (("repo_id", "masc") :: params) in
        check_workspace_http_status route 404 status body)
      [ "/api/v1/git/status", []
      ; "/api/v1/workspace/files", [ ("path", "") ]
      ; "/api/v1/workspace/file", [ ("path", "notes.txt") ]
      ])

(* A search git abandons midway, the way the inspection deadline stops it,
   exits with nothing on standard error; what it had printed is the rows it
   found. Here that is a line of a tracked [.env], which the file reader refuses
   to serve, so it reaches neither the client nor the log. *)
let test_search_stopped_midway_keeps_found_lines_out () =
  with_workspace_read_routes (fun ~base_path ~get ->
    catalog_git ~cwd:base_path [ "init"; "-b"; "main" ];
    let secret = "value-only-in-the-env-file" in
    write_file (Filename.concat base_path ".env") ("LEAKCHECK=" ^ secret ^ "\n");
    catalog_git ~cwd:base_path [ "add"; "--"; ".env" ];
    let inherited_path =
      match Sys.getenv_opt "PATH" with
      | Some path -> path
      | None -> fail "PATH is unset"
    in
    let real_git =
      match
        List.find_opt
          (fun dir -> Sys.file_exists (Filename.concat dir "git"))
          (String.split_on_char ':' inherited_path)
      with
      | Some dir -> Filename.concat dir "git"
      | None -> fail "git is not on PATH"
    in
    let fake_bin = Filename.concat base_path "fake-bin" in
    let fake_git = Filename.concat fake_bin "git" in
    write_file fake_git
      (Printf.sprintf
         "#!/bin/sh\n\
          for arg in \"$@\"; do\n\
         \  if [ \"$arg\" = grep ]; then %s \"$@\" 2>/dev/null; exit 124; fi\n\
          done\n\
          exec %s \"$@\"\n"
         (Filename.quote real_git) (Filename.quote real_git));
    Unix.chmod fake_git 0o700;
    Masc_test_deps.with_process_env "PATH" (Some (fake_bin ^ ":" ^ inherited_path)) (fun () ->
      with_logged_lines (fun lines ->
        let status, body = get "/api/v1/workspace/search" [ ("path", ""); ("q", "LEAKCHECK") ] in
        check_fixed_internal_error "stopped search" status body;
        check bool "the failed search is logged" true (logged (lines ()) "workspace_search");
        check bool "no found line reaches the log" false (logged (lines ()) secret))))

let with_save_files f =
  let old_fs = Fs_compat.get_fs_opt () in
  Fun.protect ~finally:(fun () -> match old_fs with
    | Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
    (fun () -> Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      with_temp_dir (fun recovery_root ->
        Eio.Switch.run @@ fun sw ->
        let registry =
          match Fs_compat.Publication_recovery.open_registry ~sw
              ~fs:(Eio.Stdenv.fs env)
              ~registry_root:Eio.Path.(Eio.Stdenv.fs env / recovery_root) with
          | Ok registry -> registry
          | Error error -> fail (Fs_compat.Publication_recovery.registry_error_to_string error)
        in
        let publication_recovery = Masc_test_deps.publication_recovery_provider registry in
        with_temp_dir (f ~publication_recovery)))

let observed_file ~base path =
  match W.For_testing.resolve_workspace_file base path with
  | Error _ -> fail "fixture file cannot be resolved"
  | Ok file -> match W.For_testing.load_workspace_file_content file with
    | Error _ -> fail "fixture file cannot be read"
    | Ok content -> content, W.For_testing.workspace_file_revision ~base file content

let save_ok = function
  | Ok revision -> revision
  | Error _ -> fail "expected an admitted file save"

let test_file_save_revision_and_exact_bytes () = with_save_files (fun ~publication_recovery base ->
  let path = "src/program.ml" in
  let full = Filename.concat base path in
  let original = "\tlet text = \"e\204\129\"\r\n" in
  write_file full original;
  Unix.chmod full 0o755;
  let content, revision = observed_file ~base path in
  check string "original bytes remain exact" original content;
  let edited = "\tlet text = \"한글🙂\"\r\n" in
  let saved = save_ok (W.For_testing.save_workspace_file ~publication_recovery ~base ~path ~expected_revision:revision ~content:edited) in
  let actual, observed = observed_file ~base path in
  check string "committed bytes, not displayed rows" edited actual;
  check string "returned revision describes committed bytes"
    (Agent_core_sha256.to_hex saved) (Agent_core_sha256.to_hex observed);
  check int "ordinary executable permissions survive" 0o755 (Unix.stat full).Unix.st_perm;
  (match W.For_testing.save_workspace_file ~publication_recovery ~base ~path ~expected_revision:revision ~content:"stale" with
   | Error W.Save_conflict -> () | Ok _ | Error _ -> fail "stale revision must conflict");
  check string "conflict preserves current file" edited (fst (observed_file ~base path));
  check string "unchanged source is idempotent" (Agent_core_sha256.to_hex saved)
    (Agent_core_sha256.to_hex
       (save_ok (W.For_testing.save_workspace_file ~publication_recovery ~base ~path ~expected_revision:saved ~content:edited)));
  ignore (save_ok (W.For_testing.save_workspace_file ~publication_recovery ~base ~path ~expected_revision:saved ~content:""));
  check string "an intentionally empty file saves" "" (fst (observed_file ~base path)))

let test_file_save_scope_and_path_guards () = with_save_files (fun ~publication_recovery base ->
  with_temp_dir (fun other ->
    let path = "source.ml" in
    write_file (Filename.concat base path) "original";
    write_file (Filename.concat other path) "original";
    let _, revision = observed_file ~base path in
    (match W.For_testing.save_workspace_file ~publication_recovery ~base:other ~path ~expected_revision:revision ~content:"wrong workspace" with
     | Error W.Save_conflict -> () | Ok _ | Error _ -> fail "revision cannot move between roots");
    Unix.symlink (Filename.concat other path) (Filename.concat base "escape.ml");
    write_file (Filename.concat base ".env") "secret";
    List.iter (fun path ->
      match W.For_testing.save_workspace_file ~publication_recovery ~base ~path ~expected_revision:revision ~content:"forbidden" with
      | Error W.Save_invalid_path -> () | Ok _ | Error _ -> fail "read path guards must also reject writes")
      ["escape.ml"; ".env"; "../source.ml"];
    check string "other workspace remains intact" "original" (fst (observed_file ~base:other path));
    Unix.symlink path (Filename.concat base "alias.ml");
    ignore (save_ok (W.For_testing.save_workspace_file ~publication_recovery ~base ~path:"alias.ml" ~expected_revision:revision ~content:"through alias"));
    check string "internal alias retains link identity" path (Unix.readlink (Filename.concat base "alias.ml"));
    check string "internal alias updates its permitted target" "through alias" (fst (observed_file ~base path))))

let test_file_save_competing_revisions () = with_save_files (fun ~publication_recovery base ->
  let path = "source.ml" in
  write_file (Filename.concat base path) "initial";
  let _, expected_revision = observed_file ~base path in
  let save content = W.For_testing.save_workspace_file ~publication_recovery ~base ~path ~expected_revision ~content in
  let first, second = Eio.Fiber.pair (fun () -> save "first") (fun () -> save "second") in
  let winner = match first, second with
    | Ok _, Error W.Save_conflict -> "first"
    | Error W.Save_conflict, Ok _ -> "second"
    | (Ok _ | Error _), (Ok _ | Error _) -> fail "one revision can commit only once" in
  check string "the admitted writer owns the file" winner (fst (observed_file ~base path)))

let read_test_file path =
  let channel = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in_noerr channel)
    (fun () -> really_input_string channel (in_channel_length channel))

let check_save_after_directory_swap ~publication_recovery ~base ~path
    ~original_path ~replacement_path ~outside =
  let content = "original permitted bytes" in
  let sentinel = "outside sentinel must survive" in
  let edited = "edited permitted bytes" in
  write_file (Filename.concat base path) content;
  let outside_target = Filename.concat outside (Filename.basename path) in
  write_file outside_target sentinel;
  let outside_names () = Array.to_list (Sys.readdir outside) |> List.sort String.compare in
  let initial_outside_names = outside_names () in
  let _, expected_revision = observed_file ~base path in
  let displaced = original_path ^ ".held" in
  let before_publication_called = ref false in
  let original_moved = ref false in
  let link_installed = ref false in
  Fun.protect
    ~finally:(fun () ->
      if !link_installed then Unix.unlink original_path;
      if !original_moved then Unix.rename displaced original_path)
    (fun () ->
      let result = W.For_testing.save_workspace_file_before_publication
          ~before_publication:(fun () ->
            check bool "publication boundary occurs once" false !before_publication_called;
            before_publication_called := true;
            Unix.rename original_path displaced;
            original_moved := true;
            Unix.symlink replacement_path original_path;
            link_installed := true)
          ~publication_recovery ~base ~path ~expected_revision ~content:edited in
      check bool "swap occurs after the genuine revision comparison" true !before_publication_called;
      check string "outside target is unchanged" sentinel (read_test_file outside_target);
      check (list string) "no staging entry appears outside the permitted root"
        initial_outside_names (outside_names ());
      let original_target =
        if String.equal original_path base then Filename.concat displaced path
        else Filename.concat displaced (Filename.basename path) in
      Result.fold
        ~ok:(fun _ -> check string "success updates only the held original parent"
          edited (read_test_file original_target))
        ~error:(fun _ ->
          let actual = read_test_file original_target in
          check bool "refusal or uncertainty retains complete original or edited bytes"
            true (String.equal actual content || String.equal actual edited))
        result)

let test_file_save_parent_swap_confined () =
  with_save_files (fun ~publication_recovery base ->
    with_temp_dir (fun outside ->
      check_save_after_directory_swap ~publication_recovery ~base
        ~path:"src/source.ml" ~original_path:(Filename.concat base "src")
        ~replacement_path:outside ~outside))

let test_file_save_root_swap_confined () =
  with_save_files (fun ~publication_recovery base ->
    with_temp_dir (fun outside ->
      check_save_after_directory_swap ~publication_recovery ~base
        ~path:"source.ml" ~original_path:base ~replacement_path:outside ~outside))

let test_file_save_http_authority () =
  let old_state = Server_auth.For_testing.snapshot_server_state () in
  let old_startup = Masc.Server_startup_state.snapshot () in
  let old_fs = Fs_compat.get_fs_opt () in
  Fun.protect ~finally:(fun () ->
    Server_auth.For_testing.restore_server_state old_state;
    Masc.Server_startup_state.For_testing.restore old_startup;
    match old_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
    (fun () ->
      Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio_context.with_test_env ~net:(Eio.Stdenv.net env)
        ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
        (fun () -> with_temp_dir (fun base_path ->
          Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
            Masc.Board.reset_global_for_test ();
            Masc.Board_dispatch.reset_for_test ();
            let state = Masc.Mcp_server.create_state_eio ~sw
                ~proc_mgr:(Eio.Stdenv.process_mgr env) ~fs:(Eio.Stdenv.fs env)
                ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env)
                ~net:(Eio.Stdenv.net env) ~base_path in
            let config = Masc.Mcp_server.workspace_config state in
            ignore (Masc.Workspace.init config ~agent_name:None);
            Masc.Mcp_server.For_testing.await_publication_recovery_initialization state;
            let admin_get = Masc_test_rbac_fixture.admin_headers fx in
            let admin_post =
              Masc_test_rbac_fixture.admin_headers ~origin:"http://localhost:8935" ~unsafe:true fx
            in
            let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
            let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
            let player = Masc_test_rbac_fixture.player_credential_headers fx.player_credential in
            Server_auth.publish_server_state state;
            Masc.Server_startup_state.mark_state_ready ();
            let path = "program.ml" in
            write_file (Filename.concat base_path path) "initial";
            let router = W.add_routes (Masc.Http_server_eio.Router.create ()) in
            let file_target = "/api/v1/workspace/file?path=" ^ path in
            let anon_status, anon_body = workspace_http_response ~router file_target in
            check_workspace_http_status "anonymous read refused" 401 anon_status anon_body;
            let player_status, player_body =
              workspace_http_response ~headers:player ~router file_target
            in
            check_workspace_http_status "player read refused" 403 player_status player_body;
            let worker_status, worker_doc =
              workspace_http_response ~headers:worker ~router file_target
            in
            check_workspace_http_status "Worker reads workspace file" 200 worker_status worker_doc;
            let status, document =
              workspace_http_response ~headers:admin_get ~router file_target
            in
            check_workspace_http_status "Admin reads revision" 200 status document;
            let revision = Yojson.Safe.Util.(document |> member "revision" |> to_string) in
            let expected_workspace = `Assoc ["base_path", `String (Unix.realpath base_path);
              "masc_root", `String (Unix.realpath (Masc.Workspace.masc_dir config))] in
            let fields = ["path", `String path; "content", `String "edited";
              "expected_revision", `String revision; "expected_workspace", expected_workspace] in
            let send ?headers fields = workspace_http_response ?headers ~router ~meth:"POST"
                ~body:(Yojson.Safe.to_string (`Assoc fields)) "/api/v1/workspace/file" in
            List.iter (fun (headers, expected) ->
              let status, body = send ~headers fields in
              check_workspace_http_status "unauthorized save is refused" expected status body;
              check string "denied writes preserve original" "initial" (fst (observed_file ~base:base_path path)))
              [[], 401; worker, 403; admin_pat, 403];
            let status, body = send ~headers:admin_post (List.remove_assoc "expected_workspace" fields) in
            check_workspace_http_status "save requires confirmed workspace" 400 status body;
            let wrong = `Assoc ["base_path", `String (Filename.concat (Unix.realpath base_path) "other");
              "masc_root", `String (Unix.realpath (Masc.Workspace.masc_dir config))] in
            let status, body = send ~headers:admin_post (("expected_workspace", wrong) :: List.remove_assoc "expected_workspace" fields) in
            check_workspace_http_status "another workspace cannot write" 409 status body;
            let status, body = send ~headers:admin_post
                (("expected_revision", `String (String.uppercase_ascii revision))
                 :: List.remove_assoc "expected_revision" fields) in
            check_workspace_http_status "a revision in capitals is not a revision" 400 status body;
            let status, body = send ~headers:admin_post fields in
            check_workspace_http_status "Admin saves observed revision" 200 status body;
            check string "routed write publishes candidate" "edited" (fst (observed_file ~base:base_path path));
            let status, body = send ~headers:admin_post fields in
            check_workspace_http_status "old revision is not silently retried" 409 status body;
            check string "file conflict has typed wire code" "workspace_file_changed"
              Yojson.Safe.Util.(body |> member "code" |> to_string);
            (* An Admin reads the folder of every Keeper. A save changes the
               Keeper, and only its owner changes a person's. A repository
               registered over the same files is no second way in. *)
            let valid = function Ok value -> value | Error detail -> fail detail in
            let keeper = "members-keeper" in
            Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
              ~keeper_id:keeper ~engine_name:keeper;
            let notes = Filename.concat (keeper_root ~config keeper) "notes.md" in
            write_file notes "kept by its owner\n";
            let definition = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper in
            let repository id local_path : Repo_manager_types.repository =
              { id; name = id; url = valid (Repo_manager_types.Git_url.of_string base_path);
                local_path; aliases = []; default_branch = None;
                keepers = []; status = Repo_manager_types.Active; auto_sync = false;
                sync_interval = Repo_manager_types.Sync_interval.zero;
                created_at = Int64.zero; updated_at = Int64.zero } in
            let managed = repository "managed" (Config_dir_resolver.repos_relative_path ~id:"managed") in
            let source = Filename.concat (Repo_store.local_path ~base_path managed) "source.ml" in
            write_file source "initial";
            valid (Repo_store.save_all ~base_path
                     [ repository "folder" (Filename.dirname notes);
                       repository "definitions" (Filename.dirname definition); managed ]);
            let written = "written by the Admin\n" in
            let target scope = "/api/v1/workspace/file?" ^ scope in
            let admin_reads scope file =
              workspace_http_response ~headers:admin_get ~router
                (target scope ^ "&path=" ^ Filename.basename file)
            in
            let admin_writes scope file revision =
              let fields = ["path", `String (Filename.basename file); "content", `String written;
                "expected_revision", revision;
                "expected_workspace", expected_workspace] in
              workspace_http_response ~headers:admin_post ~router ~meth:"POST"
                ~body:(Yojson.Safe.to_string (`Assoc fields)) (target scope) in
            let admin_saves scope file =
              let status, document = admin_reads scope file in
              check_workspace_http_status ("Admin reads by " ^ scope) 200 status document;
              admin_writes scope file (Yojson.Safe.Util.member "revision" document)
            in
            (* A stored repository pointing into a Keeper's playground is
               unavailable even to a reader with the file's current revision. *)
            let folder = "repo_id=folder" in
            let kept, current =
              observed_file ~base:(Filename.dirname notes) (Filename.basename notes)
            in
            let status, body = admin_reads folder notes in
            check_workspace_http_status "the playground is not a repository" 404 status body;
            let status, body = admin_writes folder notes (`String (Agent_core_sha256.to_hex current)) in
            check_workspace_http_status "the stored row cannot take a save" 404 status body;
            check string "the selected workspace is unavailable" "workspace_unavailable"
              Yojson.Safe.Util.(body |> member "code" |> to_string);
            check string "the stored row left the file intact" kept (read_test_file notes);
            List.iter (fun (scope, file) ->
              let kept = read_test_file file in
              let status, body = admin_saves scope file in
              check_workspace_http_status ("Admin does not save by " ^ scope) 403 status body;
              check string "the refusal has typed wire code" "workspace_file_save_refused"
                Yojson.Safe.Util.(body |> member "code" |> to_string);
              check string "the file is as it was" kept (read_test_file file))
              ["keeper=" ^ keeper, notes; "repo_id=definitions", definition];
            let status, body = admin_saves "repo_id=managed" source in
            check_workspace_http_status "a checkout the server manages takes a save" 200 status body;
            check string "the checkout has the new text" written (read_test_file source)))))

let test_server_startup_refuses_retained_board_workspace () =
  let original_fs = Fs_compat.get_fs_opt () in
  Fun.protect
    ~finally:(fun () ->
      Masc.Board_dispatch.reset_for_test ();
      Masc.Board.reset_global_for_test ();
      match original_fs with
      | Some fs -> Fs_compat.set_fs fs
      | None -> Fs_compat.clear_fs ())
    (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio_context.with_test_env ~net:(Eio.Stdenv.net env)
        ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
        (fun () -> with_temp_dir (fun base_a -> with_temp_dir (fun base_b ->
          Masc_test_deps.with_workspace base_a @@ fun () ->
          Masc.Board.reset_global_for_test ();
          Masc.Board_dispatch.reset_for_test ();
          let retained = Masc.Board.global () in
          (* Use a real nested checkout request: the server must validate the
             resolved workspace root, rather than blindly append .masc to argv. *)
          write_file (Filename.concat base_b ".git/HEAD") "ref: refs/heads/main\n";
          let raw_request = Filename.concat base_b "nested" in
          mkdir_p raw_request;
          Masc_test_deps.with_workspace base_b @@ fun () ->
          let requested = Masc.Workspace.default_config_uncached raw_request in
          let expected = Fs_compat.realpath_lenient (Masc.Workspace.masc_dir requested) in
          (* Compare the directories the two paths name, not their spelling: the
             temp root may be reached through a symlink (macOS keeps
             TMPDIR under /var, a link to /private/var), and the resolver
             keeps the git root exactly as it found it. *)
          check string "fixture resolves nested request to B checkout"
            (Unix.realpath base_b) (Unix.realpath requested.base_path);
          (match Masc.Mcp_server.create_state_eio ~sw
              ~proc_mgr:(Eio.Stdenv.process_mgr env) ~fs:(Eio.Stdenv.fs env)
              ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env)
              ~net:(Eio.Stdenv.net env) ~base_path:raw_request with
           | _ -> fail "mismatched Board startup must not return a server state"
           | exception Masc.Mcp_server.Board_initialization_failed
               (Masc.Board_dispatch.Workspace_mismatch
                 {active_workspace_masc_dir; requested_workspace_masc_dir}) ->
             check string "typed startup failure names retained A"
               (Masc.Board.workspace_masc_dir retained) active_workspace_masc_dir;
             check string "typed startup failure names resolved B"
               expected requested_workspace_masc_dir
           | exception Masc.Mcp_server.Board_initialization_failed
               (Masc.Board_dispatch.Workspace_binding_refused rejection) ->
             fail (Board_workspace_binding.rejection_to_string rejection));
          check bool "startup failure preserves original store" true
            (retained == Masc.Board.global ());
          check bool "startup failure installs no Board backend" true
            (Option.is_none (Masc.Board_dispatch.started ()));
          check bool "startup failure starts no Board flusher" false
            (Masc.Board_dispatch.flusher_started_for_test ());
          let target = Masc.Board.create_store ~base_path:(requested.base_path) () in
          List.iter (fun path -> check bool "startup failure creates no B Board file" false
            (Sys.file_exists path))
            [ Masc.Board.persist_path target; Masc.Board.comments_path target
            ; Masc.Board.vote_log_path target; Masc.Board.reactions_path target
            ; Masc.Board.sub_boards_path target ]))))
;;

let () =
  run
    "workspace_file_confidentiality"
    [ ( "Board startup workspace authority"
      , [test_case "resolved config refuses retained foreign Board" `Quick
           test_server_startup_refuses_retained_board_workspace] )
    ; ( "B1 secret denylist"
      , [ test_case "confidential reads rejected" `Quick test_confidential_reads_rejected
        ; test_case
            "confidential match is case-insensitive"
            `Quick
            test_confidential_case_insensitive
        ; test_case "normal source file allowed" `Quick test_normal_source_file_allowed
        ; test_case "parent traversal rejected" `Quick test_parent_traversal_rejected
        ] )
    ; ( "B2 symlink escape guard"
      , [ test_case "escaping symlink rejected" `Quick test_symlink_escape_rejected
        ; test_case
            "escape through symlinked dir rejected"
            `Quick
            test_symlink_escape_via_dir_rejected
        ; test_case
            "in-base symlink to confidential target rejected"
            `Quick
            test_symlink_to_confidential_target_rejected
        ; test_case "internal symlink allowed" `Quick test_internal_symlink_allowed
        ; test_case
            "file read uses resolved internal symlink target"
            `Quick
            test_read_internal_symlink_uses_resolved_target
        ; test_case
            "file read rejects post-resolution symlink swap"
            `Quick
            test_read_rejects_post_resolution_symlink_swap
        ; test_case
            "file read enforces size cap"
            `Quick
            test_read_size_cap_rejects_large_file
        ] )
    ; ( "file catalog"
      , [ test_case "whole checkout shares file read guards" `Quick
            test_catalog_lists_checkout_with_file_read_guards
        ; test_case "stops at selected workspace and retains nested scope" `Quick
            test_catalog_never_searches_above_workspace
        ; test_case "distinguishes empty checkout and unavailable directory" `Quick
            test_catalog_distinguishes_empty_from_unavailable
        ] )
    ; ( "branch list"
      , [ test_case "lists the owning checkout" `Quick
            test_branches_list_the_owning_checkout
        ; test_case "the answer decodes in the TUI" `Quick
            test_branches_answer_decodes_in_the_tui
        ; test_case "stops at selected workspace and keeps nested prefix" `Quick
            test_branches_stop_at_workspace_and_keep_nested_prefix
        ; test_case "distinguishes empty checkout and unavailable directory" `Quick
            test_branches_distinguish_empty_from_unavailable
        ] )
    ; ( "worktree list"
      , [ test_case "lists names and never host paths" `Quick
            test_worktrees_list_names_and_never_paths
        ; test_case "the answer decodes in the TUI" `Quick
            test_worktrees_answer_decodes_in_the_tui
        ; test_case "a checkout without a commit still lists its main worktree" `Quick
            test_worktrees_of_a_checkout_without_commit
        ; test_case "stops at selected workspace and keeps nested prefix" `Quick
            test_worktrees_stop_at_workspace_and_keep_nested_prefix
        ; test_case "distinguishes empty checkout and unavailable directory" `Quick
            test_worktrees_distinguish_empty_from_unavailable
        ] )
    ; ( "content search"
      , [ test_case "reports only files the file reader serves" `Quick
            test_search_reports_only_files_the_reader_serves
        ; test_case "stops at selected workspace and keeps nested prefix" `Quick
            test_search_scope_stops_at_workspace_and_keeps_nested_prefix
        ; test_case "rejects bad queries and directories" `Quick
            test_search_rejects_bad_queries_and_directories
        ; test_case "fixed string and ignore_case" `Quick
            test_search_is_fixed_string_and_honours_ignore_case
        ; test_case "lines are valid UTF-8 within the byte limit" `Quick
            test_search_lines_are_valid_utf8_within_the_byte_limit
        ; test_case "reports the per-file cap" `Quick
            test_search_says_so_when_one_file_hit_the_per_file_cap
        ; test_case "caps the answer and says so" `Quick
            test_search_caps_the_answer_and_says_so
        ] )
    ; ( "failed Git reads"
      , [ test_case "answer a fixed 500 and log what Git said" `Quick
            test_failed_git_reads_answer_a_fixed_500
        ; test_case "a search stopped midway keeps found lines out" `Quick
            test_search_stopped_midway_keeps_found_lines_out
        ; test_case "line attribution keeps commit identity and read failures" `Quick
            test_file_attribution_requires_a_readable_history
        ; test_case "a log that failed is not an empty history" `Quick
            test_a_log_that_failed_is_not_an_empty_history
        ] )
    ; ( "sandbox reads"
      , [ test_case "a stopped sandbox is told from one not read" `Quick
            test_a_stopped_sandbox_is_told_from_one_not_read
        ] )
    ; ( "git diff"
      , [ test_case "is of the asked file alone" `Quick
            test_a_diff_is_of_the_asked_file_alone
        ] )
    ; ( "git status scope"
      , [ test_case "a repository's GraphQL id names no repository" `Quick
            test_git_status_refuses_a_graphql_id
        ; test_case "a repository in a Keeper's folder is not opened" `Quick
            test_a_repository_in_a_keepers_folder_is_not_opened
        ] )
    ; ( "Keeper files"
      , [ test_case "open only to who may open the Keeper" `Quick
            test_keeper_files_open_only_to_who_may_open_them
        ] )
    ; ( "selected file scope"
      , [ test_case "removed repository registration cannot read project file" `Quick
            (test_file_read_rejects_lost_scope (Repository_scope `Registration))
        ; test_case "removed repository directory cannot read project file" `Quick
            (test_file_read_rejects_lost_scope (Repository_scope `Directory))
        ; test_case "removed Keeper metadata cannot read project file" `Quick
            (test_file_read_rejects_lost_scope (Keeper_scope `Metadata))
        ; test_case "removed Keeper directory cannot read project file" `Quick
            (test_file_read_rejects_lost_scope (Keeper_scope `Directory))
        ] )
    ; ( "SSOT consistency"
      , [ test_case "denylist matches tree hidden" `Quick test_denylist_matches_tree_hidden
        ; test_case
            "a symlinked directory cannot be expanded"
            `Quick
            test_a_symlinked_directory_cannot_be_expanded
        ; test_case "noise dirs are not confidential" `Quick test_noise_dirs_not_confidential
        ] )
    ; ( "revision-bound file writes"
      , [ test_case "exact bytes, executable mode, stale revision and empty save" `Quick test_file_save_revision_and_exact_bytes
        ; test_case "workspace roots, path guards and internal aliases" `Quick test_file_save_scope_and_path_guards
        ; test_case "competing same-revision writers" `Quick test_file_save_competing_revisions
        ; test_case "parent replaced by outside symlink after comparison" `Quick test_file_save_parent_swap_confined
        ; test_case "root replaced by outside symlink after comparison" `Quick test_file_save_root_swap_confined ] )
    ; ( "file write HTTP authority"
      , [test_case "Admin, canonical workspace, observed revision and a person's Keeper" `Quick test_file_save_http_authority] )
    ]
;;
