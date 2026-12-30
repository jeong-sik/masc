(** What masc asks of the ONLYOFFICE server. *)

val saved_file : Uri.t -> (string, string) result
(** The bytes of a workbook the editor saved. *)

val workbook_of_trial : string -> Agent_core_sha256.t option
(** The workbook of a trial that runs now, by the trial's name. *)

val trial_timeout_sec : float
(** How long a trial waits for the editor. *)

type trial_error =
  | Not_saved of string  (** The editor did not save the workbook. *)
  | Not_compared of Document_renderer.export_error

val losses :
  ?runner:Document_renderer.runner
  -> secret:Office_editor.Secret.t
  -> editor:Public_base_url.t
  -> masc:Public_base_url.t
  -> base_path:string
  -> document:Agent_core_sha256.t
  -> before:string
  -> unit
  -> (Document_renderer.workbook_losses, trial_error) result
(** What the workbook [document], whose bytes are [before], loses when the editor
    saves it with nothing changed ({!Office_editor.Trial}). *)
