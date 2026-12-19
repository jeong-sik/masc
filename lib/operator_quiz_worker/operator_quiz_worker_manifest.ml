type t = { revision : string; max_reply_bytes : int; prompts : Operator_quiz.Flow.prompts }

let ( let* ) = Result.bind

let file read path =
  match read path with
  | Some text -> Ok text
  | None -> Error ("the worker carries no " ^ path)

let of_files read =
  let* text = file read "lane.toml" in
  let* toml = Result.map_error (fun problem -> "lane.toml does not parse: " ^ problem) (Otoml.Parser.from_string_result text) in
  let* revision = match Otoml.find_result toml Otoml.get_string [ "revision" ] with
    | Ok revision when not (Addon_records.Json.is_blank revision) -> Ok revision
    | Ok _ | Error _ -> Error "lane.toml names no revision" in
  let* max_reply_bytes = match Otoml.find_result toml Otoml.get_integer [ "resources"; "max_reply_bytes" ] with
    | Ok bytes when bytes > 0 -> Ok bytes
    | Ok _ | Error _ -> Error "lane.toml names no positive [resources] max_reply_bytes" in
  let* author = file read "prompts/author.md" in
  let* grade = file read "prompts/grade.md" in
  Ok { revision; max_reply_bytes; prompts = { Operator_quiz.Flow.author; grade } }

let load () = of_files Operator_quiz_worker_files.read
