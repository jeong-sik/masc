module Account = Design_studio_account
module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Foundation = Design_studio_foundation
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Records = Design_records_laws
module Reply = Design_studio_reply
module Store = Design_studio_store
module Tools = Design_studio_tools
module Words = Design_studio_words

open Result.Syntax

let wrong why = Error (Reply.Wrong why)
let put (kit : Kit.t) bytes = Kit.down (Bytes.put kit.kept bytes)

let put_parts kit =
  Masc_result_list.map (fun (part, markup) -> Result.map (fun markup -> { Words.part; markup }) (put kit markup))

(* -- The answer, once a draft is kept. Nothing below may say that it is not. -- *)

let pictures (kit : Kit.t) address (drawn : Protocol.drawn) see =
  List.partition_map (fun (shown : Protocol.shown) ->
      match Drawings.file kit.drawings shown.glance with
      | Ok webp ->
        let again = Tools.to_look ~frame:shown.frame [ address ] in
        Either.Left { Reply.webp; instead = Printf.sprintf "The picture at %s finds no room here: %s" shown.frame again }
      | Error why -> Right (Printf.sprintf "The picture at %s %s." shown.frame why))
    (List.filter (fun (shown : Protocol.shown) -> List.mem shown.frame see) drawn.shown)

let also_from (kit : Kit.t) (draft : Drafts.t) = match draft.parent with
  | None -> "", []
  | Some parent ->
    let address = Address.draft draft.design in
    let others = match Store.read kit.store (fun db -> Drafts.also_from db ~design:draft.design ~parent draft.n) with
      | Ok others -> others
      (* The store tells its own trouble, and the draft is kept. *)
      | Error (_ : string) -> [] in
    ", from " ^ address parent,
    (match others with
     | [] -> []
     | _ :: _ -> [ Printf.sprintf "Also from %s: %s." (address parent) (Reply.some (List.map address others)) ])

let answer (kit : Kit.t) design (draft : Drafts.t) ~is_kept ~see ~remarks =
  let address = Kit.address draft in
  let account = Account.of_draft kit design draft ~fetch:true in
  let from, others = also_from kit draft in
  let first = Printf.sprintf "%s %s%s" address is_kept from in
  let first, pictures, unseen = match Account.drawn account with
    | Ok drawn ->
      let pictures, unseen = pictures kit address drawn see in
      let seen = Printf.sprintf "Pictured: %s. %s" (String.concat ", " see) Account.columns in
      first ^ ", and drawn.", pictures, (if pictures = [] then unseen else seen :: unseen)
    | Error Goes_on ->
      Printf.sprintf "%s. %s." first (String.capitalize_ascii (fst (Account.not_drawn address Goes_on))), [], []
    | Error ((Records _ | Flawed _ | Unanswered _) as trouble) ->
      Printf.sprintf "%s, not drawn: %s." first (fst (Account.not_drawn address trouble)), [], [] in
  { Reply.parts = Reply.Lines ((first :: others) @ remarks @ unseen) :: Account.short account; pictures }

(* -- The call. -- *)

let call ~keeper tool sent files =
  let files = List.map (fun (picture : Words.picture) -> `String picture.bytes) files in
  let said = `Assoc [ "tool", `String tool; "sent", `Assoc sent; "files", `List files ] in
  { Drafts.who = keeper; hash = Bytes.name (Yojson.Safe.to_string (Yojson.Safe.sort said)) }

let found (kit : Kit.t) (design : Designs.t) n =
  let* draft = Kit.records kit (fun db -> Drafts.find db ~design:design.name n) in
  Option.to_result draft
    ~none:(Reply.Down (Printf.sprintf "%s is kept, and its records are gone." (Address.draft design.name n)))

(* Frames that somebody wants to see are frames of the draft. *)
let seen kit see ~frames =
  let* see = Kit.frames kit ~known:frames see in
  match List.find_opt (fun frame -> not (List.mem frame frames)) see with
  | None -> Ok see
  | Some frame -> wrong (Printf.sprintf "see has %s, and the draft is drawn at %s." frame (String.concat ", " frames))

(* What this call made when it came before. *)
let made_before (kit : Kit.t) (design : Designs.t) call ~see =
  let* before = Kit.records kit (fun db -> Drafts.made_before db kit.names ~design:design.name call) in
  match before with
  | None -> Ok None
  | Some n ->
    let* draft = found kit design n in
    let+ see = seen kit (see draft.frames) ~frames:draft.frames in
    Some (answer kit design draft ~is_kept:"is kept already" ~see ~remarks:[])

(* A new design and its first draft are kept together or not at all. *)
let keep (kit : Kit.t) (design : Designs.t) ~is_new call fresh ~see ~remarks =
  let* kept = Kit.down (Store.write kit.store (fun db ->
      let* made = if is_new then Designs.make db kit.names design else Ok Designs.Made in
      match made with
      | Designs.Used_before { draft; version = _ } -> Ok (Error draft)
      | Made -> Result.map Result.ok (Drafts.keep db kit.names ~design:design.name ~now:(kit.now ()) call fresh))) in
  let* numbered = Result.map_error (fun last ->
      Reply.Wrong (Printf.sprintf "%s was the name of a design whose records are gone. Its drafts went up to %d, and a \
                                   number never means two of them. Take another name." design.name last)) kept in
  let n, is_kept = match numbered with
    | Records.Next n -> n, "is kept"
    | Already n -> n, "is kept already" in
  match found kit design n with
  | Ok draft -> Ok (answer kit design draft ~is_kept ~see ~remarks)
  | Error (Wrong why | Down why) -> Ok (Reply.lines [ why ])

(* -- A page as a whole. -- *)

let picture (kit : Kit.t) root { Tools.called; file } =
  let named = Address.quoted file in
  let* path = Result.map_error (fun why -> Reply.Wrong (Printf.sprintf "%s is not a file of the shared folder: %s" named why))
      (Fs_compat.owned_relative_path (String.split_on_char '/' file)) in
  match Fs_compat.load_single_link_regular_file_beneath ~root path with
  | Error why ->
    Error (Reply.Down (Printf.sprintf "%s cannot be read: %s" named (Fs_compat.owned_regular_file_read_error_to_string why)))
  | Ok None -> wrong (Printf.sprintf "There is no %s in the shared folder." named)
  | Ok (Some { content; snapshot = _ }) ->
    (match Image_format.of_bytes content with
     | None -> wrong (named ^ " is not a PNG, JPEG, GIF or WebP picture. An SVG goes into the page itself.")
     | Some format ->
       let+ bytes = put kit content in
       { Words.called; media = Image_format.wire_mime format; bytes })

let given_pictures (kit : Kit.t) = function
  | None -> Ok None
  | Some files ->
    (match kit.folder with
     | None -> wrong "This installation has no shared folder for pictures. The operator names one with --folder."
     | Some root -> Result.map Option.some (Masc_result_list.map (picture kit root) files))

type base = { draft : Drafts.t; words : Words.t }

let base_of kit ~keeper ({ design; from; _ } : Tools.draw) = match from with
  | None -> Ok None
  | Some n ->
    let* _, draft = Kit.draft kit ~keeper { design; which = Address.Number n } in
    let+ words = Kit.words kit draft in
    Some { draft; words }

let usual_frames = [ "390"; "1440" ]
let usual_lang = "ko"
let first_or see frames = Option.value see ~default:(List.take 1 frames)

(* The design that a page is for. *)
type whose =
  | There of Designs.t
  | New of string  (* What was asked for. *)

let brief_stays (design : Designs.t) = function
  | Some brief when not (String.equal brief design.brief) ->
    [ Printf.sprintf "The brief stays as it was: %s." (Tools.to_read design.name ~what:Tools.Brief) ]
  | Some _ | None -> []

let draw_anew kit ~keeper (asked : Tools.draw) call pictures whose =
  let* base = base_of kit ~keeper asked in
  (* What is left out is as in the draft that this one goes on from. *)
  let or_as_before given field otherwise = match given, base with
    | Some given, _ -> given
    | None, Some base -> field base
    | None, None -> otherwise in
  let of_the_design field usual = match whose with
    | There design -> field design
    | New (_ : string) -> usual in
  let* given_frames = match asked.frames with
    | None -> Ok None
    | Some frames -> Result.map Option.some (Kit.frames kit ~known:usual_frames frames) in
  let frames = or_as_before given_frames (fun base -> base.draft.frames)
      (of_the_design (fun (design : Designs.t) -> design.frames) usual_frames) in
  let* see = seen kit (first_or asked.see frames) ~frames in
  let* foundation, wears = match asked.foundation with
    | None -> Ok (or_as_before None (fun base -> base.words.foundation, base.draft.wears) (None, None))
    | Some (Written text) -> Result.map (fun read -> Some read, None) (Kit.ask kit (Protocol.foundation text))
    | Some (Worn at) -> Result.map (fun (address, worn) -> Some worn, Some address) (Kit.worn kit ~keeper at) in
  let* given_parts = match asked.parts with
    | None -> Ok None
    | Some parts -> Result.map Option.some (put_parts kit parts) in
  let* sheet = put kit asked.page in
  let words = {
    Words.lang = or_as_before asked.lang (fun base -> base.words.lang)
        (of_the_design (fun (design : Designs.t) -> design.lang) usual_lang);
    foundation; sheet;
    parts = or_as_before given_parts (fun base -> base.words.parts) [];
    pictures = or_as_before pictures (fun base -> base.words.pictures) [] } in
  let* name = Kit.down (Words.put kit.kept words) in
  let design, is_new = match whose with
    | There design -> design, false
    | New brief ->
      { Designs.name = asked.design; brief; lang = words.lang; frames; owner = keeper; at = kit.now () }, true in
  let came_from = Option.map (fun { draft; words = before } ->
      draft.n, { Drafts.marks = None; edited = "page" :: Foundation.changed before.foundation foundation; stayed = [] })
      base in
  keep kit design ~is_new call ~see ~remarks:(brief_stays design asked.brief)
    { Drafts.came_from; took = []; wears; words = name; frames; note = asked.note }

let draw (kit : Kit.t) ~keeper ((asked : Tools.draw), sent) =
  let* door = Kit.records kit (fun db -> Designs.door db ~keeper asked.design) in
  let* whose = match door, asked.brief with
    | Designs.Open design, _ -> Ok (There design)
    | Closed design, _ -> Error (Kit.not_let_in design)
    | Nothing_there, Some brief -> Ok (New brief)
    | Nothing_there, None ->
      wrong (Printf.sprintf "There is no design %s yet. Send a brief with its first draft: what was asked for, in the \
                             words of whoever asked." asked.design) in
  let* pictures = given_pictures kit asked.pictures in
  let call = call ~keeper Tools.draw_name sent (Option.value pictures ~default:[]) in
  let* before = match whose with
    | New (_ : string) -> Ok None
    | There design -> made_before kit design call ~see:(first_or asked.see) in
  match before with
  | Some answer -> Ok answer
  | None -> draw_anew kit ~keeper asked call pictures whose

(* -- A draft out of another one. -- *)

let taken kit ~keeper take =
  Masc_result_list.map (fun (facet, at) ->
      Result.map (fun (address, foundation) -> facet, address, foundation) (Kit.worn kit ~keeper at)) take

(* A draft that decides everything in its styles begins a foundation with the
   first line that somebody gives it. *)
let empty (design : Designs.t) = { Foundation.name = design.name; about = None; lines = [] }

let amended kit parent lines foundation = match lines with
  | None -> Ok foundation
  | Some text ->
    let* changes = Kit.ask kit (Protocol.changes text ~known:foundation.Foundation.lines) in
    Result.map_error (fun name ->
        let names = List.map (fun (line : Foundation.line) -> line.key) foundation.lines in
        Reply.Wrong (Printf.sprintf "There is no %s in the foundation of %s. It has %s." (Address.quoted name) parent
            (String.concat ", " names)))
      (Foundation.amend changes foundation)

(* What was in order stays in order. A draft that had a flaw may keep one, so
   that its lines can be mended one after the other. *)
let in_order ~before ~after = match Foundation.order before, Foundation.order after with
  | Ok _, Error flaw ->
    let why, lines = Account.of_a_flaw flaw in
    wrong (String.concat "\n" (Printf.sprintf "With this change, %s." why :: lines))
  | (Ok _ | Error _), (Ok _ | Error _) -> Ok ()

let edit_anew (kit : Kit.t) ~keeper (asked : Tools.edit) call (design : Designs.t) (parent : Drafts.t) =
  let address = Kit.address parent in
  let* words = Kit.words kit parent in
  let* see = seen kit asked.see ~frames:parent.frames in
  let* taken = taken kit ~keeper asked.take in
  let before = Option.value words.foundation ~default:(empty design) in
  let crossed, stayed = match taken with
    | [] -> before, []
    | _ :: _ -> Foundation.cross (List.map (fun (facet, _, foundation) -> facet, foundation) taken) before in
  let* after = amended kit address asked.lines crossed in
  let foundation = if after = before then words.foundation else Some after in
  let* () = in_order ~before:words.foundation ~after:foundation in
  let* edited = Kit.ask kit (Protocol.edit ~sheet:words.sheet ~parts:words.parts asked.page) in
  let* sheet = put kit edited.sheet in
  let* parts = put_parts kit edited.parts in
  let now = { words with foundation; sheet; parts } in
  if now = words then wrong (address ^ " says all of this already.")
  else
    let* name = Kit.down (Words.put kit.kept now) in
    let took = List.map (fun (facet, address, _) -> facet, address) taken in
    let change = { Drafts.marks = Some edited.marks; stayed;
                   edited = Foundation.changed words.foundation foundation @ edited.touched } in
    let remarks = match stayed with
      | [] -> []
      | _ :: _ -> [ Printf.sprintf "Not decided in what you took, so they stay as they were: %s." (Reply.some stayed) ] in
    keep kit design ~is_new:false call ~see ~remarks
      { Drafts.came_from = Some (parent.n, change); took; words = name; frames = parent.frames; note = asked.note;
        wears = if after = before then parent.wears else None }

let edit kit ~keeper ((asked : Tools.edit), sent) =
  let* design, parent = Kit.draft kit ~keeper asked.draft in
  let call = call ~keeper Tools.edit_name sent [] in
  let* before = made_before kit design call ~see:(Fun.const asked.see) in
  match before with
  | Some answer -> Ok answer
  | None -> edit_anew kit ~keeper asked call design parent
