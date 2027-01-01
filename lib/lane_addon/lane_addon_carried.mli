(** The Lane Add-on packages this server carries: the DOS and MSX packages
    (RFC server-carries-its-machine-addon-packages 3.1) and the
    candle-appraiser, webhook, camera, operator-quiz, signal-triggers,
    trpg-table, vst-phrase, music-studio, design-studio, theme-studio,
    mac-apps and madeof packages, whose worker is [masc-addon-worker] (add-on OCaml RFC #60623 §3). Every one runs
    on the host.

    A declaration names one with [package = "<name>"]. The server resolves it
    to the folder {!folder}, and attaches it only when that folder holds
    exactly the files this binary carries. A server build and the packages it
    carries come from one commit, so they speak the same protocol as its
    workers. *)

type id =
  | Candle_appraiser | Dos_machine_host | Msx_machine_host | Webhook | Camera | Operator_quiz
  | Signal_triggers | Trpg_table | Vst_phrase | Music_studio | Design_studio | Theme_studio | Mac_apps
  | Madeof

val all : id list

val name : id -> string
(** The name a declaration uses, such as [candle-appraiser]. The manifest of
    a package [masc-addon-worker] runs declares the same id. The DOS and MSX
    packages are [dos-machine-host] and [msx-machine-host]; their manifests declare
    [dos-machine] and [msx-machine], the ids their workers' state is kept
    under. *)

val of_name : string -> id option

val has_dynamic_ports : id -> bool
(** Whether a declaration of the package makes its own ports: each webhook and
    each trigger is one. The other packages have the ports their manifest
    lists. *)

type file = { path : string; contents : string }
(** [path] is relative to the package folder and uses [/] between segments. *)

val package_files : id -> file list
(** The carried package in path order. The DOS and MSX packages carry
    [lane.host.toml] and the [.md] files under [skills]. The webhook, camera,
    signal-triggers and vst-phrase packages carry their [lane.toml] alone. The
    candle-appraiser, operator-quiz, theme-studio, trpg-table and madeof packages carry their
    [lane.toml] and the exact-output schemas under [schemas], which the
    manifest names. The design-studio and mac-apps packages carry
    their Skill under [skills]. The music-studio and design-studio packages carry their
    [lane.toml] and, when the build had them, the files of [studio]
    ([scripts/build-music-studio.sh]) and of [engine]
    ([scripts/build-design-studio.sh]). *)

val manifest_name : id -> string
(** The manifest file in the package: [lane.toml] for the packages
    [masc-addon-worker] runs, [lane.host.toml] for DOS and MSX. *)

val digest : file list -> string
(** SHA-256 of each path, the length of its bytes, and the bytes, in list
    order, as 64 hex digits. It reads nothing but paths and bytes, so every
    platform computes the same digest. *)

val package_digest : id -> string
(** {!digest} of {!package_files}. *)

val revision : id -> (string, string) result
(** The [revision] of the carried manifest. It names the installed folder,
    so a revision that is not one path segment is refused. *)

val needs_host_packages : id -> bool
(** Whether [masc carried-addon-setup] writes the package only with
    [--host-packages]: the DOS and MSX host packages, whose workers are
    installed only on request. The other packages run on
    [masc-addon-worker], which every install puts beside masc from the same
    build, so they need no request. *)

val same_package : Lane_addon_types.package -> id option
(** The carried package that a manifest read by its path stands for: the one
    that declares the same id. A folder that holds such a manifest is an older
    copy, or the folder this server installed. The DOS and MSX machines also
    exist as container packages, which declare the ids of the carried host
    packages and which no server carries, so those are [None]. *)

val package_of_folder : string -> id option
(** Recognize a single folder name written by {!folder}, including older
    revisions. This alone establishes neither ownership nor removability. *)

val folder : packages:string -> id -> (string, string) result
(** [<packages>/<name>-<revision>-<digest>], where [digest] is the first 12
    hex digits of {!package_digest} (RFC
    server-carries-its-machine-addon-packages 3.2). A build whose package
    bytes differ names another folder, whether or not its revision changed. *)

type installation_error =
  | Not_installed of { folder : string }
  | Differs of { folder : string; detail : string }
      (** The folder exists and holds other files or other bytes. *)
  | Unverified of { folder : string; detail : string }
      (** I/O or a concurrent edit prevented a comparison. *)
  | Carried_package_invalid of string
      (** This binary's own copy has no usable revision. *)

val observe_manifest :
  packages:string -> id -> (Lane_addon_manifest.observation, Lane_addon_manifest.refusal) result
(** Check the entire installed worker and load its manifest as one package.
    Setup and declarations share this validation. *)

val installed_manifest : packages:string -> id -> (string, installation_error) result
(** The {!manifest_name} path in {!folder} when the folder holds the carried
    package files with the same bytes and nothing else. A symbolic link or
    other non-regular entry in the folder makes it differ. *)

val installation_error_to_string : id -> installation_error -> string

(** {1 Installing}

    [masc carried-addon-setup] writes each folder. *)

type folder_outcome =
  | Written  (** The folder did not exist; this call wrote it. *)
  | Already_installed  (** The folder already held the carried files. *)

type install_error =
  | Folder_differs of { folder : string; detail : string }
      (** The folder holds other files. It is never rewritten: the same
          revision name with other contents means one of the two is not this
          server's package. *)
  | Folder_unwritable of { folder : string; reason : string }
  | No_usable_revision of string

val install : packages:string -> id -> (string * folder_outcome, install_error) result
(** Write {!folder} when it does not exist: the files go into a folder beside
    it, which is then renamed into place, so a half-written folder never has
    the package's name. The answer is the folder's {!manifest_name} path. *)

val install_error_to_string : id -> install_error -> string
