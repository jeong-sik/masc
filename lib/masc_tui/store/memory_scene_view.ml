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
      && not (Sidebar_layout.sidebar_has_focus m)
      && Model.selected_keeper_name m = Some target.keeper
      && Model.wardrobe_target ~keeper:target.keeper m = Some target
      && Rbac.is_allowed m.auth_session Rbac.Workspace_read -> Some (target, scene)
  | _ -> None

let update (m : Model.t) request state cmds =
  {m with work = {m.work with memory_scene = Some (request, state)}}, cmds

let initial = Work.{
  phase = Loading_scene Checking; attempt = None; shown = None; refresh_at = None; rebased_after_eviction = false;
}

let read ?(new_moment = false) ?(recover_eviction = false) (m : Model.t) =
  if not m.terminal_focused then m, [] else
  match view m with
  | None -> m, []
  | Some (target, scene) ->
      let moment, state = match m.work.memory_scene with
        | Some (held, state) when held.target = target && held.scene = scene ->
            if new_moment then None, { initial with shown = state.shown; rebased_after_eviction = recover_eviction }
            else
              let stage = match state.phase with
                | Work.Loading_scene (Drawing r | Rechecking r) | Other_painter (r, _) -> Work.Rechecking r
                | Loading_scene (Checking | Fetching_image _) | Painted_scene
                | Scene_error _ | Empty_scene | Retryable_scene | Uncertain_scene -> Work.Checking in
              held.moment, {state with phase = Work.Loading_scene stage}
        | Some _ | None -> None, initial in
      let generation = m.work.scene_generation + 1 in
      let request : Wire.scene_request = { target; scene; generation; moment } in
      {m with work = {m.work with scene_generation = generation; memory_scene = Some (request, state)}},
      [Cmd.Http_get {epoch = m.epoch; req = Cmd.Get_memory_scene request}]

let refresh m = read m

(* An explicit retry asks for the same edition again after a competing
   painter left it missing or the server refused it before dispatch. *)
let retry_clears_attempt (state : Work.scene_result) =
  match state.attempt with
  | Some (Work.Refused _) -> true
  | Some (Submitted _ | Competing _) | None ->
      (match state.phase with
       | Work.Retryable_scene -> true
       | Loading_scene _ | Empty_scene | Other_painter _ | Uncertain_scene | Scene_error _
       | Painted_scene -> false)

let retry (m : Model.t) =
  match m.work.memory_scene with
  | Some (request, state) when retry_clears_attempt state ->
      let m, _ = update m request {state with attempt = None} [] in
      refresh m
  | Some _ | None -> refresh m

let reconcile ~now ~(before : Model.t) (m : Model.t) =
  let close () =
    {m with work = {m.work with memory_scene = None; wardrobe_scene = None}}, [] in
  if Option.is_none m.work.wardrobe_scene && Option.is_none m.work.memory_scene then m, []
  else if not (Epoch.equal before.epoch m.epoch)
      || Rbac.session_identity_changed ~prev:before.auth_session ~next:m.auth_session then close ()
  else match view m, m.work.memory_scene with
  | None, _ -> close ()
  | Some (target, _), Some (held, _) when held.target <> target -> close ()
  | Some (_, scene), Some (held, state) when held.scene = scene ->
      if not m.terminal_focused && Option.is_some state.shown then
        (* Private access or memories may change while the terminal is away. *)
        update m held {state with shown = None} []
      else if m.terminal_focused && not before.terminal_focused then
        let overdue = match state.phase with
          | Work.Painted_scene | Scene_error _ | Retryable_scene | Uncertain_scene | Loading_scene Checking ->
              Option.exists (fun due -> Clock.Mono.compare now due >= 0) state.refresh_at
          | Loading_scene (Drawing _ | Rechecking _ | Fetching_image _) | Other_painter _ | Empty_scene -> false in
        read ~new_moment:overdue m
      else m, []
  | Some _, _ -> read ~new_moment:true m

let deadline (m : Model.t) =
  if not m.terminal_focused then None else
  match m.work.memory_scene with
  | None -> None
  | Some (_, state) ->
      (* Finish an admitted image call before asking for a later moment,
         even when the image model takes longer than a scene interval. *)
      match state.phase with
      | Work.Other_painter (_, poll) -> Some poll
      | Painted_scene | Scene_error _ | Retryable_scene | Uncertain_scene -> state.refresh_at
      | Empty_scene | Loading_scene _ -> None

let tick ~now (m : Model.t) =
  match deadline m, m.work.memory_scene with
  | Some due, Some (_, state) when Clock.Mono.compare now due >= 0 ->
      (match state.phase with
       | Work.Other_painter _ -> refresh m
       | Painted_scene | Scene_error _ | Retryable_scene | Uncertain_scene -> read ~new_moment:true m
       | Empty_scene | Loading_scene _ -> m, [])
  | _ -> m, []

let has_visible_painting (m : Model.t) =
  m.terminal_focused &&
  match view m, m.work.memory_scene with
  | Some (target, scene), Some (held, state) ->
      held.target = target && held.scene = scene && Option.is_some state.shown
  | _ -> false

let current (m : Model.t) (request : Wire.scene_request) =
  match m.work.memory_scene with
  | Some (held, state) when m.terminal_focused && held = request && view m = Some (request.target, request.scene) -> Some state
  | _ -> None

let error_code = function
  | Msg.Http_error {body; _} ->
      (match Yojson.Safe.from_string body with
       | `Assoc fields ->
           (match List.assoc_opt "error" fields with Some (`String code) -> Some code | _ -> None)
       | _ -> None
       | exception Yojson.Json_error _ -> None)
  | Transport _ | Workspace_mismatch _ | Decode_error _ -> None

(* A refusal before dispatch keeps its edition, so a passive reread that
   finds it missing shows the refusal again instead of posting it. *)
let refused_before_dispatch m request (state : Work.scene_result) reason =
  let attempt = match state.attempt with
    | Some (Submitted revision | Competing revision | Refused { revision; _ }) ->
        Some (Work.Refused { revision; reason })
    | None -> None in
  update m request {state with phase = Work.Scene_error reason; shown = None; attempt} []

let failed ~now ~ko ~en m request (state : Work.scene_result) error =
  let stop phase = update m request {state with phase; shown = None} [] in
  let record (next, cmds) =
    let next, inc_cmds =
      Update_incident.record_http_incident ~now ~source:Health.Source_client_http
        ~context:(Say.make ~ko ~en) error next
    in
    let cmds = if Epoch.equal next.epoch m.epoch then cmds else [] in
    (next, inc_cmds @ cmds)
  in
  match error_code error with
  | Some "scene_changed" ->
      let m, _ = stop (Loading_scene Checking) in
      refresh m
  | Some "scene_moment_retired" when Option.is_some request.moment && not state.rebased_after_eviction ->
      let m, _ = stop (Loading_scene Checking) in
      read ~new_moment:true ~recover_eviction:true m
  | Some "generation_outcome_unknown" -> record (stop Work.Uncertain_scene)
  | Some "provider_account_busy" ->
      (* Admission refused the account call before the renderer could reserve it. *)
      record
        (refused_before_dispatch m request state
           (Say.make ~ko:"이미지 생성 계정이 사용 중입니다."
              ~en:"The image generation account is busy."))
  | Some "generator_temporarily_unavailable" ->
      record
        (refused_before_dispatch m request state
           (Say.make ~ko:"이미지 생성 모델이 잠시 요청을 받을 수 없습니다."
              ~en:"The image model is temporarily unable to take requests."))
  | Some ("generator_unavailable" | "personal_generator_unavailable") ->
      let phase = Work.Scene_error (Say.make ~ko:"사용할 수 있는 이미지 생성 모델이 없습니다."
        ~en:"No image generation model is available.") in
      record (update m {request with moment = None} {initial with phase} [])
  | Some _ | None -> record (stop (Work.Scene_error (Msg.http_error_summary error)))

let waiting ~now m request (state : Work.scene_result) revision attempt =
  update m request {state with attempt = Some attempt;
    phase = Work.Other_painter (revision, Clock.Mono.after_s now 3.)} []

let metadata ~now m request result =
  match current m request with
  | Some ({phase = Work.Loading_scene ((Checking | Rechecking _ | Drawing _) as stage); _} as state) ->
      (match result with
       | Error (Msg.Workspace_mismatch _ as err) ->
           Update_incident.record_http_incident ~now ~source:Health.Source_client_http
             ~context:(Say.make ~ko:"기억 풍경 조회" ~en:"Memory scene fetch") err m
       | Error ((Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _) as error) ->
           (match stage with
            | Drawing revision ->
                (match error with
                 | Msg.Transport _ -> waiting ~now m request state revision (Submitted revision)
                 | Http_error _ when error_code error = Some "generation_in_progress" -> waiting ~now m request state revision (Competing revision)
                 | Http_error _ | Decode_error _ | Workspace_mismatch _ ->
                     failed ~now ~ko:"기억 풍경 조회" ~en:"Memory scene fetch" m request state error)
            | Checking | Rechecking _ | Fetching_image _ ->
                failed ~now ~ko:"기억 풍경 조회" ~en:"Memory scene fetch" m request state error)
       | Ok Wire.Scene_empty -> update m {request with moment = None} {initial with phase = Empty_scene} []
       | Ok ((Scene_missing edition | Scene_working edition | Scene_ready edition | Scene_unknown edition) as reply) ->
           if Option.exists ((<>) edition.moment_ms) request.moment then
             failed ~now ~ko:"기억 풍경 조회" ~en:"Memory scene fetch" m request state (Msg.Decode_error "scene moment mismatch")
           else
             let shown = match state.shown with
               | Some frame when String.equal frame.edition.source_revision edition.source_revision -> Some frame
               | Some _ | None -> None in
             if Option.is_none request.moment && edition.refresh_after_ms = 0 then
               (* A fresh lookup can cross the quarter while reading the memories. *)
               if Option.is_some state.refresh_at then
                 update m request {state with shown = None; refresh_at = None; phase = Scene_error
                   (Say.make ~ko:"새 장면의 시점을 확인할 수 없습니다." ~en:"The current scene moment could not be confirmed.")} []
               else
                 (* An unpinned capture normally has no deadline. Keep the expired
                    deadline on its single immediate retry, still without a pin. *)
                 let m, _ = update m request {state with shown; refresh_at = Some now} [] in
                 refresh m
             else
             let request = {request with moment = Some edition.moment_ms} in
             let state = {state with shown; refresh_at = Some (Clock.Mono.after_ms now edition.refresh_after_ms)} in
             let advance phase cmds = update m request {state with phase} cmds in
             let revision = edition.revision in
             let wrong_draw = match stage with
               | Drawing expected -> not (String.equal expected revision)
               | Checking | Rechecking _ | Fetching_image _ -> false in
             match reply with
             | Scene_ready _ when wrong_draw ->
                 let m, _ = advance (Loading_scene Checking) [] in
                 refresh m
             | Scene_empty -> update m request {initial with phase = Empty_scene} []
             | Scene_unknown _ -> update m request {state with attempt = Some (Submitted revision); phase = Uncertain_scene} []
             | Scene_working _ ->
                 let attempt = match state.attempt with
                   | Some (Submitted old) when String.equal revision old -> Work.Submitted revision
                   | Some (Submitted _ | Competing _ | Refused _) | None -> Work.Competing revision in
                 waiting ~now m request state revision attempt
             | Scene_ready _ ->
                 (match shown with
                  | Some frame when String.equal frame.edition.revision revision -> advance Painted_scene []
                  | Some _ | None ->
                      advance (Loading_scene (Fetching_image edition))
                        [Cmd.Http_get {epoch = m.epoch; req = Cmd.Get_memory_scene_image (request, revision)}])
             | Scene_missing _ ->
                 let req = Cmd.Post_memory_scene (request, revision) in
                 (match state.attempt with
                  | Some (Competing old) when String.equal old revision -> advance Retryable_scene []
                  | Some (Submitted old) when String.equal old revision -> advance Uncertain_scene []
                  | Some (Refused { revision = old; reason }) when String.equal old revision ->
                      advance (Scene_error reason) []
                  | Some (Submitted _ | Competing _ | Refused _) | None ->
                      match stage with
                      | (Checking | Rechecking _) when Rbac_policy.can_post m.auth_session req ->
                          update m request {state with attempt = Some (Submitted revision);
                            phase = Loading_scene (Drawing revision)} [Cmd.Http_post {epoch = m.epoch; req}]
                      | Checking | Rechecking _ ->
                          advance (Scene_error (Say.make ~ko:"기억 풍경 생성 권한 필요"
                            ~en:"Permission to paint this memory is required")) []
                      | Drawing _ | Fetching_image _ -> advance Uncertain_scene []))
  | Some {phase = Loading_scene (Fetching_image _) | Painted_scene | Empty_scene
          | Scene_error _ | Other_painter _ | Retryable_scene | Uncertain_scene; _} | None ->
      (match result with
       | Ok _ -> (m, [])
       | Error err ->
           Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
             ~ko:"기억 풍경 조회" ~en:"Memory scene fetch" err m)

let image ~now m request revision result =
  match current m request with
  | Some ({phase = Work.Loading_scene (Fetching_image edition); _} as state) when String.equal revision edition.revision ->
      (match result with
       | Ok pixels -> update m request {state with phase = Painted_scene; shown = Some {edition; pixels}} []
       | Error (Msg.Workspace_mismatch _ as err) ->
           Update_incident.record_http_incident ~now ~source:Health.Source_client_http
             ~context:(Say.make ~ko:"기억 풍경 이미지 조회" ~en:"Memory scene image fetch") err m
       | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _) as err) ->
           failed ~now ~ko:"기억 풍경 이미지 조회" ~en:"Memory scene image fetch" m request state err)
  | Some {phase = Loading_scene (Checking | Rechecking _ | Drawing _ | Fetching_image _)
          | Painted_scene | Empty_scene | Scene_error _ | Other_painter _ | Retryable_scene | Uncertain_scene; _} | None ->
      (match result with
       | Ok _ -> (m, [])
       | Error err ->
           Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
             ~ko:"기억 풍경 이미지 조회" ~en:"Memory scene image fetch" err m)
