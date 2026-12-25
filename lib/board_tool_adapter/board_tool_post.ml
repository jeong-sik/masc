open Masc_board_handlers


(** Board_tool_post — post-lifecycle handlers (create / list / get /
    comment_add). *)

open Tool_args

(* Handlers in this module return the typed
   [Tool_result.result] variant directly. *)

let attachment_error ~tool_name ~start_time error : Tool_result.result =
  let class_ =
    match error with
    | Board_tool_attachment.Artifact_read_failed _ -> Tool_result.Runtime_failure
    | Board_tool_attachment.Raw_meta_attachments
    | Board_tool_attachment.Attachments_not_array
    | Board_tool_attachment.Duplicate_attachments
    | Board_tool_attachment.Entry_not_object _
    | Board_tool_attachment.Invalid_entry_fields _
    | Board_tool_attachment.Invalid_kind _
    | Board_tool_attachment.Invalid_name _
    | Board_tool_attachment.Invalid_url _
    | Board_tool_attachment.Invalid_sha256 _
    | Board_tool_attachment.Missing_artifact _
    | Board_tool_attachment.Invalid_artifact_reference _
    | Board_tool_attachment.Youtube_requires_url _
    | Board_tool_attachment.Artifact_too_large _ ->
      Tool_result.Workflow_rejection
  in
  Tool_result.make_err
    ~tool_name
    ~class_
    ~effect_disposition:Tool_result.Proven_pre_effect
    ~start_time
    (Board_tool_attachment.error_to_string error)
;;

(* #39448: post and comment share one body/content rule. [body] wins over
   [content] when both are present, and an absent pair reads as "". This was
   three copies (create, update, comment); the comment copy accepted only
   [content], so a caller that sent [body] -- the field masc_board_post and
   masc_board_post_update already take -- was refused. *)
let body_or_content_arg args =
  match get_string_opt args "body" with
  | Some value -> value
  | None -> get_string args "content" ""
;;

(* What a post write answers with. The writer sent the text and the meta in
   this very call, and the board stores them, so the answer names the post and
   leaves [body] and [meta] out, as [comment_acknowledgement] does for a
   comment. In the tool-call ledger of 2026-11-21 to 11-28 the answers of 357
   successful masc_board_post calls came to 1,334,612 bytes for 574,262 bytes
   of text sent.

   [meta] is also where an attachment named by digest is stored, as a
   normalized artifact reference. A result that carries one must carry a
   result manifest ([Tool_projection.project_result]), and this answer never
   had one: the six posts Keepers wrote with such an attachment in 2026-11
   were stored, and each was then reported to its Keeper as "tool output
   artifact storage failed". The board row holds the reference; the answer
   does not repeat it. *)
let post_acknowledgement (post : Board.post) =
  match Board.post_to_yojson post with
  | `Assoc fields ->
    let fields = fields |> List.remove_assoc "body" |> List.remove_assoc "meta" in
    `Assoc (("created_at_iso", `String (Board_tool_format.format_timestamp_absolute post.created_at)) :: fields)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as other ->
    other
;;

(* Attachment syntax is checked first, like any other argument. Artifact bytes
   are read last, after every check that needs no I/O, so a post that is going
   to be rejected for its title, author or post_kind reads no blob. *)
type post_creation_progress =
  | Before_creation
  | Creation_started
  | Creation_committed of Board.post_creation
  | Creation_failed of Board.Post_publication_failure.t

let parse_and_promote_attachment_ids ~base_path args : (string list, string) result =
  let open Result.Syntax in
  let fields =
    match args with
    | `Assoc fields -> fields
    | _ -> []
  in
  match List.assoc_opt "attachment_ids" fields with
  | None | Some `Null -> Ok []
  | Some (`List items) ->
    let store = Attachment_store.create ~base_path in
    let rec loop seen acc = function
      | [] -> Ok (List.rev acc)
      | `String raw :: rest ->
        let id = String.trim raw in
        let* _sha =
          Attachment_store.parse_id id
          |> Result.map_error (fun detail ->
               Printf.sprintf "invalid attachment_id %S: %s" id detail)
        in
        if List.exists (String.equal id) seen
        then loop seen acc rest
        else
          let* () =
            match Attachment_store.get_meta store ~id with
            | Ok (Some _) ->
              (match Attachment_store.promote_to_durable store ~id with
               | Ok (Some _) -> Ok ()
               | Ok None -> Error (Printf.sprintf "attachment_id %S not found" id)
               | Error err ->
                 Error
                   (Printf.sprintf
                      "failed to promote attachment_id %S: %s"
                      id
                      (Attachment_store.get_error_to_string err)))
            | Ok None -> Error (Printf.sprintf "attachment_id %S not found in attachment store" id)
            | Error err ->
              Error
                (Printf.sprintf
                   "failed to verify attachment_id %S: %s"
                   id
                   (Attachment_store.get_error_to_string err))
          in
          loop (id :: seen) (id :: acc) rest
      | _ :: _ -> Error "attachment_ids must be an array of canonical att_<64hex> strings"
    in
    loop [] [] items
  | Some _ -> Error "attachment_ids must be an array of canonical att_<64hex> strings"
;;

let handle_post_create ?origin ~tool_name ~start_time args : Tool_result.result =
  let progress = ref Before_creation in
  try
  match Board_tool_attachment.parse_args args with
  | Error error -> attachment_error ~tool_name ~start_time error
  | Ok attachment_entries ->
  let title = get_string_opt args "title" in
  (* Reject empty or whitespace-only titles. *)
  match title with
  | Some t when String.equal (String.trim t) "" ->
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      ~start_time
      "Title must not be empty or whitespace-only"
  | _ ->
    let body_arg = get_string_opt args "body" in
    let raw_content = body_or_content_arg args in
    let sources = Board_tool_format.source_entries_arg args in
    let content =
      match sources with
      | Some entries when not (String.equal (String.trim raw_content) "") ->
        raw_content ^ Board_tool_format.sources_footer entries
      | _ -> raw_content
    in
    let body = Option.map (fun _ -> content) body_arg in
    let author = get_string_opt args "author" |> Option.map String.trim in
    (* One exhaustive match replaces the [if Option.is_none …] guard plus the
       [None] arm that guard made unreachable. *)
    match author with
    | None | Some "" | Some "anonymous" ->
      Tool_result.make_err
        ~tool_name
        ~class_:Tool_result.Workflow_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        ~start_time
        "author is required"
    | Some author ->
      let ttl_hours = get_int args "ttl_hours" Board.Limits.default_ttl_hours in
      let hearth = get_string_opt args "hearth" in
      let thread_id = get_string_opt args "thread_id" in
      let raw_post_kind = get_string_opt args "post_kind" in
      match Board_tool_format.parse_visibility_arg ~default:Board.Internal args with
      | Error msg ->
        Tool_result.make_err
          ~tool_name
          ~class_:Tool_result.Workflow_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
          ~start_time
          msg
      | Ok visibility ->
        match Board_tool_handlers.resolve_board_post_kind raw_post_kind with
      | Error msg ->
        Tool_result.make_err
          ~tool_name
          ~class_:Tool_result.Workflow_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect
          ~start_time
          msg
      | Ok post_kind ->
        match
          Board_tool_attachment.resolve
            ~base_path:(Env_config_core.base_path ())
            ~max_artifact_bytes:Tool_blob_store.max_served_bytes
            attachment_entries
        with
        | Error error -> attachment_error ~tool_name ~start_time error
        | Ok attachments ->
        match
          parse_and_promote_attachment_ids
            ~base_path:(Env_config_core.base_path ())
            args
        with
        | Error detail ->
          Tool_result.make_err
            ~tool_name
            ~class_:Tool_result.Workflow_rejection
            ~effect_disposition:Tool_result.Proven_pre_effect
            ~start_time
            detail
        | Ok attachment_ids ->
        let meta_json =
          match sources with
          | Some entries ->
            Board_tool_format.merge_sources_into_meta
              (Board_tool_format.normalize_board_post_meta ~attachments args)
              entries
          | None -> Board_tool_format.normalize_board_post_meta ~attachments args
        in
        progress := Creation_started;
        (match
           Board_dispatch.create_post_with_unresolved
             ~author
             ~content
             ?title
             ?body
             ~post_kind
             ?meta_json
             ~visibility
             ~ttl_hours
             ?hearth
             ?thread_id
             ?origin
             ~attachment_ids
             ()
         with
         | Ok (creation : Board.post_creation) ->
              (* Capture the typed receipt before any response projection. *)
              progress := Creation_committed creation;
              let json =
                Board_tool_format.with_unresolved
                  (post_acknowledgement creation.post) creation.unresolved
              in
              Tool_result.make_ok ~tool_name ~start_time ~data:json ()
         | Error failure ->
           progress := Creation_failed failure;
           Board_tool_format.error_of_post_publication_failure
             ~tool_name ~start_time failure)
  with
  | (Eio.Cancel.Cancelled _ | Eio.Time.Timeout | Out_of_memory
    | Stack_overflow | Sys.Break) as exn ->
    Printexc.raise_with_backtrace exn (Printexc.get_raw_backtrace ())
  | exn ->
    let module Failure = Board.Post_publication_failure in
    let failure =
      match !progress with
      | Before_creation -> Failure.before_effect (Failure.Raised exn)
      | Creation_started -> Failure.unknown (Failure.Raised exn)
      | Creation_committed creation ->
        Failure.after_commit creation (Failure.Raised exn)
      | Creation_failed failure ->
        Failure.with_cause failure (Failure.Raised exn)
    in
    Board_tool_format.error_of_post_publication_failure
      ~tool_name ~start_time failure
;;

let handle_post_edit ~tool_name ~start_time args : Tool_result.result =
  let post_id = get_string args "post_id" "" in
  (* Mirror create's body/content handling and let [body] win over [content]. *)
  let body_arg = get_string_opt args "body" in
  let raw_content = body_or_content_arg args in
  let content = raw_content in
  let body = Option.map (fun _ -> content) body_arg in
  (* A blank/absent title means "re-derive from the new body"; only a non-empty
     title overrides. *)
  let title =
    match get_string_opt args "title" with
    | Some t when not (String.equal (String.trim t) "") -> Some t
    | _ -> None
  in
  (* Parse [author] into a validated editor string at the boundary instead of
     carrying a [string option] and defaulting at the call site. Owner-gate
     enforcement downstream needs a concrete editor identity, so an absent,
     blank, or "anonymous" author is rejected here; the dispatch then only ever
     receives a non-empty editor (no unreachable default to guess). *)
  let valid_editor =
    match get_string_opt args "author" |> Option.map String.trim with
    | Some editor
      when (not (String.equal editor "")) && not (String.equal editor "anonymous") ->
      Some editor
    | _ -> None
  in
  if String.equal (String.trim post_id) ""
  then
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      "post_id is required"
  else if String.equal (String.trim content) ""
  then
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      "New body content must not be empty (resend the full post body to edit)"
  else (
    match valid_editor with
    | None ->
      Tool_result.make_err
        ~tool_name
        ~class_:Tool_result.Workflow_rejection
        ~start_time
        "author is required"
    | Some editor ->
      let new_author = get_string_opt args "new_author" in
      (match
         Board_dispatch.update_post_with_unresolved
           ~post_id ~editor ~content ?title ?body ?new_author ()
       with
       | Ok (post, unresolved) ->
         let json =
           Board_tool_format.with_unresolved (post_acknowledgement post) unresolved
         in
         Tool_result.make_ok ~tool_name ~start_time ~data:json ()
       | Error e -> Board_tool_format.error_of_board_error ~tool_name ~start_time e))
;;

let handle_post_list ~reader ~tool_name ~start_time args : Tool_result.result =
  let limit = get_int args "limit" 20 |> max 1 |> min 100 in
  let compact = get_bool args "compact" true in
  let hearth = get_string_opt args "hearth" in
  let random = get_bool args "random" false in
  let offset = get_int args "offset" 0 in
  let sort_arg =
    match get_string_opt args "sort_by" with
    | Some _ as value -> value
    | None -> get_string_opt args "sort"
  in
  let exclude_system = get_bool args "exclude_system" false in
  let exclude_automation = get_bool args "exclude_automation" false in
  let author_filter =
    match get_string_opt args "author" with
    | Some s ->
      let s = String.trim s in
      if String.equal s "" then None else Some s
    | None -> None
  in
  let exclude_author_filter =
    match get_string_opt args "exclude_author" with
    | Some s ->
      let s = String.trim s in
      if String.equal s "" then None else Some s
    | None -> None
  in
  let since = get_float_opt args "since" in
  let visibility_filter_result = Board_tool_format.parse_visibility_filter_arg args in
  let sort_by_result =
    match sort_arg with
    | None -> Ok Board_tool_format.Hot
    | Some value -> Board_tool_format.parse_sort_order value
  in
  match visibility_filter_result, sort_by_result with
  | Error msg, (Ok _ | Error _) ->
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      msg
  | Ok _, Error msg ->
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      msg
  | Ok visibility_filter, Ok sort_by ->
    (* Fetch exactly what we need: offset posts to skip + limit posts to show.
       Board_dispatch.list_posts ~reader already applies visibility/hearth/author filters. *)
    let fetch_limit = limit + offset in
    let sorted_posts =
      Board_dispatch.list_posts ~reader
        ~visibility_filter
        ?hearth
        ?author_filter
        ?exclude_author_filter
        ~exclude_system
        ~exclude_automation
        ~sort_by
        ~limit:fetch_limit
        ()
    in
    let posts =
      if random
      then (
        (* Shuffle via random-key sort (unbiased, unlike comparator trick). *)
        let shuffled =
          List.map (fun p -> Random.bits (), p) sorted_posts
          |> List.sort (fun (a, _) (b, _) -> compare a b)
          |> List.map snd
        in
        List.filteri (fun i _ -> i < limit) shuffled)
      else if offset > 0
      then
        (* Skip offset, take limit. *)
        List.filteri (fun i _ -> i >= offset && i < offset + limit) sorted_posts
      else List.filteri (fun i _ -> i < limit) sorted_posts
    in
    if Stdlib.List.length posts = 0
    then
      Tool_result.make_ok
        ~tool_name
        ~start_time
        ~data:(`String "No posts found.")
        ()
    else (
      (* Check for new activity since timestamp. *)
      let has_new_activity (p : Board.post) =
        match since with
        | None -> false
        | Some ts ->
          (* Post itself is new. *)
          Stdlib.Float.compare p.created_at ts > 0
          || Stdlib.Float.compare p.updated_at ts > 0
      in
      let format_post_with_indicator p =
        let indicator = if has_new_activity p then " 🔔" else "" in
        (* A listing does not read threads; the stored count is its only
           source for how many replies each post has. *)
        let fmt (post : Board.post) =
          let intake = Board.comment_intake post in
          if compact
          then
            Board_tool_format.format_post_compact ~replies:post.reply_count ~intake post
          else Board_tool_format.format_post ~replies:post.reply_count ~intake post
        in
        fmt p ^ indicator
      in
      let formatted = List.map format_post_with_indicator posts in
      let sort_label =
        match sort_by with
        | Board_tool_format.Hot -> "Hot"
        | Board_tool_format.Trending -> "Trending"
        | Board_tool_format.Recent -> "Recent"
        | Board_tool_format.Updated -> "Recently Updated"
        | Board_tool_format.Discussed -> "Most Discussed"
      in
      let separator = if compact then "\n" else "\n\n---\n\n" in
      let mode_label = if compact then " (compact)" else "" in
      let header =
        Printf.sprintf "Posts (%d) — %s%s:" (List.length posts) sort_label mode_label
      in
      Tool_result.make_ok
        ~tool_name
        ~start_time
        ~data:(`String (header ^ "\n" ^ String.concat separator formatted))
        ())
;;

(* A thread read is cut into pages, and a page is as large as the reader of
   this call carries inline. A Keeper call names the projection its lane
   resolved: the official-client lane stores a result above
   [Common.max_tool_result_wire_bytes] as a blob, the agent-core lane only
   above [Common.max_agent_core_inline_result_bytes]. A count alone cannot
   promise either: a live comment runs about 1.4KB (median of 6,847, measured
   2026-09-15), so 50 of them are several times the lower ceiling, and a
   result over it becomes a blob the Keeper has to fetch back with
   keeper_artifact_read before it can read the thread.

   A caller outside a Keeper turn (an MCP client, an HTTP route) is bounded by
   the same wire ceiling: MASC stores nothing for it, and the client that
   reads threads is a CLI harness that spills a larger result to a file.

   What the model reads is the thread as text. A result whose data is a JSON
   object reaches the model as that object serialized on one line
   ([Tool_result.message]), which is how a page of comments became
   [{"pagination":{...},"thread":"**p-…**\n\n…"}] — the escaped wrapper a
   Keeper cannot read a thread through. The page's position rides the result's
   metadata instead, so a caller continuing the read never parses the text.
   The size is measured on that text, the same bytes the boundary compares.
   [comment_limit] stays an upper bound a caller can ask for. *)
let render_thread ~post_block ~total ~comment_lines =
  match comment_lines, total with
  | [], 0 -> Printf.sprintf "%s\n\nNo comments." post_block
  (* The end of a thread that has comments: the position line names the
     offset and the thread's size at the read, so the body adds nothing. *)
  | [], _ -> post_block
  | _ :: _, _ ->
    Printf.sprintf "%s\n\n**Comments**:\n%s" post_block (String.concat "\n" comment_lines)
;;

let handle_post_get ~reader ~result_boundary ~tool_name ~start_time args : Tool_result.result =
  let post_id = get_string args "post_id" "" in
  (* The bound reader also owns the vote marker. Model arguments cannot
     select another identity's vote state. *)
  let viewer = Masc_board_handlers.Board_access.name reader in
  match Board.Comment_page.request_of_args args with
  | Error error ->
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      (Board.Comment_page.request_error_to_string error)
  | Ok request ->
    (match Board_dispatch.get_post_and_comments ~reader ~post_id with
     | Error e -> Board_tool_format.error_of_board_error ~tool_name ~start_time e
     | Ok (post, comments) ->
       let comment_id_of (comment : Board.comment) =
         Some (Board.Comment_id.to_string comment.id)
       in
       (* The reader's votes on the post and on every comment a page of this
          request can name, from one reading of the Board. A vote-store read
          error degrades to "no marker" rather than failing the whole read: the
          listing's tallies are still current, and the marker is a projection
          of the reader's own durable vote, not a gate. *)
       let votes = Hashtbl.create Board.Limits.max_comment_page_limit in
       Option.iter
         (fun voter ->
            let candidates =
              match Board.Comment_page.select ~comment_id_of request comments with
              | Board.Comment_page.Page page -> List.filter_map comment_id_of page.items
              | Board.Comment_page.Offset_out_of_range _
              | Board.Comment_page.Comment_not_found _ -> []
            in
            let targets =
              (Board.Reaction_post, Board.Post_id.to_string post.id)
              :: List.map (fun id -> Board.Reaction_comment, id) candidates
            in
            List.iter2
              (fun target -> function
                 | Ok (Some direction) -> Hashtbl.replace votes target direction
                 | Ok None | Error _ -> ())
              targets
              (Board_dispatch.current_votes ~reader ~voter ~targets))
         viewer;
       (* Finding the longest page that fits renders one candidate after
          another, each as large as the page, so the rest is one pool job over
          the values read above. *)
       Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ @@ fun () ->
       let total = List.length comments in
       (* The reply count in the header is the length of the list this read
          pages through, not the stored [reply_count], so the header and the
          page's [total] cannot disagree. The body travels on a read that
          starts at the post: no start argument, [comment_offset=0], and
          [comment_tail=0], which is the body alone. A read that names where
          in the comments it starts ([comment_tail] of 1 or more,
          [comment_offset] past 0, [after_comment_id]) names the post in one
          line: most of those reads come from a reader that read the post
          before. *)
       let intake = Board.comment_intake post in
       let full_post () =
         let body =
           Board_tool_format.format_post
             ?viewer_vote:
               (Hashtbl.find_opt
                  votes
                  (Board.Reaction_post, Board.Post_id.to_string post.id))
             ~replies:total
             ~intake
             post
         in
         match Board_tool_attachment.post_attachment_lines post.meta_json with
         | [] -> body
         | lines -> body ^ "\n\n**Attachments**\n" ^ String.concat "\n" lines
       in
       let post_block =
         match request.Board.Comment_page.start with
         | Board.Comment_page.From_offset 0 | Board.Comment_page.Latest -> full_post ()
         | Board.Comment_page.From_offset _
         | Board.Comment_page.After_comment _
         | Board.Comment_page.Tail ->
           Board_tool_format.format_post_compact ~replies:total ~intake post
       in
       let viewer_vote_of comment_id =
         Hashtbl.find_opt
           votes
           (Board.Reaction_comment, Board.Comment_id.to_string comment_id)
       in
       (* The position leads the page so a reader that sees only the head of a
          stored result still learns where the next page starts. *)
       let page_text (page : Board.comment Board.Comment_page.page) =
         let position = Board.Comment_page.Position.of_page page in
         Printf.sprintf
           "%s\n%s"
           (Board.Comment_page.Position.line position)
           (render_thread
              ~post_block
              ~total:page.Board.Comment_page.total
              ~comment_lines:
                (Board_tool_format.format_comment_tree
                   ~viewer_vote_of
                   page.Board.Comment_page.items))
       in
       let ceiling = Tool_output.result_ceiling_bytes result_boundary in
       let fits page = String.length (page_text page) <= ceiling in
       (match Board.Comment_page.select ~fits ~comment_id_of request comments with
        | Board.Comment_page.Offset_out_of_range { requested; total } ->
          Tool_result.make_err
            ~tool_name
            ~class_:Tool_result.Workflow_rejection
            ~start_time
            (match total with
             | 0 ->
               Printf.sprintf
                 "comment_offset %d names no comment of %s: the thread has no \
                  comments. Read it with comment_offset=0."
                 requested
                 (Board.Post_id.to_string post.id)
             | _ ->
               Printf.sprintf
                 "comment_offset %d names no comment of %s: the thread now has %d \
                  comments, at offsets 0-%d. Start again from comment_offset=0."
                 requested
                 (Board.Post_id.to_string post.id)
                 total
                 (total - 1))
        | Board.Comment_page.Comment_not_found { comment_id; total } ->
          Tool_result.make_err
            ~tool_name
            ~class_:Tool_result.Workflow_rejection
            ~start_time
            (Printf.sprintf
               "after_comment_id %s names no comment of %s, which has %d comments \
                now. Read the newest comments with comment_tail, or the thread \
                with comment_offset=0."
               (Board.Comment_id.to_string comment_id)
               (Board.Post_id.to_string post.id)
               total)
        | Board.Comment_page.Page page ->
          Tool_result.make_ok
            ~tool_name
            ~start_time
            ~data:(`String (page_text page))
            ~metadata:
              (Board.Comment_page.Position.to_metadata
                 (Board.Comment_page.Position.of_page page))
            ()))
;;

(* Where a comment landed: the offset [masc_board_post_get] takes as
   [comment_offset] to read the comment, and the thread's size at this read.
   A writer that wants only what came after its comment passes the answer's
   [id] as [after_comment_id] instead; the offset would hand its own comment
   back. The list is the one [handle_post_get] pages through, so an offset
   here is an offset there. A failed read leaves both fields out and is
   logged: the comment is already stored. *)
let thread_position_fields ~reader ~post_id (comment : Board.comment) =
  match Board_dispatch.get_post_and_comments ~reader ~post_id with
  | Error error ->
    Log.BoardLog.warn
      "comment position unavailable for %s: %s"
      post_id
      (Board_tool_format.board_error_to_string error);
    []
  | Ok (_, comments) ->
    let id = Board.Comment_id.to_string comment.id in
    (match
       List.find_index
         (fun (found : Board.comment) ->
            String.equal (Board.Comment_id.to_string found.id) id)
         comments
     with
     | Some offset ->
       [ "comment_offset", `Int offset; "comments_total", `Int (List.length comments) ]
     | None ->
       Log.BoardLog.warn "comment %s is not in the comments of %s" id post_id;
       [])
;;

let with_thread_position json fields =
  match json with
  | `Assoc existing -> `Assoc (existing @ fields)
  | other -> `Assoc (("result", other) :: fields)
;;

(* What the write answers with. The writer sent [content] in this very call, so
   the text is already in its context, and the board stores it as sent. The
   answer names the comment and says where it landed, and leaves the text out.
   In the tool-call ledger the text was 79.3% of the answer bytes
   (2026-11-02T00:00Z to 11-09T10:30Z). *)
let comment_acknowledgement (comment : Board.comment) =
  match Board.comment_to_yojson comment with
  | `Assoc fields ->
    `Assoc (("created_at_iso", `String (Board_tool_format.format_timestamp_absolute comment.created_at))
            :: List.remove_assoc "content" fields)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as other ->
    other
;;

let handle_comment_add ~reader ~tool_name ~start_time args : Tool_result.result =
  let post_id = get_string args "post_id" "" in
  let content = body_or_content_arg args in
  let author = get_string_opt args "author" |> Option.map String.trim in
  let parent_id = get_string_opt args "parent_id" in
  let ttl_hours = get_int args "ttl_hours" Board.Limits.default_ttl_hours in
  if String.equal (String.trim post_id) ""
  then
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      "post_id is required"
  else if String.equal (String.trim content) ""
  then
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      "Content must not be empty"
  else
    (* Same exhaustive-match shape as handle_post_create: the guard's dead
       [None] arm is gone and the three rejections share one arm. *)
    match author with
    | None | Some "" | Some "anonymous" ->
      Tool_result.make_err
        ~tool_name
        ~class_:Tool_result.Workflow_rejection
        ~start_time
        "author is required"
    | Some author ->
      (match
         parse_and_promote_attachment_ids
           ~base_path:(Env_config_core.base_path ())
           args
       with
       | Error detail ->
         Tool_result.make_err
           ~tool_name
           ~class_:Tool_result.Workflow_rejection
           ~effect_disposition:Tool_result.Proven_pre_effect
           ~start_time
           detail
       | Ok attachment_ids ->
       match
         Board_dispatch.add_comment_with_unresolved ~reader
           ~post_id
           ~author
           ~content
           ?parent_id
           ~ttl_hours
           ~attachment_ids
           ()
       with
       | Ok (comment, unresolved) ->
         let json =
           with_thread_position
             (Board_tool_format.with_unresolved (comment_acknowledgement comment) unresolved)
             (thread_position_fields ~reader ~post_id comment)
         in
         Tool_result.make_ok ~tool_name ~start_time ~data:json
           ~metadata:(Board_tool_evidence.metadata (Board_tool_evidence.comment comment)) ()
       | Error e ->
         Board_tool_format.error_of_board_error ~tool_name ~start_time e)
;;
