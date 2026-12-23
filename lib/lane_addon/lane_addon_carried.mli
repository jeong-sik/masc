(** The Lane Add-on packages this server carries: the Exact worker packages
    (RFC server-carries-its-exact-worker-packages 3.1 and 3.2), the DOS and
    MSX packages that run on the host (RFC
    server-carries-its-machine-addon-packages 3.1) and the webhook, camera,
    operator-quiz, signal-triggers and trpg-table packages, whose worker is
    [masc-addon-worker] (add-on OCaml RFC #60623 §3).

    A declaration names one with [package = "<name>"]. The server resolves it
    to the folder {!folder}, and attaches it only when that folder holds
    exactly the files this binary carries. A server build and the packages it
    carries come from one commit, so they speak the same protocol as its
    workers. *)

type id =
  | Candle_appraiser | Dos_machine_host | Msx_machine_host | Webhook | Camera | Operator_quiz
  | Signal_triggers | Trpg_table

val all : id list

val name : id -> string
(** The name a declaration uses, such as [candle-appraiser]. An Exact
    package's manifest declares the same id. The DOS and MSX packages are
    [dos-machine-host] and [msx-machine-host]; their manifests declare
    [dos-machine] and [msx-machine], the ids their workers' state is kept
    under. *)

val of_name : string -> id option

type file = { path : string; contents : string }
(** [path] is relative to the package folder and uses [/] between segments. *)

val package_files : id -> file list
(** The carried package in path order. An Exact package carries every
    [.toml], [.json] and [.py] file under it and its [Dockerfile]. The DOS and
    MSX packages carry [lane.host.toml] and the [.md] files under [skills].
    The webhook, camera and signal-triggers packages carry their
    [lane.toml] alone; the operator-quiz and trpg-table packages carry their
    [lane.toml] and the exact-output schemas under [schemas], which the
    manifest names, and the trpg-table package its Skill under [skills]. *)

val manifest_name : id -> string
(** The manifest file in the package: [lane.toml] for an Exact package and
    the packages [masc-addon-worker] runs, [lane.host.toml] for DOS and
    MSX. *)

val shared_files : file list
(** [exact_worker.py] and [protocol.py] in path order. Every carried image
    copies them beside the package (see the package's [Dockerfile]). *)

val digest : file list -> string
(** SHA-256 of each path, the length of its bytes, and the bytes, in list
    order, as 64 hex digits. It reads nothing but paths and bytes, so every
    platform computes the same digest. *)

val package_digest : id -> string
(** {!digest} of {!package_files}. *)

val revision : id -> (string, string) result
(** The [revision] of the carried manifest. It names the installed folder,
    so a revision that is not one path segment is refused. *)

val runs_on_host : id -> (bool, string) result
(** Whether the carried manifest's [runtime] is [host_process], read by
    {!Lane_addon_manifest.execution_kind}. *)

val needs_host_packages : id -> bool
(** Whether [masc carried-addon-setup] writes the package only with
    [--host-packages]: the DOS and MSX host packages, whose workers are
    installed only on request. The webhook, camera, operator-quiz and
    signal-triggers packages run on [masc-addon-worker], which every install
    puts beside masc from the same build, so they need no request. *)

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

    [masc carried-addon-setup] writes each folder and builds each image (RFC
    3.3). The image holds only the shared modules; the worker reads the
    package's own files from its folder, mounted at [/addon]. A package that
    runs on the host has no image. *)

type folder_outcome =
  | Written  (** The folder did not exist; this call wrote it. *)
  | Already_installed  (** The folder already held the carried files. *)

type install_error =
  | Folder_differs of { folder : string; detail : string }
      (** The folder holds other files. It is never rewritten: a worker can
          have it mounted, and the same revision name with other contents
          means one of the two is not this server's package. *)
  | Folder_unwritable of { folder : string; reason : string }
  | No_usable_revision of string

val install : packages:string -> id -> (string * folder_outcome, install_error) result
(** Write {!folder} when it does not exist: the files go into a folder beside
    it, which is then renamed into place, so a half-written folder never has
    the package's name. The answer is the folder's {!manifest_name} path. *)

val install_error_to_string : id -> install_error -> string

val image_label : string
(** The image label that holds an {!image}'s [image_digest]. *)

type image = {
  inputs : file list;
      (** What the package's image is built from, laid out as its build
          context, in path order: its [Dockerfile] and {!shared_files}. *)
  image_digest : string;  (** {!digest} of [inputs]. *)
}

val image : id -> image option
(** [None] for a package that carries no [Dockerfile]: the DOS and MSX
    packages run on the host and have no image. *)
