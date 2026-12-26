(** The panel groups, first judges and final judge of one Patchbay deliberation. *)
type panel_group =
  { models : string list
  ; label : string
  ; system_prompt : string
  ; web_tools : bool
  ; max_output_tokens : int option
  ; timeout_s : float option
  }
[@@deriving show, eq]

type judge_spec =
  { jmodel : string
  ; jlabel : string
  ; jsystem_prompt : string
  ; jweb_tools : bool
  ; jmax_output_tokens : int option
  ; jtimeout_s : float option
  }
[@@deriving show, eq]

type preset =
  { name : string
  ; panels : panel_group list
  ; judge : judge_spec
  ; judges : judge_spec list
  ; min_answered : int
  }
[@@deriving show, eq]

(** [min_answered] 하한과 기본값. 기본 1 = "응답 패널이 1개도 없을 때만 judge skip". *)
val min_answered_floor : int

val default_min_answered : int

(** Optional max-output-token overrides must be positive when present. *)
val valid_max_output_tokens : int option -> bool

(** Optional response deadlines must be finite and positive when present. Zero,
    negative, NaN and infinity are rejected at load rather than given an
    invented meaning; "no deadline" is expressed by omitting the key. *)
val valid_timeout_s : float option -> bool

(** 모든 그룹의 모델을 평탄화 (그룹순 × 그룹내 모델순 보존). *)
val preset_models : preset -> string list

(** The answer key includes the seat label when several panelists use the
    same model order. *)
val panelist_id : label:string -> model:string -> string

(** 모든 그룹의 {!panelist_id}를 평탄화 (그룹순 × 그룹내 모델순 = fan-out 순서). *)
val preset_panelist_ids : preset -> string list

(** Duplicate answer key, if any. *)
val preset_duplicate_panelist : preset -> string option

(** A declaration ready for graph validation. *)
module Validated_preset : sig
  type t = private preset

  type invalid =
    | No_panel_models  (** 그룹 전체에 모델이 하나도 없음 *)
    | Missing_prompt  (** 패널 또는 심판 system prompt 비어있음 *)
    | Missing_judge_model  (** 심판 model id 비어있음 *)
    | Duplicate_panelist of string  (** 두 패널이 같은 정체성({!panelist_id}) *)
    | Bad_max_output_tokens of int
        (** 그룹/심판 max_output_tokens override가 양수가 아님 *)
    | Bad_timeout_s of float
        (** 그룹/심판/1차 심판 응답 데드라인이 유한 양수가 아님 *)
    | Judge_panel_prompt_missing  (** JOJ 1차 심판 system prompt 비어있음 *)
    | Duplicate_judge of string  (** 두 JOJ 1차 심판이 같은 정체성 *)
    | Min_answered_below_min of int
        (** [min_answered]가 하한 [min_answered_floor] 미만. *)
    | Min_answered_above_max of int
        (** [min_answered]가 패널 모델 총합을 초과. *)
  val of_preset : preset -> (t, invalid) result

  (** 검증된 preset을 raw [preset]으로 (read-only coercion). *)
  val preset : t -> preset

  val invalid_to_string : invalid -> string
end
