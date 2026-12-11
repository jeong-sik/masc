open Board_types

type creation = New_post of post | New_comment of comment
type committed = { event_id : string; origin : work_origin }

let capture : (author:string -> content:string list -> work_origin option) Atomic.t =
  Atomic.make (fun ~author:_ ~content:_ -> None)
let observer : (creation -> unit) Atomic.t = Atomic.make ignore
let set_capture f = Atomic.set capture f
let set_observer f = Atomic.set observer f
let observe row = (Atomic.get observer) row

let capture_post (post : post) =
  let content = post.title :: post.body :: post.attachment_ids in
  let work = (Atomic.get capture) ~author:(Agent_id.to_string post.author) ~content in
  { post with patchbay_work = Option.map (fun origin -> Confirmed_work origin) work }

let stage_comment (comment : comment) =
  let content = Post_id.to_string comment.post_id :: comment.content :: comment.attachment_ids in
  let work = (Atomic.get capture) ~author:(Agent_id.to_string comment.author) ~content in
  { comment with patchbay_work = Option.map (fun origin -> Provisional_work origin) work }

let committed creation =
  let event_id, work = match creation with
    | New_post post -> Post_id.to_string post.id, post.patchbay_work
    | New_comment comment -> Comment_id.to_string comment.id, comment.patchbay_work in
  match work with
  | Some (Confirmed_work origin) -> Some { event_id; origin }
  | None | Some (Provisional_work _) -> None

let reference creation =
  let target, work = match creation with
    | New_post p -> Board_work_ref.Post p.id, p.patchbay_work
    | New_comment c -> Board_work_ref.Comment c.id, c.patchbay_work in
  Option.map (fun work ->
    let origin = match work with Provisional_work o | Confirmed_work o -> o in
    { Board_work_ref.target; producer = origin.producer; turn = origin.source_turn; revision = origin.content_revision }) work

type resolution = Confirmed | Rejected | Awaiting_confirmation
let resolution_observer : (Board_work_ref.t -> resolution -> unit) Atomic.t =
  Atomic.make (fun _ _ -> ())
let set_resolution_observer f = Atomic.set resolution_observer f
let report_resolution creation result =
  Option.iter (fun witness -> (Atomic.get resolution_observer) witness result) (reference creation)

let check (expected : Board_work_ref.t) work = match work with
  | None -> Error "Board creation identity has no retained publication receipt"
  | Some (Confirmed_work origin | Provisional_work origin as publication) ->
    if String.equal origin.producer expected.producer && Ids.Turn_ref.equal origin.source_turn expected.turn
       && String.equal origin.content_revision expected.revision then
      (match publication with Confirmed_work _ -> Ok Confirmed | Provisional_work _ -> Ok Awaiting_confirmation)
    else Error "Board creation identity conflicts with the original turn or content"
