# 엑셀 첨부를 대시보드에서 고치기

글에 붙은 `.xlsx` 파일을 대시보드에서 열어 고친다. 저장하면 새 첨부가 생기고 원본은 바뀌지 않는다.

masc에는 편집기가 들어 있지 않다. [ONLYOFFICE Docs](https://github.com/ONLYOFFICE/DocumentServer)를 따로 켜고 주소를 알려 주면 엑셀 첨부에 **엑셀 편집** 단추가 생긴다. 켜지 않으면 지금처럼 보기만 된다.

## 켜기 전에

- Docker가 필요하다. 편집기 이미지는 받을 때 약 950MB이고, 메모리는 4GB 이상을 준다.
- 편집기 주소는 대시보드와 **호스트 이름이 달라야** 한다. 브라우저는 로그인 쿠키를 같은 호스트의 모든 포트로 보낸다. `masc dashboard`는 대시보드를 `127.0.0.1`로 여니 편집기는 `localhost`로 적는다. 대시보드를 `localhost`로 연다면 반대로 `127.0.0.1`로 적는다.
- 대시보드를 `https`로 연다면 편집기도 `https`여야 한다. 브라우저가 `https` 화면 안에 `http` 화면을 띄우지 않는다. 편집기 앞에 다른 호스트 이름으로 `https`를 받는 서버를 둔다. 이 구성은 아직 시험하지 않았다.

## 켜기

masc와 편집기가 같은 컴퓨터에 있고 Docker Desktop을 쓸 때의 순서다. macOS에서만 해 봤다. Linux의 Docker Engine에서는 `host.docker.internal`이 다른 주소를 가리켜서, `127.0.0.1`에서만 듣는 masc에 닿지 않는다.

masc 저장소의 맨 위 폴더에서 실행한다. 컨테이너가 이 폴더의 `assets/excel-editor`를 계속 읽으니, 켠 뒤에 폴더를 옮기거나 지우지 않는다.

masc를 8935가 아닌 포트로 켰다면 `assets/excel-editor/gate.conf`의 `host.docker.internal:8935`에서 포트만 그 번호로 바꾼다. 3단계의 주소는 그대로 둔다.

1. 둘이 같이 쓸 비밀값을 파일로 만든다. 32바이트보다 짧거나, 다른 사용자가 읽을 수 있는 파일이면 masc가 받지 않는다. 파일이 든 폴더도 masc를 켠 사용자의 것이어야 하고, 다른 사용자가 쓸 수 없어야 한다.

   ```sh
   (umask 077 && openssl rand -hex 32 > ~/.masc-office-editor-secret)
   ```

2. 편집기를 **바깥으로 나가는 길이 없는 네트워크**에 켠다. 편집기는 남이 준 파일을 여는 프로그램이다. Docker의 기본 네트워크에 두면 인터넷과 이 컴퓨터의 다른 서비스에 닿는다.

   ```sh
   docker network create --internal masc-excel-inside
   docker run --detach --name masc-excel-editor --restart unless-stopped \
     --memory 4g --network masc-excel-inside \
     --env JWT_SECRET="$(cat ~/.masc-office-editor-secret)" \
     --env PLUGINS_ENABLED=false --env ALLOW_PRIVATE_IP_ADDRESS=true \
     --volume "$PWD/assets/excel-editor/masc.html:/var/www/onlyoffice/documentserver/web-apps/apps/api/documents/masc.html:ro" \
     --volume "$PWD/assets/excel-editor/local-production-linux.json:/etc/onlyoffice/documentserver/local-production-linux.json:ro" \
     --volume "$PWD/assets/excel-editor/start.sh:/start.sh:ro" --entrypoint bash \
     onlyoffice/documentserver:10.0.0.1@sha256:ca17889f10b11141cc6441836aebdd2835cf3e1b49681b2fd6e155c94b7850b3 \
     /start.sh
   ```

   `masc.html`은 대시보드가 띄우는 받침 페이지다. `local-production-linux.json`은 masc가 서명하지 않은 주소를 편집기가 부르지 않게 한다. `start.sh`는 글꼴 목록을 먼저 만들고 편집기를 연다. 이 파일 없이 켜면 편집기가 먼저 열리고, 목록을 만든 뒤 한 번 재시작한다. 그때 열려 있던 편집은 끊긴다.

   그 앞에 중계를 하나 켠다. [`gate.conf`](../../assets/excel-editor/gate.conf)에 적힌 두 길만 잇는다. 브라우저에서 편집기로 가는 길과, 편집기에서 masc로 가는 길이다.

   ```sh
   docker create --name masc-excel-gate --restart unless-stopped --memory 64m \
     --publish 127.0.0.1:8936:8080 --add-host host.docker.internal:host-gateway \
     --read-only --tmpfs /tmp --user 101:101 --cap-drop ALL --security-opt no-new-privileges \
     --volume "$PWD/assets/excel-editor/gate.conf:/etc/gate.conf:ro" --entrypoint nginx \
     nginx@sha256:83cc137be6094da4a311e2882a048eb15d463ff06250f4c05dd611d27468bdce \
     -c /etc/gate.conf -g 'daemon off;'
   docker network connect --alias masc.internal masc-excel-inside masc-excel-gate
   docker start masc-excel-gate
   ```

   컨테이너가 켜질 때마다 글꼴 목록을 만들어서 몇 분 걸린다. `curl http://127.0.0.1:8936/healthcheck`가 `true`라고 답하면 켜진 것이다. 다음 명령은 실패해야 맞다. 성공하면 편집기에 바깥 길이 열려 있다.

   ```sh
   docker exec masc-excel-editor curl --max-time 5 https://example.com
   ```

3. masc에 두 주소와 비밀값 파일의 위치를 적는다. 첫째는 브라우저가 편집기를 여는 주소이고, 둘째는 편집기가 중계를 거쳐 masc를 부르는 주소다. masc가 요청마다 다시 읽으니 재시작하지 않아도 된다. 이 세 키를 모르는 이전 버전의 masc는 거절하니, 새 버전을 켠 뒤에 적는다.

   ```sh
   masc config set dashboard.office_editor_url=http://localhost:8936 \
     dashboard.office_editor_masc_url=http://masc.internal:8935 \
     dashboard.office_editor_secret_file="$HOME/.masc-office-editor-secret"
   ```

   대시보드를 `localhost`로 연다면 첫째 주소를 `http://127.0.0.1:8936`으로 적는다.

   편집기가 masc에 닿는지 본다. `office_editor_scope_refused`가 든 답이 와야 맞다. masc에 닿았고, 정해진 요청이 아니라서 거절됐다는 뜻이다. 아무 답이 없으면 중계가 이어지지 않은 것이다.

   ```sh
   docker exec masc-excel-editor curl --silent --max-time 5 http://masc.internal:8935/
   ```

4. 문서 변환 이미지가 없으면 `masc document-renderer-setup`을 실행한다. 저장하면 무엇이 사라지는지 비교하는 일을 이 이미지가 한다. 없어도 편집은 되지만 미리 알려 주지 못한다.

5. 열려 있던 대시보드를 새로 고친다. 새로 고치기 전에는 브라우저가 편집기를 막는다.

## 고치기

1. 엑셀 첨부에서 **엑셀 편집**을 누른다.
2. 편집기가 파일을 고치지 않고 한 번 저장해 보고, masc가 원본과 비교한다. 사라지거나 바뀌는 것이 있으면 목록이 나온다. 괜찮으면 **그래도 편집**을 누른다. 없으면 바로 열린다.
3. 칸을 고치고 **저장하고 닫기**를 누른다. 입력하던 칸은 Enter를 눌러야 들어간다.
4. 편집본이 원글에 댓글 첨부로 올라온다.

## 되지 않는 것

- `.xlsx`만 연다. 매크로가 든 `.xlsm`은 첨부로 받지 않는다.
- 저장하면 사라지는 기능이 있다. 파일마다 달라서 고치기 전에 알려 준다. 인쇄할 때 쪽마다 반복할 행, 표 머리글 안의 줄바꿈, 표에 새 행을 더할 때 수식을 채우는 기록, 도형의 입체 모서리 등이다. 지금 있는 칸의 수식과 서식은 남는다. 찾은 것은 [설계 문서](../rfc/RFC-excel-files-open-and-keep-everything.md)에 모두 적었다. 원본은 남아 있으니 되돌릴 수 있다.

## 단추가 없거나 눌리지 않을 때

| 보이는 것 | 할 일 |
| --- | --- |
| 단추가 없다 | `office_editor_url`이 비어 있다. 볼 권한만 있는 계정에도 단추가 없다 |
| 단추가 흐리다 | 마우스를 올리면 빠졌거나 틀린 설정의 이름이 나온다. `dashboard.office_editor_secret_file`로 시작하면 비밀값 파일을 읽지 못한 것이고, 뒤에 이유가 붙는다. `may be read by other users`면 파일을 `chmod 600`으로 본인만 읽게 한다. `its folder`가 나오면 파일이 든 폴더도 본인 것이고 다른 사용자가 쓸 수 없어야 한다(`chmod go-w`). `has the dashboard's host name`이면 편집기 주소가 대시보드와 호스트 이름이 같은 것이다. 3단계처럼 `localhost`와 `127.0.0.1`로 나눈다 |
| 「편집기가 응답하지 않습니다」 | 편집기가 켜져 있는지 본다. 방금 켰거나 컴퓨터를 다시 켰으면 `healthcheck`가 `true`가 될 때까지 몇 분 기다린다 |
| 「새로 고친 뒤 다시 열어 주세요」 | 대시보드를 연 뒤에 편집기 주소가 바뀌었다. 새로 고친다 |
| 「무엇이 달라지는지 확인하지 못했습니다」 | 아래에 이유가 나온다. 변환 이미지가 없으면 `masc document-renderer-setup`을 실행한다 |
| 편집기는 열리는데 파일이 안 열린다 | 편집기가 `office_editor_masc_url`로 masc에 닿지 못한다. 중계가 켜져 있는지 본다. 비밀값이 서로 달라도 그렇다 |

비밀값을 바꾸면 열려 있던 편집은 저장되지 않는다. 모두 닫은 뒤에 바꾼다.

편집한 파일의 사본은 편집기 컨테이너 안에 기본 24시간 남는다.

끌 때는 `docker rm --force --volumes masc-excel-gate masc-excel-editor`와 `docker network rm masc-excel-inside`를 실행하고 다음을 지운다.

- `<작업 폴더>/.masc/config/runtime.toml`의 `office_editor_url`, `office_editor_masc_url`, `office_editor_secret_file` 세 줄
- `~/.masc-office-editor-secret`
