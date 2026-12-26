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

(** 패널 정체성. [label]이 비면 [model] 그대로(legacy byte-identical),
    있으면 ["label (model)"]. agent 카드명·심판 패널 태그·[panel_answer.model]에
    쓰이는 유일 식별자. provider 라우팅은 원 model로 build 시점에 따로 한다. *)
val panelist_id : label:string -> model:string -> string

(** 모든 그룹의 {!panelist_id}를 평탄화 (그룹순 × 그룹내 모델순 = fan-out 순서). *)
val preset_panelist_ids : preset -> string list

(** 두 패널이 같은 {!panelist_id}를 가지면 그 id를 반환 (없으면 [None]). 중복 정체성은
    [Async_agent.all] 결과/synthesis에서 패널 구분 불가(모호성)를 부르므로 config 로드
    시 거부한다. 한 그룹 내 동일 model·라벨 없는 두 그룹의 동일 model·동일 라벨+model을
    한 invariant로 흡수하고, 서로 다른 라벨의 동일 model은 통과한다. *)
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
  (** ["preset <name>"] 뒤에 붙는 서술어 (예: ["has no panel seat"]). 분기에 쓰지
      않는다. *)

end
