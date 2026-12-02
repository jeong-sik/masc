(* What a [share] table would show. See share_preview.mli. *)

module U = Yojson.Safe.Util

type state =
  | Found
  | Missing
  | Unreadable

type hearth =
  { name : string
  ; public : int
  ; unlisted : int
  ; internal : int
  ; direct : int
  ; comments : int
  ; post_attachments : int
  ; oldest : float option
  ; newest : float option
  ; sub_board : bool
  }

type table =
  | Table_read
  | Table_unreadable of string

type t =
  { table : table
  ; restart_needed : bool
  ; board_hearths : hearth list
  ; wiki_pages : (string * state) list
  ; artifacts : (string * state) list
  }

let ( let* ) = Result.bind

(* Two tables that do not read are the same to a server: every shared route
   answers 503 under either. *)
let restart_needed ~active ~on_disk =
  match active with
  | None -> false
  | Some active ->
    not
      (Result.equal
         ~ok:Share_config.equal
         ~error:(fun (_ : string) (_ : string) -> true)
         active
         on_disk)
;;

type tally =
  { n_public : int
  ; n_unlisted : int
  ; n_internal : int
  ; n_direct : int
  }

(* Each visibility is written out, so a new visibility stops the build here
   instead of being counted as another one. *)
let tally posts =
  List.fold_left
    (fun so_far (post : Board.post) ->
       match post.visibility with
       | Board.Public -> { so_far with n_public = so_far.n_public + 1 }
       | Board.Unlisted -> { so_far with n_unlisted = so_far.n_unlisted + 1 }
       | Board.Internal -> { so_far with n_internal = so_far.n_internal + 1 }
       | Board.Direct -> { so_far with n_direct = so_far.n_direct + 1 })
    { n_public = 0; n_unlisted = 0; n_internal = 0; n_direct = 0 }
    posts
;;

let earliest = function
  | [] -> None
  | first :: rest -> Some (List.fold_left Float.min first rest)
;;

let latest = function
  | [] -> None
  | first :: rest -> Some (List.fold_left Float.max first rest)
;;

let distinct_attachments posts =
  List.concat_map (fun (post : Board.post) -> post.attachment_ids) posts
  |> List.sort_uniq String.compare
  |> List.length
;;

(* What is shown is what [Shared_post.selected] says, and the three counts of
   shown posts are taken from those posts alone. *)
let hearth_row config ~sub_board_slugs in_hearth name =
  let shown = List.filter (Shared_post.selected config) in_hearth in
  let visible = tally shown in
  let times = List.map (fun (post : Board.post) -> post.created_at) shown in
  { name
  ; public = visible.n_public
  ; unlisted = visible.n_unlisted
  ; internal = visible.n_internal
  ; direct = (tally in_hearth).n_direct
  ; comments =
      List.fold_left (fun total (post : Board.post) -> total + post.reply_count) 0 shown
  ; post_attachments = distinct_attachments shown
  ; oldest = earliest times
  ; newest = latest times
  ; sub_board =
      List.exists
        (fun slug -> String.equal (Share_config.normalize_hearth slug) name)
        sub_board_slugs
  }
;;

(* The posts of each hearth in one pass. [Shared_post.selected] matches a
   hearth after the same normalisation. *)
let by_hearth posts =
  let table = Hashtbl.create 16 in
  List.iter
    (fun (post : Board.post) ->
       Option.iter
         (fun hearth ->
            let key = Share_config.normalize_hearth hearth in
            Hashtbl.replace
              table
              key
              (post :: Option.value (Hashtbl.find_opt table key) ~default:[]))
         post.hearth)
    posts;
  table
;;

let hearth_rows config ~sub_board_slugs posts =
  let grouped = by_hearth posts in
  List.map
    (fun name ->
       hearth_row
         config
         ~sub_board_slugs
         (Option.value (Hashtbl.find_opt grouped name) ~default:[])
         name)
    (Share_config.board_hearths config)
;;

let unreadable_table ~restart_needed message =
  { table = Table_unreadable message
  ; restart_needed
  ; board_hearths = []
  ; wiki_pages = []
  ; artifacts = []
  }
;;

let shows_nothing hearth =
  hearth.public + hearth.unlisted + hearth.internal = 0 && not hearth.sub_board
;;

let is_found (_, state) =
  match state with
  | Found -> true
  | Missing | Unreadable -> false
;;

let needs_attention t =
  match t.table with
  | Table_unreadable _ -> true
  | Table_read ->
    List.exists shows_nothing t.board_hearths
    || not (List.for_all is_found t.wiki_pages)
    || not (List.for_all is_found t.artifacts)
;;

(* JSON. *)

let state_to_string = function
  | Found -> "found"
  | Missing -> "missing"
  | Unreadable -> "unreadable"
;;

let state_of_string = function
  | "found" -> Ok Found
  | "missing" -> Ok Missing
  | "unreadable" -> Ok Unreadable
  | other -> Error (Printf.sprintf "unknown state %S" other)
;;

let float_option = function
  | Some value -> `Float value
  | None -> `Null
;;

let hearth_to_yojson hearth : Yojson.Safe.t =
  `Assoc
    [ "name", `String hearth.name
    ; "public", `Int hearth.public
    ; "unlisted", `Int hearth.unlisted
    ; "internal", `Int hearth.internal
    ; "direct", `Int hearth.direct
    ; "comments", `Int hearth.comments
    ; "post_attachments", `Int hearth.post_attachments
    ; "oldest", float_option hearth.oldest
    ; "newest", float_option hearth.newest
    ; "sub_board", `Bool hearth.sub_board
    ]
;;

let named_to_yojson ~key (name, state) : Yojson.Safe.t =
  `Assoc [ key, `String name; "state", `String (state_to_string state) ]
;;

let table_to_yojson : table -> Yojson.Safe.t = function
  | Table_read -> `Assoc [ "state", `String "read" ]
  | Table_unreadable message ->
    `Assoc [ "state", `String "unreadable"; "message", `String message ]
;;

let to_yojson t : Yojson.Safe.t =
  `Assoc
    [ "table", table_to_yojson t.table
    ; "restart_needed", `Bool t.restart_needed
    ; "board_hearths", `List (List.map hearth_to_yojson t.board_hearths)
    ; "wiki_pages", `List (List.map (named_to_yojson ~key:"slug") t.wiki_pages)
    ; "artifacts", `List (List.map (named_to_yojson ~key:"id") t.artifacts)
    ]
;;

(* The accessors of [Yojson.Safe.Util] raise [Type_error]; [of_yojson] answers
   it as an error. *)
let hearth_of_yojson json =
  { name = U.to_string (U.member "name" json)
  ; public = U.to_int (U.member "public" json)
  ; unlisted = U.to_int (U.member "unlisted" json)
  ; internal = U.to_int (U.member "internal" json)
  ; direct = U.to_int (U.member "direct" json)
  ; comments = U.to_int (U.member "comments" json)
  ; post_attachments = U.to_int (U.member "post_attachments" json)
  ; oldest = U.to_float_option (U.member "oldest" json)
  ; newest = U.to_float_option (U.member "newest" json)
  ; sub_board = U.to_bool (U.member "sub_board" json)
  }
;;

let named_of_yojson ~key json =
  let* state = state_of_string (U.to_string (U.member "state" json)) in
  Ok (U.to_string (U.member key json), state)
;;

let table_of_yojson json =
  match U.to_string (U.member "state" json) with
  | "read" -> Ok Table_read
  | "unreadable" -> Ok (Table_unreadable (U.to_string (U.member "message" json)))
  | other -> Error (Printf.sprintf "unknown table state %S" other)
;;

let all results =
  List.fold_left
    (fun collected item ->
       let* values = collected in
       let* value = item in
       Ok (value :: values))
    (Ok [])
    results
  |> Result.map List.rev
;;

let decode json =
  let* table = table_of_yojson (U.member "table" json) in
  let* wiki_pages =
    all (List.map (named_of_yojson ~key:"slug") (U.to_list (U.member "wiki_pages" json)))
  in
  let* artifacts =
    all (List.map (named_of_yojson ~key:"id") (U.to_list (U.member "artifacts" json)))
  in
  Ok
    { table
    ; restart_needed = U.to_bool (U.member "restart_needed" json)
    ; board_hearths =
        List.map hearth_of_yojson (U.to_list (U.member "board_hearths" json))
    ; wiki_pages
    ; artifacts
    }
;;

let of_yojson json =
  match decode json with
  | result -> result
  | exception U.Type_error (message, _) ->
    Error (Printf.sprintf "the share preview is malformed: %s" message)
;;

(* Text for the terminal. *)

let counted count ~one ~many = Printf.sprintf "%d %s" count (if count = 1 then one else many)

let time_range hearth =
  match hearth.oldest, hearth.newest with
  | Some oldest, Some newest ->
    Printf.sprintf
      ", posts from %s to %s"
      (Masc_domain.iso8601_of_unix_seconds oldest)
      (Masc_domain.iso8601_of_unix_seconds newest)
  | Some _, None | None, Some _ | None, None -> ""
;;

let hearth_lines hearth =
  let shown = hearth.public + hearth.unlisted + hearth.internal in
  let headline =
    if shows_nothing hearth
    then
      Printf.sprintf
        "  %s: nothing is shown. No public, unlisted or internal post has this hearth \
         and no sub-board has this slug%s"
        hearth.name
        (if hearth.direct = 0 then "; check the spelling" else "")
    else
      Printf.sprintf
        "  %s: %s shown (public %d, unlisted %d, internal %d), %s, %s%s%s"
        hearth.name
        (counted shown ~one:"post" ~many:"posts")
        hearth.public
        hearth.unlisted
        hearth.internal
        (counted hearth.comments ~one:"comment" ~many:"comments")
        (counted hearth.post_attachments ~one:"post attachment" ~many:"post attachments")
        (time_range hearth)
        (if hearth.sub_board then ", has a sub-board" else "")
  in
  if hearth.direct = 0
  then [ headline ]
  else
    [ headline
    ; Printf.sprintf
        "    %s never shown"
        (counted hearth.direct ~one:"direct post is" ~many:"direct posts are")
    ]
;;

let state_lines ~heading entries =
  match entries with
  | [] -> []
  | _ :: _ ->
    Printf.sprintf "%s (%d)" heading (List.length entries)
    :: List.map
         (fun (name, state) -> Printf.sprintf "  %s: %s" name (state_to_string state))
         entries
;;

let render t =
  let table_lines =
    match t.table with
    | Table_read -> [ "runtime.toml [share]: read" ]
    | Table_unreadable message ->
      [ "runtime.toml [share]: cannot be read: " ^ message
      ; (if t.restart_needed
         then "After a restart every shared route answers 503 until this is fixed."
         else
           "Every shared route answers 503 now or on its next request, until this is \
            fixed and the server restarts.")
      ]
  in
  let restart_lines =
    match t.table, t.restart_needed with
    | Table_read, true ->
      [ "The running server holds another [share] table than this file. Restart it to \
         use this one."
      ]
    | Table_read, false | Table_unreadable _, (true | false) -> []
  in
  let board_lines =
    match t.board_hearths with
    | [] -> []
    | _ :: _ ->
      Printf.sprintf "Board hearths (%d)" (List.length t.board_hearths)
      :: List.concat_map hearth_lines t.board_hearths
  in
  let nothing_chosen =
    match t.table, t.board_hearths, t.wiki_pages, t.artifacts with
    | Table_read, [], [], [] ->
      [ "Nothing is chosen, so every shared route answers an empty list." ]
    | Table_read, _, _, _ | Table_unreadable _, _, _, _ -> []
  in
  List.concat
    [ table_lines
    ; restart_lines
    ; nothing_chosen
    ; board_lines
    ; state_lines ~heading:"Wiki pages" t.wiki_pages
    ; state_lines ~heading:"Artifacts" t.artifacts
    ]
;;
