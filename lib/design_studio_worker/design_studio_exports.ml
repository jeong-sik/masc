module Projects = Design_studio_projects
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

let no_more_than most = checked (fun items ->
    if List.length items > most then Error (Printf.sprintf "must hold at most %d" most) else Ok items)

let of_a_design = told "Its name, such as slow-bread" (checked Address.design_of_text text)
let a_keeper = checked (fun name ->
    if blank_at_an_end name then Error "must be the name of a Keeper, without blanks around it" else Ok name) text
let from_one = whole ~least:1 ~most:largest

(* -- Drawing and editing. -- *)

(* The first drawing names three directions in it, a line each. *)
let longest_note = 500
let note =
  let says = Printf.sprintf "Why this draft, for whoever reads the list, in at most %d characters" longest_note in
  let+ note = may "note" (told says (at_most longest_note)) in
  Option.value note ~default:""

let in_columns = "A long page is cut into columns, to be read from left to right"
let see words = may "see" (told (Printf.sprintf "%s. %s" words in_columns) (many text))
let see_the_first = see "Frames to see. The first one unless you say; none with []"

(* The call is known by everything else. *)
let known_by fields =
  let+ asked, sent = as_sent fields in
  asked, List.filter (fun (key, _) -> not (String.equal key "see")) sent

(* The most that masc hands over at once. *)
let most_handed_over = 32 * 1024 * 1024

(* masc reads the mark, and sends the files along with the call. The bound counts
   all that one argument names. What may have less is measured when it is here: a
   page, and each font. *)
let stored = marked (Lane_addon_call_context.stored_file_mark ~max_bytes:most_handed_over) text

let a_file what =
  that (function
      | Some reference, None -> Ok (Stored reference)
      | None, Some path -> Ok (In_folder path)
      | None, None | Some _, Some _ -> Error (Printf.sprintf "Give each %s as artifact or as file, one of them" what))
    (let+ reference = may "artifact" (told "One that masc keeps: the sha256 of a finished download, of a long tool \
                                            result or of what keeper_artifact_transfer exported, or the id of an \
                                            attachment" stored)
     and+ path = may "file" (told "Or its path in the shared folder" text) in
     reference, path)

let picture_files = checked (fun pictures ->
    let names = List.map (fun { called; _ } -> called) pictures in
    if List.compare_lengths (List.sort_uniq String.compare names) names < 0 then Error "has a name twice"
    else Ok pictures)
    (many (closed (
         let+ called = need "name" Words.picture_name and+ file = a_file "picture" in
         { called; file })))

let most_fonts = 16

let font_files = checked (fun fonts ->
    let keys = List.map (fun ({ family; weight; italic; file = _ } : font_file) ->
        Printf.sprintf "%s|%s|%b" (String.lowercase_ascii family) (Option.value weight ~default:"") italic) fonts in
    if List.compare_lengths (List.sort_uniq String.compare keys) keys < 0 then Error "has a font face twice"
    else Ok fonts)
    (no_more_than most_fonts (many (closed (
         let+ family = need "family" Words.font_family and+ file = a_file "font"
         and+ weight = may "weight" Words.font_weight and+ italic = may "italic" flag in
         { family; file; weight; italic = Option.value italic ~default:false }))))

let parts = checked (fun parts ->
    let read (name, (_ : string)) = Result.map ignore (Argument_shape.read Words.part_name (Address.quoted name) (`String name)) in
    Result.map (fun () -> parts) (Masc_result_list.iter read parts)) (by_name any_text)

let brief = may "brief" (told "For a new design: what was asked for, in the words of whoever asked" text)
let project =
  may "project" (told "The project that the design belongs to, such as 동네 빵집. Without one a new design that wears \
                       the foundation of another comes into the project of that one" Projects.name)
let frames =
  may "frames" (told "Widths, such as 390 or 1440 dark, or sizes, such as 1080x1350" (many ~least:1 text))

let draw = closed (
    that (function
        | { page = None; foundation = None; from = None; _ }, (_ : (string * Yojson.Safe.t) list) ->
          Error "Give a page, or a foundation to see alone"
        | asked, sent -> Ok (Draw (asked, sent)))
      (known_by (
          let+ design = need "design" of_a_design
          and+ project = project
          and+ page = may "page" (told "HTML with one <style>. Leave it out to see a foundation alone, as long as \
                                        there is no page" text)
          and+ brief = brief
          and+ foundation = may "foundation" (told "Its text, or the draft or release whose foundation this one wears"
                                                given_foundation)
          and+ parts = may "parts" (told "Markup by the name of its tag, such as bread-day" parts)
          and+ pictures = may "pictures" (told "Files that the page has as asset:NAME" picture_files)
          and+ fonts = may "fonts" (told "Custom font files (.woff2, .ttf, .otf), each under its CSS family name"
                                      font_files)
          and+ frames = frames
          and+ lang = may "lang" Words.lang
          and+ from = may "from" (told "The draft that this one goes on from. Page, foundation, parts, pictures, fonts \
                                        and frames that you leave out are as in that one" from_one)
          and+ note = note
          and+ see = see_the_first in
          { design; project; page; brief; foundation; parts; pictures; fonts; frames; lang; from; note; see })))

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
                     [ Page; Foundation_text; Parts; Report; Outline; Losses; Brief; Answers; Pins; Releases; Flows ])

(* What is longer than a line that is shown would not be seen whole in it. *)
let words = at_most Design_studio_reply.longest_line

let read = closed (
    that (fun ((subject, project), (what, find), file, from) ->
        let read piece = Ok (Read { subject; piece; from }) in
        match project, subject, what, find, file with
        | Some project, None, None, None, None -> Ok (Read_project { project; from })
        | Some _, _, _, _, _ -> Error "Give project alone, or with from to go on"
        | None, _, None, None, None -> read None
        | None, _, Some what, None, None -> read (Some (Text what))
        | None, _, Some what, Some find, None -> read (Some (Found { what; find }))
        | None, _, None, None, Some file -> read (Some (File file))
        | None, _, None, Some _, (None | Some _) -> Error "Give what along with find: the text of a draft to look in"
        | None, _, Some _, (None | Some _), Some _ -> Error "Give what or file, and not both")
      (let+ subject = may "of" (told "A design, a draft such as slow-bread/4, a release such as slow-bread@1.0.0, or an \
                                      element such as slow-bread/4#e12 or slow-bread/4#bread-day/e2" address)
       and+ project = may "project" (told "Or a project, by its name: its designs, the foundations that they wear \
                                           and their parts" Projects.name)
       and+ what = may "what" (told "One text of a draft, or of a design: its brief, the answers of people, its \
                                     releases, or the pins, which are words that they left at places of its pictures. \
                                     flows lists revisions of a numbered draft with step comments. \
                                     losses is what did not come along with an import. Whole, however long" what)
       and+ find = may "find" (told "Of that text of a draft only the lines with these words in them, letter for \
                                     letter. Each says where to read on from" words)
       and+ file = may "file" (told "A file of a release, such as DESIGN.md" text)
       and+ from = may "from" (told "Where to go on, as the last answer says" count) in
       (subject, project), (what, find), file, from))

let most_beside = 6
let most_moments = 12
let most_cases = 6

let mark = checked Address.mark_of_text text
let place = checked Address.place_of_text text
let state = one_of (List.map (fun state -> Protocol.state_text state, state)
                      [ Protocol.Hover; Focus; Pressed; Open; Checked; Disabled; Wrong ])
let stress = one_of (List.map (fun stress -> Protocol.stress_text stress, stress)
                       [ Protocol.Long; Short; Empty; Many; Large ])

let case = closed (
    that (function
        | (Some state, None), at -> Ok (Protocol.Into state, at)
        | (None, Some stress), at -> Ok (With stress, at)
        | (Some _, Some _ | None, None), _ -> Error "Each case is a state or a stress, with at for one element")
      (let+ state = may "state" state and+ stress = may "stress" stress and+ at = may "at" mark in
       (state, stress), at))

let how =
  that (function
      | (None, None), (None, None) -> Ok Protocol.At_rest
      | (Some state, None), (None, None) -> Ok (Changed (Into state))
      | (None, Some stress), (None, None) -> Ok (Changed (With stress))
      | (None, None), (Some moments, None) -> Ok (At_moments moments)
      | (None, None), (None, Some cases) -> Ok (In_cases cases)
      | _ -> Error "Give one of state, stress, moments and cases at a time")
    (let+ state = may "state" (told "The element under the pointer, with the focus and so on; without at, one of \
                                     each kind on the page. wrong is a field with a wrong value" state)
     and+ stress = may "stress" (told "The page with other content: long or short texts, empty lists, many rows, \
                                       letters twice as large" stress)
     and+ moments = may "moments" (told "How it stands at up to 12 instants after the page has opened, in ms, \
                                         such as [0, 150, 600]" (no_more_than most_moments (many ~least:1 count)))
     and+ cases = may "cases" (told "Up to six states and stresses in one picture, beside the drawing at rest, such \
                                     as [{\"state\":\"wrong\",\"at\":\"e12\"},{\"stress\":\"empty\"}]"
                                 (no_more_than most_cases (many ~least:1 case))) in
     (state, stress), (moments, cases))

let look = closed (
    let is_at_rest = function Protocol.At_rest -> true | Changed _ | At_moments _ | In_cases _ -> false in
    that (fun ((subjects, frame), (at, scale), how) ->
        if List.compare_length_with subjects 1 > 0 && not (is_at_rest how) then
          Error "state, stress, moments and cases show one draft or element at a time"
        else Ok (Look { subjects; frame; at; scale = Option.value scale ~default:1; how }))
      (let+ subjects = need "of" (told "One draft or element, or up to six to see beside each other"
                                   (no_more_than most_beside (many ~least:1 address)))
       and+ frame = may "frame" (told "The first one of the draft unless you say" text)
       and+ at = may "at" (told "An element: its mark, such as e12, or a selector of the page, such as .price, for \
                                  the first that it finds" place)
       and+ scale = may "scale" (told "2 shows it twice as large" (whole ~least:1 ~most:2))
       and+ how = how in
       (subjects, frame), (at, scale), how))

(* -- Showing. -- *)

let most_shown = 5
let longest_question = 200

let means = function
  | Decides.Look -> "colours, letters and shapes"
  | Build -> "what is seen first, and how the rest lies around it"
  | Parts -> "what is in it"
  | Words -> "what it says"
  | Ready -> "whether it goes out as it is"

let decides =
  let line decides = Printf.sprintf "%s: %s." (Decides.text decides) (means decides) in
  told (String.concat "\n" (
      "The one thing that the person decides. They read it in Korean above the question. Let the drafts differ in that \
       alone." :: List.map line Decides.all)) Decides.word

(* Beside a question the person reads it above the drafts, and those have to stay in the window. *)
let as_short_as_a_question = function
  | None -> Ok None
  | Some why -> Result.map Option.some (Argument_shape.read (at_most longest_question) "because" (`String why))

let show = closed (
    let decides_what = Printf.sprintf "decides (%s)" (String.concat ", " (List.map Decides.text Decides.all)) in
    let numbers = checked (fun numbers ->
        if List.compare_lengths (List.sort_uniq Int.compare numbers) numbers < 0 then Error "names a draft twice"
        else Ok numbers) (no_more_than most_shown (many ~least:1 from_one)) in
    that (fun (design, asked, (round, because)) -> match asked, round, because with
        | (Some drafts, Some question, Some decides), None, because ->
          Result.map (fun because -> Show (Ask { design; drafts; question; decides; because }))
            (as_short_as_a_question because)
        | (None, None, None), Some round, Some because -> Ok (Show (Take_back { design; round; because }))
        | (None, None, None), Some _, None -> Error "Add because: why nobody needs to answer that question any more"
        | _, Some _, _ ->
          Error "Leave out withdraw to ask, since a new question takes the place of the open one; or leave out drafts, \
                 question and decides to take one back"
        | (None, None, None), None, _ ->
          Error (Printf.sprintf "Give drafts, question and %s to ask, or withdraw and because to take a question back"
                   decides_what)
        | (drafts, question, decides), None, _ ->
          let missing = List.filter_map (fun (name, is_there) -> if is_there then None else Some name) [
              "drafts", Option.is_some drafts; "question", Option.is_some question;
              decides_what, Option.is_some decides ] in
          Error (Printf.sprintf "Add %s to ask" (String.concat " and " missing)))
      (let+ design = need "design" of_a_design
       and+ drafts = may "drafts" (told "The numbers of up to five drafts. The person sees them in an order drawn by \
                                         lot" numbers)
       and+ question = may "question" (told "One question to somebody who sees the pictures and knows nothing else"
                                         (at_most longest_question))
       and+ decides = may "decides" decides
       and+ round = may "withdraw" (told "The number of the round that nobody needs to answer any more" from_one)
       and+ because = may "because" (told (Printf.sprintf "Why, for the person. With a question: why you ask, or \
                                                           what comes of the answer, in at most %d characters. With \
                                                           withdraw: why nobody needs to answer, or what you heard if \
                                                           the answer came from somewhere else" longest_question)
                                       text) in
       design, (drafts, question, decides), (round, because)))

(* -- Releasing. -- *)

let release = closed (
    let+ draft = need "draft" (told "The one that goes out, such as slow-bread/4" at_draft) and+ note = note in
    Release { draft; note })

(* -- Importing. -- *)

(* A picture does not say what its colours are for, so it becomes no foundation. *)
let made_as = one_of (("picture", None) :: List.map (fun (word, source) -> word, Some source) Lift.sources)

let given =
  that (function
      | Some text, None, None -> Ok (Written_here text)
      | None, Some reference, None -> Ok (A_file (Stored reference))
      | None, None, Some path -> Ok (A_file (In_folder path))
      | None, None, None | Some _, Some _, (Some _ | None) | Some _, None, Some _ | None, Some _, Some _ ->
        Error "Give text, artifact or file, one of them")
    (let+ text = may "text" (told "All of it, as it is written" text)
     and+ reference = may "artifact" (told "Or a file that masc keeps, so that nobody writes it out again: the sha256 \
                                            of a finished download, of a long tool result or of what \
                                            keeper_artifact_transfer exported, or the id of an attachment. 1 MiB at \
                                            most, and 32 MiB for a picture. Look at the size of a page first: a \
                                            larger one is refused only after somebody has approved the call" stored)
     and+ path = may "file" (told "Or its path in the shared folder" text) in
     text, reference, path)

let import = closed (
    let+ asked, sent = known_by (
        that (function
            | (design, None, _), A_file picture -> Ok (fun _ -> Colours { design; picture })
            | (_, None, _), Written_here (_ : string) -> Error "Give a picture as an artifact or as a file"
            | (_, Some source, made), given -> Ok (made source given))
          (let+ design = need "design" of_a_design
           and+ source = need "from" (told "What it is. page: HTML with its styles in it, since no script runs and \
                                            nothing is fetched. css: a style sheet with custom properties. tailwind: \
                                            one with a @theme. tokens: design tokens as JSON. picture: a photograph \
                                            or a poster, for its colours" made_as)
           and+ given = given and+ project = project and+ brief = brief and+ frames = frames
           and+ lang = may "lang" Words.lang and+ note = note
           and+ see = see "Frames to see. Unless you say, the widest of a page and else the first; none with []" in
           let made source given sent =
             Import ({ design; project; source; given; brief; frames; lang; note; see }, sent) in
           (design, source, made), given)) in
    asked sent)

(* -- What belongs together. -- *)

let put_into = closed (
    let+ designs = need "designs" (told "Designs that you may enter, such as slow-bread. All of them move, or none"
                                     (many ~least:1 of_a_design))
    and+ project = may "project" (told "The name of the project, as people read it. Leave it out to take the designs \
                                        out of theirs" Projects.name) in
    Put_into { project; designs })

(* -- Another Keeper's eyes. -- *)

let invite = closed (
    let+ design = need "design" of_a_design
    and+ keeper = need "keeper" (told "The name of the other Keeper, as masc_keeper_list has it" a_keeper) in
    Invite { design; keeper })

let on_an_element = checked (function
    | Address.Element (design, which, element) ->
      Result.map (fun mark -> { design; which }, mark) (Address.on_the_page element)
    | Design _ | Draft _ -> Error "must be an element of a draft, such as slow-bread/4#e12") address

let remark = closed (
    let+ draft, mark = need "of" (told "What the words are about, such as slow-bread/4#e12. design_read of the draft \
                                        with what=outline has the marks" on_an_element)
    and+ say = need "say" (told "What you see there, and what it does to somebody who reads the page"
                             (at_most Design_studio_pins.longest))
    and+ frame = may "frame" (told "The frame that you saw it at, such as 390. The first one of the draft unless you \
                                    say" text) in
    Remark { draft; mark; frame; say })

(* -- The list of tools. -- *)

(* A Keeper that has not opened a tool yet sees the first line, up to 80 bytes. *)
let all = [
  { name = draw_name; keeps = true; takes = draw;
    says = "Keep a page as a new draft of a design, draw it, and read what is broken.\n\
            The answer shows a picture. Send a foundation without a page to see it in use. Call design_read without \
            arguments first: it says how to write a page. A change to a screen that exists begins with design_import." };
  { name = edit_name; keeps = true; takes = edit;
    says = "Change a draft of a design, and read what that did to the drawing.\n\
            By exact edits of its page, by lines of its foundation, or with facets of other drafts. It becomes a \
            new draft, and the old one stays." };
  { name = read_name; keeps = false; takes = read;
    says = "Read how to draw here, projects, designs, drafts, answers and what went out.\n\
            Changes nothing. A release is open to every Keeper, a draft to those that come into its design." };
  { name = flow_name; keeps = true;
    takes = closed (let+ change = Design_studio_flows.fields in Save_flow change);
    says = "Save a sequence of interactions for a numbered draft, with comments.\n\
            Start with previous=0. Give the HTML id of a summary, check box, radio, button or link. \
            Open or close details, check or uncheck a choice, or go to a draft in the same design. \
            Read versions with design_read of the draft, what=flows. Saving does not run the flow." };
  { name = look_name; keeps = false; takes = look;
    says = "See a draft, an element of it, or several drafts beside each other.\n\
            Changes nothing. The answer is one picture and what there is to say of it. state, stress, moments and \
            cases show one draft or element as the drawing at rest does not. " ^ in_columns ^ "." };
  { name = show_name; keeps = true; takes = show;
    says = "Put up to five drafts of a design before a person, with one question.\n\
            decides is the one thing that the person decides, such as the look or the build, and because can say why \
            you ask. The answer comes to you as that person's message: do not wait for it, and do not ask again. A new \
            question takes the place of the open one. Or take a question back, with withdraw and because." };
  { name = release_name; keeps = true; takes = release;
    says = "Give a draft out as files for whoever builds with it, under a version.\n\
            The page, its styles, tokens, components, pictures and fonts, in one tar that needs nothing of the studio. \
            It never changes and is open to every Keeper. It says when somebody chose the draft, or that nobody did. \
            Every Keeper can give out a draft that a person chose; for any other it has to come into the design." };
  { name = import_name; keeps = true; takes = import;
    says = "Begin with a screen that exists, or with CSS, tokens, a theme or a DESIGN.md.\n\
            Its colours, letters and sizes get names in a foundation, and any design can wear that. A page becomes a \
            draft that looks the same and uses these names: change that one with design_edit. The answer says what did \
            not come along. Of a picture it tells the colours that could be paper, ink and accent, for you to choose \
            from, and makes no draft." };
  { name = project_name; keeps = true; takes = put_into;
    says = "Put designs into a project, where everybody finds what belongs together.\n\
            Such as the screens of one site. design_read with project tells what is in one: the foundations, the parts \
            and the designs. A design belongs to one project at most, and nothing else about it changes. A project is \
            there as long as a design belongs to it." };
  { name = invite_name; keeps = true; takes = invite;
    says = "Let another Keeper in to a design of yours, for a second pair of eyes.\n\
            From then on it reads, looks at and changes the drafts as you do, and leaves words on them with \
            design_pin. This tells it nothing: ask it with masc_keeper_delegate what to look for." };
  { name = pin_name; keeps = true; takes = remark;
    says = "Leave words at an element of a draft, for whoever reads the design.\n\
            Look at the draft first. The Keepers of the design read them with design_read, under your name. People \
            see them on the board, but on a question only after its answer." } ]
