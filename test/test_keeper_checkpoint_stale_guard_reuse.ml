open Alcotest
open Masc
open Test_keeper_checkpoint_stale_guard_fixture

(* A Keeper turn's checkpoint names the runtime the turn ran on, and Keepers on
   one runtime share that name. The store learns the Keeper from the save. *)
let shared_runtime_agent_name = "agent_core-test-runtime"

let kept_keeper = "proof-test-keeper"

let make_runtime_checkpoint ~session_id ~turn_count ~marker =
  { (make_checkpoint ~session_id ~turn_count ~marker) with
    agent_name = shared_runtime_agent_name }
;;

(* A Keeper's save that must write: the route the save says it was planned
   by. *)
let save_kept_route ~keeper_name ~session_dir (ckpt : Agent_core.Checkpoint.t) label =
  match
    Keeper_checkpoint_store.save_agent_core_for_keeper ~boundary:Agent_core.Checkpoint_objects.Turn_closes ~keeper_name
      ~history_retained:(history_retained ()) ~session_dir ckpt
  with
  | Ok (Keeper_checkpoint_store.Saved { plan_route; _ }) -> plan_route
  | Ok (Keeper_checkpoint_store.Stale_noop _) -> fail (label ^ " was a stale noop")
  | Error e -> fail (label ^ " unexpectedly failed: " ^ e)
;;

let save_kept_ok ~keeper_name ~session_dir ckpt label =
  ignore (save_kept_route ~keeper_name ~session_dir ckpt label : Keeper_checkpoint_store.plan_route)
;;

let load_or_fail ~session_dir ~session_id label =
  match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id with
  | Ok checkpoint -> checkpoint
  | Error error ->
    failf "%s: %s" label (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
;;

let load_for_save_or_fail ~keeper_name ~session_dir ~session_id label =
  match Keeper_checkpoint_store.load_agent_core_for_save ~keeper_name ~session_dir ~session_id with
  | Ok checkpoint -> checkpoint
  | Error error ->
    failf "%s: %s" label (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
;;

(* A workspace keeps every trace under one session root, as
   [<root>/<trace>/<trace>.json]; [temp_dir] gives [<root>/session]. *)
let sibling_session_dir session_dir name =
  let dir = Filename.concat (Filename.dirname session_dir) name in
  Unix.mkdir dir 0o755;
  dir
;;

(* A history big enough that encoding all of it again shows in the bytes a
   save allocates, next to the one message a turn adds. *)
let messages_in_the_reuse_fixture = 200

let bytes_per_reuse_fixture_message = 20_000

let fixture_text role body : Agent_core.Types.message =
  { origin = Llm_provider.Types.Conversation
  ; role
  ; content = [ Agent_core.Types.Text body ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

let fixture_checkpoint ~session_id ~turn_count messages =
  { (make_runtime_checkpoint ~session_id ~turn_count ~marker:"m") with
    Agent_core.Checkpoint.messages }
;;

let fixture_history () =
  List.init messages_in_the_reuse_fixture (fun index ->
    fixture_text
      (if index mod 2 = 0 then Agent_core.Types.User else Agent_core.Types.Assistant)
      (String.make bytes_per_reuse_fixture_message 'x' ^ string_of_int index))
;;

(* How a Keeper's save was planned, as the save's outcome names it. *)
type save_route =
  | Onto_head
  | In_full of string  (** why: {!Keeper_checkpoint_store.full_plan_reason_label} *)
  | After_base of string

  (** why, as for [In_full] *)

let save_route_to_string = function
  | Onto_head -> "onto the stored head"
  | In_full reason -> "in full (" ^ reason ^ ")"
  | After_base reason -> "after the tail's base (" ^ reason ^ ")"
;;

let save_route = Alcotest.testable (Fmt.of_to_string save_route_to_string) ( = )

let save_route_of_plan : Keeper_checkpoint_store.plan_route -> save_route = function
  | Keeper_checkpoint_store.Planned_onto_head -> Onto_head
  | Keeper_checkpoint_store.Planned_in_full reason ->
    In_full (Keeper_checkpoint_store.full_plan_reason_label reason)
  | Keeper_checkpoint_store.Planned_after_base reason ->
    After_base (Keeper_checkpoint_store.full_plan_reason_label reason)
;;

(* A save of [next] for [keeper_name]: the route it was planned by, and the
   bytes it allocated per byte of the document a whole-history save writes.
   The files must hold [next] afterwards whatever the route. *)
let save_and_measure ~keeper_name ~session_dir (next : Agent_core.Checkpoint.t) label =
  let document_bytes = float_of_int (String.length (Agent_core.Checkpoint.to_string next)) in
  let before = Gc.allocated_bytes () in
  let plan_route = save_kept_route ~keeper_name ~session_dir next label in
  let allocated = Gc.allocated_bytes () -. before in
  let path =
    Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:next.session_id
  in
  check string (label ^ ": the files hold what to_string writes")
    (Agent_core.Checkpoint.to_string next)
    (Agent_core.Checkpoint.to_string (decode_head_files ~session_dir path));
  save_route_of_plan plan_route, allocated /. document_bytes
;;

let save_route_of ~keeper_name ~session_dir next label =
  fst (save_and_measure ~keeper_name ~session_dir next label)
;;

(* A save planned onto the stored head of records that a load gave encodes
   the new message only, under a quarter of the document. A full plan of
   those records encodes each of them again. *)
let most_bytes_a_save_onto_the_head_may_allocate_per_document_byte = 0.25

let append (cp : Agent_core.Checkpoint.t) ~turn_count body =
  { cp with
    Agent_core.Checkpoint.turn_count
  ; messages = cp.messages @ [ fixture_text Agent_core.Types.User body ]
  }
;;

(* A Keeper's save keeps the proof of the head it wrote, so its next save of
   the same records and one more encodes that one. The trace's first save has
   no head to plan onto, and its outcome says so apart from a missing proof. *)
let test_a_save_after_its_own_save_encodes_only_the_new_messages () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let first = fixture_checkpoint ~session_id:"after-own-save" ~turn_count:1 (fixture_history ()) in
  check save_route "the trace's first save" (In_full "no_stored_head")
    (save_route_of ~keeper_name:kept_keeper ~session_dir first "save turn 1");
  let second = append first ~turn_count:2 "turn two" in
  check save_route "the second save" Onto_head
    (save_route_of ~keeper_name:kept_keeper ~session_dir second "save turn 2");
  check save_route "the third save" Onto_head
    (save_route_of ~keeper_name:kept_keeper ~session_dir (append second ~turn_count:3 "turn three")
       "save turn 3")
;;

(* The [checkpoint_save] log line is where an operator reads a save's route:
   its fields name the bytes written, the route and the outcome, and a save
   that wrote nothing names no route. *)
let test_the_save_log_line_names_the_plan_route () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let save (ckpt : Agent_core.Checkpoint.t) =
    Keeper_checkpoint_store.save_agent_core_for_keeper ~boundary:Agent_core.Checkpoint_objects.Turn_closes
      ~keeper_name:kept_keeper ~history_retained:(history_retained ()) ~session_dir ckpt
  in
  let fields_of label result =
    match result with
    | Ok (Keeper_checkpoint_store.Saved { canonical_bytes; _ }) as saved ->
      canonical_bytes, Keeper_checkpoint_store.save_result_log_fields saved
    | Ok (Keeper_checkpoint_store.Stale_noop _) -> failf "%s was a stale noop" label
    | Error detail -> failf "%s failed: %s" label detail
  in
  let first = fixture_checkpoint ~session_id:"log-fields" ~turn_count:1 [ fixture_text Agent_core.Types.User "one" ] in
  let bytes, fields = fields_of "first save" (save first) in
  check string "the first save's fields"
    (Printf.sprintf "canonical_bytes=%d plan=full:no_stored_head outcome=saved" bytes) fields;
  let bytes, fields = fields_of "second save" (save (append first ~turn_count:2 "two")) in
  check string "the second save's fields"
    (Printf.sprintf "canonical_bytes=%d plan=onto_head outcome=saved" bytes) fields;
  check string "a stale save's fields" "canonical_bytes=unknown plan=none outcome=stale_noop"
    (Keeper_checkpoint_store.save_result_log_fields
       (Ok (Keeper_checkpoint_store.Stale_noop { incoming_turn_count = 1; known_turn_count = 2 })
         : (Keeper_checkpoint_store.save_agent_core_outcome, string) result));
  check string "a failed save's fields" "canonical_bytes=unknown plan=none outcome=error"
    (Keeper_checkpoint_store.save_result_log_fields
       (Error "refused" : (Keeper_checkpoint_store.save_agent_core_outcome, string) result))
;;

(* After a restart the turn loads the file for its save, and that load keeps
   the proof of the head it read. [forget_turn_proofs] stands in for the
   restart. *)
let test_a_save_after_a_load_for_save_encodes_only_the_new_messages () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "after-load-for-save" in
  save_kept_ok ~keeper_name:kept_keeper ~session_dir
    (fixture_checkpoint ~session_id:sid ~turn_count:1 (fixture_history ())) "save turn 1";
  Keeper_checkpoint_store.forget_turn_proofs
    ~session_root:(Filename.dirname session_dir) ~keeper_name:kept_keeper;
  let loaded = load_for_save_or_fail ~keeper_name:kept_keeper ~session_dir ~session_id:sid "load" in
  let route, bytes_per_document_byte =
    save_and_measure ~keeper_name:kept_keeper ~session_dir (append loaded ~turn_count:2 "turn two")
      "save turn 2"
  in
  check save_route "the save after the load" Onto_head route;
  check bool
    (Printf.sprintf "the save allocated %.2f bytes per document byte" bytes_per_document_byte)
    true
    (bytes_per_document_byte < most_bytes_a_save_onto_the_head_may_allocate_per_document_byte)
;;

(* After a restart a turn's load proof is over stored bytes, so the first
   exact snapshot it covers is digested in full and confirms it. The turn's
   save onto the head keeps that confirmation in its proof, and the next
   turn's load of the head it wrote inherits it, so that turn's snapshot
   encodes only its new message: the reference a full digest names, for a
   small part of the allocation. The measured snapshot runs before the full
   digest, which would leave every message's encoding in the process's
   table. Another Keeper's longer proof is tried first and refused at its
   first message. A value no kept proof covers gets the same reference from a
   full digest. *)
let most_bytes_an_exact_snapshot_onto_a_proof_may_allocate_per_document_byte = 0.25

let full_content_digest (cp : Agent_core.Checkpoint.t) =
  match Agent_core.Checkpoint_objects.content_digest (Agent_core.Checkpoint_objects.create_memo ()) cp with
  | Ok digest -> digest
  | Error error -> failf "full digest: %s" (Agent_core.Error.to_string error)
;;

let snapshot_sha256 ~session_id (cp : Agent_core.Checkpoint.t) label =
  let expected_session_id =
    match Keeper_id.Trace_id.of_string session_id with
    | Ok trace_id -> trace_id
    | Error reason -> failf "%s: trace id: %s" label reason
  in
  match Keeper_checkpoint_store.exact_snapshot_of_value ~expected_session_id cp with
  | Ok snapshot -> (Keeper_checkpoint_store.exact_snapshot_reference snapshot).sha256
  | Error error ->
    failf "%s: %s" label (Keeper_checkpoint_store.checkpoint_ref_load_error_to_string error)
;;

let test_an_exact_snapshot_of_a_turn_encodes_only_the_new_messages () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "snapshot-onto-proof" in
  save_kept_ok ~keeper_name:kept_keeper ~session_dir
    (fixture_checkpoint ~session_id:sid ~turn_count:1 (fixture_history ())) "save turn 1";
  save_kept_ok ~keeper_name:"snapshot-other-keeper" ~session_dir
    (fixture_checkpoint ~session_id:"snapshot-other-trace" ~turn_count:1
       (fixture_history () @ [ fixture_text Agent_core.Types.User "one longer" ]))
    "another Keeper's longer history";
  Keeper_checkpoint_store.forget_turn_proofs
    ~session_root:(Filename.dirname session_dir) ~keeper_name:kept_keeper;
  let first_load = load_for_save_or_fail ~keeper_name:kept_keeper ~session_dir ~session_id:sid "load after the restart" in
  let second = append first_load ~turn_count:2 "turn two" in
  let confirming = snapshot_sha256 ~session_id:sid second "the first snapshot after the restart" in
  check content_digest "the confirming snapshot names the full digest" (full_content_digest second) confirming;
  save_kept_ok ~keeper_name:kept_keeper ~session_dir second "save turn 2";
  let loaded = load_for_save_or_fail ~keeper_name:kept_keeper ~session_dir ~session_id:sid "load turn 3" in
  let produced = append loaded ~turn_count:3 "turn three" in
  let document_bytes = float_of_int (String.length (Agent_core.Checkpoint.to_string produced)) in
  let before = Gc.allocated_bytes () in
  let snapshot = snapshot_sha256 ~session_id:sid produced "the next turn's checkpoint" in
  let allocated = Gc.allocated_bytes () -. before in
  check content_digest "the reference names the full digest" (full_content_digest produced) snapshot;
  check bool
    (Printf.sprintf "the snapshot allocated %.3f bytes per document byte" (allocated /. document_bytes))
    true
    (allocated /. document_bytes
     < most_bytes_an_exact_snapshot_onto_a_proof_may_allocate_per_document_byte);
  let uncovered = append (load_or_fail ~session_dir ~session_id:sid "read-only load") ~turn_count:3 "turn three" in
  check content_digest "a value no proof covers names the same digest" (full_content_digest uncovered)
    (snapshot_sha256 ~session_id:sid uncovered "the uncovered checkpoint")
;;

(* A continuation loads the canonical, adds to it and saves over it. The read
   proved the messages it gave, so the save encodes the new one only, also in a
   process that keeps no proof of that file yet, as after a restart. *)
let snapshot_or_fail ~session_dir ~session_id label =
  match Keeper_checkpoint_store.load_agent_core_exact_snapshot ~session_dir ~session_id with
  | Ok snapshot -> snapshot
  | Error error ->
    failf "%s: %s" label (Keeper_checkpoint_store.checkpoint_ref_load_error_to_string error)
;;

let files_hold ~session_dir (expected : Agent_core.Checkpoint.t) label =
  let path =
    Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:expected.session_id
  in
  check string label
    (Agent_core.Checkpoint.to_string expected)
    (Agent_core.Checkpoint.to_string (decode_head_files ~session_dir path))
;;

let save_over ~session_dir ~source candidate =
  Keeper_checkpoint_store.save_agent_core_over_snapshot ~keeper_name:kept_keeper ~session_dir ~source
    ~boundary:Agent_core.Checkpoint_objects.Turn_closes candidate
  |> Keeper_checkpoint_store.require_confirmed_installation
;;

let installed_or_fail label = function
  | Ok (reference : Keeper_checkpoint_ref.t) -> reference
  | Error (Keeper_checkpoint_store.Not_installed { cause; _ }) ->
    failf "%s: %s" label (Keeper_checkpoint_store.checkpoint_cas_error_to_string cause)
  | Error (Keeper_checkpoint_store.Installed _) -> failf "%s: not durably confirmed" label
;;

let test_a_save_over_the_snapshot_it_goes_on_from_encodes_only_the_new_messages () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "save-over-snapshot" in
  save_kept_ok ~keeper_name:kept_keeper ~session_dir
    (fixture_checkpoint ~session_id:sid ~turn_count:1 (fixture_history ())) "save turn 1";
  Keeper_checkpoint_store.forget_turn_proofs
    ~session_root:(Filename.dirname session_dir) ~keeper_name:kept_keeper;
  let source = snapshot_or_fail ~session_dir ~session_id:sid "the read after the restart" in
  let candidate =
    append (Keeper_checkpoint_store.exact_snapshot_checkpoint source) ~turn_count:2 "the approval settled"
  in
  let document_bytes = float_of_int (String.length (Agent_core.Checkpoint.to_string candidate)) in
  let before = Gc.allocated_bytes () in
  let installed = save_over ~session_dir ~source candidate in
  let allocated = Gc.allocated_bytes () -. before in
  let reference = installed_or_fail "the save over the snapshot" installed in
  files_hold ~session_dir candidate "the files hold the candidate";
  check content_digest "the reference names the full digest" (full_content_digest candidate) reference.sha256;
  check bool
    (Printf.sprintf "the save allocated %.3f bytes per document byte" (allocated /. document_bytes))
    true
    (allocated /. document_bytes < most_bytes_a_save_onto_the_head_may_allocate_per_document_byte);
  check save_route "the turn that goes on saves onto the installed head" Onto_head
    (save_route_of ~keeper_name:kept_keeper ~session_dir (append candidate ~turn_count:3 "turn three")
       "the turn's own save")
;;

let test_a_save_over_a_snapshot_keeps_what_the_candidate_changed () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "save-over-changed" in
  let first =
    fixture_checkpoint ~session_id:sid ~turn_count:1 [ fixture_text Agent_core.Types.User "turn one" ]
  in
  let second = append first ~turn_count:2 "turn two" in
  let third = append second ~turn_count:3 "turn three" in
  List.iter
    (fun checkpoint -> save_kept_ok ~keeper_name:kept_keeper ~session_dir checkpoint "a closed turn")
    [ first; second; third ];
  let source = snapshot_or_fail ~session_dir ~session_id:sid "the read of three turns" in
  let stored = Keeper_checkpoint_store.exact_snapshot_checkpoint source in
  let changed =
    { stored with
      Agent_core.Checkpoint.turn_count = 4
    ; messages = fixture_text Agent_core.Types.User "another turn one" :: List.tl stored.messages
    }
  in
  let reference =
    save_over ~session_dir ~source changed |> installed_or_fail "the save of a changed first turn"
  in
  files_hold ~session_dir changed "the files hold the changed history";
  check content_digest "the reference names it" (full_content_digest changed) reference.sha256
;;

let test_a_save_over_a_snapshot_another_save_replaced_is_refused () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "save-over-stale" in
  save_kept_ok ~keeper_name:kept_keeper ~session_dir
    (fixture_checkpoint ~session_id:sid ~turn_count:1 [ fixture_text Agent_core.Types.User "turn one" ])
    "save turn 1";
  let turn = load_for_save_or_fail ~keeper_name:kept_keeper ~session_dir ~session_id:sid "the turn's load" in
  let source = snapshot_or_fail ~session_dir ~session_id:sid "the read beside the turn" in
  let taken = append turn ~turn_count:2 "the turn's message" in
  check save_route "the read leaves the turn's proof in place" Onto_head
    (save_route_of ~keeper_name:kept_keeper ~session_dir taken "the turn's save");
  (match
     save_over ~session_dir ~source
       (append (Keeper_checkpoint_store.exact_snapshot_checkpoint source) ~turn_count:3 "too late")
   with
   | Error
       (Keeper_checkpoint_store.Not_installed
          { cause = Keeper_checkpoint_store.Source_changed (_ : Keeper_checkpoint_ref.t); _ }) -> ()
   | Error (Keeper_checkpoint_store.Not_installed { cause; _ }) ->
     failf "refused for another reason: %s"
       (Keeper_checkpoint_store.checkpoint_cas_error_to_string cause)
   | Error (Keeper_checkpoint_store.Installed _) | Ok (_ : Keeper_checkpoint_ref.t) ->
     fail "a save over a replaced source was installed");
  files_hold ~session_dir taken "the files still hold the turn's save"
;;

(* An answer to an input wait goes on from a canonical read: it is named,
   the read and the answer are retained, and the answer is installed under
   the name it has. This process confirmed the bytes it stores, so each step
   encodes the answer only. The measured steps run before the full digest,
   which would leave every message's encoding in the process's table. *)
let test_a_value_that_goes_on_from_a_read_is_kept_and_installed_from_its_proof () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "answer-over-read" in
  save_kept_ok ~keeper_name:kept_keeper ~session_dir
    (fixture_checkpoint ~session_id:sid ~turn_count:1 (fixture_history ())) "save turn 1";
  let asking =
    append
      (load_for_save_or_fail ~keeper_name:kept_keeper ~session_dir ~session_id:sid "the asking turn's load")
      ~turn_count:2 "the question"
  in
  let (_ : Agent_core_sha256.t) = snapshot_sha256 ~session_id:sid asking "the asking turn's snapshot" in
  save_kept_ok ~keeper_name:kept_keeper ~session_dir asking "the asking turn's save";
  let source = snapshot_or_fail ~session_dir ~session_id:sid "the read the answer goes on from" in
  let source_reference = Keeper_checkpoint_store.exact_snapshot_reference source in
  let candidate =
    append (Keeper_checkpoint_store.exact_snapshot_checkpoint source) ~turn_count:2 "the answer"
  in
  let document_bytes = float_of_int (String.length (Agent_core.Checkpoint.to_string candidate)) in
  let measured label step =
    let before = Gc.allocated_bytes () in
    let result = step () in
    let per_document_byte = (Gc.allocated_bytes () -. before) /. document_bytes in
    check bool
      (Printf.sprintf "%s allocated %.3f bytes per document byte" label per_document_byte)
      true
      (per_document_byte < most_bytes_a_save_onto_the_head_may_allocate_per_document_byte);
    result
  in
  let answer =
    match
      measured "naming the answer" (fun () ->
        Keeper_checkpoint_store.exact_snapshot_of_value ~source
          ~expected_session_id:source_reference.trace_id candidate)
    with
    | Ok answer -> answer
    | Error error -> fail (Keeper_checkpoint_store.checkpoint_ref_load_error_to_string error)
  in
  let reference = Keeper_checkpoint_store.exact_snapshot_reference answer in
  let same_reference =
    testable
      (fun ppf (reference : Keeper_checkpoint_ref.t) ->
         Format.pp_print_string ppf (Agent_core_sha256.to_hex reference.sha256))
      Keeper_checkpoint_ref.equal
  in
  let retain label snapshot =
    measured label (fun () -> Keeper_checkpoint_store.retain_exact_snapshot ~session_dir snapshot)
    |> Keeper_checkpoint_store.require_confirmed_installation
    |> installed_or_fail label
  in
  check same_reference "the read is retained under its own name" source_reference
    (retain "retaining the read" source);
  check same_reference "the answer is retained under its name" reference
    (retain "retaining the answer" answer);
  check same_reference "the answer is installed under its name" reference
    (measured "installing the answer" (fun () ->
       Keeper_checkpoint_store.save_exact_snapshot_if_source ~session_dir
         ~expected_source_ref:source_reference
         ~boundary:Agent_core.Checkpoint_objects.Turn_continues answer)
     |> Keeper_checkpoint_store.require_confirmed_installation
     |> installed_or_fail "installing the answer");
  check content_digest "the name is the full digest" (full_content_digest candidate) reference.sha256;
  files_hold ~session_dir candidate "the files hold the answer";
  List.iter
    (fun (reference, (expected : Agent_core.Checkpoint.t)) ->
       match Keeper_checkpoint_store.load_retained_exact_snapshot ~session_dir ~reference with
       | Ok retained ->
         check string "a retained head holds the whole checkpoint"
           (Agent_core.Checkpoint.to_string expected)
           (Agent_core.Checkpoint.to_string (Keeper_checkpoint_store.exact_snapshot_checkpoint retained))
       | Error error -> fail (Keeper_checkpoint_store.checkpoint_cas_error_to_string error))
    [ source_reference, Keeper_checkpoint_store.exact_snapshot_checkpoint source
    ; reference, candidate
    ]
;;

let test_exact_snapshot_after_reload_uses_decoded_message_encoding () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "snapshot-decoded-number" in
  let message = { (fixture_text Agent_core.Types.User "value") with metadata = ["n", `Intlit "-0"] } in
  save_kept_ok ~keeper_name:kept_keeper ~session_dir
    (fixture_checkpoint ~session_id:sid ~turn_count:1 [message]) "save literal";
  let loaded = load_for_save_or_fail ~keeper_name:kept_keeper ~session_dir ~session_id:sid "reload literal" in
  (match loaded.messages with
   | [{metadata = ["n", `Int 0]; _}] -> ()
   | _ -> fail "the stored negative zero must decode to integer zero");
  let from_kept = snapshot_sha256 ~session_id:sid loaded "snapshot with the kept save proof" in
  let expected = full_content_digest loaded in
  check content_digest "the reloaded value names its fresh encoding" expected from_kept;
  Keeper_checkpoint_store.forget_turn_proofs ~session_root:(Filename.dirname session_dir) ~keeper_name:kept_keeper;
  check content_digest "forgetting the proof preserves the reference" from_kept
    (snapshot_sha256 ~session_id:sid loaded "snapshot after forgetting")
;;

(* A read-only load keeps no proof, so a save of its records plans in full. *)
let test_a_read_only_load_keeps_no_proof () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "read-only-load" in
  save_kept_ok ~keeper_name:kept_keeper ~session_dir
    (fixture_checkpoint ~session_id:sid ~turn_count:1 (fixture_history ())) "save turn 1";
  Keeper_checkpoint_store.forget_turn_proofs
    ~session_root:(Filename.dirname session_dir) ~keeper_name:kept_keeper;
  let loaded = load_or_fail ~session_dir ~session_id:sid "read-only load" in
  check save_route "the save after a read-only load" (In_full "no_proof")
    (save_route_of ~keeper_name:kept_keeper ~session_dir (append loaded ~turn_count:2 "turn two")
       "save turn 2")
;;

(* Another writer saves between two of the Keeper's saves. The Keeper's proof
   names a head that is gone, so its next save plans in full onto the head
   the other writer left, and the files hold the Keeper's history. *)
let test_a_save_after_another_writer_plans_in_full () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let first = fixture_checkpoint ~session_id:"another-writer" ~turn_count:1 (fixture_history ()) in
  save_kept_ok ~keeper_name:kept_keeper ~session_dir first "save turn 1";
  save_ok ~session_dir (append first ~turn_count:2 "the other writer's turn") "the other writer";
  check save_route "the Keeper's save after the other writer" (In_full "not_proven")
    (save_route_of ~keeper_name:kept_keeper ~session_dir (append first ~turn_count:3 "turn three")
       "save turn 3")
;;

(* A Keeper keeps one proof. A save under a new trace drops the proof of the
   older file. *)
let test_a_save_under_a_new_trace_drops_the_older_proof () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let old_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir old_dir) @@ fun () ->
  let new_dir = sibling_session_dir old_dir "new-session" in
  let old_trace = fixture_checkpoint ~session_id:"old-trace" ~turn_count:1 (fixture_history ()) in
  save_kept_ok ~keeper_name:kept_keeper ~session_dir:old_dir old_trace "save old trace";
  save_kept_ok ~keeper_name:kept_keeper ~session_dir:new_dir
    (make_runtime_checkpoint ~session_id:"new-trace" ~turn_count:1 ~marker:"new") "save new trace";
  check save_route "the old trace's next save" (In_full "no_proof")
    (save_route_of ~keeper_name:kept_keeper ~session_dir:old_dir
       (append old_trace ~turn_count:2 "turn two") "save old trace again")
;;

(* Two Keepers of one workspace each keep their own proof. *)
let test_two_keepers_keep_their_proofs_side_by_side () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let first_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir first_dir) @@ fun () ->
  let second_dir = sibling_session_dir first_dir "second-keeper" in
  let first = fixture_checkpoint ~session_id:"first-trace" ~turn_count:1 (fixture_history ()) in
  save_kept_ok ~keeper_name:"first-keeper" ~session_dir:first_dir first "save first keeper";
  save_kept_ok ~keeper_name:"second-keeper" ~session_dir:second_dir
    (make_runtime_checkpoint ~session_id:"second-trace" ~turn_count:1 ~marker:"second")
    "save second keeper";
  check save_route "the first keeper's next save" Onto_head
    (save_route_of ~keeper_name:"first-keeper" ~session_dir:first_dir
       (append first ~turn_count:2 "turn two") "save first keeper again")
;;

(* One Keeper name in two workspaces is two Keepers. *)
let test_one_keeper_name_in_two_workspaces_keeps_both_proofs () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let first_dir = temp_dir () in
  let second_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir first_dir; cleanup_dir second_dir) @@ fun () ->
  let first =
    fixture_checkpoint ~session_id:"first-workspace-trace" ~turn_count:1 (fixture_history ())
  in
  save_kept_ok ~keeper_name:kept_keeper ~session_dir:first_dir first "save first";
  save_kept_ok ~keeper_name:kept_keeper ~session_dir:second_dir
    (make_runtime_checkpoint ~session_id:"second-workspace-trace" ~turn_count:1 ~marker:"second")
    "save second";
  check save_route "the first workspace's next save" Onto_head
    (save_route_of ~keeper_name:kept_keeper ~session_dir:first_dir
       (append first ~turn_count:2 "turn two") "save first again")
;;

(* Another writer renames its own checkpoint over the canonical right after
   this save's rename, before the save has finished. The next load reads the
   other writer's file. *)
let test_a_file_renamed_over_a_save_right_after_its_rename_is_read () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "renamed-over-a-save" in
  let path = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:sid in
  let foreign_checkpoint =
    make_runtime_checkpoint ~session_id:sid ~turn_count:1 ~marker:"the other writer"
  in
  let replaced = ref false in
  let replace_the_path () =
    let foreign = path ^ ".foreign" in
    ignore (Masc_test_deps.write_checkpoint_head ~session_dir ~path:foreign foreign_checkpoint : string);
    Unix.rename foreign path;
    replaced := true
  in
  (match
     Keeper_checkpoint_store.For_testing.save_agent_core_for_keeper_with_before_stage ~boundary:Agent_core.Checkpoint_objects.Turn_closes
       ~before_stage:(function
         | Keeper_fs.Parent_directory_fsync_after_rename when not !replaced -> replace_the_path ()
         | _ -> ())
       ~keeper_name:kept_keeper ~history_retained:(history_retained ()) ~session_dir
       (make_runtime_checkpoint ~session_id:sid ~turn_count:1 ~marker:"this save")
   with
   | Ok _ -> ()
   | Error e -> fail ("save: " ^ e));
  check bool "the other writer replaced the path during the save" true !replaced;
  let loaded = load_or_fail ~session_dir ~session_id:sid "load after the replacement" in
  check (list string) "the load holds the other writer's file"
    [ "hello"; "the other writer" ]
    (List.map Agent_core.Types.text_of_message loaded.messages)
;;

(* The saving side keeps changing its context after the save. A load must give
   what the file holds. *)
let test_a_load_does_not_see_context_changes_made_after_the_save () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "context-after-save" in
  let saved = make_runtime_checkpoint ~session_id:sid ~turn_count:1 ~marker:"context" in
  Agent_core.Context.set saved.context "turn_note" (`String "at save");
  save_kept_ok ~keeper_name:kept_keeper ~session_dir saved "save";
  Agent_core.Context.set saved.context "turn_note" (`String "after save");
  let loaded = load_or_fail ~session_dir ~session_id:sid "load" in
  check bool "the load holds the context as saved" true
    (Agent_core.Context.get loaded.context "turn_note" = Some (`String "at save"))
;;

let keeper_meta_fixture keeper_name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper_name; "activation_mode", `String "manual" ])
  with
  | Ok meta -> meta
  | Error detail -> fail ("keeper meta fixture failed: " ^ detail)
;;

let unregister_or_fail entry =
  match Keeper_registry.unregister_exact entry with
  | Keeper_registry.Exact_unregistered -> ()
  | Keeper_registry.Exact_entry_missing | Keeper_registry.Exact_entry_replaced
  | Keeper_registry.Exact_unregister_lifecycle_reserved _ -> fail "unregistration refused"
;;

let register_or_fail ~base_path name =
  match Keeper_registry.register_offline_if_admitted ~base_path name (keeper_meta_fixture name) with
  | Ok entry -> entry
  | Error (_ : Keeper_registry.registration_error) -> fail "registration refused"
;;

(* The registry's unregistration drops the Keeper's proof. *)
let test_unregistering_a_keeper_drops_its_proof () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let scratch = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir scratch) @@ fun () ->
  let base_path = Unix.realpath scratch in
  let name = "proof-keeper" in
  let trace = "proof-trace" in
  let session_dir =
    Filename.concat (Keeper_fs.session_store_path_for_base_path base_path) trace
  in
  let first = fixture_checkpoint ~session_id:trace ~turn_count:1 (fixture_history ()) in
  save_kept_ok ~keeper_name:name ~session_dir first "save";
  unregister_or_fail (register_or_fail ~base_path name);
  check save_route "the save after the unregistration" (In_full "no_proof")
    (save_route_of ~keeper_name:name ~session_dir (append first ~turn_count:2 "turn two")
       "save again")
;;

(* A session root this process never resolved and that no longer resolves
   cannot name the keys its proofs sit under, so forgetting under it drops
   every proof of the Keeper's name. Another Keeper's proof stays. *)
let test_forgetting_under_a_root_that_does_not_resolve_drops_every_proof_of_the_name () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let forgotten = "forgotten-keeper" in
  let other = "other-keeper" in
  let forgotten_first =
    fixture_checkpoint ~session_id:"unresolved-forgotten" ~turn_count:1 (fixture_history ())
  in
  let other_first =
    fixture_checkpoint ~session_id:"unresolved-other" ~turn_count:1 (fixture_history ())
  in
  save_kept_ok ~keeper_name:forgotten ~session_dir forgotten_first "save the forgotten keeper's";
  save_kept_ok ~keeper_name:other ~session_dir other_first "save the other keeper's";
  let never_resolved = Filename.concat session_dir "store-that-was-never-here" in
  Keeper_checkpoint_store.forget_turn_proofs ~session_root:never_resolved ~keeper_name:forgotten;
  check save_route "the forgotten keeper's next save" (In_full "no_proof")
    (save_route_of ~keeper_name:forgotten ~session_dir
       (append forgotten_first ~turn_count:2 "turn two") "save the forgotten keeper's again");
  check save_route "the other keeper's next save" Onto_head
    (save_route_of ~keeper_name:other ~session_dir (append other_first ~turn_count:2 "turn two")
       "save the other keeper's again")
;;

(* ── Head and objects: what a save and a backup can rely on ── *)

let head_at path =
  match Agent_core.Checkpoint_objects.head_of_string (Fs_compat.load_file path) with
  | Ok head -> head
  | Error error -> fail (Agent_core.Checkpoint_objects.load_error_to_string error)

(* The same bytes under the canonical's name as a new file: no summary this
   process kept describes it, so the next access parses the head only. *)
let replace_with_a_copy path =
  let copy = path ^ ".copy" in
  Out_channel.with_open_bin copy (fun channel ->
    Out_channel.output_string channel (Fs_compat.load_file path));
  Unix.rename copy path

let one_more_message (checkpoint : Agent_core.Checkpoint.t) text =
  { checkpoint with
    turn_count = checkpoint.turn_count + 1
  ; messages = checkpoint.messages @ [ Agent_core.Types.user_msg text ]
  }

let same_history label (expected : Agent_core.Checkpoint.t) (actual : Agent_core.Checkpoint.t) =
  check bool label true
    (List.equal Agent_core.Types.Message_value.equal expected.messages actual.messages)

(* A head this process only parsed names objects nobody here has looked for.
   A bundle lost under it is written again by the next save, from the
   messages in hand, so the head that save writes reads back. *)
let test_a_save_writes_back_an_object_a_parsed_head_lost () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_id = "sess-lost-object" in
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let first = make_checkpoint ~session_id ~turn_count:1 ~marker:"first" in
  save_ok ~session_dir first "first save";
  let path = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id in
  let bundle = (List.hd (head_at path).history.turns).bundle in
  let bundle_path = Keeper_checkpoint_object_store.path ~session_dir bundle in
  replace_with_a_copy path;
  Unix.unlink bundle_path;
  let second = one_more_message first "after the loss" in
  save_ok ~session_dir second "save after the bundle was lost";
  check bool "the lost bundle is written again" true (Sys.file_exists bundle_path);
  check bool "the first turn is kept as it was" true
    (String.equal (bundle :> string)
       ((List.hd (head_at path).history.turns).bundle :> string));
  same_history "the saved head reads back" second (decode_head_files ~session_dir path)

(* A file rewritten in place with its size and mtime kept passes the
   summary's identity rule (#43575); the source check reads the head under
   the lock, so it is not the expected source. *)
let test_an_in_place_rewrite_is_not_the_source () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_id = "sess-in-place" in
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  save_ok ~session_dir (make_checkpoint ~session_id ~turn_count:8 ~marker:"source") "seed save";
  let path = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id in
  (* Whole seconds, so the restore below sets the same mtime exactly; the load
     then keeps a summary under that identity. *)
  let mtime = Float.round (Unix.stat path).st_mtime in
  Unix.utimes path mtime mtime;
  let source_ref =
    match load_with_ref ~session_dir ~session_id with
    | Ok (_, reference) -> reference
    | Error _ -> fail "source load failed"
  in
  let before = Unix.stat path in
  let bytes = Fs_compat.load_file path in
  let rewritten =
    Str.global_replace (Str.regexp_string "\"turn_count\":8") "\"turn_count\":7" bytes
  in
  check bool "the rewrite changes the head" false (String.equal bytes rewritten);
  let channel = open_out_gen [ Open_wronly; Open_trunc; Open_binary ] 0o644 path in
  output_string channel rewritten;
  close_out channel;
  Unix.utimes path mtime mtime;
  let after = Unix.stat path in
  check bool "the file keeps its inode, size and mtime" true
    (after.st_ino = before.st_ino && after.st_size = before.st_size
     && Float.equal after.st_mtime before.st_mtime);
  match
    Keeper_checkpoint_store.save_agent_core_if_source
      ~boundary:Agent_core.Checkpoint_objects.Turn_continues ~session_dir
      ~expected_source_ref:source_ref
      (make_checkpoint ~session_id ~turn_count:9 ~marker:"candidate")
  with
  | Keeper_checkpoint_store.Not_installed { cause = Keeper_checkpoint_store.Source_changed _; _ } -> ()
  | Keeper_checkpoint_store.Not_installed _ -> fail "refused for another reason"
  | Keeper_checkpoint_store.Installed _ -> fail "a rewritten head passed for its source"

let copy_tree ~from ~into =
  let rec copy from into =
    if Sys.is_directory from
    then (
      if not (Sys.file_exists into) then Unix.mkdir into 0o755;
      Array.iter
        (fun name -> copy (Filename.concat from name) (Filename.concat into name))
        (Sys.readdir from))
    else
      Out_channel.with_open_bin into (fun channel ->
        Out_channel.output_string channel (Fs_compat.load_file from))
  in
  copy from into

(* A backup is the head and every object it names, at the session's paths:
   copying it over the session dir after another save puts the checkpoint
   back. It copies only the source the caller read, and a retry of the same
   source succeeds. *)
let test_a_backup_restores_the_checkpoint_by_a_copy () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_id = "sess-backup" in
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let root = Filename.dirname session_dir in
  let closed = make_checkpoint ~session_id ~turn_count:1 ~marker:"closed" in
  save_ok ~session_dir closed "closed turn";
  let source = one_more_message closed "open message" in
  (match
     Keeper_checkpoint_store.save_agent_core_classified
       ~boundary:Agent_core.Checkpoint_objects.Turn_continues
       ~history_retained:0 ~session_dir source
   with
   | Ok _ -> ()
   | Error detail -> fail ("open save failed: " ^ detail));
  let path = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id in
  let head_bytes = Fs_compat.load_file path in
  let content = content_digest_of_head head_bytes in
  let backup_dir = Filename.concat root "backup" in
  let back_up ~content backup_dir =
    Keeper_checkpoint_store.back_up_canonical
      ~session_dir ~session_id ~ownership_root:root ~backup_dir ~content
  in
  (match back_up ~content:(Agent_core_sha256.digest_string "another source") backup_dir with
   | Error (Keeper_checkpoint_store.Backup_content_changed _) -> ()
   | Error _ | Ok _ -> fail "a backup of another source must be refused");
  check bool "a refused backup writes nothing" false (Sys.file_exists backup_dir);
  (match back_up ~content backup_dir with
   | Ok backup ->
     check string "the backup head is the canonical's bytes" head_bytes
       (Fs_compat.load_file backup.backup_head)
   | Error error -> fail (Keeper_checkpoint_store.backup_error_to_string error));
  (match back_up ~content backup_dir with
   | Ok _ -> ()
   | Error error -> fail ("a retried backup: " ^ Keeper_checkpoint_store.backup_error_to_string error));
  save_ok ~session_dir
    (make_checkpoint ~session_id ~turn_count:3 ~marker:"after the backup")
    "a later save";
  copy_tree ~from:backup_dir ~into:session_dir;
  same_history "the copied backup reads back as the source" source
    (stored_value ~session_dir ~session_id);
  let open_message = List.hd (head_at path).history.open_messages in
  Unix.unlink (Keeper_checkpoint_object_store.path ~session_dir open_message);
  match back_up ~content (Filename.concat root "second-backup") with
  | Error (Keeper_checkpoint_store.Backup_object_unreadable _) -> ()
  | Error _ | Ok _ -> fail "a backup missing an object must be refused"

(* The objects first, then the head: an object write that fails leaves the
   head that was there. *)
let test_a_failed_object_write_keeps_the_previous_head () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_id = "sess-object-write-fails" in
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let first = make_checkpoint ~session_id ~turn_count:1 ~marker:"first" in
  save_ok ~session_dir first "first save";
  let path = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id in
  let head_before = Fs_compat.load_file path in
  let objects = Filename.concat session_dir Keeper_checkpoint_object_store.dirname in
  Unix.rename objects (objects ^ ".moved");
  Out_channel.with_open_bin objects (fun channel -> Out_channel.output_string channel "not a directory");
  (match
     Keeper_checkpoint_store.save_agent_core_classified
       ~boundary:Agent_core.Checkpoint_objects.Turn_closes
       ~history_retained:0 ~session_dir (one_more_message first "cannot be stored")
   with
   | Error _ -> ()
   | Ok _ -> fail "a save whose objects cannot be written must fail");
  check string "the previous head stays" head_before (Fs_compat.load_file path)

(* Head bytes another store keeps load back as the snapshot they were made
   from, with their objects read from the session. *)
let test_a_persisted_snapshot_loads_back () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_id = "sess-persisted" in
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let trace_id =
    match Keeper_id.Trace_id.of_string session_id with
    | Ok trace_id -> trace_id
    | Error reason -> fail reason
  in
  let first = make_checkpoint ~session_id ~turn_count:1 ~marker:"first" in
  save_ok ~session_dir first "first save";
  let value = one_more_message first "held by a Gate" in
  let snapshot =
    match Keeper_checkpoint_store.exact_snapshot_of_value ~expected_session_id:trace_id value with
    | Ok snapshot -> snapshot
    | Error _ -> fail "snapshot of the value"
  in
  let head_bytes =
    match Keeper_checkpoint_store.persist_exact_snapshot ~session_dir snapshot with
    | Ok head_bytes -> head_bytes
    | Error error -> fail (Keeper_checkpoint_store.persist_error_to_string error)
  in
  match
    Keeper_checkpoint_store.exact_snapshot_of_head_bytes ~session_dir
      ~expected_session_id:trace_id head_bytes
  with
  | Error _ -> fail "persisted head bytes do not load"
  | Ok loaded ->
    check bool "the loaded snapshot names the same reference" true
      (Keeper_checkpoint_ref.equal
         (Keeper_checkpoint_store.exact_snapshot_reference snapshot)
         (Keeper_checkpoint_store.exact_snapshot_reference loaded));
    same_history "and holds the same history" value
      (Keeper_checkpoint_store.exact_snapshot_checkpoint loaded)

(* [count] turns closed through the store, one save each. *)
let close_turns_through_the_store ~session_dir ~session_id count =
  let rec close index (checkpoint : Agent_core.Checkpoint.t) =
    if index > count
    then checkpoint
    else (
      let next =
        { checkpoint with
          turn_count = checkpoint.turn_count + 1
        ; messages =
            checkpoint.messages
            @ [ Agent_core.Types.user_msg (Printf.sprintf "ask %d" index)
              ; Agent_core.Types.assistant_msg (Printf.sprintf "answer %d" index)
              ]
        }
      in
      save_ok ~session_dir next (Printf.sprintf "closing turn %d" index);
      close (index + 1) next)
  in
  close 1 { (make_checkpoint ~session_id ~turn_count:0 ~marker:"start") with messages = [] }

let bundles_behind_the_last_segment ~session_dir path =
  match (head_at path).history.segment with
  | None -> fail "a segment's worth of closed turns makes a segment"
  | Some segment ->
    (match
       Keeper_checkpoint_object_store.read ~session_dir segment.segment
     with
     | Ok (Some bytes) ->
       (match Agent_core.Checkpoint_objects.segment_of_string ~digest:segment.segment bytes with
        | Ok segment -> List.map (fun (turn : Agent_core.Checkpoint_objects.turn) -> turn.bundle) segment.segment_turns
        | Error error -> fail (Agent_core.Checkpoint_objects.load_error_to_string error))
     | Ok None | Error _ -> fail "the last segment is not stored")

(* A backup reaches the objects behind the last segment too, so a copy of it
   over the session dir reads back. *)
let test_a_backup_holds_the_segments () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_id = "sess-segment-backup" in
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let root = Filename.dirname session_dir in
  let source =
    close_turns_through_the_store ~session_dir ~session_id
      (Agent_core.Checkpoint_objects.turns_per_segment + 3)
  in
  let path = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id in
  let backup_dir = Filename.concat root "segment-backup" in
  (match
     Keeper_checkpoint_store.back_up_canonical ~session_dir ~session_id ~ownership_root:root
       ~backup_dir ~content:(content_digest_of_head (Fs_compat.load_file path))
   with
   | Ok _ -> ()
   | Error error -> fail (Keeper_checkpoint_store.backup_error_to_string error));
  let objects = Filename.concat session_dir Keeper_checkpoint_object_store.dirname in
  Unix.rename objects (objects ^ ".moved");
  save_ok ~session_dir (make_checkpoint ~session_id ~turn_count:500 ~marker:"after the backup") "a later save";
  copy_tree ~from:backup_dir ~into:session_dir;
  same_history "the copied backup reads back through its segments" source
    (stored_value ~session_dir ~session_id)

(* A bundle lost behind the last segment of a head this process only parsed
   cannot be written again in its place; the next save does not keep the
   segment and writes its messages again, and the head it writes reads
   back. *)
let test_a_bundle_lost_behind_a_segment_is_written_again () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_id = "sess-segment-lost" in
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let closed =
    close_turns_through_the_store ~session_dir ~session_id
      (Agent_core.Checkpoint_objects.turns_per_segment + 1)
  in
  let path = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id in
  let lost = List.nth (bundles_behind_the_last_segment ~session_dir path) 2 in
  replace_with_a_copy path;
  Unix.unlink (Keeper_checkpoint_object_store.path ~session_dir lost);
  let next = one_more_message closed "after the loss" in
  save_ok ~session_dir next "save after a bundle behind the segment was lost";
  same_history "the saved head reads back" next (decode_head_files ~session_dir path)

let suites =
  [ ( "reused encodings"
    , [ test_case "a save after its own save encodes only the new messages" `Quick
            test_a_save_after_its_own_save_encodes_only_the_new_messages
      ; test_case "the save log line names the plan route" `Quick
            test_the_save_log_line_names_the_plan_route
      ; test_case "an exact snapshot of a turn encodes only the new messages" `Quick
            test_an_exact_snapshot_of_a_turn_encodes_only_the_new_messages
      ; test_case "a save over the snapshot it goes on from encodes only the new messages" `Quick
            test_a_save_over_the_snapshot_it_goes_on_from_encodes_only_the_new_messages
      ; test_case "a save over a snapshot keeps what the candidate changed" `Quick
            test_a_save_over_a_snapshot_keeps_what_the_candidate_changed
      ; test_case "a save over a snapshot another save replaced is refused" `Quick
            test_a_save_over_a_snapshot_another_save_replaced_is_refused
      ; test_case "a value that goes on from a read is kept and installed from its proof" `Quick
            test_a_value_that_goes_on_from_a_read_is_kept_and_installed_from_its_proof
      ; test_case "an exact snapshot after reload names the decoded messages" `Quick
            test_exact_snapshot_after_reload_uses_decoded_message_encoding
      ; test_case "a save after a load for save encodes only the new messages" `Quick
            test_a_save_after_a_load_for_save_encodes_only_the_new_messages
      ; test_case "a read-only load keeps no proof" `Quick test_a_read_only_load_keeps_no_proof
      ; test_case "a save after another writer plans in full" `Quick
            test_a_save_after_another_writer_plans_in_full
      ; test_case "a save under a new trace drops the older proof" `Quick
            test_a_save_under_a_new_trace_drops_the_older_proof
      ; test_case "two keepers keep their proofs side by side" `Quick
            test_two_keepers_keep_their_proofs_side_by_side
      ; test_case "one keeper name in two workspaces keeps both proofs" `Quick
            test_one_keeper_name_in_two_workspaces_keeps_both_proofs
      ; test_case "a file renamed over a save right after its rename is read" `Quick
            test_a_file_renamed_over_a_save_right_after_its_rename_is_read
      ; test_case "a load does not see context changes made after the save" `Quick
            test_a_load_does_not_see_context_changes_made_after_the_save
      ; test_case "unregistering a keeper drops its proof" `Quick
            test_unregistering_a_keeper_drops_its_proof
      ; test_case "forgetting under a root that does not resolve drops the name's proofs" `Quick
            test_forgetting_under_a_root_that_does_not_resolve_drops_every_proof_of_the_name
      ; test_case "a save writes back an object a parsed head lost" `Quick
            test_a_save_writes_back_an_object_a_parsed_head_lost
      ; test_case "an in-place rewrite is not the source" `Quick
            test_an_in_place_rewrite_is_not_the_source
      ] )
  ; ( "backup and lost objects"
    , [ test_case "a backup restores the checkpoint by a copy" `Quick
            test_a_backup_restores_the_checkpoint_by_a_copy
      ; test_case "a failed object write keeps the previous head" `Quick
            test_a_failed_object_write_keeps_the_previous_head
      ; test_case "a persisted snapshot loads back" `Quick
            test_a_persisted_snapshot_loads_back
      ; test_case "a backup holds the segments" `Quick test_a_backup_holds_the_segments
      ; test_case "a bundle lost behind a segment is written again" `Quick
            test_a_bundle_lost_behind_a_segment_is_written_again
      ] )
  ]
