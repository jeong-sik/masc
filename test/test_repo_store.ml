(** Tests for Repo_store module *)

open Repo_manager_types

let with_temp_base_path f =
  let dir = Filename.temp_file "repo_store_test" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let config_dir = Filename.concat dir ".masc" in
  Unix.mkdir config_dir 0o755;
  let config_subdir = Filename.concat config_dir "config" in
  Unix.mkdir config_subdir 0o755;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)

let git_url text = Result.get_ok (Git_url.of_string text)

let sample_repo id =
  {
    id;
    name = "test-repo-" ^ id;
    url = git_url ("https://github.com/test/" ^ id);
    local_path = "repos/" ^ id;
    aliases = [];
    default_branch = Some (Result.get_ok (Branch.of_string "main"));
    keepers = [ "keeper-a"; "keeper-b" ];
    status = Active;
    auto_sync = true;
    sync_interval = Sync_interval.default;
    created_at = Int64.of_int 1700000000;
    updated_at = Int64.of_int 1700000100;
  }

let write_file path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

let init_empty_store base_path =
  let toml_path = Filename.concat (Filename.concat base_path ".masc") "config" in
  let toml_file = Filename.concat toml_path "repositories.toml" in
  write_file toml_file "[repository]\n"

let complete_repository_toml ?(id = "demo")
    ?(url = "https://github.com/example/demo.git") ?(aliases = "[]")
    ?(default_branch = "main") ?(status = "Active") ?status_error
    ?(sync_interval = 300) () =
  let status_error =
    match status_error with
    | None -> ""
    | Some message -> Printf.sprintf "status_error = \"%s\"\n" message
  in
  Printf.sprintf
    "[repository.%s]\n\
     name = \"demo\"\n\
     url = \"%s\"\n\
     local_path = \"repos/demo\"\n\
     aliases = %s\n\
     default_branch = \"%s\"\n\
     keepers = []\n\
     status = \"%s\"\n\
     %s\
     auto_sync = false\n\
     sync_interval = %d\n\
     created_at = 1700000000\n\
     updated_at = 1700000100\n"
    id url aliases default_branch status status_error sync_interval

(* The file says [demo] is no repository, and why: the reason names [field]. *)
let check_demo_is_not_read ~base_path field =
  match Repo_store.load_all ~base_path with
  | Error error -> Alcotest.fail error
  | Ok { Repo_store.repositories; unreadable } ->
    Alcotest.(check int) "no repository is made of the row" 0
      (List.length repositories);
    Alcotest.(check (list string)) "the row" [ "demo" ]
      (List.map (fun (row : Repo_store.unreadable_row) -> row.row_id) unreadable);
    List.iter
      (fun (row : Repo_store.unreadable_row) ->
        Alcotest.(check bool) ("its reason names " ^ field) true
          (String_util.contains_substring row.reason ("repository.demo." ^ field)))
      unreadable

let test_load_missing_catalog_is_empty () =
  with_temp_base_path (fun base_path ->
      match Repo_store.load_all ~base_path with
      | Ok { Repo_store.repositories; _ } ->
        Alcotest.(check int) "empty catalog" 0 (List.length repositories)
      | Error e -> Alcotest.fail ("unexpected error: " ^ e))

let test_save_and_load_roundtrip () =
  with_temp_base_path (fun base_path ->
      let repos = [ { (sample_repo "r1") with aliases = [ "keeper" ] }; sample_repo "r2" ] in
      match Repo_store.save_all ~base_path repos with
      | Error e -> Alcotest.fail ("save failed: " ^ e)
      | Ok () -> (
          match Repo_store.load_all ~base_path with
          | Error e -> Alcotest.fail ("load failed: " ^ e)
          | Ok { Repo_store.repositories = loaded; _ } ->
              Alcotest.(check int) "count" 2 (List.length loaded);
              let ids = List.map (fun (r : repository) -> r.id) loaded in
              Alcotest.(check bool) "has r1" true (List.mem "r1" ids);
              Alcotest.(check bool) "has r2" true (List.mem "r2" ids);
              let r1 = List.find (fun (r : repository) -> String.equal r.id "r1") loaded in
              Alcotest.(check (list string)) "aliases roundtrip" [ "keeper" ] r1.aliases))

let test_empty_catalog_roundtrip () =
  with_temp_base_path (fun base_path ->
      match Repo_store.save_all ~base_path [] with
      | Error error -> Alcotest.fail ("save failed: " ^ error)
      | Ok () ->
        match Repo_store.load_all ~base_path with
        | Error error -> Alcotest.fail ("load failed: " ^ error)
        | Ok { Repo_store.repositories; _ } ->
          Alcotest.(check int) "explicit empty catalog" 0
            (List.length repositories))

let test_add_new_repo () =
  with_temp_base_path (fun base_path ->
      init_empty_store base_path;
      let repo = sample_repo "new-repo" in
      match Repo_store.add ~base_path repo with
      | Error e -> Alcotest.fail ("add failed: " ^ e)
      | Ok added ->
          Alcotest.(check string) "id" "new-repo" added.id;
          match Repo_store.load_all ~base_path with
          | Ok { Repo_store.repositories = loaded; _ } ->
              Alcotest.(check int) "count after add" 1 (List.length loaded)
          | Error e -> Alcotest.fail ("load after add failed: " ^ e))

let test_add_duplicate_fails () =
  with_temp_base_path (fun base_path ->
      let repo = sample_repo "dup-repo" in
      match Repo_store.add ~base_path repo with
      | Error e -> Alcotest.fail ("first add failed: " ^ e)
      | Ok _ -> (
          match Repo_store.add ~base_path repo with
          | Ok _ -> Alcotest.fail "expected error for duplicate"
          | Error msg ->
              Alcotest.(check bool) "mentions already exists" true
              (String_util.contains_substring msg "already exists")))

let test_add_rejects_blank_local_path () =
  with_temp_base_path (fun base_path ->
      let repository = { (sample_repo "blank") with local_path = "  " } in
      match Repo_store.add ~base_path repository with
      | Ok _ -> Alcotest.fail "blank local_path must be rejected"
      | Error error ->
        Alcotest.(check bool) "names local_path" true
          (String_util.contains_substring error "local_path"))

(* git runs in a registered folder on this host, and a sandbox writes its
   Keeper's folder. *)
let test_a_keepers_folder_is_no_place_for_a_repository () =
  with_temp_base_path (fun base_path ->
      let in_base = Filename.concat base_path in
      let keeper = ".masc/playground/docker/analyst" in
      List.iter
        (fun dir -> Unix.mkdir (in_base dir) 0o755)
        [ ".masc/playground"; ".masc/playground/docker"; keeper ];
      Unix.symlink (in_base keeper) (in_base "linked");
      match Repo_store.add ~base_path (sample_repo "kept") with
      | Error error -> Alcotest.fail ("add failed: " ^ error)
      | Ok kept ->
        List.iter
          (fun local_path ->
            (match Repo_store.add ~base_path { (sample_repo "new") with local_path } with
             | Ok _ -> Alcotest.failf "%s must not be registered" local_path
             | Error _ -> ());
            match Repo_store.update ~base_path kept.id { kept with local_path } with
            | Ok _ -> Alcotest.failf "a repository must not move to %s" local_path
            | Error _ -> ())
          [ keeper ^ "/repos/masc"; in_base (keeper ^ "/repos/masc"); "linked/repos/masc" ];
        (match Repo_store.load_all ~base_path with
         | Error error -> Alcotest.fail ("load failed: " ^ error)
         | Ok { Repo_store.repositories = stored; _ } ->
           Alcotest.(check (list string)) "the catalog keeps the one it had" [ kept.local_path ]
             (List.map (fun (repo : repository) -> repo.local_path) stored)))

(* A Keeper can lead a link of its own somewhere else at any time. *)
let test_git_works_in_the_folder_that_was_judged () =
  with_temp_base_path (fun base_path ->
      let in_base = Filename.concat (Unix.realpath base_path) in
      let keeper = ".masc/playground/analyst" in
      List.iter (fun dir -> Unix.mkdir (in_base dir) 0o755) [ ".masc/playground"; keeper; "repos" ];
      Unix.symlink (in_base "repos") (in_base (keeper ^ "/link"));
      let repo = { (sample_repo "linked") with local_path = keeper ^ "/link" } in
      Alcotest.(check (result string string)) "the folder, not the link" (Ok (in_base "repos"))
        (Repo_store.git_folder ~base_path repo))

(* A row edited by hand, or registered before that was refused, still loads. *)
let test_a_stored_row_in_a_keepers_folder_can_be_paused () =
  with_temp_base_path (fun base_path ->
      let get = function Ok value -> value | Error msg -> Alcotest.fail msg in
      let keeper = ".masc/playground/docker/analyst/repos/" in
      let stored = { (sample_repo "stored") with local_path = keeper ^ "masc" } in
      Repo_store.save_all ~base_path [ stored ] |> get;
      let update repository = Repo_store.update ~base_path stored.id repository in
      let paused = update { stored with status = Paused; auto_sync = false } |> get in
      Alcotest.(check bool) "the timer leaves it" false paused.auto_sync;
      (match update { paused with local_path = keeper ^ "other" } with
       | Ok _ -> Alcotest.fail "a repository must not move to a Keeper's folder"
       | Error _ -> ());
      let moved = update { paused with local_path = "repos/masc" } |> get in
      Alcotest.(check string) "it can move out" "repos/masc" moved.local_path)

let test_find_existing () =
  with_temp_base_path (fun base_path ->
      let repo = sample_repo "find-me" in
      match Repo_store.add ~base_path repo with
      | Error e -> Alcotest.fail ("add failed: " ^ e)
      | Ok _ -> (
          match Repo_store.find ~base_path "find-me" with
          | Error e -> Alcotest.fail ("find failed: " ^ e)
          | Ok found -> Alcotest.(check string) "name" "test-repo-find-me" found.name))

let test_find_missing () =
  with_temp_base_path (fun base_path ->
      match Repo_store.find ~base_path "missing" with
      | Ok _ -> Alcotest.fail "expected error for missing repo"
      | Error msg ->
          Alcotest.(check bool) "mentions not found" true (String_util.contains_substring msg "not found"))

let test_remove_existing () =
  with_temp_base_path (fun base_path ->
      init_empty_store base_path;
      let repo = sample_repo "to-remove" in
      match Repo_store.add ~base_path repo with
      | Error e -> Alcotest.fail ("add failed: " ^ e)
      | Ok _ -> (
          match Repo_store.remove ~base_path "to-remove" with
          | Error e -> Alcotest.fail ("remove failed: " ^ e)
          | Ok () -> (
              match Repo_store.load_all ~base_path with
              | Ok { Repo_store.repositories = loaded; _ } ->
                  Alcotest.(check int) "count after remove" 0 (List.length loaded)
              | Error e -> Alcotest.fail ("load after remove failed: " ^ e))))

let test_remove_missing () =
  with_temp_base_path (fun base_path ->
      match Repo_store.remove ~base_path "missing" with
      | Ok _ -> Alcotest.fail "expected error for missing repo"
      | Error msg ->
          Alcotest.(check bool) "mentions not found" true (String_util.contains_substring msg "not found"))

let test_update_status_existing () =
  with_temp_base_path (fun base_path ->
      let repo = sample_repo "status-test" in
      match Repo_store.add ~base_path repo with
      | Error e -> Alcotest.fail ("add failed: " ^ e)
      | Ok _ -> (
          match Repo_store.update_status ~base_path "status-test" Paused with
          | Error e -> Alcotest.fail ("update_status failed: " ^ e)
          | Ok () -> (
              match Repo_store.find ~base_path "status-test" with
              | Ok found -> (
                  match found.status with
                  | Paused -> ()
                  | _ -> Alcotest.fail "expected Paused status")
              | Error e -> Alcotest.fail ("find after update failed: " ^ e))))

let test_update_status_missing () =
  with_temp_base_path (fun base_path ->
      match Repo_store.update_status ~base_path "missing" Paused with
      | Ok _ -> Alcotest.fail "expected error for missing repo"
      | Error msg ->
          Alcotest.(check bool) "mentions not found" true (String_util.contains_substring msg "not found"))

let test_end_sync_keeps_a_pause () =
  with_temp_base_path (fun base_path ->
      let get = function Ok value -> value | Error msg -> Alcotest.fail msg in
      let repo = sample_repo "syncing" in
      let _ = Repo_store.add ~base_path repo |> get in
      let ended_over stored =
        Repo_store.update_status ~base_path repo.id stored |> get;
        Repo_store.end_sync ~base_path repo.id Active |> get;
        (Repo_store.find ~base_path repo.id |> get).status
      in
      Alcotest.(check bool) "the sync's own word is replaced" true
        (ended_over Cloning = Active);
      Alcotest.(check bool) "so is the failure of a sync beside it" true
        (ended_over (Error "locked") = Active);
      Alcotest.(check bool) "a pause made during the sync stays" true
        (ended_over Paused = Paused))

let test_update_existing () =
  with_temp_base_path (fun base_path ->
      let repo = sample_repo "update-test" in
      match Repo_store.add ~base_path repo with
      | Error e -> Alcotest.fail ("add failed: " ^ e)
      | Ok _ -> (
          let updated =
            { repo with name = "updated-name"; url = git_url "https://github.com/test/updated" }
          in
          match Repo_store.update ~base_path "update-test" updated with
          | Error e -> Alcotest.fail ("update failed: " ^ e)
          | Ok persisted ->
              Alcotest.(check string) "name updated" "updated-name" persisted.name;
              Alcotest.(check string) "url updated" "https://github.com/test/updated"
                (persisted.url :> string);
              Alcotest.(check bool) "updated_at non-zero" true (Int64.compare persisted.updated_at Int64.zero > 0)))

let test_guarded_update () =
  with_temp_base_path (fun base_path ->
      let get = function Ok value -> value | Error msg -> Alcotest.fail msg in
      let repo = sample_repo "guarded" in
      let incoming = { repo with name = "imported" } in
      let _ = Repo_store.add ~base_path repo |> get in
      let edited = { repo with url = git_url "https://github.com/test/edited" } in
      let _ = Repo_store.update ~base_path repo.id edited |> get in
      let update expected =
        Repo_store.update_if_current ~base_path repo.id incoming
          ~matches:(fun (current : repository) -> current.url = expected) |> get
      in
      Alcotest.(check bool) "stale settings conflict" true (Option.is_none (update repo.url));
      let after_conflict = Repo_store.find ~base_path repo.id |> get in
      Alcotest.(check string) "the later edit is preserved" (edited.url :> string)
        (after_conflict.url :> string);
      Repo_store.update_status ~base_path repo.id Paused |> get;
      match update edited.url with
      | None -> Alcotest.fail "matching settings should commit"
      | Some saved ->
        Alcotest.(check string) "incoming settings are saved" incoming.name saved.name;
        Alcotest.(check bool) "the latest status survives" true (saved.status = Paused))

let test_update_missing () =
  with_temp_base_path (fun base_path ->
      match Repo_store.update ~base_path "missing" (sample_repo "missing") with
      | Ok _ -> Alcotest.fail "expected error for missing repo"
      | Error msg ->
          Alcotest.(check bool) "mentions not found" true (String_util.contains_substring msg "not found"))

let test_update_rejects_blank_local_path () =
  with_temp_base_path (fun base_path ->
      let repository = sample_repo "update-blank" in
      match Repo_store.add ~base_path repository with
      | Error error -> Alcotest.fail ("add failed: " ^ error)
      | Ok _ ->
        let update = { repository with local_path = "" } in
        match Repo_store.update ~base_path repository.id update with
        | Ok _ -> Alcotest.fail "blank local_path must be rejected"
        | Error error ->
          Alcotest.(check bool) "names local_path" true
            (String_util.contains_substring error "local_path"))

let test_local_path_absolute_preserved () =
  let repo = { (sample_repo "abs") with local_path = "/absolute/path" } in
  let path = Repo_store.local_path ~base_path:"/tmp/base" repo in
  Alcotest.(check string) "absolute preserved" "/absolute/path" path

let test_local_path_relative_resolved () =
  let repo = { (sample_repo "rel") with local_path = "repos/rel" } in
  let path = Repo_store.local_path ~base_path:"/tmp/base" repo in
  Alcotest.(check string) "relative resolved" "/tmp/base/repos/rel" path

let test_status_roundtrip () =
  let statuses = [ Active; Paused; Cloning; Error "network failure" ] in
  with_temp_base_path (fun base_path ->
      List.iteri
        (fun index status ->
          let repository = { (sample_repo (string_of_int index)) with status } in
          match Repo_store.save_all ~base_path [ repository ] with
          | Error error -> Alcotest.fail ("save failed: " ^ error)
          | Ok () ->
            match Repo_store.load_all ~base_path with
            | Error error -> Alcotest.fail ("load failed: " ^ error)
            | Ok { Repo_store.repositories = [ loaded ]; _ } ->
              Alcotest.(check bool) "status roundtrip" true
                (equal_repository_status status loaded.status)
            | Ok { Repo_store.repositories; _ } ->
              Alcotest.failf "expected one repository, got %d"
                (List.length repositories))
        statuses)

let test_load_rejects_incomplete_repository () =
  with_temp_base_path (fun base_path ->
      let path = Filename.concat base_path ".masc/config/repositories.toml" in
      write_file path
        "[repository.demo]\n\
         name = \"demo\"\n\
         url = \"https://github.com/example/demo.git\"\n";
      check_demo_is_not_read ~base_path "local_path")

let test_load_rejects_missing_repository_table () =
  with_temp_base_path (fun base_path ->
      let path = Filename.concat base_path ".masc/config/repositories.toml" in
      write_file path "";
      match Repo_store.load_all ~base_path with
      | Ok _ -> Alcotest.fail "catalog without repository table must be rejected"
      | Error error ->
          Alcotest.(check bool) "names required table" true
            (String_util.contains_substring error "required repository table"))

let test_load_rejects_unknown_top_level_field () =
  with_temp_base_path (fun base_path ->
      let path = Filename.concat base_path ".masc/config/repositories.toml" in
      write_file path "answer = 42\n";
      match Repo_store.load_all ~base_path with
      | Ok _ -> Alcotest.fail "unknown top-level field must be rejected"
      | Error error ->
        Alcotest.(check bool) "names unknown top-level field" true
          (String_util.contains_substring error "unknown top-level field answer"))

let test_load_rejects_noncanonical_status () =
  with_temp_base_path (fun base_path ->
      let path = Filename.concat base_path ".masc/config/repositories.toml" in
      write_file path
        "[repository.demo]\n\
         name = \"demo\"\n\
         url = \"https://github.com/example/demo.git\"\n\
         local_path = \"repos/demo\"\n\
         aliases = []\n\
         default_branch = \"main\"\n\
         keepers = []\n\
         status = \"active\"\n\
         auto_sync = false\n\
         sync_interval = 300\n\
         created_at = 1700000000\n\
         updated_at = 1700000100\n";
      check_demo_is_not_read ~base_path "status")

let test_load_rejects_unknown_field () =
  with_temp_base_path (fun base_path ->
      let path = Filename.concat base_path ".masc/config/repositories.toml" in
      write_file path
        "[repository.demo]\n\
         name = \"demo\"\n\
         url = \"https://github.com/example/demo.git\"\n\
         local_path = \"repos/demo\"\n\
         aliases = []\n\
         default_branch = \"main\"\n\
         keepers = []\n\
         status = \"Active\"\n\
         auto_sync = false\n\
         sync_interval = 300\n\
         created_at = 1700000000\n\
         updated_at = 1700000100\n\
         retired_path = \"old\"\n";
      check_demo_is_not_read ~base_path "retired_path")

let test_load_rejects_wrong_field_type () =
  with_temp_base_path (fun base_path ->
      let path = Filename.concat base_path ".masc/config/repositories.toml" in
      write_file path (complete_repository_toml ~aliases:"\"alias\"" ());
      check_demo_is_not_read ~base_path "aliases")

let test_error_status_requires_message () =
  with_temp_base_path (fun base_path ->
      let path = Filename.concat base_path ".masc/config/repositories.toml" in
      write_file path (complete_repository_toml ~status:"Error" ());
      check_demo_is_not_read ~base_path "status_error")

let test_load_rejects_negative_sync_interval () =
  with_temp_base_path (fun base_path ->
      let path = Filename.concat base_path ".masc/config/repositories.toml" in
      write_file path (complete_repository_toml ~sync_interval:(-1) ());
      check_demo_is_not_read ~base_path "sync_interval")

let test_load_accepts_zero_sync_interval () =
  with_temp_base_path (fun base_path ->
      let path = Filename.concat base_path ".masc/config/repositories.toml" in
      write_file path (complete_repository_toml ~sync_interval:0 ());
      match Repo_store.load_all ~base_path with
      | Error error -> Alcotest.fail ("zero sync_interval must be accepted: " ^ error)
      | Ok { Repo_store.repositories = [ repo ]; _ } ->
        Alcotest.(check int) "sync_interval is 0" 0 (repo.sync_interval :> int)
      | Ok { Repo_store.repositories; _ } ->
        Alcotest.failf "expected one repository, got %d" (List.length repositories))

let test_load_rejects_repeated_repository () =
  with_temp_base_path (fun base_path ->
      let path = Filename.concat base_path ".masc/config/repositories.toml" in
      write_file path (complete_repository_toml () ^ complete_repository_toml ());
      match Repo_store.load_all ~base_path with
      | Error (_ : string) -> ()
      | Ok (_ : Repo_store.catalog) ->
        Alcotest.fail "a repository declared twice must be refused")

(* Each row of the file is judged for itself. The one that is no repository
   stands beside the other with its reason, no save of the other loses it, and
   it goes when it is taken out. *)
let test_a_row_that_is_not_read_stops_no_other () =
  let broken ?url ?default_branch ?sync_interval () =
    complete_repository_toml ~id:"broken" ?url ?default_branch ?sync_interval ()
  in
  List.iter
    (fun (fault, field, row) ->
      with_temp_base_path (fun base_path ->
          let get what = function
            | Ok value -> value
            | Error detail -> Alcotest.failf "%s, %s: %s" fault what detail
          in
          let check_rows moment ~read ~not_read =
            let catalog : Repo_store.catalog =
              get moment (Repo_store.load_all ~base_path)
            in
            Alcotest.(check (pair (list string) (list string)))
              (fault ^ ", " ^ moment)
              (read, not_read)
              ( List.map (fun (repo : repository) -> repo.id) catalog.repositories
              , List.map
                  (fun (row : Repo_store.unreadable_row) -> row.row_id)
                  catalog.unreadable )
          in
          write_file
            (Filename.concat base_path ".masc/config/repositories.toml")
            (row ^ complete_repository_toml ());
          check_rows "as the file came" ~read:[ "demo" ] ~not_read:[ "broken" ];
          (match Repo_store.find ~base_path "broken" with
           | Ok (_ : repository) -> Alcotest.failf "%s: the row was read" fault
           | Error reason ->
             Alcotest.(check bool) (fault ^ ": the reason names the field") true
               (String_util.contains_substring reason ("repository.broken." ^ field)));
          get "a save of the other row"
            (Repo_store.update_status ~base_path "demo" Paused);
          check_rows "after that save" ~read:[ "demo" ] ~not_read:[ "broken" ];
          get "the removal" (Repo_store.remove ~base_path "broken");
          check_rows "after the removal" ~read:[ "demo" ] ~not_read:[]))
    [ "a blank branch", "default_branch", broken ~default_branch:" " ()
    ; "an option for a branch", "default_branch", broken ~default_branch:"--output=x" ()
    ; "an option for an address", "url", broken ~url:"--upload-pack=x" ()
    ; "an interval below zero", "sync_interval", broken ~sync_interval:(-1) ()
    ]

let test_an_address_and_a_branch_lose_the_blanks_around_them () =
  with_temp_base_path (fun base_path ->
      write_file
        (Filename.concat base_path ".masc/config/repositories.toml")
        (complete_repository_toml ~url:" https://github.com/example/demo.git "
           ~default_branch:" main" ());
      match Repo_store.find ~base_path "demo" with
      | Error error -> Alcotest.fail error
      | Ok repo ->
        Alcotest.(check (pair string string)) "address and branch"
          ("https://github.com/example/demo.git", "main")
          ((repo.url :> string), Option.fold ~none:"none" ~some:(fun (branch : Branch.t) -> (branch :> string))
              repo.default_branch))

let test_load_reads_a_file_changed_at_once () =
  with_temp_base_path (fun base_path ->
      let path = Filename.concat base_path ".masc/config/repositories.toml" in
      (* Same length, written back to back: only the bytes tell them apart. *)
      List.iter
        (fun sync_interval ->
          write_file path (complete_repository_toml ~sync_interval ());
          match Repo_store.load_all ~base_path with
          | Ok { Repo_store.repositories = [ repo ]; _ } ->
            Alcotest.(check int) "the interval in the file" sync_interval
              (repo.sync_interval :> int)
          | Ok { Repo_store.repositories; _ } ->
            Alcotest.failf "expected one repository, got %d" (List.length repositories)
          | Error error -> Alcotest.fail error)
        [ 300; 400; 300 ])

let pool_jobs_named suffix =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job -> String.ends_with ~suffix (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

(* A write leaves its rows decoded, so the reads after it decode nothing. A
   file someone else wrote is decoded once, on the pool. *)
let test_rows_are_decoded_once_on_the_pool () =
  with_temp_base_path (fun base_path ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      Domain_pool_ref.set
        (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
      Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
      let decoded () = pool_jobs_named "Repo_store.decode_content"
      and written () = pool_jobs_named "Repo_store.write_all" in
      let ids () =
        match Repo_store.load_all ~base_path with
        | Ok { Repo_store.repositories; _ } ->
          List.map (fun (repo : repository) -> repo.id) repositories
        | Error error -> Alcotest.fail error
      in
      let written_before = written () and decoded_before = decoded () in
      (match Repo_store.save_all ~base_path [ sample_repo "r1"; sample_repo "r2" ] with
       | Ok () -> ()
       | Error error -> Alcotest.fail error);
      (match Repo_store.update_status ~base_path "r2" Paused with
       | Ok () -> ()
       | Error error -> Alcotest.fail error);
      Alcotest.(check (list string)) "the rows written" [ "r1"; "r2" ] (ids ());
      Alcotest.(check int) "one job for each write" (written_before + 2) (written ());
      Alcotest.(check int) "no read decoded" decoded_before (decoded ());
      write_file
        (Filename.concat base_path ".masc/config/repositories.toml")
        (complete_repository_toml ());
      Alcotest.(check (list string)) "the file another program wrote" [ "demo" ] (ids ());
      Alcotest.(check (list string)) "read again" [ "demo" ] (ids ());
      Alcotest.(check int) "decoded once" (decoded_before + 1) (decoded ()))

(* The callback runs under the store lock with nothing between it and the
   write, so the writer is waiting for the pool when the cancellation comes. *)
let test_a_write_cancelled_under_the_lock_finishes () =
  with_temp_base_path (fun base_path ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      Domain_pool_ref.set
        (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
      Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
      let saved = sample_repo "r1" in
      (match Repo_store.save_all ~base_path [ saved ] with
       | Ok () -> ()
       | Error error -> Alcotest.fail error);
      let under_lock, holds_the_lock = Eio.Promise.create () in
      Eio.Fiber.first
        (fun () ->
          match
            Repo_store.update_if_current ~base_path saved.id
              ~matches:(fun (_ : repository) ->
                Eio.Promise.resolve holds_the_lock ();
                true)
              { saved with name = "renamed" }
          with
          | Ok (Some (_ : repository)) -> ()
          | Ok None -> Alcotest.fail "the row was not matched"
          | Error error -> Alcotest.fail error)
        (fun () -> Eio.Promise.await under_lock);
      match Repo_store.load_all ~base_path with
      | Ok { Repo_store.repositories = [ repo ]; _ } ->
        Alcotest.(check string) "the write finished" "renamed" repo.name
      | Ok { Repo_store.repositories; _ } ->
        Alcotest.failf "expected one repository, got %d" (List.length repositories)
      | Error error -> Alcotest.fail error)

let run_git_quiet args =
  let devnull = Unix.openfile "/dev/null" [ Unix.O_WRONLY ] 0 in
  Fun.protect
    ~finally:(fun () -> Unix.close devnull)
    (fun () ->
      let argv = Array.of_list ("git" :: args) in
      try
        let pid = Unix.create_process "git" argv Unix.stdin devnull devnull in
        match Unix.waitpid [] pid with
        | _, Unix.WEXITED code -> code
        | _, (Unix.WSIGNALED _ | Unix.WSTOPPED _) -> 1
      with
      | Unix.Unix_error _ -> 1)

let git_available () = run_git_quiet [ "--version" ] = 0

let init_git_repo dir url =
  ignore (run_git_quiet [ "init"; dir ]);
  ignore (run_git_quiet [ "-C"; dir; "remote"; "add"; "origin"; url ])

(* What a clone records of its origin, whose default branch is [branch]. *)
let record_default_branch dir branch =
  let git args = Alcotest.(check int) (String.concat " " args) 0 (run_git_quiet ("-C" :: dir :: args)) in
  let fetched = "refs/remotes/origin/" ^ branch in
  git
    [ "-c"; "user.name=Test"; "-c"; "user.email=test@example.com"; "commit"; "-q"
    ; "--no-verify"; "--allow-empty"; "-m"; "first" ];
  git [ "update-ref"; fetched; "HEAD" ];
  git [ "symbolic-ref"; "refs/remotes/origin/HEAD"; fetched ]

let branch_of (repo : repository) = (repo.default_branch :> string option)

let in_store label expected ~base_path =
  match Repo_store.load_all ~base_path with
  | Error error -> Alcotest.fail error
  | Ok { Repo_store.repositories; _ } ->
    Alcotest.(check (list (pair string (option string)))) label expected
      (List.map (fun (repo : repository) -> repo.id, branch_of repo) repositories
       |> List.sort compare)

let test_the_default_branch_is_what_the_folder_says () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
      let get = function Ok value -> value | Error msg -> Alcotest.fail msg in
      let folder name record =
        let dir = Filename.concat base_path name in
        Unix.mkdir dir 0o755;
        init_git_repo dir ("https://github.com/test/" ^ name);
        record dir
      in
      folder "says-develop" (fun dir -> record_default_branch dir "develop");
      folder "says-master" (fun dir -> record_default_branch dir "master");
      folder "says-none" ignore;
      Alcotest.(check (list (pair string (option string)))) "found by a scan"
        [ "says-develop", Some "develop"; "says-master", Some "master"; "says-none", None ]
        (Repo_store.discover_repositories ~base_path |> get
         |> List.map (fun (repo : repository) -> repo.id, branch_of repo)
         |> List.sort compare);
      (* Each asks for [main], which none of the folders says. *)
      let row id local_path = { (sample_repo id) with local_path } in
      let added = Repo_store.add ~base_path (row "added" "says-develop") |> get in
      in_store "registered" [ "added", Some "develop" ] ~base_path;
      let paused = Repo_store.update ~base_path "added" { added with status = Paused } |> get in
      in_store "another setting changed" [ "added", Some "develop" ] ~base_path;
      ignore (Repo_store.update ~base_path "added" { paused with local_path = "says-master" } |> get);
      in_store "moved to another folder" [ "added", Some "master" ] ~base_path;
      let rows =
        [ row "develop" "says-develop"; row "gone" "no-such-folder"; row "none" "says-none" ]
      in
      Repo_store.save_all ~base_path rows |> get;
      Repo_store.refresh_default_branches ~base_path |> get;
      in_store "read again" [ "develop", Some "develop"; "gone", None; "none", None ] ~base_path;
      List.iter
        (fun (repo : repository) ->
          Alcotest.(check int64) "the time of the last sync stays" repo.updated_at
            (Repo_store.find ~base_path repo.id |> get).updated_at)
        rows)

(* Asked in such a folder, git answers for the checkout around it. *)
let test_a_folder_that_is_no_checkout_says_no_default_branch () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
      let get = function Ok value -> value | Error msg -> Alcotest.fail msg in
      let mkdir name = Unix.mkdir (Filename.concat base_path name) 0o755 in
      mkdir "around";
      init_git_repo (Filename.concat base_path "around") "https://github.com/test/around";
      record_default_branch (Filename.concat base_path "around") "develop";
      mkdir "around/inside";
      mkdir "around/broken";
      mkdir "around/broken/.git";
      mkdir "alone";
      let row id local_path = { (sample_repo id) with local_path } in
      let added = Repo_store.add ~base_path (row "moved" "around") |> get in
      ignore (Repo_store.add ~base_path (row "added" "around/inside") |> get);
      ignore (Repo_store.add ~base_path (row "broken" "around/broken") |> get);
      in_store "registered" [ "added", None; "broken", None; "moved", Some "develop" ] ~base_path;
      ignore
        (Repo_store.update ~base_path "moved" { added with local_path = "around/inside" } |> get);
      in_store "moved into it" [ "added", None; "broken", None; "moved", None ] ~base_path;
      Repo_store.save_all ~base_path [ row "alone" "alone"; row "inside" "around/inside" ] |> get;
      in_store "listed wrongly" [ "alone", Some "main"; "inside", Some "main" ] ~base_path;
      Repo_store.refresh_default_branches ~base_path |> get;
      in_store "read again" [ "alone", None; "inside", None ] ~base_path)

let test_the_default_branch_at_an_address () =
  let row id url branch =
    { (sample_repo id) with
      url = git_url url
    ; default_branch = Option.map (fun name -> Result.get_ok (Branch.of_string name)) branch
    }
  in
  let at =
    Repo_store.default_branch_at
      { Repo_store.repositories =
          [ row "a1" "https://example.com/team/a.git" None
          ; row "a2" "git@example.com:team/a.git" (Some "develop")
          ; row "b1" "https://example.com/team/b" (Some "main")
          ; row "b2" "https://example.com/team/b" (Some "develop")
          ; row "c" "/srv/team/c" (Some "main")
          ]
      ; unreadable = []
      }
  in
  List.iter
    (fun (label, url, expected) ->
      Alcotest.(check (option string)) label expected (at url :> string option))
    [ "one checkout says it, in another spelling", "https://example.com/team/a", Some "develop"
    ; "two checkouts say another", "https://example.com/team/b", None
    ; "nobody registered it", "https://example.com/team/other", None
    ; "a path is of one machine", "/srv/team/c", None
    ; "no origin", "", None
    ]

let canonical_path path =
  try Unix.realpath path with Unix.Unix_error _ | Sys_error _ -> path

let test_discover_finds_git_repos () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
        let repo_a = Filename.concat base_path "project-a" in
        Unix.mkdir repo_a 0o755;
        init_git_repo repo_a "https://github.com/test/project-a";
        match Repo_store.discover_repositories ~base_path with
        | Error e -> Alcotest.fail ("discover failed: " ^ e)
        | Ok repos ->
            Alcotest.(check int) "found 1 repo" 1 (List.length repos);
            let repo = List.hd repos in
            Alcotest.(check string) "id" "project-a" repo.id;
            Alcotest.(check string) "url" "https://github.com/test/project-a"
              (repo.url :> string);
            Alcotest.(check string) "local_path" (canonical_path repo_a) repo.local_path)

let test_discover_ignores_masc_dir () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
        let masc_dir = Filename.concat base_path ".masc" in
        if not (Sys.file_exists masc_dir) then Unix.mkdir masc_dir 0o755;
        let masc_repo = Filename.concat masc_dir "internal" in
        Unix.mkdir masc_repo 0o755;
        init_git_repo masc_repo "https://github.com/test/internal";
        match Repo_store.discover_repositories ~base_path with
        | Error e -> Alcotest.fail ("discover failed: " ^ e)
        | Ok repos ->
            Alcotest.(check int) "ignores .masc repo" 0 (List.length repos))

let test_discover_finds_grouped_workspace_repos () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
        let workspace = Filename.concat base_path "workspace" in
        let group = Filename.concat workspace "yousleepwhen" in
        let repo_dir = Filename.concat group "agent_core" in
        Unix.mkdir workspace 0o755;
        Unix.mkdir group 0o755;
        Unix.mkdir repo_dir 0o755;
        init_git_repo repo_dir "https://example.com/agent-core";
        match Repo_store.discover_repositories ~base_path with
        | Error e -> Alcotest.fail ("discover failed: " ^ e)
        | Ok repos ->
            Alcotest.(check int) "finds grouped workspace repo" 1
              (List.length repos);
            let repo = List.hd repos in
            Alcotest.(check string) "id" "agent_core" repo.id;
            Alcotest.(check string) "local_path" (canonical_path repo_dir) repo.local_path)

let test_discover_keeps_depth_cap () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
        let a = Filename.concat base_path "a" in
        let b = Filename.concat a "b" in
        let c = Filename.concat b "c" in
        let d = Filename.concat c "d" in
        Unix.mkdir a 0o755;
        Unix.mkdir b 0o755;
        Unix.mkdir c 0o755;
        Unix.mkdir d 0o755;
        init_git_repo d "https://github.com/test/too-deep";
        match Repo_store.discover_repositories ~base_path with
        | Error e -> Alcotest.fail ("discover failed: " ^ e)
        | Ok repos ->
            Alcotest.(check int) "ignores repo beyond max depth" 0
              (List.length repos))

let test_discover_ignores_hidden_dirs () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
        let cache_dir = Filename.concat base_path ".cache" in
        let cache_repo = Filename.concat cache_dir "llama.cpp" in
        Unix.mkdir cache_dir 0o755;
        Unix.mkdir cache_repo 0o755;
        init_git_repo cache_repo "https://github.com/test/llama.cpp";
        match Repo_store.discover_repositories ~base_path with
        | Error e -> Alcotest.fail ("discover failed: " ^ e)
        | Ok repos ->
            Alcotest.(check int) "ignores hidden directory repo" 0
              (List.length repos))

let test_discover_ignores_symlink_dirs () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
        let outside = Filename.temp_file "repo_store_outside" "" in
        Sys.remove outside;
        Unix.mkdir outside 0o755;
        Fun.protect
          ~finally:(fun () -> Fs_compat.remove_tree outside)
          (fun () ->
            init_git_repo outside "https://github.com/test/outside";
            let link = Filename.concat base_path "linked-outside" in
            (try Unix.symlink outside link
             with Unix.Unix_error _ -> Alcotest.skip ());
            match Repo_store.discover_repositories ~base_path with
            | Error e -> Alcotest.fail ("discover failed: " ^ e)
            | Ok repos ->
                Alcotest.(check int) "ignores symlink directory repo" 0
                  (List.length repos)))

let test_discover_relative_base_path_keeps_visible_repos () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
        let repo_a = Filename.concat base_path "project-a" in
        Unix.mkdir repo_a 0o755;
        init_git_repo repo_a "https://github.com/test/project-a";
        let cwd = Sys.getcwd () in
        Fun.protect
          ~finally:(fun () -> Sys.chdir cwd)
          (fun () ->
            Sys.chdir base_path;
            match Repo_store.discover_repositories ~base_path:"." with
            | Error e -> Alcotest.fail ("discover failed: " ^ e)
            | Ok repos ->
                Alcotest.(check int) "finds visible repo under relative base" 1
                  (List.length repos);
                let repo = List.hd repos in
                Alcotest.(check string) "id" "project-a" repo.id))

let test_discover_skips_registered () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
        let repo_a = Filename.concat base_path "project-a" in
        Unix.mkdir repo_a 0o755;
        init_git_repo repo_a "https://github.com/test/project-a";
        match
          Repo_store.save_all ~base_path
            [ { (sample_repo "project-a") with local_path = repo_a } ]
        with
        | Error e -> Alcotest.fail ("save failed: " ^ e)
        | Ok () -> (
            match Repo_store.discover_repositories ~base_path with
            | Error e -> Alcotest.fail ("discover failed: " ^ e)
            | Ok repos ->
                Alcotest.(check int) "skips already registered" 0
                  (List.length repos)))

let test_discover_origin_budget_is_cumulative () =
  with_temp_base_path (fun base_path ->
    let fake_bin = Filename.concat base_path "fake-bin" in
    Unix.mkdir fake_bin 0o755;
    let fake_git = Filename.concat fake_bin "git" in
    write_file fake_git "#!/bin/sh\nexec sleep 30\n";
    Unix.chmod fake_git 0o755;
    List.iter
      (fun name ->
         let repo = Filename.concat base_path name in
         Unix.mkdir repo 0o755;
         Unix.mkdir (Filename.concat repo ".git") 0o755)
      [ "stalled-a"; "stalled-b" ];
    let old_path = Sys.getenv "PATH" in
    Fun.protect
      ~finally:(fun () -> Unix.putenv "PATH" old_path)
      (fun () ->
         Unix.putenv "PATH" (fake_bin ^ ":" ^ old_path);
         let started_at = Unix.gettimeofday () in
         let result =
           Repo_store.For_testing.discover_repositories_with_budget
             ~origin_budget_sec:0.2
             ~base_path
         in
         let elapsed = Unix.gettimeofday () -. started_at in
         (match result with
          | Error _ -> ()
          | Ok _ -> Alcotest.fail "exhausted discovery budget returned a partial success");
         Alcotest.(check bool)
           "two stalled repositories share one request budget"
           true
           (elapsed < 1.0)))
;;

let test_discover_timeout_on_last_candidate_is_typed_failure () =
  with_temp_base_path (fun base_path ->
    let fake_bin = Filename.concat base_path "fake-bin" in
    Unix.mkdir fake_bin 0o755;
    let fake_git = Filename.concat fake_bin "git" in
    write_file fake_git "#!/bin/sh\nexec sleep 30\n";
    Unix.chmod fake_git 0o755;
    let repo = Filename.concat base_path "stalled-only" in
    Unix.mkdir repo 0o755;
    Unix.mkdir (Filename.concat repo ".git") 0o755;
    let old_path = Sys.getenv "PATH" in
    Fun.protect
      ~finally:(fun () -> Unix.putenv "PATH" old_path)
      (fun () ->
         Unix.putenv "PATH" (fake_bin ^ ":" ^ old_path);
         let started_at = Unix.gettimeofday () in
         let result =
           Repo_store.For_testing.discover_repositories_with_budget
             ~origin_budget_sec:0.2
             ~base_path
         in
         let elapsed = Unix.gettimeofday () -. started_at in
         (match result with
          | Error _ -> ()
          | Ok _ -> Alcotest.fail "timed-out final origin was silently skipped");
         Alcotest.(check bool) "still bounded by the budget" true (elapsed < 1.0)))
;;

let test_discover_skips_missing_origin_without_failing_request () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
      let without_origin = Filename.concat base_path "without-origin" in
      Unix.mkdir without_origin 0o755;
      init_git_repo without_origin "https://github.com/test/temporary";
      (match Repo_git.run_git ~cwd:without_origin [ "remote"; "remove"; "origin" ] with
       | Ok _ -> ()
       | Error detail -> Alcotest.fail detail);
      let with_origin = Filename.concat base_path "with-origin" in
      Unix.mkdir with_origin 0o755;
      init_git_repo with_origin "https://github.com/test/with-origin";
      match Repo_store.discover_repositories ~base_path with
      | Error detail ->
        Alcotest.fail ("missing origin failed repository discovery: " ^ detail)
      | Ok repos ->
        Alcotest.(check (list string))
          "missing-origin repository is skipped while valid candidates survive"
          [ "with-origin" ]
          (List.map (fun (repo : repository) -> repo.id) repos))
;;

let test_discover_origin_budget_starts_after_filesystem_scan () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
      let repo = Filename.concat base_path "fast-origin" in
      Unix.mkdir repo 0o755;
      init_git_repo repo "https://github.com/test/fast-origin";
      match
        Repo_store.For_testing.discover_repositories_with_budget_after_scan
          ~before_origin_inspection:(fun () -> Unix.sleepf 0.25)
          ~origin_budget_sec:0.2
          ~base_path
      with
      | Error detail ->
        Alcotest.fail ("filesystem discovery consumed origin budget: " ^ detail)
      | Ok repos ->
        Alcotest.(check int) "fast origin remains inspectable" 1 (List.length repos))
;;

let test_discovery_warning_escapes_untrusted_fields () =
  let line =
    Repo_store.For_testing.discovery_skip_log_line
      ~abs_repo_dir:"/tmp/repo\nforged"
      ~detail:"fatal:\027[31mred"
  in
  Alcotest.(check string)
    "newline and terminal escape are rendered as quoted escapes"
    "repo discovery skipped \"/tmp/repo\\nforged\": origin unavailable (\"fatal:\\027[31mred\")"
    line
;;

let test_register_discovered_auto_adds () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
        let repo_a = Filename.concat base_path "project-a" in
        let repo_b = Filename.concat base_path "project-b" in
        Unix.mkdir repo_a 0o755;
        Unix.mkdir repo_b 0o755;
        init_git_repo repo_a "https://github.com/test/project-a";
        init_git_repo repo_b "https://github.com/test/project-b";
        match Repo_store.register_discovered ~base_path with
        | Error e -> Alcotest.fail ("register_discovered failed: " ^ e)
        | Ok registered ->
            Alcotest.(check int) "registered 2 repos" 2 (List.length registered);
            let ids = List.map (fun (r : repository) -> r.id) registered in
            Alcotest.(check bool) "has project-a" true (List.mem "project-a" ids);
            Alcotest.(check bool) "has project-b" true (List.mem "project-b" ids);
            (* Verify TOML now exists and contains both *)
            match Repo_store.load_all ~base_path with
            | Error e -> Alcotest.fail ("load after register failed: " ^ e)
            | Ok { Repo_store.repositories = loaded; _ } ->
                Alcotest.(check int) "persisted 2 repos" 2 (List.length loaded))

let test_register_discovered_includes_root_repo () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
        let repo_b = Filename.concat base_path "project-b" in
        Unix.mkdir repo_b 0o755;
        init_git_repo base_path "https://github.com/test/root-repo";
        init_git_repo repo_b "https://github.com/test/project-b";
        match Repo_store.register_discovered ~base_path with
        | Error e -> Alcotest.fail ("register_discovered failed: " ^ e)
        | Ok registered ->
            Alcotest.(check int) "registered 2 repos" 2 (List.length registered);
            let ids = List.map (fun (r : repository) -> r.id) registered in
            let has_root =
              List.exists
                (fun (r : repository) ->
                  String.equal r.local_path (canonical_path base_path))
                registered
            in
            Alcotest.(check bool) "has root repo at base_path" true has_root;
            Alcotest.(check bool) "has project-b" true (List.mem "project-b" ids);
            match Repo_store.load_all ~base_path with
            | Error e -> Alcotest.fail ("load after register failed: " ^ e)
            | Ok { Repo_store.repositories = loaded; _ } ->
                let persisted_root =
                  List.exists
                    (fun (r : repository) ->
                      String.equal r.local_path (canonical_path base_path))
                    loaded
                in
                Alcotest.(check int) "persisted 2 repos" 2 (List.length loaded);
                Alcotest.(check bool) "persisted root repo at base_path" true
                  persisted_root)

let test_register_discovered_skips_existing () =
  if not (git_available ()) then Alcotest.skip ()
  else
    with_temp_base_path (fun base_path ->
        let repo_a = Filename.concat base_path "project-a" in
        Unix.mkdir repo_a 0o755;
        init_git_repo repo_a "https://github.com/test/project-a";
        (* First call registers *)
        (match Repo_store.register_discovered ~base_path with
         | Error e -> Alcotest.fail ("first register failed: " ^ e)
         | Ok first -> Alcotest.(check int) "first count" 1 (List.length first));
        (* Second call should skip and return empty *)
        match Repo_store.register_discovered ~base_path with
        | Error e -> Alcotest.fail ("second register failed: " ^ e)
        | Ok second ->
            Alcotest.(check int) "second count empty" 0 (List.length second))

(* Reverse lookup tests. *)

let test_lookup_preserves_catalog_error () =
  with_temp_base_path (fun base_path ->
      let path = Filename.concat base_path ".masc/config/repositories.toml" in
      write_file path "repository = \"broken\"\n";
      match Repo_store.load_all ~base_path with
      | Error error ->
        Alcotest.(check bool) "catalog error preserved" true
          (String_util.contains_substring error "repository must be a table")
      | Ok _ -> Alcotest.fail "catalog error must not become a missing lookup")

let test_load_all_settled_cache_hit_and_invalidation () =
  with_temp_base_path (fun base_path ->
      let path = Filename.concat base_path ".masc/config/repositories.toml" in
      let unwrap_ok label = function
        | Ok v -> v
        | Error err -> Alcotest.fail (label ^ ": " ^ err)
      in
      unwrap_ok "initial save" (Repo_store.save_all ~base_path [ sample_repo "r1" ]);
      Unix.sleepf 0.07;
      let r1 = unwrap_ok "first settled load" (Repo_store.load_all ~base_path) in
      let r2 = unwrap_ok "second settled load" (Repo_store.load_all ~base_path) in
      Alcotest.(check bool) "settled load_all returns cached list" true (r1 == r2);
      Alcotest.(check int) "initial count" 1
        (List.length r1.Repo_store.repositories);
      unwrap_ok "overwrite save"
        (Repo_store.save_all ~base_path [ sample_repo "r1"; sample_repo "r2" ]);
      let r_after_write =
        unwrap_ok "load immediately after save" (Repo_store.load_all ~base_path)
      in
      Alcotest.(check int) "save invalidates cache immediately" 2
        (List.length r_after_write.Repo_store.repositories);
      Unix.sleepf 0.07;
      let r3 = unwrap_ok "settled reload 1" (Repo_store.load_all ~base_path) in
      let r4 = unwrap_ok "settled reload 2" (Repo_store.load_all ~base_path) in
      Alcotest.(check bool) "re-settled load_all caches again" true (r3 == r4);
      write_file path "[broken\n";
      (match Repo_store.load_all ~base_path with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "external corruption must invalidate settled cache");
      unwrap_ok "repair save" (Repo_store.save_all ~base_path [ sample_repo "r3" ]);
      let r_repaired =
        unwrap_ok "load after repair" (Repo_store.load_all ~base_path)
      in
      Alcotest.(check (list string)) "errors are not cached" [ "r3" ]
        (List.map (fun (r : repository) -> r.id) r_repaired.Repo_store.repositories))

let () =
  Alcotest.run "Repo_store"
    [
      ( "roundtrip",
        [
          Alcotest.test_case "missing catalog is empty" `Quick
            test_load_missing_catalog_is_empty;
          Alcotest.test_case "save and load roundtrip" `Quick test_save_and_load_roundtrip;
          Alcotest.test_case "empty catalog roundtrip" `Quick
            test_empty_catalog_roundtrip;
          Alcotest.test_case "settled load_all cache hit and invalidation" `Quick
            test_load_all_settled_cache_hit_and_invalidation;
        ] );
      ( "add",
        [
          Alcotest.test_case "add new repo" `Quick test_add_new_repo;
          Alcotest.test_case "add duplicate fails" `Quick test_add_duplicate_fails;
          Alcotest.test_case "blank local_path fails" `Quick
            test_add_rejects_blank_local_path;
          Alcotest.test_case "a Keeper's folder is no place for a repository" `Quick
            test_a_keepers_folder_is_no_place_for_a_repository;
          Alcotest.test_case "git works in the folder that was judged" `Quick
            test_git_works_in_the_folder_that_was_judged;
          Alcotest.test_case "a stored row in a Keeper's folder can be paused" `Quick
            test_a_stored_row_in_a_keepers_folder_can_be_paused;
        ] );
      ( "default branch",
        [
          Alcotest.test_case "is what the folder says" `Quick
            test_the_default_branch_is_what_the_folder_says;
          Alcotest.test_case "of a folder that is no checkout" `Quick
            test_a_folder_that_is_no_checkout_says_no_default_branch;
          Alcotest.test_case "at an address" `Quick test_the_default_branch_at_an_address;
        ] );
      ( "find",
        [
          Alcotest.test_case "find existing" `Quick test_find_existing;
          Alcotest.test_case "find missing" `Quick test_find_missing;
        ] );
      ( "remove",
        [
          Alcotest.test_case "remove existing" `Quick test_remove_existing;
          Alcotest.test_case "remove missing" `Quick test_remove_missing;
        ] );
      ( "update_status",
        [
          Alcotest.test_case "update existing" `Quick test_update_status_existing;
          Alcotest.test_case "update missing" `Quick test_update_status_missing;
          Alcotest.test_case "a sync's end keeps a pause" `Quick
            test_end_sync_keeps_a_pause;
        ] );
      ( "update",
        [
          Alcotest.test_case "update existing" `Quick test_update_existing;
          Alcotest.test_case "guarded update" `Quick test_guarded_update;
          Alcotest.test_case "update missing" `Quick test_update_missing;
          Alcotest.test_case "blank local_path fails" `Quick
            test_update_rejects_blank_local_path;
        ] );
      ( "local_path",
        [
          Alcotest.test_case "absolute preserved" `Quick test_local_path_absolute_preserved;
          Alcotest.test_case "relative resolved" `Quick test_local_path_relative_resolved;
        ] );
      ( "status",
        [
          Alcotest.test_case "status string roundtrip" `Quick test_status_roundtrip;
        ] );
      ( "schema",
        [
          Alcotest.test_case "rejects incomplete repository" `Quick
            test_load_rejects_incomplete_repository;
          Alcotest.test_case "rejects missing repository table" `Quick
            test_load_rejects_missing_repository_table;
          Alcotest.test_case "rejects unknown top-level field" `Quick
            test_load_rejects_unknown_top_level_field;
          Alcotest.test_case "rejects noncanonical status" `Quick
            test_load_rejects_noncanonical_status;
          Alcotest.test_case "rejects unknown field" `Quick
            test_load_rejects_unknown_field;
          Alcotest.test_case "rejects wrong field type" `Quick
            test_load_rejects_wrong_field_type;
          Alcotest.test_case "Error requires status_error" `Quick
            test_error_status_requires_message;
          Alcotest.test_case "rejects negative sync_interval" `Quick
            test_load_rejects_negative_sync_interval;
          Alcotest.test_case "accepts zero sync_interval" `Quick
            test_load_accepts_zero_sync_interval;
          Alcotest.test_case "rejects a repository declared twice" `Quick
            test_load_rejects_repeated_repository;
          Alcotest.test_case "a row that is not read stops no other" `Quick
            test_a_row_that_is_not_read_stops_no_other;
          Alcotest.test_case "an address and a branch lose the blanks around them" `Quick
            test_an_address_and_a_branch_lose_the_blanks_around_them;
          Alcotest.test_case "reads a file changed at once" `Quick
            test_load_reads_a_file_changed_at_once;
          Alcotest.test_case "decodes rows once, on the pool" `Quick
            test_rows_are_decoded_once_on_the_pool;
          Alcotest.test_case "a write cancelled under the lock finishes" `Quick
            test_a_write_cancelled_under_the_lock_finishes;
        ] );
      ( "discover",
        [
          Alcotest.test_case "finds git repos" `Quick test_discover_finds_git_repos;
          Alcotest.test_case "ignores .masc repos" `Quick test_discover_ignores_masc_dir;
          Alcotest.test_case "finds grouped workspace repos" `Quick
            test_discover_finds_grouped_workspace_repos;
          Alcotest.test_case "keeps max depth cap" `Quick
            test_discover_keeps_depth_cap;
          Alcotest.test_case "ignores hidden dirs" `Quick
            test_discover_ignores_hidden_dirs;
          Alcotest.test_case "ignores symlink dirs" `Quick
            test_discover_ignores_symlink_dirs;
          Alcotest.test_case "relative base path keeps visible repos" `Quick
            test_discover_relative_base_path_keeps_visible_repos;
          Alcotest.test_case "skips registered repos" `Quick test_discover_skips_registered;
          Alcotest.test_case "skips missing origin without failing discovery" `Quick
            test_discover_skips_missing_origin_without_failing_request;
          Alcotest.test_case "shares one origin inspection budget" `Quick
            test_discover_origin_budget_is_cumulative;
          Alcotest.test_case "starts origin budget after filesystem scan" `Quick
            test_discover_origin_budget_starts_after_filesystem_scan;
          Alcotest.test_case "timeout on the last candidate is a typed failure" `Quick
            test_discover_timeout_on_last_candidate_is_typed_failure;
          Alcotest.test_case "escapes discovery warning fields" `Quick
            test_discovery_warning_escapes_untrusted_fields;
        ] );
      ( "registration",
        [
          Alcotest.test_case "register_discovered auto-adds" `Quick
            test_register_discovered_auto_adds;
          Alcotest.test_case "register_discovered includes root repo" `Quick
            test_register_discovered_includes_root_repo;
          Alcotest.test_case "register_discovered skips existing" `Quick
            test_register_discovered_skips_existing;
        ] );
      ( "reverse_lookup (RFC-0128)",
        [
          Alcotest.test_case "catalog errors are preserved" `Quick
            test_lookup_preserves_catalog_error;
        ] );
    ]
