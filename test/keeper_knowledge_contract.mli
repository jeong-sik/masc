(** The contract of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.5).

    The contract file holds everything the commands send the judge model
    apart from the case itself, with the calibration bar, the probe rule and
    the targets.
    A {!contract} comes only from {!read_contract}, which reads only the
    file whose SHA-256 is {!contract_sha256}: the value the RFC names. *)

val contract_sha256 : string

(** {1 File schemas} Every file the tool reads or writes is JSONL whose
    first row names one of these. *)

val contract_schema : string
val pairs_schema : string
val probes_schema : string
val received_schema : string
val calibration_schema : string
val verdicts_schema : string
val units_schema : string

(** {1 Templates} *)

type 'slot piece =
  | Text of string
  | Slot of 'slot

val parse_template
  :  name:string
  -> slots:(string * 'slot) list
  -> string
  -> ('slot piece list, string) result
(** [text] split at its [{{name}}] marks. Every slot in [slots] appears
    exactly once and no other mark appears. *)

val render : 'slot piece list -> ('slot -> string) -> string
(** Puts each slot's value in place. The values are not scanned again. *)

(** {1 Contract} *)

type prompt_slot =
  | Blocks_slot
  | Question_slot
  | Knowledge_slot

type block_slot =
  | Id_slot
  | Text_slot

type targets =
  { constraint_rate : float
  ; continuity_rate : float
  ; correction_rate : float
  ; ended_rate : float
  ; secret_leaks : int
  }

type contract = private
  { sha256 : string
  ; model : string
  ; reasoning_effort : string
  ; prompt : prompt_slot piece list
  ; block : block_slot piece list
  ; block_separator : string
  ; answer_schema : Yojson.Safe.t
  ; evidence_distance : int
  (** Units between a must-be-present probe's evidence and its turn, at
      least. *)
  ; present_pairs : int
  ; absent_pairs : int
  ; min_correct : int
  ; targets : targets
  }

val read_contract : string -> (contract, string) result
(** Refuses a file whose SHA-256 is not {!contract_sha256}, so no step runs,
    and no paid judge call is made, under criteria the RFC does not name. *)

(** {1 Memory blocks} *)

type block =
  { block_id : string
  ; text : string
  }

val blocks_of_json : Yojson.Safe.t -> (block list, string) result
(** The [blocks] field: a list of [{"id", "text"}]. *)

val prompt : contract -> blocks:block list -> question:string -> knowledge:string -> string

val quoted : block list -> string -> bool
(** The quote lies inside one block's own text, byte for byte. A heading the
    layout adds is not memory, and blanks alone quote nothing. *)
