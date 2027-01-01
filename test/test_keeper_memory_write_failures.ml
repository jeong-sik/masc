open Test_keeper_memory_write_fixture

module Runtime = Masc.Keeper_tool_memory_runtime
module Current = Masc.Keeper_memory_os_current

(* An endpoint-owned tree (microVM, remote) is read by running this argv on
   the endpoint. Running it here checks the shell text: the bytes, the byte
   bound, and that absence and a non-file come back as exit statuses rather
   than as stderr text to parse. *)
let run_endpoint_source ?root path ~max_bytes =
  (* The script asks [/proc/self/fd/0] which file it opened, as every
     endpoint (a Linux guest) can; a host without [/proc] skips. *)
  if not (Sys.file_exists "/proc/self/fd") then Alcotest.skip ();
  (* The root is checked against its own resolved spelling, so a temporary
     directory reached through a symlink is spelled resolved here. *)
  let root = Unix.realpath (Option.value root ~default:(Filename.dirname path)) in
  let argv =
    Masc.Keeper_memory_source_current.endpoint_source_argv
      ~confined:{ Masc.Keeper_sandbox_read_backend.root; path } ~max_bytes
  in
  let ic = Unix.open_process_args_in (List.hd argv) (Array.of_list argv) in
  let out = In_channel.input_all ic in
  (Unix.close_process_in ic, out)
;;

let test_endpoint_source_read_reports_by_exit_status () =
  with_temp_dir
  @@ fun dir ->
  let file = Filename.concat dir "source.txt" in
  Out_channel.with_open_bin file (fun oc -> output_string oc "authoritative value\n");
  let exit_of code = Unix.WEXITED code in
  let module B = Masc.Keeper_sandbox_read_backend in
  (match run_endpoint_source file ~max_bytes:64 with
   | Unix.WEXITED 0, out -> Alcotest.(check string) "file bytes" "authoritative value\n" out
   | _, out -> Alcotest.fail ("file read failed: " ^ out));
  (match run_endpoint_source file ~max_bytes:5 with
   | Unix.WEXITED 0, out -> Alcotest.(check string) "byte bound" "autho" out
   | _, out -> Alcotest.fail ("bounded read failed: " ^ out));
  Alcotest.(check bool) "missing path exits with the missing status" true
    (fst (run_endpoint_source (Filename.concat dir "absent.txt") ~max_bytes:64)
     = exit_of (B.confined_open_exit B.Path_missing));
  Alcotest.(check bool) "a directory exits with the not-regular status" true
    (fst (run_endpoint_source ~root:dir dir ~max_bytes:64)
     = exit_of (B.confined_open_exit B.Not_a_regular_file));
  (* #35934: a link inside the tree to a file outside it is not read. *)
  let outside = Filename.temp_file "endpoint-source-outside-" ".txt" in
  Fun.protect ~finally:(fun () -> Sys.remove outside) (fun () ->
    Out_channel.with_open_bin outside (fun oc -> output_string oc "outside-secret\n");
    let link = Filename.concat dir "link-out" in
    Unix.symlink outside link;
    let status, out = run_endpoint_source ~root:dir link ~max_bytes:64 in
    Alcotest.(check bool) "a link out of the tree exits with the outside-root status" true
      (status = exit_of (B.confined_open_exit B.Outside_root));
    Alcotest.(check string) "no outside byte" "" out);
  if Unix.geteuid () <> 0
  then (
    let unreadable = Filename.concat dir "unreadable.txt" in
    Out_channel.with_open_bin unreadable (fun oc -> output_string oc "hidden\n");
    Unix.chmod unreadable 0o000;
    let status =
      Fun.protect
        ~finally:(fun () -> Unix.chmod unreadable 0o600)
        (fun () -> fst (run_endpoint_source unreadable ~max_bytes:64))
    in
    Alcotest.(check bool) "an unreadable file exits with the unreadable status" true
      (status = exit_of (B.confined_open_exit B.Open_failed)))
;;

(* A source the store cannot read this time is not an answer about the
   source. The fact stays, nothing is invalidated, and the recall is told it
   was not re-read. A permission-denied host file is Source_io_failed. *)
let test_unreadable_source_keeps_its_fact_marked_unverified () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_temp_dir
  @@ fun base_path ->
  let module Source = Masc.Keeper_memory_source_current in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-unreadable" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let source_path = "source.txt" in
  let host_path = Filename.concat sandbox_root source_path in
  Fs_compat.mkdir_p sandbox_root;
  (match Fs_compat.save_file_atomic host_path "value\n" with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  (match
     Source.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
       ~config ~meta ~keepers_dir ~now:100.0 ~claim:"the value is set" ~source_path ()
   with
   | Ok _ -> ()
   | Error failure -> Alcotest.fail (Source.write_error_to_string failure));
  Unix.chmod host_path 0o000;
  let revalidated =
    Fun.protect
      ~finally:(fun () -> Unix.chmod host_path 0o600)
      (fun () -> Source.revalidate ~config ~meta ~keepers_dir ~now:200.0 ())
  in
  match revalidated with
  | Error detail -> Alcotest.fail detail
  | Ok projection ->
    Alcotest.(check int) "the fact is kept" 1 (List.length projection.Source.facts);
    Alcotest.(check int)
      "nothing is invalidated" 0 (List.length projection.Source.invalidations);
    Alcotest.(check (list string))
      "the recall is told it was not re-read"
      [ source_path ]
      projection.Source.unverified_paths
;;

(* One file that cannot be read says nothing about the other sources. The
   pass goes on: the unreadable fact is kept unverified, the source that
   changed on disk after it is read and invalidated, and the unchanged one is
   re-verified. *)
let test_one_unreadable_source_does_not_stop_the_pass () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_temp_dir
  @@ fun base_path ->
  let module Source = Masc.Keeper_memory_source_current in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-unreadable-pass" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  let write_source path content =
    match Fs_compat.save_file_atomic (Filename.concat sandbox_root path) content with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  let record_fact path =
    match
      Source.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
        ~config ~meta ~keepers_dir ~now:100.0 ~claim:("claim about " ^ path)
        ~source_path:path ()
    with
    | Ok _ -> ()
    | Error failure -> Alcotest.fail (Source.write_error_to_string failure)
  in
  let unreadable = "unreadable.txt" in
  let changed = "changed.txt" in
  let unchanged = "unchanged.txt" in
  List.iter
    (fun path ->
       write_source path "value\n";
       record_fact path)
    [ unreadable; changed; unchanged ];
  write_source changed "another value\n";
  let unreadable_host = Filename.concat sandbox_root unreadable in
  Unix.chmod unreadable_host 0o000;
  let revalidated =
    Fun.protect
      ~finally:(fun () -> Unix.chmod unreadable_host 0o600)
      (fun () ->
        let prompt = recall_text
            ~memory_search_route:Unavailable ~config ~meta ~now:200.0 () in
        let reference = List.hd (List.rev (String.split_on_char '\n' prompt))
          |> Yojson.Safe.from_string in
        let body = match Tool_output.normalized_artifact_ref_of_json reference with
          | Tool_output.Decoded_normalized_artifact_ref artifact ->
            let execution, page = Masc.Keeper_artifact_read.handle_with_page
                ~base_path ~args:(`Assoc ["sha256", `String (Agent_core_sha256.to_hex artifact.sha256)]) in
            (match page with
             | Some page ->
               Alcotest.(check bool) "reader returns the whole small fixture" true page.eof;
               Alcotest.(check bool) "reader returns text" true
                 (page.encoding = Masc.Keeper_artifact_read.Utf_8);
               page.content
             | None -> Alcotest.fail execution.Masc.Keeper_tool_execution.raw_output)
          | _ -> Alcotest.fail "expected recall artifact" in
        Alcotest.(check bool) "unreadable claim is absent from the complete artifact" false
          (contains ~needle:("claim about " ^ unreadable) body);
        Alcotest.(check bool) "verified claim survives alongside deferred source" true
          (contains ~needle:("claim about " ^ unchanged) body);
        Alcotest.(check bool) "artifact retains deferred identity and invalidation" true
          (contains ~needle:"reason=source_unreadable_this_turn" body
           && contains ~needle:unreadable body
           && contains ~needle:"reason=source_changed" body);
        let inline = recall_text
            ~artifact_reader_available:false ~memory_search_route:Unavailable
            ~config ~meta ~now:200.0 () in
        Alcotest.(check bool) "tool-less fallback also withholds unreadable claim" false
          (contains ~needle:("claim about " ^ unreadable) inline);
        Alcotest.(check bool) "tool-less fallback does not bulk-inject verified facts" false
          (contains ~needle:("claim about " ^ unchanged) inline);
        let search = Runtime.keeper_memory_search_json ~config ~meta
            ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
            ~args:(`Assoc ["query", `String "claim about";
                          "source", `String "current"; "limit", `Int 10])
            |> Yojson.Safe.from_string in
        Alcotest.(check (list string)) "search returns only revalidated source claims"
          ["claim about " ^ unchanged] (match_texts search);
        Alcotest.(check string) "partial search reports incomplete verification" "incomplete"
          (string_field "status" (json_field "source_verification" search));
        check_current_search_selection ~source_unverified:1 ~eligible:1 ~offset:0
          ~reasons:["whole_query"] search;
        List.iter (fun scope ->
          let result = Runtime.keeper_memory_search_json ~config ~meta
              ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
              ~args:(`Assoc ["query", `String unreadable;
                            "source", `String scope; "limit", `Int 10])
              |> Yojson.Safe.from_string in
          Alcotest.(check (list string)) "unverified-only search supplies no claim" []
            (match_texts result);
          (* The producer either asserts no_match = true or omits the key
             (keeper_tool_memory_runtime.ml); it never writes null, and
             json_field fails on an absent key. A non-definitive miss is the
             absent key. *)
          Alcotest.(check bool) "unverified-only search is not a definitive miss" false
            (match result with
             | `Assoc fields -> List.mem_assoc "no_match" fields
             | _ -> Alcotest.fail "memory search result must be an object");
          Alcotest.(check string) "current and all expose incomplete verification" "incomplete"
            (string_field "status" (json_field "source_verification" result));
          (if scope = "current"
           then check_current_search_selection ~source_unverified:1 ~eligible:0 ~offset:0
               ~reasons:[] result
           else check_no_search_selection result);
          Alcotest.(check bool) "deferred identity does not leak withheld claim" false
            (contains ~needle:("claim about " ^ unreadable) (Yojson.Safe.to_string result)))
          ["current"; "all"];
        let unrelated = Runtime.keeper_memory_search_json ~config ~meta
            ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
            ~args:(`Assoc ["query", `String "no matching astronomy"; "limit", `Int 10])
            |> Yojson.Safe.from_string in
        (* An unrelated query has neither a deferred source nor a newly
           invalidated one. No verification metadata is needed. *)
        Alcotest.(check bool) "unselected unreadable sources do not make a lookup incomplete" true
          ((match unrelated with
            | `Assoc fields -> not (List.mem_assoc "source_verification" fields)
            | _ -> Alcotest.fail "memory search result must be an object")
           && json_field "no_match" unrelated = `Bool true);
        Source.revalidate ~config ~meta ~keepers_dir ~now:200.0 ())
  in
  match revalidated with
  | Error detail -> Alcotest.fail detail
  | Ok projection ->
    Alcotest.(check (list string))
      "the unreadable and the unchanged facts are kept"
      [ unreadable; unchanged ]
      (List.map (fun (fact : Source.fact) -> fact.source.path) projection.Source.facts);
    Alcotest.(check (list string))
      "the changed source after the unreadable one is still read and invalidated"
      [ changed ]
      (List.map
         (fun (invalidation : Source.invalidation) -> invalidation.source_path)
         projection.Source.invalidations);
    Alcotest.(check (list string))
      "only the unreadable fact is unverified"
      [ unreadable ]
      projection.Source.unverified_paths
;;

(* What an endpoint run says about the source. A run that reached none of
   the command's declared exits is the endpoint not answering, which stops
   the revalidation pass; an unreadable file is a declared exit and is about
   that file only. The stop itself has no seam here: an endpoint that does
   not answer cannot be produced in this test without a new test hook. *)
let test_endpoint_source_outcome_separates_endpoint_from_file () =
  let module S = Masc.Keeper_memory_source_current in
  let module B = Masc.Keeper_sandbox_read_backend in
  let describe = function
    | Ok content -> "ok:" ^ content
    | Error (S.Source_endpoint_unanswered _) -> "endpoint_unanswered"
    | Error (S.Source_io_failed _) -> "file_unreadable"
    | Error S.Source_missing -> "missing"
    | Error S.Source_not_a_regular_file -> "not_regular"
    | Error (S.Source_over_limit _) -> "over_limit"
    | Error (S.Source_too_large _) -> "too_large"
    | Error (S.Source_path_rejected _) -> "path_rejected"
  in
  let check label expected outcome =
    Alcotest.(check string) label expected (describe (S.endpoint_source_read_of_outcome outcome))
  in
  (* Error texts in the shape Keeper_sandbox_read_backend's
     classify_read_outcome_with_limit gives them; the mapping reads only the
     Error case, never the text. *)
  check "a transport failure is the endpoint" "endpoint_unanswered"
    (Error "microvm_remote_read_transport_failed: endpoint=guest reason=exec failed stderr=");
  check "a signalled run is the endpoint" "endpoint_unanswered"
    (Error "microvm_remote_read_signaled: endpoint=guest signal=9 stderr=");
  check "an undeclared exit (no head on the endpoint) is the endpoint" "endpoint_unanswered"
    (Error "microvm_remote_read_failed: endpoint=guest exit=127 stderr=head: not found");
  let exit_of refusal = Ok (Unix.WEXITED (B.confined_open_exit refusal), "") in
  check "the unreadable exit is the file" "file_unreadable" (exit_of B.Open_failed);
  check "the missing exit" "missing" (exit_of B.Path_missing);
  check "the not-regular exit" "not_regular" (exit_of B.Not_a_regular_file);
  check "the outside-root exit rejects the path" "path_rejected" (exit_of B.Outside_root);
  check "an unresolvable open is the endpoint" "endpoint_unanswered"
    (exit_of B.Opened_file_unresolved);
  check "a moved sandbox root rejects the path" "path_rejected" (exit_of B.Root_moved);
  check "exit 0 carries the bytes" "ok:value\n" (Ok (Unix.WEXITED 0, "value\n"))
;;

(* A store the runtime cannot decode is a dependency that did not answer.
   Before, [read_current_facts] raised and the dispatcher printed
   [Failure("...invalid current Memory OS snapshot...")] back to the model,
   which then retried the search with other arguments (79 such failures on
   2026-09-01, 65 of them one keeper's corrupt file). *)
let test_corrupt_snapshot_is_a_dependency_failure () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "corrupt-store" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  Fs_compat.mkdir_p keepers_dir;
  let snapshot_path = Filename.concat keepers_dir (meta.name ^ ".memory-current.json") in
  let oc = open_out_bin snapshot_path in
  output_string oc "{ this is not a snapshot";
  close_out oc;
  let execution =
    Runtime.keeper_memory_search_with_outcome
      ~config
      ~meta
      ~ctx_work:(empty_ctx ())
      ~args:(`Assoc [ "query", `String "anything"; "source", `String "current" ])
      ()
  in
  check_failure_class "corrupt store" Tool_result.Dependency_unavailable execution;
  let response =
    execution.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check string)
    "the store, not the query, is named"
    "snapshot_read_failed"
    (string_field "error_kind" response);
  let detail = string_field "detail" response in
  let rec mentions_path i =
    i + String.length snapshot_path <= String.length detail
    && (String.equal (String.sub detail i (String.length snapshot_path)) snapshot_path
        || mentions_path (i + 1))
  in
  Alcotest.(check bool) "the detail names the file" true (mentions_path 0)
;;

(* A keeper asks in several words, and a claim rarely holds them as one run of
   text. A claim answers when it holds the whole query, or any word of it.
   The whole-query answers come first in store order, so a search the
   substring rule answered is still answered the same way at its head; the
   rest are ranked by BM25, so a claim holding every word comes before one
   holding a single word. The absorbed facts follow the same rule, so there
   too the kind of match comes before the order they left in. *)
let test_a_query_of_several_words_is_answered () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "several-words" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let id = Masc.Keeper_memory_os_types.memory_id in
  let apart = fact "the alpha service deploys every tuesday" in
  let together = fact "alpha tuesday checklist lives in the wiki" in
  let other = fact "beta ships on tuesday" in
  let retired = fact "tuesday was chosen for alpha after the outage" in
  let retired_later = fact "the alpha tuesday window moved once" in
  replace_current_facts
    ~keepers_dir
    ~keeper_id:meta.name
    [ apart; together; other; retired; retired_later ];
  (* [retired] leaves first, so it is first among the absorbed facts. The
     second write supersedes into the claim the first one wrote. *)
  let merged = "alpha deploys on a fixed weekday" in
  supersede_tool ~config ~meta ~old:(id retired) merged;
  supersede_tool ~config ~meta ~old:(id retired_later) merged;
  let search ?(limit = 10) ~source query =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(empty_ctx ())
      ~args:
        (`Assoc [ "query", `String query; "source", `String source; "limit", `Int limit ])
    |> Yojson.Safe.from_string
  in
  let texts response =
    match json_field "matches" response with
    | `List items -> List.map (string_field "text") items
    | _ -> Alcotest.fail "matches is a list"
  in
  Alcotest.(check (list string))
    "the claims holding the whole query, current then absorbed, then the ones \
     holding both words apart, then the ones holding one"
    [ "alpha tuesday checklist lives in the wiki"
    ; "the alpha tuesday window moved once"
    ; "the alpha service deploys every tuesday"
    ; "tuesday was chosen for alpha after the outage"
    ; "beta ships on tuesday"
    ; "alpha deploys on a fixed weekday"
    ]
    (texts (search ~source:"all" "alpha tuesday"));
  Alcotest.(check (list string))
    "what the substring rule alone returned is the head of the result"
    [ "alpha tuesday checklist lives in the wiki" ]
    (texts (search ~limit:1 ~source:"all" "alpha tuesday"));
  Alcotest.(check (list string))
    "word order does not matter: claims holding both words come before claims \
     holding one"
    [ "the alpha tuesday window moved once"
    ; "the alpha service deploys every tuesday"
    ; "alpha tuesday checklist lives in the wiki"
    ; "tuesday was chosen for alpha after the outage"
    ; "beta ships on tuesday"
    ; "alpha deploys on a fixed weekday"
    ]
    (texts (search ~source:"all" "tuesday alpha"));
  let absorbed = search ~source:"absorbed" "alpha tuesday" in
  check_no_search_selection absorbed;
  Alcotest.(check (list string))
    "the absorbed facts answer by the same rule: the fact holding the whole \
     query comes before the one that left earlier holding only its words"
    [ "the alpha tuesday window moved once"; "tuesday was chosen for alpha after the outage" ]
    (texts absorbed);
  Alcotest.(check (list string))
    "and it is the fact holding only the words that the limit cuts"
    [ "the alpha tuesday window moved once" ]
    (texts (search ~limit:1 ~source:"absorbed" "alpha tuesday"));
  Alcotest.(check (list string))
    "a word no claim holds does not take away the claims holding the others"
    [ "alpha deploys on a fixed weekday"
    ; "the alpha service deploys every tuesday"
    ; "alpha tuesday checklist lives in the wiki"
    ]
    (texts (search ~source:"current" "alpha gamma"));
  let unanswered = search ~source:"current" "gamma delta" in
  Alcotest.(check (list string))
    "a query none of whose words any claim holds is unanswered"
    []
    (texts unanswered);
  Alcotest.(check bool) "and the answer says so" true
    (json_field "no_match" unanswered = `Bool true)
;;

(* [source=all] applies the match tier before the store order. A weaker current
   fact must not consume [limit] before an exact absorbed or history result.
   Complete-query results keep the current/source-bound/absorbed/history
   order; the claims after them are ranked by BM25 across the stores they came
   from (the shorter of two claims holding the same words ranks first). The
   default current search does not include either historical store. *)
let test_all_ranks_complete_queries_before_fragments_across_stores () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "all-match-tiers" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let ordinary_fragment = fact "ordinary alpha deploys each tuesday" in
  let absorbed_exact = fact "absorbed alpha tuesday exact" in
  replace_current_facts
    ~keepers_dir
    ~keeper_id:meta.name
    [ ordinary_fragment; absorbed_exact ];
  supersede_tool
    ~config
    ~meta
    ~old:(Masc.Keeper_memory_os_types.memory_id absorbed_exact)
    "merged weekday decision";
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let source_path = "facts/source.txt" in
  Fs_compat.mkdir_p (Filename.dirname (Filename.concat sandbox_root source_path));
  (match
     Fs_compat.save_file_atomic
       (Filename.concat sandbox_root source_path)
       "source truth\n"
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  (match
     Masc.Keeper_memory_source_current.upsert_file_fact ~ordinary_facts:(ordinary_facts_for ~keeper_id:meta.name)
       ~config
       ~meta
       ~keepers_dir
       ~now:(Time_compat.now ())
       ~claim:"source alpha deploys each tuesday"
       ~source_path
       ()
   with
   | Ok _ -> ()
   | Error error ->
     let detail =
       Masc.Keeper_memory_source_current.write_error_to_string error
     in
     Alcotest.fail detail);
  let ctx_work =
    Masc.Keeper_context_runtime.append
      (empty_ctx ())
      (Agent_core.Types.user_msg "history alpha tuesday exact")
  in
  let search ?(source = "all") limit =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work
      ~args:
        (`Assoc
           [ "query", `String "alpha tuesday"
           ; "source", `String source
           ; "limit", `Int limit
           ])
    |> Yojson.Safe.from_string
    |> match_texts
  in
  Alcotest.(check (list string))
    "limit one keeps the first complete-query result"
    [ "absorbed alpha tuesday exact" ]
    (search 1);
  Alcotest.(check (list string))
    "limit two keeps complete-query results from later stores"
    [ "absorbed alpha tuesday exact"; "history alpha tuesday exact" ]
    (search 2);
  Alcotest.(check (list string))
    "word matches follow every complete-query result, ranked across stores"
    [ "absorbed alpha tuesday exact"
    ; "history alpha tuesday exact"
    ; "source alpha deploys each tuesday"
    ; "ordinary alpha deploys each tuesday"
    ]
    (search 4);
  Alcotest.(check (list string))
    "the default current search starts with the first current fragment"
    [ "ordinary alpha deploys each tuesday" ]
    (search ~source:"current" 1);
  Alcotest.(check (list string))
    "current scope contains ordinary and source-bound facts only"
    [ "ordinary alpha deploys each tuesday"
    ; "source alpha deploys each tuesday"
    ]
    (search ~source:"current" 4)
;;

let test_exact_memory_answers_do_not_build_a_ranking_index () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "exact-only-search" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let claims = ["release region west"; "release region east"] in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name (List.map fact claims);
  let index = Masc.Keeper_memory_search_index.db_path ~keepers_dir ~keeper_id:meta.name in
  let search query =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["query", `String query; "source", `String "current"])
    |> Yojson.Safe.from_string |> match_texts in
  Alcotest.(check (list string)) "whole phrase keeps store order" claims (search "release region");
  Alcotest.(check bool) "no ranking database was created" false (Sys.file_exists index);
  Alcotest.(check (list string)) "mixed terms still find both facts"
    (List.sort String.compare claims) (List.sort String.compare (search "west east"))
;;

let test_fragment_contract_is_whitespace_split_substring_matching () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "fragment-contract" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  replace_current_facts
    ~keepers_dir
    ~keeper_id:meta.name
    [ fact "concatenate task-10 safely"
    ; fact "alpha deploys tuesday"
    ; fact "\xEC\x86\x8C\xEC\xA3\xBC\xEB\xA5\xBC \xEC\xA2\x8B\xEC\x95\x84\xED\x95\x9C\xEB\x8B\xA4" (* 소주를 좋아한다 *)
    ];
  let search query =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(empty_ctx ())
      ~args:(`Assoc [ "query", `String query; "source", `String "current" ])
    |> Yojson.Safe.from_string
    |> match_texts
  in
  Alcotest.(check (list string))
    "ASCII fragments are substrings rather than lexical words"
    [ "concatenate task-10 safely" ]
    (search "cat task-1");
  Alcotest.(check (list string))
    "punctuation stays in a whitespace-delimited term"
    []
    (search "alpha,");
  Alcotest.(check (list string))
    "and a term that does not match leaves the others answering"
    [ "alpha deploys tuesday" ]
    (search "alpha, tuesday");
  Alcotest.(check (list string))
    "a term of three or more characters matches inside a word, so a Korean \
     suffix does not hide the claim"
    [ "\xEC\x86\x8C\xEC\xA3\xBC\xEB\xA5\xBC \xEC\xA2\x8B\xEC\x95\x84\xED\x95\x9C\xEB\x8B\xA4" ]
    (search "\xEC\x86\x8C\xEC\xA3\xBC\xEB\xA5\xBC \xEB\xA7\x88\xEC\x85\xA8\xEB\x8B\xA4" (* 소주를 마셨다 *));
  let history_empty =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:
        (Masc.Keeper_context_runtime.append
           (empty_ctx ())
           (Agent_core.Types.user_msg "history row"))
      ~args:(`Assoc [ "query", `String ""; "source", `String "history" ])
    |> Yojson.Safe.from_string
    |> match_texts
  in
  Alcotest.(check (list string))
    "history requires a non-empty query"
    []
    history_empty
;;

(* The commit log is read only by source=absorbed, source=dropped and
   source=all. When it cannot be read, current still answers independently;
   all answers from the current facts and names the log it went without. *)
let test_an_unreadable_memory_log_leaves_all_its_current_facts () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "memory-log-unreadable" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name [ fact "gamma deploys on friday" ];
  Unix.mkdir
    (Masc.Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name)
    0o700;
  let search source =
    Runtime.keeper_memory_search_with_outcome
      ~config
      ~meta
      ~ctx_work:(empty_ctx ())
      ~args:(`Assoc [ "query", `String "deploy"; "source", `String source ])
      ()
  in
  List.iter
    (fun source ->
       let alone = search source in
       check_failure_class (source ^ " alone") Tool_result.Dependency_unavailable alone;
       Alcotest.(check string) (source ^ ": the log is named")
         "memory_log_read_failed"
         (string_field "error_kind"
            (Yojson.Safe.from_string alone.Masc.Keeper_tool_execution.raw_output)))
    [ "absorbed"; "dropped" ];
  let answered source =
    (search source).Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  let default_search = answered "current" in
  (match json_field "matches" default_search with
   | `List [ matched ] ->
     Alcotest.(check string) "the current search still answers its current fact"
       "gamma deploys on friday" (string_field "text" matched)
   | _ -> Alcotest.fail "expected the one fact from the current search");
  Alcotest.(check bool) "current never touches or reports the log" true
    (match default_search with
     | `Assoc fields -> Option.is_none (List.assoc_opt "unavailable_stores" fields)
     | _ -> false);
  (match json_field "memory_writer" default_search with
   | `Assoc _ as writer ->
     Alcotest.(check string)
       "a process with no writer says the snapshot was not checked against the log"
       "none_in_process"
       (string_field "state" writer)
   | _ -> Alcotest.fail "expected the writer's state");
  let all = answered "all" in
  (match json_field "matches" all with
   | `List [ matched ] ->
     Alcotest.(check string) "the current fact is still answered"
       "gamma deploys on friday" (string_field "text" matched)
   | _ -> Alcotest.fail "expected the one current fact");
  match json_field "unavailable_stores" all with
  | `List [ store ] ->
    Alcotest.(check string) "and the missing log is named" "memory_log"
      (string_field "store" store)
  | _ -> Alcotest.fail "expected the commit log to be named unavailable"
;;

(* A preflight failure cannot append. If the request reached the journal
   and the result could not be confirmed, the next request is different. *)
let test_unconfirmed_mutation_receipts () =
  let module Journal = Masc.Librarian_log_store in
  let module Validation = Masc.Keeper_tool_memory_validation in
  let run retract =
    with_temp_dir @@ fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "uncertain-writer" in
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    let path = Journal.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
    let args = make_args ~title:"" ~content:"The release branch is current." in
    let first = write_tool ~config ~meta ~args in
    let memory_id = string_field "memory_id" (Yojson.Safe.from_string first.raw_output) in
    let commit =
      match Journal.confirmed_tail path with
      | Ok (Written { last = Committed line; _ }) -> line
      | Ok _ | Error _ -> Alcotest.fail "expected a confirmed direct commit"
    in
    let evidence : Masc.Librarian_store.recovery = Snapshot_pending commit in
    let pending = Masc.Keeper_memory_writer_answer.Recovery_required evidence in
    let disposition, _ =
      if retract
      then Validation.memory_retract_failure_effect (Retract_unwritable pending)
      else Validation.memory_write_failure_effect (Memory_unwritable pending)
    in
    Alcotest.(check bool) "a durable commit must not be retried" true
      (disposition = Tool_result.Proven_post_effect);
    let receipt = `Assoc (Masc.Keeper_memory_writer_answer.recovery_fields evidence) in
    Alcotest.(check int) "which commit" commit.seq (int_field "commit_seq" receipt);
    Alcotest.(check int) "which revision" commit.revision (int_field "revision" receipt);
    let attempt () =
      if retract
      then retract_tool ~config ~meta ~args:(make_retract_args ~memory_id ~reason:"moved")
      else write_tool ~config ~meta ~args
    in
    let check why disposition (answer : Masc.Keeper_tool_execution.t) =
      check_failure_class "store needs recovery" Tool_result.Dependency_unavailable answer;
      Alcotest.(check bool) "caller sees the matching disposition" true
        (answer.failure_effect_disposition = disposition);
      let json = Yojson.Safe.from_string answer.raw_output in
      Alcotest.(check string) "reason" why (string_field "unwritable" json);
      Alcotest.(check string) "effect" (Tool_result.failure_effect_disposition_to_string disposition)
        (string_field "effect_disposition" json);
      json
    in
    let alias = path ^ ".alias" in
    Unix.link path alias;
    let uncertain = Fun.protect ~finally:(fun () -> Sys.remove alias) attempt in
    let json = check "append_unconfirmed" Tool_result.Effect_outcome_unknown uncertain in
    Alcotest.(check string) "identity for recovery" memory_id (string_field "memory_id" json);
    ignore (check "store_stopped_store_unwritable" Tool_result.Proven_pre_effect (attempt ()))
  in
  run false;
  run true
;;

(* The open journal can still grow while its directory is read-only.
   Publishing a replacement snapshot requires creating a temporary file. *)
let test_pending_snapshot () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_temp_dir (fun base_path ->
    let config = Masc.Workspace.default_config base_path in
    let meta = make_meta "pending-writer" in
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    let file = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
    let snapshot () = In_channel.with_open_bin file In_channel.input_all in
    let remember content = write_tool ~config ~meta ~args:(make_args ~title:"" ~content) in
    ignore (remember "We run the launch." : Masc.Keeper_tool_execution.t);
    let previous = snapshot () in
    let perm = (Unix.stat keepers_dir).st_perm in
    Unix.chmod keepers_dir 0o500;
    let execution = Fun.protect ~finally:(fun () -> Unix.chmod keepers_dir perm)
      (fun () -> remember "It is our release.") in
    let receipt = Yojson.Safe.from_string execution.raw_output in
    Alcotest.(check string) "needs publication" "snapshot_pending" (string_field "unwritable" receipt);
    Alcotest.(check int) "second commit durable" 2 (int_field "commit_seq" receipt);
    Alcotest.(check bool) "no automatic retry" true
        (execution.failure_effect_disposition = Tool_result.Proven_post_effect);
    Alcotest.(check string) "same file" previous (snapshot ());
    let writers =
      match Masc.Keeper_memory_writers.find ~base_path with
      | Some writers -> writers
      | None -> Alcotest.fail "the writer table ended"
    in
    (match Masc.Librarian_writers.resume writers meta.name with
     | Done -> ()
     | Not_done _ -> Alcotest.fail "resume failed");
    Alcotest.(check bool) "replay updated the file" true (snapshot () <> previous);
    let path = Masc.Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name in
    match Masc.Librarian_log_store.confirmed_tail path with
    | Ok (Written { last = Committed line; _ }) ->
       Alcotest.(check int) "no duplicate" 2 line.seq;
       Alcotest.(check string) "digest" (line.after :> string)
         (Agent_core.Checkpoint_objects.digest_of_bytes (snapshot ()) :> string)
    | Ok _ | Error _ -> Alcotest.fail "lost the original commit")
;;

(* The snapshot is unreadable before the writer can attempt this mutation. *)
let test_unwritable_store_is_a_dependency_failure () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "unwritable-store" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  (* A directory where the snapshot file belongs: the writer's store cannot
     read it as a snapshot, whatever user the test runs as. *)
  Fs_compat.mkdir_p (Current.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name);
  let execution =
    write_tool
      ~config
      ~meta
      ~args:(make_args ~title:"" ~content:"a claim that cannot be saved")
  in
  check_failure_class "unwritable store" Tool_result.Dependency_unavailable execution;
  let response =
    execution.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check string)
    "Memory did not take the write"
    "memory_unwritable"
    (string_field "error_kind" response);
  Alcotest.(check string)
    "the writer's store stopped on a snapshot it cannot read"
    "store_stopped_memory_unreadable"
    (string_field "unwritable" response);
  Alcotest.(check bool)
    "nothing was committed"
    true
    (execution.Masc.Keeper_tool_execution.failure_effect_disposition
     = Tool_result.Proven_pre_effect);
  Alcotest.(check string)
    "the payload names the same disposition"
    (Tool_result.failure_effect_disposition_to_string Tool_result.Proven_pre_effect)
    (string_field "effect_disposition" response)
;;

(* A store that commits a revision without the claim in it is past the
   effect: a revision was written. No store here produces it, so the kind's
   own disposition is what keeps it from being reported as unknown. *)
let test_a_commit_that_omits_the_claim_is_after_the_effect () =
  Alcotest.(check bool)
    "commit_receipt_inconsistent is after the effect"
    true
    (fst (Masc.Keeper_tool_memory_validation.memory_write_failure_effect Commit_receipt_inconsistent)
     = Tool_result.Proven_post_effect)
;;

(* Input the caller can correct is a policy rejection, like a schema
   rejection; a fact that is not there is the state refusing, a workflow
   rejection. *)
let test_input_and_state_failures_keep_their_own_classes () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "classes" in
  check_failure_class
    "empty content is the caller's to fix"
    Tool_result.Policy_rejection
    (write_tool
       ~config
       ~meta
       ~args:(make_args ~title:"" ~content:""));
  check_failure_class
    "a malformed memory id is the caller's to fix"
    Tool_result.Policy_rejection
    (retract_tool
       ~config
       ~meta
       ~args:(make_retract_args ~memory_id:"not-an-id" ~reason:"incorrect"));
  check_failure_class
    "an absent fact is the state refusing"
    Tool_result.Workflow_rejection
    (retract_tool
       ~config
       ~meta
       ~args:(make_retract_args ~memory_id:(memory_id 'a') ~reason:"incorrect"))
;;

let test_unreadable_source_path_is_the_callers_to_fix () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "source-path" in
  let write source_path =
    write_tool
      ~config
      ~meta
      ~args:(make_source_args ~title:"" ~content:"a claim" ~source_path)
  in
  let missing = write "does-not-exist.txt" in
  check_failure_class "missing source" Tool_result.Policy_rejection missing;
  let response =
    missing.Masc.Keeper_tool_execution.raw_output |> Yojson.Safe.from_string
  in
  Alcotest.(check string) "named as a source read failure" "source_read_failed"
    (string_field "error_kind" response);
  check_failure_class "outside the read boundary" Tool_result.Policy_rejection
    (write "../../outside.txt")
;;

(* Synthetic retrieval comparison. Each target is fixed before indexing. *)
let test_memory_retrieval_comparison () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "memory-order-probe" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let cases =
    [ "token", "cat", "A cat sleeps in the second reading room.", "concatenate"
    ; "token", "task-1", "Task-1을 승인한 담당자는 은우다.", "task-10"
    ; "token", "API", "연락할 때는 API 담당 채널을 사용한다.", "rapid"
    ; "token", "node42", "오늘 아침 Node42 서비스의 점검은 완료됐다.", "NODE420"
    ; "token", "ABC-212", "[ABC-212] 환불 영수증의 레이아웃 수정", "ABC-2121"
    ; "token", "east-3", "접속할 때 east-3에서 인증을 처리한다.", "northeast-3"
    ; "order", "창고 재고", "재고 현황은 창고 장부 9번.", "지난달 회고를 위한 자료의 제목이 창고 재고였고 현재 상황은 다루지 않는다."
    ; "order", "saffron quota", "Quota for saffron is 64.", "Training sample from the retired saffron quota discussion, with no amount specified."
    ; "order", "기차 승강장", "승강장 5번에 기차가 들어온다.", "작년 기차 승강장 관련 행사 사진과 장식으로 꾸민 회고록."
    ; "order", "hazel owner", "Hazel owner is Lina.", "Long abandoned hazel owner assignment draft, archived for audit, with no decision about the assignee."
    ; "order", "배차 시간", "배차 시간은 평일 오전 7시로 바뀌었고 주말은 예외다.", "시간 외 배차 문의."
    ; "order", "poppy region", "Poppy region is West according to the signed assignment.", "Region for Poppy?"
    ; "control", "RC", "RC는 아래 문서의 절차를 따른다.", "SRC policy"
    ; "control", "DB", "DB 복구는 리허설 뒤 결정한다.", "RDBMS"
    ; "control", "계류", "계류장은 주말에 쉰다.", "항만은 두 곳이다."
    ; "control", "금요일", "검토자가 금요일까지 자료를 확인하기로 했다.", "검토자 한 명이 휴가 중이다."
    ; "meaning", "북문 개방", "북문은 닫혀 있고 다음 교대조가 열기로 했다.", "북문 개방 훈련 완료."
    ; "meaning", "우산 보관함", "비를 막으려고 펼치는 물건은 36번 칸에 둔다.", "우산 보관함 전시용 모형 99번."
    ; "meaning", "도선 복귀", "배가 오늘 부두로 돌아왔다.", "도선 복귀 예상 시간 논의."
    ; "meaning", "출입 허용", "오늘은 출입이 금지되어 누구도 들어갈 수 없다.", "지난해 출입 허용 공지."
    ; "meaning", "첫차 출발", "첫차 시각은 정정되어 지금은 7시 10분이다.", "첫차 출발 6시 40분이라는 옛 공지."
    ; "meaning", "신규 배포", "오늘 새 버전은 올리지 않았다.", "신규 배포 계획 초안."
    ]
  in
  let id = Masc.Keeper_memory_os_types.memory_id in
  let pairs = List.map (fun (group,query,a,b) -> group, query, fact a, fact b) cases in
  let rows = List.concat_map (fun (_,_,a,b) -> [b;a]) pairs in
  let search query =
    let response = Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
       ~args:(`Assoc ["source", `String "current"; "query", `String query; "limit", `Int 10])
       |> Yojson.Safe.from_string in
    let items = json_field "matches" response |> Yojson.Safe.Util.to_list in
    let identifiers = List.map (string_field "memory_id") items in
    if Yojson.Safe.Util.member "ranking_unavailable" response = `Bool true then
      Alcotest.fail "unexpected incomplete coverage";
    identifiers
  in
  List.iter (fun size ->
    let more = List.init (size - List.length rows) (fun i ->
      fact (Printf.sprintf "운송 문서 %04d. Ledger %d describes the service rota for last week." i (i mod 97))) in
    List.iter (fun reversed ->
      let corpus = rows @ more in
      let corpus = if reversed then List.rev corpus else corpus in
      replace_current_facts ~keepers_dir ~keeper_id:meta.name corpus;
      ignore (search "Ledger");
      List.iteri (fun i (group, query, target, distractor) ->
        let start = Unix.gettimeofday () in
        let found = search query in
        let elapsed = (Unix.gettimeofday () -. start) *. 1000. in
        let rank memory =
          match List.find_index (String.equal (id memory)) found with
          | None -> 0
          | Some index -> index + 1 in
        Printf.eprintf "LOOKUP_TRIAL,%d,%b,%s,%d,%d,%d,%d,%.3f\n%!"
          size reversed group (i + 1) (rank target) (rank distractor) (List.length found) elapsed)
        pairs)
      [false;true])
    [List.length rows; 2000]
;;

let suites =
  [ ( "failure class"
    , [ tool_case "synthetic retrieval trial" `Quick test_memory_retrieval_comparison
      ; tool_case
            "corrupt snapshot is a dependency failure"
            `Quick
            test_corrupt_snapshot_is_a_dependency_failure
      ; tool_case
            "a query of several words is answered"
            `Quick
            test_a_query_of_several_words_is_answered
      ; tool_case
            "all ranks complete queries across stores"
            `Quick
            test_all_ranks_complete_queries_before_fragments_across_stores
      ; tool_case "whole-query answers need no ranking index" `Quick
            test_exact_memory_answers_do_not_build_a_ranking_index
      ; tool_case
            "fragment matching contract is explicit"
            `Quick
            test_fragment_contract_is_whitespace_split_substring_matching
      ; tool_case
            "an unreadable memory log leaves all its current facts"
            `Quick
            test_an_unreadable_memory_log_leaves_all_its_current_facts
      ; tool_case
            "uncertain mutation and durable journal receipts"
            `Quick
            test_unconfirmed_mutation_receipts
      ; tool_case
            "a durable journal receipt survives snapshot publication failure"
            `Quick
            test_pending_snapshot
      ; tool_case
            "unwritable store is a dependency failure"
            `Quick
            test_unwritable_store_is_a_dependency_failure
      ; tool_case
            "a commit that omits the claim is after the effect"
            `Quick
            test_a_commit_that_omits_the_claim_is_after_the_effect
      ; tool_case
            "input and state failures keep their own classes"
            `Quick
            test_input_and_state_failures_keep_their_own_classes
      ; tool_case
            "unreadable source path is the caller's to fix"
            `Quick
            test_unreadable_source_path_is_the_callers_to_fix
      ; tool_case
            "endpoint source read reports absence by exit status"
            `Quick
            test_endpoint_source_read_reports_by_exit_status
      ; tool_case
            "an unreadable source keeps its fact, marked unverified"
            `Quick
            test_unreadable_source_keeps_its_fact_marked_unverified
      ; tool_case
            "one unreadable source does not stop the pass"
            `Quick
            test_one_unreadable_source_does_not_stop_the_pass
      ; tool_case
            "endpoint source outcome separates the endpoint from the file"
            `Quick
            test_endpoint_source_outcome_separates_endpoint_from_file
      ] )
  ]
