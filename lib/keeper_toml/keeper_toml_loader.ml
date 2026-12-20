(** Keeper_toml_loader -- typed keeper projection and comment-preserving edits
    over the Otoml semantic parser in [Keeper_toml_parser]. *)


(** Parser types and logic extracted to [Keeper_toml_parser].
    Accessors and mutation operations below. *)

include Keeper_toml_parser


(* ================================================================ *)
(* TOML -> keeper_profile_defaults conversion                        *)
(* ================================================================ *)

let toml_string_opt (doc : toml_doc) (key : string) : string option =
  match List.assoc_opt key doc with
  | Some (Toml_string s) -> Some s
  | Some
      ( Toml_int _ | Toml_float _ | Toml_bool _ | Toml_string_array _ | Toml_array _
      | Toml_table _ | Toml_inline_table _ | Toml_table_array _ | Toml_offset_datetime _
      | Toml_local_datetime _ | Toml_local_date _ | Toml_local_time _ )
  | None -> None
;;

let toml_int_opt (doc : toml_doc) (key : string) : int option =
  match List.assoc_opt key doc with
  | Some (Toml_int i) -> Some i
  | Some
      ( Toml_string _ | Toml_float _ | Toml_bool _ | Toml_string_array _ | Toml_array _
      | Toml_table _ | Toml_inline_table _ | Toml_table_array _ | Toml_offset_datetime _
      | Toml_local_datetime _ | Toml_local_date _ | Toml_local_time _ )
  | None -> None
;;

let toml_float_opt (doc : toml_doc) (key : string) : float option =
  match List.assoc_opt key doc with
  | Some (Toml_float f) -> Some f
  | Some (Toml_int i) -> Some (float_of_int i)
  | Some
      ( Toml_string _ | Toml_bool _ | Toml_string_array _ | Toml_array _ | Toml_table _
      | Toml_inline_table _ | Toml_table_array _ | Toml_offset_datetime _
      | Toml_local_datetime _ | Toml_local_date _ | Toml_local_time _ )
  | None -> None
;;

let toml_bool_opt (doc : toml_doc) (key : string) : bool option =
  match List.assoc_opt key doc with
  | Some (Toml_bool b) -> Some b
  | Some
      ( Toml_string _ | Toml_int _ | Toml_float _ | Toml_string_array _ | Toml_array _
      | Toml_table _ | Toml_inline_table _ | Toml_table_array _ | Toml_offset_datetime _
      | Toml_local_datetime _ | Toml_local_date _ | Toml_local_time _ )
  | None -> None
;;

let toml_string_list (doc : toml_doc) (key : string) : string list =
  match List.assoc_opt key doc with
  | Some (Toml_string_array xs) -> xs
  | Some
      ( Toml_string _ | Toml_int _ | Toml_float _ | Toml_bool _ | Toml_array _
      | Toml_table _ | Toml_inline_table _ | Toml_table_array _ | Toml_offset_datetime _
      | Toml_local_datetime _ | Toml_local_date _ | Toml_local_time _ )
  | None -> []
;;

(* ================================================================ *)
(* TOML writer — line-level field update                            *)
(* ================================================================ *)

let edit_fields ~table content fields =
  Toml_line_editor.edit_fields_in_table content ~table fields
  |> Result.map_error Toml_line_editor.nested_edit_error_message
;;

(* Otoml emits CR literally in multiline basic strings. Escape it so the
   parser's TOML newline normalization does not remove data before an LF. *)
let render_otoml_value value =
  Otoml.Printer.to_string value
  |> String.split_on_char '\r'
  |> String.concat "\\r"
;;

let update_field_in_content ~table ~key ~value content =
  edit_fields ~table content [ key, Some (Otoml.TomlString value) ]
;;

type toml_edit =
  | Set of toml_value
  | Remove

let rec otoml_value_of_toml_value = function
  | Toml_string value -> Ok (Otoml.TomlString value)
  | Toml_int value -> Ok (Otoml.TomlInteger value)
  | Toml_float value -> Ok (Otoml.TomlFloat value)
  | Toml_bool value -> Ok (Otoml.TomlBoolean value)
  | Toml_string_array values ->
    Ok (Otoml.TomlArray (List.map (fun value -> Otoml.TomlString value) values))
  | Toml_array values ->
    let rec loop acc = function
      | [] -> Ok (Otoml.TomlArray (List.rev acc))
      | value :: rest ->
        Result.bind (otoml_value_of_toml_value value) (fun value ->
          loop (value :: acc) rest)
    in
    loop [] values
  | Toml_inline_table fields ->
    let rec loop acc = function
      | [] -> Ok (Otoml.TomlInlineTable (List.rev acc))
      | (key, value) :: rest ->
        Result.bind (otoml_value_of_toml_value value) (fun value ->
          loop ((key, value) :: acc) rest)
    in
    loop [] fields
  | Toml_offset_datetime value -> Ok (Otoml.TomlOffsetDateTime value)
  | Toml_local_datetime value -> Ok (Otoml.TomlLocalDateTime value)
  | Toml_local_date value -> Ok (Otoml.TomlLocalDate value)
  | Toml_local_time value -> Ok (Otoml.TomlLocalTime value)
  | Toml_table _ | Toml_table_array _ ->
    Error "standard tables and table arrays cannot be nested in assignment values"
;;

let render_toml_value = function
  | Toml_table _ | Toml_table_array _ ->
    Error "standard tables and table arrays cannot be rendered as key assignments"
  | ( Toml_string _ | Toml_int _ | Toml_float _ | Toml_bool _ | Toml_string_array _
    | Toml_array _ | Toml_inline_table _ | Toml_offset_datetime _ | Toml_local_datetime _
    | Toml_local_date _ | Toml_local_time _ ) as value ->
    Result.map
      (fun value -> render_otoml_value value |> String.trim)
      (otoml_value_of_toml_value value)
;;

let before_rename_failure ~path detail =
  { Fs_compat.path
  ; stage = Fs_compat.Before_rename
  ; exception_ = Failure detail
  ; backtrace = Printexc.get_callstack 16
  }
;;

let edit_keeper_fields_in_content content fields =
  let rec prepare acc = function
    | [] -> edit_fields ~table:"keeper" content (List.rev acc)
    | (key, Remove) :: rest -> prepare ((key, None) :: acc) rest
    | (key, Set value) :: rest ->
      Result.bind (otoml_value_of_toml_value value) (fun value ->
        prepare ((key, Some value) :: acc) rest)
  in
  prepare [] fields
;;

let edit_keeper_toml_fields_strict_staged ~(path : string) fields =
  match Safe_ops.read_file_safe path with
  | Error error ->
    Error (before_rename_failure ~path (Printf.sprintf "cannot read %s: %s" path error))
  | Ok content ->
    (match edit_keeper_fields_in_content content fields with
     | Error detail -> Error (before_rename_failure ~path detail)
     | Ok content -> Fs_compat.save_file_atomic_strict_staged path content)
;;

let create_keeper_toml_file_strict_staged ~(path : string) fields =
  if Fs_compat.file_exists path
  then
    Error
      (before_rename_failure
         ~path
         (Printf.sprintf "refusing to overwrite existing keeper TOML: %s" path))
  else
    let rendered_fields =
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | (key, value) :: rest ->
          Result.bind (render_toml_value value) (fun rendered_value ->
            loop (Printf.sprintf "%s = %s" key rendered_value :: acc) rest)
      in
      loop [] fields
    in
    Result.bind
      (Result.map_error (before_rename_failure ~path) rendered_fields)
      (fun rendered_fields ->
      let content =
        [ "# Generated by masc_keeper_up."; "[keeper]" ]
        @ rendered_fields
        |> String.concat "\n"
        |> fun rendered -> rendered ^ "\n"
      in
      Fs_compat.mkdir_p (Filename.dirname path);
      Fs_compat.save_file_atomic_strict_staged path content)
;;

(* Higher-level functions (profile_defaults_of_toml, load_keeper_toml,
   discover_keepers) live in Keeper_types_profile to avoid a circular
   dependency: this module must not reference Keeper_types_profile. *)
