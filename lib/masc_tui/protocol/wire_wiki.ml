open Result.Syntax
open Json_decode_fields

let wiki_index_path = Wiki_index_graphql_query.get_path

let wiki_page_path ~page = Wiki_page_graphql_query.get_path ~slug:page

let wiki_log_path ~limit =
  Wiki_log_graphql_query.get_path ~limit:(max 1 limit)

let wiki_search_path ~query ~limit =
  Wiki_search_graphql_query.get_path ~limit:(max 1 limit) ~query

let wiki_lint_path = Wiki_lint_graphql_query.get_path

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

type wiki_unsupported_link =
  | Unsupported_anchor
  | Unsupported_scheme
  | Unsupported_path
  | Unsupported_not_markdown
  | Unsupported_wikilink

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
  | Embed_wiki of { slug : string; exists : bool }
  | Embed_artifact of { id : string; exists : bool option }
  | Embed_invalid
  | Embed_unsupported

type wiki_embed_syntax =
  | Embed_obsidian
  | Embed_markdown_media

type wiki_embed = {
  target : wiki_embed_target;
  label : string option;
  syntax : wiki_embed_syntax;
  raw : string;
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

let wiki_lint_kind_is_informational = function
  | Unsupported_link | Orphan_unconfirmed -> true
  | Broken_link
  | Broken_media_embed
  | Broken_wiki_embed
  | Broken_artifact_embed
  | Invalid_embed
  | Unsupported_embed
  | Orphan_page
  | Missing_sources
  | Hearsay_only
  | Unreadable_page
  | Revision_log_gap
  | Revision_log_hole -> false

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

type wiki_lint_tally = {
  duplicates : int;
  orphans : int;
  broken : int;
  other : int;
  informational : int;
}

(* Warning 9 is on here: a count added to the record and left out of this
   pattern stops the build until it goes in one of the five. *)
let[@warning "+9"] wiki_lint_tally
    {
      broken_link;
      unsupported_link;
      broken_media_embed;
      broken_wiki_embed;
      broken_artifact_embed;
      invalid_embed;
      unsupported_embed;
      orphan;
      orphan_unconfirmed;
      missing_sources;
      hearsay_only;
      unreadable_page;
      revision_log_gap;
      revision_log_hole;
      duplicate_title_candidates;
    } =
  {
    duplicates = duplicate_title_candidates;
    orphans = orphan;
    broken =
      broken_link + broken_media_embed + broken_wiki_embed
      + broken_artifact_embed + unreadable_page;
    other =
      invalid_embed + unsupported_embed + missing_sources + hearsay_only
      + revision_log_gap + revision_log_hole;
    informational = unsupported_link + orphan_unconfirmed;
  }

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
  title : string;
  summary : string;
  source : wiki_source;
  tags : string list;
  body : string;
  note : string;
}

let decode_wiki_log_entry (row : Wiki_log_graphql_t.entry) =
  let nonblank field value =
    if String.equal (String.trim value) "" then
      Error (Printf.sprintf "wikiLog.entries[].%s must not be blank" field)
    else Ok value
  in
  let nonnegative field value =
    if value < 0 then
      Error (Printf.sprintf "wikiLog.entries[].%s must not be negative" field)
    else Ok value
  in
  let* idx = nonnegative "idx" row.idx in
  let* written_at_unix =
    if Float.is_finite row.written_at then Ok row.written_at
    else Error "wikiLog.entries[].writtenAt must be finite"
  in
  let* action = nonblank "action" row.action in
  let* revision = nonnegative "revision" row.revision in
  let* page = nonblank "page" row.page in
  let present = function
    | Some v when not (String.equal (String.trim v) "") -> Some v
    | Some _ | None -> None
  in
  Ok
    {
      idx;
      written_at_unix;
      action;
      revision;
      page;
      author = present row.author;
      note = present row.note;
    }

let decode_wiki_log json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Wiki_log_graphql_t.query_root) =
    try
      Ok (Wiki_log_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("wikiLog GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("wikiLog GraphQL JSON error: " ^ msg)
  in
  let log = root.Wiki_log_graphql_t.wiki_log in
  let count field value =
    if value < 0 then
      Error (Printf.sprintf "wikiLog.%s must not be negative" field)
    else Ok value
  in
  let* total_lines = count "totalLines" log.total_lines in
  let* unknown_action = count "unknownAction" log.unknown_action in
  let* unreadable_line = count "unreadableLine" log.unreadable_line in
  let* limit = count "limit" log.limit in
  let* entries = decode_list "wikiLog.entries" decode_wiki_log_entry log.entries in
  Ok { total_lines; entries; unknown_action; unreadable_line; limit }

let decode_wiki_search_hit (row : Wiki_search_graphql_t.hit) =
  let page = row.page in
  let nonblank field value =
    let trimmed = String.trim value in
    if String.equal trimmed "" then
      Error (Printf.sprintf "wikiSearch.results[].page.%s must not be blank" field)
    else Ok trimmed
  in
  let* slug = nonblank "slug" page.slug in
  let* title = nonblank "title" page.title in
  let source =
    match page.source with
    | Wiki_search_graphql_t.Source_direct_experience -> Source_direct_experience
    | Wiki_search_graphql_t.Source_research -> Source_research
    | Wiki_search_graphql_t.Source_experiment -> Source_experiment
    | Wiki_search_graphql_t.Source_observation -> Source_observation
  in
  let* updated = nonblank "updated" page.updated in
  let* revision =
    if page.revision < 0 then
      Error "wikiSearch.results[].page.revision must not be negative"
    else Ok page.revision
  in
  let* score =
    if Float.is_finite row.score then Ok row.score
    else Error "wikiSearch.results[].score must be finite"
  in
  let match_tier =
    match row.match_tier with
    | Wiki_search_graphql_t.Tier_whole_query -> Tier_whole_query
    | Wiki_search_graphql_t.Tier_every_term -> Tier_every_term
  in
  let* snippets =
    decode_list "snippets"
      (fun (s : Wiki_search_graphql_t.snippet) ->
        if s.line < 0 then
          Error "wikiSearch.results[].snippets[].line must not be negative"
        else Ok { line = s.line; text = s.text })
      row.snippets
  in
  Ok
    {
      slug;
      title;
      summary = page.summary;
      source;
      updated;
      revision;
      tags = page.tags;
      score;
      match_tier;
      snippets;
    }

let decode_wiki_search json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Wiki_search_graphql_t.query_root) =
    try
      Ok
        (Wiki_search_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("wikiSearch GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("wikiSearch GraphQL JSON error: " ^ msg)
  in
  let search = root.Wiki_search_graphql_t.wiki_search in
  let* query =
    match String.trim search.query with
    | "" -> Error "wikiSearch.query must not be blank"
    | trimmed -> Ok trimmed
  in
  let* limit =
    if search.limit < 0 then Error "wikiSearch.limit must not be negative"
    else Ok search.limit
  in
  let* results =
    decode_list "results" decode_wiki_search_hit search.results
  in
  Ok { query; limit; results }

let wiki_lint_kind_of_graphql = function
  | Wiki_lint_graphql_t.Kind_broken_link -> Broken_link
  | Wiki_lint_graphql_t.Kind_unsupported_link -> Unsupported_link
  | Wiki_lint_graphql_t.Kind_broken_media_embed -> Broken_media_embed
  | Wiki_lint_graphql_t.Kind_broken_wiki_embed -> Broken_wiki_embed
  | Wiki_lint_graphql_t.Kind_broken_artifact_embed -> Broken_artifact_embed
  | Wiki_lint_graphql_t.Kind_invalid_embed -> Invalid_embed
  | Wiki_lint_graphql_t.Kind_unsupported_embed -> Unsupported_embed
  | Wiki_lint_graphql_t.Kind_orphan -> Orphan_page
  | Wiki_lint_graphql_t.Kind_orphan_unconfirmed -> Orphan_unconfirmed
  | Wiki_lint_graphql_t.Kind_missing_sources -> Missing_sources
  | Wiki_lint_graphql_t.Kind_hearsay_only -> Hearsay_only
  | Wiki_lint_graphql_t.Kind_unreadable_page -> Unreadable_page
  | Wiki_lint_graphql_t.Kind_revision_log_gap -> Revision_log_gap
  | Wiki_lint_graphql_t.Kind_revision_log_hole -> Revision_log_hole

let zero_wiki_lint_counts =
  {
    broken_link = 0;
    unsupported_link = 0;
    broken_media_embed = 0;
    broken_wiki_embed = 0;
    broken_artifact_embed = 0;
    invalid_embed = 0;
    unsupported_embed = 0;
    orphan = 0;
    orphan_unconfirmed = 0;
    missing_sources = 0;
    hearsay_only = 0;
    unreadable_page = 0;
    revision_log_gap = 0;
    revision_log_hole = 0;
    duplicate_title_candidates = 0;
  }

let set_wiki_lint_count (counts : wiki_lint_counts)
    (kind : Wiki_lint_graphql_t.wiki_lint_kind) n =
  match kind with
  | Wiki_lint_graphql_t.Kind_broken_link -> { counts with broken_link = n }
  | Wiki_lint_graphql_t.Kind_unsupported_link ->
      { counts with unsupported_link = n }
  | Wiki_lint_graphql_t.Kind_broken_media_embed ->
      { counts with broken_media_embed = n }
  | Wiki_lint_graphql_t.Kind_broken_wiki_embed ->
      { counts with broken_wiki_embed = n }
  | Wiki_lint_graphql_t.Kind_broken_artifact_embed ->
      { counts with broken_artifact_embed = n }
  | Wiki_lint_graphql_t.Kind_invalid_embed -> { counts with invalid_embed = n }
  | Wiki_lint_graphql_t.Kind_unsupported_embed ->
      { counts with unsupported_embed = n }
  | Wiki_lint_graphql_t.Kind_orphan -> { counts with orphan = n }
  | Wiki_lint_graphql_t.Kind_orphan_unconfirmed ->
      { counts with orphan_unconfirmed = n }
  | Wiki_lint_graphql_t.Kind_missing_sources ->
      { counts with missing_sources = n }
  | Wiki_lint_graphql_t.Kind_hearsay_only -> { counts with hearsay_only = n }
  | Wiki_lint_graphql_t.Kind_unreadable_page ->
      { counts with unreadable_page = n }
  | Wiki_lint_graphql_t.Kind_revision_log_gap ->
      { counts with revision_log_gap = n }
  | Wiki_lint_graphql_t.Kind_revision_log_hole ->
      { counts with revision_log_hole = n }

(* The server lists every kind once, zero included; a kind the list leaves out
   counts 0. A repeated kind is two answers for one number, so it is refused
   rather than summed. *)
let decode_wiki_lint_count_list ~what ~duplicates
    (rows : Wiki_lint_graphql_t.count list) =
  let step acc (row : Wiki_lint_graphql_t.count) =
    let* counts, seen = acc in
    if row.count < 0 then Error (what ^ ".counts[].count must not be negative")
    else if List.mem row.kind seen then
      Error (what ^ ".counts must list each kind once")
    else Ok (set_wiki_lint_count counts row.kind row.count, row.kind :: seen)
  in
  let* counts, _ =
    List.fold_left step
      (Ok ({ zero_wiki_lint_counts with duplicate_title_candidates = duplicates }, []))
      rows
  in
  Ok counts

let decode_wiki_lint_finding_row ~rows (row : Wiki_lint_graphql_t.finding) =
  let blank_is_absent = function
    | None -> None
    | Some text ->
        let trimmed = String.trim text in
        if String.equal trimmed "" then None else Some trimmed
  in
  let* subject =
    match String.trim row.subject with
    | "" -> Error (rows ^ "[].subject must not be blank")
    | trimmed -> Ok trimmed
  in
  Ok
    {
      kind = wiki_lint_kind_of_graphql row.kind;
      subject;
      page = blank_is_absent row.page;
      file = blank_is_absent row.file;
      line = row.line;
      target = blank_is_absent row.target;
      form = blank_is_absent row.form;
      reason = blank_is_absent row.reason;
      log_revision = row.log_revision;
      page_revision = row.page_revision;
      missing_revision = row.missing_revision;
    }

let decode_wiki_lint_duplicate_row ~what (row : Wiki_lint_graphql_t.duplicate) =
  let nonblank field value =
    match String.trim value with
    | "" ->
        Error
          (Printf.sprintf
             "%s.duplicateTitleCandidates[].%s must not be blank" what field)
    | trimmed -> Ok trimmed
  in
  let* page_a = nonblank "pageA" row.page_a in
  let* page_b = nonblank "pageB" row.page_b in
  let* reason = nonblank "reason" row.reason in
  Ok { page_a; title_a = row.title_a; page_b; title_b = row.title_b; reason }

let decode_wiki_lint json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Wiki_lint_graphql_t.query_root) =
    try
      Ok
        (Wiki_lint_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("wikiLint GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("wikiLint GraphQL JSON error: " ^ msg)
  in
  let lint = root.Wiki_lint_graphql_t.wiki_lint in
  let nonnegative what n =
    if n < 0 then Error (Printf.sprintf "wikiLint.%s must not be negative" what)
    else Ok n
  in
  let* pages_total = nonnegative "pagesTotal" lint.pages_total in
  let* pages_unreadable = nonnegative "pagesUnreadable" lint.pages_unreadable in
  let* log_unknown_action =
    nonnegative "logUnknownAction" lint.log_unknown_action
  in
  let* log_unreadable_line =
    nonnegative "logUnreadableLine" lint.log_unreadable_line
  in
  let* duplicate_title_candidates =
    decode_list "duplicateTitleCandidates"
      (decode_wiki_lint_duplicate_row ~what:"wikiLint")
      lint.duplicate_title_candidates
  in
  let* counts =
    decode_wiki_lint_count_list ~what:"wikiLint"
      ~duplicates:(List.length duplicate_title_candidates)
      lint.counts
  in
  let* findings =
    decode_list "findings"
      (decode_wiki_lint_finding_row ~rows:"wikiLint.findings")
      lint.findings
  in
  Ok
    {
      pages_total;
      pages_unreadable;
      findings;
      counts;
      duplicate_title_candidates;
      log_hole_suppressed = lint.log_hole_suppressed;
      log_unknown_action;
      log_unreadable_line;
    }

let lint_kind_of_index_kind = function
  | Wiki_index_graphql_t.Kind_broken_link -> Wiki_lint_graphql_t.Kind_broken_link
  | Wiki_index_graphql_t.Kind_unsupported_link ->
      Wiki_lint_graphql_t.Kind_unsupported_link
  | Wiki_index_graphql_t.Kind_broken_media_embed ->
      Wiki_lint_graphql_t.Kind_broken_media_embed
  | Wiki_index_graphql_t.Kind_broken_wiki_embed ->
      Wiki_lint_graphql_t.Kind_broken_wiki_embed
  | Wiki_index_graphql_t.Kind_broken_artifact_embed ->
      Wiki_lint_graphql_t.Kind_broken_artifact_embed
  | Wiki_index_graphql_t.Kind_invalid_embed ->
      Wiki_lint_graphql_t.Kind_invalid_embed
  | Wiki_index_graphql_t.Kind_unsupported_embed ->
      Wiki_lint_graphql_t.Kind_unsupported_embed
  | Wiki_index_graphql_t.Kind_orphan -> Wiki_lint_graphql_t.Kind_orphan
  | Wiki_index_graphql_t.Kind_orphan_unconfirmed ->
      Wiki_lint_graphql_t.Kind_orphan_unconfirmed
  | Wiki_index_graphql_t.Kind_missing_sources ->
      Wiki_lint_graphql_t.Kind_missing_sources
  | Wiki_index_graphql_t.Kind_hearsay_only ->
      Wiki_lint_graphql_t.Kind_hearsay_only
  | Wiki_index_graphql_t.Kind_unreadable_page ->
      Wiki_lint_graphql_t.Kind_unreadable_page
  | Wiki_index_graphql_t.Kind_revision_log_gap ->
      Wiki_lint_graphql_t.Kind_revision_log_gap
  | Wiki_index_graphql_t.Kind_revision_log_hole ->
      Wiki_lint_graphql_t.Kind_revision_log_hole

(* The index read declares its own copy of the lint types (the generator reads
   one ATD file per read), so its rows go through the lint decoders above. *)
let decode_wiki_index_count_list ~duplicates
    (rows : Wiki_index_graphql_t.count list) =
  decode_wiki_lint_count_list ~what:"wikiIndex.lint" ~duplicates
    (List.map
       (fun (r : Wiki_index_graphql_t.count) ->
         {
           Wiki_lint_graphql_t.kind = lint_kind_of_index_kind r.kind;
           count = r.count;
         })
       rows)

let decode_wiki_index_duplicate_row (r : Wiki_index_graphql_t.duplicate) =
  decode_wiki_lint_duplicate_row ~what:"wikiIndex.lint"
    {
      Wiki_lint_graphql_t.page_a = r.page_a;
      title_a = r.title_a;
      page_b = r.page_b;
      title_b = r.title_b;
      reason = r.reason;
    }

let decode_wiki_index_page (row : Wiki_index_graphql_t.page) =
  let nonblank field value =
    match String.trim value with
    | "" ->
        Error (Printf.sprintf "wikiIndex.pages[].%s must not be blank" field)
    | trimmed -> Ok trimmed
  in
  let nonnegative field n =
    if n < 0 then
      Error (Printf.sprintf "wikiIndex.pages[].%s must not be negative" field)
    else Ok n
  in
  let* slug = nonblank "slug" row.slug in
  let* file = nonblank "file" row.file in
  let* title = nonblank "title" row.title in
  let source =
    match row.source with
    | Wiki_index_graphql_t.Source_direct_experience -> Source_direct_experience
    | Wiki_index_graphql_t.Source_research -> Source_research
    | Wiki_index_graphql_t.Source_experiment -> Source_experiment
    | Wiki_index_graphql_t.Source_observation -> Source_observation
  in
  let* author = nonblank "author" row.author in
  let* created = nonblank "created" row.created in
  let* updated = nonblank "updated" row.updated in
  let* revision = nonnegative "revision" row.revision in
  let* backlink_count = nonnegative "backlinkCount" row.backlink_count in
  let* outgoing_link_count =
    nonnegative "outgoingLinkCount" row.outgoing_link_count
  in
  let* sources_count = nonnegative "sourcesCount" row.sources_count in
  let* hearsay_count = nonnegative "hearsayCount" row.hearsay_count in
  let* sha256 = nonblank "sha256" row.sha256 in
  Ok
    {
      slug;
      file;
      title;
      summary = row.summary;
      source;
      author;
      created;
      updated;
      revision;
      tags = row.tags;
      backlink_count;
      outgoing_link_count;
      sources_count;
      hearsay_count;
      sha256;
    }

let decode_wiki_index json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Wiki_index_graphql_t.query_root) =
    try
      Ok
        (Wiki_index_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("wikiIndex GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("wikiIndex GraphQL JSON error: " ^ msg)
  in
  let index = root.Wiki_index_graphql_t.wiki_index in
  let nonnegative what n =
    if n < 0 then Error (Printf.sprintf "wikiIndex.%s must not be negative" what)
    else Ok n
  in
  let* pages_total = nonnegative "pagesTotal" index.pages_total in
  let* pages =
    decode_list "pages.edges"
      (fun edge -> decode_wiki_index_page edge.Wiki_index_graphql_t.node)
      index.pages.edges
  in
  let lint = index.lint in
  let* duplicate_title_candidates =
    decode_list "duplicateTitleCandidates" decode_wiki_index_duplicate_row
      lint.duplicate_title_candidates
  in
  let* counts =
    decode_wiki_index_count_list
      ~duplicates:(List.length duplicate_title_candidates)
      lint.counts
  in
  Ok
    {
      pages_total;
      pages;
      lint = { counts; orphans = lint.orphans; duplicate_title_candidates };
    }

(* The page read declares its own copy of the source and lint types (the
   generator reads one ATD file per read), so its findings go through the lint
   decoders above. *)
let lint_kind_of_page_kind = function
  | Wiki_page_graphql_t.Kind_broken_link -> Wiki_lint_graphql_t.Kind_broken_link
  | Wiki_page_graphql_t.Kind_unsupported_link ->
      Wiki_lint_graphql_t.Kind_unsupported_link
  | Wiki_page_graphql_t.Kind_broken_media_embed ->
      Wiki_lint_graphql_t.Kind_broken_media_embed
  | Wiki_page_graphql_t.Kind_broken_wiki_embed ->
      Wiki_lint_graphql_t.Kind_broken_wiki_embed
  | Wiki_page_graphql_t.Kind_broken_artifact_embed ->
      Wiki_lint_graphql_t.Kind_broken_artifact_embed
  | Wiki_page_graphql_t.Kind_invalid_embed ->
      Wiki_lint_graphql_t.Kind_invalid_embed
  | Wiki_page_graphql_t.Kind_unsupported_embed ->
      Wiki_lint_graphql_t.Kind_unsupported_embed
  | Wiki_page_graphql_t.Kind_orphan -> Wiki_lint_graphql_t.Kind_orphan
  | Wiki_page_graphql_t.Kind_orphan_unconfirmed ->
      Wiki_lint_graphql_t.Kind_orphan_unconfirmed
  | Wiki_page_graphql_t.Kind_missing_sources ->
      Wiki_lint_graphql_t.Kind_missing_sources
  | Wiki_page_graphql_t.Kind_hearsay_only ->
      Wiki_lint_graphql_t.Kind_hearsay_only
  | Wiki_page_graphql_t.Kind_unreadable_page ->
      Wiki_lint_graphql_t.Kind_unreadable_page
  | Wiki_page_graphql_t.Kind_revision_log_gap ->
      Wiki_lint_graphql_t.Kind_revision_log_gap
  | Wiki_page_graphql_t.Kind_revision_log_hole ->
      Wiki_lint_graphql_t.Kind_revision_log_hole

let decode_wiki_page_finding_row (r : Wiki_page_graphql_t.finding) =
  decode_wiki_lint_finding_row ~rows:"wikiPage.lintFindings"
    {
      Wiki_lint_graphql_t.kind = lint_kind_of_page_kind r.kind;
      subject = r.subject;
      page = r.page;
      file = r.file;
      line = r.line;
      target = r.target;
      form = r.form;
      reason = r.reason;
      log_revision = r.log_revision;
      page_revision = r.page_revision;
      missing_revision = r.missing_revision;
    }

let wiki_page_nonblank field value =
  match String.trim value with
  | "" -> Error (Printf.sprintf "wikiPage.%s must not be blank" field)
  | trimmed -> Ok trimmed

let wiki_page_nonnegative field n =
  if n < 0 then Error (Printf.sprintf "wikiPage.%s must not be negative" field)
  else Ok n

(* The [shape] spellings are the first step's [Wiki_link.Unsupported] names. *)
let wiki_unsupported_link_of_shape = function
  | "anchor" -> Ok Unsupported_anchor
  | "scheme" -> Ok Unsupported_scheme
  | "path" -> Ok Unsupported_path
  | "not_markdown" -> Ok Unsupported_not_markdown
  | "wikilink" -> Ok Unsupported_wikilink
  | other -> Error (Printf.sprintf "unknown wiki link shape %S" other)

let decode_wiki_page_link (row : Wiki_page_graphql_t.outgoing_link) =
  let target_text () = wiki_page_nonblank "outgoingLinks[].target" row.target in
  let* target =
    match row.kind with
    | Wiki_page_graphql_t.Link_page ->
        let* slug = target_text () in
        (match row.exists with
         | Some exists -> Ok (Link_page { slug; exists })
         | None -> Error "wikiPage.outgoingLinks[].exists is required for a page link")
    | Wiki_page_graphql_t.Link_own_file ->
        let* file = target_text () in
        Ok (Link_own_file file)
    | Wiki_page_graphql_t.Link_external ->
        let* url = target_text () in
        Ok (Link_external url)
    | Wiki_page_graphql_t.Link_invalid_name ->
        let* raw = target_text () in
        Ok (Link_invalid_name raw)
    | Wiki_page_graphql_t.Link_unsupported ->
        (match row.shape with
         | Some shape ->
             let* unsupported = wiki_unsupported_link_of_shape shape in
             Ok (Link_unsupported unsupported)
         | None ->
             Error "wikiPage.outgoingLinks[].shape is required for an unsupported link")
  in
  let* line = wiki_page_nonnegative "outgoingLinks[].line" row.line in
  Ok ({ text = row.text; target; raw = row.raw; line } : wiki_outgoing_link)

(* What the server could say about a media embed: whether the attachment is
   there, and where it is served. *)
let decode_wiki_media ~exists ~path ~sha256 =
  match exists, path with
  | Some true, Some path ->
      let matches_sha =
        match Wire_attachment.served_path path with
        | Some (Attachment_id id) -> String.equal id ("att_" ^ sha256)
        | Some (Media_token token) -> String.equal token sha256
        | None -> false
      in
      if matches_sha then Ok (Media_ready { path })
      else Error "wiki media path does not match its SHA-256 target"
  | Some false, None -> Ok Media_missing
  | (Some true | None), None -> Ok Media_unavailable
  | (Some false | None), Some _ -> Error "wiki media path requires exists=true"

let decode_wiki_page_embed (row : Wiki_page_graphql_t.embed) =
  let target_text () = wiki_page_nonblank "embeds[].target" row.target in
  let* target =
    match row.kind with
    | Wiki_page_graphql_t.Embed_media ->
        let* sha256 = target_text () in
        if not (Wire_common.is_lowercase_sha256_hex sha256) then
          Error "wiki media target must be a lowercase SHA-256 digest"
        else
          let* media = decode_wiki_media ~exists:row.exists ~path:row.path ~sha256 in
          Ok (Embed_media { sha256; media })
    | Wiki_page_graphql_t.Embed_wiki ->
        let* slug = target_text () in
        (match row.exists with
         | Some exists -> Ok (Embed_wiki { slug; exists })
         | None -> Error "wikiPage.embeds[].exists is required for a wiki embed")
    | Wiki_page_graphql_t.Embed_artifact ->
        let* id = target_text () in
        Ok (Embed_artifact { id; exists = row.exists })
    | Wiki_page_graphql_t.Embed_invalid -> Ok Embed_invalid
    | Wiki_page_graphql_t.Embed_unsupported -> Ok Embed_unsupported
  in
  let syntax =
    match row.syntax with
    | Wiki_page_graphql_t.Syntax_obsidian -> Embed_obsidian
    | Wiki_page_graphql_t.Syntax_markdown_media -> Embed_markdown_media
  in
  let* raw = wiki_page_nonblank "embeds[].raw" row.raw in
  Ok ({ target; label = row.label; syntax; raw } : wiki_embed)

let decode_wiki_page_row (page : Wiki_page_graphql_t.page) =
  let detail = page.detail in
  let* slug = wiki_page_nonblank "slug" page.slug in
  let* file = wiki_page_nonblank "file" page.file in
  let* title = wiki_page_nonblank "title" page.title in
  let source =
    match page.source with
    | Wiki_page_graphql_t.Source_direct_experience -> Source_direct_experience
    | Wiki_page_graphql_t.Source_research -> Source_research
    | Wiki_page_graphql_t.Source_experiment -> Source_experiment
    | Wiki_page_graphql_t.Source_observation -> Source_observation
  in
  let* author = wiki_page_nonblank "author" page.author in
  let* created = wiki_page_nonblank "created" page.created in
  let* updated = wiki_page_nonblank "updated" page.updated in
  let* revision = wiki_page_nonnegative "revision" page.revision in
  let* sha256 = wiki_page_nonblank "sha256" page.sha256 in
  let* outgoing_links =
    decode_list "outgoingLinks" decode_wiki_page_link detail.outgoing_links
  in
  let* embeds = decode_list "embeds" decode_wiki_page_embed detail.embeds in
  let* lint_findings =
    decode_list "lintFindings" decode_wiki_page_finding_row detail.lint_findings
  in
  Ok
    {
      page = slug;
      slug;
      file;
      frontmatter =
        { title; summary = page.summary; source; author; created; updated;
          revision; tags = page.tags };
      sha256;
      body_markdown = detail.body_markdown;
      outgoing_links;
      embeds;
      backlinks = detail.backlinks;
      lint_findings;
    }

let decode_wiki_page_opt = function
  | None -> Ok None
  | Some page -> Result.map Option.some (decode_wiki_page_row page)

let read_wiki_page_answer of_string json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  match of_string (Yojson.Safe.to_string data) with
  | answer -> Ok answer
  | exception Atdgen_runtime.Oj_run.Error msg ->
      Error ("wikiPage GraphQL decode failed: " ^ msg)
  | exception Yojson.Json_error msg ->
      Error ("wikiPage GraphQL JSON error: " ^ msg)

let decode_wiki_page json =
  let* (root : Wiki_page_graphql_t.query_root) =
    read_wiki_page_answer Wiki_page_graphql_j.query_root_of_string json
  in
  decode_wiki_page_opt root.wiki_page

let wiki_save_body (save : wiki_save) =
  let source =
    match save.source with
    | Source_direct_experience -> Wiki_page_graphql_t.Source_direct_experience
    | Source_research -> Wiki_page_graphql_t.Source_research
    | Source_experiment -> Wiki_page_graphql_t.Source_experiment
    | Source_observation -> Wiki_page_graphql_t.Source_observation
  in
  Save_wiki_page_graphql_mutation.post_body ~slug:save.slug ~title:save.title
    ~summary:save.summary ~source ~tags:save.tags ~body:save.body
    ~note:save.note
    ~expected_revision:
      (Option.map (fun (page : wiki_version) -> page.revision) save.replaces)
    ~expected_sha256:
      (Option.map (fun (page : wiki_version) -> page.sha256) save.replaces)

type wiki_save_action =
  | Wiki_page_created
  | Wiki_page_updated

type wiki_saved = {
  action : wiki_save_action;
  revision : int;
  warnings : string list;
  page : wiki_page_detail option;
}

type wiki_save_outcome =
  | Wiki_saved of wiki_saved
  | Wiki_moved of wiki_page_detail option
  | Wiki_refused of string

let decode_wiki_save json =
  let* (root : Wiki_page_graphql_t.save_wiki_page_mutation_root) =
    read_wiki_page_answer
      Wiki_page_graphql_j.save_wiki_page_mutation_root_of_string json
  in
  match root.save_wiki_page with
  | Wiki_page_graphql_t.SaveWikiPageSuccess saved ->
      let action =
        match saved.action with
        | Wiki_page_graphql_t.Created -> Wiki_page_created
        | Wiki_page_graphql_t.Updated -> Wiki_page_updated
      in
      let* revision = wiki_page_nonnegative "revision" saved.revision in
      let* page = decode_wiki_page_opt saved.page in
      Ok (Wiki_saved { action; revision; warnings = saved.warnings; page })
  | Wiki_page_graphql_t.SaveWikiPageConflict { page } ->
      let* page = decode_wiki_page_opt page in
      Ok (Wiki_moved page)
  | Wiki_page_graphql_t.SaveWikiPageValidationFailure { message }
  | Wiki_page_graphql_t.SaveWikiPageUnavailable { message } ->
      Ok (Wiki_refused message)
