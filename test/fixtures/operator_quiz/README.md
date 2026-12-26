# 운영자 퀴즈 시험 자료

`grading/observation.json`은 워커, Dashboard, TUI가 함께 읽는다.
처음 커밋한 Python 출력은 한 문항에 답이 둘이면 복습에 첫 답을 표시했다.
채점과 `quiz/questions`는 마지막 답을 사용한다.
`s03-ask`의 `q1`은 `b` 다음 `a`, `s04-ask`의 `q1`은 `a` 다음 `b`다.
복습에도 각각 `a`와 `b`가 있어야 한다.
채점자가 판정을 바꿔도 답을 다시 쓰지 않는다.

`s01-ask`의 복수 선택 문항은 현재 워커가 쓰는 `multi`로 맞췄다.
로그와 `quiz/questions`가 같은 값을 쓴다.

저장소 루트에서 아래 명령으로 복수 선택 문항과 두 복습 행의 응답을 다시 만든다.
현재 워커를 호출하지 않는다. 최초 출력과 답안 로그에서 계산한다.
결과를 표준 출력으로 내보내니 파일을 바꾸기 전에 차이를 확인한다.

```sh
python3 - <<'PY' | diff -u test/fixtures/operator_quiz/grading/observation.json -
import json
from pathlib import Path
from subprocess import check_output

folder = Path("test/fixtures/operator_quiz/grading")
original = "c5f2b7d49132310fb792f3ffebfb7e5029fe1f29"
output = json.loads(check_output(["git", "show", f"{original}:{folder}/observation.json"]))
events = [json.loads(line) for line in (folder / "operator-quiz/log.jsonl").read_text().splitlines()]

pose, = (e for e in events if e["event"] == "posed" and e["item_id"] == "multi")
question, = (r["fields"]["question"] for r in output["rows"]
             if r["lane_id"] == "quiz/questions" and r["fields"]["item_id"] == pose["item_id"])
assert question["mode"] == "multiple" and pose["question"]["mode"] == "multi"
question["mode"] = pose["question"]["mode"]

for ask_id in ("s03-ask", "s04-ask"):
    pose, = (e for e in events if e["event"] == "posed" and e["ask_id"] == ask_id)
    answer, = (e for e in events if e["event"] == "answer_received" and e["ask_id"] == ask_id)
    answers = [a["response"] for a in answer["answers"] if a["question_id"] == pose["question_id"]]
    review, = (r["fields"] for r in output["rows"]
               if r["lane_id"] == "quiz/review" and r["fields"]["item_id"] == pose["item_id"])
    assert len(answers) == 2 and review["response"] == answers[0] != answers[1]
    review["response"] = answers[-1]

print(json.dumps(output, ensure_ascii=False, separators=(",", ":"), allow_nan=False))
PY
```

`test_operator_quiz_projection`은 중복 답안을 직접 만들어 채점과 복습을 확인한다.
`test_operator_quiz_golden`은 로그에서 만든 전체 행을 이 기준값과 비교한다.
