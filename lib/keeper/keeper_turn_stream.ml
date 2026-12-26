module Events = Keeper_chat_events
module Bridge = Keeper_chat_agent_core_stream_bridge
module Calls = Keeper_stream_tool_accum
module Held_text = Keeper_stream_text_redaction.Scoped
module Child_journal = Keeper_child_content_journal
module Task_journal = Keeper_native_task_journal

type t =
  { base_path : string
  ; keeper_name : string
  ; redact_text : string -> string
  ; held_text : Held_text.t
  ; calls : Calls.t
  ; child_journal : Child_journal.t
  ; task_journal : Task_journal.t
  ; stored_attachments : Ids.Execution_id.t -> Agent_core_sha256.t list
  ; publish_event : Events.keeper_chat_event -> unit
  ; mutex : Eio.Mutex.t
  ; mutable bridge : Bridge.state
  ; mutable closed : bool
  }

let create ~base_path ~keeper_name ~source ~redaction ~generation ~stored_attachments ~publish =
  let redact_text = Keeper_secret_redaction.redact_text redaction in
  { base_path
  ; keeper_name
  ; redact_text
  ; held_text = Held_text.create redaction
  ; calls = Calls.create ()
  ; child_journal = Child_journal.create ~base_path ~keeper_name ~source ~redact_text
  ; task_journal = Task_journal.create ~base_path ~keeper_name ~source ~redact_text
  ; stored_attachments
  ; publish_event = publish
  ; mutex = Eio.Mutex.create ()
  ; bridge = Bridge.empty_state ~generation ()
  ; closed = false
  }
;;

(* Side by side, two tool hooks can commit on different fibers. The bridge
   state and the events it gives go out together, so sequence numbers stay in
   file order. [Eio.Mutex.use_rw] would poison the lock when a callback raises,
   and the turn's end still has to be published after that.

   A report that has come is taken even when its fiber is stopped while it
   waits for the lock: a stopped turn still writes the rows of the calls that
   ran. The wait ends. The one thing in here that can wait for a reader is the
   bus, and a reader either takes or says that it is gone. *)
let serialized t f =
  Eio.Cancel.protect (fun () ->
    Eio.Mutex.lock t.mutex;
    Fun.protect ~finally:(fun () -> Eio.Mutex.unlock t.mutex) f)
;;

let while_open t ~closed f = serialized t (fun () -> if t.closed then closed else f ())
let publish t event = while_open t ~closed:() (fun () -> t.publish_event event)

(* Below, every function that takes [t] first runs inside [serialized]. *)

let apply t (translated : Bridge.translated_event) =
  t.bridge <- translated.bridge_state;
  List.iter t.publish_event translated.chat_events
;;

let show_text t =
  List.iter (fun (stream_scope, event) ->
    apply t
      (Bridge.translate ~redact_text:t.redact_text ~base_dir:t.base_path ~stream_scope
         t.bridge event))
;;

let show_held_text t = show_text t (Held_text.flush t.held_text)

let mapping_failed t detail =
  t.publish_event
    (Events.Agent_core_stream_protocol_error
       { kind = Events.Tool_occurrence_mapping_invalid
       ; quarantined_occurrence = None
       ; index = None
       ; tool_call_id = None
       ; event_type = None
       ; reason = Some (t.redact_text detail)
       ; raw_bytes = None
       });
  Error detail
;;

let mapped t ~publish = function
  | Ok value -> Ok (publish value)
  | Error detail -> mapping_failed t detail
;;

let on_event t event =
  while_open t ~closed:(Calls.current_stream_scope t.calls) (fun () ->
    Calls.on_event t.calls event;
    let stream_scope = Calls.current_stream_scope t.calls in
    show_text t (Held_text.on_event t.held_text ~stream_scope event);
    (* The bridge reads the same event and reports its protocol errors. The
       collector's copies are dropped so that no error is published twice. *)
    let (_ : (Events.stream_protocol_error_kind * Events.tool_stream_occurrence * string) list) =
      Calls.take_protocol_errors t.calls
    in
    stream_scope)
;;

(* The attachments are read from the log of finished calls, outside the lock. *)
let publish_attachments t ~tool_call_id ~execution_id occurrence =
  List.iter
    (fun attachment_id ->
       publish t
         (Events.Attachment_emitted
            { attachment_id; role = Events.Attachment_tool (Some occurrence); tool_call_id; caption = None }))
    (t.stored_attachments execution_id)
;;

let on_result t ~tool_call_id ~execution_id ~is_error occurrence =
  let open Result.Syntax in
  let tool_call_id = if String.trim tool_call_id = "" then None else Some tool_call_id in
  let+ bound =
    while_open t ~closed:(Ok None) (fun () ->
      occurrence ()
      |> mapped t ~publish:(fun occurrence ->
        t.bridge <- Bridge.record_tool_result t.bridge occurrence;
        t.publish_event
          (Events.Tool_result_ready { occurrence; tool_call_id; execution_id; is_error });
        Some occurrence))
  in
  Option.iter (publish_attachments t ~tool_call_id ~execution_id) bound
;;

let tool_occurrence t invocation =
  let module I = Agent_core.Tool_contract.Invocation in
  while_open t ~closed:None (fun () ->
    Calls.planned_occurrence t.calls ~turn:(I.turn invocation)
      ~planned_index:(I.planned_index invocation) ~tool_call_id:(I.tool_use_id invocation)
    |> Result.to_option)
;;

let on_tool_result_ready t ~tool_call_id ~turn ~planned_index ~execution_id ~is_error =
  on_result t ~tool_call_id ~execution_id ~is_error (fun () ->
    Calls.record_execution_id t.calls ~tool_call_id ~turn ~planned_index ~execution_id)
;;

let on_client_report t ~attempt : Keeper_client_event.t -> (unit, string) result = function
  (* These two have journals of their own, which outlive the stream: they are
     kept without the lock, and a cancelled turn still keeps them. *)
  | Child_content observation ->
    Eio.Cancel.protect (fun () ->
      Child_journal.observe t.child_journal ~attempt observation
      |> Child_journal.report ~keeper_name:t.keeper_name);
    Ok ()
  | Native_task bound ->
    Eio.Cancel.protect (fun () ->
      Task_journal.observe t.task_journal ~attempt bound
      |> Task_journal.report ~keeper_name:t.keeper_name);
    Ok ()
  | Provider_retry retry ->
    publish t (Events.Provider_retry_observed { attempt; retry });
    Ok ()
  (* A native tool's progress changes a row the reader already has. It ends no
     text, so a secret held half-read stays held. *)
  | Native_tool_progress { block_index; tool_call_id; progress } ->
    while_open t ~closed:(Ok ()) (fun () ->
      apply t
        (Bridge.progress_native_tool ~redact_text:t.redact_text
           ~stream_scope:(Calls.current_stream_scope t.calls) ~block_index ~tool_call_id
           progress t.bridge);
      Ok ())
  | Native_tool_completion { block_index; tool_call_id; completion } ->
    while_open t ~closed:(Ok ()) (fun () ->
      apply t
        (Bridge.finish_native_tool ~redact_text:t.redact_text
           ~stream_scope:(Calls.current_stream_scope t.calls) ~block_index ~tool_call_id
           completion t.bridge);
      Ok ())
  | Tool_result { block_index; tool_call_id; execution_id } ->
    on_result t ~tool_call_id ~execution_id ~is_error:None (fun () ->
      Calls.record_official_execution_id t.calls ~block_index ~tool_call_id ~execution_id)
;;

let on_observation t : Keeper_hooks_agent_core.tool_stream_observation -> (unit, string) result
  = function
  | Client_reported { attempt; event } -> on_client_report t ~attempt event
  | Runtime_attempt_started { runtime_id; lane_attempt_index; checkpoint_owner = _ } ->
    while_open t ~closed:(Ok ()) (fun () ->
      show_held_text t;
      let previous_scope = Calls.start_runtime_attempt t.calls in
      apply t
        (Bridge.start_runtime_attempt ~runtime_id ~attempt_index:lane_attempt_index
           ~previous_scope t.bridge);
      Ok ())
  | Turn_collected { turn; tool_source_map } ->
    while_open t ~closed:(Ok ()) (fun () ->
      Calls.seal_turn t.calls ~turn ~tool_source_map
      |> mapped t ~publish:(List.iter t.publish_event))
  | Turn_restored { turn; response; tool_source_map } ->
    while_open t ~closed:(Ok ()) (fun () ->
      Calls.seal_restored_turn t.calls ~turn ~response ~tool_source_map
      |> mapped t ~publish:Fun.id)
  | Turn_closed_without_sources { turn } ->
    while_open t ~closed:(Ok ()) (fun () ->
      Calls.close_turn_without_sources t.calls ~turn |> mapped t ~publish:Fun.id)
;;

let close t =
  serialized t (fun () ->
    if not t.closed
    then Fun.protect ~finally:(fun () -> t.closed <- true) (fun () -> show_held_text t);
    t.bridge)
;;

let tool_calls t = Calls.to_tool_calls t.calls
let tool_calls_for_failure t = Calls.to_tool_calls_for_failure t.calls
let calls_are_sealed t = Calls.current_scope_is_sealed t.calls
