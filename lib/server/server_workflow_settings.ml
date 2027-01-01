module Workflow = Server_workflow_toml
module Routes = Server_workflow_schedules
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
  let routes, documents = List.partition (fun item -> item = Item.Schedules) items in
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
  let* choices =
    if routes = [] then Ok [] else Routes.export ~config ~keeper_caller
  in
  let schedules = List.map (fun (c : Routes.choice) -> c.schedule) choices in
  let* toml = Workflow.render { documents = receipt.bundle; schedules } in
  let omitted =
    List.fold_left (fun n (row : Settings_bundle.left_out) ->
      match row.reason with Persons_own -> n + 1 | Not_recognized -> n)
      0 receipt.bundle.left_out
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
    List.map (fun (id, keeper) -> { Workflow.id; keeper; delivery = Workflow.Patchbay }) targets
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
  let* file = Workflow.make [ Item.Patches, [ name, content ] ] schedules in
  let* () = Routes.check_draft ~config ~keeper_caller schedules patch in
  Workflow.render file
;;

let preview ~config ~keeper_caller (file : Workflow.t) =
  let documents = Plan.plan ~config ~bundled_skills:[] file.documents in
  let+ rows = Routes.plan ~config ~keeper_caller file in
  documents @ rows
;;

let apply ~config ~agent ~keeper_caller (file : Workflow.t) chosen =
  let schedules, documents =
    List.partition (fun (selection : Apply.chosen) -> selection.item = Item.Schedules) chosen
  in
  let saved = Apply.apply ~config ~agent ~keeper_caller ~bundled_skills:[] file.documents documents in
  match schedules with
  | [] -> saved
  | _ :: _ ->
    let routes = Routes.apply ~config ~agent ~keeper_caller file.schedules schedules in
    saved @ routes
;;
