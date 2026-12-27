module Bytes = Design_studio_bytes
module Drafts = Design_studio_drafts
module Engine = Design_studio_engine
module Foundation = Design_studio_foundation
module Jobs = Design_studio_jobs
module Protocol = Design_studio_protocol
module Store = Design_studio_store
module Words = Design_studio_words

open Result.Syntax

type made = { drawn : Protocol.drawn; maker : Engine.maker }

type t = {
  store : Store.t;
  kept : Bytes.t;
  drawn : Bytes.t;
  engine : Engine.t;
  now : unit -> float;
  jobs : (made, Engine.trouble) result Jobs.t;
}

let create ~sw store ~kept ~drawn engine ~now =
  { store; kept; drawn; engine; now; jobs = Jobs.create ~sw ~is_final:Engine.is_final }

type trouble =
  | Records of string
  | Flawed of { flaw : Foundation.flaw; mending : Foundation.mending list }
  | Unanswered of Engine.trouble
  | Goes_on

type asked = { draft : Drafts.t; brief : string }

let file studio name = Bytes.get studio.drawn name

(* -- What is asked. -- *)

let to_draw studio (draft : Drafts.t) =
  let* words = Result.map_error (fun why -> Records why) (Words.get studio.kept draft.words) in
  let flawed flaw =
    let mending = Option.fold words.foundation ~none:[] ~some:(fun foundation -> Foundation.mending foundation flaw) in
    Flawed { flaw; mending } in
  let+ order = Result.map_error flawed (Foundation.order words.foundation) in
  { Protocol.words; order }

(* A drawing is found again by all that was said to the engine. *)
type subject = {
  address : string;
  what : string;
  to_ask : Protocol.draft;
  question : (Protocol.drawn * Yojson.Safe.t) Protocol.question;
}

let subject studio { draft; brief } =
  let+ to_ask = to_draw studio draft in
  let question = Protocol.draw to_ask ~frames:draft.frames ~brief in
  { address = Design_studio_address.draft draft.design draft.n; what = Bytes.name (Protocol.text question); to_ask;
    question }

(* -- The ones that are kept. -- *)

let maker_shape = Argument_shape.(checked (function
    | [ engine; browser ] -> Ok { Engine.engine; browser }
    | [] | [ _ ] | _ :: _ :: _ :: _ -> Error "must be an engine and a browser") (many text))

let maker_text ({ engine; browser } : Engine.maker) = Store.texts [ engine; browser ]

(* A row that says it in another way, such as one of another version of the
   worker, is as good as none: the drawing can be made again. *)
let of_row row =
  let made =
    let* maker = Store.json_at maker_shape row 0 in
    let+ drawn = Store.json_at Protocol.drawn row 1 in
    { drawn; maker } in
  Result.iter_error (fun why -> prerr_endline ("Design Studio draws anew what it cannot read: " ^ why)) made;
  Ok (Result.to_option made)

let files ({ drawn = { page; shown; _ }; _ } : made) =
  page :: List.concat_map (fun ({ picture; glance; outline; facts; _ } : Protocol.shown) ->
      [ picture; glance; outline; facts ]) shown

(* A list asks this of twenty drawings, and the facts of a long page alone can
   have 10 MB. *)
let has_files studio made = List.for_all (Bytes.has studio.drawn) (files made)

let can_be_read studio made = List.for_all (fun name -> Result.is_ok (file studio name)) (files made)

(* The store writes down its own trouble, which names folders of this machine. *)
let records studio read =
  Result.map_error (fun (_ : string) -> Records "the records of its drawings cannot be read")
    (Store.read studio.store read)

let find studio what ~by =
  let asked, values = match by with
    | None -> "", []
    | Some maker -> "AND made_by = ? ", [ maker_text maker ] in
  let found = records studio (fun db ->
      Store.first db (Printf.sprintf "SELECT made_by, drawn FROM drawings WHERE what = ? %sORDER BY seq DESC LIMIT 1" asked)
        (Store.text what :: values) of_row) in
  Result.map Option.join found

(* The row that takes the place of an old one is the last one again. Whoever
   looks for a drawing takes the last one, whichever engine made it. *)
let keep studio what maker sent =
  Store.write studio.store (fun db ->
      Store.add db "INSERT OR REPLACE INTO drawings(what, made_by, drawn, at) VALUES (?, ?, ?, ?)"
        [ Store.text what; maker_text maker; Store.json sent; Store.real (studio.now ()) ])

(* -- Drawing. -- *)

let seconds_for_fonts = 120.

let draw studio { address; what; to_ask; question } ~fetch () =
  (* The page is drawn all the same, and says which fonts it lacks. *)
  if fetch then Result.iter_error (fun trouble ->
      prerr_endline ("Design Studio could not ask for fonts: " ^ Engine.words_of trouble))
      (Engine.ask studio.engine ~until:(Engine.after studio.engine seconds_for_fonts) (Protocol.fonts to_ask));
  let answer = Engine.drawn_by studio.engine question in
  (* Whoever finds no picture on the board reads there in a few words why. *)
  Result.iter_error (fun trouble ->
      prerr_endline (Printf.sprintf "Design Studio did not draw %s: %s" address (Engine.words_of trouble))) answer;
  let+ (drawn, sent), maker = answer in
  (* A page that lacks a font is drawn again when somebody asks for it. *)
  if drawn.whole then
    (match keep studio what maker sent with
     | Ok () -> Jobs.forget studio.jobs what
     (* The store tells its own trouble. Whoever asked gets the drawing. *)
     | Error (_ : string) -> ());
  { drawn; maker }

let made studio asked ~by ~fetch ~until =
  let* subject = subject studio asked in
  let* kept = find studio subject.what ~by in
  match kept with
  | Some made when can_be_read studio made -> Ok made
  | Some _ | None ->
    (match Jobs.ask studio.jobs subject.what ~until (draw studio subject ~fetch) with
     | Some ending -> Result.map_error (fun trouble -> Unanswered trouble) ending
     | None -> Error Goes_on)

let make studio asked ~fetch ~until = made studio asked ~by:None ~fetch ~until

let same_maker (one : made) (other : made) = one.maker = other.maker

(* The second drawing can be one of an engine that is no longer here. Then the
   first one is by the engine of now, and the second is made again. *)
let pair studio ~before ~after there ~until =
  let made asked (other : made) = made studio asked ~by:(Some other.maker) ~fetch:false ~until in
  let* first = made before there in
  if same_maker first there then Ok (first, there)
  else
    let* second = made after first in
    if same_maker first second then Ok (first, second)
    else Error (Unanswered (Engine.Broke_off "another browser took the place of the first one"))

(* -- What is known without drawing. -- *)

(* By whichever engine. One that lacks something is not written down. *)
let all_there studio what =
  let+ kept = records studio (fun db ->
      Store.rows db "SELECT made_by, drawn FROM drawings WHERE what = ? ORDER BY seq DESC" [ Store.text what ] of_row) in
  let just_made = match Jobs.state studio.jobs what with
    | Some (Jobs.Ended (Ok made)) -> [ made ]
    | Some (Ended (Error _) | Goes_on) | None -> [] in
  List.filter (has_files studio) (just_made @ List.filter_map Fun.id kept)

let both studio ~before ~after =
  let* before = subject studio before in
  let* after = subject studio after in
  let* first = all_there studio before.what in
  let+ second = all_there studio after.what in
  List.find_map (fun (there : made) ->
      Option.map (fun (other : made) -> other.drawn, there.drawn) (List.find_opt (same_maker there) first)) second

type state =
  | Drawn of Protocol.drawn
  | Being_drawn
  | Not_drawn of trouble
  | Never_drawn

let state studio asked =
  match subject studio asked with
  | Error trouble -> Not_drawn trouble
  | Ok { what; _ } ->
    (* One whose files are gone can be made again and is as good as none. *)
    (match find studio what ~by:None, Jobs.state studio.jobs what with
     | Error trouble, _ -> Not_drawn trouble
     | Ok (Some made), _ when has_files studio made -> Drawn made.drawn
     | Ok (Some _ | None), Some (Jobs.Ended (Ok made)) when has_files studio made -> Drawn made.drawn
     | Ok (Some _ | None), Some Jobs.Goes_on -> Being_drawn
     | Ok (Some _ | None), Some (Ended (Error trouble)) -> Not_drawn (Unanswered trouble)
     | Ok (Some _ | None), (Some (Ended (Ok _)) | None) -> Never_drawn)
