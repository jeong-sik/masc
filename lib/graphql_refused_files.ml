module Offered_jacks = Patchbay_offered_jacks

type refused_file_view = Offered_jacks.refused_file = {
  id_or_file : string;
  reason : Patchbay_toml.refused_reason;
  detail : string;
}

(* ------------------------------------------------------------------------- *)
(* Patch file loading                                                        *)
(* ------------------------------------------------------------------------- *)

let refused_file_of_patch (r : Patchbay_toml.refused_patch) : refused_file_view
    =
  {
    id_or_file = r.id_or_file;
    reason = r.reason;
    detail = r.detail;
  }

let scan_patches_dir ~config_root :
    Patchbay_toml.patch_doc list * refused_file_view list =
  let scan = Patchbay_toml.scan_dir ~config_root in
  (scan.active_patches, List.map refused_file_of_patch scan.refused_patches)

let is_operator_access = function
  | Lane_addon_sources.Operator_configuration -> true
  | Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated -> false

let replace_substring ~needle ~replacement text =
  let nlen = String.length needle in
  let tlen = String.length text in
  if nlen = 0 || tlen < nlen then text
  else
    let buf = Buffer.create tlen in
    let rec loop i =
      if i > tlen - nlen then
        Buffer.add_substring buf text i (tlen - i)
      else if String.equal (String.sub text i nlen) needle then (
        Buffer.add_string buf replacement;
        loop (i + nlen))
      else (
        Buffer.add_char buf text.[i];
        loop (i + 1))
    in
    loop 0;
    Buffer.contents buf

let sanitize_host_paths ~base_path ~config_root ~access text =
  if is_operator_access access then text
  else
    let real_of p = try [ Unix.realpath p ] with Unix.Unix_error _ -> [] in
    let roots =
      List.map (fun p -> (p, "<config_root>")) (config_root :: real_of config_root)
      @ List.map (fun p -> (p, "<workspace>")) (base_path :: real_of base_path)
      |> List.filter (fun (p, _) -> String.length p > 0)
      |> List.sort (fun (a, _) (b, _) ->
             Int.compare (String.length b) (String.length a))
    in
    List.fold_left
      (fun acc (needle, replacement) ->
        replace_substring ~needle ~replacement acc)
      text roots

let sanitize_refused ~base_path ~config_root ~access ~dir_label
    (item : refused_file_view) : refused_file_view =
  if is_operator_access access then item
  else
    let id_or_file =
      match item.reason with
      | Patchbay_toml.Refused_dir_error -> dir_label
      | Refused_invalid_filename
      | Refused_io_error
      | Refused_not_regular_file
      | Refused_invalid_toml
      | Refused_invalid_schema
      | Refused_invalid_graph
      | Refused_walk_law
      | Refused_duplicate_id ->
        sanitize_host_paths ~base_path ~config_root ~access item.id_or_file
    in
    {
      item with
      id_or_file;
      detail = sanitize_host_paths ~base_path ~config_root ~access item.detail;
    }

(* An add-on issue as the refused file GraphQL shows: by its id, or by the
   path of the file when it names no add-on. Paths are sanitized as for the
   other refused files. *)
let refused_file_of_addon (refused : Offered_jacks.refused_addon) : refused_file_view =
  {
    id_or_file =
      Option.value refused.addon_issue.id ~default:refused.addon_issue.source_path;
    reason = refused.addon_reason;
    detail = refused.addon_issue.message;
  }
