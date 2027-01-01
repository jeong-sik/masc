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

type batch = Queue_wakes | Document of Item.t | Patchbay_wakes | Addon_actions | Models

(* Use one partition of the file for both the preview and the write. The
   caller's choice names the rows. Its order never determines what runs first. *)
let batches (file : Workflow.t) ~item ~name chosen =
  let models, rest = List.partition (fun row -> item row = Item.Runtime) chosen in
  let schedules, documents = List.partition (fun row -> item row = Item.Schedules) rest in
  let actions, schedules =
    List.partition (fun row ->
      List.exists (fun (a : Workflow.action) -> String.equal (name row) a.schedule_id) file.actions)
      schedules
  in
  let before, after =
    List.partition (fun row ->
      List.exists (fun (route : Workflow.schedule) ->
        String.equal (name row) route.id &&
        match route.delivery with Queue _ -> true | Patchbay -> false)
        file.schedules) schedules
  in
  let settings =
    List.map (fun key -> Document key, List.filter (fun row -> item row = key) documents) Item.all
  in
  (Queue_wakes, before) :: settings @ [ Patchbay_wakes, after; Addon_actions, actions; Models, models ]
  |> List.filter (fun (_, rows) -> rows <> [])
;;

let in_save_order file rows =
  let key = function
    | Queue_wakes -> "queue_wakes"
    | Document item -> Item.to_string item
    | Patchbay_wakes -> "patchbay_wakes"
    | Addon_actions -> "addon_schedules"
    | Models -> Item.to_string Item.Runtime
  in
  batches file rows ~item:(fun (row : Plan.row) -> row.item)
    ~name:(fun row -> Settings_bundle.Document_name.to_string row.name)
  |> List.concat_map (fun (batch, rows) -> List.map (fun row -> key batch, row) rows)
;;

let apply ~config ~agent ~keeper_caller (file : Workflow.t) chosen =
  (* A return to the queue precedes any removal. Each patch check sees
     earlier writes and their failures under the patch lock. *)
  let before_replace_patch ~existing ~candidate =
    protect (Routes.before_replace_patch ~config ~keeper_caller)
      (Outputs.before_replace_patch ~config) ~existing ~candidate
  in
  batches file chosen ~item:(fun (row : Apply.chosen) -> row.item) ~name:(fun row -> row.name)
  |> List.concat_map (fun (batch, selected) ->
    match batch with
    | Queue_wakes | Patchbay_wakes ->
      Routes.apply ~config ~agent ~keeper_caller file.schedules selected
    | Document _ ->
      Apply.apply ~before_replace_patch ~config ~agent ~keeper_caller
        ~bundled_skills:[] file.documents selected
    | Addon_actions -> Actions.apply ~config ~agent ~keeper_caller file.actions selected
    | Models -> Outputs.apply ~config ~agent file.outputs selected)
;;
