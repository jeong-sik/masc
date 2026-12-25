(* Shared helpers of the walk store tests. *)

module A = Patch_walk_answer_store
module E = Patch_walk_store_error
module I = Patch_walk_incarnation
module K = Patch_walk_key
module L = Patch_walk_laws
module R = Patch_walk_receipt_record
module Rc = Patch_walk_receipt
module Rs = Patch_walk_restart

let now = 1_765_800_000.
let day = 86_400.

let dir_counter = ref 0

let rec rm_rf path =
  match Fs_compat.path_kind ~follow:false path with
  | Fs_compat.Missing -> ()
  | Fs_compat.Other -> ( try Unix.unlink path with Unix.Unix_error _ -> ())
  | Fs_compat.Directory -> (
    try
      Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
    with Sys_error _ | Unix.Unix_error _ -> ())

let with_masc_dir f =
  incr dir_counter;
  let base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-patch-walk-store-test-%d-%d" (Unix.getpid ()) !dir_counter)
  in
  rm_rf base;
  let masc_dir = Filename.concat base ".masc" in
  Fs_compat.mkdir_p masc_dir;
  Fun.protect ~finally:(fun () -> rm_rf base) (fun () -> f masc_dir)

(* Runs [f] in an Eio loop with Fs_compat on the Eio file system, so the
   store's file calls yield to other fibers as they do in the server. *)
let in_eio f =
  Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect ~finally:Fs_compat.clear_fs f)

let ok label = function
  | Ok v -> v
  | Error e -> Alcotest.failf "%s: %s" label (E.to_string e)

let ok_s label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let error_name = function
  | E.Bad_input _ -> "bad_input"
  | E.Io _ -> "io"
  | E.Corrupt _ -> "corrupt"
  | E.Identity_mismatch _ -> "identity_mismatch"
  | E.Answer_missing _ -> "answer_missing"
  | E.Digest_mismatch _ -> "digest_mismatch"
  | E.Answer_conflict _ -> "answer_conflict"
  | E.Answer_off_claim _ -> "answer_off_claim"
  | E.Receipt_missing _ -> "receipt_missing"
  | E.Step_refused _ -> "step_refused"
  | E.Not_settled _ -> "not_settled"
  | E.Unknown_recipient _ -> "unknown_recipient"
  | E.Recipient_not_pending _ -> "recipient_not_pending"
  | E.Law_disagrees _ -> "law_disagrees"

let sha256 =
  Alcotest.testable
    (fun ppf digest -> Format.pp_print_string ppf (Agent_core_sha256.to_hex digest))
    Agent_core_sha256.equal

let expect_error label expected = function
  | Ok _ -> Alcotest.failf "%s: expected %s, got Ok" label expected
  | Error e -> Alcotest.(check string) label expected (error_name e)

let stage_name (r : R.t) =
  match r.stage with
  | R.Claimed _ -> "claimed"
  | R.Settled _ -> "settled"
  | R.Emitted _ -> "emitted"

let status_name = function
  | L.Recipient_pending -> "pending"
  | L.Recipient_accepted -> "accepted"
  | L.Recipient_undeliverable -> "undeliverable"

let statuses (r : R.t) =
  match r.stage with
  | R.Claimed _ -> []
  | R.Settled { recipients; _ } | R.Emitted { recipients; _ } ->
    List.map (fun (x : R.recipient) -> x.recipient ^ "=" ^ status_name x.status) recipients

let incarnation (r : R.t) =
  match r.stage with
  | R.Claimed { incarnation } -> Some (I.to_string incarnation)
  | R.Settled _ | R.Emitted _ -> None

let admission_name = function
  | Rc.Admitted _ -> "admitted"
  | Rc.Already_claimed _ -> "already_claimed"
  | Rc.Settled_awaiting_emit _ -> "settled_awaiting_emit"
  | Rc.Already_emitted _ -> "already_emitted"

let restart_name = function
  | Rs.Restart_none _ -> "none"
  | Rs.Restart_already_taken _ -> "already_taken"
  | Rs.Restart_recover _ -> "recover"
  | Rs.Restart_rerun _ -> "rerun"
  | Rs.Restart_resend _ -> "resend"

let key ?(event = "evt-1") () =
  ok_s "key" (K.of_strings ~patch_id:"guests" ~walk_id:"imp-guest" ~event_id:event)

let policy_with ?review decl_hash =
  ok_s "policy" (K.make_policy ~decl_hash ~tools:[ L.Web_search ] ~memory_rev:None ~review)

(* A reviewer's own policy: no lookups, and no reviewer of its own. *)
let reviewer_policy ?memory_rev decl_hash =
  ok_s "reviewer policy" (K.make_policy ~decl_hash ~tools:[] ~memory_rev ~review:None)

let policy = policy_with "decl-1"
let input : R.input = { subject_key = "task-1"; text = "A question." }
let input_rev = R.input_rev input

let claim ~masc_dir k = ok "claim" (Rc.claim ~masc_dir ~key:k ~policy ~input ~now)

let write_answer ?(input_rev = input_rev) ?(policy = policy) ?(body = "hello")
    ?(review = A.Unreviewed) ~masc_dir k =
  ok "write answer" (A.write ~masc_dir ~key:k ~input_rev ~policy ~body ~review)

let settle ~masc_dir k result recipients =
  Rc.settle ~masc_dir ~key:k ~result ~recipients ~wiring_rev:"wiring-1" ~now:(now +. 1.)

let answered ~masc_dir k recipients =
  ignore (claim ~masc_dir k);
  let r = write_answer ~masc_dir k in
  ignore (ok "settle" (settle ~masc_dir k (R.Answered r) recipients));
  r

let restart ~masc_dir k = ok "restart" (Rs.on_restart ~masc_dir k)
let read_receipt ~masc_dir k = Option.get (ok "read" (Rc.read ~masc_dir k))

let receipt_files masc_dir =
  K.digests_of_json_names (Fs_compat.read_dir (R.receipts_dir ~masc_dir))

let receipt_path ~masc_dir k = R.path_of_digest ~masc_dir (K.digest k)
let read_raw path = In_channel.with_open_bin path In_channel.input_all

let write_raw path data =
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc data)

let answer_path ~masc_dir (r : A.answer_ref) =
  Filename.concat
    (A.key_dir ~masc_dir ~key_digest:(K.digest r.key))
    (Agent_core_sha256.to_hex r.digest ^ ".json")

(* Hand edits of a stored JSON file, as someone else might make them. *)

let rec set_in names value (json : Yojson.Safe.t) : Yojson.Safe.t =
  match names, json with
  | [], _ -> value
  | name :: rest, `Assoc fields ->
    if List.mem_assoc name fields
    then
      `Assoc
        (List.map
           (fun (k, v) -> if String.equal k name then (k, set_in rest value v) else (k, v))
           fields)
    else `Assoc (fields @ [ (name, set_in rest value (`Assoc [])) ])
  | _ :: _, (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) ->
    Alcotest.fail "set_in: not an object"

let edit_json path f = write_raw path (Yojson.Safe.to_string (f (Yojson.Safe.from_string (read_raw path))))
let edit_receipt ~masc_dir k names value = edit_json (receipt_path ~masc_dir k) (set_in names value)

(* An incarnation that is not this process's: what a stopped server left. *)
let foreign_incarnation () =
  let zeros = String.make 32 '0' in
  if String.equal zeros (I.to_string (I.this_process ())) then String.make 32 '1' else zeros

let make_foreign ~masc_dir k =
  edit_receipt ~masc_dir k [ "stage"; "incarnation" ] (`String (foreign_incarnation ()))
