open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Update_action_steps

let warn ~now say m = Model.with_toast ~now ~level:Model.Toast_warning say m

let still_uploading ~now m =
  let say =
    Say.make ~ko:"첨부 파일 업로드가 완료될 때까지 기다려주세요…"
      ~en:"Waiting for attachment upload to finish..."
  in
  (warn ~now say m, [])

let switch_to_mentioned ~now (m : Model.t) keeper =
  let drafts =
    m.drafts |> Drafts.clear_current_draft_text |> Drafts.set_active_keeper keeper
  in
  ( Model.with_toast ~now ~level:Model.Toast_info
      (Say.make
         ~ko:("대상 Keeper 전환됨: @" ^ keeper)
         ~en:("Target keeper switched to @" ^ keeper))
      { m with drafts }
  , [] )

(* The Keeper a draft that starts with [@name] names, when the roster has it,
   and the text after the name. *)
let leading_mention (m : Model.t) text =
  if not (String.starts_with ~prefix:"@" text) then None
  else
    let len = String.length text in
    let rec name_end i =
      if i >= len then len
      else match text.[i] with ' ' | '\t' | '\n' -> i | _ -> name_end (i + 1)
    in
    let stop = name_end 1 in
    let rest = String.trim (String.sub text stop (len - stop)) in
    Fleet_state.find_keeper ~name:(String.sub text 1 (stop - 1)) m.fleet
    |> Option.map (fun (k : Wire_keepers_roster.keeper_summary) -> (k.name, rest))

(* How the message goes, and why a steer that was asked for did not cut.
   A busy Keeper queues the message. Of the ways to send, only a steer cuts a
   turn: the operation this TUI's own request is streaming, otherwise the
   Keeper's autonomous turn. A request another client sent is not cut. The
   interrupt key is a separate action. *)
let delivery ~busy ~(mode : Drafts.delivery_mode) ~keeper m :
    Drafts.delivery_mode * Wire_chat_submit.submit_mode * Chat_submit.steer_refusal option =
  if not busy then (Mode_direct, Follow_up, None)
  else
    match mode with
    | Mode_follow_up | Mode_direct -> (mode, Follow_up, None)
    | Mode_steer -> (
        match Chat_submit.resolve_steer ~keeper m with
        | Steer_own { control_token; operation_id } ->
            (Mode_steer, Steer { control_token; operation_id }, None)
        | Steer_autonomous_turn { control_token; interrupt_token } ->
            (Mode_steer, Steer_autonomous_turn { control_token; interrupt_token }, None)
        | Steer_refused refusal -> (Mode_follow_up, Follow_up, Some refusal))

let nothing_was_cut : Chat_submit.steer_refusal -> Say.t = function
  | Steer_turn_not_cuttable ->
      Say.make
        ~ko:"남이 보낸 요청이나 정리 작업이 돌고 있어서 끊지 않고 대기열에 넣었습니다"
        ~en:"Another client's request or a maintenance run holds the Keeper: your message is queued, nothing was cut"
  | Steer_no_turn_row ->
      Say.make
        ~ko:"턴 목록에 도는 턴이 아직 없어서 끊지 않고 대기열에 넣었습니다"
        ~en:"The turn list shows no running turn yet: your message is queued, nothing was cut"
  | Steer_no_control_token ->
      Say.make
        ~ko:"Steer 토큰을 아직 받지 못해서 끊지 않고 대기열에 넣었습니다"
        ~en:"No steer token yet: your message is queued, nothing was cut"

let send_to ~now ~mode (m : Model.t) keeper =
  let busy =
    Option.is_some (Fleet_state.active_turn_for ~keeper m.fleet)
    || Fleet_turns.has_active_chat_stream ~keeper m.fleet
    || Drafts.has_active_tx_for ~keeper m.drafts
  in
  let mode, wire_mode, refusal = delivery ~busy ~mode ~keeper m in
  match
    m.drafts |> Drafts.set_active_keeper keeper
    |> Drafts.enqueue_submission ~now ~keeper ~mode
  with
  | None -> (m, [])
  | Some (drafts, tx) ->
      let request_id = tx.request_id in
      let control_token =
        match wire_mode with
        | Steer { control_token; _ } | Steer_autonomous_turn { control_token; _ } -> Some control_token
        | Follow_up | Side_question -> None
      in
      let drafts = Drafts.mark_sending ?control_token ~now ~request_id drafts in
      let fleet =
        if busy then m.fleet
        else Fleet_chat_stream.start_chat_stream ~keeper ~request_id m.fleet
      in
      let fleet = Fleet_transcript_view.reset_chat_scroll fleet in
      let sent = { m with drafts; fleet } in
      ( Option.fold refusal ~none:sent ~some:(fun refusal ->
            warn ~now (nothing_was_cut refusal) sent)
      , [ Chat_submit.build_chat_submit_cmd m tx ~mode:wire_mode ~is_btw:false ] )

let send_to_target ~now ~mode (m : Model.t) =
  match Model.target_keeper m with
  | None ->
      let opened, cmds = Palette_search.open_palette m Model.Palette_keepers in
      let say = Say.make ~ko:"대상 Keeper를 먼저 선택하세요" ~en:"Select a target keeper first" in
      (warn ~now say opened, cmds)
  | Some keeper when (Drafts.draft_for ~keeper m.drafts).uploading_count > 0 ->
      still_uploading ~now m
  | Some keeper -> send_to ~now ~mode m keeper

let put_draft ~keeper ~uploading_count (d : Drafts.keeper_draft) =
  Drafts.set_keeper_draft_slot ?returned:d.returned ~keeper ~text:d.text
    ~cursor:d.cursor ~attachments:d.attachments ~uploading_count

let choose_command ~now (m : Model.t) (menu : Composer_popup.menu)
    (choice : Composer_popup.candidate option) =
  let written = String.trim (Drafts.current_draft m.drafts).text in
  let write text = ({ m with drafts = Drafts.set_current_text text m.drafts }, []) in
  match choice with
  | Some { kind = Popup_slash_cmd spec; _ } -> (
      match Composer_popup.command_popup_enter ~navigated:menu.navigated written with
      | Submit_draft -> Update_slash.submit_text ~now m written
      | Complete_word args -> write (spec.name ^ " " ^ args)
      | Use_choice -> (
          match Slash.parse spec.name with
          | Ok cmd -> Update_slash.submit ~now m cmd
          | Error _ ->
              (* The typed word asked for this command, in its own spelling. *)
              start_command ~now spec
                { m with drafts = Drafts.set_current_text "" m.drafts }))
  | Some { kind = Popup_slash_arg { full_text; _ }; _ } ->
      Composer_popup.argument_popup_enter menu ~trimmed:written ~full_text
      |> Update_slash.submit_text ~now m
  | Some { kind = Popup_mention _; _ } | None -> (m, [])

let rec submit ~now ~mode (m : Model.t) =
  match Composer_popup.resolve m with
  | Composer_popup_slash { selected = None; _ } | Composer_popup_mention { selected = None; _ }
    ->
      (missing_composer_choice ~now m, [])
  | Composer_popup_slash ({ items; selected = Some selected; _ } as menu) ->
      choose_command ~now m menu (List.nth_opt items selected)
  | Composer_popup_mention { items; selected = Some selected; _ } ->
      let choose choice = Composer_popup.apply choice m in
      (Option.fold (List.nth_opt items selected) ~none:m ~some:choose, [])
  | Composer_popup_none -> send_draft ~now ~mode m

and send_draft ~now ~mode (m : Model.t) =
  let draft = Drafts.current_draft m.drafts in
  let text = String.trim draft.text in
  let uploading = draft.uploading_count > 0 in
  if String.equal text "" && draft.attachments = [] && not uploading then (m, [])
  else if String.starts_with ~prefix:"/" text then Update_slash.submit_text ~now m text
  else
    match Rbac_policy.can_chat_with_keeper m.auth_session with
    | Denied reason -> Notice.denied ~now reason m
    | Allowed -> (
        match leading_mention m text with
        | Some (keeper, "") -> switch_to_mentioned ~now m keeper
        | Some _ | None when uploading -> still_uploading ~now m
        | Some (keeper, text) -> send_through ~now ~mode m ~keeper ~text draft
        | None -> send_to_target ~now ~mode m)

(* [@keeper text] sends [text] with the attachments of the draft it was
   written in, through the slot of the Keeper it names. That slot may hold an
   unsent draft: it is set aside and put back as it was. When nothing was sent,
   the written draft goes back too. An upload counts for its slot and not for a
   draft: [@keeper /attach path] starts one while the slot is in use, and it is
   still in flight when the drafts are back. *)
and send_through ~now ~mode (m : Model.t) ~keeper ~text (written : Drafts.keeper_draft) =
  let written_in = Drafts.target_keeper_key m.drafts in
  let cleared = Drafts.clear_current_draft_all m.drafts in
  let set_aside = Drafts.draft_for ~keeper cleared in
  let drafts =
    cleared
    |> Drafts.set_active_keeper keeper
    |> put_draft ~keeper ~uploading_count:0
         { written with text; cursor = String.length text; returned = None }
  in
  let sent, cmds = submit ~now ~mode { m with drafts } in
  let left = Drafts.draft_for ~keeper sent.drafts in
  let uploading_count = set_aside.uploading_count + left.uploading_count in
  let drafts = put_draft ~keeper ~uploading_count set_aside sent.drafts in
  if String.equal left.text "" && left.attachments = [] then ({ sent with drafts }, cmds)
  else
    let { Drafts.uploading_count; _ } = Drafts.draft_for ~keeper:written_in drafts in
    let drafts = put_draft ~keeper:written_in ~uploading_count written drafts in
    let drafts =
      match m.drafts.active_keeper with
      | Some keeper -> Drafts.set_active_keeper keeper drafts
      | None -> { drafts with active_keeper = None }
    in
    ({ sent with drafts }, cmds)
