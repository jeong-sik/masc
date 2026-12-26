module Native = Keeper_direct_native_continuation
module Saved = Keeper_direct_checkpoint_continuation
module Retry = Keeper_direct_runtime_continuation
module Gate = Keeper_direct_gate_continuation

type t =
  | Admitted_input
  | Native_call of Native.resumed
  | Checkpoint of Saved.admission
  | Runtime_retry of Retry.admission
  | Gate_decision of Gate.admission

type not_loaded =
  | Unloadable of string
  | Handed_to_next_turn of Gate.left_to_next_turn

let of_gate_refusal = function
  | Gate.Next_turn_goes_on left -> Handed_to_next_turn left
  | Gate.Wait_unreadable why -> Unloadable why
  | Gate.Decision_unusable why -> Unloadable (why ^ ". Send the request again.")
;;

let load ~config ~meta ~(binding : Native.binding) =
  let open Result.Syntax in
  let unloadable result = Result.map_error (fun why -> Unloadable why) result in
  let { Native.base_path; keeper_name; operation_id; session_dir; session_id; execution_digest = _ } =
    binding
  in
  let with_owed_approval resume =
    let+ approval = Gate.reload ~config ~keeper_name ~operation_id |> unloadable in
    resume, approval
  in
  let* native = Native.load ~binding |> unloadable in
  match native with
  | Native.Resume resumed -> with_owed_approval (Native_call resumed)
  | Native.Terminal_pending _ ->
    Error
      (Unloadable
         "native execution is terminal and awaiting Owner settlement; it cannot be dispatched again")
  | Native.No_pending ->
    let* decided =
      Gate.load ~config ~meta ~operation_id ~session_dir
      |> Result.map_error of_gate_refusal
    in
    (match decided with
     | Some admission -> Ok (Gate_decision admission, Some admission)
     | None ->
       let* saved =
         Saved.load ~base_path ~keeper_name ~operation_id ~session_dir ~session_id |> unloadable in
       (match saved with
        | Some admission -> with_owed_approval (Checkpoint admission)
        | None ->
          let* retry =
            Retry.load ~base_path ~keeper_name ~operation_id ~session_dir ~session_id |> unloadable in
          (match retry with
           | Some admission -> with_owed_approval (Runtime_retry admission)
           | None -> Ok (Admitted_input, None))))
;;

let goes_on = function
  | Admitted_input -> false
  | Native_call _ | Checkpoint _ | Runtime_retry _ | Gate_decision _ -> true
;;

let checkpoint = function
  | Admitted_input -> None
  | Native_call resumed -> Some (Native.checkpoint resumed)
  | Checkpoint admission -> Saved.checkpoint admission
  | Runtime_retry admission -> Some (Retry.checkpoint admission)
  | Gate_decision admission -> Gate.checkpoint admission
;;

let history_before resume messages =
  match resume with
  | Native_call resumed ->
    List.take (List.length messages - Native.messages_of_turn resumed) messages
  | Admitted_input | Checkpoint _ | Runtime_retry _ | Gate_decision _ -> messages
;;

let turn_in_history = function
  | Native_call resumed -> Native.turn resumed
  | Admitted_input | Checkpoint _ | Runtime_retry _ | Gate_decision _ -> None
;;

let recorded_system = function
  | Native_call resumed ->
    Some
      { Keeper_turn_start.runtime_id = Native.runtime_id resumed
      ; text = Native.system_prompt resumed
      }
  | Admitted_input | Checkpoint _ | Runtime_retry _ | Gate_decision _ -> None
;;

let admitted resume =
  Option.map
    (fun checkpoint ->
       { Keeper_turn_start.checkpoint; recorded_system = recorded_system resume })
    (checkpoint resume)
;;

let official_client = function
  | Checkpoint admission -> Saved.official_client admission
  | Gate_decision admission -> Gate.official_client admission
  | Admitted_input | Native_call _ | Runtime_retry _ -> None
;;

let official_original_turn = function
  | Checkpoint admission -> Saved.official_client_original_turn admission
  | Gate_decision admission -> Gate.official_client admission
  | Admitted_input | Native_call _ | Runtime_retry _ -> None
;;

let goes_on_in_client = function
  | Checkpoint admission -> Option.is_some (Saved.official_client admission)
  | Admitted_input | Native_call _ | Runtime_retry _ | Gate_decision _ -> false
;;

let runtime_lane = function
  | Runtime_retry admission -> Some (Retry.lane admission)
  | Gate_decision admission -> Gate.runtime_lane admission
  | Admitted_input | Native_call _ | Checkpoint _ -> None
;;

let runtime_id resume =
  match resume with
  | Native_call resumed -> Some (Native.runtime_id resumed)
  | Admitted_input | Checkpoint _ | Runtime_retry _ | Gate_decision _ ->
    (match official_client resume with
     | Some client -> Some client.runtime_id
     | None -> Option.map Keeper_walk_order.resumed_head (runtime_lane resume))
;;

let consume resume (binding : Native.binding) =
  let { Native.base_path; keeper_name; operation_id; _ } = binding in
  match resume with
  | Checkpoint admission when Option.is_some (Saved.official_client admission) ->
    Saved.consume ~base_path ~keeper_name ~operation_id admission
  | Runtime_retry admission -> Retry.consume ~base_path ~keeper_name ~operation_id admission
  | Admitted_input | Native_call _ | Checkpoint _ | Gate_decision _ -> Ok ()
;;

let resume_scope resume execution =
  match official_client resume, execution with
  | None, _ -> Ok ()
  | Some _, None -> Error "native Gate resume has no original direct execution"
  | Some client, Some execution ->
    Keeper_repetition_scope.Execution.resume execution client.frame
    |> Result.map_error Keeper_repetition_snapshot.error_to_string
;;

let accepted_receipt_waits = function
  | Native_call resumed -> Native.accepted_receipt_waits resumed
  | Admitted_input | Checkpoint _ | Runtime_retry _ | Gate_decision _ -> []
;;

(* A Core checkpoint is consumed here. An official client's was consumed
   before its guidance was rendered, so only its preparation is entered. *)
let take_up admission (binding : Native.binding) =
  let { Native.base_path; keeper_name; operation_id; execution_digest; _ } = binding in
  match Saved.official_client admission with
  | Some _ ->
    Keeper_owner_registry.enter_direct_preparation ~base_path ~keeper_name ~operation_id
      ~execution_digest
    |> Result.map_error Keeper_owner_registry.command_error_to_string
  | None -> Saved.consume ~base_path ~keeper_name ~operation_id admission
;;

let on_checkpoint_prepared resume binding =
  match resume, binding with
  | Checkpoint admission, Some binding ->
    let taken_up = ref false in
    Some
      (fun () ->
         if !taken_up
         then Ok ()
         else
           take_up admission binding
           |> Result.map (fun () -> taken_up := true)
           |> Result.map_error (fun detail -> Agent_core.Error.Internal detail))
  | Checkpoint _, None
  | (Admitted_input | Native_call _ | Runtime_retry _ | Gate_decision _), _ -> None
;;
