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
    in [Tool_result.result option] for the shared dispatch boundary. *)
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

let surface_label_of_law : Tool_dispatch_laws.tool_surface -> string = function
  | Tool_dispatch_laws.Surface_mcp -> "mcp"
  | Tool_dispatch_laws.Surface_keeper -> "keeper"
  | Tool_dispatch_laws.Surface_internal -> "internal"
;;

let decision_of_pre_hook_action = function
  | Pass -> Tool_dispatch_laws.Hook_pass
  | Proceed new_args -> Tool_dispatch_laws.Hook_proceed new_args
  | Reject result -> Tool_dispatch_laws.Hook_reject result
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

(* A hook may register another observer while preparing arguments.
   Only the snapshot that began this dispatch can observe its result. *)
let run_dispatch ?span_wrapper ?force_new_trace_id ~name ~surface decide =
  let hooks = Atomic.get hook_snapshot in
  let wrap = Option.value span_wrapper ~default:hooks.span_wrapper in
  let result, _ =
    wrap ?force_new_trace_id ~tool_name:name ~surface:(surface_label_of_law surface)
      (fun _trace ->
        let result, outcome = decide hooks.pre_hooks in
        let outcome = Dispatch_outcome.of_law outcome in
        (match Tool_dispatch_laws.observer_for_surface surface with
         | Dispatch_here -> notify_dispatch_observers hooks.dispatch_observers outcome result
         | Keeper_bridge -> ());
        result, Dispatch_outcome.to_string outcome)
  in
  result
;;

let dispatch_with_handler ?force_new_trace_id ~name ~schema ~surface ~args handler =
  run_dispatch ?force_new_trace_id ~name ~surface (fun hooks ->
    let wrapped_handler =
      Option.map
        (fun h prepared ->
          let start_time = Tool_timing.start () in
          try h ~name ~args:prepared with
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | exn -> Tool_result.make_err_of_exn ~tool_name:name ~start_time exn)
        handler in
    Tool_dispatch_laws.execute_dispatch_core
      (eval_pre_hook ~schema ~name) hooks args wrapped_handler)
;;

let guarded_mcp_dispatch ~route ~args ~span_wrapper ~before_arguments ~handler =
  let declaration, (token : Tool_token.t) = route in
  let name = token.name in
  let schema = Host_schema (Some declaration.input_schema) in
  run_dispatch ~span_wrapper ~force_new_trace_id:true ~name ~surface:Surface_mcp (fun hooks ->
    let start_time = Tool_timing.start () in
    let refusal = before_arguments declaration.tag ~name ~start_time in
    Tool_dispatch_laws.execute_selected refusal (eval_pre_hook ~schema ~name) hooks args
      (fun args -> handler declaration.tag ~start_time ~args))
;;

let guarded_dispatch ~(token : Tool_token.t) ~args () : Tool_result.result option =
  let name = token.name in
  let schema, handler = match declared name with
    | Some declaration -> Some declaration.input_schema, direct declaration.binding
    | None -> None, None in
  dispatch_with_handler ~name ~schema:(Host_schema schema) ~surface:Surface_internal
    ~args handler
;;

let guarded_keeper_dispatch ~route ~args ~tag_handler =
  let declaration, (token : Tool_token.t) = route in
  let name = token.name in
  let direct = direct declaration.binding in
  let handler = Tool_dispatch_laws.select_handler direct tag_handler in
  let start_time = Tool_timing.start () in
  match dispatch_with_handler ~force_new_trace_id:(Option.is_none direct)
          ~name ~schema:(Host_schema (Some (route_schema route))) ~surface:Surface_keeper ~args (Some handler) with
  | Some result -> result
  | None ->
    (* Both routes are total. A lost span result says nothing about
       whether the action happened and must never trigger another call. *)
    Tool_result.make_err ~tool_name:name ~start_time ~class_:Tool_result.Runtime_failure
      "Keeper dispatch did not retain its result"
;;

let guarded_external_dispatch ~name ~schema ~args ~handler () =
  let start_time = Tool_timing.start () in
  match dispatch_with_handler ~name ~schema:(External_schema schema) ~surface:Surface_mcp ~args
          (Some handler) with
  | Some result -> result
  | None ->
      (* An injected span wrapper must preserve a present result. Do not retry
         the external effect if a broken wrapper violated that contract. *)
      Tool_result.make_err ~tool_name:name ~start_time ~class_:Tool_result.Runtime_failure
        "External dispatch did not retain its result"
;;
