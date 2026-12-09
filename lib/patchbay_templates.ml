type refusal =
  | Invalid_file_name of { file : string; detail : string }
  | Unreadable of { template_id : string; detail : string }
  | Unparsable of { template_id : string; error : Patchbay_toml.parse_error }

type scan_result = {
  templates : Patchbay_toml.patch_doc list;
  refused : refusal list;
}

let toml_suffix = ".toml"

(* The rest of the path of a file under [patch-templates/]. It may still hold
   a slash; the patch id check refuses such a name rather than skipping it. *)
let template_file_name rel =
  match String.index_opt rel '/' with
  | Some slash
    when String.equal (String.sub rel 0 slash) Common.patch_templates_dirname ->
      Some (String.sub rel (slash + 1) (String.length rel - slash - 1))
  | Some _ | None -> None

let read_template ~read (rel, name) : (Patchbay_toml.patch_doc, refusal) result
    =
  let refuse_name detail = Error (Invalid_file_name { file = rel; detail }) in
  if not (Filename.check_suffix name toml_suffix) then
    refuse_name "a patch template is a .toml file"
  else
    match
      Patchbay_toml.validate_patch_id (Filename.chop_suffix name toml_suffix)
    with
    | Error detail -> refuse_name detail
    | Ok template_id -> (
        match read rel with
        | None ->
            Error
              (Unreadable
                 {
                   template_id;
                   detail = Printf.sprintf "config/%s is not in this build" rel;
                 })
        | Some content -> (
            match Patchbay_toml.parse_toml ~id:template_id content with
            | Ok doc -> Ok doc
            | Error error -> Error (Unparsable { template_id; error })))

let scan ~files ~read =
  let templates, refused =
    files
    |> List.filter_map (fun rel ->
           Option.map (fun name -> (rel, name)) (template_file_name rel))
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
    |> List.partition_map (fun file ->
           match read_template ~read file with
           | Ok doc -> Either.Left doc
           | Error refusal -> Either.Right refusal)
  in
  {
    templates =
      List.sort
        (fun (a : Patchbay_toml.patch_doc) (b : Patchbay_toml.patch_doc) ->
          String.compare a.id b.id)
        templates;
    refused;
  }

let shipped () =
  scan ~files:Embedded_config.file_list ~read:Embedded_config.read
