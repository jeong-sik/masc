open Masc_tui_core
open Masc_tui_protocol
open Wire_models_answer

type joining = {
  connection : Wire_models_write.connection;
  label : string;
  suggested : Wire_model_connections.suggestion option;
}

type put = Began | At_the_end_of of string | Nowhere
type joined = { account : string; places : places; put : put }
type way = Back | Again
type action = Change of Models_edit.t | Connect of joining | Go of way | Read_file

type sent = {
  action : action;
  changes : Wire_models_write.changes;
  on : string;
  before : Wire_models.t;
  says : Say.t;
  did : Say.t;
}

type since = Not_read | As_before | Moved_on
type doubt = No_reply | Existing_account

type why =
  | Refused of { refusals : refusal list; on : string }
  | Overtaken
  | File_changed
  | Obstacle of Models_edit.obstacle
  | Not_saved of Say.t option

type progress =
  | Quiet
  | Sending of sent
  | Rereading of sent
  | Settling of {
      action : action;
      on : string;
      before : Wire_models.t;
      saved_as : string;
      joined : joined option;
    }
  | Stopped of { action : action; why : why }
  | Unanswered of { sent : sent; since : since; doubt : doubt }

type kept = { changes : Wire_models_write.undo; left : string; did : Say.t }
type history = { back : kept list; again : kept list }

type said = { what : Say.t; warnings : Say.t list }

type t = {
  progress : progress;
  waiting : action list;
  history : history;
  said : said option;
}

type request =
  | Read
  | Write of { expected_revision : string; changes : Wire_models_write.changes }

type failure = { reason : Say.t; may_be_saved : bool }

let nothing_kept = { back = []; again = [] }
let quiet = { progress = Quiet; waiting = []; history = nothing_kept; said = None }

let ahead way t = match way with Back -> t.history.back | Again -> t.history.again

let with_ahead way kept t =
  let history =
    match way with
    | Back -> { t.history with back = kept }
    | Again -> { t.history with again = kept }
  in
  { t with history }

(* What did not happen is not taken back. *)
let without_go = function
  | Go _ :: waiting -> waiting
  | ((Change _ | Connect _ | Read_file) :: _ | []) as waiting -> waiting

let not_gone = function
  | Back ->
      Say.make ~ko:"되돌리지 않았습니다. 파일을 불러온 뒤 다시 u를 누르세요."
        ~en:"Not undone. After the file is loaded, press u again."
  | Again ->
      Say.make ~ko:"다시 적용하지 않았습니다. 파일을 불러온 뒤 다시 y를 누르세요."
        ~en:"Not redone. After the file is loaded, press y again."

let stands action progress t =
  match action, t.waiting with
  | Read_file, Go way :: waiting ->
      { t with progress; waiting; said = Some { what = not_gone way; warnings = [] } }
  | (Change _ | Connect _ | Go _ | Read_file), waiting ->
      { t with progress; waiting = without_go waiting }

(* A file that was read before an account is connected takes the account with it. *)
let stop action why t =
  match action, t.waiting with
  | Read_file, (Connect _ as connects) :: waiting ->
      stands connects (Stopped { action = connects; why }) { t with waiting }
  | (Change _ | Connect _ | Go _ | Read_file), _ ->
      stands action (Stopped { action; why }) t

(* An account that waits for the file was not sent, so it is known not to be
   connected. *)
let unanswered reason (sent : sent) t =
  match sent.action, t.waiting with
  | Read_file, Connect _ :: _ -> stop sent.action (Not_saved (Some reason)) t
  | (Change _ | Connect _ | Go _ | Read_file), _ ->
      stands sent.action (Unanswered { sent; since = Not_read; doubt = No_reply }) t

let afresh = function
  | Change edit -> Change (Models_edit.afresh edit)
  | (Connect _ | Go _ | Read_file) as action -> action

let unsaved t =
  match t.progress with
  | Sending { action; _ }
  | Rereading { action; _ }
  | Stopped { action; _ }
  | Unanswered { sent = { action; _ }; _ } ->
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
  let put =
    match changes with
    | Connect { along = _ :: _; _ } -> Began
    | Connect { along = []; account = { call = Some { order; _ }; _ } } -> At_the_end_of order
    | Connect { along = []; account = { call = None; _ } } | Edit _ | Undo _ -> Nowhere
  in
  { account; places; put }

let rec start (settings : Wire_models.t) action t =
  let on = settings.revision in
  match action, Wire_models.unread settings with
  | Read_file, None -> next settings t
  | Read_file, Some expected_revision ->
      let says =
        Say.make ~ko:"변경된 설정 파일을 불러왔습니다." ~en:"Loaded the changed settings file."
      in
      send ~expected_revision
        { action; changes = Edit []; on; before = settings; says; did = says }
        t
  | (Change _ | Go _), Some _ -> (stop action File_changed t, [])
  (* It writes over nothing, so nobody has to say that the file may be read. *)
  | Connect _, Some _ -> start settings Read_file { t with waiting = action :: t.waiting }
  | Connect ({ connection; label; _ } as joining), None ->
      let changes : Wire_models_write.changes =
        Connect { account = connection; along = along settings joining }
      in
      let says = Models_says.connected label in
      let did = Models_deed.connected label in
      send ~expected_revision:on { action; changes; on; before = settings; says; did } t
  | Go way, None -> (
      match ahead way t with
      | [] -> next settings t
      | { changes; left; did } :: _ ->
          let says =
            match way with
            | Again ->
                Say.make
                  ~ko:(Printf.sprintf "다시 적용했습니다: %s." did.ko)
                  ~en:(Printf.sprintf "Reapplied: %s." did.en)
            | Back ->
                Say.make
                  ~ko:(Printf.sprintf "되돌렸습니다: %s." did.ko)
                  ~en:(Printf.sprintf "Undone: %s." did.en)
          in
          (* When anything was saved after that the server refuses it, and a
             person decides. *)
          send ~expected_revision:left
            { action; changes = Undo changes; on = left; before = settings; says; did }
            t)
  | Change edit, None -> (
      match Models_edit.changes settings edit with
      | Error obstacle -> (stop action (Obstacle obstacle) t, [])
      | Ok [] -> next settings t
      | Ok (_ :: _ as changes) ->
          let says = Models_says.saved settings edit and did = Models_deed.of_edit settings edit in
          send ~expected_revision:on
            { action; changes = Edit changes; on; before = settings; says; did }
            t)

and next settings t =
  match t.waiting with
  | [] -> ({ t with progress = Quiet }, [])
  | action :: waiting -> start settings action { t with waiting }

(* A key that is held down asks several times over to go the same way, before the
   first answer is there. It goes one save far. *)
let after ~out action t =
  let last = match List.rev t.waiting with last :: _ -> Some last | [] -> out in
  match action, last with
  | Go way, Some (Go before) when way = before -> t
  | (Change _ | Connect _ | Go _ | Read_file), (Some _ | None) ->
      { t with waiting = t.waiting @ [ action ] }

let put_down t =
  match t.progress with
  | Stopped _ | Unanswered _ ->
      { t with progress = Quiet; waiting = without_go t.waiting }
  | Quiet | Sending _ | Rereading _ | Settling _ -> t

let resume settings t =
  match t.progress with
  | Quiet -> next settings t
  | Sending _ | Rereading _ | Settling _ | Stopped _ | Unanswered _ -> (t, [])

let ask settings action t =
  match t.progress with
  | Sending { action = out; _ }
  | Rereading { action = out; _ }
  | Settling { action = out; _ }
  | Unanswered { sent = { action = out; _ }; since = Not_read; _ } ->
      (after ~out:(Some out) action t, [])
  | Quiet | Stopped _ | Unanswered { since = As_before | Moved_on; _ } ->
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

(* What a save took from an order is known once the settings it left are read. Later
   ones hold what others did too. *)
let with_what_it_took (settings : Wire_models.t) action ~before ~saved_as t =
  let took =
    match action with
    | (Change _ | Connect _ | Go _)
      when not (String.equal settings.revision saved_as) ->
        []
    | Change edit ->
        Models_beyond.has_narrowed edit ~before settings
        @ (Models_movers.have_lost edit ~before settings
          |> Option.map (Models_movers.says Did)
          |> Option.to_list)
        @ Option.to_list (Models_movers.says_emptied (Models_movers.emptied ~before settings))
    | Connect _ | Go _ -> Models_beyond.says_narrowed ~before settings
    | Read_file -> []
  in
  let add said = { said with what = Say.concat ~sep:" " (said.what :: took) } in
  { t with said = Option.map add t.said }

(* Nobody said what takes it back, nor which settings it left. A file that was read
   changed nothing, so the save before it is still the last. *)
let found ({ action; says; _ } : sent) t =
  let history =
    match action with
    | Read_file -> t.history
    | Change _ | Connect _ | Go _ -> nothing_kept
  in
  { t with history; said = Some { what = says; warnings = [] } }

(* Where nothing is out, a file waits for the read it was asked for with, and for no
   later one. *)
let without_file t =
  let is_kept = function
    | Read_file -> false
    | Change _ | Connect _ | Go _ -> true
  in
  { t with waiting = List.filter is_kept t.waiting }

let follow_action settings = function
  | Change edit -> Change (Models_edit.follow settings edit)
  | (Connect _ | Go _ | Read_file) as action -> action

(* Only the local permission to reuse a description is retired. Never change
   the wire request, which still determines whether a lost save took effect. *)
let follow settings t =
  let update = follow_action settings in
  let sent (s : sent) = { s with action = update s.action } in
  let progress =
    match t.progress with
    | Quiet -> Quiet
    | Sending s -> Sending (sent s)
    | Rereading s -> Rereading (sent s)
    | Settling s -> Settling { s with action = update s.action }
    | Stopped s -> Stopped { s with action = update s.action }
    | Unanswered s -> Unanswered { s with sent = sent s.sent }
  in
  { t with progress; waiting = List.map update t.waiting }

let retire_listings t = follow None t

let read (settings : Wire_models.t) t =
  let t = follow (Some settings) t in
  let stays t = (t, [], None) in
  let goes_on (t, requests) = (t, requests, None) in
  let has_landed action t =
    let t, requests = next settings t in
    (t, requests, Some action)
  in
  match t.progress with
  | Quiet ->
      let t =
        match settings.file with
        | Wire_models.Unread { is_running = false; _ } -> t
        (* It goes on with what it has, and the person is asked. *)
        | Wire_models.Unread { is_running = true; _ }
        | Wire_models.Running | Wire_models.Rejected _ | Wire_models.No_model_yet ->
            without_file t
      in
      goes_on (resume settings t)
  | Sending _ | Stopped _ -> stays t
  | Settling { action; on; before; saved_as; joined = _ } ->
      if has_it settings ~on ~saved_as then
        has_landed action (with_what_it_took settings action ~before ~saved_as t)
      else stays t
  | Unanswered { sent; since = _; doubt } ->
      let looked since =
        let waiting = without_go t.waiting in
        stays { t with progress = Unanswered { sent; since; doubt }; waiting }
      in
      if String.equal settings.revision sent.on then looked As_before
      else if have_it settings sent then has_landed sent.action (found sent t)
      else looked Moved_on
  | Rereading ({ action; changes; on; _ } as sent) -> (
      match action, Wire_models.unread settings with
      | Read_file, _ | Connect _, Some _ -> goes_on (start settings action t)
      | (Change _ | Go _), Some _ -> stays (stop action File_changed t)
      | (Change _ | Connect _ | Go _), None when String.equal settings.revision on ->
          (* Sending it again would only be answered the same way. *)
          stays (stop action (Not_saved None) t)
      | (Change _ | Go _), None when have_it settings sent ->
          has_landed action (found sent t)
      (* It writes over nothing. *)
      | Connect _, None -> goes_on (start settings action t)
      | Go _, None ->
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
  | Connect _ | Go _ | Read_file -> None
  | Change edit ->
      Models_edit.passing_over settings (List.filter_map unable refusals) edit
      |> Option.map (fun edit -> Change edit)

(* A refusal of a change is said at the steps as they are shown. *)
let as_shown (settings : Wire_models.t) { action; on; _ } refusals =
  match action with
  | Change edit when String.equal settings.revision on ->
      List.map (renumber (Models_edit.number_now settings edit)) refusals
  | Change _ | Connect _ | Go _ | Read_file -> refusals

(* What can be done from the settings a save left. What was seen on the settings it was
   made on goes along to those. What somebody else had saved over by then does not, and
   is asked about once it is its turn. *)
let after_it action ~on ~left ~did undo t =
  let goes_along kept = if String.equal kept.left on then { kept with left } else kept in
  let carried way = List.map goes_along (ahead way t) in
  let turns_round =
    match undo with
    | Some changes when not (Wire_models_write.takes_nothing_back changes) ->
        Some { changes; left; did }
    | Some _ | None -> None
  in
  match action, undo, turns_round with
  (* It changed nothing, so the save before it is still the last. *)
  | Read_file, _, _ | (Change _ | Connect _), Some _, None -> t.history
  | (Change _ | Connect _), None, _ -> nothing_kept
  | (Change _ | Connect _), Some _, Some kept -> { back = kept :: carried Back; again = [] }
  | Go way, _, _ -> (
      let beyond = match carried way with [] -> [] | _ :: rest -> rest in
      (* When somebody else had done it already, or nothing turns it round, what lies on
         the other side of it cannot be reached any more. *)
      let behind other =
        match turns_round with Some kept -> kept :: carried other | None -> []
      in
      match way with
      | Back -> { back = beyond; again = behind Again }
      | Again -> { back = behind Back; again = beyond })

(* The server would only say the same again. *)
let no_further action t =
  match action with
  | Go way -> with_ahead way [] t
  | Change _ | Connect _ | Read_file -> t

let answered settings answer t =
  match t.progress with
  | Quiet | Rereading _ | Settling _ | Stopped _ | Unanswered _ -> (t, [])
  | Sending ({ action; changes; on; before; says; did } as sent) -> (
      match answer with
      | Ok (Saved { connected = Some { account; _ }; _ })
        when Option.is_some (Models_words.account_named before account) ->
          let progress = Unanswered { sent; since = Not_read; doubt = Existing_account } in
          (stands action progress t, [ Read ])
      | Ok (Saved { revision; undo; keys_left; warnings; connected }) ->
          let t =
            {
              t with
              progress =
                Settling
                  {
                    action;
                    on;
                    before;
                    saved_as = revision;
                    joined = Option.map (joined changes) connected;
                  };
              history = after_it action ~on ~left:revision ~did undo t;
              said =
                Some
                  {
                    what = says;
                    warnings =
                      List.map Models_words.key_left keys_left @ List.map Say.literal warnings;
                  };
            }
          in
          (t, [ Read ])
      | Ok (Refused refusals) -> (
          match passing_over settings refusals action with
          | Some action -> start settings action t
          | None ->
              let refusals = as_shown settings sent refusals in
              (no_further action (stop action (Refused { refusals; on }) t), []))
      | Ok Revision_conflict -> ({ t with progress = Rereading sent }, [ Read ])
      | Error { reason; may_be_saved } ->
          let t =
            if may_be_saved then unanswered reason sent t
            else stop action (Not_saved (Some reason)) t
          in
          (t, [ Read ]))

let read_in t = (after ~out:None Read_file t, [ Read ])

(* What was asked for next is made on settings nobody has read yet. *)
let read_failed t =
  match t.progress, t.waiting with
  | Quiet, _ -> without_file t
  | (Sending _ | Stopped _ | Unanswered _), _ -> t
  | Rereading { action; _ }, _ -> stop action (Not_saved None) t
  | Settling _, [] -> { t with progress = Quiet }
  | Settling _, action :: waiting -> stop action (Not_saved None) { t with waiting }

let lost ~reason t =
  match t.progress with
  | Sending sent -> unanswered reason sent t
  | Quiet | Rereading _ | Settling _ | Stopped _ | Unanswered _ -> read_failed t

(* The person sees what is there now and still goes on, with this one only. *)
let on_what_is_there (settings : Wire_models.t) way t =
  match ahead way t with
  | [] -> t
  | kept :: beyond -> with_ahead way ({ kept with left = settings.revision } :: beyond) t

let go_on settings t =
  match t.progress with
  | Quiet | Sending _ | Rereading _ | Settling _ -> (t, [])
  | Unanswered { since = Not_read; _ } -> (t, [ Read ])
  | Unanswered { sent = { action = Go way as action; _ }; since = Moved_on; _ } ->
      start settings action (on_what_is_there settings way t)
  | Unanswered
      {
        sent = { action = (Change _ | Connect _ | Go _ | Read_file) as action; _ };
        since = As_before | Moved_on;
        _;
      } ->
      start settings (afresh action) t
  | Stopped { action; why } -> (
      match action, why with
      (* The file can be corrected meanwhile, whatever was wrong with it. *)
      | Read_file, _ -> start settings action t
      | (Change _ | Connect _ | Go _), (Refused _ | Obstacle _) -> (t, [])
      | Go way, Overtaken -> start settings action (on_what_is_there settings way t)
      | (Change _ | Connect _), (Overtaken | Not_saved _) | Go _, Not_saved _ ->
          start settings (afresh action) t
      | (Change _ | Connect _ | Go _), File_changed ->
          start settings Read_file { t with waiting = afresh action :: t.waiting })

let let_go settings t = resume settings (put_down t)
