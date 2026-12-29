(** Multi-vendor Event_bus taxonomy invariants.

    Every provider AGENT_CORE supports — Anthropic, Openai (+ compatibles),
    Gemini, Glm, Openrouter, llama.cpp, Ollama, vLLM, LM Studio, etc. —
    produces the same native Event_bus payload variants when running
    through AGENT_CORE.  This test encodes the taxonomy invariants so any
    refactor that changes the public surface breaks the build here
    instead of silently diverging between providers.

    Invariants checked (see docs/EVENT-CATALOG.md Invariants I1-I6):

    - I1/I2: Producer event identity, correlation/run scope, and event time are
      present and preserved across every native variant.
    - The golden lifecycle transcript (AgentStarted -> TurnStarted ->
      ToolCalled -> ToolCompleted -> TurnCompleted -> AgentCompleted)
      round-trips through the bus without reordering or loss.

    This test does NOT require an LLM; it verifies taxonomy invariants
    directly. A live-mode companion test (not yet authored) would drive
    an actual provider end-to-end and assert the same golden transcript
    emerges. *)

open Alcotest
open Agent_core

(* Canonical Types values used for payload construction *)
let stub_api_response : Types.api_response =
  { id = "msg_test"
  ; model = "any-model"
  ; unreadable_tool_uses = []
  ; stop_reason = Types.EndTurn
  ; content = [ Llm_provider.Types.Text "done" ]
  ; usage = None
  ; telemetry = None
  }
;;

let stub_tool_result : Types.tool_result = Ok { Types.content = "ok"; content_blocks = None; _meta = None }

let invocation ?(tool_use_id = "tu-test") ?(turn = 0) ?(planned_index = 0) () =
  let schedule : Tool_contract.schedule =
    { planned_index
    ; batch_index = 0
    ; batch_size = 1
    ; execution_mode = Tool_contract.Serial
    }
  in
  Tool_contract.Invocation.create
    ~tool_use_id
    ~turn
    ~schedule
    ~completion:Tool_contract.Continue_after_success
;;

(* ── I1/I2: envelope preserved across variants ────────────────── *)

let test_envelope_preserved_across_variants () =
  Eio_main.run
  @@ fun _env ->
  let bus = Event_bus.create () in
  let config =
    Event_bus.subscription_config ~capacity:16 ~overflow:Event_bus.Drop_newest
    |> Result.get_ok
  in
  let sub = Event_bus.subscribe ~config bus in
  let corr = "mv-corr" in
  let run_id = "mv-run" in
  let mk p = Event_bus.mk_event ~correlation_id:corr ~run_id p in
  let variants : Event_bus.payload list =
    [ AgentStarted { agent_name = "alpha"; task_id = "t1" }
    ; TurnStarted { agent_name = "alpha"; turn = 0 }
    ; ToolCalled
        { invocation = invocation ()
        ; agent_name = "alpha"
        ; tool_name = "echo"
        ; input = `Null
        }
    ; ToolCompleted
        { invocation = invocation ()
        ; agent_name = "alpha"
        ; tool_name = "echo"
        ; output = stub_tool_result
        }
    ; TurnCompleted { agent_name = "alpha"; turn = 0 }
    ; ElicitationCompleted
        { agent_name = "alpha"; question = "?"; response = Hooks.Declined }
    ; ToolApprovalCompleted
        { agent_name = "alpha"
        ; invocation = invocation ()
        ; tool_name = "echo"
        ; approval = Hooks.Denied
        }
    ; AgentCompleted
        { agent_name = "alpha"
        ; task_id = "t1"
        ; response = stub_api_response
        ; elapsed = 1.0
        }
    ; Custom ("example.namespace.ok", `Null)
    ]
  in
  List.iter (fun p -> Event_bus.publish bus (mk p)) variants;
  let received = Event_bus.drain sub in
  check int "count" (List.length variants) (List.length received);
  let event_ids = List.map (fun (event : Event_bus.event) -> event.meta.event_id) received in
  check int "every occurrence has a distinct producer id"
    (List.length event_ids)
    (List.length (List.sort_uniq String.compare event_ids));
  List.iter
    (fun (e : Event_bus.event) ->
       check bool "event_id populated" true (String.length e.meta.event_id > 0);
       check string "correlation_id preserved" corr e.meta.correlation_id;
       check string "run_id preserved" run_id e.meta.run_id;
       check bool "event time populated" true (e.meta.event_time > 0.0);
       check bool "observation time populated" true (e.meta.observed_at > 0.0))
    received
;;

(* ── Agent-scoped filter resolves correctly ───────────────────── *)

let test_filter_agent_covers_new_variants () =
  Eio_main.run
  @@ fun _env ->
  let bus = Event_bus.create () in
  let config =
    Event_bus.subscription_config ~capacity:8 ~overflow:Event_bus.Drop_newest
    |> Result.get_ok
  in
  let sub = Event_bus.subscribe ~config ~filter:(Event_bus.filter_agent "alpha") bus in
  let mk p = Event_bus.mk_event p in
  Event_bus.publish
    bus
    (mk
       (AgentFailed
          { agent_name = "alpha"
          ; task_id = "t"
          ; error = Error.Config (Error.InvalidConfig { field = "f"; detail = "x" })
          ; elapsed = 0.0
          }));
  Event_bus.publish
    bus
    (mk
       (AgentFailed
          { agent_name = "beta"
          ; task_id = "t"
          ; error = Error.Config (Error.InvalidConfig { field = "f"; detail = "x" })
          ; elapsed = 0.0
          }));
  let received = Event_bus.drain sub in
  check int "alpha-scoped count" 1 (List.length received)
;;

(* ── Golden lifecycle transcript ───────────────────────────────── *)

let test_golden_lifecycle_transcript () =
  Eio_main.run
  @@ fun _env ->
  let bus = Event_bus.create () in
  let config =
    Event_bus.subscription_config ~capacity:8 ~overflow:Event_bus.Drop_newest
    |> Result.get_ok
  in
  let sub = Event_bus.subscribe ~config bus in
  let corr = "golden" in
  let run_id = "g1" in
  let mk p = Event_bus.mk_event ~correlation_id:corr ~run_id p in
  (* Any provider that runs an agent with one tool call should produce
     exactly this sequence on Event_bus. *)
  Event_bus.publish bus (mk (AgentStarted { agent_name = "a"; task_id = "t" }));
  Event_bus.publish bus (mk (TurnStarted { agent_name = "a"; turn = 0 }));
  Event_bus.publish
    bus
    (mk
       (ToolCalled
          { invocation = invocation ()
          ; agent_name = "a"
          ; tool_name = "echo"
          ; input = `Null
          }));
  Event_bus.publish
    bus
    (mk
       (ToolCompleted
          { invocation = invocation ()
          ; agent_name = "a"
          ; tool_name = "echo"
          ; output = stub_tool_result
          }));
  Event_bus.publish bus (mk (TurnCompleted { agent_name = "a"; turn = 0 }));
  Event_bus.publish
    bus
    (mk
       (AgentCompleted
          { agent_name = "a"
          ; task_id = "t"
          ; response = stub_api_response
          ; elapsed = 0.1
          }));
  let names =
    Event_bus.drain sub
    |> List.map (fun (e : Event_bus.event) -> Event_bus.payload_kind e.payload)
  in
  check
    (list string)
    "golden transcript"
    [ "agent_started"
    ; "turn_started"
    ; "tool_called"
    ; "tool_completed"
    ; "turn_completed"
    ; "agent_completed"
    ]
    names
;;

let () =
  run
    "Multivendor_events"
    [ ( "invariants"
      , [ test_case
            "envelope preserved across all variants"
            `Quick
            test_envelope_preserved_across_variants
        ; test_case
            "filter_agent scopes agent_failed"
            `Quick
            test_filter_agent_covers_new_variants
        ; test_case "golden lifecycle transcript" `Quick test_golden_lifecycle_transcript
        ] )
    ]
;;
