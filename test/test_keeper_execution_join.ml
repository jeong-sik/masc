(** Tests for the in-flight [invocation ↔ execution_id]
    join table ([Keeper_execution_join]) and the event bridge stamping
    that consumes it ([Keeper_event_bridge.native_event_to_json]). *)

open Alcotest
module Join = Masc.Keeper_execution_join
module Bridge = Masc.Keeper_event_bridge
module Error_json = Masc.Keeper_event_bridge_error_json

let member key json =
  match json with
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None

let payload_member key json =
  Option.bind (member "payload" json) (member key)

let string_of_field = function
  | Some (`String s) -> Some s
  | _ -> None

let int_of_field = function
  | Some (`Int value) -> Some value
  | _ -> None

let invocation
      ?(turn = 0)
      ?(planned_index = 0)
      ?(batch_index = 0)
      ?(batch_size = 1)
      ?(execution_mode = Agent_core.Tool_contract.Serial)
      tool_use_id
  =
  Agent_core.Tool_contract.Invocation.create
    ~tool_use_id
    ~turn
    ~completion:Agent_core.Tool_contract.Continue_after_success
    ~schedule:
      { planned_index
      ; batch_index
      ; batch_size
      ; execution_mode
      }

(* ── Join table semantics ─────────────────────────────── *)

let test_record_take_roundtrip () =
  Join.For_testing.clear ();
  let invocation = invocation "tu-1" in
  Join.record ~invocation ~execution_id:"exec-1-0001";
  check (option string) "take returns the pair" (Some "exec-1-0001")
    (Join.take ~invocation);
  check (option string) "take removes the entry" None
    (Join.take ~invocation);
  check int "table empty after take" 0 (Join.For_testing.size ())

let test_blank_tool_use_id_joins_by_invocation () =
  Join.For_testing.clear ();
  let invocation = invocation "" in
  Join.record ~invocation ~execution_id:"exec-1-0002";
  check (option string)
    "blank provider id still joins"
    (Some "exec-1-0002")
    (Join.take ~invocation)

let test_missing_entry_is_none () =
  Join.For_testing.clear ();
  let invocation = invocation "tu-unknown" in
  check (option string) "unknown id is None" None
    (Join.take ~invocation)

let test_distinct_occurrences_with_repeated_id_do_not_overwrite () =
  Join.For_testing.clear ();
  let first = invocation ~turn:1 ~planned_index:0 "tu-2" in
  let second = invocation ~turn:1 ~planned_index:1 "tu-2" in
  Join.record ~invocation:first ~execution_id:"exec-1-000a";
  Join.record ~invocation:second ~execution_id:"exec-1-000b";
  check (option string)
    "second occurrence"
    (Some "exec-1-000b")
    (Join.take ~invocation:second);
  check (option string)
    "first occurrence remains"
    (Some "exec-1-000a")
    (Join.take ~invocation:first)

let test_discard_removes_exact_invocation_only () =
  Join.For_testing.clear ();
  let discarded = invocation ~turn:3 ~planned_index:0 "tu-reused" in
  let retained = invocation ~turn:3 ~planned_index:0 "tu-reused" in
  Join.record ~invocation:discarded ~execution_id:"exec-discarded";
  Join.record ~invocation:retained ~execution_id:"exec-retained";
  Join.discard ~invocation:discarded;
  Join.discard ~invocation:discarded;
  check (option string) "discarded occurrence has no join" None
    (Join.take ~invocation:discarded);
  check (option string) "same provider id, different invocation remains"
    (Some "exec-retained")
    (Join.take ~invocation:retained);
  check int "table empty after retained join is consumed" 0
    (Join.For_testing.size ())

let test_abandoned_join_is_released_with_invocation () =
  Join.For_testing.clear ();
  let record_abandoned () =
    let abandoned = invocation ~turn:4 ~planned_index:2 "cancelled" in
    Join.record ~invocation:abandoned ~execution_id:"exec-abandoned"
  in
  record_abandoned ();
  Gc.full_major ();
  Gc.full_major ();
  check int "cancelled publication leaves no join entry" 0 (Join.For_testing.size ())

(* ── Bridge stamping ──────────────────────────────────── *)

let mk_event ?(event_id = "event-1") ?caused_by payload : Agent_core.Event_bus.event =
  let meta =
    Agent_core.Event_bus.mk_envelope
      ~event_id
      ~correlation_id:"corr-1"
      ~run_id:"run-1"
      ?caused_by
      ()
  in
  { meta = { meta with event_time = 1781200000.0; observed_at = 1781200000.5 }
  ; payload
  }

let test_tool_called_carries_tool_use_id () =
  Join.For_testing.clear ();
  let json =
    Bridge.native_event_to_json
      (mk_event
         (Agent_core.Event_bus.ToolCalled
            { invocation =
                invocation
                  ~batch_index:2
                  ~batch_size:3
                  ~execution_mode:Agent_core.Tool_contract.Concurrent
                  "tu-3"
            ; agent_name = "agent_core-r1"
            ; tool_name = "Read"
            ; input = `Null
            }))
    |> Option.get
  in
  check (option string) "payload tool_use_id" (Some "tu-3")
    (string_of_field (payload_member "tool_use_id" json));
  check (option int) "payload turn" (Some 0)
    (int_of_field (payload_member "turn" json));
  check (option int) "payload planned_index" (Some 0)
    (int_of_field (payload_member "planned_index" json));
  check (option int) "payload batch_index" (Some 2)
    (int_of_field (payload_member "batch_index" json));
  check (option int) "payload batch_size" (Some 3)
    (int_of_field (payload_member "batch_size" json));
  check (option string) "payload execution_mode" (Some "concurrent")
    (string_of_field (payload_member "execution_mode" json));
  check bool "tool_called has no execution_id (mint happens after publish)"
    true
    (payload_member "execution_id" json = None)

let test_tool_completed_stamps_execution_id () =
  Join.For_testing.clear ();
  (* The hook records the pair before AGENT_CORE publishes ToolCompleted. *)
  let invocation = invocation ~turn:1 ~planned_index:3 "tu-4" in
  Join.record ~invocation ~execution_id:"exec-2-0001";
  let json =
    Bridge.native_event_to_json
      (mk_event ~caused_by:"run-called-1"
         (Agent_core.Event_bus.ToolCompleted
            { invocation
            ; agent_name = "keeper-x-agent"
            ; tool_name = "Read"
            ; output = Ok { content = "ok"; content_blocks = None; _meta = None }
            }))
    |> Option.get
  in
  check (option string) "payload execution_id" (Some "exec-2-0001")
    (string_of_field (payload_member "execution_id" json));
  check (option string) "payload tool_use_id" (Some "tu-4")
    (string_of_field (payload_member "tool_use_id" json));
  check (option int) "payload exact turn" (Some 1)
    (int_of_field (payload_member "turn" json));
  check (option int) "payload exact planned_index" (Some 3)
    (int_of_field (payload_member "planned_index" json));
  check (option string) "envelope caused_by survives serialization"
    (Some "run-called-1")
    (string_of_field (member "caused_by" json));
  check int "entry consumed exactly once" 0 (Join.For_testing.size ())

let test_tool_completed_without_entry_omits_execution_id () =
  Join.For_testing.clear ();
  (* Worker/eval lanes never record a pair — absence by domain. *)
  let json =
    Bridge.native_event_to_json
      (mk_event
         (Agent_core.Event_bus.ToolCompleted
            { invocation = invocation ~turn:2 "tu-5"
            ; agent_name = "agent_core-worker"
            ; tool_name = "Execute"
            ; output = Ok { content = "ok"; content_blocks = None; _meta = None }
            }))
    |> Option.get
  in
  check bool "no execution_id field for non-keeper execution" true
    (payload_member "execution_id" json = None);
  check (option string) "tool_use_id still present" (Some "tu-5")
    (string_of_field (payload_member "tool_use_id" json))

let test_tool_approval_completed_preserves_exact_occurrence () =
  let json =
    Bridge.native_event_to_json
      (mk_event
         (Agent_core.Event_bus.ToolApprovalCompleted
            { invocation = invocation ~turn:4 ~planned_index:2 "tu-approved"
            ; agent_name = "keeper-approval"
            ; tool_name = "Execute"
            ; approval = Agent_core.Hooks.Approved
            }))
    |> Option.get
  in
  check (option string)
    "typed event kind"
    (Some "tool_approval_completed")
    (string_of_field (member "event_type" json));
  check (option string)
    "closed approval result"
    (Some "approved")
    (string_of_field (payload_member "approval" json));
  check (option string)
    "exact tool occurrence"
    (Some "tu-approved")
    (string_of_field (payload_member "tool_use_id" json));
  check (option int)
    "exact invocation turn"
    (Some 4)
    (int_of_field (payload_member "turn" json));
  check (option int)
    "exact invocation index"
    (Some 2)
    (int_of_field (payload_member "planned_index" json));
  check bool
    "approval event does not copy tool input"
    true
    (payload_member "input" json = None)

let test_empty_tool_use_id_omitted_from_payload () =
  Join.For_testing.clear ();
  let json =
    Bridge.native_event_to_json
      (mk_event
         (Agent_core.Event_bus.ToolCalled
            { invocation = invocation ""
            ; agent_name = "agent_core-r1"
            ; tool_name = "Read"
            ; input = `Null
            }))
    |> Option.get
  in
  check bool "empty provider id is omitted" true
    (payload_member "tool_use_id" json = None)

let test_non_terminal_agent_outcomes_keep_distinct_wire_types () =
  let yielded =
    Bridge.native_event_to_json
      (mk_event
         (Agent_core.Event_bus.AgentYielded
            { agent_name = "keeper-yield"
            ; task_id = "run-yield"
            ; turn = 4
            ; elapsed = 2.5
            }))
    |> Option.get
  in
  check
    (option string)
    "yield wire kind"
    (Some "agent_yielded")
    (string_of_field (member "event_type" yielded));
  check (option int) "yield turn" (Some 4) (int_of_field (payload_member "turn" yielded));
  let request : Agent_core.Error.input_required =
    { request_id = "request-1"
    ; participant_name = Some "operator"
    ; question = "Continue?"
    ; schema = Some (`Assoc [ "type", `String "boolean" ])
    ; timeout_s = Some 30.0
    ; created_at = 1781200000.0
    }
  in
  let input_required =
    Bridge.native_event_to_json
      (mk_event
         (Agent_core.Event_bus.AgentInputRequired
            { agent_name = "keeper-input"
            ; task_id = "run-input"
            ; request
            ; elapsed = 3.5
            }))
    |> Option.get
  in
  check
    (option string)
    "input-required wire kind"
    (Some "agent_input_required")
    (string_of_field (member "event_type" input_required));
  check
    (option string)
    "input request id"
    (Some "request-1")
    (string_of_field (payload_member "request_id" input_required));
  check
    (option string)
    "input question"
    (Some "Continue?")
    (string_of_field (payload_member "question" input_required));
  check
    (option string)
    "input participant"
    (Some "operator")
    (string_of_field (payload_member "participant_name" input_required));
  check
    bool
    "input schema"
    true
    (payload_member "schema" input_required
     = Some (`Assoc [ "type", `String "boolean" ]));
  check
    bool
    "input timeout"
    true
    (payload_member "timeout_s" input_required = Some (`Float 30.0))

let terminal_projection_string_field ~label key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some (`String value) -> value
     | Some value ->
       Alcotest.failf
         "%s field %s expected string, got %s"
         label
         key
         (Yojson.Safe.to_string value)
     | None -> Alcotest.failf "%s field %s missing" label key)
  | value ->
    Alcotest.failf
      "%s error_detail expected object, got %s"
      label
      (Yojson.Safe.to_string value)
;;

let check_terminal_projection
      ~label
      ~secret
      ~expected_variant
      ~expected_tool_use_id
      error
  =
  let projection = Error_json.agent_failed_error_projection error in
  let full_projection =
    String.concat "\n"
      [ projection.error
      ; projection.error_domain
      ; projection.error_code
      ; Yojson.Safe.to_string projection.error_detail
      ]
  in
  Alcotest.(check string) (label ^ " summary") expected_variant projection.error;
  Alcotest.(check string) (label ^ " domain") "agent" projection.error_domain;
  Alcotest.(check bool)
    (label ^ " top-level summary hides raw detail")
    false
    (String_util.contains_substring_ci projection.error secret);
  Alcotest.(check bool)
    (label ^ " full fields hide raw detail")
    false
    (String_util.contains_substring_ci full_projection secret);
  Alcotest.(check string)
    (label ^ " typed variant")
    expected_variant
    (terminal_projection_string_field
       ~label
       "variant"
       projection.error_detail);
  Alcotest.(check string)
    (label ^ " safe tool use id")
    expected_tool_use_id
    (terminal_projection_string_field
       ~label
       "tool_use_id"
       projection.error_detail);
  Alcotest.(check string)
    (label ^ " detail digest")
    Agent_core_sha256.(digest_string secret |> to_hex)
    (terminal_projection_string_field
       ~label
       "detail_digest"
       projection.error_detail)
;;

let test_terminal_agent_failure_projection_redacts_detail () =
  let effect_secret = "terminal-effect-secret-7fe8c90d" in
  let agent_error =
    Agent_core.Error.TerminalToolEffectFailed
      { tool_use_id = "tool-terminal-safe"
      ; effect_disposition = Agent_core.Error.proven_post_terminal_effect
      ; detail = effect_secret
      }
  in
  check_terminal_projection
    ~label:"terminal effect"
    ~secret:effect_secret
    ~expected_variant:"terminal_tool_effect_failed"
    ~expected_tool_use_id:"tool-terminal-safe"
    (Agent_core.Error.Agent agent_error);
  let run_error =
    Masc.Keeper_agent_run.terminal_effect_failure_error
      (Agent_core.Error.Agent agent_error)
      (Masc.Keeper_tools_agent_core.Terminal_effect_failed
         { failure_class = Tool_result.Policy_rejection
         ; effect_disposition = Tool_result.Proven_post_effect
         ; detail =
             Keeper_terminal_effect_detail.Tool_failed
               { internal_tool_name = "keeper_surface_post"; message = effect_secret }
         })
  in
  check_terminal_projection
    ~label:"carried terminal effect"
    ~secret:effect_secret
    ~expected_variant:"terminal_tool_effect_failed"
    ~expected_tool_use_id:"tool-terminal-safe"
    run_error;
  check string "carried terminal reason retains call and disposition"
    "terminal_effect_failed:tool_use_id=tool-terminal-safe,effect_disposition=proven_post_effect"
    (Keeper_terminal_reason.code_of_core_error run_error);
  (match Keeper_internal_error.classify_masc_internal_error run_error with
   | Some
       (Keeper_internal_error.Terminal_effect_failed
          { failure_class = Tool_result.Policy_rejection
          ; effect_disposition = Tool_result.Proven_post_effect
          ; detail = Keeper_terminal_effect_detail.Tool_failed { message; _ }
          }) -> check string "carried typed detail" effect_secret message
   | Some other ->
     failf "carried error became %s"
       (Keeper_internal_error.kind_of_masc_internal_error other)
   | None -> fail "carried error lost its typed terminal failure");
  let durability_secret = "terminal-durability-secret-2cc19a31" in
  check_terminal_projection
    ~label:"terminal durability"
    ~secret:durability_secret
    ~expected_variant:"terminal_tool_durability_failed"
    ~expected_tool_use_id:"tool-durable-safe"
    (Agent_core.Error.Agent
       (Agent_core.Error.TerminalToolDurabilityFailed
          { invocation =
              invocation ~turn:9 ~planned_index:4 "tool-durable-safe"
          ; effect_disposition = Agent_core.Error.unknown_terminal_effect
          ; detail = durability_secret
          }))
;;

(* #38608: a cancelled run is written as its own row. Before, the bridge
   only ever saw [AgentFailed (Internal "Unhandled exception: Cancelled: ...")]
   for it, and the row read as an agent-core internal error. *)
let test_cancelled_run_keeps_its_own_wire_type () =
  let cancelled =
    Bridge.native_event_to_json
      (mk_event
         ~event_id:"event-agent-cancelled-1"
         (Agent_core.Event_bus.AgentCancelled
            { agent_name = "keeper-cancel"
            ; task_id = "run-cancel"
            ; reason = Exit
            ; elapsed = 1.5
            }))
    |> Option.get
  in
  check (option string) "cancel wire kind" (Some "agent_cancelled")
    (string_of_field (member "event_type" cancelled));
  check (option string) "producer event identity" (Some "event-agent-cancelled-1")
    (string_of_field (member "event_id" cancelled));
  check (option string) "agent attribution" (Some "keeper-cancel")
    (string_of_field (member "agent_name" cancelled));
  check (option string) "reason is the rendered cancelling exception"
    (Some (Printexc.to_string Exit))
    (string_of_field (payload_member "reason" cancelled));
  check bool "no failure classification on the row" true
    (payload_member "error_code" cancelled = None)

let test_agent_failed_keeps_canonical_envelope_and_typed_error () =
  let agent_name = "agent_core-r1" in
  let task_id = "task-failed-1" in
  let elapsed_s = 4.25 in
  let caused_by = "run-agent-started-1" in
  let error =
    Agent_core.Error.Agent
      (Agent_core.Error.HookExecutionFailed
         { hook_name = "post_tool_use"
         ; stage = "execute"
         ; tool_name = Some "Execute"
         ; tool_use_id = Some "tool-1"
         ; detail = "hook failed"
         })
  in
  let projection = Error_json.agent_failed_error_projection error in
  check (option string)
    "hook failure variant"
    (Some "hook_execution_failed")
    (string_of_field (member "variant" projection.error_detail));
  let actual =
    Bridge.native_event_to_json
      (mk_event
         ~event_id:"event-agent-failed-1"
         ~caused_by
         (Agent_core.Event_bus.AgentFailed
            { agent_name; task_id; error; elapsed = elapsed_s }))
    |> Option.get
  in
  check (option string) "producer event identity" (Some "event-agent-failed-1")
    (string_of_field (member "event_id" actual));
  check (option string) "causation survives" (Some caused_by)
    (string_of_field (member "caused_by" actual));
  check (option string) "serialized error domain" (Some projection.error_domain)
    (string_of_field (payload_member "error_domain" actual));
  check bool "serialized typed detail" true
    (payload_member "error_detail" actual = Some projection.error_detail)

let test_publish_to_bridge_preserves_one_producer_identity () =
  Eio_main.run @@ fun _env ->
  let bus = Agent_core.Event_bus.create () in
  let config =
    Agent_core.Event_bus.subscription_config
      ~capacity:2
      ~overflow:Agent_core.Event_bus.Drop_oldest
    |> Result.get_ok
  in
  let subscription = Agent_core.Event_bus.subscribe ~config bus in
  let event =
    Agent_core.Event_bus.mk_event
      ~event_id:"event-publish-bridge-1"
      ~correlation_id:"corr-publish-bridge"
      ~run_id:"run-publish-bridge"
      (Agent_core.Event_bus.TurnStarted { agent_name = "keeper-a"; turn = 3 })
  in
  Agent_core.Event_bus.publish bus event;
  let delivered =
    match Agent_core.Event_bus.drain subscription with
    | [ delivered ] -> delivered
    | events -> failf "expected one delivered event, got %d" (List.length events)
  in
  let first = Bridge.native_event_to_json delivered |> Option.get in
  let retry = Bridge.native_event_to_json delivered |> Option.get in
  check (option string) "published identity reaches adapter"
    (Some "event-publish-bridge-1")
    (string_of_field (member "event_id" first));
  check string "re-serialization keeps exact occurrence identity"
    (Yojson.Safe.to_string first)
    (Yojson.Safe.to_string retry)

(* A turn's agent publishes on [Keeper_turn_scope.bus]. Each frame the
   bridge writes then names the keeper turn, whatever ordinal the agent
   session gave it: a session created without a checkpoint repeats
   ordinals, the keeper turn id does not. *)
let bridged_turn_started bus ~session_turn =
  let config =
    Agent_core.Event_bus.subscription_config ~capacity:4
      ~overflow:Agent_core.Event_bus.Drop_oldest
    |> Result.get_ok
  in
  let subscription = Agent_core.Event_bus.subscribe ~config bus in
  Agent_core.Event_bus.publish bus
    (Agent_core.Event_bus.mk_event
       (Agent_core.Event_bus.TurnStarted { agent_name = "keeper-a"; turn = session_turn }));
  match Agent_core.Event_bus.drain subscription with
  | [ delivered ] -> Bridge.native_event_to_json delivered |> Option.get
  | events -> failf "expected one delivered event, got %d" (List.length events)

let test_a_turn_frame_names_its_keeper_turn () =
  Eio_main.run @@ fun _env ->
  let bus = Agent_core.Event_bus.create () in
  let first = bridged_turn_started (Masc.Keeper_turn_scope.bus bus ~scope:(Masc.Keeper_turn_scope.create ~keeper_turn_id:41 ~keeper_name:"keeper-a")) ~session_turn:0 in
  let second = bridged_turn_started (Masc.Keeper_turn_scope.bus bus ~scope:(Masc.Keeper_turn_scope.create ~keeper_turn_id:42 ~keeper_name:"keeper-a")) ~session_turn:0 in
  check (option int) "same ordinal, first keeper turn" (Some 41)
    (int_of_field (member "keeper_turn_id" first));
  check (option int) "same ordinal, next keeper turn" (Some 42)
    (int_of_field (member "keeper_turn_id" second))

let test_native_log_preserves_producer_attribution () =
  Eio_main.run @@ fun _env ->
  Log.set_level Log.Info;
  let base_bus = Agent_core.Event_bus.create () in
  let observe ~bus ~expected_turn =
    let config = Agent_core.Event_bus.subscription_config ~capacity:4
      ~overflow:Agent_core.Event_bus.Drop_oldest |> Result.get_ok in
    let subscription = Agent_core.Event_bus.subscribe ~config bus in
    Agent_core.Event_bus.publish bus
      (Agent_core.Event_bus.mk_event
         (Agent_core.Event_bus.AgentStarted
            { agent_name = "keeper-log-attribution"; task_id = "run-attribution" }));
    let event = match Agent_core.Event_bus.drain subscription with
      | [ event ] -> event
      | _ -> fail "expected one producer event" in
    Agent_core.Event_bus.unsubscribe bus subscription;
    let json = Bridge.native_event_to_json event |> Option.get in
    let since_seq = (Log.Ring.bounds ()).total - 1 in
    Bridge.For_testing.emit_native_event_log event json;
    let row = match Log.Ring.recent ~since_seq ~module_filter:"agent_core:event" () with
      | [ row ] -> Log.Ring.entry_to_json row
      | _ -> fail "expected one native event log" in
    check (option string) "payload agent reaches the common log identity"
      (Some "keeper-log-attribution") (string_of_field (member "keeper_name" row));
    check (option int) "only the producer Keeper scope supplies the turn"
      expected_turn (int_of_field (member "turn_id" row));
    check bool "canonical event evidence is retained" true
      (member "details" row = Some json)
  in
  observe
    ~bus:(Masc.Keeper_turn_scope.bus base_bus
      ~scope:(Masc.Keeper_turn_scope.create ~keeper_turn_id:41 ~keeper_name:"keeper-a"))
    ~expected_turn:(Some 41);
  observe ~bus:base_bus ~expected_turn:None
;;

(* A native turn names its agent [agent_core-<runtime>]. The bridge takes the
   Keeper from the event's caller scope, never from that name (RFC
   keeper-events-reach-their-readers D1). *)
let scoped_tool_called bus =
  let config =
    Agent_core.Event_bus.subscription_config ~capacity:4
      ~overflow:Agent_core.Event_bus.Drop_oldest
    |> Result.get_ok
  in
  let subscription = Agent_core.Event_bus.subscribe ~config bus in
  let invocation =
    Agent_core.Tool_contract.Invocation.create ~tool_use_id:"scoped-call" ~turn:1
      ~schedule:{ Agent_core.Tool_contract.planned_index = 0; batch_index = 0;
        batch_size = 1; execution_mode = Agent_core.Tool_contract.Serial }
      ~completion:Agent_core.Tool_contract.Continue_after_success
  in
  Agent_core.Event_bus.publish bus
    (Agent_core.Event_bus.mk_event
       (Agent_core.Event_bus.ToolCalled
          { invocation; agent_name = "agent_core-x"; tool_name = "read_file"; input = `Assoc [] }));
  match Agent_core.Event_bus.drain subscription with
  | [ event ] -> event
  | events -> failf "expected one delivered event, got %d" (List.length events)

let test_a_scoped_event_is_about_its_scopes_keeper () =
  Eio_main.run @@ fun _env ->
  let base_bus = Agent_core.Event_bus.create () in
  let topic bus = Bridge.For_testing.relay_about (scoped_tool_called bus) in
  let owner = Masc.Keeper_event_topic.of_keeper_name "kp-scope-owner" in
  let turn_bus =
    Masc.Keeper_turn_scope.bus base_bus
      ~scope:(Masc.Keeper_turn_scope.create ~keeper_turn_id:7 ~keeper_name:"kp-scope-owner")
  in
  check bool "a turn's tool call is about the turn's Keeper" true (topic turn_bus = owner);
  check bool "not about the agent name the runtime gave it" true
    (topic turn_bus <> Masc.Keeper_event_topic.of_keeper_name "agent_core-x");
  (match owner with
   | Some (Masc.Sse.About.Keeper keeper) ->
     check bool "an event a Keeper caused outside a turn is about that Keeper" true
       (topic
          (Agent_core.Event_bus.with_caller_scope base_bus
             (Masc.Keeper_turn_scope.actor_scope keeper))
        = owner)
   | Some (Masc.Sse.About.Workspace | Masc.Sse.About.Operators) | None ->
     fail "kp-scope-owner is an engine name");
  check bool "a turn whose Keeper name is not an engine name is not sent" true
    (Option.is_none
       (topic
          (Masc.Keeper_turn_scope.bus base_bus
             ~scope:(Masc.Keeper_turn_scope.create ~keeper_turn_id:8
                       ~keeper_name:"not an engine name"))));
  let foreign =
    match Agent_core.Caller_scope.of_string "foreign" with
    | Ok scope -> scope
    | Error error -> fail error
  in
  check bool "a scope masc never makes names no reader and is not sent" true
    (Option.is_none (topic (Agent_core.Event_bus.with_caller_scope base_bus foreign)))
;;

let test_keeper_scope_rejects_ambiguous_identity () =
  List.iter (fun encoded ->
    let caller_scope = match Agent_core.Caller_scope.of_string encoded with
      | Ok value -> value | Error error -> fail error in
    check bool "malformed scope is not a display-counter fallback" true
      (Result.is_error (Masc.Keeper_turn_scope.keeper_turn_id caller_scope)))
    [ "41"; "foreign";
      {|{"execution_id":"","keeper_turn_id":41}|};
      {|{"execution_id":"x","keeper_turn_id":41,"extra":0}|};
      {|{"execution_id":"x","keeper_turn_id":41,"keeper_turn_id":42}|} ]
;;

let test_a_frame_off_a_turn_names_no_keeper_turn () =
  Eio_main.run @@ fun _env ->
  let json = bridged_turn_started (Agent_core.Event_bus.create ()) ~session_turn:0 in
  check bool "keeper_turn_id is null" true
    (match member "keeper_turn_id" json with
     | Some `Null -> true
     | Some _ | None -> false)

(* The row's key set does not depend on what the scope says. A scope masc
   never makes -- one that is not a keeper turn -- is an invariant break the
   bridge logs; the row still carries [keeper_turn_id] and nothing else. *)
let test_a_scope_that_is_not_a_keeper_turn_writes_null_and_no_extra_key () =
  Eio_main.run @@ fun _env ->
  let scope = Agent_core.Caller_scope.of_string "fusion-run-7" |> Result.get_ok in
  let json =
    bridged_turn_started
      (Agent_core.Event_bus.with_caller_scope (Agent_core.Event_bus.create ()) scope)
      ~session_turn:0
  in
  check bool "keeper_turn_id is null" true
    (match member "keeper_turn_id" json with
     | Some `Null -> true
     | Some _ | None -> false);
  check bool "no caller_scope key" true (Option.is_none (member "caller_scope" json))

let test_authorization_errors_have_typed_projection () =
  let check_projection label expected_domain error =
    let projection = Error_json.agent_failed_error_projection error in
    check string (label ^ " domain") expected_domain projection.error_domain;
    check bool (label ^ " non-retryable") false projection.error_retryable;
    check (option string)
      (label ^ " variant")
      (Some "authorization_error")
      (string_of_field (member "variant" projection.error_detail))
  in
  check_projection
    "API authorization"
    "api"
    (Agent_core.Error.Api
       (Agent_core.Retry.AuthorizationError { message = "permission refused" }));
  check_projection
    "provider authorization"
    "provider"
    (Agent_core.Error.Provider
       (Llm_provider.Error.AuthorizationError
          { provider = "provider"; detail = "permission refused" }))

let test_retry_after_projection () =
  List.iter
    (fun (hint, expected) ->
       let retry_after = Some hint in
       let projection =
         Error_json.agent_failed_error_projection
           (Agent_core.Error.Api
              (Agent_core.Retry.PaymentRequired { status = 402; retry_after; message = "limit" }))
       in
       check bool "only a valid retry delay is serialized" true
         (member "retry_after_s" projection.error_detail = Some expected))
    [ Float.nan, `Null; Float.infinity, `Null; -1., `Null; 0., `Float 0.; 60., `Float 60. ]

let test_provider_request_body_refusal_projection_preserves_status () =
  let projection =
    Error_json.agent_failed_error_projection
      (Agent_core.Error.Api
         (Agent_core.Retry.InvalidRequest
            { message = "payload too large"
            ; reason =
                Agent_core.Retry.Request_body_refused_by_provider { status = 413 }
            }))
  in
  check
    (option string)
    "typed variant"
    (Some "invalid_request")
    (string_of_field (member "variant" projection.error_detail));
  check
    (option string)
    "typed reason"
    (Some "request_body_refused_by_provider")
    (string_of_field (member "reason" projection.error_detail));
  check
    (option int)
    "provider refusal status"
    (Some 413)
    (int_of_field (member "status" projection.error_detail));
  check
    bool
    "unknown byte limit is not fabricated"
    true
    (Option.is_none (member "limit_bytes" projection.error_detail))

let test_input_capacity_projection_preserves_evidence () =
  let constraint_ =
    Llm_provider.Serving_constraint.make
      ~source_kind:Llm_provider.Serving_constraint.Probe
      ~source_ref:"probe://incident/2793"
      ~checked_at_unix_s:100
      ~confidence:Llm_provider.Serving_constraint.High
      ~expires_at_unix_s:200
      ~accepted_through:524298
      ~rejected_from:524299
      ()
    |> Result.get_ok
  in
  let projection =
    Error_json.agent_failed_error_projection
      (Agent_core.Error.Api
         (Agent_core.Retry.InputCapacity
            { message = "typed capacity"
            ; constraint_
            ; reason =
                Agent_core.Retry.Serving_constraint_rejected
                  (Llm_provider.Serving_constraint.Input_rejected
                     { input_tokens = 524299
                     ; accepted_through = 524298
                     ; rejected_from = 524299
                     })
            }))
  in
  check
    (option string)
    "typed variant"
    (Some "input_capacity")
    (string_of_field (member "variant" projection.error_detail));
  let constraint_json = member "constraint" projection.error_detail |> Option.get in
  check
    (option int)
    "accepted-through evidence"
    (Some 524298)
    (int_of_field (member "accepted_through" constraint_json));
  check
    (option string)
    "probe provenance"
    (Some "probe://incident/2793")
    (string_of_field (member "source_ref" constraint_json));
  let reason_json = member "reason" projection.error_detail |> Option.get in
  check
    (option string)
    "typed reason"
    (Some "input_rejected")
    (string_of_field (member "kind" reason_json))

(* [Retry.Timeout] carries a typed phase that separates a queue wait from a
   streaming stall. The arm bound only [message], so every timeout reached
   the wire indistinguishable from every other one. *)
let test_timeout_projection_preserves_phase () =
  let projection =
    Error_json.agent_failed_error_projection
      (Agent_core.Error.Api
         (Agent_core.Retry.Timeout
            { message = "per-provider timeout after 90.0s"
            ; phase = Some Llm_provider.Http_client.Queue
            }))
  in
  check
    (option string)
    "typed variant"
    (Some "timeout")
    (string_of_field (member "variant" projection.error_detail));
  check
    (option string)
    "typed phase"
    (Some
       (Llm_provider.Http_client.timeout_phase_to_label
          Llm_provider.Http_client.Queue))
    (string_of_field (member "timeout_phase" projection.error_detail))

(* An absent phase stays absent on the wire. Naming one would report a phase
   the provider never attributed. *)
let test_timeout_projection_without_phase_reports_null () =
  let projection =
    Error_json.agent_failed_error_projection
      (Agent_core.Error.Api
         (Agent_core.Retry.Timeout { message = "unattributed timeout"; phase = None }))
  in
  check
    (option string)
    "typed variant"
    (Some "timeout")
    (string_of_field (member "variant" projection.error_detail));
  check
    bool
    "phase is null, not a guess"
    true
    (match member "timeout_phase" projection.error_detail with
     | Some `Null -> true
     | Some _ | None -> false)

let test_structured_error_projection_omits_private_model_output () =
  let raw = "private-model-output-api-key-value" in
  let error = Agent_core.Error.structured_output_parse_error
      ~reason:Agent_core.Error.Invalid_json ~detail:raw ~raw in
  let projection = Error_json.agent_failed_error_projection error in
  check (option string) "structured error kind" (Some "structured_output_parse_error")
    (string_of_field (member "variant" projection.error_detail));
  check (option string) "safe structured failure class" (Some "invalid_json")
    (string_of_field (member "reason" projection.error_detail));
  check (option int) "original bytes remain observable" (Some (String.length raw))
    (int_of_field (member "raw_len" projection.error_detail));
  check bool "preview omitted" true (member "raw_preview" projection.error_detail = None);
  check bool "private parser detail omitted" true (member "detail" projection.error_detail = None);
  check bool "whole public projection omits model output" false
    (Agent_core_strings.contains_substring
       ~haystack:(Yojson.Safe.to_string projection.error_detail) ~needle:raw)

let test_structured_state_projection_preserves_closed_reason () =
  List.iter
    (fun state ->
       let error = Agent_core.Error.Serialization (StructuredOutputStateError state) in
       let projection = Error_json.agent_failed_error_projection error in
       (* [error_detail] is the canonical envelope (domain, code, retryable)
          followed by the variant's own fields; a state carries only its
          closed reason beyond that. *)
       let keys = match projection.error_detail with
         | `Assoc fields -> List.map fst fields
         | _ -> [] in
       check (list string) "state projection contains only the envelope, kind and closed reason"
         [ "domain"; "code"; "retryable"; "variant"; "reason" ] keys;
       check (option string) "state projection kind"
         (Some "structured_output_state_error")
         (string_of_field (member "variant" projection.error_detail));
       check (option string) "state projection closed reason"
         (Some (Agent_core.Error.structured_response_state_label state))
         (string_of_field (member "reason" projection.error_detail)))
    Agent_core.Error.
      [ Awaiting_tool_results
      ; Refused_response Policy_refusal
      ; Refused_response Content_filtered
      ; Truncated_response Token_limit
      ; Truncated_response Repetition_limit
      ; Truncated_response Context_limit
      ; Interrupted_response Paused_turn
      ; Interrupted_response Compacted_turn
      ; Interrupted_response Missing_tool_calls
      ; Interrupted_response Unknown_stop
      ]

let run_real_tool_bridge ~durable inspect =
  Join.For_testing.clear ();
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let module Core=Agent_core in
  let runtime=match Core.Agent.create_execution_runtime ~sw
      ~domain_mgr:(Eio.Stdenv.domain_mgr env) ~domain_count:1 with
    | Ok runtime->runtime |Error error->fail (Core.Error.to_string error) in
  let path=Filename.temp_file "masc-canonical-tool-join-" ".dir" in
  Sys.remove path;
  let dir=Eio.Path.(Eio.Stdenv.fs env / path) in
  Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
  Eio.Switch.on_release sw (fun ()->Eio.Path.rmtree ~missing_ok:true dir);
  let bus=Core.Event_bus.create () in
  let subscription=Core.Event_bus.subscribe
      ~config:(Result.get_ok (Core.Event_bus.subscription_config ~capacity:16 ~overflow:Drop_newest))
      ~filter:Core.Event_bus.filter_tools_only bus in
  let during_hook=ref [] and hook_invocation=ref None and effects=ref 0 and expected_id=ref None in
  let tool=Core.Tool.create ~name:"joined_tool" ~description:"real joined Tool effect" ~parameters:[]
      (fun _->incr effects;Ok {Core.Types.content="settled";content_blocks=None;_meta=None}) in
  let response content stop_reason : Core.Types.api_response =
    {id="join-response";model="test-model";content;unreadable_tool_uses = []; stop_reason;usage=None;telemetry=None} in
  let responses=ref
    [response [Llm_provider.Types.ToolUse {id="same-provider-id";name="joined_tool";input=`Assoc []}] Core.Types.StopToolUse;
     response [Llm_provider.Types.Text "done"] Core.Types.EndTurn] in
  let next ()=match !responses with response::rest->responses:=rest;Ok response
    | []->fail "unexpected joined provider retry" in
  let transport=Llm_provider.Llm_transport.custom
    {complete_sync=(fun _->{Llm_provider.Llm_transport.response=next ();latency_ms=None});
     complete_stream=(fun ?on_telemetry:_ ~on_event:_ _->next ())} in
  let provider=Llm_provider.Provider_config.make ~kind:OpenAI_compat ~provider_id:"test"
      ~base_url:"http://test.invalid" ~model_id:"test-model" ~request_path:"/v1/chat/completions" () in
  let hooks={Core.Hooks.empty with post_tool_use=Some (fun event->
    during_hook:=Core.Event_bus.drain subscription;
    Option.iter (fun invocation->
      hook_invocation:=Some invocation;
      let execution_id=Masc.Keeper_tool_call_log.invocation_execution_id ~invocation
          |> Ids.Execution_id.to_string in
      expected_id:=Some execution_id;
      Join.record ~invocation ~execution_id) (Core.Hooks.invocation_of_event event);
    Core.Hooks.Continue)} in
  let agent=Core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:(Eio.Stdenv.net env) ~tools:[tool]
      ~config:{(Core.Types.default_config ~model:"test-model") with name="real-joined"}
      ~options:{Core.Agent.default_options with transport=Some transport;provider_config=Some provider;
        event_bus=Some bus;hooks} () in
  let store=if durable then Some (Core.Agent.execution_store ~runtime ~dir ()) else None in
  (match Core.Agent.run ~sw ?execution_store:store agent "join the real effect" with
   | Ok _->() |Error error->fail (Core.Error.to_string error));
  check int "real Tool effect once" 1 !effects;
  let source=match !hook_invocation with Some source->source |None->fail "post hook did not observe invocation" in
  check (option string) "producer association exists before bridge consume" !expected_id
    (Join.peek ~invocation:source);
  let completed (event:Core.Event_bus.event)=match event.payload with
    | ToolCompleted _->true |ToolCalled _->false
    | AgentStarted _ | AgentCompleted _ | AgentYielded _ | AgentInputRequired _ | AgentFailed _ | AgentCancelled _
    | TurnStarted _ | TurnReady _ | TurnCompleted _
    | ElicitationCompleted _ | ToolApprovalCompleted _ | InferenceTelemetry _ | Custom _->false in
  let early=List.exists completed !during_hook in
  let delivered= !during_hook @ Core.Event_bus.drain subscription in
  match List.partition completed delivered with
  | [completion], [call] ->
    let project event = Bridge.native_event_to_json event |> Option.get in
    inspect !expected_id early (project call) (project completion)
  | _ -> fail "expected one call and one completion from the tool subscription"

let test_durable_completion_waits_for_product_observer () =
  run_real_tool_bridge ~durable:true (fun _expected early _call _completion->
    check bool "post-hook row commit precedes completion delivery" false early)
let test_durable_completion_keeps_product_occurrence_association () =
  run_real_tool_bridge ~durable:true (fun expected _early call completion ->
    let execution_id json = string_of_field (payload_member "execution_id" json) in
    let expected = Option.get expected in
    check (option string) "durable call cites the journal node"
      (Some expected) (execution_id call);
    check (option string) "durable completion cites the same journal node"
      (Some expected) (execution_id completion))
let test_transient_completion_keeps_product_occurrence_association () =
  run_real_tool_bridge ~durable:false (fun expected early call completion ->
    check bool "transient post-hook still precedes completion" false early;
    check (option string) "transient call lacks a journal node" None
      (string_of_field (payload_member "execution_id" call));
    check (option string) "transient bridge control" expected
      (string_of_field (payload_member "execution_id" completion)))

let () =
  run "keeper_execution_join"
    [ ( "join_table"
      , [ test_case "record/take roundtrip" `Quick test_record_take_roundtrip
        ; test_case "blank tool_use_id joins by invocation" `Quick
            test_blank_tool_use_id_joins_by_invocation
        ; test_case "missing entry is None" `Quick test_missing_entry_is_none
        ; test_case "repeated ids keep distinct occurrences" `Quick
            test_distinct_occurrences_with_repeated_id_do_not_overwrite
        ; test_case "discard removes only the exact invocation" `Quick
            test_discard_removes_exact_invocation_only
        ; test_case "cancelled invocation releases abandoned join" `Quick
            test_abandoned_join_is_released_with_invocation
        ] )
    ; ( "bridge_stamping"
      , [ test_case "structured failures omit private model evidence" `Quick
            test_structured_error_projection_omits_private_model_output
        ; test_case "structured states preserve closed public reason" `Quick
            test_structured_state_projection_preserves_closed_reason
        ; test_case "tool_called carries tool_use_id" `Quick
            test_tool_called_carries_tool_use_id
        ; test_case "tool_completed stamps execution_id" `Quick
            test_tool_completed_stamps_execution_id
        ; test_case "non-keeper completion omits execution_id" `Quick
            test_tool_completed_without_entry_omits_execution_id
        ; test_case "durable completion follows product observer" `Quick
            test_durable_completion_waits_for_product_observer
        ; test_case "durable completion retains product occurrence association" `Quick
            test_durable_completion_keeps_product_occurrence_association
        ; test_case "transient completion retains product occurrence association" `Quick
            test_transient_completion_keeps_product_occurrence_association
        ; test_case "tool approval preserves exact occurrence" `Quick
            test_tool_approval_completed_preserves_exact_occurrence
        ; test_case "empty tool_use_id omitted" `Quick
            test_empty_tool_use_id_omitted_from_payload
        ; test_case "non-terminal outcomes keep distinct wire types" `Quick
            test_non_terminal_agent_outcomes_keep_distinct_wire_types
        ; test_case "a cancelled run keeps its own wire type" `Quick
            test_cancelled_run_keeps_its_own_wire_type
        ; test_case "agent_failed keeps canonical envelope" `Quick
            test_agent_failed_keeps_canonical_envelope_and_typed_error
        ; test_case "publish to bridge preserves producer identity" `Quick
            test_publish_to_bridge_preserves_one_producer_identity
        ; test_case "a turn frame names its keeper turn" `Quick
            test_a_turn_frame_names_its_keeper_turn
        ; test_case "native log preserves producer agent and Keeper turn" `Quick
            test_native_log_preserves_producer_attribution
        ; test_case "keeper scope rejects ambiguous identity" `Quick
            test_keeper_scope_rejects_ambiguous_identity
        ; test_case "a scoped event is about its scope's Keeper" `Quick
            test_a_scoped_event_is_about_its_scopes_keeper
        ; test_case "a frame off a turn names no keeper turn" `Quick
            test_a_frame_off_a_turn_names_no_keeper_turn
        ; test_case "a scope that is not a keeper turn writes null and no extra key" `Quick
            test_a_scope_that_is_not_a_keeper_turn_writes_null_and_no_extra_key
        ; test_case "terminal agent failures redact raw detail" `Quick
            test_terminal_agent_failure_projection_redacts_detail
        ; test_case "authorization errors have typed projection" `Quick
            test_authorization_errors_have_typed_projection
        ; test_case "retry delay is finite and non-negative" `Quick test_retry_after_projection
        ; test_case "provider request body refusal preserves status" `Quick
            test_provider_request_body_refusal_projection_preserves_status
        ; test_case "input capacity preserves typed evidence" `Quick
            test_input_capacity_projection_preserves_evidence
        ; test_case "timeout preserves typed phase" `Quick
            test_timeout_projection_preserves_phase
        ; test_case "unattributed timeout reports null phase" `Quick
            test_timeout_projection_without_phase_reports_null
        ] )
    ]
