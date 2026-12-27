module Words = Design_studio_words
open Argument_shape
open Design_studio_tools

type t = { name : string; keeps : bool; says : string; takes : asked Argument_shape.t }

(* -- Addresses. -- *)

let address = checked Address.of_text text

let draft_or otherwise = function
  | Address.Draft (design, which) -> Ok { design; which }
  | Design _ | Element _ -> Error otherwise

let at_draft = checked (draft_or "must be a draft, such as slow-bread/4") address

(* A foundation says "foundation" and its name before anything else, so it has
   a blank in it, and an address has none. *)
let given_foundation =
  let otherwise = "must be the text of a foundation, or the draft or release whose foundation this one wears, such as \
                   slow-bread/4 or slow-bread@1.0.0" in
  checked (fun text ->
      if String.exists (function ' ' | '\t' | '\n' | '\r' -> true | _ -> false) text then Ok (Written text)
      else match Address.of_text text with
        | Ok address -> Result.map (fun draft -> Worn draft) (draft_or otherwise address)
        | Error (_ : string) -> Error otherwise) text

let of_a_design = told "Its name, such as slow-bread" (checked Address.design_of_text text)
let from_one = whole ~least:1 ~most:largest

(* -- Drawing and editing. -- *)

let longest_note = 200
let note = let+ note = may "note" (told "Why this draft, for whoever reads the list" (at_most longest_note)) in
  Option.value note ~default:""

let in_columns = "A long page is cut into columns, to be read from left to right"
let see words = may "see" (told (Printf.sprintf "%s. %s" words in_columns) (many text))

(* The call is known by everything else. *)
let known_by fields =
  let+ asked, sent = as_sent fields in
  asked, List.filter (fun (key, _) -> not (String.equal key "see")) sent

let picture_files = checked (fun pictures ->
    let names = List.map (fun { called; _ } -> called) pictures in
    if List.compare_lengths (List.sort_uniq String.compare names) names < 0 then Error "has a name twice"
    else Ok pictures)
    (many (closed (
         let+ called = need "name" Words.picture_name and+ file = need "file" text in
         { called; file })))

let parts = checked (fun parts ->
    let read (name, (_ : string)) = Result.map ignore (Argument_shape.read Words.part_name (Address.quoted name) (`String name)) in
    Result.map (fun () -> parts) (Masc_result_list.iter read parts)) (by_name any_text)

let draw = closed (
    let+ asked, sent = known_by (
        let+ design = need "design" of_a_design
        and+ page = need "page" (told "HTML with one <style>" text)
        and+ brief = may "brief" (told "For a new design: what was asked for, in the words of whoever asked" text)
        and+ foundation = may "foundation" (told "Its text, or the draft or release whose foundation this one wears"
                                              given_foundation)
        and+ parts = may "parts" (told "Markup by the name of its tag, such as bread-day" parts)
        and+ pictures = may "pictures" (told "Files of the shared folder; the page has them as asset:NAME" picture_files)
        and+ frames = may "frames" (told "Widths, such as 390 or 1440 dark, or sizes, such as 1080x1350" (many ~least:1 text))
        and+ lang = may "lang" Words.lang
        and+ from = may "from" (told "The draft that this one goes on from. Foundation, parts, pictures and frames \
                                      that you leave out are as in that one" from_one)
        and+ note = note
        and+ see = see "Frames to see. The first one unless you say; none with []" in
        { design; page; brief; foundation; parts; pictures; frames; lang; from; note; see }) in
    Draw (asked, sent))

let where = one_of (List.map (fun where -> Protocol.where_text where, where) [ Protocol.Before; After; First; Last ])

let page_edit = closed (
    that (function
        | (inside, (Some old, Some new_)), (None, None, None), (None, None) -> Ok (Protocol.Swap { inside; old; new_ })
        | (None, (None, None)), (Some markup, None, None), (Some where, Some beside) -> Ok (Put { markup; where; beside })
        | (None, (None, None)), (None, Some mark, None), (Some where, Some beside) -> Ok (Move { mark; where; beside })
        | (None, (None, None)), (None, None, Some mark), (None, None) -> Ok (Remove mark)
        | _ -> Error "each edit is old and new; or put, where and of; or move, where and of; or remove")
      (let+ inside = may "in" (told "Where old stands: an element such as e12, or a part" text)
       and+ old = may "old" (told "Exact text that stands there once" text) and+ new_ = may "new" any_text
       and+ put = may "put" (told "Markup" text) and+ move = may "move" (told "An element" text)
       and+ remove = may "remove" (told "An element" text)
       and+ where = may "where" where and+ beside = may "of" (told "The element that where speaks of" text) in
       (inside, (old, new_)), (put, move, remove), (where, beside)))

let edit = closed (
    that (function
        | { page = []; lines = None; take = []; _ }, (_ : (string * Yojson.Safe.t) list) ->
          Error "Give page, foundation or take: what to change"
        | asked, sent -> Ok (Edit (asked, sent)))
      (known_by (
          let+ draft = need "draft" (told "The one to change, such as slow-bread/4. It stays as it is" at_draft)
          and+ page = may "page" (many page_edit)
          and+ lines = may "foundation" (told "Lines that change it: name = value, drop name, or keep and a promise" text)
          and+ take = may "take" (told "Whole facets of other drafts, or of releases" (Foundation.by_facet at_draft))
          and+ note = note and+ see = see "Frames to see" in
          let given = Option.value ~default:[] in
          { draft; page = given page; lines; take = given take; note; see = given see })))

(* -- Reading and looking. -- *)

let what = one_of (List.map (fun what -> what_text what, what)
                     [ Page; Foundation_text; Parts; Report; Outline; Brief; Answers; Pins; Releases ])

let read = closed (
    that (fun (subject, what, file, from) ->
        let read piece = Ok (Read { subject; piece; from = Option.value from ~default:0 }) in
        match what, file with
        | None, None -> read None
        | Some what, None -> read (Some (Text what))
        | None, Some file -> read (Some (File file))
        | Some _, Some _ -> Error "Give what or file, and not both")
      (let+ subject = may "of" (told "A design, a draft such as slow-bread/4, a release such as slow-bread@1.0.0, or an \
                                      element such as slow-bread/4#e12" address)
       and+ what = may "what" (told "One text of a draft, or of a design: its brief, the answers of people, its \
                                     releases, or the pins, which are words that they left at places of its pictures. \
                                     Whole, however long" what)
       and+ file = may "file" (told "A file of a release, such as DESIGN.md" text)
       and+ from = may "from" (told "Where to go on, as the last answer says" count) in
       subject, what, file, from))

let most_beside = 6

let look = closed (
    let few = checked (fun subjects ->
        if List.length subjects > most_beside then Error (Printf.sprintf "must hold at most %d" most_beside)
        else Ok subjects) (many ~least:1 address) in
    let+ subjects = need "of" (told "One draft or element, or up to six to see beside each other" few)
    and+ frame = may "frame" (told "The first one of the draft unless you say" text)
    and+ at = may "at" (told "An element, such as e12" (checked Address.mark_of_text text))
    and+ scale = may "scale" (told "2 shows it twice as large" (whole ~least:1 ~most:2)) in
    Look { subjects; frame; at; scale = Option.value scale ~default:1 })

(* -- Showing. -- *)

let most_shown = 5
let longest_question = 200

let show = closed (
    let numbers = checked (fun numbers ->
        if List.length numbers > most_shown then Error (Printf.sprintf "must hold at most %d" most_shown)
        else if List.compare_lengths (List.sort_uniq Int.compare numbers) numbers < 0 then Error "names a draft twice"
        else Ok numbers) (many ~least:1 from_one) in
    that (function
        | design, (Some drafts, Some question), (None, None) -> Ok (Show (Ask { design; drafts; question }))
        | design, (None, None), (Some round, Some because) -> Ok (Show (Take_back { design; round; because }))
        | _ -> Error "Give drafts and question to ask, or withdraw and because to take a question back")
      (let+ design = need "design" of_a_design
       and+ drafts = may "drafts" (told "The numbers of up to five drafts. The person sees them in an order drawn by \
                                         lot" numbers)
       and+ question = may "question" (told "One question to somebody who sees the pictures and knows nothing else"
                                         (at_most longest_question))
       and+ round = may "withdraw" (told "The number of the round that nobody needs to answer any more" from_one)
       and+ because = may "because" (told "Why, for the person. If you heard the answer somewhere else: what you \
                                           heard" text) in
       design, (drafts, question), (round, because)))

(* -- Releasing. -- *)

let print = closed (
    that (function
        | { Protocol.size = None; bleed = None } -> Error "must have size or bleed"
        | print -> Ok print)
      (let+ size = may "size" (told "Of the paper, such as A3 or 297x420mm, or of the picture, such as 4320x5400" text)
       and+ bleed = may "bleed" (told "What is cut off on each side, such as 3mm" text) in
       { Protocol.size; bleed }))

let release = closed (
    let+ draft = need "draft" (told "The one that goes out, such as slow-bread/4" at_draft)
    and+ print = may "print" (told "What a sheet of a fixed size is printed for" print) and+ note = note in
    Release { draft; print; note })

(* -- The list of tools. -- *)

(* A Keeper that has not opened a tool yet sees the first line, up to 80 bytes. *)
let all = [
  { name = draw_name; keeps = true; takes = draw;
    says = "Keep a page as a new draft of a design, draw it, and read what is broken.\n\
            The answer shows a picture. Call design_read without arguments first: it says how to write a page." };
  { name = edit_name; keeps = true; takes = edit;
    says = "Change a draft of a design, and read what that did to the drawing.\n\
            By exact edits of its page, by lines of its foundation, or with facets of other drafts. It becomes a \
            new draft, and the old one stays." };
  { name = read_name; keeps = false; takes = read;
    says = "Read how to draw here, designs, what people said, a draft or what went out.\n\
            Changes nothing. A release is open to every Keeper, a draft to those that come into its design." };
  { name = look_name; keeps = false; takes = look;
    says = "See a draft, an element of it, or several drafts beside each other.\n\
            Changes nothing. The answer is one picture and a line for what is on it. " ^ in_columns ^ "." };
  { name = show_name; keeps = true; takes = show;
    says = "Put up to five drafts of a design before a person, with one question.\n\
            The answer comes to you as that person's message: do not wait for it, and do not ask again. A new question \
            takes the place of the open one. Or take a question back, with withdraw and because." };
  { name = release_name; keeps = true; takes = release;
    says = "Give a draft out as files for whoever builds with it, under a version.\n\
            The page, its styles, tokens, components, pictures and fonts, in one tar that needs nothing of the studio. \
            A sheet of a fixed size, such as 1080x1350, is in it as PNG and PDF for print, too. It never changes and \
            is open to every Keeper. It says who chose the draft, or that nobody did. Every Keeper can give out a draft \
            that a person chose; for any other it has to come into the design." } ]
