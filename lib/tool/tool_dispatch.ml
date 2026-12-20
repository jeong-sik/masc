(** Tool dispatch. A registered route captures its tag, input schema and
    direct implementation in one registry read. A separate immutable snapshot
    owns the composition of pre-hooks, observers and telemetry. *)

(** Registered handlers are total for their exact registry key. Missing
    handlers are represented by the registry lookup, not by a second optional
    result returned from a matched handler. *)
type handler = name:string -> args:Yojson.Safe.t -> Tool_result.result

module By_name = Set_util.StringMap

type module_tag = Tool_tag_types.module_tag =
  | Mod_plan | Mod_operator
  | Mod_local_runtime
  | Mod_run
  | Mod_agent | Mod_task | Mod_state
  | Mod_control | Mod_agent_timeline | Mod_schedule | Mod_code_query | Mod_misc
  | Mod_wiki | Mod_external
  | Mod_inline
  | Mod_keeper_task

type handler_binding = Registered of handler | Tag_dispatch

type declaration = {
  tag : module_tag;
  input_schema : Yojson.Safe.t;
  binding : handler_binding;
}

(* A handler alone is retained for explicit registration, but is never a
   routable tool. No route can exist without its input schema. *)
type entry = Handler_only of handler | Routed of declaration
type route = declaration * Tool_token.t
type registry = {
  entries : entry By_name.t;
  initialized : bool;
  handlers : int;
  routes : int;
}

let registry =
  Atomic.make { entries = By_name.empty; initialized = false; handlers = 0; routes = 0 }

let has_handler = function
  | Handler_only _ | Routed { binding = Registered _; _ } -> true
  | Routed { binding = Tag_dispatch; _ } -> false

let has_route = function Handler_only _ -> false | Routed _ -> true

(* One replacement owns both cardinalities. Readers never traverse the
   registry just to report its size. The function is pure on CAS retries. *)
let replace name update current =
  let previous = By_name.find_opt name current.entries in
  let next = update previous in
  let delta owns =
    Bool.to_int (owns next) - Bool.to_int (Option.fold ~none:false ~some:owns previous)
  in
  { current with
    entries = By_name.add name next current.entries;
    handlers = current.handlers + delta has_handler;
    routes = current.routes + delta has_route }

let publish ~(schema : Masc_domain.tool_schema) ~tag ~binding =
  let next = Routed { tag; input_schema = schema.input_schema; binding } in
  Atomic_util.update registry (replace schema.name (fun _ -> next))

let register ~tool_name ~(handler : handler) =
  Atomic_util.update registry (replace tool_name (function
    | Some (Routed declaration) -> Routed { declaration with binding = Registered handler }
    | Some (Handler_only _) | None -> Handler_only handler))

let install_schema ~tag current (schema : Masc_domain.tool_schema) =
  replace schema.name (fun previous ->
    let binding = match previous with
      | Some (Routed declaration) -> declaration.binding
      | Some (Handler_only handler) -> Registered handler
      | None -> Tag_dispatch
    in
    Routed { tag = tag previous; input_schema = schema.input_schema; binding })
    current

let register_module_tag ~schemas ~tag =
  Atomic_util.update registry (fun current ->
    List.fold_left (install_schema ~tag:(fun _ -> tag)) current schemas)

let refresh_schema ~schema ~default_tag =
  let tag = function
    | Some (Routed declaration) -> declaration.tag
    | Some (Handler_only _) | None -> default_tag in
  Atomic_util.update registry (fun current -> install_schema ~tag current schema)

let entry name = By_name.find_opt name (Atomic.get registry).entries

let declared name =
  match entry name with
  | Some (Routed declaration) -> Some declaration
  | Some (Handler_only _) | None -> None

let direct = function Registered handler -> Some handler | Tag_dispatch -> None

let lookup_tag name = Option.map (fun d -> d.tag) (declared name)
let lookup_schema name = Option.map (fun d -> d.input_schema) (declared name)
let resolve ~name = Tool_token.mint_map ~resolve:declared ~name
let mint_token ~name = resolve ~name |> Result.map snd
let route_tag ((declaration, _) : route) = declaration.tag
let route_schema ((declaration, _) : route) = declaration.input_schema

let is_registered name = Option.fold ~none:false ~some:has_handler (entry name)
let registered_count () = (Atomic.get registry).handlers
let tag_registry_count () = (Atomic.get registry).routes

let mark_tag_registry_initialized () =
  Atomic_util.update registry (fun current -> { current with initialized = true })

let is_tag_registry_initialized () = (Atomic.get registry).initialized

let all_registered_names () =
  By_name.fold (fun name value names -> match value with
    | Handler_only _ -> names
    | Routed _ -> name :: names) (Atomic.get registry).entries []
  |> List.rev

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

type schema_source =
  | Host_schema of Yojson.Safe.t option
  | External_schema of Yojson.Safe.t

type pre_hook =
  schema:schema_source -> name:string -> args:Yojson.Safe.t -> pre_hook_action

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
  let schema, handler = match entry name with
    | Some (Routed declaration) -> Some declaration.input_schema, direct declaration.binding
    | Some (Handler_only handler) -> None, Some handler
    | None -> None, None in
  dispatch_with_handler ~observation:`Here ~name ~schema:(Host_schema schema) ~surface:(surface_of_tool_name name)
    ~args handler
;;

let guarded_keeper_dispatch ~route ~args ~tag_handler =
  let declaration, (token : Tool_token.t) = route in
  let name = token.name in
  let direct = direct declaration.binding in
  let handler = Tool_dispatch_laws.select_handler direct tag_handler in
  let start_time = Tool_timing.start () in
  match dispatch_with_handler ~observation:`Keeper_bridge ~force_new_trace_id:(Option.is_none direct)
          ~name ~schema:(Host_schema (Some (route_schema route))) ~surface:"keeper" ~args (Some handler) with
  | Some result -> result
  | None ->
    (* Both routes are total. A lost span result says nothing about
       whether the action happened and must never trigger another call. *)
    Tool_result.make_err ~tool_name:name ~start_time ~class_:Tool_result.Runtime_failure
      "Keeper dispatch did not retain its result"
;;

let guarded_external_dispatch ~name ~schema ~args ~handler () =
  let start_time = Tool_timing.start () in
  match dispatch_with_handler ~observation:`Here ~name ~schema:(External_schema schema) ~surface:"mcp" ~args
          (Some handler) with
  | Some result -> result
  | None ->
      (* An injected span wrapper must preserve a present result. Do not retry
         the external effect if a broken wrapper violated that contract. *)
      Tool_result.make_err ~tool_name:name ~start_time ~class_:Tool_result.Runtime_failure
        "External dispatch did not retain its result"
;;
