open Masc_tui_core
open Masc_tui_protocol
open Wire_models_answer

type joining = {
  connection : Wire_models_write.connection;
  label : string;
  suggested : Wire_model_connections.suggestion option;
}

type joined = { account : string; places : places; began : bool }
type action = Change of Models_edit.t | Connect of joining | Take_back | Read_file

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
  | Settling of {
      action : action;
      on : string;
      saved_as : string;
      joined : joined option;
    }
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
  | ((Change _ | Connect _ | Read_file) :: _ | []) as waiting -> waiting

(* A file that was read before an account is connected takes the account with it. *)
let stop action why t =
  let stopped action waiting = { t with progress = Stopped { action; why }; waiting } in
  match action, t.waiting with
  | Read_file, (Connect _ as connects) :: waiting ->
      stopped connects (without_take_back waiting)
  | (Change _ | Connect _ | Take_back | Read_file), waiting ->
      stopped action (without_take_back waiting)

let afresh = function
  | Change edit -> Change (Models_edit.afresh edit)
  | (Connect _ | Take_back | Read_file) as action -> action

let unsaved t =
  match t.progress with
  | Sending { action; _ } | Rereading { action; _ } | Stopped { action; _ } ->
      action :: t.waiting
  | Quiet | Settling _ -> t.waiting

let send ~expected_revision sent t =
  ( { t with progress = Sending sent; said = None },
    [ Write { expected_revision; changes = sent.changes } ] )

(* What is changed along with the account. The settings can have moved on since
   the window was read, so they are looked at when it is sent. *)
let along settings ({ connection; suggested; _ } : joining) =
  match connection.target, suggested with
  | Of_service { service; _ }, Some model ->
      Models_edit.begun_with settings (Models_edit.plain ~service model)
  | Of_service _, None | At_address _, (Some _ | None) -> []

let joined (changes : Wire_models_write.changes) ({ account; places } : connected) =
  let began =
    match changes with
    | Connect { along = _ :: _; _ } -> true
    | Connect { along = []; _ } | Edit _ | Undo _ -> false
  in
  { account; places; began }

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
  (* It writes over nothing, so nobody has to say that the file may be read. *)
  | Connect _, Some _ -> start settings Read_file { t with waiting = action :: t.waiting }
  | Connect ({ connection; label; _ } as joining), None ->
      let changes : Wire_models_write.changes =
        Connect { account = connection; along = along settings joining }
      in
      let says = Models_says.connected label in
      send ~expected_revision:on { action; changes; on; says } t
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
  | Take_back, (Some (Change _ | Connect _ | Read_file) | None)
  | (Change _ | Connect _ | Read_file), _ ->
      { t with waiting = t.waiting @ [ action ] }

let put_down t =
  match t.progress with
  | Stopped _ -> { t with progress = Quiet; waiting = without_take_back t.waiting }
  | Quiet | Sending _ | Rereading _ | Settling _ -> t

let resume settings t =
  match t.progress with
  | Quiet -> next settings t
  | Sending _ | Rereading _ | Settling _ | Stopped _ -> (t, [])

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

(* Whether the settings say all that was asked for. That a save was taken back or an
   account connected cannot be told from them. *)
let have_it settings (sent : sent) =
  match sent.changes with
  | Edit changes -> List.for_all (Models_landed.holds settings) changes
  | Connect _ | Undo _ -> false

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
  | Quiet -> goes_on (resume settings t)
  | Sending _
  | Stopped { why = Refused _ | Overtaken | File_changed | Obstacle _ | Not_saved _; _ } ->
      stays t
  | Settling { action; on; saved_as; joined = _ } ->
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
      | Read_file, _ | Connect _, Some _ -> goes_on (start settings action t)
      | (Change _ | Take_back), Some _ -> stays (stop action File_changed t)
      | (Change _ | Connect _ | Take_back), None when String.equal settings.revision on ->
          (* Sending it again would only be answered the same way. *)
          stays (stop action (Not_saved None) t)
      | (Change _ | Take_back), None when have_it settings sent ->
          has_landed action (found sent t)
      (* It writes over nothing. *)
      | Connect _, None -> goes_on (start settings action t)
      | Take_back, None ->
          (* It writes over whatever is there now. *)
          stays (stop action Overtaken t)
      | Change edit, None when Models_edit.agreed_to_lose edit <> [] ->
          stays (stop action (Obstacle Settings_moved_on) t)
      | Change edit, None -> (
          let now = Models_edit.afresh edit in
          match Models_edit.changes settings edit with
          | Ok again when now = edit && Wire_models_write.Edit again <> changes ->
              stays (stop action Overtaken t)
          | Ok _ | Error _ -> goes_on (start settings (Change now) t)))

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
  | Differs_only_in_case _ | Already_connected _ | Login_not_finished
  | Not_on_this_computer _ | Not_a_key | Key_refused | Not_a_model_server _ | Invalid _ ->
      None

let passing_over settings refusals = function
  | Connect _ | Take_back | Read_file -> None
  | Change edit ->
      Models_edit.passing_over settings (List.filter_map unable refusals) edit
      |> Option.map (fun edit -> Change edit)

(* A refusal of a change is said at the steps as they are shown. *)
let as_shown (settings : Wire_models.t) { action; on; _ } refusals =
  match action with
  | Change edit when String.equal settings.revision on ->
      List.map (renumber (Models_edit.number_now settings edit)) refusals
  | Change _ | Connect _ | Take_back | Read_file -> refusals

let answered settings answer t =
  match t.progress with
  | Quiet | Rereading _ | Settling _ | Stopped _ -> (t, [])
  | Sending ({ action; changes; on; says } as sent) -> (
      match answer with
      | Ok (Saved { revision; undo; warnings; connected }) ->
          let took_back =
            match action, t.undo with
            | Take_back, Some { again; _ } -> not again
            | Take_back, None | (Change _ | Connect _ | Read_file), _ -> false
          in
          let t =
            {
              t with
              progress =
                Settling
                  {
                    action;
                    on;
                    saved_as = revision;
                    joined = Option.map (joined changes) connected;
                  };
              undo =
                (match action, undo with
                 (* It changed nothing, so the save before it is still the last. *)
                 | Read_file, _ -> t.undo
                 | (Change _ | Connect _), Some undo
                   when Wire_models_write.takes_nothing_back undo ->
                     t.undo
                 (* Somebody else had taken it back already. *)
                 | Take_back, Some undo when Wire_models_write.takes_nothing_back undo ->
                     None
                 | (Change _ | Connect _ | Take_back), _ ->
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
      | (Change _ | Connect _ | Take_back | Read_file), Unknown { since = Not_read; _ } ->
          (t, [ Read ])
      (* The file can be corrected meanwhile, whatever was wrong with it. *)
      | Read_file, _ -> start settings action t
      | (Change _ | Connect _ | Take_back), (Refused _ | Obstacle _) -> (t, [])
      | Take_back, (Overtaken | Unknown { since = Moved_on; _ }) ->
          start settings action (on_what_is_there settings t)
      | ( (Change _ | Connect _)
        , (Overtaken | Not_saved _ | Unknown { since = As_before | Moved_on; _ }) )
      | Take_back, (Not_saved _ | Unknown { since = As_before; _ }) ->
          start settings (afresh action) t
      | (Change _ | Connect _ | Take_back), File_changed ->
          start settings Read_file { t with waiting = afresh action :: t.waiting })

let let_go settings t = resume settings (put_down t)
