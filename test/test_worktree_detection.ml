(** Worktree Detection Tests *)

open Alcotest

(* ============================================ *)
(* Git Root Detection Tests                     *)
(* ============================================ *)

let test_parse_gitdir_worktree () =
  (* Standard worktree format *)
  let line = "gitdir: /Users/worker/ws/.git/worktrees/masc-agent-meta" in
  let result = Workspace_utils.parse_gitdir_to_main_root line in
  check (option string) "parses worktree path" (Some "/Users/worker/ws") result

let test_parse_gitdir_invalid () =
  let line = "invalid format" in
  let result = Workspace_utils.parse_gitdir_to_main_root line in
  check (option string) "returns None for invalid" None result

let test_parse_gitdir_not_worktree () =
  (* Non-worktree gitdir (shouldn't happen in practice) *)
  let line = "gitdir: /some/other/path" in
  let result = Workspace_utils.parse_gitdir_to_main_root line in
  check (option string) "returns None for non-worktree" None result

let test_find_git_root_main_repo () =
  (* Test with actual main repo path *)
  let path = "/Users/worker/ws" in
  if Sys.file_exists path then begin
    let result = Workspace_utils.find_git_root path in
    check (option string) "finds main repo root" (Some "/Users/worker/ws") result
  end

let test_find_git_root_worktree () =
  (* Test with actual worktree path *)
  let path = "/Users/worker/ws/.worktrees/masc-agent-meta" in
  if Sys.file_exists path then begin
    let result = Workspace_utils.find_git_root path in
    (* Worktree should resolve to main repo *)
    check (option string) "worktree resolves to main repo" (Some "/Users/worker/ws") result
  end

let test_find_git_root_subdir () =
  (* Test from a subdirectory *)
  let path = "/Users/worker/ws/.worktrees/masc-agent-meta/features/masc" in
  if Sys.file_exists path then begin
    let result = Workspace_utils.find_git_root path in
    check (option string) "subdir resolves to main repo" (Some "/Users/worker/ws") result
  end

let rec remove_tree path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | _ -> Sys.remove path

let test_find_git_root_skips_empty_git_dir () =
  let root = Filename.temp_dir "masc-empty-git-" "" in
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists root then remove_tree root)
    (fun () ->
      let outer = Filename.concat root "outer" in
      let outer_git = Filename.concat outer ".git" in
      let scratch = Filename.concat outer "scratch" in
      let scratch_git = Filename.concat scratch ".git" in
      let nested = Filename.concat scratch "build_123" in
      List.iter
        (fun dir -> Unix.mkdir dir 0o700)
        [ outer; outer_git; scratch; scratch_git; nested ];
      Out_channel.with_open_bin (Filename.concat outer_git "HEAD") (fun oc ->
        Out_channel.output_string oc "ref: refs/heads/main\n");
      let result = Workspace_utils.find_git_root nested in
      check (option string) "skips empty .git dir without HEAD and finds ancestor repo"
        (Some outer) result;
      let standalone = Filename.concat root "standalone" in
      let standalone_git = Filename.concat standalone ".git" in
      let standalone_nested = Filename.concat standalone "build_456" in
      List.iter
        (fun dir -> Unix.mkdir dir 0o700)
        [ standalone; standalone_git; standalone_nested ];
      let standalone_result = Workspace_utils.find_git_root standalone_nested in
      check bool "standalone empty .git dir is not treated as a Git root"
        true (standalone_result <> Some standalone))

let test_resolve_masc_base_path () =
  (* Test the final resolve function *)
  let worktree_path = "/Users/worker/ws/.worktrees/masc-agent-meta" in
  if Sys.file_exists worktree_path then begin
    let result = Workspace_utils.resolve_masc_base_path worktree_path in
    check string "worktree base resolves to main repo" "/Users/worker/ws" result
  end

(* ============================================ *)
(* Test Suite                                   *)
(* ============================================ *)

let () =
  run "Worktree Detection" [
    "parse_gitdir", [
      test_case "parses worktree gitdir" `Quick test_parse_gitdir_worktree;
      test_case "handles invalid format" `Quick test_parse_gitdir_invalid;
      test_case "handles non-worktree" `Quick test_parse_gitdir_not_worktree;
    ];
    "find_git_root", [
      test_case "main repo" `Quick test_find_git_root_main_repo;
      test_case "worktree" `Quick test_find_git_root_worktree;
      test_case "subdir of worktree" `Quick test_find_git_root_subdir;
      test_case "skips empty .git dir without HEAD" `Quick test_find_git_root_skips_empty_git_dir;
    ];
    "resolve_base_path", [
      test_case "worktree resolves to main" `Quick test_resolve_masc_base_path;
    ];
  ]
