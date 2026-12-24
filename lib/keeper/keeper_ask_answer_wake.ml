let wake_hint ~base_path ~keeper_name ~ask_id =
  try
    match Keeper_registry.wakeup_running ~intent:Keeper_registry.Reactive_signal
        ~base_path keeper_name with
    | Keeper_registry.Signaled -> ()
    | Keeper_registry.Deferred_not_running _
    | Keeper_registry.Deferred_lifecycle _
    | Keeper_registry.Deferred_unregistered ->
        Log.Keeper.info ~keeper_name "answer wake durably pending; live hint deferred ask_id=%s" ask_id
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Log.Keeper.warn ~keeper_name "answer wake hint failed after commit ask_id=%s: %s"
      ask_id (Printexc.to_string exn)

let answer_pointer ~answered_at (ask : Keeper_ask.ask) =
  let payload = { Keeper_event_queue.ask_id = ask.ask_id; channel = ask.continuation } in
  { Keeper_event_queue.post_id = Keeper_event_queue.ask_answered_post_id payload
  ; urgency = Keeper_event_queue.Normal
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
