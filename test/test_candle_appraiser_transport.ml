(** Exercise the production Candle consumer over its Add-on port. The port is
    scripted here; the separate package contract fixture starts the real worker. *)
open Alcotest
open Masc
module A = Candle_appraisal
module Runs = Exact_lane_run_registry
module Json = Yojson.Safe.Util
let () = Prompt_defaults.init (); Prompt_registry.set_markdown_dir "../config/prompts"
let identity : A.identity = {goal_id="original-goal";request_id="original-payout";verification_run_id="original-proof"}
let goal : A.goal = {title="Ship the connected feature";measure=Goal_measure_fixture.done_when "10";procedure="tests"}
let grade = A.Grade {goal;grades=[Option.get (Candle_grade.of_string "medium"),"Connected feature"]}
let unwrap = function Ok value -> value | Error error -> fail (A.error_to_string error)
let reply id state extra =
  Ok {(Mcp_protocol.Mcp_types.tool_result_of_text "scripted Add-on reply") with
    structured_content=Some (`Assoc (["request_id",`String id;"state",`String state] @ extra))}
let operation arguments = Json.(to_string (member "kind" arguments))
let request_id arguments =
  match operation arguments with
  | "submit" -> Json.(to_string (member "request_id" (member "request" arguments)))
  | "read" -> Json.(to_string (member "request_id" arguments))
  | _ -> fail "unexpected Add-on operation"
let finished id output = reply id "finished" ["result", `Assoc [
  "status",`String "answered";"slot",`String "original-slot";"output",output;
  "usage",`Assoc ["input_tokens",`Int 12;"output_tokens",`Int 3]]]
let with_workspace f =
  Eio_main.run @@ fun env ->
  Masc_test_deps.init_eio_clock env;
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "candle-addon-consumer-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path; Fs_compat.clear_fs ())
    (fun () -> f base_path)
let runner ?(installation_id="original-installation") ?(why=Candle_payout_laws.Pulse)
    ?(slot_endings=(fun _ -> fail "only a refused question needs its slot endings")) ~registry ~base_path ~call request =
  let store = Lane_addon_store.create ~root:(Filename.concat base_path "request-ownership") in
  let asked ~request_id_at =
    Lane_addon_tool_request_owner.load_chain ~store ~scope:"candle-appraisals" ~request_id_at
    |> Result.map List.length |> Result.map_error Lane_addon_tool_request_owner.error_to_string in
  let retain ~request_id ~request = Lane_addon_tool_request_owner.hold ~store
    ~scope:"candle-appraisals" ~request_id ~installation_id ~package_id:"candle-appraiser" ~tool:"candle_appraise"
    ~summary:`Null ~request
    |> Result.map_error (function
      | Lane_addon_tool_request_owner.Store_unavailable detail -> Lane_addon_runtime.Unavailable detail
      | (Binding_conflict | Invalid_identity _ | Invalid_request _) as error -> Lane_addon_runtime.Host_refusal
        (Lane_addon_call_context.Rejected (Lane_addon_tool_request_owner.error_to_string error))) in
  Server_candle_appraiser.For_testing.run ~registry ~base_path ~asked ~retain ~call ~slot_endings why ~identity request

let test_lost_submit_reply_reads_the_retained_original_after_restart () =
  with_workspace @@ fun base_path ->
  let path = Filename.concat base_path "runs.jsonl" in
  let registry = Runs.create ~path () in
  let retained = ref None and submitted = ref 0 and ids = ref [] in
  let call ~arguments =
    let id = request_id arguments in
    ids := id :: !ids;
    let registered = match Runs.get registry ~run_id:id with
      | Some run -> run | None -> fail "the original request must be recorded before the worker RPC" in
    check bool "registration precedes RPC" true (registered.status = Runs.Running);
    let rows = In_channel.with_open_text path In_channel.input_lines |> List.map Yojson.Safe.from_string in
    check bool "registration is durable before RPC" true
      (List.exists (fun row -> Json.(member "event" row = `String "register" && member "id" row = `String id)) rows);
    match operation arguments, !retained with
    | "read", None -> reply id "absent" []
    | "submit", None ->
      incr submitted;
      retained := Some (Json.member "request" arguments);
      Error (Lane_addon_runtime.Outcome_unknown "worker reply was lost after retaining intent")
    | "read", Some _ -> finished id (`Assoc ["grade",`String "medium"])
    | _ -> fail "a retained intent must not be submitted again" in
  (match runner ~registry ~base_path ~call grade with
   | Error (A.Transport_unavailable _) -> ()
   | Ok _ | Error (A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) -> fail "lost RPC must await an authoritative read");
  (* Reconstruct the consumer after a host restart. The worker's state is an
     external durable source; the observer's restarted outcome is not authority. *)
  let replayed = Runs.replay path in
  let call ~arguments =
    let id = request_id arguments in
    ids := id :: !ids;
    check string "recovery only reads the original" "read" (operation arguments);
    finished id (`Assoc ["grade",`String "medium"]) in
  let answer = runner ~registry:replayed ~base_path ~call grade |> unwrap in
  check int "the original was submitted once" 1 !submitted;
  check int "reconstruction retains one original ID" 1 (List.length (List.sort_uniq String.compare !ids));
  check string "actual answering slot becomes trace" "original-slot" answer.trace.slot_id;
  let stored = match Runs.get (Runs.replay path) ~run_id:answer.trace.run_id with
    | Some run -> run | None -> fail "completed receipt vanished" in
  let Runs.Exact_input input = stored.input in
  check string "audit metadata retains the original proof" identity.verification_run_id
    Json.(to_string (member "verification_run_id" (member "identity" input)));
  check bool "model evidence remains the original input" true
    (Yojson.Safe.equal (Json.member "input" input) (A.input grade));
  match stored.status with
  | Runs.Completed {outcome=Runs.Succeeded;origin=Runs.Producer;elapsed_s=None;
      selected_slot=Some "original-slot";usage=Some usage;_} ->
    check int "original input usage is retained" 12 usage.input_tokens;
    check int "original output usage is retained" 3 usage.output_tokens
  | _ -> fail "the accepted original result was not durably observed"

let test_a_lost_judgment_is_asked_again_once_for_an_event () =
  with_workspace @@ fun base_path ->
  let registry = Runs.create () in
  let held = Hashtbl.create 2 and submitted = ref [] in
  let call ~arguments =
    let id = request_id arguments in
    match operation arguments, Hashtbl.find_opt held id with
    | "read", None -> reply id "absent" []
    | "submit", None -> submitted := id :: !submitted; Hashtbl.add held id None; reply id "pending" []
    | "read", Some None -> reply id "pending" []
    | "read", Some (Some result) -> reply id "finished" ["result",result]
    | _ -> fail "a retained attempt must not be submitted again" in
  let ask why = runner ~why ~registry ~base_path ~call grade in
  let is_waiting = function
    | Error (A.Transport_unavailable _) -> ()
    | Ok _ | Error (A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) ->
      fail "an attempt that may still answer must only be read" in
  is_waiting (ask Candle_payout_laws.Event);
  let first = List.hd !submitted in
  Hashtbl.replace held first (Some (`Assoc ["status",`String "outcome_unknown"]));
  List.iter (fun () -> match ask Candle_payout_laws.Pulse with
    | Error (A.Execution_rejected _) -> ()
    | Ok _ | Error (A.Transport_unavailable _ | A.Asked_again _ | A.Invalid_response _ | A.Judgment_refused _) ->
      fail "a pulse must return the loss as it is") [();()];
  check (list string) "a pulse asks nothing again" [first] !submitted;
  (match ask Candle_payout_laws.Event with
   | Error (A.Asked_again _) -> ()
   | Ok _ | Error (A.Transport_unavailable _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) ->
     fail "an event must ask for the lost judgment again");
  let second = List.hd !submitted in
  check bool "the further attempt has a request ID of its own" false (String.equal first second);
  List.iter (fun why -> is_waiting (ask why)) [Candle_payout_laws.Event;Candle_payout_laws.Pulse];
  check (list string) "the open attempt is not asked beside" [second;first] !submitted;
  Hashtbl.replace held second (Some (`Assoc ["status",`String "answered";"slot",`String "original-slot";
    "output",`Assoc ["grade",`String "medium"]]));
  let answer = ask Candle_payout_laws.Pulse |> unwrap in
  check string "the answer names the attempt that gave it" second answer.trace.run_id;
  let status id = match Runs.get registry ~run_id:id with
    | Some run -> run.status | None -> fail "an attempt has no observer run" in
  (match status first, status second with
   | Runs.Completed {outcome=Runs.Failed {code="candle_appraisal_outcome_unknown";_};_},
     Runs.Completed {outcome=Runs.Succeeded;_} -> ()
   | _ -> fail "an attempt did not keep its own receipt")

let refused = `Assoc ["status",`String "input_refused";"kind",`String "context_overflow"]
(* No slot at all: the worker refused the request before the host had it. *)
let test_a_refused_input_is_named_and_never_asked_again () =
  List.iter (fun slots ->
    with_workspace @@ fun base_path ->
    let registry = Runs.create () in
    let read = ref [] in
    let call ~arguments =
      check string "a refused input is only read" "read" (operation arguments);
      let id = request_id arguments in
      read := id :: !read;
      reply id "finished" ["result",refused] in
    List.iter (fun why ->
      match runner ~why ~slot_endings:(fun _ -> Ok slots) ~registry ~base_path ~call grade with
      | Error (A.Judgment_refused {appraisal_id;_}) ->
        check string "the refused request is named" (List.hd !read) appraisal_id
      | Ok _ | Error (A.Transport_unavailable _ | A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _) ->
        fail "a refused input must end the question")
      [Candle_payout_laws.Pulse;Candle_payout_laws.Event];
    check int "both calls read one attempt" 1 (List.length (List.sort_uniq String.compare !read)))
    [[];[Candle_payout_laws.Refused_it;Candle_payout_laws.Refused_it]]

let test_a_refusal_that_not_every_slot_gave_is_a_lost_judgment () =
  List.iter (fun endings ->
    with_workspace @@ fun base_path ->
    let registry = Runs.create () in
    let submitted = ref [] in
    let call ~arguments =
      let id = request_id arguments in
      match operation arguments, List.mem id !submitted with
      | "read", false -> reply id "absent" []
      | "submit", false -> submitted := id :: !submitted; reply id "finished" ["result",refused]
      | "read", true -> reply id "finished" ["result",refused]
      | _ -> fail "a retained attempt must not be submitted again" in
    let ask_and_lose why = match runner ~why ~slot_endings:(fun _ -> endings) ~registry ~base_path ~call grade with
      | Error (A.Execution_rejected _) -> ()
      | Ok _ | Error (A.Transport_unavailable _ | A.Asked_again _ | A.Invalid_response _ | A.Judgment_refused _) ->
        fail "nothing shows that every slot refused the question" in
    List.iter ask_and_lose [Candle_payout_laws.Pulse;Candle_payout_laws.Pulse];
    check int "a pulse asks nothing again" 1 (List.length !submitted);
    ask_and_lose Candle_payout_laws.Event;
    check int "an event asks for the judgment again" 2 (List.length !submitted))
    [Ok [Candle_payout_laws.Refused_it;Candle_payout_laws.Failed_otherwise];Error "unreadable proof"]

let test_output_limit_retains_failed_original_appraisal_evidence () =
  with_workspace @@ fun base_path ->
  let registry=Runs.create () in
  let final=`Assoc ["status",`String "output_limit_reached";"detail",`String "original provider limit"] in
  let call ~arguments=
    check string "the original final is only read" "read" (operation arguments);
    reply (request_id arguments) "finished" ["result",final] in
  List.iter (fun () -> match runner ~registry ~base_path ~call grade with
    | Error (A.Invalid_response _) -> ()
    | Ok _ | Error (A.Execution_rejected _ | A.Transport_unavailable _ | A.Asked_again _ | A.Judgment_refused _) ->
      fail "an output limit must stay a failed original appraisal") [();()];
  match Runs.list_runs registry with
  | [summary] ->
    let run=match Runs.get registry ~run_id:summary.run_id with
      | Some run -> run | None -> fail "the original failed appraisal disappeared" in
    (match run.status with
      | Runs.Completed {outcome=Runs.Failed {code="candle_appraisal_rejected";_};output;_} ->
        check bool "failed appraisal preserves the typed provider terminal" true
          (Yojson.Safe.equal (Json.member "result" output) final)
      | _ -> fail "output exhaustion cannot become a successful grade")
  | _ -> fail "the original appraisal must keep one observer identity"

let stored_run registry run_id =
  match Runs.get registry ~run_id with
  | Some run -> run
  | None -> fail "the original observer run disappeared"

let test_terminal_reread_and_restart_preserve_the_first_receipt () =
  with_workspace @@ fun base_path ->
  let path = Filename.concat base_path "runs.jsonl" in
  let registry = Runs.create ~path () in
  let call ~arguments =
    check string "retained completion is only read" "read" (operation arguments);
    finished (request_id arguments) (`Assoc ["grade",`String "medium"]) in
  let answer = runner ~registry ~base_path ~call grade |> unwrap in
  let original = stored_run registry answer.trace.run_id in
  let verify registry =
    let before = Fs_compat.load_file path in
    ignore (runner ~registry ~base_path ~call grade |> unwrap);
    check string "reread does not append another completion" before (Fs_compat.load_file path);
    check bool "first elapsed, output, slot and usage survive" true
      (original = stored_run registry answer.trace.run_id) in
  verify registry;
  verify (Runs.replay path)

let test_failed_receipt_append_retries_the_first_terminal_time () =
  with_workspace @@ fun base_path ->
  let path = Filename.concat base_path "runs.jsonl" in
  let registry = Runs.create ~path () in
  let registration = ref None and original_id = ref None in
  let break_append ~arguments =
    check string "failure does not submit a new model request" "read" (operation arguments);
    let id = request_id arguments in
    original_id := Some id;
    registration := Some (Fs_compat.load_file path);
    Sys.remove path;
    Unix.mkdir path 0o700;
    finished id (`Assoc ["grade",`String "medium"]) in
  (match runner ~registry ~base_path ~call:break_append grade with
   | Error (A.Transport_unavailable _) -> ()
   | Ok _ | Error (A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) ->
     fail "a failed receipt append was not reported");
  let id = match !original_id with Some id -> id | None -> fail "worker was not read" in
  let first_elapsed = match (stored_run registry id).status with
    | Runs.Completion_persistence_failed {elapsed_s=Some elapsed_s;_} ->
      check bool "failed append keeps an actual measured duration" true
        (Float.is_finite elapsed_s && elapsed_s >= 0.);
      elapsed_s
    | Runs.Completion_persistence_failed {elapsed_s=None;_} ->
      fail "the first producer receipt lost its measured duration"
    | Runs.Running | Runs.Completed _ -> fail "failed receipt was not retained" in
  Unix.rmdir path;
  let registration = match !registration with
    | Some bytes -> bytes | None -> fail "registration was not captured" in
  Fs_compat.save_file path registration;
  let call ~arguments =
    check string "receipt recovery only reads" "read" (operation arguments);
    finished (request_id arguments) (`Assoc ["grade",`String "medium"]) in
  ignore (runner ~registry ~base_path ~call grade |> unwrap);
  match (stored_run (Runs.replay path) id).status with
  | Runs.Completed {origin=Runs.Producer;elapsed_s=Some elapsed_s;outcome=Runs.Succeeded;_} ->
    check (float 0.) "append recovery retains first measured terminal time" first_elapsed elapsed_s
  | Runs.Running | Runs.Completion_persistence_failed _
  | Runs.Completed _ ->
    fail "the original successful result was not durably recovered"

let test_conflicting_producer_receipt_cannot_be_replaced () =
  with_workspace @@ fun base_path ->
  let request = A.Grade {goal;grades=[
    Option.get (Candle_grade.of_string "medium"),"Connected feature";
    Option.get (Candle_grade.of_string "large"),"Larger connected feature"]} in
  let path = Filename.concat base_path "runs.jsonl" in
  let registry = Runs.create ~path () in
  let call ~arguments =
    check string "original completion is only read" "read" (operation arguments);
    finished (request_id arguments) (`Assoc ["grade",`String "medium"]) in
  let answer = runner ~registry ~base_path ~call request |> unwrap in
  let id = answer.trace.run_id in
  let verify registry ~call =
    let original = stored_run registry id in
    let output = match original.status with
      | Runs.Completed {origin=Runs.Producer;elapsed_s=Some _;output;_} -> output
      | Runs.Running | Runs.Completion_persistence_failed _ | Runs.Completed _ ->
        fail "conflict fixture must retain a genuine measured producer receipt" in
    let digest = Agent_core_sha256.(digest_string (Yojson.Safe.to_string output) |> to_hex) in
    let payload = Filename.concat
      (Filename.concat (Filename.concat base_path Runs.payload_dirname) id)
      ("output-" ^ digest ^ ".json") in
    let before = Fs_compat.load_file path in
    let original_bytes = Fs_compat.load_file payload in
    (match runner ~registry ~base_path ~call request with
     | Error (A.Transport_unavailable _) -> ()
     | Ok _ | Error (A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) ->
       fail "conflicting valid worker result overwrote or bypassed the original receipt");
    check string "producer conflict cannot rewrite the retained journal" before (Fs_compat.load_file path);
    check string "producer conflict cannot rewrite original output bytes"
      original_bytes (Fs_compat.load_file payload);
    check bool "producer conflict preserves the whole original receipt" true
      (original = stored_run registry id) in
  let different_answer ~arguments =
    check string "conflicting judgment cannot submit another request" "read" (operation arguments);
    finished (request_id arguments) (`Assoc ["grade",`String "large"]) in
  verify registry ~call:different_answer;
  verify (Runs.replay path) ~call:different_answer;
  (* A genuine producer may report the same failure code used by restart
     observations. Only its typed origin can authorize placeholder replacement. *)
  (match Runs.mark_completed registry ~run_id:id
     ~outcome:(Runs.Failed {code=Runs.server_restarted_code;detail="producer's original failure"})
     ~elapsed_s:0.25 ~selected_slot:None
     ~output:(`Assoc ["result",`String "original producer evidence"]) () with
   | Ok () -> ()
   | Error error -> fail (Runs.completion_error_to_string error));
  verify registry ~call;
  verify (Runs.replay path) ~call

let test_restarted_receipt_append_does_not_invent_a_duration () =
  with_workspace @@ fun base_path ->
  let path = Filename.concat base_path "runs.jsonl" in
  let registry = Runs.create ~path () in
  let original_id = ref None in
  let pending ~arguments =
    let id = request_id arguments in
    original_id := Some id;
    check string "initial original is only read" "read" (operation arguments);
    reply id "pending" [] in
  (match runner ~registry ~base_path ~call:pending grade with
   | Error (A.Transport_unavailable _) -> ()
   | Ok _ | Error (A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) ->
     fail "pending original unexpectedly became terminal");
  let id = match !original_id with Some id -> id | None -> fail "original worker was not read" in
  let registry = Runs.replay path in
  (match (stored_run registry id).status with
   | Runs.Completed {origin=Runs.Restart_replay;elapsed_s=None;_} -> ()
   | Runs.Running | Runs.Completion_persistence_failed _ | Runs.Completed _ ->
     fail "restart must not invent an original measured duration");
  let original_restart = stored_run registry id in
  let restart_bytes = Fs_compat.load_file path in
  let break_append ~arguments =
    check string "restart completion only reads the original" "read" (operation arguments);
    Sys.remove path;
    Unix.mkdir path 0o700;
    finished (request_id arguments) (`Assoc ["grade",`String "medium"]) in
  (match runner ~registry ~base_path ~call:break_append grade with
   | Error (A.Transport_unavailable _) -> ()
   | Ok _ | Error (A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) ->
     fail "failed unmeasured completion append was not reported");
  (match (stored_run registry id).status with
   | Runs.Completed {origin=Runs.Restart_replay;elapsed_s=None;_} -> ()
   | Runs.Running | Runs.Completion_persistence_failed _ | Runs.Completed _ ->
     fail "a failed correction must preserve the original durable restart receipt");
  check bool "failed correction cannot mask the original durable receipt" true
    (original_restart = stored_run registry id);
  Unix.rmdir path;
  Fs_compat.save_file path restart_bytes;
  let call ~arguments =
    check string "unmeasured append retry cannot resubmit" "read" (operation arguments);
    finished (request_id arguments) (`Assoc ["grade",`String "medium"]) in
  ignore (runner ~registry ~base_path ~call grade |> unwrap);
  for _ = 1 to 2 do
    let replayed = Runs.replay path in
    match (stored_run replayed id).status with
    | Runs.Completed {origin=Runs.Producer;elapsed_s=None;outcome=Runs.Succeeded;_} -> ()
    | Runs.Running | Runs.Completion_persistence_failed _ | Runs.Completed _ ->
      fail "recovered producer receipt must preserve its unknown original duration"
  done

let test_unmeasured_running_receipt_append_retries_without_a_duration () =
  with_workspace @@ fun base_path ->
  let path = Filename.concat base_path "runs.jsonl" in
  let registry = Runs.create ~path () in
  let original_id = ref None in
  let pending ~arguments =
    let id = request_id arguments in
    original_id := Some id;
    check string "original unmeasured request is only read" "read" (operation arguments);
    reply id "pending" [] in
  (match runner ~registry ~base_path ~call:pending grade with
   | Error (A.Transport_unavailable _) -> ()
   | Ok _ | Error (A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) ->
     fail "pending original unexpectedly became terminal");
  let id = match !original_id with Some id -> id | None -> fail "original worker was not read" in
  let registration = Fs_compat.load_file path in
  Sys.remove path;
  Unix.mkdir path 0o700;
  let output = `Assoc ["result",`Assoc ["grade",`String "medium"];
    "semantic_verification",`String "not_performed"] in
  let usage : Runs.usage = {input_tokens=12;output_tokens=3;
    cache_creation_input_tokens=0;cache_read_input_tokens=0;cost_usd=None} in
  (match Runs.mark_completed_unmeasured registry ~run_id:id ~outcome:Runs.Succeeded
     ~selected_slot:(Some "original-slot") ~usage ~output () with
   | Error (Runs.Persistence_failed _) -> ()
   | Ok () | Error (Runs.Unknown_run | Runs.Invalid_selected_slot | Runs.Invalid_elapsed_duration) ->
     fail "unmeasured producer append did not fail durably");
  (match (stored_run registry id).status with
   | Runs.Completion_persistence_failed {elapsed_s=None;intended_outcome=Runs.Succeeded;_} -> ()
   | Runs.Running | Runs.Completed _ | Runs.Completion_persistence_failed _ ->
     fail "Running must expose the failed original unmeasured completion");
  Unix.rmdir path;
  Fs_compat.save_file path registration;
  let call ~arguments =
    check string "unmeasured receipt recovery cannot submit" "read" (operation arguments);
    finished (request_id arguments) (`Assoc ["grade",`String "medium"]) in
  ignore (runner ~registry ~base_path ~call grade |> unwrap);
  for _ = 1 to 2 do
    let replayed = Runs.replay path in
    match (stored_run replayed id).status with
    | Runs.Completed {origin=Runs.Producer;elapsed_s=None;outcome=Runs.Succeeded;_} -> ()
    | Runs.Running | Runs.Completion_persistence_failed _ | Runs.Completed _ ->
      fail "retry of the original unmeasured completion invented a duration"
  done

let test_missing_terminal_payload_is_not_silently_repaired_by_reread () =
  with_workspace @@ fun base_path ->
  let path = Filename.concat base_path "runs.jsonl" in
  let registry = Runs.create ~path () in
  let call ~arguments = finished (request_id arguments) (`Assoc ["grade",`String "medium"]) in
  let answer = runner ~registry ~base_path ~call grade |> unwrap in
  let original = stored_run registry answer.trace.run_id in
  let output = match original.status with
    | Runs.Completed {output;_} -> output
    | Runs.Running | Runs.Completion_persistence_failed _ -> fail "original did not complete" in
  let text = Yojson.Safe.to_string output in
  let digest = Agent_core_sha256.(digest_string text |> to_hex) in
  let payload = Filename.concat
      (Filename.concat (Filename.concat base_path Runs.payload_dirname) answer.trace.run_id)
      ("output-" ^ digest ^ ".json") in
  Sys.remove payload;
  let before = Fs_compat.load_file path in
  (match runner ~registry ~base_path ~call grade with
   | Error (A.Transport_unavailable _) -> ()
   | Ok _ | Error (A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) ->
     fail "an unreadable terminal receipt was accepted or overwritten");
  check string "missing output does not append a replacement receipt" before (Fs_compat.load_file path);
  check bool "missing evidence is still explicit" true
    ((stored_run registry answer.trace.run_id).output_availability =
      Some (Runs.Unavailable Runs.Missing_completion));
  Fs_compat.save_file payload text;
  ignore (runner ~registry ~base_path ~call grade |> unwrap);
  check bool "restored original evidence preserves the first receipt" true
    (original = stored_run registry answer.trace.run_id)

let test_a_replacement_cannot_replay_an_unknown_original () =
  with_workspace @@ fun base_path ->
  let unknown ~arguments =
    reply (request_id arguments) "finished" ["result", `Assoc ["status",`String "outcome_unknown"]] in
  (match runner ~installation_id:"installation-a" ~registry:(Runs.create ()) ~base_path ~call:unknown grade with
   | Error (A.Execution_rejected _) -> ()
   | Ok _ | Error (A.Transport_unavailable _ | A.Asked_again _ | A.Invalid_response _ | A.Judgment_refused _) -> fail "original unknown must be terminal");
  (* Drop all observer state and reconstruct the adapter. Durable original
     ownership, not the old observer's terminal row, still fences dispatch. *)
  let contacted_replacement = ref false in
  let absent ~arguments = contacted_replacement := true; reply (request_id arguments) "absent" [] in
  (match runner ~installation_id:"installation-b" ~registry:(Runs.create ()) ~base_path ~call:absent grade with
   | Error (A.Execution_rejected _) -> ()
   | Ok _ | Error (A.Transport_unavailable _ | A.Asked_again _ | A.Invalid_response _ | A.Judgment_refused _) -> fail "a fresh replacement claimed the original");
  check bool "replacement is refused before any RPC" false !contacted_replacement;
  (match runner ~installation_id:"installation-a" ~registry:(Runs.create ()) ~base_path ~call:unknown grade with
   | Error (A.Execution_rejected _) -> ()
   | Ok _ | Error (A.Transport_unavailable _ | A.Asked_again _ | A.Invalid_response _ | A.Judgment_refused _) -> fail "original installation lost its retained terminal")

(* The appraiser's declaration was replaced while a question was open. Only the
   worker of the first one could tell how it ended. *)
let test_a_question_that_another_installation_took_is_asked_again_for_an_event () =
  with_workspace @@ fun base_path ->
  let registry = Runs.create () in
  let held = Hashtbl.create 2 and submitted = ref [] in
  let call ~arguments =
    let id = request_id arguments in
    match operation arguments, Hashtbl.find_opt held id with
    | "read", None -> reply id "absent" []
    | "submit", None -> submitted := id :: !submitted; Hashtbl.add held id (); reply id "pending" []
    | "read", Some () -> reply id "pending" []
    | _ -> fail "a retained attempt must not be submitted again" in
  let ask installation_id why = runner ~installation_id ~why ~registry ~base_path ~call grade in
  let is_waiting what = function
    | Error (A.Transport_unavailable _) -> ()
    | Ok _ | Error (A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) ->
      fail what in
  is_waiting "the first installation holds an open question" (ask "installation-a" Candle_payout_laws.Event);
  let first = List.hd !submitted in
  (match ask "installation-b" Candle_payout_laws.Pulse with
   | Error (A.Execution_rejected _) -> ()
   | Ok _ | Error (A.Transport_unavailable _ | A.Asked_again _ | A.Invalid_response _ | A.Judgment_refused _) ->
     fail "a pulse must return the loss as it is");
  check (list string) "a pulse asks nothing again" [first] !submitted;
  (match ask "installation-b" Candle_payout_laws.Event with
   | Error (A.Asked_again _) -> ()
   | Ok _ | Error (A.Transport_unavailable _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) ->
     fail "an event must ask the present installation");
  check bool "under a request ID of its own" false (String.equal first (List.hd !submitted));
  List.iter (fun why ->
    is_waiting "a question that the present installation holds is only read" (ask "installation-b" why))
    [Candle_payout_laws.Event;Candle_payout_laws.Pulse];
  check int "and is not asked beside" 2 (List.length !submitted)

let test_domain_decode_rejects_incomplete_recipient_weights () =
  with_workspace @@ fun base_path ->
  let registry = Runs.create () in
  let request = A.Weights {goal;tasks=[];keepers=["keeper-a";"keeper-b"];weight_max=10} in
  let call ~arguments = finished (request_id arguments)
      (`Assoc ["weights",`Assoc ["keeper-a",`Int 1]]) in
  match runner ~registry ~base_path ~call request with
  | Error (A.Invalid_response _) -> ()
  | Ok _ | Error (A.Transport_unavailable _ | A.Asked_again _ | A.Execution_rejected _ | A.Judgment_refused _) -> fail "partial weights escaped full Candle decoding"

(* The Candle loop of 2026-11-09 (RFC-exact-lane-waits-for-a-stated-reset):
   one Goal's appraisal went out 85 times in 86 minutes. The pulses never
   submitted it again. Each one read the retained original, and the read woke
   the Add-on host, which ran it again. Whether that run calls a provider is
   the host's to decide (test_lane_addon_exact_runner: no wake before the
   reset starts a call). This consumer's half: while the original is pending,
   a pulse only reads it. *)
let test_pulses_only_read_a_pending_original () =
  with_workspace @@ fun base_path ->
  let registry = Runs.create () in
  let operations = ref [] and retained = ref false in
  let call ~arguments =
    let kind = operation arguments in
    operations := !operations @ [kind];
    let id = request_id arguments in
    match kind, !retained with
    | "read", false -> reply id "absent" []
    | "submit", false -> retained := true; reply id "pending" []
    | "read", true -> reply id "pending" []
    | _ -> fail "a pending original must not be submitted again" in
  List.iter (fun () -> match runner ~registry ~base_path ~call grade with
    | Error (A.Transport_unavailable _) -> ()
    | Ok _ | Error (A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) ->
      fail "a pending original must wait for its host result") [();();()];
  check (list string) "after one submit every pulse only reads"
    ["read";"submit";"read";"read"] !operations

let test_malformed_worker_state_cannot_authorize_submission () =
  with_workspace @@ fun base_path ->
  let registry = Runs.create () in
  List.iter (fun malformed ->
    let calls = ref 0 in
    let call ~arguments =
      incr calls;
      check string "malformed read cannot cause submit" "read" (operation arguments);
      let id = request_id arguments in
      let json = malformed id in
      Ok {(Mcp_protocol.Mcp_types.tool_result_of_text "malformed") with structured_content=Some json} in
    (match runner ~registry ~base_path ~call grade with
     | Error (A.Invalid_response _) -> ()
     | Ok _ | Error (A.Transport_unavailable _ | A.Asked_again _ | A.Execution_rejected _ | A.Judgment_refused _) -> fail "malformed state was accepted");
    check int "exactly one read" 1 !calls)
    [(fun _ -> `Assoc ["request_id",`String "other";"state",`String "absent"]);
     (fun id -> `Assoc ["request_id",`String id;"state",`String "absent";"result",`Null]);
     (fun id -> `Assoc ["request_id",`String id;"state",`String "absent";"state",`String "finished"]);
     (fun id -> `Assoc ["request_id",`String id;"state",`String "future_state"])]

let test_missing_prompt_never_calls_the_worker () =
  with_workspace @@ fun base_path ->
  let empty = Filename.concat base_path "prompts" in
  Fs_compat.mkdir_p empty;
  let called = ref false in
  let call ~arguments:_ = called := true; fail "missing prompt reached worker" in
  Fun.protect ~finally:(fun () -> Prompt_registry.set_markdown_dir "../config/prompts") (fun () ->
    Prompt_registry.set_markdown_dir empty;
    match runner ~registry:(Runs.create ()) ~base_path ~call grade with
    | Error (A.Transport_unavailable _) -> check bool "no worker RPC" false !called
    | Ok _ | Error (A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) -> fail "missing prompt is a source failure")

let () = run "Candle Add-on consumer"
  ["original judgment", [
    test_case "lost submit reply resumes original after restart" `Quick test_lost_submit_reply_reads_the_retained_original_after_restart;
    test_case "a lost judgment is asked again once for an event" `Quick test_a_lost_judgment_is_asked_again_once_for_an_event;
    test_case "a refused input is named and never asked again" `Quick test_a_refused_input_is_named_and_never_asked_again;
    test_case "a refusal that not every slot gave is a lost judgment" `Quick test_a_refusal_that_not_every_slot_gave_is_a_lost_judgment;
    test_case "output limit preserves the failed original appraisal evidence" `Quick test_output_limit_retains_failed_original_appraisal_evidence;
    test_case "terminal reread and restart preserve first receipt" `Quick test_terminal_reread_and_restart_preserve_the_first_receipt;
    test_case "failed receipt append retains first terminal time" `Quick test_failed_receipt_append_retries_the_first_terminal_time;
    test_case "conflicting producer receipt preserves original evidence" `Quick test_conflicting_producer_receipt_cannot_be_replaced;
    test_case "restart append retry preserves unmeasured duration" `Quick test_restarted_receipt_append_does_not_invent_a_duration;
    test_case "failed unmeasured Running receipt retries without duration" `Quick test_unmeasured_running_receipt_append_retries_without_a_duration;
    test_case "missing terminal payload stays unavailable" `Quick test_missing_terminal_payload_is_not_silently_repaired_by_reread;
    test_case "replacement cannot replay an unknown original" `Quick test_a_replacement_cannot_replay_an_unknown_original;
    test_case "a question that another installation took is asked again for an event" `Quick
      test_a_question_that_another_installation_took_is_asked_again_for_an_event;
    test_case "full Candle decoding checks every recipient" `Quick test_domain_decode_rejects_incomplete_recipient_weights;
    test_case "pulses only read a pending original" `Quick test_pulses_only_read_a_pending_original;
    test_case "malformed state cannot authorize submit" `Quick test_malformed_worker_state_cannot_authorize_submission;
    test_case "missing prompt never reaches worker" `Quick test_missing_prompt_never_calls_the_worker]]
