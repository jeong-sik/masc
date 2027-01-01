open Alcotest
module R = Masc.Keeper_sandbox_remote_checkouts
module C = Masc.Keeper_playground_checkouts

let test_parse_probe_json_complete () =
  let json =
    {|{
      "checkouts": [
        {
          "relative_path": "repos/masc",
          "name": "masc",
          "git_link": "directory",
          "origin": "https://github.com/jeong-sik/masc.git",
          "origin_state": "present",
          "branch": "main",
          "head": "abcdef123456",
          "dirty": false,
          "changed_files": 0,
          "target_ref": "origin/main",
          "upstream_head": "abcdef123456",
          "target_ref_last_observed_at_unix": 1600000000,
          "ahead": 0,
          "behind": 0
        },
        {
          "relative_path": "repos/wt-fix",
          "name": "wt-fix",
          "git_link": "pointer_file",
          "origin": "https://github.com/jeong-sik/masc.git",
          "origin_state": "present",
          "branch": "fix/remote",
          "head": "123456abcdef",
          "dirty": true,
          "changed_files": 3,
          "target_ref": "origin/main",
          "upstream_head": "abcdef123456",
          "target_ref_last_observed_at_unix": 1600000001,
          "ahead": 2,
          "behind": 1
        }
      ],
      "scanned": 150,
      "limit": null
    }|}
  in
  match R.parse_probe_json ~root:"/endpoint/root" json with
  | Error err -> failf "parse failed: %s" err
  | Ok (discovery_res, inspections) ->
    (match discovery_res with
     | Error err -> failf "discovery error: %s" (C.scan_error_to_string err)
     | Ok (C.Complete checkouts) ->
       check int "checkout count" 2 (List.length checkouts);
       check int "inspection count" 2 (List.length inspections);
       let c1 = List.nth inspections 0 in
       check string "c1 rel path" "repos/masc" c1.checkout.relative_path;
       check string "c1 abs path" "/endpoint/root/repos/masc" c1.checkout.absolute_path;
       check string "c1 name" "masc" c1.checkout.name;
       (match c1.checkout.git_link with
        | C.Git_directory -> ()
        | C.Git_pointer_file -> fail "expected Git_directory");
       (match c1.origin with
        | R.Origin_url url -> check string "c1 origin" "https://github.com/jeong-sik/masc.git" url
        | R.Origin_not_configured | R.Origin_unread -> fail "expected c1 origin url");
       check (result string string) "c1 branch" (Ok "main") c1.branch;
       check (result string string) "c1 head" (Ok "abcdef123456") c1.head;
       check (result (pair bool int) string) "c1 dirty" (Ok (false, 0)) c1.dirty;
       check (option string) "c1 target_ref" (Some "origin/main") c1.target_ref;
       check (option string) "c1 upstream_head" (Some "abcdef123456") c1.upstream_head;
       check (option int) "c1 last moved" (Some 1600000000)
         c1.target_ref_last_observed_at_unix;
       check (option int) "c1 ahead" (Some 0) c1.ahead;
       check (option int) "c1 behind" (Some 0) c1.behind;

       let c2 = List.nth inspections 1 in
       check string "c2 rel path" "repos/wt-fix" c2.checkout.relative_path;
       (match c2.checkout.git_link with
        | C.Git_pointer_file -> ()
        | C.Git_directory -> fail "expected Git_pointer_file");
       check (result (pair bool int) string) "c2 dirty" (Ok (true, 3)) c2.dirty;
       check (option int) "c2 last moved" (Some 1600000001)
         c2.target_ref_last_observed_at_unix;
       check (option int) "c2 ahead" (Some 2) c2.ahead;
       check (option int) "c2 behind" (Some 1) c2.behind
     | Ok (C.Partial _) -> fail "expected complete discovery")
;;

let test_parse_probe_json_limit_checkout_budget () =
  let json =
    {|{
      "checkouts": [
        {
          "relative_path": "c1",
          "name": "c1",
          "git_link": "directory",
          "origin": null,
          "origin_state": "unavailable",
          "branch": null,
          "head": null,
          "dirty": null,
          "changed_files": null,
          "target_ref": null,
          "upstream_head": null,
          "ahead": null,
          "behind": null
        }
      ],
      "scanned": 50,
      "limit": {"kind": "checkout_budget_exhausted", "budget": 12}
    }|}
  in
  match R.parse_probe_json ~root:"/root" json with
  | Error err -> failf "parse failed: %s" err
  | Ok (Ok (C.Partial { found; limit }), inspections) ->
    check int "found count" 1 (List.length found);
    check int "inspections count" 1 (List.length inspections);
    (match limit with
     | C.Checkout_budget_exhausted { budget } -> check int "budget" 12 budget
     | _ -> fail "expected Checkout_budget_exhausted")
  | _ -> fail "expected partial discovery"
;;

let test_parse_probe_json_limit_entry_budget () =
  let json =
    {|{
      "checkouts": [],
      "scanned": 8192,
      "limit": {"kind": "entry_budget_exhausted", "scanned": 8192, "budget": 8192}
    }|}
  in
  match R.parse_probe_json ~root:"/root" json with
  | Error err -> failf "parse failed: %s" err
  | Ok (Ok (C.Partial { found; limit }), inspections) ->
    check int "found count" 0 (List.length found);
    check int "inspections count" 0 (List.length inspections);
    (match limit with
     | C.Entry_budget_exhausted { scanned; budget } ->
       check int "scanned" 8192 scanned;
       check int "budget" 8192 budget
     | _ -> fail "expected Entry_budget_exhausted")
  | _ -> fail "expected partial discovery"
;;

let test_parse_probe_json_invalid () =
  match R.parse_probe_json ~root:"/root" "{not valid json" with
  | Error _ -> ()
  | Ok _ -> fail "expected json parse error"
;;

(* A row the probe did not print as promised is an error naming the field,
   not an exception and not a default. *)
let expect_error what expected raw =
  match R.parse_probe_json ~root:"/root" raw with
  | Error detail -> check string what expected detail
  | Ok _ -> failf "%s: decoded" what
;;

let row_with fields =
  Printf.sprintf
    {|{"checkouts": [{"relative_path": "c1", "name": "c1", %s
       "origin": null, "origin_state": "unavailable", "branch": null, "head": null, "dirty": null,
       "changed_files": null, "target_ref": null, "upstream_head": null,
       "ahead": null, "behind": null}], "scanned": 1, "limit": null}|}
    fields
;;

let test_an_unknown_git_link_is_an_error () =
  expect_error
    "git_link"
    {|checkouts[0]: git_link: unknown value "symlink"|}
    (row_with {|"git_link": "symlink",|})
;;

let test_a_missing_field_is_an_error_not_an_exception () =
  expect_error
    "git_link absent"
    "checkouts[0]: git_link: expected a string, got null"
    (row_with "");
  expect_error
    "relative_path wrong shape"
    "checkouts[0]: relative_path: expected a string, got an integer"
    {|{"checkouts": [{"relative_path": 3}], "scanned": 1, "limit": null}|}
;;

let test_half_a_status_is_an_error () =
  expect_error
    "dirty without changed_files"
    "checkouts[0]: dirty and changed_files come from one status read; only one is present"
    {|{"checkouts": [{"relative_path": "c1", "name": "c1", "git_link": "directory",
       "origin": null, "origin_state": "unavailable", "branch": null, "head": null, "dirty": true,
       "changed_files": null, "target_ref": null, "upstream_head": null,
       "ahead": null, "behind": null}], "scanned": 1, "limit": null}|}
;;

let test_an_unknown_limit_is_an_error () =
  expect_error
    "unknown kind"
    {|limit: unknown kind "time_budget_exhausted"|}
    {|{"checkouts": [], "scanned": 1, "limit": {"kind": "time_budget_exhausted"}}|};
  expect_error
    "budget absent"
    "budget: expected an integer, got null"
    {|{"checkouts": [], "scanned": 1, "limit": {"kind": "checkout_budget_exhausted"}}|}
;;

let origin_row ~state ~origin =
  Printf.sprintf
    {|{"checkouts": [{"relative_path": "c1", "name": "c1", "git_link": "directory",
       "origin": %s, "origin_state": %S, "branch": null, "head": null, "dirty": null,
       "changed_files": null, "target_ref": null, "upstream_head": null,
       "ahead": null, "behind": null}], "scanned": 1, "limit": null}|}
    origin
    state
;;

let test_origin_state_is_decoded_or_refused () =
  (match R.parse_probe_json ~root:"/root" (origin_row ~state:"missing" ~origin:"null") with
   | Ok (_, [ { origin = R.Origin_not_configured; _ } ]) -> ()
   | Ok _ -> fail "missing must decode as Origin_not_configured"
   | Error detail -> failf "missing: %s" detail);
  (match R.parse_probe_json ~root:"/root" (origin_row ~state:"unavailable" ~origin:"null") with
   | Ok (_, [ { origin = R.Origin_unread; _ } ]) -> ()
   | Ok _ -> fail "unavailable must decode as Origin_unread"
   | Error detail -> failf "unavailable: %s" detail);
  expect_error
    "unknown state"
    {|checkouts[0]: origin_state: unknown value "gone"|}
    (origin_row ~state:"gone" ~origin:"null");
  List.iter
    (fun (state, origin) ->
      expect_error
        (state ^ " disagreeing with origin")
        (Printf.sprintf {|checkouts[0]: origin_state %S disagrees with origin|} state)
        (origin_row ~state ~origin))
    [ "present", "null"; "missing", {|"https://x/y.git"|}; "unavailable", {|"https://x/y.git"|} ]
;;

(* The probe itself, on a real tree: a checkout without an origin remote says
   so instead of reading as an origin that could not be looked up. Git runs
   without the host's global and system config, so a user's own settings
   cannot add a remote. *)
let test_probe_tells_a_missing_origin_from_a_configured_one () =
  let isolated = "env -u GIT_DIR -u GIT_WORK_TREE GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 " in
  let root = Filename.temp_dir "masc-probe-" "" in
  let out = Filename.concat root "probe.json" in
  let tree = Filename.concat root "tree" in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote root)))
    (fun () ->
      let run cmd = if Sys.command (isolated ^ cmd) <> 0 then failf "command failed: %s" cmd in
      let init name =
        let dir = Filename.concat tree name in
        run (Printf.sprintf "sh -c %s" (Filename.quote ("mkdir -p " ^ Filename.quote dir ^ " && git -C " ^ Filename.quote dir ^ " init -q")));
        dir
      in
      let with_origin = init "with-origin" in
      ignore (init "no-origin");
      run
        (Printf.sprintf
           "git -C %s remote add origin https://github.com/jeong-sik/masc.git"
           (Filename.quote with_origin));
      run
        (Printf.sprintf
           "git -C %s -c user.name=Test -c user.email=test@example.com commit -q --allow-empty -m base"
           (Filename.quote with_origin));
      run
        (Printf.sprintf
           "git -C %s update-ref refs/remotes/origin/main HEAD"
           (Filename.quote with_origin));
      let probe ?(default_branch = {|"main"|}) () =
        run
          (Printf.sprintf
             "sh -c %s"
             (Filename.quote
                (Printf.sprintf
                   "cd %s && python3 -c %s %s 32 8192 %d inspect %g %d > %s"
                   (Filename.quote tree)
                   (Filename.quote R.For_testing.probe_script)
                   (Filename.quote
                      (Printf.sprintf
                         {|[{"url":"https://github.com/jeong-sik/masc.git","default_branch":%s}]|}
                         default_branch))
                   R.target_ref_stale_after_s
                   R.checkout_inspection_sec
                   R.inspection_workers
                   (Filename.quote out))));
        let raw = In_channel.with_open_bin out In_channel.input_all in
        match R.parse_probe_json ~root:tree raw with
        | Error detail -> failf "probe output did not decode: %s" detail
        | Ok (_, inspections) -> inspections
      in
      let inspections = probe () in
        let origin_of (ic : R.inspected_checkout) =
          ( ic.checkout.relative_path
          , match ic.origin with
            | R.Origin_url url -> "url " ^ url
            | R.Origin_not_configured -> "not configured"
            | R.Origin_unread -> "unread" )
        in
        check
          (list (pair string string))
          "origins"
          [ "no-origin", "not configured"; "with-origin", "url https://github.com/jeong-sik/masc.git" ]
          (List.sort compare (List.map origin_of inspections));
        let with_origin_row =
          List.find
            (fun (ic : R.inspected_checkout) -> ic.checkout.relative_path = "with-origin")
            inspections in
        (match with_origin_row.target_ref_last_observed_at_unix with
         | Some timestamp -> check bool "reflog timestamp read" true (timestamp > 0)
         | None -> fail "target ref timestamp missing");
        check (list (option string)) "no branch is guessed" [ None; None ]
          (List.map (fun (ic : R.inspected_checkout) -> ic.target_ref)
             (probe ~default_branch:"null" ()));
        let oid =
          match Repo_git.run_git ~cwd:with_origin [ "rev-parse"; "HEAD" ] with
          | Ok [ oid ] -> oid
          | _ -> fail "guest fixture HEAD unavailable"
        in
        let reflog = Filename.concat with_origin ".git/logs/refs/remotes/origin/main" in
        Sys.remove reflog;
        let fetch_head = Filename.concat with_origin ".git/FETCH_HEAD" in
        let output = open_out fetch_head in
        Fun.protect ~finally:(fun () -> close_out_noerr output)
          (fun () ->
             output_string output
               (oid ^ "\t\tbranch 'main' of https://github.com/jeong-sik/masc.git\n"));
        let observed inspections =
          let row = List.find
            (fun (ic : R.inspected_checkout) -> ic.checkout.relative_path = "with-origin")
            inspections in
          row.target_ref_last_observed_at_unix
        in
        check (option int) "fresh FETCH_HEAD mtime is not a receipt" None
          (observed (probe ()));
        let common_dir = Filename.concat with_origin ".git" in
        (match Repo_fetch_observation.write ~common_dir
                 { common_dir
                 ; origin_url = "https://github.com/jeong-sik/masc.git"
                 ; target_ref = "origin/main"
                 ; oid
                 ; observed_at_unix = int_of_float (Unix.gettimeofday ())
                 } with
         | Ok () -> ()
         | Error message -> fail message);
        (match observed (probe ()) with
         | Some timestamp ->
           check bool "guest reads managed no-op fetch receipt" true
             (timestamp > 1600000000)
         | None -> fail "guest did not read matching receipt"))
;;

let test_the_wrong_top_level_shapes_are_errors () =
  expect_error "not an object" "probe output: expected an object, got a list" "[]";
  expect_error
    "checkouts not a list"
    "checkouts: expected a list, got an object"
    {|{"checkouts": {}, "scanned": 1, "limit": null}|}
;;

let test_layout_probe_observes_paths_without_git () =
  let root = Filename.temp_dir "masc-layout-" "" in
  let tree = Filename.concat root "tree" in
  let output = Filename.concat root "layout.json" in
  let marker = Filename.concat root "git-was-run" in
  let git = Filename.concat root "git" in
  let rec mkdir path =
    if not (Sys.file_exists path) then (mkdir (Filename.dirname path); Unix.mkdir path 0o700) in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote root)))
    (fun () ->
      mkdir (Filename.concat tree "repo/.git");
      mkdir (Filename.concat tree "elsewhere/deep/worktree");
      Out_channel.with_open_text (Filename.concat tree "elsewhere/deep/worktree/.git")
        (fun ch -> output_string ch "gitdir: /uninspected/pointer\n");
      mkdir (Filename.concat root "outside/.git");
      Unix.symlink (Filename.concat root "outside") (Filename.concat tree "linked");
      (* A folder whose [.git] is a link ends the walk. *)
      mkdir (Filename.concat tree "elsewhere/borrowed/nested/.git");
      Unix.symlink (Filename.concat root "outside/.git")
        (Filename.concat tree "elsewhere/borrowed/.git");
      Out_channel.with_open_text git (fun ch ->
        Printf.fprintf ch "#!/bin/sh\ntouch %s\nexit 1\n" (Filename.quote marker));
      Unix.chmod git 0o755;
      let command = Printf.sprintf "cd %s && PATH=%s:$PATH python3 -c %s '[]' %d %d %d layout %g %d > %s"
        (Filename.quote tree) (Filename.quote root)
        (Filename.quote R.For_testing.probe_script)
        C.max_reported_checkouts C.max_scanned_entries
        R.target_ref_stale_after_s R.checkout_inspection_sec R.inspection_workers
        (Filename.quote output) in
      check int "layout probe completes" 0 (Sys.command command);
      check bool "layout does not execute producer git configuration" false
        (Sys.file_exists marker);
      let raw = In_channel.with_open_bin output In_channel.input_all in
      match R.parse_layout_json ~root:tree raw with
      | Error detail -> fail detail
      | Ok { limit = Some limit; entries = _; found = _ } -> fail (C.limit_to_string limit)
      | Ok { limit = None; entries; found } ->
        check (list string) "root entries include the endpoint's repository" ["elsewhere"; "linked"; "repo"] entries;
        check (list string) "arbitrary nesting and pointer files; no symlink traversal"
          ["elsewhere/deep/worktree"; "repo"]
          (List.map (fun (checkout : R.found_checkout) -> checkout.place.relative_path) found))
;;

(* What the server runs for a layout, run in [tree]. *)
let layout_of tree =
  let output = Filename.temp_file "masc-layout-" ".json" in
  Fun.protect
    ~finally:(fun () -> Sys.remove output)
    (fun () ->
      let command =
        match R.For_testing.layout_argv ~timeout_sec:R.probe_budget_sec with
        | [] -> fail "the layout runs nothing"
        | program :: arguments ->
          Printf.sprintf "cd %s && %s" (Filename.quote tree)
            (Filename.quote_command program ~stdout:output arguments)
      in
      check int "the layout completes" 0 (Sys.command command);
      match R.parse_layout_json ~root:tree (In_channel.with_open_bin output In_channel.input_all) with
      | Error detail -> fail detail
      | Ok layout -> layout)
;;

(* The files are as Git leaves them, with an absolute link and a relative one. *)
let test_a_layout_tells_which_checkouts_share_a_repository () =
  let root = Filename.temp_dir "masc-layout-repositories-" "" in
  let tree = Filename.concat root "tree" in
  let rec mkdir path =
    if not (Sys.file_exists path) then (mkdir (Filename.dirname path); Unix.mkdir path 0o700) in
  let write path text =
    let path = Filename.concat tree path in
    mkdir (Filename.dirname path);
    Out_channel.with_open_text path (fun ch -> output_string ch text) in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote root)))
    (fun () ->
      write "repo/.git/HEAD" "ref: refs/heads/main\n";
      write "repo/.git/worktrees/absolute/commondir" "../..\n";
      write "absolute/.git" (Printf.sprintf "gitdir: %s/repo/.git/worktrees/absolute\n" tree);
      write "repo/.git/worktrees/relative/commondir" "../..\n";
      write "relative/.git" "gitdir: ../repo/.git/worktrees/relative\n";
      write "another/.git/HEAD" "ref: refs/heads/main\n";
      write "clone-gone/.git" "gitdir: /not/there/.git/worktrees/clone-gone\n";
      write "not-a-link/.git" "nothing\n";
      let { R.found; entries = _; limit = _ } = layout_of tree in
      let sharing_with name =
        let repository_of (checkout : R.found_checkout) = checkout.repository in
        match
          List.find_opt
            (fun (checkout : R.found_checkout) -> String.equal checkout.place.relative_path name)
            found
        with
        | None -> fail (name ^ " was not found")
        | Some one ->
          List.filter (fun other -> Int.equal (repository_of other) (repository_of one)) found
          |> List.map (fun (checkout : R.found_checkout) -> checkout.place.relative_path) in
      check (list string) "a clone and its worktrees" [ "absolute"; "relative"; "repo" ]
        (sharing_with "repo");
      List.iter
        (fun name -> check (list string) "a repository of its own" [ name ] (sharing_with name))
        [ "another"; "clone-gone"; "not-a-link" ])
;;

(* Git is not asked about a clone whose files say what it has checked out, so
   they have to say what Git would. *)
let test_a_layout_says_what_git_would_of_a_lone_clone () =
  let root = Filename.temp_dir "masc-layout-lone-" "" in
  let tree = Filename.concat root "tree" in
  let at = Filename.concat tree in
  let git args =
    let command =
      Filename.quote_command "git" ([ "-c"; "user.name=t"; "-c"; "user.email=t@t"; "-C"; tree ] @ args)
    in
    if Sys.command command <> 0 then fail command
  in
  let git_says name =
    match Repo_git.worktrees_at ~local_path:(at name) ~max_entries:10 () with
    | Ok { wl_entries = [ entry ]; wl_truncated = _ } -> entry.wt_state
    | Ok { wl_entries = [] | _ :: _ :: _; wl_truncated = _ } -> fail (name ^ " is not alone")
    | Error detail -> fail detail
  in
  let set_head name text =
    Out_channel.with_open_bin (at (name ^ "/.git/HEAD")) (fun ch -> output_string ch text)
  in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote root)))
    (fun () ->
      Unix.mkdir tree 0o700;
      git [ "init"; "-q"; "-b"; "feat/가지"; "branch" ];
      git [ "-C"; "branch"; "commit"; "-q"; "--no-verify"; "--allow-empty"; "-m"; "first" ];
      git [ "init"; "-q"; "-b"; "unborn"; "unborn" ];
      git [ "clone"; "-q"; "branch"; "detached" ];
      git [ "-C"; "detached"; "checkout"; "-q"; "--detach" ];
      git [ "clone"; "-q"; "branch"; "shared" ];
      git [ "-C"; "shared"; "worktree"; "add"; "-q"; "--detach"; at "linked" ];
      List.iter
        (fun (name, head) ->
          git [ "clone"; "-q"; "branch"; name ];
          set_head name head)
        [ "reftable", "ref: refs/heads/.invalid\n"; "remote-ref", "ref: refs/remotes/origin/main\n"
        ; "blank-name", "ref: refs/heads/ \n"; "emptied", "" ];
      List.iter
        (fun (name, replace) ->
          git [ "clone"; "-q"; "branch"; name ];
          let head = at (name ^ "/.git/HEAD") in
          Sys.remove head;
          replace head)
        [ "link", Unix.symlink "refs/heads/feat/가지"; "pipe", (fun head -> Unix.mkfifo head 0o600) ];
      git [ "clone"; "-q"; "branch"; "no-objects" ];
      Unix.rename (at "no-objects/.git/objects") (at "no-objects/.git/objects-gone");
      let { R.found; entries = _; limit = _ } = layout_of tree in
      let lone_state name =
        match
          List.find_opt
            (fun (checkout : R.found_checkout) -> String.equal checkout.place.relative_path name)
            found
        with
        | None -> fail (name ^ " was not found")
        | Some checkout -> checkout.lone_state
      in
      let told = function
        | None -> "Git is asked"
        | Some (Repo_git.Worktree_branch branch) -> "on " ^ branch
        | Some Repo_git.Worktree_detached -> "detached"
        | Some Repo_git.Worktree_bare -> "bare"
      in
      List.iter
        (fun name -> check string name (told (Some (git_says name))) (told (lone_state name)))
        [ "branch"; "unborn"; "detached" ];
      List.iter
        (fun name -> check string name (told None) (told (lone_state name)))
        [ "shared"; "linked"; "reftable"; "remote-ref"; "blank-name"; "emptied"; "link"; "pipe"
        ; "no-objects" ])
;;

let test_a_layout_names_more_checkouts_than_an_inspection_reports () =
  let root = Filename.temp_dir "masc-layout-many-" "" in
  let tree = Filename.concat root "tree" in
  let names = List.init (C.max_reported_checkouts + 2) (Printf.sprintf "checkout-%02d") in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote root)))
    (fun () ->
      Unix.mkdir tree 0o700;
      List.iter
        (fun name ->
          let checkout = Filename.concat tree name in
          Unix.mkdir checkout 0o700;
          Unix.mkdir (Filename.concat checkout ".git") 0o700)
        names;
      match layout_of tree with
      | { limit = Some limit; found = _; entries = _ } -> fail (C.limit_to_string limit)
      | { limit = None; found; entries = _ } ->
        check (list string) "every checkout" names
          (List.map (fun (checkout : R.found_checkout) -> checkout.place.relative_path) found))
;;

(* #35039: guest admission and the absence check after a failure each read
   the container runtime about one guest; they keep a budget of their own
   instead of the probe's. A checkout's git reads end inside the probe, so a
   checkout past its deadline cannot take the other rows with it. *)
let test_guest_state_reads_keep_their_own_budget () =
  let budgets = R.For_testing.budgets ~timeout_sec:R.probe_budget_sec in
  check (float 0.) "admission and the absence check take the guest state budget"
    R.guest_state_timeout_sec budgets.guest_state_sec;
  check (float 0.) "the probe takes the budget it is given" R.probe_budget_sec budgets.payload_sec;
  check bool "the guest state budget is shorter than the probe's" true
    (budgets.guest_state_sec < budgets.payload_sec);
  check bool "a checkout's reads end inside the probe" true
    (budgets.checkout_sec < budgets.payload_sec)
;;

(* #35039: one checkout whose git does not answer costs only its own row.
   Every git here answers at once, except in [slow], where it sleeps 3 s.
   Under a 0.5 s checkout deadline the slow checkout reports its git fields
   as unread and the checkouts on either side of it report in full. *)
let test_a_slow_checkout_costs_only_its_own_row () =
  let root = Filename.temp_dir "masc-probe-slow-" "" in
  let tree = Filename.concat root "tree" in
  let bin = Filename.concat root "bin" in
  let output = Filename.concat root "probe.json" in
  let head = "0123456789abcdef0123456789abcdef01234567" in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote root)))
    (fun () ->
      List.iter (fun dir -> Unix.mkdir dir 0o700) [ tree; bin ];
      List.iter
        (fun name ->
          Unix.mkdir (Filename.concat tree name) 0o700;
          Unix.mkdir (Filename.concat (Filename.concat tree name) ".git") 0o700)
        [ "fast-a"; "slow"; "fast-b" ];
      let git = Filename.concat bin "git" in
      (* [exec] keeps one process, so the deadline's kill reaches the sleep. *)
      Out_channel.with_open_text git (fun ch ->
        Printf.fprintf ch
          {|#!/bin/sh
case "$2" in
  */slow) exec python3 -c 'import time; time.sleep(3)' ;;
esac
shift 2
case "$*" in
  "remote get-url origin") echo https://example.invalid/repo.git ;;
  "symbolic-ref --short -q HEAD") echo main ;;
  "rev-parse HEAD") echo %s ;;
  "--no-optional-locks status --porcelain=v1 --untracked-files=normal") ;;
  *) exit 1 ;;
esac
|}
          head);
      Unix.chmod git 0o755;
      let command = Printf.sprintf "cd %s && PATH=%s:$PATH python3 -c %s '[]' %d %d %d inspect %g %d > %s"
        (Filename.quote tree) (Filename.quote bin)
        (Filename.quote R.For_testing.probe_script)
        C.max_reported_checkouts C.max_scanned_entries
        R.target_ref_stale_after_s 0.5 R.inspection_workers (Filename.quote output) in
      check int "probe completes" 0 (Sys.command command);
      let raw = In_channel.with_open_bin output In_channel.input_all in
      match R.parse_probe_json ~root:tree raw with
      | Error detail -> fail detail
      | Ok (_, rows) ->
        check (list string) "every checkout is reported, in order" [ "fast-a"; "fast-b"; "slow" ]
          (List.map (fun (row : R.inspected_checkout) -> row.checkout.relative_path) rows);
        List.iter
          (fun (row : R.inspected_checkout) ->
            let name = row.checkout.relative_path in
            if String.equal name "slow" then begin
              (match row.origin with
               | R.Origin_unread -> ()
               | R.Origin_url _ | R.Origin_not_configured -> fail "slow origin was read");
              check (result string string) "slow branch" (Error "branch unavailable") row.branch;
              check (result string string) "slow head" (Error "head unavailable") row.head;
              check (result (pair bool int) string) "slow status" (Error "status unavailable")
                row.dirty
            end
            else begin
              (match row.origin with
               | R.Origin_url url -> check string (name ^ " origin") "https://example.invalid/repo.git" url
               | R.Origin_unread | R.Origin_not_configured -> failf "%s origin was not read" name);
              check (result string string) (name ^ " branch") (Ok "main") row.branch;
              check (result string string) (name ^ " head") (Ok head) row.head;
              check (result (pair bool int) string) (name ^ " status") (Ok (false, 0)) row.dirty
            end)
          rows)
;;

(* A [docker] for one Keeper. It answers the checks made before a start, and
   runs a container's command in the folder that container mounts at
   [container_root]. A program the command starts can tell where it runs by
   [MASC_TEST_IN_CONTAINER]. The command is kept beside it, in [.command]. *)
let stand_in_docker ~container_root =
  Printf.sprintf
    {|#!/bin/sh
case "$1" in
  info|image) printf '[]\n'; exit 0 ;;
  run) shift ;;
  *) exit 2 ;;
esac
tree=
while [ "$#" -gt 0 ]; do
  case "$1" in
    -v)
      case "$2" in *:%s:ro) tree=${2%%:*:ro} ;; esac
      shift 2 ;;
    alpine:test) shift; break ;;
    *) shift ;;
  esac
done
printf '%%s\n' "$@" > "$0.command"
cd "$tree" || exit 3
MASC_TEST_IN_CONTAINER=1
export MASC_TEST_IN_CONTAINER
exec "$@"
|}
    container_root
;;

(* The checkout's own configuration names a program that git starts to compare
   a changed file. The Keeper's checkouts are still measured, and that program
   starts in the Keeper's container, never here. The container can compare the
   checkout with a registered repository, and learns no account of it. *)
let test_a_docker_keepers_checkout_starts_nothing_on_this_host () =
  let base = Unix.realpath (Filename.temp_dir "masc-docker-checkouts-" "") in
  let write path content =
    Out_channel.with_open_bin path (fun ch -> output_string ch content) in
  let inspect () =
    let config = Masc.Workspace.default_config base in
    let meta =
      match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "tester" ]) with
      | Error detail -> fail detail
      | Ok meta ->
        { meta with
          Masc.Keeper_meta_contract.sandbox_profile = Keeper_types_profile_sandbox.Docker
        ; sandbox_image = Some "base"
        }
    in
    let checkout =
      Filename.concat (Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta) "repos/masc" in
    Fs_compat.mkdir_p checkout;
    let git args =
      let command =
        "env -u GIT_DIR -u GIT_WORK_TREE GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "
        ^ Filename.quote checkout ^ " " ^ args in
      if Sys.command command <> 0 then failf "git %s failed" args
    in
    let started_here = Filename.concat base "started-here" in
    let program = Filename.concat base "program" in
    write program
      (Printf.sprintf
         "#!/bin/sh\n[ -n \"$MASC_TEST_IN_CONTAINER\" ] || touch %s\nexec cat\n"
         (Filename.quote started_here));
    Unix.chmod program 0o755;
    git "init -q -b main";
    write (Filename.concat checkout "notes.txt") "one\n";
    write (Filename.concat checkout ".gitattributes") "*.txt filter=named\n";
    git "add notes.txt .gitattributes";
    git "-c user.name=Test -c user.email=test@example.com commit -q -m base";
    git ("config filter.named.clean " ^ Filename.quote program);
    git "remote add origin https://example.invalid/team/notes.git";
    let account = "reader:made-up-token" in
    let address = "https://" ^ account ^ "@example.invalid/team/notes.git" in
    let registered =
      Repo_store.save_all ~base_path:base
        [ Repo_manager_types.
          { id = "notes"
          ; name = "notes"
          ; url = Result.get_ok (Git_url.of_string address)
          ; local_path = "repos/notes"
          ; aliases = []
          ; default_branch = Some (Result.get_ok (Branch.of_string "main"))
          ; keepers = []
          ; status = Active
          ; auto_sync = false
          ; sync_interval = Sync_interval.default
          ; created_at = 0L
          ; updated_at = 0L
          }
        ]
    in
    check bool "registered" true (Result.is_ok registered);
    (* As long as before, so only the contents say that the file changed. *)
    write (Filename.concat checkout "notes.txt") "two\n";
    Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ "base", "alpine:test" ];
    let docker = Filename.concat base "docker" in
    write docker
      (stand_in_docker
         ~container_root:
           (Masc.Keeper_sandbox.container_root meta.Masc.Keeper_meta_contract.name));
    let projection =
      Masc_test_deps.with_process_env "MASC_TEST_FAKE_DOCKER_PATH" (Some docker) (fun () ->
        Masc.Keeper_sandbox_control.repository_checkouts_json
          ~include_repository_checkouts:true ~config ~meta) in
    check bool "the program did not start on this host" false (Sys.file_exists started_here);
    check bool "the container is given no account" false
      (String_util.contains_substring
         (In_channel.with_open_bin (docker ^ ".command") In_channel.input_all)
         account);
    match Yojson.Safe.Util.member "entries" projection with
    | `List [ entry ] ->
      let field name = Yojson.Safe.to_string (Yojson.Safe.Util.member name entry) in
      check string "the checkout" {|"repos/masc"|} (field "path");
      check string "its branch" {|"main"|} (field "branch");
      check string "a changed file" "true" (field "dirty");
      check string "one of them" "1" (field "changed_files");
      check string "the registered repository"
        {|{"state":"registered","repository_id":"notes"}|} (field "catalog");
      check string "its branch was looked for"
        {|{"state":"unavailable","error":"remote target_ref origin/main not found"}|}
        (field "freshness")
    | _ -> failf "one checkout expected: %s" (Yojson.Safe.to_string projection)
  in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote base)))
    (fun () ->
      Eio_main.run @@ fun env ->
      let fs = Eio.Stdenv.fs env in
      Fs_compat.set_fs fs;
      Process_eio.init
        ~cwd_default:Eio.Path.(fs / Sys.getcwd ())
        ~proc_mgr:(Eio.Stdenv.process_mgr env)
        ~clock:(Eio.Stdenv.clock env);
      Fun.protect
        ~finally:(fun () ->
          Process_eio.reset_for_testing ();
          Fs_compat.clear_fs ())
        inspect)
;;

let () =
  run
    "Keeper_sandbox_remote_checkouts"
    [ ( "layout", [ test_case "endpoint layout avoids git and preserves traversal boundaries" `Quick
        test_layout_probe_observes_paths_without_git
      ; test_case "a layout tells which checkouts share a repository" `Quick
          test_a_layout_tells_which_checkouts_share_a_repository
      ; test_case "a layout says what git would of a lone clone" `Quick
          test_a_layout_says_what_git_would_of_a_lone_clone
      ; test_case "a layout names more checkouts than an inspection reports" `Quick
          test_a_layout_names_more_checkouts_than_an_inspection_reports ] )
    ; ( "docker"
      , [ test_case "a docker keeper's checkout starts nothing on this host" `Quick
            test_a_docker_keepers_checkout_starts_nothing_on_this_host
        ] )
    ; ( "budget"
      , [ test_case "guest state reads keep their own budget" `Quick
            test_guest_state_reads_keep_their_own_budget
        ; test_case "a slow checkout costs only its own row" `Quick
            test_a_slow_checkout_costs_only_its_own_row
        ] )
    ; ( "parse_probe_json"
      , [ test_case "complete discovery" `Quick test_parse_probe_json_complete
        ; test_case "checkout budget limit" `Quick test_parse_probe_json_limit_checkout_budget
        ; test_case "entry budget limit" `Quick test_parse_probe_json_limit_entry_budget
        ; test_case "invalid json" `Quick test_parse_probe_json_invalid
        ] )
    ; ( "a row that does not decode is an error"
      , [ test_case "unknown git_link" `Quick test_an_unknown_git_link_is_an_error
        ; test_case
            "missing or wrongly shaped field"
            `Quick
            test_a_missing_field_is_an_error_not_an_exception
        ; test_case "half a status" `Quick test_half_a_status_is_an_error
        ; test_case "unknown limit" `Quick test_an_unknown_limit_is_an_error
        ; test_case "wrong top-level shapes" `Quick test_the_wrong_top_level_shapes_are_errors
        ] )
    ; ( "origin"
      , [ test_case "origin_state is decoded or refused" `Quick test_origin_state_is_decoded_or_refused
        ; test_case
            "the probe tells a missing origin from a configured one"
            `Quick
            test_probe_tells_a_missing_origin_from_a_configured_one
        ] )
    ]
;;
