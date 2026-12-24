module Exact = Agent_core.Exact_output
module Registry = Runtime_exact_output_registry

type cli_binding = Agent_core.Checkpoint_objects.digest

let equal_cli_binding (left : cli_binding) (right : cli_binding) =
  String.equal (left :> string) (right :> string)
;;

let pp_cli_binding fmt (_ : cli_binding) = Format.pp_print_string fmt "<cli binding>"

(* Project the materialized inputs used by Keeper_lane_cli_oneshot and
   Fusion_official_client. Each start looks for the declared command, so it is
   looked for here too. A client that has moved is seen when the lane is resolved
   again, which only a change of the catalog or of the lane brings about. Account
   paths and arguments never escape the digests. Routing comes from the captured
   account, never a fresh environment lookup. *)
let cli_binding (runtime : Runtime_instance.t) =
  let text value = `String value in
  let strings values = `List (List.map text values) in
  let optional f = function Some value -> text (f value) | None -> `Null in
  let effort = optional Llm_provider.Reasoning_effort.to_string in
  let program client command =
    text (Option.value ~default:command (Runtime_official_cli_install.locate client ~command))
  in
  let model_effort = runtime.model.reasoning_effort in
  let execution = runtime.execution in
  let client =
    match execution with
    | Runtime_execution.Agent_core _ -> []
    | Claude_code config ->
      [ program Claude config.cli_path
      ; text (Runtime_account_access.prompt_route_fingerprint config.account_home)
      ; effort (Option.map Runtime_claude_code.cli_admitted_reasoning_effort model_effort)
      ]
    | Codex_app_server config ->
      [ program Codex config.cli_path
      ; text (Runtime_account_access.prompt_route_fingerprint config.account_home)
      ; effort model_effort
      ]
    | Acp config ->
      let module Acp = Runtime_acp_client in
      [ program (Acp.install_client_of_driver config.driver) config.cli_path
      ; strings config.args
      ; strings (List.sort_uniq String.compare config.strip_env)
      ; text (Acp.contributor_mode_to_string config.contributor_mode)
      ; optional Fun.id config.oauth_source
      ; effort config.effort
      ; text
          (Acp.resolve_mode_for_posture ~driver:config.driver
             ~posture:Runtime_native_tools.Native_none ~configured_mode:config.mode)
      ]
  in
  let schema =
    match Runtime_schema.api_format_output_schema_channel runtime.provider.api_format with
    | Holds_output_schema -> true
    | No_output_schema_channel -> false
  in
  let binding =
    `List
      [ text (Runtime_execution.label execution)
      ; optional Fun.id (Runtime_execution.model_id execution)
      ; text (Runtime_quota_window.scope_to_string (Runtime_instance.quota_scope_of_runtime runtime))
      ; `Bool schema
      ; `List client
      ]
  in
  Agent_core.Checkpoint_objects.digest_of_bytes (Yojson.Safe.to_string binding)
;;

type target =
  | Http of
      { provider_id : string option
      ; model_id : string
      ; provider_kind :
          (Llm_provider.Provider_kind.t
          [@equal ( = )]
          [@printer Llm_provider.Provider_kind.pp])
      ; endpoint : string
      ; reserve : int
      }
  | Cli of
      { runtime_id : string
      ; api_name : string
      ; binding : cli_binding
      }
[@@deriving eq, show]

type slot_key =
  { id : string
  ; target : target
  ; window : int
  }
[@@deriving eq, show]

type schema =
  (Yojson.Safe.t
  [@equal Yojson.Safe.equal]
  [@printer fun fmt json -> Format.pp_print_string fmt (Yojson.Safe.to_string json)])
[@@deriving eq, show]

type answer_schemas =
  { range : schema
  ; item_alone : schema
  ; room : schema
  }
[@@deriving eq, show]

type question_side =
  { prompt : string
  ; answer_schemas : answer_schemas
  ; max_output_tokens : int
  ; thinking : bool option
  }
[@@deriving eq, show]

type t =
  { question : question_side
  ; slots : slot_key list
  ; unadmitted : string list
  }
[@@deriving eq, show]

type unavailable =
  | Lane_unconfigured
  | Lane_off
  | No_admitted_slots
  | Reserve_undeclared
  | Window_unknown of { slot : string }
[@@deriving eq, show]

let lane_id = Standalone_lane.to_id Standalone_lane.Librarian_memory

(* The window the registry froze beside the target, from the same
   materialized runtime. *)
let http_key ~reserve (slot : Registry.selected_slot) =
  match slot.runtime_observation with
  | None | Some { window = None; _ } -> Error (Window_unknown { slot = slot.slot_id })
  | Some { window = Some window; _ } ->
    let binding = Exact.admitted_target_binding slot.admitted_target in
    Ok
      { id = slot.slot_id
      ; target =
          Http
            { provider_id = binding.provider_id
            ; model_id = binding.model_id
            ; provider_kind = binding.provider_kind
            ; endpoint = binding.endpoint
            ; reserve
            }
      ; window
      }
;;

let cli_key_of_runtime (runtime : Runtime_instance.t) =
  let id = runtime.id in
  match Runtime_instance.resolve_max_context_of_runtime runtime with
  | None -> Error (Window_unknown { slot = id })
  | Some (window, _source) ->
    let target =
      Cli
        { runtime_id = id
        ; api_name = runtime.model.api_name
        ; binding = cli_binding runtime
        }
    in
    Ok { id; target; window }
;;

let cli_key id =
  match Runtime.get_runtime_by_id id with
  | None -> Error (Window_unknown { slot = id })
  | Some runtime -> cli_key_of_runtime runtime
;;

let matching_slots (lane : t) resolved =
  let matches keys = function
    | Error (_ : unavailable) -> false
    | Ok key -> List.exists (equal_slot_key key) keys
  in
  Exact_lane_slots.of_resolved_lane resolved
  |> List.filter (function
    | Exact_lane_slots.Http_slot slot ->
      matches lane.slots (http_key ~reserve:lane.question.max_output_tokens slot)
    | Cli_slot { runtime = Some runtime; runtime_id } ->
      String.equal runtime_id runtime.id && matches lane.slots (cli_key_of_runtime runtime)
    | Cli_slot { runtime = None; _ } -> false)
;;

(* The first slot that cannot be keyed, in declared order. *)
let rec keys key = function
  | [] -> Ok []
  | slot :: rest -> Result.bind (key slot) (fun first -> Result.map (List.cons first) (keys key rest))
;;

(* The declared slots of this lane that admission left out, in declared
   order. *)
let unadmitted registry =
  Registry.rejected_slots registry
  |> List.filter (fun (slot : Registry.rejected_slot) -> String.equal slot.lane_id lane_id)
  |> List.sort (fun (a : Registry.rejected_slot) (b : Registry.rejected_slot) ->
    Int.compare a.position b.position)
  |> List.map (fun (slot : Registry.rejected_slot) -> slot.slot_id)
;;

let resolve ~prompt ~answer_schemas registry =
  match Registry.declared_lane registry ~lane_id with
  | None -> Error Lane_unconfigured
  | Some decl ->
    (* [admit_lanes] turns every declared table into exactly one admitted
       lane of the same immutable registry, so a declared table never reads
       back as unconfigured; that arm is the registry's own answer. *)
    (match Registry.resolve_lane registry ~lane_id, decl.Runtime_schema.max_output_tokens with
     | Error (Registry.Exact_lane_unconfigured _), _ -> Error Lane_unconfigured
     | Error (Registry.Exact_lane_off _), _ -> Error Lane_off
     | (Error (Registry.No_admitted_lane_slots _) | Ok { Registry.slots = [] }), _ ->
       Error No_admitted_slots
     | Ok _, None -> Error Reserve_undeclared
     | Ok ({ Registry.slots = _ :: _ as slots } as resolved), Some reserve ->
       let key = function
         | Registry.Http slot -> http_key ~reserve slot
         | Registry.Cli { runtime_id } -> cli_key runtime_id
       in
       Result.map
         (fun slots ->
            ( { question = { prompt; answer_schemas; max_output_tokens = reserve; thinking = decl.thinking }
              ; slots
              ; unadmitted = unadmitted registry
              }
            , resolved ))
         (keys key slots))
;;

let lane_held ~now (lane : Registry.resolved_lane) =
  let order =
    Runtime_candidate_standing.order_exact
      ~now
      ~quota_scope_of:Exact_lane_slots.quota_scope_of
      ~candidate_backpressure_of:Exact_lane_slots.candidate_backpressure_of
      (Exact_lane_slots.of_resolved_lane lane)
  in
  match order.Runtime_candidate_standing.walk, order.held with
  | [], _ :: _ -> true
  | [], [] | _ :: _, ([] | _ :: _) -> false
;;
