open Masc_tui_core
open Masc_tui_protocol
open Result.Syntax

(* Only a carried package is addressed by its server-owned name. A manifest
   with the same title or id must never acquire these grants. *)
let package = "operator-quiz"

let offered ~(carried : Wire_lane_addon_packages.carried_package option)
    (preview : Wire_lane_addon_packages.addon_package_preview) =
  match carried, preview.execution with
  | Some { name; _ }, Host_process ->
      String.equal name package && String.equal preview.id package
  | None, Host_process | (None | Some _), Container _ -> false

type source = Wiki | Board | Artifacts | Tasks | Goals | World_memory

let sources = [Wiki; Board; Artifacts; Tasks; Goals; World_memory]
let name = function
  | Wiki -> "wiki" | Board -> "board" | Artifacts -> "artifacts"
  | Tasks -> "tasks" | Goals -> "goals" | World_memory -> "world_memory"

let label = function
  | Wiki -> Say.literal "Wiki"
  | Board -> Say.make ~ko:"Board 공개 글" ~en:"Public Board posts"
  | Artifacts -> Say.make ~ko:"게시된 공유 Artifact" ~en:"Published shared Artifacts"
  | Tasks -> Say.literal "Task"
  | Goals -> Say.literal "Goal"
  | World_memory -> Say.make ~ko:"공유 World Memory" ~en:"Shared World Memory"

let key source = "study_" ^ name source
let is_source field = List.exists (fun source -> String.equal field (key source)) sources
let switches = ["off"; "on"]
let language = "study_language"
let timezone = "study_timezone"

let fields ~lang =
  let field key label value : Model.modal_form_field =
    { key; label; value; required = true; secret = false }
  in
  let choose source =
    field (key source) (Say.map (fun text -> "←→ " ^ text) (label source)) "off"
  in
  [ field language (Say.make ~ko:"문제 언어" ~en:"Question language") (Say.lang_code lang);
    field timezone (Say.make ~ko:"학습 시간대" ~en:"Study time zone") "UTC" ]
  @ List.map choose sources

let record source =
  let kind = Otoml.TomlString (name source) in
  let visible scope = ["visibilities", Otoml.TomlArray [Otoml.TomlString scope]] in
  let scope = match source with
    | Board -> visible "public"
    | Artifacts -> visible "shared"
    | Wiki | Tasks | Goals | World_memory -> []
  in
  Otoml.TomlTable (["source_id", kind; "kind", kind] @ scope)

let source_text ~lang ~fields ~read header =
  let say ko en = Say.resolve lang (Say.make ~ko ~en) in
  let rec selected acc = function
    | [] -> Ok (List.rev acc)
    | source :: rest ->
        match read (key source) with
        | "on" -> selected (record source :: acc) rest
        | "off" -> selected acc rest
        | _ -> Error (say "자료는 ←→로 on 또는 off를 고르세요."
                       "Choose on or off for each source with the arrow keys.")
  in
  if not (List.exists (fun (f : Model.modal_form_field) -> is_source f.key) fields)
  then Ok header
  else
    let* records = selected [] sources in
    let* () = if records <> [] then Ok () else
      Error (say "출제할 자료를 하나 이상 켜세요." "Turn on at least one source for the quiz.")
    in
    let* doc = Otoml.Parser.from_string_result header
      |> Result.map_error Chat_secrets.scrub_secrets_in_text in
    let get field = Otoml.find_opt doc Fun.id [field] in
    if get "package" <> Some (Otoml.TomlString package)
       || Option.is_some (get "manifest_path") || Option.is_some (get "binding")
    then Error (say "내장 Quiz의 설치 정보만 적으세요. 자료는 위에서 선택합니다."
                  "Keep the built-in quiz header. Choose its sources above.")
    else
      let binding = Otoml.TomlTable [
        "sources", Otoml.TomlArray [];
        "language", Otoml.TomlString (read language);
        "timezone", Otoml.TomlString (read timezone);
        "records", Otoml.TomlTableArray records;
      ] in
      Ok (header ^ "\n" ^ Otoml.Printer.to_string (Otoml.TomlTable ["binding", binding]))
