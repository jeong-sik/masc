(** [masc://wiki/<topic>] resolves a topic against the wiki listing.

    The topic arrives from the client's URI. Before this suite it was
    concatenated onto the wiki directory and read, so [wiki/../<name>]
    reached a file outside the wiki directory. *)

let () = Masc.Server_startup_state.mark_state_ready ()

module Lib = Masc

open Alcotest

let test_dir () =
  let tmp = Filename.temp_file "masc_wiki_resource" "" in
  Sys.remove tmp;
  Unix.mkdir tmp 0o755;
  tmp
;;

let write path content =
  let oc = open_out path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc content)
;;

(* What [masc_wiki_create] needs beside the text a case is about. *)
let page_sources = "\n\n## Sources\n- url:https://example.org/page\n"

let read_resource state uri =
  let params = `Assoc [ "uri", `String uri ] in
  Lib.Mcp_server_eio_resource.handle_read_resource_eio
    ~sender:Masc_test_deps.operator_principal state (`Int 1) (Some params)
;;

(* The handler answers either with contents or with a JSON-RPC error, so a
   test that only checked for absence of the secret would also pass on an
   error envelope. Return the served text so each case can say which. *)
let served_text json =
  let open Yojson.Safe.Util in
  match json |> member "result" with
  | `Null -> None (* JSON-RPC errors omit result. *)
  | result ->
    (match result |> member "contents" with
     | `List (entry :: _) ->
       (match entry |> member "text" with `String s -> Some s | _ -> None)
     | _ -> None)
;;

let with_wiki ?(documents = []) f =
  let dir = test_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       let wiki_dir = Lib.Tool_wiki.wiki_root ~base_path:dir in
       Unix.mkdir (Filename.dirname wiki_dir) 0o755;
       Unix.mkdir wiki_dir 0o755;
       write (Filename.concat wiki_dir "topic.md") "# Topic\n\nin the wiki.\n";
       List.iter
         (fun (name, body) -> write (Filename.concat wiki_dir name) body)
         documents;
       (* A sibling of .masc/, reachable only by climbing out of the wiki. *)
       write (Filename.concat dir "outside.md") "NOT-A-WIKI-PAGE\n";
       Eio_main.run
       @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       let state = Lib.Mcp_server_eio.For_testing.create_state ~base_path:dir () in
       f state)
;;

let contains haystack needle =
  let n = String.length needle and h = String.length haystack in
  let rec go i = i + n <= h && (String.sub haystack i n = needle || go (i + 1)) in
  n = 0 || go 0
;;

let test_blocking_resource_io_uses_systhread () =
  Eio_main.run
  @@ fun _env ->
  match Lib.Mcp_server_eio_resource.For_testing.blocking_io_execution_context () with
  | Eio_guard.Non_eio -> ()
  | Eio_fiber -> fail "blocking resource I/O remained on the Eio fiber"
;;

let test_topic_in_the_wiki_is_served () =
  with_wiki (fun state ->
    match served_text (read_resource state "masc://wiki/topic") with
    | None -> fail "expected masc://wiki/topic to serve the document"
    | Some text ->
      check bool "serves the wiki page" true (contains text "in the wiki"))
;;

let test_topic_cannot_climb_out_of_the_wiki () =
  with_wiki (fun state ->
    let uri = "masc://wiki/../../outside" in
    let json = read_resource state uri in
    let open Yojson.Safe.Util in
    check (option string) "outside topic has no content" None (served_text json);
    check int "outside topic is a protocol error" (-32602)
      (json |> member "error" |> member "code" |> to_int);
    check string "outside topic error names the requested URI" uri
      (json |> member "error" |> member "data" |> member "uri" |> to_string))
;;

(* [wiki] without the separator is not a topic: [wikifoo] must not read as
   the topic [foo]. *)
let test_prefix_without_separator_is_not_a_topic () =
  with_wiki (fun state ->
    let json = read_resource state "masc://wikifoo" in
    let open Yojson.Safe.Util in
    let code = json |> member "error" |> member "code" in
    check bool "wikifoo is not a wiki resource" true (code = `Int (-32602)))
;;

let test_missing_topic_is_a_protocol_error () =
  with_wiki (fun state ->
    List.iter
      (fun uri ->
        let response = read_resource state uri in
        let open Yojson.Safe.Util in
        check (option string) (uri ^ " has no content") None (served_text response);
        check int (uri ^ " error code") (-32602)
          (response |> member "error" |> member "code" |> to_int);
        check string (uri ^ " error URI") uri
          (response |> member "error" |> member "data" |> member "uri" |> to_string))
      [ "masc://wiki/missing"; "masc://wiki/missing.json" ])
;;

(* A page can be listed and then fail to read: [list_pages] selects on the
   ".md" suffix alone, so a directory named like a page reaches the read and
   [load_file] raises [Sys_error] ("Is a directory"). The handler must answer
   with an error envelope instead of letting it escape, as the index and log
   branches already do — the [.mli] promises "Never raises". *)
let test_unreadable_page_answers_an_error_envelope () =
  with_wiki (fun state ->
    let base_path = (Lib.Mcp_server.workspace_config state).Lib.Workspace.base_path in
    let wiki_dir = Lib.Tool_wiki.wiki_root ~base_path in
    Unix.mkdir (Filename.concat wiki_dir "ghost.md") 0o755;
    List.iter
      (fun uri ->
        let response = read_resource state uri in
        check (option string) (uri ^ " has no content") None (served_text response);
        check int (uri ^ " error code") (-32602)
          Yojson.Safe.Util.(response |> member "error" |> member "code" |> to_int))
      [ "masc://wiki/ghost"; "masc://wiki/ghost.json" ])
;;

let test_missing_wiki_has_empty_json_index () =
  let dir = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
    Eio_main.run @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let state = Lib.Mcp_server_eio.For_testing.create_state ~base_path:dir () in
    let response = read_resource state "masc://wiki.json" in
    let body = Option.get (served_text response) |> Yojson.Safe.from_string in
    let open Yojson.Safe.Util in
    check int "empty document count" 0 (body |> member "count" |> to_int);
    check int "empty document list" 0 (body |> member "documents" |> to_list |> List.length))
;;

(* The resources read a page the way the wiki tools do. A document
   [masc_wiki_create] would write shows its source as the vocabulary word,
   not as a link; a document whose header does not read is named by filename
   with the tools' reason and is given no title, source, or fields the writer
   never writes. *)
let readable_document =
  "---\ntitle: Alpha Doc\nsummary: What alpha holds\nsource: research\nauthor: codex\n\
   created: 2026-09-22\nupdated: 2026-09-22\nrevision: 3\ntags: [alpha, keeper]\n---\nAlpha body\n"
;;

let url_source_document =
  "---\ntitle: Beta Doc\nsummary: What beta holds\nsource: https://example.com/beta\nauthor: codex\n\
   created: 2026-09-22\nrevision: 1\ntags: []\n---\nBeta body\n"
;;

let beta_reason =
  "source \"https://example.com/beta\" is not one of: direct_experience, research, \
   experiment, observation"
;;

let contract_documents =
  [ "alpha.md", readable_document; "beta.md", url_source_document ]
;;

let json_text state uri =
  match served_text (read_resource state uri) with
  | Some text -> Yojson.Safe.from_string text
  | None -> failf "expected %s to serve JSON" uri
;;

let keys = function
  | `Assoc fields -> List.map fst fields
  | _ -> fail "expected a JSON object"
;;

let document_named topic json =
  let open Yojson.Safe.Util in
  match
    List.find_opt
      (fun doc -> doc |> member "topic" = `String topic)
      (json |> member "documents" |> to_list)
  with
  | Some doc -> doc
  | None -> failf "no document %s in the JSON index" topic
;;

let test_markdown_index_follows_the_tool_contract () =
  with_wiki ~documents:contract_documents (fun state ->
    match served_text (read_resource state "masc://wiki") with
    | None -> fail "expected masc://wiki to serve the index"
    | Some text ->
      check bool "readable document shows its source word" true
        (contains text "- **Alpha Doc** -- `masc://wiki/alpha` (research) -- `alpha`, `keeper`");
      check bool "no source is drawn as a link" false (contains text "](");
      check bool "unknown source named by filename and reason" true
        (contains text ("- beta.md (" ^ beta_reason ^ ") -- `masc://wiki/beta`"));
      check bool "unknown-source document is given no title" false
        (contains text "**Beta Doc**");
      check bool "document without frontmatter named" true
        (contains text "- topic.md (no frontmatter) -- `masc://wiki/topic`"))
;;

let test_json_index_carries_written_fields_only () =
  with_wiki ~documents:contract_documents (fun state ->
    let json = json_text state "masc://wiki.json" in
    let alpha = document_named "alpha" json in
    check (list string) "readable document fields"
      [ "topic"; "title"; "summary"; "source"; "author"; "created"; "revision"; "tags"; "uri" ]
      (keys alpha);
    check string "source is the vocabulary word" "research"
      Yojson.Safe.Util.(alpha |> member "source" |> to_string);
    check string "summary is served" "What alpha holds"
      Yojson.Safe.Util.(alpha |> member "summary" |> to_string);
    check int "revision is served" 3
      Yojson.Safe.Util.(alpha |> member "revision" |> to_int);
    let beta = document_named "beta" json in
    check (list string) "unreadable document fields" [ "topic"; "unreadable"; "uri" ]
      (keys beta);
    check string "unreadable carries the reason" beta_reason
      Yojson.Safe.Util.(beta |> member "unreadable" |> to_string))
;;

let test_json_topic_of_an_unreadable_document () =
  with_wiki ~documents:contract_documents (fun state ->
    let json = json_text state "masc://wiki/beta.json" in
    check (list string) "fields" [ "topic"; "unreadable"; "content" ] (keys json);
    check string "content is served" "Beta body"
      Yojson.Safe.Util.(json |> member "content" |> to_string))
;;

(* A client that only lists resources cannot expand the [masc://wiki/{topic}]
   template, so the listing names each page itself and the log beside them. *)
let listed state =
  let base_path = (Lib.Mcp_server.workspace_config state).Lib.Workspace.base_path in
  Lib.Mcp_server_eio_resource.wiki_resources ~base_path
;;

let find_listed uri resources =
  List.find_opt
    (fun (resource : Lib.Mcp_server.mcp_resource) -> String.equal resource.uri uri)
    resources
;;

let test_pages_are_listed_with_title_and_summary () =
  with_wiki ~documents:contract_documents (fun state ->
    match find_listed "masc://wiki/alpha" (listed state) with
    | None -> fail "expected masc://wiki/alpha to be listed"
    | Some resource ->
      check (option string) "title is the page title" (Some "Alpha Doc") resource.title;
      check string "description is the page summary" "What alpha holds" resource.description;
      check string "pages are markdown" "text/markdown" resource.mime_type)
;;

let test_unreadable_page_is_listed_by_file_with_reason () =
  with_wiki ~documents:contract_documents (fun state ->
    match find_listed "masc://wiki/beta" (listed state) with
    | None -> fail "expected masc://wiki/beta to be listed"
    | Some resource ->
      check string "named by file" "beta.md" resource.name;
      (* [make_resource] titles a resource by its name when it has no title,
         so the file name stands in; no page title is invented for it. *)
      check (option string) "titled by its file name" (Some "beta.md") resource.title;
      check string "described by the reason" beta_reason resource.description)
;;

(* A page's body can be far larger than its header. The listing names it from
   the header and reports the whole file's size, which it takes from a stat
   rather than from reading the body (task-2309). *)
let test_large_page_is_listed_from_header_and_stat () =
  let header =
    "---\ntitle: Big Doc\nsummary: A body far larger than the header bound\n\
     source: research\nauthor: codex\ncreated: 2026-10-13\nrevision: 1\ntags: []\n---\n"
  in
  let body = "\n" ^ String.make 40000 'x' in
  with_wiki ~documents:[ "big.md", header ^ body ] (fun state ->
    match find_listed "masc://wiki/big" (listed state) with
    | None -> fail "expected masc://wiki/big to be listed"
    | Some resource ->
      check (option string) "title comes from the header" (Some "Big Doc") resource.title;
      check (option int) "size is the whole file, from a stat"
        (Some (String.length header + String.length body)) resource.size)
;;

(* A header longer than the read bound still parses: the listing falls back to
   the whole file rather than reporting the header unreadable. The summary
   alone is longer than the bound. *)
let test_header_longer_than_the_bound_still_parses () =
  let long_summary = String.make 9000 's' in
  let header =
    "---\ntitle: Long Doc\nsummary: " ^ long_summary
    ^ "\nsource: research\nauthor: codex\ncreated: 2026-10-13\nrevision: 1\ntags: []\n---\n"
  in
  with_wiki ~documents:[ "long.md", header ^ "body\n" ] (fun state ->
    (match find_listed "masc://wiki/long" (listed state) with
     | None -> fail "expected masc://wiki/long to be listed"
     | Some resource ->
       check (option string) "title comes from the whole header" (Some "Long Doc")
         resource.title);
    let base_path = (Lib.Mcp_server.workspace_config state).Lib.Workspace.base_path in
    match Lib.Tool_wiki.read_index_entries ~base_path with
    | Error detail -> fail ("read_index_entries failed: " ^ detail)
    | Ok entries ->
      let found =
        List.exists
          (function
            | Lib.Wiki_journal.Page { file = "long.md"; title = "Long Doc"; _ } -> true
            | Lib.Wiki_journal.Page _ | Lib.Wiki_journal.Unreadable _ -> false)
          entries
      in
      check bool "cached frontmatter falls back beyond 8 KiB prefix" true found)
;;

(* A file whose name is not a valid page topic would resolve to a different
   page or to nothing, so it must not become a listing row: every listed page
   URI reads back as the file it was made from. *)
let test_only_round_trippable_pages_are_listed () =
  let bad_name_documents =
    [ "notes.json.md", "# not a page\n"
    ; "release notes.md", "# not a page\n"
    ; "a?b.md", "# not a page\n"
    ; "a#b.md", "# not a page\n" ]
  in
  with_wiki ~documents:(bad_name_documents @ contract_documents) (fun state ->
    let resources = listed state in
    List.iter
      (fun file ->
        let uri = "masc://wiki/" ^ Filename.chop_suffix file ".md" in
        check bool (file ^ " is not listed") true
          (Option.is_none (find_listed uri resources)))
      [ "notes.json.md"; "release notes.md"; "a?b.md"; "a#b.md" ];
    List.iter
      (fun (resource : Lib.Mcp_server.mcp_resource) ->
        match served_text (read_resource state resource.uri) with
        | None -> fail ("listed uri does not serve: " ^ resource.uri)
        | Some _ -> ())
      resources)
;;

let test_log_is_listed_and_served_once_it_exists () =
  let log = "## [2026-10-13 10:00] create r1 | alpha | codex | first\n" in
  with_wiki ~documents:(("log.md", log) :: contract_documents) (fun state ->
    (match find_listed "masc://wiki/log" (listed state) with
     | None -> fail "expected masc://wiki/log to be listed"
     | Some resource ->
       check (option string) "log title" (Some "Wiki log") resource.title;
       check string "log is markdown" "text/markdown" resource.mime_type);
    match served_text (read_resource state "masc://wiki/log") with
    | None -> fail "expected the log to be served"
    | Some text -> check string "the log file is served as written" log text)
;;

(* The log is append-only and grows without bound, so an explicit read returns
   its tail, not the whole file (task-2309). The listing still reports the
   whole-file size, so a client can tell a tail from the whole. *)
let test_a_large_log_is_served_from_its_tail () =
  let line i =
    Printf.sprintf "## [2026-10-13 10:00] update r%d | alpha | codex | note %d\n" i i
  in
  let buffer = Buffer.create 131072 in
  for i = 1 to 3000 do
    Buffer.add_string buffer (line i)
  done;
  let log = Buffer.contents buffer in
  let full = String.length log in
  check bool "the fixture log exceeds the read bound" true (full > 65536);
  with_wiki ~documents:(("log.md", log) :: contract_documents) (fun state ->
    match served_text (read_resource state "masc://wiki/log") with
    | None -> fail "expected the log to be served"
    | Some served ->
      let served_len = String.length served in
      check bool "the tail is shorter than the file" true (served_len < full);
      check string "the tail is a suffix of the file"
        (String.sub log (full - served_len) served_len)
        served;
      check char "the tail starts at a line boundary" '\n' log.[(full - served_len) - 1];
      let last = line 3000 in
      let last_len = String.length last in
      check bool "the tail ends with the last line" true
        (served_len >= last_len
         && String.sub served (served_len - last_len) last_len = last))
;;

let test_log_is_neither_listed_nor_served_without_a_log_file () =
  with_wiki ~documents:contract_documents (fun state ->
    check bool "no log entry" true
      (Option.is_none (find_listed "masc://wiki/log" (listed state)));
    let response = read_resource state "masc://wiki/log" in
    check (option string) "no log content" None (served_text response);
    check int "a missing log is a protocol error" (-32602)
      Yojson.Safe.Util.(response |> member "error" |> member "code" |> to_int))
;;

(* [index.md] and [log.md] are the wiki's own files. The index has its own
   resource, [masc://wiki], so the file is not a page under a second URI. *)
let test_own_index_file_is_not_a_listed_page () =
  with_wiki ~documents:(("index.md", "# Wiki index\n") :: contract_documents) (fun state ->
    check bool "index.md is not listed as a page" true
      (Option.is_none (find_listed "masc://wiki/index" (listed state)));
    check (option string) "index.md is not served as a page" None
      (served_text (read_resource state "masc://wiki/index")))
;;

let test_missing_wiki_lists_nothing () =
  let dir = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
    Eio_main.run @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    check int "no wiki directory lists no resources" 0
      (List.length (Lib.Mcp_server_eio_resource.wiki_resources ~base_path:dir)))
;;

(* A regular file where the wiki directory belongs makes [list_pages] raise
   [Sys_error]. The resource reads answer the error envelope and the listing
   has no wiki pages, instead of the exception escaping resources/read or
   resources/list. *)
let with_file_as_wiki_root f =
  let dir = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
    let wiki_dir = Lib.Tool_wiki.wiki_root ~base_path:dir in
    Unix.mkdir (Filename.dirname wiki_dir) 0o755;
    write wiki_dir "not a directory\n";
    Eio_main.run @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let state = Lib.Mcp_server_eio.For_testing.create_state ~base_path:dir () in
    f state)
;;

let test_unlistable_wiki_root_answers_an_error_envelope () =
  with_file_as_wiki_root (fun state ->
    List.iter
      (fun uri ->
        let response = read_resource state uri in
        check (option string) (uri ^ " has no content") None (served_text response);
        check bool (uri ^ " is a JSON-RPC error") true
          (Yojson.Safe.Util.(response |> member "error") <> `Null))
      [ "masc://wiki"; "masc://wiki.json"; "masc://wiki/topic"; "masc://wiki/topic.json" ])
;;

let test_unlistable_wiki_root_lists_no_pages () =
  with_file_as_wiki_root (fun state ->
    check int "no wiki pages" 0 (List.length (listed state)))
;;

(* A symlink is no page anywhere. A page that is too large is one that does not
   open: every list names it, and nothing serves or indexes its text. *)
let test_symlinks_are_no_pages_and_an_oversized_page_does_not_open () =
  with_wiki ~documents:contract_documents (fun state ->
    let base_path = (Lib.Mcp_server.workspace_config state).Lib.Workspace.base_path in
    let wiki_dir = Lib.Tool_wiki.wiki_root ~base_path in
    let secret_outside = Filename.concat base_path "host-secret-file.txt" in
    write secret_outside "SECRET_HOST_CONTENT_DO_NOT_LEAK\n";
    let link_page = Filename.concat wiki_dir "leaked.md" in
    Unix.symlink secret_outside link_page;
    let link_log = Filename.concat wiki_dir "log.md" in
    Unix.symlink secret_outside link_log;
    let oversized_page = Filename.concat wiki_dir "huge.md" in
    write oversized_page (String.make (Lib.Tool_wiki.max_page_bytes + 1024) 'Z');
    (* 1. The lists of the Keeper tool and of the dashboard. *)
    let listed_paths = Lib.Tool_wiki.list_pages ~base_path in
    check bool "list_pages excludes symlink" false (List.mem link_page listed_paths);
    (match Lib.Tool_wiki.read_index_entries ~base_path with
     | Error detail -> fail detail
     | Ok entries ->
       check bool "the Keeper's list names the oversized page" true
         (List.exists
            (function
              | Lib.Wiki_journal.Unreadable { file; _ } -> String.equal file "huge.md"
              | Lib.Wiki_journal.Page _ -> false)
            entries));
    (match Lib.Wiki_pages.load ~base_path with
     | Error detail -> fail detail
     | Ok pages ->
       check bool "the dashboard's list names the oversized page" true
         (List.exists
            (function
              | Lib.Wiki_pages.Loaded_unreadable { file; _ } -> String.equal file "huge.md"
              | Lib.Wiki_pages.Loaded_readable _ -> false)
            pages));
    (* 2. Tool_wiki.read_page rejects symlink and oversized page directly. *)
    check bool "read_page rejects symlink" true
      (Result.is_error (Lib.Tool_wiki.read_page link_page));
    check bool "read_page rejects oversized page" true
      (Result.is_error (Lib.Tool_wiki.read_page oversized_page));
    (* 3. MCP resources know no symlink, and fail to read the oversized page. *)
    List.iter
      (fun (uri, code) ->
         let resp = read_resource state uri in
         check (option string) (uri ^ " serves no content") None (served_text resp);
         check int (uri ^ " returns its error") code
           Yojson.Safe.Util.(resp |> member "error" |> member "code" |> to_int))
      [ "masc://wiki/leaked", -32602
      ; "masc://wiki/leaked.json", -32602
      ; "masc://wiki/huge", -32603
      ; "masc://wiki/huge.json", -32603
      ; "masc://wiki/log", -32602
      ];
    (* 4. The resource list omits the symlinks and names the oversized page. *)
    let resources = listed state in
    check bool "symlinked page not listed" true
      (Option.is_none (find_listed "masc://wiki/leaked" resources));
    check bool "oversized page listed" true
      (Option.is_some (find_listed "masc://wiki/huge" resources));
    check bool "symlinked log not listed" true
      (Option.is_none (find_listed "masc://wiki/log" resources));
    (* 5. World_memory_curator wiki indexing never indexes symlinks or oversized files. *)
    (match Lib.World_memory_curator.sync_wiki_sync ~base_path ~now:10.0 () with
     | Error detail -> fail detail
     | Ok _ ->
       (match Lib.World_memory_snapshot.read ~base_path () with
        | Error err -> fail (Lib.World_memory_db.error_to_string err)
        | Ok { entries; _ } ->
          check bool "curator skipped symlink wiki page" false
            (List.exists
               (fun (e : Lib.World_memory_types.index_entry) ->
                  String.equal e.entry_id "wiki:leaked")
               entries);
          check bool "curator skipped oversized wiki page" false
            (List.exists
               (fun (e : Lib.World_memory_types.index_entry) ->
                  String.equal e.entry_id "wiki:huge")
               entries);
          check bool "curator still indexed valid regular wiki page" true
            (List.exists
               (fun (e : Lib.World_memory_types.index_entry) ->
                  String.equal e.entry_id "wiki:alpha")
               entries))))
;;

(* The curator prunes the entries of pages that are gone. A page that is there
   and does not open, or a wiki folder that does not list, is not a deleted
   page. The mode does not stop a superuser, who reads the page anyway. *)
let test_unreadable_pages_keep_their_index_entries () =
  with_wiki ~documents:contract_documents (fun state ->
    let base_path = (Lib.Mcp_server.workspace_config state).Lib.Workspace.base_path in
    let wiki_dir = Lib.Tool_wiki.wiki_root ~base_path in
    let sync () =
      Lib.World_memory_curator.sync_wiki_sync ~base_path ~now:10.0 ()
      |> Result.map (fun _ -> ())
    in
    let indexed () =
      match Lib.World_memory_snapshot.read ~base_path () with
      | Error err -> fail (Lib.World_memory_db.error_to_string err)
      | Ok { entries; _ } ->
        List.filter_map
          (fun (e : Lib.World_memory_types.index_entry) ->
             if e.kind = Wiki_page then Some e.entry_id else None)
          entries
        |> List.sort String.compare
    in
    check (result unit string) "the pages are indexed" (Ok ()) (sync ());
    check (list string) "one entry per page"
      [ "wiki:alpha"; "wiki:beta"; "wiki:topic" ] (indexed ());
    Unix.unlink (Filename.concat wiki_dir "topic.md");
    Unix.chmod (Filename.concat wiki_dir "alpha.md") 0o000;
    check (result unit string) "the readable pages are indexed" (Ok ()) (sync ());
    check (list string) "only the deleted page lost its entry"
      [ "wiki:alpha"; "wiki:beta" ] (indexed ());
    let moved = wiki_dir ^ "-moved" in
    Unix.rename wiki_dir moved;
    Unix.symlink moved wiki_dir;
    check bool "a folder that does not list is an error" true (Result.is_error (sync ()));
    check (list string) "and no entry is lost"
      [ "wiki:alpha"; "wiki:beta" ] (indexed ()))
;;

(* A search of shared memory names a page as it is now, without a restart. *)
let test_a_saved_page_is_in_the_world_index () =
  let dir = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir)
  @@ fun () ->
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs
  @@ fun () ->
  Eio.Switch.run
  @@ fun sw ->
  let updated = Eio.Condition.create () in
  let (_ : Lib.World_memory_curator.t) =
    Lib.World_memory.start_workspace_curator ~sw ~base_path:dir ~now:(fun () -> 10.0)
      ~on_updated:(fun (_ : Lib.World_memory_promotion.update) -> Eio.Condition.broadcast updated)
  in
  let ctx : Lib.Tool_wiki.context = { base_path = dir; agent_name = "alice" } in
  let call name args =
    match Lib.Tool_wiki.dispatch ctx ~name ~args:(`Assoc args) with
    | Some result when Tool_result.is_success result -> ()
    | Some result -> fail (Tool_result.message result)
    | None -> failf "%s not dispatched" name
  in
  let summary () =
    match Lib.World_memory_snapshot.read ~base_path:dir () with
    | Error error -> fail (Lib.World_memory_db.error_to_string error)
    | Ok { entries; _ } ->
      List.find_opt
        (fun (entry : Lib.World_memory_types.index_entry) ->
           String.equal entry.entry_id "wiki:tides")
        entries
      |> Option.map (fun (entry : Lib.World_memory_types.index_entry) -> entry.summary)
  in
  let indexed_as expected =
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
      Eio.Condition.loop_no_mutex updated (fun () ->
        if summary () = Some expected then Some () else None))
  in
  call "masc_wiki_create"
    [ "page", `String "tides"
    ; "title", `String "Tides"
    ; "summary", `String "When the pier floods"
    ; "source", `String "research"
    ; "body", `String ("Twice a day." ^ page_sources)
    ];
  indexed_as "When the pier floods";
  call "masc_wiki_update"
    [ "page", `String "tides"
    ; "base_revision", `Int 1
    ; "summary", `String "When the pier is dry"
    ; "note", `String "the other way round"
    ; "body", `String ("Twice a day." ^ page_sources)
    ];
  indexed_as "When the pier is dry"
;;

let test_symlinked_wiki_root_and_log_append_are_rejected () =
  (* Part A: symlinked .masc/wiki -> outside_dir is rejected by create, update,
     lint, wiki_resources, and masc://wiki/log without disclosing or writing to outside_dir. *)
  let dir = test_dir () in
  let outside_dir = test_dir () in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree dir;
      Fs_compat.remove_tree outside_dir)
    (fun () ->
       let outside_page = Filename.concat outside_dir "victim.md" in
       let victim_original =
         "---\n\
          title: Victim\n\
          summary: Secret outside page\n\
          source: observation\n\
          author: host\n\
          created: 2026-11-20\n\
          updated: 2026-11-20\n\
          revision: 1\n\
          tags: [host]\n\
          ---\n\
          OUTSIDE_SECRET_BODY_DO_NOT_DISCLOSE\n"
       in
       write outside_page victim_original;
       let outside_log = Filename.concat outside_dir "log.md" in
       write outside_log "## [2026-11-20 00:00] create r1 | victim | host | outside log\n";
       let masc_dir = Filename.concat dir ".masc" in
       Unix.mkdir masc_dir 0o755;
       Unix.symlink outside_dir (Filename.concat masc_dir "wiki");
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       let ctx : Lib.Tool_wiki.context = { base_path = dir; agent_name = "alice" } in
       let call_wiki name args =
         match Lib.Tool_wiki.dispatch ctx ~name ~args with
         | Some r -> r
         | None -> fail ("tool not dispatched: " ^ name)
       in
       let is_failed (r : Tool_result.result) =
         Option.is_some (Tool_result.failure_class r)
       in
       let create_res =
         call_wiki "masc_wiki_create"
           (`Assoc
              [ "page", `String "escaped"
              ; "title", `String "Escaped"
              ; "summary", `String "Should fail"
              ; "source", `String "observation"
              ; "body", `String ("attacker body" ^ page_sources)
              ])
       in
       check bool "masc_wiki_create rejects symlinked .masc/wiki" true (is_failed create_res);
       check bool "no page written into outside_dir" false
         (Sys.file_exists (Filename.concat outside_dir "escaped.md"));
       check bool "no .wiki.lock created inside outside_dir" false
         (Sys.file_exists (Filename.concat outside_dir ".wiki.lock"));
       let update_res =
         call_wiki "masc_wiki_update"
           (`Assoc
              [ "page", `String "victim"
              ; "base_revision", `Int 999
              ; "note", `String "probe"
              ; "body", `String "overwrite"
              ])
       in
       check bool "masc_wiki_update rejects symlinked .masc/wiki" true (is_failed update_res);
       check bool "masc_wiki_update error does not disclose outside page body" false
         (String_util.contains_substring (Yojson.Safe.to_string (Tool_result.to_json update_res))
            "OUTSIDE_SECRET_BODY_DO_NOT_DISCLOSE");
       check string "outside victim page unchanged" victim_original
         (In_channel.with_open_text outside_page In_channel.input_all);
       let lint_res = call_wiki "masc_wiki_lint" (`Assoc []) in
       check bool "masc_wiki_lint rejects symlinked .masc/wiki" true (is_failed lint_res);
       let resources = Lib.Mcp_server_eio_resource.wiki_resources ~base_path:dir in
       check int "wiki_resources lists 0 entries (including no log) for symlinked .masc/wiki"
         0 (List.length resources);
       let state = Lib.Mcp_server_eio.For_testing.create_state ~base_path:dir () in
       check (option string) "masc://wiki/log refused on symlinked .masc/wiki" None
         (served_text (read_resource state "masc://wiki/log")));
  (* Part B: inside a real .masc/wiki, dangling symlink at <page>.md is rejected by
     masc_wiki_create, and symlinked log.md -> outside_file cannot be appended to. *)
  let dir2 = test_dir () in
  let outside_dir2 = test_dir () in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree dir2;
      Fs_compat.remove_tree outside_dir2)
    (fun () ->
       let masc_dir = Filename.concat dir2 ".masc" in
       let wiki_dir = Filename.concat masc_dir "wiki" in
       Unix.mkdir masc_dir 0o755;
       Unix.mkdir wiki_dir 0o755;
       let outside_target = Filename.concat outside_dir2 "do-not-append.txt" in
       let original_target = "ORIGINAL_OUTSIDE_LOG_TARGET\n" in
       write outside_target original_target;
       Unix.symlink outside_target (Filename.concat wiki_dir "log.md");
       Unix.symlink (Filename.concat outside_dir2 "nonexistent.md")
         (Filename.concat wiki_dir "dangling.md");
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       let ctx : Lib.Tool_wiki.context = { base_path = dir2; agent_name = "alice" } in
       let call_wiki name args =
         match Lib.Tool_wiki.dispatch ctx ~name ~args with
         | Some r -> r
         | None -> fail ("tool not dispatched: " ^ name)
       in
       let is_failed (r : Tool_result.result) =
         Option.is_some (Tool_result.failure_class r)
       in
       let dangling_res =
         call_wiki "masc_wiki_create"
           (`Assoc
              [ "page", `String "dangling"
              ; "title", `String "Dangling"
              ; "summary", `String "Must reject dangling symlink"
              ; "source", `String "observation"
              ; "body", `String ("body" ^ page_sources)
              ])
       in
       check bool "masc_wiki_create rejects dangling symlink at page path" true
         (is_failed dangling_res);
       check bool "dangling symlink target was not created outside wiki" false
         (Sys.file_exists (Filename.concat outside_dir2 "nonexistent.md"));
       let create_with_symlink_log =
         call_wiki "masc_wiki_create"
           (`Assoc
              [ "page", `String "fresh"
              ; "title", `String "Fresh"
              ; "summary", `String "Log append must reject symlink"
              ; "source", `String "observation"
              ; "body", `String ("fresh body" ^ page_sources)
              ])
       in
       check bool "masc_wiki_create reports failure when log.md is a symlink" true
         (is_failed create_with_symlink_log);
       check string "symlinked log.md target outside wiki was NOT appended to"
         original_target
         (In_channel.with_open_text outside_target In_channel.input_all))
;;

(* Keepers write with these tools. The screens that show the Wiki follow the
   notice. *)
let test_a_page_a_tool_wrote_is_announced () =
  let dir = test_dir () in
  let id = "wiki-tool-writes" in
  Fun.protect
    ~finally:(fun () ->
      Lib.Sse.unsubscribe_external id;
      Fs_compat.remove_tree dir)
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       let heard = ref [] in
       Lib.Sse.subscribe_external ~may_read:(fun _ -> true) ~id
         ~callback:(fun (event : Lib.Sse.external_event) ->
           match event.ext_payload with
           | `Assoc fields ->
             (match List.assoc_opt "dataset" fields, List.assoc_opt "slug" fields with
              | Some (`String "wiki"), Some (`String page) -> heard := page :: !heard
              | _ -> ())
           | _ -> ())
         ();
       let ctx : Lib.Tool_wiki.context = { base_path = dir; agent_name = "alice" } in
       let create_fails page =
         match
           Lib.Tool_wiki.dispatch ctx ~name:"masc_wiki_create"
             ~args:
               (`Assoc
                  [ "page", `String page
                  ; "title", `String "Fresh"
                  ; "summary", `String "Written by a Keeper"
                  ; "source", `String "observation"
                  ; "body", `String ("body" ^ page_sources)
                  ])
         with
         | Some result -> Option.is_some (Tool_result.failure_class result)
         | None -> fail "tool not dispatched"
       in
       check bool "the first page is written" false (create_fails "first");
       check (list string) "it is announced" [ "first" ] !heard;
       check bool "a page that exists is refused" true (create_fails "first");
       check (list string) "a refusal is not announced" [ "first" ] !heard;
       let log = Filename.concat (Lib.Tool_wiki.wiki_root ~base_path:dir) "log.md" in
       Unix.unlink log;
       Unix.symlink (Filename.concat dir "elsewhere.md") log;
       check bool "a page without its log line is a failure" true (create_fails "second");
       check (list string) "the page is on disk, so it is announced"
         [ "second"; "first" ] !heard)
;;

let test_embed_tool_feedback_and_lint () =
  let dir = test_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       let png =
         "\137PNG\r\n\026\n\000\000\000\rIHDR\000\000\000\001\000\000\000\001\008\002\000\000\000\144wS\222"
       in
       let live_sha, live_url =
         match Lib.Keeper_chat_media_store.persist_result
                 ~base_dir:dir ~media_type:"image/png" ~data:png with
         | Ok (sha256, url) -> Agent_core_sha256.to_hex sha256, url
         | Error msg -> fail msg
       in
       let missing_sha = String.make 64 'f' in
       let raw_html_sha = String.make 64 '5' in
       let ctx : Lib.Tool_wiki.context = { base_path = dir; agent_name = "alice" } in
       let body =
         Printf.sprintf
           "![Live](%s)\n![[media: %s |Absent]]\n<img src=\"/api/v1/media/%s\" />\n## Sources\n- repo:jeong-sik/masc@0000000000000000000000000000000000000000:lib/tool_wiki.ml\n"
           live_url missing_sha raw_html_sha
       in
       let created =
         match
           Lib.Tool_wiki.dispatch ctx ~name:"masc_wiki_create"
             ~args:
               (`Assoc
                  [ "page", `String "media-report"
                  ; "title", `String "Media Report"
                  ; "summary", `String "Page with media embeds"
                  ; "source", `String "observation"
                  ; "body", `String body
                  ])
         with
         | Some r -> r
         | None -> fail "masc_wiki_create not dispatched"
       in
       check bool "create succeeded" true (Tool_result.is_success created);
       check bool "create warns about missing media" true
         (String_util.contains_substring (Tool_result.message created) missing_sha);
       check bool "create warns about raw html missing media" true
         (String_util.contains_substring (Tool_result.message created) raw_html_sha);
       check bool "create attaches media_refs metadata" true
         (Option.is_some (Tool_result.metadata created));
       let expected_meta =
         match Tool_result.metadata created with
         | Some (`Assoc fields) -> List.assoc_opt "media_refs" fields
         | _ -> None
       in
       check bool "create metadata carries all three media refs" true
         (expected_meta
          = Some
              (`List
                 (List.map
                    (fun s -> `String s)
                    (List.sort String.compare [ live_sha; missing_sha; raw_html_sha ]))));
       let lint_res =
         match Lib.Tool_wiki.dispatch ctx ~name:"masc_wiki_lint" ~args:(`Assoc []) with
         | Some r -> r
         | None -> fail "masc_wiki_lint not dispatched"
       in
       check bool "lint succeeded" true (Tool_result.is_success lint_res);
       check bool "lint reports broken_media_embed" true
         (String_util.contains_substring (Tool_result.message lint_res) "broken_media_embed"))
;;

let read_file_raw path =
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
    let len = in_channel_length ic in
    really_input_string ic len)
;;

let put_blob dir bytes =
  let store = Tool_blob_store.create ~base_path:dir in
  Agent_core_sha256.to_hex
    (Tool_blob_store.put_durable store ~bytes ~mime:"application/octet-stream").Tool_output.sha256
;;

let make_large_markdown ~marker =
  let prefix = "  \r\n# " ^ marker ^ "\r\n\r\n한국어 본문과 CRLF 줄바꿈을 보존합니다.\r\n" in
  let chunk = "paragraph " ^ marker ^ " — 정확히 보존되어야 하는 줄입니다.\r\n" in
  let buf = Buffer.create 72000 in
  Buffer.add_string buf prefix;
  while Buffer.length buf < 70000 do
    Buffer.add_string buf chunk
  done;
  Buffer.add_string buf page_sources;
  Buffer.add_string buf "마지막 줄(끝 개행 없음)";
  Buffer.contents buf
;;

let test_wiki_body_artifact_roundtrip_and_rejections () =
  let dir = test_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       let ctx : Lib.Tool_wiki.context = { base_path = dir; agent_name = "alice" } in
       let body_v1 = make_large_markdown ~marker:"alpha-v1" in
       let body_v2 = make_large_markdown ~marker:"beta-v2" in
       let bad_utf8 = "\xff\xfeinvalid-utf8" in
       let max_page_bytes = 512 * 1024 in
       let sha_v1 = put_blob dir body_v1 in
       let sha_v2 = put_blob dir body_v2 in
       let sha_bad = put_blob dir bad_utf8 in
       let sha_empty = put_blob dir "" in
       let sha_oversized = put_blob dir (String.make (max_page_bytes + 1) 'x') in
       let sha_rendered_overflow =
         put_blob dir
           (String.make (max_page_bytes - String.length page_sources) 'x' ^ page_sources)
       in
       let missing_sha = String.make 64 'a' in
       let dispatch ?(can_read_artifact_blob = true) name fields =
         match
           Lib.Tool_wiki.dispatch ~can_read_artifact_blob ctx ~name ~args:(`Assoc fields)
         with
         | Some r -> r
         | None -> failf "%s not dispatched" name
       in
       let sha256_hex s = Agent_core_sha256.hex s in
       let page_file = Lib.Tool_wiki.page_path ~base_path:dir "artifact-page" in
       let log_file = Filename.concat (Lib.Tool_wiki.wiki_root ~base_path:dir) "log.md" in
       (* Default dispatch denies body_artifact without leaking blob existence or mutating wiki. *)
       let unauthorized =
         dispatch
           ~can_read_artifact_blob:false
           "masc_wiki_create"
           [ "page", `String "artifact-page"
           ; "title", `String "Artifact Page"
           ; "summary", `String "Exact summary"
           ; "source", `String "observation"
           ; "body_artifact", `String sha_v1
           ]
       in
       check bool "unauthorized body_artifact is refused" false
         (Tool_result.is_success unauthorized);
       check bool "unauthorized body_artifact creates no page" false
         (Sys.file_exists page_file);
       check bool "unauthorized body_artifact creates no log" false
         (Sys.file_exists log_file);
       (* Pre-write rejections leave no page and no log. *)
       List.iter
         (fun (label, fields) ->
            let res = dispatch "masc_wiki_create" fields in
            check bool label false (Tool_result.is_success res);
            check bool (label ^ " creates no page") false (Sys.file_exists page_file);
            check bool (label ^ " creates no log") false (Sys.file_exists log_file))
         [ ( "create with both body and body_artifact"
           , [ "page", `String "artifact-page"
             ; "title", `String "Artifact Page"
             ; "summary", `String "Exact summary"
             ; "source", `String "observation"
             ; "body", `String "inline"
             ; "body_artifact", `String sha_v1
             ] )
         ; ( "create with neither body nor body_artifact"
           , [ "page", `String "artifact-page"
             ; "title", `String "Artifact Page"
             ; "summary", `String "Exact summary"
             ; "source", `String "observation"
             ] )
         ; ( "create with invalid digest"
           , [ "page", `String "artifact-page"
             ; "title", `String "Artifact Page"
             ; "summary", `String "Exact summary"
             ; "source", `String "observation"
             ; "body_artifact", `String "not-a-sha"
             ] )
         ; ( "create with missing artifact"
           , [ "page", `String "artifact-page"
             ; "title", `String "Artifact Page"
             ; "summary", `String "Exact summary"
             ; "source", `String "observation"
             ; "body_artifact", `String missing_sha
             ] )
         ; ( "create with invalid utf-8 artifact"
           , [ "page", `String "artifact-page"
             ; "title", `String "Artifact Page"
             ; "summary", `String "Exact summary"
             ; "source", `String "observation"
             ; "body_artifact", `String sha_bad
             ] )
         ; ( "create with empty body and body_artifact"
           , [ "page", `String "artifact-page"
             ; "title", `String "Artifact Page"
             ; "summary", `String "Exact summary"
             ; "source", `String "observation"
             ; "body", `String ""
             ; "body_artifact", `String sha_v1
             ] )
         ; ( "create with non-string body_artifact"
           , [ "page", `String "artifact-page"
             ; "title", `String "Artifact Page"
             ; "summary", `String "Exact summary"
             ; "source", `String "observation"
             ; "body_artifact", `Int 123
             ] )
         ; ( "create with empty artifact"
           , [ "page", `String "artifact-page"
             ; "title", `String "Artifact Page"
             ; "summary", `String "Exact summary"
             ; "source", `String "observation"
             ; "body_artifact", `String sha_empty
             ] )
         ; ( "create with oversized artifact"
           , [ "page", `String "artifact-page"
             ; "title", `String "Artifact Page"
             ; "summary", `String "Exact summary"
             ; "source", `String "observation"
             ; "body_artifact", `String sha_oversized
             ] )
         ; ( "create with oversized rendered page"
           , [ "page", `String "artifact-page"
             ; "title", `String "Artifact Page"
             ; "summary", `String "Exact summary"
             ; "source", `String "observation"
             ; "body_artifact", `String sha_rendered_overflow
             ] )
         ];
       (* Oversized rejection does not expose the internal tool_blobs path. *)
       let oversized_res =
         dispatch
           "masc_wiki_create"
           [ "page", `String "artifact-page"
           ; "title", `String "Artifact Page"
           ; "summary", `String "Exact summary"
           ; "source", `String "observation"
           ; "body_artifact", `String sha_oversized
           ]
       in
       check bool "oversized error hides tool_blobs path" false
         (String_util.contains_substring (Tool_result.message oversized_res) "tool_blobs");
       (* Create from ~70 KB artifact with body: null treated as absent. *)
       let created =
         dispatch
           "masc_wiki_create"
           [ "page", `String "artifact-page"
           ; "title", `String "Artifact Page"
           ; "summary", `String "Exact summary"
           ; "source", `String "observation"
           ; "body", `Null
           ; "body_artifact", `String sha_v1
           ]
       in
       check bool "create from artifact succeeded" true (Tool_result.is_success created);
       let raw_v1 = read_file_raw page_file in
       let read_v1 = Lib.Wiki_page.page_body raw_v1 in
       check int "v1 body byte length matches" (String.length body_v1) (String.length read_v1);
       check string "v1 body sha256 matches" (sha256_hex body_v1) (sha256_hex read_v1);
       check bool "v1 preserves lack of trailing LF" false (String.ends_with ~suffix:"\n" read_v1);
       let log_v1 = read_file_raw log_file in
       let prefix_v1 = "body_artifact:" ^ String.sub sha_v1 0 8 in
       check bool "v1 log records artifact prefix" true
         (String_util.contains_substring log_v1 prefix_v1);
       (match Lib.Wiki_page.parse_frontmatter raw_v1 with
        | Error _ -> fail "created page frontmatter must parse"
        | Ok fm ->
          check string "frontmatter summary stays clean" "Exact summary"
            (fm.summary :> string));
       (* Update from ~70 KB artifact v2. *)
       let updated =
         dispatch
           "masc_wiki_update"
           [ "page", `String "artifact-page"
           ; "base_revision", `Int 1
           ; "note", `String "replace with v2"
           ; "body_artifact", `String sha_v2
           ]
       in
       check bool "update from artifact succeeded" true (Tool_result.is_success updated);
       let raw_v2 = read_file_raw page_file in
       let read_v2 = Lib.Wiki_page.page_body raw_v2 in
       check int "v2 body byte length matches" (String.length body_v2) (String.length read_v2);
       check string "v2 body sha256 matches" (sha256_hex body_v2) (sha256_hex read_v2);
       let log_v2 = read_file_raw log_file in
       let prefix_v2 = "body_artifact:" ^ String.sub sha_v2 0 8 in
       check bool "v2 log records artifact prefix" true
         (String_util.contains_substring log_v2 prefix_v2);
       (* Failed updates (stale revision, both, neither, bad utf-8) leave page & log unchanged. *)
       List.iter
         (fun (label, fields) ->
            let res = dispatch "masc_wiki_update" fields in
            check bool label false (Tool_result.is_success res);
            check string (label ^ " preserves page") raw_v2 (read_file_raw page_file);
            check string (label ^ " preserves log") log_v2 (read_file_raw log_file))
         [ ( "update stale revision"
           , [ "page", `String "artifact-page"
             ; "base_revision", `Int 1
             ; "note", `String "stale"
             ; "body_artifact", `String sha_v1
             ] )
         ; ( "update both body and body_artifact"
           , [ "page", `String "artifact-page"
             ; "base_revision", `Int 2
             ; "note", `String "both"
             ; "body", `String "inline"
             ; "body_artifact", `String sha_v1
             ] )
         ; ( "update neither body nor body_artifact"
           , [ "page", `String "artifact-page"
             ; "base_revision", `Int 2
             ; "note", `String "neither"
             ] )
         ; ( "update invalid utf-8 artifact"
           , [ "page", `String "artifact-page"
             ; "base_revision", `Int 2
             ; "note", `String "bad utf8"
             ; "body_artifact", `String sha_bad
             ] )
         ; ( "update oversized rendered page"
           , [ "page", `String "artifact-page"
             ; "base_revision", `Int 2
             ; "note", `String "overflow"
             ; "body_artifact", `String sha_rendered_overflow
             ] )
         ; ( "update oversized inline body"
           , [ "page", `String "artifact-page"
             ; "base_revision", `Int 2
             ; "note", `String "inline overflow"
             ; "body", `String (String.make max_page_bytes 'x')
             ] )
         ];
       (* Inline body without trailing LF keeps the default trailing newline behavior. *)
       let inline_created =
         dispatch
           "masc_wiki_create"
           [ "page", `String "inline-page"
           ; "title", `String "Inline Page"
           ; "summary", `String "Inline summary"
           ; "source", `String "observation"
           ; "body", `String ("inline" ^ page_sources ^ "no trailing newline")
           ]
       in
       check bool "inline create succeeded" true (Tool_result.is_success inline_created);
       let inline_body =
         Lib.Tool_wiki.page_path ~base_path:dir "inline-page"
         |> read_file_raw
         |> Lib.Wiki_page.page_body
       in
       check string "inline body still ends with LF"
         ("inline" ^ page_sources ^ "no trailing newline\n")
         inline_body)
;;

let test_a_new_page_names_what_can_be_read_again () =
  let dir = test_dir () in
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let forget_board () =
    Lib.Board_dispatch.reset_for_test ();
    Lib.Board.reset_global_for_test ()
  in
  Fun.protect
    ~finally:(fun () ->
      forget_board ();
      Fs_compat.clear_fs ();
      Fs_compat.remove_tree dir)
  @@ fun () ->
  Masc_test_deps.with_workspace dir
  @@ fun () ->
  forget_board ();
  let ctx : Lib.Tool_wiki.context = { base_path = dir; agent_name = "alice" } in
  let written = ref 0 in
  let create sources =
    incr written;
    let page = Printf.sprintf "page-%d" !written in
    let result =
      match
        Lib.Tool_wiki.dispatch ctx ~name:"masc_wiki_create"
          ~args:
            (`Assoc
                [ "page", `String page
                ; "title", `String "Page"
                ; "summary", `String "One line"
                ; "source", `String "research"
                ; "body", `String ("text\n" ^ sources)
                ])
      with
      | Some result -> result
      | None -> fail "masc_wiki_create not dispatched"
    in
    let on_disk = Sys.file_exists (Lib.Tool_wiki.page_path ~base_path:dir page) in
    check bool "a page is on disk exactly when the call says so" (Tool_result.is_success result)
      on_disk;
    match Tool_result.failure_class result with
    | None -> "written"
    | Some Tool_result.Workflow_rejection -> "refused"
    | Some (_ : Tool_result.tool_failure_class) -> "failed"
  in
  let source line = "## Sources\n- " ^ line ^ "\n" in
  let expect outcome what sources = check string what outcome (create sources) in
  expect "refused" "no section" "";
  expect "refused" "only what somebody said" (source "said:bob");
  expect "refused" "one reference that reads beside one that does not"
    ("## Sources\n- url:https://example.org\n- artifact:/tmp/notes.txt\n");
  expect "written" "an address with a note" (source "url: https://example.org/a — read today");
  expect "written" "a file at a commit"
    (source ("repo:jeong-sik/masc@" ^ String.make 40 'a' ^ ":lib/tool_wiki.ml"));
  expect "failed" "a post while the Board is not loaded" (source "board:p-0");
  (match
     Lib.Board_dispatch.init_jsonl ~base_path:dir
       ~recipient_lookup:
         (Lib.Recipient_lookup.make (fun _ ->
            Ok (Result.to_option (Lib.Board.Agent_id.of_string "dave"))))
       ()
   with
   | Ok () -> ()
   | Error (Lib.Board_dispatch.Workspace_mismatch _ | Workspace_binding_refused _) ->
     fail "the Board did not start");
  let post visibility =
    match
      Lib.Board_dispatch.create_post ~author:"carol" ~title:"post" ~content:"@dave a finding"
        ~post_kind:Lib.Board.Human_post ~visibility ()
    with
    | Ok post -> source ("board:" ^ Lib.Board.Post_id.to_string post.id)
    | Error error -> fail (Lib.Board.Post_publication_failure.to_string error)
  in
  expect "refused" "a post nobody wrote" (source "board:p-0");
  expect "refused" "a post only its recipient can read" (post Lib.Board.Direct);
  expect "written" "a post everybody can read" (post Lib.Board.Internal);
  let artifact =
    let published =
      let open Result.Syntax in
      let* request =
        Lib.Published_artifact.request_of_json
          (`Assoc
              [ "title", `String "Report"
              ; "summary", `String "One line"
              ; "format", `String "markdown"
              ; "content", `String "report"
              ])
      in
      Lib.Published_artifact_store.publish ~base_path:dir ~author:"carol" request
      |> Result.map_error Lib.Published_artifact_store.error_message
    in
    match published with
    | Ok ((artifact : Lib.Published_artifact.t), (_ : Lib.Published_artifact.revision)) ->
      artifact.id
    | Error detail -> fail detail
  in
  expect "written" "a published revision" (source ("artifact:" ^ artifact ^ "@1"));
  expect "refused" "a revision not published yet" (source ("artifact:" ^ artifact ^ "@2"));
  expect "refused" "an artifact nobody published"
    (source ("artifact:artifact-" ^ String.make 32 'f' ^ "@1"))
;;

let () =
  run
    "wiki_resource_topic"
    [ ( "document contract"
      , [ test_case
            "a new page names what can be read again"
            `Quick
            test_a_new_page_names_what_can_be_read_again
        ; test_case
            "a saved page is in the world index"
            `Quick
            test_a_saved_page_is_in_the_world_index
        ; test_case
            "markdown index follows the tool contract"
            `Quick
            test_markdown_index_follows_the_tool_contract
        ; test_case
            "body_artifact round-trip preserves exact bytes and rejects bad inputs"
            `Quick
            test_wiki_body_artifact_roundtrip_and_rejections
        ; test_case
            "JSON index carries written fields only"
            `Quick
            test_json_index_carries_written_fields_only
        ; test_case
            "JSON topic of an unreadable document"
            `Quick
            test_json_topic_of_an_unreadable_document
        ] )
    ; ( "topic resolution"
      , [ test_case "a topic in the listing is served" `Quick test_topic_in_the_wiki_is_served
        ; test_case
            "blocking resource I/O uses a system thread"
            `Quick
            test_blocking_resource_io_uses_systhread
        ; test_case
            "a topic cannot climb out of the wiki directory"
            `Quick
            test_topic_cannot_climb_out_of_the_wiki
        ; test_case
            "wiki without a separator is not a topic"
            `Quick
            test_prefix_without_separator_is_not_a_topic
        ; test_case "missing topic is a protocol error" `Quick test_missing_topic_is_a_protocol_error
        ; test_case "missing wiki has an empty JSON index" `Quick test_missing_wiki_has_empty_json_index
        ; test_case
            "an unreadable page answers an error envelope"
            `Quick
            test_unreadable_page_answers_an_error_envelope
        ; test_case
            "symlinks and oversized pages are rejected across wiki, MCP, and world curator"
            `Quick
            test_symlinks_are_no_pages_and_an_oversized_page_does_not_open
        ; test_case
            "unreadable pages keep their index entries"
            `Quick
            test_unreadable_pages_keep_their_index_entries
        ; test_case
            "symlinked wiki root and symlinked log.md append are rejected"
            `Quick
            test_symlinked_wiki_root_and_log_append_are_rejected
        ; test_case
            "a page a tool wrote is announced"
            `Quick
            test_a_page_a_tool_wrote_is_announced
        ; test_case
            "wiki media_refs GC collector and embed tool feedback"
            `Quick
            test_embed_tool_feedback_and_lint
        ] )
    ; ( "listing"
      , [ test_case
            "pages are listed with title and summary"
            `Quick
            test_pages_are_listed_with_title_and_summary
        ; test_case
            "an unreadable page is listed by file with the reason"
            `Quick
            test_unreadable_page_is_listed_by_file_with_reason
        ; test_case
            "a large page is listed from its header and a stat"
            `Quick
            test_large_page_is_listed_from_header_and_stat
        ; test_case
            "a header longer than the read bound still parses"
            `Quick
            test_header_longer_than_the_bound_still_parses
        ; test_case
            "only round-trippable pages are listed"
            `Quick
            test_only_round_trippable_pages_are_listed
        ; test_case
            "the log is listed and served once it exists"
            `Quick
            test_log_is_listed_and_served_once_it_exists
        ; test_case
            "the log is neither listed nor served without a log file"
            `Quick
            test_log_is_neither_listed_nor_served_without_a_log_file
        ; test_case
            "a large log is served from its tail"
            `Quick
            test_a_large_log_is_served_from_its_tail
        ; test_case
            "the index file is not a listed page"
            `Quick
            test_own_index_file_is_not_a_listed_page
        ; test_case "a missing wiki lists nothing" `Quick test_missing_wiki_lists_nothing
        ; test_case
            "an unlistable wiki root lists no pages"
            `Quick
            test_unlistable_wiki_root_lists_no_pages
        ; test_case
            "an unlistable wiki root answers an error envelope"
            `Quick
            test_unlistable_wiki_root_answers_an_error_envelope
        ] )
    ]
;;
