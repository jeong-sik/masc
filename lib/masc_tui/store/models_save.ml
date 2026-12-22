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

type why =
  | Refused of refusal list
  | Overtaken
  | File_changed
  | Obstacle of Models_edit.obstacle
  | Not_saved of Say.t option
  | Unknown of Say.t

type sent = {
  action : action;
  changes : Wire_models_write.changes;
  on : string;
  says : Say.t;
}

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
let stop action why t = { t with progress = Stopped { action; why } }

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
  match action, settings.changed_revision with
  | Read_file, None -> next settings t
  | Read_file, Some expected_revision ->
      let says =
        Say.make ~ko:"바뀐 설정 파일을 읽었습니다." ~en:"Read the changed settings file."
      in
      send ~expected_revision { action; changes = Edit []; on; says } t
  | (Change _ | Connect _ | Take_back), Some _ -> (stop action File_changed t, [])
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

let ask settings action t =
  match t.progress with
  | Sending _ | Rereading _ | Settling _ ->
      ({ t with waiting = t.waiting @ [ action ] }, [])
  | Quiet | Stopped _ -> start settings action { t with waiting = [] }

(* The settings a save was made on can still arrive after it: a read that was
   already out answers first. *)
let has_it (settings : Wire_models.t) ~on ~saved_as =
  String.equal settings.revision saved_as || not (String.equal settings.revision on)

let read (settings : Wire_models.t) t =
  match t.progress with
  | Quiet | Sending _ | Stopped _ -> (t, [])
  | Settling { on; saved_as; _ } ->
      if has_it settings ~on ~saved_as then next settings t else (t, [])
  | Rereading { action; changes; on; _ } -> (
      match action, settings.changed_revision with
      | Read_file, _ -> start settings action t
      | (Change _ | Connect _ | Take_back), Some _ -> (stop action File_changed t, [])
      | (Change _ | Connect _ | Take_back), None when String.equal settings.revision on ->
          (* Sending it again would only be answered the same way. *)
          (stop action (Not_saved None) t, [])
      | Connect _, None ->
          (* It writes over nothing. *)
          start settings action t
      | Take_back, None ->
          (* It writes over whatever is there now. *)
          (stop action Overtaken t, [])
      | Change edit, None -> (
          match Models_edit.changes settings edit with
          | Ok again when Wire_models_write.Edit again <> changes ->
              (stop action Overtaken t, [])
          | Ok _ | Error _ -> start settings action t))

(* The model a refusal says cannot do the work of a job, whatever is set. *)
let unable = function
  | Answer_form_unstated { service; model; _ }
  | Service_does_no_jobs { service; model; _ }
  | Cannot_judge { service; model; _ } ->
      Some (service, model)
  | Unknown_service _ | Unknown_window _ | Effort_not_taken _ | Window_too_small _
  | Request_refused _ | Nobody_answers _ | Count_missing _ | Deadline_missing _
  | Limit_missing _ | Reads_no_images _ | Makes_no_images _ | Accounts_undecided _ | Order_in_use _
  | Order_exists _ | Order_absent _ | Model_in_use _ | Already_connected _
  | Login_not_finished | Not_on_this_computer _ | Not_a_key | Key_refused
  | Not_a_model_server _ | Invalid _ ->
      None

let passing_over settings refusals = function
  | Connect _ | Take_back | Read_file -> None
  | Change edit ->
      Models_edit.passing_over settings (List.filter_map unable refusals) edit
      |> Option.map (fun edit -> Change edit)

let answered settings answer t =
  match t.progress with
  | Quiet | Rereading _ | Settling _ | Stopped _ -> (t, [])
  | Sending { action; changes; on; says } as sending -> (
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
                Option.map
                  (fun changes -> { changes; again = took_back; left = revision })
                  undo;
              said = Some { what = says; warnings };
            }
          in
          let t, requests = read settings t in
          (t, Read :: requests)
      | Ok (Refused refusals) -> (
          match passing_over settings refusals action with
          | Some action -> start settings action t
          | None -> (stop action (Refused refusals) t, []))
      | Ok Revision_conflict -> (
          match sending with
          | Sending sent -> ({ t with progress = Rereading sent }, [ Read ])
          | Quiet | Rereading _ | Settling _ | Stopped _ -> (t, []))
      | Error { reason; may_be_saved } ->
          let why = if may_be_saved then Unknown reason else Not_saved (Some reason) in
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
  | Sending { action; _ } -> stop action (Unknown reason) t
  | Quiet | Rereading _ | Settling _ | Stopped _ -> read_failed t

(* The person sees what is there now and still takes the last save back. *)
let on_what_is_there (settings : Wire_models.t) t =
  { t with undo = Option.map (fun undo -> { undo with left = settings.revision }) t.undo }

let go_on settings t =
  match t.progress with
  | Quiet | Sending _ | Rereading _ | Settling _ -> (t, [])
  | Stopped { action; why } -> (
      match action, why with
      (* The file can be corrected meanwhile, whatever was wrong with it. *)
      | Read_file, _ -> start settings action t
      | (Change _ | Connect _ | Take_back), (Refused _ | Obstacle _) -> (t, [])
      | Take_back, (Overtaken | Unknown _) ->
          start settings action (on_what_is_there settings t)
      | (Change _ | Connect _), (Overtaken | Not_saved _ | Unknown _)
      | Take_back, Not_saved _ ->
          start settings action t
      | (Change _ | Connect _ | Take_back), File_changed ->
          start settings Read_file { t with waiting = action :: t.waiting })

let let_go t =
  match t.progress with
  | Stopped _ -> { t with progress = Quiet; waiting = [] }
  | Quiet | Sending _ | Rereading _ | Settling _ -> t
