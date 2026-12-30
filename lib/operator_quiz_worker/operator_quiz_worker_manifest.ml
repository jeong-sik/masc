type t = { revision : string; max_reply_bytes : int; prompts : Operator_quiz.Flow.prompts }

open Result.Syntax

let file read path =
  match read path with
  | Some text -> Ok text
  | None -> Error ("the worker carries no " ^ path)

let of_files read =
  let* text = file read "lane.toml" in
  let* { Lane_worker_manifest.revision; max_reply_bytes } = Lane_worker_manifest.read text in
  let* notes = file read "prompts/notes.md" in
  let* author = file read "prompts/author.md" in
  let* grade = file read "prompts/grade.md" in
  Ok { revision; max_reply_bytes; prompts = { Operator_quiz.Flow.notes; author; grade } }

let load () = of_files Operator_quiz_worker_files.read
