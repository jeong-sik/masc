module I = Cmarkit.Inline

type face =
  { bold : bool
  ; italic : bool
  ; link : int option
  }

let plain = { bold = false; italic = false; link = None }

(* rhwp stores the escaped Command length in a u16 number of UTF-16 units.
   An address that cannot be a field remains part of the literal Markdown. *)
let web_command_suffix = ";1;0;0;"
let max_command_units = 0xffff

let web_target url =
  let rec safe i remaining =
    if remaining < 0 then false
    else if i = String.length url then true
    else
      let decoded = String.get_utf_8_uchar url i in
      let u = Uchar.utf_decode_uchar decoded in
      let escapes = match url.[i] with ':' | ';' | '#' -> 1 | _ -> 0 in
      let units = Uchar.utf_16_byte_length u / 2 + escapes in
      Uchar.utf_decode_is_valid decoded
      && not (Uucp.White.is_white_space u)
      && Uucp.Gc.general_category u <> `Cc
      && not (Uchar.equal u (Uchar.of_char '\\'))
      && safe (i + Uchar.utf_decode_length decoded) (remaining - units)
  in
  if not (safe 0 (max_command_units - String.length web_command_suffix))
     || Option.is_some (Url_userinfo.find url) then None
  else
    match Url_text.read_as_written url with
    | Some uri when Option.is_none (Uri.userinfo uri) ->
      (match Uri.scheme uri with
       | Some ("http" | "https") -> Some url
       | Some _ | None -> None)
    | Some _ | None -> None
;;

let add face text acc = if String.equal text "" then acc else (face, text) :: acc

(* The HWPX text writer encodes tab and LF as elements and drops the other
   C0 controls. Preserve the source spelling of an unrepresentable entity. *)
let representable text =
  let rec loop i =
    if i = String.length text then true
    else
      let decoded = String.get_utf_8_uchar text i in
      let point = Uchar.to_int (Uchar.utf_decode_uchar decoded) in
      (match point with
       | 0x09 | 0x0a -> true
       | 0xfffe | 0xffff -> false
       | value -> value >= 0x20)
      && loop (i + Uchar.utf_decode_length decoded)
  in
  loop 0
;;

(* A draft inline stores Markdown as text interleaved with mentions. Parse the
   whole inline once, after restoring the @ names. Keep an unsupported node's
   source, including its delimiters, without activating links inside it. *)
let project source =
  let doc = Cmarkit.Doc.of_string ~strict:false ~locs:true source in
  (* Give each link one address even if its label changes style thousands of
     times. Equal destinations in neighboring links are still distinct fields. *)
  let links = Queue.create () in
  let register url =
    let index = Queue.length links in
    Queue.add url links;
    Some index
  in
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
    | I.Text (text, meta) ->
      if representable text then Some (add face text acc) else literal face acc meta
    | I.Emphasis (em, _) -> visit { face with italic = true } acc (I.Emphasis.inline em)
    | I.Strong_emphasis (em, _) -> visit { face with bold = true } acc (I.Emphasis.inline em)
    | I.Code_span (code, _) -> Some (add face (I.Code_span.code code) acc)
    | I.Break _ -> Some (add face "\n" acc)
    | I.Link (link, meta) ->
      let label = I.Link.text link in
      (match I.Link.reference link with
       | `Inline (def, _) when Option.is_none face.link && not (I.is_empty label) ->
         (match Option.bind (Cmarkit.Link_definition.dest def) (fun (url, _) -> web_target url) with
          | Some url -> visit { face with link = register url } acc label
          | None -> literal face acc meta)
       | `Inline _ | `Ref _ -> literal face acc meta)
    | I.Autolink (link, _) when Option.is_some face.link ->
      Some (add face (fst (I.Autolink.link link)) acc)
    | I.Autolink (link, meta) ->
      (match web_target (fst (I.Autolink.link link)) with
       | Some url -> Some (add { face with link = register url } url acc)
       | None -> literal face acc meta)
    | I.Image (_, meta) | I.Ext_strikethrough (_, meta)
    | I.Ext_math_span (_, meta) | I.Raw_html (_, meta) -> literal face acc meta
    | _ -> None (* Cmarkit.Inline.t is extensible. *)
  in
  match Cmarkit.Block.normalize (Cmarkit.Doc.block doc) with
  | Cmarkit.Block.Paragraph (paragraph, _) ->
    Option.map
      (fun runs -> runs, List.of_seq (Queue.to_seq links))
      (visit plain [] (Cmarkit.Block.Paragraph.inline paragraph))
  | _ -> None
;;

let run_to_json (face, text) =
  `Assoc
    [ "text", `String text
    ; "bold", `Bool face.bold
    ; "italic", `Bool face.italic
    ; "link", (match face.link with None -> `Null | Some n -> `Int n)
    ]
;;

let encode ?(prefix = "") ?(suffix = "") source : Yojson.Safe.t =
  let literal () = `String (prefix ^ source ^ suffix) in
  match String.trim source with
  | "" -> literal ()
  | body ->
    (match project body with
     | None | Some ([], _) -> literal ()
     | Some (reversed, links) ->
       (* CommonMark discards whitespace at paragraph boundaries. Restore
          those bytes outside the formatted ranges. *)
       let first = String.index source body.[0] in
       let stop = first + String.length body in
       let before = prefix ^ String.sub source 0 first in
       let after = String.sub source stop (String.length source - stop) ^ suffix in
       let runs = add plain before (List.rev (add plain after reversed)) in
       if List.for_all (fun (face, _) -> face = plain) runs
       then `String (String.concat "" (List.map snd runs))
       else
         `Assoc
           [ "runs", `List (List.map run_to_json runs)
           ; "links", `List (List.map (fun url -> `String url) links)
           ])
;;
