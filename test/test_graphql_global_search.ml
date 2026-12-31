(** Tests for [Global_search] and GraphQL [Query.globalSearch]:
    1. All 7 scopes ([BOARD_POSTS], [BOARD_COMMENTS], [WIKI], [TASKS], [GOALS],
       [FILES], [MEMOS]), scope filtering, query validation, limit clamping,
       and confidential/symlink file exclusions.
    2. Strict privacy and RBAC isolation: Direct posts & another person's
       Person Keeper Direct posts/comments return 0 hits and 0 count leakage
       to unauthorized users and Admin; private Person Keepers are hidden from
       [unsearchedSandboxes]; Service/Player/narrowed callers obey gates.
    3. Stopped/unsearched sandbox honesty: 0 VM boot attempts, explicit
       [UNSEARCHED] status when only sandboxes exist, explicit
       [unsearchedSandboxes] + [degradedBuckets] on partial reads, caps,
       timeouts, store failures, and [Eio.Cancel.Cancelled] propagation.
    4. [field_permissions] RBAC matrix and [schema.graphql] SDL parity. *)

open Masc
module Board_access = Masc_board_handlers.Board_access

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_global_search_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir
;;

let rec mkdir_p path =
  if String.equal path "" || String.equal path "/" || String.equal path "."
  then ()
  else if Sys.file_exists path
  then ()
  else (
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with
    | Unix.Unix_error (Unix.EEXIST, _, _) -> ())
;;

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> output_string oc content)
;;

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with
  | Unix.Unix_error _ | Sys_error _ -> ()
;;

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg
;;

let id_or_fail label = function
  | Ok v -> v
  | Error (err : Authz_id.error) ->
    Alcotest.failf "%s: %s" label (Authz_id.error_to_string err)
;;

let every_name_declared =
  Recipient_lookup.make (fun candidate ->
    Ok
      (Result.to_option
         (Board.Agent_id.parse (Recipient_lookup.Candidate.to_string candidate))))
;;

let open_board ~base_path =
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  match Board_dispatch.init_jsonl ~base_path ~recipient_lookup:every_name_declared () with
  | Ok () -> ()
  | Error
      ( Board_dispatch.Workspace_mismatch _
      | Board_dispatch.Workspace_binding_refused _ ) ->
    Alcotest.fail "Board_dispatch.init_jsonl refused isolated workspace"
;;

let with_search_workspace f =
  Config_dir_resolver.reset ();
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / base_path)
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect
    ~finally:(fun () ->
      Process_eio.reset_for_testing ();
      Board.reset_global_for_test ();
      Board_dispatch.reset_for_test ();
      cleanup_dir base_path)
    (fun () ->
      Masc_test_deps.with_workspace base_path @@ fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      open_board ~base_path;
      f ~base_path ~config)
;;

let make_worker_caller ?(actor = "user-search-1") ~narrowing () : Auth_gate.authenticated =
  let user_id = id_or_fail "user_id" (Authz_types.User_id.of_string actor) in
  let session_id = id_or_fail "session_id" (Authz_types.Session_id.of_string "sess-search-1") in
  { principal = Authz_types.Principal.Human user_id
  ; binding = Auth_gate.Session session_id
  ; pat_binding = Authz_types.Pat_binding.Not_pat
  ; role = Masc_domain.Worker
  ; narrowing
  }
;;

let member_reader ?(owned_keeper_ids = []) actor_id =
  Board_access.Workspace_member { actor_id; owned_keeper_ids }
;;

let auth_session_caller ?(access = Route_access.Read_auth) ~trusted
    ~(fx : Masc_test_rbac_fixture.t) cookie
  =
  let req : Auth_gate.request =
    { credentials =
        { authorization = []
        ; internal_token = []
        ; session_cookies = [ Authz_browser_session.Cookie.to_value cookie ]
        ; query_credential = false
        }
    ; method_ = Authz_browser_request.Safe
    ; origin = Authz_browser_request.No_origin
    ; csrf = None
    }
  in
  match Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) access req with
  | Ok (Auth_gate.Authenticated caller) -> caller
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) | Error _ ->
    Alcotest.fail "fixture session cookie refused by Auth_gate"
;;

let exec_ok ~config ?(caller = make_worker_caller ~narrowing:Auth.Unnarrowed ())
    ?(board_reader = member_reader "user-search-1")
    ?(reads_keeper = fun _ -> true)
    ?authz_state ?variables_json query
  =
  let resp =
    Masc_test_graphql.handle_query ~config ~caller ~board_reader ~reads_keeper
      ?authz_state ~allow_mutations:false ?variables_json ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
     Alcotest.failf "expected HTTP 200 OK, got 400 Bad Request: %s" resp.body);
  Yojson.Safe.from_string resp.body
;;

let error_messages json =
  let open Yojson.Safe.Util in
  match json |> member "errors" with
  | `Null -> []
  | errs -> List.map (fun e -> e |> member "message" |> to_string) (to_list errs)
;;

let register_repo ~base_path ~id ~name ~local_path =
  let repo : Repo_manager_types.repository =
    { id
    ; name
    ; url = ok_or_fail "git_url" (Repo_manager_types.Git_url.of_string ("https://example.com/" ^ id))
    ; local_path
    ; aliases = []
    ; default_branch = Some (ok_or_fail "branch" (Repo_manager_types.Branch.of_string "main"))
    ; keepers = []
    ; status = Repo_manager_types.Active
    ; auto_sync = false
    ; sync_interval = Repo_manager_types.Sync_interval.default
    ; created_at = Int64.of_int 1700000000
    ; updated_at = Int64.of_int 1700000100
    }
  in
  ignore (ok_or_fail ("Repo_store.add " ^ id) (Repo_store.add ~base_path repo))
;;

let seed_keeper_toml ~base_path ~name ~profile ?remote_endpoint () =
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name in
  let ep_line =
    match remote_endpoint with
    | Some ep -> Printf.sprintf "remote_endpoint = %S\n" ep
    | None -> ""
  in
  write_file path
    (Printf.sprintf
       "[keeper]\n\
        activation_mode = \"manual\"\n\
        sandbox_profile = %S\n\
        sandbox_image = \"base\"\n\
        instructions = \"Test keeper.\"\n\
        %s"
       profile ep_line)
;;

let find_bucket buckets scope_name =
  let open Yojson.Safe.Util in
  match
    List.find_opt
      (fun b -> String.equal (b |> member "scope" |> to_string) scope_name)
      buckets
  with
  | Some b -> b
  | None -> Alcotest.failf "missing bucket for scope %s" scope_name
;;

let full_search_query =
  {|query GlobalSearchAll($query: String!, $limitPerBucket: Int, $scopes: [GlobalSearchScope!]) {
      globalSearch(query: $query, limitPerBucket: $limitPerBucket, scopes: $scopes) {
        query
        limitPerBucket
        scopes
        totalHitCount
        buckets {
          scope
          status
          hitCount
          truncated
          searchedRootCount
          unsearchedSandboxCount
          hits {
            __typename
            ... on GlobalSearchBoardPostHit {
              nodeId postId title snippet author hearth visibility replyCount updatedAt
            }
            ... on GlobalSearchBoardCommentHit {
              nodeId commentId postId postTitle offset author snippet createdAt
            }
            ... on GlobalSearchWikiHit {
              nodeId slug title summary snippet snippetLine score updated tags
            }
            ... on GlobalSearchTaskHit {
              nodeId taskId title snippet status priority assignee updatedAt
            }
            ... on GlobalSearchGoalHit {
              nodeId goalId title snippet phase priority updatedAt
            }
            ... on GlobalSearchFileHit {
              repositoryId repositoryName path matchedLine snippet matchKind
            }
            ... on GlobalSearchMemoHit {
              repositoryId repositoryName path memoLine author kind text
            }
          }
        }
        degradedBuckets { scope reason message }
        unsearchedSandboxes { keeper backend reason message }
      }
    }|}
;;

(* ------------------------------------------------------------------------- *)
(* 1. All 7 scopes, scope filtering, query bounds, confidential exclusions   *)
(* ------------------------------------------------------------------------- *)

let test_all_scopes_filtering_and_secret_exclusions () =
  with_search_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  (* Board post + comment *)
  let post_id =
    match
      Board_dispatch.create_post ~author:"alice" ~title:"Aurora rollout plan"
        ~content:"Ship aurora global search safely" ~post_kind:Board.Human_post
        ~visibility:Board.Public ~hearth:"ops" ()
    with
    | Ok post -> Board.Post_id.to_string post.id
    | Error failure -> Alcotest.fail (Board.Post_publication_failure.to_string failure)
  in
  ignore
    (match
       Board_dispatch.add_comment ~reader:(member_reader "alice") ~post_id
         ~author:"bob" ~content:"Aurora comment verification passed" ()
     with
     | Ok c -> c
     | Error err -> Alcotest.fail (Board.show_board_error err));
  (* Wiki page *)
  (match
     Wiki_page_save.save ~now:1_700_000_000. ~config ~actor:"tester" ~slug:"aurora-guide"
       { Wiki_page_save.expected_sha256 = None
       ; expected_revision = None
       ; title = Some "Aurora Guide"
       ; summary = Some "Aurora architecture overview"
       ; source = Some Wiki_page.Research
       ; tags = Some [ "search"; "ops" ]
       ; body = "Aurora runbook details\nSecond line"
       ; note = None
       }
   with
   | Wiki_page_save.Saved _ -> ()
   | Wiki_page_save.Conflict_cas _
   | Wiki_page_save.Validation_failed _
   | Wiki_page_save.Unavailable _ ->
     Alcotest.fail "wiki fixture save failed");
  (* Task *)
  ignore
    (Masc_test_deps.add_task config ~title:"Build aurora indexer" ~priority:1
       ~description:"Keep aurora search bounded");
  (* Goal *)
  let done_measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "measure" (Goal_measure.make_label "Aurora search verified"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester")
         ~id:"goal-aurora" ~title:"Ship aurora search" ~measure:done_measure
         ~procedure:"Run aurora acceptance tests" ~priority:1 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  (* Host checkout repository with files, memos, secrets, noise, and symlink *)
  let repo_rel = "repos/alpha" in
  let repo_abs = Filename.concat base_path repo_rel in
  write_file (Filename.concat repo_abs "src/aurora_mod.ml")
    "(* masc(alice) decision: keep aurora bounded *)\nlet aurora_value = 42\n";
  write_file (Filename.concat repo_abs "docs/notes.md")
    "<!-- masc(bob) question: aurora latency? -->\nPlain doc line.\n";
  write_file (Filename.concat repo_abs ".env")
    "AURORA_SECRET=must-not-leak\n";
  write_file (Filename.concat repo_abs ".ssh/id_rsa")
    "aurora ssh key must-not-leak\n";
  write_file (Filename.concat repo_abs "credentials.json")
    "{\"aurora\": \"secret-must-not-leak\"}\n";
  write_file (Filename.concat repo_abs ".git/config")
    "aurora git config must-not-leak\n";
  write_file (Filename.concat repo_abs "_build/aurora_gen.ml")
    "(* masc(bot): aurora build artifact *)\nlet aurora_build = 1\n";
  let external_secret = Filename.concat base_path "outside_aurora_secret.ml" in
  write_file external_secret "(* masc(eve): aurora symlink escape *)\nlet aurora_escape = 1\n";
  Unix.symlink external_secret (Filename.concat repo_abs "src/linked_aurora.ml");
  register_repo ~base_path ~id:"repo-alpha" ~name:"Alpha Repo" ~local_path:repo_rel;
  (* Execute full search across all 7 scopes *)
  let resp =
    exec_ok ~config
      ~variables_json:(`Assoc [ "query", `String "aurora" ])
      full_search_query
  in
  Alcotest.(check (list string)) "no errors" [] (error_messages resp);
  let gs = resp |> member "data" |> member "globalSearch" in
  Alcotest.(check string) "query trimmed" "aurora" (gs |> member "query" |> to_string);
  Alcotest.(check (list string)) "all 7 scopes in order"
    [ "BOARD_POSTS"; "BOARD_COMMENTS"; "WIKI"; "TASKS"; "GOALS"; "FILES"; "MEMOS" ]
    (gs |> member "scopes" |> to_list |> List.map to_string);
  Alcotest.(check int) "no degraded buckets" 0
    (gs |> member "degradedBuckets" |> to_list |> List.length);
  Alcotest.(check int) "no unsearched sandboxes" 0
    (gs |> member "unsearchedSandboxes" |> to_list |> List.length);
  let buckets = gs |> member "buckets" |> to_list in
  let check_scope scope_name expected_typename =
    let bucket = find_bucket buckets scope_name in
    Alcotest.(check string) (scope_name ^ " status OK") "OK"
      (bucket |> member "status" |> to_string);
    Alcotest.(check int) (scope_name ^ " searchedRootCount") 1
      (bucket |> member "searchedRootCount" |> to_int);
    Alcotest.(check int) (scope_name ^ " unsearchedSandboxCount") 0
      (bucket |> member "unsearchedSandboxCount" |> to_int);
    let hits = bucket |> member "hits" |> to_list in
    Alcotest.(check bool) (scope_name ^ " has hit") true (List.length hits >= 1);
    Alcotest.(check string) (scope_name ^ " hit typename") expected_typename
      (List.hd hits |> member "__typename" |> to_string);
    hits
  in
  let post_hits = check_scope "BOARD_POSTS" "GlobalSearchBoardPostHit" in
  Alcotest.(check string) "board post id" post_id
    (List.hd post_hits |> member "postId" |> to_string);
  let comment_hits = check_scope "BOARD_COMMENTS" "GlobalSearchBoardCommentHit" in
  Alcotest.(check int) "board comment offset" 0
    (List.hd comment_hits |> member "offset" |> to_int);
  let wiki_hits = check_scope "WIKI" "GlobalSearchWikiHit" in
  Alcotest.(check string) "wiki slug" "aurora-guide"
    (List.hd wiki_hits |> member "slug" |> to_string);
  ignore (check_scope "TASKS" "GlobalSearchTaskHit");
  let goal_hits = check_scope "GOALS" "GlobalSearchGoalHit" in
  Alcotest.(check string) "goal id" "goal-aurora"
    (List.hd goal_hits |> member "goalId" |> to_string);
  let file_hits = check_scope "FILES" "GlobalSearchFileHit" in
  let file_paths =
    List.map (fun h -> h |> member "path" |> to_string) file_hits
  in
  Alcotest.(check bool) "host source file matched" true
    (List.mem "src/aurora_mod.ml" file_paths);
  List.iter
    (fun forbidden ->
      Alcotest.(check bool) ("confidential/noise/symlink excluded: " ^ forbidden) false
        (List.exists (fun p -> String_util.contains_substring p forbidden) file_paths))
    [ ".env"; ".ssh"; "credentials"; ".git"; "_build"; "linked_aurora"; "outside_aurora" ];
  let memo_hits = check_scope "MEMOS" "GlobalSearchMemoHit" in
  Alcotest.(check int) "exactly 2 host memos (excluding _build & symlink)" 2
    (List.length memo_hits);
  let memo_kinds =
    List.map (fun h -> h |> member "kind" |> to_string) memo_hits
    |> List.sort String.compare
  in
  Alcotest.(check (list string)) "memo kinds from Ide_memo" [ "DECISION"; "QUESTION" ]
    memo_kinds;
  (* Explicit scope filtering (:file / ~memo) + limitPerBucket truncation *)
  let memo_only =
    exec_ok ~config
      ~variables_json:
        (`Assoc
          [ "query", `String "aurora"
          ; "limitPerBucket", `Int 1
          ; "scopes", `List [ `String "MEMOS" ]
          ])
      full_search_query
    |> member "data" |> member "globalSearch"
  in
  Alcotest.(check (list string)) "only MEMOS scope" [ "MEMOS" ]
    (memo_only |> member "scopes" |> to_list |> List.map to_string);
  let memo_bucket = find_bucket (memo_only |> member "buckets" |> to_list) "MEMOS" in
  Alcotest.(check int) "limitPerBucket caps to 1" 1 (memo_bucket |> member "hitCount" |> to_int);
  Alcotest.(check bool) "truncated flag true" true (memo_bucket |> member "truncated" |> to_bool);
  Alcotest.(check string) "truncated status" "TRUNCATED"
    (memo_bucket |> member "status" |> to_string);
  let degraded_reasons =
    memo_only |> member "degradedBuckets" |> to_list
    |> List.map (fun d -> d |> member "reason" |> to_string)
  in
  Alcotest.(check (list string)) "degradedBuckets records TRUNCATED" [ "TRUNCATED" ]
    degraded_reasons;
  (* Blank and oversized queries refused *)
  let blank_resp =
    exec_ok ~config
      ~variables_json:(`Assoc [ "query", `String "   " ])
      full_search_query
  in
  Alcotest.(check bool) "blank query errors" true (error_messages blank_resp <> []);
  let too_long_resp =
    exec_ok ~config
      ~variables_json:(`Assoc [ "query", `String (String.make 205 'a') ])
      full_search_query
  in
  Alcotest.(check bool) "oversized query errors" true (error_messages too_long_resp <> [])
;;

(* ------------------------------------------------------------------------- *)
(* 2. Privacy / RBAC isolation (Board_access Direct & Person Keeper gate)    *)
(* ------------------------------------------------------------------------- *)

let test_privacy_and_rbac_isolation () =
  with_search_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ "op-keeper" ]
  @@ fun fx ->
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"alice-keeper" ~engine_name:"alice-keeper";
  seed_keeper_toml ~base_path ~name:"alice-keeper" ~profile:"microvm" ();
  seed_keeper_toml ~base_path ~name:"op-keeper" ~profile:"microvm" ();
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> Alcotest.fail "Authz_zone.read failed"
  in
  let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  let admin_caller = auth_session_caller ~trusted ~fx fx.admin_session in
  let alice_caller = auth_session_caller ~trusted ~fx fx.worker_session in
  let player_caller =
    auth_session_caller ~access:(Route_access.Permission Masc_domain.CanPlayMachine)
      ~trusted ~fx fx.player_session
  in
  let alice_actor = Masc_test_rbac_fixture.worker_actor fx in
  let alice_reader = Keeper_access.board_reader ~state:authz_state alice_caller in
  let admin_reader = Keeper_access.board_reader ~state:authz_state admin_caller in
  let bob_caller = make_worker_caller ~actor:"user-bob-other" ~narrowing:Auth.Unnarrowed () in
  let bob_reader = Keeper_access.board_reader ~state:authz_state bob_caller in
  let reads_keeper_for caller keeper =
    Keeper_access.check ~state:authz_state ~caller:(Keeper_access.Caller caller)
      ~scope:Keeper_access_scope.Private_read ~keeper
  in
  (* Alice's Direct post to her Person Keeper + Direct comment *)
  let direct_post_id =
    match
      Board_dispatch.create_post ~author:alice_actor
        ~title:"Private zebra directive"
        ~content:"zebra secret for @alice-keeper"
        ~post_kind:Board.Human_post ~visibility:Board.Direct ()
    with
    | Ok post -> Board.Post_id.to_string post.id
    | Error failure -> Alcotest.fail (Board.Post_publication_failure.to_string failure)
  in
  ignore
    (match
       Board_dispatch.add_comment ~reader:alice_reader ~post_id:direct_post_id
         ~author:alice_actor ~content:"zebra private comment follow-up" ()
     with
     | Ok c -> c
     | Error err -> Alcotest.fail (Board.show_board_error err));
  (* Person Keeper authored Direct post addressed to itself *)
  ignore
    (match
       Board_dispatch.create_post ~author:"alice-keeper"
         ~title:"Person keeper zebra journal"
         ~content:"zebra keeper note @alice-keeper"
         ~post_kind:Board.Automation_post ~visibility:Board.Direct ()
     with
     | Ok post -> post
     | Error failure -> Alcotest.fail (Board.Post_publication_failure.to_string failure));
  let search_as caller board_reader =
    exec_ok ~config ~caller ~board_reader ~authz_state
      ~reads_keeper:(reads_keeper_for caller)
      ~variables_json:(`Assoc [ "query", `String "zebra" ])
      full_search_query
    |> member "data" |> member "globalSearch"
  in
  (* Alice sees BOTH Direct posts, her Direct comment, and her own Person Keeper *)
  let alice_gs = search_as alice_caller alice_reader in
  let alice_buckets = alice_gs |> member "buckets" |> to_list in
  Alcotest.(check int) "Alice sees 2 Direct posts" 2
    (find_bucket alice_buckets "BOARD_POSTS" |> member "hitCount" |> to_int);
  Alcotest.(check int) "Alice sees 1 Direct comment" 1
    (find_bucket alice_buckets "BOARD_COMMENTS" |> member "hitCount" |> to_int);
  let alice_sandboxes =
    alice_gs |> member "unsearchedSandboxes" |> to_list
    |> List.map (fun s -> s |> member "keeper" |> to_string)
  in
  Alcotest.(check bool) "Alice sees her own Person Keeper sandbox" true
    (List.mem "alice-keeper" alice_sandboxes);
  (* Admin MUST NEVER see Alice's Person Keeper Direct posts/comments or sandbox *)
  let admin_gs = search_as admin_caller admin_reader in
  let admin_buckets = admin_gs |> member "buckets" |> to_list in
  Alcotest.(check int) "Admin gets 0 Direct post hits" 0
    (find_bucket admin_buckets "BOARD_POSTS" |> member "hitCount" |> to_int);
  Alcotest.(check bool) "Admin BOARD_POSTS not truncated" false
    (find_bucket admin_buckets "BOARD_POSTS" |> member "truncated" |> to_bool);
  Alcotest.(check int) "Admin gets 0 Direct comment hits" 0
    (find_bucket admin_buckets "BOARD_COMMENTS" |> member "hitCount" |> to_int);
  Alcotest.(check bool) "Admin BOARD_COMMENTS not truncated" false
    (find_bucket admin_buckets "BOARD_COMMENTS" |> member "truncated" |> to_bool);
  Alcotest.(check int) "Admin totalHitCount has 0 leakage" 0
    (admin_gs |> member "totalHitCount" |> to_int);
  let admin_sandboxes =
    admin_gs |> member "unsearchedSandboxes" |> to_list
    |> List.map (fun s -> s |> member "keeper" |> to_string)
  in
  Alcotest.(check bool) "Admin does NOT learn Alice's Person Keeper exists" false
    (List.mem "alice-keeper" admin_sandboxes);
  Alcotest.(check bool) "Admin sees Operator Keeper sandbox" true
    (List.mem "op-keeper" admin_sandboxes);
  (* Bob (another Worker) gets 0 Direct post/comment hits, 0 count leakage, 0 keeper leakage *)
  let bob_gs = search_as bob_caller bob_reader in
  let bob_buckets = bob_gs |> member "buckets" |> to_list in
  Alcotest.(check int) "Bob gets 0 Direct post hits" 0
    (find_bucket bob_buckets "BOARD_POSTS" |> member "hitCount" |> to_int);
  Alcotest.(check int) "Bob gets 0 Direct comment hits" 0
    (find_bucket bob_buckets "BOARD_COMMENTS" |> member "hitCount" |> to_int);
  Alcotest.(check int) "Bob totalHitCount has 0 leakage" 0
    (bob_gs |> member "totalHitCount" |> to_int);
  let bob_sandboxes =
    bob_gs |> member "unsearchedSandboxes" |> to_list
    |> List.map (fun s -> s |> member "keeper" |> to_string)
  in
  Alcotest.(check bool) "Bob does NOT learn Alice's Person Keeper exists" false
    (List.mem "alice-keeper" bob_sandboxes);
  (* Service caller gets UNAUTHORIZED bucket status on Board scopes *)
  let service_caller : Auth_gate.authenticated =
    { principal =
        Authz_types.Principal.Service
          (id_or_fail "svc_id" (Authz_types.Service_id.of_string "svc-search-1"))
    ; binding = Auth_gate.Session (id_or_fail "sess" (Authz_types.Session_id.of_string "sess-svc"))
    ; pat_binding = Authz_types.Pat_binding.Not_pat
    ; role = Masc_domain.Worker
    ; narrowing = Auth.Unnarrowed
    }
  in
  let svc_gs =
    exec_ok ~config ~caller:service_caller ~board_reader:Board_access.Anonymous
      ~reads_keeper:(fun _ -> false)
      ~variables_json:
        (`Assoc
          [ "query", `String "zebra"
          ; "scopes", `List [ `String "BOARD_POSTS"; `String "BOARD_COMMENTS"; `String "WIKI" ]
          ])
      full_search_query
    |> member "data" |> member "globalSearch"
  in
  let svc_buckets = svc_gs |> member "buckets" |> to_list in
  Alcotest.(check string) "Service BOARD_POSTS UNAUTHORIZED" "UNAUTHORIZED"
    (find_bucket svc_buckets "BOARD_POSTS" |> member "status" |> to_string);
  Alcotest.(check string) "Service BOARD_COMMENTS UNAUTHORIZED" "UNAUTHORIZED"
    (find_bucket svc_buckets "BOARD_COMMENTS" |> member "status" |> to_string);
  Alcotest.(check string) "Service WIKI allowed" "OK"
    (find_bucket svc_buckets "WIKI" |> member "status" |> to_string);
  let svc_degraded =
    svc_gs |> member "degradedBuckets" |> to_list
    |> List.map (fun d ->
         (d |> member "scope" |> to_string, d |> member "reason" |> to_string))
  in
  Alcotest.(check (list (pair string string))) "Service degradedBuckets records UNAUTHORIZED"
    [ "BOARD_POSTS", "UNAUTHORIZED"; "BOARD_COMMENTS", "UNAUTHORIZED" ]
    svc_degraded;
  (* Player and narrowed worker lacking CanReadState are denied at Query.globalSearch *)
  let player_resp =
    exec_ok ~config ~caller:player_caller ~authz_state
      ~variables_json:(`Assoc [ "query", `String "zebra" ])
      full_search_query
  in
  Alcotest.(check bool) "Player denied on Query.globalSearch" true
    (error_messages player_resp <> []);
  let ps_id =
    id_or_fail "ps_id" (Authz_types.Permission_set_id.of_string "ps-no-read")
  in
  let narrowed_worker =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           { permission_set_id = ps_id
           ; name = "no-read"
           ; permissions = Authz_permission_set_event.Permissions.of_list [ Masc_domain.CanVote ]
           })
      ()
  in
  let narrowed_resp =
    exec_ok ~config ~caller:narrowed_worker
      ~variables_json:(`Assoc [ "query", `String "zebra" ])
      full_search_query
  in
  Alcotest.(check bool) "Narrowed worker lacking CanReadState denied" true
    (error_messages narrowed_resp <> [])
;;

(* ------------------------------------------------------------------------- *)
(* 3. Stopped/unsearched sandbox honesty, caps, timeout, and cancellation    *)
(* ------------------------------------------------------------------------- *)

let test_stopped_sandboxes_caps_timeout_and_cancellation () =
  with_search_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  seed_keeper_toml ~base_path ~name:"bad-profile" ~profile:"bogus_profile" ();
  seed_keeper_toml ~base_path ~name:"microvm-stopped" ~profile:"microvm" ();
  seed_keeper_toml ~base_path ~name:"ssh-worker" ~profile:"remote_ssh"
    ~remote_endpoint:"gpu-box" ();
  (* No host checkouts registered -> FILES & MEMOS must report UNSEARCHED, not OK *)
  let unsearched_gs =
    exec_ok ~config
      ~variables_json:
        (`Assoc
          [ "query", `String "needle"
          ; "scopes", `List [ `String "FILES"; `String "MEMOS" ]
          ])
      full_search_query
    |> member "data" |> member "globalSearch"
  in
  let buckets = unsearched_gs |> member "buckets" |> to_list in
  List.iter
    (fun scope_name ->
      let bucket = find_bucket buckets scope_name in
      Alcotest.(check string) (scope_name ^ " is UNSEARCHED when only sandboxes exist")
        "UNSEARCHED" (bucket |> member "status" |> to_string);
      Alcotest.(check int) (scope_name ^ " searchedRootCount = 0") 0
        (bucket |> member "searchedRootCount" |> to_int);
      Alcotest.(check int) (scope_name ^ " unsearchedSandboxCount = 3") 3
        (bucket |> member "unsearchedSandboxCount" |> to_int))
    [ "FILES"; "MEMOS" ];
  let sandboxes =
    unsearched_gs |> member "unsearchedSandboxes" |> to_list
    |> List.map (fun s ->
         ( s |> member "keeper" |> to_string
         , s |> member "backend" |> to_string
         , s |> member "reason" |> to_string ))
  in
  Alcotest.(check (list (triple string string string))) "unsearchedSandboxes exact"
    [ "bad-profile", "UNKNOWN", "PROFILE_UNREADABLE"
    ; "microvm-stopped", "MICRO_VM", "STOPPED_VM_NOT_BOOTED"
    ; "ssh-worker", "REMOTE_SSH", "ENDPOINT_OWNED_TREE"
    ]
    sandboxes;
  let degraded_pairs =
    unsearched_gs |> member "degradedBuckets" |> to_list
    |> List.map (fun d ->
         (d |> member "scope" |> to_string, d |> member "reason" |> to_string))
  in
  Alcotest.(check (list (pair string string))) "degradedBuckets reports SANDBOX_UNSEARCHED"
    [ "FILES", "SANDBOX_UNSEARCHED"; "MEMOS", "SANDBOX_UNSEARCHED" ]
    degraded_pairs;
  (* Now add a host checkout; host matches are found while sandboxes stay reported unsearched *)
  let repo_rel = "repos/host-main" in
  let repo_abs = Filename.concat base_path repo_rel in
  write_file (Filename.concat repo_abs "a.ml")
    "(* masc(alpha) bookmark: needle in a *)\nlet needle_a = 1\n";
  write_file (Filename.concat repo_abs "b.ml")
    "let needle_b = \"longer content exceeding tiny byte cap\"\n";
  write_file (Filename.concat repo_abs "c.ml")
    "let needle_c = 3\n";
  write_file (Filename.concat repo_abs "d_cut.ts")
    "// masc(alpha): needle first line\n// masc(beta): needle second line cut here\n";
  register_repo ~base_path ~id:"host-main" ~name:"Host Main" ~local_path:repo_rel;
  let mixed_gs =
    exec_ok ~config
      ~variables_json:
        (`Assoc
          [ "query", `String "needle"
          ; "scopes", `List [ `String "FILES"; `String "MEMOS" ]
          ])
      full_search_query
    |> member "data" |> member "globalSearch"
  in
  let mixed_buckets = mixed_gs |> member "buckets" |> to_list in
  let files_b = find_bucket mixed_buckets "FILES" in
  Alcotest.(check int) "host checkout searched" 1
    (files_b |> member "searchedRootCount" |> to_int);
  Alcotest.(check int) "unsearchedSandboxCount still 3" 3
    (files_b |> member "unsearchedSandboxCount" |> to_int);
  Alcotest.(check bool) "host file matches found" true
    (files_b |> member "hitCount" |> to_int >= 1);
  let memos_b = find_bucket mixed_buckets "MEMOS" in
  Alcotest.(check int) "host memo matches found" 3
    (memos_b |> member "hitCount" |> to_int);
  (* Direct Global_search.search tests for file cap, byte cap, mid-line memo cut, timeout, store failure, cancellation *)
  let base_reader : Global_search.reader =
    { base_path
    ; is_human_member = true
    ; board_reader = member_reader "tester"
    ; reads_keeper = (fun _ -> true)
    ; load_tasks = (fun () -> Ok [])
    ; load_goals = (fun () -> Ok [])
    }
  in
  let file_cap_res =
    ok_or_fail "file cap"
      (Global_search.search
         ~limits:{ Global_search.default_limits with max_files_scanned = 1 }
         ~scopes:[ Global_search.Files ] ~reader:base_reader ~query:"needle" ()
       |> Result.map_error Global_search.query_error_to_string)
  in
  Alcotest.(check bool) "FILE_CAP_REACHED reported" true
    (List.exists
       (fun (d : Global_search.degraded_bucket) ->
         d.db_reason = Global_search.Reason_file_cap_reached)
       file_cap_res.gs_degraded_buckets);
  let byte_cap_res =
    ok_or_fail "byte cap"
      (Global_search.search
         ~limits:{ Global_search.default_limits with max_total_bytes_scanned = 12 }
         ~scopes:[ Global_search.Files ] ~reader:base_reader ~query:"needle" ()
       |> Result.map_error Global_search.query_error_to_string)
  in
  Alcotest.(check bool) "BYTE_CAP_REACHED reported" true
    (List.exists
       (fun (d : Global_search.degraded_bucket) ->
         d.db_reason = Global_search.Reason_byte_cap_reached)
       byte_cap_res.gs_degraded_buckets);
  (* Mid-line byte-cap cut on d_cut.ts (line 1 = 34 bytes incl. LF; cut at 58 bytes drops partial line 2).
     Per-file truncation must report FILE_TRUNCATED, NOT total BYTE_CAP_REACHED. *)
  let mid_line_memo_res =
    ok_or_fail "mid-line memo per-file cap"
      (Global_search.search
         ~limits:{ Global_search.default_limits with max_single_file_bytes = 58 }
         ~scopes:[ Global_search.Memos ] ~reader:base_reader ~query:"needle" ()
       |> Result.map_error Global_search.query_error_to_string)
  in
  Alcotest.(check bool) "mid-line memo cut reports FILE_TRUNCATED" true
    (List.exists
       (fun (d : Global_search.degraded_bucket) ->
         d.db_reason = Global_search.Reason_file_truncated)
       mid_line_memo_res.gs_degraded_buckets);
  Alcotest.(check bool) "mid-line memo cut does NOT misreport BYTE_CAP_REACHED" false
    (List.exists
       (fun (d : Global_search.degraded_bucket) ->
         d.db_reason = Global_search.Reason_byte_cap_reached)
       mid_line_memo_res.gs_degraded_buckets);
  let d_cut_memo_texts =
    mid_line_memo_res.gs_buckets
    |> List.concat_map (fun (b : Global_search.bucket) -> b.bk_hits)
    |> List.filter_map (function
         | Global_search.Hit_memo m when String.equal m.mm_path "d_cut.ts" ->
           Some m.mm_text
         | Global_search.Hit_memo _
         | Global_search.Hit_board_post _
         | Global_search.Hit_board_comment _
         | Global_search.Hit_wiki _
         | Global_search.Hit_task _
         | Global_search.Hit_goal _
         | Global_search.Hit_file _ ->
           None)
  in
  Alcotest.(check (list string)) "mid-line cut keeps complete line 1 and drops truncated line 2"
    [ "needle first line" ] d_cut_memo_texts;
  let ticks = ref 0 in
  let advancing_now () =
    incr ticks;
    if !ticks = 1 then 100.0 else 200.0
  in
  let timeout_res =
    ok_or_fail "timeout"
      (Global_search.search
         ~limits:{ Global_search.default_limits with deadline_sec = 5.0 }
         ~now:advancing_now ~scopes:[ Global_search.Files ] ~reader:base_reader
         ~query:"needle" ()
       |> Result.map_error Global_search.query_error_to_string)
  in
  Alcotest.(check bool) "TIMEOUT reported" true
    (List.exists
       (fun (d : Global_search.degraded_bucket) ->
         d.db_reason = Global_search.Reason_timeout)
       timeout_res.gs_degraded_buckets);
  let degraded_tasks_res =
    ok_or_fail "store unavailable"
      (Global_search.search ~scopes:[ Global_search.Tasks; Global_search.Goals ]
         ~reader:{ base_reader with load_tasks = (fun () -> Error "backlog unavailable") }
         ~query:"needle" ()
       |> Result.map_error Global_search.query_error_to_string)
  in
  Alcotest.(check bool) "STORE_UNAVAILABLE reported for TASKS" true
    (List.exists
       (fun (d : Global_search.degraded_bucket) ->
         d.db_scope = Global_search.Tasks
         && d.db_reason = Global_search.Reason_store_unavailable)
       degraded_tasks_res.gs_degraded_buckets);
  (* Cancellation propagation: Eio.Cancel.Cancelled must never be swallowed *)
  let cancelled_propagated =
    try
      ignore
        (Global_search.search ~scopes:[ Global_search.Tasks ]
           ~reader:
             { base_reader with
               load_tasks =
                 (fun () ->
                   raise
                     (Eio.Cancel.Cancelled (Failure "synthetic cancellation")))
             }
           ~query:"needle" ()
         : (Global_search.result_bundle, Global_search.query_error) result);
      false
    with
    | Eio.Cancel.Cancelled _ -> true
  in
  Alcotest.(check bool) "Eio.Cancel.Cancelled propagates" true cancelled_propagated
;;

(* ------------------------------------------------------------------------- *)
(* 4. Git-aware checkout search (.gitignore, deep reachability, fair budget) *)
(* ------------------------------------------------------------------------- *)

let git_or_fail ~cwd args =
  match Repo_git.run_git ~cwd args with
  | Ok _ -> ()
  | Error detail ->
    Alcotest.failf "git %s failed: %s" (String.concat " " args) detail
;;

let test_git_checkout_gitignore_deep_reachability_and_fair_budgets () =
  (* Shared confidential-path SSOT parity between Workspace_confidential_path
     and Server_routes_http_routes_workspace (including *.env suffix). *)
  List.iter
    (fun (name, expected) ->
      Alcotest.(check bool) ("Workspace_confidential_path: " ^ name) expected
        (Workspace_confidential_path.component_is_confidential name);
      Alcotest.(check bool) ("Server workspace route parity: " ^ name) expected
        (Server_routes_http_routes_workspace.component_is_confidential name))
    [ ".env", true
    ; ".env.local", true
    ; ".ENV", true
    ; "prod.env", true
    ; "PROD.ENV", true
    ; ".git", true
    ; ".masc", true
    ; ".masc-owner", true
    ; ".ssh", true
    ; "credentials.json", true
    ; "env.ml", false
    ; "target.ml", false
    ; "node_modules", false
    ; "_build", false
    ; "dist", false
    ];
  (* Part A & B: git checkout respects .gitignore, blocks tracked confidential
     files and symlinks, reaches deep files past shallow file/byte caps, and
     uses independent per-bucket deadlines. *)
  (with_search_workspace @@ fun ~base_path ~config ->
   let open Yojson.Safe.Util in
   let repo_rel = "repos/git-main" in
   let repo_abs = Filename.concat base_path repo_rel in
   mkdir_p repo_abs;
   git_or_fail ~cwd:repo_abs [ "init"; "-b"; "main" ];
   write_file (Filename.concat repo_abs ".gitignore")
     "certs/*.key\ncerts/*.pem\ntrace.csexp\n_build_alt/\n*.env\n";
   write_file (Filename.concat repo_abs "certs/secret.key")
     "(* masc(eve): zephyr deep private key *)\nzephyr deep private key\n";
   write_file (Filename.concat repo_abs "certs/server.pem")
     "(* masc(eve): zephyr deep cert *)\nzephyr deep cert\n";
   write_file (Filename.concat repo_abs "trace.csexp")
     "(* masc(eve): zephyr deep api key *)\nzephyr deep trace env\n";
   write_file (Filename.concat repo_abs "_build_alt/leaked.ml")
     "(* masc(eve): zephyr deep build leak *)\nlet zephyr_deep = 1\n";
   write_file (Filename.concat repo_abs "infrastructure/prod.env")
     "# masc(eve): zephyr deep prod secret\nZEPHYR_DEEP_TOKEN=secret\n";
   (* Tracked confidential files must ALSO be filtered out after git ls-files/grep *)
   write_file (Filename.concat repo_abs "config/prod.env")
     "# masc(eve): zephyr deep tracked prod env\nZEPHYR_DEEP_TRACKED=secret\n";
   write_file (Filename.concat repo_abs ".ssh/id_zephyr")
     "# masc(eve): zephyr deep tracked ssh key\nzephyr deep ssh\n";
   git_or_fail ~cwd:repo_abs [ "add"; "--force"; "--"; "config/prod.env"; ".ssh/id_zephyr" ];
   (* Outside symlink must never leak *)
   let outside_file = Filename.concat base_path "outside_zephyr_secret.ml" in
   write_file outside_file
     "(* masc(eve): zephyr deep outside *)\nlet zephyr_deep_outside = 1\n";
   mkdir_p (Filename.concat repo_abs "src");
   Unix.symlink outside_file (Filename.concat repo_abs "src/escape_zephyr.ml");
   (* 10 shallow filler files + 1 deep nested target *)
   for i = 0 to 9 do
     write_file
       (Filename.concat repo_abs (Printf.sprintf "%02d_shallow.ml" i))
       (Printf.sprintf "let filler_%02d = %S\n" i (String.make 160 'x'))
   done;
   write_file (Filename.concat repo_abs "lib/deep/nested/zephyr_target.ml")
     "(* masc(alice) decision: zephyr deep architecture target *)\nlet zephyr_deep_value = 99\n";
   (* Multi-term git grep regression: 25 lines with ONLY the longest term ("zephyr"),
      exceeding git grep's -m 20 per-file cap, followed by line 26 matching ALL terms. *)
   let multi_term_lines =
     List.init 25 (fun i -> Printf.sprintf "let zephyr_only_line_%02d = %d" (i + 1) (i + 1))
     @ [ "let zephyr_and_deep_target = \"zephyr deep match on line 26\"" ]
   in
   write_file (Filename.concat repo_abs "lib/deep/nested/multi_term_after_25.ml")
     (String.concat "\n" multi_term_lines ^ "\n");
   (* Leading-dash multi-term literal query regression (--and, -flag passed after -e) *)
   write_file (Filename.concat repo_abs "lib/deep/nested/flag_literal.ml")
     "let flag_sample = \"--and -flag literal token\"\n";
   (* "rc" is in every "src" line, and 25 of them pass git's 20 rows for a file. *)
   write_file (Filename.concat repo_abs "lib/deep/nested/short_word_after_25.ml")
     (String.concat "\n"
        (List.init 25 (fun i -> Printf.sprintf "let src_%02d = %d" i i)
         @ [ "let rc_note = \"the RC is ready\"" ])
      ^ "\n");
   register_repo ~base_path ~id:"git-main" ~name:"Git Main" ~local_path:repo_rel;
   let base_reader : Global_search.reader =
     { base_path
     ; is_human_member = true
     ; board_reader = member_reader "tester"
     ; reads_keeper = (fun _ -> true)
     ; load_tasks = (fun () -> Ok [])
     ; load_goals = (fun () -> Ok [])
     }
   in
   let tight_limits =
     { Global_search.default_limits with
       max_files_scanned = 2
     ; max_total_bytes_scanned = 256
     }
   in
   let deep_res =
     ok_or_fail "git deep multi-token search"
       (Global_search.search ~limits:tight_limits
          ~scopes:[ Global_search.Files; Global_search.Memos ]
          ~reader:base_reader ~query:"zephyr deep" ()
        |> Result.map_error Global_search.query_error_to_string)
   in
   let find_direct_bucket scope =
     match
       List.find_opt
         (fun (b : Global_search.bucket) -> b.bk_scope = scope)
         deep_res.gs_buckets
     with
     | Some b -> b
     | None -> Alcotest.fail "missing expected direct bucket"
   in
   let files_bucket = find_direct_bucket Global_search.Files in
   Alcotest.(check int) "git FILES searchedRootCount" 1 files_bucket.bk_searched_root_count;
   Alcotest.(check bool) "git FILES status OK (no false FILE_TRUNCATED/FILE_CAP_REACHED)" true
     (files_bucket.bk_status = Global_search.Bucket_ok);
   let matched_file_paths =
     List.filter_map
       (function
         | Global_search.Hit_file f -> Some f.fl_path
         | Global_search.Hit_board_post _
         | Global_search.Hit_board_comment _
         | Global_search.Hit_wiki _
         | Global_search.Hit_task _
         | Global_search.Hit_goal _
         | Global_search.Hit_memo _ ->
           None)
       files_bucket.bk_hits
   in
   Alcotest.(check bool) "deep git file found despite max_files_scanned=2" true
     (List.mem "lib/deep/nested/zephyr_target.ml" matched_file_paths);
   Alcotest.(check bool) "multi-term hit on line 26 found after 25 single-term lines" true
     (List.exists
        (function
          | Global_search.Hit_file f ->
            String.equal f.fl_path "lib/deep/nested/multi_term_after_25.ml"
            && f.fl_match_kind = Global_search.Match_content
            && f.fl_line = Some 26
          | Global_search.Hit_board_post _
          | Global_search.Hit_board_comment _
          | Global_search.Hit_wiki _
          | Global_search.Hit_task _
          | Global_search.Hit_goal _
          | Global_search.Hit_memo _ ->
            false)
        files_bucket.bk_hits);
   List.iter
     (fun forbidden ->
       Alcotest.(check bool) ("git FILES never leaks " ^ forbidden) false
         (List.exists (fun p -> String_util.contains_substring p forbidden) matched_file_paths))
     [ "certs"; "trace.csexp"; "_build_alt"; ".env"; ".ssh"; "escape_zephyr" ];
   (* Leading-dash tokens (--and -flag) stay literal patterns after -e *)
   let flag_res =
     ok_or_fail "git leading-dash multi-term search"
       (Global_search.search ~scopes:[ Global_search.Files ] ~reader:base_reader
          ~query:"--and -flag" ()
        |> Result.map_error Global_search.query_error_to_string)
   in
   let flag_bucket = List.hd flag_res.gs_buckets in
   Alcotest.(check bool) "leading-dash multi-term search returns OK" true
     (flag_bucket.bk_status = Global_search.Bucket_ok);
   Alcotest.(check bool) "leading-dash multi-term hit found on line 1" true
     (List.exists
        (function
          | Global_search.Hit_file f ->
            String.equal f.fl_path "lib/deep/nested/flag_literal.ml"
            && f.fl_match_kind = Global_search.Match_content
            && f.fl_line = Some 1
          | Global_search.Hit_board_post _
          | Global_search.Hit_board_comment _
          | Global_search.Hit_wiki _
          | Global_search.Hit_task _
          | Global_search.Hit_goal _
          | Global_search.Hit_memo _ ->
            false)
        flag_bucket.bk_hits);
   (* A term of one or two letters is a word for git too *)
   let short_word_lines query =
     let found =
       ok_or_fail "git short word search"
         (Global_search.search ~scopes:[ Global_search.Files ] ~reader:base_reader ~query ()
          |> Result.map_error Global_search.query_error_to_string)
     in
     List.concat_map
       (fun (bucket : Global_search.bucket) ->
          List.filter_map
            (function
              | Global_search.Hit_file f -> Option.map (fun line -> f.fl_path, line) f.fl_line
              | Global_search.Hit_board_post _
              | Global_search.Hit_board_comment _
              | Global_search.Hit_wiki _
              | Global_search.Hit_task _
              | Global_search.Hit_goal _
              | Global_search.Hit_memo _ -> None)
            bucket.bk_hits)
       found.gs_buckets
   in
   List.iter
     (fun query ->
       Alcotest.(check (list (pair string int))) ("the line with the word: " ^ query)
         [ "lib/deep/nested/short_word_after_25.ml", 26 ]
         (short_word_lines query))
     [ "RC"; "rc ready" ];
   let memos_bucket = find_direct_bucket Global_search.Memos in
   Alcotest.(check int) "git MEMOS searchedRootCount" 1 memos_bucket.bk_searched_root_count;
   let memo_paths =
     List.filter_map
       (function
         | Global_search.Hit_memo m ->
           Some ((m.mm_path, m.mm_line), (m.mm_author, m.mm_text))
         | Global_search.Hit_board_post _
         | Global_search.Hit_board_comment _
         | Global_search.Hit_wiki _
         | Global_search.Hit_task _
         | Global_search.Hit_goal _
         | Global_search.Hit_file _ ->
           None)
       memos_bucket.bk_hits
   in
   Alcotest.(check (list (pair (pair string int) (pair string string))))
     "git MEMOS finds only deep non-secret memo"
     [ ( ("lib/deep/nested/zephyr_target.ml", 1)
       , ("alice", "zephyr deep architecture target") )
     ]
     memo_paths;
   (* Also verify end-to-end GraphQL execution with matchedLine / memoLine *)
   let gql_resp =
     exec_ok ~config
       ~variables_json:
         (`Assoc
           [ "query", `String "zephyr_target"
           ; "scopes", `List [ `String "FILES"; `String "MEMOS" ]
           ])
       full_search_query
   in
   Alcotest.(check (list string)) "GraphQL git search has no errors" []
     (error_messages gql_resp);
   let gql_buckets =
     gql_resp |> member "data" |> member "globalSearch" |> member "buckets" |> to_list
   in
   let gql_files = find_bucket gql_buckets "FILES" |> member "hits" |> to_list in
   Alcotest.(check bool) "GraphQL FILES finds deep path match" true
     (List.exists
        (fun h ->
          String.equal (h |> member "path" |> to_string) "lib/deep/nested/zephyr_target.ml"
          && String.equal (h |> member "matchKind" |> to_string) "PATH"
          && (h |> member "matchedLine") = `Null)
        gql_files);
   let gql_memos = find_bucket gql_buckets "MEMOS" |> member "hits" |> to_list in
   Alcotest.(check bool) "GraphQL MEMOS returns memoLine=1" true
     (List.exists
        (fun h ->
          String.equal (h |> member "path" |> to_string) "lib/deep/nested/zephyr_target.ml"
          && (h |> member "memoLine" |> to_int) = 1)
        gql_memos);
   (* Verify GraphQL FILES CONTENT match returns concrete integer matchedLine = 26 *)
   let gql_content_resp =
     exec_ok ~config
       ~variables_json:
         (`Assoc
           [ "query", `String "zephyr deep"
           ; "scopes", `List [ `String "FILES" ]
           ])
       full_search_query
   in
   Alcotest.(check (list string)) "GraphQL git multi-term content search has no errors" []
     (error_messages gql_content_resp);
   let gql_content_files =
     find_bucket
       (gql_content_resp |> member "data" |> member "globalSearch" |> member "buckets" |> to_list)
       "FILES"
     |> member "hits" |> to_list
   in
   Alcotest.(check bool) "GraphQL FILES returns CONTENT match with matchedLine=26" true
     (List.exists
        (fun h ->
          String.equal (h |> member "path" |> to_string) "lib/deep/nested/multi_term_after_25.ml"
          && String.equal (h |> member "matchKind" |> to_string) "CONTENT"
          && (h |> member "matchedLine") = `Int 26)
        gql_content_files);
   (* Part B: Independent bucket deadlines — FILES timeout must NOT starve MEMOS *)
   let ticks = ref 0 in
   let files_timeout_memos_ok_clock () =
     incr ticks;
     if !ticks = 1 then 100.0 else 200.0
   in
   let indep_res =
     ok_or_fail "independent bucket deadlines"
       (Global_search.search
          ~limits:{ Global_search.default_limits with deadline_sec = 5.0 }
          ~now:files_timeout_memos_ok_clock
          ~scopes:[ Global_search.Files; Global_search.Memos ]
          ~reader:base_reader ~query:"zephyr deep" ()
        |> Result.map_error Global_search.query_error_to_string)
   in
   let indep_files =
     List.find (fun (b : Global_search.bucket) -> b.bk_scope = Global_search.Files)
       indep_res.gs_buckets
   in
   let indep_memos =
     List.find (fun (b : Global_search.bucket) -> b.bk_scope = Global_search.Memos)
       indep_res.gs_buckets
   in
   Alcotest.(check bool) "FILES timed out -> DEGRADED" true
     (indep_files.bk_status = Global_search.Bucket_degraded);
   Alcotest.(check bool) "FILES degraded reason is TIMEOUT" true
     (List.exists
        (fun (d : Global_search.degraded_bucket) ->
          d.db_scope = Global_search.Files && d.db_reason = Global_search.Reason_timeout)
        indep_res.gs_degraded_buckets);
   Alcotest.(check bool) "MEMOS got fresh deadline -> OK" true
     (indep_memos.bk_status = Global_search.Bucket_ok);
   Alcotest.(check int) "MEMOS still found its hit despite FILES timeout" 1
     indep_memos.bk_hit_count;
   Alcotest.(check bool) "MEMOS did NOT receive TIMEOUT" false
     (List.exists
        (fun (d : Global_search.degraded_bucket) ->
          d.db_scope = Global_search.Memos && d.db_reason = Global_search.Reason_timeout)
        indep_res.gs_degraded_buckets));
  (* Part C: Fair per-checkout budget prevents an early large non-git checkout
     from starving a second checkout. *)
  with_search_workspace @@ fun ~base_path:fair_base ~config:_ ->
  let repo_a_rel = "repos/a-large" in
  let repo_b_rel = "repos/b-small" in
  let repo_a_abs = Filename.concat fair_base repo_a_rel in
  let repo_b_abs = Filename.concat fair_base repo_b_rel in
  for i = 0 to 5 do
    write_file
      (Filename.concat repo_a_abs (Printf.sprintf "%02d_noise.ml" i))
      "let unrelated_filler = 0\n"
  done;
  write_file (Filename.concat repo_b_abs "target_b.ml")
    "let fair_budget_beacon = 7\n";
  register_repo ~base_path:fair_base ~id:"a-large" ~name:"A Large" ~local_path:repo_a_rel;
  register_repo ~base_path:fair_base ~id:"b-small" ~name:"B Small" ~local_path:repo_b_rel;
  let fair_reader : Global_search.reader =
    { base_path = fair_base
    ; is_human_member = true
    ; board_reader = member_reader "tester"
    ; reads_keeper = (fun _ -> true)
    ; load_tasks = (fun () -> Ok [])
    ; load_goals = (fun () -> Ok [])
    }
  in
  let fair_res =
    ok_or_fail "fair per-checkout budget"
      (Global_search.search
         ~limits:{ Global_search.default_limits with max_files_scanned = 4 }
         ~scopes:[ Global_search.Files ] ~reader:fair_reader
         ~query:"fair_budget_beacon" ()
       |> Result.map_error Global_search.query_error_to_string)
  in
  let fair_bucket = List.hd fair_res.gs_buckets in
  Alcotest.(check int) "both checkouts searched under fair budget" 2
    fair_bucket.bk_searched_root_count;
  Alcotest.(check bool) "second checkout target_b.ml is reached (not starved)" true
    (List.exists
       (function
         | Global_search.Hit_file f ->
           String.equal f.fl_repository_id "b-small"
           && String.equal f.fl_path "target_b.ml"
         | Global_search.Hit_board_post _
         | Global_search.Hit_board_comment _
         | Global_search.Hit_wiki _
         | Global_search.Hit_task _
         | Global_search.Hit_goal _
         | Global_search.Hit_memo _ ->
           false)
       fair_bucket.bk_hits);
  Alcotest.(check bool) "FILE_CAP_REACHED honestly reported for capped first checkout" true
    (List.exists
       (fun (d : Global_search.degraded_bucket) ->
         d.db_reason = Global_search.Reason_file_cap_reached)
       fair_res.gs_degraded_buckets)
;;

(* ------------------------------------------------------------------------- *)
(* 5. GraphQL RBAC permission table and schema.graphql byte-for-byte parity  *)
(* ------------------------------------------------------------------------- *)

let read_schema_file () =
  let candidates = [ "../schema.graphql"; "schema.graphql" ] in
  match List.find_opt Sys.file_exists candidates with
  | Some path -> In_channel.with_open_bin path In_channel.input_all
  | None -> Alcotest.fail "schema.graphql not found in test working directory"
;;

let test_field_permissions_and_sdl_parity () =
  Alcotest.(check bool) "field_permissions declares Query.globalSearch as CanReadState"
    true
    (List.exists
       (fun (parent, field, gate) ->
         String.equal parent "Query"
         && String.equal field "globalSearch"
         && gate = Graphql_field_permissions.Holds Masc_domain.CanReadState)
       Graphql_field_permissions.field_permissions);
  let expected = read_schema_file () in
  let actual = Graphql_api.sdl () in
  Alcotest.(check string) "schema.graphql byte-for-byte parity" expected actual
;;

let () =
  Alcotest.run "graphql_global_search"
    [ ( "global_search"
      , [ Alcotest.test_case "all scopes, filtering, bounds, and confidential exclusions"
            `Quick test_all_scopes_filtering_and_secret_exclusions
        ; Alcotest.test_case "privacy and RBAC isolation (Direct & Person Keeper)"
            `Quick test_privacy_and_rbac_isolation
        ; Alcotest.test_case "stopped sandboxes, caps, timeout, and cancellation"
            `Quick test_stopped_sandboxes_caps_timeout_and_cancellation
        ; Alcotest.test_case "git checkout .gitignore, deep reachability, and fair budgets"
            `Quick test_git_checkout_gitignore_deep_reachability_and_fair_budgets
        ; Alcotest.test_case "field_permissions and schema.graphql SDL parity"
            `Quick test_field_permissions_and_sdl_parity
        ] )
    ]
;;
