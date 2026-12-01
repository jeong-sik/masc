module Theme = Masc_tui_core.Theme

type t =
  | Peek_code of Code_lexer.language option
  | Peek_json of Yojson.Safe.t
  | Peek_diff of Diff.numbered list
  | Peek_markdown
  | Peek_alphatex
  | Peek_media of { kind_label : string }

let looks_like_unified_diff content =
  let lines = String.split_on_char '\n' content in
  let has_hunk =
    List.exists (fun line -> String.starts_with ~prefix:"@@ " line) lines
  in
  let has_header =
    List.exists
      (fun line ->
        String.starts_with ~prefix:"diff --git " line
        || String.starts_with ~prefix:"--- " line)
      lines
  in
  has_hunk && has_header

let classify ~line ~path ~content =
  let ext = String.lowercase_ascii (Filename.extension (String.trim path)) in
  let has_target_line = line > 1 in
  match ext with
  | ".png" | ".jpg" | ".jpeg" | ".gif" | ".webp" ->
      Peek_media { kind_label = "IMAGE" }
  | ".wav" | ".mp3" | ".ogg" | ".m4a" | ".flac" ->
      Peek_media { kind_label = "AUDIO" }
  | ".mp4" | ".mov" | ".webm" ->
      Peek_media { kind_label = "VIDEO" }
  | ".mid" | ".midi" ->
      Peek_media { kind_label = "MIDI" }
  | ".pdf" -> Peek_media { kind_label = "PDF" }
  | ".doc" -> Peek_media { kind_label = "DOC" }
  | ".docx" -> Peek_media { kind_label = "DOCX" }
  | ".xls" -> Peek_media { kind_label = "XLS" }
  | ".xlsx" -> Peek_media { kind_label = "XLSX" }
  | ".ppt" -> Peek_media { kind_label = "PPT" }
  | ".pptx" -> Peek_media { kind_label = "PPTX" }
  | ".hwp" -> Peek_media { kind_label = "HWP" }
  | ".hwpx" -> Peek_media { kind_label = "HWPX" }
  | ".alphatex" | ".atex" ->
      if has_target_line then Peek_code None else Peek_alphatex
  | ".md" | ".markdown" ->
      if has_target_line then Peek_code (Some Code_lexer.Markdown)
      else Peek_markdown
  | ".diff" | ".patch" ->
      if has_target_line then Peek_code (Some (Code_lexer.Diff None))
      else (
        match Diff.parse_unified content with
        | [] -> Peek_code (Some (Code_lexer.Diff None))
        | rows -> Peek_diff rows)
  | ".json" ->
      if has_target_line then Peek_code (Some Code_lexer.Json)
      else (
        match Yojson.Safe.from_string content with
        | json -> Peek_json json
        | exception Yojson.Json_error _ -> Peek_code (Some Code_lexer.Json))
  | _ -> (
      match Code_lexer.language_of_path path with
      | Some lang -> Peek_code (Some lang)
      | None ->
          if (not has_target_line) && looks_like_unified_diff content then
            match Diff.parse_unified content with
            | [] -> Peek_code None
            | rows -> Peek_diff rows
          else Peek_code None)

let can_wrap_source = function
  | Peek_media _ -> false
  | Peek_code _ | Peek_json _ | Peek_diff _ | Peek_markdown | Peek_alphatex -> true

let badge = function
  | Peek_code (Some Code_lexer.Ocaml) -> "OCAML"
  | Peek_code (Some Code_lexer.Bash) -> "BASH"
  | Peek_code (Some Code_lexer.Json) -> "JSON"
  | Peek_code (Some (Code_lexer.Diff _)) -> "DIFF"
  | Peek_code (Some Code_lexer.Yaml) -> "YAML"
  | Peek_code (Some Code_lexer.Toml) -> "TOML"
  | Peek_code (Some Code_lexer.Sql) -> "SQL"
  | Peek_code (Some Code_lexer.C_like) -> "CODE"
  | Peek_code (Some Code_lexer.Python) -> "PYTHON"
  | Peek_code (Some Code_lexer.Css) -> "CSS"
  | Peek_code (Some Code_lexer.Markdown) -> "MARKDOWN"
  | Peek_code None -> "TEXT"
  | Peek_json _ -> "JSON TREE"
  | Peek_diff _ -> "DIFF"
  | Peek_markdown -> "MARKDOWN"
  | Peek_alphatex -> "ALPHATEX"
  | Peek_media { kind_label } -> kind_label

let raw_line_count content = List.length (String.split_on_char '\n' content)

let rendered_row_count ~theme ~width ~mode ~content =
  match mode with
  | Peek_code _ -> raw_line_count content
  | Peek_json json -> List.length (Json_tree.flatten json)
  | Peek_diff rows -> List.length rows
  | Peek_markdown ->
      if width <= 0 then 0
      else List.length (Markdown.render_lines ~width ~theme content)
  | Peek_alphatex -> (
      if width <= 0 then 0
      else
        match Alphatex.render_tab ~max_width:width content with
        | Ok rows -> List.length rows
        | Error _ -> raw_line_count content)
  | Peek_media _ -> 2

let max_scroll ~theme ~width ~height ~path ~line ~content =
  if height <= 0 then 0
  else
    let mode = classify ~line ~path ~content in
    match mode with
    | Peek_media _ -> 0
    | Peek_alphatex -> (
        if width <= 0 then 0
        else
          match Alphatex.render_tab ~max_width:width content with
          | Ok rows -> Int.max 0 (List.length rows - Int.max 1 height)
          | Error _ ->
              let below_h = height - 1 in
              if below_h <= 0 then 0
              else Int.max 0 (raw_line_count content - below_h))
    | Peek_code _ | Peek_json _ | Peek_diff _ | Peek_markdown ->
        let rows = rendered_row_count ~theme ~width ~mode ~content in
        Int.max 0 (rows - Int.max 1 height)
