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
  | Change _ | Read_file ->
      urgent ~ko:"그 사이에 다른 곳에서 여기를 바꿨습니다. 그래도 바꿀까요?"
        ~en:"Somebody changed this meanwhile. Change it anyway?"
  | Connect _ ->
      urgent ~ko:"그 사이에 다른 곳에서 설정을 바꿨습니다. 그래도 연결할까요?"
        ~en:"Somebody changed the settings meanwhile. Connect it anyway?"
  | Take_back ->
      urgent ~ko:"그 사이에 설정이 바뀌었습니다. 그래도 되돌릴까요?"
        ~en:"The settings changed meanwhile. Take it back anyway?"

(* The same can hold for several steps. *)
let once sentences =
  List.fold_left
    (fun said sentence -> if List.mem sentence said then said else said @ [ sentence ])
    [] sentences

let stopped settings action ~says_refusal = function
  | Refused refusals ->
      let not_yet =
        match action with
        | Change _ | Take_back -> Say.make ~ko:"아직 저장하지 않았습니다." ~en:"Not saved yet."
        | Connect _ -> Say.make ~ko:"아직 연결하지 않았습니다." ~en:"Not connected yet."
        | Read_file -> not_done action
      in
      { urgent = true; says = not_yet }
      :: once
           (List.map
              (fun refusal : Models_sentence.t ->
                { urgent = false; says = Models_refusal.refusal settings refusal })
              (List.filter says_refusal refusals))
  | Overtaken -> [ overtaken action ]
  | File_changed ->
      [
        (match action with
         | Connect _ ->
             urgent ~ko:"설정 파일이 밖에서 바뀌어 아직 연결하지 않았습니다."
               ~en:"Not connected: the settings file was changed outside MASC."
         | Change _ | Take_back | Read_file ->
             urgent ~ko:"설정 파일이 밖에서 바뀌어 아직 저장하지 않았습니다."
               ~en:"Not saved: the settings file was changed outside MASC.");
      ]
  | Obstacle obstacle ->
      [ { urgent = true; says = Models_refusal.obstacle settings obstacle } ]
  | Not_saved reason ->
      [
        {
          urgent = true;
          says = Say.concat ~sep:" " (not_done action :: Option.to_list reason);
        };
      ]
  | Unknown reason ->
      [
        urgent
          ~ko:
            (Printf.sprintf
               "답을 받지 못했습니다(%s). 위에 보이는 것이 지금 서버의 설정입니다." reason.ko)
          ~en:
            (Printf.sprintf
               "No answer came (%s). What you see above is what the server has now." reason.en);
      ]

let saved { what; warnings } =
  let done_ : Models_sentence.t = { urgent = false; says = what } in
  match warnings with
  | [] -> [ done_ ]
  | _ :: _ ->
      let warnings = String.concat " " warnings in
      [ done_; urgent ~ko:("다만: " ^ warnings) ~en:("But: " ^ warnings) ]

(* The settings that are shown, when they could not be read again. *)
let stale ~clock (store : Models_store.t) : Models_sentence.t list =
  match store.settings, store.read_at with
  | Value { reading = Read_failed _; _ }, Some read_at ->
      let at = Models_words.at clock read_at in
      [
        urgent
          ~ko:(Printf.sprintf "지금 상태를 읽지 못했습니다. %s에 읽은 내용입니다." at.ko)
          ~en:(Printf.sprintf "Could not read what holds now. This was read at %s." at.en);
      ]
  | Value { reading = Read_failed _; _ }, None
  | (Value { reading = Idle | Reading _; _ } | Loading _ | Absent | Unreported | Failed _), _ ->
      []

type placed = Everything | Not_beside_a_line

let line_of settings rows refusal =
  Option.bind (Models_rows.of_refusal settings refusal) (Models_rows.nearest rows)

let beside (store : Models_store.t) =
  match Observed.to_option store.settings, store.save.progress with
  | Some settings, Stopped { why = Refused refusals; _ } ->
      let rows = Models_store.rows store in
      List.filter_map
        (fun refusal ->
          Option.map
            (fun row -> (row, Models_refusal.refusal settings refusal))
            (line_of settings rows refusal))
        refusals
  | ( (Some _ | None)
    , ( Stopped
          {
            why = Refused _ | Overtaken | File_changed | Obstacle _ | Not_saved _ | Unknown _;
            _;
          }
      | Quiet | Sending _ | Rereading _ | Settling _ ) ) ->
      []

let of_store ~clock placed (store : Models_store.t) : Models_sentence.t list =
  match Observed.to_option store.settings with
  | None -> []
  | Some settings -> (
      let says_refusal refusal =
        match placed with
        | Everything -> true
        | Not_beside_a_line ->
            Option.is_none (line_of settings (Models_store.rows store) refusal)
      in
      match store.told, store.save.progress with
      | Some told, _ -> [ { urgent = true; says = told } ]
      | None, Stopped { action; why } -> stopped settings action ~says_refusal why
      | None, (Sending { action; _ } | Rereading { action; _ } | Settling { action; _ }) ->
          [ on_its_way action ]
      | None, Quiet when Option.is_some settings.changed_revision ->
          [
            urgent
              ~ko:"설정 파일이 화면 밖에서 바뀌었습니다. 바뀐 내용을 읽은 뒤에 고칠 수 있습니다."
              ~en:
                "The settings file was changed outside this screen. Read it in before you \
                 change anything.";
          ]
      | None, Quiet ->
          stale ~clock store @ List.concat_map saved (Option.to_list store.save.said))
