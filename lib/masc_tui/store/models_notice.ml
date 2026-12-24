open Masc_tui_core
open Models_save
open Models_sentence

let on_its_way = function
  | Change _ -> calm ~ko:"저장하는 중입니다." ~en:"Saving."
  | Connect { label; _ } ->
      calm ~ko:(label ^ " 계정을 연결하는 중입니다.") ~en:(Printf.sprintf "Connecting %s." label)
  | Take_back -> calm ~ko:"되돌리는 중입니다." ~en:"Taking it back."
  | Read_file -> calm ~ko:"바뀐 설정 파일을 읽는 중입니다." ~en:"Reading the changed settings file."

let not_done = function
  | Change _ -> Say.make ~ko:"저장하지 못했습니다." ~en:"Could not save."
  | Connect { label; _ } ->
      Say.make
        ~ko:(label ^ " 계정을 연결하지 못했습니다.")
        ~en:(Printf.sprintf "Could not connect %s." label)
  | Take_back -> Say.make ~ko:"되돌리지 못했습니다." ~en:"Could not take it back."
  | Read_file ->
      Say.make ~ko:"바뀐 설정 파일을 쓸 수 없습니다. 파일을 고친 뒤 다시 읽으세요."
        ~en:"The changed settings file cannot be used. Correct it, then read it again."

let overtaken = function
  | Change _ | Connect _ | Read_file ->
      urgent ~ko:"그 사이에 다른 곳에서 여기를 바꿨습니다. 그래도 바꿀까요?"
        ~en:"Somebody changed this meanwhile. Change it anyway?"
  | Take_back ->
      urgent ~ko:"그 사이에 설정이 바뀌었습니다. 그래도 되돌릴까요?"
        ~en:"The settings changed meanwhile. Take it back anyway?"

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
    | Change _ | Connect _ -> Say.make ~ko:"저장됐는지" ~en:"whether this was saved"
    | Take_back -> Say.make ~ko:"되돌렸는지" ~en:"whether this was taken back"
    | Read_file -> Say.make ~ko:"파일을 읽었는지" ~en:"whether the file was read"
  in
  match since, action with
  | Not_read, _ when could_not_read ->
      Say.make
        ~ko:(was_done.ko ^ " 아직 모릅니다. 서버와 다시 이어지면 확인합니다.")
        ~en:
          (Printf.sprintf "It is not known yet %s. It will be checked once the server answers \
                           again."
             was_done.en)
  | Not_read, _ ->
      Say.make ~ko:(was_done.ko ^ " 확인하는 중입니다.")
        ~en:(Printf.sprintf "Looking %s." was_done.en)
  | As_before, Change _ ->
      Say.make ~ko:"저장되지 않았습니다. 다시 저장하세요." ~en:"It was not saved. Save it again."
  | As_before, Connect _ -> Say.make ~ko:"저장되지 않았습니다." ~en:"It was not saved."
  | As_before, Take_back ->
      Say.make ~ko:"되돌리지 못했습니다. 다시 되돌리세요."
        ~en:"Could not take it back. Take it back again."
  | As_before, Read_file ->
      Say.make ~ko:"파일은 아직 읽지 않았습니다." ~en:"The file is not read yet."
  | Moved_on, _ ->
      Say.make ~ko:"위에 보이는 것이 지금 서버의 설정입니다."
        ~en:"What you see above is what the server has now."

let stopped settings action = function
  | Refused { refusals; on = _ } ->
      let says =
        match action with
        | Change _ -> not_yet
        | Connect _ -> could_not_connect
        | Take_back | Read_file -> not_done action
      in
      refused settings ~is_plain:nothing_is_plain ~says refusals
  | Overtaken -> [ overtaken action ]
  | File_changed -> (
      match action with
      | Take_back ->
          [
            urgent ~ko:"설정 파일이 밖에서 바뀌어 아직 되돌리지 않았습니다."
              ~en:"Not taken back: the settings file was changed outside MASC.";
          ]
      | Change _ | Connect _ | Read_file ->
          [
            urgent ~ko:"설정 파일이 밖에서 바뀌어 아직 저장하지 않았습니다."
              ~en:"Not saved: the settings file was changed outside MASC.";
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

let unanswered (store : Models_store.t) (sent : sent) ~(reason : Say.t) since =
  let could_not_read = Models_store.could_not_read store in
  let now = no_answer ~could_not_read sent.action since in
  [
    urgent
      ~ko:(Printf.sprintf "답을 받지 못했습니다(%s). %s" reason.ko now.ko)
      ~en:(Printf.sprintf "No answer came (%s). %s" reason.en now.en);
  ]

let saved { what; warnings } =
  let done_ : Models_sentence.t = { urgent = false; says = what } in
  match warnings with
  | [] -> [ done_ ]
  | _ :: _ ->
      let warnings = Say.concat ~sep:" " warnings in
      [ done_; urgent ~ko:("다만: " ^ warnings.ko) ~en:("But: " ^ warnings.en) ]

(* The settings that are shown, when they could not be read again. *)
let stale ~clock (store : Models_store.t) : Models_sentence.t list =
  match store.read_at, Models_store.why_not_read store with
  | Some read_at, Some why ->
      let at = Models_words.at clock read_at in
      [
        urgent
          ~ko:(Printf.sprintf "지금 상태를 읽지 못했습니다. %s에 읽은 내용입니다." at.ko)
          ~en:(Printf.sprintf "Could not read what holds now. Last read: %s." at.en);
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
      ~ko:"설정 파일이 화면 밖에서 바뀌었습니다. 바뀐 내용을 읽은 뒤에 고칠 수 있습니다."
      ~en:
        "The settings file was changed outside this screen. Read it in before you change \
         anything."
  else
    Say.make ~ko:"서버가 아직 설정 파일을 읽지 않았습니다. 읽은 뒤에 고칠 수 있습니다."
      ~en:
        "The server has not read the settings file yet. Read it in before you change \
         anything."

let account_changed (store : Models_store.t) =
  match Observed.to_option store.settings with
  | Some { file = Unread { is_running; _ }; _ } -> file_unread ~is_running
  | Some { file = Running | Rejected _; _ } | None ->
      Say.make
        ~ko:"그 사이에 다른 곳에서 여기를 바꿨습니다. 그래도 하려면 다시 누르세요."
        ~en:"Somebody changed this meanwhile. Press again to do it anyway."

let of_store ~clock (store : Models_store.t) : Models_sentence.t list =
  match Observed.to_option store.settings with
  | None -> []
  | Some settings -> (
      let and_the_save_before = function
        | Read_file -> List.concat_map saved (Option.to_list store.save.said)
        | Change _ | Connect _ | Take_back -> []
      in
      match store.told, store.save.progress with
      | Some told, _ -> [ { urgent = true; says = told } ]
      | None, Stopped { action; why } ->
          stopped settings action (left_to_say settings store action why)
          @ and_the_save_before action
      | None, Unanswered { sent; reason; since } ->
          unanswered store sent ~reason since @ and_the_save_before sent.action
      | None, (Sending { action; _ } | Rereading { action; _ } | Settling { action; _ }) ->
          [ on_its_way action ]
      | None, Quiet -> (
          match settings.file with
          | Unread { is_running; _ } -> [ { urgent = true; says = file_unread ~is_running } ]
          | Running | Rejected _ ->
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
  | Model { purpose = First_of _; _ } ->
      Option.fold ~none:false
        ~some:(fun owner -> Result.is_error (Models_edit.steps settings owner))
        owner
  | Model { purpose = Everywhere _ | Describe _; _ }
  | Keepers _ | Orders _ | Menu _ | Value _ | Connect _ | Get_in _ | Joining _ | Check _
  | Disconnect _ | Remove_login _ ->
      false

(* The same login, key or address makes no second account, so asking for it once more
   does no harm. The server says which account has it. *)
let no_answer_about_an_account ~is_earlier (why : Say.t) =
  if is_earlier then
    urgent
      ~ko:(Printf.sprintf "앞서 고른 계정을 연결했는지 답을 받지 못했습니다(%s)." why.ko)
      ~en:
        (Printf.sprintf "No answer came about the account you chose before this (%s)." why.en)
  else
    urgent
      ~ko:
        (Printf.sprintf
           "답을 받지 못했습니다(%s). 다시 연결해 보세요. 이미 연결됐으면 그 계정을 알려 줍니다."
           why.ko)
      ~en:
        (Printf.sprintf
           "No answer came (%s). Connect it again. If it is connected already, you are told \
            which account it is."
           why.en)

let setback settings (store : Models_store.t) ({ what; is_earlier } : Models_store.setback) =
  let is_plain place =
    (not is_earlier)
    && Option.fold ~none:false ~some:(fun panel -> is_about settings panel place) store.panel
  in
  let not_the_change =
    if is_earlier then
      Say.make ~ko:"앞서 바꾼 것은 저장하지 못했습니다."
        ~en:"The change before this one was not saved."
    else not_yet
  in
  let not_the_account =
    if is_earlier then
      Say.make ~ko:"앞서 고른 계정은 연결하지 못했습니다."
        ~en:"The account you chose before this was not connected."
    else could_not_connect
  in
  match what with
  | Change { refusals; on = _ } -> refused settings ~is_plain ~says:not_the_change refusals
  | Account (Refused { refusals; on = _ }) ->
      refused settings ~is_plain ~says:not_the_account refusals
  | Account (Not_saved why) ->
      let says = Say.concat ~sep:" " (not_the_account :: Option.to_list why) in
      [ { urgent = true; says } ]
  | Account (No_answer why) -> [ no_answer_about_an_account ~is_earlier why ]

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
  | None, None, Unanswered { sent; reason; since } -> unanswered store sent ~reason since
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
          ~ko:"앞에서 바꾼 것이 저장되지 않아 기다리고 있습니다. 이 창을 닫고 먼저 정하세요."
          ~en:
            "It waits for a change that was not saved. Close this window and settle that \
             first.";
      ]
  | Quiet -> [ connecting ]
