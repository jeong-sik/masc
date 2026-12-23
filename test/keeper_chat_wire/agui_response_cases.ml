(* The Keeper chat responses the AG-UI 1.0 order test reads
   (RFC-agui-1-0-conformance D1 「순서 시험」). Each case is an operation's
   journal and its settled record. The response is what the server writes
   to a client that attaches after the operation settled: the head, the
   whole journal through the replay projection, then the ends of the items
   the journal left open and the run's end from the record. The route's own
   functions put it together (Server_routes_http_keeper_stream.For_testing:
   journal_replay_frames, operation_run_close, serve_accepted_chat).

   Agui_turn_events supplies the turn rows relevant to frame order. These
   cases omit silent rows and other route diagnostics, so journal positions
   are specific to each fixture. The route reads the resulting journal file
   under a fresh base path. Failed operations use the journal's settlement
   writer to append their operation-level error after the turn error. *)

module E = Masc.Keeper_chat_events
module Op = Keeper_chat_operation
module Server_keeper_chat_operation_runner = Server_keeper_chat_operation_runner
module Server_routes_http_keeper_stream = Server_routes_http_keeper_stream
module W = Keeper_chat_wire.Keeper_chat_wire_t
open Agui_turn_events

type case =
  | One_turn
  | Continuation_two_turns
  | Cancelled_in_queue
  | Cancelled_after_gate_turn
  | Cancelled_after_cut_turn
  | Provider_retry
  | Failed_in_turn

let all =
  [ One_turn; Continuation_two_turns; Cancelled_in_queue; Cancelled_after_gate_turn
  ; Cancelled_after_cut_turn; Provider_retry; Failed_in_turn ]

let name = function
  | One_turn -> "one_turn"
  | Continuation_two_turns -> "continuation_two_turns"
  | Cancelled_in_queue -> "cancelled_in_queue"
  | Cancelled_after_gate_turn -> "cancelled_after_gate_turn"
  | Cancelled_after_cut_turn -> "cancelled_after_cut_turn"
  | Provider_retry -> "provider_retry"
  | Failed_in_turn -> "failed_in_turn"

open Result.Syntax
let keeper_name = "imp"
let thread_id = "keeper:" ^ keeper_name
let operation_id_text = "op-1"
let first_ts = Agui_frame_cases.timestamp
let journal_tick = 0.05

(* The events of each turn after its Run_started. *)
let turns case : (turn_context -> E.keeper_chat_event list) list =
  match case with
  | One_turn ->
    [ (fun ctx ->
        connected
        @ message ctx ~scope:1
            (thinking ctx ~scope:1 "Listing the directory first."
             :: tool_call ~scope:1 ~id:"toolu_ls" ~args:"{\"cmd\":\"ls\"}")
        @ [ tool_result ~scope:1 ~id:"toolu_ls" ]
        @ message ctx ~scope:2 (text ctx ~scope:2 [ "Two files: "; "a.txt and b.txt." ])
        @ turn_end ctx ~text_scope:(Some 2) (Visible "Two files: a.txt and b.txt."))
    ]
  | Continuation_two_turns ->
    [ (fun ctx ->
        connected
        @ message ctx ~scope:1 (text ctx ~scope:1 [ "Starting the build." ])
        @ turn_end ctx ~text_scope:(Some 1) (Continuation "Starting the build."))
    ; (fun ctx ->
        connected
        @ message ctx ~scope:1
            (thinking ctx ~scope:1 "The build finished." :: text ctx ~scope:1 [ "Build passed." ])
        @ turn_end ctx ~text_scope:(Some 1) (Visible "Build passed."))
    ]
  | Cancelled_in_queue -> []
  | Cancelled_after_gate_turn ->
    [ (fun ctx ->
        connected
        @ message ctx ~scope:1 (tool_call ~scope:1 ~id:"toolu_rm" ~args:"{\"cmd\":\"rm a.txt\"}")
        @ [ E.Tool_approval_requested
              { tool_call_id = "toolu_rm"
              ; approval_id = "approval-1"
              ; tool_call_name = "shell"
              ; args = "{\"cmd\":\"rm a.txt\"}"
              ; question = "Run rm a.txt?"
              ; because = "The policy asks before a shell command."
              }
          ]
        @ turn_end ctx ~text_scope:None Awaiting_gate)
    ]
  | Cancelled_after_cut_turn ->
    (* The process stops inside a tool call's arguments, so the turn writes
       no end. The restart puts the operation back in the queue (its native
       call was active), and a cancel settles it there
       (keeper_chat_operation_store.ml settle_running_without_executor_with_journal_terminal). *)
    let occurrence = occurrence ~scope:1 in
    [ (fun ctx ->
        connected
        @ [ E.Agent_core_stream_message_start
              { content_generation = ctx.generation
              ; stream_scope = 1
              ; provider_message_id = provider_message_id 1
              ; model = "claude-fixture"
              ; usage = None
              }
          ]
        @ text ctx ~scope:1 [ "Reading the file." ]
        @ [ E.Tool_call_start { occurrence; tool_call_id = Some "toolu_cat"; tool_call_name = "shell" }
          ; E.Tool_call_args { occurrence; tool_call_id = Some "toolu_cat"; delta = "{\"cmd\":\"ca" }
          ])
    ]
  | Provider_retry ->
    [ (fun ctx ->
        connected
        @ message ctx ~scope:1 (tool_call ~scope:1 ~id:"toolu_ls" ~args:"{\"cmd\":\"ls\"}")
        @ [ tool_result ~scope:1 ~id:"toolu_ls"
          ; E.Provider_retry_observed
              { attempt =
                  { Runtime_native_tasks.routing_run_id = "routing-1"
                  ; runtime_id = "claude-fixture"
                  ; lane_attempt_index = 1
                  }
              ; retry =
                  { Runtime_claude_api_retry.observation_id = "retry-1"
                  ; attempt = 1
                  ; max_retries = 10
                  ; retry_delay_ms = 615
                  ; error_status = Some 529
                  }
              }
          ]
        @ message ctx ~scope:2 (text ctx ~scope:2 [ "Two files." ])
        @ turn_end ctx ~text_scope:(Some 2) (Visible "Two files."))
    ]
  | Failed_in_turn ->
    (* The provider stream breaks inside a tool call's arguments: no
       TOOL_CALL_END and no message stop reach the journal. *)
    let occurrence = occurrence ~scope:1 in
    [ (fun ctx ->
        connected
        @ [ E.Agent_core_stream_message_start
              { content_generation = ctx.generation
              ; stream_scope = 1
              ; provider_message_id = provider_message_id 1
              ; model = "claude-fixture"
              ; usage = None
              }
          ]
        @ text ctx ~scope:1 [ "Reading the file." ]
        @ [ E.Tool_call_start { occurrence; tool_call_id = Some "toolu_cat"; tool_call_name = "shell" }
          ; E.Tool_call_args { occurrence; tool_call_id = Some "toolu_cat"; delta = "{\"cmd\":\"ca" }
          ]
        @ turn_end ctx ~text_scope:None (Turn_error "provider stream ended early"))
    ]

let entry_ts seq = first_ts +. (journal_tick *. Float.of_int seq)
let completed_at events = entry_ts (List.length events + 1)

let settled case ~completed_at : Op.state =
  match case with
  | One_turn | Continuation_two_turns | Provider_retry ->
    Succeeded { completed_at; outcome_ref = "outcome-fixture" }
  | Cancelled_in_queue | Cancelled_after_gate_turn | Cancelled_after_cut_turn ->
    Cancelled { completed_at }
  | Failed_in_turn ->
    Failed
      { completed_at
      ; failure = { kind = Turn_exception; detail = "provider stream ended early"; issue = None; outcome_ref = None }
      }

let wire_state : Op.state -> W.operation_state = function
  | Queued -> Queued
  | Running _ -> Running
  | Succeeded _ -> Succeeded
  | Failed _ -> Failed
  | Cancelled _ -> Cancelled

(* The journal events of [case], from seq 0. *)
let journal_events ~run_id case =
  List.fold_left
    (fun (events, absolute_turn) turn ->
      let ctx =
        { run_id; operation_id = operation_id_text; generation = List.length events; absolute_turn }
      in
      events @ (E.Run_started { run_id; thread_id } :: turn ctx), absolute_turn + 1)
    ([], 1) (turns case)
  |> fst

(* Writes [events] to the operation's journal under [base_path]. *)
let write_journal ~base_path (operation : Op.t) events =
  let module Journal = Masc.Keeper_chat_event_log in
  let journal = Journal.open_journal ~base_dir:base_path ~keeper_name
      ~operation_id:operation_id_text () in
  let* _ =
    List.fold_left
      (fun acc event ->
        let* seq = acc in
        let* () = Journal.append_result journal ~seq ~ts:(entry_ts seq) event in
        Ok (seq + 1))
      (Ok 0) events
  in
  match operation.state with
  | Failed { completed_at; failure } ->
    let segment =
      Journal.Operation_settlement { operation_id = operation.operation_id; completed_at } in
    Journal.record_terminal_error ~segment journal ~ts:completed_at
      ~message:(Op.public_failure_message failure.kind)
    |> Result.map ignore
  | Queued | Running _ | Succeeded _ | Cancelled _ -> Ok ()

(* A fresh directory for one response's journal, removed after [f]. *)
let with_base_path f =
  let base_path = Filename.temp_dir "agui-responses-" "" in
  let rec remove path =
    if Sys.is_directory path then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Sys.rmdir path)
    else Sys.remove path
  in
  Fun.protect ~finally:(fun () -> remove base_path) (fun () -> f base_path)

let operation operation_id state : (Op.t, string) result =
  let source = `Assoc [ "thread_id", `String thread_id ] in
  let input = `Assoc [ "message", `String "list the files" ] in
  let* admission_digest = Op.admission_digest ~source ~input in
  let* execution_digest = Op.execution_digest input in
  Ok
    { Op.operation_id
    ; batch_membership = None
    ; admission_digest
    ; execution_digest
    ; sequence = 0L
    ; source
    ; input = None
    ; state
    ; created_at = first_ts
    }

(* The whole response, as the route writes it. *)
let response case : (string, string) result =
  let* operation_id = Keeper_operation_id.of_string operation_id_text in
  let run_id = Masc.Keeper_chat_operation_batch.run_id operation_id in
  let events = journal_events ~run_id case in
  let* operation = operation operation_id (settled case ~completed_at:(completed_at events)) in
  let head =
    Ag_ui.chat_event_to_sse
      (Ag_ui.run_started ~timestamp:first_ts ~thread_id ~run_id
         ~acceptance:
           { W.operation_id = operation_id_text
           ; state = wire_state operation.state
           ; queued_count = 0
           ; interactive = None
           }
         ())
  in
  let written = Buffer.create 4096 in
  let* ending =
    Eio_main.run (fun _env ->
      with_base_path (fun base_path ->
        let* () = write_journal ~base_path operation events in
        let queue = Server_sse_pump.Queue.create ~max_queued_events:64 in
        Ok
          (Server_routes_http_keeper_stream.For_testing.serve_accepted_chat
             ~send:(fun bytes -> Buffer.add_string written bytes; Server_sse_response.Written)
             ~closed:Eio.Fiber.await_cancel ~queue ~head_frame:head
             ~replay:(fun () ->
               Server_routes_http_keeper_stream.For_testing.journal_replay_frames ~base_path ~keeper_name
                 ~operation_id:operation_id_text ~resume:Whole_turn)
             ~run_end:(fun () ->
               Server_keeper_chat_operation_runner.operation_run_close ~base_path ~keeper_name operation))))
  in
  match ending with
  | Some Finished -> Ok (Buffer.contents written)
  | Some (Client_gone | Source_stopped | Stalled) | None ->
    Error (name case ^ ": the response did not end with the run's end")
