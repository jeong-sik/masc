(* 1차 심판의 출력 토큰 예산. per-judge [max_output_tokens]가 있으면 그것이,
   없으면 preset의 [judge_max_output_tokens]가 적용된다. *)
let first_judge_max_tokens ~(preset : Fusion_policy.preset) (j : Fusion_policy.judge_spec) =
  match j.jmax_output_tokens with
  | Some _ as budget -> budget
  | None -> preset.judge_max_output_tokens
;;

(* 1차 심판의 web tool 주입 여부. [judge_web_tools]는 요청의 web_tools와 패널 그룹
   설정에서 derive된 값([Fusion_policy.judge_web_tools_of])이고 [jweb_tools]는 이
   1차 심판 고유 설정이다. 합집합이 옳은 이유: 한 실행의 심판들이 같은
   [judge_web_tools]를 받아야 심판마다 도구 표면이 갈라지지 않는다. 순수 — 테스트 가능. *)
let first_judge_web_tools ~judge_web_tools (j : Fusion_policy.judge_spec) =
  judge_web_tools || j.jweb_tools
;;

(* 1차 심판의 응답 데드라인. [jmax_output_tokens]와 같은 우선순위 규칙이다:
   자기 선언이 있으면 그것, 없으면 preset의 심판 데드라인. 1차 심판들은 서로 다른
   모델일 수 있어(lens마다 다른 런타임) 속도 분포도 다르므로 per-judge 축이 있다. *)
let first_judge_timeout_s ~(preset : Fusion_policy.preset) (j : Fusion_policy.judge_spec) =
  match j.jtimeout_s with
  | Some _ as deadline -> deadline
  | None -> preset.judge_timeout_s
;;
