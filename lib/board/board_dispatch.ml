(** Board_dispatch - Runtime backend selection for MASC Board

    Board now runs on the JSONL store only. Backend is selected once at
    server startup and fixed for the session.

    @since 0.6.0
*)

type sort_order = Hot | Trending | Recent | Updated | Discussed

(** Issue #8449: SSOT helpers for [sort_order]. Three call sites used to
    own private parsers and a separate Variant in [Board_tool]; this PR
    A introduces the canonical helpers here so the schema enum can derive
    from the Variant. PR B will collapse the duplicate Variant; PR C
    will route [server_utils] through these parsers.

    All constructors are nullary so [List.map] works. *)
let all_sort_orders = [ Hot; Trending; Recent; Updated; Discussed ]

let sort_order_to_string = function
  | Hot -> "hot"
  | Trending -> "trending"
  | Recent -> "recent"
  | Updated -> "updated"
  | Discussed -> "discussed"

let valid_sort_order_strings = List.map sort_order_to_string all_sort_orders

(** Canonical parser shared by Board_tool and HTTP query-param handling. *)
let sort_order_of_string_opt s =
  match String.lowercase_ascii (String.trim s) with
  | "hot" -> Some Hot
  | "trending" -> Some Trending
  | "recent" -> Some Recent
  | "updated" -> Some Updated
  | "discussed" -> Some Discussed
  | _ -> None

type board_backend = Board.store

type initialization_error =
  | Workspace_mismatch of
      { active_workspace_masc_dir : string
      ; requested_workspace_masc_dir : string
      }
  | Workspace_binding_refused of Board_workspace_binding.rejection

(** Marker carried inside [Active] tracking whether the flusher fiber has
    been spawned for the current backend.  [Eio.Fiber.fork_daemon] returns
    [unit], so there's no cancel handle to thread through; the [bool]
    placeholder keeps the structural fact - "we are active and the flusher
    is (or is not) running" - inseparable from the backend itself.

    Tier D D-7: this used to live in a sibling [flusher_started : bool
    Atomic.t], which allowed [Active && not flusher_started] /
    [not Active && flusher_started] to be representable across two
    independent CAS sites.  Folding the flag in collapses that surface. *)
type flusher_handle = bool

(** Whether the server handed the backend its recipient lookup.  A backend
    that a read started on its own has none, and its writes refuse every
    address ({!Recipient_lookup.unavailable}) until [init_jsonl] installs one.
    The lookup lives in the variant, like the flusher flag, so the backend and
    its lookup cannot drift apart. *)
type lookup_state =
  | Lookup_not_installed
  | Lookup_installed of Recipient_lookup.t

type backend_state =
  | Uninitialized
  | Active of board_backend * flusher_handle * lookup_state

type board_comment_identity =
  { comment_id : Board.Comment_id.t
  ; parent_id : Board.Comment_id.t option
  }

type board_signal_kind =
  | Board_post_created
  | Board_post_updated of { content_updated_at : float }
  | Board_comment_added of board_comment_identity
  | Board_reaction_changed of board_reaction_change
  | Board_vote_cast of board_vote_change

and board_reaction_change = {
  target_type : Board.reaction_target_type;
  target_id : string;
  user_id : string;
  emoji : string;
  reacted : bool;
}

and board_vote_target =
  | Vote_on_post of string
  | Vote_on_comment of string

and board_vote_change = {
  target : board_vote_target;
  target_author : string;
  voter : string;
  direction : Board.vote_direction;
}

type board_signal = {
  kind : board_signal_kind;
  post_id : string;
  author : string;
  title : string;
  content : string;
  hearth : string option;
  updated_at : float option;
}

type addressed_board_signal = {
  signal : board_signal;
  audience : Board.audience;
}

type post_change =
  | Post_edited
  | Post_pinned
  | Post_unpinned
  | Post_closed
  | Post_reopened
  | Post_deleted

let post_change_to_string = function
  | Post_edited -> "edited"
  | Post_pinned -> "pinned"
  | Post_unpinned -> "unpinned"
  | Post_closed -> "closed"
  | Post_reopened -> "reopened"
  | Post_deleted -> "deleted"

type board_sse_event =
  | Board_changed
  | Post_created of {
      post_id : string;
      author : string;
      title : string;
      content : string;
      post_kind : Board.post_kind;
      hearth : string option;
    }
  | Comment_added of { post_id : string; comment_id : string; author : string }
  | Post_voted of { post_id : string; voter : string; direction : Board.vote_direction }
  | Comment_voted of { comment_id : string; voter : string; direction : Board.vote_direction }
  | Reaction_changed of {
      target_type : Board.reaction_target_type;
      target_id : string;
      user_id : string;
      emoji : string;
      reacted : bool;
    }
  | Post_changed of {
      post_id : string;
      change : post_change;
    }

let backend_state : backend_state Atomic.t = Atomic.make Uninitialized
let flusher_started_for_test () =
  match Atomic.get backend_state with
  | Active (_, true, _) -> true
  | Active (_, false, _) | Uninitialized -> false

let start_flusher_actor ~sw store =
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Log.BoardLog.info "Board flusher actor started";
    while true do
      match Eio.Stream.take store.Board.flusher_inbox with
      | Board_types.Flush ->
          (try Board.flush_dirty store
           with
           | Eio.Cancel.Cancelled _ as e -> raise e
           | exn -> Log.BoardLog.error "Flush failed: %s" (Printexc.to_string exn))
      | Board_types.Sweep ->
          (try
             let swept = Board.sweep store in
             ignore swept
           with
           | Eio.Cancel.Cancelled _ as e -> raise e
           | exn -> Log.BoardLog.error "Sweep failed: %s" (Printexc.to_string exn))
    done
  )

(** CAS [Active (b, false) -> Active (b, true)] for the current [b], then
    spawn the flusher daemon.  A lost CAS means another fiber changed the
    state, so the state is read again: it can only move to a started flusher
    or to no backend, both of which end the loop.  On daemon-spawn failure,
    roll the flag back so a later caller can retry.

    Pre-D-7 this was a sibling [Atomic.compare_and_set flusher_started
    false true]; the flag now lives in the variant so it cannot drift
    away from the [Active] state. *)
let ensure_flusher_actor store =
  match Eio_context.get_switch_opt () with
  | None -> ()
  | Some _ when not (Eio_context.root_switch_on_current_domain ()) ->
      (* The flusher forks a daemon on the server root switch (get_switch_opt's
         atomic fallback outside a turn). Eio.Fiber.fork_daemon ~sw is only legal
         on the switch's owning (main) domain, but ensure_flusher_actor is
         reachable from Domain_pool worker domains (board/dashboard projections).
         Defer on a non-owning domain: the flusher is a single CAS-guarded daemon
         started on the main domain at boot (mcp_server init_jsonl), so skipping
         here starts nothing twice and loses nothing. *)
      ()
  | Some sw ->
      let rec loop () =
        let current = Atomic.get backend_state in
        match current with
        | Uninitialized -> ()
        | Active (_, true, _) -> ()
        | Active (b, false, lookup) ->
            (* [Atomic.compare_and_set] compares physically, so the rollback
               below must name the very value this CAS stored; a fresh
               [Active (b, true)] never matches and the flag stayed set. *)
            let started = Active (b, true, lookup) in
            if Atomic.compare_and_set backend_state current started then
              try start_flusher_actor ~sw store
              with exn ->  (* cancel-guard-ok: re-raises after rolling the flag back *)
                (* Roll the flag back so a future caller can retry.  Only
                   roll back if the state hasn't been swapped out from
                   under us. *)
                let _ : bool =
                  Atomic.compare_and_set backend_state started (Active (b, false, lookup))
                in
                match exn with
                | Invalid_argument msg when String.equal msg "Switch finished!" ->
                    Board_metrics_hooks.inc_dispatch_flusher_start_outcome ();
                    Log.BoardLog.warn
                      "Skipping board flusher actor startup on finished switch"
                | _ -> raise exn
            else loop ()
      in
      loop ()


type content_creation = Board_work.creation = New_post of Board.post | New_comment of Board.comment
let set_content_creation_observer = Board_work.set_observer
let set_work_capture = Board_work.set_capture
let set_work_resolution_observer = Board_work.set_resolution_observer

(* Resolve only the original creation. A fresh load is essential: a live
   process may hold an old provisional row while another process confirms it.
   This creates no global Board or flusher and never takes the engine lock. *)
let read_work ~base_path witnesses =
  match witnesses with
  | [] -> []
  | _ :: _ ->
    let store = Board.create_store ~base_path () in
    let load f = Result.map_error (fun (_, e) -> Printexc.to_string e) (f store) in
    let posts = lazy (load Board_store_load.load_persisted_posts) in
    let comments = lazy (load Board_store_load.load_persisted_comments) in
    let rejections = lazy (Board_comments_source.read_rejections store) in
    List.map (fun (w : Board_work_ref.t) ->
      let open Result.Syntax in
      let rejected_or fallback =
        let* rejected = Lazy.force rejections in
        if List.mem w rejected then Ok Board_work.Rejected else fallback in
      let resolution = match w.target with
        | Board_work_ref.Post _ ->
          let* _ = Lazy.force posts in
          let* () = Board.require_posts_source_readable store |> Result.map_error Board.show_board_error in
          Board_work.check w (Option.bind (Hashtbl.find_opt store.posts (Board_work_ref.event_id w))
            (fun (p : Board.post) -> p.patchbay_work))
        | Comment _ ->
          let* _ = Lazy.force comments in
          let* () = Board.require_comments_source_readable store |> Result.map_error Board.show_board_error in
          (* Deleting a post also removes its provisional replies. A present
             row must still prove the original identity before any lookup. *)
          match Hashtbl.find_opt store.comments (Board_work_ref.event_id w) with
          | None -> rejected_or (Board_work.check w None)
          | Some comment ->
              let* decision = Board_work.check w comment.patchbay_work in
              match decision with
              | Confirmed | Rejected -> Ok decision
              | Awaiting_confirmation -> rejected_or (Ok decision) in
      w, resolution) witnesses

let board_signal_hook : (addressed_board_signal -> unit) option Atomic.t =
  Atomic.make None

let set_board_signal_hook hook =
  Atomic.set board_signal_hook (Some hook)

let emit_board_signal signal =
  match Atomic.get board_signal_hook with
  | Some hook ->
      (try hook signal
       with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | exn ->
           Log.BoardLog.error "Board signal hook failed: %s"
             (Printexc.to_string exn))
  | None -> ()

let board_sse_hook : (board_sse_event -> unit) option Atomic.t = Atomic.make None

let set_board_sse_hook hook =
  Atomic.set board_sse_hook (Some hook)

let emit_board_sse_event ~visibility event =
  let event = match visibility with
    | Some Board.Public -> event
    | Some (Board.Unlisted | Board.Internal | Board.Direct) | None -> Board_changed in
  (* Every caller emits after the store took the write. A raising hook cannot
     undo that write, so it must not turn the write into an exception or stop
     the Keeper signal that follows the edit; the operator reads it here. *)
  match Atomic.get board_sse_hook with
  | Some hook ->
      (try hook event
       with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | exn ->
           Log.BoardLog.error "Board SSE hook failed after the write: %s"
             (Printexc.to_string exn))
  | None -> ()

(* The store keys a post by its parsed id, so the event names the post by the
   same id. The event follows applied state, including a deletion whose
   snapshot writes remain pending. A refused write leaves memory unchanged and
   raises none. *)
let visibility_of_post store ~post_id =
  match Board.read_post_for_evidence store ~post_id with
  | Ok post -> Some post.visibility
  | Error _ -> None

let workspace_result = function
  | Ok value -> Ok value
  | Error rejection ->
    Option.iter (fun (exception_, backtrace) ->
      Board_posts_source.propagate_reserved exception_ backtrace)
      (Board_workspace_binding.raised rejection);
    Error (Workspace_binding_refused rejection)

let validate_workspace requested (store : Board.store) =
  let open Result.Syntax in
  let* requested_observation = workspace_result (Board_workspace_binding.observe requested) in
  let* active_observation = workspace_result
    (Board.with_persist_lock store (fun () -> Board_paths.observe_workspace store)) in
  if not (Board_workspace_binding.same_root active_observation requested_observation) then
    Error (Workspace_mismatch
      { active_workspace_masc_dir = Board.workspace_masc_dir store
      ; requested_workspace_masc_dir = Board_workspace_binding.workspace_masc_dir requested })
  else
    let* () = workspace_result
      (Board_workspace_binding.revalidate requested requested_observation) in
    workspace_result
      (Board_workspace_binding.revalidate store.workspace_binding active_observation)

let check_store_workspace ~base_path store =
  validate_workspace (Board_workspace_binding.capture ~base_path) store

(* A claim reads no Board file, so this comparison decides whether the process
   store may be opened for [requested] before any source lock or load. *)
let claim_matches requested requested_observation claim =
  let open Result.Syntax in
  let claimed = Board_store_lifecycle.claimed_binding claim in
  let* claimed_observation = workspace_result (Board_workspace_binding.observe claimed) in
  if Board_workspace_binding.same_root claimed_observation requested_observation then Ok ()
  else
    Error (Workspace_mismatch
      { active_workspace_masc_dir = Board_workspace_binding.workspace_masc_dir claimed
      ; requested_workspace_masc_dir = Board_workspace_binding.workspace_masc_dir requested })

let init_jsonl ~base_path ~recipient_lookup () =
  let open Result.Syntax in
  let requested = Board_workspace_binding.capture ~base_path in
  (* Refuse an invalid incoming root before claiming the store or starting
     actors. Loading can create metadata, so each attempt observes it anew. *)
  let* requested_observation =
    workspace_result (Board_workspace_binding.observe requested) in
  let installed = Lookup_installed recipient_lookup in
  let rec install () =
    match Atomic.get backend_state with
    | Active (store, flusher, lookup) as current ->
      (match validate_workspace requested store with
       | Error _ as error -> error
       | Ok () ->
         (match lookup with
          | Lookup_installed _ ->
            Log.BoardLog.debug "already initialized, ignoring init_jsonl";
            Ok ()
          | Lookup_not_installed ->
            (* A read started this same workspace before the server supplied
               its lookup. A different workspace cannot replace that authority. *)
            if Atomic.compare_and_set
                 backend_state current (Active (store, flusher, installed))
            then (
              Log.BoardLog.info "JSONL backend recipient lookup installed";
              Ok ())
            else install ()))
    | Uninitialized ->
      (* The store opens on the requested BasePath. A store somebody claimed
         earlier for another root is refused here, unopened. *)
      let claim = Board_store_lifecycle.claim_global requested in
      let* () = claim_matches requested requested_observation claim in
      let store = Board_store_lifecycle.open_claim claim in
      (match validate_workspace requested store with
       | Error _ as error -> error
       | Ok () ->
         let backend = Active (store, false, installed) in
         if Atomic.compare_and_set backend_state Uninitialized backend then (
           ensure_flusher_actor store;
           Log.BoardLog.info "JSONL backend initialized";
           Ok ())
         else install ())
  in
  install ()

let reset_for_test () =
  (* D-7: dropping [Active] also drops the flusher-started flag, since
     it now lives inside the variant. *)
  Atomic.set backend_state Uninitialized;
  Atomic.set board_signal_hook None;
  Atomic.set board_sse_hook None

let started_backend () =
  match Atomic.get backend_state with
  | Active (store, _, _) ->
      ensure_flusher_actor store;
      store
  | Uninitialized ->
      Log.BoardLog.warn "backend() called before server init, auto-initializing JSONL";
      let store = Board.global () in
      let backend_val = Active (store, false, Lookup_not_installed) in
      ignore
        (Atomic.compare_and_set backend_state Uninitialized backend_val : bool);
      match Atomic.get backend_state with
      | Active (active_store, _, _) ->
          ensure_flusher_actor active_store;
          active_store
      | Uninitialized ->
          ensure_flusher_actor store;
          store

(* task-4036, #55449, #55465: a Board source refused because another writer
   moved its file, or because a read met that writer's lock, is read again
   here before the caller's operation; one refused for any other cause is read
   again once its file or its lock file is no longer what the refusing read
   found, or at once when no read made the refusal. Every Dispatch operation
   takes the store here, some more than once, so no operation has to be listed
   as one that reads again; a call that finds no source refused looks at the
   store's fields and returns, and a source that waits for its file to change
   adds one [lstat] of the file and one of its lock file. The
   flusher and [flush] take the store without it. It is called outside every
   Board lock: nothing outside [lib/board] holds one, and no callback run
   under one calls back into Dispatch. *)
let backend () =
  let store = started_backend () in
  List.iter
    (fun (file, error) ->
       Log.BoardLog.warn "board source %s stays unavailable: %s"
         (Board_paths.store_file_path store file) (Board_types.show_board_error error))
    (Board.reobserve store);
  store

(* The lookup the writes ask.  [backend ()] runs first so a write on a backend
   nobody started still starts it; the lookup it then finds is the server's, or
   [Recipient_lookup.unavailable] when none was handed over. *)
let recipient_lookup () =
  let _ : board_backend = backend () in
  match Atomic.get backend_state with
  | Active (_, _, Lookup_installed lookup) -> lookup
  | Active (_, _, Lookup_not_installed) | Uninitialized -> Recipient_lookup.unavailable

(* Where one post stands in one order: the key that order sorts by. Trending
   ranks a post by its age, so its position also says when the posts were
   ranked, and the pages after it rank them at that same time. *)
type post_position =
  | Hot_position of Board.hot_post_key
  | Trending_position of { as_of : float; key : Board_sort.trending_key }
  | Recent_position of Board.recent_post_key
  | Updated_position of { updated_at : float; post_id : string }
  | Discussed_position of Board_sort.discussed_key

type page_start =
  | First_page of sort_order
  | Next_page of post_position

type page_source =
  | Posts
  | Comments
  | Votes
  | Reactions

type posts_page = {
  rows : (Board.post * post_position) list;
  unreadable : page_source list;
}

let normalize_author_filter raw =
  String_util.option_trim raw |> Option.map String.lowercase_ascii

let agent_matches_author_filter ~needle (agent_id : Board.Agent_id.t) =
  let author = Board.Agent_id.to_string agent_id |> String.lowercase_ascii in
  String_util.contains_substring author needle

(* What a text search reads of a post. A newline stands between the fields, so
   a phrase does not run from one field into the next. *)
let post_search_text (post : Board.post) =
  String.concat "\n"
    (post.title :: post.body :: Board.Agent_id.to_string post.author
     :: Option.to_list post.hearth)

(* A post matches when it holds every word of [text], in any order: the rule
   history and wiki search use. *)
let post_matches_text text post =
  String_util.contains_all_query_terms_ci (post_search_text post) text

(* The same for the [text_query] of a list. The list follows the typing, so a
   word may be the start of a longer one: [post_matches_text] takes one of one
   or two letters whole. *)
let post_matches_typed_text text post =
  String_util.contains_all_tokens_ci (post_search_text post) text

module Post_id_set = Set.Make (String)

let matching_post_ids_for_comment_author_filter ~needle (store : Board.store) =
  Hashtbl.fold
    (fun _ (comment : Board.comment) acc ->
      if agent_matches_author_filter ~needle comment.author then
        Post_id_set.add (Board.Post_id.to_string comment.post_id) acc
      else acc)
    store.Board.comments
    Post_id_set.empty

let emit_post_created ~(audience : Board.audience) (post : Board.post) =
  let pid = Board.Post_id.to_string post.id in
  let auth = Board.Agent_id.to_string post.author in
  emit_board_signal
    { signal =
        { kind = Board_post_created
        ; post_id = pid
        ; author = auth
        ; title = post.title
        ; content = post.body
        ; hearth = post.hearth
        ; updated_at = Some post.updated_at
        }
    ; audience
    };
  emit_board_sse_event ~visibility:(Some post.visibility)
    (Post_created
       { post_id = pid; author = auth; title = post.title;
         content = post.body; post_kind = post.post_kind;
         hearth = post.hearth })

let notify_post_creation (creation : Board.post_creation) =
  try
    emit_post_created ~audience:creation.audience creation.post;
    Ok creation
  with
  | (Eio.Cancel.Cancelled _ | Eio.Time.Timeout | Out_of_memory
    | Stack_overflow | Sys.Break) as exn ->
    Printexc.raise_with_backtrace exn (Printexc.get_raw_backtrace ())
  | exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Board_posts_source.propagate_reserved exn backtrace;
    Error
      (Board.Post_publication_failure.after_commit creation
         (Board.Post_publication_failure.Raised exn))

(* task-4036: the one entry for a write to an existing post row.  It takes the
   store itself, after reobservation, so a write added here cannot start from
   a posts source another writer's append left refused. *)
let write_post ~post_id change write =
  let store = backend () in
  match Board.Post_id.of_string post_id with
  | Error e -> Error e
  | Ok pid ->
    let post_id = Board.Post_id.to_string pid in
    let visibility = visibility_of_post store ~post_id in
    (match write store post_id with
     | Ok _ as written ->
       emit_board_sse_event ~visibility (Post_changed { post_id; change });
       written
     | Error _ as refused -> refused)

let resolve_post_dispatch_context () =
  try
    let store = backend () in
    let lookup = recipient_lookup () in
    Ok (store, lookup)
  with
  | (Eio.Cancel.Cancelled _ | Eio.Time.Timeout | Out_of_memory
    | Stack_overflow | Sys.Break) as exn ->
    Printexc.raise_with_backtrace exn (Printexc.get_raw_backtrace ())
  | exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Board_posts_source.propagate_reserved exn backtrace;
    Error
      (Board.Post_publication_failure.before_effect
         (Board.Post_publication_failure.Raised exn))

let create_post_with_unresolved ~author ~content ?title ?body ~post_kind ?meta_json
    ?visibility ?ttl_hours ?hearth ?thread_id ?origin ?attachment_ids () =
  match resolve_post_dispatch_context () with
  | Error _ as error -> error
  | Ok (store, lookup) ->
    (try
       match
         Board.create_post_with_audience
           store
           ~lookup
           ~author
           ~content
           ?title
           ?body
           ~post_kind
           ?meta_json
           ?visibility
           ?ttl_hours
           ?hearth
           ?thread_id
           ?origin
           ?attachment_ids
           ()
       with
       | Ok creation -> notify_post_creation creation
       | Error _ as error -> error
     with
     | (Eio.Cancel.Cancelled _ | Eio.Time.Timeout | Out_of_memory
       | Stack_overflow | Sys.Break) as exn ->
       Printexc.raise_with_backtrace exn (Printexc.get_raw_backtrace ())
     | exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       Board_posts_source.propagate_reserved exn backtrace;
       Error
         (Board.Post_publication_failure.unknown
            (Board.Post_publication_failure.Raised exn)))

let create_post ~author ~content ?title ?body ~post_kind ?meta_json
    ?visibility ?ttl_hours ?hearth ?thread_id ?origin ?attachment_ids () =
  create_post_with_unresolved ~author ~content ?title ?body ~post_kind ?meta_json
    ?visibility ?ttl_hours ?hearth ?thread_id ?origin ?attachment_ids ()
  |> Result.map (fun (creation : Board.post_creation) -> creation.post)

let emit_post_edited (post : Board.post) =
  emit_board_sse_event ~visibility:(Some post.visibility)
    (Post_changed { post_id = Board.Post_id.to_string post.id; change = Post_edited })

let update_post_with_unresolved ~post_id ~editor ~content ?title ?body ?new_author () =
  let store = backend () in
      match Board.update_post_with_outcome store ~lookup:(recipient_lookup ())
        ~post_id ~editor ~content ?title ?body ?new_author () with
      | Error _ as error -> error
      | Ok { edited = post; content_changed = false; recorded_audience = _; unresolved } ->
        emit_post_edited post;
        Ok (post, unresolved)
      | Ok { edited = post; content_changed = true; recorded_audience = audience
           ; unresolved } ->
        emit_post_edited post;
        emit_board_signal
          { signal =
              { kind = Board_post_updated { content_updated_at = post.content_updated_at }
              ; post_id = Board.Post_id.to_string post.id
              ; author = Board.Agent_id.to_string post.author
              ; title = post.title
              ; content = post.body
              ; hearth = post.hearth
              ; updated_at = Some post.updated_at
              }
          ; audience
          };
        Ok (post, unresolved)

let update_post ~post_id ~editor ~content ?title ?body ?new_author () =
  update_post_with_unresolved ~post_id ~editor ~content ?title ?body ?new_author ()
  |> Result.map fst

let read_post_unchecked ~post_id =
  let store = backend () in Board.read_post store ~post_id

let read_post_for_evidence_unchecked ~post_id =
  let store = backend () in Board.read_post_for_evidence store ~post_id

let get_comment_parent_for_evidence_unchecked ~comment_id =
  let store = backend () in
  match Board.get_comment store ~comment_id with
  | Error _ as error -> error
  | Ok comment ->
    Board.read_post_for_evidence store ~post_id:(Board.Post_id.to_string comment.post_id)
    |> Result.map_error Board.board_error_of_read_error

let visible_post ~reader ~post_id = function
  | Ok post when Board_access.can_read ~reader post -> Ok post
  | Ok _ -> Error (Board.Read_post_not_found post_id)
  | Error _ as error -> error

let read_post ~reader ~post_id =
  read_post_unchecked ~post_id |> visible_post ~reader ~post_id

let read_post_for_evidence ~reader ~post_id =
  read_post_for_evidence_unchecked ~post_id |> visible_post ~reader ~post_id

let get_post ~reader ~post_id =
  read_post ~reader ~post_id |> Result.map_error Board.board_error_of_read_error

let get_comment ~reader ~comment_id =
  match
    Board.read_comment_and_post (backend ()) ~comment_id
    |> Result.map_error Board.board_error_of_read_error
  with
  | Ok (comment, post) when Board_access.can_read ~reader post -> Ok comment
  | Ok _ -> Error (Board.Comment_not_found comment_id)
  | Error _ as error -> error

(* A source is as whole as it was while a row goes from its file into the
   loaded ones. A comment is loaded before anything else can fail. A vote or a
   reaction can be in its file and not among the loaded ones. *)
let unreadable_sources (store : Board.store) =
  let posts = match store.posts_source with
    | Posts_readable _ -> None
    | Posts_unobserved | Posts_refused _ | Posts_unsettled _ -> Some Posts in
  let comments = match store.comments_source with
    | Comments_readable _ | Comments_publishing _ -> None
    | Comments_unobserved | Comments_recovered _ | Comments_refused _
    | Comments_unsettled _ -> Some Comments in
  let votes = match store.votes_source with
    | Votes_readable _ -> None
    | Votes_publishing publication ->
      if Board_votes_source.publication_failed publication then Some Votes
      else None
    | Votes_unobserved | Votes_refused _ | Votes_unsettled _ -> Some Votes in
  let reactions = match store.reactions_source with
    | Reactions_readable _ -> None
    | Reactions_publishing publication ->
      if Board_reactions_source.publication_failed publication then
        Some Reactions
      else None
    | Reactions_unobserved | Reactions_refused _ | Reactions_unsettled _ ->
      Some Reactions in
  List.filter_map Fun.id [ posts; comments; votes; reactions ]

let list_posts_page ~reader ~start ~limit ?(visibility_filter = None) ?hearth ?author_filter
    ?exclude_author_filter ?post_kind_filter ?text_query
    ?(exclude_system = false) ?(exclude_automation = false)
    ?(exclude_superseded = false) () =
  let store = backend () in
  Board_core_persist.maybe_sweep store;
  let author_filter = normalize_author_filter author_filter in
  let exclude_author_filter = normalize_author_filter exclude_author_filter in
  let hearth_norm =
    Option.map (fun h -> String.lowercase_ascii (String.trim h)) hearth
  in
  let text_predicate =
    String_util.option_trim text_query |> Option.map post_matches_typed_text
  in
  (* A load puts what it read and what it could not read in the store under one
     hold of this lock, so both are read under one here. *)
  Board.with_lock store (fun () ->
    let unreadable = unreadable_sources store in
    let rows =
      let matching_comment_post_ids =
        match author_filter with
        | None -> None
        | Some needle ->
          Some (matching_post_ids_for_comment_author_filter ~needle store)
      in
      let matches_post (post : Board.post) =
        Board_access.can_read ~reader post
        && (match visibility_filter with
            | None -> true
            | Some visibility -> post.visibility = visibility)
        && (match hearth_norm with
            | None -> true
            | Some hearth_name -> Option.equal String.equal post.hearth (Some hearth_name))
        && Board.post_matches_filters ~exclude_system ~exclude_automation post
        && (match post_kind_filter with
            | None -> true
            | Some kind -> Board.classify_post_kind post = kind)
        && (match text_predicate with
            | None -> true
            | Some matches -> matches post)
        && (match author_filter, matching_comment_post_ids with
            | None, _ -> true
            | Some needle, Some comment_post_ids ->
              agent_matches_author_filter ~needle post.author
              || Post_id_set.mem (Board.Post_id.to_string post.id) comment_post_ids
            | Some needle, None ->
              agent_matches_author_filter ~needle post.author)
        && (match exclude_author_filter with
            | None -> true
            | Some needle -> not (agent_matches_author_filter ~needle post.author))
      in
      (* Whether a post that succeeds this one, directly or through others,
         matches too. Posts that succeed each other in a ring have no latest
         one, so none of them gives way to another. *)
      let gives_way (post : Board.post) =
        let first = Board.Post_id.to_string post.id in
        let rec follow seen found (current : Board.post) =
          match current.closed with
          | None | Some { successor_id = None; _ } -> found
          | Some { successor_id = Some successor; _ } ->
            let id = Board.Post_id.to_string successor in
            if String.equal id first then false
            else if Post_id_set.mem id seen then found
            else
              (match Hashtbl.find_opt store.Board.posts id with
               | None -> found
               | Some next ->
                 follow (Post_id_set.add id seen) (found || matches_post next) next)
        in
        follow Post_id_set.empty false post
      in
      let listed post =
        matches_post post && not (exclude_superseded && gives_way post)
      in
      let from_index ~get_id ~position ~remove_stale seq =
        let rec loop seq remaining acc =
          if remaining <= 0 then List.rev acc
          else
            match seq () with
            | Seq.Nil -> List.rev acc
            | Seq.Cons (key, rest) ->
              (match Hashtbl.find_opt store.Board.posts (get_id key) with
               | Some post when listed post ->
                 loop rest (remaining - 1) ((post, position key) :: acc)
               | Some _ -> loop rest remaining acc
               | None ->
                 remove_stale key;
                 loop rest remaining acc)
        in
        loop seq limit []
      in
      let sorted ~key_of ~compare_key ~position ~after =
        let on_page =
          match after with
          | None -> fun _ -> true
          | Some seen -> fun key -> compare_key seen key < 0
        in
        Hashtbl.fold
          (fun _ (post : Board.post) acc ->
             let key = key_of post in
             if on_page key && listed post then (post, key) :: acc else acc)
          store.Board.posts
          []
        |> List.sort (fun (_, a) (_, b) -> compare_key a b)
        |> List.take limit
        |> List.map (fun (post, key) -> post, position key)
      in
      let hot after =
        from_index
          ~get_id:(fun (k : Board.hot_post_key) -> k.post_id)
          ~position:(fun key -> Hot_position key)
          ~remove_stale:(fun k ->
            store.hot_post_index <- Board.Hot_post_set.remove k store.hot_post_index)
          (match after with
           | None -> Board.Hot_post_set.to_seq store.hot_post_index
           | Some seen ->
             Board.Hot_post_set.to_seq_from seen store.hot_post_index
             |> Seq.drop_while (fun key -> Board.compare_hot_post_key key seen = 0))
      in
      let recent after =
        from_index
          ~get_id:(fun (k : Board.recent_post_key) -> k.recent_post_id)
          ~position:(fun key -> Recent_position key)
          ~remove_stale:(fun k ->
            store.recent_post_index <- Board.Recent_post_set.remove k store.recent_post_index)
          (match after with
           | None -> Board.Recent_post_set.to_seq store.recent_post_index
           | Some seen ->
             Board.Recent_post_set.to_seq_from seen store.recent_post_index
             |> Seq.drop_while (fun key -> Board.compare_recent_post_key key seen = 0))
      in
      (* The index runs oldest first, so the next page is what comes before
         the position. *)
      let updated after =
        from_index
          ~get_id:snd
          ~position:(fun (updated_at, post_id) -> Updated_position { updated_at; post_id })
          ~remove_stale:(fun k ->
            store.updated_post_index <- Board.Updated_post_set.remove k store.updated_post_index)
          (Board.Updated_post_set.to_rev_seq
             (match after with
              | None -> store.updated_post_index
              | Some seen ->
                let older, _, _ = Board.Updated_post_set.split seen store.updated_post_index in
                older))
      in
      let trending ~as_of after =
        sorted
          ~key_of:(Board_sort.trending_key ~now:as_of)
          ~compare_key:Board_sort.compare_trending_key
          ~position:(fun key -> Trending_position { as_of; key })
          ~after
      in
      let discussed after =
        sorted
          ~key_of:Board_sort.discussed_key
          ~compare_key:Board_sort.compare_discussed_key
          ~position:(fun key -> Discussed_position key)
          ~after
      in
      match start with
      | First_page Hot -> hot None
      | Next_page (Hot_position key) -> hot (Some key)
      | First_page Recent -> recent None
      | Next_page (Recent_position key) -> recent (Some key)
      | First_page Updated -> updated None
      | Next_page (Updated_position { updated_at; post_id }) ->
        updated (Some (updated_at, post_id))
      | First_page Trending -> trending ~as_of:(Time_compat.now ()) None
      | Next_page (Trending_position { as_of; key }) -> trending ~as_of (Some key)
      | First_page Discussed -> discussed None
      | Next_page (Discussed_position key) -> discussed (Some key)
    in
    { rows; unreadable })

let list_posts ~reader ?visibility_filter ?hearth ?author_filter ?exclude_author_filter
    ?post_kind_filter ?text_query ?(sort_by = Hot) ?exclude_system
    ?exclude_automation ?(limit = 50) () =
  let page =
    list_posts_page ~reader ~start:(First_page sort_by) ~limit ?visibility_filter ?hearth
      ?author_filter ?exclude_author_filter ?post_kind_filter ?text_query
      ?exclude_system ?exclude_automation ()
  in
  List.map fst page.rows

let predecessors ~reader () =
  let store = backend () in
  let closed_for : (string, Board.post) Hashtbl.t = Hashtbl.create 64 in
  Board.with_lock store (fun () ->
    Hashtbl.iter
      (fun _ (post : Board.post) ->
         match post.closed with
         | Some { successor_id = Some successor; _ } ->
           Hashtbl.add closed_for (Board.Post_id.to_string successor) post
         | Some { successor_id = None; _ } | None -> ())
      store.Board.posts);
  let id_of (post : Board.post) = Board.Post_id.to_string post.id in
  fun ~post_id ->
    let rec collect seen found = function
      | [] -> found
      | id :: rest ->
        let next =
          Hashtbl.find_all closed_for id
          |> List.filter (fun post -> not (Post_id_set.mem (id_of post) seen))
        in
        let next_ids = List.map id_of next in
        collect
          (List.fold_left (fun seen id -> Post_id_set.add id seen) seen next_ids)
          (List.rev_append next found)
          (List.rev_append next_ids rest)
    in
    collect (Post_id_set.singleton post_id) [] [ post_id ]
    |> List.filter (Board_access.can_read ~reader)
    |> List.sort (fun a b ->
      Board.compare_recent_post_key
        (Board.recent_post_key_of_post a)
        (Board.recent_post_key_of_post b))

let list_posts_unchecked ?visibility_filter ?hearth ?author_filter ?exclude_author_filter
    ?post_kind_filter ?sort_by ?exclude_system ?exclude_automation ?limit () =
  list_posts ~reader:Board_access.Operator ?visibility_filter ?hearth ?author_filter
    ?exclude_author_filter ?post_kind_filter ?sort_by ?exclude_system ?exclude_automation ?limit ()

let list_recent_posts_matching_author_unchecked ~author_matches ~limit () =
  Board.recent_posts_by_author (backend ()) ~author_matches ~limit
;;

let list_posts_after_cursor_unchecked cursor =
  Board.posts_after_cursor (backend ()) cursor

let current_post_cursor () =
  let store = backend () in Board.current_post_cursor store

let read_comments_unchecked ~post_id =
  let store = backend () in Board.read_comments store ~post_id

let read_comments ~reader ~post_id =
  match read_post ~reader ~post_id with
  | Error _ as error -> error
  | Ok _ -> read_comments_unchecked ~post_id

let get_comments ~reader ~post_id =
  read_comments ~reader ~post_id |> Result.map_error Board.board_error_of_read_error

let require_persisted_sources_readable () =
  let store = backend () in
      Board.with_persist_lock store (fun () ->
        let open Result.Syntax in
        let* () = Board.require_posts_source_readable store in
        Board.require_comments_source_readable store)
      |> Result.map_error (fun error ->
          Board.board_error_of_read_error (Board.Read_source_unavailable error))

let get_post_and_comments_unchecked ~post_id =
  let store = backend () in
      Board.read_post_and_comments store ~post_id
      |> Result.map_error Board.board_error_of_read_error

let get_post_and_comments ~reader ~post_id =
  let store = backend () in
  match Board.observe_post_and_comments store ~post_id
        |> Result.map_error Board.board_error_of_read_error with
  | Ok (post, observation) ->
    if not (Board_access.can_read ~reader post) then Error (Board.Post_not_found post_id)
    else (match observation.completeness with
      | Board.Source_complete -> Ok (post, observation.comments)
      | Board.Source_incomplete error ->
        Error (Board.board_error_of_read_error (Board.Read_source_unavailable error)))
  | Error _ as error -> error

(* One owner for board-operation failure lines. A re-vote is a routine
   re-click at debug, a missing target is an ordinary race at info, and
   only malformed input, IO, auth, duplicate-create and recipient-lookup problems warn. *)
let log_board_error ~op ~ids (e : Board_types.board_error) =
  (match e with
   | Board_types.Already_voted _ ->
       Log.BoardLog.debug
   | Board_types.Post_not_found _ | Board_types.Comment_not_found _ ->
       Log.BoardLog.info
   | Board_types.Invalid_id _ | Board_types.Io_error _ | Board_types.Validation_error _
   | Board_types.Already_exists _ | Board_types.Unauthorized _
   | Board_types.Recipient_lookup_failed _ -> Log.BoardLog.warn)
    "board %s failed: %s: %s" op ids (Board_types.show_board_error e)

(* The write landed, but the post needed for a Keeper signal is missing. *)
let log_signal_skip ~op ~read ~id detail =
  Log.BoardLog.warn "board %s skipped: %s failed for %s: %s" op read id detail

let add_comment_with_unresolved ~reader ~post_id ~author ~content ?parent_id
    ?(ttl_hours = Board.Limits.default_ttl_hours) ?attachment_ids () =
  let open Result.Syntax in
  let store = backend () in
  let* () = Board_write_target.prepare store (Reply (post_id, parent_id)) in
      (match
         Board.add_comment_with_audience store ~reader ~lookup:(recipient_lookup ())
           ~post_id ~author ~content ?parent_id ~ttl_hours ?attachment_ids ()
       with
      | Ok creation ->
          let comment = creation.comment in
          (* Both events name the post by the id the store read from the
             caller's text. A Keeper's queue knows a comment by this id too,
             so under any other spelling the same comment waits twice. *)
          let post_id = Board.Post_id.to_string comment.post_id in
          let cid = Board.Comment_id.to_string comment.id in
          let auth = Board.Agent_id.to_string comment.author in
          (match Board.read_post store ~post_id with
          | Ok post ->
              emit_board_signal
                { signal =
                    { kind =
                        Board_comment_added
                          { comment_id = comment.id; parent_id = comment.parent_id }
                    ; post_id
                    ; author = auth
                    ; title = post.title
                    ; content
                    ; hearth = post.hearth
                    ; updated_at = Some post.updated_at
                    }
                ; audience = creation.audience
                }
          | Error e ->
              log_signal_skip ~op:"signal" ~read:"read_post" ~id:post_id
                (Board_types.show_board_read_error e));
          emit_board_sse_event ~visibility:(visibility_of_post store ~post_id)
            (Comment_added { post_id; comment_id = cid; author = auth });
          Ok (comment, creation.unresolved)
      | Error _ as err -> err)

let add_comment ~reader ~post_id ~author ~content ?parent_id ?ttl_hours ?attachment_ids () =
  add_comment_with_unresolved ~reader ~post_id ~author ~content ?parent_id ?ttl_hours ?attachment_ids ()
  |> Result.map fst

let current_vote_for_post ~reader ~voter ~post_id =
  Board_voting.current_for_reader (backend ()) ~reader ~voter
    ~target:(Board.Reaction_post, post_id)

let current_vote_for_comment ~reader ~voter ~comment_id =
  Board_voting.current_for_reader (backend ()) ~reader ~voter
    ~target:(Board.Reaction_comment, comment_id)

let current_votes ~reader ~voter ~targets =
  Board_voting.current_for_reader_batch (backend ()) ~reader ~voter ~targets

(* A vote is thread activity the voted-on author can act on, so it travels
   the same hook as comments and reactions. The signal's [author] is the
   voter, the actor; [target_author] names whose writing was voted on, so the
   keeper router can wake exactly that lane without a second store read. *)
let emit_vote_board_signal ~target ~target_author ~voter ~direction
    (post : Board.post) =
  emit_board_signal
    { signal =
        { kind = Board_vote_cast { target; target_author; voter; direction }
        ; post_id = Board.Post_id.to_string post.id
        ; author = voter
        ; title = post.title
        ; content = post.body
        ; hearth = post.hearth
        ; updated_at = Some post.updated_at
        }
    ; audience = Board.audience_for_vote
    }

(* The Keeper signal describes the successful write. A hook can yield or
   change the Board, so check visibility separately for the public stream. *)
let announce_vote store (receipt : Board_voting.receipt) =
  let target = Board_vote_key.target receipt.vote in
  let voter = Board.Agent_id.to_string (Board_vote_key.voter receipt.vote) in
  let target_author = Board.Agent_id.to_string receipt.target_author in
  let direction = receipt.direction in
  let id = Board.reaction_target_id_to_string target in
  let signal_target, event =
    match target with
    | Board.Reaction_post_target _ ->
      Vote_on_post id, Post_voted { post_id = id; voter; direction }
    | Board.Reaction_comment_target _ ->
      Vote_on_comment id, Comment_voted { comment_id = id; voter; direction }
  in
  (match receipt.parent with
   | Some post ->
     emit_vote_board_signal ~target:signal_target ~target_author ~voter ~direction post
   | None ->
     log_signal_skip ~op:"vote signal" ~read:"parent at publication" ~id
       "parent unavailable");
  let visibility =
    if Board_voting.public_after_hooks store receipt then Some Board.Public else None
  in
  emit_board_sse_event ~visibility event

let dispatch_vote ~op ~target ~voter ~id cast =
  let store = backend () in
  let result =
    let open Result.Syntax in
    let* () = Board_write_target.prepare store target in
    cast store
  in
  match result with
  | Ok receipt ->
    (* Maintain the source even when the notification needs no read. *)
    Board_core_persist.maybe_sweep store;
    announce_vote store receipt;
    Ok receipt.score
  | Error error as refused ->
    log_board_error ~op ~ids:(Printf.sprintf "target=%s voter=%s" id voter) error;
    refused

let vote ~reader ~voter ~post_id ~direction =
  dispatch_vote ~op:"vote" ~target:(Board_write_target.Post post_id)
    ~voter ~id:post_id (fun store ->
      Board_voting.vote store ~reader ~voter ~post_id ~direction)

let vote_comment ~reader ~voter ~comment_id ~direction =
  dispatch_vote ~op:"vote_comment" ~target:(Board_write_target.Comment comment_id)
    ~voter ~id:comment_id (fun store ->
      Board_voting.vote_comment store ~reader ~voter ~comment_id ~direction)

let post_for_reaction_target store ~target_type ~target_id =
  match target_type with
  | Board.Reaction_post ->
      Board.read_post store ~post_id:target_id
      |> Result.map_error Board.board_error_of_read_error
  | Board.Reaction_comment ->
      (match Board.get_comment store ~comment_id:target_id with
       | Error _ as err -> err
       | Ok comment ->
           let post_id = Board.Post_id.to_string comment.post_id in
           Board.read_post store ~post_id
           |> Result.map_error Board.board_error_of_read_error)

let readable_reaction_target ~reader ~target_type ~target_id =
  let store = backend () in
  match post_for_reaction_target store ~target_type ~target_id with
  | Ok post when Board_access.can_read ~reader post -> Ok post
  | Ok _ ->
    Error (match target_type with
      | Board.Reaction_post -> Board.Post_not_found target_id
      | Board.Reaction_comment -> Board.Comment_not_found target_id)
  | Error _ as error -> error

let prepare_reaction_target store ~target_type ~target_id =
  let target = match target_type with
    | Board.Reaction_post -> Board_write_target.Post target_id
    | Board.Reaction_comment -> Board_write_target.Comment target_id in
  Board_write_target.prepare store target

let require_readable_target ~reader ~target_type ~target_id =
  let open Result.Syntax in
  let* () = prepare_reaction_target (backend ()) ~target_type ~target_id in
  readable_reaction_target ~reader ~target_type ~target_id |> Result.map ignore

let require_readable_reply_target ~reader ~post_id ~parent_id ~promotes_attachments =
  let open Result.Syntax in
  let store = backend () in
  let* () = Board_write_target.prepare ~confirm_current:promotes_attachments
      store (Reply (post_id, parent_id)) in
  let* post = readable_reaction_target ~reader ~target_type:Board.Reaction_post ~target_id:post_id in
  match parent_id with
  | None -> Ok ()
  | Some raw ->
    let* parent = Board.Comment_id.of_string raw in
    Board.with_persist_lock store (fun () ->
      let* () = Board_comments_source.require_readable store in
      Board.with_lock store (fun () ->
        Board_comments.require_reply_parent_unlocked store post.id (Some parent)))

let emit_reaction_board_signal store (toggled : Board.reaction_toggle_result) =
  match
    Board.read_post store ~post_id:(Board.Post_id.to_string toggled.post_id)
    |> Result.map_error Board.board_error_of_read_error
  with
  | Ok post ->
      emit_board_signal
        { signal =
            { kind =
                Board_reaction_changed
                  { target_type =
                      Board.reaction_target_type_of_target toggled.target
                  ; target_id = Board.reaction_target_id_to_string toggled.target
                  ; user_id = Board.Agent_id.to_string toggled.user_id
                  ; emoji = toggled.emoji
                  ; reacted = toggled.reacted
                  }
            ; post_id = Board.Post_id.to_string post.id
            ; author = Board.Agent_id.to_string toggled.user_id
            ; title = post.title
            ; content = post.body
            ; hearth = post.hearth
            ; updated_at = Some post.updated_at
            }
        ; audience = Board.audience_for_reaction
        }
  | Error e ->
      Log.BoardLog.warn
        "board reaction signal skipped: target=%s:%s user=%s emoji=%s: %s"
        (Board.reaction_target_type_to_string
           (Board.reaction_target_type_of_target toggled.target))
        (Board.reaction_target_id_to_string toggled.target)
        (Board.Agent_id.to_string toggled.user_id) toggled.emoji
        (Board_types.show_board_error e)

type reaction_write =
  { post_id : Board.Post_id.t
  ; reaction : Board.reaction_toggle_result
  }

let toggle_reaction ~reader ~target_type ~target_id ~user_id ~emoji =
  let open Result.Syntax in
  let store = backend () in
  let* () = prepare_reaction_target store ~target_type ~target_id in
  match readable_reaction_target ~reader ~target_type ~target_id with
  | Error _ as error -> error
  | Ok _ ->
  let result =
        (match Board.toggle_reaction store ~reader ~target_type ~target_id ~user_id ~emoji with
         | Ok toggled as ok ->
             emit_reaction_board_signal store toggled;
             ok
         | Error _ as err -> err)
  in
  (match result with
   | Ok toggled ->
       let store = backend () in
       let visibility = match Board.read_post store ~post_id:(Board.Post_id.to_string toggled.post_id) with
         | Ok post -> Some post.visibility
         | Error _ -> None in
       emit_board_sse_event ~visibility
         (Reaction_changed
            {
              target_type =
                Board.reaction_target_type_of_target toggled.target;
              target_id = Board.reaction_target_id_to_string toggled.target;
              user_id = Board.Agent_id.to_string toggled.user_id;
              emoji = toggled.emoji;
              reacted = toggled.reacted;
            })
   | Error e ->
       log_board_error ~op:"reaction"
         ~ids:(Printf.sprintf "target=%s:%s user=%s emoji=%s"
           (Board.reaction_target_type_to_string target_type)
           target_id user_id emoji) e);
  Result.map (fun (reaction : Board.reaction_toggle_result) -> { post_id = reaction.post_id; reaction }) result

let list_reactions_batch ~reader ~targets ?user_id () =
  let store = backend () in
  Board_core_persist.maybe_sweep store;
  let user_id = Board_reactions.normalize_reaction_user_id user_id in
  (* Parse target IDs up front (pure CPU, no locks) so invalid IDs are skipped
     and we know whether any valid comment target requires checking the
     comments source under [persist_mutex]. *)
  let has_valid_comment = ref false in
  let parsed_targets =
    List.filter_map
      (fun (target_type, target_id) ->
         match target_type with
         | Board.Reaction_post ->
           (match Board.Post_id.of_string_for_read target_id with
            | Ok pid -> Some (`Post (Board.Post_id.to_string pid))
            | Error _ -> None)
         | Board.Reaction_comment ->
           (match Board.Comment_id.of_string target_id with
            | Ok cid ->
              has_valid_comment := true;
              Some (`Comment (Board.Comment_id.to_string cid))
            | Error _ -> None))
      targets
  in
  let open Result.Syntax in
  Board.with_persist_lock store (fun () ->
    let* () =
      if !has_valid_comment then
        Board.require_comments_source_readable store
        |> Result.map_error (fun error ->
          Board.board_error_of_read_error (Board.Read_source_unavailable error))
      else Ok ()
    in
    let* () = Board_reactions_source.require_readable store in
    Board.with_lock store (fun () ->
      let visible_targets =
        List.filter_map
          (function
            | `Post post_key ->
              (match Hashtbl.find_opt store.Board.posts post_key with
               | Some post when Board_access.can_read ~reader post ->
                 Some (Board.Reaction_post, post_key)
               | Some _ | None -> None)
            | `Comment comment_key ->
              (match Hashtbl.find_opt store.Board.comments comment_key with
               | None -> None
               | Some (comment : Board.comment) ->
                 let post_key = Board.Post_id.to_string comment.post_id in
                 (match Hashtbl.find_opt store.Board.posts post_key with
                  | Some post when Board_access.can_read ~reader post ->
                    Some (Board.Reaction_comment, comment_key)
                  | Some _ | None -> None)))
          parsed_targets
      in
      let typed_targets =
        List.filter_map
          (fun (target_type, target_id) ->
             match Board.reaction_target_of_string target_type target_id with
             | Ok target -> Some target
             | Error _ -> None)
          visible_targets
      in
      let rows =
        Board_reactions.reaction_summaries_batch_unlocked
          store ~targets:typed_targets ?user_id ()
      in
      Ok
        (List.map
           (fun (target, summaries) ->
              ( ( Board.reaction_target_type_of_target target
                , Board.reaction_target_id_to_string target )
              , summaries ))
           rows)))

let post_visible_in_store ~reader store post_id =
  match Hashtbl.find_opt store.Board.posts post_id with
  | Some post -> Board_access.can_read ~reader post
  | None -> false

let stats ~reader () =
  let store = backend () in
  Board.with_lock store (fun () ->
    let now = Time_compat.now () in
    let post_count, expired_posts = Hashtbl.fold (fun _ (post : Board.post) (count, expired) ->
      if Board_access.can_read ~reader post then
        count + 1, expired + (if post.expires_at > 0. && post.expires_at < now then 1 else 0)
      else count, expired) store.Board.posts (0, 0) in
    let comment_count = Hashtbl.fold (fun _ (comment : Board.comment) count ->
      if post_visible_in_store ~reader store (Board.Post_id.to_string comment.post_id)
      then count + 1 else count) store.Board.comments 0 in
    `Assoc ["post_count", `Int post_count; "comment_count", `Int comment_count;
      "expired_pending", `Int expired_posts; "last_sweep", `Float store.last_sweep;
      "backend", `String "jsonl"])

let list_comments ~reader ?(limit = 1000) () =
  let store = backend () in
  Board_core_persist.maybe_sweep store;
  Board.with_lock store (fun () ->
    Board_comments.list_newest_comments_unlocked
      store
      ~predicate:(fun (comment : Board.comment) ->
        post_visible_in_store ~reader store (Board.Post_id.to_string comment.post_id))
      ~limit
      ())

let list_hearths ~reader () =
  let store = backend () in
  (* Like the other Board reads, this schedules the periodic sweep and flush.
     The flusher runs them later, so this read still sees the posts they
     remove. *)
  Board_core_persist.maybe_sweep store;
  Board.with_lock store (fun () ->
    let counts : (string, int ref) Hashtbl.t = Hashtbl.create 32 in
    Hashtbl.iter (fun _ (post : Board.post) ->
      if Board_access.can_read ~reader post then
        match post.hearth with
        | None -> ()
        | Some hearth ->
          (match Hashtbl.find_opt counts hearth with
           | Some r -> incr r
           | None -> Hashtbl.add counts hearth (ref 1)))
      store.Board.posts;
    Hashtbl.fold (fun k r acc -> (k, !r) :: acc) counts []
    |> List.sort (fun (a, x) (b, y) ->
      let c = Int.compare y x in if c = 0 then String.compare a b else c))

let set_pinned ~post_id ~pinned =
  write_post ~post_id (if pinned then Post_pinned else Post_unpinned) (fun store post_id ->
    Board.set_pinned store ~post_id ~pinned)

let set_closed ?authorize ~post_id ~closed_by ~successor ~summary () =
  write_post ~post_id Post_closed (fun store post_id ->
    Board.set_closed ?authorize store ~post_id ~closed_by ~successor ~summary ())

let reopen_post ?authorize ~post_id () =
  write_post ~post_id Post_reopened (fun store post_id ->
    Board.reopen ?authorize store ~post_id)

let reopen ~post_id = reopen_post ~post_id ()

let reopen_authorized ~authorize ~post_id = reopen_post ~authorize ~post_id ()

let delete_post ~authorization ~post_id =
  let store = backend () in
  let open Result.Syntax in
  let* pid = Board.Post_id.of_string post_id in
  let post_id = Board.Post_id.to_string pid in
  let visibility = visibility_of_post store ~post_id in
  match Board.delete_post store ~authorization ~post_id with
  | Ok ((Board.Durable_deletion | Board.Deletion_persistence_pending _) as outcome) ->
    emit_board_sse_event ~visibility (Post_changed { post_id; change = Post_deleted });
    Ok outcome
  | Ok (Board.Deletion_decision_pending _) as pending -> pending
  | Error _ as refused -> refused

type comment_hit =
  { post : Board.post
  ; comment : Board.comment
  ; offset : int
  }

type search_result =
  | In_posts of { posts : Board.post list; more : bool }
  | In_comments of { comments : comment_hit list; more : bool }
  | Nowhere

(* [items] hold every word of [query] and come newest first. Those that hold
   the whole query in one piece go before those that hold its words apart. *)
let whole_query_first ~query ~text items =
  let whole, apart =
    Seq.partition
      (fun item -> String_util.contains_query_term_ci (text item) query)
      (Seq.memoize items)
  in
  Seq.append whole apart

(* At most [limit] hits, and whether there are others. *)
let first limit hits =
  let found = List.of_seq (Seq.take (limit + 1) hits) in
  List.take limit found, List.compare_length_with found limit > 0

(* The comments that hold every word, each with the post it answers. The store
   lock is held to list the comments and, for one hit at a time, to look up its
   post and thread, but not to read the text. A comment that left its thread in
   between is no hit. *)
let comments_holding (store : Board.store) ~reader ~query ~limit =
  let text (comment : Board.comment) = comment.content in
  let place (comment : Board.comment) =
    Board.with_lock store (fun () ->
      match Hashtbl.find_opt store.Board.posts (Board.Post_id.to_string comment.post_id) with
      | Some post when Board_access.can_read ~reader post ->
        Board_comments.thread_unlocked store comment.post_id
        |> List.find_index (fun other ->
          Board_comments.compare_comments_oldest_first other comment = 0)
        |> Option.map (fun offset -> { post; comment; offset })
      | Some _ | None -> None)
  in
  Board.with_lock store (fun () ->
    Hashtbl.fold (fun _ comment all -> comment :: all) store.Board.comments [])
  |> List.filter (fun comment ->
    String_util.contains_all_query_terms_ci (text comment) query)
  |> List.sort (fun a b -> Board_comments.compare_comments_oldest_first b a)
  |> List.to_seq
  |> whole_query_first ~query ~text
  |> Seq.filter_map place
  |> first limit

(* Matching may read the text of every post, so it is a pool job and runs after
   the store lock is given back: a post is a value that does not change, and the
   lock is held only to list them. The comments are more text than the posts and
   are read only when no post answers. *)
let search ~reader ~query ~limit =
  let store = backend () in
  let limit = max 1 limit in
  let posts, more =
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      Board.search_posts store ~predicate:(fun (_ : Board.post) -> true) ~limit:max_int
      |> List.to_seq
      |> Seq.filter (fun post ->
        Board_access.can_read ~reader post && post_matches_text query post)
      |> whole_query_first ~query ~text:post_search_text
      |> first limit)
  in
  match posts with
  | _ :: _ -> Ok (In_posts { posts; more })
  | [] ->
    let open Result.Syntax in
    (* A row that was not read may be the one that answers, and a thread
       without it counts its offsets wrong. Asked before the comments are
       listed, because asking can read a refused source again, and outside the
       pool, because it waits for the write that holds persistence. *)
    let+ () = require_persisted_sources_readable () in
    (match
       Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
         comments_holding store ~reader ~query ~limit)
     with
     | [], _ -> Nowhere
     | (_ :: _ as comments), more -> In_comments { comments; more })

let flush () =
  match Atomic.get backend_state with
  | Active (store, _, _) -> Board.flush_dirty store
  | Uninitialized -> ()

let karma_score_for_direction = Board.karma_score_for_direction

let get_karma_ledger ~reader ?agent ?(limit = max_int) () =
  let store = backend () in
  let events = Board.build_karma_ledger store in
  Board.with_lock store (fun () ->
    events |> List.filter (fun (event : Board.karma_event) ->
      let post_id = Board.karma_post_id_locked store event in
      (match post_id with Some id -> post_visible_in_store ~reader store id | None -> false)
      && (match agent with None -> true | Some name -> String.equal name event.recipient))
    |> List.take limit)

type cached_reader_karma = {
  rk_store : Board.store;
  rk_index : (string * (string * int) list) list;
  rk_totals : (string * int) list;
}

let reader_karma_cache_mu = Stdlib.Mutex.create ()
let reader_karma_cache : (string, cached_reader_karma) Hashtbl.t = Hashtbl.create 16
let reader_karma_cache_max = 32

let get_all_karma ~reader () =
  let store = backend () in
  if Board_access.is_operator reader then Board.get_all_karma store
  else
    let index = Board.get_karma_by_post store in
    let compute () =
      Board.with_lock store (fun () ->
        index |> List.filter_map (fun (author, posts) ->
          let score = List.fold_left (fun total (post_id, delta) ->
            if post_visible_in_store ~reader store post_id then total + delta else total) 0 posts in
          if score = 0 then None else Some (author, score))
        |> List.sort (fun (a, x) (b, y) -> let c = Int.compare y x in if c = 0 then String.compare a b else c))
    in
    match reader with
    | Board_access.Operator -> Board.get_all_karma store
    | Board_access.Named _ ->
      (* Named carries an arbitrary [addressed_by] closure; never memoize by key. *)
      compute ()
    | Board_access.Anonymous | Board_access.Workspace_member _ ->
      let key = Board_access.cache_key reader in
      let hit =
        Stdlib.Mutex.protect reader_karma_cache_mu (fun () ->
          match Hashtbl.find_opt reader_karma_cache key with
          | Some cached when cached.rk_store == store && cached.rk_index == index ->
            Some cached.rk_totals
          | Some _ | None -> None)
      in
      match hit with
      | Some totals -> totals
      | None ->
        let totals = compute () in
        Stdlib.Mutex.protect reader_karma_cache_mu (fun () ->
          if Hashtbl.length reader_karma_cache >= reader_karma_cache_max
             && not (Hashtbl.mem reader_karma_cache key)
          then Hashtbl.clear reader_karma_cache;
          Hashtbl.replace reader_karma_cache key
            { rk_store = store; rk_index = index; rk_totals = totals });
        totals

let started () =
  match Atomic.get backend_state with
  | Active (_, _, _) -> Some (backend ())
  | Uninitialized -> None

(** {1 SubBoard operations} *)

let sub_board_for_reader ~reader (board : Board.sub_board) =
  let store = backend () in
  Board.with_lock store (fun () ->
    let post_count = Hashtbl.fold (fun _ (post : Board.post) count ->
      if Board_access.can_read ~reader post && Option.equal String.equal post.hearth (Some board.slug)
      then count + 1 else count) store.Board.posts 0 in
    { board with post_count })

let sub_board_saved ~reader board =
  emit_board_sse_event ~visibility:None Board_changed;
  sub_board_for_reader ~reader board

let create_sub_board ~reader ~slug ~name ~description ~owner ?members ?access () =
  let store = backend () in
      Board.create_sub_board store ~slug ~name ~description ~owner ?members ?access ()
      |> Result.map (sub_board_saved ~reader)

let get_sub_board ~reader ~sub_board_id =
  let store = backend () in
    Board.get_sub_board store ~sub_board_id |> Result.map (fun (board : Board.sub_board) ->
      let counts = list_hearths ~reader () in
      { board with post_count = (match List.assoc_opt board.slug counts with None -> 0 | Some count -> count) })

let list_sub_boards ~reader () =
  let store = backend () in
  Board.read_sub_boards store |> Result.map (fun boards ->
    let counts = list_hearths ~reader () in
    List.map (fun (board : Board.sub_board) ->
      { board with post_count = (match List.assoc_opt board.slug counts with None -> 0 | Some count -> count) }) boards)

let delete_sub_board ~authorization ~sub_board_id =
  let store = backend () in
  match Board.delete_sub_board store ~authorization ~sub_board_id with
  | Ok ((Board.Durable_deletion | Board.Deletion_persistence_pending _) as outcome) ->
    emit_board_sse_event ~visibility:None Board_changed;
    Ok outcome
  | Ok (Board.Deletion_decision_pending _) as pending -> pending
  | Error _ as refused -> refused

let update_sub_board ~reader ~sub_board_id ?name ?description ?members ?access () =
  let store = backend () in Board.update_sub_board store ~sub_board_id ?name ?description ?members ?access ()
      |> Result.map (sub_board_saved ~reader)
