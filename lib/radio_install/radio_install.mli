(** Provision a station through the Patchbay companion in its own package.
    Preview and publication use the same source, installation and policy. *)

module Programs = Radio_install_programs
module Link = Radio_install_link
module Publish = Radio_install_publish
module Retention = Radio_install_retention

val main : Eio_unix.Stdenv.base -> string list -> int
(** Arguments start at [--checkout], after the [radio-install] selector.
    Runs one command in this process, without launching a station. *)
