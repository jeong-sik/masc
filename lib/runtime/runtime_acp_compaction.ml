(* ACP v1 session/update, including session/load replay. This client has no
   compaction transcript view. Project away summary/error/metadata patches at
   the boundary: even an exact quote in a summary is not a retained input.
   A chunk can introduce an id, but cannot reopen or complete one. *)
module By_id = Map.Make (String)

type status = In_progress | Completed | Failed | Cancelled | Other of string
type event = Malformed | Status of string * status | Chunk of string

type t =
  { statuses : status By_id.t
  ; last_completed : string option
  ; malformed : int
  }

let empty = { statuses = By_id.empty; last_completed = None; malformed = 0 }

let status = function
  | "in_progress" -> In_progress
  | "completed" -> Completed
  | "failed" -> Failed
  | "cancelled" -> Cancelled
  | value -> Other value
;;

let decode ~kind (update : Yojson.Safe.t) =
  let field key =
    match update with
    | `Assoc fields ->
      (match List.filter (fun (name, _) -> String.equal key name) fields with
       | [ _, `String value ] -> Some value
       | _ -> None)
    | _ -> None
  in
  let identified make =
    match field "compactionId" with
    | None | Some "" -> Malformed
    | Some id -> make id
  in
  match kind with
  | Some "compaction_update" ->
    Some (identified (fun id ->
      match field "status" with
      | None -> Malformed
      | Some value -> Status (id, status value)))
  | Some "compaction_summary_chunk" -> Some (identified (fun id -> Chunk id))
  | Some _ | None -> None
;;

let observe state = function
  | Malformed -> { state with malformed = state.malformed + 1 }
  | Chunk id ->
    if By_id.mem id state.statuses then state
    else { state with statuses = By_id.add id In_progress state.statuses }
  | Status (id, phase) ->
    (* IDs are unique within a session. Replaying A after completed A, B
       cannot make A a new boundary or roll the window back to A. *)
    (match By_id.find_opt id state.statuses with
     | Some Completed -> state
     | Some (In_progress | Failed | Cancelled | Other _) | None ->
       let last_completed =
         match phase with
         | Completed -> Some id
         | In_progress | Failed | Cancelled | Other _ -> state.last_completed
       in
       { state with statuses = By_id.add id phase state.statuses; last_completed })
;;

let since ~unconfirmed ~previous current =
  let open Runtime_context_laws in
  let unresolved _ = function
    | In_progress | Other _ -> true
    | Completed | Failed | Cancelled -> false
  in
  if not (Option.equal String.equal previous.last_completed current.last_completed)
  then Compacted
  else if previous.malformed <> current.malformed || By_id.exists unresolved current.statuses
  then Compaction_unknown unconfirmed
  else No_compaction_observed
;;
