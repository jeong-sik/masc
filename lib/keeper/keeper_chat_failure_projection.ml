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

type retry =
  | Retried of (Operation.t * error) list
  | Keeper_gone
  | Shutdown_reserved of Keeper_shutdown_types.Operation_id.t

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

let journal_and_settlement ~base_path ~keeper_name (failed : failed) =
  Journal.open_journal ~base_dir:base_path ~keeper_name ~operation_id:failed.operation_id (),
  { Journal.operation_id = failed.operation; completed_at = failed.completed_at }

let journal_path ~base_path ~keeper_name (failed : failed) =
  Journal.journal_path ~base_dir:base_path ~keeper_name ~operation_id:failed.operation_id

let record_terminal ~base_path ~keeper_name (failed : failed) =
  let journal, settlement = journal_and_settlement ~base_path ~keeper_name failed in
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
  && (match Journal.read_journal_rows_path (journal_path ~base_path ~keeper_name failed) with
      | Error Journal.Journal_missing -> true
      | Ok _
      | Error (Journal.Journal_unreadable _ | Journal.Journal_corrupt _
              | Journal.Journal_unsupported_version _) -> false)

(* The journal gets the end of an operation last, after the transcript and the
   wake were attempted, so a failure without it is one that a stop left half
   done. A journal that cannot say counts as unfinished: every write here can
   be repeated. *)
let is_finished ~base_path ~keeper_name (failed : failed) =
  (* Opening a journal makes its directory, and a Keeper that is being removed
     must not get that back. *)
  if Fs_compat.file_exists (journal_path ~base_path ~keeper_name failed)
  then (
    let journal, settlement = journal_and_settlement ~base_path ~keeper_name failed in
    match Journal.find_operation_terminal journal ~settlement with
    | Ok (Some (_ : Journal.terminal_error_receipt)) -> true
    | Ok None | Error (_ : string) -> false)
  else journal_was_pruned ~base_path ~keeper_name failed

(* One job for all the journals: this asks about every failure a Keeper ever
   had. *)
let unfinished_of ~base_path ~keeper_name failures =
  match failures with
  | [] -> []
  | _ :: _ ->
    Fs_compat.Systhread_host.run ~label:"failed-operation-ends" (fun () ->
      List.filter (fun (_, failed) -> not (is_finished ~base_path ~keeper_name failed)) failures)

(* The Keeper that delegated a failed operation. *)
let asker (failed : failed) =
  match Lazy.force failed.source with
  | Ok { Keeper_chat_operation_payload.continuation_channel =
           Keeper_continuation_channel.Keeper { keeper_name = asked_by }
       ; _ } -> Some asked_by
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
  | Error _ -> None

let wake_pending ~keeper_name ~asked_by (failed : failed) detail =
  Log.Keeper.warn ~keeper_name
    "failed operation %s delegate completion wake pending for %s: %s"
    failed.operation_id asked_by detail

let wake ~base_path ~keeper_name ~asked_by (failed : failed) =
  match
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
  | Error detail -> wake_pending ~keeper_name ~asked_by failed detail

(* What the transcript and the journal answer does not matter here, so a
   cancellation, an exception and a failure found at a restart always reach a
   waiting Keeper. *)
let wake_asker ~base_path ~keeper_name (failed : failed) =
  Option.iter (fun asked_by -> wake ~base_path ~keeper_name ~asked_by failed) (asker failed)

(* The same for a failure of any age. Only the ledger of the asker says that it
   was told, and a ledger loses its oldest days. A failure from before the
   first day it still has can have been told long ago, so it is left alone. *)
let wake_asker_again ~base_path ~keeper_name (failed : failed) =
  Option.iter
    (fun asked_by ->
       match
         Keeper_reaction_ledger.reaches_back_to_result ~base_path ~keeper_name:asked_by
           ~ts:failed.created_at
       with
       | Ok true -> wake ~base_path ~keeper_name ~asked_by failed
       | Ok false -> ()
       | Error detail -> wake_pending ~keeper_name ~asked_by failed detail)
    (asker failed)

let transcript_answer ~keeper_name (failed : failed) appended =
  appended
  |> Result.map_error (fun detail -> Transcript_unavailable detail)
  |> Result.map (fun appended -> match appended with
   | Keeper_chat_store.Already_present _ -> ()
   | Keeper_chat_store.Appended _ ->
     (match Lazy.force failed.source with
      | Ok (_ : Keeper_chat_operation_payload.decoded_source) -> ()
      | Error detail ->
        Log.Keeper.warn ~keeper_name
          "failed operation %s has an unreadable source; failure row has no route: %s"
          failed.operation_id detail))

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
    let transcript = transcript_answer ~keeper_name failed appended in
    wake_asker ~base_path ~keeper_name failed;
    Ok (Projected {transcript; journal = record_terminal ~base_path ~keeper_name failed})

let prepare_all operations =
  List.partition_map (fun (operation : Operation.t) -> match prepare operation with
    | Error error -> Either.Left (operation, Error error)
    | Ok None -> Either.Left (operation, Ok Not_failed)
    | Ok (Some failed) -> Either.Right (operation, failed)) operations

(* The rows of [failures] with one read of the transcript, then the ends of
   those that are [unfinished]. The finished ones stay in the batch: the calls
   of a request go to its first member, and that one can be finished. *)
let write_all ~base_path ~keeper_name ~unfinished failures =
  let pending = List.map (fun ((_, (failed : failed)) as tag) ->
    tag,
    { Keeper_chat_store.Settled_failure.delivery_key = failed.delivery_key
    ; content = failed.content
    ; failure_kind =
        Some (request_failure_kind_of_operation_kind failed.failure_kind)
    ; turn_ref = failed.turn_ref
    ; route = failed.route
    ; tool_calls = lazy (ran_tool_calls ~base_path ~keeper_name failed) }) failures in
  let answered = match Keeper_chat_store.append_settled_failures_once
      ~base_dir:base_path ~keeper_name pending with
    | Ok answers -> answers
    | Error detail -> List.map (fun (tag, _) -> tag, Error detail) pending in
  let lacks_end (failed : failed) =
    List.exists (fun (_, (other : failed)) ->
      String.equal other.operation_id failed.operation_id) unfinished in
  List.map (fun ((operation, (failed : failed)), appended) ->
    let transcript = transcript_answer ~keeper_name failed appended in
    let journal =
      if lacks_end failed then Some (record_terminal ~base_path ~keeper_name failed) else None in
    operation, transcript, journal) answered

let persist_all ~base_path ~keeper_name (operations : Operation.t list) =
  let others, failures = prepare_all operations in
  match unfinished_of ~base_path ~keeper_name failures with
  | [] -> others
  | _ :: _ as unfinished ->
    List.iter (fun (_, failed) -> wake_asker ~base_path ~keeper_name failed) unfinished;
    others @ List.map (fun (operation, transcript, journal) ->
      operation, Ok (Projected {transcript; journal}))
      (write_all ~base_path ~keeper_name ~unfinished failures)

let still_missing answers =
  let refusal = function Ok _ -> None | Error (error : error) -> Some error in
  List.concat_map (fun (operation, transcript, journal) ->
    List.filter_map Fun.id [refusal transcript; Option.bind journal refusal]
    |> List.map (fun error -> operation, error)) answers

let retry_all ~base_path ~keeper_name ~still_installed (operations : Operation.t list) =
  let _, failures = prepare_all operations in
  match failures with
  | [] -> Retried []
  | (_, (first : failed)) :: _ ->
    (* A wake takes the fence of the Keeper that asked, which can be this one.
       It holds the queue of that Keeper too. Without the yield the next wake
       can take the queue back before a waiting fiber runs, and a stop of the
       server waits for all of them. *)
    List.iter (fun (_, failed) ->
      Eio.Fiber.yield ();
      wake_asker_again ~base_path ~keeper_name failed) failures;
    if not (still_installed ()) then Keeper_gone
    else (
      (* The first use of a transcript in a process hashes all of it. One
         question to its index does that here, so a message to the Keeper does
         not wait at the fence for it. The append below meets the same error. *)
      ignore (Keeper_chat_store.accepted_user_row_id ~base_dir:base_path ~keeper_name
        ~delivery_key:first.delivery_key : (string option, string) result);
      let unfinished = unfinished_of ~base_path ~keeper_name failures in
      match Keeper_shutdown_intake_fence.run_durable_intake_if_open ~base_path ~keeper_name
          (fun (_ : Keeper_shutdown_intake_fence.intake_token) ->
            if still_installed ()
            then Retried (still_missing (write_all ~base_path ~keeper_name ~unfinished failures))
            else Keeper_gone) with
      | Keeper_shutdown_intake_fence.Intake_committed retry -> retry
      | Keeper_shutdown_intake_fence.Intake_shutdown_reserved operation_id ->
        Shutdown_reserved operation_id)
