module Operation = Keeper_chat_operation
module Journal = Keeper_chat_event_log

type error =
  | Invalid_identity of string
  | Transcript_unavailable of string
  | Journal_unavailable of string

type journaled = (Journal.terminal_error_receipt, error) result

type 'journal outcome = Not_failed | Projected of
  { transcript : (unit, error) result
  ; journal : 'journal }

let error_to_string = function
  | Invalid_identity detail -> "failed operation identity: " ^ detail
  | Transcript_unavailable detail -> "failed operation transcript: " ^ detail
  | Journal_unavailable detail -> "failed operation journal: " ^ detail

let summary (failure : Operation.failure) =
  match failure.kind, failure.issue with
  | Operation.Interrupted_by_restart, None ->
    Keeper_request_failure.summary
      { Keeper_request_failure.cause = Keeper_request_failure.Server_restarted }
  | Operation.Interrupted_by_restart, Some _
  | (Operation.Turn_cancelled | Turn_exception | Store_unavailable
    | No_queued_operation | Invalid_input | Turn_invariant | Delivery_failed), _ ->
    Operation.public_failure_detail failure

let request_failure_kind_of_operation_kind = function
  | Operation.Interrupted_by_restart ->
    Keeper_request_failure.Failure_kind.Server_unavailable
  | Operation.Turn_cancelled ->
    Keeper_request_failure.Failure_kind.Cancelled
  | Operation.Store_unavailable ->
    Keeper_request_failure.Failure_kind.Server_unavailable
  | Operation.Invalid_input | Operation.Turn_invariant ->
    Keeper_request_failure.Failure_kind.Configuration_refused
  | Operation.No_queued_operation | Operation.Delivery_failed | Operation.Turn_exception ->
    Keeper_request_failure.Failure_kind.No_answer

(* A Failed operation's projection, decided before any effect. *)
type failed =
  { operation : Operation.Operation_id.t
  ; operation_id : string
  ; delivery_key : Keeper_chat_delivery_identity.delivery_key
  ; created_at : float
  ; completed_at : float
  ; failure_kind : Operation.failure_kind
  ; issue : Keeper_chat_notice.t option
  ; message : string
  ; turn_ref : Ids.Turn_ref.t option
  ; source : (Keeper_chat_operation_payload.decoded_source, string) result Lazy.t
  ; route : Keeper_chat_store.Row_route.t Lazy.t
  ; content : string
  }

let prepare (operation : Operation.t) =
  match operation.state with
  | Operation.Queued | Running _ | Succeeded _ | Cancelled _ -> Ok None
  | Failed { completed_at; failure } ->
    let operation_id = Operation.Operation_id.to_string operation.operation_id in
    (match Keeper_chat_delivery_identity.Request_id.of_string operation_id with
     | Error detail -> Error (Invalid_identity detail)
     | Ok request_id ->
       let message = summary failure in
       let source = lazy (Keeper_chat_operation_payload.source_of_json operation.source) in
       let route = lazy (match Lazy.force source with
         | Ok source -> { Keeper_chat_store.Row_route.surface=Some source.surface;
             conversation_id=source.conversation_id }
         | Error _ -> Keeper_chat_store.Row_route.none) in
       Ok (Some { operation = operation.operation_id
                ; operation_id
                ; delivery_key = Keeper_chat_delivery_identity.Operation request_id
                ; created_at = operation.created_at
                ; completed_at
                ; failure_kind = failure.kind
                ; issue = failure.issue
                ; message
                ; turn_ref = Option.bind failure.outcome_ref Ids.Turn_ref.of_string
                ; source
                ; route
                ; content =
                    Keeper_request_failure.sanitize_person_text
                      ("Keeper request failed: " ^ message) }))

let journal_trail ~base_path ~keeper_name ~operation_id =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ @@ fun () ->
  match Journal.read_journal_path_result
      (Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id) with
  | Ok entries ->
    let trail = Keeper_chat_tool_trail.create () in
    List.iter (fun (entry : Journal.journaled_event) ->
      Keeper_chat_tool_trail.on_event trail entry.event) entries;
    Ok trail
  | Error Journal.Journal_missing -> Ok (Keeper_chat_tool_trail.create ())
  | Error (Journal.Journal_unreadable detail | Journal.Journal_corrupt detail) -> Error detail
  | Error (Journal.Journal_unsupported_version mismatch) ->
    Error (Journal.version_mismatch_to_string mismatch)

(* The calls of the request that ran. A turn that ended wrote their rows
   itself. A turn whose process died left them only in the journal, which holds
   each result that reached it. The turn accepts a result and then queues its
   event, so a process that dies in between leaves that result out. *)
let ran_tool_calls ~base_path ~keeper_name (failed : failed) =
  match journal_trail ~base_path ~keeper_name ~operation_id:failed.operation_id with
  | Ok trail -> Keeper_chat_tool_trail.executed_calls trail
  | Error detail ->
    Log.Keeper.error ~keeper_name
      "failed operation %s: its journal cannot be read, so tool calls that have no row get none: %s"
      failed.operation_id detail;
    []

let record_terminal ~base_path ~keeper_name (failed : failed) =
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name
      ~operation_id:failed.operation_id () in
  let settlement = { Journal.operation_id = failed.operation; completed_at = failed.completed_at } in
  Journal.record_terminal_error ?issue:failed.issue
    ~segment:(Journal.Operation_settlement settlement)
    journal ~ts:failed.completed_at ~message:failed.message
  |> Result.map_error (fun detail -> Journal_unavailable detail)

(* Retention keeps a journal for its window and then removes it. A failure from
   before the window that has no journal is one of those. *)
let journal_was_pruned ~base_path ~keeper_name (failed : failed) =
  let window = Masc_time_constants.days_to_seconds
      (Env_config_runtime_services.Maintenance.jsonl_retention_days ()) in
  failed.completed_at < Time_compat.now () -. window
  && (match Journal.read_journal_rows_path
        (Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id:failed.operation_id)
      with
      | Error Journal.Journal_missing -> true
      | Ok _
      | Error (Journal.Journal_unreadable _ | Journal.Journal_corrupt _
              | Journal.Journal_unsupported_version _) -> false)

(* The transcript answer is already in; the journal and any Keeper delegation
   failure wake are attempted either way so cancellations, exceptions, and
   restart-recovered failures always notify a waiting delegating Keeper. *)
let finish ~base_path ~keeper_name ~record_journal (failed : failed) appended =
  let source_decoded = Lazy.force failed.source in
  let transcript = appended
    |> Result.map_error (fun detail -> Transcript_unavailable detail)
    |> Result.map (fun appended -> match appended with
     | Keeper_chat_store.Already_present _ -> ()
     | Keeper_chat_store.Appended _ ->
       (match source_decoded with
        | Ok (_ : Keeper_chat_operation_payload.decoded_source) -> ()
        | Error detail ->
          Log.Keeper.warn ~keeper_name
            "failed operation %s has an unreadable source; failure row has no route: %s"
            failed.operation_id detail)) in
  (match source_decoded with
   | Ok { Keeper_chat_operation_payload.continuation_channel =
            Keeper_continuation_channel.Keeper { keeper_name = asked_by }
        ; _ } ->
     (match
        Keeper_delegate_completion_wake.deliver
          ~not_before:failed.created_at
          ~base_path
          ~asked_by
          ~operation_id:failed.operation_id
          ~delegate:keeper_name
          ~terminal:(Keeper_event_queue.Delegate_failed failed.message)
          ()
      with
      | Ok () -> ()
      | Error detail ->
        Log.Keeper.warn ~keeper_name
          "failed operation %s delegate completion wake pending for %s: %s"
          failed.operation_id asked_by detail)
   | Ok
       { Keeper_chat_operation_payload.continuation_channel =
           ( Keeper_continuation_channel.Dashboard _
           | Keeper_continuation_channel.Discord _
           | Keeper_continuation_channel.Slack _
           | Keeper_continuation_channel.Telegram _
           | Keeper_continuation_channel.Imessage _
           | Keeper_continuation_channel.Gate _
           | Keeper_continuation_channel.Unrouted _ )
       ; _ }
   | Error _ -> ());
  Projected {transcript; journal = record_journal failed}

let persist ~base_path ~keeper_name (operation : Operation.t) =
  match prepare operation with
  | Error _ as error -> error
  | Ok None -> Ok Not_failed
  | Ok (Some failed) ->
    let appended = Keeper_chat_store.append_settled_failure_once
      ~base_dir:base_path ~keeper_name ~delivery_key:failed.delivery_key
      ~failure_kind:(request_failure_kind_of_operation_kind failed.failure_kind)
      ?turn_ref:failed.turn_ref ~route:failed.route ~content:failed.content
      ~tool_calls:(lazy (ran_tool_calls ~base_path ~keeper_name failed)) () in
    Ok (finish ~base_path ~keeper_name
          ~record_journal:(record_terminal ~base_path ~keeper_name) failed appended)

let persist_all ~base_path ~keeper_name (operations : Operation.t list) =
  let prepared = List.map (fun (operation : Operation.t) -> operation, prepare operation) operations in
  let others = List.filter_map (fun (operation, prepared) -> match prepared with
    | Error error -> Some (operation, Error error)
    | Ok None -> Some (operation, Ok Not_failed)
    | Ok (Some _) -> None) prepared in
  let pending = List.filter_map (fun (operation, prepared) -> match prepared with
    | Ok (Some failed) ->
      Some ((operation, failed),
            { Keeper_chat_store.Settled_failure.delivery_key = failed.delivery_key
            ; content = failed.content
            ; failure_kind =
                Some (request_failure_kind_of_operation_kind failed.failure_kind)
            ; turn_ref = failed.turn_ref
            ; route = failed.route
            ; tool_calls = lazy (ran_tool_calls ~base_path ~keeper_name failed) })
    | Error _ | Ok None -> None) prepared in
  let answered = match Keeper_chat_store.append_settled_failures_once
      ~base_dir:base_path ~keeper_name pending with
    | Ok answers -> answers
    | Error detail -> List.map (fun (tag, _) -> tag, Error detail) pending in
  let record_journal failed =
    if journal_was_pruned ~base_path ~keeper_name failed then None
    else Some (record_terminal ~base_path ~keeper_name failed) in
  others @ List.map (fun ((operation, failed), appended) ->
    operation, Ok (finish ~base_path ~keeper_name ~record_journal failed appended)) answered
