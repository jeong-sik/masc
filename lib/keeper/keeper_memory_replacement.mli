(** What the ordinary journal can corroborate about one tool receipt.
    Neither form of a journal row carries the tool execution ID. *)

type evidence = Direct | Compacted
type relation = Revision | Merge
type move =
  { seq : int
  ; target : string
  ; relation : relation
  }

type history =
  | Unavailable
  | Conflict
  | Linked of
      { evidence : evidence
      ; beginning : Keeper_memory_formation.beginning
      ; matched_seq : int
      ; through_seq : int
      ; through_revision : int
      ; moves : move list
      ; removed_at : int option
      }

val read
  :  keepers_dir:string
  -> keeper_id:string
  -> turn_ref:Ids.Turn_ref.t
  -> turn_log:Keeper_turn_log.Log_id.t option
  -> Keeper_memory_write_receipt.replacement
  -> history
(** Read one continuous history up to the observed snapshot. Missing
    evidence leaves the independent tool receipt intact. *)
