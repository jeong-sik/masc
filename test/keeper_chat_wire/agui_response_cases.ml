(* The Keeper chat responses the AG-UI 1.0 order test reads
   (RFC-agui-1-0-conformance D1 「순서 시험」). Each case is an operation's
   journal and its settled record. The response is what the server writes
   to a client that attaches after the operation settled: the head, the
   whole journal through the replay projection, then the run's end from
   the record, put together by the route's own handler
   (Server_routes_http_keeper_stream.For_testing.serve_accepted_chat).

   The journals are written by hand from Agui_turn_events, in the order the
   route publishes a turn. Every entry goes through the journal codec first,
   so the replay reads what the journal file would hold. *)

module E = Masc.Keeper_chat_events
module Op = Keeper_chat_operation
module Stream = Server_routes_http_keeper_stream
module W = Keeper_chat_wire.Keeper_chat_wire_t
open Agui_turn_events

type case =
  | One_turn
  | Continuation_two_turns
  | Cancelled_in_queue
  | Cancelled_after_gate_turn
  | Provider_retry
  | Failed_in_turn

let all =
  [ One_turn; Continuation_two_turns; Cancelled_in_queue; Cancelled_after_gate_turn
  ; Provider_retry; Failed_in_turn ]

let name = function
  | One_turn -> "one_turn"
  | Continuation_two_turns -> "continuation_two_turns"
  | Cancelled_in_queue -> "cancelled_in_queue"
  | Cancelled_after_gate_turn -> "cancelled_after_gate_turn"
  | Provider_retry -> "provider_retry"
  | Failed_in_turn -> "failed_in_turn"

let ( let* ) = Result.bind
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
              { content_generation = Some ctx.generation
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

let completed_at entries = first_ts +. (journal_tick *. Float.of_int (List.length entries + 1))

let settled case ~completed_at : Op.state =
  match case with
  | One_turn | Continuation_two_turns | Provider_retry ->
    Succeeded { completed_at; outcome_ref = "outcome-fixture" }
  | Cancelled_in_queue | Cancelled_after_gate_turn -> Cancelled { completed_at }
  | Failed_in_turn ->
    Failed
      { completed_at
      ; failure = { kind = Turn_exception; detail = "provider stream ended early"; outcome_ref = None }
      }

let wire_state : Op.state -> W.operation_state = function
  | Queued -> Queued
  | Running _ -> Running
  | Succeeded _ -> Succeeded
  | Failed _ -> Failed
  | Cancelled _ -> Cancelled

(* The journal of [case], each entry read back through the codec. *)
let journal ~run_id case =
  let events =
    List.fold_left
      (fun (events, absolute_turn) turn ->
        let ctx =
          { run_id; operation_id = operation_id_text; generation = List.length events; absolute_turn }
        in
        events @ (E.Run_started { run_id; thread_id } :: turn ctx), absolute_turn + 1)
      ([], 1) (turns case)
    |> fst
  in
  List.fold_left
    (fun acc event ->
      let* entries = acc in
      let seq = List.length entries in
      let* event =
        Masc.Keeper_chat_event_log.keeper_chat_event_of_json
          (Masc.Keeper_chat_event_log.keeper_chat_event_to_json event)
      in
      Ok (entries @ [ { Masc.Keeper_chat_event_log.seq; ts = first_ts +. (journal_tick *. Float.of_int seq); event } ]))
    (Ok []) events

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
  let* entries = journal ~run_id case in
  let* operation = operation operation_id (settled case ~completed_at:(completed_at entries)) in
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
  let replay =
    Server_keeper_chat_replay.replay ~redact_text:Fun.id ~resume:Whole_turn entries
  in
  let written = Buffer.create 4096 in
  let ending =
    Eio_main.run (fun _env ->
      let queue = Server_sse_pump.Queue.create ~max_queued_events:64 in
      Stream.For_testing.serve_accepted_chat
        ~send:(fun bytes -> Buffer.add_string written bytes; Server_sse_response.Written)
        ~closed:Eio.Fiber.await_cancel ~queue ~head_frame:head
        ~replay:(fun () -> replay)
        ~run_end:(fun () -> Stream.For_testing.operation_run_end ~keeper_name operation))
  in
  match ending with
  | Some Finished -> Ok (Buffer.contents written)
  | Some (Client_gone | Source_stopped | Stalled) | None ->
    Error (name case ^ ": the response did not end with the run's end")
