(** Persist an override before notifying the existing owner.
    Candle appraisal prompt changes retry rejected payout obligations; the
    workspace curator's search and assignment prompts refresh the same owner.
    Failed writes that leave
    the effective contract unchanged notify neither worker.
    Notifications only queue work; they do not run a provider.

    The curator belongs to the server, so its callers give [refresh_curator]. *)
type error = Validation of string | Persistence of string

type outcome =
  | Written of { curator_refresh : Workspace_memory_refresh.t option }
      (** [None] for a prompt the curator does not read. *)
  | Moved
      (** What the caller read is no longer so. Nothing was written. *)

val write :
  refresh_curator:(base_path:string -> Workspace_memory_refresh.t) ->
  base_path:string ->
  revision:string ->
  string ->
  string option ->
  (outcome, error) result
(** {!Prompt_registry.write_override}: what an operator saves for one key, or
    [None] to drop what is saved, over the texts they read. *)

val set_if_current :
  refresh_curator:(base_path:string -> Workspace_memory_refresh.t) ->
  base_path:string ->
  expected:string option ->
  string ->
  string ->
  (outcome, error) result
(** A value for one key from an import, when the text the file holds for it is
    still [expected], [None] being none. *)
