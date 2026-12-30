open Masc_tui_core
open Models_save
open Models_sentence

let on_its_way = function
  | Change _ -> calm ~ko:"저장하는 중입니다." ~en:"Saving."
  | Connect { label; _ } ->
      calm ~ko:(label ^ " 계정을 연결하는 중입니다.") ~en:(Printf.sprintf "Connecting %s." label)
  | Go Back -> calm ~ko:"되돌리는 중입니다." ~en:"Undoing."
  | Go Again -> calm ~ko:"다시 적용하는 중입니다." ~en:"Redoing."
  | Read_file -> calm ~ko:"변경된 설정 파일을 불러오는 중입니다." ~en:"Loading the changed settings file."

let not_done = function
  | Change _ -> Say.make ~ko:"저장하지 못했습니다." ~en:"Could not save."
  | Connect { label; _ } ->
      Say.make
        ~ko:(label ^ " 계정을 연결하지 못했습니다.")
        ~en:(Printf.sprintf "Could not connect %s." label)
  | Go Back -> Say.make ~ko:"되돌리지 못했습니다." ~en:"Could not undo."
  | Go Again -> Say.make ~ko:"다시 적용하지 못했습니다." ~en:"Could not redo."
  | Read_file ->
      Say.make ~ko:"변경된 설정 파일을 적용할 수 없습니다. 파일을 수정한 뒤 다시 불러오세요."
        ~en:"The changed settings file cannot be applied. Fix the file and reload."

let overtaken = function
  | Change _ | Connect _ | Read_file ->
      urgent ~ko:"그 사이에 다른 곳에서 설정이 변경되었습니다. 그래도 변경하시겠습니까?"
        ~en:"Settings were modified elsewhere in the meantime. Apply your change anyway?"
  | Go Back ->
      urgent ~ko:"그 사이에 설정이 변경되었습니다. 그래도 되돌리시겠습니까?"
        ~en:"Settings changed in the meantime. Undo anyway?"
  | Go Again ->
      urgent ~ko:"그 사이에 설정이 변경되었습니다. 그래도 다시 적용하시겠습니까?"
        ~en:"Settings changed in the meantime. Redo anyway?"

let not_yet = Say.make ~ko:"아직 저장하지 않았습니다." ~en:"Not saved yet."

(* The account can be there already, so this does not say "not yet". *)
let could_not_connect =
  Say.make ~ko:"연결하지 못했습니다." ~en:"Could not connect it."

(* Each reason once, with every place it holds for. *)
let reasons settings ~is_plain refusals =
  let add said refusal =
    let why = Models_refusal.refusal settings refusal in
    let here =
      match Models_refusal.place refusal with
      | Some place when not (is_plain place) -> Option.to_list (Models_words.place place)
      | Some _ | None -> []
    in
    let is_it (other, _) = Say.equal other why in
    if List.exists is_it said then
      List.map
        (fun ((_, places) as it) -> if is_it it then (why, places @ here) else it)
        said
    else said @ [ (why, here) ]
  in
  let sentence ((why : Say.t), places) : Models_sentence.t =
    match places with
    | [] -> { urgent = false; says = why }
    | _ :: _ ->
        let at = Models_words.places places in
        calm
          ~ko:(Printf.sprintf "%s: %s" at.ko why.ko)
          ~en:(Printf.sprintf "%s: %s" (String.capitalize_ascii at.en) why.en)
  in
  List.map sentence (List.fold_left add [] refusals)

let nothing_is_plain (_ : Masc_tui_protocol.Wire_models_answer.place) = false

let refused settings ~is_plain ~says refusals =
  { urgent = true; says } :: reasons settings ~is_plain refusals

let no_answer ~could_not_read action since =
  let was_done =
    match action with
    | Change _ | Connect _ -> Say.make ~ko:"저장되었는지" ~en:"whether this was saved"
    | Go Back -> Say.make ~ko:"되돌렸는지" ~en:"whether this was undone"
    | Go Again -> Say.make ~ko:"다시 적용했는지" ~en:"whether this was redone"
    | Read_file -> Say.make ~ko:"파일을 불러왔는지" ~en:"whether the file was loaded"
  in
  match since, action with
  | Not_read, _ when could_not_read ->
      Say.make
        ~ko:(was_done.ko ^ " 아직 확인하지 못했습니다. 서버와 다시 연결되면 확인합니다.")
        ~en:
          (Printf.sprintf "Cannot verify yet %s. Will check once the server reconnects."
             was_done.en)
  | Not_read, _ ->
      Say.make ~ko:(was_done.ko ^ " 확인하는 중입니다.")
        ~en:(Printf.sprintf "Checking %s." was_done.en)
  | As_before, Change _ ->
      Say.make ~ko:"저장되지 않았습니다. 다시 저장하세요." ~en:"Not saved. Save again."
  | As_before, Connect _ -> Say.make ~ko:"저장되지 않았습니다." ~en:"Not saved."
  | As_before, Go Back ->
      Say.make ~ko:"되돌리지 못했습니다. 다시 되돌리세요."
        ~en:"Could not undo. Try undoing again."
  | As_before, Go Again ->
      Say.make ~ko:"다시 적용하지 못했습니다. 한 번 더 시도하세요."
        ~en:"Could not redo. Try once more."
  | As_before, Read_file ->
      Say.make ~ko:"파일을 아직 불러오지 않았습니다." ~en:"The file has not been loaded yet."
  | Moved_on, _ ->
      Say.make ~ko:"위에 표시된 내용이 현재 서버 설정입니다."
        ~en:"The screen above shows the server's current settings."

let stopped settings action = function
  | Refused { refusals; on = _ } ->
      let says =
        match action with
        | Change _ -> not_yet
        | Connect _ -> could_not_connect
        | Go _ | Read_file -> not_done action
      in
      refused settings ~is_plain:nothing_is_plain ~says refusals
  | Overtaken -> [ overtaken action ]
  | File_changed -> (
      match action with
      | Go Back ->
          [
            urgent ~ko:"설정 파일이 외부에서 변경되어 아직 되돌리지 않았습니다."
              ~en:"Not undone: the settings file was modified outside MASC.";
          ]
      | Go Again ->
          [
            urgent ~ko:"설정 파일이 외부에서 변경되어 아직 다시 적용하지 않았습니다."
              ~en:"Not redone: the settings file was modified outside MASC.";
          ]
      | Change _ | Connect _ | Read_file ->
          [
            urgent ~ko:"설정 파일이 외부에서 변경되어 아직 저장하지 않았습니다."
              ~en:"Not saved: the settings file was modified outside MASC.";
          ])
  | Obstacle obstacle ->
      [ { urgent = true; says = Models_refusal.obstacle settings obstacle } ]
  | Not_saved reason ->
      [
        {
          urgent = true;
          says = Say.concat ~sep:" " (not_done action :: Option.to_list reason);
        };
      ]

let existing_account ~is_earlier =
  if is_earlier then
    urgent
      ~ko:
        "앞서 선택한 계정을 연결할 때 이미 있던 계정이 응답에 왔습니다. 현재 계정 목록을 \
         확인하세요."
      ~en:
        "The reply for the previously selected account named an existing account. Check \
         the account list."
  else
    urgent
      ~ko:"이미 있던 계정이 응답에 왔습니다. 현재 계정 목록을 확인하세요."
      ~en:"The reply named an existing account. Check the account list."

let no_reply (store : Models_store.t) (sent : sent) since =
  let could_not_read = Models_store.could_not_read store in
  let now = no_answer ~could_not_read sent.action since in
  let says =
    Say.make ~ko:("응답을 받지 못했습니다. " ^ now.ko) ~en:("No response received. " ^ now.en)
  in
  (* While it is looked up there is nothing for a person to do. *)
  let urgent =
    match since with Not_read -> could_not_read | As_before | Moved_on -> true
  in
  { urgent; says }

let unanswered store sent since = function
  | No_reply -> [ no_reply store sent since ]
  | Existing_account -> [ existing_account ~is_earlier:false ]

let saved { what; warnings } =
  let done_ : Models_sentence.t = { urgent = false; says = what } in
  match warnings with
  | [] -> [ done_ ]
  | _ :: _ ->
      let warnings = Say.concat ~sep:" " warnings in
      [ done_; urgent ~ko:("주의: " ^ warnings.ko) ~en:("Note: " ^ warnings.en) ]

(* The settings that are shown, when they could not be read again. *)
let stale ~clock (store : Models_store.t) : Models_sentence.t list =
  match store.read_at, Models_store.why_not_read store with
  | Some read_at, Some why ->
      let at = Models_words.at clock read_at in
      [
        urgent
          ~ko:(Printf.sprintf "현재 상태를 불러오지 못했습니다. %s에 불러온 내용입니다." at.ko)
          ~en:(Printf.sprintf "Could not refresh current status. Last loaded: %s." at.en);
        { urgent = false; says = Say.literal why };
      ]
  | Some _, None | None, (Some _ | None) -> []

(* The line a refusal is about. A step that was to be added has none. *)
let line_of settings (store : Models_store.t) action ~on refusal =
  Option.bind
    (Models_store.line_refused settings action ~on refusal)
    (Models_rows.at_spot (Models_store.rows store))

let beside (store : Models_store.t) =
  match Observed.to_option store.settings, store.save.progress with
  | Some settings, Stopped { action; why = Refused { refusals; on } } ->
      List.filter_map
        (fun refusal ->
          Option.map
            (fun row -> (row, Models_refusal.refusal settings refusal))
            (line_of settings store action ~on refusal))
        refusals
  | ( (Some _ | None)
    , ( Stopped
          { why = Refused _ | Overtaken | File_changed | Obstacle _ | Not_saved _; _ }
      | Quiet | Sending _ | Rereading _ | Settling _ | Unanswered _ ) ) ->
      []

(* Of what was refused, all but what the person reads at the line they are on. *)
let left_to_say settings (store : Models_store.t) action = function
  | Refused { refusals; on } ->
      let is_at_the_cursor refusal =
        match store.place.row, line_of settings store action ~on refusal with
        | Some here, Some row -> Models_rows.equal here row
        | (Some _ | None), (Some _ | None) -> false
      in
      let refusals = List.filter (fun refusal -> not (is_at_the_cursor refusal)) refusals in
      Refused { refusals; on }
  | (Overtaken | File_changed | Obstacle _ | Not_saved _) as why -> why

let file_unread ~is_running =
  if is_running then
    Say.make
      ~ko:"설정 파일이 외부에서 변경되었습니다. 변경된 내용을 불러온 뒤에 수정할 수 있습니다."
      ~en:
        "The settings file was modified outside this screen. Reload it before making \
         changes."
  else
    Say.make ~ko:"서버가 아직 설정 파일을 불러오지 않았습니다. 불러온 뒤에 수정할 수 있습니다."
      ~en:
        "The server has not loaded the settings file yet. Load it before making \
         changes."

let account_changed (store : Models_store.t) =
  match Observed.to_option store.settings with
  | Some { file = Unread { is_running; _ }; _ } -> file_unread ~is_running
  | Some { file = Running | Rejected _ | No_model_yet; _ } | None ->
      Say.make
        ~ko:"그 사이에 다른 곳에서 설정이 변경되었습니다. 그래도 진행하려면 다시 누르세요."
        ~en:"Settings were modified elsewhere in the meantime. Press again to proceed anyway."

let of_store ~clock (store : Models_store.t) : Models_sentence.t list =
  match Observed.to_option store.settings with
  | None -> []
  | Some settings -> (
      let and_the_save_before = function
        | Read_file -> List.concat_map saved (Option.to_list store.save.said)
        | Change _ | Connect _ | Go _ -> []
      in
      match store.told, store.save.progress with
      | Some told, _ -> [ { urgent = true; says = told } ]
      | None, Stopped { action; why } ->
          stopped settings action (left_to_say settings store action why)
          @ and_the_save_before action
      | None, Unanswered { sent; since; doubt } ->
          unanswered store sent since doubt @ and_the_save_before sent.action
      | None, (Sending { action; _ } | Rereading { action; _ } | Settling { action; _ }) ->
          [ on_its_way action ]
      | None, Quiet -> (
          match settings.file with
          | Unread { is_running; _ } -> [ { urgent = true; says = file_unread ~is_running } ]
          | Running | Rejected _ | No_model_yet ->
              stale ~clock store @ List.concat_map saved (Option.to_list store.save.said)))

let of_choice settings (store : Models_store.t) =
  Option.bind store.panel (Models_panel.lost settings)
  |> Option.map (fun says -> { urgent = true; says })
  |> Option.to_list

(* What is open changes the very step, or the list it goes into, so nobody has to say
   which one. *)
let is_about settings (panel : Models_panel.t)
    ({ owner; step } : Masc_tui_protocol.Wire_models_answer.place) =
  let is_it (list : Masc_tui_protocol.Wire_models_write.owner) at =
    owner = Some list
    &&
    match list with
    | In_seat _ -> true
    | In_order _ | In_job _ -> Option.equal Int.equal step at
  in
  match panel with
  | Model { purpose = Change at; _ } -> is_it at.owner (Models_edit.place settings at)
  | Model { purpose = Add list; _ } ->
      let steps = Result.to_option (Models_edit.steps settings list) in
      is_it list (Option.map List.length steps)
  | Model { purpose = New_order { chosen; _ }; _ } ->
      (* Of an order with more models it matters which of them it is. *)
      (chosen = [] || Option.equal Int.equal step (Some (List.length chosen)))
      && Option.fold ~none:false
           ~some:(fun owner -> Result.is_error (Models_edit.steps settings owner))
           owner
  | Model { purpose = Everywhere _ | Describe _; _ }
  | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Connect _ | Get_in _ | Joining _ | Check _
  | Disconnect _ | Remove_login _ ->
      false

(* The same login, key or address makes no second account, so asking for it once more
   does no harm. The server says which account has it. *)
let no_answer_about_an_account ~is_earlier =
  if is_earlier then
    urgent
      ~ko:"앞서 선택한 계정이 연결되었는지 응답을 받지 못했습니다."
      ~en:"No response received for the previously selected account."
  else
    urgent
      ~ko:"응답을 받지 못했습니다. 다시 연결해 보세요. 이미 연결되어 있으면 해당 계정을 알려 줍니다."
      ~en:
        "No response received. Try connecting again; if it is already connected, the \
         existing account will be shown."

let setback settings (store : Models_store.t) ({ what; is_earlier } : Models_store.setback) =
  let is_plain place =
    (not is_earlier)
    && Option.fold ~none:false ~some:(fun panel -> is_about settings panel place) store.panel
  in
  let not_the_change =
    if is_earlier then
      Say.make ~ko:"앞서 변경한 내용은 저장하지 못했습니다."
        ~en:"The previous change was not saved."
    else not_yet
  in
  let not_the_account =
    if is_earlier then
      Say.make ~ko:"앞서 선택한 계정은 연결하지 못했습니다."
        ~en:"The previously selected account was not connected."
    else could_not_connect
  in
  match what with
  | Change { refusals; on = _ } -> refused settings ~is_plain ~says:not_the_change refusals
  | Account (Refused { refusals; on = _ }) ->
      refused settings ~is_plain ~says:not_the_account refusals
  | Account (Not_saved why) ->
      let says = Say.concat ~sep:" " (not_the_account :: Option.to_list why) in
      [ { urgent = true; says } ]
  | Account (Unconfirmed No_reply) -> [ no_answer_about_an_account ~is_earlier ]
  | Account (Unconfirmed Existing_account) -> [ existing_account ~is_earlier ]

let of_change settings (store : Models_store.t) =
  match store.told, store.setback, store.save.progress with
  | Some told, _, _ -> [ { urgent = true; says = told } ]
  | None, Some what, _ -> setback settings store what
  (* It says which key opens the panel. *)
  | None, None, Stopped { why; _ } when why = Obstacle Models_edit.Settings_moved_on -> []
  | ( None
    , None
    , Stopped
        { action; why = (Overtaken | File_changed | Obstacle _ | Not_saved _) as why } ) ->
      stopped settings action why
  | None, None, Unanswered { sent; since; doubt } -> unanswered store sent since doubt
  (* It was said on the list before the panel was opened. *)
  | None, None, Stopped { why = Refused _; _ }
  | None, None, (Quiet | Sending _ | Rereading _ | Settling _) ->
      []

let in_panel settings store = of_choice settings store @ of_change settings store

let joining (store : Models_store.t) joining =
  let connecting = calm ~ko:"연결하는 중입니다." ~en:"Connecting it." in
  match store.save.progress with
  | Sending { action; _ } | Rereading { action; _ } | Settling { action; _ } ->
      if action = Connect joining then [ connecting ]
      else
        [
          on_its_way action;
          calm ~ko:"그다음에 이 계정을 연결합니다." ~en:"This account is connected after that.";
        ]
  | Stopped _ | Unanswered _ ->
      [
        urgent
          ~ko:"앞선 변경 사항이 저장되지 않아 대기 중입니다. 이 창을 닫고 먼저 처리하세요."
          ~en:
            "Waiting on an unsaved previous change. Close this window and resolve that \
             first.";
      ]
  | Quiet -> [ connecting ]
