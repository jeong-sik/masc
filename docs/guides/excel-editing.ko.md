# 엑셀 첨부를 대시보드에서 고치기

글에 붙은 `.xlsx` 파일을 대시보드에서 열어 고친다. 저장하면 새 첨부가 생기고 원본은 바뀌지 않는다.

masc에는 편집기가 들어 있지 않다. [ONLYOFFICE Docs](https://github.com/ONLYOFFICE/DocumentServer)를 따로 켜고 주소를 알려 주면 엑셀 첨부에 **엑셀 편집** 단추가 생긴다. 켜지 않으면 지금처럼 보기만 된다.

## 켜기 전에

- 편집기는 컨테이너로 켠다. Mac에서는 [Apple Container](https://github.com/apple/container)를, Linux에서는 Docker Engine을 쓴다. 편집기 이미지는 받을 때 약 950MB이고, 메모리는 4GB 이상을 준다.
- 편집기는 남이 준 파일을 여는 프로그램이다. 그래서 컨테이너에 **네트워크를 주지 않는다.** 인터넷에도, 이 컴퓨터의 다른 서비스에도 닿지 않는다. masc와는 소켓 두 개로만 잇는다.
- 편집기 주소는 대시보드와 **호스트 이름이 달라야** 한다. 브라우저는 로그인 쿠키를 같은 호스트의 모든 포트로 보낸다. `masc dashboard`는 대시보드를 `127.0.0.1`로 여니 편집기는 `localhost`로 적는다. 대시보드를 `localhost`로 연다면 반대로 `127.0.0.1`로 적는다.
- 대시보드를 `https`로 연다면 편집기도 `https`여야 한다. 브라우저가 `https` 화면 안에 `http` 화면을 띄우지 않는다. 아래 순서는 `http`만 다룬다.

## 켜기

masc와 편집기가 같은 컴퓨터에 있을 때의 순서다. masc 저장소의 맨 위 폴더에서 실행한다. 컨테이너가 이 폴더의 `assets/excel-editor`를 계속 읽으니, 켠 뒤에 폴더를 옮기거나 지우지 않는다.

1. 둘이 같이 쓸 비밀값을 파일로 만들고, 소켓을 둘 폴더를 만든다. 비밀값이 32바이트보다 짧거나, 다른 사용자가 읽을 수 있는 파일이면 masc가 받지 않는다. 파일이 든 폴더도 masc를 켠 사용자의 것이어야 하고, 다른 사용자가 쓸 수 없어야 한다.

   ```sh
   (umask 077 && openssl rand -hex 32 > ~/.masc-office-editor-secret)
   mkdir -p ~/.masc-excel-editor
   ```

2. masc에 네 가지를 적고 다시 켠다. 이 키를 모르는 이전 버전의 masc는 거절하니, 새 버전을 켠 뒤에 적는다.

   ```sh
   masc config set dashboard.office_editor_url=http://localhost:8936 \
     dashboard.office_editor_masc_url=http://masc.internal:8935 \
     dashboard.office_editor_secret_file="$HOME/.masc-office-editor-secret" \
     dashboard.office_editor_socket_folder="$HOME/.masc-excel-editor"
   masc restart
   ```

   첫째는 브라우저가 편집기를 여는 주소다. masc가 이 주소에서 듣고 편집기에 이어 준다. 대시보드를 `localhost`로 연다면 `http://127.0.0.1:8936`으로 적는다. 둘째는 편집기가 컨테이너 안에서 masc를 부르는 주소라서, masc를 다른 포트로 켰어도 그대로 적는다.

3. 편집기를 켠다. Mac에서는 masc가 켜져 있어야 한다. masc가 만든 소켓을 컨테이너에 넣기 때문이다.

   Mac:

   ```sh
   container run --detach --name masc-excel-editor --network none --cpus 2 --memory 4g \
     --env JWT_SECRET="$(cat ~/.masc-office-editor-secret)" \
     --env PLUGINS_ENABLED=false --env ALLOW_PRIVATE_IP_ADDRESS=true \
     --volume "$PWD/assets/excel-editor:/masc:ro" \
     --volume "$HOME/.masc-excel-editor/masc.sock:/run/masc/masc.sock" \
     --publish-socket "$HOME/.masc-excel-editor/editor.sock:/run/masc/editor.sock" \
     --entrypoint bash \
     onlyoffice/documentserver:10.0.0.1@sha256:ca17889f10b11141cc6441836aebdd2835cf3e1b49681b2fd6e155c94b7850b3 \
     /masc/start.sh
   ```

   Linux:

   ```sh
   docker run --detach --name masc-excel-editor --restart unless-stopped --network none --memory 4g \
     --env JWT_SECRET="$(cat ~/.masc-office-editor-secret)" \
     --env PLUGINS_ENABLED=false --env ALLOW_PRIVATE_IP_ADDRESS=true \
     --volume "$PWD/assets/excel-editor:/masc:ro" \
     --volume "$HOME/.masc-excel-editor:/run/masc" \
     --entrypoint bash \
     onlyoffice/documentserver:10.0.0.1@sha256:ca17889f10b11141cc6441836aebdd2835cf3e1b49681b2fd6e155c94b7850b3 \
     /masc/start.sh
   ```

   `start.sh`는 대시보드가 띄우는 받침 페이지(`masc.html`), masc가 서명하지 않은 주소를 편집기가 부르지 않게 하는 설정(`local-production-linux.json`), 소켓 두 개를 잇는 설정([`sockets.conf`](../../assets/excel-editor/sockets.conf))을 편집기에 넣는다. 그리고 글꼴 목록을 먼저 만들고 편집기를 연다.

   컨테이너가 켜질 때마다 글꼴 목록을 만들어서 몇 분 걸린다. `curl http://127.0.0.1:8936/healthcheck`가 `true`라고 답하면 켜진 것이다.

   편집기가 masc에 닿는지 본다. `office_editor_scope_refused`가 든 답이 와야 맞다. masc에 닿았고, 정해진 요청이 아니라서 거절됐다는 뜻이다. Linux에서는 `container` 대신 `docker`로 적는다.

   ```sh
   container exec masc-excel-editor curl --silent --max-time 5 http://masc.internal:8935/
   ```

4. 문서 변환 이미지가 없으면 `masc document-renderer-setup`을 실행한다. 저장하면 무엇이 사라지는지 비교하는 일을 이 이미지가 한다. 없어도 편집은 되지만 미리 알려 주지 못한다.

5. 열려 있던 대시보드를 새로 고친다. 새로 고치기 전에는 브라우저가 편집기를 막는다.

편집기 주소의 포트를 바꾸면 masc를 다시 켠다. masc는 켜질 때 정한 포트에서 계속 듣는다. masc만 다시 켰을 때는 편집기를 그대로 둔다. Mac을 다시 켰을 때는 masc를 먼저 켜고 `container start masc-excel-editor`를 실행한다.

중계 컨테이너(`masc-excel-gate`)를 두고 켜 둔 편집기가 있으면, 2단계 전에 다음으로 지운다.

```sh
docker rm --force --volumes masc-excel-gate masc-excel-editor
docker network rm masc-excel-inside
```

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
| 단추가 흐리다 | 마우스를 올리면 빠졌거나 틀린 설정의 이름이 나온다. `dashboard.office_editor_secret_file`로 시작하면 비밀값 파일을 읽지 못한 것이고, 뒤에 이유가 붙는다. `may be read by other users`면 파일을 `chmod 600`으로 본인만 읽게 한다. `its folder`가 나오면 파일이 든 폴더도 본인 것이고 다른 사용자가 쓸 수 없어야 한다(`chmod go-w`). `has the dashboard's host name`이면 편집기 주소가 대시보드와 호스트 이름이 같은 것이다. 2단계처럼 `localhost`와 `127.0.0.1`로 나눈다 |
| 「편집기가 응답하지 않습니다」 | 편집기가 켜져 있는지 본다. masc 로그에 `the Excel editor is out of reach`가 있으면 뒤에 적힌 이유를 고치고 masc를 다시 켠다. 방금 켰거나 컴퓨터를 다시 켰으면 `healthcheck`가 `true`가 될 때까지 몇 분 기다린다 |
| 「새로 고친 뒤 다시 열어 주세요」 | 대시보드를 연 뒤에 편집기 주소가 바뀌었다. 새로 고친다 |
| 「무엇이 달라지는지 확인하지 못했습니다」 | 아래에 이유가 나온다. 변환 이미지가 없으면 `masc document-renderer-setup`을 실행한다 |
| 편집기는 열리는데 파일이 안 열린다 | 편집기가 `office_editor_masc_url`로 masc에 닿지 못한다. 켜기 3단계의 마지막 명령으로 본다. 비밀값이 서로 달라도 그렇다 |

비밀값을 바꾸면 열려 있던 편집은 저장되지 않는다. 모두 닫은 뒤에 바꾼다.

편집한 파일의 사본은 편집기 컨테이너 안에 기본 24시간 남는다.

끌 때는 Mac에서 `container delete --force masc-excel-editor`, Linux에서 `docker rm --force --volumes masc-excel-editor`를 실행하고 다음을 지운다.

- `<작업 폴더>/.masc/config/runtime.toml`의 `office_editor_url`, `office_editor_masc_url`, `office_editor_secret_file`, `office_editor_socket_folder` 네 줄
- `~/.masc-office-editor-secret`과 `~/.masc-excel-editor`
