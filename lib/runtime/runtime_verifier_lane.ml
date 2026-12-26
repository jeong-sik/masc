open Runtime_config_projection
open Runtime_schema
open Runtime_config_error
open Runtime_instance
module Index = Runtime_declaration_index

(* Admitted [verifier_exact] slot ids in frozen declaration order from the
   published exact-output registry — the single provider-selection SSOT for
   completion-authority judgement calls. [Error] names why the
   lane cannot judge (registry not published, lane unconfigured, or no admitted
   slots); there is no fallback to another route. *)
(* The one answer to "can this runtime judge a completion review?".

   A review is dispatched with [Keeper_required_tools.Required] and the managed
   verification.system prompt, so the two Agent Core conditions below are not
   extra caution: [Keeper_required_tools.check_provider] refuses a binding
   without inline tools, and AGENT_CORE refuses a request carrying a system
   prompt to a model that takes none ([Unsupported_system_prompt]). Reading
   them here moves those refusals ahead of the dispatch instead of paying one
   failed attempt per review to rediscover them (#37382). Both read the same
   capabilities the dispatch path reads — no caller passes a capability
   override to either. *)
let verifier_runtime_admission (runtime : t) =
  match Runtime_step_fitness.cannot_judge runtime with
  | None -> Ok ()
  | Some reason -> Error (runtime.id ^ ": " ^ reason)
;;

let verifier_cli_runtime_admission (runtime : t) =
  match runtime.execution with
  | Runtime_execution.Agent_core _ ->
    Error (runtime.id ^ ": verifier CLI slot must name an official client")
  | Runtime_execution.Claude_code _ | Runtime_execution.Codex_app_server _
  | Runtime_execution.Acp _ ->
    verifier_runtime_admission runtime
;;

let verifier_cli_slot_admission ~runtime_id =
  match Index.find (Runtime.runtime_state ()).Runtime.runtimes runtime_id with
  | Some runtime -> verifier_cli_runtime_admission runtime
  | None -> Error (runtime_id ^ ": verifier CLI runtime is not configured")
;;

(* One declared [verifier_exact] slot the lane cannot judge through.
   [position] counts from 1 along the lane's [slots], so it names the same
   line of runtime.toml as the registry's own rejected-slot report. *)
type verifier_slot_rejection =
  { position : int
  ; slot_id : string
  ; detail : string
  }

type verifier_exact_lane_slots =
  { admitted_slots : (string * Types_core.verifier_slot_kind) list
  ; slot_rejections : verifier_slot_rejection list
  }

type verifier_exact_lane_error =
  | Verifier_registry_unread of Runtime_exact_output_registry.unread
  | Verifier_lane_unresolved of
      { error : Runtime_exact_output_registry.lane_resolution_error
      ; declared_slot_ids : string list
      }

let verifier_exact_lane_error_to_string = function
  | Verifier_registry_unread unread ->
    Runtime_exact_output_registry.publication_error_to_string
      (Runtime_exact_output_registry.publication_error_of_unread unread)
  | Verifier_lane_unresolved { error; declared_slot_ids = (_ : string list) } ->
    Runtime_exact_output_registry.lane_resolution_error_to_string error
;;

let verifier_slot_rejection_to_string (rejection : verifier_slot_rejection) =
  Printf.sprintf
    "slot %d (%S) cannot judge: %s"
    rejection.position
    rejection.slot_id
    rejection.detail
;;

(* A catalog slot of this lane names a runtime id, because judgement dispatches
   that id alone ([verifier_exact_slot_admission]); the same id must also be an
   exact-output target, which the registry answers separately. A cli slot must
   additionally be an official client, which is why the two entry points differ
   while the verdict behind them does not. *)
let verifier_catalog_slot_admission ~runtime_id =
  match Index.find (Runtime.runtime_state ()).Runtime.runtimes runtime_id with
  | None -> Error (runtime_id ^ ": verifier slot names no configured runtime")
  | Some runtime -> verifier_runtime_admission runtime
;;

(* Walk the lane exactly as runtime.toml declared it and keep, in that order,
   the ids that can judge. Positions come from the declaration rather than
   from the admitted list, so a rejected sibling does not shift the numbers a
   report prints.

   [registry_slots] are the slots publication kept, with their kind. A slot
   the registry itself dropped is skipped here rather than rejected again:
   the boot report already names it, with the cause this module cannot see
   (#37179 reports the runtime-table cause only).

   Before #37382 the catalog slots were handed out with no admission check at
   all, so a binding that takes no inline tools or no system prompt was
   dispatched and refused one attempt later, per review, forever. *)
let verifier_exact_lane_admission
      ~(declared : Runtime_schema.exact_output_lane_decl)
      ~(registry_slots : Runtime_exact_output_registry.lane_slot list)
  =
  let published_kind slot_id =
    List.find_map
      (function
        | Runtime_exact_output_registry.Http slot when String.equal slot.slot_id slot_id ->
          Some Types_core.Catalog_slot
        | Runtime_exact_output_registry.Cli { runtime_id } when String.equal runtime_id slot_id ->
          Some Types_core.Cli_slot
        | Runtime_exact_output_registry.Http _ | Runtime_exact_output_registry.Cli _ -> None)
      registry_slots
  in
  let admission kind slot_id =
    match kind with
    | Types_core.Cli_slot -> verifier_cli_slot_admission ~runtime_id:slot_id
    | Types_core.Catalog_slot | Types_core.Explicit_runtime ->
      verifier_catalog_slot_admission ~runtime_id:slot_id
  in
  let rec walk position admitted rejected = function
    | [] -> { admitted_slots = List.rev admitted; slot_rejections = List.rev rejected }
    | slot_id :: rest ->
      (match published_kind slot_id with
       | None -> walk (position + 1) admitted rejected rest
       | Some kind ->
         (match admission kind slot_id with
          | Ok () -> walk (position + 1) ((slot_id, kind) :: admitted) rejected rest
          | Error detail ->
            walk (position + 1) admitted ({ position; slot_id; detail } :: rejected) rest))
  in
  walk 1 [] [] declared.slot_ids
;;

(* The published lane split into what can judge and what cannot. The registry
   carries the ids verbatim because only [Runtime] holds the runtime table that
   answers admission, and that table changes only through a reload that
   republishes the registry — so this stays a projection of the declaration
   rather than a second copy of it. *)
let verifier_exact_lane_resolution () =
  let lane_id = Standalone_lane.to_id Verifier in
  match Runtime_exact_output_registry.read () with
  | Error unread -> Error (Verifier_registry_unread unread)
  | Ok registry ->
    (match
       ( Runtime_exact_output_registry.declared_lane registry ~lane_id
       , Runtime_exact_output_registry.resolve_lane registry ~lane_id )
     with
     | Some declared, Ok { slots = registry_slots } ->
       Ok (verifier_exact_lane_admission ~declared ~registry_slots)
     | Some declared, Error error ->
       Error
         (Verifier_lane_unresolved
            { error; declared_slot_ids = declared.Runtime_schema.slot_ids })
     | None, (Ok _ | Error _) ->
       Error
         (Verifier_lane_unresolved
            { error = Runtime_exact_output_registry.Exact_lane_unconfigured { lane_id }
            ; declared_slot_ids = []
            }))
;;

let verifier_exact_lane_slots () =
  let resolution =
    Result.map_error verifier_exact_lane_error_to_string (verifier_exact_lane_resolution ())
  in
  Result.bind resolution (fun lane ->
    match lane.admitted_slots with
    (* [resolve_lane] answers [Ok] only when publication kept a slot, so
       nothing admitted means the runtime table rejected every slot it kept. *)
    | [] ->
      Error
        (Printf.sprintf
           "verifier_exact has no slot that can judge: %s"
           (String.concat "; " (List.map verifier_slot_rejection_to_string lane.slot_rejections)))
    | _ :: _ -> Ok lane.admitted_slots)
;;

let verifier_exact_slot_admission ~candidate_kind ~runtime_id =
  match candidate_kind with
  | Types_core.Cli_slot -> verifier_cli_slot_admission ~runtime_id
  | Types_core.Catalog_slot | Types_core.Explicit_runtime ->
    (match Runtime.get_runtime_by_id runtime_id with
     | Some runtime -> verifier_runtime_admission runtime
     | None -> Error (runtime_id ^ ": verifier requires a configured direct runtime"))
;;

(* Publication carries [verifier_exact] cli ids verbatim, because only
   [Runtime] holds the runtime table that answers whether an official client
   can judge. A slot that cannot leaves the lane shorter than its declaration
   instead of failing it (#37179), so the boot report has to name it or the
   lane reads as configured. *)
let report_verifier_exact_lane_admission () =
  match verifier_exact_lane_resolution () with
  | Error error ->
    (* [verifier_exact] is not a mandatory lane, so an unconfigured one is a
       supported shape; completion review reports the same sentence when it
       refuses admission. *)
    Log.Server.info
      "exact_output: lane %S cannot judge: %s"
      (Standalone_lane.to_id Standalone_lane.Verifier)
      (verifier_exact_lane_error_to_string error)
  | Ok (lane : verifier_exact_lane_slots) ->
    List.iter
      (fun (rejection : verifier_slot_rejection) ->
         Log.Server.warn
           "exact_output: lane %S %s; the lane runs its remaining slots without it"
           (Standalone_lane.to_id Standalone_lane.Verifier)
           (verifier_slot_rejection_to_string rejection))
      lane.slot_rejections;
    (match lane.admitted_slots with
     | [] ->
       Log.Server.error
         "exact_output: lane %S can judge through none of its %d declared slot(s); completion review refuses admission until runtime.toml names a slot it can judge"
         (Standalone_lane.to_id Standalone_lane.Verifier)
         (List.length lane.slot_rejections)
     | _ :: _ -> ())
;;
