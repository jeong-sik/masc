module Address = Design_studio_address
module Decides = Design_studio_decides
module Foundation = Design_studio_foundation
module Lift = Design_studio_lift
module Protocol = Design_studio_protocol

type at_draft = { design : string; which : Address.which }
type given_foundation = Written of string | Worn of at_draft
type a_file = Stored of string | In_folder of string
type picture_file = { called : string; file : a_file }
type font_file = { family : string; file : a_file; weight : string option; italic : bool }

type draw = {
  design : string;
  project : string option;
  page : string option;
  brief : string option;
  foundation : given_foundation option;
  parts : (string * string) list option;
  pictures : picture_file list option;
  fonts : font_file list option;
  frames : string list option;
  lang : string option;
  from : int option;
  note : string;
  see : string list option;
}

type edit = {
  draft : at_draft;
  page : Protocol.edit list;
  lines : string option;
  take : (Foundation.facet * at_draft) list;
  note : string;
  see : string list;
}

type what = Brief | Answers | Pins | Releases | Page | Foundation_text | Parts | Report | Outline | Losses | Flows
type piece = Text of what | Found of { what : what; find : string } | File of string
type read = { subject : Address.t option; piece : piece option; from : int option }
type look = { subjects : Address.t list; frame : string option; at : Address.place option; scale : int; how : Protocol.how }

type show =
  | Ask of { design : string; drafts : int list; question : string; decides : Decides.t; because : string option }
  | Take_back of { design : string; round : int; because : string }

type release = { draft : at_draft; note : string }

type given = Written_here of string | A_file of a_file

type import = {
  design : string;
  project : string option;
  source : Lift.source;
  given : given;
  brief : string option;
  frames : string list option;
  lang : string option;
  note : string;
  see : string list option;
}

type remark = { draft : at_draft; mark : string; frame : string option; say : string }

type asked =
  | Draw of draw * (string * Yojson.Safe.t) list
  | Edit of edit * (string * Yojson.Safe.t) list
  | Read of read
  | Read_project of { project : string; from : int option }
  | Save_flow of Design_studio_flows.save
  | Look of look
  | Show of show
  | Release of release
  | Import of import * (string * Yojson.Safe.t) list
  | Colours of { design : string; picture : a_file }
  | Invite of { design : string; keeper : string }
  | Put_into of { project : string option; designs : string list }
  | Remark of remark

(* -- Calls that an answer names. -- *)

let draw_name = "design_draw"
let edit_name = "design_edit"
let read_name = "design_read"
let flow_name = "design_flow"
let look_name = "design_look"
let show_name = "design_show"
let release_name = "design_release"
let import_name = "design_import"
let invite_name = "design_invite"
let pin_name = "design_pin"
let project_name = "design_project"

let what_text = function
  | Brief -> "brief"
  | Answers -> "answers"
  | Pins -> "pins"
  | Flows -> "flows"
  | Releases -> "releases"
  | Page -> "page"
  | Foundation_text -> "foundation"
  | Parts -> "parts"
  | Report -> "report"
  | Outline -> "outline"
  | Losses -> "losses"

let optional key value to_json = Option.to_list (Option.map (fun value -> key, to_json value) value)
let read_from from = optional "from" from (fun from -> `Int from)

let to_read ?what ?find ?file ?from address =
  Design_studio_reply.call read_name (
    ("of", `String address)
    :: optional "what" what (fun what -> `String (what_text what))
    @ optional "find" find (fun find -> `String find)
    @ optional "file" file (fun file -> `String file)
    @ read_from from)

let to_read_on ?what ~from () =
  Design_studio_reply.call read_name (optional "what" what (fun what -> `String (what_text what)) @ read_from (Some from))

let to_read_project ?from project =
  Design_studio_reply.call read_name (("project", `String project) :: read_from from)

let to_look ?frame addresses =
  Design_studio_reply.call look_name (
    ("of", `List (List.map (fun address -> `String address) addresses))
    :: Option.to_list (Option.map (fun frame -> "frame", `String frame) frame))
