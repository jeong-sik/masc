open Masc_tui_core
open Masc_tui_protocol

let source = Health.Source_runtime "models"
let with_models models (m : Model.t) = { m with runtime = { m.runtime with models } }

let command (m : Model.t) : Models_save.request -> Cmd.t = function
  | Read -> Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_model_settings }
  | Write { expected_revision; changes } ->
      Cmd.Http_post
        { epoch = m.epoch; req = Cmd.Post_models { expected_revision; changes } }

let act (models, requests) (m : Model.t) =
  let m = with_models models m in
  (m, List.map (command m) requests)

(* {1 Reading} *)

let read_when_shown (m : Model.t) =
  if Model.models_in_front m && Rbac_policy.can_fetch_get m.auth_session Cmd.Get_model_settings
  then (m, [ command m Read ])
  else (m, [])

let changed (m : Model.t) =
  read_when_shown (with_models (Models_store.invalidate m.runtime.models) m)

let reached_again (m : Model.t) =
  if Models_store.could_not_read m.runtime.models then changed m else (m, [])

let wake (m : Model.t) =
  match Models_store.due ~now:m.freshness.last_wall_unix m.runtime.models with
  | None -> (m, [])
  | Some models -> read_when_shown (with_models models m)

let arrived ~now result (m : Model.t) =
  match result with
  | Ok settings ->
      act
        (Models_store.arrived ~now:m.freshness.last_wall_unix ~observed_at:now settings
           m.runtime.models)
        m
  | Error err ->
      let ko = "모델 설정 조회" and en = "Model settings fetch" in
      let failure = Msg.read_failure ~request:(Say.make ~ko ~en) ~at:now err in
      let fail (m : Model.t) =
        with_models (Models_store.failed failure m.runtime.models) m
      in
      Update_reply_failure.err_reply ~now ~source ~ko ~en ~fail err m

(* {1 Saving} *)

(* Whether the server may have saved the change although it did not say so. A
   request that never reached the server, or that it declined before looking
   at the change, saved nothing. *)
let may_be_saved (err : Msg.http_error) =
  match err with
  | Workspace_mismatch _
  | Transport
      ( Connect_refused
      | Timeout_detail { phase = Timeout_connect | Timeout_connect_cooldown; _ } ) ->
      false
  | Transport
      ( Timeout
      | Timeout_detail { phase = Timeout_response | Timeout_stream_header | Timeout_stream_idle; _ }
      | Http_status _ | Stream_eof | Protocol_error _ | Other_io _ )
  | Decode_error _ ->
      true
  | Http_error { status; _ } ->
      status >= 500
      && Option.is_none (Msg.server_starting_of_error err)
      && not (Msg.is_authorization_zone_uncertain err)

let answered ~now result (m : Model.t) =
  match result with
  | Ok answer -> act (Models_store.answered (Ok answer) m.runtime.models) m
  | Error err ->
      let failure : Models_save.failure =
        { reason = Msg.http_error_summary err; may_be_saved = may_be_saved err }
      in
      let models, requests =
        Models_store.answered (Error failure) m.runtime.models
      in
      let m, cmds =
        Update_reply_failure.err_reply ~now ~source ~ko:"모델 설정 저장"
          ~en:"Model settings save" ~fail:Fun.id err (with_models models m)
      in
      (m, cmds @ List.map (command m) requests)

let in_workspace (identity : Wire_common.workspace_identity) (m : Model.t) =
  with_models (Models_store.in_workspace identity m.runtime.models) m

let lost (m : Model.t) =
  let reason = Say.make ~ko:"연결이 바뀌었습니다" ~en:"The connection changed" in
  with_models (Models_store.lost ~reason m.runtime.models) m

(* {1 Keys} *)

(* The lines of the screen that are not the list: the summary above it, the
   blank line and the keys below. *)
let lines_around_the_list = 4

let page (m : Model.t) =
  match Model.pane_rects m with
  | body :: _ -> Int.max 1 (body.h - lines_around_the_list)
  | [] -> 1

let press event (m : Model.t) =
  if not (Model.models_takes_keys m) then None
  else
    Option.map
      (fun done_ -> act done_ m)
      (Models_keys.press ~page:(page m) event m.runtime.models)

type pasted = Not_here | Here of Model.t

let no_paste_now =
  Say.make ~ko:"지금은 붙여 넣을 수 없습니다. 칸이 열리면 다시 붙여 넣으세요."
    ~en:"Nothing can be pasted now. Paste it again when there is a field for it."

(* What is pasted while something is open over the list can be a key. It goes in
   there or nowhere: the message field would keep it and send it. *)
let paste text (m : Model.t) =
  let is_for_another_field = Drafts.is_focused m.drafts || m.nav.filter_focused in
  if is_for_another_field || not (Model.models_in_front m) then Not_here
  else
    match Models_keys.paste text m.runtime.models with
    | Nothing_open -> Not_here
    | Taken models when Model.models_takes_keys m -> Here (with_models models m)
    | Taken _ | Not_taken ->
        Here (with_models (Models_store.tell no_paste_now m.runtime.models) m)
