open Masc_tui_core
open Masc_tui_protocol

let title = Say.make ~ko:"새 Keeper 그룹" ~en:"Create Keeper group"

let id = "keeper_group_id"
let name = "keeper_group_name"
let description = "keeper_group_description"
let instructions = "keeper_group_instructions"
let goals = "keeper_group_goals"

let fields =
  let field ?(required = false) key ~ko ~en =
    { Model.key; label = Say.make ~ko ~en; value = ""; required; secret = false }
  in
  [ field ~required:true id ~ko:"그룹 ID" ~en:"Group ID";
    field name ~ko:"표시 이름" ~en:"Display name";
    field description ~ko:"설명" ~en:"Description";
    field instructions ~ko:"그룹 지시문" ~en:"Group instructions";
    field goals ~ko:"목표 ID" ~en:"Goal IDs" ]

let multiline key = List.mem key [ description; instructions; goals ]

let help key =
  if String.equal key id then
    Some (Say.make
      ~ko:"예) news-desk · 영문 소문자와 숫자 사이에 붙임표를 쓸 수 있습니다."
      ~en:"Use lowercase letters and digits, with single hyphens between them, e.g. news-desk.")
  else if String.equal key name then
    Some (Say.make ~ko:"비우면 그룹 ID를 표시합니다." ~en:"Leave blank to show the group ID.")
  else if String.equal key goals then
    Some (Say.make ~ko:"이미 만든 목표의 ID를 한 줄에 하나씩 적으세요."
      ~en:"Enter one existing goal ID per line.")
  else None

let creation ~raw_text : Wire_keeper_group.creation =
  let text key = String.trim (raw_text key) in
  let group_id = text id in
  { id = group_id;
    name = (match text name with "" -> group_id | supplied -> supplied);
    description = raw_text description;
    instructions = raw_text instructions;
    goals = String.split_on_char '\n' (raw_text goals)
      |> List.filter_map Wire_common.nonblank_text }
