module Types = Agent_core.Types

type object_id = int64
type mode = Disabled | Identity_only | Timed
type completion = Returned | Returned_error | Raised | Cancelled
type site =
  | Bridge_plain_constructor | Bridge_execution_env_constructor
  | Sdk_prepare_json | Sdk_wire_json | Sdk_byte_count_lookup
  | Sdk_byte_count_encode | Sdk_byte_count_publication
  | Reserve_encode | Prefix_digest_encode | Prompt_metrics_encode | Provider_snapshot_encode
  | Final_attribution_bytes
  | Built_surface | Agent_core_surface | Request_surface
  | Worker_queue_and_await | Worker_work
type json_lookup = Existing_json | Created_json
type byte_lookup = Existing_byte_count | Missing_byte_count
type publication = Published_byte_count | Concurrent_byte_count_won
type cache_outcome =
  | Json_lookup of json_lookup
  | Byte_lookup of { json : json_lookup; count : byte_lookup }
  | Byte_publication of publication

type wake =
  { wake_id : object_id; keeper : string; trace_id : string; absolute_turn : int
  ; execution_scope : string option; cause : string option }
type attempt =
  { routing_run_id : string; lane_attempt_index : int; runtime_id : string }
type provider_turn = { candidate_id : object_id; ordinal : int }
type definition = { descriptor_id : object_id; addon_owner_id : object_id option }
type scope =
  { observer_id : object_id; wake : wake option; attempt : attempt option
  ; provider_turn : provider_turn option; definition : definition option
  ; parent_site : site option }
type measurement =
  { started_ns : int64; finished_ns : int64; elapsed_ns : int64
  ; entry_domain : int; exit_domain : int; allocated_bytes : float option }
type operation_kind = Measured | Constructor | Encoding
type payload =
  | Span_started of
      { span_id : object_id; operation_kind : operation_kind
      ; site : site; schema_id : object_id option }
  | Span_finished of
      { span_id : object_id; operation_kind : operation_kind
      ; site : site; schema_id : object_id option
      ; completion : completion; byte_count : int option
      ; measurement : measurement option }
  | Surface of { site : site; schema_ids : object_id option list }
  | Cache of { schema_id : object_id option; outcome : cache_outcome }
type event = { sequence : int; scope : scope; payload : payload }
type bookkeeping =
  { calls : int; elapsed_ns : int64; allocated_bytes : float }
type report =
  { report_observer_id : object_id; report_mode : mode
  ; clock_origin_ns : int64 option; failures : int; active_spans : int
  ; probe_calls : int; bookkeeping : bookkeeping; events : event list }
type t =
  { id : object_id; mode : mode; origin : int64 option
  ; mutex : Stdlib.Mutex.t; failures_count : int Atomic.t
  ; probes : int Atomic.t; mutable sequence : int; mutable active : int
  ; mutable work : bookkeeping; mutable events_rev : event list }
type binding = { owner : t; scope : scope }

let next_identity = ref 0L
let identity_mutex = Stdlib.Mutex.create ()
let allocate_identity () =
  Stdlib.Mutex.protect identity_mutex (fun () ->
    if !next_identity = Int64.max_int then None
    else (next_identity := Int64.succ !next_identity; Some !next_identity))
;;

let binding_key : binding Eio.Fiber.key = Eio.Fiber.create_key ()
(* Monotonic: an inherited or captured child may still own a binding after its
   parent's [within] returns. Disabled never flips this guard. *)
let ever_bound = Atomic.make false
let binding_opt () =
  (* This catch surrounds only the diagnostic key read, never product work. *)
  if not (Atomic.get ever_bound) then None
  else try Eio.Fiber.get binding_key with Effect.Unhandled _ -> None
;;
let empty_scope observer_id =
  { observer_id; wake = None; attempt = None; provider_turn = None
  ; definition = None; parent_site = None }
;;
let failed owner = Atomic.incr owner.failures_count
let diagnostic owner fallback operation =
  match operation () with
  | value -> value
  | exception error ->
    Llm_provider.Reserved_exn.reraise_if_reserved error;
    failed owner;
    fallback
;;
let domain_id () = (Domain.self () :> int)
let finite_nonnegative value =
  match classify_float value with
  | FP_normal | FP_subnormal | FP_zero -> value >= 0.
  | FP_infinite | FP_nan -> false
;;

let create ~mode =
  let id = match allocate_identity () with
    | Some id -> id
    | None -> invalid_arg "schema observation identity space exhausted" in
  let failures_count = Atomic.make 0 in
  let origin = match mode with
    | Disabled | Identity_only -> None
    | Timed ->
      (try Some (Mtime_clock.now_ns ()) with
       | Sys_error _ -> Atomic.incr failures_count; None) in
  { id; mode; origin; mutex = Stdlib.Mutex.create (); failures_count
  ; probes = Atomic.make 0; sequence = 0; active = 0
  ; work = { calls = 0; elapsed_ns = 0L; allocated_bytes = 0. }
  ; events_rev = [] }
;;

let within owner operation =
  match owner.mode with
  | Disabled ->
    (match binding_opt () with
     | None -> operation ()
     | Some _ -> Eio.Fiber.without_binding binding_key operation)
  | Identity_only | Timed ->
    Atomic.set ever_bound true;
    Eio.Fiber.with_binding binding_key
      { owner; scope = empty_scope owner.id } operation
;;
let enabled () = Option.is_some (binding_opt ())
let object_id_to_string = Int64.to_string

(* This estimate excludes its own final aggregate update and probe costs. The
   report exposes probe count and states these limits, rather than subtracting
   a calibration constant from product durations. *)
let bookkeeping owner fallback operation =
  match owner.mode with
  | Disabled -> fallback
  | Identity_only -> diagnostic owner fallback (fun () ->
      let value = operation () in
      Stdlib.Mutex.protect owner.mutex (fun () ->
        owner.work <- {owner.work with calls = owner.work.calls + 1});
      value)
  | Timed ->
    diagnostic owner fallback (fun () ->
      Atomic.incr owner.probes;
      let start_domain = domain_id () in
      let start_bytes = Gc.allocated_bytes () in
      let start_ns = Mtime_clock.now_ns () in
      let value = operation () in
      let finish_ns = Mtime_clock.now_ns () in
      let finish_bytes = Gc.allocated_bytes () in
      Atomic.incr owner.probes;
      let elapsed = Int64.sub finish_ns start_ns in
      let allocated = finish_bytes -. start_bytes in
      if elapsed >= 0L && start_domain = domain_id ()
         && finite_nonnegative allocated then
        Stdlib.Mutex.protect owner.mutex (fun () ->
          owner.work <-
            { calls = owner.work.calls + 1
            ; elapsed_ns = Int64.add owner.work.elapsed_ns elapsed
            ; allocated_bytes = owner.work.allocated_bytes +. allocated })
      else failed owner;
      value)
;;

let new_id owner =
  match allocate_identity () with
  | Some _ as id -> id
  | None -> failed owner; None
;;
let observer_work operation =
  match binding_opt () with
  | None -> None
  | Some {owner; _} -> bookkeeping owner None operation
;;
let fresh_object_id () =
  match binding_opt () with
  | None -> None
  | Some { owner; _ } -> bookkeeping owner None (fun () -> new_id owner)
;;

module Schema_ids = Ephemeron.K1.Make (struct
  type t = Types.tool_schema
  let equal = ( == )
  let hash (value : t) = Hashtbl.hash value.name
end)
let schema_ids = Schema_ids.create 0
let schema_ids_mutex = Stdlib.Mutex.create ()
let identify_schema owner key =
  bookkeeping owner None (fun () ->
    let found = Stdlib.Mutex.protect schema_ids_mutex (fun () ->
      Schema_ids.find_opt schema_ids key) in
    match found with
    | Some _ as id -> id
    | None ->
      (match new_id owner with
       | None -> None
       | Some fresh ->
         Stdlib.Mutex.protect schema_ids_mutex (fun () ->
           match Schema_ids.find_opt schema_ids key with
           | Some winner -> Some winner
           | None -> Schema_ids.add schema_ids key fresh; Some fresh)))
;;
let schema key =
  match binding_opt () with
  | None -> None
  | Some { owner; _ } -> identify_schema owner key
;;

let change_scope transform operation =
  match binding_opt () with
  | None -> operation ()
  | Some binding ->
    let scope = diagnostic binding.owner (empty_scope binding.owner.id)
        (fun () -> transform binding.owner binding.scope) in
    Eio.Fiber.with_binding binding_key { binding with scope } operation
;;
let with_wake ~keeper ~trace_id ~absolute_turn ~execution_scope ~cause operation =
  change_scope (fun owner scope ->
    match new_id owner with
    | None -> empty_scope scope.observer_id
    | Some wake_id ->
      { (empty_scope scope.observer_id) with
        wake = Some {wake_id; keeper; trace_id; absolute_turn; execution_scope; cause} }) operation
;;
let with_attempt ~routing_run_id ~lane_attempt_index ~runtime_id operation =
  change_scope (fun _ scope ->
    { scope with attempt = Some {routing_run_id; lane_attempt_index; runtime_id}
    ; provider_turn = None; definition = None; parent_site = None }) operation
;;
let with_provider_turn ~ordinal operation =
  change_scope (fun owner scope ->
    let provider_turn = Option.map (fun candidate_id -> {candidate_id; ordinal})
        (new_id owner) in
    { scope with provider_turn; definition = None }) operation
;;
let with_definition ~descriptor_id ~addon_owner_id operation =
  change_scope (fun _ scope ->
    {scope with definition = Some {descriptor_id; addon_owner_id}}) operation
;;
let with_site site operation =
  change_scope (fun _ scope -> {scope with parent_site = Some site}) operation
;;
let current_scope () = Option.map (fun binding -> binding.scope) (binding_opt ())
let with_scope scope operation =
  match binding_opt () with
  | None -> operation ()
  | Some binding ->
    let scope = if scope.observer_id = binding.owner.id then scope else (
      failed binding.owner; empty_scope binding.owner.id) in
    Eio.Fiber.with_binding binding_key {binding with scope} operation
;;
let capture operation =
  match binding_opt () with
  | None -> operation
  | Some binding -> fun () -> Eio.Fiber.with_binding binding_key binding operation
;;

let emit binding payload =
  bookkeeping binding.owner false (fun () ->
    Stdlib.Mutex.protect binding.owner.mutex (fun () ->
      binding.owner.sequence <- binding.owner.sequence + 1;
      let event = {sequence = binding.owner.sequence; scope = binding.scope; payload} in
      binding.owner.events_rev <- event :: binding.owner.events_rev;
      (match payload with
       | Span_started _ -> binding.owner.active <- binding.owner.active + 1
       | Span_finished _ -> binding.owner.active <- binding.owner.active - 1
       | Surface _ | Cache _ -> ());
      true))
;;

type probe = { ns : int64; domain : int; bytes : float }
let probe owner =
  match owner.mode with
  | Disabled | Identity_only -> None
  | Timed -> diagnostic owner None (fun () ->
      Atomic.incr owner.probes;
      let ns = Mtime_clock.now_ns () in
      let domain = domain_id () in
      let bytes = Gc.allocated_bytes () in
      Some {ns; domain; bytes})
;;
let measurement owner before after =
  match before, after with
  | Some before, Some after ->
    let elapsed_ns = Int64.sub after.ns before.ns in
    if elapsed_ns < 0L then (failed owner; None)
    else
      let allocated = after.bytes -. before.bytes in
      let allocated_bytes =
        if before.domain = after.domain && finite_nonnegative allocated
        then Some allocated else None in
      Some {started_ns = before.ns; finished_ns = after.ns; elapsed_ns
           ; entry_domain = before.domain; exit_domain = after.domain; allocated_bytes}
  | None, None | None, Some _ | Some _, None -> None
;;

let observe_operation ~operation_kind ~site ?key classify operation =
  match binding_opt () with
  | None -> operation ()
  | Some binding ->
    let schema_id = Option.bind key (identify_schema binding.owner) in
    let span_id = bookkeeping binding.owner None (fun () -> new_id binding.owner) in
    let started = match span_id with
      | None -> false
      | Some span_id -> emit binding (Span_started {span_id; operation_kind; site; schema_id}) in
    let before = probe binding.owner in
    match operation () with
    | value ->
      let after = probe binding.owner in
      let completion, returned_key, byte_count = classify value in
      let returned_schema_id = match returned_key with
        | None -> schema_id
        | Some returned -> identify_schema binding.owner returned in
      (match started, span_id with
       | true, Some span_id ->
         ignore (emit binding (Span_finished
           {span_id; operation_kind; site; schema_id = returned_schema_id; completion; byte_count
           ; measurement = measurement binding.owner before after}))
       | false, (None | Some _) | true, None -> ());
      value
    | exception error ->
      let backtrace = Printexc.get_raw_backtrace () in
      let after = probe binding.owner in
      let completion = match error with Eio.Cancel.Cancelled _ -> Cancelled | _ -> Raised in
      (match started, span_id with
       | true, Some span_id ->
         ignore (emit binding (Span_finished
           {span_id; operation_kind; site; schema_id; completion; byte_count = None
           ; measurement = measurement binding.owner before after}))
       | false, (None | Some _) | true, None -> ());
      Printexc.raise_with_backtrace error backtrace
;;
let measure ~site ?schema operation =
  observe_operation ~operation_kind:Measured ~site ?key:schema
    (fun _ -> Returned, None, None) operation
;;
let constructor ~site operation =
  observe_operation ~operation_kind:Constructor ~site (function
    | Ok key -> Returned, Some key, None
    | Error _ -> Returned_error, None, None) operation
;;
let encode ~site ~schema operation =
  observe_operation ~operation_kind:Encoding ~site ~key:schema
    (fun bytes -> Returned, None, Some (String.length bytes)) operation
;;
let surface ~site keys =
  match binding_opt () with
  | None -> ()
  | Some binding ->
    diagnostic binding.owner () (fun () ->
      let schema_ids = List.map (identify_schema binding.owner) (keys ()) in
      ignore (emit binding (Surface {site; schema_ids})))
;;
let cache ~schema outcome =
  match binding_opt () with
  | None -> ()
  | Some binding ->
    let schema_id = identify_schema binding.owner schema in
    ignore (emit binding (Cache {schema_id; outcome}))
;;

let snapshot owner =
  let active_spans, bookkeeping, events =
    Stdlib.Mutex.protect owner.mutex (fun () ->
      owner.active, owner.work, List.rev owner.events_rev) in
  {report_observer_id = owner.id; report_mode = owner.mode; clock_origin_ns = owner.origin
  ; failures = Atomic.get owner.failures_count; active_spans
  ; probe_calls = Atomic.get owner.probes; bookkeeping; events}
;;

let mode_name = function Disabled -> "disabled" | Identity_only -> "identity_only" | Timed -> "timed"
let completion_name = function
  | Returned -> "returned" | Returned_error -> "returned_error"
  | Raised -> "raised" | Cancelled -> "cancelled"
let site_name = function
  | Bridge_plain_constructor -> "bridge_plain_constructor"
  | Bridge_execution_env_constructor -> "bridge_execution_env_constructor"
  | Sdk_prepare_json -> "sdk_prepare_json" | Sdk_wire_json -> "sdk_wire_json"
  | Sdk_byte_count_lookup -> "sdk_byte_count_lookup"
  | Sdk_byte_count_encode -> "sdk_byte_count_encode"
  | Sdk_byte_count_publication -> "sdk_byte_count_publication"
  | Reserve_encode -> "reserve_encode" | Prefix_digest_encode -> "prefix_digest_encode"
  | Prompt_metrics_encode -> "prompt_metrics_encode"
  | Provider_snapshot_encode -> "provider_snapshot_encode"
  | Final_attribution_bytes -> "final_attribution_bytes"
  | Built_surface -> "built_surface" | Agent_core_surface -> "agent_core_surface"
  | Request_surface -> "request_surface" | Worker_queue_and_await -> "worker_queue_and_await"
  | Worker_work -> "worker_work"
let id_json value = `String (Int64.to_string value)
let string_json value = `String value
let int_json value = `Int value
let wake_json wake =
  `Assoc ["wake_id", id_json wake.wake_id; "keeper", `String wake.keeper
    ; "trace_id", `String wake.trace_id; "absolute_turn", `Int wake.absolute_turn
    ; "execution_scope", Json_encode.option string_json wake.execution_scope
    ; "cause", Json_encode.option string_json wake.cause]
let attempt_json attempt =
  `Assoc ["routing_run_id", `String attempt.routing_run_id
    ; "lane_attempt_index", `Int attempt.lane_attempt_index; "runtime_id", `String attempt.runtime_id]
let provider_turn_json turn =
  `Assoc ["candidate_id", id_json turn.candidate_id; "ordinal", `Int turn.ordinal]
let definition_json definition =
  `Assoc ["descriptor_id", id_json definition.descriptor_id
    ; "addon_owner_id", Json_encode.option id_json definition.addon_owner_id]
let scope_to_json scope =
  `Assoc ["observer_id", id_json scope.observer_id; "wake", Json_encode.option wake_json scope.wake
    ; "attempt", Json_encode.option attempt_json scope.attempt
    ; "provider_turn", Json_encode.option provider_turn_json scope.provider_turn
    ; "definition", Json_encode.option definition_json scope.definition
    ; "parent_site", Json_encode.option (fun site -> `String (site_name site)) scope.parent_site]
let measurement_json measurement =
  `Assoc ["started_ns", id_json measurement.started_ns; "finished_ns", id_json measurement.finished_ns
    ; "elapsed_ns", id_json measurement.elapsed_ns; "entry_domain", `Int measurement.entry_domain
    ; "exit_domain", `Int measurement.exit_domain
    ; "calling_domain_allocated_bytes", Json_encode.option (fun n -> `Float n) measurement.allocated_bytes]
let json_lookup_name = function Existing_json -> "existing_json" | Created_json -> "created_json"
let cache_json = function
  | Json_lookup outcome ->
    `Assoc ["kind", `String "json_lookup"; "json", `String (json_lookup_name outcome)]
  | Byte_lookup {json; count} ->
    `Assoc ["kind", `String "byte_lookup"; "json", `String (json_lookup_name json)
      ; "count", `String (match count with Existing_byte_count -> "existing_byte_count" | Missing_byte_count -> "missing_byte_count")]
  | Byte_publication outcome ->
    `Assoc ["kind", `String "byte_publication"
      ; "publication", `String (match outcome with Published_byte_count -> "published_byte_count" | Concurrent_byte_count_won -> "concurrent_byte_count_won")]
let operation_kind_name = function
  | Measured -> "measured" | Constructor -> "constructor" | Encoding -> "encoding"
let payload_json = function
  | Span_started {span_id; operation_kind; site; schema_id} ->
    `Assoc ["kind", `String "span_started"; "span_id", id_json span_id
      ; "operation", `String (operation_kind_name operation_kind)
      ; "site", `String (site_name site); "schema_id", Json_encode.option id_json schema_id]
  | Span_finished {span_id; operation_kind; site; schema_id; completion; byte_count; measurement} ->
    `Assoc ["kind", `String "span_finished"; "span_id", id_json span_id
      ; "operation", `String (operation_kind_name operation_kind)
      ; "site", `String (site_name site); "schema_id", Json_encode.option id_json schema_id
      ; "completion", `String (completion_name completion); "byte_count", Json_encode.option int_json byte_count
      ; "measurement", Json_encode.option measurement_json measurement]
  | Surface {site; schema_ids} ->
    `Assoc ["kind", `String "surface"; "site", `String (site_name site)
      ; "schema_ids", `List (List.map (Json_encode.option id_json) schema_ids)]
  | Cache {schema_id; outcome} ->
    `Assoc ["kind", `String "cache"; "schema_id", Json_encode.option id_json schema_id; "outcome", cache_json outcome]
let event_json (event : event) =
  `Assoc ["sequence", `Int event.sequence; "scope", scope_to_json event.scope; "payload", payload_json event.payload]
let allocation_scope = "calling_domain_interval_not_process_or_exclusive_operation"
let overhead_scope = "bookkeeping_estimate_inclusive_nested_calls_excludes_its_probes_and_final_update_and_report_io"
let report_header_fields report =
  ["schema_version", `Int 1; "observer_id", id_json report.report_observer_id
    ; "mode", `String (mode_name report.report_mode)
    ; "clock_origin_ns", Json_encode.option id_json report.clock_origin_ns
    ; "clock_domain", `String "process_monotonic_ns"
    ; "allocation_scope", `String allocation_scope; "overhead_scope", `String overhead_scope
    ; "coverage", `String (if report.failures = 0 && report.active_spans = 0 then "complete" else "incomplete")
    ; "failures", `Int report.failures; "active_spans", `Int report.active_spans
    ; "probe_calls", `Int report.probe_calls
    ; "bookkeeping", `Assoc ["calls", `Int report.bookkeeping.calls
      ; "elapsed_ns", id_json report.bookkeeping.elapsed_ns
      ; "calling_domain_allocated_bytes", `Float report.bookkeeping.allocated_bytes]]
;;

let events_field = "events"

let report_to_json report =
  `Assoc (report_header_fields report
    @ [events_field, `List (List.map event_json report.events)])
;;

let write_report_json ~write report =
  let json value = write (Yojson.Safe.to_string value) in
  write "{";
  List.iter (fun (name, value) ->
    json (`String name);
    write ":";
    json value;
    write ",") (report_header_fields report);
  json (`String events_field);
  write ":[";
  let first = ref true in
  List.iter (fun event ->
    if !first then first := false else write ",";
    json (event_json event)) report.events;
  write "]}\n"
;;

module Sdk_hooks : Agent_core.Base.Tool_schema_hooks.S = struct
  let map_site = function
    | Agent_core.Base.Tool_schema_hooks.Prepare_json -> Sdk_prepare_json
    | Wire_json -> Sdk_wire_json
    | Byte_count_lookup -> Sdk_byte_count_lookup
    | Byte_count_encode -> Sdk_byte_count_encode
    | Byte_count_publication -> Sdk_byte_count_publication
  ;;

  let map_json_lookup = function
    | Agent_core.Base.Tool_schema_hooks.Existing_json -> Existing_json
    | Created_json -> Created_json
  ;;

  let map_cache_outcome = function
    | Agent_core.Base.Tool_schema_hooks.Json_lookup outcome ->
      Json_lookup (map_json_lookup outcome)
    | Byte_lookup { json; count } ->
      let count =
        match count with
        | Existing_byte_count -> Existing_byte_count
        | Missing_byte_count -> Missing_byte_count
      in
      Byte_lookup { json = map_json_lookup json; count }
    | Byte_publication outcome ->
      let outcome =
        match outcome with
        | Published_byte_count -> Published_byte_count
        | Concurrent_byte_count_won -> Concurrent_byte_count_won
      in
      Byte_publication outcome
  ;;

  let with_provider_turn = with_provider_turn
  let with_site site operation = with_site (map_site site) operation
  let measure ~site ?schema operation = measure ~site:(map_site site) ?schema operation
  let encode ~site ~schema operation = encode ~site:(map_site site) ~schema operation
  let surface ~site keys = surface ~site:(map_site site) keys
  let cache ~schema outcome = cache ~schema (map_cache_outcome outcome)
end

let () = Agent_core.Base.Tool_schema_hooks.install (Some (module Sdk_hooks))
