open Trpg_table

type t = {
  revision : string;
  max_reply_bytes : int;
  narrate : Prompt.t;
  draw : string;
  declare : string;
  next : string;
  package : Package.t;
}

open Result.Syntax

let file path = match Trpg_table_worker_files.read path with
  | Some text -> Ok text
  | None -> Error ("the worker carries no " ^ path)

let said result = Result.map_error (fun (`Log_error why) -> why) result

(* A prompt that leaves nothing to fill. *)
let whole path =
  let* text = file path in
  let* prompt = said (Prompt.read text []) in
  Ok (Prompt.fill prompt Fun.id)

let load () =
  let* text = file "lane.toml" in
  let* { Lane_worker_manifest.revision; max_reply_bytes } = Lane_worker_manifest.read text in
  let* narrate = file "prompts/narrate.md" in
  let* narrate = said (Prompt.read narrate Narrate.tokens) in
  let* draw = file "prompts/draw.md" in
  let* draw = said (Prompt.read draw Draw.tokens) in
  let* declare = whole "prompts/declare.md" in
  let* next = whole "prompts/next.md" in
  let* package = said Package.here in
  Ok { revision; max_reply_bytes; narrate; draw = Draw.filled draw; declare; next; package }
