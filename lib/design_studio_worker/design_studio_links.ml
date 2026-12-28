module Drafts = Design_studio_drafts
module Store = Design_studio_store

open Result.Syntax

type t = string

let text url = url

(* The board returns twenty drafts in a single answer, alongside their notes. *)
let longest_link = 2_048

let parse value =
  let invalid = Error "must be an HTTP or HTTPS URL without credentials" in
  let forbidden c = Char.code c <= 32 || Char.code c = 127 || Char.equal c '\\' in
  if String.exists forbidden value || Option.is_some (Url_userinfo.find value) then invalid
  else
    match Url_text.read_as_written value with
    | None -> invalid
    | Some uri ->
      (match Uri.scheme uri, Uri.userinfo uri with
       | Some ("http" | "https"), None -> Ok value
       | (Some _ | None), _ -> invalid)

let url = Argument_shape.checked parse (Argument_shape.at_most longest_link)

let stored_url raw = Argument_shape.read url "implementation" (`String raw)

let of_design db name =
  (* A null entry is an explicit removal. Filter only after taking the last
     entry, or the preceding link would reappear on the next read. *)
  Store.rows db
    "SELECT draft, url FROM draft_links WHERE seq IN \
     (SELECT MAX(seq) FROM draft_links WHERE design = ? GROUP BY draft) AND url IS NOT NULL"
    [ Store.text name ] (fun row ->
      let* draft = Store.number_at row 0 in
      let* raw = Store.text_at row 1 in
      let+ link = stored_url raw in
      draft, link)

type 'a result_of_change = Saved of 'a | No_draft | Changed

let replace store ~design ~draft ~previous next ~now =
  Store.write store (fun db ->
      let* found = Drafts.find db ~design draft in
      match found with
      | None -> Ok No_draft
      | Some _ ->
        let* links = of_design db design in
        let current = List.assoc_opt draft links in
        if Option.equal String.equal next current then Ok (Saved ())
        else if not (Option.equal String.equal previous current) then Ok Changed
        else
          let+ () = Store.add db "INSERT INTO draft_links(design, draft, url, at) VALUES (?, ?, ?, ?)"
              [ Store.text design; Store.number draft; Store.text_or_null next; Store.real now ] in
          Saved ())

(* The two addresses are edited together. An empty pair records that the
   operator removed the links. A mark is local to one immutable draft. *)
type sources = { view : t option; behavior : t option }
type snapshot = { revision : int; links : sources }

let sources = Argument_shape.(closed (
    let+ view = may "view" url and+ behavior = may "behavior" url in
    { view; behavior }))

let sources_json { revision; links = { view; behavior } } : Yojson.Safe.t =
  let field name = Option.map (fun link -> name, `String (text link)) in
  `Assoc (("revision", `Int revision) :: List.filter_map Fun.id [ field "view" view; field "behavior" behavior ])

let source_key ~design ~draft ~mark =
  [ Store.text design; Store.number draft; Store.text mark ]

let of_element db ~design ~draft ~mark =
  let link row column =
    let* raw = Store.text_or_null_at row column in
    match raw with
    | None -> Ok None
    | Some value ->
      let+ parsed = stored_url value in
      Some parsed in
  let+ row = Store.first db
      "SELECT seq, view_url, behavior_url FROM element_sources \
       WHERE design = ? AND draft = ? AND mark = ? ORDER BY seq DESC LIMIT 1"
      (source_key ~design ~draft ~mark) (fun row ->
        let* revision = Store.number_at row 0 in
        let* view = link row 1 in
        let+ behavior = link row 2 in
        { revision; links = { view; behavior } }) in
  Option.value row ~default:{ revision = 0; links = { view = None; behavior = None } }

let linked_marks db ~design ~draft =
  Store.rows db
    "SELECT mark FROM element_sources WHERE seq IN \
     (SELECT MAX(seq) FROM element_sources WHERE design = ? AND draft = ? GROUP BY mark) \
     AND (view_url IS NOT NULL OR behavior_url IS NOT NULL) ORDER BY mark"
    [ Store.text design; Store.number draft ] (fun row -> Store.text_at row 0)

let replace_sources store ~design ~draft ~mark ~revision next ~now =
  Store.write store (fun db ->
      let* found = Drafts.find db ~design draft in
      match found with
      | None -> Ok No_draft
      | Some _ ->
        let* current = of_element db ~design ~draft ~mark in
        if current.links = next then Ok (Saved current)
        (* An unlink restores the empty pair, but not its earlier revision. *)
        else if current.revision <> revision then Ok Changed
        else
          let* () = Store.add db
              "INSERT INTO element_sources(design, draft, mark, view_url, behavior_url, at) VALUES (?, ?, ?, ?, ?, ?)"
              (source_key ~design ~draft ~mark
               @ [ Store.text_or_null next.view; Store.text_or_null next.behavior; Store.real now ]) in
          let+ saved = of_element db ~design ~draft ~mark in
          Saved saved)
