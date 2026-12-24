# 출력이 소스와 다르게 보일 때

## diff 의 두 줄이 똑같아 보인다

도구 출력이 비밀처럼 보이는 값(예: `Authorization` 헤더의 `Bearer` 토큰)을 `[REDACTED]` 로 바꾸고 그 줄의 나머지를 지운다. diff 의 `-`/`+` 줄이 똑같아 보이면 소스가 아니라 출력을 의심한다. 글자 사이에 구분자를 넣어 다시 읽으면(`sed 's/[A-Za-z]/&·/g'`) 차이가 보이고, 내려받은 파일의 `git hash-object` 값을 API 의 파일 sha 와 맞춰 보면 받은 바이트가 맞는지 확인된다(#59582 의 `wire_observer.ml`). `sed 's/./&·/g'` 는 로캐일이 UTF-8 이 아니면(로캐일이 C 이거나, 설치되지 않은 UTF-8 로캐일 이름을 주어도) 한글을 바이트 단위로 쪼개 UTF-8 이 아닌 바이트를 내고 rc 는 0 이다. `[A-Za-z]` 쪽은 로캐일에 상관없이 ASCII 글자 사이에만 구분자를 넣는다. 그래서 `[A-Za-z]` 로 차이가 안 보이면 글자가 아닌 글자(공백·줄바꿈·제어 글자)나 ASCII 밖 글자가 다른 것이니 `LC_ALL=C.UTF-8 sed 's/./&·/g'` 나 바이트 대조(`git hash-object`·`cmp`)로 넘어간다. 실제 비밀일 수 있는 값이면 구분자를 넣어 다시 읽지도, 그 값을 대화 기록에 옮겨 적지도 않고 `git hash-object` 대조만 쓴다.

## `type-check` 가 main 때문에 빨갛다

main 의 빌드가 깨져 있으면 그 수리 PR 이 아닌 PR 의 `type-check` 는 깨진 main 과 묶인 머지 커밋에서 같은 좌표로 빨갛다. 실패 좌표가 main 빌드 실패 좌표와 같으면 그 PR 의 결함이 아니다. 그 run 이 어느 머지 커밋을 검사했는지는 `type-check` job 로그의 `HEAD is now at … into <base>` 줄(`gh run view --job <type-check job id> --log --repo jeong-sik/masc`)로만 읽는다. run 의 `headSha` 는 PR head 이고, `refs/pull/<N>/merge` 의 현재 값은 그 run 이 묶인 커밋보다 앞설 수 있다. 재실행은 옛 머지 커밋에 고정되고, 새 이벤트로 생긴 run 도 그 순간의 merge ref 가 아니라 그 전 세대 머지 커밋을 받은 일이 두 번 있으니(#59573), 머지 커밋이 새로 묶였다고 적기 전에 그 줄을 읽는다. 그 run 에 재시도가 있으면 옛 attempt 의 job id 로 읽어도 가장 최근 attempt 의 로그가 나온다(#59573 run 49387105318: job 152001150523 은 attempt 1 인데 20:52:56Z attempt 2 줄이 나왔다). 지금 attempt 의 job id 는 `gh run view <run id> --repo jeong-sik/masc --json attempt,jobs` 로 읽고, 옛 attempt 를 읽어야 하면 run id 와 함께 `--attempt <N>` 을 준다(`gh run view <run id> --attempt <N> --job <job id> --log --repo jeong-sik/masc`, attempt 1 은 20:38:24Z 줄).
