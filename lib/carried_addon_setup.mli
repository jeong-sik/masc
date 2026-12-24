(** [masc carried-addon-setup]: install the Lane Add-on packages this masc
    carries (RFC server-carries-its-exact-worker-packages 3.3 and
    server-carries-its-machine-addon-packages 3.5).

    For each package in {!Lane_addon_carried.all} it writes
    {!Lane_addon_carried.folder} below [<base>/.masc/packages] when that
    folder does not exist
    ({!Lane_addon_carried.install}). For a package that runs in a container
    it then builds the Docker image the manifest names from the package's
    {!Lane_addon_carried.image}, with its digest as the
    {!Lane_addon_carried.image_label} label. An image that already holds that
    label is not built again. A package that runs on the host has no image.

    It writes no declaration and starts nothing. A declaration uses a package
    with [package = "<name>"]. A package that fails does not stop the others. *)

type scope =
  | Every_carried
  | Declared
      (** The packages the workspace's Lane declarations name with
          [package] ({!Lane_addon_config.declared_carried}), and the packages
          [masc-addon-worker] runs (webhook, camera, operator-quiz,
          signal-triggers, trpg-table), which every install writes so that a
          module made in the Dashboard finds its folder. A workspace without a
          config root declares none and still gets those five. *)

type host_packages =
  | Write_host_packages
      (** Write the packages that run on the host too. Only an install that
          put their workers beside this masc passes it. *)
  | Skip_host_packages
      (** Leave out those that {!Lane_addon_carried.needs_host_packages}, so a
          new package never meets an older worker. *)

type image_outcome =
  | Built
  | Already_built  (** The image already held the label of these inputs. *)

type image = {
  image : string;  (** The image the manifest names. *)
  image_outcome : image_outcome;
}

type installed = {
  manifest_path : string;
  folder : Lane_addon_carried.folder_outcome;
  image : image option;  (** [None] for a package that runs on the host. *)
}

type failure =
  | Folder of Lane_addon_carried.install_error
  | Manifest_unloadable of { path : string; reason : string }
  | Image_not_built of { image : string; reason : string }

type report = { package : Lane_addon_carried.id; result : (installed, failure) result }

type outcome = {
  reports : report list;
      (** One per package [scope] selects and this run writes, in
          {!Lane_addon_carried.all} order. *)
  not_requested : Lane_addon_carried.id list;
      (** The packages [scope] selects that need [--host-packages], when
          [Skip_host_packages] left them out. *)
  unread : Lane_addon_config.issue list;
      (** With [Declared], the declarations whose package choice was not read. *)
  pruned : string list;
      (** Sorted absolute paths of superseded carried package folders removed
          after this run. Only a successfully installed family can retire an
          older folder. An incomplete declaration or binding reading prevents
          removal, as does a reference whose target cannot be established. *)
}

type error =
  | Base_path_not_absolute of string
  | Setup_unavailable of string

val run :
  base_path:string -> docker:string -> scope:scope -> host_packages:host_packages ->
  (outcome, error) result
(** [docker] is the Docker command. A name without [/] is looked up on
    [PATH]. Setup holds the package root writer from declaration selection
    through retirement, including image builds. If it cannot acquire the
    writer, no packages are published or removed. Resolve the physical
    package root for the writer. A linked package root is installable, but
    the referring workspace cannot authorize pruning through that link.
    A changed root interrupts setup, including after an image build.
    Releases already published at the original location may remain. *)

val error_message : error -> string

val refresh_operator_addons :
  home:string -> executable:string -> base_path:string -> (unit, string) result
(** CLI only. Use the account database's home and this process's executable.
    Refresh the operator's registered workspace after installing the built-in
    packages. An absent registration, another prefix and an inactive release
    are no-ops. An invalid active installation or failed refresh is reported
    for the registered workspace. *)

val report_line : report -> string
(** One line naming the package and what happened to it. *)

val not_requested_line : Lane_addon_carried.id -> string
(** One line naming a package [Skip_host_packages] left out and how it is
    written. *)

val unread_line : Lane_addon_config.issue -> string

val pruned_line : string -> string
(** One line naming a superseded carried package folder that was removed. *)
