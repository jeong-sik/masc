module Workflow = Server_workflow_toml
module Routes = Server_workflow_schedules
module Outputs = Server_workflow_outputs
module Actions = Server_workflow_actions
module Capture = Server_settings_capture
module Plan = Server_settings_plan
module Apply = Server_settings_apply
module Item = Settings_item
open Result.Syntax

type exported =
  { toml : string
  ; lock_warnings : string list
  ; omitted : int
  ; choices : Server_workflow_schedules.choice list
  }

let export ~config ~keeper_caller items =
  let routes, items = List.partition (fun item -> item = Item.Schedules) items in
  let models, documents = List.partition (fun item -> item = Item.Runtime) items in
  let* () =
    match List.find_opt (fun item -> not (List.mem item Workflow.document_items)) documents with
    | None -> Ok ()
    | Some item -> Error ("unsupported workflow settings: " ^ Item.to_string item)
  in
  let* receipt =
    Capture.capture ~config ~masc_version:(Build_identity.current ()).Build_identity.release_version
      ~bundled_skills:[] documents
    |> Result.map_error Capture.error_to_string
  in
  let* choices, actions =
    if routes = [] then Ok ([], []) else Routes.export ~config ~keeper_caller
  in
  let schedules = List.map (fun (c : Routes.choice) -> c.schedule) choices in
  let* outputs, omitted_outputs =
    if models = [] then Ok ([], 0) else Outputs.export ~config in
  let* toml = Workflow.render { documents = receipt.bundle; schedules; actions; outputs } in
  let omitted =
    List.fold_left (fun n (row : Settings_bundle.left_out) ->
      match row.reason with Persons_own -> n + 1 | Not_recognized -> n)
      omitted_outputs receipt.bundle.left_out
  in
  Ok { toml; omitted; choices; lock_warnings = receipt.lock_warnings }
;;

let draft ~config ~keeper_caller ~patch_id ~wake targets =
  let module Patch = Patchbay_toml in
  let module FC = Patchbay_first_class in
  let* id = Patch.validate_patch_id patch_id in
  let* () = if targets = [] then Error "반복 예약을 고르세요." else Ok () in
  let* here =
    Capture.read_here ~config ~bundled_skills:[] Item.Patches |> Result.map_error Capture.error_to_string
  in
  let name = id ^ Config_dir_resolver.keeper_toml_suffix in
  let* () =
    if List.mem_assoc name here.documents || List.mem name here.persons_own
    then Error "이미 사용 중인 패치 ID입니다. 새 ID를 입력하세요."
    else Ok ()
  in
  let schedules =
    List.map (fun (id, keeper) -> { Workflow.id; keeper; delivery = Workflow.Patchbay; recurrence = None }) targets
  in
  let cable index (route : Workflow.schedule) : Patchbay_signal.cable =
    { id = Printf.sprintf "tick-%d" (index + 1)
    ; from_jack = { owner = FC.Mod_schedule route.id; port = FC.Out_schedule_tick }
    ; to_jack = { target = FC.Mod_keeper route.keeper; port = FC.In_keeper_inbox }
    ; to_members = Every_member
    ; wake
    ; filter = Filter_any
    ; exclude_actor = false
    ; gate = None
    }
  in
  let patch : Patch.patch_doc =
    { id; name = id; description = ""; enabled = true; authority = Shared
    ; archetype = None; cover = None; mounted = []; bays = []; utilities = []
    ; walks = []; judges = []; outside_text = []; cables = List.mapi cable schedules }
  in
  let content = Patch.to_toml_string patch in
  let* patch = Patch.parse_stored ~id content |> Result.map_error Patch.parse_error_to_string in
  let* file = Workflow.make [ Item.Patches, [ name, content ] ] schedules [] [] in
  let* () = Routes.check_draft ~config ~keeper_caller schedules patch in
  Workflow.render file
;;

let protect schedules outputs ~existing ~candidate =
  let* () = schedules ~existing ~candidate in
  outputs ~existing ~candidate
;;

let preview ~config ~keeper_caller (file : Workflow.t) =
  let* rows, schedules = Routes.plan ~config ~keeper_caller file in
  let* actions = Actions.plan ~config ~keeper_caller file.actions in
  let+ outputs, walks = Outputs.plan ~config file in
  let before_replace_patch = protect schedules walks in
  let documents = Plan.plan ~before_replace_patch ~config ~bundled_skills:[] file.documents in
  documents @ rows @ actions @ outputs
;;

let apply ~config ~agent ~keeper_caller (file : Workflow.t) chosen =
  let models, rest =
    List.partition (fun (selection : Apply.chosen) -> selection.item = Item.Runtime) chosen
  in
  let schedules, documents =
    List.partition (fun (selection : Apply.chosen) -> selection.item = Item.Schedules) rest
  in
  let actions, schedules =
    List.partition (fun (s : Apply.chosen) ->
      List.exists (fun (a : Workflow.action) -> String.equal s.name a.schedule_id) file.actions)
      schedules
  in
  let before, after =
    List.partition (fun (s : Apply.chosen) ->
      List.exists (fun (route : Workflow.schedule) ->
        String.equal s.name route.id &&
        match route.delivery with Queue _ -> true | Patchbay -> false)
        file.schedules) schedules
  in
  let change = function
    | [] -> []
    | selected -> Routes.apply ~config ~agent ~keeper_caller file.schedules selected
  in
  (* A return to the queue precedes any removal. Check the actual remaining
     users under the patch lock even if a return was not selected or failed. *)
  let returned = change before in
  (* Each call sees earlier patch writes, including a replacement that
     failed. A preview's projected rack is never used at this boundary. *)
  let before_replace_patch ~existing ~candidate =
    protect (Routes.before_replace_patch ~config ~keeper_caller)
      (Outputs.before_replace_patch ~config) ~existing ~candidate
  in
  let saved = Apply.apply ~before_replace_patch ~config ~agent ~keeper_caller
      ~bundled_skills:[] file.documents documents in
  let handed_off = change after in
  let retimed = Actions.apply ~config ~agent ~keeper_caller file.actions actions in
  let outputs = Outputs.apply ~config ~agent file.outputs models in
  returned @ saved @ handed_off @ retimed @ outputs
;;
