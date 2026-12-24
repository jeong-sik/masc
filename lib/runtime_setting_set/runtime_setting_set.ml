module Registry = Keeper_runtime_setting_registry

type change =
  { table : string
  ; key : string
  ; value : Toml_line_editor.value
  ; applies : Registry.applies
  }

type error =
  | Unknown_key of string
  | Invalid_value of
      { toml_key : string
      ; expected : string
      }
  | Conflicting_changes of string
  | Table_not_reachable of string
  | Not_valid of string
  | Not_read_back of string
  | Configuration_rejected of string
  | Line_edit_refused of Toml_line_editor.refusal

exception Refused of error

let error_message = function
  | Unknown_key key ->
    Printf.sprintf "%S is not a setting that runtime.toml carries" key
  | Invalid_value { toml_key; expected } ->
    Printf.sprintf "%s takes %s" toml_key expected
  | Conflicting_changes key ->
    Printf.sprintf "%s was given twice, so nothing was written" key
  | Table_not_reachable table ->
    Printf.sprintf
      "%s is written as an inline table or as dotted keys at the top of \
       runtime.toml, which this editor does not edit, so nothing was written. \
       Write it as a [%s] table and run this again"
      table
      table
  | Not_valid detail ->
    "runtime.toml would not load after this change, so nothing was written: "
    ^ detail
  | Not_read_back key ->
    Printf.sprintf
      "%s is not read back with the requested value after the edit, so nothing \
       was written: the line editor and the loader disagree about where it is"
      key
  | Configuration_rejected detail -> "the commit was refused: " ^ detail
  | Line_edit_refused refusal -> Toml_line_editor.refusal_message refusal
;;

let toml_key { table; key; _ } = table ^ "." ^ key
let applies change = change.applies

(* [Toml_line_editor] edits a key inside one table, so a registry key has to be
   [<table>.<key>]. A test holds every row to that shape. *)
let split_toml_key toml_key =
  match String.split_on_char '.' toml_key with
  | [ table; key ] -> table, key
  | _ -> invalid_arg (Printf.sprintf "registry key %S is not <table>.<key>" toml_key)
;;

let all_digits text =
  (not (String.equal text ""))
  && String.for_all (function '0' .. '9' -> true | _ -> false) text
;;

let parse_boolean = function
  | "true" -> Some (Toml_line_editor.Bool true)
  | "false" -> Some (Toml_line_editor.Bool false)
  | _ -> None
;;

let parse_integer raw =
  let digits =
    if String.starts_with ~prefix:"-" raw
    then String.sub raw 1 (String.length raw - 1)
    else raw
  in
  if all_digits digits
  then Option.map (fun number -> Toml_line_editor.Int number) (int_of_string_opt raw)
  else None
;;

(* Decimal spelling only. [float_of_string_opt] also reads hexadecimal, [nan],
   [inf] and digits separated by underscores, none of which a TOML float line
   written by this tool should come from. *)
let parse_float raw =
  let decimal = function
    | '0' .. '9' | '.' | '-' | '+' | 'e' | 'E' -> true
    | _ -> false
  in
  if (not (String.equal raw "")) && String.for_all decimal raw
  then (
    match float_of_string_opt raw with
    | Some number when Float.is_finite number -> Some (Toml_line_editor.Float number)
    | Some _ | None -> None)
  else None
;;

let parse_value (kind : Registry.value_kind) raw =
  match kind with
  | Registry.Boolean -> parse_boolean raw
  | Registry.Integer _ -> parse_integer raw
  | Registry.Float _ -> parse_float raw
  | Registry.String -> Some (Toml_line_editor.String raw)
;;

let expected_of_kind : Registry.value_kind -> string = function
  | Registry.Boolean -> "true or false"
  | Registry.Integer _ -> "a whole number"
  | Registry.Float _ -> "a decimal number"
  | Registry.String -> "text"
;;

let parse ~key ~value =
  match Registry.find_by_toml_key key with
  | None -> Error (Unknown_key key)
  | Some row ->
    (match parse_value row.Registry.value_kind value with
     | None ->
       Error
         (Invalid_value
            { toml_key = key; expected = expected_of_kind row.Registry.value_kind })
     | Some parsed ->
       let table, name = split_toml_key key in
       Ok { table; key = name; value = parsed; applies = row.Registry.applies })
;;

let conflicting changes =
  let rec loop seen = function
    | [] -> None
    | change :: rest ->
      let key = toml_key change in
      if List.mem key seen then Some key else loop (key :: seen) rest
  in
  loop [] changes
;;

let apply_change contents { table; key; value; _ } =
  let edited =
    match value with
    | Toml_line_editor.Bool flag ->
      Toml_line_editor.edit_table_bool contents ~path:table ~key ~value:flag
    | Toml_line_editor.Int number ->
      Toml_line_editor.edit_table_int contents ~path:table ~key ~value:number
    | Toml_line_editor.Float number ->
      Toml_line_editor.edit_table_float contents ~path:table ~key ~value:number
    | Toml_line_editor.String text ->
      Toml_line_editor.edit_table_scalar contents ~path:table ~key ~value:(Some text)
    | Toml_line_editor.String_list values ->
      Toml_line_editor.edit_table_multiline_array contents ~path:table ~key ~values
    | Toml_line_editor.Inline_table _ ->
      Toml_line_editor.edit_table_value contents ~path:table ~key ~value:(Some value)
  in
  match edited with
  | Ok edited -> edited
  | Error refusal -> raise (Refused (Line_edit_refused refusal))
;;

(* A table reached by dotted keys at the root, or written as an inline table,
   has no header for the line editor to find. It would open a header beside it,
   which TOML 1.0 forbids and Otoml accepts for dotted keys, so the file would
   commit and then fail a strict reader. A table that only has sub-tables
   ([sandbox.network] and no [sandbox]) is not this case: a header for it can
   be opened. *)
let defined_without_a_header contents ~table =
  match Keeper_toml_loader.parse_toml contents with
  | Error _ -> false (* a syntax error is the validation's to report *)
  | Ok doc ->
    let is_direct key =
      String.equal key table
      ||
      match String.split_on_char '.' key with
      | [ owner; _ ] -> String.equal owner table
      | _ -> false
    in
    let has_keys = List.exists (fun (key, _) -> is_direct key) doc in
    let lines, _ = Toml_line_editor.split_lines contents in
    let has_header =
      List.exists2
        (fun line structural -> structural && Toml_line_editor.is_table ~path:table line)
        lines
        (Toml_line_editor.structural_lines lines)
    in
    has_keys && not has_header
;;

(* The keys this tool changed that the loader refuses in this text. Other keys
   are not this tool's to judge: an unrelated broken table is the commit's to
   refuse, and it says which. *)
let problems_of_changed_keys text changes =
  match Keeper_runtime_config.validate_source_text text with
  | Error message -> Error message
  | Ok report ->
    let changed = List.map toml_key changes in
    let is_refused (issue : Keeper_runtime_config.validation_issue) =
      match issue.severity with
      | Keeper_runtime_config.Error -> List.mem issue.Keeper_runtime_config.key changed
      | Keeper_runtime_config.Warning -> false
    in
    Ok
      (report.Keeper_runtime_config.issues
       |> List.filter is_refused
       |> List.map (fun (issue : Keeper_runtime_config.validation_issue) ->
         Printf.sprintf "%s: %s" issue.Keeper_runtime_config.key issue.detail))
;;

let read_back doc ({ value; _ } as change) =
  let dotted = toml_key change in
  match value with
  | Toml_line_editor.Bool flag ->
    Option.equal Bool.equal (Keeper_toml_loader.toml_bool_opt doc dotted) (Some flag)
  | Toml_line_editor.Int number ->
    Option.equal Int.equal (Keeper_toml_loader.toml_int_opt doc dotted) (Some number)
  | Toml_line_editor.Float number ->
    Option.equal Float.equal (Keeper_toml_loader.toml_float_opt doc dotted) (Some number)
  | Toml_line_editor.String text ->
    Option.equal String.equal (Keeper_toml_loader.toml_string_opt doc dotted) (Some text)
  | Toml_line_editor.String_list values ->
    let module L = Keeper_toml_loader in
    (match List.assoc_opt dotted doc with
     | Some (L.Toml_string_array held) -> List.equal String.equal held values
     | Some
         ( L.Toml_string _ | L.Toml_int _ | L.Toml_float _ | L.Toml_bool _ | L.Toml_array _
         | L.Toml_table _ | L.Toml_inline_table _ | L.Toml_table_array _
         | L.Toml_offset_datetime _ | L.Toml_local_datetime _ | L.Toml_local_date _
         | L.Toml_local_time _ )
     | None -> false)
  | Toml_line_editor.Inline_table pairs ->
    let module L = Keeper_toml_loader in
    let prefix = dotted ^ "." in
    let held_under_prefix =
      List.filter (fun (k, _) -> String.starts_with ~prefix k) doc
    in
    if Option.is_some (List.assoc_opt dotted doc)
    then false
    else (
      match pairs with
      | [] -> false
      | _ :: _ ->
        let expected =
          pairs
          |> List.map (fun (k, v) -> prefix ^ Toml_line_editor.render_key k, v)
          |> List.sort (fun (a, _) (b, _) -> String.compare a b)
        in
        let decoded =
          List.filter_map
            (fun (k, v) ->
              match v with
              | L.Toml_string s -> Some (k, s)
              | L.Toml_int _ | L.Toml_float _ | L.Toml_bool _
              | L.Toml_string_array _ | L.Toml_array _ | L.Toml_table _
              | L.Toml_inline_table _ | L.Toml_table_array _
              | L.Toml_offset_datetime _ | L.Toml_local_datetime _
              | L.Toml_local_date _ | L.Toml_local_time _ -> None)
            held_under_prefix
          |> List.sort (fun (a, _) (b, _) -> String.compare a b)
        in
        List.length decoded = List.length held_under_prefix
        && List.equal
             (fun (k1, v1) (k2, v2) -> String.equal k1 k2 && String.equal v1 v2)
             decoded
             expected)
;;

(* The edited text has to read back as the requested settings before it is
   written. Nothing reads these keys until the server starts, so a value the
   loader refuses, or one the line editor put where the loader does not look,
   would stay quiet until a restart. *)
let checked contents changes =
  List.iter
    (fun change ->
       if defined_without_a_header contents ~table:change.table
       then raise (Refused (Table_not_reachable change.table)))
    changes;
  (* Keep the original line, including its trailing comment and spelling, when
     the loader already reads the requested value. Different changes address
     different keys, so the original document suffices for this comparison. *)
  let original = Result.to_option (Keeper_toml_loader.parse_toml contents) in
  let updated =
    List.fold_left
      (fun text change ->
         match original with
         | Some doc when read_back doc change -> text
         | Some _ | None -> apply_change text change)
      contents
      changes
  in
  (match problems_of_changed_keys updated changes with
   | Error message -> raise (Refused (Not_valid message))
   | Ok (_ :: _ as problems) ->
     raise (Refused (Not_valid (String.concat "; " problems)))
   | Ok [] -> ());
  (match Keeper_toml_loader.parse_toml updated with
   | Error message -> raise (Refused (Not_valid message))
   | Ok doc ->
     List.iter
       (fun change ->
          if not (read_back doc change)
          then raise (Refused (Not_read_back (toml_key change))))
       changes);
  updated
;;

let edit_text changes contents =
  match conflicting changes with
  | Some key -> Error (Conflicting_changes key)
  | None ->
    (match checked contents changes with
     | updated -> Ok updated
     | exception Refused error -> Error error)
;;

let apply ~runtime_config_path changes =
  match changes with
  | [] -> Ok false
  | _ :: _ ->
    let changed = ref false in
    let edit contents =
      match edit_text changes contents with
      | Ok updated ->
        changed := not (String.equal contents updated);
        updated
      | Error error -> raise (Refused error)
    in
    (match Runtime_config_commit.edit_config_text ~runtime_config_path edit with
     | Ok (_ : Runtime_config_projection.config_commit_receipt) -> Ok !changed
     | Error detail -> Error (Configuration_rejected detail)
     | exception Refused error -> Error error)
;;
