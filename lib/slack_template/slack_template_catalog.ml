type refusal =
  | Stray_file of string
  | Unreadable of string
  | Refused of { id : string; refusal : Slack_template.refusal }

type t =
  { templates : Slack_template.t list
  ; refused : refusal list
  }

let toml_suffix = ".toml"

let read_one ~prefix ~read path =
  let name = String.sub path (String.length prefix) (String.length path - String.length prefix) in
  if String.contains name '/' || not (Filename.check_suffix name toml_suffix)
  then Error (Stray_file path)
  else (
    let id = Filename.chop_suffix name toml_suffix in
    match read path with
    | None -> Error (Unreadable path)
    | Some text ->
      (match Slack_template.parse ~id text with
       | Ok template -> Ok template
       | Error refusal -> Error (Refused { id; refusal })))
;;

let scan ~files ~read =
  let prefix = Common.slack_templates_dirname ^ "/" in
  let results =
    files
    |> List.filter (fun path -> String.starts_with ~prefix path)
    |> List.sort String.compare
    |> List.map (read_one ~prefix ~read)
  in
  { templates =
      results
      |> List.filter_map Result.to_option
      |> List.sort (fun left right ->
        String.compare (Slack_template.id left) (Slack_template.id right))
  ; refused =
      List.filter_map
        (function
          | Ok _ -> None
          | Error refusal -> Some refusal)
        results
  }
;;

let shipped () = scan ~files:Embedded_config.file_list ~read:Embedded_config.read

let refusal_to_string = function
  | Stray_file path ->
    Printf.sprintf "%s is not <id>.toml directly under %s/" path Common.slack_templates_dirname
  | Unreadable path -> Printf.sprintf "%s is listed but cannot be read" path
  | Refused { id; refusal } ->
    Printf.sprintf "template %s: %s" id (Slack_template.refusal_to_string refusal)
;;
