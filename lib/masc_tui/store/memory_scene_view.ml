open Masc_tui_core
open Masc_tui_protocol
module Wire = Wire_wardrobe
module Work = Work_store

let view (m : Model.t) =
  match m.work.wardrobe_scene, m.work.wardrobe with
  | Some scene, Some (target, _) when
      Nav.equal_workspace m.nav.workspace Nav.Keepers
      && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_work_sandbox
      && (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
      && Option.is_none (Model.active_inspector m) && Option.is_none m.nav.overlay
      && not (Model.sidebar_has_focus m)
      && not (Board_recovery.shown ~keeper:target.keeper m.knowledge.board_recovery)
      && Model.selected_keeper_name m = Some target.keeper
      && Model.wardrobe_target ~keeper:target.keeper m = Some target
      && Rbac.is_allowed m.auth_session Rbac.Workspace_read -> Some (target, scene)
  | _ -> None

let update (m : Model.t) request state cmds =
  {m with work = {m.work with memory_scene = Some (request, state)}}, cmds

let refresh (m : Model.t) =
  match view m with
  | None -> m, []
  | Some (target, scene) ->
      let generation = m.work.scene_generation + 1 in
      let request : Wire.scene_request = { target; scene; generation } in
      let state = match m.work.memory_scene with
        | Some (held, state) when held.target = target && held.scene = scene ->
            (match state with
             | Work.Painted_scene (r, pixels) | Revalidating_scene (r, pixels) -> Work.Revalidating_scene (r, pixels)
             | Loading_scene (Drawing r | Rechecking r) | Other_painter (r, _) -> Work.Loading_scene (Rechecking r)
             | Loading_scene (Checking | Fetching_image _) | Scene_error _ | Uncertain_scene | Empty_scene ->
                 Work.Loading_scene Checking)
        | Some _ | None -> Work.Loading_scene Checking in
      {m with work = {m.work with scene_generation = generation; memory_scene = Some (request, state)}},
      [Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_memory_scene request }]

let reconcile ~(before : Model.t) (m : Model.t) =
  let close () =
    {m with work = {m.work with memory_scene = None; wardrobe_scene = None}}, [] in
  if Option.is_none m.work.wardrobe_scene && Option.is_none m.work.memory_scene then m, []
  else if not (Epoch.equal before.epoch m.epoch)
      || Rbac.session_identity_changed ~prev:before.auth_session ~next:m.auth_session then close ()
  else match view m, m.work.memory_scene with
  | None, _ -> close ()
  | Some (target, _), Some (held, _) when held.target <> target -> close ()
  | Some (_, scene), Some (held, _) when held.scene = scene -> m, []
  | Some _, _ -> refresh m

let tick ~now (m : Model.t) =
  match m.work.memory_scene with
  | Some (_, Work.Other_painter (_, recheck)) when Clock.Mono.compare now recheck >= 0 -> refresh m
  | Some (_, (Other_painter _ | Loading_scene _ | Empty_scene | Uncertain_scene
             | Scene_error _ | Painted_scene _ | Revalidating_scene _)) | None -> m, []

let current (m : Model.t) (request : Wire.scene_request) =
  match m.work.memory_scene with
  | Some (held, state) when held = request && view m = Some (request.target, request.scene) -> Some state
  | _ -> None

let error_code = function
  | Msg.Http_error {body; _} ->
      (match Yojson.Safe.from_string body with
       | `Assoc fields ->
           (match List.assoc_opt "error" fields with Some (`String code) -> Some code | _ -> None)
       | _ -> None
       | exception Yojson.Json_error _ -> None)
  | Transport _ | Workspace_mismatch _ | Decode_error _ -> None

let failure m request error =
  match error_code error with
  | Some "scene_changed" -> refresh m
  | Some "generation_outcome_unknown" -> update m request Work.Uncertain_scene []
  | Some ("generator_unavailable" | "personal_generator_unavailable") ->
      update m request (Work.Scene_error (Say.make ~ko:"설정된 이미지 모델을 사용할 수 없습니다."
        ~en:"The configured image model is unavailable.")) []
  | Some _ | None -> update m request (Work.Scene_error (Msg.http_error_summary error)) []

let waiting ~now m request revision =
  update m request (Work.Other_painter (revision, Clock.Mono.after_s now 3.)) []

let metadata ~now m request result =
  let publish stage = function
    | Wire.Scene_empty -> update m request Work.Empty_scene []
    | Scene_unknown _ -> update m request Work.Uncertain_scene []
    | Scene_working revision -> waiting ~now m request revision
    | Scene_ready revision ->
        (match stage with
         | Work.Drawing expected when revision <> expected -> refresh m
         | Checking | Rechecking _ | Drawing _ | Fetching_image _ ->
             update m request (Work.Loading_scene (Fetching_image revision))
               [Cmd.Http_get {epoch = m.epoch; req = Cmd.Get_memory_scene_image (request, revision)}])
    | Scene_missing revision ->
        let req = Cmd.Post_memory_scene (request, revision) in
        (match stage with
         | Work.Rechecking old when revision = old -> update m request Work.Uncertain_scene []
         | (Checking | Rechecking _) when Rbac_policy.can_post m.auth_session req ->
             update m request (Work.Loading_scene (Drawing revision)) [Cmd.Http_post {epoch = m.epoch; req}]
         | Checking | Rechecking _ ->
             update m request (Work.Scene_error
               (Say.make ~ko:"기억 풍경 생성 권한 필요" ~en:"Permission to paint this memory is required")) []
         | Drawing _ | Fetching_image _ -> update m request Work.Uncertain_scene [])
  in
  match current m request with
  | Some (Work.Revalidating_scene (previous, pixels)) ->
      (match result with
       | Ok (Wire.Scene_ready r) when String.equal previous r -> update m request (Work.Painted_scene (r, pixels)) []
       | Ok ((Scene_ready _ | Scene_missing _ | Scene_empty | Scene_working _ | Scene_unknown _) as descriptor) ->
           publish Work.Checking descriptor
       | Error err -> failure m request err)
  | Some (Work.Loading_scene ((Checking | Rechecking _ | Drawing _) as stage)) ->
      (match result with
       | Ok descriptor -> publish stage descriptor
       | Error error ->
           (match stage with
            | Work.Drawing revision ->
                (match error with
                 | Msg.Transport _ -> waiting ~now m request revision
                 | Http_error _ when error_code error = Some "generation_in_progress" ->
                     waiting ~now m request revision
                 | Http_error _ | Decode_error _ | Workspace_mismatch _ -> failure m request error)
            | Checking | Rechecking _ | Fetching_image _ -> failure m request error))
  | Some (Loading_scene (Fetching_image _) | Painted_scene _ | Other_painter _
         | Scene_error _ | Uncertain_scene | Empty_scene) | None -> m, []

let image m request revision result =
  match current m request with
  | Some (Work.Loading_scene (Fetching_image expected)) when String.equal revision expected ->
      (match result with
       | Ok pixels -> update m request (Work.Painted_scene (revision, pixels)) []
       | Error err -> failure m request err)
  | Some (Loading_scene (Checking | Rechecking _ | Drawing _ | Fetching_image _) | Painted_scene _
         | Revalidating_scene _ | Other_painter _ | Scene_error _ | Uncertain_scene | Empty_scene) | None -> m, []
