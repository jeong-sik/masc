type source_id = string

type anchor =
  | Base_path
  | User_home
  | Absolute

type access =
  | Read_only
  | Read_write

type resource_read_max_bytes = int

type source =
  { id : source_id
  ; anchor : anchor
  ; configured_path : string
  ; access : access
  ; marketplace_root : string option
  }

type available_list =
  | Deferred
  | Names
  | Names_and_descriptions
[@@deriving enumerate]

type t =
  { resource_read_max_bytes : resource_read_max_bytes option
  ; available_list : available_list
  ; sources : source list
  ; marketplaces : Skill_marketplace_config.t list
  }

type source_field =
  | Id
  | Anchor
  | Path
  | Access

type value_kind =
  | String
  | Integer
  | Float
  | Boolean
  | Array
  | Table
  | Table_array
  | Date_time

type path_rejection =
  | Contains_nul
  | Expected_relative
  | Expected_absolute
  | Empty_component
  | Current_directory_component
  | Parent_directory_component

type anchor_rejection =
  | Empty_anchor
  | Relative_anchor
  | Anchor_contains_nul

type diagnostic =
  | Toml_syntax of string
  | Missing_resource_read_policy
  | Unexpected_skill_field of string
  | Invalid_marketplace of string
  | Invalid_available_list_type of value_kind
  | Unsupported_available_list of string
  | Invalid_sources_type of value_kind
  | Invalid_source_entry_type of
      { index : int
      ; actual : value_kind
      }
  | Missing_source_field of
      { index : int
      ; field : source_field
      }
  | Invalid_source_field_type of
      { index : int
      ; field : source_field
      ; actual : value_kind
      }
  | Unexpected_source_field of
      { index : int
      ; field : string
      }
  | Invalid_source_id of
      { index : int
      ; value : string
      }
  | Unsupported_anchor of
      { index : int
      ; value : string
      }
  | Unsupported_access of
      { index : int
      ; value : string
      }
  | Invalid_source_path of
      { index : int
      ; rejection : path_rejection
      }
  | Duplicate_source_id of
      { first_index : int
      ; duplicate_index : int
      ; id : source_id
      }

type resolution =
  | Resolved of string
  | Anchor_unavailable of anchor
  | Anchor_invalid of
      { anchor : anchor
      ; rejection : anchor_rejection
      }
  | Path_rejected of path_rejection

type resolved_source =
  { source : source
  ; resolution : resolution
  }

let source_id_to_string id = id
let resource_read_max_bytes_to_int value = value

let source_id_of_string id =
  if Safe_identifier.is_portable_name id
  then Ok id
  else Error (Printf.sprintf "invalid Skill source id %S" id)
;;

let top_level_namespace = Runtime_toml_namespace.(key Skills)

let anchor_to_string = function
  | Base_path -> "base-path"
  | User_home -> "user-home"
  | Absolute -> "absolute"
;;

let access_to_string = function
  | Read_only -> "read-only"
  | Read_write -> "read-write"
;;

let default_available_list = Deferred

let available_list_to_string = function
  | Deferred -> "deferred"
  | Names -> "names"
  | Names_and_descriptions -> "names-and-descriptions"
;;

let value_kind = function
  | Keeper_toml_loader.Toml_string _ -> String
  | Toml_int _ -> Integer
  | Toml_float _ -> Float
  | Toml_bool _ -> Boolean
  | Toml_string_array _ | Toml_array _ -> Array
  | Toml_table _ | Toml_inline_table _ -> Table
  | Toml_table_array _ -> Table_array
  | Toml_offset_datetime _ | Toml_local_datetime _ | Toml_local_date _
  | Toml_local_time _ -> Date_time
;;

let value_kind_to_string = function
  | String -> "string"
  | Integer -> "integer"
  | Float -> "float"
  | Boolean -> "boolean"
  | Array -> "array"
  | Table -> "table"
  | Table_array -> "table array"
  | Date_time -> "date/time"
;;

let source_field_to_string = function
  | Id -> "id"
  | Anchor -> "anchor"
  | Path -> "path"
  | Access -> "access"
;;

let path_rejection_to_string = function
  | Contains_nul -> "contains a NUL byte"
  | Expected_relative -> "must be relative to its anchor"
  | Expected_absolute -> "must be absolute for the absolute anchor"
  | Empty_component -> "contains an empty path component"
  | Current_directory_component -> "contains a current-directory component"
  | Parent_directory_component -> "contains a parent-directory component"
;;

let anchor_rejection_to_string = function
  | Empty_anchor -> "anchor is empty"
  | Relative_anchor -> "anchor must be absolute"
  | Anchor_contains_nul -> "anchor contains a NUL byte"
;;

type notice = Ignored_resource_read_max_bytes of Keeper_toml_loader.toml_value

(* One cap for every Skill file: the SKILL.md source an editor, publish or
   validate accepts, and the bundled resource a reader returns. The inline
   tool-result boundary is not a read bound: keeper_skill hands a body or
   resource over it to the tool projection, which stores it and returns a
   structured handle with a preview (#54389, #39054). *)
let skill_file_max_bytes = 1_048_576

let ignored_value_to_string = function
  | Keeper_toml_loader.Toml_int value -> string_of_int value
  | Toml_string value -> Printf.sprintf "%S" value
  | Toml_float value -> string_of_float value
  | Toml_bool value -> string_of_bool value
  | (Keeper_toml_loader.Toml_string_array _ | Keeper_toml_loader.Toml_array _ | Keeper_toml_loader.Toml_table _ | Keeper_toml_loader.Toml_inline_table _ | Keeper_toml_loader.Toml_table_array _ | Keeper_toml_loader.Toml_offset_datetime _ | Keeper_toml_loader.Toml_local_datetime _ | Keeper_toml_loader.Toml_local_date _ | Keeper_toml_loader.Toml_local_time _) as value -> Printf.sprintf "<%s>" (value_kind_to_string (value_kind value))
;;

let notice_to_string = function
  | Ignored_resource_read_max_bytes value ->
    Printf.sprintf
      "[skills] resource-read-max-bytes = %s is ignored: the Skill resource \
       read bound is the Skill file cap (%d bytes). Delete the line; the next \
       version refuses it (#39284)"
      (ignored_value_to_string value)
      skill_file_max_bytes
;;

let diagnostic_to_string = function
  | Toml_syntax detail -> "invalid runtime TOML: " ^ detail
  | Missing_resource_read_policy ->
    "[skills] must be configured before package Skill resources are exported"
  | Unexpected_skill_field field ->
    Printf.sprintf "skills has unexpected field %S" field
  | Invalid_marketplace detail -> Skill_marketplace_config.key ^ ": " ^ detail
  | Invalid_available_list_type actual ->
    Printf.sprintf
      "skills.available-list must be a string, got %s"
      (value_kind_to_string actual)
  | Unsupported_available_list value ->
    Printf.sprintf
      "skills.available-list is unsupported: %S (choose from %s)"
      value
      (all_of_available_list
       |> List.map (fun choice -> Printf.sprintf "%S" (available_list_to_string choice))
       |> String.concat ", ")
  | Invalid_sources_type actual ->
    Printf.sprintf
      "skills.sources must be an array of tables, got %s"
      (value_kind_to_string actual)
  | Invalid_source_entry_type { index; actual } ->
    Printf.sprintf
      "skills.sources[%d] must be a table, got %s"
      index
      (value_kind_to_string actual)
  | Missing_source_field { index; field } ->
    Printf.sprintf
      "skills.sources[%d] is missing %s"
      index
      (source_field_to_string field)
  | Invalid_source_field_type { index; field; actual } ->
    Printf.sprintf
      "skills.sources[%d].%s must be a string, got %s"
      index
      (source_field_to_string field)
      (value_kind_to_string actual)
  | Unexpected_source_field { index; field } ->
    Printf.sprintf "skills.sources[%d] has unexpected field %S" index field
  | Invalid_source_id { index; value } ->
    Printf.sprintf "skills.sources[%d].id is not a portable identifier: %S" index value
  | Unsupported_anchor { index; value } ->
    Printf.sprintf "skills.sources[%d].anchor is unsupported: %S" index value
  | Unsupported_access { index; value } ->
    Printf.sprintf "skills.sources[%d].access is unsupported: %S" index value
  | Invalid_source_path { index; rejection } ->
    Printf.sprintf
      "skills.sources[%d].path %s"
      index
      (path_rejection_to_string rejection)
  | Duplicate_source_id { first_index; duplicate_index; id } ->
    Printf.sprintf
      "skills.sources[%d].id duplicates skills.sources[%d].id %S"
      duplicate_index
      first_index
      id
;;

let rejection_message ~config_path diagnostics =
  Printf.sprintf
    "Skill configuration rejected: %s (file: %s)"
    (String.concat "; " (List.map diagnostic_to_string diagnostics))
    config_path
;;

let notice_message ~config_path notices =
  Printf.sprintf
    "Skill configuration notice: %s (file: %s)"
    (String.concat "; " (List.map notice_to_string notices))
    config_path
;;

let field_of_name = function
  | "id" -> Some Id
  | "anchor" -> Some Anchor
  | "path" -> Some Path
  | "access" -> Some Access
  | _ -> None
;;

let string_field ~index ~field fields =
  let key = source_field_to_string field in
  match List.assoc_opt key fields with
  | None -> Error (Missing_source_field { index; field })
  | Some (Keeper_toml_loader.Toml_string value) -> Ok value
  | Some
      (( Keeper_toml_loader.Toml_int _ | Toml_float _ | Toml_bool _
       | Toml_string_array _ | Toml_array _ | Toml_table _ | Toml_inline_table _
       | Toml_table_array _ | Toml_offset_datetime _ | Toml_local_datetime _
       | Toml_local_date _ | Toml_local_time _ ) as value) ->
    Error (Invalid_source_field_type { index; field; actual = value_kind value })
;;

let anchor_of_string ~index = function
  | "base-path" -> Ok Base_path
  | "user-home" -> Ok User_home
  | "absolute" -> Ok Absolute
  | value -> Error (Unsupported_anchor { index; value })
;;

let access_of_string ~index = function
  | "read-only" -> Ok Read_only
  | "read-write" -> Ok Read_write
  | value -> Error (Unsupported_access { index; value })
;;

let relative_path_rejection path =
  if String.contains path '\000'
  then Some Contains_nul
  else if not (Filename.is_relative path)
  then Some Expected_relative
  else
    let rec inspect = function
      | [] -> None
      | "" :: _ -> Some Empty_component
      | "." :: _ -> Some Current_directory_component
      | ".." :: _ -> Some Parent_directory_component
      | _ :: rest -> inspect rest
    in
    inspect (String.split_on_char '/' path)
;;

let absolute_path_rejection path =
  if String.contains path '\000'
  then Some Contains_nul
  else if Filename.is_relative path
  then Some Expected_absolute
  else None
;;

let path_rejection anchor path =
  match anchor with
  | Base_path | User_home -> relative_path_rejection path
  | Absolute -> absolute_path_rejection path
;;

let collect_results results =
  let values_rev, diagnostics_rev =
    List.fold_left
      (fun (values, diagnostics) result ->
         match result with
         | Ok value -> value :: values, diagnostics
         | Error diagnostic -> values, diagnostic :: diagnostics)
      ([], [])
      results
  in
  List.rev values_rev, List.rev diagnostics_rev
;;

let parse_source ~index fields =
  let unexpected =
    List.filter_map
      (fun (key, _) ->
         match field_of_name key with
         | Some _ -> None
         | None -> Some (Unexpected_source_field { index; field = key }))
      fields
  in
  let id = string_field ~index ~field:Id fields in
  let anchor = string_field ~index ~field:Anchor fields in
  let configured_path = string_field ~index ~field:Path fields in
  let access = string_field ~index ~field:Access fields in
  let values, field_diagnostics = collect_results [ id; anchor; configured_path; access ] in
  match values, unexpected @ field_diagnostics with
  | [ id; anchor; configured_path; access ], [] ->
    let id =
      if Safe_identifier.is_portable_name id
      then Ok id
      else Error (Invalid_source_id { index; value = id })
    in
    let anchor = anchor_of_string ~index anchor in
    let access = access_of_string ~index access in
    (match id, anchor, access with
     | Ok id, Ok anchor, Ok access ->
       (match path_rejection anchor configured_path with
        | None -> Ok { id; anchor; configured_path; access; marketplace_root = None }
        | Some rejection -> Error [ Invalid_source_path { index; rejection } ])
     | Error _, _, _ | Ok _, Error _, _ | Ok _, Ok _, Error _ ->
       let diagnostics =
         [ (match id with
            | Error diagnostic -> Some diagnostic
            | Ok _ -> None)
         ; (match anchor with
            | Error diagnostic -> Some diagnostic
            | Ok _ -> None)
         ; (match access with
            | Error diagnostic -> Some diagnostic
            | Ok _ -> None)
         ]
         |> List.filter_map Fun.id
       in
       Error diagnostics)
  | _, diagnostics -> Error diagnostics
;;

let parse_entry ~index = function
  | Keeper_toml_loader.Toml_table fields
  | Toml_inline_table fields -> parse_source ~index fields
  | ( Toml_string _ | Toml_int _ | Toml_float _ | Toml_bool _ | Toml_string_array _
    | Toml_array _ | Toml_table_array _ | Toml_offset_datetime _
    | Toml_local_datetime _ | Toml_local_date _ | Toml_local_time _ ) as value ->
    Error [ Invalid_source_entry_type { index; actual = value_kind value } ]
;;

let resource_read_max_bytes_key = top_level_namespace ^ ".resource-read-max-bytes"
let sources_key = top_level_namespace ^ ".sources"
let available_list_key = top_level_namespace ^ ".available-list"

let available_list_of_doc doc =
  match List.assoc_opt available_list_key doc with
  | None -> Ok default_available_list
  | Some (Keeper_toml_loader.Toml_string value) ->
    List.find_opt
      (fun choice -> String.equal (available_list_to_string choice) value)
      all_of_available_list
    |> Option.to_result ~none:(Unsupported_available_list value)
  | Some
      (( Keeper_toml_loader.Toml_int _ | Toml_float _ | Toml_bool _
       | Toml_string_array _ | Toml_array _ | Toml_table _ | Toml_inline_table _
       | Toml_table_array _ | Toml_offset_datetime _ | Toml_local_datetime _
       | Toml_local_date _ | Toml_local_time _ ) as value) ->
    Error (Invalid_available_list_type (value_kind value))
;;

(* Deprecated for one version (task-1779 B): the bound is fixed, so a key
   left in an installed runtime.toml is ignored with a notice instead of
   refused. Refusing it at once would empty every Keeper's catalog the way
   #39040 did. #39284 refuses it in the next version. *)
let resource_read_max_bytes ~configured doc =
  let bound = if configured then Some skill_file_max_bytes else None in
  match List.assoc_opt resource_read_max_bytes_key doc with
  | None -> bound, []
  | Some value -> bound, [ Ignored_resource_read_max_bytes value ]
;;

let source_entries doc =
  match List.assoc_opt sources_key doc with
  | None -> Ok []
  | Some (Keeper_toml_loader.Toml_table_array entries) -> Ok entries
  | Some
      (( Keeper_toml_loader.Toml_string _ | Toml_int _ | Toml_float _ | Toml_bool _
       | Toml_string_array _ | Toml_array _ | Toml_table _ | Toml_inline_table _
       | Toml_offset_datetime _ | Toml_local_datetime _ | Toml_local_date _
       | Toml_local_time _ ) as value) ->
    Error (Invalid_sources_type (value_kind value))
;;

module String_map = Map.Make (String)

let duplicate_diagnostics indexed_sources =
  let seen = ref String_map.empty in
  indexed_sources
  |> List.filter_map (fun (index, source) ->
    match String_map.find_opt source.id !seen with
    | None ->
      seen := String_map.add source.id index !seen;
      None
    | Some first_index ->
      Some
        (Duplicate_source_id
           { first_index; duplicate_index = index; id = source.id }))
;;

let parse_doc doc =
  let namespace_prefix = top_level_namespace ^ "." in
  let known_fields =
    [ resource_read_max_bytes_key
    ; available_list_key
    ; sources_key
    ; Skill_marketplace_config.key
    ]
  in
  let configured =
    List.exists (fun (key, _) -> String.starts_with ~prefix:namespace_prefix key) doc
  in
  let unexpected =
    List.filter_map
      (fun (key, _) ->
         if
           String.starts_with ~prefix:namespace_prefix key
           && not (List.mem key known_fields)
         then
           Some
             (Unexpected_skill_field
                (String.sub
                   key
                   (String.length namespace_prefix)
                   (String.length key - String.length namespace_prefix)))
         else None)
      doc
  in
  let resource_read_max_bytes, notices = resource_read_max_bytes ~configured doc in
  let marketplaces, marketplace_diagnostics =
    match Skill_marketplace_config.of_document doc with
    | Ok items -> items, []
    | Error detail -> [], [ Invalid_marketplace detail ]
  in
  let available_list, available_list_diagnostics =
    match available_list_of_doc doc with
    | Ok available_list -> available_list, []
    | Error diagnostic -> default_available_list, [ diagnostic ]
  in
  let entries, source_container_diagnostics =
    match source_entries doc with
    | Ok entries -> entries, []
    | Error diagnostic -> [], [ diagnostic ]
  in
  let parsed_entries =
    List.mapi (fun index entry -> index, parse_entry ~index entry) entries
  in
  let indexed_sources_rev, entry_diagnostics_rev =
    List.fold_left
      (fun (sources, diagnostics) (index, result) ->
         match result with
         | Ok source -> (index, source) :: sources, diagnostics
         | Error errors -> sources, List.rev_append errors diagnostics)
      ([], [])
      parsed_entries
  in
  let indexed_sources = List.rev indexed_sources_rev in
  let collisions =
    List.filter_map (fun market ->
      let prefix = Skill_marketplace_config.source_prefix market in
      match List.find_opt (fun (_, source) -> String.starts_with ~prefix source.id) indexed_sources with
      | None -> None
      | Some (_, source) ->
        Some (Invalid_marketplace ("기존 스킬 출처와 ID가 겹칩니다. " ^ source.id))) marketplaces
  in
  let entry_diagnostics = List.rev entry_diagnostics_rev in
  let diagnostics =
    unexpected
    @ marketplace_diagnostics
    @ collisions
    @ available_list_diagnostics
    @ source_container_diagnostics
    @ entry_diagnostics
    @ duplicate_diagnostics indexed_sources
  in
  if diagnostics = []
  then
    Ok
      ( { resource_read_max_bytes
        ; available_list
        ; sources = List.map snd indexed_sources
        ; marketplaces
        }
      , notices )
  else Error diagnostics
;;

let parse_text_with_notices content =
  match Keeper_toml_loader.parse_toml content with
  | Ok doc -> parse_doc doc
  | Error detail -> Error [ Toml_syntax detail ]
;;

let parse_text content = Result.map fst (parse_text_with_notices content)

let validate_text content = Result.map (fun _ -> ()) (parse_text content)

let read_only_absolute_source ~id ~path =
  match absolute_path_rejection path with
  | Some rejection -> Error rejection
  | None -> Ok { id; anchor = Absolute; configured_path = path; access = Read_only; marketplace_root = None }
;;

let read_only_marketplace_source ~(market : Skill_marketplace_config.t) ~id ~path =
  read_only_absolute_source ~id ~path
  |> Result.map (fun source -> { source with marketplace_root = Some market.path })
;;

let append_sources config additions =
  let sources = config.sources @ additions in
  let diagnostics = duplicate_diagnostics (List.mapi (fun index source -> index, source) sources) in
  let diagnostics =
    match config.resource_read_max_bytes, additions with
    | None, _ :: _ -> Missing_resource_read_policy :: diagnostics
    | Some _, _ | None, [] -> diagnostics
  in
  if diagnostics = [] then Ok { config with sources } else Error diagnostics
;;

let to_yojson config =
  `Assoc
    [ ( "resource_read_max_bytes"
      , match config.resource_read_max_bytes with
        | Some value -> `Int (resource_read_max_bytes_to_int value)
        | None -> `Null )
    ; "available_list", `String (available_list_to_string config.available_list)
    ; "marketplaces", `List (List.map Skill_marketplace_config.to_yojson config.marketplaces)
    ; ( "sources"
      , `List
          (List.map
             (fun source ->
                `Assoc
                  [ "id", `String (source_id_to_string source.id)
                  ; "anchor", `String (anchor_to_string source.anchor)
                  ; "path", `String source.configured_path
                  ; "access", `String (access_to_string source.access)
                  ])
             config.sources) )
    ]
;;

let normalize_absolute path =
  let components = String.split_on_char '/' path in
  let normalized =
    List.fold_left
      (fun stack component ->
         match component, stack with
         | ("" | "."), _ -> stack
         | "..", _ :: rest -> rest
         | "..", [] -> []
         | component, _ -> component :: stack)
      []
      components
    |> List.rev
  in
  "/" ^ String.concat "/" normalized
;;

let anchor_rejection path =
  if String.equal path ""
  then Some Empty_anchor
  else if String.contains path '\000'
  then Some Anchor_contains_nul
  else if Filename.is_relative path
  then Some Relative_anchor
  else None
;;

let resolve ~base_path ~user_home source =
  let resolution =
    match path_rejection source.anchor source.configured_path with
    | Some rejection -> Path_rejected rejection
    | None ->
      (match source.anchor with
       | Base_path ->
         (match anchor_rejection base_path with
          | Some rejection -> Anchor_invalid { anchor = Base_path; rejection }
          | None -> Resolved (Filename.concat base_path source.configured_path))
       | User_home ->
         (match user_home with
          | Some home ->
            (match anchor_rejection home with
             | Some rejection -> Anchor_invalid { anchor = User_home; rejection }
             | None -> Resolved (Filename.concat home source.configured_path))
          | None -> Anchor_unavailable User_home)
       | Absolute -> Resolved (normalize_absolute source.configured_path))
  in
  { source; resolution }
;;

module For_testing = struct
  let with_resource_read_max_bytes value config =
    { config with resource_read_max_bytes = Some value }
  ;;
end
