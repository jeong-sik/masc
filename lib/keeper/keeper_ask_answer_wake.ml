(* A person answers, so the answer wakes the Keeper that asked as a person's
   message does. The pointer's urgency and the live wake both come from here. *)
let wake_policy =
  Keeper_keepalive_signal.stimulus_wake_policy_of
    ~input_kind:Keeper_keepalive_signal.Direct_message
    ~sender_kind:Keeper_keepalive_signal.Human_sender

let wake_hint ~base_path ~keeper_name ~ask_id =
  match Keeper_task_outcome_wake.notify_and_wake ~wake_policy ~notify:(fun () -> ())
      ~base_path ~keeper_name with
  | Keeper_task_outcome_wake.Signaled _ | Keeper_task_outcome_wake.Queued_for_later _ -> ()
  | Keeper_task_outcome_wake.Durable_deferred _ ->
      Log.Keeper.info ~keeper_name "answer wake durably pending; live hint deferred ask_id=%s" ask_id
  | Keeper_task_outcome_wake.Durable_wake_failed { keeper_name; detail } ->
      Log.Keeper.warn ~keeper_name "answer wake hint failed after commit ask_id=%s: %s"
        ask_id detail
  | Keeper_task_outcome_wake.Previously_settled _
  | Keeper_task_outcome_wake.Unroutable_producer _
  | Keeper_task_outcome_wake.Producer_identity_lookup_failed _
  | Keeper_task_outcome_wake.Durable_queue_failed _ -> ()

let answer_pointer ~answered_at (ask : Keeper_ask.ask) =
  let payload = { Keeper_event_queue.ask_id = ask.ask_id; channel = ask.continuation } in
  { Keeper_event_queue.post_id = Keeper_event_queue.ask_answered_post_id payload
  ; urgency = Keeper_keepalive_signal.urgency_of_stimulus_wake_policy wake_policy
  ; arrived_at = answered_at
  ; payload = Keeper_event_queue.Ask_answered payload }

type answer_failure =
  | Answer_refused of Keeper_ask_store.answer_failure
  | Keeper_intake_held of Keeper_shutdown_types.Operation_id.t
  | Keeper_queue_unavailable of string

(* The pointer becomes durable before the answer is appended, and both happen
   inside the Keeper's queue owner lock: an answer never exists without its
   pointer, and no ACK of that pointer lands between them. *)
let answer_when ~authorize ~base_path ~keeper_name ~ask_id ~submissions ~responder ~now =
  let admitted =
    Keeper_registry_event_queue.with_stimulus_admission ~base_path keeper_name (fun admit ->
      Keeper_ask_store.answer ~base_path ~keeper_name ~ask_id ~submissions ~responder ~now
        ~admit:(fun ask ->
          let open Result.Syntax in
          let* () = authorize ask in
          admit (answer_pointer ~answered_at:now ask)
          |> Result.map_error (fun reason -> Keeper_ask_store.Queue_unavailable reason)
          |> Result.map (fun (_ : Keeper_event_queue_persistence.enqueue_stimulus_result) -> ())))
  in
  match admitted with
  | Keeper_registry_event_queue.Admission_shutdown_reserved operation_id ->
      Error (Keeper_intake_held operation_id)
  | Keeper_registry_event_queue.Admission_storage_error detail ->
      Error (Keeper_queue_unavailable detail)
  | Keeper_registry_event_queue.Admission_completed (Error failure) -> Error (Answer_refused failure)
  | Keeper_registry_event_queue.Admission_completed (Ok answers) ->
      wake_hint ~base_path ~keeper_name ~ask_id;
      Ok answers

let answer = answer_when ~authorize:(fun _ -> Ok ())
