(** Saves a change of models and accounts, and says which steps in use it would leave with nothing to call. *)

open Runtime_instance

type models_edit =
  { receipt : Runtime_config_projection.config_commit_receipt
  ; undo : Runtime_models_edit.change list option
    (** The changes that take this one back, and that a save right after it
        accepts. [None] when there are none: the file lost a setting no change
        can write, or a step this server refuses to write. *)
  ; comments_lost : bool
    (** A comment inside what was rewritten is gone, and [undo] does not bring
        it back. *)
  ; unapplied : string list
    (** What the file says and the running exact-output registry does not
        follow, in words. *)
  ; before : Runtime_schema.config
  ; after : Runtime_schema.config  (** The settings as the file now says them. *)
  }

type models_edit_error =
  | Models_refused of Runtime_models_edit.refusal list
      (** Nothing was written. Each refusal names the place at fault. *)
  | Models_source_conflict of Runtime_config_projection.config_observation
      (** The file is no longer the revision the changes were made on. *)
  | Models_edit_failed of string

val edit_models :
  ?replace_file:(string -> string -> (unit, Fs_compat.atomic_replace_failure) result) ->
  ?runtime_config_path:string ->
  expected_source_revision:Runtime_config_projection.config_source_revision ->
  Runtime_models_edit.change list ->
  (models_edit, models_edit_error) result
(** Make every change or none, and commit the text as {!Runtime_config_commit.save_config_text}
    does. Read, comparison and commit share the config write lock. No change
    at all loads the file as it is now, so an edit made by hand takes effect.
    [replace_file] is as in {!Runtime_config_commit.commit_config_text_locked}. A caller learns from
    it whether the file was replaced, also when this raises. *)

val connect_accounts :
  ?runtime_config_path:string ->
  expected_source_revision:Runtime_config_projection.config_source_revision ->
  (Runtime_schema.config ->
  (Runtime_models_edit.connection, Runtime_models_edit.refusal list) result)
  list ->
  Runtime_models_edit.change list ->
  (models_edit * Runtime_schema.provider list, models_edit_error) result
(** {!edit_models} with accounts the file does not have, which it connects
    before the changes and answers with. Each is made from the settings read
    under the lock, so its name is free there. *)

type asked_step =
  { account : string  (** The account the step calls first. *)
  ; runtime : t  (** Of that call alone, to ask it once. *)
  ; in_use : t list
    (** The loaded runtimes by which the orders, the jobs and the media seats
        of the file call the account for the same step. An order with a window
        of its own calls it by another id than the step alone has, and keeps
        its own mark of what the account last did. Only the captured revision,
        provider, account selection, quota scope and dispatch target qualify. *)
  }

type unasked_step =
  | Cannot_be_asked of Runtime_models_edit.refusal list
  | Account_unread of
      { account : string
      ; why : Runtime_account_fault.unread
      }  (** Nothing can call the account. *)

type check_plan

val plan_checks : content:string -> Runtime_schema.config -> check_plan
(** Capture one catalogue before any step yields. A different loaded file
    may not inherit the success of a check. The question itself still uses
    the supplied file, even when it is not running. *)

val checked_revision : check_plan -> Runtime_config_projection.config_source_revision

val runtime_of_step :
  check_plan ->
  Runtime_schema.order_step ->
  (asked_step, unasked_step) result
(** What it takes to ask a step. The file, [content] and what the loader reads
    of it, need not hold the step. Nothing is written or published. *)

val note_answered : started_at:float -> asked_step -> unit
(** Record the answering account's usage once, and release the marks of the
    corresponding candidates of the captured catalogue. *)
