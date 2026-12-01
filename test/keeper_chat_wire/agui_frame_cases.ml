(* The AG-UI frames the server builds: one case per Ag_ui constructor and
   option combination a call site passes. The wire conformance test and the
   fixture emitter read this one list, so a fixture never misses a case the
   test checks. *)

let timestamp = 1795821563.25
let thread = "keeper:imp"
let run = "keeper-operation-run-op-1"
let occurrence_id = "toolu_01"

let occurrence : Ag_ui.tool_stream_occurrence =
  { stream_scope = 3; provider_message_id = Some "msg_01"; block_index = 1 }

let bare_occurrence : Ag_ui.tool_stream_occurrence =
  { occurrence with provider_message_id = None }

(* The journal seq of the turn's Run_started. *)
let turn = 17

let call : Ag_ui.tool_call =
  { run_id = run; turn; occurrence; provider_tool_call_id = Some occurrence_id }

let bare_call : Ag_ui.tool_call =
  { call with occurrence = bare_occurrence; provider_tool_call_id = None }

let response : Ag_ui.response_identity = { response_generation = turn; response_scope = 7 }

let message_id =
  Ag_ui.text_message_id { message_run_id = run; message_turn = turn; author = Provider_scope 7 }

let server_message_id =
  Ag_ui.text_message_id { message_run_id = run; message_turn = turn; author = Server_written }

let thinking : Ag_ui.reasoning =
  { reasoning_run_id = run; reasoning_turn = turn; response; block_index = 0 }

let queued : Keeper_chat_wire.Keeper_chat_wire_t.masc_run_started =
  { operation_id = "op-1"; state = Queued; queued_count = 2; interactive = None }

let interactive : Keeper_chat_wire.Keeper_chat_wire_t.masc_run_started =
  { operation_id = "op-1"
  ; state = Running
  ; queued_count = 0
  ; interactive =
      Some
        { outcome = Applied
        ; chat_control_token = "ctl-1"
        ; signalled = true
        ; resumed = false
        ; interrupt_error =
            Some { message = "The interrupt failed."; code = "interrupt_failed"; incident_id = "op-1" }
        }
  }

(* Every option combination the server's call sites pass to each
   constructor. The PR body lists the call sites. *)
let cases : (string * Ag_ui.event) list =
  let open Ag_ui in
  let open Keeper_chat_wire.Keeper_chat_wire_t in
  [ ( "run_started, queued",
      run_started ~timestamp ~thread_id:thread ~run_id:run ~acceptance:queued () )
  ; ( "run_started, interactive with an interrupt error",
      run_started ~timestamp ~thread_id:thread ~run_id:run ~acceptance:interactive () )
  ; ( "run_started on the default thread (/ag-ui/events prime)",
      events_run_started ~timestamp ~thread_id:default_thread_id ~run_id:"session-1" () )
  ; ( "run_finished",
      run_finished ~timestamp ~thread_id:thread ~run_id:run ~outcome:Run_succeeded () )
  ; ( "run_finished cancelled",
      run_finished ~timestamp ~thread_id:thread ~run_id:run ~outcome:Run_cancelled () )
  ; ( "run_finished at a whole-second timestamp",
      run_finished ~timestamp:13.0 ~thread_id:thread ~run_id:run ~outcome:Run_succeeded () )
  ; ( "run_error with code",
      run_error ~timestamp ~message:"The operation could not complete." ~code:"Turn_exception" () )
  ; ( "run_error without code", run_error ~timestamp ~message:"provider refused" () )
  ; ( "text_message_start",
      text_message_start ~timestamp ~thread_id:thread ~run_id:run ~message_id
        ~role:Assistant () )
  ; ( "text_message_content, response observed",
      text_message_content ~timestamp ~thread_id:thread ~run_id:run ~message_id
        ~text_response:(Observed_response response) ~delta:"Hello" () )
  ; ( "text_message_content, scope only",
      text_message_content ~timestamp ~thread_id:thread ~run_id:run ~message_id
        ~text_response:(Unobserved_scope (Some 7)) ~delta:"Hello" () )
  ; ( "text_message_content, server text",
      text_message_content ~timestamp ~thread_id:thread ~run_id:run
        ~message_id:server_message_id ~delta:"" () )
  ; ( "text_message_end",
      text_message_end ~timestamp ~thread_id:thread ~run_id:run ~message_id () )
  ; ( "reasoning_start", reasoning_start ~timestamp ~thread_id:thread thinking )
  ; ( "reasoning_message_start", reasoning_message_start ~timestamp ~thread_id:thread thinking )
  ; ( "reasoning_message_content",
      reasoning_message_content ~timestamp ~thread_id:thread ~delta:"Weighing it" thinking )
  ; ( "reasoning_message_end", reasoning_message_end ~timestamp ~thread_id:thread thinking )
  ; ( "reasoning_end", reasoning_end ~timestamp ~thread_id:thread thinking )
  ; ( "tool_call_start",
      tool_call_start ~timestamp ~thread_id:thread ~tool_call_name:"shell" call )
  ; ( "tool_call_start without provider ids",
      tool_call_start ~timestamp ~thread_id:thread ~tool_call_name:"shell" bare_call )
  ; ( "tool_call_args delta",
      tool_call_args ~timestamp ~thread_id:thread call ~delta:"{\"cmd\":" )
  ; ( "custom KEEPER_TOOL_CALL_ARGS_REPLACED",
      tool_call_args_replaced ~timestamp ~thread_id:thread call ~snapshot:"{\"cmd\":\"ls\"}" )
  ; ( "tool_call_end",
      tool_call_end ~timestamp ~thread_id:thread call )
  ; ( "messages_snapshot with each message kind",
      messages_snapshot ~timestamp
        [ User_message { id = "msg-1795821563000000-1"; content = "Hello" }
        ; Assistant_tool_call
            { id = "msg-1795821563000000-2"
            ; tool_call_id = "msg-1795821563000000-2"
            ; name = "shell"
            ; arguments = "{\"cmd\":\"ls\"}"
            }
        ; Assistant_message { id = "msg-1795821563000000-3"; content = "Done." }
        ; System_message { id = "msg-1795821563000000-4"; content = "Keeper resumed." }
        ; User_message { id = "agui-3980faf1614c11842a40c24a35c9f1ca"; content = "Next" }
        ] )
  ; ( "messages_snapshot empty", messages_snapshot ~timestamp [] )
  ]

(* JSON values with object keys compared as a set. *)
let rec normalize : Yojson.Safe.t -> Yojson.Safe.t = function
  | `Assoc fields ->
    `Assoc
      (List.sort (fun (a, _) (b, _) -> String.compare a b)
         (List.map (fun (key, value) -> key, normalize value) fields))
  | `List items -> `List (List.map normalize items)
  | other -> other
