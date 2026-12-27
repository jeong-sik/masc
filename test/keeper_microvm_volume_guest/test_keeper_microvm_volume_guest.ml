(* Ordinary CI runs the trial on private directories with GNU tools. Only
   an explicit command-line option selects a real Apple image. *)
module T = Trial_volumes
module Vm = Masc.Keeper_sandbox_microvm
module Claims = Masc.Keeper_sandbox_microvm_volume_claims
module Marker = Masc.Keeper_sandbox_microvm_volume_claim_scripts
module Record = Masc.Keeper_microvm_volume_record
module Copying = Masc.Keeper_microvm_volume_copying
module Asking = Masc.Keeper_microvm_volume_asking
module Ask = Masc.Keeper_ask
module Store = Masc.Keeper_ask_store
module Removal = Masc.Keeper_microvm_old_volume_removal

let with_folders ?apple_image use =
  let root = Unix.realpath (Filename.temp_dir "masc-volume-trial-" "") in
  T.with_cleanup ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let keeper_name =
      let unique = Uuidm.v4_gen (Random.State.make_self_init ()) () |> Uuidm.to_string in
      "trial-" ^ String.sub unique 0 18
    in
    let workspace name =
      let base_path = Filename.concat root name in
      Unix.mkdir base_path 0o700;
      List.iter (fun path ->
        if not (String.starts_with ~prefix:(base_path ^ "/") path)
        then Alcotest.fail "record is outside the trial")
        [ Record.path ~base_path ~keeper_name; Store.log_path ~base_path ~keeper_name ];
      base_path
    in
    let base_path = workspace "first" and second = workspace "second" in
    let storage, image =
      match apple_image with
      | Some image -> T.Apple, image
      | None ->
        let directory = Filename.concat root "volumes" in
        Unix.mkdir directory 0o700;
        T.Folders directory, "unused"
    in
    use (T.plan ~base_path ~second ~keeper_name ~image ~storage) second)
;;

let test_no_adoption () =
  with_folders (fun t _ ->
    let listed = [ t.source ] in
    Alcotest.(check bool) "an existing name stops setup" false (T.reserve t ~listed);
    let unexpected ~timeout_sec:_ _ = Alcotest.fail "create reached the runtime" in
    let attempt name =
      Result.is_error (T.create t ~list:(fun () -> listed) ~exec:unexpected name)
    in
    Alcotest.(check bool) "cannot adopt" true (attempt t.source);
    Alcotest.(check bool) "cannot create an unrelated name" true (attempt "unrelated");
    let timed_out ~timeout_sec:_ _ = Unix.WSIGNALED Sys.sigterm, "", "timeout" in
    Alcotest.(check bool) "an unconfirmed create stops the run" true
      (Result.is_error (T.create t ~list:(fun () -> listed) ~exec:timed_out t.copy));
    Alcotest.(check bool) "a late creation is not ours to delete" false (T.owned t t.copy);
    Alcotest.(check (list string)) "nothing to clean up" [] t.created)
;;

let test_cleanup_scope () =
  with_folders (fun t _ ->
    let exec ~timeout_sec:_ _ = Unix.WEXITED 0, "", "" in
    ignore (T.ok (T.create t ~list:(fun () -> []) ~exec t.copy));
    let delete volume_name = Vm.apple_volume_delete_argv ~volume_name in
    let allowed argv = T.removable t ~allow:[ t.source; t.copy ] argv in
    Alcotest.(check (option string)) "creation alone does not authorize deletion" None
      (T.removable t ~allow:[] (delete t.copy));
    Alcotest.(check (option string)) "allowing an uncreated name cannot authorize deletion" None
      (allowed (delete t.source));
    Alcotest.(check (option string)) "no second name can ride along" None
      (allowed (delete t.copy @ [ t.source ]));
    Alcotest.(check (option string)) "just the copy" (Some t.copy) (allowed (delete t.copy)))
;;

exception Interrupted
exception Cleanup_failed

let test_both_failures () =
  let broken () = raise Cleanup_failed in
  let interrupted () = raise Interrupted in
  (match T.with_cleanup ~finally:broken interrupted with
   | exception Eio.Exn.Multiple [ (Interrupted, _); (Cleanup_failed, _) ] -> ()
   | _ -> Alcotest.fail "both errors must reach the caller");
  Alcotest.check_raises "a cleanup failure also fails a successful trial" Cleanup_failed
    (fun () -> T.with_cleanup ~finally:broken Fun.id);
  Alcotest.check_raises "a successful cleanup preserves the original error" Interrupted
    (fun () -> T.with_cleanup ~finally:Fun.id interrupted)
;;

(* The store validates a fixture reply inside the trial workspace. Nothing
   is submitted to a running Keeper or to the operator's queue. *)
let answer_copy ~base_path ~keeper_name (ask : Ask.ask) =
  let responder : Ask.responder =
    { surface = Masc.Surface_ref.Dashboard { session_id = None }
    ; actor_id = None
    ; display_name = None
    }
  in
  let submissions = [ "other_volume", Ask.Chose { choice_ids = [ "copy" ] } ] in
  match Store.answer ~admit:(fun _ -> Ok ()) ~base_path ~keeper_name ~ask_id:ask.ask_id
          ~submissions ~responder ~now:ask.asked_at with
  | Ok _ -> ()
  | Error failure -> Alcotest.fail (Store.answer_failure_to_string failure)
;;

let exercise (t : T.t) second =
  let { T.base_path; keeper_name; source; copy; image; other; _ } = t in
  let timeout_sec = T.timeout_sec and created_at = T.at in
  let run = T.run t ~allow:[] in
  let record () = T.ok (Record.load ~base_path ~keeper_name) in
  let request =
    { Asking.run
    ; run_helper = (fun _ -> Alcotest.fail "unexpected copy on restart")
    ; available_bytes = Copying.available_bytes
    ; in_background = (fun _ -> Alcotest.fail "unexpected background work")
    ; timeout_sec; base_path; keeper_name; created_at; image
    }
  in
  let boot ?(run = run) workspace expected =
    let chosen = Asking.for_boot { request with run; base_path = workspace } in
    Alcotest.(check string) "boot selects the recorded volume" expected (T.ok chosen)
  in
  let remove_source ~allow =
    Removal.delete ~run:(T.run t ~allow) ~timeout_sec ~base_path ~image
      ~keeper_here:(fun name -> Ok (String.equal name keeper_name)) ~volumes:[ source ]
  in
  let make_copy run_helper =
    T.ok
      (Copying.copy ~run ~run_helper ~available_bytes:Copying.available_bytes ~timeout_sec
         ~base_path ~keeper_name ~created_at ~now:(fun () -> T.at) ~source ~image
         ~expected:(record ()) ~while_working:true)
  in
  let write volume script = T.guest t ~volume (T.Write script) in
  let read volume script = T.guest t ~volume (T.Read script) in
  let ownership =
    let keeper = T.keeper_identity () in
    Printf.sprintf
      {|test "$(id -u):$(id -g)" = "%s"
test "$(stat -c '%%u:%%g:%%a' work)" = "%s:700"
test "$(stat -c '%%u:%%g:%%a' work/shared)" = "%s:640"
|}
      keeper keeper keeper
  in
  let original =
    ownership ^ {|test "$(cat work/shared)" = original
test "$(cat .masc-volume-notes)" = retained
test ! -e work/second
test ! -e work/after-copy
test ! -e unfinished|}
  in
  List.iter (fun volume -> T.guest t ~volume T.Prepare) [ source; other ];
  write source "printf original > work/shared && chmod 640 work/shared";
  write other "printf independent > work/second";
  T.ok (Claims.add_apple_work_volume_claim ~run ~timeout_sec ~keeper_name ~volume_name:source
          ~image ~claimant:(Record.workspace_of ~base_path));
  T.ok (Record.note_in_use ~base_path ~keeper_name ~created_at ~volume:source);
  T.ok (Record.note_in_use ~base_path:second ~keeper_name ~created_at ~volume:other);
  boot base_path source;
  boot second other;
  (match remove_source ~allow:[] with
   | [ _, Removal.Held obstacles ]
     when List.mem Masc.Keeper_microvm_old_volumes.In_use_here obstacles -> ()
   | _ -> Alcotest.fail "the current source must be held");
  (* Stop at a deterministic boundary. The real target exists and has data,
     but the copy helper has not run. No clock or process-kill race. *)
  (match make_copy (fun _ -> T.guest t ~volume:copy T.Leave_partial; raise Interrupted) with
   | exception Interrupted -> ()
   | _ -> Alcotest.fail "the interrupted destination was accepted");
  let pending = record () in
  (match Record.stopped_while_working ~base_path ~created_at pending with
   | Some stopped ->
     Alcotest.(check string) "pending target" copy stopped.copy;
     Alcotest.(check string) "original kept" source stopped.working_on
   | None -> Alcotest.fail "no interrupted copy on disk");
  let question () =
    match Store.rows_result ~base_path ~keeper_name with
    | Ok (Store.Stored_rows [ _, (ask, Ask.Open) ]) -> ask
    | Ok (Store.Stored_rows _ | Store.Missing_log) ->
      Alcotest.fail "expected exactly one durable recovery question"
    | Error error -> Alcotest.fail (Store.read_error_to_string error)
  in
  let before_delete = ref None in
  let recover ~timeout_sec argv =
    let allow = [ copy ] in
    if T.removable t ~allow argv = Some copy then
      before_delete := Some (question ()).Ask.ask_id;
    T.run t ~allow ~timeout_sec argv
  in
  boot ~run:recover base_path source;
  Alcotest.(check bool) "no unfinished destination" false (List.mem copy (T.listed t ()));
  boot base_path source;
  let ask = question () in
  Alcotest.(check (option string)) "same question before deletion and after another boot"
    (Some ask.Ask.ask_id) !before_delete;
  read source original;
  Printf.printf "Recovered the original after an interruption following allocation.\n%!";
  answer_copy ~base_path ~keeper_name ask;
  let queued = ref None in
  let in_background job =
    if Option.is_some !queued then Alcotest.fail "more than one retry";
    queued := Some job;
    Ok ()
  in
  let retry = Asking.for_boot { request with run_helper = T.copy_helper t; in_background } in
  (match retry, !queued with
   | Error _, Some job -> job ()
   | Error detail, None -> Alcotest.fail detail
   | Ok _, _ -> Alcotest.fail "boot proceeded before the copy completed");
  let leaving_at =
    match record () with
    | Some { Record.leaving = Some { old_volume; because = { answer = Record.Copy; at } }; _ }
      when String.equal old_volume source -> at
    | _ -> Alcotest.fail "the retry did not record leaving the source for its copy"
  in
  T.ok (Copying.tell_the_original ~run:(T.run ~leaving_at t ~allow:[]) ~timeout_sec
          ~base_path ~keeper_name ~image);
  boot base_path copy;
  read copy (original ^ "\ntest ! -e " ^ Filename.quote Marker.volume_claims_marker_name);
  write copy "printf new > work/after-copy";
  read source original;
  boot second other;
  let private_files =
    {|test "$(cat work/second)" = independent
test ! -e work/shared
test ! -e work/after-copy|}
  in
  read other private_files;
  (match remove_source ~allow:[ source ] with
   | [ _, Removal.Deleted ] -> ()
   | [ _, Removal.Failed detail ] -> Alcotest.fail detail
   | _ -> Alcotest.fail "only the old source should have been removed");
  boot base_path copy;
  read copy (ownership ^ {|test "$(cat work/after-copy)" = new && test "$(cat work/shared)" = original|});
  read other private_files;
  Printf.printf "Verified guest files and restart selections after deleting the old source.\n%!"
;;

let trial ?apple_image () =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Process_eio.init ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
      ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env);
    T.with_cleanup ~finally:(fun () -> Process_eio.reset_for_testing (); Fs_compat.clear_fs ())
      (fun () -> with_folders ?apple_image (fun t second ->
        Printf.printf "Trial volumes: %s\n%!" (String.concat ", " (T.names t));
        T.with_volumes t (fun () -> exercise t second))));
  Printf.printf "Verified cleanup of the three trial names.\n%!"
;;

let live image =
  if Unix.getuid () = 0 then invalid_arg "run as the non-root Keeper host user";
  if String.trim image = "" || String.starts_with ~prefix:"-" image
  then invalid_arg "expected an installed Apple sandbox image";
  trial ~apple_image:image ()
;;

let test_in_folders () =
  if Sys.command "find --version >/dev/null 2>&1 && stat --version >/dev/null 2>&1" <> 0
  then Alcotest.skip ();
  trial ()
;;

let () =
  match Array.to_list Sys.argv with
  | [ _; "--apple-image"; image ] -> live image
  | _ ->
    Alcotest.run "Keeper volume guest trial"
      [ "isolation",
        [ Alcotest.test_case "no adoption or late create" `Quick test_no_adoption
        ; Alcotest.test_case "delete only a created and selected volume" `Quick test_cleanup_scope
        ; Alcotest.test_case "report trial and cleanup failures" `Quick test_both_failures
        ; Alcotest.test_case "interrupt, return, copy and remove on folders" `Quick test_in_folders
        ]
      ]
;;
