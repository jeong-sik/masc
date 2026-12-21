(** [masc carried-addon-setup]: write the Lane Add-on packages this masc
    carries into the workspace and build the images of those that run in a
    container ({!Masc.Carried_addon_setup}).

    With [declared] it installs only the packages the workspace's Lane
    declarations name with [package]. With [host_packages] it also writes the
    packages that run on the host; an install passes it only when it put
    their workers beside this masc. It prints one line per package, one per
    package it left out, and one per declaration it could not read. The installed
    personal CLI also calls the optional operator setup for its registered
    workspace. The exit code is [0] when all requested work succeeds,
    {!failed_package_exit} when one or more is
    not, and {!refused_exit} when nothing was tried. *)

val failed_package_exit : int
val refused_exit : int

val run : base_path:string -> declared:bool -> host_packages:bool -> int
