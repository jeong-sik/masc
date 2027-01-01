type contribution = Observe | Derive | Act
type row_kind = Event | Value | Relation
type evidence = { uri : string; sha256 : string option }
type clock = { domain : string; value : string }
type row = {
  id : string; lane_id : string; kind : row_kind; title : string;
  observed_at : float; subject_id : string; clock : clock option;
  actor : string option; fields : (string * Yojson.Safe.t) list;
  evidence : evidence list; related_ids : string list;
}
type coverage = {
  source_id : string; incarnation : string; cursor : string option;
  complete : bool; detail : string option;
}
type output = { rows : row list; coverage : coverage list }
type output_selection = All_lanes | Selected_lanes of string list
type output_ports = (string * output_selection) list
type runtime = Docker | Apple_container
let runtime_to_string = function Docker -> "docker" | Apple_container -> "apple_container"
let runtime_of_string = function
  | "docker" -> Some Docker | "apple_container" -> Some Apple_container | _ -> None
type resources = { cpus : float; memory_bytes : int64; pids : int option; max_reply_bytes : int }
let nano_cpus_per_cpu = 1_000_000_000.
let bytes_per_mib = 1_048_576L
(* Apple container refuses a smaller microVM at create with "minimum memory
   amount allowed is 200 MiB" (Resources.minimumMemoryInBytes; the same 200 MiB
   check is in every release from 1.0.0 through 1.7.1). *)
let apple_container_minimum_memory_mib = 200L
let check_resources ?(runtime = Docker) r =
  if not (Float.is_finite r.cpus) || r.cpus <= 0. then Error "cpus must be finite and positive"
  else if r.memory_bytes <= 0L || r.max_reply_bytes <= 0 then
    Error "memory_bytes and max_reply_bytes must be positive"
  else match runtime, r.pids with
  | Docker, Some pids when pids > 0 ->
      if r.cpus *. nano_cpus_per_cpu < 1. then
        Error "cpus must be representable as a positive Docker NanoCpus value"
      else if r.cpus *. nano_cpus_per_cpu >= Int64.to_float Int64.max_int then
        Error "cpus exceed Docker NanoCpus representation"
      else Ok ()
  | Docker, (None | Some _) -> Error "Docker requires a positive pids limit"
  | Apple_container, Some _ -> Error "Apple microVM does not expose a PID cgroup limit; omit pids"
  | Apple_container, None ->
      if Float.floor r.cpus <> r.cpus || r.cpus >= float_of_int max_int then
        Error "Apple microVM cpus must be a positive whole vCPU count"
      else if Int64.rem r.memory_bytes bytes_per_mib <> 0L then
        Error "Apple microVM memory_bytes must be an exact number of MiB"
      else if Int64.div r.memory_bytes bytes_per_mib < apple_container_minimum_memory_mib then
        Error (Printf.sprintf "Apple microVM memory_bytes must be at least %Ld MiB"
          apple_container_minimum_memory_mib)
      else Ok ()
type container = { runtime : runtime; image : string; resources : resources }
type command_lookup = As_written | Beside_masc
type execution =
  | Container of container
  | Host_process of { max_reply_bytes : int; command_lookup : command_lookup }
type refresh_policy = Every_hint | Source_changes
type model_access = Model_disabled | Host_sampling
type state_storage = Ephemeral | Persistent
type tool_invocation = Direct | Host_context
type tool_callers = Any_caller | Keeper_only | Keeper_with_mac_apps
type replacement_check = {
  read_tool : string;
  scope_field : string;
  revision_field : string;
  checked_tools : string list;
}
type tool_hook = Validate_input | Validate_output
type worker_service = Mcp_tools | Browser_service of Browser_lane.Backend.t
type request_schema_policy = Package_schema_only | Consumer_request_schema
type exact_route = Lane_or_patch | Patch_only
type exact_output = {
  name : string;
  description : string option;
  schema : Yojson.Safe.t;
  request_schema : request_schema_policy;
  route : exact_route;
}
type host_request_listing = One_answer | Pages
type package = {
  id : string; revision : string; title : string;
  ui_category : Lane_addon_category.t option;
  contributions : contribution list;
  execution : execution;
  worker_service : worker_service;
  command : string list; directory : string;
  action_tool : string option;
  state_storage : state_storage;
  tool_invocation : tool_invocation;
  tool_callers : tool_callers;
  replacement_check : replacement_check option;
  exported_tools : string list;
  read_tools : string list;
  tool_hooks : tool_hook list;
  outputs : output_ports;
  refresh_policy : refresh_policy;
  model_access : model_access;
  binding_schema : Yojson.Safe.t option;
  presentation : Lane_addon_presentation.t;
  skills_directory : Skill_resource_path.t option;
  exact_outputs : exact_output list; operator_asks : bool; web_search : bool;
  shared_storage : bool; host_request_listing : host_request_listing;
}
let host_requests_tool = "lane_host_requests"
let operator_tool = Lane_addon_call_context.operator_tool
let host_result_tool = "lane_host_result"
let exact_protocol = 1
let uses_host_requests package = package.exact_outputs <> [] || package.operator_asks
  || package.web_search || package.shared_storage
let max_reply_bytes (package : package) = match package.execution with
  | Container container -> container.resources.max_reply_bytes
  | Host_process specification -> specification.max_reply_bytes
let container (package : package) = match package.execution with
  | Container container -> Ok container
  | Host_process _ -> Error "host_process has no container execution specification"
let container_runtime (package : package) = match package.execution with
  | Container container -> Some container.runtime
  | Host_process _ -> None
let state_directory_placeholder = "{state_dir}"
(* The executable is never a placeholder: the host starts it, the worker does not. *)
let state_directory_arguments command = match command with
  | [] -> 0
  | _ :: arguments -> List.length (List.filter (String.equal state_directory_placeholder) arguments)
let with_state_directory ~directory command = match command with
  | [] -> []
  | executable :: arguments -> executable :: List.map (fun argument ->
      if String.equal argument state_directory_placeholder then directory else argument) arguments
let max_reply_bytes_placeholder = "{max_reply_bytes}"
let with_max_reply_bytes package command = match command with
  | [] -> []
  | executable :: arguments -> executable :: List.map (fun argument ->
      if String.equal argument max_reply_bytes_placeholder then string_of_int (max_reply_bytes package)
      else argument) arguments
let validate_exported_tools ~action_tool names =
  if action_tool = Some operator_tool then
    Error "private control port cannot be an action tool"
  else if List.exists (fun name -> String.trim name = "" || String.trim name <> name) names then
    Error "exported tools require non-blank names without surrounding whitespace"
  else
    let sorted = List.sort_uniq String.compare names in
    if List.length sorted <> List.length names then Error "duplicate exported tool name"
    else if List.exists (fun name -> name = "lane_observe" || name = Lane_addon_call_context.tool_name
      || name = host_requests_tool || name = host_result_tool || name = operator_tool
      || name = Machine_input_history.tool_name
      || name = Machine_controller_contract.snapshot_tool || name = Machine_controller_contract.release_tool
      || Some name = action_tool) sorted then
      Error "worker control tools cannot be exported"
    else Ok sorted

type phase = Attached | Observing | Failed of string | Detaching | Detached

open Result.Syntax
let string value = `String value
let strings values = `List (List.map string values)
let field fields name = List.assoc name fields
let text name = function
  | `String value when String.trim value <> "" -> Ok value
  | _ -> Error (name ^ ": expected non-blank string")
let nullable parse = function `Null -> Ok None | value -> Result.map Option.some (parse value)
let list parse = function
  | `List values ->
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | value :: rest -> let* value = parse value in loop (value :: acc) rest
      in loop [] values
  | _ -> Error "expected an array"
let finite = function
  | `Int n -> Ok (float_of_int n)
  | `Float value ->
      (match classify_float value with
       | FP_normal | FP_subnormal | FP_zero -> Ok value
       | FP_nan | FP_infinite -> Error "expected finite timestamp")
  | _ -> Error "expected numeric timestamp"
let evidence_to_json (e : evidence) =
  `Assoc ["uri", string e.uri; "sha256", Json_encode.option string e.sha256]
let evidence_of_json json =
  let* fields = Json_decode_fields.object_fields ~context:"evidence" ~required:["uri"; "sha256"] json in
  let* uri = text "uri" (field fields "uri") in
  let* sha256 = nullable (text "sha256") (field fields "sha256") in
  Ok { uri; sha256 }
let clock_to_json (c : clock) = `Assoc ["domain", string c.domain; "value", string c.value]
let clock_of_json json =
  let* fields = Json_decode_fields.object_fields ~context:"clock" ~required:["domain"; "value"] json in
  let* domain = text "domain" (field fields "domain") in
  let* value = text "value" (field fields "value") in
  Ok { domain; value }
let kind_to_string = function Event -> "event" | Value -> "value" | Relation -> "relation"
let kind_of_json = function
  | `String "event" -> Ok Event | `String "value" -> Ok Value
  | `String "relation" -> Ok Relation | _ -> Error "unknown row kind"
let row_to_json (r : row) =
  `Assoc ["id", string r.id; "lane_id", string r.lane_id;
    "kind", string (kind_to_string r.kind); "title", string r.title;
    "observed_at", `Float r.observed_at; "subject_id", string r.subject_id;
    "clock", Json_encode.option clock_to_json r.clock; "actor", Json_encode.option string r.actor;
    "fields", `Assoc r.fields; "evidence", `List (List.map evidence_to_json r.evidence);
    "related_ids", strings r.related_ids]
let row_of_json json =
  let* f = Json_decode_fields.object_fields ~context:"row"
    ~required:["id"; "lane_id"; "kind"; "title"; "observed_at";
      "subject_id"; "clock"; "actor"; "fields"; "evidence"; "related_ids"] json in
  let* id = text "id" (field f "id") in
  let* lane_id = text "lane_id" (field f "lane_id") in
  let* kind = kind_of_json (field f "kind") in
  let* title = text "title" (field f "title") in
  let* observed_at = finite (field f "observed_at") in
  let* subject_id = text "subject_id" (field f "subject_id") in
  let* clock = nullable clock_of_json (field f "clock") in
  let* actor = nullable (text "actor") (field f "actor") in
  let* fields = match field f "fields" with
    | `Assoc values ->
        let names = List.map fst values in
        if List.length names = List.length (List.sort_uniq String.compare names)
        then Ok values else Error "duplicate display field"
    | _ -> Error "fields: expected object" in
  let* evidence = list evidence_of_json (field f "evidence") in
  let* related_ids = list (text "related_ids") (field f "related_ids") in
  Ok { id; lane_id; kind; title; observed_at; subject_id; clock; actor;
       fields; evidence; related_ids }
let coverage_to_json (c : coverage) =
  `Assoc ["source_id", string c.source_id; "incarnation", string c.incarnation;
    "cursor", Json_encode.option string c.cursor; "complete", `Bool c.complete;
    "detail", Json_encode.option string c.detail]
let coverage_of_json json =
  let* f = Json_decode_fields.object_fields ~context:"coverage"
    ~required:["source_id"; "incarnation"; "cursor"; "complete"; "detail"] json in
  let* source_id = text "source_id" (field f "source_id") in
  let* incarnation = text "incarnation" (field f "incarnation") in
  let* cursor = nullable (text "cursor") (field f "cursor") in
  let* complete = match field f "complete" with `Bool b -> Ok b | _ -> Error "complete: expected bool" in
  let* detail = nullable (text "detail") (field f "detail") in
  Ok { source_id; incarnation; cursor; complete; detail }
let output_fields (o : output) =
  ["rows", `List (List.map row_to_json o.rows);
   "coverage", `List (List.map coverage_to_json o.coverage)]
let output_to_json (o : output) = `Assoc (output_fields o)
let output_of_json json =
  let* f = Json_decode_fields.object_fields ~context:"output" ~required:["rows"; "coverage"] json in
  let* rows = list row_of_json (field f "rows") in
  let* coverage = list coverage_of_json (field f "coverage") in
  let ids = List.map (fun (r : row) -> r.id) rows in
  if List.length ids <> List.length (List.sort_uniq String.compare ids)
  then Error "duplicate row identity in one observation"
  else Ok { rows; coverage }
let phase_to_json = function
  | Attached -> `Assoc ["kind", string "attached"]
  | Observing -> `Assoc ["kind", string "observing"]
  | Failed message -> `Assoc ["kind", string "failed"; "message", string message]
  | Detaching -> `Assoc ["kind", string "detaching"]
  | Detached -> `Assoc ["kind", string "detached"]
let phase_of_json = function
  | `Assoc ["kind", `String "attached"] -> Ok Attached
  | `Assoc ["kind", `String "observing"] -> Ok Observing
  | `Assoc ["kind", `String "detaching"] -> Ok Detaching
  | `Assoc ["kind", `String "detached"] -> Ok Detached
  | `Assoc fields ->
      let* f = Json_decode_fields.object_fields ~context:"Lane phase"
        ~required:["kind"; "message"] (`Assoc fields) in
      (match field f "kind", field f "message" with
       | `String "failed", `String message -> Ok (Failed message)
       | _ -> Error "invalid Lane phase")
  | _ -> Error "invalid Lane phase"
let output_selection_to_json = function
  | All_lanes -> `Assoc ["all_lanes", `Bool true]
  | Selected_lanes lanes -> `Assoc ["lanes", strings lanes]
let output_selection_of_json = function
  | `Assoc ["all_lanes", `Bool true] -> Ok All_lanes
  | `Assoc ["lanes", values] ->
      let* lanes = list (text "lane") values in
      if lanes = [] || List.compare_lengths lanes (List.sort_uniq String.compare lanes) <> 0
      then Error "a named output requires nonempty distinct lanes"
      else Ok (Selected_lanes lanes)
  | _ -> Error "invalid named output selection"
let select_output ~instance_id selection (output : output) =
  match selection with
  | All_lanes -> output
  | Selected_lanes lanes ->
      let identities = List.map (fun lane -> instance_id ^ "/" ^ lane) lanes in
      {output with rows=List.filter (fun (row:row) -> List.mem row.lane_id identities) output.rows}
let output_ports_to_json ports =
  `Assoc (List.map (fun (id, selection) -> id, output_selection_to_json selection) ports)
let selected_rows ~instance_id selection (rows : row list) =
  match selection with
  | All_lanes -> rows
  | Selected_lanes lanes ->
      let identities = List.map (fun lane -> instance_id ^ "/" ^ lane) lanes in
      List.filter (fun (row : row) -> List.mem row.lane_id identities) rows
let observation_prefix = Lane_worker_reply.observation_prefix
let renumbered_rows ~instance_id ~from ~seq (rows : row list) =
  let stored = observation_prefix ~instance_id from in
  let prefix = observation_prefix ~instance_id seq in
  let renumber id =
    if String.starts_with ~prefix:stored id
    then prefix ^ String.sub id (String.length stored) (String.length id - String.length stored)
    else id in
  List.map (fun (row : row) ->
    { row with id = renumber row.id; related_ids = List.map renumber row.related_ids }) rows
let same_row (a : row) (b : row) =
  (* Every field is named here, so a field added to [row] stops the build
     until it is compared below. [observed_at] is when the row was looked at:
     a package may stamp it on every observation of a world that did not
     change. *)
  let ({ id; lane_id; kind; title; observed_at = _; subject_id; clock; actor;
         fields; evidence; related_ids } : row) = a in
  String.equal id b.id && String.equal lane_id b.lane_id && kind = b.kind
  && String.equal title b.title && String.equal subject_id b.subject_id
  && clock = b.clock && actor = b.actor
  && Yojson.Safe.equal (`Assoc fields) (`Assoc b.fields)
  && evidence = b.evidence && related_ids = b.related_ids
let changed_outputs ~instance_id (ports : output_ports) ~committed ~next =
  List.filter_map (fun (id, selection) ->
    let select = selected_rows ~instance_id selection in
    if List.equal same_row (select committed) (select next) then None else Some id) ports
let package_to_json (p : package) =
  (* Every field is named here, so a field added to [package] stops the build
     until it is written below. A declaration revision and
     [same_execution_package] see a package only through this value. *)
  let ({ id = _; revision = _; title = _; ui_category = _; contributions = _; execution = _;
         worker_service = _; command = _; directory = _; action_tool = _; state_storage = _;
         tool_invocation = _; tool_callers = _; replacement_check = _; exported_tools = _; read_tools = _; tool_hooks = _; outputs = _;
         refresh_policy = _; model_access = _; binding_schema = _; presentation = _;
         skills_directory = _; exact_outputs = _; operator_asks = _; web_search = _;
         shared_storage = _; host_request_listing = _ } : package) = p in
  (* runtime, command_lookup, exact_outputs, operator_asks, read_tools, tool_callers and
     host_request_pages are written only when they differ from what a package without
     the key means, so such a package keeps its revision. *)
  let runtime, image, resources = match p.execution with
    | Container container ->
        (match container.runtime with Docker -> []
          | Apple_container -> ["runtime", string (runtime_to_string container.runtime)]),
        ["image", string container.image],
        `Assoc ["cpus", `Float container.resources.cpus;
          "memory_bytes", `Intlit (Int64.to_string container.resources.memory_bytes);
          "pids", Json_encode.option (fun value -> `Int value) container.resources.pids;
          "max_reply_bytes", `Int container.resources.max_reply_bytes]
    | Host_process specification ->
        ["runtime", string "host_process"]
        @ (match specification.command_lookup with As_written -> []
           | Beside_masc -> ["command_lookup", string "beside_masc"]),
        [],
        `Assoc ["max_reply_bytes", `Int specification.max_reply_bytes] in
  `Assoc (runtime
    @ (match p.ui_category with None -> []
       | Some category -> ["ui_category", Lane_addon_category.to_json category])
    @ (match p.worker_service with
       | Mcp_tools -> []
       | Browser_service backend ->
         ["service", string "browser"; "browser_backend", string (Browser_lane.Backend.to_wire backend)])
    @ (match p.tool_hooks with [] -> [] | hooks ->
      ["tool_hooks", strings (List.map (function
        | Validate_input -> "validate_input" | Validate_output -> "validate_output") hooks)])
    @ (match p.exact_outputs with [] -> []
      | outputs -> ["exact_outputs", `Assoc (List.map (fun output -> output.name,
          `Assoc ((match output.description with None -> [] | Some words -> ["description", string words])
            @ (match output.route with Lane_or_patch -> [] | Patch_only -> ["route", string "patch"])
            @ ["schema",output.schema;"request_schema",`Bool (match output.request_schema with
            | Package_schema_only -> false | Consumer_request_schema -> true)])) outputs)])
    @ (if p.operator_asks then ["operator_asks", `Bool true] else [])
    @ (if p.web_search then ["web_search", `Bool true] else [])
    @ (if p.shared_storage then ["shared_storage", `Bool true] else [])
    @ (match p.host_request_listing with
       | One_answer -> []
       | Pages -> ["host_request_pages", `Bool true])
    @ (match p.replacement_check with
       | None -> []
       | Some check ->
           ["replacement_check", `Assoc [
             "read", string check.read_tool; "scope", string check.scope_field;
             "revision", string check.revision_field; "tools", strings check.checked_tools]])
    @ (match p.read_tools with [] -> [] | names -> ["read_tools", strings names])
    @ (match p.tool_callers with
       | Any_caller -> []
       | Keeper_only -> ["tool_callers", string "keeper"]
       | Keeper_with_mac_apps -> ["tool_callers", string "keeper_with_mac_apps"])
    @ ["id", string p.id; "revision", string p.revision; "title", string p.title;
    "contributions", strings (List.map (function Observe -> "observe" | Derive -> "derive" | Act -> "act") p.contributions);
    ] @ image @ ["command", strings p.command; "directory", string p.directory;
    "action_tool", Json_encode.option string p.action_tool;
    "state_storage", `String (match p.state_storage with Ephemeral -> "ephemeral" | Persistent -> "persistent");
    "tool_invocation", `String (match p.tool_invocation with Direct -> "direct" | Host_context -> "host_context");
    "exported_tools", strings p.exported_tools;
    "outputs", output_ports_to_json p.outputs;
    "refresh_policy", `String (match p.refresh_policy with Every_hint -> "every_hint" | Source_changes -> "source_changes");
    "model_access", `String (match p.model_access with Model_disabled -> "disabled" | Host_sampling -> "host_sampling");
    "binding_schema", Json_encode.option Fun.id p.binding_schema;
    "presentation", Lane_addon_presentation.to_json p.presentation;
    "skills_directory", (match p.skills_directory with None -> `Null
      | Some path -> string (Skill_resource_path.to_string path));
    "resources", resources])
(* The worker inputs a declaration revision names: every package field except
   the navigation category, with object keys sorted. A schema saved with its
   keys in another order is the same inputs. *)
let execution_package_json package =
  Yojson.Safe.sort (package_to_json {package with ui_category=None})
let execution_package_revision package =
  execution_package_json package |> Yojson.Safe.to_string |> Agent_core_sha256.digest_string
let same_execution_package left right =
  Yojson.Safe.equal (execution_package_json left) (execution_package_json right)
