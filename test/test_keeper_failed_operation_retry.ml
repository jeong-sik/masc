(** The pass after ready over the real Owner registry and the real stores: the
    Keeper that a start installed gets the row its failed request lacks, and a
    Keeper that was removed since, or a new one with the same name, gets
    nothing. *)

open Alcotest
open Masc
module Registry = Keeper_owner_registry
module Retry = Keeper_failed_operation_retry
module Projection = Keeper_chat_failure_projection
module Store = Keeper_chat_operation_store
module Journal = Keeper_chat_event_log

let keeper_name = "failed-before"
let operation_id = "op-failed-before"

let ok_or_fail to_string = function
  | Ok value -> value
  | Error error -> fail (to_string error)
;;

let make_dir path =
  try Unix.mkdir path 0o755 with
  | Unix.Unix_error (Unix.EEXIST, _, _) -> ()
;;

let transcript_path base_path = Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name
let journal_path base_path = Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id

let new_meta () =
  let meta =
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ "name", `String keeper_name
        ; "trace_id", `String ("trace-" ^ keeper_name)
        ; "activation_mode", `String "manual"
        ])
    |> ok_or_fail Fun.id
  in
  { meta with Keeper_meta_contract.keeper_id = Some (Keeper_id.Uid.generate ()) }
;;

let operation_source =
  let thread_id = "keeper:" ^ keeper_name in
  Keeper_chat_operation_payload.source_to_json
    ~submitted_by:"masc-tui"
    ~thread_id
    ~continuation_channel:(Keeper_continuation_channel.dashboard ~thread_id |> Result.get_ok)
    ~surface:(Surface_ref.Dashboard { session_id = None })
    ~channel:""
    ~channel_user_id:""
    ~channel_user_name:""
    ~channel_workspace_id:""
    ~conversation_id:None
    ~external_message_id:None
    ~workspace_id:None
    ~extra_mentions:[]
    ~sender_keeper:None
    ~user_row_origin:Keeper_chat_store.Needs_append
  |> Result.get_ok
;;

let store_failed_request config =
  let path =
    Store.path_for_keeper
      ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config)
      ~keeper_name
  in
  make_dir (Filename.dirname path);
  let store = Store.open_or_create ~path |> ok_or_fail Store.error_to_string in
  Fun.protect ~finally:(fun () -> ignore (Store.close store)) @@ fun () ->
  let operation_id =
    Keeper_chat_operation.Operation_id.of_string operation_id |> Result.get_ok
  in
  let now = Unix.gettimeofday () in
  ignore
    (Keeper_chat_operation_queue.submit store ~now ~operation_id ~source:operation_source
       ~input:(`Assoc [ "message", `String "accepted request" ])
     |> ok_or_fail Store.error_to_string);
  ignore (Keeper_chat_operation_queue.claim_next store ~now |> ok_or_fail Store.error_to_string);
  Keeper_chat_operation_settlement.fail_running store ~now ~operation_id ~kind:Keeper_chat_operation.Turn_cancelled
    ~detail:"cancelled" ~outcome_ref:None
  |> ok_or_fail Store.error_to_string
;;

(* The transcript could not take the row of the failed request, and its journal
   took the end. The start leaves such a failure to the pass after ready. *)
let with_installed_keeper f =
  let base_path = Filename.temp_dir "keeper-failed-operation-retry" "" in
  Fun.protect ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path) @@ fun () ->
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "operator"));
  Keeper_meta_store.replace_snapshot config (new_meta ()) |> ok_or_fail Fun.id;
  let failed = store_failed_request config in
  let transcript = transcript_path base_path in
  make_dir (Filename.dirname transcript);
  Unix.mkdir transcript 0o755;
  (match Projection.persist ~base_path ~keeper_name failed with
   | Ok (Projection.Projected { transcript = Error _; journal = Ok _ }) -> ()
   | Ok _ | Error _ -> fail "the fixture needs a journal end without a transcript row");
  Unix.rmdir transcript;
  Eio.Switch.run @@ fun sw ->
  check int "the start installs the Keeper" 1
    (Registry.install_from_store ~sw ~operation_runner:None config
     |> ok_or_fail Registry.install_error_to_string);
  check bool "the start leaves the row out" false (Sys.file_exists transcript);
  f ~base_path (Retry.of_installed_owners ~base_path)
;;

(* What a finished purge leaves: no metadata and no files. The owner stays in
   the registry with its list of failures. *)
let purge base_path =
  let owner = Registry.get ~base_path ~keeper_name |> ok_or_fail Registry.lookup_error_to_string in
  let meta =
    match (Keeper_owner.projection owner).Keeper_owner_reducer.meta with
    | Some meta -> meta
    | None -> fail "the Keeper has no metadata to remove"
  in
  (match
     Registry.apply_meta ~base_path ~keeper_name
       (Keeper_owner_reducer.Delete_if_snapshot (Keeper_meta_json.Snapshot_digest.of_meta meta))
     |> ok_or_fail Registry.command_error_to_string
   with
   | None -> ()
   | Some _ -> fail "the metadata is still there");
  let remove path = if Sys.file_exists path then Sys.remove path in
  Keeper_chat_store.purge_transcript (transcript_path base_path) ~remove;
  remove (journal_path base_path);
  Unix.rmdir (Filename.dirname (journal_path base_path))
;;

let check_nothing_came_back base_path =
  let transcript = transcript_path base_path in
  check (list string) "no file of the removed Keeper is back" []
    (List.filter Sys.file_exists
       [ transcript
       ; Keeper_chat_store.chat_index_path transcript
       ; Filename.dirname (journal_path base_path)
       ])
;;

let test_the_installed_keeper_gets_its_missing_row () =
  with_installed_keeper @@ fun ~base_path retry ->
  Retry.run retry;
  check int "the failed request has its row" 1
    (Keeper_chat_store.load ~base_dir:base_path ~keeper_name
     |> List.filter (fun (row : Keeper_chat_store.chat_message) ->
       Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Request_failure)
     |> List.length)
;;

let test_a_removed_keeper_gets_nothing_back () =
  with_installed_keeper @@ fun ~base_path retry ->
  purge base_path;
  Retry.run retry;
  check_nothing_came_back base_path
;;

let test_a_new_keeper_with_the_same_name_gets_no_old_failure () =
  with_installed_keeper @@ fun ~base_path retry ->
  purge base_path;
  (match
     Registry.create_meta ~base_path (new_meta ())
     |> ok_or_fail Registry.command_error_to_string
   with
   | Some _ -> ()
   | None -> fail "the new Keeper was not created");
  Retry.run retry;
  check_nothing_came_back base_path
;;

let () =
  run "Keeper failed operation retry"
    [ ( "after ready"
      , [ test_case "the installed Keeper gets its missing row" `Quick
            test_the_installed_keeper_gets_its_missing_row
        ; test_case "a removed Keeper gets nothing back" `Quick
            test_a_removed_keeper_gets_nothing_back
        ; test_case "a new Keeper with the same name gets no old failure" `Quick
            test_a_new_keeper_with_the_same_name_gets_no_old_failure
        ] )
    ]
;;
