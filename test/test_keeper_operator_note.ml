(* An operator sentence that lives for one turn.

   The contract that matters is the lifetime: it renders once, and after that
   the record stays so "delivered" and "never existed" are different answers.
   The failure this store exists to prevent is the one-turn instruction that
   becomes permanent — #26729 — so a note that renders twice is the defect,
   not a cosmetic one. *)

open Masc

module Note = Keeper_operator_note

let keeper = "test-keeper"

let temp_dir () =
  let path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-note-%d-%d" (Unix.getpid ()) (Random.bits ()))
  in
  Unix.mkdir path 0o700;
  path
;;

let rec rm_rf path =
  match Unix.lstat path with
  | { st_kind = Unix.S_DIR; _ } ->
    Sys.readdir path |> Array.iter (fun e -> rm_rf (Filename.concat path e));
    (try Unix.rmdir path with Unix.Unix_error _ -> ())
  | _ -> (try Unix.unlink path with Unix.Unix_error _ -> ())
  | exception Unix.Unix_error _ -> ()
;;

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = temp_dir () in
  Eio.Switch.run
  @@ fun sw ->
  Eio.Switch.on_release sw (fun () -> rm_rf dir);
  let config = Workspace_core.default_config dir in
  ignore (Workspace_core.init config ~agent_name:(Some "test"));
  f config
;;

let put ?(keeper = keeper) config text =
  match Note.write ~config ~keeper ~text ~created_by:"operator" with
  | Ok note -> note
  | Error error -> Alcotest.failf "write failed: %s" (Note.write_error_to_string error)
;;

let pending config =
  match Note.pending ~config ~keeper with
  | Ok note -> note
  | Error error -> Alcotest.fail (Note.read_error_to_string error)
;;

let path config =
  Filename.concat
    (Filename.dirname (Keeper_types_support.keeper_raw_trace_dir config keeper))
    "pending-note.json"
;;

let assemble note =
  [ Prompt_block_id.Operator_note, Option.get (Note.render note) ]
;;

let admit ?(keeper = keeper) config note absolute_turn =
  Note.admit_request ~config ~keeper ~note:(Some note) ~blocks:(assemble note) ~absolute_turn
;;

let admitted = function
  | Ok () -> ()
  | Error error -> Alcotest.fail (Note.admission_error_to_string error)
;;

(* The whole point. A note reaches one turn and no more; the second turn must
   see nothing, because a note that keeps rendering is a standing rule the
   operator never wrote. *)
let test_renders_once_then_never_again () =
  with_workspace (fun config ->
    ignore (put config "openssl decision landed; task-195 may resume");
    (match pending config with
     | None -> Alcotest.fail "first turn must see the note"
     | Some note ->
       Alcotest.(check bool)
         "the rendered block carries the text"
         true
         (match Note.render note with
          | Some block -> Astring.String.is_infix ~affix:"task-195 may resume" block
          | None -> false);
       admitted (admit config note 17534));
    match pending config with
    | None -> ()
    | Some _ -> Alcotest.fail "a consumed note must not render on the next turn")
;;

let test_read_failures_block_the_request () =
  with_workspace (fun config ->
    let note = put config "text" in
    Unix.unlink (path config);
    (match admit config note 1 with
     | Error (Note.Read_failed Note.No_note) -> ()
     | _ -> Alcotest.fail "a missing note cannot be stamped");
    (match admit ~keeper:"../escape" config note 2 with
     | Error (Note.Read_failed (Note.Read_unknown_keeper _)) -> ()
     | _ -> Alcotest.fail "reject an invalid keeper before locking");
    Unix.mkdir (path config) 0o700;
    (match Note.pending ~config ~keeper with
     | Error Note.Unavailable -> ()
     | _ -> Alcotest.fail "an I/O error is not an absent instruction");
    Unix.rmdir (path config);
    Out_channel.with_open_bin (path config) (fun ch -> output_string ch "{");
    (match Note.pending ~config ~keeper with
     | Error (Note.Malformed _) -> ()
     | _ -> Alcotest.fail "a damaged note must stop assembly");
    match admit config note 3 with
    | Error (Note.Read_failed (Note.Malformed _)) -> ()
    | _ -> Alcotest.fail "a damaged note after rendering must stop dispatch")
;;

let test_only_one_request_can_claim_an_instruction () =
  with_workspace (fun config ->
    let note = put config "do this once" in
    let a, b =
      Eio.Fiber.pair (fun () -> admit config note 22) (fun () -> admit config note 23)
    in
    let winner =
      match a, b with
      | Ok (), Error Note.Already_consumed -> 22
      | Error Note.Already_consumed, Ok () -> 23
      | _ -> Alcotest.fail "exactly one request must consume this note"
    in
    match Note.read ~config ~keeper with
    | Ok { delivery = Note.Consumed { turn; _ }; _ } ->
      Alcotest.(check int) "winner owns the stamp" winner turn
    | _ -> Alcotest.fail "missing consumption stamp")
;;

let test_stamp_failure_blocks_dispatch_without_losing_the_note () =
  with_workspace (fun config ->
    let note = put config "recover me" in
    let lock = File_lock_eio.lock_file_path (path config) in
    Unix.unlink lock;
    Unix.mkdir lock 0o700;
    (match admit config note 1 with
     | Error Note.Stamp_unconfirmed -> ()
     | _ -> Alcotest.fail "the request must stop when it cannot acquire the stamp lock");
    (match Note.write ~config ~keeper ~text:"overwrite" ~created_by:"alice" with
     | Error (Note.Write_failed _) -> ()
     | _ -> Alcotest.fail "replacement must use the same lock as admission");
    Unix.rmdir lock;
    admitted (admit config (Option.get (pending config)) 2);
    match Note.read ~config ~keeper with
    | Ok { text; delivery = Note.Consumed { turn = 2; _ }; _ } ->
      Alcotest.(check string) "the original note survived" note.text text
    | _ -> Alcotest.fail "a later request can stamp the pending note")
;;

let test_assembly_must_carry_one_matching_block () =
  with_workspace (fun config ->
    let note = put config "one instruction" in
    let attempt ?(absolute_turn = 1) note blocks =
      Note.admit_request ~config ~keeper ~note ~blocks ~absolute_turn
    in
    let reject note blocks =
      match attempt note blocks with
      | Error Note.Assembly_mismatch -> ()
      | _ -> Alcotest.fail "no request may carry an unaccounted note"
    in
    let block = assemble note in
    reject (Some note) [];
    reject (Some note) [ Prompt_block_id.Operator_note, "different instruction" ];
    reject (Some note) (block @ block);
    reject None block;
    (match attempt ~absolute_turn:(-1) (Some note) block with
     | Error Note.Invalid_turn -> ()
     | _ -> Alcotest.fail "invalid turn would make the stamp unreadable");
    admitted (attempt (Some note) block);
    admitted (attempt None []))
;;

let test_same_author_and_bytes_in_a_new_save () =
  with_workspace (fun config ->
    let old = put config "repeat" in
    let next = put config "repeat" in
    (* Isolate identity from clock resolution. *)
    let earlier = { old with created_at = next.created_at } in
    (match admit config earlier 1 with
     | Error Note.Replaced -> ()
     | _ -> Alcotest.fail "repeated bytes at the same time still belong to a new save");
    admitted (admit config next 2))
;;

let test_legacy_record_can_be_consumed_once () =
  with_workspace (fun config ->
    let note = put config "old record" in
    let legacy = { note with note_id = None } in
    Out_channel.with_open_bin (path config) (fun ch ->
      output_string ch (Yojson.Safe.to_string (Note.to_json legacy)));
    let waiting = Option.get (pending config) in
    Alcotest.(check (option string)) "no invented identity" None waiting.note_id;
    admitted (admit config waiting 17);
    match admit config waiting 18 with
    | Error Note.Already_consumed -> ()
    | _ -> Alcotest.fail "a legacy stamp must prevent replay")
;;

(* Deleting the note on consumption would make these two states identical, and
   the first thing an operator asks is whether it went in. *)
let test_consumption_leaves_a_delivery_record () =
  with_workspace (fun config ->
    let note = put config "note text" in
    admitted (admit config note 4242);
    match Note.read ~config ~keeper with
    | Error error ->
      Alcotest.failf
        "a consumed note must remain readable: %s"
        (Note.read_error_to_string error)
    | Ok { delivery = Note.Pending; _ } ->
      Alcotest.fail "a delivered note must not stay pending"
    | Ok { delivery = Note.Consumed { at = _; turn }; text; _ } ->
      Alcotest.(check int) "the turn that consumed it" 4242 turn;
      Alcotest.(check string) "text is unchanged" "note text" text)
;;

(* The request that carries the first note takes time to build. A note saved in
   that time is not in the request, so the stamp must not reach it. *)
let test_a_note_saved_while_the_request_is_built_is_still_delivered () =
  with_workspace (fun config ->
    ignore (put config "deploy to staging");
    let rendered =
      match pending config with
      | Some note -> note
      | None -> Alcotest.fail "the first note must be pending"
    in
    ignore (put config "stop, do not deploy");
    (match admit config rendered 7 with
     | Error Note.Replaced -> ()
     | _ -> Alcotest.fail "the superseded assembly must not be sent");
    match pending config with
    | Some note ->
      Alcotest.(check string) "the next request carries it" "stop, do not deploy" note.text
    | None -> Alcotest.fail "a note no request carried was marked as delivered")
;;

let test_no_note_and_consumed_note_are_different_answers () =
  with_workspace (fun config ->
    (match Note.read ~config ~keeper with
     | Error Note.No_note -> ()
     | Ok _ -> Alcotest.fail "an unwritten note must not read"
     | Error error ->
       Alcotest.failf "expected No_note, got %s" (Note.read_error_to_string error));
    let note = put config "text" in
    admitted (admit config note 1);
    match Note.read ~config ~keeper, pending config with
    | Ok _, None -> ()
    | Ok _, Some _ -> Alcotest.fail "consumed note must not be pending"
    | Error _, _ -> Alcotest.fail "consumed note must still read")
;;

(* Not a queue. A queue accumulates, which is what the chat path already does
   and what a one-turn lifetime exists to avoid. *)
let test_writing_replaces_rather_than_queues () =
  with_workspace (fun config ->
    ignore (put config "first");
    ignore (put config "second");
    match pending config with
    | None -> Alcotest.fail "a fresh note must be pending"
    | Some note -> Alcotest.(check string) "only the latest survives" "second" note.text)
;;

(* A new note after a consumed one is deliverable: replacement clears the
   stamp, otherwise the operator could never send a second instruction. *)
let test_new_note_after_consumption_is_deliverable () =
  with_workspace (fun config ->
    let first = put config "first" in
    admitted (admit config first 1);
    ignore (put config "second");
    match pending config with
    | Some note -> Alcotest.(check string) "the new note is pending" "second" note.text
    | None -> Alcotest.fail "a note written after a consumed one must be deliverable")
;;

(* Truncating an instruction produces a different instruction, and the operator
   who wrote it would not know which one arrived. *)
let test_oversized_note_is_rejected_not_truncated () =
  with_workspace (fun config ->
    let huge = String.make (8 * 1024) 'x' in
    (match Note.write ~config ~keeper ~text:huge ~created_by:"operator" with
     | Ok _ -> Alcotest.fail "an oversized note must not be accepted"
     | Error (Note.Too_large _) -> ()
     | Error error ->
       Alcotest.failf "expected Too_large, got %s" (Note.write_error_to_string error));
    match Note.read ~config ~keeper with
    | Error Note.No_note -> ()
    | Ok _ -> Alcotest.fail "a rejected note must not be stored, truncated or otherwise"
    | Error error ->
      Alcotest.failf "expected No_note, got %s" (Note.read_error_to_string error))
;;

let test_never_invent_the_creator_or_consume_an_unrelated_note () =
  with_workspace (fun config ->
    let text = "the same instruction" in
    let original = Note.write ~config ~keeper ~text ~created_by:"alice" |> Result.get_ok in
    (match admit config { original with created_by = "other" } 7 with
     | Error Note.Replaced -> ()
     | _ -> Alcotest.fail "mismatched author must block the request");
    (match Note.write ~config ~keeper ~text ~created_by:" " with
     | Error Note.Missing_author -> ()
     | Error _ | Ok _ -> Alcotest.fail "cannot store an anonymous operator note");
    match pending config with
    | Some note -> Alcotest.(check string) "original author still waiting" "alice" note.created_by
    | None -> Alcotest.fail "wrong note was consumed")

let test_empty_and_invalid_inputs_are_refused () =
  with_workspace (fun config ->
    (match Note.write ~config ~keeper ~text:"   \n " ~created_by:"operator" with
     | Error Note.Empty_text -> ()
     | Ok _ -> Alcotest.fail "whitespace is not an instruction"
     | Error error ->
       Alcotest.failf "expected Empty_text, got %s" (Note.write_error_to_string error));
    match Note.write ~config ~keeper:"../escape" ~text:"x" ~created_by:"operator" with
    | Error (Note.Unknown_keeper _) -> ()
    | Ok _ -> Alcotest.fail "an invalid keeper name must not resolve"
    | Error error ->
      Alcotest.failf "expected Unknown_keeper, got %s" (Note.write_error_to_string error))
;;

let () =
  Random.self_init ();
  Alcotest.run
    "keeper operator note"
    [ ( "lifetime"
      , [ Alcotest.test_case "read failures stop assembly and dispatch" `Quick
            test_read_failures_block_the_request
        ; Alcotest.test_case "only one request owns the stamp" `Quick
            test_only_one_request_can_claim_an_instruction
        ; Alcotest.test_case "failed admission preserves the note" `Quick
            test_stamp_failure_blocks_dispatch_without_losing_the_note
        ; Alcotest.test_case "admission checks the assembled blocks" `Quick
            test_assembly_must_carry_one_matching_block
        ; Alcotest.test_case "a new save has its own identity" `Quick
            test_same_author_and_bytes_in_a_new_save
        ; Alcotest.test_case "legacy records also resist replay" `Quick
            test_legacy_record_can_be_consumed_once
        ; Alcotest.test_case "renders once then never again" `Quick
            test_renders_once_then_never_again
        ; Alcotest.test_case "consumption leaves a delivery record" `Quick
            test_consumption_leaves_a_delivery_record
        ; Alcotest.test_case "no note and consumed note are different answers" `Quick
            test_no_note_and_consumed_note_are_different_answers
        ] )
    ; ( "replacement"
      , [ Alcotest.test_case "writing replaces rather than queues" `Quick
            test_writing_replaces_rather_than_queues
        ; Alcotest.test_case "new note after consumption is deliverable" `Quick
            test_new_note_after_consumption_is_deliverable
        ; Alcotest.test_case "a note saved while the request is built is delivered next"
            `Quick
            test_a_note_saved_while_the_request_is_built_is_still_delivered
        ] )
    ; ( "input"
      , [ Alcotest.test_case "oversized note is rejected, not truncated" `Quick
            test_oversized_note_is_rejected_not_truncated
        ; Alcotest.test_case "delivery and replacement require the author" `Quick
            test_never_invent_the_creator_or_consume_an_unrelated_note
        ; Alcotest.test_case "empty and invalid inputs are refused" `Quick
            test_empty_and_invalid_inputs_are_refused
        ] )
    ]
;;
