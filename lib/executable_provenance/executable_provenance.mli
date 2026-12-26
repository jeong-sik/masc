(** The sidecar that [scripts/run-local-executable-binding.py] writes beside
    the executable it installs. It names the source, the executable and the
    dashboard that were built together. *)

(** A directory as it was at the build: its path, and the identity that a
    directory put in its place would not have. *)
type directory =
  { path : string
  ; device : int
  ; inode : int
  }

type executable =
  { sha256 : string
  ; device : int
  ; inode : int
  }

type package_manager =
  | Pnpm
  | Corepack

val package_manager_to_string : package_manager -> string

(** One file of the dashboard. Its bytes are the file [sha256] of the
    snapshot directory. *)
type asset =
  { relative_path : string
  ; size : int
  ; sha256 : string
  }

(** What the dashboard was built from and with. The receipt also names the
    toolchain's paths and digests. They are checked and not kept. *)
type dashboard_build =
  { source_commit : string
  ; head_tree : string
  ; index_tree : string
  ; input_sha256 : string
  ; input_file_count : int
  ; input_matches_head : bool
  ; lock_sha256 : string
  ; environment_profile_sha256 : string
  ; environment_path_identity_sha256 : string
  ; environment_path_executable_sha256 : string
  ; environment_path_executable_count : int
  ; node_version : string
  ; node_platform : string
  ; node_arch : string
  ; package_manager : package_manager
  ; pnpm_version : string
  ; vite_version : string
  ; installed_graph_metadata_sha256 : string
  ; installed_graph_metadata_count : int
  }

type dashboard =
  { snapshot : directory
  ; tree_sha256 : string
  ; files : asset list  (** In the order of their paths, each path once. *)
  ; build : dashboard_build
  }

type t =
  { binary_commit : string
  ; build_input_fingerprint : string
  ; source_root : directory
  ; dashboard : dashboard option  (** [None]: built without a receipt. *)
  ; executable : executable
  }

val dashboard_build_mode : string
(** The one build mode that a receipt may name. *)

val dashboard_build_producer : string
(** The one producer that a receipt may name. *)

val is_asset_path : string -> bool
(** A relative path that stays below the directory it is joined to. *)

val parse :
  binary_commit:string -> executable:executable -> string -> (t, string) result
(** Reads the sidecar of this commit and this executable. A field that is
    missing, repeated or not known refuses the whole sidecar, as does a part
    that does not agree with another. *)
