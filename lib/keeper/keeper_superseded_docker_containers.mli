(** Removes the persistent Docker containers that their Keeper's settings no
    longer name.

    A container keeps the network, image, limits and mounts it was created
    with, and its name says which. After a setting changes, the next turn uses
    another container. Without this the old one stayed until the Keeper was
    shut down, and what ran in it kept, for one, the internet access that the
    settings had closed. *)

type failure =
  { container_name : string
  ; detail : string
  }

type report =
  { removed : string list  (** Names of the containers removed. *)
  ; in_use : string list
      (** Superseded, and still used by a turn or by a command that runs on
          after its turn. *)
  ; failures : failure list
      (** Not removed, or it is not known whether the settings still name it. *)
  }

val sweep : config:Workspace.config -> timeout_sec:float -> (report, string) result
(** One pass over the persistent containers of this workspace. What it reads
    is the daemon's list and the settings, so a container that an earlier
    pass or an earlier server left is found again. Left alone: a container
    that the settings name, one that is in use, and one whose Keeper this
    workspace does not have. [Error] when the containers or the Keepers cannot
    be listed. [timeout_sec] bounds each Docker command. *)
