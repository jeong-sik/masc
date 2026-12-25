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
  media_refs : string list;
  missing_media_refs : string list;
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

let validation ?(kind : validation_kind = Validation_failed) field message =
  Validation_failed { kind; field; message }

let conflict ?current_sha256 ?current_revision message =
  Conflict_cas { message; current_sha256; current_revision }

let today_line now =
  let tm = Unix.localtime now in
  Wiki_page.Line.of_calendar_date
    ~year:(tm.tm_year + 1900)
    ~month:(tm.tm_mon + 1)
    ~day:tm.tm_mday

let parse_line_field ~field value =
  Wiki_page.Line.of_string value
  |> Result.map_error (function
       | Wiki_page.Line.Blank -> field, Printf.sprintf "%s must not be blank" field
       | Wiki_page.Line.Spans_lines ->
         field, Printf.sprintf "%s must be a single line" field
       | Wiki_page.Line.Outer_whitespace ->
         field, Printf.sprintf "%s must not start or end with whitespace" field)

let parse_tags = function
  | None -> Ok None
  | Some items ->
    let rec loop acc = function
      | [] -> Ok (Some (List.rev acc))
      | raw :: rest ->
        (match Wiki_page.Tag.of_string raw with
         | Ok tag -> loop (tag :: acc) rest
         | Error problem ->
           let reason =
             match problem with
             | Wiki_page.Tag.Not_a_line Wiki_page.Line.Blank -> "must not be blank"
             | Wiki_page.Tag.Not_a_line Wiki_page.Line.Spans_lines -> "must not span lines"
             | Wiki_page.Tag.Not_a_line Wiki_page.Line.Outer_whitespace ->
               "must not have outer whitespace"
             | Wiki_page.Tag.Has_comma -> "must not contain a comma"
           in
           Error ("tags", Printf.sprintf "invalid tag %S: %s" raw reason))
    in
    loop [] items

let validate_request ~actor request =
  let open Result.Syntax in
  let* tags = parse_tags request.tags in
  let* author_line =
    let clean = String.trim actor in
    parse_line_field ~field:"actor" (if String.equal clean "" then "operator" else clean)
  in
  let* title_line =
    match request.title with
    | None -> Ok None
    | Some value -> Result.map Option.some (parse_line_field ~field:"title" value)
  in
  let* summary_line =
    match request.summary with
    | None -> Ok None
    | Some value -> Result.map Option.some (parse_line_field ~field:"summary" value)
  in
  let* note_line =
    match request.note with
    | None -> parse_line_field ~field:"note" "updated via HTTP API"
    | Some value -> parse_line_field ~field:"note" value
  in
  if String.equal request.body ""
  then Error ("body", "body is required and must not be empty")
  else Ok (author_line, title_line, summary_line, tags, note_line)

let finish_save ~config ~root ~now ~action ~slug ~revision ~before_sha256 ~rendered
    ~frontmatter ~updated
    ~(author_line : Wiki_page.Line.t)
    ~(journal_note : Wiki_page.Line.t)
    ~body =
  let base_path = config.Workspace.base_path in
  let journal_action =
    match action with
    | Created -> Wiki_journal.Created
    | Updated -> Wiki_journal.Updated
  in
  let log_line =
    Wiki_journal.log_line
      ~time:(Unix.localtime now)
      ~action:journal_action ~revision ~page:slug
      ~author:(author_line :> string) ~note:(journal_note :> string)
  in
  let log_warning =
    match Wiki_journal.append_log ~wiki_root:root log_line with
    | Ok () -> None
    | Error msg -> Some ("log.md append failed: " ^ msg)
  in
  let index_warning =
    match Tool_wiki.read_index_entries ~base_path with
    | Error msg -> Some ("index scan failed: " ^ msg)
    | Ok entries ->
      (match Wiki_journal.write_index ~wiki_root:root entries with
       | Ok () -> None
       | Error msg -> Some ("index.md write failed: " ^ msg))
  in
  let sha256 = Agent_core_sha256.digest_string rendered in
  let audit_action =
    match action with
    | Created -> "wiki_create"
    | Updated -> "wiki_update"
  in
  let before_fields =
    match before_sha256 with
    | None -> []
    | Some value -> [ "before_sha256", `String (Agent_core_sha256.to_hex value) ]
  in
  Audit_log.log_action
    config ~agent_id:(author_line :> string) ~action:(Audit_log.Custom audit_action)
    ~details:
      (`Assoc
        ([ "slug", `String slug; "revision", `Int revision
         ; "after_sha256", `String (Agent_core_sha256.to_hex sha256) ]
         @ before_fields))
    ~outcome:Audit_log.Success ();
  let () =
    match Sse.broadcast_to ~about:Sse_about.Workspace Sse.Observers
      (`Assoc
        [ "type", `String "tui_v2_dataset_changed"
        ; "dataset", `String "wiki"
        ; "slug", `String slug
        ; "revision", `Int revision
        ; "ts_unix", `Float (Time_compat.now ())
        ])
  with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Log.Server.warn "wiki dataset broadcast skipped: %s" (Printexc.to_string exn)
  in
  let media_refs, missing_media_refs =
    Wiki_link.page_media_references body
    |> Workspace_media.check_references ~base_path
  in
  let media_warning =
    match missing_media_refs with
    | [] -> None
    | missing ->
      Some ("referenced workspace media not found in store: " ^ String.concat ", " missing)
  in
  let warnings = List.filter_map Fun.id [ log_warning; index_warning; media_warning ] in
  Saved {
    action;
    slug;
    revision;
    sha256;
    frontmatter;
    updated;
    media_refs;
    missing_media_refs;
    warnings;
  }

let save ?(now = Time_compat.now ()) ~config ~actor ~slug request =
  let base_path = config.Workspace.base_path in
  match Wiki_page_name.validate_page_name slug with
  | Error err ->
    validation ~kind:Invalid_param (Some "slug")
      (Wiki_page_name.page_name_error_to_string slug err)
  | Ok valid_slug ->
    (match validate_request ~actor request with
     | Error (field, message) -> validation (Some field) message
     | Ok (author_line, title_line, summary_line, tags, note_line) ->
       let root = Tool_wiki.wiki_root ~base_path in
       (match Fs_compat.mkdir_p root with
        | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
        | exception exn -> Unavailable ("wiki directory error: " ^ Printexc.to_string exn)
        | () ->
          let lock_path = Filename.concat root ".wiki.lock" in
          (match
             File_lock_eio.with_durable_lock ~lock_path (fun () ->
               let path = Tool_wiki.page_path ~base_path valid_slug in
               let exists = Sys.file_exists path in
               if exists
               then (
                 match Wiki_pages.read_file_safe path with
                 | Error msg -> Unavailable msg
                 | Ok current_raw ->
                   let current_sha = Agent_core_sha256.digest_string current_raw in
                   (match Wiki_page.parse_frontmatter current_raw with
                    | Error err ->
                      Unavailable
                        ("existing page frontmatter is unreadable: "
                         ^ Wiki_page.frontmatter_error_to_string err)
                    | Ok current_fm ->
                      let cas_provided =
                        Option.is_some request.expected_sha256
                        || Option.is_some request.expected_revision
                      in
                      let cas_ok =
                        cas_provided
                        && (match request.expected_sha256 with
                            | None -> true
                            | Some expected -> Agent_core_sha256.equal expected current_sha)
                        && (match request.expected_revision with
                            | None -> true
                            | Some expected -> expected = current_fm.revision)
                      in
                      if not cas_ok
                      then
                        conflict ~current_sha256:current_sha
                          ~current_revision:current_fm.revision
                          (if cas_provided
                           then "wiki page changed since last read"
                           else
                             "expected_sha256 or expected_revision is required when updating an existing wiki page")
                      else (
                        match request.source with
                        | Some source when source <> current_fm.source ->
                          validation (Some "source") "source cannot change on update"
                        | Some _ | None ->
                          let next_rev = current_fm.revision + 1 in
                          let updated = today_line now in
                          let next_fm =
                            { current_fm with
                              title = Option.value title_line ~default:current_fm.title
                            ; summary = Option.value summary_line ~default:current_fm.summary
                            ; revision = next_rev
                            ; tags = Option.value tags ~default:current_fm.tags
                            }
                          in
                          let rendered = Wiki_page.render_page next_fm ~updated ~body:request.body in
                          (match Fs_compat.save_file_atomic path rendered with
                           | Error msg -> Unavailable ("atomic write failed: " ^ msg)
                           | Ok () ->
                             finish_save ~config ~root ~now ~action:Updated ~slug:valid_slug
                               ~revision:next_rev ~before_sha256:(Some current_sha) ~rendered
                               ~frontmatter:next_fm ~updated ~author_line
                               ~journal_note:note_line ~body:request.body))))
               else (
                 match request.expected_sha256, request.expected_revision with
                 | Some _, _ | _, Some _ ->
                   conflict "cannot supply expected_sha256 or expected_revision when creating a new page"
                 | None, None ->
                   (match title_line, summary_line, request.source with
                    | None, _, _ -> validation (Some "title") "title is required when creating a new page"
                    | _, None, _ -> validation (Some "summary") "summary is required when creating a new page"
                    | _, _, None -> validation (Some "source") "source is required when creating a new page"
                    | Some title, Some summary, Some source ->
                      let updated = today_line now in
                      let frontmatter =
                        { Wiki_page.title
                        ; summary
                        ; source
                        ; author = author_line
                        ; created = updated
                        ; revision = 1
                        ; tags = Option.value tags ~default:[]
                        }
                      in
                      let rendered = Wiki_page.render_page frontmatter ~updated ~body:request.body in
                      (match Fs_compat.save_file_atomic path rendered with
                       | Error msg -> Unavailable ("atomic write failed: " ^ msg)
                       | Ok () ->
                         finish_save ~config ~root ~now ~action:Created ~slug:valid_slug
                           ~revision:1 ~before_sha256:None ~rendered ~frontmatter
                           ~updated ~author_line ~journal_note:summary ~body:request.body))))
           with
           | Ok outcome -> outcome
           | Error err ->
             Unavailable
               ("wiki lock failed: " ^ File_lock_eio.durable_lock_error_to_string err))))
