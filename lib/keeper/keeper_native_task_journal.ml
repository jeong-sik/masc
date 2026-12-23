module Journal = Keeper_receiver_journal
module Task = Runtime_native_tasks
open Result.Syntax

type source =
  | Operation of Keeper_chat_operation.Operation_id.t
  | Autonomous_turn of Ids.Turn_ref.t

let observed_source = function
  | Operation operation_id ->
    Task.Operation
      { operation_id = Keeper_chat_operation.Operation_id.to_string operation_id }
  | Autonomous_turn turn_ref ->
    Task.Autonomous_turn { turn_ref = Ids.Turn_ref.to_string turn_ref }
;;

type receiver =
  { receiver_generation : string
  ; session_id : string
  }

module Subject = struct
  type observation = Task.t
  type nonrec receiver = receiver

  let label = "native task"
  let directory = "native-task-journals/v2"
  let schema = "masc.native_task_journal.v2"
  let application_id = 1296127042
  let version = 2
  let key_column = "event_uuid"
  let key (observation : observation) = observation.uuid

  let receiver_columns =
    [ ("receiver_generation", fun (receiver : receiver) -> receiver.receiver_generation)
    ; ("session_id", fun (receiver : receiver) -> receiver.session_id)
    ]
  ;;

  let layout =
    Journal.Directory
      (fun receiver_generation ->
        Journal.Store (fun session_id -> { receiver_generation; session_id }))
  ;;

  let origin (observation : observation) =
    let { Task.keeper_name; invocation; _ } = observation.origin in
    ( keeper_name
    , { receiver_generation = invocation.receiver_generation
      ; session_id = invocation.session_id
      } )
  ;;

  let to_json = Task.to_json
  let of_json = Task.of_json
  let announce = Keeper_runtime_journal_broadcast.native_tasks_appended
end

include Journal.Make (Subject)

type issue =
  { event_uuid : string
  ; error : Journal.error option
  ; cleanup_failure : Journal.cleanup_failure list
  }

type t =
  { keeper : (Journal.keeper, Journal.error) result
  ; source : source
  ; redact_text : string -> string
  ; audits : audits
  ; health_mutex : Mutex.t
  ; mutable issues : issue list
  }

let create ~base_path ~keeper_name ~source ~redact_text =
  { keeper = Journal.keeper ~base_path ~keeper_name
  ; source
  ; redact_text
  ; audits = audits ()
  ; health_mutex = Mutex.create ()
  ; issues = []
  }
;;

let prepare t ~attempt (bound : Keeper_claude_task_binding.bound) =
  let* (keeper : Journal.keeper) = t.keeper in
  let ticket = bound.ticket
  and observed = bound.observation in
  let owner = observed.owner in
  let origin : Task.origin =
    { keeper_name = keeper.keeper_name
    ; source = observed_source t.source
    ; attempt
    ; invocation =
        { receiver_generation = ticket.receiver_generation
        ; session_id = ticket.session_id
        ; client_uuid = ticket.client_uuid
        }
    ; native_call =
        { session_id = owner.invocation.session_id
        ; call_id = owner.call_id
        ; call_envelope_uuid = owner.call_envelope_uuid
        ; call_ordinal = owner.call_ordinal
        }
    ; task_id = owner.task_id
    ; run_id = owner.run_id
    }
  in
  let* observation =
    Task.make ~origin ~uuid:observed.uuid ~event:observed.event ~boundary:observed.boundary
    |> Result.map_error (fun detail -> Journal.Invalid_observation detail)
  in
  Ok (publication t.audits keeper (Task.redact t.redact_text observation))
;;

type process_issue =
  { receiver : receiver option
  ; issue : issue
  }

type issue_snapshot =
  { process_epoch : string
  ; issues : process_issue list
  }

let process_epoch = Random_id.uuid_v7 ()
let issue_mutex = Mutex.create ()
let process_issues : (Journal.keeper, process_issue list) Hashtbl.t = Hashtbl.create 8

let issue_snapshot ~base_path ~keeper_name =
  let* keeper = Journal.keeper ~base_path ~keeper_name in
  Ok
    (Mutex.protect issue_mutex (fun () ->
       let issues = Option.value (Hashtbl.find_opt process_issues keeper) ~default:[] in
       { process_epoch; issues = List.rev issues }))
;;

(* Every observed failure of a broken journal would otherwise grow this
   process-global list for the server's lifetime and serialize in full in
   every native-task health snapshot. Keep the most recent evidence only. *)
let retained_process_issues = 64

let record_process_issue t receiver issue =
  match t.keeper with
  | Error _ -> () (* Invalid workspace cannot be indexed as authenticated scope. *)
  | Ok keeper ->
    Mutex.protect issue_mutex (fun () ->
      let previous = Option.value (Hashtbl.find_opt process_issues keeper) ~default:[] in
      let kept = List.take (retained_process_issues - 1) previous in
      Hashtbl.replace process_issues keeper ({ receiver; issue } :: kept))
;;

let observe (t : t) ~attempt (bound : Keeper_claude_task_binding.bound) =
  let prepared = prepare t ~attempt bound in
  let outcome = publish prepared in
  (match Journal.problem outcome with
   | None -> ()
   | Some (error, cleanup_failure) ->
     let issue = { event_uuid = bound.observation.uuid; error; cleanup_failure } in
     let receiver =
       Result.to_option prepared
       |> Option.map (fun publication -> receiver (reader_of_publication publication))
     in
     Mutex.protect t.health_mutex (fun () -> t.issues <- issue :: t.issues);
     record_process_issue t receiver issue);
  outcome
;;

let health (t : t) = Mutex.protect t.health_mutex (fun () -> List.rev t.issues)

(* A failed first append may have left no file. *)
let with_known_receivers ~base_path ~keeper_name (outcome : _ Journal.outcome) =
  let result =
    let* stored = outcome.result in
    let* snapshot = issue_snapshot ~base_path ~keeper_name in
    Ok
      (List.fold_left
         (fun entries (known : process_issue) ->
            match known.receiver with
            | None -> entries
            | Some receiver
              when List.exists (fun (entry : _ entry) -> entry.receiver = receiver) entries ->
              entries
            | Some receiver ->
              entries @ [ { receiver; state = Error Journal.Missing_store } ])
         stored
         snapshot.issues)
  in
  { Journal.result; cleanup_failure = outcome.cleanup_failure }
;;

let discover ~base_path ~keeper_name =
  discover ~base_path ~keeper_name |> with_known_receivers ~base_path ~keeper_name
;;

let discover_hints ~base_path ~keeper_name =
  discover_hints ~base_path ~keeper_name |> with_known_receivers ~base_path ~keeper_name
;;

module For_testing = struct
  let append_with_io = For_testing.append_with_io

  let discover ~before_read ~after_read ~base_path ~keeper_name =
    For_testing.discover ~before_read ~after_read ~base_path ~keeper_name
    |> with_known_receivers ~base_path ~keeper_name
  ;;

  let discover_hints ~before_read ~after_read ~base_path ~keeper_name =
    For_testing.discover_hints ~before_read ~after_read ~base_path ~keeper_name
    |> with_known_receivers ~base_path ~keeper_name
  ;;
end
