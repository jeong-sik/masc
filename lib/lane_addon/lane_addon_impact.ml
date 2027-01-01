module Package = Lane_addon_types
module Installation = Lane_addon_config
module Presentation = Lane_addon_presentation
module Sources = Lane_addon_sources
module Hook = Lane_webhook_config

type kind =
  | Input | Output | Action | Tool | Screen | Page | Endpoint | External
  | Patch_in | Patch_out | Patch | Consumer | Storage | Capability

type change = Provided | Dependent | Retained
type item = { kind : kind; name : string; detail : string option; change : change }

let kind_name = function
  | Input -> "input" | Output -> "output" | Action -> "action" | Tool -> "tool"
  | Screen -> "screen" | Page -> "page" | Endpoint -> "endpoint" | External -> "external"
  | Patch_in -> "patch_in" | Patch_out -> "patch_out" | Patch -> "patch"
  | Consumer -> "consumer" | Storage -> "storage" | Capability -> "capability"

let effect_name = function
  | Provided -> "provided" | Dependent -> "dependent" | Retained -> "retained"

let item ?detail ?(change = Provided) kind name = { kind; name; detail; change }

let json ~identity ~complete items =
  let encode entry =
    `Assoc [ "kind", `String (kind_name entry.kind); "name", `String entry.name;
             "detail", Json_encode.string_opt entry.detail;
             "effect", `String (effect_name entry.change) ]
  in
  `Assoc (identity @ ["complete", `Bool complete; "items", `List (List.map encode items)])

let ports inputs outputs =
  List.map (item Patch_in) inputs @ List.map (item Patch_out) outputs

(* The form takes its field names from the schema. Values from bindings,
   defaults and examples never become part of this response. *)
let fields = function
  | Some (`Assoc schema) ->
      (match List.assoc_opt "properties" schema with
       | Some (`Assoc props) ->
           List.filter_map (fun (name, field) ->
             match field with
             | `Assoc attrs when List.assoc_opt "maxItems" attrs = Some (`Int 0) -> None
             | _ when String.trim name = "" -> None
             | _ -> Some (item Input name ~detail:"설정 항목")) props
       | Some _ | None -> [])
  | Some _ | None -> []

let features (p : Package.package) =
  let optional enabled name = if enabled then [item Capability name] else [] in
  (match p.worker_service with
   | Browser_service _ -> [item Screen "브라우저 연결과 탭"]
   | Mcp_tools -> [])
  @ (match p.state_storage with
     | Persistent -> [item Storage ~change:Retained "워커 저장 데이터"]
     | Ephemeral -> [])
  @ optional p.operator_asks "운영자에게 질문"
  @ optional p.web_search "웹 검색"
  @ optional p.shared_storage "공유 폴더 요청"
  @ optional (Option.is_some p.skills_directory) "Skill"
  @ (match p.model_access with
     | Host_sampling -> [item Capability "모델 호출 요청"]
     | Model_disabled -> [])
  @ List.map (function
      | Package.Validate_input -> item Capability "도구 입력 검사"
      | Validate_output -> item Capability "도구 출력 검사") p.tool_hooks

let package_items (p : Package.package) =
  let output (name, selection) =
    let detail = match selection with
      | Package.All_lanes -> "전체 레인"
      | Selected_lanes lanes -> String.concat ", " lanes
    in
    item Output name ~detail
  in
  let exact (e : Package.exact_output) =
    let source = match e.route with Package.Lane_or_patch -> "모델 응답" | Package.Patch_only -> "패치의 walk 응답" in
    item Output e.name ~detail:(match e.description with
      | None -> source | Some text -> source ^ " · " ^ text)
  in
  let tool name =
    let detail = match p.worker_service with
      | Browser_service _ -> "브라우저 내부 호출"
      | Mcp_tools -> if List.mem name p.read_tools then "읽기 전용으로 선언" else "MCP" in
    item Tool name ~detail
  in
  let reading (r : Presentation.reading) =
    let field = String.concat " / " (r.lane_id :: r.path) in
    let detail = match r.format with
      | Url -> "웹 페이지 · " ^ field
      | Text | Boolean | Number | Json -> field in
    item Screen r.label ~detail
  in
  let action (a : Presentation.row_action) =
    item Screen a.label ~detail:(a.lane_id ^ " · 행 명령")
  in
  let declared_ports =
    if Hook.is_dynamic_port_package p.id then
      [item Capability "웹훅 연결별 입출력"]
    else List.map output p.outputs @ List.map (item Action) (Option.to_list p.action_tool)
  in
  fields p.binding_schema @ declared_ports @ List.map exact p.exact_outputs
  @ List.map tool p.exported_tools
  @ List.map reading p.presentation.readings @ List.map action p.presentation.actions
  @ features p

let preview package =
  let inputs, outputs = Patchbay_addon_impact.preview package in
  json ~identity:[] ~complete:true
    (item Screen "Add-on 메뉴" :: package_items package @ ports inputs outputs)

let source = function
  | Sources.Snapshot_file {id; _} -> item Input id ~detail:"파일"
  | Msx_capture {id} -> item Input id ~detail:"MSX"
  | Dos_capture {id} -> item Input id ~detail:"DOS"
  | Browser_document {id; installation_id; _} ->
      item Input id ~detail:("브라우저 · " ^ installation_id)
  | Lane_output {id; installation_id; output_id} ->
      item Input id ~detail:(String.concat " / " (installation_id :: Option.to_list output_id))

let record = function
  | Lane_addon_records.Board {source_id; _} -> item Input source_id ~detail:"Board"
  | Repository {source_id; _} -> item Input source_id ~detail:"저장소"
  | Wiki {source_id} -> item Input source_id ~detail:"Wiki"
  | Github_pulls {source_id; _} -> item Input source_id ~detail:"GitHub PR"
  | World {source_id; source} ->
      let detail = match source with
        | Lane_addon_records_world.Artifacts _ -> "Artifact"
        | Tasks -> "Task"
        | Goals -> "Goal"
        | World_memory -> "World Memory" in
      item Input source_id ~detail

let bindings ~operator (d : Installation.declaration) =
  match Sources.parse d.binding, Lane_addon_records.grants_of_binding d.binding with
  | Ok sources, Ok (_ :: _) when not operator -> List.map source sources, false
  | Ok sources, Ok records -> List.map source sources @ List.map record records, true
  | Error _, _ | Ok _, Error _ -> [], false

(* A named Lane output is local to a run. A browser document names the
   browser installation across runs. Never use package identity for either. *)
let dependents (d : Installation.declaration) peers =
  let collect (items, complete) (peer : Installation.declaration) =
    if String.equal peer.id d.id then items, complete else
    let link name =
      item Consumer peer.id ~change:Dependent ~detail:("Add-on · " ^ name)
    in
    let used_by = function
      | Sources.Lane_output {id; installation_id; output_id}
        when String.equal d.id installation_id && String.equal d.run_id peer.run_id ->
          Some (link (String.concat " → " (Option.to_list output_id @ [id])))
      | Browser_document {id; installation_id; _} when String.equal d.id installation_id ->
          Some (link id)
      | Msx_capture {id} when List.mem (Machine_lane.screen_tool_name Machine_lane.Msx) d.package.exported_tools ->
          Some (link id)
      | Dos_capture {id} when List.mem (Machine_lane.screen_tool_name Machine_lane.Dos) d.package.exported_tools ->
          Some (link id)
      | Lane_output _ | Browser_document _ | Snapshot_file _ | Msx_capture _ | Dos_capture _ -> None
    in
    match Sources.parse peer.binding with
    | Error _ -> items, false
    | Ok sources -> List.rev_append (List.filter_map used_by sources) items, complete
  in
  let items, complete = List.fold_left collect ([], true) peers in
  List.rev items, complete

(* Outbound paths and queries can carry credentials. Only the origin of
   the destination is displayed. An inbound path is generated by the host. *)
let webhook ~operator ~installation_id (hook : Hook.t) =
  let protocol = Hook.protocol_to_string hook.protocol in
  match hook.direction with
  | Inbound {output_id} ->
      let port = item Output output_id ~detail:("Webhook · " ^ protocol) in
      if not operator then [port] else
      let path = Hook.endpoint_path ~installation_id ~binding_id:hook.id in
      [port; item Endpoint ("POST " ^ path) ~detail:("→ " ^ output_id)]
  | Outbound {action_id; destination} ->
      let port = item Action action_id ~detail:("Webhook · " ^ protocol) in
      if not operator then [port] else
      let uri = Uri.of_string destination in
      let origin = Uri.make ?scheme:(Uri.scheme uri) ?host:(Uri.host uri) ?port:(Uri.port uri) () in
      [port; item External (Uri.to_string origin) ~detail:(action_id ^ " · 경로와 매개변수 숨김")]

(* Pick the observation first. An older address must not reappear when
   the worker withdraws a page or reports conflicting values at one time. *)
let current_value ~lane_id rows =
  let newer current (row : Package.row) =
    if row.kind <> Value || not (String.equal row.lane_id lane_id) then current
    else match current with
    | Some (at, _) when row.observed_at < at -> current
    | Some (at, _) when Float.equal row.observed_at at -> Some (at, None)
    | None | Some _ -> Some (row.observed_at, Some row)
  in
  Option.bind (List.fold_left newer None rows) snd

let pages (package : Package.package) = function
  | None -> []
  | Some (instance_id, (output : Package.output)) ->
      let page (spec : Presentation.reading) =
        match spec.format with
        | Text | Number | Boolean | Json -> None
        | Url ->
            let lane_id = instance_id ^ "/" ^ spec.lane_id in
            Option.bind (current_value ~lane_id output.rows) (fun row ->
                match Presentation.value spec (`Assoc row.fields) with
                | Ok (`String url) -> Some (item Page url ~detail:spec.label)
                | Ok _ | Error _ -> None)
      in
      List.filter_map page package.presentation.readings

let identity (d : Installation.declaration) =
  ["installation_id", `String d.id;
   "source_revision", `String (Agent_core_sha256.to_hex d.source_revision);
   "desired_revision", `String d.revision]

let installed d ~complete items =
  json ~identity:(identity d) ~complete
    (items @ [item Storage "실행 기록과 로그" ~change:Retained])

let unresolved (d : Installation.declaration) =
  installed d ~complete:false (package_items d.package)

let installation ~(declaration : Installation.declaration) ~peers ~observation
    ~(patchbay : Patchbay_addon_impact.t) ~subscriptions ~schedules ~operator ~complete =
  let d = declaration in
  let inputs, inputs_read = bindings ~operator d in
  let consumers, peers_read = dependents d peers in
  let subscribed (s : Lane_addon_subscription.subscription) =
    if String.equal s.installation_id d.id && String.equal s.run_id d.run_id then
      Some (item Consumer s.keeper_name ~change:Dependent ~detail:("구독 · " ^ s.output_id))
    else None
  in
  let schedule id = item Consumer id ~change:Dependent ~detail:"예약" in
  let patch (p : Patchbay_addon_impact.reference) =
    item Patch p.name ~change:Dependent ~detail:p.detail
  in
  let menu = item Screen d.package.title
      ~detail:("#/lanes/addons/" ^ Uri.pct_encode d.id) in
  installed d ~complete:(complete && inputs_read && peers_read && patchbay.complete)
    ([menu] @ pages d.package observation @ inputs @ package_items d.package
     @ List.concat_map (webhook ~operator ~installation_id:d.id) d.webhooks
     @ ports patchbay.inputs patchbay.outputs
     @ List.map patch patchbay.references @ consumers
     @ List.filter_map subscribed subscriptions @ List.map schedule schedules)
