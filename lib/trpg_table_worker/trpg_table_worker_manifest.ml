open Trpg_table

type t = { revision : string; max_reply_bytes : int; narrate : Prompt.t; draw : string; package : Package.t }

let ( let* ) = Result.bind

let file path = match Trpg_table_worker_files.read path with
  | Some text -> Ok text
  | None -> Error ("the worker carries no " ^ path)

let said result = Result.map_error (fun (`Log_error why) -> why) result

let load () =
  let* text = file "lane.toml" in
  let* toml = Result.map_error (fun problem -> "lane.toml does not parse: " ^ problem)
      (Otoml.Parser.from_string_result text) in
  let* revision = match Otoml.find_result toml Otoml.get_string [ "revision" ] with
    | Ok revision when not (Addon_records.Json.is_blank revision) -> Ok revision
    | Ok _ | Error _ -> Error "lane.toml names no revision" in
  let* max_reply_bytes = match Otoml.find_result toml Otoml.get_integer [ "resources"; "max_reply_bytes" ] with
    | Ok bytes when bytes > 0 -> Ok bytes
    | Ok _ | Error _ -> Error "lane.toml names no positive [resources] max_reply_bytes" in
  let* narrate = file "prompts/narrate.md" in
  let* narrate = said (Prompt.read narrate Narrate.tokens) in
  let* draw = file "prompts/draw.md" in
  let* draw = said (Prompt.read draw Draw.tokens) in
  let* package = said Package.here in
  Ok { revision; max_reply_bytes; narrate; draw = Draw.filled draw; package }
