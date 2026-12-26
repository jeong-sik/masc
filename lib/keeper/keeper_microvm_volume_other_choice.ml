module Ask = Keeper_ask
module Names = Keeper_sandbox_microvm_work_volume
module Record = Keeper_microvm_volume_record

type t =
  | Stay
  | Copy_it
  | Switch_to of string
  | Start_empty

type answer =
  | Chosen of t
  | Not_offered_now
  | Nothing_chosen

let question_id = "other_volume"

let id = function
  | Stay -> "stay"
  | Copy_it -> "copy"
  | Switch_to volume -> "use:" ^ volume
  | Start_empty -> "start_empty"
;;

type inventory =
  | Listed of string list
  | Unavailable

let offered ~base_path ~keeper_name ~current ~inventory record =
  let open Result.Syntax in
  let* legacy = Names.work_volume_name ~keeper_name in
  let+ own = Names.scoped_work_volume_name ~base_path ~keeper_name in
  let left =
    match record with
    | None -> []
    | Some { Record.leftovers; _ } ->
      List.filter_map
        (fun { Record.left_volume; kind } ->
           match kind with
           | Record.Superseded | Record.Removed_keeper_legacy -> Some left_volume
           | Record.Partial_copy -> None)
        leftovers
  in
  let is_of_this_workspace volume =
    String.equal volume legacy
    || String.equal volume own
    || Names.is_recorded_only_work_volume_name ~base_path ~keeper_name volume
  in
  let others =
    match inventory with
    | Unavailable -> []
    | Listed listed ->
      List.sort_uniq String.compare (legacy :: left)
      |> List.filter (fun volume ->
        is_of_this_workspace volume
        && List.mem volume listed
        && not (String.equal volume current))
  in
  (Stay :: (if String.equal current legacy then [ Copy_it ] else []))
  @ List.map (fun volume -> Switch_to volume) others
  @ [ Start_empty ]
;;

let words ~copying = function
  | Stay -> "지금 볼륨을 계속 쓴다", "바뀌는 것이 없습니다."
  | Copy_it -> "지금 볼륨을 복사해서 쓴다", copying
  | Switch_to volume ->
    ( Printf.sprintf "볼륨 %s로 바꾼다" volume
    , if Option.is_some (Names.volume_workspace_hash volume)
      then
        "이 Keeper나, 같은 이름으로 전에 있던 Keeper가 쓰던 볼륨입니다. 그 볼륨에 남아 있는 파일로 \
         일합니다."
      else
        "여러 작업 공간이 함께 쓸 수 있는 옛 이름의 볼륨입니다. 다른 작업 공간이 적혀 있으면 복사할지 \
         한 번 더 묻고, 그 질문에 답할 때까지 샌드박스는 켜지지 않습니다." )
  | Start_empty -> "새로 시작한다", "빈 새 볼륨을 씁니다. 작업 폴더가 비어 있게 됩니다."
;;

let question ~current ~inventory ~copying offered =
  let open Result.Syntax in
  let* choices =
    List.fold_right
      (fun choice rest ->
         let* rest = rest in
         let label, description = words ~copying choice in
         let+ choice =
           Ask.choice ~choice_id:(id choice) ~label ~description ()
           |> Result.map_error Ask.invalid_choice_to_string
         in
         choice :: rest)
      offered (Ok [])
  in
  let prompt =
    match inventory with
    | Listed _ ->
      Printf.sprintf
        "지금 쓰는 작업 볼륨은 %s입니다. 어느 볼륨으로 일할까요?\n\n볼륨을 바꿔도 파일은 합쳐지지 \
         않습니다. 지금 볼륨은 지우지 않습니다."
        current
    | Unavailable ->
      Printf.sprintf
        "마지막으로 쓴 작업 볼륨은 %s입니다. 목록을 읽지 못했습니다. 이 볼륨이 있는 것으로 \
         확인되면 어느 볼륨으로 일할까요? 원본이 없으면 다시 묻습니다."
        current
  in
  Ask.question ~question_id ~header:"작업 볼륨" ~prompt
    ~choices ~mode:Ask.Single ~free_text:Ask.Choices_only
  |> Result.map_error Ask.invalid_question_to_string
;;

let given answers =
  List.find_map
    (fun (answer : Ask.answer) ->
       if String.equal answer.question_id question_id
       then (
         match answer.response with
         | Ask.Chose { choice_ids = [ given ] } -> Some given
         | Ask.Chose { choice_ids = [] | _ :: _ :: _ } | Ask.Wrote _ | Ask.Skipped -> None)
       else None)
    answers
;;

let chosen ~offered answers =
  match given answers with
  | None -> Nothing_chosen
  | Some given ->
    (match List.find_opt (fun choice -> String.equal (id choice) given) offered with
     | Some choice -> Chosen choice
     | None -> Not_offered_now)
;;
