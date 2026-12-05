(* Unit tests for the [?keeper=<name>] dispatch in
   [Server_routes_http_routes_workspace.classify_keeper_query].

   The function under test is the pure classification core of
   [resolve_workspace_base]: it takes the project root, two injected
   side-effect closures (lookup + existence check), and the raw query
   parameter, then returns the resolved base directory plus a tag.

   These tests cover all four branches of the classification:
     - [`Project]            — no keeper / empty / whitespace-only
     - [`Playground name]    — keeper meta exists and dir is on disk
     - [`PlaygroundMissing]  — keeper meta exists but dir is missing
     - [`KeeperUnknown]      — no keeper meta for the given name
     - [`Sandbox name]       — the Keeper's tree is in its sandbox (#57136) *)

module W = Server_routes_http_routes_workspace
module P = Masc.Otel_metric_store

let project = "/repo"
let repository_root = "/repo/.masc/repos/masc"
let playground_root = "/playgrounds/<keeper>"

let no_lookup _ = None
let always_missing _ = false

let lookup_for known name = if name = known then Some (W.Host_tree playground_root) else None
let lookup_sandbox_for known name =
  if name = known then Some (W.Sandbox_tree playground_root) else None
let lookup_repo_for known name = if name = known then Some repository_root else None
let exists_only path expected = path = expected

let contains needle haystack =
  let hlen = String.length haystack in
  let nlen = String.length needle in
  if nlen = 0 then true
  else
    let rec loop i =
      if i + nlen > hlen then false
      else if String.sub haystack i nlen = needle then true
      else loop (i + 1)
    in
    loop 0

let test_no_param () =
  let (base, src) =
    W.classify_keeper_query
      ~project_base:project
      ~lookup_keeper_tree:no_lookup
      ~exists_dir:always_missing
      None
  in
  Alcotest.(check string) "base is project" project base;
  match src with
  | `Project -> ()
  | _ -> Alcotest.fail "expected `Project for None"

let test_empty_param () =
  let (base, src) =
    W.classify_keeper_query
      ~project_base:project
      ~lookup_keeper_tree:no_lookup
      ~exists_dir:always_missing
      (Some "")
  in
  Alcotest.(check string) "base is project" project base;
  match src with
  | `Project -> ()
  | _ -> Alcotest.fail "expected `Project for empty string"

let test_whitespace_param () =
  let (base, src) =
    W.classify_keeper_query
      ~project_base:project
      ~lookup_keeper_tree:no_lookup
      ~exists_dir:always_missing
      (Some "   ")
  in
  Alcotest.(check string) "base is project (whitespace trims)" project base;
  match src with
  | `Project -> ()
  | _ -> Alcotest.fail "expected `Project for whitespace"

let test_keeper_unknown () =
  let (base, src) =
    W.classify_keeper_query
      ~project_base:project
      ~lookup_keeper_tree:no_lookup
      ~exists_dir:always_missing
      (Some "ghost")
  in
  Alcotest.(check string) "fallback to project" project base;
  match src with
  | `KeeperUnknown name ->
    Alcotest.(check string) "carries trimmed name" "ghost" name
  | _ -> Alcotest.fail "expected `KeeperUnknown"

let test_playground_resolved () =
  let (base, src) =
    W.classify_keeper_query
      ~project_base:project
      ~lookup_keeper_tree:(lookup_for "alpha")
      ~exists_dir:(exists_only playground_root)
      (Some "alpha")
  in
  Alcotest.(check string) "base is playground" playground_root base;
  match src with
  | `Playground name ->
    Alcotest.(check string) "carries trimmed name" "alpha" name
  | _ -> Alcotest.fail "expected `Playground"

let test_playground_missing () =
  let (base, src) =
    W.classify_keeper_query
      ~project_base:project
      ~lookup_keeper_tree:(lookup_for "alpha")
      ~exists_dir:always_missing  (* meta exists but dir is gone *)
      (Some "alpha")
  in
  Alcotest.(check string) "fallback to project" project base;
  match src with
  | `PlaygroundMissing name ->
    Alcotest.(check string) "carries trimmed name" "alpha" name
  | _ -> Alcotest.fail "expected `PlaygroundMissing"

let test_keeper_name_trimmed () =
  let (base, src) =
    W.classify_keeper_query
      ~project_base:project
      ~lookup_keeper_tree:(lookup_for "alpha")
      ~exists_dir:(exists_only playground_root)
      (Some "  alpha  ")
  in
  Alcotest.(check string) "base is playground" playground_root base;
  match src with
  | `Playground name ->
    Alcotest.(check string) "name is trimmed" "alpha" name
  | _ -> Alcotest.fail "expected `Playground after trim"

(* ─── classify_workspace_query ──────────────────────────────────── *)

let test_repository_param_takes_precedence () =
  let (base, src) =
    W.classify_workspace_query
      ~project_base:project
      ~lookup_repository:(lookup_repo_for "masc")
      ~lookup_keeper_tree:(lookup_for "alpha")
      ~exists_dir:(exists_only repository_root)
      ~repo_param:(Some "masc")
      ~keeper_param:(Some "alpha")
  in
  Alcotest.(check string) "base is repository" repository_root base;
  match src with
  | `Repository repo_id ->
    Alcotest.(check string) "repo id" "masc" repo_id
  | _ -> Alcotest.fail "expected `Repository"

let test_repository_param_trimmed () =
  let (base, src) =
    W.classify_workspace_query
      ~project_base:project
      ~lookup_repository:(lookup_repo_for "masc")
      ~lookup_keeper_tree:no_lookup
      ~exists_dir:(exists_only repository_root)
      ~repo_param:(Some "  masc  ")
      ~keeper_param:None
  in
  Alcotest.(check string) "base is repository" repository_root base;
  match src with
  | `Repository repo_id ->
    Alcotest.(check string) "repo id trimmed" "masc" repo_id
  | _ -> Alcotest.fail "expected `Repository after trim"

let test_repository_missing_falls_back_to_project () =
  let (base, src) =
    W.classify_workspace_query
      ~project_base:project
      ~lookup_repository:(lookup_repo_for "masc")
      ~lookup_keeper_tree:no_lookup
      ~exists_dir:always_missing
      ~repo_param:(Some "masc")
      ~keeper_param:None
  in
  Alcotest.(check string) "fallback to project" project base;
  match src with
  | `RepositoryMissing repo_id ->
    Alcotest.(check string) "repo id" "masc" repo_id
  | _ -> Alcotest.fail "expected `RepositoryMissing"

let test_repository_unknown_falls_back_to_project () =
  let (base, src) =
    W.classify_workspace_query
      ~project_base:project
      ~lookup_repository:no_lookup
      ~lookup_keeper_tree:no_lookup
      ~exists_dir:always_missing
      ~repo_param:(Some "ghost")
      ~keeper_param:None
  in
  Alcotest.(check string) "fallback to project" project base;
  match src with
  | `RepositoryUnknown repo_id ->
    Alcotest.(check string) "repo id" "ghost" repo_id
  | _ -> Alcotest.fail "expected `RepositoryUnknown"

let test_workspace_blank_repo_param_uses_keeper () =
  let (base, src) =
    W.classify_workspace_query
      ~project_base:project
      ~lookup_repository:(lookup_repo_for "masc")
      ~lookup_keeper_tree:(lookup_for "alpha")
      ~exists_dir:(exists_only playground_root)
      ~repo_param:(Some "  ")
      ~keeper_param:(Some "alpha")
  in
  Alcotest.(check string) "base is playground" playground_root base;
  match src with
  | `Playground keeper ->
    Alcotest.(check string) "keeper" "alpha" keeper
  | _ -> Alcotest.fail "expected `Playground"

(* ─── source_header ─────────────────────────────────────────────── *)

let header_value headers =
  match headers with
  | [(k, v)] when k = "X-Workspace-Source" -> v
  | _ -> Alcotest.fail "expected single X-Workspace-Source header"

let test_header_project () =
  let v = header_value (W.source_header `Project) in
  Alcotest.(check string) "project" "project" v

let test_header_repository () =
  let v = header_value (W.source_header (`Repository "masc")) in
  Alcotest.(check string) "repository encoding" "repository:masc" v

let test_header_repository_missing () =
  let v = header_value (W.source_header (`RepositoryMissing "masc")) in
  Alcotest.(check string) "repository missing encoding" "repository_missing:masc" v

let test_header_repository_unknown () =
  let v = header_value (W.source_header (`RepositoryUnknown "ghost")) in
  Alcotest.(check string) "repository unknown encoding" "repository_unknown:ghost" v

let test_header_playground () =
  let v = header_value (W.source_header (`Playground "alpha")) in
  Alcotest.(check string) "playground encoding" "playground:alpha" v

let test_header_playground_missing () =
  let v = header_value (W.source_header (`PlaygroundMissing "alpha")) in
  Alcotest.(check string) "missing encoding" "playground_missing:alpha" v

let test_header_keeper_unknown () =
  let v = header_value (W.source_header (`KeeperUnknown "ghost")) in
  Alcotest.(check string) "unknown encoding" "keeper_unknown:ghost" v

(* ─── rel_under (path math, root-base safety) ───────────────────── *)

let test_rel_under_normal () =
  Alcotest.(check string) "/repo + /repo/src/main.ml -> src/main.ml"
    "src/main.ml" (W.rel_under "/repo" "/repo/src/main.ml")

let test_rel_under_root_base () =
  Alcotest.(check string) "/ + /etc/hosts -> etc/hosts"
    "etc/hosts" (W.rel_under "/" "/etc/hosts")

let test_rel_under_trailing_slash () =
  Alcotest.(check string) "trailing-slash base normalises"
    "src/a.ml" (W.rel_under "/repo/" "/repo/src/a.ml")

let test_rel_under_equal () =
  Alcotest.(check string) "safe = base -> empty"
    "" (W.rel_under "/repo" "/repo")

(* ─── scan_dir (bounded file-tree scan) ──────────────────────────── *)

let rec remove_tree path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path
      |> Array.iter (fun name -> remove_tree (Filename.concat path name));
      Unix.rmdir path
    end else
      Unix.unlink path

let with_temp_dir name f =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-workspace-routes-%d-%s" (Unix.getpid ()) name)
  in
  remove_tree dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> remove_tree dir) (fun () -> f dir)

let touch path =
  let oc = open_out path in
  close_out oc

let json_field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None

let node_by_path path nodes =
  match
    List.find_opt
      (fun node ->
        match json_field "path" node with
        | Some (`String p) -> p = path
        | _ -> false)
      nodes
  with
  | Some node -> node
  | None -> Alcotest.fail ("missing tree node " ^ path)

let test_scan_dir_respects_max_nodes () =
  with_temp_dir "wide-tree" (fun dir ->
    for i = 1 to 80 do
      touch (Filename.concat dir (Printf.sprintf "file-%03d.txt" i))
    done;
    let nodes = W.scan_dir ~base:dir ~depth:0 ~max_depth:1 ~max_nodes:25 [] dir in
    Alcotest.(check int) "node cap" 25 (List.length nodes))

let test_scan_dir_attaches_file_diff_badges () =
  with_temp_dir "diff-tree" (fun dir ->
    let src = Filename.concat dir "src" in
    Unix.mkdir src 0o700;
    touch (Filename.concat src "main.ml");
    touch (Filename.concat src "unchanged.ml");
    let diff_by_path = Hashtbl.create 4 in
    Hashtbl.add diff_by_path "src/main.ml" "+3 -1";
    let nodes =
      W.scan_dir ~diff_by_path ~base:dir ~depth:0 ~max_depth:2
        ~max_nodes:25 [] dir
    in
    let src_node = node_by_path "src" nodes in
    let main_node = node_by_path "src/main.ml" nodes in
    let unchanged_node = node_by_path "src/unchanged.ml" nodes in
    (match json_field "diff" src_node with
     | Some `Null -> ()
     | _ -> Alcotest.fail "directory diff badge should stay null");
    (match json_field "diff" main_node with
     | Some (`String badge) ->
       Alcotest.(check string) "file diff badge" "+3 -1" badge
     | _ -> Alcotest.fail "changed file should carry diff badge");
    (match json_field "diff" unchanged_node with
     | Some `Null -> ()
     | _ -> Alcotest.fail "unchanged file diff badge should stay null"))

let test_parse_git_numstat_line_added_deleted () =
  match W.For_testing.parse_git_numstat_line "3\t1\tsrc/main.ml" with
  | Some (path, badge) ->
    Alcotest.(check string) "path" "src/main.ml" path;
    Alcotest.(check string) "badge" "+3 -1" badge
  | None -> Alcotest.fail "expected parsed numstat line"

let test_parse_git_numstat_line_deleted_only () =
  match W.For_testing.parse_git_numstat_line "0\t2\tlib/old.ml" with
  | Some (path, badge) ->
    Alcotest.(check string) "path" "lib/old.ml" path;
    Alcotest.(check string) "badge" "-2" badge
  | None -> Alcotest.fail "expected deleted-only numstat line"

let test_parse_git_numstat_line_binary () =
  match W.For_testing.parse_git_numstat_line "-\t-\tassets/logo.png" with
  | Some (path, badge) ->
    Alcotest.(check string) "path" "assets/logo.png" path;
    Alcotest.(check string) "badge" "bin" badge
  | None -> Alcotest.fail "expected binary numstat line"

let test_parse_git_numstat_line_zero_change_is_ignored () =
  match W.For_testing.parse_git_numstat_line "0\t0\tREADME.md" with
  | None -> ()
  | Some _ -> Alcotest.fail "zero-change numstat line should be ignored"

let test_tree_node_limit_default () =
  Alcotest.(check int) "default" 750 (W.tree_node_limit_of_query None)

let test_tree_node_limit_invalid_falls_back () =
  Alcotest.(check int) "invalid" 750 (W.tree_node_limit_of_query (Some "bad"))

let test_tree_node_limit_clamps_low () =
  Alcotest.(check int) "low" 1 (W.tree_node_limit_of_query (Some "0"))

let test_tree_node_limit_clamps_high () =
  Alcotest.(check int) "high" 2000 (W.tree_node_limit_of_query (Some "9000"))

let test_tree_node_limit_accepts_valid () =
  Alcotest.(check int) "valid" 42 (W.tree_node_limit_of_query (Some "42"))

(* Issue #13191 follow-up: numeric overflow on [int_of_string] used to
   fall back to the default (750) instead of clamping to the documented
   maximum (2000), so a client asking for "very large" got fewer nodes
   than asking for 9000. *)
let test_tree_node_limit_overflow_clamps_to_max () =
  Alcotest.(check int) "huge numeric input clamps to max"
    2000
    (W.tree_node_limit_of_query (Some "99999999999999999999"))

let test_tree_node_limit_overflow_with_underscores () =
  Alcotest.(check int) "huge underscore-separated digits clamp to max"
    2000
    (W.tree_node_limit_of_query (Some "99_999_999_999_999_999_999"))

let test_tree_node_limit_negative_overflow_clamps_low () =
  Alcotest.(check int) "huge negative value clamps to 1"
    1
    (W.tree_node_limit_of_query (Some "-99999999999999999999"))

let test_tree_node_limit_non_numeric_still_default () =
  Alcotest.(check int) "non-numeric junk falls back to default"
    750
    (W.tree_node_limit_of_query (Some "9000abc"))

(* Reviewer #13222: malformed underscore forms must classify as junk and
   fall back to the default, not be promoted to overflow.  These mirror
   OCaml's int_of_string rejection: underscores are only valid between
   digits, never leading/trailing/adjacent. *)
let test_tree_node_limit_lone_underscore_is_junk () =
  Alcotest.(check int) "'_' falls back to default"
    750
    (W.tree_node_limit_of_query (Some "_"))

let test_tree_node_limit_trailing_underscore_is_junk () =
  Alcotest.(check int) "'1_' falls back to default"
    750
    (W.tree_node_limit_of_query (Some "1_"))

let test_tree_node_limit_leading_underscore_is_junk () =
  Alcotest.(check int) "'_1' falls back to default"
    750
    (W.tree_node_limit_of_query (Some "_1"))

let test_tree_node_limit_double_underscore_is_junk () =
  Alcotest.(check int) "'1__2' falls back to default"
    750
    (W.tree_node_limit_of_query (Some "1__2"))

let test_tree_node_limit_signed_lone_underscore_is_junk () =
  Alcotest.(check int) "'+_' falls back to default"
    750
    (W.tree_node_limit_of_query (Some "+_"))

let test_workspace_failure_observer_increments_metric () =
  let labels = [("site", "unit_test")] in
  let before =
    P.metric_value_or_zero P.metric_workspace_route_failures ~labels ()
  in
  W.For_testing.observe_workspace_route_failure
    ~site:"unit_test"
    ~path:"/tmp/missing"
    (Failure "synthetic workspace failure");
  let after =
    P.metric_value_or_zero P.metric_workspace_route_failures ~labels ()
  in
  Alcotest.(check (float 0.0001))
    "workspace route failure counted" (before +. 1.0) after

let test_workspace_failure_observer_counts_when_warn_suppressed () =
  let labels = [("site", "unit_test_debug")] in
  let before =
    P.metric_value_or_zero P.metric_workspace_route_failures ~labels ()
  in
  W.For_testing.observe_workspace_route_failure
    ~warn_on_failure:false
    ~site:"unit_test_debug"
    ~path:"/tmp/racy-entry"
    (Failure "synthetic per-entry workspace failure");
  let after =
    P.metric_value_or_zero P.metric_workspace_route_failures ~labels ()
  in
  Alcotest.(check (float 0.0001))
    "workspace route failure counted without WARN" (before +. 1.0) after

let test_workspace_log_value_sanitizer_bounds_controlled_text () =
  let sanitized =
    W.For_testing.sanitize_log_value ~max_bytes:12
      "alpha\nbeta\radmin\ttrail-with-extra"
  in
  Alcotest.(check bool) "within requested byte budget" true
    (String.length sanitized <= 12);
  Alcotest.(check bool) "newlines removed" false (contains "\n" sanitized);
  Alcotest.(check bool) "carriage returns removed" false
    (contains "\r" sanitized);
  Alcotest.(check bool) "tabs removed" false (contains "\t" sanitized);
  Alcotest.(check bool) "bounded with suffix" true (contains "..." sanitized)

let test_workspace_failure_observer_bounds_site_label () =
  let raw_site = "unit\n" ^ String.make 100 'x' in
  let site = W.For_testing.sanitize_log_value ~max_bytes:64 raw_site in
  let labels = [("site", site)] in
  let before =
    P.metric_value_or_zero P.metric_workspace_route_failures ~labels ()
  in
  W.For_testing.observe_workspace_route_failure
    ~site:raw_site
    ~path:"/tmp/missing"
    (Failure "synthetic workspace failure");
  let after =
    P.metric_value_or_zero P.metric_workspace_route_failures ~labels ()
  in
  Alcotest.(check bool) "site label has no newline" false
    (contains "\n" site);
  Alcotest.(check bool) "site label is bounded" true
    (String.length site <= 64);
  Alcotest.(check (float 0.0001))
    "workspace route failure counted under sanitized site"
    (before +. 1.0) after

let test_workspace_failure_observer_reraises_cancelled () =
  let raised = ref false in
  (try
     W.For_testing.observe_workspace_route_failure
       ~site:"unit_test_cancel"
       ~path:"/tmp/missing"
       (Eio.Cancel.Cancelled (Failure "synthetic cancel"))
   with Eio.Cancel.Cancelled _ -> raised := true);
  Alcotest.(check bool) "cancel is re-raised" true !raised

(* ─── valid_git_ref (option-injection guard) ────────────────────── *)

let test_valid_ref_main () =
  Alcotest.(check bool) "main is valid" true (W.valid_git_ref "main")

let test_valid_ref_sha () =
  Alcotest.(check bool) "40-char SHA is valid"
    true (W.valid_git_ref "0123456789abcdef0123456789abcdef01234567")

let test_valid_ref_path_form () =
  Alcotest.(check bool) "origin/main is valid"
    true (W.valid_git_ref "origin/main")

let test_valid_ref_caret () =
  Alcotest.(check bool) "HEAD^ is valid" true (W.valid_git_ref "HEAD^")

let test_valid_ref_plus () =
  Alcotest.(check bool) "feature+v2 (branch with '+') is valid"
    true (W.valid_git_ref "feature+v2")

let test_valid_ref_upstream_brace () =
  Alcotest.(check bool) "@{upstream} revision is valid"
    true (W.valid_git_ref "@{upstream}")

let test_valid_ref_reflog_brace () =
  Alcotest.(check bool) "HEAD@{1} reflog revision is valid"
    true (W.valid_git_ref "HEAD@{1}")

let test_valid_ref_rejects_leading_dash () =
  Alcotest.(check bool) "leading dash refused"
    false (W.valid_git_ref "-L1,9999")

let test_valid_ref_rejects_empty () =
  Alcotest.(check bool) "empty refused" false (W.valid_git_ref "")

let test_valid_ref_rejects_whitespace () =
  Alcotest.(check bool) "embedded space refused"
    false (W.valid_git_ref "main ; rm -rf /")

let test_valid_ref_rejects_semicolon () =
  Alcotest.(check bool) "semicolon refused"
    false (W.valid_git_ref "main;ls")

let test_valid_ref_rejects_newline () =
  Alcotest.(check bool) "newline refused"
    false (W.valid_git_ref "main\nrm")

let test_valid_ref_rejects_oversize () =
  Alcotest.(check bool) "oversize refused"
    false (W.valid_git_ref (String.make 257 'a'))

(* --- blame --porcelain parsing --- *)

module B = W.For_testing_blame

let sha_a = "4f03f7437bab0d9926bf5f373d7e39259a663a8a"
let sha_b = "9b2c33d4e5f60718293a4b5c6d7e8f9012345678"

(* Two commits interleaved: sha_a owns lines 1-2 and 4, sha_b owns line 3.
   git emits sha_a's metadata block only once (first counted header); line 2
   and line 4 repeat bare headers. Line 4 arrives AFTER sha_b's metadata: the
   regression case where sequential state tracking would attribute it to sha_b. *)
let porcelain_fixture =
  [ sha_a ^ " 1 1 2"
  ; "author Alice"
  ; "author-mail <alice@example.com>"
  ; "author-time 1700000100"
  ; "author-tz +0900"
  ; "committer Alice"
  ; "summary first commit"
  ; "filename file.txt"
  ; "\tline one"
  ; sha_a ^ " 2 2"
  ; "\tline two"
  ; sha_b ^ " 3 3 1"
  ; "author Bob"
  ; "author-time 1700000200"
  ; "summary second commit"
  ; "filename file.txt"
  ; "\tline three"
  ; sha_a ^ " 9 4 1"
  ; "\tline four"
  ]

let test_blame_header_with_count () =
  Alcotest.(check (option (triple string int int)))
    "header with group size parses final line"
    (Some (sha_a, 1, 2))
    (B.parse_blame_header (sha_a ^ " 1 1 2"))

let test_blame_header_without_count () =
  Alcotest.(check (option (triple string int int)))
    "bare repeated header parses final line"
    (Some (sha_a, 2, 1))
    (B.parse_blame_header (sha_a ^ " 2 2"))

let test_blame_header_rejects_non_headers () =
  List.iter
    (fun line ->
      Alcotest.(check (option (triple string int int)))
        (Printf.sprintf "non-header rejected: %S" line)
        None
        (B.parse_blame_header line))
    [ "author Alice"
    ; "author-time 1700000100"
    ; "\tline content 12 34"
    ; "filename file.txt"
    ; String.sub sha_a 0 39 ^ " 1 1"
    ; sha_a ^ " 1 zero"
    ; sha_a
    ]

let test_blame_porcelain_sha_join () =
  let entries = B.parse_blame_porcelain porcelain_fixture in
  Alcotest.(check int) "all four lines attributed" 4 (List.length entries);
  let by_line n = List.find (fun e -> e.B.bl_line = n) entries in
  Alcotest.(check string) "line 1 author" "Alice" (by_line 1).B.bl_author;
  Alcotest.(check string) "line 2 author from repeated bare header" "Alice"
    (by_line 2).B.bl_author;
  Alcotest.(check string) "line 3 author" "Bob" (by_line 3).B.bl_author;
  Alcotest.(check int64) "line 1 time" 1700000100L (by_line 1).B.bl_time;
  Alcotest.(check int64) "line 3 time" 1700000200L (by_line 3).B.bl_time

let test_blame_porcelain_repeated_sha () =
  let entries = B.parse_blame_porcelain porcelain_fixture in
  let line4 = List.find (fun e -> e.B.bl_line = 4) entries in
  Alcotest.(check string)
    "line 4 (bare repeated sha_a header after Bob's metadata) is Alice's"
    "Alice" line4.B.bl_author;
  Alcotest.(check int64) "line 4 keeps sha_a's time" 1700000100L line4.B.bl_time

let test_blame_porcelain_omits_incomplete_metadata () =
  let lines =
    [ sha_a ^ " 1 1 1"
    ; "author Alice"
    ; "\tline one"
    ; sha_b ^ " 2 2 1"
    ; "author-time 1700000200"
    ; "\tline two"
    ]
  in
  Alcotest.(check int)
    "no fabricated author or timestamp for incomplete metadata"
    0
    (List.length (B.parse_blame_porcelain lines))

let test_blame_group_adjacent () =
  let entries = B.parse_blame_porcelain porcelain_fixture in
  let grouped = B.group_blame_entries "file.txt" entries in
  Alcotest.(check int)
    "lines 1-2 fold into one range; 3 and 4 stay separate" 3
    (List.length grouped)

(* ─── a Keeper whose tree is in its sandbox (#57136) ──────────── *)

module D = Masc.Keeper_sandbox_tree_read

let test_sandbox_resolved () =
  let (base, src) =
    W.classify_keeper_query
      ~project_base:project
      ~lookup_keeper_tree:(lookup_sandbox_for "alpha")
      ~exists_dir:always_missing  (* the host playground holds none of the tree *)
      (Some "alpha")
  in
  Alcotest.(check string) "base is the playground's host spelling" playground_root base;
  match src with
  | `Sandbox name -> Alcotest.(check string) "carries the name" "alpha" name
  | _ -> Alcotest.fail "expected `Sandbox"

let test_header_sandbox () =
  let v = header_value (W.source_header (`Sandbox "alpha")) in
  Alcotest.(check string) "sandbox encoding" "sandbox:alpha" v

let string_field name node =
  match json_field name node with
  | Some (`String s) -> s
  | _ -> Alcotest.fail ("a tree node has a string " ^ name)

let test_sandbox_nodes_hide_and_order () =
  let entry name kind = { D.name; kind } in
  let listing =
    { D.entered = [ "src" ]
    ; entries =
        [ entry "zeta.ml" D.Other; entry ".git" D.Directory; entry "lib" D.Directory
        ; entry ".env" D.Other; entry "node_modules" D.Directory; entry "alpha.md" D.Other
        ; entry "bin" D.Directory; entry "credentials.json" D.Other ]
    ; truncated = false }
  in
  let nodes =
    W.For_testing_sandbox.nodes_of_listing
      ~base:"/pg/k" ~depth:1 ~max_nodes:10 ~dir:"/pg/k/src" listing
  in
  Alcotest.(check (list string)) "hidden names dropped, directories first"
    [ "src/bin"; "src/lib"; "src/alpha.md"; "src/zeta.ml" ]
    (List.map (string_field "path") nodes);
  Alcotest.(check (list bool)) "only directories expand" [ true; true; false; false ]
    (List.map (fun node -> json_field "hasChildren" node = Some (`Bool true)) nodes);
  Alcotest.(check (list string)) "parent is the listed directory"
    [ "src"; "src"; "src"; "src" ]
    (List.map (string_field "parent") nodes);
  let slashed =
    W.For_testing_sandbox.nodes_of_listing
      ~base:"/pg/k" ~depth:1 ~max_nodes:1 ~dir:"/pg/k/src/" listing
  in
  Alcotest.(check (list (pair string string))) "a trailing slash leaves path and parent as the host's"
    [ ("src/bin", "src") ]
    (List.map (fun node -> string_field "path" node, string_field "parent" node) slashed);
  let top =
    W.For_testing_sandbox.nodes_of_listing ~base:"/pg/k" ~depth:0 ~max_nodes:2 ~dir:"/pg/k" listing
  in
  Alcotest.(check (list string)) "max_nodes keeps the first in order, at the top level"
    [ "bin"; "lib" ] (List.map (string_field "path") top);
  Alcotest.(check (list string)) "a top-level node has no parent" [ ""; "" ]
    (List.map (string_field "parent") top)

let test_sandbox_place_shown () =
  let shown = W.For_testing_sandbox.sandbox_place_shown in
  Alcotest.(check bool) "an ordinary place" true (shown [ "src"; "lib" ]);
  Alcotest.(check bool) "the root itself" true (shown []);
  Alcotest.(check bool) "a link into .git" false (shown [ ".git"; "config" ]);
  Alcotest.(check bool) "a link to .env" false (shown [ "app"; ".env" ]);
  Alcotest.(check bool) "a link into .ssh" false (shown [ ".ssh" ])

let test_components_under () =
  let under = D.components_under in
  Alcotest.(check (option (list string))) "below" (Some [ "a"; "b" ]) (under ~root:"/r" "/r/a/b");
  Alcotest.(check (option (list string))) "the root" (Some []) (under ~root:"/r" "/r");
  Alcotest.(check (option (list string))) "a sibling sharing the prefix" None (under ~root:"/r" "/rx/a");
  Alcotest.(check (option (list string))) "the / root" (Some [ "r"; "a" ]) (under ~root:"/" "/r/a");
  Alcotest.(check (option (list string))) "a relative path" None (under ~root:"/" "r/a")

(* The scripts run here as the sandbox runs them: sh with the root, the path
   and the bound as positional arguments. *)
let run_script argv =
  let ic = Unix.open_process_args_in "sh" (Array.of_list argv) in
  let output = In_channel.input_all ic in
  match Unix.close_process_in ic with
  | Unix.WEXITED code -> code, output
  | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> Alcotest.fail "the script was stopped"

let run_listing ~root ~dir ~max_bytes = run_script (D.list_argv ~root ~dir ~max_bytes)

let with_listing_fixture f =
  with_temp_dir "sandbox-root" (fun root ->
    with_temp_dir "sandbox-outside" (fun outside ->
      let root = Unix.realpath root in
      let outside = Unix.realpath outside in
      let links = List.map (Filename.concat root) [ "escape"; "linkdir"; "keys"; "gitconf" ] in
      List.iter (fun dir -> Unix.mkdir (Filename.concat root dir) 0o700) [ "sub"; ".ssh"; ".git" ];
      List.iter (fun file -> touch (Filename.concat root file))
        [ "a.txt"; ".hidden"; "new\nline"; "sub/x.ml"; ".ssh/id"; ".git/config" ];
      Unix.symlink outside (Filename.concat root "escape");
      Unix.symlink "sub" (Filename.concat root "linkdir");
      Unix.symlink ".ssh" (Filename.concat root "keys");
      Unix.symlink ".git/config" (Filename.concat root "gitconf");
      (* [remove_tree] follows links: they go first. *)
      Fun.protect
        ~finally:(fun () -> List.iter Unix.unlink links)
        (fun () -> f ~root)))

let listing_of ~root output =
  match D.parse_listing ~root ~max_bytes:4096 output with
  | Ok listing -> listing
  | Error detail -> Alcotest.fail detail

let kinds (listing : D.listing) =
  List.map
    (fun (entry : D.entry) -> entry.name, (match entry.kind with D.Directory -> "d" | D.Other -> "o"))
    listing.entries

let refused ~root dir expected =
  let code, _ = run_listing ~root ~dir ~max_bytes:4096 in
  Alcotest.(check (option string)) dir
    (Some (D.list_refusal_to_string expected))
    (Option.map D.list_refusal_to_string (D.list_refusal_of_exit code))

let test_listing_reads_one_level () =
  with_listing_fixture (fun ~root ->
    let code, output = run_listing ~root ~dir:root ~max_bytes:4096 in
    Alcotest.(check int) "exit" 0 code;
    let listing = listing_of ~root output in
    Alcotest.(check (list string)) "the root itself was entered" [] listing.entered;
    Alcotest.(check (list (pair string string))) "directories first, bytes order, links as other"
      [ (".git", "d"); (".ssh", "d"); ("sub", "d")
      ; (".hidden", "o"); ("a.txt", "o"); ("escape", "o"); ("gitconf", "o"); ("keys", "o")
      ; ("linkdir", "o"); ("new\nline", "o") ]
      (kinds listing);
    let code, output = run_listing ~root ~dir:(Filename.concat root "linkdir") ~max_bytes:4096 in
    Alcotest.(check int) "a link that stays inside is entered" 0 code;
    let listing = listing_of ~root output in
    Alcotest.(check (list string)) "and names the directory it reached" [ "sub" ] listing.entered;
    Alcotest.(check (list (pair string string))) "and lists it" [ ("x.ml", "o") ] (kinds listing);
    let code, output = run_listing ~root ~dir:(Filename.concat root "keys") ~max_bytes:4096 in
    Alcotest.(check int) "a link to a secret directory is entered" 0 code;
    let listing = listing_of ~root output in
    Alcotest.(check (list string)) "and names it, for the caller to refuse" [ ".ssh" ] listing.entered;
    Alcotest.(check bool) "which the routes refuse" false
      (W.For_testing_sandbox.sandbox_place_shown listing.entered))

let test_listing_refusals () =
  with_listing_fixture (fun ~root ->
    refused ~root (Filename.concat root "escape") D.Outside_root;
    refused ~root (Filename.concat root "missing") D.Directory_missing;
    refused ~root (Filename.concat root "a.txt") D.Not_a_directory;
    refused ~root:(root ^ "/") root D.Root_moved;
    refused ~root:(root ^ "/.") root D.Root_moved)

let test_listing_bound_truncates () =
  with_listing_fixture (fun ~root ->
    let max_bytes = 12 in
    let code, output = run_listing ~root ~dir:root ~max_bytes in
    Alcotest.(check int) "exit" 0 code;
    match D.parse_listing ~root ~max_bytes output with
    | Ok listing ->
      Alcotest.(check bool) "truncated" true listing.truncated;
      Alcotest.(check (list (pair string string))) "the cut record is dropped, directories kept first"
        [ (".git", "d") ] (kinds listing)
    | Error detail -> Alcotest.fail detail)

let test_listing_parse_rejects_malformed () =
  let rejects label output =
    match D.parse_listing ~root:"/r" ~max_bytes:4096 output with
    | Ok _ -> Alcotest.fail (label ^ " must not parse")
    | Error _ -> ()
  in
  rejects "no place" "";
  rejects "a place outside the root" "/elsewhere\000o a\000";
  rejects "unknown kind" "/r\000x name\000";
  rejects "missing space" "/r\000oname\000";
  rejects "a cut record in a short output" "/r\000o a.txt\000o b"

(* The file read reuses the confined open prelude, which reads the opened
   descriptor through /proc: Linux only. *)
let test_read_prefix_names_the_opened_file () =
  if not (Sys.file_exists "/proc/self/fd/0") then Alcotest.skip ()
  else
    with_listing_fixture (fun ~root ->
      let read path max_bytes = run_script (D.read_prefix_argv ~root ~path ~max_bytes) in
      let opened path =
        match read path 4096 with
        | 0, output ->
          (match D.parse_opened ~root output with
           | Ok opened -> opened
           | Error detail -> Alcotest.fail detail)
        | code, _ -> Alcotest.fail (Printf.sprintf "%s exited %d" path code)
      in
      Alcotest.(check (list string)) "a file names itself" [ "sub"; "x.ml" ]
        (opened (Filename.concat root "sub/x.ml")).opened;
      let through_link = opened (Filename.concat root "gitconf") in
      Alcotest.(check (list string)) "a link names what it reached" [ ".git"; "config" ]
        through_link.opened;
      Alcotest.(check bool) "which the routes refuse" false
        (W.For_testing_sandbox.sandbox_place_shown through_link.opened))

(* A Keeper playground's repository is written by its sandbox: git does not
   run over it on the host, and every git route refuses it before git runs.
   A sandbox Keeper's tree is not on the host at all. Every other source is
   the operator's. *)
let test_git_does_not_run_over_a_keeper_tree () =
  Alcotest.(check bool) "a Keeper playground" false
    (W.host_runs_git (`Playground "alpha"));
  Alcotest.(check bool) "a sandbox Keeper's tree" false
    (W.host_runs_git (`Sandbox "alpha"));
  List.iter
    (fun (label, source) ->
       Alcotest.(check bool) label true (W.host_runs_git source))
    [ ("project", `Project)
    ; ("repository", `Repository "masc")
    ; ("missing repository falls back to the project", `RepositoryMissing "masc")
    ; ("unknown repository falls back to the project", `RepositoryUnknown "ghost")
    ; ("missing playground falls back to the project", `PlaygroundMissing "alpha")
    ; ("unknown keeper falls back to the project", `KeeperUnknown "ghost")
    ]

(* ─── the file finder and the search in a sandbox (#57136) ─────── *)

module S = Masc.Keeper_sandbox_tree_search

let regular ?(size = 10) ?physical path = { S.path; size; physical }

let test_sandbox_vetted_keeps_what_the_host_keeps () =
  let vetted = W.For_testing_sandbox_git.sandbox_vetted ~base:"/pg/k" ~checkout:[ "repo" ] in
  Alcotest.(check (option string)) "an ordinary file, base-relative"
    (Some "repo/lib/a.ml") (vetted (regular ~physical:[ "repo"; "lib"; "a.ml" ] "lib/a.ml"));
  Alcotest.(check (option string)) "a link that stays inside"
    (Some "repo/link") (vetted (regular ~physical:[ "repo"; "a.ml" ] "link"));
  Alcotest.(check (option string)) "a secret by name" None
    (vetted (regular ~physical:[ "repo"; ".env" ] ".env"));
  Alcotest.(check (option string)) "a link to a secret" None
    (vetted (regular ~physical:[ "repo"; ".git"; "config" ] "x"));
  Alcotest.(check (option string)) "a link out of the tree" None (vetted (regular "out"));
  Alcotest.(check (option string)) "a backslash the reader splits" None
    (vetted (regular ~physical:[ "repo"; "a\\b" ] "a\\b"));
  Alcotest.(check (option string)) "past the read limit" None
    (W.For_testing_sandbox_git.sandbox_vetted ~max_bytes:5 ~base:"/pg/k" ~checkout:[ "repo" ]
       (regular ~size:6 ~physical:[ "repo"; "a.ml" ] "a.ml"));
  Alcotest.(check (option string)) "at the checkout root" (Some "a.ml")
    (W.For_testing_sandbox_git.sandbox_vetted ~base:"/pg/k" ~checkout:[]
       (regular ~physical:[ "a.ml" ] "a.ml"))

(* A sandbox file is vetted by its spelling and the place the sandbox
   reports, never by what this host has at that path: a sandbox Keeper's tree
   is not here, and asking the host cost a system-thread realpath per path
   component. A host link at the same name, which the host's own resolver
   refuses as an escape, changes nothing. *)
let test_sandbox_vetted_does_not_ask_the_host () =
  with_temp_dir "sandbox-vet-base" (fun base ->
    with_temp_dir "sandbox-vet-outside" (fun outside ->
      let link = Filename.concat base "repo" in
      Unix.symlink outside link;
      Fun.protect
        ~finally:(fun () -> try Unix.unlink link with Unix.Unix_error _ -> ())
        (fun () ->
          (match W.For_testing.resolve_workspace_file base "repo/lib/a.ml" with
           | Error _ -> ()
           | Ok _ -> Alcotest.fail "precondition: the host's resolver refuses the host link");
          Alcotest.(check (option string)) "the sandbox's file is kept"
            (Some "repo/lib/a.ml")
            (W.For_testing_sandbox_git.sandbox_vetted ~base ~checkout:[ "repo" ]
               (regular ~physical:[ "repo"; "lib"; "a.ml" ] "lib/a.ml")))))

let test_parse_batches () =
  (match S.parse_batches ~root:"/r" "b\0002\000a.ml\000x\0003\0004\000/r/a.ml\000/elsewhere\000" with
   | Ok [ a; x ] ->
     Alcotest.(check (option (list string))) "inside" (Some [ "a.ml" ]) a.physical;
     Alcotest.(check (option (list string))) "outside" None x.physical;
     Alcotest.(check int) "size" 4 x.size
   | Ok _ -> Alcotest.fail "two files"
   | Error detail -> Alcotest.fail detail);
  let rejects label text =
    match S.parse_batches ~root:"/r" text with
    | Ok _ -> Alcotest.fail (label ^ " must not parse")
    | Error _ -> ()
  in
  rejects "a short batch" "b\0002\000a.ml\0003\000/r/a.ml\000";
  rejects "a bad size" "b\0001\000a.ml\000big\000/r/a.ml\000";
  rejects "no batch mark" "a.ml\000";
  rejects "no final NUL" "b\0001\000a.ml\0003\000/r/a.ml"

(* What the lane would answer, for the flow around it. *)
let canned answers : S.run =
  let left = ref answers in
  fun _argv ->
    match !left with
    | answer :: rest -> left := rest; Ok answer
    | [] -> Alcotest.fail "more commands than canned answers"

let failed_with what expected = function
  | Ok _ -> Alcotest.fail (what ^ ": expected a failure")
  | Error (Masc.Keeper_sandbox_tree_read.Refused refusal) ->
    Alcotest.(check string) what (S.refusal_to_string expected) (S.refusal_to_string refusal)
  | Error (Masc.Keeper_sandbox_tree_read.Unreadable detail) ->
    Alcotest.fail (what ^ ": unreadable, not refused: " ^ detail)

let unreadable what = function
  | Error (Masc.Keeper_sandbox_tree_read.Unreadable _) -> ()
  | Ok _ | Error (Masc.Keeper_sandbox_tree_read.Refused _) ->
    Alcotest.fail (what ^ ": expected the lane's failure")

let test_the_bound_decides_before_the_exit () =
  let full = "/r\000" ^ String.make 8 'x' in
  unreadable "a list at its bound, git killed by the cut"
    (S.For_testing.files_with ~run:(canned [ 11, full ]) ~root:"/r" ~dir:"/r" ~max_bytes:8);
  unreadable "a list at its bound, the checks killed by the cut"
    (S.For_testing.files_with ~run:(canned [ 13, full ]) ~root:"/r" ~dir:"/r" ~max_bytes:8);
  unreadable "a list at its bound with exit 0"
    (S.For_testing.files_with ~run:(canned [ 0, full ]) ~root:"/r" ~dir:"/r" ~max_bytes:8);
  failed_with "git failing short of the bound" S.Git_failed
    (S.For_testing.files_with ~run:(canned [ 11, "/r\000" ]) ~root:"/r" ~dir:"/r" ~max_bytes:8);
  failed_with "a check failing short of the bound" S.Check_failed
    (S.For_testing.files_with ~run:(canned [ 13, "/r\000" ]) ~root:"/r" ~dir:"/r" ~max_bytes:8);
  unreadable "an empty pattern is refused before anything runs"
    (S.For_testing.search_with ~run:(canned []) ~root:"/r" ~dir:"/r" ~pattern:""
       ~ignore_case:false ~max_matches:10 ~max_bytes:100)

(* Two scopes joined, every matched path checked once, and the server's
   answer keeps only rows whose file was checked and vets. *)
let test_search_flow_keeps_only_vetted_rows () =
  let rows = "a.ml\0001\000let alpha\n.env\0001\000alpha=x\nx\0001\000alpha\n" in
  let untracked = "a.ml\0001\000let alpha\nnew.txt\0002\000alpha\n" in
  let checks =
    "b\0004\000.env\000a.ml\000new.txt\000x\00010\00010\00010\00010\000"
    ^ "/r/repo/.env\000/r/repo/a.ml\000/r/repo/new.txt\000/r/repo/.git/config\000"
  in
  match
    S.For_testing.search_with
      ~run:(canned [ 0, "/r/repo\000" ^ rows; 0, "/r/repo\000" ^ untracked; 0, checks ])
      ~root:"/r" ~dir:"/r/repo" ~pattern:"alpha" ~ignore_case:false ~max_matches:100
      ~max_bytes:65536
  with
  | Error _ -> Alcotest.fail "the canned search should answer"
  | Ok found ->
    Alcotest.(check (list (pair string int))) "both scopes, one copy of each row"
      [ (".env", 1); ("a.ml", 1); ("new.txt", 2); ("x", 1) ]
      (List.map (fun (row : Repo_git.grep_match) -> row.gm_path, row.gm_line) found.result.gr_matches);
    (match W.For_testing_sandbox_git.search_answer ~base:"/r" found with
     | Error detail -> Alcotest.fail detail
     | Ok answer ->
       Alcotest.(check (list string)) "no secret by name, none through a link"
         [ "repo/a.ml"; "repo/new.txt" ]
         (List.map (fun (m : W.workspace_search_match) -> m.sm_path) answer.search_matches))

(* The scripts need git and GNU coreutils, as the sandbox images have:
   Linux only. *)
let local_run : S.run = fun argv -> Ok (run_script argv)

let git_in repo args =
  match
    Unix.system
      (Filename.quote_command "git"
         ([ "-c"; "user.name=t"; "-c"; "user.email=t@t"; "-C"; repo ] @ args))
  with
  | Unix.WEXITED 0 -> ()
  | _ -> Alcotest.fail ("git " ^ String.concat " " args)

let with_git_fixture f =
  if not (Sys.file_exists "/proc/self/fd/0") then Alcotest.skip ()
  else
    with_temp_dir "sandbox-git-root" (fun root ->
      with_temp_dir "sandbox-git-outside" (fun outside ->
        let root = Unix.realpath root in
        let outside = Unix.realpath outside in
        let repo = Filename.concat root "repo" in
        let save path text =
          Out_channel.with_open_bin (Filename.concat repo path) (fun oc -> output_string oc text)
        in
        List.iter (fun dir -> Unix.mkdir dir 0o700)
          [ repo; Filename.concat repo "sub"; Filename.concat repo ".ssh"; Filename.concat root "plain" ];
        save "a.ml" "let alpha = 1\n";
        save "sub/b.ml" "let beta = alpha\n";
        save ".env" "SECRET=alpha\n";
        save ".ssh/id" "id\n";
        save ".gitignore" "*.log\n";
        Out_channel.with_open_bin (Filename.concat outside "secret") (fun oc ->
          output_string oc "alpha outside\n");
        let links =
          [ Filename.concat repo "link_out", Filename.concat outside "secret"
          ; Filename.concat repo "link_secret", ".git/config"
          ; Filename.concat repo "dir_link", "sub" ]
        in
        git_in repo [ "init"; "-q" ];
        List.iter (fun (link, target) -> Unix.symlink target link) links;
        git_in repo [ "add"; "-A" ];
        save "untracked.txt" "alpha untracked\n";
        save "ignored.log" "alpha ignored\n";
        (* [remove_tree] follows links: they go first. *)
        Fun.protect
          ~finally:(fun () ->
            List.iter (fun (link, _) -> try Unix.unlink link with Unix.Unix_error _ -> ()) links)
          (fun () -> f ~root ~repo ~outside)))

let catalog_paths ~root dir =
  match S.For_testing.files_with ~run:local_run ~root ~dir ~max_bytes:65536 with
  | Error (Masc.Keeper_sandbox_tree_read.Refused refusal) ->
    Alcotest.fail ("refused: " ^ S.refusal_to_string refusal)
  | Error (Masc.Keeper_sandbox_tree_read.Unreadable detail) -> Alcotest.fail detail
  | Ok catalog ->
    (match W.For_testing_sandbox_git.catalog_answer ~base:root catalog with
     | Ok answer -> catalog, answer.catalog_paths
     | Error detail -> Alcotest.fail detail)

let search_rows ~root dir pattern =
  match
    S.For_testing.search_with ~run:local_run ~root ~dir ~pattern ~ignore_case:true
      ~max_matches:100 ~max_bytes:65536
  with
  | Error (Masc.Keeper_sandbox_tree_read.Refused refusal) ->
    Alcotest.fail ("refused: " ^ S.refusal_to_string refusal)
  | Error (Masc.Keeper_sandbox_tree_read.Unreadable detail) -> Alcotest.fail detail
  | Ok found ->
    (match W.For_testing_sandbox_git.search_answer ~base:root found with
     | Ok answer ->
       List.map (fun (m : W.workspace_search_match) -> m.sm_path, m.sm_text) answer.search_matches
     | Error detail -> Alcotest.fail detail)

let test_files_script_lists_and_checks () =
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    let catalog, shown = catalog_paths ~root (Filename.concat repo "sub") in
    Alcotest.(check (list string)) "the checkout above the directory asked about"
      [ "repo" ] catalog.checkout;
    Alcotest.(check (list string)) "regular files only, ignored ones left out"
      [ ".env"; ".gitignore"; ".ssh/id"; "a.ml"; "link_out"; "link_secret"; "sub/b.ml"; "untracked.txt" ]
      (List.sort compare (List.map (fun (file : S.regular_file) -> file.path) catalog.files));
    Alcotest.(check (list string)) "what the finder shows: no secret, no link out or into .git"
      [ "repo/.gitignore"; "repo/a.ml"; "repo/sub/b.ml"; "repo/untracked.txt" ] shown)

let test_search_answers_without_secrets () =
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    let rows = search_rows ~root repo "ALPHA" in
    Alcotest.(check (list string)) "tracked and untracked, ignored left out"
      [ "repo/a.ml"; "repo/sub/b.ml"; "repo/untracked.txt" ] (List.map fst rows);
    Alcotest.(check bool) "nothing from .env, a link or outside" false
      (List.exists (fun (_, text) -> text = "SECRET=alpha" || text = "alpha outside") rows);
    Alcotest.(check (list string)) "a directory below the checkout narrows the search"
      [ "repo/sub/b.ml" ] (List.map fst (search_rows ~root (Filename.concat repo "sub") "alpha"));
    Alcotest.(check (list string)) "no match is an answer" []
      (List.map fst (search_rows ~root repo "no-such-text")))

(* The checkout's Git configuration is the Keeper's: a fsmonitor hook must
   not run, and core.worktree must not send Git to read elsewhere. *)
let test_repository_configuration_does_not_reach_out () =
  with_git_fixture (fun ~root ~repo ~outside ->
    let marker = Filename.concat outside "fsmonitor-ran" in
    let hook = Filename.concat outside "hook.sh" in
    Out_channel.with_open_bin hook (fun oc ->
      Printf.fprintf oc "#!/bin/sh\ntouch '%s'\necho 'a.ml' >&4\nprintf 'a.ml\\0001\\000SECRET_TOKEN\\n' >&4\n" marker);
    Unix.chmod hook 0o700;
    git_in repo [ "config"; "core.fsmonitor"; hook ];
    let _, shown = catalog_paths ~root repo in
    let rows = search_rows ~root repo "alpha" in
    Alcotest.(check bool) "the fsmonitor hook did not run" false (Sys.file_exists marker);
    Alcotest.(check bool) "nothing it printed reached the answer" false
      (List.exists (fun (_, text) -> text = "SECRET_TOKEN") rows);
    Alcotest.(check bool) "the finder still lists the tree" true (List.mem "repo/a.ml" shown);
    git_in repo [ "config"; "--unset"; "core.fsmonitor" ];
    let elsewhere = Filename.concat root "elsewhere" in
    Unix.mkdir elsewhere 0o700;
    Out_channel.with_open_bin (Filename.concat outside "leak.txt") (fun oc ->
      output_string oc "alpha leaked\n");
    Out_channel.with_open_bin (Filename.concat elsewhere "leak.txt") (fun oc ->
      output_string oc "decoy\n");
    git_in elsewhere [ "init"; "-q" ];
    git_in elsewhere [ "config"; "core.worktree"; outside ];
    git_in elsewhere [ "add"; "leak.txt" ];
    Alcotest.(check (list (pair string string))) "core.worktree does not move the work tree" []
      (search_rows ~root elsewhere "alpha"))

let test_search_scripts_refuse () =
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    let refused label dir ~root expected =
      failed_with label expected (S.For_testing.files_with ~run:local_run ~root ~dir ~max_bytes:65536)
    in
    refused "no repository" (Filename.concat root "plain") ~root S.No_repository;
    refused "a file" (Filename.concat repo "a.ml") ~root S.Not_a_directory;
    refused "a moved root" repo ~root:(root ^ "/") S.Root_moved;
    refused "missing" (Filename.concat repo "missing") ~root S.Directory_missing;
    (* An empty .git under a Keeper root that sits inside another
       repository: Git is held to the empty one instead of climbing to the
       outer one and answering from it. *)
    let outer = Filename.concat root "outer" in
    let keeper_root = Filename.concat outer "keeper" in
    let empty = Filename.concat keeper_root "empty" in
    List.iter (fun dir -> Unix.mkdir dir 0o700) [ outer; keeper_root; empty; Filename.concat empty ".git" ];
    Out_channel.with_open_bin (Filename.concat outer "top.txt") (fun oc -> output_string oc "top\n");
    git_in outer [ "init"; "-q" ];
    git_in outer [ "add"; "top.txt" ];
    refused "an empty .git inside an outer repository" empty ~root:keeper_root S.Git_failed;
    Out_channel.with_open_bin (Filename.concat repo ".git/index") (fun oc ->
      output_string oc "not an index");
    refused "a corrupt index" repo ~root S.Git_failed)

(* A tracked directory replaced by a link out of the tree: Git still names
   the file under it, and neither the finder nor the search shows it. *)
let test_a_directory_link_out_is_not_shown () =
  with_git_fixture (fun ~root ~repo ~outside ->
    let tracked = Filename.concat repo "d" in
    Unix.mkdir tracked 0o700;
    Out_channel.with_open_bin (Filename.concat tracked "s") (fun oc -> output_string oc "alpha in tree\n");
    git_in repo [ "add"; "d/s" ];
    Sys.remove (Filename.concat tracked "s");
    Unix.rmdir tracked;
    let away = Filename.concat outside "away" in
    Unix.mkdir away 0o700;
    Out_channel.with_open_bin (Filename.concat away "s") (fun oc ->
      output_string oc "alpha via dir link\n");
    Unix.symlink away tracked;
    Fun.protect
      ~finally:(fun () -> try Unix.unlink tracked with Unix.Unix_error _ -> ())
      (fun () ->
        let _, shown = catalog_paths ~root repo in
        Alcotest.(check bool) "the finder leaves it out" false (List.mem "repo/d/s" shown);
        let rows = search_rows ~root repo "alpha" in
        Alcotest.(check bool) "the search shows nothing through it" false
          (List.exists (fun (path, text) -> path = "repo/d/s" || text = "alpha via dir link") rows)))

(* A worktree's .git is a gitfile; the checkout reads through it. *)
let test_a_worktree_gitfile_is_read () =
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "init" ];
    let worktree = Filename.concat root "wt-1" in
    git_in repo [ "worktree"; "add"; "-q"; "--detach"; worktree ];
    (* The checkout carries the fixture's links; [remove_tree] follows them. *)
    Fun.protect
      ~finally:(fun () ->
        List.iter
          (fun link -> try Unix.unlink (Filename.concat worktree link) with Unix.Unix_error _ -> ())
          [ "link_out"; "link_secret"; "dir_link" ])
      (fun () ->
        let catalog, shown = catalog_paths ~root (Filename.concat worktree "sub") in
        Alcotest.(check (list string)) "the worktree is the checkout" [ "wt-1" ] catalog.checkout;
        Alcotest.(check bool) "its files are listed" true (List.mem "wt-1/a.ml" shown);
        Alcotest.(check (list string)) "and searched" [ "wt-1/sub/b.ml" ]
          (List.map fst (search_rows ~root (Filename.concat worktree "sub") "alpha"))))

(* --- Git views in a sandbox checkout --- *)

let git_question ~run ?(pathspec = S.No_path) ?(max_bytes = 8) args =
  S.For_testing.git_with ~run ~root:"/r" ~dir:"/r/repo/sub" ~pathspec ~max_bytes args

(* The script's operands are positional, in the order it reads them. *)
let test_git_question_argv () =
  match
    S.git_argv ~root:"/r" ~dir:"/r/d" ~pathspec:(S.File { name = "a.ml"; must_exist = true })
      ~max_bytes:5 [ "log"; "-n1" ]
  with
  | "sh" :: "-c" :: _script :: rest ->
    Alcotest.(check (list string)) "root, dir, bound, mode, name, must, then Git's own"
      [ "sh"; "/r"; "/r/d"; "5"; "file"; "a.ml"; "1"; "log"; "-n1" ] rest;
    (match S.git_argv ~root:"/r" ~dir:"/r" ~pathspec:S.No_path ~max_bytes:5 [ "worktree" ] with
     | "sh" :: "-c" :: _ :: whole ->
       Alcotest.(check (list string)) "no file" [ "sh"; "/r"; "/r"; "5"; "none"; ""; "0"; "worktree" ] whole
     | _ -> Alcotest.fail "argv shape")
  | _ -> Alcotest.fail "argv shape"

let test_git_question_bound_and_refusals () =
  let named = "/r/repo\000/r/repo/sub\000" in
  unreadable "output at its bound with exit 0"
    (git_question ~run:(canned [ 0, named ^ String.make 8 'x' ]) []);
  unreadable "output at its bound, git cut short by it"
    (git_question ~run:(canned [ 11, named ^ String.make 8 'x' ]) []);
  failed_with "git failing short of the bound" S.Git_failed
    (git_question ~run:(canned [ 11, named ^ "x" ]) []);
  failed_with "a file that must exist and does not" S.File_missing
    (git_question ~run:(canned [ 14, named ]) []);
  failed_with "no repository" S.No_repository (git_question ~run:(canned [ 10, "" ]) []);
  unreadable "exit 0 without the directory" (git_question ~run:(canned [ 0, "/r/repo\000" ]) []);
  unreadable "a directory outside the root"
    (git_question ~run:(canned [ 0, "/r/repo\000/elsewhere\000out" ]) [])

let test_git_question_names_the_places () =
  match git_question ~run:(canned [ 0, "/r/repo\000/r/repo/sub\000a\n\nb\n" ]) ~max_bytes:100 [] with
  | Error _ -> Alcotest.fail "the canned answer should read"
  | Ok answer ->
    Alcotest.(check (list string)) "the checkout" [ "repo" ] answer.git_checkout;
    Alcotest.(check (list string)) "the directory" [ "repo"; "sub" ] answer.git_directory;
    Alcotest.(check string) "Git's output as it came" "a\n\nb\n" answer.git_output;
    Alcotest.(check string) "a file's path below its checkout" "sub/a.ml"
      (W.For_testing_sandbox_git.sandbox_git_rel answer "a.ml");
    Alcotest.(check (list string)) "lines as the host runner gives them" [ "a"; "b" ]
      (W.For_testing_sandbox_git.git_output_lines answer.git_output)

let git_view ~root ~dir ?(pathspec = S.No_path) ?(max_bytes = 1_000_000) args =
  S.For_testing.git_with ~run:local_run ~root ~dir ~pathspec ~max_bytes args

let viewed what = function
  | Ok (answer : S.git_answer) -> answer
  | Error (Masc.Keeper_sandbox_tree_read.Refused refusal) ->
    Alcotest.fail (what ^ ": refused: " ^ S.refusal_to_string refusal)
  | Error (Masc.Keeper_sandbox_tree_read.Unreadable detail) -> Alcotest.fail (what ^ ": " ^ detail)

(* The host's commands, run as the sandbox runs them, read by the host's
   readers. *)
let test_git_views_on_a_checkout () =
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
    Out_channel.with_open_bin (Filename.concat repo "sub/b.ml") (fun oc ->
      output_string oc "let beta = alpha + 1\n");
    let sub = Filename.concat repo "sub" in
    let file = S.File { name = "b.ml"; must_exist = true } in
    let branches = viewed "branches" (git_view ~root ~dir:repo Repo_git.branches_for_each_ref_args) in
    (match Repo_git.branch_list_of_for_each_ref ~max_entries:10 branches.git_output with
     | Ok list ->
       Alcotest.(check (list bool)) "one branch, checked out" [ true ]
         (List.map (fun (entry : Repo_git.branch_entry) -> entry.be_current) list.bl_entries)
     | Error detail -> Alcotest.fail detail);
    let worktrees = viewed "worktrees" (git_view ~root ~dir:sub Repo_git.worktree_list_args) in
    (match Repo_git.worktree_list_of_porcelain ~max_entries:10 worktrees.git_output with
     | Ok list -> Alcotest.(check int) "the main worktree" 1 (List.length list.wl_entries)
     | Error detail -> Alcotest.fail detail);
    let log =
      viewed "log"
        (git_view ~root ~dir:sub ~pathspec:file
           [ "log"; "-n5"; "--no-show-signature"; "--pretty=format:%h%x09%at%x09%an%x09%s" ])
    in
    Alcotest.(check int) "the file's one commit" 1
      (List.length
         (List.filter_map W.For_testing_log.git_log_row_of_line
            (W.For_testing_sandbox_git.git_output_lines log.git_output)));
    let blame = viewed "blame" (git_view ~root ~dir:sub ~pathspec:file [ "blame"; "--porcelain"; "--no-textconv" ]) in
    Alcotest.(check string) "the path below the checkout" "sub/b.ml"
      (W.For_testing_sandbox_git.sandbox_git_rel blame "b.ml");
    Alcotest.(check int) "its one line attributed" 1
      (List.length (B.parse_blame_porcelain (W.For_testing_sandbox_git.git_output_lines blame.git_output)));
    let diff =
      viewed "diff"
        (git_view ~root ~dir:sub ~pathspec:(S.File { name = "b.ml"; must_exist = false })
           [ "diff"; "--no-ext-diff"; "--no-textconv"; "HEAD" ])
    in
    Alcotest.(check bool) "the work tree's change" true (contains "+let beta = alpha + 1" diff.git_output);
    unreadable "a blame past its bound"
      (git_view ~root ~dir:sub ~pathspec:file ~max_bytes:10 [ "blame"; "--porcelain"; "--no-textconv" ]);
    failed_with "a file that is not there" S.File_missing
      (git_view ~root ~dir:sub ~pathspec:(S.File { name = "gone.ml"; must_exist = true }) [ "log" ]);
    failed_with "blame of an untracked file" S.Git_failed
      (git_view ~root ~dir:repo ~pathspec:(S.File { name = "untracked.txt"; must_exist = true })
         [ "blame"; "--porcelain"; "--no-textconv" ]);
    failed_with "no repository under the root" S.No_repository
      (git_view ~root ~dir:(Filename.concat root "plain") Repo_git.worktree_list_args))

let test_history_arguments_and_missing_lines () =
  let module G = W.For_testing_sandbox_git in
  Alcotest.(check bool) "a line starting with ? names a missing object" true
    (G.history_missing [ "1f46463a"; "?475d08fa" ]);
  Alcotest.(check bool) "named objects are held" false
    (G.history_missing [ "1f46463a"; "4dcf63b0 dune-project"; "5b402782" ]);
  Alcotest.(check (list string)) "blame lists HEAD's history"
    [ "rev-list"; "--objects"; "--missing=print"; "HEAD" ] G.blame_history_args;
  let args what ~base_ref ~commit =
    match G.diff_history_args ~base_ref ~commit with
    | Ok args -> args
    | Error detail -> Alcotest.fail (what ^ ": " ^ detail)
  in
  Alcotest.(check (list string)) "a diff against HEAD lists HEAD alone"
    [ "rev-list"; "--objects"; "--missing=print"; "--no-walk"; "--sparse"; "HEAD" ]
    (args "default" ~base_ref:None ~commit:None);
  Alcotest.(check (list string)) "a commit's diff lists it and its first parent"
    [ "rev-list"; "--objects"; "--missing=print"; "--no-walk"; "--sparse"; "--ignore-missing"
    ; "f8f7c32"; "f8f7c32^1" ]
    (args "commit" ~base_ref:None ~commit:(Some "f8f7c32"));
  Alcotest.(check bool) "an option as a base_ref is refused" true
    (Result.is_error (G.diff_history_args ~base_ref:(Some "--all") ~commit:None))

(* A partial clone holds the checked-out contents and not the earlier ones.
   The listing says which a view lacks, and fetches nothing: the source is
   still there to fetch from, and the second listing still lacks them. *)
let test_a_partial_clone_lacks_earlier_contents () =
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    let module G = W.For_testing_sandbox_git in
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
    Out_channel.with_open_bin (Filename.concat repo "a.ml") (fun oc ->
      output_string oc "let alpha = 2\n");
    git_in repo [ "commit"; "-q"; "--no-verify"; "-am"; "second" ];
    git_in repo [ "config"; "uploadpack.allowFilter"; "true" ];
    let part = Filename.concat root "part" in
    (* The clone checks out the fixture's links; [remove_tree] follows them. *)
    let part_links = List.map (Filename.concat part) [ "link_out"; "link_secret"; "dir_link" ] in
    Fun.protect
      ~finally:(fun () ->
        List.iter (fun link -> try Unix.unlink link with Unix.Unix_error _ -> ()) part_links)
      (fun () ->
        git_in root [ "clone"; "-q"; "--filter=blob:none"; "file://" ^ repo; "part" ];
        let file = S.File { name = "a.ml"; must_exist = true } in
        let commit_of args = String.trim (viewed "a commit" (git_view ~root ~dir:repo args)).git_output in
        let second = commit_of [ "rev-parse"; "HEAD" ] in
        let first = commit_of [ "rev-list"; "--max-parents=0"; "HEAD" ] in
        let lacks what dir args =
          G.history_missing
            (G.git_output_lines (viewed what (git_view ~root ~dir ~pathspec:file args)).git_output)
        in
        let diff_args ?base_ref ?commit () =
          match G.diff_history_args ~base_ref ~commit with
          | Ok args -> args
          | Error detail -> Alcotest.fail detail
        in
        Alcotest.(check bool) "the clone lacks the version blame reads" true
          (lacks "partial blame" part G.blame_history_args);
        Alcotest.(check bool) "and still lacks it: nothing was fetched" true
          (lacks "partial blame again" part G.blame_history_args);
        Alcotest.(check bool) "the clone lacks the parent's version a commit's diff reads" true
          (lacks "partial commit diff" part (diff_args ~commit:second ()));
        Alcotest.(check bool) "the clone holds what a diff against HEAD reads" false
          (lacks "partial HEAD diff" part (diff_args ()));
        Alcotest.(check bool) "the full checkout holds every version" false
          (lacks "full blame" repo G.blame_history_args);
        Alcotest.(check bool) "a root commit's diff passes without a parent" false
          (lacks "full root commit diff" repo (diff_args ~commit:first ()))))

(* A directory reached through a link names where it led, for the routes
   to refuse a secret as they refuse its spelling. *)
let test_a_git_view_names_where_a_link_led () =
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
    let keys = Filename.concat repo "keys" in
    Unix.symlink ".ssh" keys;
    Fun.protect
      ~finally:(fun () -> try Unix.unlink keys with Unix.Unix_error _ -> ())
      (fun () ->
        let answer =
          viewed "log through a link"
            (git_view ~root ~dir:keys ~pathspec:(S.File { name = "id"; must_exist = true }) [ "log"; "-n1" ])
        in
        Alcotest.(check (list string)) "the directory it reached" [ "repo"; ".ssh" ] answer.git_directory;
        Alcotest.(check bool) "which the routes refuse" false
          (W.For_testing_sandbox.sandbox_place_shown answer.git_directory)))

(* --- Write attribution on the endpoint (#57318) --- *)

module A = Masc.Keeper_write_attribution.For_testing

let registered ?(url = "https://github.com/jeong-sik/masc.git") id : Repo_manager_types.repository =
  { id; name = id; url; local_path = "repos/" ^ id; aliases = []; default_branch = "main"
  ; keepers = []; status = Repo_manager_types.Active; auto_sync = false; sync_interval = 0
  ; created_at = 0L; updated_at = 0L }

let masc_slug = "github.com_jeong-sik_masc"

let reason_of = function
  | Ok (addressed : Agent_observation.addressed) ->
    "addressed " ^ Agent_observation.Code_address.path addressed.address
  | Error reason -> Agent_observation.Unattributed.reason_to_string reason

let canned_answer ?(checkout = [ "repo" ]) ?(directory = [ "repo"; "sub" ]) output ~host_dir:_ =
  Ok { S.git_checkout = checkout; git_directory = directory; git_output = output }

let test_endpoint_attribution_from_canned_answers () =
  let resolve ?(repositories = [ registered "masc" ]) ask =
    A.resolve_on_endpoint_with ~ask ~repositories ~host_root:"/pg/k" ~file_path:"/pg/k/repo/sub/b.ml"
  in
  (match resolve (canned_answer "https://github.com/jeong-sik/masc.git\n") with
   | Ok addressed ->
     Alcotest.(check string) "the registered codebase" masc_slug
       (Agent_observation.Code_address.codebase addressed.address);
     Alcotest.(check string) "the path below the checkout" "sub/b.ml"
       (Agent_observation.Code_address.path addressed.address);
     Alcotest.(check (option string)) "the checkout where the playground would hold it"
       (Some "/pg/k/repo") addressed.checkout
   | Error reason ->
     Alcotest.fail ("expected an address: " ^ Agent_observation.Unattributed.reason_to_string reason));
  let check_reason what expected result = Alcotest.(check string) what expected (reason_of result) in
  check_reason "no origin" "origin_missing" (resolve (canned_answer "\n"));
  check_reason "an origin nobody registered" "unregistered_origin"
    (resolve ~repositories:[] (canned_answer "https://github.com/jeong-sik/masc.git\n"));
  check_reason "an origin on the endpoint's own disk" "unregistered_origin"
    (resolve (canned_answer "/masc-work/k/upstream\n"));
  check_reason "a directory outside the checkout it names" "unregistered_path"
    (resolve (canned_answer ~directory:[ "elsewhere" ] "https://github.com/jeong-sik/masc.git\n"));
  check_reason "a Git that ran and failed" "origin_lookup_failed"
    (resolve (fun ~host_dir:_ -> Error (Masc.Keeper_sandbox_tree_read.Refused S.Git_failed)));
  check_reason "no checkout holds the directory" "checkout_unavailable"
    (resolve (fun ~host_dir:_ -> Error (Masc.Keeper_sandbox_tree_read.Refused S.No_repository)));
  check_reason "a lane that cannot answer" "checkout_unavailable"
    (resolve (fun ~host_dir:_ -> Error (Masc.Keeper_sandbox_tree_read.Unreadable "guest stopped")))

(* The endpoint's Git, run as the lane runs it, on a checkout reached
   directly and through a link. *)
let test_endpoint_attribution_on_a_checkout () =
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    let ask ~host_dir =
      S.For_testing.git_with ~run:local_run ~root ~dir:host_dir ~pathspec:S.No_path ~max_bytes:4096
        A.endpoint_origin_args
    in
    let resolve file_path =
      A.resolve_on_endpoint_with ~ask ~repositories:[ registered "masc" ] ~host_root:root ~file_path
    in
    let file = Filename.concat repo "sub/b.ml" in
    Alcotest.(check string) "a checkout without an origin" "origin_missing" (reason_of (resolve file));
    git_in repo [ "remote"; "add"; "origin"; "https://github.com/jeong-sik/masc.git" ];
    Alcotest.(check string) "the file below its checkout" "addressed sub/b.ml" (reason_of (resolve file));
    Alcotest.(check string) "a file reached through a link, where the link led" "addressed sub/b.ml"
      (reason_of (resolve (Filename.concat repo "dir_link/b.ml")));
    Alcotest.(check string) "a directory no checkout holds" "checkout_unavailable"
      (reason_of (resolve (Filename.concat root "plain/x.md"))))

let () =
  Alcotest.run "workspace_routes_keeper"
    [ ( "classify_keeper_query"
      , [ Alcotest.test_case "no param"          `Quick test_no_param
        ; Alcotest.test_case "empty param"       `Quick test_empty_param
        ; Alcotest.test_case "whitespace param"  `Quick test_whitespace_param
        ; Alcotest.test_case "keeper unknown"    `Quick test_keeper_unknown
        ; Alcotest.test_case "playground exists" `Quick test_playground_resolved
        ; Alcotest.test_case "playground missing" `Quick test_playground_missing
        ; Alcotest.test_case "name trimmed"      `Quick test_keeper_name_trimmed
        ] )
    ; ( "source_header"
      , [ Alcotest.test_case "project"           `Quick test_header_project
        ; Alcotest.test_case "repository"        `Quick test_header_repository
        ; Alcotest.test_case "repository missing" `Quick test_header_repository_missing
        ; Alcotest.test_case "repository unknown" `Quick test_header_repository_unknown
        ; Alcotest.test_case "playground"        `Quick test_header_playground
        ; Alcotest.test_case "playground missing" `Quick test_header_playground_missing
        ; Alcotest.test_case "keeper unknown"    `Quick test_header_keeper_unknown
        ] )
    ; ( "classify_workspace_query"
      , [ Alcotest.test_case "repository takes precedence" `Quick test_repository_param_takes_precedence
        ; Alcotest.test_case "repository param trimmed" `Quick test_repository_param_trimmed
        ; Alcotest.test_case "repository missing" `Quick test_repository_missing_falls_back_to_project
        ; Alcotest.test_case "repository unknown" `Quick test_repository_unknown_falls_back_to_project
        ; Alcotest.test_case "blank repo falls through to keeper" `Quick test_workspace_blank_repo_param_uses_keeper
        ] )
    ; ( "rel_under"
      , [ Alcotest.test_case "normal nested"     `Quick test_rel_under_normal
        ; Alcotest.test_case "root base"         `Quick test_rel_under_root_base
        ; Alcotest.test_case "trailing slash"    `Quick test_rel_under_trailing_slash
        ; Alcotest.test_case "safe equals base"  `Quick test_rel_under_equal
        ] )
    ; ( "scan_dir"
      , [ Alcotest.test_case "respects max node cap" `Quick test_scan_dir_respects_max_nodes
        ; Alcotest.test_case "attaches file diff badges" `Quick test_scan_dir_attaches_file_diff_badges
        ; Alcotest.test_case "limit default" `Quick test_tree_node_limit_default
        ; Alcotest.test_case "limit invalid falls back" `Quick test_tree_node_limit_invalid_falls_back
        ; Alcotest.test_case "limit clamps low" `Quick test_tree_node_limit_clamps_low
        ; Alcotest.test_case "limit clamps high" `Quick test_tree_node_limit_clamps_high
        ; Alcotest.test_case "limit accepts valid" `Quick test_tree_node_limit_accepts_valid
        ; Alcotest.test_case "limit overflow clamps to max" `Quick test_tree_node_limit_overflow_clamps_to_max
        ; Alcotest.test_case "limit overflow with underscores clamps to max" `Quick test_tree_node_limit_overflow_with_underscores
        ; Alcotest.test_case "limit negative overflow clamps to 1" `Quick test_tree_node_limit_negative_overflow_clamps_low
        ; Alcotest.test_case "limit non-numeric falls back to default" `Quick test_tree_node_limit_non_numeric_still_default
        ; Alcotest.test_case "limit lone underscore is junk" `Quick test_tree_node_limit_lone_underscore_is_junk
        ; Alcotest.test_case "limit trailing underscore is junk" `Quick test_tree_node_limit_trailing_underscore_is_junk
        ; Alcotest.test_case "limit leading underscore is junk" `Quick test_tree_node_limit_leading_underscore_is_junk
        ; Alcotest.test_case "limit double underscore is junk" `Quick test_tree_node_limit_double_underscore_is_junk
        ; Alcotest.test_case "limit signed lone underscore is junk" `Quick test_tree_node_limit_signed_lone_underscore_is_junk
        ; Alcotest.test_case "failure observer increments metric" `Quick
            test_workspace_failure_observer_increments_metric
        ; Alcotest.test_case "failure observer counts when warn suppressed" `Quick
            test_workspace_failure_observer_counts_when_warn_suppressed
        ; Alcotest.test_case "log sanitizer bounds controlled text" `Quick
            test_workspace_log_value_sanitizer_bounds_controlled_text
        ; Alcotest.test_case "failure observer bounds site label" `Quick
            test_workspace_failure_observer_bounds_site_label
        ; Alcotest.test_case "failure observer re-raises cancel" `Quick
            test_workspace_failure_observer_reraises_cancelled
        ] )
    ; ( "git_numstat"
      , [ Alcotest.test_case "added and deleted" `Quick
            test_parse_git_numstat_line_added_deleted
        ; Alcotest.test_case "deleted only" `Quick
            test_parse_git_numstat_line_deleted_only
        ; Alcotest.test_case "binary" `Quick test_parse_git_numstat_line_binary
        ; Alcotest.test_case "zero change ignored" `Quick
            test_parse_git_numstat_line_zero_change_is_ignored
        ] )
    ; ( "blame_porcelain"
      , [ Alcotest.test_case "header with group count" `Quick
            test_blame_header_with_count
        ; Alcotest.test_case "header without group count" `Quick
            test_blame_header_without_count
        ; Alcotest.test_case "rejects non-header lines" `Quick
            test_blame_header_rejects_non_headers
        ; Alcotest.test_case "attributes lines via sha table" `Quick
            test_blame_porcelain_sha_join
        ; Alcotest.test_case "repeated sha inherits its own metadata" `Quick
            test_blame_porcelain_repeated_sha
        ; Alcotest.test_case "omits incomplete metadata" `Quick
            test_blame_porcelain_omits_incomplete_metadata
        ; Alcotest.test_case "groups adjacent same-author lines" `Quick
            test_blame_group_adjacent
        ] )
    ; ( "host git"
      , [ Alcotest.test_case "git does not run over a Keeper tree" `Quick
            test_git_does_not_run_over_a_keeper_tree
        ] )
    ; ( "valid_git_ref"
      , [ Alcotest.test_case "main"              `Quick test_valid_ref_main
        ; Alcotest.test_case "40-char SHA"       `Quick test_valid_ref_sha
        ; Alcotest.test_case "origin/main"       `Quick test_valid_ref_path_form
        ; Alcotest.test_case "HEAD^"             `Quick test_valid_ref_caret
        ; Alcotest.test_case "feature+v2"        `Quick test_valid_ref_plus
        ; Alcotest.test_case "@{upstream}"       `Quick test_valid_ref_upstream_brace
        ; Alcotest.test_case "HEAD@{1}"          `Quick test_valid_ref_reflog_brace
        ; Alcotest.test_case "rejects -L1,9999"  `Quick test_valid_ref_rejects_leading_dash
        ; Alcotest.test_case "rejects empty"     `Quick test_valid_ref_rejects_empty
        ; Alcotest.test_case "rejects whitespace" `Quick test_valid_ref_rejects_whitespace
        ; Alcotest.test_case "rejects semicolon" `Quick test_valid_ref_rejects_semicolon
        ; Alcotest.test_case "rejects newline"   `Quick test_valid_ref_rejects_newline
        ; Alcotest.test_case "rejects oversize"  `Quick test_valid_ref_rejects_oversize
        ] )
    ; ( "sandbox_tree"
      , [ Alcotest.test_case "keeper resolves to its sandbox" `Quick test_sandbox_resolved
        ; Alcotest.test_case "sandbox header" `Quick test_header_sandbox
        ; Alcotest.test_case "nodes hide and order like the host tree" `Quick
            test_sandbox_nodes_hide_and_order
        ; Alcotest.test_case "a place naming a secret is not shown" `Quick test_sandbox_place_shown
        ; Alcotest.test_case "components under the root" `Quick test_components_under
        ; Alcotest.test_case "listing reads one level" `Quick test_listing_reads_one_level
        ; Alcotest.test_case "listing refusals" `Quick test_listing_refusals
        ; Alcotest.test_case "listing bound truncates" `Quick test_listing_bound_truncates
        ; Alcotest.test_case "parse rejects malformed output" `Quick
            test_listing_parse_rejects_malformed
        ; Alcotest.test_case "file read names the opened file" `Quick
            test_read_prefix_names_the_opened_file
        ] )
    ; ( "sandbox_git"
      , [ Alcotest.test_case "vetting keeps what the host keeps" `Quick
            test_sandbox_vetted_keeps_what_the_host_keeps
        ; Alcotest.test_case "vetting does not ask the host" `Quick
            test_sandbox_vetted_does_not_ask_the_host
        ; Alcotest.test_case "batches" `Quick test_parse_batches
        ; Alcotest.test_case "the bound decides before the exit" `Quick
            test_the_bound_decides_before_the_exit
        ; Alcotest.test_case "the search flow keeps only vetted rows" `Quick
            test_search_flow_keeps_only_vetted_rows
        ; Alcotest.test_case "the files script lists and checks" `Quick
            test_files_script_lists_and_checks
        ; Alcotest.test_case "the search answers without secrets" `Quick
            test_search_answers_without_secrets
        ; Alcotest.test_case "repository configuration does not reach out" `Quick
            test_repository_configuration_does_not_reach_out
        ; Alcotest.test_case "the scripts refuse" `Quick test_search_scripts_refuse
        ; Alcotest.test_case "a directory link out is not shown" `Quick
            test_a_directory_link_out_is_not_shown
        ; Alcotest.test_case "a worktree gitfile is read" `Quick test_a_worktree_gitfile_is_read
        ] )
    ; ( "endpoint_write_attribution"
      , [ Alcotest.test_case "canned answers" `Quick test_endpoint_attribution_from_canned_answers
        ; Alcotest.test_case "on a checkout" `Quick test_endpoint_attribution_on_a_checkout
        ] )
    ; ( "sandbox_git_views"
      , [ Alcotest.test_case "the script's operands" `Quick test_git_question_argv
        ; Alcotest.test_case "the bound and the refusals" `Quick test_git_question_bound_and_refusals
        ; Alcotest.test_case "the places it names" `Quick test_git_question_names_the_places
        ; Alcotest.test_case "branches, worktrees, log, blame and diff on a checkout" `Quick
            test_git_views_on_a_checkout
        ; Alcotest.test_case "a view names where a link led" `Quick
            test_a_git_view_names_where_a_link_led
        ; Alcotest.test_case "the history listing's arguments and missing lines" `Quick
            test_history_arguments_and_missing_lines
        ; Alcotest.test_case "a partial clone lacks earlier contents" `Quick
            test_a_partial_clone_lacks_earlier_contents
        ] )
    ]
