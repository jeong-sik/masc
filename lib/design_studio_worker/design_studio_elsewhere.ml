module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Imports = Design_studio_imports
module Kit = Design_studio_kit
module Lift = Design_studio_lift
module Make = Design_studio_make
module Names = Design_studio_names
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply
module Shared = Design_studio_shared
module Tools = Design_studio_tools

open Result.Syntax

(* The engine hands a page back in one line, which may have 4 MiB. *)
let largest = 1024 * 1024

let put (kit : Kit.t) bytes = Kit.down (Bytes.put kit.kept bytes)

(* What came of reading it. *)
type read =
  | Goes_on
  | Not_read of Engine.trouble
  | Kept of Make.kept

let becomes_a_draft (kit : Kit.t) call whose (asked : Tools.import) bytes =
  let lang = Option.value asked.lang ~default:(Make.lang_of whose) in
  match Kit.ask_for_long kit kit.lifts (Lift.question asked.source ~bytes ~name:asked.design ~lang) with
  | None -> Ok Goes_on
  | Some (Error trouble) -> Ok (Not_read trouble)
  | Some (Ok { Lift.foundation; sheet; told; lost }) ->
    (match Engine.ask kit.engine ~until:kit.until (Protocol.foundation foundation) with
     | Error trouble -> Ok (Not_read trouble)
     | Ok foundation ->
       let+ kept = Make.draw_anew kit call whose ~remarks:(Make.brief_stays whose asked.brief) {
           Make.base = None; sheet; foundation = Some (foundation, None); parts = None; pictures = None; fonts = None;
           frames = asked.frames; lang = asked.lang; note = asked.note; see = asked.see;
           read_off = Some { Imports.source = asked.source; bytes; told; lost } } in
       Kept kept)

(* -- For a Keeper. -- *)

let source kit given =
  let* called, bytes = match given with
    | Tools.Written_here text -> Ok ("text", text)
    | In_file file -> Result.map (fun bytes -> Address.quoted file, bytes) (Shared.file kit file) in
  let size = String.length bytes in
  if size <= largest then put kit bytes
  else
    Error (Reply.Wrong (Printf.sprintf "%s has %d bytes, and at most %d can be read. Take out pictures and fonts that \
                                        are written into it, and styles that nothing on it uses." called size largest))

let import kit ~keeper ((asked : Tools.import), sent) =
  let* whose = Make.whose kit ~keeper asked.design asked.brief in
  let* bytes = source kit asked.given in
  let call = Make.call ~who:keeper Tools.import_name sent [ bytes ] in
  let+ kept = Make.once kit call whose ~see:asked.see (fun () ->
      let* read = becomes_a_draft kit call whose asked bytes in
      match read with
      | Kept kept -> Ok kept
      | Goes_on -> Error (Reply.Down "Nothing is kept yet: it is still being read. Send the same call again.")
      | Not_read trouble -> Error (Kit.refusal trouble)) in
  Make.receipt kit kept

(* -- For the operator. -- *)

type brought = {
  source : Lift.source;
  text : string;
  called : string;
  brief : string;
  frames : string list option;
}

type begun =
  | Still_reading
  | Begun of { design : string; n : int }

type trouble =
  | Too_large
  | Unread of Engine.trouble
  | Unkept of string

(* No tool of a Keeper has this name, so none of its calls is taken for this one. *)
let begin_name = "import"

(* A number finds room behind it. *)
let longest_wish = 50

let wished { source; called; _ } = match Address.near called, source with
  | Some name, _ when String.length name <= longest_wish -> name
  | (Some _ | None), Lift.Page -> "page"
  | (Some _ | None), (Css | Tailwind) -> "styles"
  | (Some _ | None), Tokens -> "tokens"
  | (Some _ | None), Design_md -> "design"

let begun (kit : Kit.t) name n =
  let* design = Kit.records kit (fun db -> Designs.find db name) in
  let* design = Option.to_result design ~none:(Reply.Down (name ^ " has a draft, and is no design")) in
  let+ draft = Make.found kit design n in
  Drawings.begin_ kit.drawings { draft; brief = design.brief };
  Begun { design = name; n }

let unkept result = Result.map_error (function Reply.Wrong why | Down why -> Unkept why) result

let begin_a_design (kit : Kit.t) (({ source; text; called = _; brief; frames } as brought), sent) =
  if String.length text > largest then Error Too_large
  else
    let* bytes = unkept (put kit text) in
    let call = Make.call ~who:Drafts.the_operator begin_name sent [ bytes ] in
    let* before = unkept (Kit.records kit (fun db -> Drafts.made_by db call)) in
    match before with
    | Some (design, n) -> unkept (begun kit design n)
    | None ->
      let* name = unkept (Kit.down (Names.first_free kit.names (wished brought))) in
      let whose = Make.New { name; brief; owner = None } in
      let asked = {
        Tools.design = name; source; given = Written_here text; brief = Some brief; frames; lang = None; note = "";
        see = Some [] } in
      let* read = unkept (becomes_a_draft kit call whose asked bytes) in
      (match read with
       | Goes_on | Not_read (Starting | Not_yet) -> Ok Still_reading
       | Not_read ((Refused _ | Not_here _ | Took_too_long _ | Broke_off _ | Maker_changed | Another_build _) as trouble)
         -> Error (Unread trouble)
       | Kept { design; n; _ } -> unkept (begun kit design.name n))
