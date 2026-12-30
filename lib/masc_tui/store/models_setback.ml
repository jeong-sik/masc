open Masc_tui_core

type refused = {
  refusals : Masc_tui_protocol.Wire_models_answer.refusal list;
  on : string;
}

type not_connected =
  | Refused of refused
  | Not_saved of Say.t option
  | Unconfirmed of Models_save.doubt

type t = Change of refused | Account of not_connected

let not_connected : Models_save.why -> not_connected = function
  | Refused { refusals; on } -> Refused { refusals; on }
  | Not_saved reason -> Not_saved reason
  | Overtaken | File_changed | Obstacle _ -> Not_saved None

let newly (before : Models_save.t) (after : Models_save.t) =
  let was_sent =
    match before.progress with
    | Sending _ -> true
    | Quiet | Rereading _ | Settling _ | Stopped _ | Unanswered _ -> false
  in
  match after.progress with
  | Quiet | Sending _ | Rereading _ | Settling _ -> None
  | Unanswered { sent = { action = Connect _ as action; _ }; since = _; doubt } ->
      Some (action, Account (Unconfirmed doubt))
  | Unanswered { sent = { action = Change _ | Go _ | Read_file; _ }; _ } -> None
  | Stopped { action; why } -> (
      match action, why with
      | Connect _, _ -> Some (action, Account (not_connected why))
      | (Change _ | Go _ | Read_file), Refused { refusals; on } when was_sent ->
          Some (action, Change { refusals; on })
      | ( (Change _ | Go _ | Read_file)
        , (Refused _ | Overtaken | File_changed | Obstacle _ | Not_saved _) ) ->
          None)

let refused = function
  | Change refused | Account (Refused refused) -> Some refused
  | Account (Not_saved _ | Unconfirmed _) -> None
