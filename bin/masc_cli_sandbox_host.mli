(** What this computer can run a sandbox with, and the installers that need
    root. None of them reads a workspace. *)

val catalog_cmd : int Cmdliner.Cmd.t
(** [masc sandbox-catalog] ({!Masc.Sandbox_readiness.inspect}). *)

val install_apple_verified_cmd : int Cmdliner.Cmd.t
(** The root half of the Apple Container installation
    ({!Masc.Apple_container_install.install_privileged}). *)

val install_docker_verified_cmd : int Cmdliner.Cmd.t
(** The root half of the Docker Desktop installation
    ({!Masc.Docker_desktop_install.install_privileged}). *)
