(** Regression tests for Keeper_tag_dispatch — Mod_control routing.

    Verifies that control tools route through the same typed dispatcher in
    Keeper context. *)

open Alcotest
open Masc

(* Temp directory setup matching test_keeper_task_dispatch.ml pattern. *)
let with_workspace f =
  Eio_main.run @@ fun _env ->
  let dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "test_keeper_tag_dispatch_%d" (Random.int 1_000_000)) in
  (try Unix.mkdir dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  Fun.protect
    ~finally:(fun () ->
      (try
        Fs_compat.remove_tree dir
      with _ -> ()))
    (fun () ->
      let config = Workspace.default_config dir in
      let _msg = Workspace.init config ~agent_name:(Some "test-keeper") in
      f config)

let dispatch config name =
  Keeper_tag_dispatch.dispatch
    ~config ~keeper_name:"test-keeper" ~agent_name:"test-keeper"
    ~tag:Tool_dispatch.Mod_control
    ~name ~args:(`Assoc [])

let dispatch_inline config name =
  Keeper_tag_dispatch.dispatch
    ~config ~keeper_name:"test-keeper" ~agent_name:"test-keeper"
    ~tag:Tool_dispatch.Mod_inline
    ~name ~args:(`Assoc [])

(* masc_pause_status is read-only — should be allowed. *)
let test_pause_status_allowed () =
  with_workspace (fun config ->
    match dispatch config "masc_pause_status" with
    | Some tr when (Tool_result.is_success tr) -> ()
    | Some tr ->
        fail (Printf.sprintf "masc_pause_status should succeed, got error: %s"
          (Tool_result.message tr))
    | None ->
        fail "masc_pause_status returned None (tool not recognized)")

let test_other_inline_blocked () =
  with_workspace (fun config ->
    match dispatch_inline config "masc_get_metrics" with
    | Some tr when not (Tool_result.is_success tr) ->
        check bool "error mentions MCP context" true
          (String_util.contains_substring (Tool_result.message tr) "requires MCP session context")
    | Some _tr ->
        fail "masc_get_metrics should remain blocked in keeper context"
    | None ->
        fail "masc_get_metrics returned None")

let test_task_author_uses_keeper_name () =
  with_workspace (fun config ->
    let result =
      Keeper_tag_dispatch.dispatch
        ~config
        ~keeper_name:"keeper-handle"
        ~agent_name:"keeper-actor"
        ~tag:Tool_dispatch.Mod_task
        ~name:"masc_add_task"
        ~args:(`Assoc [ "title", `String "Keeper-authored fallback task" ])
    in
    (match result with
     | Some tr when Tool_result.is_success tr -> ()
     | Some tr ->
       failf "masc_add_task should succeed: %s" (Tool_result.message tr)
     | None -> fail "masc_add_task returned None");
    match (Workspace.read_backlog config).tasks with
    | [ task ] ->
      check
        (option string)
        "fallback task author is the stable keeper handle"
        (Some "keeper-handle")
        task.created_by
    | tasks ->
      failf "expected one fallback-created task, got %d" (List.length tasks))
;;

(* The wiki follows the keeper's workspace config, not the adopted workspace.
   [Workspace.default_config] adopts [config.base_path] in a test
   executable, so the decoy is adopted after [with_workspace] built the
   config: from here on the two disagree, as they do in a process that
   adopted a different workspace than the request names. *)
let test_wiki_follows_config_not_the_adopted_workspace () =
  with_workspace (fun config ->
    let decoy =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "test_keeper_tag_dispatch_decoy_%d" (Random.int 1_000_000))
    in
    Unix.mkdir decoy 0o755;
    Masc_test_deps.with_workspace decoy @@ fun () ->
    Fun.protect
      ~finally:(fun () -> Fs_compat.remove_tree decoy)
      (fun () ->
        let dispatch_wiki name args =
          Keeper_tag_dispatch.dispatch
            ~config ~keeper_name:"test-keeper" ~agent_name:"test-keeper"
            ~tag:Tool_dispatch.Mod_wiki ~name ~args
        in
        (match
           dispatch_wiki "masc_wiki_create"
             (`Assoc
               [ "page", `String "keeper-workspace-doc"
               ; "title", `String "Keeper Workspace Doc"
               ; "summary", `String "Written through the keeper path"
               ; "body", `String "written through the keeper path\n\n## Sources\n- url:https://example.org/page\n"
               ; "source", `String "observation"
               ])
         with
         | Some tr when Tool_result.is_success tr -> ()
         | Some tr -> failf "masc_wiki_create should succeed: %s" (Tool_result.message tr)
         | None -> fail "masc_wiki_create returned None");
        let config_wiki = Tool_wiki.wiki_root ~base_path:config.base_path in
        check bool "document written under the config workspace" true
          (Sys.file_exists config_wiki
           && Array.exists
                (fun f -> Filename.check_suffix f ".md")
                (Sys.readdir config_wiki));
        check bool "nothing written under the adopted workspace" false
          (Sys.file_exists (Tool_wiki.wiki_root ~base_path:decoy));
        match
          dispatch_wiki "masc_wiki_read"
            (`Assoc [ "topic", `String "Keeper Workspace Doc" ])
        with
        | Some tr when Tool_result.is_success tr ->
          check bool "read finds it in the config workspace" true
            (String_util.contains_substring (Tool_result.message tr)
               "written through the keeper path")
        | Some tr -> failf "masc_wiki_read should succeed: %s" (Tool_result.message tr)
        | None -> fail "masc_wiki_read returned None"))
;;

let world = function
  | Ok value -> value
  | Error error -> fail (World_memory_db.error_to_string error)

(* One memory that another Keeper shared, and the ids that are shared now. *)
let with_shared_memory f =
  with_workspace (fun config ->
    let base_path = config.base_path in
    let claim = "The comment tool takes content" in
    let promotion : Librarian_lifecycle.world_promotion =
      { source_fact_ids = [ Keeper_memory_os_types.memory_id_of_claim claim ]
      ; replaces = []
      ; claim
      ; category = Keeper_memory_os_types.Fact
      ; facets = []
      ; scope = "workspace"
      ; receipt = None
      }
    in
    ignore
      (world
         (World_memory_curator.process_promotions_sync ~base_path ~now:100.0
            ~keeper_id:"other-keeper" [ promotion ])
       : World_memory_curator.batch_report);
    let shared () =
      (world (World_memory_snapshot.read ~base_path ())).facts
      |> List.map (fun (fact : World_memory_types.world_fact) -> fact.fact_id)
    in
    f config ~id:(World_memory_types.fact_id_of_claim ~scope:(Shared "workspace") ~claim) ~shared)

let page_body = "It takes content.\n\n## Sources\n- url:https://example.org/page\n"

let create_args ~settles page =
  `Assoc
    [ "page", `String page
    ; "title", `String "Comment tool"
    ; "summary", `String "What the comment tool takes"
    ; "source", `String "observation"
    ; "body", `String page_body
    ; "settles", `List (List.map (fun id -> `String id) settles)
    ]

let write_as_keeper config name args =
  match
    Keeper_tag_dispatch.dispatch ~config ~keeper_name:"test-keeper" ~agent_name:"test-keeper"
      ~tag:Tool_dispatch.Mod_wiki ~name ~args
  with
  | Some result -> result
  | None -> failf "%s returned None" name

(* A Keeper that writes a page ends the shared memory the page now holds, in
   the same call. A caller whose rights are not known is refused before the
   page is written, so no page says that it took a memory over. *)
let test_a_saved_page_settles_the_shared_memory_it_holds () =
  with_shared_memory (fun config ~id ~shared ->
    let base_path = config.base_path in
    let pages () = List.map Filename.basename (Tool_wiki.list_pages ~base_path) in
    (match
       Tool_wiki.dispatch { Tool_wiki.base_path; agent_name = "unknown" } ~name:"masc_wiki_create"
         ~args:(create_args ~settles:[ id ] "comment-tool-unknown")
     with
     | Some result -> check bool "unknown rights are refused" false (Tool_result.is_success result)
     | None -> fail "masc_wiki_create returned None");
    check (list string) "with no page written" [] (pages ());
    check (list string) "and the memory still shared" [ id ] (shared ());
    let result =
      write_as_keeper config "masc_wiki_create" (create_args ~settles:[ id ] "comment-tool")
    in
    check bool (Tool_result.message result) true (Tool_result.is_success result);
    check (list string) "the page is written" [ "comment-tool.md" ] (pages ());
    check (list string) "and the memory has left shared memory" [] (shared ()))
;;

(* The page and the World database are two stores. When the second cannot be
   written the call fails with the page kept, and the same ids go with the next
   revision of the page. *)
let test_an_update_settles_what_the_first_save_could_not () =
  with_shared_memory (fun config ~id ~shared ->
    let base_path = config.base_path in
    let database = World_memory_db.db_path ~base_path in
    let aside = database ^ ".aside" in
    Sys.rename database aside;
    Unix.mkdir database 0o755;
    let created =
      write_as_keeper config "masc_wiki_create" (create_args ~settles:[ id ] "comment-tool")
    in
    Unix.rmdir database;
    Sys.rename aside database;
    check bool "the caller is told that the memory was not ended" false
      (Tool_result.is_success created);
    check bool "the page is kept" true
      (Sys.file_exists (Filename.concat (Tool_wiki.wiki_root ~base_path) "comment-tool.md"));
    check (list string) "the memory is still shared" [ id ] (shared ());
    let updated =
      write_as_keeper config "masc_wiki_update"
        (`Assoc
           [ "page", `String "comment-tool"
           ; "base_revision", `Int 1
           ; "note", `String "Settle the shared memory"
           ; "body", `String page_body
           ; "settles", `List [ `String id ]
           ])
    in
    check bool (Tool_result.message updated) true (Tool_result.is_success updated);
    check (list string) "the next revision settles it" [] (shared ()))
;;

let () =
  Alcotest.run "Keeper_tag_dispatch" [
    "Mod_control routing", [
      test_case "masc_pause_status allowed" `Quick test_pause_status_allowed;
    ];
    "Mod_inline gate", [
      test_case "inline tools blocked" `Quick test_other_inline_blocked;
    ];
    "Mod_task identity", [
      test_case
        "fallback task author uses keeper handle"
        `Quick
        test_task_author_uses_keeper_name;
    ];
    "Mod_wiki workspace", [
      test_case
        "wiki follows the config, not the adopted workspace"
        `Quick
        test_wiki_follows_config_not_the_adopted_workspace;
      test_case
        "a saved page settles the shared memory it holds"
        `Quick
        test_a_saved_page_settles_the_shared_memory_it_holds;
      test_case
        "an update settles what the first save could not"
        `Quick
        test_an_update_settles_what_the_first_save_could_not;
    ];
  ]
