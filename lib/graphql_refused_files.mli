(** Configuration files the server refused, and what a reader who is not an operator may see of them. *)

type refused_file_view = Patchbay_offered_jacks.refused_file = {
  id_or_file : string;
  reason : Patchbay_toml.refused_reason;
  detail : string;
}

val refused_file_of_patch : Patchbay_toml.refused_patch -> refused_file_view

val scan_patches_dir : config_root:string -> Patchbay_toml.patch_doc list * refused_file_view list

val is_operator_access : Lane_addon_sources.access -> bool

val sanitize_host_paths : base_path:String.t -> config_root:String.t -> access:Lane_addon_sources.access -> string -> string

val sanitize_refused : base_path:String.t -> config_root:String.t -> access:Lane_addon_sources.access -> dir_label:string -> refused_file_view -> refused_file_view

val refused_file_of_addon : Patchbay_offered_jacks.refused_addon -> refused_file_view
