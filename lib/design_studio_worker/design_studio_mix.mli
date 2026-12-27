(** Deterministic mixing of two drawn drafts' foundations using the Rocq-verified
    {!Design_lines_laws} algebra ({!Design_lines_laws.take},
    {!Design_lines_laws.amend}, {!Design_lines_laws.order}).

    Both parent drafts are strictly pinned by [(design, draft, render)] where
    [render] identifies the exact drawn result stored by {!Design_studio_drawings}.
    If either parent has no drawing or has been redrawn since pinning, every
    operation fails closed without mutating records. *)

module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Foundation = Design_studio_foundation
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol

type role =
  | Base
  | Donor

type parent_pin = {
  design : string;
  draft : int;
  render : string;
}

type origin =
  | Base_line
  | Taken
  | Amended

type token_line = {
  name : string;
  facet : Foundation.facet option;
  value : string;
  dark : string option;
  because : string option;
  deps : string list;
  written : string;
  origin : origin;
  post_take_value : string;
  post_take_dark : string option;
}

type promise_line = {
  key : string;
  facet : Foundation.facet option;
  text : string;
  because : string option;
  deps : string list;
}

type foundation_view = {
  design : string;
  draft : int;
  render : string;
  name : string;
  about : string option;
  lines : token_line list;
  promises : promise_line list;
  order : string list;
}

type mix_request = {
  base : parent_pin;
  donor : parent_pin option;
  facets : Foundation.facet list;
  amend : (string * string) list;
  note : string;
}

type preview = {
  design : string;
  base : parent_pin;
  donor : parent_pin option;
  facets : Foundation.facet list;
  foundation : Foundation.t;
  lines : token_line list;
  promises : promise_line list;
  order : string list;
  pulled_deps : string list;
  changed_names : string list;
  stayed_names : string list;
  took : (Foundation.facet * string) list;
}

type draw_state =
  | Drawn
  | Drawing
  | Not_drawn

type applied = {
  draft : int;
  from : int;
  took : (Foundation.facet * string) list;
  state : draw_state;
  changed_names : string list;
  order : string list;
}

type error =
  | Missing_design of string
  | Missing_draft of { design : string; draft : int }
  | Parent_not_drawn of { role : role; design : string; draft : int }
  | Render_mismatch of {
      role : role;
      design : string;
      draft : int;
      expected : string;
      actual : string;
    }
  | Missing_donor_for_facets
  | No_foundation of { role : role; design : string; draft : int }
  | Unknown_token of string
  | Invalid_amend of { name : string; why : string }
  | Flawed_foundation of Foundation.flaw
  | No_changes
  | Storage of string

val render_id_of_drawn : Protocol.drawn -> string option
(** Canonical render identifier derived from all rendered frame pictures
    ([frame:picture_sha], sorted by frame). [None] when no frame picture exists. *)

val current_render : Kit.t -> Designs.t -> Drafts.t -> string option
(** Current render identifier for a draft if it is currently drawn. *)

val read_foundation : Kit.t -> parent_pin -> (foundation_view, error) result
(** Reads a pinned draft's structured foundation lines and [keep] promises after
    verifying its exact drawn render identity. Pure read; mutates nothing. *)

val preview_mix : Kit.t -> mix_request -> (preview, error) result
(** Computes the deterministic result of [take] followed by ordered [amend] and
    topological [order] after verifying both pinned parent renders. Pure read;
    mutates nothing in SQLite or kept bytes. *)

val apply_mix : Kit.t -> mix_request -> (applied, error) result
(** Verifies pinned parent renders, runs the same deterministic [take] + [amend]
    + [order], persists a brand-new immutable draft leaving both parent drafts
    unmodified, and initiates drawing via {!Design_studio_drawings}. *)

val draw_state_text : draw_state -> string
val origin_text : origin -> string

val foundation_view_to_json : foundation_view -> Yojson.Safe.t
val preview_to_json : preview -> Yojson.Safe.t
val applied_to_json : applied -> Yojson.Safe.t

val error_message : error -> string
