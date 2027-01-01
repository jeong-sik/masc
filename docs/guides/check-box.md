# 검사 상자 준비하기

그룹 검사(`[check.<이름>]`)는 정의의 `runner` 가 이름 붙인 SSH 상자에서 돈다.
이 글은 Node 와 브라우저가 필요한 검사를 돌릴 상자를 준비하는 순서다.
2026-12-17 에 이 순서로 만든 상자에서 페이지 한 장을 렌더했다.
한 실행이 남긴 파일, 프로세스, IPC 객체는 상자를 되돌린 뒤 다음 실행에 보이지 않았다.
잰 값은 [7절](#7-잰-것)에 있다.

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

- 쓸 수 있는 곳은 실행 폴더, `/tmp`, shim 설정(`/etc/masc-exec-shim.conf`)의 `write_roots` 뿐이다.
- `HOME` 은 실행 폴더다. `TMPDIR` 은 그 아래 `.tmp` 다.
- 계정의 홈 폴더, `/var/tmp`, endpoint root 에는 쓰지 못한다.
- 기본 읽기 루트(`/usr`, `/bin`, `/sbin`, `/lib`, `/lib64`, `/etc`, `/opt`, `/proc`, `/sys`)와 shim 설정의 `read_roots` 는 읽고 실행한다.
- 프로그램은 shim 설정의 `path` 에서만 찾는다. 기본은 `/usr/local/bin:/usr/bin:/bin` 이다.
- 네트워크는 막지 않는다.

1~4번 요청은 서버가 상자로 열어 둔 SSH 연결로 간다. 열린 연결이 없으면 먼저 로그인한다. endpoint 의 `connect_timeout_sec` 에 `[sandbox] answer_timeout_sec`(기본 120초)을 더한 시간까지 기다린다.
그다음 상자가 준비됐다고 답하기를 `answer_timeout_sec` 까지 기다린다. 어느 쪽이든 그때까지 답이 없으면 요청을 보내지 않고 끝낸다.
답이 온 뒤에는 정의의 `timeout_sec` 에 `answer_timeout_sec` 을 더한 시간 안에 끝나야 한다. 묶음을 올리는 2번 요청도 같다.
5번 요청은 기다리는 시간까지 모두 더해 `timeout_sec` + `connect_timeout_sec` + 9초 안에 끝나야 한다.

판정은 4번 명령의 표준 출력 마지막 줄이다.
종료 코드는 기록에만 남고 판정을 바꾸지 않는다.
판정 줄 앞의 출력과 표준 오류는 기록에 남지 않는다.

Effect 상자의 규칙 전체는 [SSH endpoint 운영서](../operations/ssh-endpoints-runbook.md)의 「Tools and environment the host declares」에 있다.

## 2. 상자에 둘 것

- Landlock ABI 3 이상인 Linux 커널(6.2 이상). 아니면 서버가 모든 검사 요청을 `remote_ssh_effect_box_missing` 으로 거절하고 shim 에 보내지 않는다.
- sshd. 키로만 로그인하게 둔다.
- `masc-exec-shim`. masc 서버와 같은 소스에서 빌드한 것을 쓴다. 서버를 릴리스로 깔았으면 같은 릴리스의 `masc-exec-shim-linux-<arch>` 다. 3절의 bootstrap 이 깐다.
- `sh`, `tar`, `xz`. 압축한 하네스 묶음은 `tar -xf` 가 `xz` 를 불러 푼다.
- Node. shim 설정의 `path` 에 있는 폴더에 둔다. 다른 폴더에 두면 그 폴더를 `path` 에 더한다.
- Chromium 이 쓰는 시스템 라이브러리.
- 6절의 되돌림이 쓰는 도구. `pkill`·`pgrep`(procps), `ipcrm`·`setpriv`(util-linux), `useradd`·`usermod`·`userdel`(passwd)이다.
- 3절의 bootstrap 동안에만 필요한 것. `python3`, 그리고 검사 계정의 비밀번호 없는 `sudo` 다.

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
masc는 두 계정이 같은지를 `host`(대소문자 무시), `port`, `user` 세 값으로 비교한다.
같은 기계를 다른 이름이나 IP 로 적으면 같은 계정인지 잡지 못한다.
VM 이 따로 도는 상자라면 그 VM 안에 Keeper 계정이 없으면 된다.

1. 상자에 계정과 endpoint root 를 만든다. uid 와 gid 는 6절의 되돌림과 같은 값으로 고정한다.

   ```sh
   groupadd -g 6001 masc-check
   useradd -m -u 6001 -g 6001 -s /bin/bash -p '*' masc-check
   install -d -o masc-check -g masc-check -m 0700 /srv/masc-check
   ```

   `-p '*'` 로 만든 계정은 비밀번호로 들어올 수 없다.

2. sshd 가 공개 키를 홈 밖에서 읽게 한다. 6절의 되돌림이 홈을 지우기 때문이다.

   ```text
   # /etc/ssh/sshd_config
   AllowUsers masc-check
   AuthorizedKeysFile /var/lib/masc-ssh/authorized_keys.%u
   ```

   `/var/lib/masc-ssh` 폴더(0755)와 그 안의 키 파일(0644)은 root 소유로 둔다.

3. masc 호스트에서 키를 만든다. 공개 키는 상자의 `/var/lib/masc-ssh/authorized_keys.masc-check` 에 넣는다.

   ```sh
   install -d -m 0700 "<base>/.masc/ssh"
   ssh-keygen -t ed25519 -N '' -f <base>/.masc/ssh/checker.key
   ```

4. runtime.toml 에 endpoint 를 적는다.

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

   - masc 는 키를 endpoint 의 `identity_file` 에서 읽는다. 적지 않으면 `<base>/.masc/ssh/<endpoint 이름>.key` 다.
   - `private_home = true` 가 없으면 검사가 `Runner_open_to_keepers` 로 거절된다.
   - 같은 계정이 Keeper 의 endpoint 로도 적혀 있으면 `Runner_shared_with_keeper` 로 거절된다.
   - `remote_root` 는 `/tmp` 밖에 둔다. Effect 상자는 모든 요청에 `/tmp` 를 열어 준다.
   - masc 는 검사를 시작할 때마다 이 파일을 읽는다. 적은 뒤 서버를 다시 띄우지 않아도 된다.

5. bootstrap 으로 호스트 키를 고정하고 shim 을 깐다.

   ```sh
   masc-exec-ssh-bootstrap --base-path <base> --endpoint checker \
     --shim <masc-exec-shim-linux-arm64 파일>
   ```

   - 상자의 호스트 키 지문을 보여 준다. 다른 길로 확인한 뒤 그대로 다시 친다.
     호스트 키는 `<base>/.masc/ssh/known_hosts.d/checker` 에 고정된다.
   - bootstrap 은 `ssh-copy-id` 를 부른다. 3번의 키로 이미 들어갈 수 있으면 아무것도 쓰지 않는다.
   - shim 과 설정 파일을 깔려면 이 단계 동안만 계정에 비밀번호 없는 `sudo` 가 있어야 한다. 상자에 `python3` 도 있어야 한다.
   - 끝나면 `sudo` 를 거둔다. 검사는 Keeper 가 만든 코드를 상자에서 돌린다.
     `sudo -l -U masc-check` 가 아무 권한도 보여 주지 않아야 한다.
   - shim 이 서버와 다른 소스에서 나왔으면 로그에 `remote_shim_outdated` 가 남는다. v0.83.17 이하의 shim 은
     `effect_box` 를 몰라서 검사 요청이 모두 거절된다.

6. 확인한다. `masc-exec-shim --probe` 의 `capabilities` 에 `effect_box` 가 있어야 한다.

키는 masc 호스트의 파일이다.
호스트 파일을 스스로 읽는 클라이언트(`Native_read`·`Native_full`)로 도는 Keeper 는 이 키를 읽을 수 있다.
그 Keeper 는 검사 계정으로 들어가 돌고 있는 실행의 하네스를 바꿀 수 있다.
그런 Keeper 가 있으면 검사 판정은 그 Keeper 가 꾸밀 수 있는 값이다(RFC §8 「상자의 키는 호스트 파일이다」).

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
mkdir -p "<base>/.masc/config/check-harnesses"
cp harness.tar.xz "<base>/.masc/config/check-harnesses/$sha.tar"
```

- shim 은 요청 하나를 256 MiB 까지만 받는다. 요청은 묶음에 요청 머리 몇백 바이트를 더한 것이다.
  넘으면 2번 요청이 `frame length … is out of bounds` 로 실패하고, 검사는 판정 없이 끝난다.
- 브라우저를 압축하지 않고 실으면 이 한도를 넘는다. 잰 묶음은 압축 전 320,624,640 바이트였다.
  `xz -3` 으로 96,994,468 바이트가 됐다.
- 상자의 GNU tar 는 압축을 알아보고 푼다. 파일 이름은 masc 가 `harness.tar` 로 정한다.
- masc 는 묶음 크기를 미리 보지 않는다. 너무 크면 실행마다 2번 요청에서 실패하니 두기 전에 크기를 본다.
- 묶음 올리기도 1절의 시간 한도 안에 끝나야 한다. 정의의 `timeout_sec` 이 짧고 상자까지 길이 느리면 2번 요청이 시간을 넘긴다.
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
  try {
    await page.goto(pathToFileURL(page_path).href, { waitUntil: 'load' });
  } catch (error) {
    // 페이지를 열지 못한 것은 결과물 탓이다.
    errors.push(`page did not load: ${error?.message ?? error}`);
  }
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
- 실패한 단계는 정의의 `steps` 에 있는 이름이어야 한다. 아니면 판정이 아니다.
- Keeper가 실패에서 받는 것은 실패한 단계 이름뿐이다. 하네스가 출력한 원인은 Keeper에게 가지 않는다.
  그래서 하네스가 보는 형식(파일 이름, 절 제목, 표 머리줄)은 그룹 지시문에 적는다.
- 판정 줄이 없거나 틀린 출력은 「판정 아님」으로 적히고 `check_invalid` 신호가 발생한다. 시간 한도를 넘긴 실행도 `check_invalid` 신호를 발생시킨다.
  두 템플릿은 이 잭을 사람에게 보낸다. Keeper는 「마지막 줄이 JSON이 아니다」 같은 원인만 받는다.
- 하네스가 상자 탓으로 판정을 낼 수 없으면(브라우저가 뜨지 않음) 판정 줄을 쓰지 않는다. 그 실행도 `check_invalid` 신호를 발생시켜 사람에게 간다.
- masc가 직접 본 상자 실패에서는 어느 잭에서도 출력이 발생하지 않는다. 연결 거절, 올리기 실패(`box_failed`), 명령에 닿지 못함(`command_unreached`)이 그렇다. masc는 이 실패를 기록하고 시작한 Keeper에게 알린다.
- `concept-page-workshop`·`op-ed-desk` 템플릿의 검사는 `timeout_sec`·`argv`·`steps` 를 싣는다.
  운영자는 `runner` 와 `harness_sha256` 만 채운다. 그 단계를 보는 하네스와, 하네스가 보는 형식을 적은 지시문도 운영자가 만든다.
- 빈 칸은 그룹 카드에 「상자 미지정」「하네스 미지정」으로 보이고, 채우기 전에는 검사가 시작되지 않는다.
  그룹 파일 `<base>/.masc/config/groups/<그룹 id>.toml` 을 고치거나, `saveKeeperGroup` 에 채운 정의 목록을 `checks` 로 보낸다.
  masc 는 검사를 시작할 때마다 그룹 파일을 읽는다. 고친 뒤 서버를 다시 띄우지 않아도 된다.

## 6. 실행 사이에 상자 되돌리기

masc 는 실행 폴더만 지운다. 잰 상자에서 다음 실행까지 남은 것은 셋이었다.

- 명령이 `/tmp` 에 쓴 파일
- 명령이 `setsid` 로 프로세스 그룹에서 떼어 낸 프로세스
- 명령이 만든 SysV IPC 객체(공유 메모리, 메시지 큐, 세마포어)

검사 계정을 버리고 같은 uid 로 다시 만들어 되돌린다.
아래 스크립트를 상자의 `/usr/local/sbin/masc-check-reset` 에 두고 root 로 돌린다.

```sh
#!/bin/sh
set -eu
user=masc-check
id=6001
root=/srv/masc-check

# 먼저 만료시킨다. sshd 는 만료된 계정을 PAM 을 켜든 끄든 거절한다.
usermod -e 1 "$user"
pkill -KILL -u "$user" 2>/dev/null || true
i=0
while pgrep -u "$user" >/dev/null 2>&1; do
  i=$((i + 1)); [ "$i" -le 50 ] || { echo "processes of $user did not stop" >&2; exit 1; }
  sleep 0.1
done
ipc_ids() { # <파일> <uid 칸> <cuid 칸>
  awk -v u="$id" -v a="$2" -v b="$3" 'NR > 1 && ($a == u || $b == u) { print $2 }' "$1"
}
# IPC 객체는 만든 계정이나 CAP_SYS_ADMIN 만 지운다. 그래서 계정의 uid 로 지운다.
as_account() { setpriv --reuid="$id" --regid="$id" --clear-groups "$@"; }
for n in $(ipc_ids /proc/sysvipc/shm 8 10); do as_account ipcrm -m "$n"; done
for n in $(ipc_ids /proc/sysvipc/msg 8 10); do as_account ipcrm -q "$n"; done
for n in $(ipc_ids /proc/sysvipc/sem 5 7); do as_account ipcrm -s "$n"; done
for place in /tmp /var/tmp /dev/shm; do
  find "$place" -xdev -mindepth 1 -user "$user" -prune -exec rm -rf -- {} +
done
userdel -r "$user" 2>/dev/null || true
if id "$user" >/dev/null 2>&1; then echo "userdel left $user" >&2; exit 1; fi
rm -rf -- "/home/$user" "$root"
getent group "$user" >/dev/null || groupadd -g "$id" "$user"
[ "$(getent group "$user" | cut -d: -f3)" = "$id" ] || { echo "group $user is not gid $id" >&2; exit 1; }
# 만료된 채로 만든다. 아래 확인이 끝나기 전에는 실행이 들어오지 못한다.
useradd -m -u "$id" -g "$id" -s /bin/bash -p '*' -e 1 "$user"
chmod 0700 "/home/$user"
install -d -o "$user" -g "$user" -m 0700 "$root"
left=$(find /tmp /var/tmp /dev/shm -xdev -user "$user" 2>/dev/null | head -5)
[ -z "$left" ] || { echo "left after reset: $left" >&2; exit 1; }
[ -z "$(ipc_ids /proc/sysvipc/shm 8 10; ipc_ids /proc/sysvipc/msg 8 10; ipc_ids /proc/sysvipc/sem 5 7)" ] \
  || { echo "IPC objects of $user left" >&2; exit 1; }
[ "$(ls -A "/home/$user")" = "$(ls -A /etc/skel)" ] || { echo "home is not the skeleton" >&2; exit 1; }
usermod -e '' "$user"
echo "reset $user: no process, no IPC object, no file outside a fresh home"
```

- 계정을 잠그지 않고 만료시킨다. `usermod -L` 로 잠근 계정은 `UsePAM no` 인 sshd 만 거절한다(7절).
- 돌고 있던 실행은 멈춘다. shim 도 검사 계정으로 돌아서 명령과 함께 멈춘다. 되돌리는 동안 들어온 실행은 연결에서 거절된다.
  masc는 둘 다 5절의 상자 실패로 적는다. 잭에서는 출력이 발생하지 않는다.
- 파일은 프로세스가 다 멈춘 뒤에 지운다. 그래서 지워지는 폴더 위에서 판정이 나오지 않는다.
- 새 계정도 만료된 채로 만들고, 확인을 다 마친 뒤에 만료를 푼다.
- 스크립트가 중간에 실패하면 계정은 만료된 채 남는다. 그동안 검사는 모두 상자 실패로 끝난다.
  되돌림이 실패하면 운영자에게 알리게 둔다.
- 지우는 것은 계정의 IPC 객체, `/tmp`·`/var/tmp`·`/dev/shm` 에서 계정 소유인 항목(그 안의 것까지), 계정 홈, endpoint root 다.
  `write_roots` 를 선언했다면 그 폴더도 지울 곳에 더한다.
- Keeper 가 쓰는 계정에 이 스크립트를 돌리지 않는다.
- 커널 키링은 재지 않았다.

masc 는 실행이 끝난 것을 상자에 알리지 않는다.
실행 폴터는 1번 요청에서 생기고 5번 요청에서 지워진다. 5번 요청이 실패하면 폴터가 남는다.
그래서 되돌림은 운영자가 새 제출을 막고 실행 중인 run 이 없는 것을 확인한 뒤에만 한다. 수정 시각만으로 활성 실행이 없다고 판정하지 않는다. 일반 요청은 endpoint 세션 자리를 상한 없이 기다릴 수 있어서, 예상한 가장 긴 실행 시간이 지나도 대기 중인 실행이 있을 수 있다.

운영자는 다음 순서를 손으로 수행한다.

1. 그룹 파일 `<base>/.masc/config/groups/<그룹 id>.toml` 에서 `runner` 또는 `harness_sha256` 을 비워 새 제출을 막는다(5절). `saveKeeperGroup` 의 `checks` 로 같게 바꿔도 된다. 검사 시작은 이 파일을 다시 읽고 빈 칸을 거절하며, 별도의 제출 대기열은 없다.
2. GraphQL `checkRuns` 에서 실행 중인 run 을 찾는다. 있으면 `cancelCheckRun(runId: …)` 로 멈추고, 실행 중인 run 이 0건이 될 때까지 확인한다. `STOP_REQUESTED` 는 종료가 아니라 중단 요청 접수다. `checkRuns` 는 실행 중인 run 전부와 검사 이름마다 마지막으로 끝난 run 하나를 보여 주지만, 끝난 모든 run 의 cleanup 상태를 보여 주지는 않는다.
3. 새 시작이 거절되고 실행 중인 run 이 없으면 `/usr/local/sbin/masc-check-reset` 을 부른다. 5번 요청이 실패해 남은 실행 폴터는 되돌림을 막는 조건이 아니라 이 스크립트가 지울 대상이다. 되돌린 뒤 새 검사를 시작하기 전에는 1번에서 비운 `runner` 와 `harness_sha256` 을 다시 채운다.

현재 runner 에는 shared lock 이 없으므로 임의의 lock file 이나 `flock` 을 활성 실행 없음의 증거로 쓰지 않는다. 실행 중인 run 을 확인할 수 없으면 되돌리지 않는다. 자동 타이머로는 돌리지 않는다. 타이머가 있으면 대기 중인 요청도 멈출 수 있다.

- 검사 여럿이 한 상자에서 겹치면 실행끼리 `/tmp` 와 프로세스를 나눠 쓴다. 되돌림은 실행 사이에만 닿아서 겹친 실행은 떼지 못한다.
  겹침이 잦으면 상자가 비는 때가 드물어 되돌림도 늦어진다.
- 실행마다 스냅샷에서 VM을 되살리는 길도 있다. 이 길은 재지 않았다.

## 7. 잰 것

2026-12-17 에 잰 상자와 결과다.

- 상자: Apple `container` 로 띄운 VM 하나. Ubuntu 24.04.5, 커널 6.18.35, aarch64, CPU 2, 메모리 4 GiB.
  masc 호스트와 같은 Mac 에 있고, 그 VM 안에는 Keeper 계정이 없다. sshd 는 `UsePAM no` 다.
- shim: 릴리스 0.83.66(프로토콜 3.0.0). `--probe` 의 `capabilities` 에 `effect_box` 가 있었다.
- 하네스: Node v22.23.3, playwright-core 1.66.0, Chrome Headless Shell 160.0.8195.19(linux-arm64).
  묶음은 4절 스크립트를 실은 `xz -3` 묶음이다. 페이지를 열지 못할 때의 처리를 고친 뒤 다시 만들어 세 페이지를 다시 돌렸다(96,994,444 바이트).
- 시스템 라이브러리: `install-deps` 가 새 패키지 81개를 깔았다. 65초 걸렸다.
- 요청: masc 0.83.67 이 보내는 순서와 프레임을 그대로 만든 스크립트로 보냈다.
  v3, Effect, `GIT_TERMINAL_PROMPT=0`, 수락 프레임을 썼다.
  검사 시작 도구는 Keeper 턴에서만 불려서 이렇게 쟀다.

| 실행 | 결과 |
| --- | --- |
| 압축하지 않은 묶음(320,624,640 바이트) | 2번 요청이 `frame length 320624967 bytes is out of bounds` 로 거절됐다 |
| `xz -3` 묶음, 정상 페이지 | `{"result":"passed"}`. 다섯 요청 합계 9.3–30.5초. 가장 느린 실행은 올리기 12.6초, 풀기 12.7초, 렌더 1.9초 |
| 같은 묶음, 스크립트 오류가 있고 제목이 없는 페이지 | `{"result":"failed","steps":["render","title"]}` |
| 같은 묶음, 페이지 파일이 없는 결과물 | `{"result":"failed","steps":["render","title"]}`. 원인은 `net::ERR_FILE_NOT_FOUND` |
| 같은 묶음, 스크린샷 받기 | 900×260 PNG 에 한글과 영어가 그려졌다 |
| 되돌리지 않고 두 번째 실행 | 첫 실행이 `/tmp` 에 쓴 파일, 떼어 낸 `sleep` 프로세스, IPC 객체 셋을 모두 봤다. `/var/tmp`·계정 홈·endpoint root 쓰기는 거절됐다 |
| `usermod -L` 로 잠근 계정 | `UsePAM no` 인 sshd 는 거절했다. 같은 상자에 띄운 `UsePAM yes` sshd 로는 들어왔다 |
| `usermod -e 1` 로 만료시킨 계정 | 두 sshd 모두 거절했다 |
| 컨테이너 root 의 `ipcrm` | 계정의 IPC 객체에 `permission denied`. 계정 uid 로는 지워졌다 |
| 되돌림 | 0.31–0.34초. 프로세스 0, IPC 객체 0, 계정의 `/tmp` 파일 0, 홈은 `/etc/skel` 과 같았다 |
| 되돌린 뒤 실행 | 앞 실행의 파일, 프로세스, IPC 객체를 하나도 보지 못했다 |
| 되돌린 뒤 렌더 | `passed`. 스크린샷 sha256 이 첫 렌더와 같았다 |

시간은 Mac 의 load average 가 300–985 일 때 잰 값이라 참고만 한다.

상자를 손으로 시험할 때는 요청을 보낸 뒤 결과가 올 때까지 ssh 의 stdin 을 열어 둔다.
stdin 이 닫히면 shim 은 호출자가 떠난 것으로 보고 명령에 SIGTERM 을 보낸다.
masc 는 결과가 올 때까지 stdin 을 열어 둔다.

상자를 바꾸면 이 절의 렌더를 다시 돌려 본다. masc 는 상자의 도구 버전을 고정하지 않는다.
