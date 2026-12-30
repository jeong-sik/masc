open Result.Syntax
module Host = Keeper_official_client_host
module Store = Keeper_official_client_session_store

type found =
  { base_path : string
  ; keeper_name : string
  ; client_kind : Store.client_kind
  ; runtime_id : string
  ; stored : Store.t option
  ; plan : Store.claim_plan
  }

let find ~base_path ~keeper_name ~client_kind ~runtime_id =
  let* stored =
    Store.load_reconciled_for_runtime ~base_path ~keeper_name ~client_kind ~runtime_id
      ~current_owner_epoch:(Store.process_epoch ()) ~required_at:(Time_compat.now ())
  in
  let* plan =
    Store.plan_claim ~expected:stored ~client_kind ~runtime_id
    |> Result.map_error Store.core_error_of_claim_error
  in
  Ok { base_path; keeper_name; client_kind; runtime_id; stored; plan }
;;

let admit_continuation found ~tool_surface_sha256 checkpoint =
  Store.validate_continuation ~checkpoint ~expected:found.stored ~client_kind:found.client_kind
    ~runtime_id:found.runtime_id ~tool_surface_sha256
  |> Result.map_error (fun (_ : string) ->
    Keeper_official_client_session_refusal.(core_error Gate_continuation_unresumable))
;;

type session =
  | Saved
  | Unsaved

(* What the turn failed of, if it fails now. *)
type cause =
  | Reported of Store.failure
  | Write_refused

(* Where the record goes when the turn failed of something that can pass. *)
type way_back =
  | Release
      (** To the settlement before the claim, noting the failure. The record
          keeps this turn's tools and frontier. *)
  | As_found

type t =
  { found : found
  ; session : session
  ; raw_trace_run : Agent_core.Raw_trace.active_run option
  ; mutable held : Store.t
  ; mutable earlier : Store.t list  (** Newest first. *)
  ; mutable cause : cause
  ; mutable way_back : way_back
  ; mutable answered_turn : string option
        (** The turn, once the model began to answer it. *)
  }

let client_name found =
  match found.client_kind with
  | Store.Codex -> "Codex"
  | Store.Claude_code -> "Claude Code"
  | Store.Antigravity -> "Antigravity"
  | Store.Acp -> "ACP"
;;

let close_trace ~found raw_trace_run error =
  Eio.Cancel.protect (fun () ->
    Host.finish_raw_error ~keeper_name:found.keeper_name raw_trace_run error)
;;

let take found ~session ~tool_surface_sha256 ~context_frontier ~raw_trace_run =
  match
    Store.claim_with_context_frontier ~context_frontier:(Some context_frontier)
      ~base_path:found.base_path ~keeper_name:found.keeper_name ~expected:found.stored
      ~client_kind:found.client_kind ~owner_epoch:(Store.process_epoch ())
      ~runtime_id:found.runtime_id ~tool_surface_sha256 ~updated_at:(Time_compat.now ())
  with
  | Ok held ->
    Ok
      { found
      ; session
      ; raw_trace_run
      ; held
      ; earlier = Option.to_list found.stored
      ; cause = Reported (Store.Recovery Store.Transport_interrupted)
      ; way_back =
          (match session with
           | Saved -> Release
           | Unsaved -> As_found)
      ; answered_turn = None
      }
  | Error detail ->
    let error =
      Host.internal_error
        (Printf.sprintf "%s session claim failed: %s" (client_name found) detail)
    in
    close_trace ~found raw_trace_run error;
    Error error
;;

let held t = t.held
let records t = List.rev (t.held :: t.earlier)

let failure t =
  match t.cause with
  | Reported failure -> failure
  | Write_refused -> Store.Recovery Store.State_persistence_failed
;;

let fails_as t failure =
  match t.cause with
  | Reported _ -> t.cause <- Reported failure
  | Write_refused -> ()
;;

let before_dispatch t = function
  | Ok _ as ready -> ready
  | Error _ as failed ->
    fails_as t (Transient Pre_dispatch_failed);
    failed
;;

let untouched t =
  (* With nothing stored there is nothing to put back, and a release at least
     notes the failure. *)
  if Option.is_some t.found.stored then t.way_back <- As_found
;;

let write t change =
  match
    change ~base_path:t.found.base_path ~keeper_name:t.found.keeper_name ~expected:t.held
  with
  | Ok record ->
    t.earlier <- t.held :: t.earlier;
    t.held <- record;
    Ok ()
  | Error detail ->
    t.cause <- Write_refused;
    Error detail
;;

let step t name change =
  write t change
  |> Result.map_error (fun detail ->
    Printf.sprintf "%s session %s transition failed: %s" (client_name t.found) name detail)
;;

let mark_active t ~session_id =
  step t "active" (Store.mark_active ~session_id ~updated_at:(Time_compat.now ()))
;;

let mark_turn_starting t ~session_id =
  step t "turn-starting"
    (Store.mark_turn_starting ~session_id ~updated_at:(Time_compat.now ()))
;;

let mark_turn_started t ~session_id ~turn_id =
  step t "turn-started"
    (Store.mark_turn_started ~session_id ~turn_id ~turn_count:t.held.turn_count
       ~updated_at:(Time_compat.now ()))
;;

let model_answered t ~turn_id =
  if Option.is_none t.answered_turn then t.answered_turn <- Some turn_id
;;

let kept_session t =
  match t.way_back, t.held.Store.phase with
  | Release, Turn_inflight { session_id; _ } -> Some session_id
  | Release, (Ready | Start _ | Active _ | Recovery_required _ | Settled _)
  | ( As_found
    , (Ready | Start _ | Active _ | Turn_inflight _ | Recovery_required _ | Settled _) ) ->
    None
;;

let put_back t =
  let restore =
    match t.found.stored with
    | Some stored -> stored
    | None ->
      (* A claim plans this as it plans no record. *)
      { t.held with Store.phase = Ready; turn_count = 0; context_frontier = None }
  in
  write t (Store.revert_claim ~restore ~reverted_at:(Time_compat.now ()))
;;

let settle ?holding t ~session_id ~turn_id =
  fails_as t (Store.Recovery Store.State_persistence_failed);
  let updated_at = Time_compat.now () in
  let settled change = write t change |> Result.map (fun () -> Some t.held) in
  (match t.session, holding with
   | Unsaved, (None | Some _) -> put_back t |> Result.map (fun () -> None)
   | Saved, None -> settled (Store.settle ~session_id ~turn_id ~updated_at)
   | Saved, Some held_context ->
     settled (Store.settle_holding ~held_context ~session_id ~turn_id ~updated_at))
  |> Result.map_error (fun detail ->
    Host.internal_error
      (Printf.sprintf "%s session settlement failed: %s" (client_name t.found) detail))
;;

let wait_for_recovery t failure ~detail =
  write t (Store.require_recovery ~failure ~detail ~required_at:(Time_compat.now ()))
;;

let let_go t (failure : Store.transient_failure) =
  let released_at = Time_compat.now () in
  match t.way_back with
  | As_found -> put_back t
  | Release ->
    (match failure, t.held.Store.phase, t.answered_turn with
     | ( Owner_stopped_turn
       , Turn_inflight { previous_settlement = None; _ }
       , Some turn_id ) ->
       write t (Store.release_answered_start ~turn_id ~released_at)
     | ( (Owner_stopped_turn | Pre_dispatch_failed | Spawn_resources_busy)
       , (Ready | Start _ | Active _ | Turn_inflight _ | Recovery_required _ | Settled _)
       , (Some _ | None) ) ->
       write t (Store.release_transient ~failure ~released_at))
;;

let give_up t ~detail =
  match t.held.Store.phase with
  | Ready | Settled _ | Recovery_required _ -> Ok ()
  | Start _ | Active _ | Turn_inflight _ ->
    (match failure t with
     | Store.Recovery failure -> wait_for_recovery t failure ~detail
     | Store.Transient failure ->
       (* A claim left open refuses every later turn of this process. One the
          store will not let go waits for recovery. *)
       let_go t failure
       |> Result.map_error (fun refused ->
         match
           wait_for_recovery t Store.State_persistence_failed
             ~detail:(detail ^ "; " ^ refused)
         with
         | Ok () -> refused
         | Error also_refused -> refused ^ "; " ^ also_refused))
;;

(* An owner's stop is no ambiguity: the owner knows the turn did not finish,
   and why (#28012). *)
let failure_of_exception t exn =
  if Keeper_owner_signals.is_owner_cancel_reason exn
  then Store.Transient Store.Owner_stopped_turn
  else (
    match exn with
    | Eio.Cancel.Cancelled _ -> Store.Recovery Store.Transport_interrupted
    | _ ->
      (match failure t with
       | Store.Transient _ -> Store.Recovery Store.Transport_interrupted
       | Store.Recovery _ as failure -> failure))
;;

let ends_the_process = function
  | Out_of_memory | Stack_overflow | Sys.Break -> true
  | _ -> false
;;

let run t turn =
  (* A cancelled turn still writes its record: the next one plans from it. *)
  let give_up detail = Eio.Cancel.protect (fun () -> give_up t ~detail) in
  match turn () with
  | Ok _ as completed -> completed
  | Error error ->
    let said = Agent_core.Error.to_string error in
    let error =
      match give_up said with
      | Ok () -> error
      | Error refused ->
        Host.internal_error
          (Printf.sprintf
             "%s turn failed and its session record could not be written: turn=%s record=%s"
             (client_name t.found)
             said
             refused)
    in
    close_trace ~found:t.found t.raw_trace_run error;
    Error error
  | exception exn when not (ends_the_process exn) ->
    let backtrace = Printexc.get_raw_backtrace () in
    t.cause <- Reported (failure_of_exception t exn);
    let detail =
      Printf.sprintf "%s turn ended by an exception: %s" (client_name t.found)
        (Printexc.to_string exn)
    in
    (match give_up detail with
     | Ok () -> ()
     | Error refused ->
       Log.Keeper.error ~keeper_name:t.found.keeper_name
         "%s; its session record could not be written: %s" detail refused);
    close_trace ~found:t.found t.raw_trace_run (Host.internal_error detail);
    Printexc.raise_with_backtrace exn backtrace
;;

let released_unsent t = failure t = Store.Transient Store.Pre_dispatch_failed

let restart_after_size_refusal ~base_path ~keeper_name ~client_kind ~runtime_id =
  match Store.load_for_runtime ~base_path ~keeper_name ~client_kind ~runtime_id with
  | Error _ | Ok None -> ()
  | Ok (Some stored as expected) ->
    (match Store.superseded_input_rejection ~expected ~client_kind ~runtime_id with
     | Superseding_effect_fenced | Not_superseding_input_rejection -> ()
     | Superseding_bootstrap_floor_exceeded ->
       (match
          Store.restart_fresh ~base_path ~keeper_name ~expected:stored
            ~resolved_by:"context-overflow-shrink-retry" ~resolved_at:(Time_compat.now ())
        with
        | Ok (_ : Store.t) -> ()
        | Error detail ->
          Log.Keeper.warn ~keeper_name
            "the smaller retry on %s sends the least a start can: %s" runtime_id detail))
;;
