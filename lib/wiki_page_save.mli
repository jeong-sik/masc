(** The CAS write of one Wiki page, behind [Mutation.saveWikiPage]. *)

type request = {
  expected_sha256 : Agent_core_sha256.t option;
  expected_revision : int option;
  title : string option;
  summary : string option;
  source : Wiki_page.wiki_source option;
  tags : string list option;
  body : string;
  note : string option;
}

type action =
  | Created
  | Updated

type saved = {
  action : action;
  revision : int;
  sha256 : Agent_core_sha256.t;
      (** Of the text this save wrote. The page may have changed again by the
          time anybody reads it. *)
  warnings : string list;
      (** What went wrong beside the page, which is written: its log line, the
          index, or media it names that the workspace does not have. *)
}

type conflict =
  | Other_page
      (** The page there is not the version the save is to replace, or the save
          names no version. *)
  | No_page  (** The page the save is to replace is no longer there. *)

type outcome =
  | Saved of saved
  | Conflict_cas of conflict
  | Validation_failed of string
  | Unavailable of string

val save :
  ?now:float ->
  config:Workspace.config ->
  actor:string ->
  slug:string ->
  request ->
  outcome
(** Validates and writes one page under the durable Wiki lock. *)
