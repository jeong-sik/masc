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
  let* schedules =
    if routes = [] then Ok [] else Routes.export ~config ~keeper_caller
  in
  let* toml = Workflow.render { documents = receipt.bundle; schedules } in
  let omitted =
    List.fold_left (fun n (row : Settings_bundle.left_out) ->
      match row.reason with Persons_own -> n + 1 | Not_recognized -> n)
      0 receipt.bundle.left_out
  in
  Ok { toml; omitted; lock_warnings = receipt.lock_warnings }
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
