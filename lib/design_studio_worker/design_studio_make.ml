module Account = Design_studio_account
module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Fonts = Design_studio_fonts
module Foundation = Design_studio_foundation
module Imports = Design_studio_imports
module Kit = Design_studio_kit
module Pictures = Design_studio_pictures
module Protocol = Design_studio_protocol
module Receipt = Design_studio_receipt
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

(* -- The call. -- *)

(* The same path can name other bytes later. *)
let call ~who tool sent files =
  let files = List.map (fun sha -> `String sha) files in
  let said = `Assoc [ "tool", `String tool; "sent", `Assoc sent; "files", `List files ] in
  { Drafts.who; hash = Bytes.name (Yojson.Safe.to_string (Yojson.Safe.sort said)) }

let found (kit : Kit.t) (design : Designs.t) n =
  let* draft = Kit.records kit (fun db -> Drafts.find db ~design:design.name n) in
  Option.to_result draft
    ~none:(Reply.only_the_operator
             (Printf.sprintf "%s is kept, and its records are gone." (Address.draft design.name n)))

(* Frames that somebody wants to see are frames of the draft. *)
let seen kit see ~frames =
  let* see = Kit.frames kit ~known:frames see in
  match List.find_opt (fun frame -> not (List.mem frame frames)) see with
  | None -> Ok see
  | Some frame -> wrong (Printf.sprintf "see has %s, and the draft is drawn at %s." frame (String.concat ", " frames))

(* -- What is kept. -- *)

(* A draft that is on the disk, and what to say of it. *)
type kept = { design : Designs.t; n : int; is_kept : string; see : string list; remarks : string list }

let receipt kit { design; n; is_kept; see; remarks } = match found kit design n with
  | Ok draft -> Receipt.answer kit design draft ~is_kept ~see ~remarks
  | Error (Reply.Wrong why | Down why) -> Reply.lines [ why ]

(* What this call made when it came before. *)
let made_before (kit : Kit.t) (design : Designs.t) call ~see =
  let* before = Kit.records kit (fun db -> Drafts.made_before db kit.names ~design:design.name call) in
  match before with
  | None -> Ok None
  | Some n ->
    let* draft = found kit design n in
    let+ see = seen kit (see draft.frames) ~frames:draft.frames in
    Some { design; n; is_kept = "is kept already"; see; remarks = [] }

(* A new design and its first draft are kept together or not at all. *)
let keep (kit : Kit.t) (design : Designs.t) ~is_new call fresh ~see ~remarks =
  let* kept = Kit.down (Store.write kit.store (fun db ->
      let* made = if is_new then Designs.make db kit.names design else Ok Designs.Made in
      match made with
      | Designs.Used_before { draft; version = _ } -> Ok (Error draft)
      | Made -> Result.map Result.ok (Drafts.keep db kit.names ~design:design.name ~now:(kit.now ()) call fresh))) in
  let+ numbered = Result.map_error (fun last ->
      Reply.Wrong (Printf.sprintf "%s was the name of a design whose records are gone. Its drafts went up to %d, and a \
                                   number never means two of them. Take another name." design.name last)) kept in
  let n, is_kept = match numbered with
    | Records.Next n -> n, "is kept"
    | Already n -> n, "is kept already" in
  { design; n; is_kept; see; remarks }

let says_it_already draft = wrong (Kit.address draft ^ " says all of this already.")

(* -- A page as a whole. -- *)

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
  | New of { name : string; brief : string; owner : string option }

let whose kit ~keeper name brief =
  let* door = Kit.records kit (fun db -> Designs.door db ~keeper name) in
  match door, brief with
  | Designs.Open design, _ -> Ok (There design)
  | Closed design, _ -> Error (Kit.not_let_in design)
  | Nothing_there, Some brief -> Ok (New { name; brief; owner = Some keeper })
  | Nothing_there, None ->
    wrong (Printf.sprintf "There is no design %s yet. Send a brief with its first draft: what was asked for, in the \
                           words of whoever asked." name)

(* The same call makes one draft, however often it comes. *)
let once kit call whose ~see make =
  let* before = match whose with
    | New _ -> Ok None
    | There design -> made_before kit design call ~see:(first_or see) in
  match before with
  | Some kept -> Ok kept
  | None -> make ()

let of_the_design whose field usual = match whose with
  | There (design : Designs.t) -> field design
  | New _ -> usual

let lang_of whose = of_the_design whose (fun design -> design.lang) usual_lang

let brief_stays whose given = match whose, given with
  | There (design : Designs.t), Some brief when not (String.equal brief design.brief) ->
    [ Printf.sprintf "The brief stays as it was: %s." (Tools.to_read design.name ~what:Tools.Brief) ]
  | (There _ | New _), (Some _ | None) -> []

(* As the engine calls the page itself. No name of a foundation looks like it. *)
let page_itself = "<page>"

(* What it is made of. What is left out is as in the draft that it goes on from. *)
type page = {
  base : base option;
  sheet : string option;
  foundation : (Foundation.t * string option) option;  (* With the draft whose whole one it is. *)
  parts : (string * string) list option;
  pictures : Words.picture list option;
  fonts : Words.font list option;
  frames : string list option;
  lang : string option;
  note : string;
  see : string list option;
  read_off : Imports.t option;
}

let draw_anew (kit : Kit.t) call whose ~remarks page =
  let { base; sheet; foundation; parts; pictures; fonts; frames; lang; note; see; read_off } = page in
  let or_as_before given field otherwise = match given, base with
    | Some given, _ -> given
    | None, Some base -> field base
    | None, None -> otherwise in
  let* given_frames = match frames with
    | None -> Ok None
    | Some frames -> Result.map Option.some (Kit.frames kit ~known:usual_frames frames) in
  let frames = or_as_before given_frames (fun base -> base.draft.frames)
      (of_the_design whose (fun design -> design.frames) usual_frames) in
  let* see = seen kit (first_or see frames) ~frames in
  let foundation, wears =
    or_as_before (Option.map (fun (foundation, wears) -> Some foundation, wears) foundation)
      (fun base -> base.words.foundation, base.draft.wears) (None, None) in
  let* given_parts = match parts with
    | None -> Ok None
    | Some parts -> Result.map Option.some (put_parts kit parts) in
  let* sheet = match sheet, base with
    | Some page, _ -> put kit page
    | None, Some base -> Ok base.words.sheet
    (* The engine draws a specimen of the foundation then. *)
    | None, None -> put kit "" in
  let words = {
    Words.lang = or_as_before lang (fun base -> base.words.lang) (lang_of whose);
    foundation; sheet;
    parts = or_as_before given_parts (fun base -> base.words.parts) [];
    pictures = or_as_before pictures (fun base -> base.words.pictures) [];
    fonts = or_as_before fonts (fun base -> base.words.fonts) [] } in
  let* () = match base with
    | Some before when words = before.words && frames = before.draft.frames -> says_it_already before.draft
    | Some _ | None -> Ok () in
  let* written = Kit.down (Words.put kit.kept words) in
  let design, is_new = match whose with
    | There design -> design, false
    | New { name; brief; owner } -> { Designs.name; brief; lang = words.lang; frames; owner; at = kit.now () }, true in
  let came_from = Option.map (fun { draft; words = before } ->
      let edited = page_itself :: Foundation.changed before.foundation foundation in
      draft.n, { Drafts.marks = None; edited; stayed = [] }) base in
  keep kit design ~is_new call ~see ~remarks
    { Drafts.came_from; took = []; wears; words = written; frames; note; read_off }

let given_foundation kit ~keeper = function
  | Tools.Written text -> Result.map (fun read -> read, None) (Kit.ask kit (Protocol.foundation text))
  | Worn at -> Result.map (fun (address, worn) -> worn, Some address) (Kit.worn kit ~keeper at)

let draw kit ~keeper ((asked : Tools.draw), sent) =
  let* whose = whose kit ~keeper asked.design asked.brief in
  let* pictures = Pictures.given kit asked.pictures in
  let* fonts = Fonts.given kit asked.fonts in
  let files =
    List.map (fun (picture : Words.picture) -> picture.bytes) (Option.value pictures ~default:[])
    @ List.map (fun (font : Words.font) -> font.bytes) (Option.value fonts ~default:[]) in
  let call = call ~who:keeper Tools.draw_name sent files in
  let+ kept = once kit call whose ~see:asked.see (fun () ->
      let* base = base_of kit ~keeper asked in
      let* foundation = match asked.foundation with
        | None -> Ok None
        | Some given -> Result.map Option.some (given_foundation kit ~keeper given) in
      draw_anew kit call whose ~remarks:(brief_stays whose asked.brief)
        { base; sheet = asked.page; foundation; parts = asked.parts; pictures; fonts; frames = asked.frames;
          lang = asked.lang; note = asked.note; see = asked.see; read_off = None }) in
  receipt kit kept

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

(* The changes of an edit are all there or none. Whoever sent several hears it. *)
let unchanged why = "Nothing was changed. " ^ why
let nothing_changed = function
  | Reply.Wrong why -> Reply.Wrong (unchanged why)
  | Down why -> Down (unchanged why)

(* What is replaced has to be given to the letter. As long as there is no page,
   the engine says what else can be done. *)
let with_the_text kit address (words : Words.t) = function
  | Reply.Wrong why ->
    let exact text = Printf.sprintf "%s\nIts exact text: %s" why text in
    Reply.Wrong (match words.parts, Kit.page kit words with
        | [], Ok None -> why
        | [], (Ok (Some (_ : string)) | Error (Wrong _ | Down _)) -> exact (Tools.to_read address ~what:Tools.Page)
        | _ :: _, (Ok _ | Error _) -> exact (Tools.to_read address))
  | Down why -> Down why

let another (kit : Kit.t) ~keeper (asked : Tools.edit) (design : Designs.t) (parent : Drafts.t) =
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
  let* edited = Result.map_error (with_the_text kit address words)
      (Kit.ask kit (Protocol.edit ~sheet:words.sheet ~parts:words.parts asked.page)) in
  let* sheet = put kit edited.sheet in
  let* parts = put_parts kit edited.parts in
  let now = { words with foundation; sheet; parts } in
  if now = words then says_it_already parent
  else
    let+ name = Kit.down (Words.put kit.kept now) in
    let took = List.map (fun (facet, address, _) -> facet, address) taken in
    let change = { Drafts.marks = Some edited.marks; stayed;
                   edited = Foundation.changed words.foundation foundation @ edited.touched } in
    let remarks = match stayed with
      | [] -> []
      | _ :: _ -> [ Printf.sprintf "Not decided in what you took, so they stay as they were: %s." (Reply.some stayed) ] in
    see, remarks,
    { Drafts.came_from = Some (parent.n, change); took; words = name; frames = parent.frames; note = asked.note;
      wears = if after = before then parent.wears else None; read_off = None }

let edit kit ~keeper ((asked : Tools.edit), sent) =
  let* design, parent = Kit.draft kit ~keeper asked.draft in
  let call = call ~who:keeper Tools.edit_name sent [] in
  let* before = made_before kit design call ~see:(Fun.const asked.see) in
  let+ kept = match before with
    | Some kept -> Ok kept
    | None ->
      let* see, remarks, fresh = Result.map_error nothing_changed (another kit ~keeper asked design parent) in
      keep kit design ~is_new:false call ~see ~remarks fresh in
  receipt kit kept
