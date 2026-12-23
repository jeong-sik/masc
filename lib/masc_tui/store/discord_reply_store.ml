open Masc_tui_core
open Masc_tui_protocol

module Reply = Wire_discord_reply

type phase =
  | Awaiting of { request : Reply.request; first_send : bool }
  | Observed of Reply.state
  | Unobserved of Say.t
  | Rejected of Say.t
  | Absent

(* What the operation last sent, and whether it may send it again. *)
type sent =
  | Replayable of Reply.body
  | Edit_only of Reply.body
      (* The server refused a resend, so the body only refills the form. *)
  | Not_kept

type attempt = {
  target : Reply.target;
  operation_id : string;
  sent : sent;
  workspace : Wire_common.expected_workspace;
  phase : phase;
}

type upload =
  | Uploading
  | Uploaded of Wire_attachment.t
  | Upload_failed of Say.t

type file = { upload_id : string; name : string; upload : upload }

type held_back =
  | Not_composable
  | Upload_running
  | Upload_broken
  | Unsendable of Reply.body_error

type form = {
  form_target : Reply.target;
  form_workspace : Wire_common.expected_workspace;
  held : file list;
}

type t = { epoch : Epoch.t; attempts : attempt list; form : form option }

let empty = { epoch = Epoch.initial; attempts = []; form = None }

let connection_changed =
  Say.make ~ko:"서버 연결이 바뀌었습니다" ~en:"Server connection changed"

(* The server receipt outlives a connection. A renewed connection can check it,
   but a missing receipt cannot establish the same operator identity, so the
   old payload is no longer eligible for replay. *)
let attempt_after_reconnect a =
  let phase =
    match a.phase with
    | Awaiting _ -> Unobserved connection_changed
    | (Observed _ | Unobserved _ | Rejected _ | Absent) as phase -> phase
  in
  { a with phase; sent = Not_kept }

(* An upload belongs to the connection that made it. The file stays on the form
   as a failed one, so no reply leaves without it. *)
let file_after_reconnect file = { file with upload = Upload_failed connection_changed }

let at epoch t =
  if Epoch.is_current ~current:epoch ~reply:t.epoch then t
  else
    { epoch
    ; attempts = List.map attempt_after_reconnect t.attempts
    ; form =
        Option.map
          (fun form -> { form with held = List.map file_after_reconnect form.held })
          t.form
    }

let same_slot ~workspace target a =
  a.workspace = workspace && Reply.equal_target a.target target

let find ~epoch ~workspace target t =
  List.find_opt (same_slot ~workspace target) (at epoch t).attempts

let without ~workspace target attempts =
  List.filter (fun a -> not (same_slot ~workspace target a)) attempts

let set ~epoch attempt t =
  let t = at epoch t in
  { t with
    attempts =
      attempt :: without ~workspace:attempt.workspace attempt.target t.attempts }

let can_compose = function
  | None | Some { phase = Observed (Reply.Delivered _ | Reply.Refused _) | Rejected _; _ } -> true
  | Some { phase = Awaiting _ | Observed (Reply.Sending | Reply.Outcome_unknown)
                  | Unobserved _ | Absent; _ } -> false

type discard_outcome = Refills_form | Empties_form

(* The server answered that it has no record, but a request it was sent may
   still be preparing its files, and only the same operation id makes a late
   admission harmless. So an operation that can still be resent is resent, and
   only one that never will be again is dropped. *)
let discard_outcome = function
  | Some { phase = Absent; sent = Edit_only _; _ } -> Some Refills_form
  | Some { phase = Absent; sent = Not_kept; _ } -> Some Empties_form
  | Some { phase = Absent; sent = Replayable _; _ } -> None
  | None | Some { phase = Awaiting _ | Observed _ | Unobserved _ | Rejected _; _ } -> None

let can_discard attempt = Option.is_some (discard_outcome attempt)

let can_resend = function
  | Some { phase = Absent; sent = Replayable _; _ } -> true
  | Some { phase = Absent; sent = Edit_only _ | Not_kept; _ }
  | None
  | Some { phase = Awaiting _ | Observed _ | Unobserved _ | Rejected _; _ } -> false

let sent_body = function
  | Replayable body | Edit_only body -> Some body
  | Not_kept -> None

(* A reply the server refused has not been posted, so the form takes back what
   it sent. That holds for a refused first send and for a refusal receipt. *)
let refused_body = function
  | Some { phase = Rejected _ | Observed (Reply.Refused _); sent; _ } -> sent_body sent
  | None
  | Some { phase = Awaiting _ | Unobserved _ | Absent
                  | Observed (Reply.Sending | Reply.Delivered _ | Reply.Outcome_unknown); _ } ->
      None

(* A body that was sent only refills the form. It is never sent again. *)
let edit_only = function
  | Replayable body | Edit_only body -> Edit_only body
  | Not_kept -> Not_kept

let files ~epoch ~workspace target t =
  match (at epoch t).form with
  | Some form
    when form.form_workspace = workspace && Reply.equal_target form.form_target target ->
      form.held
  | Some _ | None -> []

let with_files ~epoch ~workspace target held t =
  { (at epoch t) with
    form = Some { form_target = target; form_workspace = workspace; held } }

let files_of_body = function
  | None -> []
  | Some body ->
      List.map
        (fun (attachment : Wire_attachment.t) ->
          { upload_id = Random_id.uuid_v7 ()
          ; name = Option.value attachment.filename ~default:attachment.attachment_id
          ; upload = Uploaded attachment })
        (Reply.body_files body)

let open_form ~epoch ~workspace target t =
  let restored = files_of_body (refused_body (find ~epoch ~workspace target t)) in
  with_files ~epoch ~workspace target restored t

let close_form t = { t with form = None }

let is_uploading file =
  match file.upload with
  | Uploading -> true
  | Uploaded _ | Upload_failed _ -> false

let is_failed file =
  match file.upload with
  | Upload_failed _ -> true
  | Uploading | Uploaded _ -> false

let begin_upload ~epoch ~workspace target ~name t =
  if not (can_compose (find ~epoch ~workspace target t)) then None
  else
    let upload_id = Random_id.uuid_v7 () in
    let held =
      files ~epoch ~workspace target t @ [ { upload_id; name; upload = Uploading } ]
    in
    Some (with_files ~epoch ~workspace target held t, upload_id)

let finish_upload ~epoch ~upload_id result t =
  let t = at epoch t in
  let waits file = String.equal file.upload_id upload_id && is_uploading file in
  match t.form with
  | Some form when List.exists waits form.held ->
      let upload =
        match result with
        | Ok attachment -> Uploaded attachment
        | Error reason -> Upload_failed (Say.literal reason)
      in
      let held =
        List.map (fun file -> if waits file then { file with upload } else file) form.held
      in
      Some { t with form = Some { form with held } }
  | Some _ | None -> None

let remove_file ~epoch ~workspace target t =
  if not (can_compose (find ~epoch ~workspace target t)) then None
  else
    let held = files ~epoch ~workspace target t in
    let newest_first = List.rev held in
    let chosen =
      match List.find_opt is_failed newest_first with
      | Some _ as failed -> failed
      | None -> List.nth_opt newest_first 0
    in
    Option.map
      (fun gone ->
        let kept =
          List.filter (fun file -> not (String.equal file.upload_id gone.upload_id)) held
        in
        (with_files ~epoch ~workspace target kept t, gone))
      chosen

let rec uploaded = function
  | [] -> Ok []
  | { upload = Uploaded attachment; _ } :: rest ->
      Result.map (List.cons attachment) (uploaded rest)
  | { upload = Uploading; _ } :: _ -> Error Upload_running
  | { upload = Upload_failed _; _ } :: _ -> Error Upload_broken

let compose ~epoch ~workspace target ~content ~delivery t =
  let ( let* ) = Result.bind in
  if not (can_compose (find ~epoch ~workspace target t)) then Error Not_composable
  else
    let* attachments = uploaded (files ~epoch ~workspace target t) in
    let* body =
      Reply.make_body ~content ~delivery attachments
      |> Result.map_error (fun error -> Unsendable error)
    in
    let operation_id = Random_id.uuid_v7 () in
    let request = Reply.Send { target; operation_id; body } in
    let attempt =
      { target; operation_id; sent = Replayable body; workspace
      ; phase = Awaiting { request; first_send = true } }
    in
    (* The files now belong to the operation. *)
    Ok (set ~epoch attempt t |> with_files ~epoch ~workspace target [], request)

let resume ~epoch ~workspace target t =
  match find ~epoch ~workspace target t with
  | None -> None
  | Some a ->
      let status = Reply.Status { target; operation_id = a.operation_id } in
      let next =
        match a.phase with
        | Awaiting _ | Rejected _ | Observed (Reply.Delivered _ | Reply.Refused _) -> None
        | Unobserved _ | Observed (Reply.Sending | Reply.Outcome_unknown) -> Some status
        | Absent ->
            (match a.sent with
             | Replayable body ->
                 Some (Reply.Send { target; operation_id = a.operation_id; body })
             | Edit_only _ | Not_kept -> Some status)
      in
      Option.map
        (fun request ->
          (set ~epoch { a with phase = Awaiting { request; first_send = false } } t, request))
        next

let observe ~epoch ~workspace request result t =
  let target, operation_id = Reply.identity request in
  match find ~epoch ~workspace target t with
  | Some ({ phase = Awaiting { request = pending; first_send }; _ } as a)
    when String.equal a.operation_id operation_id && pending = request ->
      let phase, sent =
        match result with
        | Ok (Reply.Refused _ as state) -> Observed state, edit_only a.sent
        | Ok ((Reply.Sending | Reply.Delivered _ | Reply.Outcome_unknown) as state) ->
            Observed state, Not_kept
        | Error `Absent -> Absent, a.sent
        | Error (`Unobserved reason) -> Unobserved reason, a.sent
        | Error (`Rejected reason) ->
            if first_send then Rejected reason, a.sent
            else Unobserved reason, edit_only a.sent
      in
      Some (set ~epoch { a with phase; sent } t)
  | Some
      { phase = Awaiting _ | Observed _ | Unobserved _ | Rejected _ | Absent; _ }
  | None -> None

let discard ~epoch ~workspace target t =
  let found = find ~epoch ~workspace target t in
  match found with
  | None -> None
  | Some a -> (
      match discard_outcome found with
      | None -> None
      | Some Refills_form | Some Empties_form ->
          let t = at epoch t in
          let body = sent_body a.sent in
          let t = { t with attempts = without ~workspace target t.attempts } in
          Some (with_files ~epoch ~workspace target (files_of_body body) t, body))

let status a =
  match a.phase with
  | Awaiting { request = Reply.Send _; _ } ->
      `Pending, Say.make ~ko:"Discord에 답장을 요청하는 중" ~en:"Submitting Discord reply"
  | Awaiting { request = Reply.Status _; _ } ->
      `Pending, Say.make ~ko:"전송 결과를 조회하는 중" ~en:"Checking Discord delivery"
  | Observed Reply.Sending ->
      `Pending, Say.make ~ko:"Discord에 전송 중 · Enter로 결과 조회" ~en:"Sending to Discord · Enter checks delivery"
  | Observed (Reply.Delivered id) ->
      `Delivered, Say.make ~ko:("Discord 전송 완료 · " ^ id) ~en:("Delivered to Discord · " ^ id)
  | Observed (Reply.Refused reason) ->
      let message =
        match reason with
        | Reply.Binding_changed ->
            Say.make ~ko:"Keeper의 Discord 연결이 바뀌어 전송하지 못했습니다" ~en:"Keeper’s Discord binding changed"
        | Reply.Discord_unconfigured ->
            Say.make ~ko:"Discord 연결을 사용할 수 없습니다" ~en:"Discord connection is unavailable"
        | Reply.Local_request_refused ->
            Say.make ~ko:"MASC가 답장을 검증하지 못해 Discord로 보내지 않았습니다"
              ~en:"MASC could not validate the reply and did not send it to Discord"
        | Reply.Discord_rejected ->
            Say.make ~ko:"Discord가 답장을 거절했습니다" ~en:"Discord rejected the reply"
      in
      `Failed, message
  | Observed Reply.Outcome_unknown ->
      `Failed, Say.make ~ko:"Discord 전송 여부 불명 · Enter로 다시 조회" ~en:"Discord delivery unknown · Enter checks again"
  | Rejected reason -> `Failed, reason
  | Unobserved reason ->
      `Failed,
      Say.make
        ~ko:("Enter로 결과 조회 · " ^ Say.resolve Say.Lang_ko reason)
        ~en:("Enter checks delivery · " ^ Say.resolve Say.Lang_en reason)
  | Absent ->
      (match a.sent with
       | Replayable _ ->
           `Failed, Say.make ~ko:"영수증 없음 · Enter로 같은 작업 재시도" ~en:"No receipt found · Enter retries the same operation"
       | Edit_only _ | Not_kept ->
           `Failed, Say.make ~ko:"영수증 없음 · Enter로 다시 조회" ~en:"No receipt found · Enter checks again")

let target_of_form (kind : Nav.inline_action_kind) =
  match kind with
  | Nav.Discord_reply_form
      { keeper; chat_id; guild_id; channel_id; message_id;
        workspace_base_path; workspace_masc_root } ->
      let target : Reply.target =
        { keeper; chat_id;
          origin = { guild_id; channel_id; original_message_id = message_id } }
      in
      let workspace : Wire_common.expected_workspace =
        { base_path = workspace_base_path; masc_root = workspace_masc_root }
      in
      Some (target, workspace)
  | Nav.Btw_query
  | Nav.Gate_reject _
  | Nav.Verification_reject _
  | Nav.Harness_overrule _
  | Nav.Task_cancel _
  | Nav.Goal_drop _
  | Nav.Schedule_form
  | Nav.Connector_form
  | Nav.Repo_add_form
  | Nav.Board_new_post
  | Nav.Board_goal_proposal
  | Nav.Goal_confirmation_proof
  | Nav.Memory_act_form
  | Nav.Wiki_edit_form
  | Nav.Runtime_assign_form
  | Nav.Setup_account_key_form
  | Nav.Setup_login_start_form
  | Nav.Ma_provider_login_form
  | Nav.Ma_provider_key_add_form
  | Nav.Ma_provider_key_replace_form _
  | Nav.Ma_provider_key_remove_confirm _
  | Nav.Ma_provider_verify_form _
  | Nav.Ma_keeper_create_form
  | Nav.Ma_keeper_assign_form _
  | Nav.Ma_keeper_turn_form _
  | Nav.Board_comment _
  | Nav.Github_token_form _
  | Nav.Code_finder_form
  | Nav.Code_search_form
  | Nav.Runtime_lane_create
  | Nav.Runtime_lane_edit _
  | Nav.Runtime_lane_delete _
  | Nav.Task_create_form
  | Nav.Task_transition_form _
  | Nav.Task_link_goal _
  | Nav.Goal_upsert_form _
  | Nav.Board_delete_post _
  | Nav.Keeper_lifecycle_form _
  | Nav.Keeper_purge_confirm _
  | Nav.Addon_attach_form
  | Nav.Addon_detach_confirm _
  | Nav.Addon_invoke_action _
  | Nav.Setup_login_input_form _
  | Nav.Keeper_control_confirm _
  | Nav.Keeper_clear_form _
  | Nav.Keeper_operator_note_form _
  | Nav.Tool_execute_form _
  | Nav.Skill_create_form
  | Nav.Skill_edit_form _
  | Nav.Skill_delete_confirm _
  | Nav.Prompt_override_form _
  | Nav.Preset_create_form
  | Nav.Runtime_param_set_form _
  | Nav.Default_route_edit
  | Nav.Lane_rename_form _
  | Nav.Addon_decl_form _
  | Nav.Addon_act_form _
  | Nav.Browser_interact_form _ ->
      None

type field = Content | Delivery

let field_key = function Content -> "discord_content" | Delivery -> "discord_send_as"
let fields = [ Content; Delivery ]

let field_of_key key =
  List.find_opt (fun field -> String.equal (field_key field) key) fields

let delivery_value = function
  | Reply.As_files -> "files"
  | Reply.As_voice_message -> "voice"

let deliveries = [ Reply.As_files; Reply.As_voice_message ]
let delivery_values = List.map delivery_value deliveries

let delivery_of_value value =
  List.find_opt (fun delivery -> String.equal (delivery_value delivery) value) deliveries

(* A value that names no way to send stays as it is: the caller reports it. *)
let cycle_delivery ~delta value =
  let count = List.length deliveries in
  let step i = ((((i + delta) mod count) + count) mod count) in
  List.find_mapi
    (fun i delivery ->
      if String.equal (delivery_value delivery) value then
        Option.map delivery_value (List.nth_opt deliveries (step i))
      else None)
    deliveries
