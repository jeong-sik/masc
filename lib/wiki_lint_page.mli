(** The wiki lint, as the dashboard and the TUI read it.

    The route [GET /api/v1/wiki/lint] and the GraphQL field [Query.wikiLint]
    answer from {!read}, so the two cannot count or order the same wiki
    differently. {!Wiki_lint} holds the rules; this module reads the pages and
    the log, runs them, and adds the duplicate-title check. *)

type duplicate_title_candidate =
  { page_a : string
  ; title_a : string
  ; page_b : string
  ; title_b : string
  ; reason : string
  }

val detect_duplicate_titles :
  (string * string) list -> duplicate_title_candidate list
(** Pure duplicate and near-duplicate title detector over [(slug, title)] pairs.
    Detects exact case/whitespace-normalized title duplicates and high token
    Jaccard overlap via {!Wiki_rank.terms}. *)

val duplicate_candidate_to_json : duplicate_title_candidate -> Yojson.Safe.t

val graph_of_loaded : Wiki_pages.loaded_page list -> Wiki_graph.t
(** The link graph over every loaded page; a page that does not read is a node
    of its own kind. *)

val artifact_exists_in : base_path:string -> string -> (bool, string) result
(** Whether a published artifact exists. The error is the store's own message. *)

val finding_to_json : Wiki_lint.finding -> Yojson.Safe.t
(** One finding as the route writes it: [kind], [subject], then the fields of
    that kind. *)

type finding_view =
  { kind : Wiki_lint.kind
  ; subject : string
  ; page : string option
  ; file : string option
  ; line : int option
  ; target : string option
  ; form : string option
      (** The shape of an unsupported link, the kind of an invalid embed, or the
          scheme of an unsupported embed (absent when the scheme is blank). *)
  ; reason : string option
  ; log_revision : int option
  ; page_revision : int option
  ; missing_revision : int option
  }

val finding_view : Wiki_lint.finding -> finding_view
(** The fields of a finding that the TUI reads, flat: each is present for the
    kinds that carry it and absent for the others. *)

val orphans_of_findings : Wiki_lint.finding list -> string list
(** The pages of orphan findings, confirmed or not, in finding order. *)

type stored =
  { pages : Wiki_pages.loaded_page list
  ; log : Wiki_log.t
  }

val load_stored : base_path:string -> (stored, string) result
(** Reads the log, then every page. [Error] is the store's own message when
    either does not read. *)

type analysis =
  { loaded : Wiki_pages.loaded_page list
  ; graph : Wiki_graph.t
  ; log : Wiki_log.t
  ; all_findings : Wiki_lint.finding list  (** {!Wiki_lint.run}'s output, whole wiki. *)
  }

val lint_stored : base_path:string -> stored -> analysis
(** Lints the whole wiki. *)

val analyse : base_path:string -> (analysis, string) result
(** {!load_stored}, then {!lint_stored}: what {!read} and
    {!Wiki_index_page.read} start with. {!Wiki_detail_page.read} calls the two
    steps itself, so a page that is not there costs no lint. *)

val duplicate_titles_for_analysis :
  base_path:string -> analysis -> duplicate_title_candidate list
(** {!detect_duplicate_titles} over the readable pages of [analysis], reusing
    the cached result when [analysis] came from the cached {!lint_stored}
    snapshot for [base_path]. *)

type t =
  { pages_total : int
  ; pages_unreadable : int
  ; log_hole_suppressed : bool
  ; log_unknown_action : int
  ; log_unreadable_line : int
  ; counts : (Wiki_lint.kind * int) list
        (** {!Wiki_lint.counts}: one row per kind, zero included. *)
  ; duplicate_title_candidates : duplicate_title_candidate list
  ; findings : Wiki_lint.finding list
  }

type error =
  | Invalid_page of string  (** [page] is not a page name; the text says why. *)
  | Unavailable of string  (** The log or the page directory does not read. *)

val read : ?page:string -> base_path:string -> unit -> (t, error) result
(** Lints the whole wiki, or only the findings and duplicate candidates that
    name [page]. The log is read before the pages, as {!Tool_wiki} does. *)

val to_json : t -> Yojson.Safe.t
(** The body of [GET /api/v1/wiki/lint]. *)
