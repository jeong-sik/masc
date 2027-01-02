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
let lookup_repo_for known name = if name = known then Some (Ok repository_root) else None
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

(* ─── host_level (one level of a host directory) ─────────────────── *)

let with_temp_dir name f =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-workspace-routes-%d-%s" (Unix.getpid ()) name)
  in
  Fs_compat.remove_tree dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)

let touch path =
  let oc = open_out path in
  close_out oc

let json_field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None

let test_host_level_respects_max_nodes () =
  with_temp_dir "wide-tree" (fun dir ->
    for i = 1 to 80 do
      touch (Filename.concat dir (Printf.sprintf "file-%03d.txt" i))
    done;
    let nodes = W.host_level ~base:dir ~depth:0 ~max_nodes:25 dir in
    Alcotest.(check int) "node cap" 25 (List.length nodes))

let check_tree_node_limit what expected raw =
  Alcotest.(check (result int string)) what expected (W.tree_node_limit_of_query raw)

let test_tree_node_limit_default () = check_tree_node_limit "default" (Ok 750) None
let test_tree_node_limit_clamps_low () = check_tree_node_limit "low" (Ok 1) (Some "0")
let test_tree_node_limit_clamps_high () = check_tree_node_limit "high" (Ok 2000) (Some "9000")
let test_tree_node_limit_accepts_valid () = check_tree_node_limit "valid" (Ok 42) (Some "42")

(* An unreadable limit read as the default gave a client that asked for more
   nodes fewer of them, and did not say so. *)
let test_tree_node_limit_refuses_an_unreadable_one () =
  List.iter
    (fun raw ->
       Alcotest.(check bool) raw true (Result.is_error (W.tree_node_limit_of_query (Some raw))))
    [ "bad"; "9000abc"; "_"; "1_"; "_1"; "1__2"; "+_"; "99999999999999999999" ]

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

module B = Server_git_blame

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

let blame_spans lines =
  match B.response ~file_path:"file.txt" lines with
  | Error reason -> Alcotest.fail reason
  | Ok body -> Yojson.Safe.Util.to_list body

let test_blame_porcelain_sha_join () =
  let open Yojson.Safe.Util in
  let spans = blame_spans porcelain_fixture in
  let ranges =
    List.map (fun row ->
        (member "line_start" row |> to_int, member "line_end" row |> to_int,
         member "author" row |> to_string)) spans in
  Alcotest.(check (list (triple int int string))) "repeated headers refer to the right commit"
    [ 1, 2, "Alice"; 3, 3, "Bob"; 4, 4, "Alice" ] ranges;
  Alcotest.(check (list int)) "each commit keeps its time"
    [ 1_700_000_100_000; 1_700_000_200_000; 1_700_000_100_000 ]
    (List.map (fun row -> member "timestamp_ms" row |> to_int) spans)

let test_blame_refuses_incomplete_groups () =
  let first = [ sha_a ^ " 1 1 1"; "author Alice"; "author-time 1"; "\tfirst" ] in
  let detail = [ "author Bob"; "author-time 2"; "\tsecond" ] in
  let head = sha_b ^ " 2 2 1" in
  let refuses lines =
    Alcotest.(check bool) "no successful subsequence of a broken blame" true
      (Result.is_error (B.response ~file_path:"a.txt" lines)) in
  List.iter (fun group -> refuses (first @ group))
    [ [ head; "author Bob"; "\tsecond" ]
    ; [ head; "author-time 2"; "\tsecond" ]
    ; [ head; "author Bob"; "author-time 2" ]
    ; [ head; "author Bob"; "author Eve"; "author-time 2"; "\tsecond" ]
    ; [ head; "author Bob"; "author-time " ^ string_of_int max_int; "\tsecond" ]
    ; [ sha_a ^ " 2 2 1"; "author Eve"; "author-time 2"; "\tsecond" ]
    ; (sha_b ^ " 2 2 2") :: detail
    ; (sha_b ^ " 2 2 2") :: (detail @ [ sha_a ^ " 3 3"; "\tthird" ])
    ; (sha_b ^ " 2 2 2") :: (detail @ [ sha_b ^ " 3 4"; "\tthird" ])
    ; (sha_b ^ " 2 1 1") :: detail
    ; (sha_b ^ " 2 3 1") :: detail
    ; (sha_b ^ " 2 2 0") :: detail
    ; (sha_b ^ " 2 2 bogus") :: detail
    ; (sha_b ^ " 0 2 1") :: detail
    ; [ "author Alice" ]; [ "author-time 1700000100" ]; [ "\tline content 12 34" ]
    ; [ "filename file.txt" ]; [ String.sub sha_a 0 39 ^ " 1 2 1" ]
    ; [ sha_a ^ " 1 zero" ]; [ sha_a ]; [ sha_a ^ " 2 2"; "\tbare header" ]
    ];
  refuses [ sha_b ^ " 1 1 1"; "\tno earlier metadata" ]

let test_blame_distinct_commits_and_worktree () =
  let open Yojson.Safe.Util in
  let group name line time =
    [ Printf.sprintf "%s 1 %d 1" name line; "author Alice"; "author-time " ^ time; "\t" ] in
  let spans =
    blame_spans (group sha_a 1 "100" @ group sha_b 2 "100" @ group (String.make 40 '0') 3 "110")
  in
  match spans with
  | [ a; b; local ] ->
    Alcotest.(check string) "first" sha_a (member "hash" a |> to_string);
    Alcotest.(check string) "second" sha_b (member "hash" b |> to_string);
    Alcotest.(check string) "no commit" "uncommitted" (member "kind" local |> to_string);
    List.iter (fun key ->
        Alcotest.(check bool) "a worktree line has no commit metadata" false
          (List.mem_assoc key (to_assoc local))) [ "hash"; "timestamp_ms"; "author"; "keeper_id" ];
    let longer = String.make 64 'b' in
    let long = blame_spans (group longer 1 "0") in
    Alcotest.(check (list string)) "full 64-digit object name" [longer]
      (List.map (fun row -> member "hash" row |> to_string) long)
  | _ -> Alcotest.fail "a commit boundary disappeared"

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
      List.iter (fun dir -> Unix.mkdir (Filename.concat root dir) 0o700) [ "sub"; ".ssh"; ".git" ];
      List.iter (fun file -> touch (Filename.concat root file))
        [ "a.txt"; ".hidden"; "new\nline"; "sub/x.ml"; ".ssh/id"; ".git/config" ];
      Unix.symlink outside (Filename.concat root "escape");
      Unix.symlink "sub" (Filename.concat root "linkdir");
      Unix.symlink ".ssh" (Filename.concat root "keys");
      Unix.symlink ".git/config" (Filename.concat root "gitconf");
      f ~root))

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
  | Error (Masc.Keeper_sandbox_tree_read.(Not_running detail | Unreadable detail)) ->
    Alcotest.fail (what ^ ": unreadable, not refused: " ^ detail)

let unreadable what = function
  | Error (Masc.Keeper_sandbox_tree_read.Unreadable _) -> ()
  | Ok _ | Error (Masc.Keeper_sandbox_tree_read.(Refused _ | Not_running _)) ->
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
        git_in repo [ "init"; "-q" ];
        Unix.symlink (Filename.concat outside "secret") (Filename.concat repo "link_out");
        Unix.symlink ".git/config" (Filename.concat repo "link_secret");
        Unix.symlink "sub" (Filename.concat repo "dir_link");
        git_in repo [ "add"; "-A" ];
        save "untracked.txt" "alpha untracked\n";
        save "ignored.log" "alpha ignored\n";
        f ~root ~repo ~outside))

let catalog_paths ~root dir =
  match S.For_testing.files_with ~run:local_run ~root ~dir ~max_bytes:65536 with
  | Error (Masc.Keeper_sandbox_tree_read.Refused refusal) ->
    Alcotest.fail ("refused: " ^ S.refusal_to_string refusal)
  | Error (Masc.Keeper_sandbox_tree_read.(Not_running detail | Unreadable detail)) ->
    Alcotest.fail detail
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
  | Error (Masc.Keeper_sandbox_tree_read.(Not_running detail | Unreadable detail)) ->
    Alcotest.fail detail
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
    let catalog, shown = catalog_paths ~root (Filename.concat worktree "sub") in
    Alcotest.(check (list string)) "the worktree is the checkout" [ "wt-1" ] catalog.checkout;
    Alcotest.(check bool) "its files are listed" true (List.mem "wt-1/a.ml" shown);
    Alcotest.(check (list string)) "and searched" [ "wt-1/sub/b.ml" ]
      (List.map fst (search_rows ~root (Filename.concat worktree "sub") "alpha")))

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
  | Error (Masc.Keeper_sandbox_tree_read.(Not_running detail | Unreadable detail)) ->
    Alcotest.fail (what ^ ": " ^ detail)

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
           (Server_git_log.args ~limit:5))
    in
    (match Server_git_log.response (W.For_testing_sandbox_git.git_output_lines log.git_output) with
     | Error detail -> Alcotest.fail detail
     | Ok body ->
       Alcotest.(check int) "the file's one commit" 1
         Yojson.Safe.Util.(member "commits" body |> to_list |> List.length));
    let blame = viewed "blame" (git_view ~root ~dir:sub ~pathspec:file B.args) in
    Alcotest.(check string) "the path below the checkout" "sub/b.ml"
      (W.For_testing_sandbox_git.sandbox_git_rel blame "b.ml");
    Alcotest.(check int) "its one line attributed" 1
      (List.length (blame_spans (W.For_testing_sandbox_git.git_output_lines blame.git_output)));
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

(* Git's log exits 128 before the first commit and where the branch's ref
   holds no commit name. The second is not an empty history. *)
let test_no_commit_yet_is_told_from_a_broken_ref () =
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    let log () =
      git_view ~root ~dir:repo ~pathspec:(S.File { name = "a.ml"; must_exist = true })
        [ "log"; "-n5"; "--pretty=format:%h" ]
    in
    let no_commit_yet what =
      let answer = viewed what (git_view ~root ~dir:repo Repo_git.no_commit_yet_args) in
      match Repo_git.no_commit_yet_of_porcelain_v2_z answer.git_output with
      | Ok answer -> answer
      | Error detail -> Alcotest.fail (what ^ ": " ^ detail)
    in
    failed_with "the log before the first commit" S.Git_failed (log ());
    Alcotest.(check bool) "before the first commit" true (no_commit_yet "before the first commit");
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
    ignore (viewed "the log after it" (log ()));
    Alcotest.(check bool) "after it" false (no_commit_yet "after it");
    let head =
      In_channel.with_open_bin (Filename.concat repo ".git/HEAD") In_channel.input_all
      |> String.trim
    in
    let ref_name =
      match String.split_on_char ' ' head with
      | [ "ref:"; name ] -> name
      | _ -> Alcotest.fail ("HEAD names no branch: " ^ head)
    in
    Out_channel.with_open_bin (Filename.concat repo (Filename.concat ".git" ref_name)) (fun oc ->
      output_string oc "not a commit\n");
    failed_with "the log of a broken ref" S.Git_failed (log ());
    Alcotest.(check bool) "with a broken ref" false (no_commit_yet "with a broken ref"))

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
    [ "rev-list"; "--objects"; "--missing=print"; "--no-walk"; "--sparse"; "HEAD^{commit}" ]
    (args "default" ~base_ref:None ~commit:None);
  Alcotest.(check (list string)) "a commit's diff lists it and its first parent"
    [ "rev-list"; "--objects"; "--missing=print"; "--no-walk"; "--sparse"; "--ignore-missing"
    ; "f8f7c32^{commit}"; "f8f7c32^1" ]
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
      (lacks "full root commit diff" repo (diff_args ~commit:first ())))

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

(* --- Where a Keeper works and what it changed there --- *)

let whole ~root ~dir args = git_view ~root ~dir args

let json_exn what = function
  | Ok json -> json
  | Error detail -> Alcotest.fail (what ^ ": " ^ detail)

let changes_in ?(default_branch_at = fun _ -> None) ~root dir =
  Eio_main.run (fun _ ->
    W.For_testing_sandbox_git.work_changes ~base:root ~default_branch_at ~ask:(whole ~root ~dir))
  |> json_exn dir

(* The [(path, change)] rows of a list of changes. *)
let changed list =
  Yojson.Safe.Util.(
    member "files" list |> to_list
    |> List.map (fun row -> member "path" row |> to_string, member "change" row |> to_string))
  |> List.sort compare

let rows = Alcotest.(list (pair string string))

(* What a clone of a repository records of its default branch. *)
let record_default_branch repo =
  git_in repo [ "update-ref"; "refs/remotes/origin/main"; "HEAD" ];
  git_in repo [ "symbolic-ref"; "refs/remotes/origin/HEAD"; "refs/remotes/origin/main" ]

let write path text = Out_channel.with_open_bin path (fun oc -> output_string oc text)

(* Whoever changed the files, and however, Git has them all: a folder of new
   files by file, a file deleted, one the branch committed. *)
let test_changes_since_the_branch_parted () =
  let module J = Yojson.Safe.Util in
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    Alcotest.(check (option string)) "before the first commit, a file is all new" (Some "new")
      (List.assoc_opt "repo/a.ml" (changed (J.member "uncommitted" (changes_in ~root repo))));
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
    let committed () = J.member "committed" (changes_in ~root repo) in
    let kind json = J.(member "kind" json |> to_string) in
    Alcotest.(check string) "no default branch recorded" "since_unknown" (kind (committed ()));
    record_default_branch repo;
    git_in repo [ "checkout"; "-q"; "-b"; "work" ];
    write (Filename.concat repo "a.ml") "let alpha = 2\n";
    write (Filename.concat repo ".env") "SECRET=beta\n";
    Unix.mkdir (Filename.concat repo "lib") 0o700;
    write (Filename.concat repo "lib/c.ml") "let gamma = 3\n";
    git_in repo [ "add"; "a.ml"; ".env"; "lib/c.ml" ];
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "second" ];
    git_in repo [ "rm"; "-q"; "-r"; "sub" ];
    git_in repo [ "init"; "-q"; "inner" ];
    write (Filename.concat repo "lib/c.ml") "let gamma = 4\n";
    Unix.mkdir (Filename.concat repo "fresh") 0o700;
    write (Filename.concat repo "fresh/d e.ml") "let delta = 4\n";
    (* Deleted and written again, for Git "deleted" and "added" at once. *)
    git_in repo [ "rm"; "-q"; "a.ml" ];
    write (Filename.concat repo "a.ml") "let alpha = 3\n";
    git_in repo [ "add"; "-N"; "a.ml" ];
    let passing = Filename.concat repo "passing.ml" in
    write passing "";
    git_in repo [ "add"; "passing.ml" ];
    Unix.unlink passing;
    let link = Filename.concat repo "link_out" in
    Unix.unlink link;
    write link "a file now\n";
    write (Filename.concat repo "\xff.ml") "";
    let answer = changes_in ~root repo in
    let uncommitted = J.member "uncommitted" answer in
    Alcotest.(check string) "the checkout" "repo" J.(member "root" answer |> to_string);
    Alcotest.check rows "not committed"
      [ "repo/a.ml", "modified"; "repo/fresh/d e.ml", "new"; "repo/inner", "repository"
      ; "repo/lib/c.ml", "modified"; "repo/link_out", "type_changed"; "repo/sub/b.ml", "deleted"
      ; "repo/untracked.txt", "new" ]
      (changed uncommitted);
    Alcotest.(check int) "a name JSON cannot carry is counted" 1
      J.(member "withheld" uncommitted |> to_int);
    let since = J.member "committed" answer in
    Alcotest.(check string) "the branch it parted from" "origin/main"
      J.(member "default_branch" since |> to_string);
    let changes = J.member "changes" since in
    Alcotest.check rows "committed since" [ "repo/a.ml", "modified"; "repo/lib/c.ml", "added" ]
      (changed changes);
    Alcotest.(check (pair int int)) "a secret's name is counted apart" (2, 1)
      J.(member "total" changes |> to_int, member "withheld" changes |> to_int);
    (* The commit it names is the other side of a comparison. *)
    let fork = J.(member "fork" since |> to_string) in
    let compared =
      viewed "the file since then"
        (git_view ~root ~dir:repo ~pathspec:(S.File { name = "lib/c.ml"; must_exist = false })
           [ "diff"; fork ])
    in
    Alcotest.(check bool) "from the fork to the file as it is" true
      (contains "+let gamma = 4" compared.git_output);
    git_in repo [ "checkout"; "-q"; "-f"; "--orphan"; "alone" ];
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "alone" ];
    Alcotest.(check string) "a branch that shares no commit" "nothing_shared" (kind (committed ())))

(* Git reaches an old commit of both the short way round a merge, and does not
   say that the later one lies behind history it does not have. *)
let test_a_shallow_checkout_answers_what_it_can_prove () =
  let module J = Yojson.Safe.Util in
  with_git_fixture (fun ~root ~repo:upstream ~outside:_ ->
    let commit name =
      write (Filename.concat upstream name) name;
      git_in upstream [ "add"; name ];
      git_in upstream [ "commit"; "-q"; "--no-verify"; "-m"; name ]
    in
    let on_a_branch name =
      git_in upstream [ "checkout"; "-q"; "-b"; name ];
      commit (name ^ ".ml");
      git_in upstream [ "checkout"; "-q"; "main" ]
    in
    git_in upstream [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
    git_in upstream [ "branch"; "-M"; "main" ];
    commit "second.ml";
    commit "third.ml";
    on_a_branch "side";
    commit "landed.ml";
    on_a_branch "work";
    commit "later.ml";
    commit "latest.ml";
    git_in upstream [ "merge"; "-q"; "--no-ff"; "--no-verify"; "-m"; "merge"; "side" ];
    let shallow = Filename.concat root "shallow" in
    git_in root [ "init"; "-q"; shallow ];
    git_in shallow [ "remote"; "add"; "origin"; "file://" ^ upstream ];
    let committed_at_depth depth =
      git_in shallow
        [ "fetch"; "-q"; "--depth"; string_of_int depth; "origin"; "main:refs/remotes/origin/main"
        ; "work:refs/remotes/origin/work" ];
      git_in shallow [ "symbolic-ref"; "refs/remotes/origin/HEAD"; "refs/remotes/origin/main" ];
      git_in shallow [ "checkout"; "-q"; "--detach"; "origin/work" ];
      Alcotest.(check string) "still without the whole history" "true"
        (String.trim
           (viewed "shallow" (git_view ~root ~dir:shallow [ "rev-parse"; "--is-shallow-repository" ]))
             .git_output);
      J.member "committed" (changes_in ~root shallow)
    in
    let kind json = J.(member "kind" json |> to_string) in
    Alcotest.(check string) "no commit of both" "fork_not_fetched" (kind (committed_at_depth 1));
    Alcotest.(check string) "one of both, and history missing after it" "fork_not_fetched"
      (kind (committed_at_depth 3));
    Alcotest.check rows "all history since the fork, and only this branch's file"
      [ "shallow/work.ml", "added" ]
      (changed (J.member "changes" (committed_at_depth 4))))

let work_folders ?(asked = fun _ -> ()) ?(last_worked = fun _ -> Ok Set_util.StringMap.empty) ~root
    checkouts =
  Eio_main.run (fun _ ->
    W.For_testing_sandbox_git.work_folders ~checkouts ~last_worked ~ask:(fun ~folder_path ->
      asked folder_path;
      whole ~root ~dir:(Filename.concat root folder_path)))

(* A worktree usually lies inside its clone, where the scan for clones does
   not look. *)
let test_work_folders_are_the_clone_and_its_worktrees () =
  let module J = Yojson.Safe.Util in
  with_git_fixture (fun ~root ~repo ~outside ->
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
    git_in repo [ "branch"; "-M"; "main" ];
    let add args = git_in repo ([ "worktree"; "add"; "-q" ] @ args) in
    add [ "-b"; "feat/x"; Filename.concat repo ".worktrees/x" ];
    add [ "--detach"; Filename.concat root "beside" ];
    add [ "--detach"; Filename.concat outside "elsewhere" ];
    let gone = Filename.concat root "gone" in
    add [ "--detach"; gone ];
    Fs_compat.remove_tree gone;
    let folders () =
      let answer = work_folders ~root [ "repo", 0, None ] in
      ( J.(member "folders" answer |> to_list)
        |> List.map (fun folder ->
          J.( member "path" folder |> to_string
            , member "state" folder |> to_string
            , member "branch" folder |> to_string_option ))
      , J.(member "complete" answer |> to_bool) )
    in
    let place = Alcotest.(pair (list (triple string string (option string))) bool) in
    Alcotest.check place "each with what it has checked out; none outside or gone"
      ( [ "repo", "branch", Some "main"
        ; "beside", "detached", None
        ; "repo/.worktrees/x", "branch", Some "feat/x" ]
      , true )
      (folders ());
    write (Filename.concat repo ".git/HEAD") "";
    Alcotest.check place "a clone Git cannot read is a folder, and may have others"
      ([ "repo", "unread", None ], false)
      (folders ()))

let test_work_folders_ask_git_once_for_a_repository () =
  let module J = Yojson.Safe.Util in
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
    git_in repo [ "branch"; "-M"; "main" ];
    let at place = Filename.concat root place in
    let add_worktree ~clone ~branch place =
      git_in (at clone) [ "worktree"; "add"; "-q"; "-b"; branch; at place ]
    in
    add_worktree ~clone:"repo" ~branch:"beside" "beside";
    (* [repo] was not told that its worktree is gone, and goes on listing it
       where another clone's worktree now stands. The scan does not find that
       clone, which lies inside [repo]. *)
    add_worktree ~clone:"repo" ~branch:"old" "retaken";
    Fs_compat.remove_tree (at "retaken");
    git_in root [ "clone"; "-q"; repo; at "repo/inner" ];
    add_worktree ~clone:"repo/inner" ~branch:"new" "retaken";
    (* Git lists a worktree that was moved by hand where it used to be. *)
    add_worktree ~clone:"repo" ~branch:"moved" "before";
    Unix.rename (at "before") (at "moved");
    let found checkouts =
      let asked = ref [] in
      let folders =
        work_folders ~root ~asked:(fun folder_path -> asked := folder_path :: !asked) checkouts
        |> J.member "folders" |> J.to_list
        |> List.map (fun folder ->
          J.(member "path" folder |> to_string, member "branch" folder |> to_string_option))
        |> List.sort compare
      in
      folders, List.sort String.compare !asked
    in
    let folders_and_asked = Alcotest.(pair (list (pair string (option string))) (list string)) in
    Alcotest.check folders_and_asked "each as its own repository has it, from one checkout of it"
      ( [ "beside", Some "beside"; "moved", None; "repo", Some "main"; "repo/inner", Some "main"
        ; "retaken", Some "new" ]
      , [ "beside"; "retaken" ] )
      (found [ "beside", 0, None; "moved", 0, None; "repo", 0, None; "retaken", 1, None ]);
    Alcotest.check folders_and_asked "the next checkout answers for one that went after the scan"
      ( [ "beside", Some "beside"; "gone", None; "repo", Some "main"; "repo/inner", Some "main"
        ; "retaken", Some "new" ]
      , [ "gone"; "repo"; "retaken" ] )
      (found [ "gone", 0, None; "repo", 0, None; "beside", 0, None; "retaken", 1, None ]);
    (* A clone without worktrees now stands there, still listed by [repo]. *)
    Fs_compat.remove_tree (at "retaken");
    Fs_compat.remove_tree (at "repo/inner");
    git_in root [ "clone"; "-q"; repo; at "retaken" ];
    Alcotest.check folders_and_asked "a clone that says what it has is not asked"
      ( [ "beside", Some "beside"; "moved", None; "repo", Some "main"; "retaken", Some "main" ]
      , [ "beside" ] )
      (found
         [ "beside", 1, None; "moved", 1, None; "repo", 1, None
         ; "retaken", 0, Some (Repo_git.Worktree_branch "main") ]))

let test_work_folders_are_the_latest_worked_in_first () =
  let module J = Yojson.Safe.Util in
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
    let add place = git_in repo [ "worktree"; "add"; "-q"; "--detach"; place ] in
    add (Filename.concat repo ".worktrees/x");
    add (Filename.concat root "beside");
    write (Filename.concat root "beside/.git") "gitdir: ../repo/.git/worktrees/beside\n";
    let index_of git_directory = Filename.concat repo (Filename.concat git_directory "index") in
    let worked_at seconds git_directory = Unix.utimes (index_of git_directory) seconds seconds in
    worked_at 100. ".git";
    worked_at 200. ".git/worktrees/beside";
    worked_at 300. ".git/worktrees/x";
    let folders last_worked =
      work_folders ~root ~last_worked [ "repo", 0, None ]
      |> J.member "folders" |> J.to_list
      |> List.map (fun folder ->
        J.(member "path" folder |> to_string, member "worked_at_ms" folder |> to_int_option))
    in
    let read = S.For_testing.last_worked_with ~run:local_run ~root in
    let places = Alcotest.(list (pair string (option int))) in
    Alcotest.check places "a clone, and worktrees that name their Git directory either way"
      [ "repo/.worktrees/x", Some 300_000; "beside", Some 200_000; "repo", Some 100_000 ]
      (folders read);
    let without_beside =
      [ "repo/.worktrees/x", Some 300_000; "repo", Some 100_000; "beside", None ]
    in
    (* The loop has seen the index when the [stat] fails, and it is gone after. *)
    let reads = ref 0 in
    let removed_during_the_first_read =
      S.For_testing.last_worked_with ~root ~run:(fun argv ->
        incr reads;
        match argv with
        | "sh" :: "-c" :: script :: rest when !reads = 1 ->
          let answer = local_run ("sh" :: "-c" :: ("stat() { return 1; }\n" ^ script) :: rest) in
          Sys.remove (index_of ".git/worktrees/beside");
          answer
        | argv -> local_run argv)
    in
    Alcotest.check places "a checkout removed during the read costs the others nothing"
      without_beside (folders removed_during_the_first_read);
    Alcotest.(check int) "its group is asked about once more" 2 !reads;
    Alcotest.check places "one without a time is last, and the others keep their own"
      without_beside (folders read);
    Alcotest.check places "without the times they stay as Git lists them"
      [ "repo", None; "beside", None; "repo/.worktrees/x", None ]
      (folders (fun _ -> Error (Masc.Keeper_sandbox_tree_read.Unreadable "the read timed out"))))

(* A file deleted with its folder keeps its history and its last contents. *)
let test_a_file_view_outlives_its_folder () =
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
    Fs_compat.remove_tree (Filename.concat repo "sub");
    let view ?(must_exist = false) path args =
      W.For_testing_sandbox_git.file_view ~base:root ~path ~must_exist
        ~ask:(fun ~host_dir ~pathspec -> git_view ~root ~dir:host_dir ~pathspec args)
    in
    let log = [ "log"; "--pretty=format:%s" ] in
    Alcotest.(check (result (pair (list string) string) string)) "its commit, by its own path"
      (Ok ([ "first" ], "sub/b.ml")) (view "repo/sub/b.ml" log);
    (match view "repo/sub/b.ml" [ "diff"; "HEAD" ] with
     | Ok (lines, _) ->
       Alcotest.(check bool) "what it held" true (List.mem "-let beta = alpha" lines)
     | Error detail -> Alcotest.fail detail);
    Alcotest.(check bool) "a file that must be there is missing" true
      (Result.is_error (view ~must_exist:true "repo/sub/b.ml" log));
    Alcotest.(check bool) "a folder no repository above knows of is missing" true
      (Result.is_error (view "repo/never/was.ml" log)))

(* --- Write attribution on the endpoint (#57318) --- *)

module A = Masc.Keeper_write_attribution.For_testing

let registered ?(url = "https://github.com/jeong-sik/masc.git") id : Repo_manager_types.repository =
  { id; name = id; url = Result.get_ok (Repo_manager_types.Git_url.of_string url)
  ; local_path = "repos/" ^ id; aliases = []; default_branch = None
  ; keepers = []; status = Repo_manager_types.Active; auto_sync = false
  ; sync_interval = Repo_manager_types.Sync_interval.zero
  ; created_at = 0L; updated_at = 0L }

let catalog repositories = { Repo_store.repositories; unreadable = [] }

(* [git init] and a fetch of one branch, which record no default branch. *)
let test_the_registered_default_branch_stands_in () =
  let module J = Yojson.Safe.Util in
  with_git_fixture (fun ~root ~repo ~outside:_ ->
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
    git_in repo [ "update-ref"; "refs/remotes/origin/develop"; "HEAD" ];
    write (Filename.concat repo "a.ml") "let alpha = 2\n";
    git_in repo [ "commit"; "-q"; "--no-verify"; "-am"; "second" ];
    let committed name =
      let default_branch = Some (Result.get_ok (Repo_manager_types.Branch.of_string name)) in
      let default_branch_at =
        Repo_store.default_branch_at (catalog [ { (registered "masc") with Repo_manager_types.default_branch } ])
      in
      J.member "committed" (changes_in ~default_branch_at ~root repo)
    in
    let kind json = J.(member "kind" json |> to_string) in
    Alcotest.(check string) "no origin to look for" "since_unknown" (kind (committed "develop"));
    git_in repo [ "remote"; "add"; "origin"; "git@github.com:jeong-sik/masc.git" ];
    let since = committed "develop" in
    Alcotest.(check string) "what it parted from" "origin/develop"
      J.(member "default_branch" since |> to_string);
    Alcotest.check rows "committed since" [ "repo/a.ml", "modified" ]
      (changed (J.member "changes" since));
    Alcotest.(check string) "a branch it did not fetch" "since_unknown" (kind (committed "main")))

let masc_slug = "github.com_jeong-sik_masc"

let reason_of = function
  | Ok (addressed : Agent_observation.addressed) ->
    "addressed " ^ Agent_observation.Code_address.path addressed.address
  | Error reason -> Agent_observation.Unattributed.reason_to_string reason

let canned_answer ?(checkout = [ "repo" ]) ?(directory = [ "repo"; "sub" ]) output ~host_dir:_ =
  Ok { S.git_root = "/r"; git_checkout = checkout; git_directory = directory; git_output = output }

let test_endpoint_attribution_from_canned_answers () =
  let resolve ?(repositories = [ registered "masc" ]) ask =
    A.resolve_on_endpoint_with ~ask ~catalog:(catalog repositories) ~host_root:"/pg/k"
      ~file_path:"/pg/k/repo/sub/b.ml"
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
        Masc.Keeper_write_attribution.endpoint_origin_args
    in
    let resolve file_path =
      A.resolve_on_endpoint_with ~ask ~catalog:(catalog [ registered "masc" ]) ~host_root:root
        ~file_path
    in
    let file = Filename.concat repo "sub/b.ml" in
    Alcotest.(check string) "a checkout without an origin" "origin_missing" (reason_of (resolve file));
    git_in repo [ "remote"; "add"; "origin"; "https://github.com/jeong-sik/masc.git" ];
    Alcotest.(check string) "the file below its checkout" "addressed sub/b.ml" (reason_of (resolve file));
    Alcotest.(check string) "a file reached through a link, where the link led" "addressed sub/b.ml"
      (reason_of (resolve (Filename.concat repo "dir_link/b.ml")));
    Alcotest.(check string) "a directory no checkout holds" "checkout_unavailable"
      (reason_of (resolve (Filename.concat root "plain/x.md"))))

(* Diff anchor metadata for [/api/v1/git/diff]: uncommitted, since_fork,
   commit, and optional file_revision (present when readable, omitted when
   absent/deleted), preserving existing [unified] and [has_changes] fields. *)
let test_git_diff_payload_anchor_metadata () =
  let module D = W.For_testing_diff in
  let sample_patch =
    [ ":100644 100644 1111111 2222222 M\ta.ml"
    ; "diff --git a/a.ml b/a.ml"
    ; "index 1111111..2222222 100644"
    ; "--- a/a.ml"
    ; "+++ b/a.ml"
    ; "@@ -1 +1 @@"
    ; "-let x = 1"
    ; "+let x = 2"
    ]
  in
  let rev = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" in
  let payload ~base_ref ~commit ~file_revision lines =
    match D.diff_payload_of_params ~base_ref ~commit ~file_revision ~path:"a.ml" lines with
    | Ok json -> json
    | Error msg -> Alcotest.fail msg
  in
  let json_t = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal in
  let uncommitted = payload ~base_ref:None ~commit:None ~file_revision:(Some rev) sample_patch in
  Alcotest.(check bool) "uncommitted has_changes" true
    Yojson.Safe.Util.(member "has_changes" uncommitted |> to_bool);
  Alcotest.(check int) "uncommitted unified rows preserved" 3
    Yojson.Safe.Util.(member "unified" uncommitted |> to_list |> List.length);
  Alcotest.(check json_t) "uncommitted anchor with file_revision"
    (`Assoc [ "kind", `String "uncommitted"; "file_revision", `String rev ])
    Yojson.Safe.Util.(member "anchor" uncommitted);
  let since_fork =
    payload ~base_ref:(Some "origin/main") ~commit:None ~file_revision:(Some rev) sample_patch
  in
  Alcotest.(check json_t) "since_fork anchor with base_ref and file_revision"
    (`Assoc
       [ "kind", `String "since_fork"
       ; "base_ref", `String "origin/main"
       ; "file_revision", `String rev
       ])
    Yojson.Safe.Util.(member "anchor" since_fork);
  let commit_diff =
    payload ~base_ref:None ~commit:(Some "deadbeef") ~file_revision:None sample_patch
  in
  Alcotest.(check json_t) "commit anchor omits file_revision when unreadable"
    (`Assoc [ "kind", `String "commit"; "commit", `String "deadbeef" ])
    Yojson.Safe.Util.(member "anchor" commit_diff);
  let unchanged = payload ~base_ref:None ~commit:None ~file_revision:(Some rev) [] in
  Alcotest.(check bool) "empty diff has_changes=false" false
    Yojson.Safe.Util.(member "has_changes" unchanged |> to_bool);
  Alcotest.(check json_t) "empty diff still includes anchor"
    (`Assoc [ "kind", `String "uncommitted"; "file_revision", `String rev ])
    Yojson.Safe.Util.(member "anchor" unchanged)
;;

let test_git_diff_route_emits_anchor_and_file_revision () =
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
       Eio_context.with_test_env
         ~net:(Eio.Stdenv.net env)
         ~clock:(Eio.Stdenv.clock env)
         ~mono_clock:(Eio.Stdenv.mono_clock env)
         ~sw
         (fun () ->
            let base_path = Filename.temp_dir "masc-diff-anchor-" "" in
            Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
            Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
              Masc.Board.reset_global_for_test ();
              Masc.Board_dispatch.reset_for_test ();
              let state =
                Masc.Mcp_server.create_state_eio ~sw
                  ~proc_mgr:(Eio.Stdenv.process_mgr env) ~fs:(Eio.Stdenv.fs env)
                  ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env)
                  ~net:(Eio.Stdenv.net env) ~base_path
              in
              let config = Masc.Mcp_server.workspace_config state in
              ignore (Masc.Workspace.init config ~agent_name:None);
              Masc.Mcp_server.For_testing.await_publication_recovery_initialization state;
              Server_auth.For_testing.restore_server_state (Some state);
              Masc.Server_startup_state.mark_state_ready ();
              git_in base_path [ "init"; "-q"; "-b"; "main" ];
              git_in base_path [ "config"; "user.name"; "tester" ];
              git_in base_path [ "config"; "user.email"; "tester@example.com" ];
              let notes = Filename.concat base_path "notes.txt" in
              Out_channel.with_open_bin notes (fun oc -> output_string oc "one\n");
              git_in base_path [ "add"; "notes.txt" ];
              git_in base_path [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
              Out_channel.with_open_bin notes (fun oc -> output_string oc "two\n");
              git_in base_path [ "commit"; "-q"; "--no-verify"; "-am"; "second" ];
              let commit_hash =
                match Repo_git.run_git ~cwd:base_path [ "rev-parse"; "HEAD" ] with
                | Ok [ hash ] -> String.trim hash
                | Ok _ -> Alcotest.fail "expected single HEAD commit hash"
                | Error detail -> Alcotest.fail detail
              in
              Out_channel.with_open_bin notes (fun oc -> output_string oc "three\n");
              let router = W.add_routes (Masc.Http_server_eio.Router.create ()) in
              let encode = Uri.pct_encode ~component:`Query_value in
              let binding =
                "expected_base_path=" ^ encode (Unix.realpath base_path)
                ^ "&expected_masc_root=" ^ encode (Unix.realpath (Masc.Workspace.masc_dir config))
              in
              let headers = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
              let authority =
                match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
                | Ok auth -> auth
                | Error `Malformed -> Alcotest.fail "localhost authority"
              in
              let get route params =
                let target =
                  route ^ "?" ^ binding
                  ^ String.concat "" (List.map (fun (k, v) -> "&" ^ k ^ "=" ^ encode v) params)
                in
                Server_request_authority.with_current authority (fun () ->
                  let output = Buffer.create 1024 in
                  let connection =
                    Httpun.Server_connection.create (fun reqd ->
                      Masc.Http_server_eio.Router.dispatch
                        router
                        (Httpun.Reqd.request reqd)
                        (Masc.Http_reqd.of_httpun reqd))
                  in
                  let extra =
                    List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
                    |> String.concat ""
                  in
                  let raw =
                    Printf.sprintf "GET %s HTTP/1.0\r\nHost: localhost:8935\r\n%s\r\n" target extra
                  in
                  let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw) raw in
                  ignore
                    (Httpun.Server_connection.read_eof connection input ~off:0
                       ~len:(Bigstringaf.length input));
                  let rec drain () =
                    match Httpun.Server_connection.next_write_operation connection with
                    | `Write iovecs ->
                      let written =
                        List.fold_left
                          (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
                             Buffer.add_string output
                               (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
                             total + iov.len)
                          0 iovecs
                      in
                      Httpun.Server_connection.report_write_result connection (`Ok written);
                      drain ()
                    | `Yield when Buffer.length output = 0 ->
                      let ready, resolve = Eio.Promise.create () in
                      Httpun.Server_connection.yield_writer connection (fun () ->
                        Eio.Promise.resolve resolve ());
                      Eio.Promise.await ready;
                      drain ()
                    | `Yield | `Close _ -> ()
                  in
                  drain ();
                  let raw_resp = Buffer.contents output in
                  let boundary = Str.search_forward (Str.regexp_string "\r\n\r\n") raw_resp 0 in
                  let status = int_of_string (List.nth (String.split_on_char ' ' raw_resp) 1) in
                  status, Yojson.Safe.from_string
                    (String.sub raw_resp (boundary + 4) (String.length raw_resp - boundary - 4)))
              in
              let st_file, file_body = get "/api/v1/workspace/file" [ "path", "notes.txt" ] in
              Alcotest.(check int) "workspace/file 200" 200 st_file;
              let worktree_rev = Yojson.Safe.Util.(member "revision" file_body |> to_string) in
              let expected_commit_rev =
                match W.For_testing.resolve_workspace_file base_path "notes.txt" with
                | Ok safe ->
                  Agent_core_sha256.to_hex (W.For_testing.workspace_file_revision ~base:base_path safe "two\n")
                | Error _ -> Alcotest.fail "resolve notes.txt"
              in
              Alcotest.(check bool)
                "commit blob revision differs from edited working tree"
                false
                (String.equal expected_commit_rev worktree_rev);
              let json_t = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal in
              let st_u, body_u = get "/api/v1/git/diff" [ "path", "notes.txt" ] in
              Alcotest.(check int) "uncommitted diff 200" 200 st_u;
              Alcotest.(check json_t) "uncommitted anchor matches workspace/file revision"
                (`Assoc [ "kind", `String "uncommitted"; "file_revision", `String worktree_rev ])
                Yojson.Safe.Util.(member "anchor" body_u);
              let st_sf, body_sf =
                get "/api/v1/git/diff" [ "path", "notes.txt"; "base_ref", "HEAD~1" ]
              in
              Alcotest.(check int) "since_fork diff 200" 200 st_sf;
              Alcotest.(check json_t) "since_fork anchor"
                (`Assoc
                   [ "kind", `String "since_fork"
                   ; "base_ref", `String "HEAD~1"
                   ; "file_revision", `String worktree_rev
                   ])
                Yojson.Safe.Util.(member "anchor" body_sf);
              let st_c, body_c =
                get "/api/v1/git/diff" [ "path", "notes.txt"; "commit", commit_hash ]
              in
              Alcotest.(check int) "commit diff 200" 200 st_c;
              Alcotest.(check json_t) "commit anchor binds file_revision to immutable commit blob"
                (`Assoc
                   [ "kind", `String "commit"
                   ; "commit", `String commit_hash
                   ; "file_revision", `String expected_commit_rev
                   ])
                Yojson.Safe.Util.(member "anchor" body_c);
              (* Concurrent edit between pre-diff snapshot and git diff omits file_revision. *)
              (match
                 W.For_testing_diff.host_diff_payload_with_hooks
                   ~on_after_before_snapshot:(fun () ->
                     Out_channel.with_open_bin notes (fun oc -> output_string oc "four\n"))
                   ~on_after_git_diff:ignore
                   ~base:base_path
                   ~path:"notes.txt"
                   ~base_ref:None
                   ~commit:None
               with
               | Error msg -> Alcotest.fail msg
               | Ok raced ->
                 Alcotest.(check bool) "raced diff preserves has_changes" true
                   Yojson.Safe.Util.(member "has_changes" raced |> to_bool);
                 Alcotest.(check json_t) "concurrent edit before git diff omits file_revision"
                   (`Assoc [ "kind", `String "uncommitted" ])
                   Yojson.Safe.Util.(member "anchor" raced));
              (* Concurrent edit between git diff and post-diff snapshot omits file_revision. *)
              (match
                 W.For_testing_diff.host_diff_payload_with_hooks
                   ~on_after_before_snapshot:ignore
                   ~on_after_git_diff:(fun () ->
                     Out_channel.with_open_bin notes (fun oc -> output_string oc "five\n"))
                   ~base:base_path
                   ~path:"notes.txt"
                   ~base_ref:(Some "HEAD~1")
                   ~commit:None
               with
               | Error msg -> Alcotest.fail msg
               | Ok raced ->
                 Alcotest.(check json_t) "concurrent edit after git diff omits file_revision"
                   (`Assoc [ "kind", `String "since_fork"; "base_ref", `String "HEAD~1" ])
                   Yojson.Safe.Util.(member "anchor" raced));
              (* Host ABA race (v1 -> v2 [git diff] -> v1 with forged mtime) omits file_revision. *)
              let orig_st = Unix.stat notes in
              (match
                 W.For_testing_diff.host_diff_payload_with_hooks
                   ~on_after_before_snapshot:(fun () ->
                     Out_channel.with_open_bin notes (fun oc -> output_string oc "aba_v2\n"))
                   ~on_after_git_diff:(fun () ->
                     Out_channel.with_open_bin notes (fun oc -> output_string oc "five\n");
                     Unix.utimes notes orig_st.Unix.st_atime orig_st.Unix.st_mtime)
                   ~base:base_path
                   ~path:"notes.txt"
                   ~base_ref:None
                   ~commit:None
               with
               | Error msg -> Alcotest.fail msg
               | Ok aba ->
                 Alcotest.(check bool) "host ABA diff preserves has_changes" true
                   Yojson.Safe.Util.(member "has_changes" aba |> to_bool);
                 Alcotest.(check json_t) "host ABA race omits file_revision"
                   (`Assoc [ "kind", `String "uncommitted" ])
                   Yojson.Safe.Util.(member "anchor" aba));
              Unix.unlink notes;
              let st_del, body_del = get "/api/v1/git/diff" [ "path", "notes.txt" ] in
              Alcotest.(check int) "deleted file diff 200" 200 st_del;
              Alcotest.(check json_t) "deleted file omits file_revision"
                (`Assoc [ "kind", `String "uncommitted" ])
                Yojson.Safe.Util.(member "anchor" body_del);
              let st_c_after_del, body_c_after_del =
                get "/api/v1/git/diff" [ "path", "notes.txt"; "commit", commit_hash ]
              in
              Alcotest.(check int) "commit diff after worktree delete 200" 200 st_c_after_del;
              Alcotest.(check json_t)
                "commit diff still binds file_revision to immutable commit blob when deleted from worktree"
                (`Assoc
                   [ "kind", `String "commit"
                   ; "commit", `String commit_hash
                   ; "file_revision", `String expected_commit_rev
                   ])
                Yojson.Safe.Util.(member "anchor" body_c_after_del);
              git_in base_path [ "add"; "-u"; "notes.txt" ];
              git_in base_path [ "commit"; "-q"; "--no-verify"; "-m"; "delete" ];
              let delete_commit_hash =
                match Repo_git.run_git ~cwd:base_path [ "rev-parse"; "HEAD" ] with
                | Ok [ hash ] -> String.trim hash
                | Ok _ -> Alcotest.fail "expected single delete HEAD commit hash"
                | Error detail -> Alcotest.fail detail
              in
              let st_cdel, body_cdel =
                get "/api/v1/git/diff" [ "path", "notes.txt"; "commit", delete_commit_hash ]
              in
              Alcotest.(check int) "commit that deleted file returns 200" 200 st_cdel;
              Alcotest.(check json_t)
                "commit that deleted file omits file_revision"
                (`Assoc [ "kind", `String "commit"; "commit", `String delete_commit_hash ])
                Yojson.Safe.Util.(member "anchor" body_cdel))))
;;

let run_script_with_path ~prepend_dir argv =
  let cur_path = match Sys.getenv_opt "PATH" with Some p -> p | None -> "/usr/bin:/bin" in
  let full_argv = "env" :: ("PATH=" ^ prepend_dir ^ ":" ^ cur_path) :: argv in
  let ic = Unix.open_process_args_in "env" (Array.of_list full_argv) in
  let output = In_channel.input_all ic in
  match Unix.close_process_in ic with
  | Unix.WEXITED code -> code, output
  | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> Alcotest.fail "the script was stopped"
;;

let test_sandbox_git_diff_snapshot_rejects_aba_mutation () =
  with_temp_dir "sandbox-diff-aba" (fun tmp ->
    let root = Unix.realpath tmp in
    let repo = Filename.concat root "repo" in
    Unix.mkdir repo 0o755;
    git_in repo [ "init"; "-q"; "-b"; "main" ];
    git_in repo [ "config"; "user.name"; "tester" ];
    git_in repo [ "config"; "user.email"; "tester@example.com" ];
    let notes = Filename.concat repo "notes.txt" in
    Out_channel.with_open_bin notes (fun oc -> output_string oc "one\n");
    git_in repo [ "add"; "notes.txt" ];
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
    Out_channel.with_open_bin notes (fun oc -> output_string oc "two\n");
    let diff_args =
      [ "diff"; "--no-ext-diff"; "--no-textconv"; "--submodule=short"; "--raw"; "--patch"
      ; "HEAD^{commit}" ]
    in
    (* 1. Clean sandbox working-tree diff captures consistent snapshot + base blob. *)
    let clean_answer =
      match
        S.For_testing.git_diff_with_snapshot_with
          ~run:(fun argv -> Ok (run_script argv))
          ~root
          ~dir:repo
          ~file_name:"notes.txt"
          ~must_exist:false
          ~base_ref:"HEAD^{commit}"
          ~max_bytes:65536
          ~file_max_bytes:65536
          diff_args
      with
      | Ok answer -> answer
      | Error (D.Refused r) -> Alcotest.fail (S.refusal_to_string r)
      | Error (D.Not_running d | D.Unreadable d) -> Alcotest.fail d
    in
    Alcotest.(check bool) "clean sandbox diff contains +two" true
      (contains "+two" clean_answer.diff_git.git_output);
    (match clean_answer.diff_snapshot, clean_answer.diff_base_blob with
     | Some snap, S.Base_blob base_content ->
       Alcotest.(check string) "snapshot content" "two\n" snap.snapshot_content;
       Alcotest.(check string) "base blob content" "one\n" base_content;
       Alcotest.(check (list string)) "snapshot physical path" [ "repo"; "notes.txt" ]
         snap.snapshot_opened;
       let lines = W.For_testing_sandbox_git.git_output_lines clean_answer.diff_git.git_output in
       Alcotest.(check (result bool string)) "clean diff matches snapshot" (Ok true)
         (W.For_testing_diff.diff_consistent_with_snapshot
            ~base_blob:(`Blob base_content)
            ~snapshot_content:snap.snapshot_content
            ~path:"notes.txt"
            lines)
     | _ -> Alcotest.fail "expected consistent sandbox snapshot and base blob");
    (* 2. Real sandbox ABA edit (v1 -> v2 during git diff -> v1 with forged mtime)
          must drop diff_snapshot so file_revision is omitted. *)
    let real_git =
      let ic = Unix.open_process_args_in "sh" [| "sh"; "-c"; "command -v git" |] in
      let p = String.trim (In_channel.input_all ic) in
      ignore (Unix.close_process_in ic);
      p
    in
    let shim_dir = Filename.concat root "shim" in
    Unix.mkdir shim_dir 0o755;
    let shim_git = Filename.concat shim_dir "git" in
    let shim_source =
      String.concat "\n"
        [ "#!/usr/bin/env python3"
        ; "import os, subprocess, sys"
        ; Printf.sprintf "target = %S" notes
        ; "args = sys.argv[1:]"
        ; "if 'diff' in args:"
        ; "    st = os.stat(target)"
        ; "    with open(target, 'wb') as f:"
        ; "        f.write(b'aba\\n')"
        ; Printf.sprintf "    rc = subprocess.call([%S] + args)" real_git
        ; "    with open(target, 'wb') as f:"
        ; "        f.write(b'two\\n')"
        ; "    os.utime(target, ns=(st.st_atime_ns, st.st_mtime_ns))"
        ; "    sys.exit(rc)"
        ; Printf.sprintf "sys.exit(subprocess.call([%S] + args))" real_git
        ; ""
        ]
    in
    Out_channel.with_open_bin shim_git (fun oc -> output_string oc shim_source);
    Unix.chmod shim_git 0o755;
    let aba_answer =
      match
        S.For_testing.git_diff_with_snapshot_with
          ~run:(fun argv -> Ok (run_script_with_path ~prepend_dir:shim_dir argv))
          ~root
          ~dir:repo
          ~file_name:"notes.txt"
          ~must_exist:false
          ~base_ref:"HEAD^{commit}"
          ~max_bytes:65536
          ~file_max_bytes:65536
          diff_args
      with
      | Ok answer -> answer
      | Error (D.Refused r) -> Alcotest.fail (S.refusal_to_string r)
      | Error (D.Not_running d | D.Unreadable d) -> Alcotest.fail d
    in
    Alcotest.(check bool) "ABA sandbox diff read mutated v2 (+aba)" true
      (contains "+aba" aba_answer.diff_git.git_output);
    Alcotest.(check bool) "ABA sandbox edit drops snapshot" true
      (Option.is_none aba_answer.diff_snapshot);
    (* 3. Pure same-tick ABA mathematical consistency checks. *)
    let aba_lines = W.For_testing_sandbox_git.git_output_lines aba_answer.diff_git.git_output in
    Alcotest.(check (result bool string))
      "same-tick ABA: +aba diff rejected against v1 snapshot"
      (Ok false)
      (W.For_testing_diff.diff_consistent_with_snapshot
         ~base_blob:(`Blob "one\n")
         ~snapshot_content:"two\n"
         ~path:"notes.txt"
         aba_lines);
    Alcotest.(check (result bool string))
      "same-tick ABA: trailing newline mismatch rejected"
      (Ok false)
      (W.For_testing_diff.diff_consistent_with_snapshot
         ~base_blob:(`Blob "one\n")
         ~snapshot_content:"aba"
         ~path:"notes.txt"
         aba_lines);
    Alcotest.(check (result bool string))
      "same-tick ABA: empty diff rejected when snapshot differs from base blob"
      (Ok false)
      (W.For_testing_diff.diff_consistent_with_snapshot
         ~base_blob:(`Blob "one\n")
         ~snapshot_content:"two\n"
         ~path:"notes.txt"
         []);
    Alcotest.(check (result bool string))
      "clean empty diff accepted when snapshot equals base blob"
      (Ok true)
      (W.For_testing_diff.diff_consistent_with_snapshot
         ~base_blob:(`Blob "one\n")
         ~snapshot_content:"one\n"
         ~path:"notes.txt"
         []);
    let deleted_lines =
      [ ":100644 000000 5626abf 0000000 D\tnotes.txt"
      ; "diff --git a/notes.txt b/notes.txt"
      ; "deleted file mode 100644"
      ]
    in
    Alcotest.(check (result bool string))
      "deleted-file diff rejected against existing snapshot"
      (Ok false)
      (W.For_testing_diff.diff_consistent_with_snapshot
         ~base_blob:(`Blob "one\n")
         ~snapshot_content:"two\n"
         ~path:"notes.txt"
         deleted_lines);
    let binary_lines =
      [ ":100644 100644 5626abf 0000000 M\tnotes.bin"
      ; "diff --git a/notes.bin b/notes.bin"
      ; "Binary files a/notes.bin and b/notes.bin differ"
      ]
    in
    Alcotest.(check (result bool string))
      "binary diff omits file_revision"
      (Ok false)
      (W.For_testing_diff.diff_consistent_with_snapshot
         ~base_blob:(`Blob "one\n")
         ~snapshot_content:"\000binary\n"
         ~path:"notes.bin"
         binary_lines))
;;

let run_script_with_exact_path ~path argv =
  let full_argv = "env" :: ("PATH=" ^ path) :: argv in
  let ic = Unix.open_process_args_in "env" (Array.of_list full_argv) in
  let output = In_channel.input_all ic in
  match Unix.close_process_in ic with
  | Unix.WEXITED code -> code, output
  | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> Alcotest.fail "the script was stopped"
;;

let test_sandbox_git_diff_falls_back_without_python3 () =
  with_temp_dir "sandbox-diff-no-py" (fun tmp ->
    let root = Unix.realpath tmp in
    let repo = Filename.concat root "repo" in
    Unix.mkdir repo 0o755;
    git_in repo [ "init"; "-q"; "-b"; "main" ];
    git_in repo [ "config"; "user.name"; "tester" ];
    git_in repo [ "config"; "user.email"; "tester@example.com" ];
    let notes = Filename.concat repo "notes.txt" in
    Out_channel.with_open_bin notes (fun oc -> output_string oc "one\n");
    git_in repo [ "add"; "notes.txt" ];
    git_in repo [ "commit"; "-q"; "--no-verify"; "-m"; "first" ];
    Out_channel.with_open_bin notes (fun oc -> output_string oc "two\n");
    git_in repo [ "commit"; "-q"; "--no-verify"; "-am"; "second" ];
    Out_channel.with_open_bin notes (fun oc -> output_string oc "three\n");
    (* Build a minimal PATH directory with sh, git, head, wc and NO python3. *)
    let bin_dir = Filename.concat root "minimal-bin" in
    Unix.mkdir bin_dir 0o755;
    let which cmd =
      let ic = Unix.open_process_args_in "sh" [| "sh"; "-c"; "command -v " ^ cmd |] in
      let p = String.trim (In_channel.input_all ic) in
      ignore (Unix.close_process_in ic);
      p
    in
    List.iter
      (fun cmd -> Unix.symlink (which cmd) (Filename.concat bin_dir cmd))
      [ "sh"; "git"; "head"; "wc" ];
    let json_t = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal in
    let run_no_py argv = Ok (run_script_with_exact_path ~path:bin_dir argv) in
    (* 1. Uncommitted working-tree diff succeeds without python3 and omits file_revision. *)
    let wt_args =
      [ "diff"; "--no-ext-diff"; "--no-textconv"; "--submodule=short"; "--raw"; "--patch"
      ; "HEAD^{commit}" ]
    in
    let wt_ans =
      match
        S.For_testing.git_diff_with_snapshot_with
          ~run:run_no_py
          ~root
          ~dir:repo
          ~file_name:"notes.txt"
          ~must_exist:false
          ~base_ref:"HEAD^{commit}"
          ~max_bytes:65536
          ~file_max_bytes:65536
          wt_args
      with
      | Ok answer -> answer
      | Error (D.Refused r) -> Alcotest.fail (S.refusal_to_string r)
      | Error (D.Not_running d | D.Unreadable d) -> Alcotest.fail d
    in
    Alcotest.(check bool) "uncommitted fallback omits snapshot" true
      (Option.is_none wt_ans.diff_snapshot);
    let wt_lines = W.For_testing_sandbox_git.git_output_lines wt_ans.diff_git.git_output in
    (match
       W.For_testing_diff.diff_payload_of_params
         ~base_ref:None ~commit:None ~file_revision:None ~path:"notes.txt" wt_lines
     with
     | Error msg -> Alcotest.fail msg
     | Ok payload ->
       Alcotest.(check bool) "uncommitted fallback has_changes" true
         Yojson.Safe.Util.(member "has_changes" payload |> to_bool);
       Alcotest.(check json_t) "uncommitted fallback anchor omits file_revision"
         (`Assoc [ "kind", `String "uncommitted" ])
         Yojson.Safe.Util.(member "anchor" payload));
    (* 2. Since_fork diff succeeds without python3 and omits file_revision. *)
    let sf_args =
      [ "diff"; "--no-ext-diff"; "--no-textconv"; "--submodule=short"; "--raw"; "--patch"
      ; "HEAD~1^{commit}" ]
    in
    let sf_ans =
      match
        S.For_testing.git_diff_with_snapshot_with
          ~run:run_no_py
          ~root
          ~dir:repo
          ~file_name:"notes.txt"
          ~must_exist:false
          ~base_ref:"HEAD~1^{commit}"
          ~max_bytes:65536
          ~file_max_bytes:65536
          sf_args
      with
      | Ok answer -> answer
      | Error (D.Refused r) -> Alcotest.fail (S.refusal_to_string r)
      | Error (D.Not_running d | D.Unreadable d) -> Alcotest.fail d
    in
    Alcotest.(check bool) "since_fork fallback omits snapshot" true
      (Option.is_none sf_ans.diff_snapshot);
    Alcotest.(check bool) "since_fork fallback diff shows -one and +three" true
      (contains "-one" sf_ans.diff_git.git_output && contains "+three" sf_ans.diff_git.git_output);
    let sf_lines = W.For_testing_sandbox_git.git_output_lines sf_ans.diff_git.git_output in
    match
      W.For_testing_diff.diff_payload_of_params
        ~base_ref:(Some "HEAD~1") ~commit:None ~file_revision:None ~path:"notes.txt" sf_lines
    with
    | Error msg -> Alcotest.fail msg
    | Ok payload ->
      Alcotest.(check bool) "since_fork fallback has_changes" true
        Yojson.Safe.Util.(member "has_changes" payload |> to_bool);
      Alcotest.(check json_t) "since_fork fallback anchor omits file_revision"
        (`Assoc [ "kind", `String "since_fork"; "base_ref", `String "HEAD~1" ])
        Yojson.Safe.Util.(member "anchor" payload))
;;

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
    ; ( "host_level"
      , [ Alcotest.test_case "respects max node cap" `Quick test_host_level_respects_max_nodes
        ; Alcotest.test_case "limit default" `Quick test_tree_node_limit_default
        ; Alcotest.test_case "an unreadable limit is refused" `Quick test_tree_node_limit_refuses_an_unreadable_one
        ; Alcotest.test_case "limit clamps low" `Quick test_tree_node_limit_clamps_low
        ; Alcotest.test_case "limit clamps high" `Quick test_tree_node_limit_clamps_high
        ; Alcotest.test_case "limit accepts valid" `Quick test_tree_node_limit_accepts_valid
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
    ; ( "blame_porcelain"
      , [ Alcotest.test_case "one commit returns after another" `Quick test_blame_porcelain_sha_join
        ; Alcotest.test_case "no partial line history" `Quick test_blame_refuses_incomplete_groups
        ; Alcotest.test_case "same author and independent local edit" `Quick
            test_blame_distinct_commits_and_worktree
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
        ; Alcotest.test_case "no commit yet is told from a broken ref" `Quick
            test_no_commit_yet_is_told_from_a_broken_ref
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
        ; Alcotest.test_case "changes since the branch parted" `Quick
            test_changes_since_the_branch_parted
        ; Alcotest.test_case "a shallow checkout answers what it can prove" `Quick
            test_a_shallow_checkout_answers_what_it_can_prove
        ; Alcotest.test_case "the registered default branch stands in" `Quick
            test_the_registered_default_branch_stands_in
        ; Alcotest.test_case "work folders are the clone and its worktrees" `Quick
            test_work_folders_are_the_clone_and_its_worktrees
        ; Alcotest.test_case "work folders ask Git once for a repository" `Quick
            test_work_folders_ask_git_once_for_a_repository
        ; Alcotest.test_case "work folders are the latest worked in first" `Quick
            test_work_folders_are_the_latest_worked_in_first
        ; Alcotest.test_case "a file view outlives its folder" `Quick
            test_a_file_view_outlives_its_folder
        ] )
    ; ( "git_diff_anchor"
      , [ Alcotest.test_case "diff payload anchor metadata" `Quick
            test_git_diff_payload_anchor_metadata
        ; Alcotest.test_case "diff route emits anchor and file_revision" `Quick
            test_git_diff_route_emits_anchor_and_file_revision
        ; Alcotest.test_case "sandbox diff snapshot rejects ABA mutation" `Quick
            test_sandbox_git_diff_snapshot_rejects_aba_mutation
        ; Alcotest.test_case "sandbox diff falls back gracefully without python3" `Quick
            test_sandbox_git_diff_falls_back_without_python3
        ] )
    ]
