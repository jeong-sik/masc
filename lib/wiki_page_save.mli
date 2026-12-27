(** Single CAS write path shared by the HTTP and GraphQL Wiki adapters. *)

type validation_kind =
  | Invalid_param
  | Validation_failed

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
  slug : string;
  revision : int;
  sha256 : Agent_core_sha256.t;
  frontmatter : Wiki_page.frontmatter;
  updated : Wiki_page.Line.t;
  media_refs : Agent_core_sha256.t list;
  missing_media_refs : Agent_core_sha256.t list;
  warnings : string list;
}

type conflict = {
  message : string;
  current_sha256 : Agent_core_sha256.t option;
  current_revision : int option;
}

type outcome =
  | Saved of saved
  | Conflict_cas of conflict
  | Validation_failed of {
      kind : validation_kind;
      field : string option;
      message : string;
    }
  | Unavailable of string

val save :
  ?now:float ->
  config:Workspace.config ->
  actor:string ->
  slug:string ->
  request ->
  outcome
(** Validates and writes one page under the durable Wiki lock. Success includes
    the committed revision and warnings; conflict includes the current CAS
    values when an existing page supplied them. *)
