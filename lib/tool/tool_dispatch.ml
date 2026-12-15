(** Central Tool Dispatch Registry.

    Production MCP tool names route through {!Tool_name} and the module-tag
    registry. Each process-wide authority is published as an immutable atomic
    snapshot: handlers, hook composition, and tag/schema routing. *)

(** Registered handlers are total for their exact registry key. Missing
    handlers are represented by the registry lookup, not by a second optional
    result returned from a matched handler. *)
type handler = name:string -> args:Yojson.Safe.t -> Tool_result.result

module By_name = Set_util.StringMap

(** Central handler registry — populated during server initialisation. *)
let handler_registry : handler By_name.t Atomic.t = Atomic.make By_name.empty

(** Register a single tool name → handler mapping. *)
let register ~tool_name ~(handler : handler) =
  Atomic_util.update handler_registry (fun current ->
    By_name.add tool_name handler current)

(** {2 Dispatch Hooks And Observers}

    Pre-hooks run before the handler; observers run after the typed outcome is
    known.
    Multiple hooks are supported — they execute in registration order.

    - Pre-hook returning [Reject result] short-circuits (handler is skipped).
      Use cases include permission checks and request logging.
    - Dispatch observers receive the final typed outcome for telemetry,
      metrics, and audit logging. *)

(** Pre-hook action: determines how dispatch proceeds after a hook runs. *)
type pre_hook_action =
  | Pass                            (** This hook has no opinion — continue *)
  | Proceed of Yojson.Safe.t       (** Replace args (e.g. type coercion) and continue *)
  | Reject of Tool_result.result   (** Short-circuit with error result *)

(** Pre-hook: receives tool name and args before handler runs. *)
type pre_hook =
  schema:Yojson.Safe.t option -> name:string -> args:Yojson.Safe.t -> pre_hook_action

(** Observer called after dispatch finalization.

    Receives the typed {!Dispatch_outcome.t} together with the
    handler-produced {!Tool_result.result} (when the [Handled] arm ran)
    once dispatch completes — for whichever arm fired
    ([Handled] / [No_handler]).

    The optional [Tool_result.result] is [Some _] only on the [Handled]
    arm; the [No_handler] arm receives [None] so observers can pattern-match
    on the typed outcome first and read [tool_name] / [success] /
    [duration_ms] from the result only when relevant.

    Returns [unit] because typed hooks are *observers* (metrics,
    spans, audit log) — they cannot mutate the dispatch outcome. *)
type dispatch_observer = Dispatch_outcome.t -> Tool_result.result option -> unit

(* Identity belongs to a registration, even when two callbacks are the same
   function. The token contains no worker-supplied data or captured handler. *)
type observer_id = unit ref

(** Dispatch span wrapper surface.

    The OTel/Otel_metric_store 4-tuple emission ([Tool_telemetry.with_span]) is
    {e injected} rather than referenced inline, so this library does not
    code-depend on [Tool_telemetry] / [Otel_spans] / [Otel_metric_store]. That keeps
    the Tool dispatch substrate (lib/tool/, [masc_tool_dispatch]) free of the
    telemetry stack — the compiler enforces "Tool is just Tool".

    The wrapper has the shape of [Tool_telemetry.with_span]: it receives a
    trace-id thunk and the dispatch body returning [(result, outcome_label)],
    and returns the same pair. The default is the identity wrapper (no span,
    no metric) so [guarded_dispatch] is correct even before the composition
    root registers the real telemetry — it just emits nothing.

    Registered once at server startup via [set_span_wrapper Tool_telemetry.with_span]
    (see [Server_bootstrap_maintenance.start_background_maintenance]). Monomorphic
    in [Tool_result.result option] because [guarded_dispatch] is the only caller. *)
type trace_id = string

type span_wrapper =
  ?force_new_trace_id:bool
  -> ?surface:string
  -> tool_name:string
  -> ((unit -> (trace_id * trace_id) option) -> Tool_result.result option * string)
  -> Tool_result.result option * string

let identity_span_wrapper : span_wrapper =
  fun ?force_new_trace_id:_ ?surface:_ ~tool_name:_ body -> body (fun () -> None)
;;

type hook_snapshot = {
  pre_hooks : pre_hook list;
  dispatch_observers : (observer_id * dispatch_observer) list;
  span_wrapper : span_wrapper;
}

let hook_snapshot =
  Atomic.make
    {
      pre_hooks = [];
      dispatch_observers = [];
      span_wrapper = identity_span_wrapper;
    }

let register_pre_hook (hook : pre_hook) =
  Atomic_util.update hook_snapshot (fun current ->
    { current with pre_hooks = current.pre_hooks @ [ hook ] })

let register_identified_observer (hook : dispatch_observer) =
  let id = ref () in
  Atomic_util.update hook_snapshot (fun current ->
    {
      current with
      dispatch_observers = current.dispatch_observers @ [ id, hook ];
    });
  id

let register_dispatch_observer hook =
  ignore (register_identified_observer hook)

let set_span_wrapper (span_wrapper : span_wrapper) =
  Atomic_util.update hook_snapshot (fun current ->
    { current with span_wrapper })

let clear_hooks () =
  Atomic.set
    hook_snapshot
    {
      pre_hooks = [];
      dispatch_observers = [];
      span_wrapper = identity_span_wrapper;
    }

let outcome_to_law : Dispatch_outcome.t -> Tool_dispatch_laws.dispatch_outcome = function
  | Dispatch_outcome.Handled -> Tool_dispatch_laws.Outcome_handled
  | Dispatch_outcome.No_handler -> Tool_dispatch_laws.Outcome_no_handler
;;

let outcome_of_law : Tool_dispatch_laws.dispatch_outcome -> Dispatch_outcome.t = function
  | Tool_dispatch_laws.Outcome_handled -> Dispatch_outcome.Handled
  | Tool_dispatch_laws.Outcome_no_handler -> Dispatch_outcome.No_handler
;;

let surface_label_of_law : Tool_dispatch_laws.tool_surface -> string = function
  | Tool_dispatch_laws.Surface_mcp -> "mcp"
  | Tool_dispatch_laws.Surface_keeper -> "keeper"
  | Tool_dispatch_laws.Surface_internal -> "internal"
;;

let law_of_surface_label_exn : string -> Tool_dispatch_laws.tool_surface = function
  | "mcp" -> Tool_dispatch_laws.Surface_mcp
  | "keeper" -> Tool_dispatch_laws.Surface_keeper
  | "internal" -> Tool_dispatch_laws.Surface_internal
  | other -> invalid_arg ("unknown tool surface label: " ^ other)
;;

let decision_of_pre_hook_action = function
  | Pass -> Tool_dispatch_laws.Hook_pass
  | Proceed new_args -> Tool_dispatch_laws.Hook_proceed new_args
  | Reject result -> Tool_dispatch_laws.Hook_reject result
;;

let pre_hook_action_of_decision = function
  | Tool_dispatch_laws.Hook_pass -> Pass
  | Tool_dispatch_laws.Hook_proceed new_args -> Proceed new_args
  | Tool_dispatch_laws.Hook_reject result -> Reject result
;;

let same_decision d1 d2 =
  match d1 with
  | Tool_dispatch_laws.Hook_pass ->
    (match d2 with
     | Tool_dispatch_laws.Hook_pass -> true
     | Tool_dispatch_laws.Hook_proceed _ | Tool_dispatch_laws.Hook_reject _ -> false)
  | Tool_dispatch_laws.Hook_proceed a1 ->
    (match d2 with
     | Tool_dispatch_laws.Hook_proceed a2 -> a1 == a2
     | Tool_dispatch_laws.Hook_pass | Tool_dispatch_laws.Hook_reject _ -> false)
  | Tool_dispatch_laws.Hook_reject r1 ->
    (match d2 with
     | Tool_dispatch_laws.Hook_reject r2 -> r1 == r2
     | Tool_dispatch_laws.Hook_pass | Tool_dispatch_laws.Hook_proceed _ -> false)
;;

let same_action a1 a2 =
  match a1 with
  | Pass ->
    (match a2 with
     | Pass -> true
     | Proceed _ | Reject _ -> false)
  | Proceed x1 ->
    (match a2 with
     | Proceed x2 -> x1 == x2
     | Pass | Reject _ -> false)
  | Reject r1 ->
    (match a2 with
     | Reject r2 -> r1 == r2
     | Pass | Proceed _ -> false)
;;

let () =
  assert (
    List.for_all
      (fun arm -> Dispatch_outcome.equal (outcome_of_law (outcome_to_law arm)) arm)
      Dispatch_outcome.all_arms);
  assert (
    List.for_all
      (fun law -> outcome_to_law (outcome_of_law law) = law)
      Tool_dispatch_laws.all_dispatch_outcomes);
  assert (
    List.for_all
      (fun s -> law_of_surface_label_exn (surface_label_of_law s) = s)
      Tool_dispatch_laws.all_tool_surfaces);
  assert (
    List.for_all
      (fun lbl -> surface_label_of_law (law_of_surface_label_exn lbl) = lbl)
      [ "mcp"; "keeper"; "internal" ]);
  let probe_arg = `String "probe" in
  let probe_err : Tool_result.result =
    Tool_result.Failed
      Tool_result.
        { effect_disposition = Proven_pre_effect
        ; class_ = Policy_rejection
        ; message = ""
        ; data_source = Message_as_data
        ; metadata = None
        ; tool_name = ""
        ; duration_ms = 0.0
        }
  in
  let sample_decisions =
    Tool_dispatch_laws.sample_pre_hook_decisions probe_arg probe_err
  in
  assert (
    List.for_all
      (fun d -> same_decision (decision_of_pre_hook_action (pre_hook_action_of_decision d)) d)
      sample_decisions);
  assert (
    List.for_all
      (fun a -> same_action (pre_hook_action_of_decision (decision_of_pre_hook_action a)) a)
      [ Pass; Proceed probe_arg; Reject probe_err ])
;;

let surface_of_tool_name name =
  let name = String.lowercase_ascii (String.trim name) in
  let has_masc_or_transport_prefix =
    String.starts_with ~prefix:"masc_" name
    || Tool_transport_prefix.has name
  in
  let has_keeper_prefix = String.starts_with ~prefix:"keeper_" name in
  surface_label_of_law
    (Tool_dispatch_laws.classify_tool_surface
       has_masc_or_transport_prefix
       has_keeper_prefix)
;;

let eval_pre_hook ~schema ~name hook current_args =
  decision_of_pre_hook_action (hook ~schema ~name ~args:current_args)

(** Run pre-hooks in order, threading coerced args through the chain.
    First [Reject] wins (short-circuit). [Proceed] replaces args for
    subsequent hooks and the final handler. *)
let run_pre_hook_chain hooks ~schema ~name ~args =
  Tool_dispatch_laws.run_pre_hook_chain
    (eval_pre_hook ~schema ~name)
    args
    hooks

let run_pre_hooks ~schema ~name ~args =
  run_pre_hook_chain (Atomic.get hook_snapshot).pre_hooks ~schema ~name ~args

(** Run observers in order against the typed dispatch outcome.
    Each hook is invoked for its side-effects; mutation of the
    outcome is not permitted (see [dispatch_observer] above).

    [result] is [Some r] only on the [Handled] arm; other arms
    pass [None] so observers can branch on the typed outcome first. *)
let notify_dispatch_observers ?already_observed_by observers
    (outcome : Dispatch_outcome.t)
    (result : Tool_result.result option) : unit =
  let seen =
    match outcome, result with
    | Dispatch_outcome.Handled, Some (Tool_result.Completed _) -> already_observed_by
    | Dispatch_outcome.No_handler, _
    | Dispatch_outcome.Handled, (None | Some (Tool_result.Deferred _ | Tool_result.Failed _)) ->
      None
  in
  List.iter
    (fun (id, hook) ->
       try
         match seen with
         | Some prior when prior == id -> ()
         | None | Some _ -> hook outcome result
       with
       | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn ->
         raise exn
       | exn ->
         Printf.eprintf
           "[tool_dispatch] dispatch observer raised: %s\n%!"
           (Printexc.to_string exn))
    observers

let run_dispatch_observers ?already_observed_by outcome result =
  notify_dispatch_observers ?already_observed_by
    (Atomic.get hook_snapshot).dispatch_observers
    outcome
    result

(** Single dispatch entry. The lifecycle is:

      1. injected span wrapper         (4-tuple emission; identity by default,
                                         [Tool_telemetry.with_span] at runtime)
      2. pre-hook chain                (reject / coerce-args)
      3. registry lookup + handler     (handler exception capture)
      4. observer fan-out here or at the outer Keeper bridge *)
let dispatch_with_handler ?force_new_trace_id ~observation ~name ~schema ~surface ~args handler =
  let hooks = Atomic.get hook_snapshot in
  let result, _outcome =
    (* Injected telemetry span wrapper (default identity). The composition
       root registers [Tool_telemetry.with_span] so this lib stays free of
       the Otel/Otel_metric_store stack. *)
    hooks.span_wrapper
      ?force_new_trace_id
      ~tool_name:name
      ~surface
      (fun _trace_id_thunk ->
      let wrapped_handler =
        Option.map
          (fun h coerced_args ->
            let start_time = Tool_timing.start () in
            try h ~name ~args:coerced_args
            with
            | Eio.Cancel.Cancelled _ as e -> raise e
            | exn -> Tool_result.make_err_of_exn ~tool_name:name ~start_time exn)
          handler
      in
      let r, law_outcome =
        Tool_dispatch_laws.execute_dispatch_core
          (eval_pre_hook ~schema ~name)
          hooks.pre_hooks
          args
          wrapped_handler
      in
      (* Finalization is done inline because [Tool_dispatch] cannot depend on
         [Tool_dispatch_emit] without creating a dependency cycle.  Observers
         receive the exact handler result and cannot mutate it. *)
      let typed_outcome = outcome_of_law law_outcome in
      (match observation with
       | `Here -> notify_dispatch_observers hooks.dispatch_observers typed_outcome r
       | `Keeper_bridge -> ());
      r, Dispatch_outcome.to_string typed_outcome)
  in
  result
;;

let guarded_dispatch ~(token : Tool_token.t) ~args () : Tool_result.result option =
  let name = token.name in
  let handler = By_name.find_opt name (Atomic.get handler_registry) in
  dispatch_with_handler ~observation:`Here ~name ~schema:None ~surface:(surface_of_tool_name name)
    ~args handler
;;

let guarded_keeper_dispatch ~(token : Tool_token.t) ~args ~tag_handler =
  let name = token.name in
  let direct = By_name.find_opt name (Atomic.get handler_registry) in
  let handler = Tool_dispatch_laws.select_handler direct tag_handler in
  let start_time = Tool_timing.start () in
  match dispatch_with_handler ~observation:`Keeper_bridge ~force_new_trace_id:(Option.is_none direct)
          ~name ~schema:None ~surface:"keeper" ~args (Some handler) with
  | Some result -> result
  | None ->
    (* Both routes are total. A lost span result says nothing about
       whether the action happened and must never trigger another call. *)
    Tool_result.make_err ~tool_name:name ~start_time ~class_:Tool_result.Runtime_failure
      "Keeper dispatch did not retain its result"
;;

let guarded_external_dispatch ~name ~schema ~args ~handler () =
  let start_time = Tool_timing.start () in
  match dispatch_with_handler ~observation:`Here ~name ~schema:(Some schema) ~surface:"mcp" ~args
          (Some handler) with
  | Some result -> result
  | None ->
      (* An injected span wrapper must preserve a present result. Do not retry
         the external effect if a broken wrapper violated that contract. *)
      Tool_result.make_err ~tool_name:name ~start_time ~class_:Tool_result.Runtime_failure
        "External dispatch did not retain its result"
;;

(** Number of registered tool names. *)
let registered_count () = By_name.cardinal (Atomic.get handler_registry)

(** Check whether a tool name is registered. *)
let is_registered name =
  By_name.mem name (Atomic.get handler_registry)

(** {2 Module Tag Dispatch}

    Known tool names map to module tags through a compile-time match or the
    tag registry. Handler registration does not authorize tool names. *)

(* [module_tag] is defined in the zero-dep leaf [Tool_tag_types] and
   re-exported here by type-equality, so external [Tool_dispatch.Mod_*] call
   sites and [tool_dispatch.mli] are unchanged. *)
type module_tag = Tool_tag_types.module_tag =
  | Mod_plan | Mod_operator
  | Mod_local_runtime
  | Mod_run
  | Mod_agent | Mod_task | Mod_state
  | Mod_control | Mod_agent_timeline | Mod_schedule | Mod_code_query | Mod_misc
  | Mod_wiki | Mod_external
  | Mod_inline
  | Mod_keeper_task

(** Schema registry — maps tool name → input_schema JSON.
    Populated alongside tag_registry during server initialization.
    Used by Tool_input_validation pre-hook to validate arguments
    before dispatch (C-4 precondition validation). *)

type routing_snapshot = {
  tags : module_tag By_name.t;
  schemas : Yojson.Safe.t By_name.t;
  initialized : bool;
}

let routing_snapshot =
  Atomic.make
    { tags = By_name.empty; schemas = By_name.empty; initialized = false }

let register_module_tag ~(schemas : Masc_domain.tool_schema list) ~tag =
  Atomic_util.update routing_snapshot (fun current ->
    let tags, schemas =
      List.fold_left
        (fun (tags, schemas) (schema : Masc_domain.tool_schema) ->
          ( By_name.add schema.name tag tags,
            By_name.add schema.name schema.input_schema schemas ))
        (current.tags, current.schemas)
        schemas
    in
    { current with tags; schemas })

let lookup_tag name =
  By_name.find_opt name (Atomic.get routing_snapshot).tags

let lookup_schema name =
  By_name.find_opt name (Atomic.get routing_snapshot).schemas

let tag_registry_count () =
  By_name.cardinal (Atomic.get routing_snapshot).tags

let mark_tag_registry_initialized () =
  Atomic_util.update routing_snapshot (fun current ->
    { current with initialized = true })

let is_tag_registry_initialized () =
  (Atomic.get routing_snapshot).initialized

(** Mint a [Tool_token.t] validated against the tag registry, returning the
    resolved [module_tag] and token from a single routing snapshot lookup. *)
let mint_token_with_tag ~name =
  let routing = Atomic.get routing_snapshot in
  Tool_token.mint_map ~resolve:(fun n -> By_name.find_opt n routing.tags) ~name

(** Mint a [Tool_token.t] validated against the tag registry.
    Handler-only registrations are executable only after a caller already
    holds a token minted through the canonical route registry. *)
let mint_token ~name =
  Result.map snd (mint_token_with_tag ~name)

(** Enumerate every tool name registered in the tag registry. Handler-only
    registrations have no tag entry, so they never appear here. *)
let all_registered_names () =
  By_name.bindings (Atomic.get routing_snapshot).tags
  |> List.map fst

let all_schema_names () =
  By_name.bindings (Atomic.get routing_snapshot).schemas
  |> List.map fst
