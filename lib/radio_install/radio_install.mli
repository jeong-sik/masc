(** Provision a station through the Patchbay companion in its own package.
    Preview and publication use the same source, installation and policy. *)

module Programs = Radio_install_programs
module Link = Radio_install_link
module Publish = Radio_install_publish
module Retention = Radio_install_retention

val main : Eio_unix.Stdenv.base -> string list -> int
(** [--publication DIR] reads the package record for the operator's card
    without a checkout. [--checkout REPO] selects a publication command.
    Neither command launches a station. *)
