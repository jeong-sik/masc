(** A Keeper's own delegation receipts, with evidence of a later
    completion notice. No request or reply content is carried forward. *)
type t = private
  | No_receipt
  | Receipt of
      { target : string
      ; operation_id : string
      ; admission : [ `New | `Existing ]
      ; notice_turn : Ids.Turn_ref.t option
      }

val of_row : Yojson.Safe.t -> t
val to_json : t -> Yojson.Safe.t option

type notices

(** A notice is confirmed by the receiving turn completing, independently
    of whether the delegated work succeeded. An interrupted turn can be
    offered the same notice again. *)
val fold_completed_notices :
  outcome:Keeper_turn_log.outcome ->
  stimuli:Keeper_turn_log.stimulus list ->
  init:'a -> f:('a -> keeper:string -> operation:string -> 'a) -> 'a

(** One reverse read of this conversation's turn log for all visible
    launches. No read without a unique new admission. Evidence needs both
    the actual source turn and a later completed turn carrying this peer
    and operation. A missing notice does not mean the peer is still busy.
    The scan ends when all launches are accounted for, at a reset that
    drops history, or at the beginning of the log. An old chat can still
    span many autonomous turns. *)
val read_notices :
  config:Workspace.config ->
  conversation:Keeper_session_record.conversation ->
  keeper_name:string ->
  (Ids.Turn_ref.t * t) list -> notices

(** The first completed turn that took the notice. The peer may have
    replied, failed or given no answer. Receipt proves none of those alone. *)
val with_notice : notices -> turn:Ids.Turn_ref.t -> t -> t
