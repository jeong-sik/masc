type t = { revision : string; max_reply_bytes : int }

let ( let* ) = Result.bind

let read text =
  let* toml = Result.map_error (fun problem -> "lane.toml does not parse: " ^ problem)
      (Otoml.Parser.from_string_result text) in
  let* revision = match Otoml.find_result toml Otoml.get_string [ "revision" ] with
    | Ok revision when String.trim revision <> "" -> Ok revision
    | Ok _ | Error _ -> Error "lane.toml names no revision" in
  let* max_reply_bytes = match Otoml.find_result toml Otoml.get_integer [ "resources"; "max_reply_bytes" ] with
    | Ok bytes when bytes > 0 -> Ok bytes
    | Ok _ | Error _ -> Error "lane.toml names no positive [resources] max_reply_bytes" in
  Ok { revision; max_reply_bytes }
