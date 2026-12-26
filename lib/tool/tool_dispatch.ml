(** Tool dispatch. A registered route captures its tag, input schema and
    direct implementation in one registry read. A separate immutable snapshot
    owns the composition of pre-hooks, observers and telemetry. *)

(** Registered handlers are total for their exact registry key. *)
type handler = name:string -> args:Yojson.Safe.t -> Tool_result.result

module By_name = Set_util.StringMap

type module_tag = Tool_tag_types.module_tag =
  | Mod_plan | Mod_operator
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

type route = { name : string; declaration : declaration }

(* Built-in names have stable slots. A replacement copies the vector of
   references and shares the immutable name index. Only a new name (test
   fixtures) needs a new index. Neither structure escapes a publication. *)
module Policies = struct
  type t = {
    slots : (string, int) Hashtbl.t;
    values : Tool_catalog_entries.metadata array;
  }

  let of_list declarations =
    let slots = Hashtbl.create (List.length declarations) in
    let values = Array.of_list declarations |> Array.mapi (fun index (name, metadata) ->
      Hashtbl.replace slots name index;
      metadata) in
    { slots; values }

  let find t name =
    match Hashtbl.find t.slots name with
    | slot -> Some t.values.(slot)
    | exception Not_found -> None

  let names t = Hashtbl.to_seq_keys t.slots |> List.of_seq |> List.sort String.compare

  let set t name metadata =
    match Hashtbl.find_opt t.slots name with
    | Some slot when t.values.(slot) = metadata -> t
    | Some slot ->
      let values = Array.copy t.values in
      values.(slot) <- metadata;
      { t with values }
    | None ->
      let slots = Hashtbl.copy t.slots in
      Hashtbl.add slots name (Array.length t.values);
      { slots; values = Array.append t.values [|metadata|] }
end

type registry = {
  entries : declaration By_name.t;
  policies : Policies.t;
  initialized : bool;
  handlers : int;
}

let registry =
  let policies = Policies.of_list Tool_catalog_entries.explicit_metadata in
  Atomic.make { entries = By_name.empty; policies; initialized = false; handlers = 0 }

let direct = function Registered handler -> Some handler | Tag_dispatch -> None
let has_handler declaration = Option.is_some (direct declaration.binding)

(* One replacement owns the count. Readers never traverse the registry just
   to report its size. The function is pure on CAS retries. *)
let replace name update current =
  let previous = By_name.find_opt name current.entries in
  let next = update previous in
  let held = Option.fold ~none:false ~some:has_handler previous in
  { current with
    entries = By_name.add name next current.entries;
    handlers = current.handlers + Bool.to_int (has_handler next) - Bool.to_int held }

let publish_route ~(schema : Masc_domain.tool_schema) ~tag ~binding =
  let next = { tag; input_schema = schema.input_schema; binding } in
  replace schema.name (fun _ -> next)

let publish ~schema ~tag ~binding =
  Atomic_util.update registry (publish_route ~schema ~tag ~binding)

module Snapshot = struct
  type t = registry
  let current () = Atomic.get registry
  let same (x : t) y = x == y
  let initialized snapshot = snapshot.initialized
  let metadata snapshot name = Policies.find snapshot.policies name
  let catalog_names snapshot = Policies.names snapshot.policies
  let handler_count snapshot = snapshot.handlers
  let declared snapshot name = By_name.find_opt name snapshot.entries
  let resolve snapshot ~name =
    match declared snapshot name with
    | Some declaration -> Ok { name; declaration }
    | None -> Error ("not in current tool set: " ^ name)
  let lookup_tag snapshot name = Option.map (fun d -> d.tag) (declared snapshot name)
  let registered_names snapshot =
    By_name.fold (fun name _ names -> name :: names) snapshot.entries [] |> List.rev
end

let with_policy name policy current =
  { current with policies = Policies.set current.policies name policy }

let publish_spec ~(schema : Masc_domain.tool_schema) ~tag ~binding ~policy =
  let replace_route = publish_route ~schema ~tag ~binding in
  let rec commit () =
    let current = Snapshot.current () in
    match Snapshot.metadata current schema.name with
    | None -> Error ("Tool_spec.register: tool " ^ schema.name ^ " has no catalog-owned metadata")
    | Some authority ->
      let selected : Tool_catalog_entries.metadata = policy authority in
      let approved = { selected with required_permission = authority.required_permission } in
      let next = replace_route current |> with_policy schema.name approved in
      if Atomic.compare_and_set registry current next then Ok () else commit ()
  in
  commit ()

module For_testing = struct
  let register_metadata name metadata = Atomic_util.update registry (with_policy name metadata)
end

let refresh_schema ~(schema : Masc_domain.tool_schema) ~default_tag =
  Atomic_util.update registry (replace schema.name (function
    | Some declaration -> { declaration with input_schema = schema.input_schema }
    | None -> { tag = default_tag; input_schema = schema.input_schema; binding = Tag_dispatch }))

let lookup_tag name = Snapshot.lookup_tag (Snapshot.current ()) name
let lookup_schema name =
  Option.map (fun d -> d.input_schema) (Snapshot.declared (Snapshot.current ()) name)
let resolve ~name = Snapshot.resolve (Snapshot.current ()) ~name
let route_tag route = route.declaration.tag

let mark_tag_registry_initialized () =
  Atomic_util.update registry (fun current -> { current with initialized = true })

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
  | Host_schema of Yojson.Safe.t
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
    no metric) so a dispatch is correct even before the composition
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
;;

let decision_of_pre_hook_action = function
  | Pass -> Tool_dispatch_laws.Hook_pass
  | Proceed new_args -> Tool_dispatch_laws.Hook_proceed new_args
  | Reject result -> Tool_dispatch_laws.Hook_reject result
;;

let eval_pre_hook ~schema ~name hook current_args =
  decision_of_pre_hook_action (hook ~schema ~name ~args:current_args)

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
    let run_handler prepared =
      let start_time = Tool_timing.start () in
      try handler ~name ~args:prepared with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn -> Tool_result.make_err_of_exn ~tool_name:name ~start_time exn in
    Tool_dispatch_laws.execute_dispatch_core
      (eval_pre_hook ~schema ~name) hooks args run_handler)
;;

let guarded_mcp_dispatch ~route:{ name; declaration } ~args ~span_wrapper ~before_arguments
    ~handler =
  let schema = Host_schema declaration.input_schema in
  run_dispatch ~span_wrapper ~force_new_trace_id:true ~name ~surface:Surface_mcp (fun hooks ->
    let start_time = Tool_timing.start () in
    let refusal = before_arguments declaration.tag ~name ~start_time in
    Tool_dispatch_laws.execute_selected refusal (eval_pre_hook ~schema ~name) hooks args
      (fun args -> handler declaration.tag ~start_time ~args))
;;

let guarded_keeper_dispatch ~route:{ name; declaration } ~args ~before_handler ~tag_handler =
  let direct = direct declaration.binding in
  let selected = Tool_dispatch_laws.select_handler direct tag_handler in
  let handler ~name ~args =
    match before_handler ~name with
    | Some refusal -> refusal
    | None -> selected ~name ~args in
  let start_time = Tool_timing.start () in
  match dispatch_with_handler ~force_new_trace_id:(Option.is_none direct)
          ~name ~schema:(Host_schema declaration.input_schema) ~surface:Surface_keeper ~args
          handler with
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
          handler with
  | Some result -> result
  | None ->
      (* An injected span wrapper must preserve a present result. Do not retry
         the external effect if a broken wrapper violated that contract. *)
      Tool_result.make_err ~tool_name:name ~start_time ~class_:Tool_result.Runtime_failure
        "External dispatch did not retain its result"
;;
