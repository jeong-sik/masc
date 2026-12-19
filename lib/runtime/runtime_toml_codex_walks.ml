open Runtime_toml_base
module Ns = Runtime_toml_namespace

let ( let* ) = Result.bind
let table = Ns.key Ns.Codex_walks
let key = "exec_globals"
let path = Ns.path Ns.Codex_walks key

type recorded =
  | Left_out (* no table, or a table without the key *)
  | Listed of Otoml.t list
  | Not_a_list
  | Not_a_table

let recorded document =
  match Otoml.find_opt document Fun.id [ table ] with
  | None -> Left_out
  | Some (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) ->
    (match List.assoc_opt key entries with
     | None -> Left_out
     | Some (Otoml.TomlArray values) -> Listed values
     | Some
         ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
         | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
         | Otoml.TomlLocalTime _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _
         | Otoml.TomlTableArray _ ) -> Not_a_list)
  | Some
      ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ ) -> Not_a_table
;;

let names values =
  partition_results
    (List.mapi
       (fun index value ->
          let entry = Printf.sprintf "%s[%d]" path index in
          match value with
          | Otoml.TomlString name ->
            if String.trim name = ""
            then Error (error entry "a global name must not be blank")
            else Ok name
          | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
          | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
          | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTable _
          | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ->
            Error (error entry "a global name must be a string"))
       values)
;;

let not_a_table = "[codex_walks] must be a TOML table"
let not_a_list = "exec_globals must be an array of strings"

let shipped_names shipped =
  let refuse detail = Error (error path ("the runtime.toml this masc build carries " ^ detail)) in
  let* document =
    match shipped () with
    | Ok document -> Ok document
    | Error detail -> refuse ("cannot be read: " ^ detail)
  in
  match recorded document with
  | Listed values -> names values
  | Left_out -> refuse "records no codex_walks.exec_globals"
  | Not_a_table -> refuse ("is wrong: " ^ not_a_table)
  | Not_a_list -> refuse ("is wrong: " ^ not_a_list)
;;

let parse_exec_globals ~shipped document =
  match recorded document with
  | Listed values -> names values
  | Left_out -> shipped_names shipped
  | Not_a_table -> Error (error table not_a_table)
  | Not_a_list -> Error (error path not_a_list)
;;
