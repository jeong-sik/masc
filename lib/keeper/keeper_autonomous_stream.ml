module Events = Keeper_chat_events
module Journal = Keeper_chat_event_log
module Bridge = Keeper_chat_agent_core_stream_bridge
module Stream = Keeper_turn_stream

type t =
  { base_path : string
  ; keeper_name : string
  ; turn_ref : Ids.Turn_ref.t
  ; events : Events.t option
  ; redact_text : string -> string
  ; grew : Eio.Condition.t
  ; stream : Stream.t
  ; finished : bool Atomic.t
  }

(* A running turn and the signal its journal readers wait on. The signal is
   broadcast after each append and once more when the turn leaves this
   table, so a waiting reader always reads again after the last change. *)
type current_turn = { current_ref : Ids.Turn_ref.t; journal_grew : Eio.Condition.t }

let current_turns : ((string * string), current_turn) Hashtbl.t = Hashtbl.create 16
let current_mutex = Mutex.create ()

let with_current f =
  Mutex.lock current_mutex;
  Fun.protect ~finally:(fun () -> Mutex.unlock current_mutex) f

let current ~base_path ~keeper_name =
  with_current (fun () ->
    Option.map (fun turn -> turn.current_ref)
      (Hashtbl.find_opt current_turns (base_path, keeper_name)))

let journal_grew ~base_path ~keeper_name ~turn_ref =
  with_current (fun () ->
    match Hashtbl.find_opt current_turns (base_path, keeper_name) with
    | Some turn when Ids.Turn_ref.equal turn.current_ref turn_ref -> Some turn.journal_grew
    | Some _ | None -> None)

let publish_to events event = Option.iter (fun events -> Events.publish events event) events

let create ~sw ~base_path ~keeper_name ~turn_ref = Eio.Cancel.protect (fun () ->
  let journal = Journal.open_turn_journal ~base_dir:base_path ~keeper_name ~turn_ref () in
  let redaction = Keeper_secret_redaction.snapshot_waiting ~base_path ~keeper_name in
  let grew = Eio.Condition.create () in
  let events = match Journal.next_sequence journal with
    | Error failure ->
      let detail = match failure with
        | Journal.Journal_missing -> "journal disappeared"
        | Journal.Journal_unreadable detail | Journal.Journal_corrupt detail -> detail
        | Journal.Journal_unsupported_version version -> Journal.version_mismatch_to_string version in
      Log.Keeper.error ~keeper_name "autonomous stream journal unavailable: %s" detail;
      None
    | Ok first_seq ->
      let public redaction (published : Events.published) =
        { published with event =
            Events.mask_approval_values redaction published.event
            |> Events.public_content
                 ~redact_text:(Keeper_secret_redaction.redact_text redaction) } in
      (* One worker job masks the batch, encodes its lines and appends them:
         an event can hold a whole tool result. *)
      let record batch =
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          let redaction = Keeper_secret_redaction.copy_for_current_domain redaction in
          Journal.append_batch journal (List.map (public redaction) batch));
        (* Only the reader following this turn's journal hears the append; no
           observer is told (RFC an-idle-tui-receives-only-changes-it-draws T3). *)
        Eio.Condition.broadcast grew in
      Some (Events.create ~first_seq ~recorder:{ sw; record } ()) in
  (* This producer has no channel adapter: its only reader is the authenticated
     journal endpoint. Disable queue backpressure while retaining the recorder. *)
  Option.iter Events.reader_gone events;
  let run_id = Ids.Turn_ref.to_string turn_ref in
  let content_generation = match events with
    | Some events -> Events.publish_with_sequence events
        (Events.Run_started {run_id; thread_id = Ag_ui.keeper_thread_id keeper_name})
    | None -> 0 (* No journal or publication exists in this branch. *) in
  let stream =
    Stream.create ~base_path ~keeper_name
      ~source:(Keeper_native_task_journal.Autonomous_turn turn_ref) ~redaction
      ~generation:content_generation
      ~stored_attachments:(fun _ -> [])
      ~publish:(publish_to events)
  in
  Option.iter (fun _ ->
    with_current (fun () ->
      Hashtbl.replace current_turns (base_path, keeper_name)
        { current_ref = turn_ref; journal_grew = grew });
    Keeper_turn_broadcast.changed ~keeper_name) events;
  publish_to events (Events.Text_message_start { message_id = run_id ^ ":assistant"; role = Events.Assistant });
  { base_path; keeper_name; turn_ref; events; grew; stream; finished = Atomic.make false
  ; redact_text = Keeper_secret_redaction.redact_text redaction })

let publish t event = publish_to t.events event

let on_event t event =
  let (_ : int) = Stream.on_event t.stream event in
  ()

(* The turn's own work does not stop because its view could not be drawn. The
   stream has published what was wrong with the report. *)
let let_the_turn_go_on : (unit, string) result -> unit = function
  | Ok () | Error _ -> ()

let on_tool_stream_observation t observation =
  let_the_turn_go_on (Stream.on_observation t.stream observation)

let on_tool_result_ready t ~tool_call_id ~turn ~planned_index ~execution_id ~is_error =
  let_the_turn_go_on
    (Stream.on_tool_result_ready t.stream ~tool_call_id ~turn ~planned_index ~execution_id
       ~is_error)

type ending =
  | Completed of { reply : string; turn_outcome : Keeper_turn_outcome.t }
  | Failed of string
  | Cancelled

let publish_committed_tool_ownerships t ownerships =
  List.iter (fun (delivery_key, ({execution_id; ordinal} : Keeper_chat_store.tool_ownership)) ->
    Stream.publish t.stream (Events.Tool_transcript_committed {delivery_key; execution_id; ordinal})) ownerships

let publish_ending t ending bridge =
  let fail ~reason = List.iter (publish t) (Bridge.fail_stream bridge ~reason).chat_events in
  (match ending with
   | Completed {reply; turn_outcome} ->
       publish t (Events.Reply_details { reply = t.redact_text reply; turn_outcome; turn_ref = t.turn_ref;
         terminal_stream_scope = Bridge.terminal_text_scope bridge })
   | Failed message -> fail ~reason:(t.redact_text message)
   | Cancelled -> fail ~reason:"Autonomous turn cancelled");
  publish t Events.Text_message_end;
  publish t (match ending with
    | Completed _ -> Events.Run_finished {run_id = Ids.Turn_ref.to_string t.turn_ref}
    | Failed message ->
      Log.Keeper.warn ~keeper_name:t.keeper_name
        "keeper_turn_error incident_id=%s detail=%s"
        (Ids.Turn_ref.to_string t.turn_ref) (t.redact_text message);
      Events.event_error (t.redact_text message)
    | Cancelled -> Events.event_error ~issue:Keeper_chat_notice.interrupted "Autonomous turn cancelled")

let close_journal t =
  Option.iter Events.close t.events;
  let removed = with_current (fun () ->
    match Hashtbl.find_opt current_turns (t.base_path, t.keeper_name) with
    | Some turn when Ids.Turn_ref.equal turn.current_ref t.turn_ref ->
        Hashtbl.remove current_turns (t.base_path, t.keeper_name);
        true
    | Some _ | None -> false) in
  Eio.Condition.broadcast t.grew;
  if removed then
    Keeper_turn_broadcast.changed ~keeper_name:t.keeper_name

let finish t ending =
  if not (Atomic.exchange t.finished true)
  then
    Eio.Cancel.protect (fun () ->
      Fun.protect ~finally:(fun () -> close_journal t) (fun () ->
        publish_ending t ending (Stream.close t.stream)))
