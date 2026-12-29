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

(* The end of a cut call's history, read back as an ordinary turn reads its
   own ({!Keeper_turn_start.read}). [Starts_too_late] names an earlier message
   each time, and message 0 gives no tail, so the reading ends. *)
let load_native ~config ~reach ~(binding : Native.binding) =
  let open Result.Syntax in
  let { Native.keeper_name; session_dir; session_id = trace_id; _ } = binding in
  let rec read_from from =
    let* native = Native.load ~binding ~from in
    match native with
    | Native.No_pending | Native.Effect_unknown -> Ok native
    | Native.Resume resumed ->
      (match Native.history resumed with
       | Keeper_turn_history.Full _ -> Ok native
       | Keeper_turn_history.Tail tail ->
         (match
            Keeper_turn_start.judge_cut_call_tail ~config ~keeper_name ~trace_id ~session_dir
              ~reach:(Lazy.force reach) ~runtime_id:(Native.runtime_id resumed) tail
          with
          | Keeper_turn_start.Stands -> Ok native
          | Keeper_turn_start.Starts_too_late { from } -> read_from (fun () -> from)
          | Keeper_turn_start.Needs_whole_history reason ->
            Log.Keeper.info ~keeper_name "the cut call goes on from its whole history: %s" reason;
            read_from (fun () -> 0)))
  in
  read_from (fun () -> Keeper_history_reach.from (Lazy.force reach))
;;

let load ~config ~meta ~(binding : Native.binding) =
  let open Result.Syntax in
  let unloadable result = Result.map_error (fun why -> Unloadable why) result in
  let { Native.base_path; keeper_name; operation_id; session_dir; session_id; execution_digest = _ } =
    binding
  in
  (* Where a turn that goes on starts to read, known before its runtime is. A
     saved checkpoint's reading is judged when the turn starts
     ({!Keeper_turn_start.of_admitted}). *)
  let reach =
    lazy (Keeper_history_reach.read ~config ~keeper_name ~trace_id:session_id)
  in
  let from () = Keeper_history_reach.from (Lazy.force reach) in
  let with_owed_approval resume =
    let+ approval = Gate.reload ~config ~keeper_name ~operation_id |> unloadable in
    resume, approval
  in
  let* native = load_native ~config ~reach ~binding |> unloadable in
  match native with
  | Native.Resume resumed -> with_owed_approval (Native_call resumed)
  | Native.Effect_unknown ->
    Error
      (Unloadable
         "nobody knows what a tool of the request's last model call did, so the request does not \
          run again")
  | Native.No_pending ->
    let* decided =
      Gate.load ~config ~meta ~operation_id ~session_dir ~from
      |> Result.map_error of_gate_refusal
    in
    (match decided with
     | Some admission -> Ok (Gate_decision admission, Some admission)
     | None ->
       let* saved =
         Saved.load ~base_path ~keeper_name ~operation_id ~session_dir ~session_id ~from
         |> unloadable
       in
       (match saved with
        | Some admission -> with_owed_approval (Checkpoint admission)
        | None ->
          let* retry =
            Retry.load ~base_path ~keeper_name ~operation_id ~session_dir ~session_id ~from
            |> unloadable
          in
          (match retry with
           | Some admission -> with_owed_approval (Runtime_retry admission)
           | None -> with_owed_approval Admitted_input)))
;;

let goes_on = function
  | Admitted_input -> false
  | Native_call _ | Checkpoint _ | Runtime_retry _ | Gate_decision _ -> true
;;

let admitted =
  let saved = Option.map (fun installed -> Keeper_turn_start.Saved_checkpoint installed) in
  function
  | Admitted_input -> None
  | Native_call resumed ->
    Some
      (Keeper_turn_start.Cut_call
         { history = Native.history resumed
         ; system = { runtime_id = Native.runtime_id resumed; text = Native.system_prompt resumed }
         })
  | Checkpoint admission -> saved (Saved.installed admission)
  | Runtime_retry admission -> saved (Some (Retry.installed admission))
  | Gate_decision admission -> saved (Gate.installed admission)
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
