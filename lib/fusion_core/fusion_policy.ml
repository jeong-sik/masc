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

let min_answered_floor = 1
let default_min_answered = min_answered_floor

let valid_max_output_tokens = function
  | None -> true
  | Some n -> n > 0

(* 데드라인은 양수여야 한다. 0/음수는 "즉시 만료" 또는 "무한"으로 해석이 갈리는
   값이라 로드 단계에서 거부한다 — 해석을 코드가 임의로 고르면 운영자가 의도한
   예산과 집행되는 예산이 갈라진다. NaN/infinity도 같은 이유로 거부한다
   (Float.is_finite). "제한 없음"의 표현은 키 생략([None])이다. *)
let valid_timeout_s = function
  | None -> true
  | Some s -> Float.is_finite s && s > 0.0

(* 모든 그룹의 모델을 평탄화 — 그룹순 × 그룹내 모델순 보존 (패널 fan-out 순서와 동일). *)
let preset_models (p : preset) =
  List.concat_map (fun (g : panel_group) -> g.models) p.panels

(* 적어도 하나의 패널 모델이 있는가. Provider별 cardinality 한계는 MASC의
   preset 타입을 제한하지 않는다. 실행 시 provider가 거부하면 그 typed failure를
   관측하며, 다른 provider와 heterogeneous panel 구성은 계속 실행된다. *)
let preset_has_models (p : preset) = preset_models p <> []

(* 패널 정체성. label이 비면 model 그대로(legacy byte-identity), 있으면
   "label (model)". 이 문자열이 패널의 유일 식별자다: agent 카드명(Async_agent.all
   반환 키) · 심판이 보는 패널 태그 · panel_answer.model 값. label은 model을 압축하지
   않고 포함하므로 정보 손실이 없다 — provider 라우팅은 group.models의 원 model로
   build 시점에 따로 수행된다. 포맷은 SSOT로 여기 한 곳에서만 정의한다. *)
let panelist_id ~label ~model =
  if String.equal label "" then model else Printf.sprintf "%s (%s)" label model

(* 모든 그룹의 패널 정체성을 평탄화 (그룹순 × 그룹내 모델순 = fan-out 순서). *)
let preset_panelist_ids (p : preset) =
  List.concat_map
    (fun (g : panel_group) ->
      List.map (fun model -> panelist_id ~label:g.label ~model) g.models)
    p.panels

(* 두 패널이 같은 정체성([panelist_id])을 가지면 그 id를 반환. Async_agent.all이
   카드명(=정체성)으로 결과 리스트를 만들고, 심판/synthesis가 정체성 문자열로 패널을
   지칭하므로 중복 정체성은 모호성(어느 패널인지 구분 불가)을 부른다. 이 한 invariant가
   세 경우를 모두 흡수한다: (a) 한 그룹 내 같은 model (label 동일 → 같은 id),
   (b) 라벨 없는 두 그룹의 같은 model (둘 다 id=model), (c) 같은 라벨+같은 model.
   서로 다른 라벨이면 같은 model이라도 정체성이 달라 통과(same-model-different-prompt).
   (parse-time 거부.)

   dedup은 (label, model) 튜플이 아니라 *렌더된 정체성 문자열*에 건다. 이게 옳은 이유:
   심판이 보는 namespace가 정확히 이 정체성 문자열이기 때문이다. panelist_id
   포맷("%s (%s)")은 단사(injective)가 아니라서 label=""+model="x (y)"와 label="x"+model="y"가
   같은 "x (y)"로 렌더될 수 있는데, 이 둘은 정체성 namespace에서 *실제로* 충돌한다(심판이
   동일 <panel model="x (y)"> 태그 둘을 받아 구분 불가). 따라서 같은 문자열이면 거부하는 게
   sound하다 — fail-closed. 튜플로 dedup하면 둘 다 통과시켜 그 모호성을 silent하게 흘린다(더
   나쁨). 단, 순서 이름이 " (...)"를 포함하는 경우에만 이 충돌이 닿는다. *)
let preset_duplicate_panelist (p : preset) =
  let rec find_dup seen = function
    | [] -> None
    | id :: rest -> if List.mem id seen then Some id else find_dup (id :: seen) rest
  in
  find_dup [] (preset_panelist_ids p)

(* 모든 그룹의 패널 system prompt + 심판 system prompt가 비어있지 않은가. 프롬프트는
   행동을 정의하므로 코드 default로 채우지 않고 config에서 받는다 (없으면 fail-fast). *)
let preset_prompts_present (p : preset) =
  p.panels <> []
  && List.for_all
       (fun (g : panel_group) -> String.length (String.trim g.system_prompt) > 0)
       p.panels
  && String.length (String.trim p.judge.jsystem_prompt) > 0

let preset_judge_present (p : preset) =
  List.for_all (fun spec -> String.trim spec.jmodel <> "") (p.judge :: p.judges)

(* JOJ 1차 심판들의 정체성. 정체성 포맷은 [panelist_id]를 그대로 쓴다
   (label+model → 식별 문자열, SSOT 한 곳). 입력순 보존 = meta 프롬프트 attribution 순서. *)
let preset_judge_ids (p : preset) =
  List.map
    (fun (j : judge_spec) -> panelist_id ~label:j.jlabel ~model:j.jmodel)
    p.judges

(* 두 1차 심판이 같은 정체성([judge_id])을 가지면 그 id를 반환. meta 프롬프트가 정체성
   문자열로 각 종합을 attribute하므로 중복은 모호성(어느 1차 심판인지 구분 불가)을 부른다.
   [preset_duplicate_panelist]와 동형 — fail-closed. judges=[]면 항상 None. *)
let preset_duplicate_judge (p : preset) =
  let rec find_dup seen = function
    | [] -> None
    | id :: rest -> if List.mem id seen then Some id else find_dup (id :: seen) rest
  in
  find_dup [] (preset_judge_ids p)

(* 모든 1차 심판의 system prompt(lens)가 비어있지 않은가. 1차 심판의 lens는 행동을
   정의하므로 코드 default로 채우지 않는다. judges=[]면 vacuously true. *)
let preset_judge_prompts_present (p : preset) =
  List.for_all
    (fun (j : judge_spec) -> String.length (String.trim j.jsystem_prompt) > 0)
    p.judges

(* preset 전체(패널 그룹 · 심판 · 1차 심판)의 데드라인 중 유효하지 않은 첫 값.
   세 축을 한 술어로 모으는 이유는 검증 순서가 아니라 누락 방지다: 축이 늘어날 때
   호출처가 아니라 이 함수만 고치면 되고, 어느 축을 빼먹었는지가 한 곳에서 보인다. *)
let preset_invalid_timeout (p : preset) : float option =
  List.concat
    [ List.map (fun (g : panel_group) -> g.timeout_s) p.panels
    ; List.map (fun (j : judge_spec) -> j.jtimeout_s) (p.judge :: p.judges)
    ]
  |> List.find_map (fun v -> if valid_timeout_s v then None else v)

module Validated_preset = struct
  type t = preset

  type invalid =
    | No_panel_models  (** 그룹 전체에 모델이 하나도 없음 *)
    | Missing_prompt  (** 패널 또는 심판 system prompt 비어있음 *)
    | Missing_judge_model  (** 심판 model id 비어있음 *)
    | Duplicate_panelist of string  (** 두 패널이 같은 정체성(panelist_id) *)
    | Bad_max_output_tokens of int
        (** 그룹/심판 출력 토큰 예산 override가 양수가 아님 *)
    | Bad_timeout_s of float
        (** 그룹/심판 응답 데드라인이 유한 양수가 아님 *)
    | Judge_panel_prompt_missing  (** JOJ 1차 심판 system prompt 비어있음 *)
    | Duplicate_judge of string  (** 두 JOJ 1차 심판이 같은 정체성(judge_id) *)
    | Min_answered_below_min of int
        (** [min_answered]가 하한 [min_answered_floor] 미만. *)
    | Min_answered_above_max of int
        (** [min_answered]가 패널 모델 총합을 초과. *)

  let of_preset (p : preset) : (t, invalid) result =
    if not (preset_has_models p) then Error No_panel_models
    else if not (preset_prompts_present p) then Error Missing_prompt
    else if not (preset_judge_present p) then Error Missing_judge_model
    else
      match preset_duplicate_panelist p with
      | Some id -> Error (Duplicate_panelist id)
      | None ->
        (match
           List.find_map
             (fun (g : panel_group) ->
               match g.max_output_tokens with
               | Some n when not (valid_max_output_tokens (Some n)) -> Some n
               | _ -> None)
             p.panels
         with
         | Some n -> Error (Bad_max_output_tokens n)
         | None ->
           if not (preset_judge_prompts_present p) then Error Judge_panel_prompt_missing
           else (
             match preset_duplicate_judge p with
             | Some id -> Error (Duplicate_judge id)
             | None ->
               (match
                  List.map (fun (j : judge_spec) -> j.jmax_output_tokens) (p.judge :: p.judges)
                  |> List.find_opt (fun v -> not (valid_max_output_tokens v))
                with
                | Some (Some n) -> Error (Bad_max_output_tokens n)
                | Some None | None ->
                  (match preset_invalid_timeout p with
                   | Some s -> Error (Bad_timeout_s s)
                   | None ->
                     let total = List.length (preset_models p) in
                     if p.min_answered < min_answered_floor
                     then Error (Min_answered_below_min p.min_answered)
                     else if p.min_answered > total
                     then Error (Min_answered_above_max p.min_answered)
                     else Ok p))))

  let preset (t : t) : preset = t

  (* "preset <name>" 뒤에 붙는 서술어. *)
  let invalid_to_string = function
    | No_panel_models -> "has no panel seat"
    | Missing_prompt -> "is missing a panel or judge system prompt"
    | Missing_judge_model -> "has no judge"
    | Duplicate_panelist id -> Printf.sprintf "has two panel seats named %s" id
    | Bad_max_output_tokens tokens ->
      Printf.sprintf "has an output token budget %d that is not positive" tokens
    | Bad_timeout_s seconds ->
      Printf.sprintf "has a timeout %g that is not a finite positive number" seconds
    | Judge_panel_prompt_missing -> "has a first judge without a system prompt"
    | Duplicate_judge id -> Printf.sprintf "has two first judges named %s" id
    | Min_answered_below_min value | Min_answered_above_max value ->
      Printf.sprintf "min_answered %d is outside 1 to its panel seat count" value

end
