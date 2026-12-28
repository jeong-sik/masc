(* A document is validated once at the boundary. A replay invokes the same
   decoder. It retains the caller's JSON, never the URLs assigned by Discord. *)
open Result.Syntax
open Connector_laws
module C = Discord_components
module W = Connector_choice.Wire

type placement = Image | Gallery | File
type usage =
  { nodes : int
  ; characters : int
  ; actions : int
  ; refs : (string * placement) list
  ; visible_ids : string list }

let empty = { nodes = 0; characters = 0; actions = 0; refs = []; visible_ids = [] }
(* Keep diagnostics relative to the authored array, before the generated
   summary and file displays. Only schema names enter a path. *)
type subject = Field | Unknown_type | Component of int
type problem = { path : string list; subject : subject; detail : string }
let error detail = Error { path = []; subject = Field; detail }
let at key issue = { issue with path = key :: issue.path }
let explain check =
  Result.map_error (fun { path; subject; detail } ->
    let location = match subject with
      | Field | Unknown_type -> String.concat "." path
      | Component n -> Printf.sprintf "%s (type %d)" (String.concat "." path) n
    in
    "Discord components: " ^ (if location = "" then detail else location ^ " — " ^ detail))
    (check ())
;;
let ensure ok detail = if ok then Ok () else error detail

let merge a b =
  let nodes = a.nodes + b.nodes and characters = a.characters + b.characters in
  let* () = ensure (nodes <= C.max_components)
    (Printf.sprintf "at most %d components, including the message and files" C.max_components) in
  let* () = ensure (characters <= C.text_limit)
    (Printf.sprintf "Text Displays including content exceed %d characters" C.text_limit) in
  Ok { nodes; characters; actions = a.actions + b.actions; refs = b.refs @ a.refs
     ; visible_ids = b.visible_ids @ a.visible_ids }
;;

let within ~limit text =
  String.trim text <> "" && String_util.is_valid_utf8 text && String_util.utf8_length text <= limit
;;

let repeated key = error ("duplicate field " ^ key)

let shape allowed = function
  | `Assoc fields ->
    let rec unique position remaining = function
      | [] -> Ok ()
      | (key, _) :: tail ->
        if List.mem key remaining then
          unique (position + 1) (List.filter (fun k -> not (String.equal key k)) remaining) tail
        else
          (* The unexpected name itself may contain a private value. *)
          match List.find_opt (String.equal key) allowed with
          | Some name -> repeated name
          | None ->
            error (Printf.sprintf "unknown field #%d. Allowed fields are %s"
                     position (String.concat ", " allowed))
    in
    unique 1 allowed fields
  | _ -> error "expected an object"
;;

let string ?(limit = max_int) key node =
  match W.string key node with
  | Some value when within ~limit value -> Ok value
  | Some _ | None -> error ("missing, empty or overlong " ^ key)
;;

let optional key check node =
  match W.field key node with
  | None -> Ok ()
  | Some value -> ensure (check value) ("invalid " ^ key)
;;

let boolean key = optional key (function `Bool _ -> true | _ -> false)
let integer lo hi = function `Int n -> lo <= n && n <= hi | _ -> false
let short limit = function `String value -> within ~limit value | _ -> false
let description = function `Null -> true | other -> short C.description_limit other

let many ~key ~limit values f =
  match values with
  | `List (_ :: _ as items) when List.compare_length_with items limit <= 0 ->
    let rec loop index used = function
      | [] -> Ok used
      | item :: rest ->
        let* current =
          Result.map_error (fun err -> at (Printf.sprintf "%s[%d]" key index) err) (f item)
        in
        let* next = merge used current in
        loop (index + 1) next rest
    in
    loop 0 empty items
  | _ -> error (Printf.sprintf "expected a list with 1 to %d entries" limit)
;;

let children ?(limit = C.max_components) key node f =
  match W.field key node with
  | Some values -> many ~key ~limit values f
  | None -> error ("missing " ^ key)
;;

let https url =
  match Url_text.read url with
  | None -> false
  | Some uri ->
  match Uri.scheme uri, Uri.host uri, Uri.userinfo uri with
  | Some "https", Some host, None ->
    host <> "" && not (String.exists (fun c -> c <= ' ' || c = '\127' || c = '\\') url)
  | _ -> false
;;

let attachment = "attachment://"

let attachment_id url =
  let n = String.length attachment in
  if String.starts_with ~prefix:attachment url then Some (String.sub url n (String.length url - n))
  else None
;;

(* A hidden reference still participates in approval, MIME checks and
   delivery. A visible sibling may refer to the same file. *)
let apply_spoiler node used =
  if W.field "spoiler" node = Some (`Bool true) then { used with visible_ids = [] }
  else used
;;

let media_ref use key node =
  match W.field key node with
  | None -> error ("missing " ^ key)
  | Some media ->
    let* () = Result.map_error (at key) (shape [ "url" ] media) in
    let* url = Result.map_error (at key) (string "url" media) in
    match attachment_id url with
    | Some id -> Ok (apply_spoiler node { empty with refs = [ id, use ]; visible_ids = [id] })
    | None ->
      let* () = ensure (use <> File && https url)
        "use attachment://<attachment_id> for files, or HTTPS for public media" in
      Ok empty
;;

let media use node =
  let* () = optional "description" description node in
  let* () = boolean "spoiler" node in
  media_ref use "media" node
;;

(* ComponentEmojiForRequest requires a name even for a custom icon.
   A missing or null ID denotes a Unicode emoji. *)
let link_emoji node =
  let* () = shape [ "id"; "name"; "animated" ] node in
  let* () = boolean "animated" node in
  let* name = string ~limit:Discord_wire.Emoji.name_limit "name" node in
  match W.optional "id" node with
  | None -> error "invalid emoji ID"
  | Some None when W.field "animated" node = Some (`Bool true) ->
    error "animated emoji require a custom emoji ID"
  | Some id ->
    ensure (Discord_wire.Emoji.valid ~id ~name) "expected a Unicode emoji or a custom emoji name and ID"
;;

let link kind node =
  let menu = kind = Link_item in
  let keys = [ "type"; "style"; "url"; "label"; "emoji"; "disabled" ] in
  let* () = shape (if menu then "description" :: keys else keys) node in
  let icon = W.field "emoji" node in
  let* () =
    match icon with
    | None -> Ok ()
    | Some icon -> Result.map_error (at "emoji") (link_emoji icon)
  in
  let* () =
    if menu || Option.is_none icon
    then Result.map ignore (string ~limit:C.button_limit "label" node)
    else optional "label" (short C.button_limit) node
  in
  let* () = optional "description" (short 100) node in
  let* () = boolean "disabled" node in
  let* url = string ~limit:512 "url" node in
  let* () = ensure (https url) "link buttons and menu links require HTTPS" in
  Ok { empty with actions = Bool.to_int menu }
;;

let media_keys = [ "media"; "description"; "spoiler" ]

let misplaced kind node =
  (* [Wire.field] intentionally returns None for a repeated discriminator.
     Distinguish it from a missing one once [can_place] has refused it. *)
  let ambiguous key =
    match node with
    | `Assoc fields -> List.mem_assoc key fields && Option.is_none (W.field key node)
    | _ -> false
  in
  if kind = Unsupported then
    if ambiguous "type" then repeated "type" else error "missing or unsupported component type"
  else if kind = Callback then
    if ambiguous "style" then repeated "style" else error "callbacks require masc_ask"
  else error "component not allowed here"
;;

let rec inspect slot node =
  let kind = C.kind node in
  let checked =
    if not (can_place slot kind) then misplaced kind node
    else
      let* used = body kind node in
      merge { empty with nodes = 1 } used
  in
  Result.map_error (fun err ->
    (* Never echo an unrecognised type or replace a child's type. *)
    match err.subject with
    | Unknown_type | Component _ -> err
    | Field ->
      match W.field "type" node with
      | Some (`Int n) when kind <> Unsupported -> { err with subject = Component n }
      | Some _ | None -> { err with subject = Unknown_type }) checked

and body kind node =
  let fields keys = shape ("type" :: keys) node in
  match kind with
  | Action_row ->
    let* () = fields [ "components" ] in
    children ~limit:C.max_buttons "components" node (inspect In_row)
  | Section_layout ->
    let* () = fields [ "components"; "accessory" ] in
    let* text = children ~limit:3 "components" node (inspect In_section) in
    let* accessory =
      match W.field "accessory" node with
      | None -> error "a section requires an accessory"
      | Some item -> Result.map_error (at "accessory") (inspect As_accessory item)
    in
    merge text accessory
  | Text_display ->
    let* () = fields [ "content" ] in
    let* text = string ~limit:C.text_limit "content" node in
    Ok { empty with characters = String_util.utf8_length text }
  | Thumbnail ->
    let* () = fields ("size" :: media_keys) in
    let* () = optional "size" (integer 0 4) node in
    media Image node
  | Media_gallery ->
    let* () = fields [ "items" ] in
    children ~limit:10 "items" node (fun item ->
      let* () = shape media_keys item in
      media Gallery item)
  | File_display ->
    let* () = fields [ "file"; "spoiler" ] in
    let* () = boolean "spoiler" node in
    media_ref File "file" node
  | Separator ->
    let* () = fields [ "spacing"; "divider" ] in
    let* () = optional "spacing" (integer 1 2) node in
    let* () = boolean "divider" node in
    Ok empty
  | Container ->
    let* () = fields [ "components"; "accent_color"; "spoiler" ] in
    let* () = optional "accent_color"
      (function `Null -> true | n -> integer 0 0xffffff n) node in
    let* () = boolean "spoiler" node in
    let* used = children "components" node (inspect In_container) in
    Ok (apply_spoiler node used)
  | Collapsible ->
    let* () = fields [ "items" ] in
    children ~limit:10 "items" node (fun item ->
      let* () = shape [ "components"; "label"; "description"; "expanded" ] item in
      let* _label = string ~limit:100 "label" item in
      let* () = optional "description" (short 100) item in
      let* () = boolean "expanded" item in
      children "components" item (inspect In_fold))
  | Overflow ->
    let* () = fields [ "groups" ] in
    let* used = children ~limit:C.max_actions "groups" node (fun group ->
      let* () = shape [ "label"; "components" ] group in
      let* () = optional "label" (short C.button_limit) group in
      children ~limit:C.max_actions "components" group (inspect In_menu))
    in
    let* () = ensure (used.actions <= C.max_actions) "too many links in overflow menu" in
    Ok used
  | Link_button | Link_item -> link kind node
  | Callback | Unsupported -> error "not a presentation component"
;;

type t =
  { authored : Yojson.Safe.t list
  ; nodes : Yojson.Safe.t list
  ; ids : string list
  ; users : string list
  ; visible_ids : string list
  ; placements : (string * placement) list }

let authored t = t.authored
let mention_user_ids t = t.users
let shows t id = List.mem id t.visible_ids

let text t =
  let body, _attachments = Discord_message_body.read (`Assoc (C.fields_of t.nodes)) in
  Discord_message_body.append ~content:"" body
;;

let distinct xs =
  Int.equal (List.length xs) (List.length (List.sort_uniq String.compare xs))
;;

let make ~content ~mention_user_ids:users ~attachment_ids:ids components =
  explain @@ fun () ->
  let* () = ensure (distinct ids) "duplicate attachment ID" in
  let* authored = match components with
    | `List (_ :: _ as items) -> Ok items
    | _ -> error "expected a nonempty array"
  in
  let lead = C.display (C.with_mentions ~user_ids:users content) in
  let* first = Result.map_error (at "content") (inspect At_root lead) in
  let* rest = many ~key:"components" ~limit:C.max_components components (inspect At_root) in
  let* used = merge first rest in
  let* () = ensure (List.for_all (fun (id, _) -> List.mem id ids) used.refs)
    "a referenced attachment must appear in attachment_ids" in
  (* V2 hides attachments unless a component references them. *)
  let implicit = List.filter (fun id -> not (List.mem_assoc id used.refs)) ids in
  let files = List.map (fun id -> C.file ~url:(attachment ^ id)) implicit in
  let* _total = merge used { empty with nodes = List.length files } in
  Ok { authored; nodes = lead :: (authored @ files); ids; users; placements = used.refs
     ; visible_ids = implicit @ used.visible_ids }
;;

let fits placement mime =
  match placement, String.split_on_char '/' mime with
  | File, _ -> true
  | (Image | Gallery), [ "image"; _ ] | Gallery, [ "video"; _ ] -> true
  | (Image | Gallery), _ -> false
;;

(* Only URL fields can denote a file. Never substitute in prose or labels. *)
let rec wire_value bindings : Yojson.Safe.t -> Yojson.Safe.t = function
  | `List items -> `List (List.map (wire_value bindings) items)
  | `Assoc fields ->
    `Assoc (List.map (function
      | "url", `String url ->
        "url", `String (Option.value (List.assoc_opt url bindings) ~default:url)
      | key, value -> key, wire_value bindings value) fields)
  | (`Int _ | `Intlit _ | `Float _ | `Null | `Bool _ | `String _) as value -> value
;;

let fields t ~uploads =
  explain @@ fun () ->
  let* () = ensure (List.map (fun (id, _, _) -> id) uploads = t.ids)
    "uploads do not match approved attachment_ids" in
  let* () = ensure (distinct (List.map (fun (_, filename, _) -> filename) uploads))
    "ambiguous upload names" in
  let* () = ensure (List.for_all (fun (id, use) ->
    List.exists (fun (actual, _, mime) -> String.equal actual id && fits use mime) uploads)
      t.placements) "thumbnails need images and galleries need images or videos" in
  let bindings =
    List.map (fun (id, name, _) -> attachment ^ id, attachment ^ name) uploads in
  Ok (C.fields_of (if bindings = [] then t.nodes else List.map (wire_value bindings) t.nodes))
;;
