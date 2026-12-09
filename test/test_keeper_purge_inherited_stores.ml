(* The dashboard Keeper purge removes the per-Keeper stores that sit outside
   the Keeper's runtime directory, so a later Keeper with the same name does
   not read them as its own
   (RFC-deleting-a-keeper-removes-what-was-made-for-it 3.2). *)

open Alcotest

module Workspace = Masc.Workspace
module Shutdown = Masc.Keeper_shutdown_types
module Approval = Masc.Keeper_tool_approval_mode

(* Neither name is part of a path another store uses. *)
let purged = "zq-purged"
let kept = "zq-kept"

let write path text =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)
;;

let with_base_path f =
  Masc_test_deps.with_process_env Env_config_core.base_path_env_key None @@ fun () ->
  Masc_test_deps.with_process_env Env_config_core.config_dir_env_key None @@ fun () ->
  Eio_main.run @@ fun _env ->
  let base_path = Filename.temp_dir "purge-inherited-stores-" "" in
  Config_dir_resolver.reset ();
  Fun.protect
    ~finally:(fun () ->
      Config_dir_resolver.reset ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let config = Workspace.default_config base_path in
      let (_ : string) = Workspace.init config ~agent_name:None in
      Fs_compat.mkdir_p
        (Filename.dirname (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path));
      f config base_path)
;;

let purge config keeper_name =
  Server_dashboard_http_delete_actions.For_testing.purge_keeper_artifacts
    config
    ~keeper_name
    ~remove_configuration:false
    { Shutdown.requested_name = keeper_name }
;;

let purge_exn config keeper_name =
  match purge config keeper_name with
  | Ok () -> ()
  | Error detail -> failf "artifact purge of %s: %s" keeper_name detail
;;

let sqlite_files db_path =
  [ db_path; db_path ^ "-wal"; db_path ^ "-shm"; db_path ^ "-journal" ]
;;

(* One file for every store the purge removes by path, under the name each
   store's own path function gives. *)
let store_files ~base_path keeper_name =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  [ "tool usage"
  , [ Masc.Keeper_registry_tool_usage_persistence.tool_usage_path ~base_path keeper_name ]
  ; ( "memory digest"
    , [ Masc.Keeper_memory_digest.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name ] )
  ; ( "memory search index"
    , sqlite_files (Masc.Keeper_memory_search_index.db_path ~keepers_dir ~keeper_id:keeper_name) )
  ; ( "memory archive"
    , [ Masc.Librarian_log_store.archive_path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name ] )
  ; ( "compaction store"
    , sqlite_files (Masc.Keeper_compaction.db_path ~keepers_dir ~keeper_id:keeper_name) )
  ; "ask log", [ Masc.Keeper_ask_store.log_path ~base_path ~keeper_name ]
  ; ( "external attention log"
    , [ Masc.Keeper_external_attention.attention_path ~base_path ~keeper_name ] )
  ]
;;

let write_store_files ~base_path keeper_name =
  let files = store_files ~base_path keeper_name in
  List.iter (fun (_, paths) -> List.iter (fun path -> write path "left behind\n") paths) files;
  files
;;

let present files =
  List.concat_map
    (fun (label, paths) ->
       List.filter_map
         (fun path -> if Sys.file_exists path then Some (label ^ ": " ^ path) else None)
         paths)
    files
;;

let missing files =
  List.concat_map
    (fun (label, paths) ->
       List.filter_map
         (fun path -> if Sys.file_exists path then None else Some (label ^ ": " ^ path))
         paths)
    files
;;

let test_purge_removes_the_stores_a_successor_would_read () =
  with_base_path @@ fun config base_path ->
  let purged_files = write_store_files ~base_path purged in
  let kept_files = write_store_files ~base_path kept in
  check (list string) "every store file is written" [] (missing purged_files);
  purge_exn config purged;
  check (list string) "no store file of the purged Keeper is left" [] (present purged_files);
  check (list string) "another Keeper's stores stay" [] (missing kept_files);
  purge_exn config purged
;;

let approval_mode =
  testable
    (fun formatter mode -> Format.pp_print_string formatter (Approval.mode_to_string mode))
    ( = )
;;

let stored_overrides ~base_path =
  match Approval.keeper_overrides ~base_path with
  | Error detail -> failf "tool approval store: %s" detail
  | Ok rows ->
    List.sort String.compare
      (List.map (fun (row : Approval.override_row) -> row.keeper_name) rows)
;;

let set_mode registry ~base_path keeper_name mode =
  match Approval.set registry ~base_path ~actor:"test" ~keeper_name mode with
  | Ok (Approval.Applied | Approval.Applied_audit_failed _) -> ()
  | Error detail -> failf "set tool approval of %s: %s" keeper_name detail
;;

(* The registry is one per process. Each case leaves both names at the
   default, with the store file out of the way first so the reset can write. *)
let with_registry ~base_path f =
  let registry = Approval.shared () in
  let store = Masc.Keeper_gate_path.tool_approval_modes ~base_path in
  Fun.protect
    ~finally:(fun () ->
      (try Sys.remove store with
       | Sys_error _ -> ());
      List.iter
        (fun keeper_name ->
           ignore (Approval.set registry ~base_path ~actor:"test" ~keeper_name Approval.Auto))
        [ purged; kept ])
    (fun () -> f registry store)
;;

let contains ~sub text =
  let sub_length = String.length sub in
  let rec from index =
    index + sub_length <= String.length text
    && (String.equal (String.sub text index sub_length) sub || from (index + 1))
  in
  from 0
;;

(* Turns read the stance from the process registry, so the purge has to clear
   the registry and the stored row together: without a server restart the
   name reads [Auto] again. *)
let test_purge_revokes_the_tool_approval_override () =
  with_base_path @@ fun config base_path ->
  with_registry ~base_path @@ fun registry _store ->
  set_mode registry ~base_path purged Approval.Yolo;
  set_mode registry ~base_path kept Approval.Yolo;
  check (list string) "both overrides are stored" [ kept; purged ] (stored_overrides ~base_path);
  purge_exn config purged;
  check approval_mode "the purged name reads the default" Approval.Auto
    (Approval.resolve registry ~keeper_name:purged);
  check approval_mode "another Keeper keeps its stance" Approval.Yolo
    (Approval.resolve registry ~keeper_name:kept);
  check (list string) "only the other Keeper's row is stored" [ kept ]
    (stored_overrides ~base_path);
  purge_exn config purged;
  check (list string) "a second purge changes nothing" [ kept ] (stored_overrides ~base_path)
;;

(* An override can be live with no stored row, when the store file was taken
   away by hand. The purge clears the registry all the same. *)
let test_purge_revokes_an_override_that_is_only_live () =
  with_base_path @@ fun config base_path ->
  with_registry ~base_path @@ fun registry store ->
  set_mode registry ~base_path purged Approval.Yolo;
  Sys.remove store;
  check (list string) "no row is stored" [] (stored_overrides ~base_path);
  purge_exn config purged;
  check approval_mode "the purged name reads the default" Approval.Auto
    (Approval.resolve registry ~keeper_name:purged)
;;

(* Every Keeper's row is in one file. When that file cannot be read the purge
   cannot tell whether this Keeper's row is in it and would come back at the
   next server start, so it stops and names the file. The name reads the
   default from that moment, and the purge passes once the file is repaired. *)
let test_purge_stops_on_an_unreadable_tool_approval_store () =
  with_base_path @@ fun config base_path ->
  with_registry ~base_path @@ fun registry store ->
  set_mode registry ~base_path purged Approval.Yolo;
  check bool "the store is written" true (Sys.file_exists store);
  write store "not json";
  (match purge config purged with
   | Ok () -> fail "the purge passed a tool approval store it could not read"
   | Error detail ->
     check bool "the error names the store file" true
       (contains ~sub:(Filename.basename store) detail));
  check approval_mode "the purged name reads the default at once" Approval.Auto
    (Approval.resolve registry ~keeper_name:purged);
  Sys.remove store;
  purge_exn config purged
;;

let () =
  run
    "keeper_purge_inherited_stores"
    [ ( "purge"
      , [ test_case
            "removes the stores a successor would read"
            `Quick
            test_purge_removes_the_stores_a_successor_would_read
        ; test_case
            "revokes the tool approval override"
            `Quick
            test_purge_revokes_the_tool_approval_override
        ; test_case
            "revokes an override that is only live"
            `Quick
            test_purge_revokes_an_override_that_is_only_live
        ; test_case
            "stops on an unreadable tool approval store"
            `Quick
            test_purge_stops_on_an_unreadable_tool_approval_store
        ] )
    ]
;;
