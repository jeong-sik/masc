module Rules = Server_workflow_model_rules
module Walks = Server_workflow_walks
module Store = Server_workflow_store
module Schema = Runtime_schema
module Projection = Runtime_config_projection
module Edit = Runtime_models_edit
module Commit = Runtime_models_commit
module Apply = Server_settings_apply
module Plan = Server_settings_plan
open Result.Syntax

let label = "runtime.addon_exact_lanes"

type source =
  { observation : Projection.config_observation
  ; document : Otoml.t
  ; config : Schema.config
  ; rules : Rules.t list
  }

let read ~config =
  let runtime_config_path =
    Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:config.Workspace.base_path in
  let* observation = Runtime_config_file.load_config_observation ~runtime_config_path () in
  (* A syntax diagnostic can quote any line of the runtime file. *)
  let unread _ = "runtime.toml을 읽을 수 없습니다. 모델 설정에서 원본을 확인하세요." in
  let* document = Otoml.Parser.from_string_result observation.source_text |> Result.map_error unread in
  let* config = Runtime_toml.parse_toml document |> Result.map_error unread in
  let+ rules = Rules.of_source document in
  { observation; document; config; rules }
;;

let shared ~purpose ~config (rule : Rules.t) =
  Store.shared_addon ~purpose ~config ~installation_id:rule.lane.declaration_id
;;

let export ~config =
  let* source = read ~config in
  let+ rows = Masc_result_list.map (fun rule ->
    let+ visible = shared ~purpose:Store.Listing ~config rule in
    if visible then Some rule else None) source.rules in
  let visible = List.filter_map Fun.id rows in
  visible, List.length rows - List.length visible
;;

type choice =
  { lane : Schema.addon_lane
  ; run_id : string
  ; enabled : bool
  ; patch_only : bool
  }

type choices = { available : choice list; unreadable : int }

let choices ~config =
  let* source = read ~config in
  let rack = Walks.read ~config ~patches:(lazy (Store.active_patches ~config)) in
  (* Check each installation once per request. An ambiguous owner withholds
     every output of that installation, including its names, from a draft. *)
  let rec collect checked acc = function
    | [] -> Ok { acc with available = List.rev acc.available }
    | ({ Edit.owner = Schema.Builtin _; _ } : Edit.job) :: rest -> collect checked acc rest
    | { Edit.owner = Schema.Addon lane; enabled; _ } :: rest ->
      let* selected = Walks.selected_output rack lane in
      match selected with
      | Some (d, route) when d.enabled ->
        let installation_id = lane.declaration_id in
        let visible, checked =
          match List.assoc_opt installation_id checked with
          | Some result -> result, checked
          | None ->
            let result = Store.shared_addon ~purpose:Store.Listing ~config ~installation_id in
            Result.iter_error (fun reason ->
              let detail = Secret_patterns.redact_text reason
                  |> String_util.utf8_safe ~max_bytes:240 ~suffix:"..."
                  |> String_util.to_string in
              Log.Server.warn "workflow output list could not verify the owner of %S (%S)"
                installation_id detail) result;
            result, (installation_id, result) :: checked
        in
        let next = match visible with
          | Ok true ->
            let patch_only = match route with Lane_addon_types.Patch_only -> true | Lane_or_patch -> false in
            let item = { lane; run_id = d.run_id; enabled; patch_only } in
            { acc with available = item :: acc.available }
          | Ok false -> acc
          | Error _ -> { acc with unreadable = acc.unreadable + 1 }
        in
        collect checked next rest
      | Some _ | None -> collect checked acc rest
  in
  collect [] { available = []; unreadable = 0 } (Edit.stated_jobs source.config)
;;

let mentions rules lane =
  List.exists (fun (rule : Rules.t) -> Schema.equal_addon_lane rule.lane lane) rules
;;

let effects rack ~stored (rule : Rules.t) =
  match rule.route with
  | Rules.Patchbay { run_id } ->
    let+ text, seen = Walks.handoff rack rule.lane ~run_id in
    Some text, seen
  | Model _ ->
    let+ revision = Walks.model_revision rack rule.lane ~assigned:(mentions stored rule.lane) in
    None, (match revision with Some id -> `String id | None -> `Null)
;;

let refusals rows = String.concat "\n" (List.map Runtime_models_wire.refusal_text rows)

type comparison =
  { observation : Projection.config_observation
  ; changes : Edit.change list
  ; seen : string
  ; standing : Plan.standing
  }

let check_owners ~config ~purpose rules =
  if rules = [] then Error "파일에 모델 배정이 없습니다."
  else Masc_result_list.iter (fun rule ->
    let* permitted = shared ~purpose ~config rule in
    if permitted then Ok () else Error "개인 소유 Add-on의 모델 배정은 변경할 수 없습니다.") rules
;;

let compare_models ~config ~purpose ~patches rules =
  let* () = check_owners ~config ~purpose rules in
  let* source = read ~config in
  let rack = Walks.read ~config ~patches in
  let* routes = Masc_result_list.map (effects rack ~stored:source.rules) rules in
  let* changes = Rules.changes ~source:source.document rules in
  let content = source.observation.source_text in
  let* plan = Edit.plan ~content source.config changes |> Result.map_error refusals in
  let* requested = Rules.render rules in
  let seen =
    let revision = Projection.config_source_revision_to_string source.observation.source_revision in
    `List [ `String revision; `String requested; `List (List.map snd routes) ]
    |> Yojson.Safe.to_string |> Plan.digest in
  let+ standing =
    if String.equal content plan.text then Ok Plan.Same
    else
      let* warnings = Runtime_config_commit.preview_config_text
          ~runtime_config_path:source.observation.path plan.text in
      (* Diff only the named output tables. Even the context lines around
         those tables in the real document can hold credentials. *)
      let+ before = Rules.render (List.filter (fun (r : Rules.t) ->
        mentions rules r.lane) source.rules) in
      let comments =
        if plan.comments_lost then ["다시 쓰는 모델 배정 안의 주석은 사라집니다."] else [] in
      let notes = List.filter_map fst routes @ comments @ warnings in
      let diff = Plan.text_diff ~label ~before ~after:requested in
      Plan.Change { diff = String.concat "\n" (notes @ [diff]) }
  in
  { observation = source.observation; changes; seen; standing }
;;

let before_replace_patch ~config =
  let patches = lazy (Store.active_patches ~config) in
  let models = lazy (let+ source = read ~config in source.rules) in
  Walks.preserve (Walks.read ~config ~patches) ~models
;;

let plan ~config (file : Server_workflow_toml.t) =
  let before = before_replace_patch ~config in
  if file.outputs = [] then Ok ([], before) else
  let+ name = Settings_bundle.Document_name.of_string label
      |> Option.to_result ~none:"invalid name for the model tables" in
  let patches = lazy (Store.projected ~config file.documents) in
  let standing, seen =
    match compare_models ~config ~purpose:Store.Editing ~patches file.outputs with
    | Ok planned -> planned.standing, Some planned.seen
    | Error reason -> Plan.Refused reason, None
  in
  [ { Plan.item = Settings_item.Runtime; name; standing; seen; changes = []; notes = [] } ], before
;;

let save comparison =
  let source = comparison.observation in
  match Commit.edit_models ~runtime_config_path:source.path
          ~expected_source_revision:source.source_revision comparison.changes with
  | Error (Commit.Models_source_conflict _) -> Apply.Conflict
  | Error (Models_refused rows) -> Apply.Refused (refusals rows)
  | Error (Models_edit_failed detail) -> Apply.Refused detail
  | Ok result ->
    let warnings =
      List.map (fun (Projection.Config_lock_release_unconfirmed reason) -> reason)
        result.receipt.lock_warnings @ result.unapplied in
    let warnings = match result.receipt.durability with
      | Projection.Durable -> warnings
      | Durability_unconfirmed { detail } -> detail :: warnings in
    match warnings with
    | [] -> Apply.Written
    | _ :: _ -> Apply.Unconfirmed (String.concat "\n" warnings)
;;

let apply ~config ~agent rules selections =
  let needs_rack = List.exists (fun (rule : Rules.t) ->
    match rule.route with Patchbay _ -> true | Model _ -> false) rules in
  List.map (fun (row : Apply.chosen) ->
    let write ~purpose () =
      let patches = lazy (Store.active_patches ~config) in
      let+ comparison = compare_models ~config ~purpose ~patches rules in
      if not (Option.equal String.equal row.seen (Some comparison.seen)) then Apply.Conflict
      else match comparison.standing with
        | Plan.Same -> Apply.Unchanged
        | Refused reason -> Apply.Refused reason
        | Add | Change _ -> save comparison
    in
    Store.recorded ~config ~agent row (fun () ->
      if not (String.equal row.name label) then Error "이름이 지정된 Add-on 모델 배정만 저장할 수 있습니다."
      else if not needs_rack then write ~purpose:Store.Editing ()
      else
        (* A configuration pass can wait for a container. Let it finish
           before holding the shared rack, then read the owners again. *)
        let* () = check_owners ~config ~purpose:Store.Editing rules in
        let config_root = Patchbay_patch_store.config_root_of config in
        let* result = Patchbay_patch_files.with_lock ~config_root (write ~purpose:Store.Rechecking) in
        result)) selections
;;
