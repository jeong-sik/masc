(** Wiki wire codecs: index, page, log, search, lint, and the page write. *)

val wiki_index_path : string

val wiki_page_path : page:string -> string
val wiki_log_path : limit:int -> string
val wiki_search_path : query:string -> limit:int -> string
val wiki_lint_path : string

(** {1 Pages and their answers} *)

type wiki_source =
  | Source_direct_experience
  | Source_research
  | Source_experiment
  | Source_observation

type wiki_frontmatter = {
  title : string;
  summary : string;
  source : wiki_source;
  author : string;
  created : string;
  updated : string;
  revision : int;
  tags : string list;
}

(** The link shapes the wiki does not follow, one per server
    [unsupported:<shape>] kind. *)
type wiki_unsupported_link =
  | Unsupported_anchor
  | Unsupported_scheme
  | Unsupported_path
  | Unsupported_not_markdown
  | Unsupported_wikilink

(** Where a page link points, one case per server [kind]. An unsupported link
    keeps only its shape: the server's target for it is the link's [raw]
    text, which is blank for [[x]()] and [[x](<>)]. *)
type wiki_link_target =
  | Link_page of { slug : string; exists : bool }
  | Link_own_file of string
  | Link_external of string
  | Link_invalid_name of string
  | Link_unsupported of wiki_unsupported_link

type wiki_outgoing_link = {
  text : string;
  target : wiki_link_target;
  raw : string;
  line : int;
}

type wiki_media =
  | Media_ready of { path : string }
  | Media_missing
  | Media_unavailable

type wiki_embed_target =
  | Embed_media of { sha256 : string; media : wiki_media }
      (** [exists] is [None] when the server could not read the attachment
          metadata. *)
  | Embed_wiki of { slug : string; exists : bool }
  | Embed_artifact of { id : string; exists : bool option }
      (** [exists] is [None] when the server could not read the artifact
          store. *)
  | Embed_invalid  (** A known scheme with a target that does not parse. *)
  | Embed_unsupported  (** A scheme the wiki does not know. *)

type wiki_embed_syntax =
  | Embed_obsidian  (** [![[scheme:target|label]]] *)
  | Embed_markdown_media  (** [![label](/api/v1/media/<sha256>)] *)

type wiki_embed = {
  target : wiki_embed_target;
  label : string option;
  syntax : wiki_embed_syntax;
  raw : string;
      (** What the server found outside code: the whole embed as written for
          [Embed_obsidian], only the URL for [Embed_markdown_media]. *)
}

type wiki_lint_kind =
  | Broken_link
  | Unsupported_link
  | Broken_media_embed
  | Broken_wiki_embed
  | Broken_artifact_embed
  | Invalid_embed
  | Unsupported_embed
  | Orphan_page
  | Orphan_unconfirmed
  | Missing_sources
  | Hearsay_only
  | Unreadable_page
  | Revision_log_gap
  | Revision_log_hole

val wiki_lint_kind_is_informational : wiki_lint_kind -> bool
(** [true] for diagnostics reported without a confirmed defect: links the lint
    does not follow and pages whose orphan status is not confirmed. *)

type wiki_lint_finding = {
  kind : wiki_lint_kind;
  subject : string;
  page : string option;
  file : string option;
  line : int option;
  target : string option;
  form : string option;
  reason : string option;
  log_revision : int option;
  page_revision : int option;
  missing_revision : int option;
}

type wiki_duplicate_candidate = {
  page_a : string;
  title_a : string;
  page_b : string;
  title_b : string;
  reason : string;
}

type wiki_page_summary = {
  slug : string;
  file : string;
  title : string;
  summary : string;
  source : wiki_source;
  author : string;
  created : string;
  updated : string;
  revision : int;
  tags : string list;
  backlink_count : int;
  outgoing_link_count : int;
  sources_count : int;
  hearsay_count : int;
  sha256 : string;
}

type wiki_lint_counts = {
  broken_link : int;
  unsupported_link : int;
  broken_media_embed : int;
  broken_wiki_embed : int;
  broken_artifact_embed : int;
  invalid_embed : int;
  unsupported_embed : int;
  orphan : int;
  orphan_unconfirmed : int;
  missing_sources : int;
  hearsay_only : int;
  unreadable_page : int;
  revision_log_gap : int;
  revision_log_hole : int;
  duplicate_title_candidates : int;
}

(** The header's lint numbers. [broken] is what a reader cannot follow: a
    link or an embed to nothing, and a page that does not read. [other] is
    every other confirmed finding. [informational] counts links the lint does
    not follow and unconfirmed orphans; duplicate-title candidates stay in
    [duplicates] and are informational in the header decision. *)
type wiki_lint_tally = {
  duplicates : int;
  orphans : int;
  broken : int;
  other : int;
  informational : int;
}

val wiki_lint_tally : wiki_lint_counts -> wiki_lint_tally

type wiki_index_lint = {
  counts : wiki_lint_counts;
  orphans : string list;
  duplicate_title_candidates : wiki_duplicate_candidate list;
}

type wiki_index = {
  pages_total : int;
  pages : wiki_page_summary list;
  lint : wiki_index_lint;
}

type wiki_page_detail = {
  page : string;
  slug : string;
  file : string;
  frontmatter : wiki_frontmatter;
  sha256 : string;
  body_markdown : string;
  outgoing_links : wiki_outgoing_link list;
  embeds : wiki_embed list;
  backlinks : string list;
  lint_findings : wiki_lint_finding list;
}

type wiki_log_entry = {
  idx : int;
  written_at_unix : float;
  action : string;
  revision : int;
  page : string;
  author : string option;
  note : string option;
}

type wiki_log_response = {
  total_lines : int;
  entries : wiki_log_entry list;
  unknown_action : int;
  unreadable_line : int;
  limit : int;
}

type wiki_search_snippet = {
  line : int;
  text : string;
}

type wiki_search_tier =
  | Tier_whole_query
  | Tier_every_term

type wiki_search_result = {
  slug : string;
  title : string;
  summary : string;
  source : wiki_source;
  updated : string;
  revision : int;
  tags : string list;
  score : float;
  match_tier : wiki_search_tier;
  snippets : wiki_search_snippet list;
}

type wiki_search_response = {
  query : string;
  limit : int;
  results : wiki_search_result list;
}

type wiki_lint_report = {
  pages_total : int;
  pages_unreadable : int;
  findings : wiki_lint_finding list;
  counts : wiki_lint_counts;
  duplicate_title_candidates : wiki_duplicate_candidate list;
  log_hole_suppressed : bool;
  log_unknown_action : int;
  log_unreadable_line : int;
}

type wiki_version = {
  revision : int;
  sha256 : string;
}

type wiki_save = {
  slug : string;
  replaces : wiki_version option;
      (** The page as it was read; [None] for a new page. *)
  title : string;
  summary : string;
  source : wiki_source;
  tags : string list;
  body : string;
  note : string;
}

val decode_wiki_index : Yojson.Safe.t -> (wiki_index, string) result

val decode_wiki_page : Yojson.Safe.t -> (wiki_page_detail option, string) result
(** [None] when no page has the slug. *)

val decode_wiki_log : Yojson.Safe.t -> (wiki_log_response, string) result
val decode_wiki_search : Yojson.Safe.t -> (wiki_search_response, string) result
val decode_wiki_lint : Yojson.Safe.t -> (wiki_lint_report, string) result

(** {1 Saving a page} *)

val wiki_save_body : wiki_save -> Yojson.Safe.t
(** What [POST /graphql] takes to save the page. *)

type wiki_save_action =
  | Wiki_page_created
  | Wiki_page_updated

type wiki_saved = {
  action : wiki_save_action;
  revision : int;
  warnings : string list;
      (** Journal or index writes that failed after the page was saved. *)
  page : wiki_page_detail option;
      (** The page as saved; [None] when the server could not read it back. *)
}

type wiki_save_outcome =
  | Wiki_saved of wiki_saved
  | Wiki_moved of wiki_page_detail option
      (** Nothing was saved: the page is not the one the save names. The page
          as it is now, or [None] when it is gone. *)
  | Wiki_refused of string
      (** Nothing was saved, and the server says why. *)

val decode_wiki_save : Yojson.Safe.t -> (wiki_save_outcome, string) result
