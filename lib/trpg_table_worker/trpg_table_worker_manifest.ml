open Trpg_table

type t = { revision : string; max_reply_bytes : int; narrate : Prompt.t; draw : string; package : Package.t }

let ( let* ) = Result.bind

let file path = match Trpg_table_worker_files.read path with
  | Some text -> Ok text
  | None -> Error ("the worker carries no " ^ path)

let said result = Result.map_error (fun (`Log_error why) -> why) result

let load () =
  let* text = file "lane.toml" in
  let* { Lane_worker_manifest.revision; max_reply_bytes } = Lane_worker_manifest.read text in
  let* narrate = file "prompts/narrate.md" in
  let* narrate = said (Prompt.read narrate Narrate.tokens) in
  let* draw = file "prompts/draw.md" in
  let* draw = said (Prompt.read draw Draw.tokens) in
  let* package = said Package.here in
  Ok { revision; max_reply_bytes; narrate; draw = Draw.filled draw; package }
