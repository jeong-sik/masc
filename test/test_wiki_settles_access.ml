(* Who ends a shared memory over MCP. Every case goes through
   [Mcp_server_eio.execute_tool_eio], the tools/call path a client takes, with
   the rights of a published workspace. *)

open Alcotest
open Masc

let keeper = "op-keeper"
let claim = "The comment tool takes content"

let world = function
  | Ok value -> value
  | Error error -> fail (World_memory_db.error_to_string error)
;;

type fixture =
  { save : bearer:Request_principal.t -> settles:string list -> string -> Tool_result.result
  ; pages : unit -> string list
  ; shared : unit -> string list
  ; id : string
  }

let with_shared_memory f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.on_release sw Fs_compat.clear_fs;
  Masc_test_deps.init_eio_clock ~sw env;
  let base_path = Filename.temp_dir "wiki-settles-access-" "" in
  Fun.protect ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path)
  @@ fun () ->
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_context.with_test_env
    ~sw
    ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env)
  @@ fun () ->
  Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ keeper ]
  @@ fun (_ : Masc_test_rbac_fixture.t) ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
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
       (World_memory_curator.process_promotions_sync ~base_path ~now:100.0 ~keeper_id:keeper
          [ promotion ])
     : World_memory_curator.batch_report);
  let state = Mcp_server_eio.For_testing.create_state ~base_path () in
  let save ~bearer ~settles page =
    Mcp_server_eio.execute_tool_eio
      ~sw
      ~clock:(Eio.Stdenv.clock env)
      ~bearer
      state
      ~name:"masc_wiki_create"
      ~arguments:
        (`Assoc
           [ "page", `String page
           ; "title", `String "Comment tool"
           ; "summary", `String "What the comment tool takes"
           ; "source", `String "observation"
           ; "body", `String "It takes content.\n\n## Sources\n- url:https://example.org/page\n"
           ; "settles", `List (List.map (fun id -> `String id) settles)
           ])
  in
  f
    { save
    ; pages = (fun () -> List.map Filename.basename (Tool_wiki.list_pages ~base_path))
    ; shared =
        (fun () ->
          (world (World_memory_snapshot.read ~base_path ())).facts
          |> List.map (fun (fact : World_memory_types.world_fact) -> fact.fact_id))
    ; id = World_memory_types.fact_id_of_claim ~scope:(Shared "workspace") ~claim
    }
;;

let admin = Masc_test_deps.gate_principal ~role:Masc_domain.Admin "operator-mcp"

let succeeds result = check bool (Tool_result.message result) true (Tool_result.is_success result)

(* A service is not told what the Keeper it is named after remembers, so its
   page ends none of it. *)
let a_reader_of_the_memory_ends_it_and_a_namesake_service_does_not () =
  with_shared_memory
  @@ fun { save; pages; shared; id } ->
  let namesake = Request_principal.of_caller (Masc_test_deps.service_caller keeper) in
  succeeds (save ~bearer:namesake ~settles:[ id ] "by-the-service");
  check (list string) "the service's page leaves the memory shared" [ id ] (shared ());
  succeeds (save ~bearer:admin ~settles:[ id ] "by-the-operator");
  check (list string) "the operator's page ends it" [] (shared ());
  check (list string) "both pages are written" [ "by-the-operator.md"; "by-the-service.md" ] (pages ())
;;

(* Nobody knows then whose memories the caller may read. A page that went in
   first would say that it holds a memory which stays shared. *)
let unreadable_rights_refuse_before_the_page_is_written () =
  with_shared_memory
  @@ fun { save; pages; shared; id } ->
  Masc_test_rbac_fixture.with_unreadable_zone (fun () ->
    succeeds (save ~bearer:admin ~settles:[] "settles-nothing");
    check bool "a page that would end a memory is refused" false
      (Tool_result.is_success (save ~bearer:admin ~settles:[ id ] "settles-one")));
  check (list string) "and is not written" [ "settles-nothing.md" ] (pages ());
  check (list string) "the memory is still shared" [ id ] (shared ())
;;

let () =
  run "wiki_settles_access"
    [ ( "tools/call"
      , [ test_case "a reader of the memory ends it and a namesake service does not" `Quick
            a_reader_of_the_memory_ends_it_and_a_namesake_service_does_not
        ; test_case "unreadable rights refuse before the page is written" `Quick
            unreadable_rights_refuse_before_the_page_is_written
        ] )
    ]
;;
