module Access = Keeper_fork_access
module Runner = Keeper_fork_runner
module Store = Keeper_fork_store
module Queue = Keeper_registry_event_queue

type panel =
  { invitation : keeper:string -> event:string -> (Keeper_fork.input option, string) result
  ; capture : Store.row -> Runner.capture
  ; prepare : Store.row -> compute:(running:Store.row -> authorize:(unit -> (unit, Keeper_fork_runner.failure) result) -> (Keeper_fork.draft, Runner.failure) result) -> Runner.preflight
  ; observe : Store.row -> string option
  }

type channel =
  { reply : Store.row -> Keeper_fork_dialogue.t -> Keeper_fork.draft ->
      (Keeper_fork.draft * (Store.row -> Runner.effect_result), string) result
  ; settled : Store.row -> unit
  }

let ( let* ) = Result.bind

let wake keeper expected =
  match Keeper_registry.wakeup_running_exact ~intent:Keeper_registry.Reactive_signal expected with
  | Exact_wake_signaled -> ()
  | Exact_wake_missing | Exact_wake_replaced | Exact_wake_not_running _
  | Exact_wake_lifecycle_denied _ | Exact_wake_lifecycle_reserved _ ->
    Log.Keeper.routine ~keeper_name:keeper "fork accepted, wake deferred"
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Log.Keeper.warn ~keeper_name:keeper "fork wake hint failed: %s" (Printexc.to_string exn)
;;

(* The journal is operator-only. A notification carries no ticket,
   conversation, count or receipt. Readers reauthorize the actual read. *)
let publish ~instance ~keeper =
  try
    Sse.broadcast_to ~about:Sse_about.Operators (Sse.Instance_observers instance)
      (`Assoc ["type",`String "keeper_forks_changed"; "name",`String keeper;
               "ts_unix",`Float (Time_compat.now ())])
  with
  | Eio.Cancel.Cancelled _ as exn when Eio.Fiber.is_cancelled () -> raise exn
  | _ -> Log.Keeper.warn ~keeper_name:keeper "fork observer notification failed"
;;

type no_claim = |

let deliver_parent ~base_path (row : Store.row) ~receipt =
  let keeper = row.input.keeper in
  let* stimulus = Keeper_fork_join.stimulus row ~receipt in
  let check_owner () =
    let* entry = Access.current_entry ~base_path ~keeper in
    let trace = Keeper_id.Trace_id.to_string entry.meta.runtime.trace_id in
    if String.equal trace row.input.trace then Ok entry
    else Error "fork delivery belongs to another Keeper lifetime"
  in
  let* expected = check_owner () in
  (* A restart may have replaced the owner between discovery and intake.
     Check again under both intake and queue locks before a fresh insert. *)
  let claim () =
    let* _ = check_owner () in
    Ok (None : no_claim option)
  in
  match Queue.enqueue_or_claim_once_durable_result ~base_path ~not_before:row.created
          keeper ~claim stimulus with
  | Ordinary (Stimulus_enqueued | Stimulus_already_present) ->
    wake keeper expected;
    Ok receipt
  | Ordinary (Stimulus_shutdown_reserved op) -> Error (Queue.shutdown_reserved_detail op)
  | Ordinary (Stimulus_storage_error why) -> Error why
  | Claimed _ -> .
;;

(* Nothing reached the channel, so the Keeper's own turn answers the
   original message. The queue key is the one that the message would have
   had without a fork. A repeated hand-back finds the same operation. *)
let hand_back ~base_path (row : Store.row) (d : Keeper_fork_dialogue.t) ~receipt =
  let keeper = row.input.keeper and message = row.input.context in
  if Store.receipt row <> Some receipt then Error "fork settlement changed before its hand-back"
  else
    let* _ = Keeper_fork_channel.validate ~keeper ~message d in
    let* operation_id = Keeper_operation_id.of_string (Keeper_fork_dialogue.operation d.address) in
    match Keeper_owner_registry.submit_connector_operation ~base_path ~keeper_name:keeper
            ~operation_id ~source:d.source ~input:(Keeper_fork_channel.input ~message) ~offer:None with
    | Ok (Ordinary_turn _) -> Ok receipt
    | Ok (Channel_fork _) -> Error "a handed back message met another fork"
    | Error why -> Error (Keeper_owner_registry.command_error_to_string why)
;;

let deliver ~base_path (row : Store.row) ~receipt =
  match row.input.source with
  | Dialogue d when Keeper_fork.Laws.handed_back row.phase -> hand_back ~base_path row d ~receipt
  | Dialogue _ -> Keeper_fork_transcript.deliver ~base_path row ~receipt
  | Thought _ | Panel _ | Panel_delivery _ -> deliver_parent ~base_path row ~receipt
;;

(* Verify the immutable journal envelope once. Retain only the coordinates
   for the live check, never the app token or a previous owner's decision. *)
let input_authority (input : Keeper_fork.input) =
  match input.source with
  | Dialogue ({ address = { route = Slack _; receiver; _ }; _ } as dialogue) ->
    let keeper = input.keeper in
    let* source = Keeper_fork_channel.validate ~keeper ~message:input.context dialogue
      |> Result.map_error (fun why -> Runner.Rejected why) in
    let route = source.continuation_channel in
    Ok (fun () ->
      match Slack_apps.open_keeper_bot ~keeper_name:keeper with
      | Some (bot, _) when String.equal bot.bot_user_id receiver
          && Slack_sender_access.may_post_reply (Runtime_account_access.keeper_access_environment ())
               ~keeper ~app_workspace:(Some bot.team_id) route -> Ok ()
      | Some _ | None -> Error (Runner.Rejected "Slack channel input no longer authorized"))
  | Dialogue { address = { route = Discord _; _ }; _ }
  | Thought _ | Panel _ | Panel_delivery _ -> Ok (fun () -> Ok ())
;;

let compute ~walk ~base_path ~(owner : Runner.owner) ~same_station ~authorize_station
    (row : Store.row) =
  let* runner = Keeper_fork_workspace.find ~base_path
      |> Option.to_result ~none:(Runner.Rejected "fork supervisor unavailable") in
  let* authorize_input = input_authority row.input in
  let recheck () =
    let permissions () =
      let* access = Access.recheck ~base_path row.input |> Result.map_error (fun why -> Runner.Rejected why) in
      let* () = authorize_station () in
      Ok access in
    let* access =
      permissions () |> Result.map_error (fun why ->
        if owner.current () && same_station () then why
        else Runner.Revalidate_before_model) in
    (* Looking up the original delivery can yield for I/O. A stop may
       commit during that lookup. Check the reservation after it. *)
    let* allowed = Eio_guard.run_in_systhread ~label:"keeper-fork-model-reservation" (fun () ->
        Store.can_compute (Runner.store runner) row)
      |> Result.map_error (function
        | Store.Unavailable _ as e -> Runner.Reservation_unavailable (Store.describe e)
        | (Invalid _ | Corrupt _ | Input_conflict | Stale_revision | Invalid_transition | Receipt_mismatch) as e ->
          Runner.Rejected (Store.describe e)) in
    let valid = owner.current () && access.same_owner () in
    (* An unlink or app change can commit during the reservation read. *)
    match Keeper_fork.Laws.model_admission allowed valid (same_station ()) with
    | Run -> authorize_input ()
    | Revalidate -> Error Runner.Revalidate_before_model
    | Released -> Error Runner.Reservation_released in
  walk ~base_path ~recheck row.input
;;

(* An earlier message of this room went back to the Keeper's own turn. An
   answer now would come before it, so this message goes back behind it. *)
let after_earlier_messages ~base_path (row : Store.row) (d : Keeper_fork_dialogue.t) =
  match Eio_guard.run_in_systhread ~label:"keeper-fork-room-order" (fun () ->
      Keeper_owner_registry.earlier_message_waits ~base_path row d.address) with
  | Ok false -> Ok ()
  | Ok true -> Error (Runner.Rejected "an earlier message of this room waits for the Keeper's own turn")
  | Error why -> Error (Runner.Rejected ("the order of this room could not be read: " ^ why))
;;

let prepare ~walk ~base_path ~(channel : channel) ~owner (row : Store.row) =
  let compute () =
    compute ~walk ~base_path ~owner ~same_station:(fun () -> true)
      ~authorize_station:(fun () -> Ok ()) row in
  match row.input.source with
  | Dialogue d ->
    let plan =
      let* () = after_earlier_messages ~base_path row d in
      let* decided = compute () in
      channel.reply row d decided |> Result.map_error (fun why -> Runner.Rejected why) in
    (match plan with
     | Ok (draft, issue) -> Runner.Authorized_effect (draft, issue)
     | Error why -> Runner.Failed why)
  | Thought _ ->
    (match compute () with
     | Ok draft -> Runner.Proposal draft
     | Error why -> Runner.Failed why)
  | Panel _ | Panel_delivery _ -> Runner.Failed (Rejected "a panel requires a verified question")
;;

(* Intake reads only local authority and the retained delivery. A slow
   station cannot hold the ordered webhook stream or the queue lock.
   Only the supervisor reads the question, after recording the event. *)
let offer ~changed ~base_path ~(panel : panel) ~runner ~keeper ~event =
  let ordinary () = Ok None in
  let resume detail =
    Log.Keeper.warn ~keeper_name:keeper "panel fork unavailable, using ordinary intake: %s" detail;
    ordinary in
  match panel.invitation ~keeper ~event with
  | Ok None -> ordinary
  | Error why -> resume why
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception _ -> resume "invitation preflight failed"
  | Ok (Some input) ->
    match input.source with
    | Panel_delivery invite when String.equal input.keeper keeper && String.equal invite.event event ->
      let now = Time_compat.now () in
      (fun () ->
         match Keeper_fork_workspace.find ~base_path, Access.recheck ~base_path input with
         | Some live, Ok _ when live == runner ->
           let* admission = Eio_guard.run_in_systhread ~label:"keeper-fork-delivery" (fun () ->
             Store.submit (Runner.store runner) ~now input) |> Result.map_error Store.describe in
           (match admission with Store.Created _ -> changed ~keeper | Existing _ -> ());
           Ok (Some runner)
         | (None | Some _), (Ok _ | Error _) -> ordinary ())
    | Thought _ | Panel _ | Panel_delivery _ | Dialogue _ -> resume "invitation owner mismatch"
;;

let start_with ~walk ~sw ~base_path ~instance ~(panel : panel) ~(channel : channel) =
  (* Panel admission holds the queue lock. Never run an observer or any
     external subscriber there. Collapse consecutive hints per Keeper. *)
  let module Names = Set_util.StringMap in
  let pending = Atomic.make Names.empty and ready = Eio.Semaphore.make 0 in
  let rec changed ~keeper =
    let old = Atomic.get pending in
    match instance () with
    | None -> ()
    | Some epoch when Names.find_opt keeper old = Some epoch -> ()
    | Some epoch ->
      if Atomic.compare_and_set pending old (Names.add keeper epoch old)
      then (if Names.is_empty old then Eio.Semaphore.release ready)
      else changed ~keeper in
  let error ~keeper detail =
    Log.Keeper.warn ?keeper_name:keeper "keeper fork: %s" detail in
  let io : Runner.io = {run = (fun f -> Systhread_host.run ~label:"keeper-fork-journal" f)} in
  let active_owner ~keeper =
    match Access.observe_owner ~base_path ~keeper with
    | Error _ -> None
    | Ok (entry,current) ->
      Some Runner.{trace=Keeper_id.Trace_id.to_string entry.meta.runtime.trace_id;
                   uid=Option.map Keeper_id.Uid.to_string entry.meta.keeper_id;current} in
  let hooks : Runner.hooks =
    { now=Time_compat.now; io; active_owner; capture=panel.capture
    ; panel=(fun ~owner ~same_station row -> panel.prepare row
          ~compute:(fun ~running ~authorize ->
            compute ~walk ~base_path ~owner ~same_station ~authorize_station:authorize running))
    ; prepare=prepare ~walk ~base_path ~channel
    ; deliver=(fun row ~receipt ->
        let* accepted = deliver ~base_path row ~receipt in
        channel.settled row;
        Ok accepted)
    ; observe=panel.observe; error } in
  let prepare () =
    let* store = io.run (fun () ->
      Store.open_store ~directory:(Common.masc_dir_from_base_path ~base_path))
      |> Result.map_error Store.describe in
    let* () = Keeper_fork_walk.sweep ~base_path in
    Ok store in
  let released ~keeper =
    (* An ordinary file/message may be waiting on this room. Only the
       Owner re-evaluates claimability. No journal or transcript lock is
       held and siblings continue even if its mailbox is full. *)
    match Keeper_owner_registry.wake_operation_drain ~base_path ~keeper_name:keeper with
    | Ok () -> ()
    | Error why -> error ~keeper:(Some keeper) (Keeper_owner_registry.command_error_to_string why) in
  let* runner = Keeper_fork_workspace.start ~changed ~released
      ~offer:(offer ~changed ~base_path ~panel) ~sw ~base_path ~prepare hooks in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec loop () =
      Eio.Semaphore.acquire ready;
      Names.iter (fun keeper instance -> publish ~instance ~keeper) (Atomic.exchange pending Names.empty);
      loop () in
    loop ());
  Ok runner
;;

let start = start_with ~walk:Keeper_fork_walk.run

module For_testing = struct
  let start = start_with
end
