(* What a turn that holds a session claim leaves in the store, for each way it
   can end. The store's own steps are tested in
   [test_official_client_session_store]. *)

open Alcotest
open Masc
module Claim = Keeper_official_client_claim
module Store = Keeper_official_client_session_store

let keeper_name = "claim-keeper"
let runtime_id = "codex.claim"
let session_id = "thread"
let surface native_posture = Store.tool_surface_sha256 ~native_posture []
let settled_tools = surface Runtime_native_tools.Native_none
let changed_tools = surface Runtime_native_tools.Native_full

let frontier : Store.context_frontier =
  { message_count = 1
  ; delivery = Store.Prepared_start_context
  ; acknowledged_turn = None
  ; held_context = []
  }
;;

let in_workspace test () =
  let base_path = Filename.temp_dir "masc-claim-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () -> Eio_main.run (fun _env -> test base_path))
;;

let ok = function
  | Ok value -> value
  | Error detail -> fail detail
;;

let ok_turn result = result |> Result.map_error Agent_core.Error.to_string |> ok

let find base_path =
  Claim.find ~base_path ~keeper_name ~client_kind:Store.Codex ~runtime_id |> ok_turn
;;

let take ?(session = Claim.Saved) ?(tools = settled_tools) base_path =
  Claim.take (find base_path) ~session ~tool_surface_sha256:tools ~context_frontier:frontier
    ~raw_trace_run:None
  |> ok_turn
;;

let complete claim ~turn_id =
  Claim.run claim (fun () ->
    Claim.mark_active claim ~session_id |> ok;
    Claim.mark_turn_starting claim ~session_id |> ok;
    Claim.mark_turn_started claim ~session_id ~turn_id |> ok;
    Claim.settle claim ~session_id ~turn_id)
  |> ok_turn
;;

(* The turn before the one under test. *)
let settle_first base_path = complete (take base_path) ~turn_id:"first" |> Option.get

let stored base_path : Store.t =
  match Store.load_for_runtime ~base_path ~keeper_name ~client_kind:Store.Codex ~runtime_id with
  | Ok (Some record) -> record
  | Ok None -> fail "no session record"
  | Error _ -> fail "the session record cannot be read"
;;

let left_in base_path =
  let record = stored base_path in
  let phase =
    match record.phase with
    | Ready -> "ready"
    | Start _ | Active _ | Turn_inflight _ -> "open"
    | Settled { turn_id; _ } -> "settled " ^ turn_id
    | Recovery_required { failure; _ } -> Store.recovery_failure_to_string failure
  in
  match record.last_transient_release with
  | None -> phase
  | Some { failure; _ } -> phase ^ ", released " ^ Store.transient_failure_to_string failure
;;

let same_but_time (one : Store.t) (other : Store.t) =
  { one with updated_at = 0. } = { other with updated_at = 0. }
;;

let name_of : Store.failure -> string = function
  | Transient failure -> Store.transient_failure_to_string failure
  | Recovery failure -> Store.recovery_failure_to_string failure
;;

let refusal = Agent_core.Error.Internal "client refused"

let returned said left =
  test_case (name_of said) `Quick
    (in_workspace (fun base_path ->
       ignore (settle_first base_path : Store.t);
       let claim = take base_path in
       (match
          Claim.run claim (fun () ->
            Claim.fails_as claim said;
            Error refusal)
        with
        | Ok () -> fail "the turn did not fail"
        | Error error -> check bool "the turn's own error" true (error = refusal));
       check string "record" left (left_in base_path);
       check bool "released unsent" (said = Store.Transient Store.Pre_dispatch_failed)
         (Claim.released_unsent claim)))
;;

let raised name ~said exn left =
  test_case name `Quick
    (in_workspace (fun base_path ->
       ignore (settle_first base_path : Store.t);
       let claim = take base_path in
       (match
          Claim.run claim (fun () ->
            Claim.mark_active claim ~session_id |> ok;
            Claim.fails_as claim said;
            raise exn)
        with
        | Ok () | Error _ -> fail "the exception did not come out"
        | exception came_out -> check bool "the same exception" true (came_out == exn));
       check string "record" left (left_in base_path)))
;;

let test_a_refused_write_keeps_its_name base_path =
  let claim = take base_path in
  (match
     Claim.run claim (fun () ->
       (* Refused: the session was never marked active. *)
       check bool "the write is refused" true
         (Result.is_error (Claim.mark_turn_starting claim ~session_id));
       (* The client then returns the refusal as an error of its own. *)
       Claim.fails_as claim (Store.Recovery Store.Protocol_failed);
       Error refusal)
   with
   | Ok () -> fail "the turn did not fail"
   | Error _ -> ());
  check string "record" "state_persistence_failed" (left_in base_path)
;;

let test_a_record_that_moved_hides_no_failure base_path =
  let claim = take base_path in
  (* Another writer moves the record, so the store refuses this claim. *)
  Store.mark_active ~base_path ~keeper_name ~expected:(Claim.held claim) ~session_id:"other"
    ~updated_at:1.
  |> ok
  |> (ignore : Store.t -> unit);
  (match Claim.run claim (fun () -> Error refusal) with
   | Ok () -> fail "the turn did not fail"
   | Error error ->
     check bool "more than the turn's error" true (error <> refusal);
     check bool "the turn's error is named" true
       (String_util.contains_substring
          (Agent_core.Error.to_string error)
          (Agent_core.Error.to_string refusal)));
  match Claim.run claim (fun () -> raise Exit) with
  | Ok () | Error _ -> fail "the exception did not come out"
  | exception Exit -> ()
;;

let test_a_client_that_was_not_asked_leaves_what_it_found base_path =
  let first = settle_first base_path in
  let claim = take ~tools:changed_tools base_path in
  (match
     Claim.run claim (fun () ->
       Claim.untouched claim;
       Claim.fails_as claim (Store.Transient Store.Pre_dispatch_failed);
       Error refusal)
   with
   | Ok () -> fail "the turn did not fail"
   | Error _ -> ());
  check bool "as found" true (same_but_time first (stored base_path))
;;

let test_an_unsaved_session_leaves_what_it_found base_path =
  let settled_unsaved () =
    complete (take ~session:Claim.Unsaved ~tools:changed_tools base_path) ~turn_id:"unsaved"
    |> Option.is_some
  in
  check bool "nothing is settled" false (settled_unsaved ());
  check string "with nothing stored" "ready" (left_in base_path);
  check int "no turn is counted" 0 (stored base_path).turn_count;
  let first = settle_first base_path in
  check bool "nothing is settled" false (settled_unsaved ());
  check bool "as found" true (same_but_time first (stored base_path))
;;

let test_only_a_size_refusal_restarts base_path =
  let refused_for reason =
    let claim = take base_path in
    (match
       Claim.run claim (fun () ->
         Claim.fails_as claim (Store.Recovery (Store.Input_rejected reason));
         Error refusal)
     with
     | Ok () -> fail "the turn did not fail"
     | Error _ -> ());
    Claim.restart_after_size_refusal ~base_path ~keeper_name ~client_kind:Store.Codex
      ~runtime_id;
    left_in base_path
  in
  check string "size" "ready" (refused_for Store.Bootstrap_floor_exceeded);
  check string "tool effect" "input_rejected_effect_fenced" (refused_for Store.Effect_fenced)
;;

(* The turn is in flight when the owner stops it. *)
let stop_in_flight base_path ~answered =
  let claim = take base_path in
  match
    Claim.run claim (fun () ->
      Claim.mark_active claim ~session_id |> ok;
      Claim.mark_turn_starting claim ~session_id |> ok;
      if answered then Claim.model_answered claim ~turn_id:"stopped";
      raise (Eio.Cancel.Cancelled Keeper_owner_signals.Stop_active_child))
  with
  | Ok () | Error _ -> fail "the stop did not come out"
  | exception Eio.Cancel.Cancelled Keeper_owner_signals.Stop_active_child -> ()
;;

let next_resumes base_path =
  (find base_path).plan.previous_settlement
  |> Option.map (fun (settlement : Store.settlement) -> settlement.session_id)
;;

let test_a_stopped_first_turn_that_answered_is_resumed base_path =
  stop_in_flight base_path ~answered:true;
  check string "record" "settled stopped, released owner_stopped_turn" (left_in base_path);
  check (option string) "the next turn goes on in the session" (Some session_id)
    (next_resumes base_path);
  let next = complete (take base_path) ~turn_id:"next" |> Option.get in
  check int "the stopped turn counts" 2 next.turn_count
;;

let test_a_stopped_first_turn_without_an_answer_is_not_resumed base_path =
  stop_in_flight base_path ~answered:false;
  check string "record" "ready, released owner_stopped_turn" (left_in base_path);
  check (option string) "the next turn starts a session" None (next_resumes base_path)
;;

let test_a_stopped_later_turn_goes_back_to_its_settlement base_path =
  ignore (settle_first base_path : Store.t);
  stop_in_flight base_path ~answered:true;
  check string "record" "settled first, released owner_stopped_turn" (left_in base_path);
  check (option string) "the next turn goes on in the session" (Some session_id)
    (next_resumes base_path)
;;

let () =
  run "official client claim"
    [ ( "a returned error"
      , [ returned (Store.Transient Store.Pre_dispatch_failed)
            "settled first, released pre_dispatch_failed"
        ; returned (Store.Recovery Store.Protocol_failed) "protocol_failed"
        ; returned (Store.Recovery Store.Provider_rejected) "provider_rejected"
        ] )
    ; ( "an exception"
      , [ raised "the owner's stop" ~said:(Store.Recovery Store.Protocol_failed)
            (Eio.Cancel.Cancelled Keeper_owner_signals.Stop_active_child)
            "settled first, released owner_stopped_turn"
        ; raised "another cancellation" ~said:(Store.Recovery Store.Protocol_failed)
            (Eio.Cancel.Cancelled Exit) "transport_interrupted"
        ; raised "a cancellation inside another exception" ~said:(Store.Recovery Store.Protocol_failed)
            (Fun.Finally_raised (Eio.Cancel.Cancelled Exit)) "protocol_failed"
        ; raised "a failure that was said" ~said:(Store.Recovery Store.Host_hook_failed) Exit
            "host_hook_failed"
        ; raised "never one that can pass" ~said:(Store.Transient Store.Pre_dispatch_failed) Exit
            "transport_interrupted"
        ] )
    ; ( "a turn the owner stops"
      , [ test_case "a first turn that answered is resumed" `Quick
            (in_workspace test_a_stopped_first_turn_that_answered_is_resumed)
        ; test_case "a first turn without an answer is not" `Quick
            (in_workspace test_a_stopped_first_turn_without_an_answer_is_not_resumed)
        ; test_case "a later turn goes back to its settlement" `Quick
            (in_workspace test_a_stopped_later_turn_goes_back_to_its_settlement)
        ] )
    ; ( "the record"
      , [ test_case "a refused write keeps its name" `Quick
            (in_workspace test_a_refused_write_keeps_its_name)
        ; test_case "a record that moved hides no failure" `Quick
            (in_workspace test_a_record_that_moved_hides_no_failure)
        ; test_case "a client that was not asked leaves what it found" `Quick
            (in_workspace test_a_client_that_was_not_asked_leaves_what_it_found)
        ; test_case "an unsaved session leaves what it found" `Quick
            (in_workspace test_an_unsaved_session_leaves_what_it_found)
        ; test_case "only a size refusal restarts" `Quick
            (in_workspace test_only_a_size_refusal_restarts)
        ] )
    ]
;;
