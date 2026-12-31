(** Tests for Repo_sync module *)

open Repo_manager_types

let sample_repo ?(auto_sync = true) ?(sync_interval = 300) ?(updated_at = Int64.of_int 1700000000) id =
  {
    id;
    name = "repo-" ^ id;
    url = Result.get_ok (Git_url.of_string ("https://github.com/test/" ^ id));
    local_path = "repos/" ^ id;
    aliases = [];
    default_branch = None;
    keepers = [];
    status = Active;
    auto_sync;
    sync_interval = Result.get_ok (Sync_interval.of_int sync_interval);
    created_at = Int64.of_int 1700000000;
    updated_at;
  }

let test_should_sync_auto_sync_disabled () =
  let repo = sample_repo ~auto_sync:false "r1" in
  let now = Int64.of_int 1700001000 in
  Alcotest.(check bool) "auto_sync=false means no sync" false (Repo_sync.should_sync repo ~syncing:false ~now)

let test_should_sync_interval_not_elapsed () =
  let repo = sample_repo ~auto_sync:true ~sync_interval:300 ~updated_at:(Int64.of_int 1700000000) "r1" in
  let now = Int64.of_int 1700000100 in
  Alcotest.(check bool) "only 100s elapsed < 300s interval" false (Repo_sync.should_sync repo ~syncing:false ~now)

let test_should_sync_interval_elapsed () =
  let repo = sample_repo ~auto_sync:true ~sync_interval:300 ~updated_at:(Int64.of_int 1700000000) "r1" in
  let now = Int64.of_int 1700000400 in
  Alcotest.(check bool) "400s elapsed >= 300s interval" true (Repo_sync.should_sync repo ~syncing:false ~now)

let test_should_sync_exact_boundary () =
  let repo = sample_repo ~auto_sync:true ~sync_interval:300 ~updated_at:(Int64.of_int 1700000000) "r1" in
  let now = Int64.of_int 1700000300 in
  Alcotest.(check bool) "exactly 300s elapsed" true (Repo_sync.should_sync repo ~syncing:false ~now)

let test_should_sync_zero_interval () =
  let repo = sample_repo ~auto_sync:true ~sync_interval:0 ~updated_at:(Int64.of_int 1700000000) "r1" in
  let now = Int64.of_int 1700000000 in
  Alcotest.(check bool) "zero interval, any elapsed >= 0" true (Repo_sync.should_sync repo ~syncing:false ~now)

let test_should_sync_large_elapsed () =
  let repo = sample_repo ~auto_sync:true ~sync_interval:60 ~updated_at:(Int64.of_int 1700000000) "r1" in
  let now = Int64.of_int 1700004000 in
  Alcotest.(check bool) "far past interval" true (Repo_sync.should_sync repo ~syncing:false ~now)

let test_should_sync_negative_elapsed () =
  let repo = sample_repo ~auto_sync:true ~sync_interval:300 ~updated_at:(Int64.of_int 1700000100) "r1" in
  let now = Int64.of_int 1700000000 in
  Alcotest.(check bool) "now < updated_at means elapsed < 0" false (Repo_sync.should_sync repo ~syncing:false ~now)

let test_should_sync_by_status () =
  let now = Int64.of_int 1700000010 in
  let repo status = { (sample_repo ~auto_sync:true ~sync_interval:60 "r1") with status } in
  let due = Alcotest.(check bool) in
  let later = Int64.of_int 1700004000 in
  due "paused skipped" false (Repo_sync.should_sync (repo Paused) ~syncing:false ~now:later);
  due "errored retried" true
    (Repo_sync.should_sync (repo (Error "transient")) ~syncing:false ~now:later);
  due "a running sync is not started twice" false
    (Repo_sync.should_sync (repo Cloning) ~syncing:true ~now:later);
  due "a sync that ended unrecorded is redone at once" true
    (Repo_sync.should_sync (repo Cloning) ~syncing:false ~now)

let with_temp_base_path f =
  let dir = Filename.temp_file "repo_sync_test" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let config_dir = Filename.concat dir ".masc" in
  Unix.mkdir config_dir 0o755;
  let config_subdir = Filename.concat config_dir "config" in
  Unix.mkdir config_subdir 0o755;
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree dir)
    (fun () -> f dir)

let test_sync_all_empty_repos () =
  with_temp_base_path (fun base_path ->
      match Repo_sync.sync_all ~base_path ~now:(Int64.of_int 1700004000) with
      | Ok synced -> Alcotest.(check int) "no repos means no syncs" 0 (List.length synced)
      | Error e -> Alcotest.fail ("unexpected error: " ^ e))

let test_sync_all_no_due_repos () =
  with_temp_base_path (fun base_path ->
      let repos =
        [
          sample_repo ~auto_sync:false "r1";
          sample_repo ~auto_sync:true ~sync_interval:3600 ~updated_at:(Int64.of_int 1700000000) "r2";
        ]
      in
      match Repo_store.save_all ~base_path repos with
      | Error e -> Alcotest.fail ("save failed: " ^ e)
      | Ok () -> (
          match Repo_sync.sync_all ~base_path ~now:(Int64.of_int 1700000100) with
          | Ok synced -> Alcotest.(check int) "no due repos" 0 (List.length synced)
          | Error e -> Alcotest.fail ("sync_all failed: " ^ e)))

(* --- working-tree advance: real-git fixtures --- *)

let run_cmd ~cwd argv =
  let prev = Sys.getcwd () in
  Sys.chdir cwd;
  Fun.protect
    ~finally:(fun () -> Sys.chdir prev)
    (fun () ->
       let pid =
         Unix.create_process_env
           (List.hd argv)
           (Array.of_list argv)
           (Unix.environment ())
           Unix.stdin Unix.stdout Unix.stderr
       in
       match Unix.waitpid [] pid with
       | _, Unix.WEXITED 0 -> Ok ()
       | _, Unix.WEXITED code -> Error (Printf.sprintf "exit %d" code)
       | _, Unix.WSIGNALED s -> Error (Printf.sprintf "signal %d" s)
       | _, Unix.WSTOPPED s -> Error (Printf.sprintf "stopped %d" s))

let git ~cwd args =
  match run_cmd ~cwd ("git" :: "-c" :: "core.hooksPath=/dev/null" :: args) with
  | Ok () -> ()
  | Error e ->
      failwith (Printf.sprintf "git %s failed: %s" (String.concat " " args) e)

let write_file path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

let read_file path =
  let ic = open_in path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () -> really_input_string ic (in_channel_length ic))

let init_origin path =
  Unix.mkdir path 0o755;
  git ~cwd:path [ "init"; "-b"; "main" ];
  git ~cwd:path [ "config"; "user.email"; "test@example.com" ];
  git ~cwd:path [ "config"; "user.name"; "Test User" ];
  write_file (Filename.concat path "file.txt") "one\n";
  git ~cwd:path [ "add"; "file.txt" ];
  git ~cwd:path [ "commit"; "-m"; "initial" ]

let commit_origin path content message =
  write_file (Filename.concat path "file.txt") content;
  git ~cwd:path [ "add"; "file.txt" ];
  git ~cwd:path [ "commit"; "-m"; message ]

let fixture_repo ~origin ~clone id =
  {
    id;
    name = id;
    url = Result.get_ok (Git_url.of_string origin);
    local_path = clone;
    aliases = [];
    default_branch = None;
    keepers = [];
    status = Active;
    auto_sync = true;
    sync_interval = Sync_interval.default;
    created_at = Int64.of_int 1700000000;
    updated_at = Int64.of_int 1700000000;
  }

(* Creates origin + clone under [base_path], persists the repository record
   (sync_repository updates status through Repo_store), and hands the record
   to [f]. *)
let with_advance_fixture ?(branch = "main") base_path f =
  let origin = Filename.concat base_path "origin" in
  let clone = Filename.concat base_path "clone" in
  init_origin origin;
  if branch <> "main" then git ~cwd:origin [ "checkout"; "-b"; branch ];
  git ~cwd:base_path [ "clone"; origin; clone ];
  git ~cwd:clone [ "config"; "user.email"; "test@example.com" ];
  git ~cwd:clone [ "config"; "user.name"; "Test User" ];
  let repo = fixture_repo ~origin ~clone "r1" in
  (match Repo_store.save_all ~base_path [ repo ] with
   | Ok () -> ()
   | Error e -> Alcotest.fail ("save_all failed: " ^ e));
  f ~origin ~clone repo

let check_outcome expected actual =
  Alcotest.(check string)
    "advance outcome"
    expected
    (Repo_sync.advance_outcome_label actual)

let sync_ok ~base_path repo =
  match Repo_sync.sync_repository ~base_path repo with
  | Ok outcome -> outcome
  | Error e -> Alcotest.fail ("sync_repository failed: " ^ e)

let recorded_branch ~base_path (repo : repository) =
  match Repo_store.find ~base_path repo.id with
  | Ok stored -> (stored.default_branch :> string option)
  | Error e -> Alcotest.fail ("find failed: " ^ e)

let test_sync_advances_clean_clone () =
  with_temp_base_path (fun base_path ->
      with_advance_fixture ~branch:"develop" base_path (fun ~origin ~clone repo ->
          commit_origin origin "two\n" "second";
          let default =
            match sync_ok ~base_path repo with
            | Repo_sync.Advanced { onto; behind } ->
                Alcotest.(check int) "advanced over one commit" 1 behind;
                onto
            | other ->
                check_outcome "advanced" other;
                Alcotest.fail "the clone was not advanced"
          in
          Alcotest.(check (option string)) "the default branch of origin" (Some "develop")
            (recorded_branch ~base_path repo);
          (match
             Repo_git.ahead_behind ~local_path:clone ~branch:default ()
           with
           | Ok (behind, ahead) ->
               Alcotest.(check (pair int int))
                 "clone current after advance" (0, 0) (behind, ahead)
           | Error e -> Alcotest.fail e);
          Alcotest.(check string)
            "working tree file advanced" "two\n"
            (read_file (Filename.concat clone "file.txt"))))

(* The other repository is not due by its interval: an earlier server left it
   at Cloning. *)
let test_sync_all_goes_on_beside_a_row_it_cannot_read () =
  with_temp_base_path (fun base_path ->
      with_advance_fixture base_path (fun ~origin ~clone repo ->
          commit_origin origin "two\n" "second";
          (match Repo_store.save_all ~base_path [ { repo with status = Cloning } ] with
           | Ok () -> ()
           | Error e -> Alcotest.fail ("save_all failed: " ^ e));
          let catalog = Filename.concat base_path ".masc/config/repositories.toml" in
          write_file catalog
            (read_file catalog
             ^ {|
[repository.r2]
name = "r2"
url = "https://github.com/test/r2"
local_path = "repos/r2"
aliases = []
default_branch = ""
keepers = []
status = "Active"
auto_sync = false
sync_interval = 300
created_at = 1700000000
updated_at = 1700000000
|});
          (match Repo_sync.sync_all ~base_path ~now:(Int64.of_int 1700000010) with
           | Ok _ -> ()
           | Error e -> Alcotest.fail ("sync_all failed: " ^ e));
          Alcotest.(check string)
            "the other repository is advanced" "two\n"
            (read_file (Filename.concat clone "file.txt"))))

let test_sync_fast_forward_suppresses_post_merge_hook () =
  with_temp_base_path (fun base_path ->
      with_advance_fixture base_path (fun ~origin ~clone repo ->
          let marker = Filename.concat clone ".git/post-merge-ran" in
          let hook = Filename.concat clone ".git/hooks/post-merge" in
          write_file hook "#!/bin/sh\nprintf ran > .git/post-merge-ran\n";
          Unix.chmod hook 0o755;
          commit_origin origin "two\n" "second";
          (match sync_ok ~base_path repo with
           | Repo_sync.Advanced { onto = _; behind } ->
               Alcotest.(check int) "advanced over one commit" 1 behind
           | other -> check_outcome "advanced" other);
          Alcotest.(check string)
            "working tree file advanced" "two\n"
            (read_file (Filename.concat clone "file.txt"));
          Alcotest.(check bool)
            "post-merge hook did not run" false (Sys.file_exists marker)))

let test_sync_already_current () =
  with_temp_base_path (fun base_path ->
      with_advance_fixture base_path (fun ~origin:_ ~clone:_ repo ->
          check_outcome "already_current" (sync_ok ~base_path repo)))

let test_sync_preserves_dirty_tree () =
  with_temp_base_path (fun base_path ->
      with_advance_fixture base_path (fun ~origin ~clone repo ->
          commit_origin origin "two\n" "second";
          write_file (Filename.concat clone "file.txt") "local edit\n";
          (match sync_ok ~base_path repo with
           | Repo_sync.Skipped_dirty { unstaged; _ } ->
               Alcotest.(check bool) "unstaged edit counted" true (unstaged > 0)
           | other -> check_outcome "skipped_dirty" other);
          Alcotest.(check string)
            "local edit preserved" "local edit\n"
            (read_file (Filename.concat clone "file.txt"))))

let test_sync_refuses_diverged_clone () =
  with_temp_base_path (fun base_path ->
      with_advance_fixture base_path (fun ~origin ~clone repo ->
          commit_origin origin "two\n" "second";
          write_file (Filename.concat clone "file.txt") "local commit\n";
          git ~cwd:clone [ "add"; "file.txt" ];
          git ~cwd:clone [ "commit"; "-m"; "local divergence" ];
          (match sync_ok ~base_path repo with
           | Repo_sync.Fast_forward_refused { behind; _ } ->
               Alcotest.(check int) "behind counted" 1 behind
           | other -> check_outcome "fast_forward_refused" other);
          Alcotest.(check string)
            "diverged commit preserved" "local commit\n"
            (read_file (Filename.concat clone "file.txt"))))

(* A stored row can name a Keeper's folder, which its sandbox writes. *)
let test_sync_refuses_a_keepers_folder () =
  with_temp_base_path (fun base_path ->
      let origin = Filename.concat base_path "origin" in
      let clone = Filename.concat base_path ".masc/playground/docker/analyst/repos/masc" in
      init_origin origin;
      git ~cwd:base_path [ "clone"; origin; clone ];
      commit_origin origin "two\n" "second";
      let repo = fixture_repo ~origin ~clone "r1" in
      (match Repo_store.save_all ~base_path [ repo ] with
       | Ok () -> ()
       | Error e -> Alcotest.fail ("save_all failed: " ^ e));
      (match Repo_sync.sync_repository ~base_path repo with
       | Ok _ -> Alcotest.fail "git worked in a Keeper's folder"
       | Error _ -> ());
      Alcotest.(check string) "the Keeper's tree is as it was" "one\n"
        (read_file (Filename.concat clone "file.txt"));
      match Repo_store.find ~base_path repo.id with
      | Ok { status = Error _; _ } -> ()
      | Ok _ -> Alcotest.fail "the row must show the refusal"
      | Error e -> Alcotest.fail ("find failed: " ^ e))

let test_sync_skips_non_default_branch () =
  with_temp_base_path (fun base_path ->
      with_advance_fixture base_path (fun ~origin ~clone repo ->
          commit_origin origin "two\n" "second";
          git ~cwd:clone [ "checkout"; "-b"; "feature" ];
          match sync_ok ~base_path repo with
          | Repo_sync.Skipped_not_on_default_branch { default = _; current } ->
              Alcotest.(check string) "reports checked-out branch" "feature" current
          | other -> check_outcome "skipped_not_on_default_branch" other))

(* Some versions of git record it on the next fetch, unless told not to. *)
let test_sync_advances_onto_no_guess () =
  with_temp_base_path (fun base_path ->
      with_advance_fixture base_path (fun ~origin ~clone repo ->
          commit_origin origin "two\n" "second";
          git ~cwd:clone [ "config"; "remote.origin.followRemoteHEAD"; "never" ];
          git ~cwd:clone [ "remote"; "set-head"; "origin"; "--delete" ];
          check_outcome "advance_inspect_failed" (sync_ok ~base_path repo);
          Alcotest.(check (option string)) "none is recorded" None
            (recorded_branch ~base_path repo);
          Alcotest.(check string) "the tree is as it was" "one\n"
            (read_file (Filename.concat clone "file.txt"))))

exception Stopped

let row ~base_path id =
  match Repo_store.find ~base_path id with
  | Ok row -> row
  | Error e -> Alcotest.fail e

let cancelled_sync ~base_path ~before repo =
  match
    Eio.Cancel.sub (fun context ->
        before context;
        Repo_sync.sync_repository ~base_path repo)
  with
  | Ok _ | Error _ -> Alcotest.fail "the cancelled sync returned"
  | exception Eio.Cancel.Cancelled _ -> ()

(* The other fiber holds the catalog's lock until the clone has moved, so the
   sync is waiting to write its last status when it is cancelled. *)
let test_a_sync_cancelled_at_its_last_write_is_tried_again () =
  with_temp_base_path (fun base_path ->
      with_advance_fixture base_path (fun ~origin ~clone repo ->
          commit_origin origin "two\n" "second";
          Eio_main.run (fun _env ->
              let context, give_context = Eio.Promise.create () in
              let cloning, says_cloning = Eio.Promise.create () in
              Repo_store.install_written_observer (fun ~base_path:_ ->
                  ignore (Eio.Promise.try_resolve says_cloning () : bool));
              Fun.protect
                ~finally:(fun () ->
                  Repo_store.install_written_observer (fun ~base_path:_ -> ()))
                (fun () ->
                  Eio.Fiber.both
                    (fun () ->
                      cancelled_sync ~base_path repo
                        ~before:(Eio.Promise.resolve give_context))
                    (fun () ->
                      let context = Eio.Promise.await context in
                      Eio.Promise.await cloning;
                      File_lock_eio.with_lock
                        (Filename.concat base_path ".masc/config/repositories.toml")
                        (fun () ->
                          while read_file (Filename.concat clone "file.txt") <> "two\n" do
                            Eio.Fiber.yield ()
                          done;
                          Eio.Cancel.cancel context Stopped))));
          Alcotest.(check bool)
            "its end is stored" true
            (match (row ~base_path repo.id).status with
             | Error _ -> true
             | Active | Paused | Cloning -> false)))

let test_a_sync_cancelled_before_it_starts_leaves_its_row () =
  with_temp_base_path (fun base_path ->
      let paused = { (sample_repo "r1") with status = Paused } in
      (match Repo_store.save_all ~base_path [ paused ] with
       | Ok () -> ()
       | Error e -> Alcotest.fail ("save_all failed: " ^ e));
      Eio_main.run (fun _env ->
          cancelled_sync ~base_path paused
            ~before:(fun context -> Eio.Cancel.cancel context Stopped));
      Alcotest.(check bool)
        "the row still says paused" true
        ((row ~base_path paused.id).status = Paused))

(* The server was killed during a fetch, so the catalog still says Cloning. *)
let test_sync_all_resumes_an_unrecorded_sync () =
  with_temp_base_path (fun base_path ->
      with_advance_fixture base_path (fun ~origin ~clone repo ->
          commit_origin origin "two\n" "second";
          let gone =
            { repo with
              id = "gone";
              url = Result.get_ok (Git_url.of_string (origin ^ "-gone"));
              local_path = clone ^ "-gone"
            }
          in
          let status id = (row ~base_path id).status in
          (match
             Repo_store.save_all ~base_path [ { repo with status = Cloning }; gone ]
           with
           | Ok () -> ()
           | Error e -> Alcotest.fail ("save_all failed: " ^ e));
          (match Repo_sync.sync_all ~base_path ~now:(Int64.of_int 1700004000) with
           | Error e -> Alcotest.fail ("sync_all failed: " ^ e)
           | Ok results ->
             Alcotest.(check (list (pair string bool))) "each repository with its result"
               [ "gone", false; "r1", true ]
               (List.map (fun ((r : repository), result) -> r.id, Result.is_ok result) results
                |> List.sort compare));
          Alcotest.(check string) "the clone follows its remote again" "two\n"
            (read_file (Filename.concat clone "file.txt"));
          Alcotest.(check bool) "its end is stored" true (status "r1" = Active);
          Alcotest.(check bool) "so is a failure" true
            (match status "gone" with
             | Error _ -> true
             | Active | Paused | Cloning -> false)))

(* The operator pauses the repository that waits for its turn. *)
let test_sync_all_leaves_a_repository_paused_meanwhile () =
  with_temp_base_path (fun base_path ->
      let save ~base_path rows =
        match Repo_store.save_all ~base_path rows with
        | Ok () -> ()
        | Error e -> Alcotest.fail ("save_all failed: " ^ e)
      in
      let rows () =
        match Repo_store.load_all ~base_path with
        | Ok catalog -> catalog.Repo_store.repositories
        | Error e -> Alcotest.fail ("load_all failed: " ^ e)
      in
      let catalog base = Filename.concat base ".masc/config/repositories.toml" in
      let unreachable id =
        { (sample_repo id) with
          url = Result.get_ok (Git_url.of_string (Filename.concat base_path ("no-" ^ id)));
          local_path = Filename.concat base_path id
        }
      in
      save ~base_path [ unreachable "r1"; unreachable "r2" ];
      let ignore_writes () = Repo_store.install_written_observer (fun ~base_path:_ -> ()) in
      (* The first write says that one of them is being cloned. It is seen with
         the catalog's lock held, so the pause is written beside the store. *)
      Repo_store.install_written_observer (fun ~base_path:_ ->
          ignore_writes ();
          let elsewhere = Filename.concat base_path "elsewhere" in
          save ~base_path:elsewhere
            (List.map
               (fun (repo : repository) ->
                 if repo.status = Cloning then repo else { repo with status = Paused })
               (rows ()));
          write_file (catalog base_path) (read_file (catalog elsewhere)));
      Fun.protect ~finally:ignore_writes (fun () ->
          match Repo_sync.sync_all ~base_path ~now:(Int64.of_int 1700004000) with
          | Error e -> Alcotest.fail ("sync_all failed: " ^ e)
          | Ok results ->
            Alcotest.(check int) "one repository was synced" 1 (List.length results));
      Alcotest.(check int) "the other is still paused" 1
        (List.length (List.filter (fun (repo : repository) -> repo.status = Paused) (rows ()))))

let () =
  Alcotest.run "Repo_sync"
    [
      ( "should_sync",
        [
          Alcotest.test_case "auto_sync disabled" `Quick test_should_sync_auto_sync_disabled;
          Alcotest.test_case "interval not elapsed" `Quick test_should_sync_interval_not_elapsed;
          Alcotest.test_case "interval elapsed" `Quick test_should_sync_interval_elapsed;
          Alcotest.test_case "exact boundary" `Quick test_should_sync_exact_boundary;
          Alcotest.test_case "zero interval" `Quick test_should_sync_zero_interval;
          Alcotest.test_case "large elapsed" `Quick test_should_sync_large_elapsed;
          Alcotest.test_case "negative elapsed" `Quick test_should_sync_negative_elapsed;
          Alcotest.test_case "by status" `Quick test_should_sync_by_status;
        ] );
      ( "sync_all",
        [
          Alcotest.test_case "empty repos" `Quick test_sync_all_empty_repos;
          Alcotest.test_case "no due repos" `Quick test_sync_all_no_due_repos;
          Alcotest.test_case "resumes an unrecorded sync" `Quick
            test_sync_all_resumes_an_unrecorded_sync;
          Alcotest.test_case "goes on beside a row it cannot read" `Quick
            test_sync_all_goes_on_beside_a_row_it_cannot_read;
          Alcotest.test_case "leaves a repository paused meanwhile" `Quick
            test_sync_all_leaves_a_repository_paused_meanwhile;
        ] );
      ( "advance_working_tree",
        [
          Alcotest.test_case "advances clean clone" `Quick test_sync_advances_clean_clone;
          Alcotest.test_case "suppresses post-merge hook" `Quick
            test_sync_fast_forward_suppresses_post_merge_hook;
          Alcotest.test_case "already current" `Quick test_sync_already_current;
          Alcotest.test_case "preserves dirty tree" `Quick test_sync_preserves_dirty_tree;
          Alcotest.test_case "refuses diverged clone" `Quick test_sync_refuses_diverged_clone;
          Alcotest.test_case "refuses a Keeper's folder" `Quick test_sync_refuses_a_keepers_folder;
          Alcotest.test_case "skips non-default branch" `Quick test_sync_skips_non_default_branch;
          Alcotest.test_case "advances onto no guess" `Quick test_sync_advances_onto_no_guess;
          Alcotest.test_case "a sync cancelled at its last write is tried again" `Quick
            test_a_sync_cancelled_at_its_last_write_is_tried_again;
          Alcotest.test_case "a sync cancelled before it starts leaves its row" `Quick
            test_a_sync_cancelled_before_it_starts_leaves_its_row;
        ] );
    ]
