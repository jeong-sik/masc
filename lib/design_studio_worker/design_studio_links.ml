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

let of_design db name =
  (* A null entry is an explicit removal. Filter only after taking the last
     entry, or the preceding link would reappear on the next read. *)
  Store.rows db
    "SELECT draft, url FROM draft_links WHERE seq IN \
     (SELECT MAX(seq) FROM draft_links WHERE design = ? GROUP BY draft) AND url IS NOT NULL"
    [ Store.text name ] (fun row ->
      let* draft = Store.number_at row 0 in
      let* raw = Store.text_at row 1 in
      let+ link = Argument_shape.read url "implementation" (`String raw) in
      draft, link)

type result_of_change = Saved | No_draft | Changed

let replace store ~design ~draft ~previous next ~now =
  Store.write store (fun db ->
      let* found = Drafts.find db ~design draft in
      match found with
      | None -> Ok No_draft
      | Some _ ->
        let* links = of_design db design in
        let current = List.assoc_opt draft links in
        if Option.equal String.equal next current then Ok Saved
        else if not (Option.equal String.equal previous current) then Ok Changed
        else
          let+ () = Store.add db "INSERT INTO draft_links(design, draft, url, at) VALUES (?, ?, ?, ?)"
              [ Store.text design; Store.number draft; Store.text_or_null next; Store.real now ] in
          Saved)
