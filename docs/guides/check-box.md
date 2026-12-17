# 검사 상자 준비하기

그룹 검사(`[check.<이름>]`)는 정의의 `runner` 가 이름 붙인 SSH 상자에서 돈다.
이 글은 Node 와 브라우저가 필요한 검사를 돌릴 상자를 준비하는 순서다.
2026-12-17 에 이 순서로 만든 상자에서 페이지 한 장을 렌더했다.
상자를 되돌린 뒤에는 앞 실행이 남긴 파일과 프로세스가 다음 실행에 보이지 않았다.
잰 값은 [7절](#7-잰-것)에 있다.
설계는 [RFC](../rfc/RFC-a-production-template-brings-qualified-desks-and-typed-checks.md) §4 D3·D4 다.

## 1. 검사 한 번이 상자에서 하는 일

masc 는 검사 한 번에 상자로 요청 다섯 개를 보낸다(`lib/keeper/keeper_check_box_run.ml`).

| 순서 | 요청 | 도는 폴더 |
| --- | --- | --- |
| 1 | 실행 폴더 `<remote_root>/.masc-checks/<run_id>` 를 만든다 | endpoint root |
| 2 | 하네스 묶음을 `harness.tar` 로 쓴다 | 실행 폴더 |
| 3 | Keeper 가 고른 파일을 묶어 `deliverable.tar` 로 쓴다 | 실행 폴더 |
| 4 | 정의의 `argv` 를 돌린다 | 실행 폴더 |
| 5 | 실행 폴더를 지운다 | endpoint root |

다섯 요청 모두 shim 의 Effect 상자 안에서 검사 계정으로 돈다.
그래서 4번 명령이 할 수 있는 일은 이렇다.

- 쓸 수 있는 곳은 실행 폴더, `/tmp`, endpoint 의 `write_roots` 뿐이다.
- `HOME` 은 실행 폴더다. `TMPDIR` 은 그 아래 `.tmp` 다.
- 계정의 홈 폴더, `/var/tmp`, endpoint root 에는 쓰지 못한다.
- 읽기 루트(`/usr`, `/bin`, `/sbin`, `/lib`, `/lib64`, `/etc`, `/opt`, `/proc`, `/sys`)는 읽고 실행한다.
- 네트워크는 막지 않는다.
- 판정은 표준 출력의 마지막 줄이다. 종료 코드는 기록에만 남고 판정을 바꾸지 않는다.

Effect 상자의 규칙 전체는 [SSH endpoint 운영서](../operations/ssh-endpoints-runbook.md)의 「Tools and environment the host declares」에 있다.

## 2. 상자에 둘 것

- Landlock 이 켜진 Linux 커널. 없으면 shim 이 모든 검사 요청을 `effect_box_unsupported` 로 거절한다.
- sshd. 키로만 로그인하게 둔다.
- `masc-exec-shim`. masc 서버와 같은 릴리스의 `masc-exec-shim-linux-<arch>` 를 쓴다. 3절의 bootstrap 이 깐다.
- `sh`, `tar`, `xz`. 압축한 하네스 묶음은 `tar -xf` 가 `xz` 를 불러 푼다.
- Node. `/usr/bin` 처럼 읽기 루트 아래에 둔다.
- Chromium 이 쓰는 시스템 라이브러리.

시스템 라이브러리는 하네스와 같은 Playwright 버전으로 root 에서 한 번 깐다.

```sh
mkdir /root/pwdeps && cd /root/pwdeps
npm init -y
npm install --save-exact playwright-core@1.66.0
npx playwright-core install-deps chromium-headless-shell
cd / && rm -rf /root/pwdeps
```

`install-deps` 는 apt 로 패키지를 깐다. 깔기 전에 `--dry-run` 을 붙이면 빠진 패키지만 보여 준다.

## 3. 계정, 키, runtime.toml

검사 계정은 검사만 쓴다. Keeper 가 쓰는 계정을 검사 상자로 쓰지 않는다.
상자는 Keeper 상자와 다른 기계에 둔다.
masc 는 두 계정이 같은지를 `host`(대소문자 무시), `port`, `user` 세 값으로 견준다.
같은 기계를 다른 이름이나 IP 로 적으면 같은 계정인지 잡지 못한다.
VM 이 따로 도는 상자라면 그 VM 안에 Keeper 계정이 없으면 된다.

1. 상자에 계정과 endpoint root 를 만든다.

   ```sh
   useradd -m -s /bin/bash -p '*' masc-check
   install -d -o masc-check -g masc-check -m 0700 /srv/masc-check
   ```

   `-p '*'` 는 비밀번호로는 들어올 수 없고 잠기지도 않은 계정을 만든다.
   잰 상자의 sshd 는 `UsePAM no` 였고, 잠긴 계정은 키가 맞아도 거절했다.
   6절의 되돌림이 이 성질을 쓴다.

2. masc 호스트에서 키를 만든다. 공개 키는 상자 계정의 `authorized_keys` 에 넣는다.

   ```sh
   ssh-keygen -t ed25519 -N '' -f <base>/.masc/ssh/checker.key
   ```

3. runtime.toml 에 endpoint 를 적는다. masc 는 키를 `<base>/.masc/ssh/<endpoint 이름>.key` 에서 읽는다.

   ```toml
   [exec.ssh.endpoints.checker]
   host = "checker.example"
   user = "masc-check"
   port = 22
   remote_root = "/srv/masc-check"
   connect_timeout_sec = 10
   max_concurrent_sessions = 2
   env_allowlist = []
   private_home = true
   ```

   - `private_home = true` 가 없으면 검사가 `Runner_open_to_keepers` 로 거절된다.
   - 같은 계정이 Keeper 의 endpoint 로도 적혀 있으면 `Runner_shared_with_keeper` 로 거절된다.
   - `remote_root` 는 `/tmp` 밖에 둔다. Effect 상자는 모든 요청에 `/tmp` 를 열어 준다.

4. bootstrap 으로 호스트 키를 고정하고 shim 을 깐다.

   ```sh
   masc-exec-ssh-bootstrap --base-path <base> --endpoint checker \
     --shim <masc-exec-shim-linux-arm64 파일>
   ```

   - 상자의 호스트 키 지문을 보여 준다. 다른 길로 확인한 뒤 그대로 다시 친다.
     지문은 `<base>/.masc/ssh/known_hosts.d/checker` 에 고정된다.
   - shim 과 설정 파일을 깔려면 이 단계 동안만 계정에 `sudo` 가 필요하다.
   - 끝나면 `sudo` 를 거둔다. 검사는 Keeper 가 만든 코드를 상자에서 돌린다.
     `sudo -l -U masc-check` 가 아무 권한도 보여 주지 않아야 한다.
   - shim 이 서버와 다른 릴리스면 로그에 `remote_shim_outdated` 가 남는다.

5. 확인한다. `masc-exec-shim --probe` 의 `capabilities` 에 `effect_box` 가 있어야 한다.

## 4. 하네스 묶음

묶음에는 프로젝트가 쓰는 Playwright, 그 버전의 브라우저, 검사 스크립트가 들어간다.
상자와 CPU 아키텍처가 같은 Linux 에서, 네트워크가 되는 곳에서 만든다.

```sh
mkdir harness && cd harness
npm init -y
npm install --save-exact playwright-core@1.66.0
PLAYWRIGHT_BROWSERS_PATH="$PWD/browsers" \
  npx playwright-core install chromium-headless-shell
cp ../check.mjs .
cd ..
tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner \
  -cf harness.tar harness
xz -T0 -3 harness.tar
sha=$(shasum -a 256 harness.tar.xz | cut -d' ' -f1)
cp harness.tar.xz "<base>/.masc/config/check-harnesses/$sha.tar"
```

- 묶음은 256 MiB 보다 작아야 한다. shim 은 요청 하나를 256 MiB 까지만 받는다.
  넘으면 2번 요청이 `frame length … is out of bounds` 로 실패하고, 검사는 판정 없이 끝난다.
- 브라우저를 실으면 이 한도를 넘는다. 잰 묶음은 압축 전 320,624,640 바이트였다.
  `xz -3` 으로 96,994,468 바이트가 됐다.
- 상자의 GNU tar 는 압축을 알아보고 푼다. 파일 이름은 masc 가 `harness.tar` 로 정한다.
- masc 는 묶음 크기를 미리 보지 않는다. 너무 크면 실행마다 2번 요청에서 실패하니 두기 전에 크기를 본다.
- 묶음은 운영자 설정 폴더의 `<base>/.masc/config/check-harnesses/<sha256>.tar` 에 둔다.
  `<sha256>` 은 그 파일 바이트의 SHA-256 이고, 그룹 정의의 `harness_sha256` 에 적는다.
  masc 는 검사를 시작할 때 바이트를 다시 재고, 이름과 다르면 시작하지 않는다.
- GraphQL `uploadCheckHarness` 는 약 15 MiB 까지만 받는다. 브라우저를 실은 묶음은 파일로 직접 둔다.
- 브라우저를 상자에 고정하고 묶음에는 Playwright 와 스크립트만 싣는 길도 있다(RFC D4).
  그때는 상자의 브라우저 리비전과 묶음의 Playwright 버전을 같이 바꾼다. 이 길은 재지 않았다.

잰 검사 스크립트 `check.mjs` 다. 단계는 `render`(페이지 오류 없음)와 `title`(`<title>`·`<h1>` 있음) 둘이다.

<details>
<summary>check.mjs</summary>

```js
import { createHash } from 'node:crypto';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { chromium } from 'playwright-core';

const folder = path.resolve(process.argv[2] ?? 'work');
const page_path = path.join(folder, process.argv[3] ?? 'index.html');
const failed = [];

console.log(`node ${process.version}`);
let browser;
try {
  browser = await chromium.launch({ args: ['--disable-dev-shm-usage'] });
} catch (error) {
  // 브라우저가 뜨지 않는 것은 상자 탓이다. 판정 줄을 쓰지 않는다.
  console.log(`browser did not start: ${error?.message ?? error}`);
  process.exit(3);
}
console.log(`browser ${browser.version()}`);
try {
  const page = await browser.newPage({ viewport: { width: 1280, height: 800 } });
  const errors = [];
  page.on('pageerror', (error) => errors.push(String(error)));
  page.on('console', (message) => {
    if (message.type() === 'error') errors.push(message.text());
  });
  await page.goto(pathToFileURL(page_path).href, { waitUntil: 'load' });
  const shot = await page.screenshot({ fullPage: true });
  const digest = createHash('sha256').update(shot).digest('hex');
  console.log(`render png ${shot.length} bytes sha256 ${digest} errors ${errors.length}`);
  for (const error of errors) console.log(`page error: ${error}`);
  if (errors.length > 0) failed.push('render');
  const title = (await page.title()).trim();
  const heading = ((await page.locator('h1').first().textContent({ timeout: 1000 }).catch(() => '')) ?? '').trim();
  console.log(`title ${JSON.stringify(title)} h1 ${JSON.stringify(heading)}`);
  if (title === '' || heading === '') failed.push('title');
} finally {
  await browser.close();
}
console.log(JSON.stringify(failed.length === 0 ? { result: 'passed' } : { result: 'failed', steps: failed }));
```

</details>

Playwright 1.66 은 Chromium 에 `--disable-dev-shm-usage` 와 `--no-sandbox` 를 기본으로 넘긴다.
Effect 상자가 `/dev/shm` 을 열지 않으므로 스크립트에도 적어 두었다.

## 5. 그룹의 검사 정의

```toml
[check.page]
runner = "checker"
harness_sha256 = "<4절의 sha256>"
timeout_sec = 600
argv = ["sh", "-c", "tar -xf harness.tar && mkdir work && tar -xf deliverable.tar -C work && PLAYWRIGHT_BROWSERS_PATH=\"$PWD/harness/browsers\" node harness/check.mjs work site/index.html"]
steps = ["render", "title"]
```

- 판정 줄은 `{"result":"passed"}`, `{"result":"failed","steps":[…]}`, `{"result":"stopped","reason":"…"}` 셋 중 하나다.
- 실패한 단계는 `steps` 에 있는 이름이어야 한다. 아니면 판정이 아니고 `check_invalid` 만 울린다.
- 상자 탓으로 판정을 못 내면 판정 줄을 쓰지 않는다. masc 는 그 실행을 「판정 없음」으로 적는다.
- `concept-page-workshop`·`op-ed-desk` 템플릿의 검사는 `argv` 와 `steps` 만 싣는다.
  그 단계를 보는 하네스는 운영자가 만들고, `runner`·`harness_sha256` 도 운영자가 채운다.

## 6. 실행 사이에 상자 되돌리기

masc 는 실행 폴더만 지운다. 잰 상자에서 다음 실행까지 남은 것은 둘이었다.

- 명령이 `/tmp` 에 쓴 파일
- 명령이 `setsid` 로 프로세스 그룹에서 떼어 낸 프로세스

검사 계정을 버리고 다시 만들어 되돌린다. 아래 스크립트를 상자의 `/usr/local/sbin/masc-check-reset` 에 두고 root 로 돌린다.

```sh
#!/bin/sh
set -eu
user=masc-check
id=6001
root=/srv/masc-check

# 먼저 잠근다. sshd 는 잠긴 계정을 거절하므로 되돌리는 동안 새 실행이 시작되지 않는다.
usermod -L "$user" 2>/dev/null || true
pkill -KILL -u "$user" 2>/dev/null || true
i=0
while pgrep -u "$user" >/dev/null 2>&1; do
  i=$((i + 1)); [ "$i" -le 50 ] || { echo "processes of $user did not stop" >&2; exit 1; }
  sleep 0.1
done
for place in /tmp /var/tmp /dev/shm; do
  find "$place" -xdev -mindepth 1 -user "$user" -prune -exec rm -rf -- {} + 2>/dev/null || true
done
userdel -r "$user" 2>/dev/null || true
rm -rf -- "$root"
groupadd -g "$id" "$user" 2>/dev/null || true
useradd -m -u "$id" -g "$id" -s /bin/bash -p '*' "$user"
chmod 0700 "/home/$user"
install -d -o "$user" -g "$user" -m 0700 "$root"
left=$(find /tmp /var/tmp /dev/shm -xdev -user "$user" 2>/dev/null | head -5)
[ -z "$left" ] || { echo "left after reset: $left" >&2; exit 1; }
[ "$(ls -A "/home/$user")" = "$(ls -A /etc/skel)" ] || { echo "home is not the skeleton" >&2; exit 1; }
echo "reset $user: no process, no file outside a fresh home"
```

- 계정을 먼저 잠근다. 되돌리는 동안 들어온 실행은 연결에서 거절된다.
  masc 는 그 실행을 상자 실패로 적고, 시작한 Keeper 에게 판정이 없는 까닭을 알린다.
- 돌고 있던 실행은 shim 과 함께 멈추고 판정 없이 끝난다.
- 파일은 프로세스가 다 멈춘 뒤에 지운다. 그래서 지워지는 폴더 위에서 판정이 나오지 않는다.
- 계정 id 와 `authorized_keys` 위치(`/home` 밖)를 그대로 두면 masc 쪽은 바꿀 것이 없다.
- `write_roots` 를 선언했다면 그 폴더도 지울 곳에 더한다.
- Keeper 가 쓰는 계정에 이 스크립트를 돌리지 않는다. 계정이 가진 파일을 모두 지운다.

masc 는 실행이 끝난 것을 상자에 알리지 않는다.
`.masc-checks` 가 있고 그 안이 비었으면 「실행이 있었고 지금 도는 실행은 없다」는 뜻이다.
상자의 타이머가 이 조건을 보고 되돌린다. 이 타이머는 재지 않았다.

```sh
d=/srv/masc-check/.masc-checks
if [ -d "$d" ] && [ -z "$(ls -A "$d")" ]; then /usr/local/sbin/masc-check-reset; fi
```

실행마다 스냅숏에서 VM 을 되살리는 길도 있다. 이 길은 재지 않았다.

## 7. 잰 것

2026-12-17 에 잰 상자와 결과다.

- 상자: Apple `container` 로 띄운 VM 하나. Ubuntu 24.04.5, 커널 6.18.35, aarch64, CPU 2, 메모리 4 GiB.
  masc 호스트와 같은 Mac 에 있고, 그 VM 안에는 Keeper 계정이 없다.
- shim: 릴리스 0.83.66(프로토콜 3.0.0). `--probe` 의 `capabilities` 에 `effect_box` 가 있었다.
- 하네스: Node v22.23.3, playwright-core 1.66.0, Chrome Headless Shell 160.0.8195.19(linux-arm64).
- 시스템 라이브러리: `install-deps` 가 새 패키지 81개를 깔았다. 65초 걸렸다.
- 요청: masc 0.83.67 이 보내는 순서와 프레임을 그대로 만든 스크립트로 보냈다.
  v3, Effect, `GIT_TERMINAL_PROMPT=0`, 수락 프레임을 썼다.
  검사 시작 도구는 Keeper 턴에서만 불려서 이렇게 쟀다.

| 실행 | 결과 |
| --- | --- |
| 압축하지 않은 묶음(320,624,640 바이트) | 2번 요청이 `frame length 320624967 bytes is out of bounds` 로 거절됐다 |
| `xz -3` 묶음(96,994,468 바이트), 정상 페이지 | `{"result":"passed"}`. 올리기 12.6초, 풀기 12.7초, 렌더 1.9초, 다섯 요청 합계 30.5초 |
| 같은 묶음, 스크립트 오류가 있고 제목이 없는 페이지 | `{"result":"failed","steps":["render","title"]}` |
| 같은 묶음, 스크린샷 받기 | 900×260 PNG 에 한글과 영어가 그려졌다 |
| 되돌리지 않고 두 번째 실행 | 첫 실행이 `/tmp` 에 쓴 파일을 읽었다. `/var/tmp`·계정 홈·endpoint root 쓰기는 거절됐다 |
| `setsid` 로 띄운 프로세스 | 요청이 끝난 뒤에도 남았다 |
| 되돌림 | 0.34–0.36초. 프로세스 0, `/tmp` 의 계정 파일 0, 홈은 `/etc/skel` 과 같았다 |
| 되돌린 뒤 실행 | 앞 실행의 파일도 프로세스도 보지 못했다 |
| 되돌린 뒤 렌더 | `{"result":"passed"}`, 스크린샷 sha256 이 첫 렌더와 같았다 |

시간은 Mac 의 load average 가 347–985 일 때 잰 값이라 참고만 한다.

상자를 손으로 시험할 때는 요청을 보낸 뒤 결과가 올 때까지 ssh 의 stdin 을 열어 둔다.
stdin 이 닫히면 shim 은 호출자가 떠난 것으로 보고 명령에 SIGTERM 을 보낸다.
masc 는 결과가 올 때까지 stdin 을 열어 둔다.

상자를 바꾸면 이 절의 렌더를 다시 돌려 본다. masc 는 상자의 도구 버전을 고정하지 않는다.
