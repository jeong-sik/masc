(* RFC an-idle-tui-receives-only-changes-it-draws §4.1 E2: a backlog commit
   tells its workspace's readers as [Backlog], and only its own workspace. *)

open Alcotest
open Masc

let ok_or_fail = function
  | Ok value -> value
  | Error detail -> fail detail
;;

let with_observed_backlog ?before_backlog_announce test =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Unix.realpath (Filename.temp_dir "backlog-announce-" "") in
  Fun.protect
    ~finally:(fun () ->
      Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ());
      Fs_compat.remove_tree base_path)
    (fun () ->
      let config = Workspace.default_config base_path in
      check string "the fixture uses its private workspace" base_path config.base_path;
      ignore (Workspace.init config ~agent_name:None);
      Workspace_dataset_event.install_store_observers ?before_backlog_announce ();
      let heard = ref 0 in
      let id = "backlog-announce" in
      Sse.subscribe_external ~may_read:(fun _ -> true) ~id
        ~callback:(fun (event : Sse.external_event) ->
          match event.ext_payload with
          | `Assoc fields
            when Json_util.assoc_string_opt "type" event.ext_payload
                 = Some Workspace_dataset_event.event_type ->
            (match Workspace_dataset_event.of_fields fields with
             | Ok Workspace_dataset_event.Backlog -> incr heard
             | Ok _ | Error _ -> ())
          | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> ())
        ();
      Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () -> test config heard))
;;

let test_backlog_commit_announces () =
  with_observed_backlog (fun config heard ->
    let backlog = ok_or_fail (Workspace_backlog.read_backlog_r config) in
    let (_ : Workspace_backlog.write_backlog_outcome) =
      ok_or_fail (Workspace_backlog.write_backlog_result config backlog) in
    check int "a backlog commit announces Backlog once" 1 !heard;
    ok_or_fail (Workspace_backlog.repair_backlog_copies_result config
      (ok_or_fail (Workspace_backlog.read_backlog_r config)));
    check int "a repair commit announces Backlog too" 2 !heard)
;;

let test_failed_invalidation_still_announces () =
  let workspaces = ref [] in
  let before_backlog_announce ~base_path ~committed_tasks_dir:_ =
    workspaces := base_path :: !workspaces;
    failwith "test invalidation failure" in
  with_observed_backlog ~before_backlog_announce (fun config heard ->
    let mutations = ref 0 and settled = ref false in
    let previous = Atomic.exchange Workspace_hooks.on_task_mutation_fn (fun () -> incr mutations) in
    Fun.protect ~finally:(fun () -> Atomic.set Workspace_hooks.on_task_mutation_fn previous) (fun () ->
      let backlog = ok_or_fail (Workspace_backlog.read_backlog_r config) in
      let result = ok_or_fail (Workspace_backlog.write_backlog_result config backlog
          ~after_commit:(fun () -> settled := true)) in
      check int "the writer reports the committed revision" (backlog.version + 1) result.committed_revision;
      Workspace_backlog.invalidate_backlog_cache config;
      let stored = ok_or_fail (Workspace_backlog.read_backlog_r config) in
      check int "the committed revision is readable" result.committed_revision stored.version;
      check int "readers hear the commit" 1 !heard;
      check bool "the caller settles the committed write" true !settled;
      ok_or_fail (Workspace_backlog.repair_backlog_copies_result config stored);
      check int "readers also hear the repaired copies" 2 !heard;
      check int "both writes reach the task mutation observer" 2 !mutations;
      check (list string) "both invalidations used the committed workspace"
        [config.base_path; config.base_path] !workspaces))
;;

let test_invalidation_cancellation_propagates () =
  let before_backlog_announce ~base_path:_ ~committed_tasks_dir:_ =
    Eio.Cancel.sub (fun context -> Eio.Cancel.cancel context Exit; Eio.Cancel.check context) in
  with_observed_backlog ~before_backlog_announce (fun config _ ->
    let backlog = ok_or_fail (Workspace_backlog.read_backlog_r config) in
    check_raises "the callback's Eio cancellation reaches the caller" (Eio.Cancel.Cancelled Exit)
      (fun () -> ignore (Workspace_backlog.write_backlog_result config backlog)))
;;

let test_committed_task_directory () =
  let scopes = ref [] in
  let before_backlog_announce ~base_path:_ ~committed_tasks_dir =
    scopes := committed_tasks_dir :: !scopes in
  with_observed_backlog ~before_backlog_announce (fun config heard ->
    let logical = Workspace.masc_dir config in
    let original = Filename.concat config.base_path "original" in
    let shared = Filename.concat config.base_path "shared" in
    let other = Filename.concat config.base_path "other" in
    let tasks root = Filename.concat root Workspace_utils.tasks_dirname in
    let retarget root =
      let link = logical ^ ".next" in
      Unix.symlink root link;
      Unix.rename link logical in
    let read_primary () =
      Workspace_backlog.invalidate_backlog_cache config;
      ok_or_fail (Workspace_backlog.read_backlog_r config) in
    Unix.rename logical original;
    Unix.mkdir shared 0o700;
    Unix.symlink (tasks original) (tasks shared);
    retarget shared;
    let stable = ok_or_fail (Workspace_backlog.write_backlog_result config (read_primary ())) in
    check (list (option string)) "a shared tasks directory is identified by its physical path"
      [Some (tasks original)] !scopes;
    let current = read_primary () in
    let primary = Workspace_backlog.backlog_path config in
    Fs_compat.mkdir_p (tasks other);
    Fs_compat.save_file (Filename.concat (tasks other) (Filename.basename primary))
      (In_channel.with_open_bin primary In_channel.input_all);
    let hook = Workspace_backlog.between_backlog_copy_writes_hook in
    let previous = Atomic.exchange hook (fun () -> retarget other) in
    let moved = Fun.protect ~finally:(fun () -> Atomic.set hook previous) (fun () ->
        ok_or_fail (Workspace_backlog.write_backlog_result config current)) in
    check (list (option string)) "the retargeted primary cannot prove the committed directory"
      [None; Some (tasks original)] !scopes;
    check int "the new target kept its own older primary" stable.committed_revision (read_primary ()).version;
    retarget original;
    let committed = read_primary () in
    check int "the write landed in the original directory" moved.committed_revision committed.version;
    ok_or_fail (Workspace_backlog.repair_backlog_copies_result config committed);
    ok_or_fail (Workspace_goal_index.write_goal_task_links_result config ["goal", ["task"]]);
    check (list (option string)) "a repair and a Goal link commit carry no descriptor proof"
      [None; None; None; Some (tasks original)] !scopes;
    check int "each committed change reached the dataset observer" 4 !heard)
;;

let () =
  run "backlog_announce"
    [ "commit",
      [ test_case "backlog commits announce" `Quick test_backlog_commit_announces
      ; test_case "failed invalidation preserves commit and notification" `Quick test_failed_invalidation_still_announces
      ; test_case "invalidation cancellation propagates" `Quick test_invalidation_cancellation_propagates
      ; test_case "committed Task directory and retargeted workspace" `Quick test_committed_task_directory ] ]
;;
