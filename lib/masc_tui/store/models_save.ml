open Masc_tui_core
open Masc_tui_protocol
open Wire_models_answer

type action = Change of Models_edit.t | Take_back | Read_file

type sent = {
  action : action;
  changes : Wire_models_write.changes;
  on : string;
  says : Say.t;
}

type since = Not_read | As_before | Moved_on

type why =
  | Refused of { refusals : refusal list; on : string }
  | Overtaken
  | File_changed
  | Obstacle of Models_edit.obstacle
  | Not_saved of Say.t option
  | Unknown of { reason : Say.t; sent : sent; since : since }

type progress =
  | Quiet
  | Sending of sent
  | Rereading of sent
  | Settling of { action : action; on : string; saved_as : string }
  | Stopped of { action : action; why : why }

type undo = { changes : Wire_models_write.undo; again : bool; left : string }
type said = { what : Say.t; warnings : string list }

type t = {
  progress : progress;
  waiting : action list;
  undo : undo option;
  said : said option;
}

type request =
  | Read
  | Write of { expected_revision : string; changes : Wire_models_write.changes }

type failure = { reason : Say.t; may_be_saved : bool }

let quiet = { progress = Quiet; waiting = []; undo = None; said = None }

(* When the next thing asked for was to take this one back, there is nothing to
   take back. *)
let without_take_back = function
  | Take_back :: waiting -> waiting
  | ((Change _ | Read_file) :: _ | []) as waiting -> waiting

let stop action why t =
  { t with progress = Stopped { action; why }; waiting = without_take_back t.waiting }

let unsaved t =
  match t.progress with
  | Sending { action; _ } | Rereading { action; _ } | Stopped { action; _ } ->
      action :: t.waiting
  | Quiet | Settling _ -> t.waiting

let send ~expected_revision sent t =
  ( { t with progress = Sending sent; said = None },
    [ Write { expected_revision; changes = sent.changes } ] )

let rec start (settings : Wire_models.t) action t =
  let on = settings.revision in
  match action, Wire_models.unread settings with
  | Read_file, None -> next settings t
  | Read_file, Some expected_revision ->
      let says =
        Say.make ~ko:"바뀐 설정 파일을 읽었습니다." ~en:"Read the changed settings file."
      in
      send ~expected_revision { action; changes = Edit []; on; says } t
  | (Change _ | Take_back), Some _ -> (stop action File_changed t, [])
  | Take_back, None -> (
      match t.undo with
      | None -> next settings t
      | Some { changes; again; left } ->
          let says =
            if again then Say.make ~ko:"다시 바꿨습니다." ~en:"Changed again."
            else Say.make ~ko:"되돌렸습니다." ~en:"Taken back."
          in
          (* When anything was saved after that the server refuses it, and a
             person decides. *)
          send ~expected_revision:left
            { action; changes = Undo changes; on = left; says }
            t)
  | Change edit, None -> (
      match Models_edit.changes settings edit with
      | Error obstacle -> (stop action (Obstacle obstacle) t, [])
      | Ok [] -> next settings t
      | Ok (_ :: _ as changes) ->
          let says = Models_says.saved settings edit in
          send ~expected_revision:on { action; changes = Edit changes; on; says } t)

and next settings t =
  match t.waiting with
  | [] -> ({ t with progress = Quiet }, [])
  | action :: waiting -> start settings action { t with waiting }

(* A key that is held down asks several times over to take the last save back,
   before the first answer is there. It goes back once. *)
let after ~out action t =
  let last = match List.rev t.waiting with last :: _ -> Some last | [] -> out in
  match action, last with
  | Take_back, Some Take_back -> t
  | Take_back, (Some (Change _ | Read_file) | None) | (Change _ | Read_file), _ ->
      { t with waiting = t.waiting @ [ action ] }

let ask settings action t =
  match t.progress with
  | Sending { action = out; _ }
  | Rereading { action = out; _ }
  | Settling { action = out; _ }
  | Stopped { action = out; why = Unknown { since = Not_read; _ } } ->
      (after ~out:(Some out) action t, [])
  | Quiet
  | Stopped
      {
        why =
          ( Refused _ | Overtaken | File_changed | Obstacle _ | Not_saved _
          | Unknown { since = As_before | Moved_on; _ } );
        _;
      } ->
      next settings (after ~out:None action t)

(* The settings a save was made on can still arrive after it: a read that was
   already out answers first. *)
let has_it (settings : Wire_models.t) ~on ~saved_as =
  String.equal settings.revision saved_as || not (String.equal settings.revision on)

(* Whether the settings say all that was asked for. They cannot tell when it was to
   take a save back. *)
let have_it settings (sent : sent) =
  match sent.changes with
  | Edit changes -> List.for_all (Models_landed.holds settings) changes
  | Undo _ -> false

(* Nobody said what takes it back. *)
let found sent t =
  { t with undo = None; said = Some { what = sent.says; warnings = [] } }

let read (settings : Wire_models.t) t =
  let stays t = (t, [], None) in
  let goes_on (t, requests) = (t, requests, None) in
  let has_landed action t =
    let t, requests = next settings t in
    (t, requests, Some action)
  in
  match t.progress with
  | Quiet | Sending _
  | Stopped { why = Refused _ | Overtaken | File_changed | Obstacle _ | Not_saved _; _ } ->
      stays t
  | Settling { action; on; saved_as } ->
      if has_it settings ~on ~saved_as then has_landed action t else stays t
  | Stopped { action; why = Unknown { reason; sent; since = _ } } ->
      let looked since =
        let why = Unknown { reason; sent; since } in
        let waiting = without_take_back t.waiting in
        stays { t with progress = Stopped { action; why }; waiting }
      in
      if String.equal settings.revision sent.on then looked As_before
      else if have_it settings sent then has_landed action (found sent t)
      else looked Moved_on
  | Rereading ({ action; changes; on; _ } as sent) -> (
      match action, Wire_models.unread settings with
      | Read_file, _ -> goes_on (start settings action t)
      | (Change _ | Take_back), Some _ -> stays (stop action File_changed t)
      | (Change _ | Take_back), None when String.equal settings.revision on ->
          (* Sending it again would only be answered the same way. *)
          stays (stop action (Not_saved None) t)
      | (Change _ | Take_back), None when have_it settings sent ->
          has_landed action (found sent t)
      | Take_back, None ->
          (* It writes over whatever is there now. *)
          stays (stop action Overtaken t)
      | Change edit, None -> (
          match Models_edit.changes settings edit with
          | Ok again when Wire_models_write.Edit again <> changes ->
              stays (stop action Overtaken t)
          | Ok _ | Error _ -> goes_on (start settings action t)))

let no_answer reason sent = Unknown { reason; sent; since = Not_read }

(* The model a refusal says cannot do the work of a job, whatever is set. *)
let unable = function
  | Answer_form_unstated { service; model; _ }
  | Service_does_no_jobs { service; model; _ }
  | Cannot_judge { service; model; _ } ->
      Some (service, model)
  | Unknown_service _ | Unknown_window _ | Effort_not_taken _ | Window_too_small _
  | Request_refused _ | Nobody_answers _ | Count_missing _ | Deadline_missing _
  | Limit_missing _ | Reads_no_images _ | Makes_no_images _ | Accounts_undecided _
  | Order_in_use _ | Order_exists _ | Order_absent _ | Model_in_use _
  | Differs_only_in_case _ | Invalid _ ->
      None

let passing_over settings refusals = function
  | Take_back | Read_file -> None
  | Change edit ->
      Models_edit.passing_over settings (List.filter_map unable refusals) edit
      |> Option.map (fun edit -> Change edit)

(* A refusal of a change is said at the steps as they are shown. *)
let as_shown (settings : Wire_models.t) { action; on; _ } refusals =
  match action with
  | Change edit when String.equal settings.revision on ->
      List.map (renumber (Models_edit.number_now settings edit)) refusals
  | Change _ | Take_back | Read_file -> refusals

let answered settings answer t =
  match t.progress with
  | Quiet | Rereading _ | Settling _ | Stopped _ -> (t, [])
  | Sending ({ action; on; says; _ } as sent) -> (
      match answer with
      | Ok (Saved { revision; undo; warnings }) ->
          let took_back =
            match action, t.undo with
            | Take_back, Some { again; _ } -> not again
            | Take_back, None | (Change _ | Read_file), _ -> false
          in
          let t =
            {
              t with
              progress = Settling { action; on; saved_as = revision };
              undo =
                (match action, undo with
                 (* It changed nothing, so the save before it is still the last. *)
                 | Read_file, _ -> t.undo
                 | Change _, Some undo when Wire_models_write.takes_nothing_back undo ->
                     t.undo
                 (* Somebody else had taken it back already. *)
                 | Take_back, Some undo when Wire_models_write.takes_nothing_back undo ->
                     None
                 | (Change _ | Take_back), _ ->
                     Option.map
                       (fun changes -> { changes; again = took_back; left = revision })
                       undo);
              said = Some { what = says; warnings };
            }
          in
          (t, [ Read ])
      | Ok (Refused refusals) -> (
          match passing_over settings refusals action with
          | Some action -> start settings action t
          | None ->
              let refusals = as_shown settings sent refusals in
              (stop action (Refused { refusals; on }) t, []))
      | Ok Revision_conflict -> ({ t with progress = Rereading sent }, [ Read ])
      | Error { reason; may_be_saved } ->
          let why =
            if may_be_saved then no_answer reason sent else Not_saved (Some reason)
          in
          (stop action why t, [ Read ]))

(* What was asked for next is made on settings nobody has read yet. *)
let read_failed t =
  match t.progress, t.waiting with
  | (Quiet | Sending _ | Stopped _), _ -> t
  | Rereading { action; _ }, _ -> stop action (Not_saved None) t
  | Settling _, [] -> { t with progress = Quiet }
  | Settling _, action :: waiting -> stop action (Not_saved None) { t with waiting }

let lost ~reason t =
  match t.progress with
  | Sending ({ action; _ } as sent) -> stop action (no_answer reason sent) t
  | Quiet | Rereading _ | Settling _ | Stopped _ -> read_failed t

(* The person sees what is there now and still takes the last save back. *)
let on_what_is_there (settings : Wire_models.t) t =
  { t with undo = Option.map (fun undo -> { undo with left = settings.revision }) t.undo }

let go_on settings t =
  match t.progress with
  | Quiet | Sending _ | Rereading _ | Settling _ -> (t, [])
  | Stopped { action; why } -> (
      match action, why with
      | (Change _ | Take_back | Read_file), Unknown { since = Not_read; _ } -> (t, [ Read ])
      (* The file can be corrected meanwhile, whatever was wrong with it. *)
      | Read_file, _ -> start settings action t
      | (Change _ | Take_back), (Refused _ | Obstacle _) -> (t, [])
      | Take_back, (Overtaken | Unknown { since = Moved_on; _ }) ->
          start settings action (on_what_is_there settings t)
      | Change _, (Overtaken | Not_saved _ | Unknown { since = As_before | Moved_on; _ })
      | Take_back, (Not_saved _ | Unknown { since = As_before; _ }) ->
          start settings action t
      | (Change _ | Take_back), File_changed ->
          start settings Read_file { t with waiting = action :: t.waiting })

let let_go settings t =
  match t.progress with
  | Stopped _ -> next settings { t with waiting = without_take_back t.waiting }
  | Quiet | Sending _ | Rereading _ | Settling _ -> (t, [])
