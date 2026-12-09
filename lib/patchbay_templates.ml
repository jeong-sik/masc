type scan_result = {
  templates : Patchbay_toml.patch_doc list;
  refused : Patchbay_toml.refused_patch list;
}

let toml_suffix = ".toml"

(* [patch-templates/<name>.toml] gives [<name>]. [<name>] may still contain a
   slash; the patch id check refuses it below rather than skipping it. *)
let template_stem rel =
  match String.index_opt rel '/' with
  | None -> None
  | Some slash ->
      let dir = String.sub rel 0 slash in
      let name = String.sub rel (slash + 1) (String.length rel - slash - 1) in
      if
        String.equal dir Common.patch_templates_dirname
        && Filename.check_suffix name toml_suffix
      then Some (Filename.chop_suffix name toml_suffix)
      else None

let read_template ~read (rel, stem) :
    (Patchbay_toml.patch_doc, Patchbay_toml.refused_patch) result =
  match Patchbay_toml.validate_patch_id stem with
  | Error detail ->
      Error
        {
          Patchbay_toml.id_or_file = rel;
          reason = Patchbay_toml.Refused_invalid_filename;
          detail;
        }
  | Ok id -> (
      match read rel with
      | None ->
          Error
            {
              Patchbay_toml.id_or_file = id;
              reason = Patchbay_toml.Refused_io_error;
              detail = Printf.sprintf "config/%s is not in this build" rel;
            }
      | Some content -> (
          match Patchbay_toml.parse_toml ~id content with
          | Ok doc -> Ok doc
          | Error err ->
              Error
                {
                  Patchbay_toml.id_or_file = id;
                  reason = Patchbay_toml.refused_reason_of_parse_error err;
                  detail = Patchbay_toml.parse_error_to_string err;
                }))

let scan ~files ~read =
  let templates, refused =
    files
    |> List.filter_map (fun rel ->
           Option.map (fun stem -> (rel, stem)) (template_stem rel))
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
    |> List.partition_map (fun file ->
           match read_template ~read file with
           | Ok doc -> Either.Left doc
           | Error refusal -> Either.Right refusal)
  in
  { templates; refused }

let shipped () =
  scan ~files:Embedded_config.file_list ~read:Embedded_config.read
