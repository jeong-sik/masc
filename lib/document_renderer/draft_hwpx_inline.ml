module I = Cmarkit.Inline

type face =
  { bold : bool
  ; italic : bool
  ; href : string option
  }

let plain = { bold = false; italic = false; href = None }

let web_target url =
  let rec safe i =
    if i = String.length url then true
    else
      let decoded = String.get_utf_8_uchar url i in
      let u = Uchar.utf_decode_uchar decoded in
      Uchar.utf_decode_is_valid decoded
      && not (Uucp.White.is_white_space u)
      && Uucp.Gc.general_category u <> `Cc
      && not (Uchar.equal u (Uchar.of_char '\\'))
      && safe (i + Uchar.utf_decode_length decoded)
  in
  if not (safe 0) || Option.is_some (Url_userinfo.find url) then None
  else
    match Url_text.read_as_written url with
    | Some uri when Option.is_none (Uri.userinfo uri) ->
      (match Uri.scheme uri with
       | Some ("http" | "https") -> Some url
       | Some _ | None -> None)
    | Some _ | None -> None
;;

let add face text acc = if String.equal text "" then acc else (face, text) :: acc

(* A draft inline stores Markdown as text interleaved with mentions. Parse the
   whole inline once, after restoring the @ names. Keep an unsupported node's
   source, including its delimiters, without activating links inside it. *)
let project source =
  let doc = Cmarkit.Doc.of_string ~strict:false ~locs:true source in
  let literal face acc meta =
    let loc = Cmarkit.Meta.textloc meta in
    let first = Cmarkit.Textloc.first_byte loc and last = Cmarkit.Textloc.last_byte loc in
    if first < 0 || last < first || last >= String.length source then None
    else Some (add face (String.sub source first (last - first + 1)) acc)
  in
  let rec visit face acc = function
    | I.Inlines (items, _) ->
      List.fold_left
        (fun state item -> Option.bind state (fun acc -> visit face acc item))
        (Some acc) items
    | I.Text (text, _) -> Some (add face text acc)
    | I.Emphasis (em, _) -> visit { face with italic = true } acc (I.Emphasis.inline em)
    | I.Strong_emphasis (em, _) -> visit { face with bold = true } acc (I.Emphasis.inline em)
    | I.Code_span (code, _) -> Some (add face (I.Code_span.code code) acc)
    | I.Break _ -> Some (add face "\n" acc)
    | I.Link (link, meta) ->
      let label = I.Link.text link in
      (match I.Link.reference link with
       | `Inline (def, _) when not (I.is_empty label) ->
         (match Option.bind (Cmarkit.Link_definition.dest def) (fun (url, _) -> web_target url) with
          | Some url -> visit { face with href = Some url } acc label
          | None -> literal face acc meta)
       | `Inline _ | `Ref _ -> literal face acc meta)
    | I.Autolink (link, meta) ->
      (match web_target (fst (I.Autolink.link link)) with
       | Some url -> Some (add { face with href = Some url } url acc)
       | None -> literal face acc meta)
    | I.Image (_, meta) | I.Ext_strikethrough (_, meta)
    | I.Ext_math_span (_, meta) | I.Raw_html (_, meta) -> literal face acc meta
    | _ -> None (* Cmarkit.Inline.t is extensible. *)
  in
  match Cmarkit.Block.normalize (Cmarkit.Doc.block doc) with
  | Cmarkit.Block.Paragraph (paragraph, _) -> visit plain [] (Cmarkit.Block.Paragraph.inline paragraph)
  | _ -> None
;;

let run_to_json (face, text) =
  `Assoc
    [ "text", `String text
    ; "bold", `Bool face.bold
    ; "italic", `Bool face.italic
    ; "href", (match face.href with None -> `Null | Some url -> `String url)
    ]
;;

let encode ?(prefix = "") ?(suffix = "") source : Yojson.Safe.t =
  let literal () = `String (prefix ^ source ^ suffix) in
  match String.trim source with
  | "" -> literal ()
  | body ->
    (match project body with
     | None | Some [] -> literal ()
     | Some reversed ->
       (* CommonMark discards whitespace at paragraph boundaries. Restore
          those bytes outside the formatted ranges. *)
       let first = String.index source body.[0] in
       let stop = first + String.length body in
       let before = prefix ^ String.sub source 0 first in
       let after = String.sub source stop (String.length source - stop) ^ suffix in
       let runs = add plain before (List.rev (add plain after reversed)) in
       if List.for_all (fun (face, _) -> face = plain) runs
       then `String (String.concat "" (List.map snd runs))
       else `List (List.map run_to_json runs))
;;
