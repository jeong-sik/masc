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
type asked = { draft : Drafts.t; brief : string }

type t = {
  sw : Eio.Switch.t;
  store : Store.t;
  kept : Bytes.t;
  drawn : Bytes.t;
  engine : Engine.t;
  now : unit -> float;
  jobs : (made, Engine.trouble) result Jobs.t;
  mutable in_turn : asked list;  (* The next one first. *)
  mutable takes_turns : bool;  (* A fiber draws them. *)
  mutable calls : int;  (* That wait for their answer. *)
  answered : Eio.Condition.t;  (* One of them. *)
}

let create ~sw store ~kept ~drawn engine ~now =
  { sw; store; kept; drawn; engine; now; jobs = Jobs.create ~sw ~is_final:Engine.is_final; in_turn = [];
    takes_turns = false; calls = 0; answered = Eio.Condition.create () }

type trouble =
  | Records of string
  | Flawed of { flaw : Foundation.flaw; mending : Foundation.mending list }
  | Unanswered of Engine.trouble
  | Goes_on

let file studio name = Bytes.get studio.drawn name
let part studio name ~from ~most = Bytes.part studio.drawn name ~from ~most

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
   worker, is as good as none: the drawing can be made again. Whoever makes it
   says so in the log. *)
let of_row ~unread row =
  let made =
    let* maker = Store.json_at maker_shape row 0 in
    let+ drawn = Store.json_at Protocol.drawn row 1 in
    { drawn; maker } in
  Result.iter_error unread made;
  Ok (Result.to_option made)

let files ({ drawn = { page; shown; _ }; _ } : made) =
  page :: List.concat_map (fun ({ picture; glance; outline; facts; _ } : Protocol.shown) ->
      [ picture; glance; outline; facts ]) shown

(* A list asks this of twenty drawings, and the facts of a long page alone can
   have 10 MB. *)
let has_files studio made = List.for_all (Bytes.has studio.drawn) (files made)

let can_be_read studio made = List.for_all (fun name -> Result.is_ok (file studio name)) (files made)

let find ?db studio what ~by ~unread =
  let asked, values = match by with
    | None -> "", []
    | Some maker -> "AND made_by = ? ", [ maker_text maker ] in
  let lookup db =
    Store.first db (Printf.sprintf "SELECT made_by, drawn FROM drawings WHERE what = ? %sORDER BY seq DESC LIMIT 1" asked)
      (Store.text what :: values) (of_row ~unread) in
  let found = match db with Some db -> lookup db | None -> Store.read studio.store lookup in
  (* The store writes down its own trouble, which names folders of this machine. *)
  Result.map_error (fun (_ : string) -> Records "the records of its drawings cannot be read") (Result.map Option.join found)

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
  let unread why =
    prerr_endline (Printf.sprintf "Design Studio draws %s anew and cannot read what is there: %s" subject.address why) in
  let* kept = find studio subject.what ~by ~unread in
  match kept with
  | Some made when can_be_read studio made -> Ok made
  | Some _ | None ->
    (match Jobs.ask studio.jobs subject.what ~until (draw studio subject ~fetch) with
     | Some ending -> Result.map_error (fun trouble -> Unanswered trouble) ending
     | None -> Error Goes_on)

let make studio asked ~fetch ~until = made studio asked ~by:None ~fetch ~until

let same_maker (one : made) (other : made) = one.maker = other.maker

(* The second drawing can be one of an engine or of a browser that is no longer
   here. Then it is made again. *)
let pair studio ~engine ~before ~after there ~until =
  let made asked maker =
    Result.map_error (fun trouble -> asked, trouble) (made studio asked ~by:(Some maker) ~fetch:false ~until) in
  let* there =
    if String.equal there.maker.Engine.engine engine then Ok there
    else made after { there.maker with Engine.engine } in
  let* first = made before there.maker in
  if same_maker first there then Ok (first, there)
  else
    let* second = made after first.maker in
    if same_maker first second then Ok (first, second)
    else Error (after, Unanswered Engine.Maker_changed)

(* -- What is known without drawing. -- *)

type state =
  | Drawn of Protocol.drawn
  | Being_drawn
  | Not_drawn of trouble
  | Never_drawn

let current ?db studio asked =
  match subject studio asked with
  | Error trouble -> Error (Not_drawn trouble)
  | Ok { what; _ } ->
    (* One whose files are gone can be made again and is as good as none. *)
    (match find ?db studio what ~by:None ~unread:ignore, Jobs.state studio.jobs what with
     | Error trouble, _ -> Error (Not_drawn trouble)
     | Ok (Some made), _ when has_files studio made -> Ok made
     | Ok (Some _ | None), Some (Jobs.Ended (Ok made)) when has_files studio made -> Ok made
     | Ok (Some _ | None), Some Jobs.Goes_on -> Error Being_drawn
     | Ok (Some _ | None), Some (Ended (Error trouble)) -> Error (Not_drawn (Unanswered trouble))
     | Ok (Some _ | None), (Some (Ended (Ok _)) | None) -> Error Never_drawn)

let state studio asked =
  match current studio asked with Ok made -> Drawn made.drawn | Error state -> state

let latest studio asked = Result.to_option (current studio asked)

(* One that lacks a font is not among those that are kept, so the latest is asked first. *)
let by_engine studio asked ~engine ~until = match latest studio asked with
  | Some made when String.equal made.maker.engine engine -> Ok made
  | Some { maker; drawn = _ } -> made studio asked ~by:(Some { maker with engine }) ~fetch:true ~until
  | None -> make studio asked ~fetch:true ~until

let frame ?db studio asked name =
  match current ?db studio asked with
  | Error _ -> None
  | Ok made -> List.find_opt (fun (shown : Protocol.shown) -> String.equal shown.frame name) made.drawn.shown

(* -- Drawing while nobody waits. -- *)

(* One draft can be asked for with other words: a specimen has its foundation alone. *)
let newest_first (one : asked) (other : asked) =
  let turn { draft = { at; design; n; words; frames; _ }; brief = _ } = at, design, n, words, frames in
  Stdlib.compare (turn other) (turn one)

let comes_first studio answer =
  studio.calls <- studio.calls + 1;
  let ended () =
    studio.calls <- studio.calls - 1;
    Eio.Condition.broadcast studio.answered in
  Fun.protect ~finally:ended answer

(* The browser serves whoever comes first, and only one of these is ever with
   it. None begins during a call, which can draw a second time: an edit is held
   against the draft before it. So a Keeper waits for one of them at most.
   Overlapping calls can defer this queue until they have all finished. *)
let rec draw_in_turn studio =
  Eio.Condition.loop_no_mutex studio.answered (fun () -> if studio.calls = 0 then Some () else None);
  match studio.in_turn with
  | [] -> studio.takes_turns <- false
  | next :: later ->
    studio.in_turn <- later;
    (match state studio next with
     | Never_drawn ->
       let never = lazy (fst (Eio.Promise.create ())) in
       (* Whoever looks next finds what became of it. *)
       ignore (make studio next ~fetch:false ~until:never : (made, trouble) result)
     (* A Keeper had it drawn meanwhile. *)
     | Drawn _ | Being_drawn | Not_drawn _ -> ());
    draw_in_turn studio

let give_a_turn studio asked =
  studio.in_turn <- List.sort_uniq newest_first (asked :: studio.in_turn);
  if not studio.takes_turns then begin
    studio.takes_turns <- true;
    Eio.Fiber.fork_daemon ~sw:studio.sw (fun () -> draw_in_turn studio; `Stop_daemon)
  end

let take_turns_back studio = studio.in_turn <- []
