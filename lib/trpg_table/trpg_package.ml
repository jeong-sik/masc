open Trpg_json
module Laws = Trpg_rules_laws

open Result.Syntax

type bounds = {
  choices : Laws.range;
  difficulty : Laws.range;
  gain : Laws.range;
  hp_delta : Laws.range;
  danger : Laws.range;
}

type t = {
  bounds : bounds;
  scene : Yojson.Safe.t;
  epilogue : Yojson.Safe.t;
  declare : Yojson.Safe.t;
  next : Yojson.Safe.t;
  rulesets : Trpg_ruleset.catalog;
  themes : string list;
  default_theme : string;
}

let schema = "schemas/narrate.json"
let declare_schema = "schemas/declare.json"
let next_schema = "schemas/next.json"
let themes_file = "screen/themes.json"
let rulesets_folder = "rulesets/"
let index = rulesets_folder ^ "index.json"

(* The value at this path of an object. *)
let rec at path value label = match path with
  | [] -> Ok value
  | key :: rest ->
    let* fields = obj value label in
    (match List.assoc_opt key fields with
     | Some value -> at rest value (label ^ "." ^ key)
     | None -> refuse "%s names no %s" label key)

let titled title branches =
  let is_it branch = match at [ "title" ] branch schema with
    | Ok (`String found) -> String.equal found title
    | Ok (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) | Error _ -> false in
  match List.find_opt is_it branches with
  | Some branch -> Ok branch
  | None -> refuse "%s holds no answer titled %s" schema title

let range_at value label low high =
  let* low_value = at [ low ] value label in
  let* low = integer low_value (label ^ "." ^ low) in
  let* high_value = at [ high ] value label in
  let* high = integer high_value (label ^ "." ^ high) in
  let range = { Laws.low; high } in
  if Laws.upright range then Ok range else refuse "%s ends before it starts" label

let bounds_of scene =
  let* options = at [ "properties"; "options" ] scene schema in
  let* numbers = at [ "items"; "properties" ] options "options" in
  let number name =
    let* value = at [ name ] numbers "options.items" in
    range_at value name "minimum" "maximum" in
  let* choices = range_at options "options" "minItems" "maxItems" in
  let* difficulty = number "dc" in
  let* gain = number "gain" in
  let* hp_delta = number "hp_delta" in
  let* danger = number "danger" in
  Ok { choices; difficulty; gain; hp_delta; danger }

let covered bounds (ruleset : Trpg_ruleset.t) =
  let numbers = ruleset.numbers in
  let past (_, theirs, ours) = not (Laws.within theirs ours) in
  match List.find_opt past [
      "dc", ruleset.difficulty, bounds.difficulty;
      "scene_hp", numbers.scene_hp, bounds.hp_delta;
      "option.gain", numbers.option_gain, bounds.gain;
      "option.danger", numbers.option_danger, bounds.danger;
    ] with
  | None -> Ok ()
  | Some (name, theirs, ours) ->
    refuse "%s.%s %s reaches past %s's %s" ruleset.called name (Trpg_ruleset.range_text theirs) schema
      (Trpg_ruleset.range_text ours)

let ruleset_named (path, source) =
  if String.starts_with ~prefix:rulesets_folder path && not (String.equal path index) then
    Some (Filename.remove_extension (Filename.basename path), source)
  else None

let read files =
  let parsed name =
    let* source = match List.assoc_opt name files with
      | Some source -> Ok source
      | None -> refuse "the package holds no %s" name in
    match Addon_records.Json.of_string source with
    | Ok value -> Ok value
    | Error problem -> refuse "%s is not JSON: %s" name problem in
  let* narration = parsed schema in
  let* branches = at [ "oneOf" ] narration schema in
  let* branches = array branches (schema ^ ".oneOf") in
  let* scene = titled "Scene" branches in
  let* epilogue = titled "Epilogue" branches in
  let* bounds = bounds_of scene in
  let* declare = parsed declare_schema in
  let* _ = at [ "properties"; "choice" ] declare declare_schema in
  let* next = parsed next_schema in
  let* _ = at [ "properties"; "ruleset" ] next next_schema in
  let* index_value = parsed index in
  let* default = at [ "default" ] index_value index in
  let* default = text default (index ^ ".default") in
  let* rulesets = Trpg_ruleset.catalog ~files:(List.filter_map ruleset_named files) ~default in
  let* () = Masc_result_list.iter (covered bounds) rulesets.all in
  let* themes_value = parsed themes_file in
  let* default_theme = at [ "default" ] themes_value themes_file in
  let* default_theme = text default_theme (themes_file ^ ".default") in
  let* themes = at [ "themes" ] themes_value themes_file in
  let* themes = obj themes (themes_file ^ ".themes") in
  let themes = List.map fst themes in
  if List.exists (String.equal default_theme) themes then 
    Ok { bounds; scene; epilogue; declare; next; rulesets; themes; default_theme }
  else refuse "the default theme must be one of %s, not %s" (String.concat ", " themes) default_theme

let here =
  read (List.filter_map (fun name -> Option.map (fun source -> name, source) (Trpg_table_files.read name))
          Trpg_table_files.file_list)

let ruleset package name = match Trpg_ruleset.find package.rulesets name with
  | Some ruleset -> Ok ruleset
  | None ->
    let known = List.map (fun (one : Trpg_ruleset.t) -> one.called) package.rulesets.all in
    Error (Printf.sprintf "the ruleset is one of %s, not %s" (String.concat ", " known) name)
