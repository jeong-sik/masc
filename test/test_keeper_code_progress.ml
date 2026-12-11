open Alcotest
open Masc
module Code = Keeper_code_progress
let ( let* ) = Result.bind

let ok = function Ok value -> value | Error detail -> fail detail
let git ?(name="maker") root args =
  Repo_git.run_git ~cwd:root
    ~env:["GIT_AUTHOR_NAME",name;"GIT_COMMITTER_NAME",name;
      "GIT_AUTHOR_EMAIL","fixture@example.test";"GIT_COMMITTER_EMAIL","fixture@example.test"]
    args |> ok
let with_repo f =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let root = Filename.temp_dir "code-progress-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree root);
  ignore (git root ["init";"-b";"work"]);
  Fs_compat.save_file (Filename.concat root "code.txt") "baseline\n";
  ignore (git root ["add";"code.txt"]);
  ignore (git ~name:"fixture" root ["commit";"-m";"baseline"]);
  f ~sw env root
let write_commit ?(name="maker") root content =
  Fs_compat.save_file (Filename.concat root "code.txt") content;
  ignore (git root ["add";"code.txt"]);
  ignore (git ~name root ["commit";"-m";"change"])
let observe root f = Code.For_testing.observe_host ~root ~keeper_name:"maker" ~before:f
let count label expected result = check int label expected (List.length result.Code.outputs)

let test_real_commit () = with_repo @@ fun ~sw:_ _env root ->
  let result = observe root (fun () -> write_commit root "new code\n") in
  count "new authored tree counts without Task or Board" 1 result;
  check bool "all Git reads resolved" true (result.unresolved=[]);
  count "same tree does not count again" 0 (observe root (fun () -> ()))

let test_no_content () = with_repo @@ fun ~sw:_ _env root ->
  count "empty commit has no content progress" 0
    (observe root (fun () -> ignore (git root ["commit";"--allow-empty";"-m";"empty"])));
  count "amending only the message has no content progress" 0
    (observe root (fun () -> ignore (git root ["commit";"--amend";"--allow-empty";"-m";"renamed"])));
  count "uncommitted code is not a commit output" 0
    (observe root (fun () -> Fs_compat.save_file (Filename.concat root "code.txt") "dirty\n"))

let test_author_range () = with_repo @@ fun ~sw:_ _env root ->
  let other = observe root (fun () -> write_commit ~name:"someone-else" root "foreign\n") in
  count "foreign content is not attributed" 0 other;
  check bool "foreign content was observed without personal attribution" true (other.unresolved=[]);
  let both = observe root (fun () ->
    write_commit root "maker's content\n";
    write_commit ~name:"someone-else" root "maker's content\nforeign addition\n") in
  count "a later foreign commit does not hide the Keeper's commit" 1 both

let test_known_branch_switch_and_new_branch () = with_repo @@ fun ~sw:_ _env root ->
  ignore (git root ["checkout";"-b";"already-existing"]);
  write_commit root "existing branch content\n";
  ignore (git root ["checkout";"work"]);
  count "switching to an existing authored branch is not new output" 0
    (observe root (fun () -> ignore (git root ["checkout";"already-existing"])));
  count "a branch created and committed during the turn is output" 1
    (observe root (fun () ->
      ignore (git root ["checkout";"-b";"new-work"]);
      write_commit root "new branch output\n"));
  let result = observe root (fun () ->
    ignore (git root ["commit";"--allow-empty";"-m";"empty maker commit"]);
    write_commit ~name:"someone-else" root "foreign change after empty commit\n") in
  count "empty Keeper commit does not adopt foreign content" 0 result

let test_unreadable () = with_repo @@ fun ~sw:_ _env root ->
  let result = observe root (fun () -> Unix.rename (Filename.concat root ".git") (Filename.concat root "lost-git")) in
  count "vanished Git authority is not output" 0 result;
  check bool "vanished checkout is explicitly unresolved" true (result.unresolved <> [])

let work head : Code.work_ref = {
  repository_id="repo";repository_url="https://github.com/base/repo";
  head_repository_url="https://github.com/fork/repo";branch="work";head;
}
let pull_json head = `Assoc [
  "url",`String "https://github.com/base/repo/pull/7";
  "title",`String "Publish unchanged work";"body",`String "Evidence for review";"isDraft",`Bool true;
  "createdAt",`String "2026-12-11T00:00:00Z";"updatedAt",`String "2026-12-11T00:00:00Z";"state",`String "OPEN";
  "headRefName",`String "work";"headRefOid",`String head;
  "headRepository",`Assoc ["url",`String "https://github.com/fork/repo"]]
let response nodes = `Assoc ["data",`Assoc ["repository",`Assoc [
  "url",`String "https://github.com/base/repo";
  "pullRequests",`Assoc [
    "pageInfo",`Assoc ["hasNextPage",`Bool false;"endCursor",`Null];
    "nodes",`List nodes]]]]
let test_real_pr_only_provider () = with_repo @@ fun ~sw env root ->
  let head = match git root ["rev-parse";"HEAD"] with [head] -> head | _ -> fail "head" in
  let published = ref false in
  let requests = ref 0 in
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
    (Exact_output_fixture.Reply_with (fun _ body ->
      incr requests;
      let json = Yojson.Safe.from_string body in
      let owner = Yojson.Safe.Util.(json |> member "variables" |> member "owner" |> to_string) in
      check string "fresh baseline reads the admitted repository" "base" owner;
      `OK,Yojson.Safe.to_string (response (if !published then [pull_json head] else [])))) in
  let github ~repository_id =
    check string "registered repository" "repo" repository_id;
    Ok {Lane_addon_records.owner="base";name="repo";post=(fun body ->
      let* result = Server_repository_pulls.default_http_post ~url:server.base_url ~token:"fixture-only" ~body in
      if result.status <> 200 then Error "fixture provider rejected request"
      else Ok (Yojson.Safe.from_string result.body))} in
  let before = Server_keeper_code_progress.read ~github (work head) in
  let git_result = observe root (fun () -> published := true) in
  let after = Server_keeper_code_progress.read ~github (work head) in
  count "PR publication changes no Git content" 0 git_result;
  count "actual provider PR-only response is new external work" 1 (Code.compare_pulls ~work:(work head) ~before ~after);
  check int "two fresh HTTP reads, no stale poll" 2 !requests;
  count "unchanged fresh PR content does not repeat" 0 (Code.compare_pulls ~work:(work head) ~before:after
    ~after:(Server_keeper_code_progress.read ~github (work head)));
  check int "unchanged comparison still made a fresh request" 3 !requests;
  let rows = ok after in
  let unrelated = List.map (fun (pull : Code.pull) -> {pull with head_repository_url=Some "https://github.com/other/repo"}) rows in
  let unresolved = Code.compare_pulls ~work:(work head) ~before ~after:(Ok unrelated) in
  count "same branch/head in another repository cannot correlate" 0 unresolved;
  check bool "unrelated PRs do not create an obligation" true (unresolved.unresolved=[]);
  let missing = Code.compare_pulls ~work:(work head) ~before ~after:(Error "provider unreadable") in
  count "provider failure is not unchanged or new work" 0 missing;
  check bool "provider failure remains explicit" true (missing.unresolved <> [])

let () = Alcotest.run "Keeper code progress" ["outputs",[
  test_case "real commit-only output" `Quick test_real_commit;
  test_case "empty/amend/dirty is not committed output" `Quick test_no_content;
  test_case "all new commits, exact Keeper identity" `Quick test_author_range;
  test_case "new branch versus an existing branch switch" `Quick test_known_branch_switch_and_new_branch;
  test_case "unavailable checkout is unknown" `Quick test_unreadable;
  test_case "real PR-only HTTP response without code change" `Quick test_real_pr_only_provider;
]]
