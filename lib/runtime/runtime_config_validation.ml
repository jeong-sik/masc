(** Admission of materialized runtimes and lane references before dispatch. *)

open Runtime_schema
open Runtime_config_error
open Runtime_instance
open Result.Syntax

let assignments_table = Runtime_toml_namespace.(path Runtime) "assignments"

(* Route ids resolve with lane precedence ([resolve_assignment] prefers a lane
   over a same-named runtime), so route validation must judge the same target
   the consumer will actually get: lane first, runtime second. *)
let find_declared_lane (lanes : Runtime_lane.t list) (id : string) =
  List.find_opt (fun lane -> String.equal (Runtime_lane.id lane) id) lanes
;;

(* Each [runtime] reference is validated under its field's admission contract:
   - [Runtime_only] requires a declared runtime id. [runtime.media] overrides
     ([vision_reader], [image_generator]) and [verifier_exact] slots are on it:
     each slot names a direct runtime and dispatches that id alone. No lane
     expands underneath either.
   - [Lane_then_runtime] admits a declared lane name or a runtime id. Keeper
     assignments and route ids are on it, so validation judges the same target
     [resolve_assignment] hands the consumer: lane first, runtime second.
   Unknown ids are rejected while loading the configuration. *)
type reference_domain =
  | Runtime_only
  | Lane_then_runtime

type runtime_reference =
  { site : string (* the config path as the operator wrote it *)
  ; shape : reference_shape
  ; id : string
  ; domain : reference_domain
  }

(* The list is carried out whole rather than counted here: the caller decides
   whether an operator sees it, and how much of it. *)
let validate_no_dangling_bindings
    ~(dropped_bindings : (string * drop_reason) list) : (unit, load_failure) result =
  match
    List.filter
      (fun (_, reason) -> Option.is_some (dangling_reference_reason reason))
      dropped_bindings
  with
  | [] -> Ok ()
  | dangling -> Error (Undeclared_bindings dangling)
;;

let validate_runtime_references
    ~(dropped_bindings : (string * drop_reason) list) (runtimes : t list)
    (lanes : Runtime_lane.t list) (references : runtime_reference list)
  : (unit, load_failure) result
  =
  let resolves_as_runtime id =
    List.exists (fun (r : t) -> String.equal r.id id) runtimes
  in
  let resolves (reference : runtime_reference) =
    match reference.domain with
    | Runtime_only -> resolves_as_runtime reference.id
    | Lane_then_runtime ->
      (* [validate_lanes] already guaranteed every candidate id of a declared
         lane resolves, so naming the lane is enough. *)
      Option.is_some (find_declared_lane lanes reference.id)
      || resolves_as_runtime reference.id
  in
  match List.find_opt (fun reference -> not (resolves reference)) references with
  | None -> Ok ()
  | Some { site; shape; id; domain = _ } ->
    Error
      (Reference_unresolved
         { site
         ; shape
         ; resolution =
             resolution_of ~dropped_bindings ~runtime_count:(List.length runtimes) id
         })
;;

(* Reference constructors keep each site string next to the field it names, so a
   renamed config key cannot drift away from its diagnostic. *)
let assignment_references (assignments : (string * string) list) =
  List.map
    (fun (keeper_name, runtime_id) ->
      { site = Printf.sprintf "[%s].%s" assignments_table keeper_name
      ; shape = Scalar
      ; id = runtime_id
      ; domain = Lane_then_runtime
      })
    assignments
;;

let media_override_references ~dropped_bindings (media : Runtime_schema.media_overrides) =
  let of_opt key runtime_id =
    match runtime_id, Option.bind runtime_id (Fun.flip List.assoc_opt dropped_bindings) with
    | None, (Some _ | None) | Some _, Some (Passed_over | Account_unread _) -> []
    | ( Some id
      , ( Some
            ( Binding_disabled | Provider_disabled _ | Provider_not_declared _
            | Model_not_declared _ | Catalog_provider_refused _ | Execution_unbuildable _ )
        | None ) ) ->
      [ { site = "[runtime.media]." ^ key
        ; shape = Scalar
        ; id
        ; domain = Runtime_only
        }
      ]
  in
  of_opt "vision_reader" media.vision_reader
  @ of_opt "image_generator" media.image_generator
;;

(* Whether a lane walks on without the candidate, as an exact-output lane does
   with such a slot. The operator turned its binding or provider off, a choice
   written down in runtime.toml, or this server came up past the step that asks
   for it or past its account. Every other reason a binding has no runtime is a
   typo or a declaration the loader refuses. *)
let walked_past ~(dropped_bindings : (string * drop_reason) list) id =
  match List.assoc_opt id dropped_bindings with
  | Some (Binding_disabled | Provider_disabled _ | Passed_over | Account_unread _) -> true
  | Some
      ( Provider_not_declared _ | Model_not_declared _ | Catalog_provider_refused _
      | Execution_unbuildable _ )
  | None -> false
;;

(* [runtime.lanes.<id>] candidate ids must resolve to configured runtimes.
   Empty candidate lists are rejected at parse time; here we reject unknown ids
   as operator typos (mirrors [runtime].default validation). A candidate a walk
   goes past is left out; a lane left with no candidate is refused, naming its
   first candidate. *)
let validate_lanes
    ~(dropped_bindings : (string * drop_reason) list) (runtimes : t list)
    (lane_decls : Runtime_schema.lane_decl list)
  : (unit, load_failure) result
  =
  let runtime_exists id =
    List.exists (fun (r : t) -> String.equal r.id id) runtimes
  in
  let unresolved id = not (runtime_exists id || walked_past ~dropped_bindings id) in
  let rec first_refused = function
    | [] -> None
    | ({ Runtime_schema.id = lane_id; _ } as lane : Runtime_schema.lane_decl) :: rest ->
      let candidate_ids = Runtime_schema.lane_runtime_ids lane in
      (match List.find_opt unresolved candidate_ids with
       | Some id -> Some (lane_id, id)
       | None ->
         (match List.exists runtime_exists candidate_ids, candidate_ids with
          | true, _ | false, [] -> first_refused rest
          | false, first :: _ -> Some (lane_id, first)))
  in
  match first_refused lane_decls with
  | None -> Ok ()
  | Some (lane_id, id) ->
    Error
      (Lane_candidate_unresolved
         { lane_id
         ; resolution =
             resolution_of ~dropped_bindings ~runtime_count:(List.length runtimes) id
         })
;;

let candidates_walked_past ~dropped_bindings (lane_decls : Runtime_schema.lane_decl list) =
  List.filter_map
    (fun (lane : Runtime_schema.lane_decl) ->
       let named = Runtime_schema.lane_runtime_ids lane in
       match
         List.filter
           (fun (id, (_ : drop_reason)) ->
              List.mem id named && walked_past ~dropped_bindings id)
           dropped_bindings
       with
       | [] -> None
       | _ :: _ as past -> Some (lane.id, past))
    lane_decls
;;

(* A step nobody is there to answer: its service has no account that is on, or
   no account has a service of that name. A walk goes past it. *)
let steps_nobody_answers (config : Runtime_schema.config) =
  let silent (step : Runtime_schema.order_step) =
    match Runtime_schema.accounts_of_step ~services:config.orders.services step with
    | Nobody | In_order [] -> true
    | In_order (_ :: _) | Only _ | Undecided _ -> false
  in
  let is_off = Runtime_schema.is_job_turned_off config.exact_output_lane_decls in
  let of_place (place, steps) =
    List.mapi
      (fun index ({ step; _ } : Runtime_schema.answered_step) ->
         if silent step then Some (Runtime_toml_orders.step_path place index, step.service) else None)
      steps
    |> List.filter_map Fun.id
  in
  Runtime_schema.steps_by_place config
  |> List.filter (fun (place, _) -> not (is_off place))
  |> List.concat_map of_place
;;

(* A lane is exactly the candidates it declares that run: a keeper reaches
   another runtime only when a lane names it, and never one the operator
   turned off. *)
let lanes_of_decls
    ~(dropped_bindings : (string * drop_reason) list)
    (runtimes : t list)
    (lane_decls : Runtime_schema.lane_decl list)
  : (Runtime_lane.t list, load_failure) result
  =
  let* () = validate_lanes ~dropped_bindings runtimes lane_decls in
  let runs id = List.exists (fun (r : t) -> String.equal r.id id) runtimes in
  Ok
    (List.map
       (fun ({ Runtime_schema.id; steps } : Runtime_schema.lane_decl) ->
          Runtime_lane.filter ~keep:runs (Runtime_lane.of_steps ~id steps))
       lane_decls)
;;

type way =
  | Over_http of
      { model : model_spec
      ; request : Runtime_adapter.http_request
      }
  | By_claude_code
  | By_another_client

type call =
  { window : int option
  ; way : way
  }

let tokens window = Option.map (fun (tokens, (_ : max_context_source)) -> tokens) window

let call_of_runtime (r : t) =
  { window = tokens (resolve_max_context_of_runtime r)
  ; way =
      (match r.execution with
       | Runtime_execution.Agent_core sealed ->
         Over_http
           { model = r.model
           ; request =
               { config = Runtime_account_access.api_declaration sealed
               ; has_catalog_model_row = r.has_catalog_model_row
               }
           }
       | Runtime_execution.Claude_code _ -> By_claude_code
       | Runtime_execution.Codex_app_server _
       | Runtime_execution.Acp _ -> By_another_client)
  }
;;

let call_of_binding snapshot (provider : provider) binding spec =
  let model = Runtime_binding_effort.apply binding spec in
  let within limit = tokens (window_within limit ~binding ~provider ~model) in
  let by_client way =
    let+ () = Runtime_adapter.validate_official_binding provider model binding in
    { window = within (client_window snapshot provider model); way }
  in
  match provider.api_format with
  | Messages_api | Chat_completions_api | Ollama_api | Gemini_api | Vertex_gemini_api ->
    let+ (request : Runtime_adapter.http_request) =
      Runtime_adapter.http_request ~declarations:snapshot provider model
    in
    let limit =
      Option.bind
        (Llm_provider.Provider_config.capabilities_for_config_model request.config)
        (fun capabilities -> capabilities.Llm_provider.Capabilities.max_context_tokens)
    in
    { window = within limit; way = Over_http { model; request } }
  | Claude_code_runtime -> by_client By_claude_code
  | Codex_app_server_runtime | Acp_runtime -> by_client By_another_client
;;

(* A client that counts its own window takes the resolved one as the point
   it compacts at. A window below the least point it takes would hold only
   on paper, and every turn would fail on it, so it is refused here. *)
let window_below_client_floor { window; way } =
  match way, window with
  | By_claude_code, Some tokens ->
    (match Runtime_claude_command.autocompact_window tokens with
     | Ok (_ : Runtime_claude_command.autocompact_window) -> None
     | Error (_ : string) -> Some tokens)
  | By_claude_code, None | (Over_http _ | By_another_client), (Some _ | None) -> None
;;

let client_compact_window_refusal (r : t) =
  Option.map
    (fun declared_window ->
       Client_compact_window_below_floor
         { runtime_id = r.id
         ; declared_window
         ; client_floor = Runtime_claude_command.autocompact_window_floor_tokens
         })
    (window_below_client_floor (call_of_runtime r))
;;

(* Every materialized runtime must resolve a positive context window from the
   runtime.toml override or the AGENT_CORE capability catalog. A binding that leaves
   both unset is a config error rejected here, not a runtime defaulted to a
   fallback window. *)
let validate_runtime_max_context (runtimes : t list)
  : (unit, load_failure) result
  =
  match
    List.find_opt
      (fun (r : t) -> Option.is_none (resolve_max_context_of_runtime r))
      runtimes
  with
  | Some r ->
    Error
      (Max_context_absent
         { runtime_id = r.id
         ; execution_model =
             (match Runtime_execution.model_id r.execution with
              | Some model_id -> model_id
              | None -> "<official-client-selected>")
         ; declared_model = r.model.id
         })
  | None ->
    (match List.find_map client_compact_window_refusal runtimes with
     | None -> Ok ()
     | Some failure -> Error failure)
;;

(* A model nobody describes reasons no more than its wire's defaults say, and
   those say it does not. Admission then finds nothing to switch off, and a
   request told to stop the reasoning goes out without the switch. *)
let reasoning_unsaid (model : Runtime_schema.model_spec) (request : Runtime_adapter.http_request) =
  match model.thinking_support, request.has_catalog_model_row with
  | Some _, (true | false) | None, true -> false
  | None, false ->
    let caps = Llm_provider.Input_budget.capabilities_of_config request.config in
    (not caps.supports_reasoning)
    && caps.thinking_control_format = Llm_provider.Capabilities.No_thinking_control
;;

type request_refusal =
  | Levels_unsaid of string
  | Control_unsaid of string
  | Reasoning_unsaid
  | Not_taken of string

(* The request a turn sends carries the row's seed, so admission is asked about
   that request. Its first question is whether the model takes the effort. *)
let thinking_refusal model (request : Runtime_adapter.http_request) =
  let seeded = Runtime_thinking_seed.apply (Runtime_thinking_seed.of_model model) request.config in
  match
    ( Llm_provider.Provider_config.validate_reasoning_effort_request seeded
    , Llm_provider.Complete_common.request_admission seeded
    , Runtime_schema.thinking_request model )
  with
  | Error reason, (Ok () | Error _), (Some _ | None) -> Some (Levels_unsaid reason)
  | Ok (), Error reason, (Some _ | None) ->
    (match seeded.kind with
     | Anthropic | Gemini -> Some (Not_taken reason)
     | Kimi | OpenAI_compat | Ollama | Glm -> Some (Control_unsaid reason))
  | Ok (), Ok (), Some _ when reasoning_unsaid model request -> Some Reasoning_unsaid
  | Ok (), Ok (), (Some _ | None) -> None
;;

let request_refusal { way; window = _ } =
  match way with
  | Over_http { model; request } -> thinking_refusal model request
  | By_claude_code | By_another_client -> None
;;

(* A row that decides its thinking request decides it for every turn on the
   runtime: the turn applies the same seed and meets the same admission before
   it sends anything. When admission refuses that request, the runtime loads,
   takes keepers and lanes, and then fails each turn at its first request
   (#28447). So the refusal belongs to the row, and it is read here, where the
   row is. *)
let validate_runtime_thinking_requests (runtimes : t list)
  : (unit, load_failure) result
  =
  let refusal (r : t) : thinking_request_refusal option =
    match Runtime_schema.thinking_request r.model with
    | None -> None
    | Some (_ : bool) ->
      Option.map
        (fun refusal ->
           { runtime_id = r.id
           ; execution_model = r.model.api_name
           ; declared_model = r.model.id
           ; reason =
               (match refusal with
                | Levels_unsaid reason | Control_unsaid reason | Not_taken reason -> reason
                | Reasoning_unsaid ->
                  "nothing says whether the model reasons, so the request would go out \
                   without the switch. State its thinking-support, or the \
                   thinking-control-format of its capabilities")
           })
        (request_refusal (call_of_runtime r))
  in
  match List.filter_map refusal runtimes with
  | [] -> Ok ()
  | refusals -> Error (Thinking_requests_inadmissible refusals)
;;


