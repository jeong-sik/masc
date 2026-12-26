type template = {
  patch : Patchbay_toml.patch_doc;
  groups : Keeper_group_config.t list;
  card : Patchbay_template_card.t option;
}

type refusal =
  | Invalid_file_name of { file : string; detail : string }
  | Unreadable of { template_id : Patchbay_first_class.slug; file : string }
  | Unparsable of {
      template_id : Patchbay_first_class.slug;
      error : Patchbay_toml.parse_error;
    }
  | Two_forms of { template_id : Patchbay_first_class.slug }
  | Group_refused of {
      template_id : Patchbay_first_class.slug;
      group_id : Patchbay_first_class.slug;
      error : Keeper_group_config.read_error;
    }
  | Group_not_carried of {
      template_id : Patchbay_first_class.slug;
      group_id : Patchbay_first_class.slug;
    }
  | Card_refused of {
      template_id : Patchbay_first_class.slug;
      error : Patchbay_template_card.error;
    }

type scan_result = {
  templates : template list;
  refused : refusal list;
}

let toml_suffix = ".toml"
let folder_patch_file = "patch.toml"
let folder_card_file = Patchbay_template_card.file_name
let folder_groups_dir = "groups"

let under_dir name = Common.patch_templates_dirname ^ "/" ^ name

(* The rest of the path of a file under [patch-templates/]. *)
let template_file_name rel =
  match String.index_opt rel '/' with
  | Some slash
    when String.equal (String.sub rel 0 slash) Common.patch_templates_dirname ->
      Some (String.sub rel (slash + 1) (String.length rel - slash - 1))
  | Some _ | None -> None

(* What a file under [patch-templates/] is, from its path alone. *)
type entry =
  | Flat of { rel : string; id : Patchbay_first_class.slug }
  | Folder_patch of { rel : string; id : Patchbay_first_class.slug }
  | Folder_card of { rel : string; id : Patchbay_first_class.slug }
  | Folder_group of {
      rel : string;
      id : Patchbay_first_class.slug;
      group_id : Patchbay_first_class.slug;
    }
  | Stray of { rel : string; detail : string }

let toml_stem name =
  if Filename.check_suffix name toml_suffix then
    Some (Filename.chop_suffix name toml_suffix)
  else None

let classify (rel, rest) =
  let stray detail = Stray { rel; detail } in
  let folder_detail =
    Printf.sprintf "a template folder holds %s, %s and %s/<group>.toml"
      folder_patch_file folder_card_file folder_groups_dir
  in
  match String.split_on_char '/' rest with
  | [ name ] -> (
      match toml_stem name with
      | None -> stray "a patch template is a .toml file"
      | Some stem -> (
          match Patchbay_toml.validate_patch_slug stem with
          | Error detail -> stray detail
          | Ok id -> Flat { rel; id }))
  | folder :: inside -> (
      match Patchbay_toml.validate_patch_slug folder with
      | Error detail -> stray detail
      | Ok id -> (
          match inside with
          | [ file ] when String.equal file folder_patch_file ->
              Folder_patch { rel; id }
          | [ file ] when String.equal file folder_card_file ->
              Folder_card { rel; id }
          | [ dir; file ] when String.equal dir folder_groups_dir -> (
              match toml_stem file with
              | None -> stray "a template group is a .toml file"
              | Some stem -> (
                  match Patchbay_first_class.validate_slug stem with
                  | Error detail -> stray detail
                  | Ok group_id -> Folder_group { rel; id; group_id }))
          | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ -> stray folder_detail))
  | [] -> stray folder_detail

let read_patch ~read ~template_id rel =
  match read rel with
  | None -> Error (Unreadable { template_id; file = rel })
  | Some content -> (
      match
        Patchbay_toml.parse_toml
          ~id:(Patchbay_first_class.slug_to_string template_id)
          content
      with
      | Ok doc -> Ok doc
      | Error error -> Error (Unparsable { template_id; error }))

open Result.Syntax

let read_groups ~read ~template_id groups =
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | (group_id, rel) :: rest -> (
        let refused error = Error (Group_refused { template_id; group_id; error }) in
        match read rel with
        | None ->
            refused
              (Keeper_group_config.Io_error
                 (Printf.sprintf "config/%s is not in this build" rel))
        | Some content -> (
            match Keeper_group_config.parse_toml ~id:group_id content with
            | Error error -> refused error
            | Ok group -> go (group :: acc) rest))
  in
  go [] groups

let read_card ~read ~template_id rel =
  match read rel with
  | None -> Error (Unreadable { template_id; file = rel })
  | Some content -> (
      match Patchbay_template_card.parse_toml content with
      | Ok card -> Ok card
      | Error error -> Error (Card_refused { template_id; error }))

let read_folder ~read ~template_id ~patch ~groups ~card =
  (* A folder ships both files. One that is not listed is refused by its path. *)
  let shipped file = function
    | Some rel -> Ok rel
    | None ->
        let folder = Patchbay_first_class.slug_to_string template_id in
        Error (Unreadable { template_id; file = under_dir (folder ^ "/" ^ file) })
  in
  let* patch_rel = shipped folder_patch_file patch in
  let* doc = read_patch ~read ~template_id patch_rel in
  let* carried = read_groups ~read ~template_id groups in
  let carried =
    List.sort
      (fun (a : Keeper_group_config.t) (b : Keeper_group_config.t) ->
        Patchbay_first_class.compare_slug a.id b.id)
      carried
  in
  let carries id =
    List.exists
      (fun (group : Keeper_group_config.t) ->
        Patchbay_first_class.equal_slug group.id id)
      carried
  in
  let* () =
    match
      List.find_opt
        (fun id -> not (carries id))
        (Patchbay_reseat.named_groups doc)
    with
    | Some group_id -> Error (Group_not_carried { template_id; group_id })
    | None -> Ok ()
  in
  let* card_rel = shipped folder_card_file card in
  let* card = read_card ~read ~template_id card_rel in
  Ok { patch = doc; groups = carried; card = Some card }

(* One template id and the files that give it. *)
type candidate = {
  flat : string option;
  folder_patch : string option;
  folder_card : string option;
  folder_groups : (Patchbay_first_class.slug * string) list;
}

let no_files =
  { flat = None; folder_patch = None; folder_card = None; folder_groups = [] }

let scan ~files ~read =
  let entries =
    files
    |> List.filter_map (fun rel ->
           Option.map (fun rest -> (rel, rest)) (template_file_name rel))
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
    |> List.map classify
  in
  let by_id = Hashtbl.create 16 in
  let update id f =
    let key = Patchbay_first_class.slug_to_string id in
    let previous =
      Option.value ~default:(id, no_files) (Hashtbl.find_opt by_id key)
    in
    Hashtbl.replace by_id key (fst previous, f (snd previous))
  in
  let strays =
    List.filter_map
      (function
        | Flat { rel; id } ->
            update id (fun c -> { c with flat = Some rel });
            None
        | Folder_patch { rel; id } ->
            update id (fun c -> { c with folder_patch = Some rel });
            None
        | Folder_card { rel; id } ->
            update id (fun c -> { c with folder_card = Some rel });
            None
        | Folder_group { rel; id; group_id } ->
            update id (fun c ->
                { c with folder_groups = c.folder_groups @ [ (group_id, rel) ] });
            None
        | Stray { rel; detail } ->
            Some (rel, Invalid_file_name { file = rel; detail }))
      entries
  in
  let read_candidate (template_id, c) =
    let id = Patchbay_first_class.slug_to_string template_id in
    match c with
    | { flat = Some rel; folder_patch = None; folder_card = None; folder_groups = [] }
      ->
        ( rel,
          Result.map
            (fun patch -> { patch; groups = []; card = None })
            (read_patch ~read ~template_id rel) )
    | { flat = Some rel; folder_patch = Some _; folder_card = _; folder_groups = _ }
    | { flat = Some rel; folder_patch = None; folder_card = Some _; folder_groups = _ }
    | {
        flat = Some rel;
        folder_patch = None;
        folder_card = None;
        folder_groups = _ :: _;
      } ->
        (rel, Error (Two_forms { template_id }))
    | { flat = None; folder_patch; folder_card; folder_groups } ->
        ( under_dir (id ^ "/"),
          read_folder ~read ~template_id ~patch:folder_patch
            ~groups:folder_groups ~card:folder_card )
  in
  let read_results =
    Hashtbl.to_seq_values by_id |> List.of_seq |> List.map read_candidate
  in
  let templates =
    List.filter_map (fun (_, r) -> Result.to_option r) read_results
    |> List.sort (fun a b -> String.compare a.patch.id b.patch.id)
  in
  let refused =
    List.filter_map
      (fun (key, r) ->
        match r with Ok _ -> None | Error refusal -> Some (key, refusal))
      read_results
    @ strays
    |> List.stable_sort (fun (a, _) (b, _) -> String.compare a b)
    |> List.map snd
  in
  { templates; refused }

let shipped () =
  scan ~files:Embedded_config.file_list ~read:Embedded_config.read

let refused_reason_of_group_error : Keeper_group_config.read_error -> _ =
  function
  | Keeper_group_config.Io_error _ -> Patchbay_toml.Refused_io_error
  | Invalid_toml _ -> Patchbay_toml.Refused_invalid_toml
  | Invalid_schema _ -> Patchbay_toml.Refused_invalid_schema

let refused_reason_of_card_error : Patchbay_template_card.error -> _ =
  function
  | Patchbay_template_card.Invalid_toml _ -> Patchbay_toml.Refused_invalid_toml
  | Invalid_schema _ -> Patchbay_toml.Refused_invalid_schema

let to_refused_patch : refusal -> Patchbay_toml.refused_patch = function
  | Invalid_file_name { file; detail } ->
      {
        Patchbay_toml.id_or_file = file;
        reason = Patchbay_toml.Refused_invalid_filename;
        detail;
      }
  | Unreadable { template_id; file } ->
      {
        Patchbay_toml.id_or_file = Patchbay_first_class.slug_to_string template_id;
        reason = Patchbay_toml.Refused_io_error;
        detail = Printf.sprintf "config/%s is not in this build" file;
      }
  | Unparsable { template_id; error } ->
      {
        Patchbay_toml.id_or_file = Patchbay_first_class.slug_to_string template_id;
        reason = Patchbay_toml.refused_reason_of_parse_error error;
        detail = Patchbay_toml.parse_error_to_string error;
      }
  | Two_forms { template_id } ->
      let id = Patchbay_first_class.slug_to_string template_id in
      {
        Patchbay_toml.id_or_file = id;
        reason = Patchbay_toml.Refused_duplicate_id;
        detail =
          Printf.sprintf "both %s and %s are shipped"
            (under_dir (id ^ toml_suffix))
            (under_dir (id ^ "/"));
      }
  | Group_refused { template_id; group_id; error } ->
      {
        Patchbay_toml.id_or_file = Patchbay_first_class.slug_to_string template_id;
        reason = refused_reason_of_group_error error;
        detail =
          Printf.sprintf "%s/%s%s: %s" folder_groups_dir
            (Patchbay_first_class.slug_to_string group_id)
            toml_suffix
            (Keeper_group_config.read_error_to_string error);
      }
  | Group_not_carried { template_id; group_id } ->
      let group = Patchbay_first_class.slug_to_string group_id in
      {
        Patchbay_toml.id_or_file = Patchbay_first_class.slug_to_string template_id;
        reason = Patchbay_toml.Refused_invalid_graph;
        detail =
          Printf.sprintf
            "the patch names group:%s and the template carries no %s/%s%s"
            group folder_groups_dir group toml_suffix;
      }
  | Card_refused { template_id; error } ->
      {
        Patchbay_toml.id_or_file = Patchbay_first_class.slug_to_string template_id;
        reason = refused_reason_of_card_error error;
        detail =
          Printf.sprintf "%s: %s" folder_card_file
            (Patchbay_template_card.error_to_string error);
      }
