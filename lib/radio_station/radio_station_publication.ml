module Lines = Toml_line_editor
module Table = Radio_station_table
module Ids = Map.Make (String)

open Result.Syntax

let document place source =
  if not (String.is_valid_utf_8 source) then Table.error "%s is not UTF-8 text" place
  else
    let* text = Otoml_strings.normalize_editor_source source in
    match Otoml.Parser.from_string_result text with
    | Ok value -> Table.table place value
    | Error reason -> Error reason
    | exception (Otoml.Duplicate_key reason | Otoml.Parse_error (_, reason)) -> Error reason

(* Table syntax and the order of its keys are immaterial. Arrays keep their
   order, including the outer array of webhooks. Preserve scalar types. *)
let rec same left right =
  let open Otoml in
  match left, right with
  | (TomlTable a | TomlInlineTable a), (TomlTable b | TomlInlineTable b) ->
    let by_key = List.sort (fun (k, _) (l, _) -> String.compare k l) in
    List.equal (fun (k, x) (l, y) -> String.equal k l && same x y) (by_key a) (by_key b)
  | (TomlArray a | TomlTableArray a), (TomlArray b | TomlTableArray b) -> List.equal same a b
  | TomlFloat a, TomlFloat b ->
    (Float.is_nan a && Float.is_nan b) || Int64.equal (Int64.bits_of_float a) (Int64.bits_of_float b)
  | (TomlTable _ | TomlInlineTable _ | TomlArray _ | TomlTableArray _ | TomlFloat _), _ -> false
  | (TomlString _ | TomlInteger _ | TomlBoolean _ | TomlLocalDate _ | TomlLocalTime _
    | TomlLocalDateTime _ | TomlOffsetDateTime _), _ -> left = right

let check_command args =
  if List.is_empty args || List.exists (fun arg -> String.trim arg = "" || String.contains arg '\000') args
  then Error "lane.toml command requires non-blank argv entries without NUL"
  else Ok ()

(* Read the additions on their own as well. An assignment appended below a
   header in the template must never silently become part of that table. *)
let with_outputs base outputs =
  let* extra = document "radio outputs" outputs in
  let* () = Table.only [ "world" ] extra in
  let* world = Table.inside extra "world" in
  let* () = Table.only [ "outputs" ] world in
  let* additions = Table.inside world "outputs" in
  match additions.fields with
  | [] -> Ok base
  | fields ->
    let* root = Table.table "lane.toml" base in
    let* world = Table.inside root "world" in
    let* current = Table.inside world "outputs" in
    let* () = Masc_result_list.iter (fun (name, item) ->
      let+ _ = Table.table name item in ()) fields in
    let all = current.fields @ fields in
    match Addon_records.Json.repeated (List.map fst all) with
    | Some id -> Table.error "lane.toml already declares output %s" id
    | None -> Otoml.update_result base [ "world"; "outputs" ] (Some (Otoml.TomlTable all))

let manifest ~source ~installation ~command ~shared ~outputs =
  let* root = document "lane.toml" source in
  let* world = Table.inside root "world" in
  let* existing = Table.inside world "outputs" in
  let* () = Masc_result_list.iter (fun name ->
    match Table.find existing name with
    | None -> Table.error "No world.outputs.%s for this radio webhook" name
    | Some value -> let+ _ = Table.table name value in ()) shared in
  (* The editor can insert absent keys. A damaged template must instead fail. *)
  let* _ = Table.required Radio_station_text.slug root "id" in
  let* original = Table.texts Result.ok root "command" in
  let* () = check_command original in
  let* installation = Radio_station_text.slug installation in
  let* () = check_command command in
  let edits = [ [], "id", Some (Lines.String installation); [], "command", Some (Lines.String_list command) ] in
  let* edited = Result.map_error Lines.nested_edit_error_message (Lines.edit_nested_values source edits) in
  let rendered = (if String.ends_with ~suffix:"\n" edited then edited else edited ^ "\n") ^ outputs in
  let* actual = document "lane.toml" rendered in
  let* base = Otoml.update_result (Otoml.TomlTable root.fields) [ "id" ] (Some (Otoml.TomlString installation)) in
  let argv = Otoml.TomlArray (List.map (fun word -> Otoml.TomlString word) command) in
  let* base = Otoml.update_result base [ "command" ] (Some argv) in
  let* expected = with_outputs base outputs in
  if same expected (Otoml.TomlTable actual.fields) then Ok rendered
  else Error "The rendered lane.toml differs from the requested manifest."

type connections = { order : string list; rows : Otoml.t Ids.t }

let webhooks source =
  let* root = document "radio declaration" source in
  let invalid = "The station's webhooks must be a list of tables." in
  let* entries = match Table.find root "webhooks" with
    | None -> Error invalid
    | Some _ -> Result.map_error (fun _ -> invalid) (Table.items root "webhooks") in
  let rec collect order rows = function
    | [] -> Ok { order = List.rev order; rows }
    | entry :: rest ->
      let* row = Result.map_error (fun _ -> invalid) (Table.table "webhook" entry) in
      match Option.bind (Table.find row "id") Table.text_of with
      | Some id when String.trim id <> "" ->
        if Ids.mem id rows then Table.error "The station has a duplicate webhook id: %s." id
        else collect (id :: order) (Ids.add id entry rows) rest
      | Some _ | None -> Error "The station has a webhook without an id." in
  collect [] Ids.empty entries

let equal before after =
  List.equal String.equal before.order after.order && Ids.equal same before.rows after.rows

let absent_from target connections =
  List.filter (fun id -> not (Ids.mem id target.rows)) connections.order

let changes before after =
  let retained source target = List.filter (fun id -> Ids.mem id target.rows) source.order in
  (* With duplicate ids refused, these are permutations of the same set.
     Adding or removing a row does not reorder the surviving connections. *)
  let old_ids = retained before after and new_ids = retained after before in
  let changed = List.filter (fun id -> not (same (Ids.find id before.rows) (Ids.find id after.rows))) old_ids in
  let moved = List.combine old_ids new_ids
    |> List.filter_map (fun (was, now) -> if String.equal was now then None else Some now) in
  [ "add", absent_from before after; "remove", absent_from after before; "change", changed; "reorder", moved ]
  |> List.filter_map (function
    | _, [] -> None
    | verb, names -> Some (verb ^ " " ^ String.concat ", " names))
  |> String.concat "; "

let publish ~steer =
  "Publish it once by hand with its options" ^ (if steer then " and --steer" else "")

let refusal ~steer installed planned =
  Table.error "The station's webhooks would change: %s. %s. After that it follows MASC again."
    (changes installed planned) (publish ~steer)

let upgrade ~declaration ~plain ~steered =
  let* installed = webhooks declaration in
  let* plain = webhooks plain in
  let* steered = webhooks steered in
  if equal installed plain then Ok false
  else if equal installed steered then Ok true
  else if equal plain steered then refusal ~steer:false installed plain
  else
    Table.error
      "Without --steer the station's webhooks would change: %s. %s. If you used --steer, keep it. \
       With --steer the changes are: %s. After that it follows MASC again."
      (changes installed plain) (publish ~steer:false) (changes installed steered)

let follow ~declaration ~previous ~planned ~steer =
  let* installed = webhooks declaration in
  let* previous = webhooks previous in
  let* planned = webhooks planned in
  if equal installed previous then Ok (changes installed planned)
  else if equal installed planned then
    (* The new roster can coincide with an operator edit. This still
       provides no authority to replace the installed declaration. *)
    Table.error "The station's webhooks differ from the previous package: %s. %s."
      (changes previous installed) (publish ~steer)
  else refusal ~steer installed planned

let guest_additions ~declaration ~planned ~permitted =
  let* installed = webhooks declaration in
  let* planned = webhooks planned in
  let keep id = Ids.mem id installed.rows || not (List.mem id permitted) in
  let remaining = { order = List.filter keep planned.order;
                    rows = Ids.filter (fun id _ -> keep id) planned.rows } in
  if equal installed remaining then Ok ()
  else Table.error "Connecting only these guests would change other webhooks: %s. Check the roster and --steer."
         (changes installed remaining)
