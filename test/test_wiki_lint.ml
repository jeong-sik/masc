(* Wiki_graph, Wiki_sources, Wiki_log and Wiki_lint over small fixed wikis, and
   the graph's order-independence: node order does not change the findings. *)

open Alcotest
module G = Masc.Wiki_graph
module Journal = Masc.Wiki_journal
module Link = Masc.Wiki_link
module Log = struct
  include Masc.Wiki_log

  let parse = parse ~minute_time:Masc.Wiki_log_clock.local_minute
end
module Report = Masc.Wiki_lint_report
module Lint = Masc.Wiki_lint
module Sources = Masc.Wiki_sources

let readable ?(revision = 1) ~page body =
  G.Readable
    { page
    ; links = Link.extract body
    ; embeds = Link.extract_embeds body
    ; sources = Sources.of_body body
    ; revision
    }
;;

let no_log = Log.empty

let describe findings =
  List.map
    (fun finding ->
       match (finding : Lint.finding) with
       | Lint.Broken_link { page; line; target } ->
         Printf.sprintf "broken_link %s:%d %s" page line target
       | Lint.Unsupported_link { page; line; form; target } ->
         Printf.sprintf "unsupported_link %s:%d %s %s" page line form target
       | Lint.Broken_media_embed { page; line; target } ->
         Printf.sprintf "broken_media_embed %s:%d %s" page line target
       | Lint.Broken_wiki_embed { page; line; target } ->
         Printf.sprintf "broken_wiki_embed %s:%d %s" page line target
       | Lint.Broken_artifact_embed { page; line; target } ->
         Printf.sprintf "broken_artifact_embed %s:%d %s" page line target
       | Lint.Invalid_embed { page; line; embed_kind; target } ->
         Printf.sprintf "invalid_embed %s:%d %s %s" page line
           (Link.embed_kind_to_string embed_kind) target
       | Lint.Unsupported_embed { page; line; scheme; target } ->
         Printf.sprintf "unsupported_embed %s:%d %s %s" page line scheme target
       | Lint.Orphan { page } -> "orphan " ^ page
       | Lint.Orphan_unconfirmed { page } -> "orphan_unconfirmed " ^ page
       | Lint.Missing_sources { page } -> "missing_sources " ^ page
       | Lint.Hearsay_only { page } -> "hearsay_only " ^ page
       | Lint.Revision_log_gap { page; log_revision; page_revision } ->
         Printf.sprintf
           "revision_log_gap %s log r%d page r%d"
           page
           log_revision
           page_revision
       | Lint.Revision_log_hole { page; missing } ->
         Printf.sprintf "revision_log_hole %s r%d" page missing
       | Lint.Unreadable_page { file; reason } -> Printf.sprintf "unreadable_page %s (%s)" file reason)
    findings
;;

let sourced = "\n## Sources\n- repo:jeong-sik/masc@0000000000000000000000000000000000000000:lib/a.ml\n"

let test_sources_section () =
  let commit = String.make 40 'a' in
  let artifact = "artifact-" ^ String.make 32 'b' in
  let written = function
    | Sources.Repo { repository; commit; path } -> Printf.sprintf "repo %s %s %s" repository commit path
    | Board post -> "board " ^ Masc.Board.Post_id.to_string post
    | Artifact { id; revision } -> Printf.sprintf "artifact %s %d" id revision
    | Url address -> "url " ^ address
  in
  let reads what body ~references ~hearsay ~unread =
    let sources = Sources.of_body body in
    check (list string) (what ^ ": references") references (List.map written sources.references);
    check int (what ^ ": hearsay") hearsay sources.hearsay;
    check (list string) (what ^ ": unread") unread sources.unread
  in
  reads "no section" "text only\n" ~references:[] ~hearsay:0 ~unread:[];
  reads "each kind, with and without a space and a note"
    (Printf.sprintf
       "## Sources\n- repo:o/r@%s:lib/a.ml\n- board: p-1 — the finding\n- artifact:%s@2\n- url: https://x.org/a (read today)\n- said:bob\n"
       commit artifact)
    ~references:
      [ "repo o/r " ^ commit ^ " lib/a.ml"; "board p-1"; "artifact " ^ artifact ^ " 2"; "url https://x.org/a" ]
    ~hearsay:1 ~unread:[];
  reads "a kind without its form"
    (Printf.sprintf
       "## Sources\n- repo:lib/a.ml\n- repo:o/r@abc1234:lib/a.ml\n- board:\n- artifact:/tmp/a.txt\n- artifact:%s\n- artifact:%s@0\n- url:example.org\n- url:file:///etc/hosts\n"
       artifact artifact)
    ~references:[] ~hearsay:0
    ~unread:
      [ "repo:lib/a.ml"; "repo:o/r@abc1234:lib/a.ml"; "board:"; "artifact:/tmp/a.txt"
      ; "artifact:" ^ artifact; "artifact:" ^ artifact ^ "@0"; "url:example.org"; "url:file:///etc/hosts" ];
  reads "prose, a fenced example and the next section are passed over"
    "## Sources\n- some prose\n- note: prose too\n```\n- board:b\n```\n- board:c\n## Other\n- board:d\n"
    ~references:[ "board c" ] ~hearsay:0 ~unread:[];
  reads "another heading is not the section" "### Sources\n- board:a\n" ~references:[] ~hearsay:0
    ~unread:[]
;;

let fixed_wiki () =
  [ readable ~page:"alpha" ("See [beta](beta.md) and [gone](gone.md).\n" ^ sourced)
  ; readable ~page:"beta" ("Back to [alpha](alpha.md). Also [x](beta.md#top).\n" ^ sourced)
  ; readable ~page:"lonely" "No links in, and no sources.\n"
  ; G.Unreadable { file = "broken.md"; reason = "no frontmatter" }
  ]
;;

let test_fixed_wiki_findings () =
  let findings = Lint.run (G.of_nodes (fixed_wiki ())) ~log:no_log in
  check (list string) "findings"
    [ "broken_link alpha:1 gone.md"
    ; "unsupported_link beta:1 anchor beta.md#top"
    ; "unreadable_page broken.md (no frontmatter)"
    ; "missing_sources lonely"
    ; "orphan_unconfirmed lonely"
    ]
    (describe findings)
;;

let test_orphan_is_confirmed_without_unreadable_pages () =
  let nodes = List.filter (function G.Unreadable _ -> false | G.Readable _ -> true) (fixed_wiki ()) in
  let findings = Lint.run (G.of_nodes nodes) ~log:no_log in
  check (list string) "findings"
    [ "broken_link alpha:1 gone.md"
    ; "unsupported_link beta:1 anchor beta.md#top"
    ; "missing_sources lonely"
    ; "orphan lonely"
    ]
    (describe findings);
  check (list (pair string int)) "counts"
    [ "broken_link", 1
    ; "unsupported_link", 1
    ; "broken_media_embed", 0
    ; "broken_wiki_embed", 0
    ; "broken_artifact_embed", 0
    ; "invalid_embed", 0
    ; "unsupported_embed", 0
    ; "orphan", 1
    ; "orphan_unconfirmed", 0
    ; "missing_sources", 1
    ; "hearsay_only", 0
    ; "unreadable_page", 0
    ; "revision_log_gap", 0
    ; "revision_log_hole", 0
    ]
    (List.map (fun (k, n) -> Lint.kind_to_string k, n) (Lint.counts findings))
;;

let test_clean_wiki_has_no_findings () =
  let nodes =
    [ readable ~page:"alpha"
        ("Links to [beta](beta.md) and [the log](log.md) and [out](https://example.org).\n"
         ^ sourced)
    ; readable ~page:"beta" ("Links to [alpha](alpha.md).\n" ^ sourced)
    ]
  in
  check (list string) "no findings" [] (describe (Lint.run (G.of_nodes nodes) ~log:no_log));
  check bool "all counts zero" true
    (List.for_all (fun (_, n) -> n = 0) (Lint.counts (Lint.run (G.of_nodes nodes) ~log:no_log)))
;;

let test_links_to_an_unreadable_page_are_not_broken () =
  let nodes =
    [ readable ~page:"alpha" ("See [other](other.md).\n" ^ sourced)
    ; G.Unreadable { file = "other.md"; reason = "no frontmatter" }
    ]
  in
  check (list string) "findings"
    [ "orphan_unconfirmed alpha"; "unreadable_page other.md (no frontmatter)" ]
    (describe (Lint.run (G.of_nodes nodes) ~log:no_log))
;;

let test_self_link_and_index_do_not_count () =
  let nodes =
    [ readable ~page:"alpha" ("I link to [myself](alpha.md) and the [index](index.md).\n" ^ sourced) ]
  in
  check (list string) "alpha is an orphan" [ "orphan alpha" ] (describe (Lint.run (G.of_nodes nodes) ~log:no_log))
;;

let test_hearsay_only () =
  let nodes =
    [ readable ~page:"alpha"
        "A claim, see [beta](beta.md).\n\n## Sources\n- said:someone@2026-10-13 — \"it is so\"\n"
    ; readable ~page:"beta" ("[a](alpha.md)\n" ^ sourced)
    ]
  in
  check (list string) "findings" [ "hearsay_only alpha" ] (describe (Lint.run (G.of_nodes nodes) ~log:no_log))
;;

(* Every rotation and the reverse give the same findings. *)
let test_node_order_does_not_change_the_findings () =
  let nodes = fixed_wiki () in
  let expected = describe (Lint.run (G.of_nodes nodes) ~log:no_log) in
  let rotate n list =
    let length = List.length list in
    let n = n mod length in
    List.filteri (fun i _ -> i >= n) list @ List.filteri (fun i _ -> i < n) list
  in
  List.iteri
    (fun n _ ->
       check (list string)
         (Printf.sprintf "rotation %d" n)
         expected
         (describe (Lint.run (G.of_nodes (rotate n nodes)) ~log:no_log)))
    nodes;
  check (list string) "reversed" expected (describe (Lint.run (G.of_nodes (List.rev nodes)) ~log:no_log))
;;

let test_same_graph_same_output () =
  let first = describe (Lint.run (G.of_nodes (fixed_wiki ())) ~log:no_log) in
  let second = describe (Lint.run (G.of_nodes (fixed_wiki ())) ~log:no_log) in
  check (list string) "twice" first second
;;

(* --- log.md read back ---------------------------------------------------- *)

let journal_line = "## [2026-10-13 20:00] create r1 | alpha | someone | a note\n"

let test_log_reads_the_three_fields () =
  let parsed = Log.parse journal_line in
  check int "one line" 1 (List.length parsed.Log.lines);
  check int "nothing unknown" 0 parsed.Log.unknown_action;
  check int "nothing unreadable" 0 parsed.Log.unreadable_line;
  match parsed.Log.lines with
  | [ line ] ->
    check string "action" "create" line.Log.action;
    check int "revision" 1 line.Log.revision;
    check string "page" "alpha" line.Log.page
  | _ -> fail "expected exactly one line"
;;

(* The two words the parser knows are the two words the journal writes. The
   words live in two modules now, and this is what keeps them from drifting:
   the lines the journal renders for [Created] and [Updated] read back as
   exactly the action words, in the order of the list. *)
let test_log_reads_the_lines_the_journal_writes () =
  let time : Unix.tm =
    { tm_sec = 0
    ; tm_min = 0
    ; tm_hour = 20
    ; tm_mday = 13
    ; tm_mon = 9
    ; tm_year = 126
    ; tm_wday = 0
    ; tm_yday = 0
    ; tm_isdst = false
    }
  in
  let rendered =
    [ Journal.log_line
        ~time
        ~action:Journal.Created
        ~revision:1
        ~page:"alpha"
        ~author:"someone"
        ~note:"a"
    ; Journal.log_line
        ~time
        ~action:Journal.Updated
        ~revision:2
        ~page:"alpha"
        ~author:"someone"
        ~note:"b"
    ]
  in
  let parsed = Log.parse (String.concat "\n" rendered ^ "\n") in
  check int "nothing to count" 0 (parsed.Log.unknown_action + parsed.Log.unreadable_line);
  check (list string) "the actions are the known ones" Log.known_actions
    (List.map (fun line -> line.Log.action) parsed.Log.lines);
  check (list string) "pages" [ "alpha"; "alpha" ]
    (List.map (fun line -> line.Log.page) parsed.Log.lines);
  check (list int) "revisions" [ 1; 2 ]
    (List.map (fun line -> line.Log.revision) parsed.Log.lines);
  check (list (float 0.)) "the stamp reads back as the minute it was written in"
    [ fst (Unix.mktime time); fst (Unix.mktime time) ]
    (List.map (fun line -> line.Log.written_at) parsed.Log.lines)
;;

let test_log_counts_an_unknown_action_and_reads_the_rest () =
  let parsed =
    Log.parse
      (journal_line
       ^ "## [2026-10-13 20:01] publish r2 | beta | someone | shipped\n"
       ^ "## [2026-10-13 20:02] update r2 | alpha | someone | again\n")
  in
  check int "two readable lines" 2 (List.length parsed.Log.lines);
  check int "one unknown action" 1 parsed.Log.unknown_action;
  check int "nothing unreadable" 0 parsed.Log.unreadable_line;
  check (list string) "the lines around it read"
    [ "alpha"; "alpha" ]
    (List.map (fun line -> line.Log.page) parsed.Log.lines)
;;

let test_log_counts_a_line_it_cannot_read () =
  let parsed = Log.parse ("# Log\n\n" ^ journal_line) in
  check int "one readable line" 1 (List.length parsed.Log.lines);
  check int "two unreadable lines" 2 parsed.Log.unreadable_line;
  check int "nothing unknown" 0 parsed.Log.unknown_action
;;

(* The writer stamps a real minute. A stamp that names no minute would move
   into the next field if it were read, so the line is not read at all. *)
let test_log_counts_a_stamp_that_names_no_minute () =
  let line stamp = "## [" ^ stamp ^ "] create r1 | alpha | someone | a note\n" in
  let parsed =
    Log.parse
      (String.concat
         ""
         (List.map line [ "2026-02-30 10:00"; "2026-13-01 10:00"; "2026-10-13 24:00"; "yesterday" ]))
  in
  check int "no line reads" 0 (List.length parsed.Log.lines);
  check int "each is unreadable" 4 parsed.Log.unreadable_line
;;

(* The writer appends in place, so a read can catch a line half written. The
   piece after the last newline is not a line and is not counted either. *)
let test_log_does_not_count_the_unfinished_last_piece () =
  let parsed = Log.parse (journal_line ^ "## [2026-10-13 20:03] update r2 | beta | some") in
  check int "one line" 1 (List.length parsed.Log.lines);
  check int "the fragment is not an unreadable line" 0 parsed.Log.unreadable_line;
  check int "nothing unknown" 0 parsed.Log.unknown_action
;;

let test_log_empty_content_and_no_final_newline () =
  check bool "empty is empty" true (Log.parse "" = Log.empty);
  check int "a lone unfinished line is not a line" 0
    (List.length (Log.parse "## [2026-10-13 20:00] create r1 | alpha | x").Log.lines)
;;

(* --- the log run ahead of the page --------------------------------------- *)

let test_revision_log_gap_is_one_finding_per_page () =
  let nodes =
    [ readable ~page:"alpha" ~revision:3 ("[beta](beta.md)\n" ^ sourced)
    ; readable ~page:"beta" ~revision:5 ("[alpha](alpha.md)\n" ^ sourced)
    ]
  in
  (* A page's lines run r1, r2, ... with no skips, so a realistic log is
     contiguous. alpha is four lines deep against a page at r3; that is one
     gap, not four. beta is at the revision its log records. *)
  let log =
    Log.parse
      ("## [2026-10-13 20:00] create r1 | alpha | someone | a\n"
       ^ "## [2026-10-13 20:01] update r2 | alpha | someone | b\n"
       ^ "## [2026-10-13 20:02] update r3 | alpha | someone | c\n"
       ^ "## [2026-10-13 20:03] update r4 | alpha | someone | d\n"
       ^ "## [2026-10-13 20:04] create r1 | beta | someone | e\n"
       ^ "## [2026-10-13 20:05] update r2 | beta | someone | f\n"
       ^ "## [2026-10-13 20:06] update r3 | beta | someone | g\n"
       ^ "## [2026-10-13 20:07] update r4 | beta | someone | h\n"
       ^ "## [2026-10-13 20:08] update r5 | beta | someone | i\n")
  in
  check (list string) "one finding for the page the log ran ahead of"
    [ "revision_log_gap alpha log r4 page r3" ]
    (describe (Lint.run (G.of_nodes nodes) ~log));
  check (list (pair string int)) "counts" [ "revision_log_gap", 1 ]
    (List.map
       (fun (k, n) -> Lint.kind_to_string k, n)
       (List.filter
          (fun (kind, _) -> kind = Lint.Revision_log_gap_kind)
          (Lint.counts (Lint.run (G.of_nodes nodes) ~log))))
;;

let test_revision_log_gap_is_silent_when_the_log_matches () =
  let nodes =
    [ readable ~page:"alpha" ~revision:2 ("[beta](beta.md)\n" ^ sourced)
    ; readable ~page:"beta" ("[alpha](alpha.md)\n" ^ sourced)
    ]
  in
  let matching =
    Log.parse
      ("## [2026-10-13 20:00] create r1 | alpha | someone | a\n"
       ^ "## [2026-10-13 20:01] update r2 | alpha | someone | b\n")
  in
  let ahead = Log.parse (journal_line) in
  check (list string) "the log matches the page" [] (describe (Lint.run (G.of_nodes nodes) ~log:matching));
  check (list string) "the page ahead of the log is not a finding" []
    (describe (Lint.run (G.of_nodes nodes) ~log:ahead))
;;

let test_revision_log_gap_ignores_a_page_that_is_not_there () =
  let nodes =
    [ readable ~page:"alpha" ("[beta](beta.md)\n" ^ sourced)
    ; readable ~page:"beta" ("[alpha](alpha.md)\n" ^ sourced)
    ]
  in
  let log = Log.parse (journal_line ^ "## [2026-10-13 20:01] update r9 | gone | someone | c\n") in
  check (list string) "a log line for an absent page is not a gap"
    []
    (describe (Lint.run (G.of_nodes nodes) ~log))
;;

(* --- a line that reached the page and never reached the log ------------- *)

let test_revision_log_hole_finds_the_skipped_line () =
  let nodes =
    [ readable ~page:"alpha" ~revision:4 ("[beta](beta.md)\n" ^ sourced)
    ; readable ~page:"beta" ("[alpha](alpha.md)\n" ^ sourced)
    ]
  in
  (* alpha's lines are r1, r2, r4: r3 was written to the page and lost from the
     log. This is what an append_log that failed leaves. The page reached r4,
     so there is no gap: only the hole. *)
  let log =
    Log.parse
      ("## [2026-10-13 20:00] create r1 | alpha | someone | a\n"
       ^ "## [2026-10-13 20:01] update r2 | alpha | someone | b\n"
       ^ "## [2026-10-13 20:02] update r4 | alpha | someone | d\n")
  in
  check (list string) "the skipped revision is named"
    [ "revision_log_hole alpha r3" ]
    (describe (Lint.run (G.of_nodes nodes) ~log))
;;

let test_revision_log_hole_is_silent_on_a_contiguous_column () =
  let nodes = [ readable ~page:"alpha" ~revision:3 ("[beta](beta.md)\n" ^ sourced)
              ; readable ~page:"beta" ("[alpha](alpha.md)\n" ^ sourced)
              ] in
  let contiguous =
    Log.parse
      ("## [2026-10-13 20:00] create r1 | alpha | someone | a\n"
       ^ "## [2026-10-13 20:01] update r2 | alpha | someone | b\n"
       ^ "## [2026-10-13 20:02] update r3 | alpha | someone | c\n")
  in
  (* A page ahead of its log leaves the top of the column empty, not a hole. *)
  let page_ahead = Log.parse (journal_line) in
  check (list string) "no hole in a contiguous column"
    []
    (describe (Lint.run (G.of_nodes nodes) ~log:contiguous));
  check (list string) "a page ahead of the log is not a hole"
    []
    (describe (Lint.run (G.of_nodes nodes) ~log:page_ahead))
;;

let test_revision_log_hole_ignores_a_page_that_is_not_there () =
  let nodes = [ readable ~page:"alpha" ("[beta](beta.md)\n" ^ sourced)
              ; readable ~page:"beta" ("[alpha](alpha.md)\n" ^ sourced)
              ] in
  let log = Log.parse (journal_line ^ "## [2026-10-13 20:01] update r5 | gone | someone | c\n") in
  check (list string) "a hole in an absent page's column is not a finding"
    []
    (describe (Lint.run (G.of_nodes nodes) ~log))
;;

(* A line the parser could not read might have carried an r<N> for this page,
   in a place we cannot read, so the column is not one we can call complete. *)
let test_revision_log_hole_is_silent_when_a_line_was_dropped () =
  let nodes =
    [ readable ~page:"alpha" ~revision:4 ("[beta](beta.md)\n" ^ sourced)
    ; readable ~page:"beta" ("[alpha](alpha.md)\n" ^ sourced)
    ]
  in
  let with_unreadable =
    Log.parse
      ("## [2026-10-13 20:00] create r1 | alpha | someone | a\n\
       ## [2026-10-13 20:01] update r2 | alpha | someone | b\n\
       ## [2026-10-13 20:02] upd\n\
       ## [2026-10-13 20:03] update r4 | alpha | someone | d\n")
  in
  let with_unknown_action =
    Log.parse
      ("## [2026-10-13 20:00] create r1 | alpha | someone | a\n\
       ## [2026-10-13 20:01] update r2 | alpha | someone | b\n\
       ## [2026-10-13 20:02] publish r3 | alpha | someone | c\n\
       ## [2026-10-13 20:03] update r4 | alpha | someone | d\n")
  in
  check (list string) "a torn line hides the column"
    []
    (describe (Lint.run (G.of_nodes nodes) ~log:with_unreadable));
  check (list string) "an unknown action word hides the column"
    []
    (describe (Lint.run (G.of_nodes nodes) ~log:with_unknown_action))
;;

(* A page whose log starts at r3 (no create line) must not be reported as
   hole r1 forever. The column starts where the log's own lowest line starts. *)
let test_revision_log_hole_does_not_start_at_r1 () =
  let nodes =
    [ readable ~page:"alpha" ~revision:4 ("[beta](beta.md)\n" ^ sourced)
    ; readable ~page:"beta" ("[alpha](alpha.md)\n" ^ sourced)
    ]
  in
  let starts_at_three =
    Log.parse
      ("## [2026-10-13 20:00] update r3 | alpha | someone | c\n\
       ## [2026-10-13 20:01] update r4 | alpha | someone | d\n")
  in
  check (list string) "no hole when the column starts above r1"
    []
    (describe (Lint.run (G.of_nodes nodes) ~log:starts_at_three))
;;

(* --- the report as the tool hands it back ------------------------------- *)

let render_with nodes log =
  let request : Report.request = { page = None; kind = None; limit = None; cursor = None } in
  match
    Report.render
      ~pages_total:(List.length nodes)
      ~pages_unreadable:0
      ~log
      ~findings:(Lint.run (G.of_nodes nodes) ~log)
      request
  with
  | Ok json -> json
  | Error problem -> fail ("render refused: " ^ Report.problem_to_string problem)
;;

let test_report_carries_the_log_counts_and_the_gap () =
  let nodes =
    [ readable ~page:"alpha" ~revision:1 ("[beta](beta.md)\n" ^ sourced)
    ; readable ~page:"beta" ("[alpha](alpha.md)\n" ^ sourced)
    ]
  in
  let log =
    Log.parse
      ("## [2026-10-13 20:00] create r1 | alpha | someone | a\n"
       ^ "## [2026-10-13 20:01] update r2 | alpha | someone | b\n"
       ^ "## [2026-10-13 20:02] update r3 | alpha | someone | c\n"
       ^ "## [2026-10-13 20:03] publish r3 | beta | someone | d\n")
  in
  let json = render_with nodes log in
  check int "log_unknown_action" 1 Yojson.Safe.Util.(to_int (member "log_unknown_action" json));
  check int "log_unreadable_line" 0 Yojson.Safe.Util.(to_int (member "log_unreadable_line" json));
  check int "counts.revision_log_gap" 1
    Yojson.Safe.Util.(to_int (member "revision_log_gap" (member "counts" json)));
  check int "counts.revision_log_hole" 0
    Yojson.Safe.Util.(to_int (member "revision_log_hole" (member "counts" json)));
  let gap =
    Yojson.Safe.Util.(
      to_list (member "findings" json)
      |> List.find (fun f -> to_string (member "kind" f) = "revision_log_gap"))
  in
  check int "the gap carries log_revision" 3 Yojson.Safe.Util.(to_int (member "log_revision" gap));
  check int "the gap carries page_revision" 1 Yojson.Safe.Util.(to_int (member "page_revision" gap));
  check string "the gap names the page" "alpha" Yojson.Safe.Util.(to_string (member "page" gap))
;;

let test_report_carries_the_hole () =
  let nodes =
    [ readable ~page:"alpha" ~revision:4 ("[beta](beta.md)\n" ^ sourced)
    ; readable ~page:"beta" ("[alpha](alpha.md)\n" ^ sourced)
    ]
  in
  let log =
    Log.parse
      ("## [2026-10-13 20:00] create r1 | alpha | someone | a\n"
       ^ "## [2026-10-13 20:01] update r2 | alpha | someone | b\n"
       ^ "## [2026-10-13 20:02] update r4 | alpha | someone | d\n")
  in
  let json = render_with nodes log in
  check int "counts.revision_log_hole" 1
    Yojson.Safe.Util.(to_int (member "revision_log_hole" (member "counts" json)));
  let hole =
    Yojson.Safe.Util.(
      to_list (member "findings" json)
      |> List.find (fun f -> to_string (member "kind" f) = "revision_log_hole"))
  in
  check int "the hole carries missing" 3 Yojson.Safe.Util.(to_int (member "missing" hole));
  check string "the hole names the page" "alpha" Yojson.Safe.Util.(to_string (member "page" hole))
;;

(* The hole rule refuses to report while the log has a dropped line, so the
   response must not leave an empty revision_log_hole list to be read as "no
   holes". The flag names the condition, and a clean log still reports the
   hole. *)
let test_report_says_when_a_dropped_line_turned_the_hole_check_off () =
  let nodes =
    [ readable ~page:"alpha" ~revision:4 ("[beta](beta.md)\n" ^ sourced)
    ; readable ~page:"beta" ("[alpha](alpha.md)\n" ^ sourced)
    ]
  in
  let column =
    "## [2026-10-13 20:00] create r1 | alpha | someone | a\n"
    ^ "## [2026-10-13 20:01] update r2 | alpha | someone | b\n"
    ^ "## [2026-10-13 20:02] update r4 | alpha | someone | d\n"
  in
  (* One unknown action word ("publish") drops that line; the column below the
     highest recorded revision may then be incomplete, so the check is off. *)
  let dropped = render_with nodes (Log.parse (column ^ "## [2026-10-13 20:03] publish r3 | alpha | someone | c\n")) in
  check int "the dropped line is counted" 1
    Yojson.Safe.Util.(to_int (member "log_unknown_action" dropped));
  check bool "the check is reported off" true
    Yojson.Safe.Util.(to_bool (member "revision_log_hole_suppressed" dropped));
  check int "and no hole is reported" 0
    Yojson.Safe.Util.(to_int (member "revision_log_hole" (member "counts" dropped)));
  let clean = render_with nodes (Log.parse column) in
  check bool "a clean log leaves the check on" false
    Yojson.Safe.Util.(to_bool (member "revision_log_hole_suppressed" clean));
  check int "and the r3 hole is reported" 1
    Yojson.Safe.Util.(to_int (member "revision_log_hole" (member "counts" clean)))
;;

let test_wiki_embed_counts_toward_incoming_and_self_does_not () =
  let nodes =
    [ readable ~page:"alpha" ("![[wiki:beta|Beta]] and ![[alpha]]\n" ^ sourced)
    ; readable ~page:"beta" ("![[alpha]]\n" ^ sourced)
    ]
  in
  let graph = G.of_nodes nodes in
  check int "alpha incoming from beta embed" 1 (G.incoming graph "alpha");
  check int "beta incoming from alpha embed" 1 (G.incoming graph "beta");
  check (list string) "no orphan findings" [] (describe (Lint.run graph ~log:no_log));
  let self_only = G.of_nodes [ readable ~page:"solo" ("![[wiki:solo]]\n" ^ sourced) ] in
  check int "self embed does not count" 0 (G.incoming self_only "solo");
  check (list string) "self-only page is orphan" [ "orphan solo" ]
    (describe (Lint.run self_only ~log:no_log))
;;

let test_embed_lint_findings_and_report_fields () =
  let live_sha = String.make 64 'a' in
  let dead_sha = String.make 64 'b' in
  let live_art = "artifact-0123456789abcdef0123456789abcdef" in
  let dead_art = "artifact-fedcba9876543210fedcba9876543210" in
  let body =
    String.concat
      "\n"
      [ Printf.sprintf "![ok](/api/v1/media/%s)" live_sha
      ; Printf.sprintf "![gone](/api/v1/media/%s)" dead_sha
      ; "![[wiki:beta]] and ![[wiki:missing-page]]"
      ; Printf.sprintf "![[artifact:%s]] ![[artifact:%s]]" live_art dead_art
      ; "![[media:bad-hex]] ![[custom:foo]]"
      ; sourced
      ]
  in
  let nodes =
    [ readable ~page:"alpha" body
    ; readable ~page:"beta" ("See [alpha](alpha.md).\n" ^ sourced)
    ]
  in
  let graph = G.of_nodes nodes in
  let findings =
    Lint.run
      ~media_exists:(fun reference ->
        Ok (String.equal live_sha
              (Agent_core_sha256.to_hex (Masc.Workspace_media.sha256 reference))))
      ~artifact_exists:(fun id -> Ok (String.equal live_art id))
      graph
      ~log:no_log
  in
  (* A store read error must not be misreported as a broken embed. *)
  let findings_on_store_err =
    Lint.run
      ~media_exists:(fun _ -> Error "attachment metadata unreadable")
      ~artifact_exists:(fun _ -> Error "disk read failed")
      graph
      ~log:no_log
  in
  check bool "artifact store read error does not emit broken_artifact_embed" false
    (List.exists
       (function Lint.Broken_artifact_embed _ -> true | _ -> false)
       findings_on_store_err);
  check bool "media store read error does not emit broken_media_embed" false
    (List.exists
       (function Lint.Broken_media_embed _ -> true | _ -> false)
       findings_on_store_err);
  check (list string) "embed findings"
    [ Printf.sprintf "broken_media_embed alpha:2 /api/v1/media/%s" dead_sha
    ; "broken_wiki_embed alpha:3 ![[wiki:missing-page]]"
    ; Printf.sprintf "broken_artifact_embed alpha:4 ![[artifact:%s]]" dead_art
    ; "invalid_embed alpha:5 media ![[media:bad-hex]]"
    ; "unsupported_embed alpha:5 custom ![[custom:foo]]"
    ]
    (describe findings);
  (* Omitting external predicates still checks wiki/invalid/unsupported embeds. *)
  let pure_only = Lint.run graph ~log:no_log in
  check (list string) "omitted external predicates"
    [ "broken_wiki_embed alpha:3 ![[wiki:missing-page]]"
    ; "invalid_embed alpha:5 media ![[media:bad-hex]]"
    ; "unsupported_embed alpha:5 custom ![[custom:foo]]"
    ]
    (describe pure_only);
  (* Report JSON preserves subject/page/line/target and supports kind filter. *)
  let req : Report.request = { page = None; kind = None; limit = None; cursor = None } in
  let report =
    match Report.render ~pages_total:2 ~pages_unreadable:0 ~log:no_log ~findings req with
    | Ok json -> json
    | Error problem -> fail (Report.problem_to_string problem)
  in
  let rendered = Yojson.Safe.Util.(to_list (member "findings" report)) in
  check int "five rendered embed findings" 5 (List.length rendered);
  List.iter
    (fun item ->
       let open Yojson.Safe.Util in
       check string "subject is page" "alpha" (to_string (member "subject" item));
       check string "page is alpha" "alpha" (to_string (member "page" item));
       check bool "line > 0" true (to_int (member "line" item) > 0);
       check bool "target nonblank" true (String.trim (to_string (member "target" item)) <> ""))
    rendered;
  match
    Report.render ~pages_total:2 ~pages_unreadable:0 ~log:no_log ~findings
      { req with kind = Some "broken_media_embed" }
  with
  | Ok filtered ->
    check int "kind filter matches broken_media_embed" 1
      Yojson.Safe.Util.(to_int (member "matched" filtered))
  | Error problem -> fail (Report.problem_to_string problem)
;;

let write_text path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)
;;

let replace_text path content =
  let tmp = path ^ ".tmp" in
  write_text tmp content;
  Unix.rename tmp path
;;

let make_wiki_page ~title ~revision ~body =
  Printf.sprintf
    "---\ntitle: %s\nsummary: Summary for %s\nsource: research\nauthor: codex\n\
     created: 2026-10-13\nupdated: 2026-10-13\nrevision: %d\ntags: [cache]\n---\n%s\n"
    title
    title
    revision
    body
;;

let test_wiki_page_log_lint_and_index_caches_stay_fresh () =
  let base_path = Filename.temp_dir "wiki_cache_test" "" in
  let masc_dir = Filename.concat base_path ".masc" in
  let wiki_dir = Masc.Tool_wiki.wiki_root ~base_path in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      Unix.mkdir masc_dir 0o755;
      Unix.mkdir wiki_dir 0o755;
      let alpha_path = Filename.concat wiki_dir "alpha.md" in
      let beta_path = Filename.concat wiki_dir "beta.md" in
      let log_path = Filename.concat wiki_dir "log.md" in
      write_text alpha_path
        (make_wiki_page ~title:"Shared Cache Title" ~revision:1
           ~body:("See [beta](beta.md).\n" ^ sourced));
      write_text beta_path
        (make_wiki_page ~title:"Shared Cache Title" ~revision:1
           ~body:("See [alpha](alpha.md).\n" ^ sourced));
      write_text log_path
        "## [2026-10-13 20:00] create r1 | alpha | codex | initial\n\
         ## [2026-10-13 20:00] create r1 | beta | codex | initial\n";
      let read_log () =
        match Masc.Wiki_log_page.read_raw ~base_path with
        | Ok (_, log) -> log
        | Error msg -> fail msg
      in
      check int "the fresh log is readable immediately" 2 (List.length (read_log ()).Log.lines);
      File_cache_fixture.await_settled [ alpha_path; beta_path; log_path ];
      let first = read_log () in
      check bool "unchanged log.md reuses parsed Wiki_log.t" true (first == read_log ());
      let pages1 =
        match Masc.Wiki_pages.load ~base_path with
        | Ok pages -> pages
        | Error msg -> fail msg
      in
      let pages2 =
        match Masc.Wiki_pages.load ~base_path with
        | Ok pages -> pages
        | Error msg -> fail msg
      in
      check bool "unchanged wiki pages reuse decoded values" true
        (List.equal ( == ) pages1 pages2);
      let analysis1 =
        match Masc.Wiki_lint_page.analyse ~base_path with
        | Ok a -> a
        | Error msg -> fail msg
      in
      let analysis2 =
        match Masc.Wiki_lint_page.analyse ~base_path with
        | Ok a -> a
        | Error msg -> fail msg
      in
      check bool "unchanged wiki lint reuses findings" true
        (analysis1.all_findings == analysis2.all_findings);
      let dup1 = Masc.Wiki_lint_page.duplicate_titles_for_analysis ~base_path analysis1 in
      let dup2 = Masc.Wiki_lint_page.duplicate_titles_for_analysis ~base_path analysis2 in
      check int "duplicate title detected" 1 (List.length dup1);
      check bool "duplicate titles memoized on cached analysis" true (dup1 == dup2);
      let idx1 =
        match Masc.Wiki_index_page.read ~base_path () with
        | Ok idx -> idx
        | Error (Masc.Wiki_index_page.Unavailable msg) -> fail msg
      in
      check int "index sees two pages and one duplicate" 2 idx1.pages_total;
      check int "index sees duplicate title" 1
        (List.length idx1.lint.duplicate_title_candidates);
      (* Append to log.md -> immediate reflection *)
      Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o644 log_path
        (fun oc ->
           output_string oc "## [2026-10-13 20:05] update r2 | alpha | codex | appended\n");
      let log_after =
        match Masc.Wiki_log_page.read ~limit:1 ~base_path () with
        | Ok l -> l
        | Error msg -> fail msg
      in
      check int "log total reflects append immediately" 3 log_after.total_lines;
      check int "limit:1 returns newest entry" 1 (List.length log_after.entries);
      (match log_after.entries with
       | first :: _ -> check int "newest entry is r2" 2 first.revision
       | [] -> fail "expected at least one log entry");
      (* Replace beta.md with a unique title -> immediate reflection *)
      replace_text beta_path
        (make_wiki_page ~title:"Distinct Beta Title" ~revision:1
           ~body:("See [alpha](alpha.md).\n" ^ sourced));
      let idx2 =
        match Masc.Wiki_index_page.read ~base_path () with
        | Ok idx -> idx
        | Error (Masc.Wiki_index_page.Unavailable msg) -> fail msg
      in
      check int "duplicate title clears immediately after page edit" 0
        (List.length idx2.lint.duplicate_title_candidates);
      (* Remove beta.md -> immediate reflection *)
      Sys.remove beta_path;
      let idx3 =
        match Masc.Wiki_index_page.read ~base_path () with
        | Ok idx -> idx
        | Error (Masc.Wiki_index_page.Unavailable msg) -> fail msg
      in
      check int "deleted page drops from index immediately" 1 idx3.pages_total)
;;

let () =
  run
    "wiki_lint"
    [ ( "sources", [ test_case "the Sources section" `Quick test_sources_section ] )
    ; ( "log"
      , [ test_case "the three fields" `Quick test_log_reads_the_three_fields
        ; test_case "the lines the journal writes" `Quick
            test_log_reads_the_lines_the_journal_writes
        ; test_case "an unknown action is counted, the rest read" `Quick
            test_log_counts_an_unknown_action_and_reads_the_rest
        ; test_case "a line that does not read is counted" `Quick
            test_log_counts_a_line_it_cannot_read
        ; test_case "a stamp that names no minute is counted" `Quick
            test_log_counts_a_stamp_that_names_no_minute
        ; test_case "the unfinished last piece is not a line" `Quick
            test_log_does_not_count_the_unfinished_last_piece
        ; test_case "empty log" `Quick test_log_empty_content_and_no_final_newline
        ] )
    ; ( "lint"
      , [ test_case "fixed wiki" `Quick test_fixed_wiki_findings
        ; test_case "orphan confirmed without unreadable pages" `Quick
            test_orphan_is_confirmed_without_unreadable_pages
        ; test_case "clean wiki" `Quick test_clean_wiki_has_no_findings
        ; test_case "unreadable link target is not broken" `Quick
            test_links_to_an_unreadable_page_are_not_broken
        ; test_case "self link and index do not count" `Quick
            test_self_link_and_index_do_not_count
        ; test_case "wiki embed counts toward incoming and self does not" `Quick
            test_wiki_embed_counts_toward_incoming_and_self_does_not
        ; test_case "embed lint findings and report fields" `Quick
            test_embed_lint_findings_and_report_fields
        ; test_case "hearsay only" `Quick test_hearsay_only
        ; test_case "node order does not matter" `Quick
            test_node_order_does_not_change_the_findings
        ; test_case "same graph, same output" `Quick test_same_graph_same_output
        ; test_case "one gap finding per page" `Quick test_revision_log_gap_is_one_finding_per_page
        ; test_case "no gap when the log matches" `Quick test_revision_log_gap_is_silent_when_the_log_matches
        ; test_case "no gap for a page that is not there" `Quick
            test_revision_log_gap_ignores_a_page_that_is_not_there
        ; test_case "a hole names the skipped line" `Quick
            test_revision_log_hole_finds_the_skipped_line
        ; test_case "no hole on a contiguous column" `Quick
            test_revision_log_hole_is_silent_on_a_contiguous_column
        ; test_case "no hole for a page that is not there" `Quick
            test_revision_log_hole_ignores_a_page_that_is_not_there
        ; test_case "a dropped line hides the column" `Quick
            test_revision_log_hole_is_silent_when_a_line_was_dropped
        ; test_case "the column does not start at r1" `Quick
            test_revision_log_hole_does_not_start_at_r1
        ; test_case "wiki page, log, lint, and index caches stay fresh" `Quick
            test_wiki_page_log_lint_and_index_caches_stay_fresh
        ] )
    ; ( "report"
      , [ test_case "the report carries the log counts and the gap" `Quick
            test_report_carries_the_log_counts_and_the_gap
        ; test_case "the report carries the hole" `Quick test_report_carries_the_hole
        ; test_case "the report says when the check is off" `Quick
            test_report_says_when_a_dropped_line_turned_the_hole_check_off
        ] )
    ]
;;
