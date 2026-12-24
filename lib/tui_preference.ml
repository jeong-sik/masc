(* The [tui] table of runtime.toml and the changes a terminal reader makes to
   it (RFC-0482 §3.1). The server parses a change at its door, writes it with
   [edit] and reads the table back with [read_settings]. *)

let table = Runtime_toml_namespace.(key Tui)

type key =
  | Theme
  | Language
  | Board_sort
  | Reduce_motion
  | Hints_visible
  | Coalesce_queued_input
  | Midi_soundfont
  | Audio_input_device
  | Pele_timeout_s

let key_name = function
  | Theme -> "theme"
  | Language -> "language"
  | Board_sort -> "board_sort"
  | Reduce_motion -> "reduce_motion"
  | Hints_visible -> "hints_visible"
  | Coalesce_queued_input -> "coalesce_queued_input"
  | Midi_soundfont -> "midi_soundfont"
  | Audio_input_device -> "audio_input_device"
  | Pele_timeout_s -> "pele_timeout_s"

let doc_path key = table ^ "." ^ key_name key

type language =
  | Lang_ko
  | Lang_en
[@@deriving enumerate]

let language_to_string = function
  | Lang_ko -> "ko"
  | Lang_en -> "en"

let language_of_string value =
  let value = String.lowercase_ascii (String.trim value) in
  List.find_opt (fun language -> String.equal (language_to_string language) value) all_of_language

type change =
  | Theme_chosen of string option
  | Language_chosen of language
  | Board_sort_chosen of Board_dispatch.sort_order

let edit change content =
  let key, value =
    match change with
    | Theme_chosen theme -> Theme, theme
    | Language_chosen language -> Language, Some (language_to_string language)
    | Board_sort_chosen sort -> Board_sort, Some (Board_dispatch.sort_order_to_string sort)
  in
  Toml_line_editor.edit_table_scalar content ~path:table ~key:(key_name key) ~value

(* The wire form: one object per change, its kind in [change] and its value in
   the field that kind names. *)
type kind =
  | Theme_kind
  | Language_kind
  | Board_sort_kind
[@@deriving enumerate]

let kind_name = function
  | Theme_kind -> "theme"
  | Language_kind -> "language"
  | Board_sort_kind -> "board_sort"

let value_field = function
  | Theme_kind -> "theme"
  | Language_kind -> "language"
  | Board_sort_kind -> "sort"

let kind_of_change = function
  | Theme_chosen _ -> Theme_kind
  | Language_chosen _ -> Language_kind
  | Board_sort_chosen _ -> Board_sort_kind

let kind_field_name = "change"
let change_kind change = kind_name (kind_of_change change)

let optional_string = function
  | None -> `Null
  | Some value -> `String value

let change_to_yojson change =
  let value =
    match change with
    | Theme_chosen theme -> optional_string theme
    | Language_chosen language -> `String (language_to_string language)
    | Board_sort_chosen sort -> `String (Board_dispatch.sort_order_to_string sort)
  in
  `Assoc
    [ kind_field_name, `String (change_kind change)
    ; value_field (kind_of_change change), value
    ]

let ( let* ) = Result.bind

let string_value ~field = function
  | `String value -> Ok value
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
    Error (field ^ " must be a string")

(* A theme name; [null] withdraws the stored one. A blank name is neither a
   pick nor a withdrawal, and blanks around a name are not part of any name. *)
let name_or_null ~field = function
  | `Null -> Ok None
  | `String value when String.equal (String.trim value) "" -> Error (field ^ " must not be blank")
  | `String value when not (String.equal (String.trim value) value) ->
    Error (field ^ " must not start or end with blanks")
  | `String value -> Ok (Some value)
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
    Error (field ^ " must be a string or null")

let parsed ~field of_string value =
  let* text = string_value ~field value in
  match of_string text with
  | Some parsed -> Ok parsed
  | None -> Error (Printf.sprintf "unknown %s: %s" field text)

let change_of_value kind ~field value =
  match kind with
  | Theme_kind -> Result.map (fun theme -> Theme_chosen theme) (name_or_null ~field value)
  | Language_kind ->
    Result.map (fun language -> Language_chosen language) (parsed ~field language_of_string value)
  | Board_sort_kind ->
    Result.map
      (fun sort -> Board_sort_chosen sort)
      (parsed ~field Board_dispatch.sort_order_of_string_opt value)

let rec first_repeated = function
  | [] -> None
  | (name, _) :: rest -> if List.mem_assoc name rest then Some name else first_repeated rest

let change_of_yojson = function
  | `Assoc fields ->
    let* () =
      match first_repeated fields with
      | None -> Ok ()
      | Some name -> Error ("repeated field " ^ name)
    in
    let* kind =
      match List.assoc_opt kind_field_name fields with
      | None -> Error (kind_field_name ^ " is required")
      | Some value ->
        let* name = string_value ~field:kind_field_name value in
        (match List.find_opt (fun kind -> String.equal (kind_name kind) name) all_of_kind with
         | Some kind -> Ok kind
         | None -> Error ("unknown change " ^ name))
    in
    let field = value_field kind in
    (match List.assoc_opt field fields, List.remove_assoc field (List.remove_assoc kind_field_name fields) with
     | _, (name, _) :: _ -> Error (Printf.sprintf "unknown field %s for %s" name (kind_name kind))
     | None, [] -> Error (field ^ " is required")
     | Some value, [] -> change_of_value kind ~field value)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "a change must be an object"

type settings =
  { theme : string option
  ; language : string option
  ; board_sort : string option
  ; reduce_motion : bool option
  ; hints_visible : bool option
  ; coalesce_queued_input : bool option
  ; send_on_stop : bool option
  ; midi_soundfont : string option
  ; audio_input_device : string option
  ; pele_timeout_s : float option
  }

let nothing_stored =
  { theme = None
  ; language = None
  ; board_sort = None
  ; reduce_motion = None
  ; hints_visible = None
  ; coalesce_queued_input = None
  ; send_on_stop = None
  ; midi_soundfont = None
  ; audio_input_device = None
  ; pele_timeout_s = None
  }

let string_of_doc doc key = Keeper_toml_loader.toml_string_opt doc (doc_path key)
let bool_of_doc doc key = Keeper_toml_loader.toml_bool_opt doc (doc_path key)

(* A blank device is "no stored pick", like an absent one: a blank name passed
   on would reach the capture as a device to open. *)
let audio_input_device_of_doc doc =
  match string_of_doc doc Audio_input_device with
  | Some device when not (String.equal (String.trim device) "") -> Some (String.trim device)
  | Some _ | None -> None

let valid_pele_timeout seconds = Float.is_finite seconds && seconds >= 0.0

let pele_timeout_of_doc doc =
  match Keeper_toml_loader.toml_float_opt doc (doc_path Pele_timeout_s) with
  | Some seconds when valid_pele_timeout seconds -> Some seconds
  | Some _ | None -> None

(* [voice.stt].send_on_stop, read through the parser that owns the [voice]
   section. A [voice] section that does not parse reads as off: this is not
   where a broken voice config is reported, and off keeps the step where the
   operator confirms a send. *)
let send_on_stop_of_text text =
  match Voice_config.parse_runtime_toml_text text with
  | Ok (Some config) -> Option.map (fun stt -> stt.Voice_config.send_on_stop) config.Voice_config.stt
  | Ok None | Error _ -> None

let settings_of_text text =
  Keeper_toml_loader.parse_toml text
  |> Result.map (fun doc ->
    { theme = string_of_doc doc Theme
    ; language = string_of_doc doc Language
    ; board_sort = string_of_doc doc Board_sort
    ; reduce_motion = bool_of_doc doc Reduce_motion
    ; hints_visible = bool_of_doc doc Hints_visible
    ; coalesce_queued_input = bool_of_doc doc Coalesce_queued_input
    ; send_on_stop = send_on_stop_of_text text
    ; midi_soundfont = string_of_doc doc Midi_soundfont
    ; audio_input_device = audio_input_device_of_doc doc
    ; pele_timeout_s = pele_timeout_of_doc doc
    })

let settings_cache : settings File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:16 ()

let load_settings path =
  match Unix.stat path with
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Ok nothing_stored
  | exception Unix.Unix_error (error, _, _) ->
    Error ("could not be read: " ^ Unix.error_message error)
  | (_ : Unix.stats) ->
    (match Fs_compat.load_file path with
     | exception Sys_error reason -> Error ("could not be read: " ^ reason)
     | text ->
       Result.map_error (fun detail -> "does not parse: " ^ detail) (settings_of_text text))

(* The cache keeps only what a present file said, so a file that failed is
   read again. The terminal is told nothing of the failure: a parse error
   quotes the file's other tables and a read error names its path. *)
let read_settings ~path =
  match
    File_version_cache.Strict.load_regular settings_cache path ~decode:(fun () -> load_settings path)
  with
  | Ok settings -> settings
  | Error detail ->
    Log.Server.warn "tui preferences: %s %s" path detail;
    nothing_stored
