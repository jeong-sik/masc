open Result.Syntax

type provider = Codex | Claude | Antigravity

type t =
  { id : string
  ; provider : provider
  ; path : string
  ; plugins : string list
  }

let key = Runtime_toml_namespace.(key Skills) ^ ".marketplaces"
let source_prefix item = "market." ^ item.id ^ "."

let provider_name = function
  | Codex -> "codex"
  | Claude -> "claude"
  | Antigravity -> "antigravity"
;;

let provider_of_string = function
  | "codex" -> Ok Codex
  | "claude" -> Ok Claude
  | "antigravity" -> Ok Antigravity
  | _ -> Error "마켓플레이스 형식은 codex, claude, antigravity 중 하나여야 합니다."
;;

let root path =
  let path =
    if String.ends_with ~suffix:"/" path then String.sub path 0 (String.length path - 1)
    else path
  in
  match String.split_on_char '/' path with
  | "" :: (_ :: _ as parts)
    when not (String.exists Char.Ascii.is_control path)
         && List.for_all (function "" | "." | ".." -> false | _ -> true) parts -> Ok path
  | _ -> Error "MASC 서버의 절대 폴더 경로를 입력하세요. . 또는 .. 경로는 쓸 수 없습니다."
;;

let make ~id ~provider ~path ~plugins =
  let* path = root path in
  if not (Safe_identifier.is_portable_name id) || String.contains id '.' || String.exists Char.Ascii.is_control id
  then Error "출처 ID에는 영문, 숫자, - 및 _ 만 쓸 수 있습니다."
  else if not (List.for_all (fun name ->
    Safe_identifier.is_portable_name name && not (String.exists Char.Ascii.is_control name)) plugins)
  then Error "플러그인 이름에 쓸 수 없는 문자가 있습니다."
  else if List.length (List.sort_uniq String.compare plugins) <> List.length plugins
  then Error "같은 플러그인을 두 번 등록할 수 없습니다."
  else Ok { id; provider; path; plugins }
;;

let entry fields =
  let open Keeper_toml_loader in
  let string field =
    toml_string_opt fields field |> Option.to_result ~none:(field ^ " 문자열이 필요합니다.")
  in
  let* () =
    match List.find_opt (fun (k, _) -> not (List.mem k [ "id"; "provider"; "path"; "plugins" ])) fields with
    | Some (k, _) -> Error ("알 수 없는 설정입니다. " ^ k)
    | None -> Ok ()
  in
  let* id = string "id" in
  let* format = string "provider" in
  let* provider = provider_of_string format in
  let* path = string "path" in
  let* plugins =
    match List.assoc_opt "plugins" fields with
    | Some (Toml_string_array names) -> Ok names
    | Some (Toml_string _ | Toml_int _ | Toml_float _ | Toml_bool _ | Toml_table _
           | Toml_array _ | Toml_inline_table _ | Toml_table_array _ | Toml_offset_datetime _
           | Toml_local_date _ | Toml_local_datetime _ | Toml_local_time _)
    | None -> Error "plugins에 플러그인 이름 배열이 필요합니다."
  in
  make ~id ~provider ~path ~plugins
;;

let of_document doc =
  let open Keeper_toml_loader in
  let rec read acc = function
    | [] -> Ok (List.rev acc)
    | (Keeper_toml_loader.Toml_table fields | Toml_inline_table fields) :: rest ->
      let* item = entry fields in
      if List.exists (fun other -> other.id = item.id) acc
      then Error ("이미 사용 중인 출처 ID입니다. " ^ item.id)
      else if List.exists (fun other -> other.provider = item.provider && other.path = item.path) acc
      then Error ("이미 등록된 출처입니다. " ^ item.id)
      else read (item :: acc) rest
    | (Toml_string _ | Toml_int _ | Toml_float _ | Toml_bool _ | Toml_string_array _
      | Toml_array _ | Toml_table_array _ | Toml_offset_datetime _ | Toml_local_datetime _
      | Toml_local_date _ | Toml_local_time _) :: _ ->
      Error "마켓플레이스 항목에는 테이블이 필요합니다."
  in
  match List.assoc_opt key doc with
  | None -> Ok []
  | Some (Keeper_toml_loader.Toml_table_array values) -> read [] values
  | Some (Toml_string _ | Toml_int _ | Toml_float _ | Toml_bool _ | Toml_string_array _
         | Toml_array _ | Toml_table _ | Toml_inline_table _ | Toml_offset_datetime _
         | Toml_local_date _ | Toml_local_datetime _ | Toml_local_time _) ->
    Error ("[[" ^ key ^ "]] 테이블 배열이 필요합니다.")
;;

let to_yojson t =
  `Assoc
    [ "id", `String t.id
    ; "provider", `String (provider_name t.provider)
    ; "path", `String t.path
    ; "plugins", `List (List.map (fun name -> `String name) t.plugins)
    ]
;;
