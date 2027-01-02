module Account = Design_studio_account
module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Fonts = Design_studio_fonts
module Foundation = Design_studio_foundation
module Imports = Design_studio_imports
module Kit = Design_studio_kit
module Lift = Design_studio_lift
module Pictures = Design_studio_pictures
module Projects = Design_studio_projects
module Protocol = Design_studio_protocol
module Receipt = Design_studio_receipt
module Records = Design_records_laws
module Reply = Design_studio_reply
module Shared = Design_studio_shared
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
let call ~keeper tool sent files =
  let files = List.map (fun sha -> `String sha) files in
  let said = `Assoc [ "tool", `String tool; "sent", `Assoc sent; "files", `List files ] in
  { Drafts.who = keeper; hash = Bytes.name (Yojson.Safe.to_string (Yojson.Safe.sort said)) }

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

(* What this call made when it came before. *)
let made_before (kit : Kit.t) (design : Designs.t) call ~see =
  let* before = Kit.records kit (fun db -> Drafts.made_before db kit.names ~design:design.name call) in
  match before with
  | None -> Ok None
  | Some n ->
    let* draft = found kit design n in
    let+ see = seen kit (see draft.frames) ~frames:draft.frames in
    Some (Receipt.answer kit design draft ~is_kept:"is kept already" ~see ~remarks:[])

(* -- Where a design belongs. -- *)

(* What a call says of that. *)
type belongs = {
  project : string option;  (* By its name. *)
  like : string option;  (* The design whose foundation this one is given. *)
}

let as_it_was = { project = None; like = None }

type place =
  | Stays
  | Comes_into of string
  | In_no_project

(* Designs that wear one foundation belong together. So a new one comes into the
   project of the one whose foundation it is given, unless its Keeper names
   another. Where a design is that is there already, only a name moves it. *)
let put_there db (design : Designs.t) ~keeper ~is_new ~now { project; like } =
  let* project = match project, like with
    | None, Some other when is_new -> Projects.of_design db other
    | (Some _ | None) as project, (Some _ | None) -> Ok project in
  match project with
  | None -> Ok (if is_new then In_no_project else Stays)
  | Some name ->
    let+ moved = Projects.put db ~design:design.name ~by:(Some keeper) ~now project in
    if moved then Comes_into name else Stays

let place_said name = function
  | Stays -> []
  | Comes_into project ->
    [ Printf.sprintf "%s belongs to the project %s now: %s" name project (Tools.to_read_project project) ]
  | In_no_project ->
    [ Printf.sprintf "%s belongs to no project. %s puts designs that go together into one." name Tools.project_name ]

(* Recheck the door after engine calls, in the transaction that keeps the draft. *)
let keep (kit : Kit.t) (design : Designs.t) ~keeper ~is_new ~belongs call fresh ~see ~remarks =
  let now = kit.now () in
  let* kept = Kit.down (Store.write kit.store (fun db ->
      let save (design : Designs.t) ~is_new =
        let* numbered = Drafts.keep db kit.names ~design:design.name ~now call fresh in
        let+ place = match numbered with
          | Records.Next _ -> put_there db design ~keeper ~is_new ~now belongs
          | Already _ -> Ok Stays in
        Ok (design, numbered, place) in
      let* door = Designs.door db ~keeper design.name in
      match door with
      | Designs.Open current -> save current ~is_new:false
      | Closed current -> Ok (Error (Kit.not_let_in current))
      | Nothing_there when not is_new ->
        Ok (wrong (Printf.sprintf "There is no design %s." design.name))
      | Nothing_there ->
        let* made = Designs.make db kit.names design in
        match made with
        | Designs.Made -> save design ~is_new:true
        | Used_before { draft; version = _ } ->
          Ok (wrong (Printf.sprintf "%s was the name of a design whose records are gone. Its drafts went up to %d, and a \
                                     number never means two of them. Take another name." design.name draft)))) in
  let* design, numbered, place = kept in
  let n, is_kept = match numbered with
    | Records.Next n -> n, "is kept"
    | Already n -> n, "is kept already" in
  match found kit design n with
  | Ok draft -> Ok (Receipt.answer kit design draft ~is_kept ~see ~remarks:(remarks design @ place_said design.name place))
  | Error (Wrong why | Down why) -> Ok (Reply.lines [ why ])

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

(* The picture that comes with the answer, when the call does not say which. *)
let first frames = List.take 1 frames

(* A saved page is laid out for the screen that it was on. Made narrower, its
   parts can lie over each other, and then nobody can hold it against that screen.
   A frame begins with its width: 390, 1440 dark, 1080x1350. *)
let widest frames =
  let width frame = Scanf.sscanf_opt frame "%u" Fun.id in
  first (List.stable_sort (fun one other -> Option.compare Int.compare (width other) (width one)) frames)

let asked_or otherwise see = Option.fold ~none:otherwise ~some:Fun.const see

(* The design that a page is for. *)
type whose =
  | There of Designs.t
  | New of string  (* What was asked for. *)

let whose kit ~keeper name brief =
  let* door = Kit.records kit (fun db -> Designs.door db ~keeper name) in
  match door, brief with
  | Designs.Open design, _ -> Ok (There design)
  | Closed design, _ -> Error (Kit.not_let_in design)
  | Nothing_there, Some brief -> Ok (New brief)
  | Nothing_there, None ->
    wrong (Printf.sprintf "There is no design %s yet. Send a brief with its first draft: what was asked for, in the \
                           words of whoever asked." name)

(* The same call makes one draft, however often it comes. *)
let once kit call whose ~see make =
  let* before = match whose with
    | New (_ : string) -> Ok None
    | There design -> made_before kit design call ~see in
  match before with
  | Some answer -> Ok answer
  | None -> make ()

let of_the_design whose field usual = match whose with
  | There (design : Designs.t) -> field design
  | New (_ : string) -> usual

let lang_of whose = of_the_design whose (fun design -> design.lang) usual_lang

let brief_stays (design : Designs.t) = function
  | Some brief when not (String.equal brief design.brief) ->
    [ Printf.sprintf "The brief stays as it was: %s." (Tools.to_read design.name ~what:Tools.Brief) ]
  | Some _ | None -> []

(* As the engine calls the page itself. No name of a foundation looks like it. *)
let page_itself = "<page>"

let draw_anew kit ~keeper (asked : Tools.draw) call pictures fonts whose ~see ~read_off =
  let* base = base_of kit ~keeper asked in
  (* What is left out is as in the draft that this one goes on from. *)
  let or_as_before given field otherwise = match given, base with
    | Some given, _ -> given
    | None, Some base -> field base
    | None, None -> otherwise in
  let* given_frames = match asked.frames with
    | None -> Ok None
    | Some frames -> Result.map Option.some (Kit.frames kit ~known:usual_frames frames) in
  let frames = or_as_before given_frames (fun base -> base.draft.frames)
      (of_the_design whose (fun design -> design.frames) usual_frames) in
  let* see = seen kit (see frames) ~frames in
  let* foundation, wears = match asked.foundation with
    | None -> Ok (or_as_before None (fun base -> base.words.foundation, base.draft.wears) (None, None))
    | Some (Written text) -> Result.map (fun read -> Some read, None) (Kit.ask kit (Protocol.foundation text))
    | Some (Worn at) -> Result.map (fun (address, worn) -> Some worn, Some address) (Kit.worn kit ~keeper at) in
  let* given_parts = match asked.parts with
    | None -> Ok None
    | Some parts -> Result.map Option.some (put_parts kit parts) in
  let* sheet = match asked.page, base with
    | Some page, _ -> put kit page
    | None, Some base -> Ok base.words.sheet
    (* The engine draws a specimen of the foundation then. *)
    | None, None -> put kit "" in
  let words = {
    Words.lang = or_as_before asked.lang (fun base -> base.words.lang) (lang_of whose);
    foundation; sheet;
    parts = or_as_before given_parts (fun base -> base.words.parts) [];
    pictures = or_as_before pictures (fun base -> base.words.pictures) [];
    fonts = or_as_before fonts (fun base -> base.words.fonts) [] } in
  let* () = match base with
    | Some before when words = before.words && frames = before.draft.frames -> says_it_already before.draft
    | Some _ | None -> Ok () in
  let* name = Kit.down (Words.put kit.kept words) in
  let design, is_new = match whose with
    | There design -> design, false
    | New brief ->
      { Designs.name = asked.design; brief; lang = words.lang; frames; owner = keeper; at = kit.now () }, true in
  let came_from = Option.map (fun { draft; words = before } ->
      let edited = page_itself :: Foundation.changed before.foundation foundation in
      draft.n, { Drafts.marks = None; edited; stayed = [] }) base in
  let like = match asked.foundation with
    | Some (Worn at) -> Some at.design
    | Some (Written _) | None -> None in
  keep kit design ~keeper ~is_new ~belongs:{ project = asked.project; like } call ~see
    ~remarks:(fun current -> brief_stays current asked.brief)
    { Drafts.came_from; took = []; wears; words = name; frames; note = asked.note; read_off }

let draw kit ~keeper ~files ((asked : Tools.draw), sent) =
  let* whose = whose kit ~keeper asked.design asked.brief in
  let* pictures = Pictures.given kit ~files asked.pictures in
  let* fonts = Fonts.given kit ~files asked.fonts in
  let shas =
    List.map (fun (picture : Words.picture) -> picture.bytes) (Option.value pictures ~default:[])
    @ List.map (fun (font : Words.font) -> font.bytes) (Option.value fonts ~default:[]) in
  let call = call ~keeper Tools.draw_name sent shas and see = asked_or first asked.see in
  once kit call whose ~see (fun () -> draw_anew kit ~keeper asked call pictures fonts whose ~see ~read_off:None)

(* -- What was made elsewhere. -- *)

let source kit ~files given =
  let* bytes = match given with
    | Tools.Written_here text -> Ok text
    | A_file file -> Shared.handed_over kit ~files file in
  let size = String.length bytes in
  if size <= Lift.largest then put kit bytes
  else
    wrong (Printf.sprintf "This has %d bytes, and at most %d can be read. Take out pictures and fonts that are written \
                           into it, and styles that nothing on it uses." size Lift.largest)

let lifted (kit : Kit.t) (asked : Tools.import) whose bytes =
  let lang = Option.value asked.lang ~default:(lang_of whose) in
  match Kit.ask_for_long kit kit.lifts (Lift.question asked.source ~bytes ~name:asked.design ~lang) with
  | None -> Error (Reply.Down "Nothing is kept yet: it is still being read. Send the same call again.")
  | Some answer -> Result.map_error Kit.refusal answer

let import kit ~keeper ~files ((asked : Tools.import), sent) =
  let* whose = whose kit ~keeper asked.design asked.brief in
  let* bytes = source kit ~files asked.given in
  let call = call ~keeper Tools.import_name sent [ bytes ] in
  let see = asked.see |> asked_or (match asked.source with
      | Lift.Page -> widest
      | Css | Tokens | Tailwind | Design_md -> first) in
  once kit call whose ~see (fun () ->
      let* { Lift.foundation; sheet; told; lost } = lifted kit asked whose bytes in
      let page = {
        Tools.design = asked.design; project = asked.project; page = sheet; brief = asked.brief;
        foundation = Some (Written foundation); parts = None; pictures = None; fonts = None; frames = asked.frames;
        lang = asked.lang; from = None; note = asked.note; see = asked.see } in
      draw_anew kit ~keeper page call None None whose ~see
        ~read_off:(Some { Imports.source = asked.source; bytes; told; lost }))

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

(* The names of a foundation with a flaw have no order, and so no values yet. *)
let decided foundation = match foundation, Foundation.order foundation with
  | Some lines, Ok order -> Some (lines, order)
  | (None | Some _), (Ok _ | Error _) -> None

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
      (Kit.ask kit (Protocol.edit ~sheet:words.sheet ~parts:words.parts ~decided:(decided words.foundation)
                      asked.page)) in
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
  let call = call ~keeper Tools.edit_name sent [] in
  let* before = made_before kit design call ~see:(Fun.const asked.see) in
  match before with
  | Some answer -> Ok answer
  | None ->
    let* see, remarks, fresh = Result.map_error nothing_changed (another kit ~keeper asked design parent) in
    keep kit design ~keeper ~is_new:false ~belongs:as_it_was call ~see ~remarks:(Fun.const remarks) fresh
