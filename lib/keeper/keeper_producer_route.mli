(** Keeper_producer_route — whether a completion verdict about a Task has a
    Keeper queue to go to.

    A Task's assignee is a free-form agent name. It is a Keeper when a live
    registry entry carries it, or when a Keeper meta file sits at its
    canonical path; an MCP client that claimed and submitted the Task (for
    example [codex-mcp-client]) has neither, and no queue under that name will
    ever be read.

    Both verdict deliveries resolve the assignee here:
    {!Completion_authority_wakeup} for a rejection and
    {!Keeper_task_outcome_wake} for an approval. A cancellation asks it about
    the Task's author and the canceller ({!Keeper_task_cancellation_wake}). *)

type t =
  | Keeper of string
      (** The Keeper's name: the live registry entry's, or the assignee's
          own when only its meta file exists (a stopped Keeper). *)
  | No_keeper
      (** No live registry entry, and either the producer cannot name a
          Keeper or its metadata is absent. *)

type failure =
  | Undecodable_record of
      { keeper_name : string
      ; detail : string
      }
      (** A record is there under this exact name, and this binary does not
          decode it: an earlier schema wrote it, or it is damaged. The name is
          still a Keeper's, which reads its queue once it starts again. *)
  | Unresolved of { detail : string }
      (** The record could not be read or names another Keeper, or the spelling
          is padded. Whether the name is a Keeper's is not known. *)

val failure_to_string : failure -> string

val resolve :
  config:Workspace_utils_backend_setup.config -> string -> (t, failure) result
(** A registered Keeper in this workspace wins. Only an exact Keeper name
    authorize delivery. A padded legacy spelling gives [Error] if the
    trimmed destination exists or is unreadable. It never grants a route.
    A file with unreadable contents, an unexpected file type or a
    different name also gives [Error]. The read never creates
    directories or repairs metadata, including during a locked recheck. *)
