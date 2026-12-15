module F = Turn_fsm_laws.Finish
module M = Keeper_runtime_manifest

type recorded = { runtime_id : string; receipt_path : string }
type t = (string, recorded) F.evidence option Atomic.t

(* The callback for a candidate can cross a domain boundary. Never let
   a late observation erase the publication or reopen a closed run. *)
let rec advance (t : t) event =
  let before = Atomic.get t in
  let after, permit = F.advance before event in
  if Atomic.compare_and_set t before after then permit else advance t event
;;

let enter_driver t = ignore (advance t F.Enter)
let attempt t ~runtime_id = ignore (advance t (F.Attempt runtime_id))
let published t ~runtime_id ~receipt_path =
  ignore (advance t (F.Publish {runtime_id; receipt_path}))
;;

let close t record =
  Eio.Cancel.protect (fun () -> Option.iter record (advance t F.Close))
;;

let finish t record = close t (fun _ -> record ())

let interrupted ~config ~context cause evidence =
  let stage, candidate, runtime_id, receipt_path =
    match evidence with
    | F.Preparing -> "preparation", None, None, None
    | F.Driver candidate -> "driver", candidate, None, None
    | F.Recorded {runtime_id; receipt_path} ->
      "receipt_appended", None, Some runtime_id, Some receipt_path
  in
  let reason =
    match cause with
    | Keeper_turn_fsm.Operator -> Some Keeper_terminal_reason.External_cancel
    | Shutdown -> Some Keeper_terminal_reason.Supervisor_stop
    | Cooperative -> None
  in
  (* An unconfirmed write can have reached the file. Only positive
     evidence carries a path. The runtime that answered is likewise
     unknown until a receipt has been observed. *)
  let clock_refs = M.clock_refs_for_context context ~event:M.Turn_finished () in
  let decision = M.with_clock_refs ~clock_refs
    (`Assoc
       [ "turn_result", `String "cancelled"
       ; "interrupted_stage", `String stage
       ; "candidate_runtime_id", Json_util.string_opt_to_json candidate
       ; "terminal_reason_code",
         Json_util.string_opt_to_json (Option.map Keeper_terminal_reason.to_wire reason)
       ; "receipt_append_ok", (if Option.is_some receipt_path then `Bool true else `Null) ])
  in
  M.make_for_context context ~event:M.Turn_finished ~status:"cancelled"
    ?runtime_id ?receipt_path ~decision ()
  |> M.append_best_effort ~site:"interrupted_turn_finished" config
;;

let with_run ~config ~keeper_name ~trace_id ~keeper_turn_id run =
  let state = Atomic.make (Some F.Preparing) in
  match run state with
  | result -> result
  | exception exn ->
    let bt = Printexc.get_raw_backtrace () in
    (match Keeper_turn_fsm.interruption exn with
     | None -> ()
     | Some cause ->
       let context : M.turn_context =
         { manifest_keeper_name = keeper_name
         ; manifest_trace_id = trace_id
         ; manifest_keeper_turn_id = Some keeper_turn_id }
       in
       (match close state (interrupted ~config ~context cause) with
        | () -> ()
        | exception failure ->
          Log.Keeper.warn ~keeper_name "cannot record interrupted turn %d: %s"
            keeper_turn_id (Printexc.to_string failure)));
    Printexc.raise_with_backtrace exn bt
;;
