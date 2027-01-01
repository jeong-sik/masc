### Upgrade notes

- MSX 체크포인트에 저장하는 내용이 늘었습니다. 새 버전에서 저장한 체크포인트는 그 내용을 모르는 예전 버전에서 열 수 없습니다. 예전 버전에서 저장한 체크포인트는 새 버전에서 그대로 열립니다. 되돌릴 수 있게 하려면 업그레이드 전에 MSX 애드온의 상태 폴더를 통째로 복사해 둡니다. 호스트에서 돌리면 `<base-path>/.masc/lane-addons/native-state/<hash>/state/.masc/msx`이고, 컨테이너에서 돌리면 Docker 볼륨 안의 `/state/.masc/msx`입니다. `<base-path>/.masc/msx`는 이 애드온이 쓰는 폴더가 아닙니다. 자기 폴더나 볼륨을 찾는 법은 `docs/guides/machine-addon-state.md`에 있습니다. 새 버전에서 같은 이름으로 저장하거나 디스크를 바꾸면 예전 체크포인트를 덮어씁니다.
- `msx-machine`을 컨테이너로 돌리는 곳은 `masc-lane-msx-machine:0.2.17` 이미지가 필요합니다. GitHub Actions의 `Lane Add-on package images`를 `mode=images`, `package=msx-machine`으로 돌리면 만들어집니다. 호스트에서 돌리는 `msx-machine-host`는 서버와 같은 커밋에서 `scripts/install-local-build.sh --machine-workers`를 실행해야 바뀝니다. `scripts/install.sh`로 릴리스를 설치하면 예전 워커가 그대로 남습니다.

### Added

- MSX-DOS 1로 시작하는 디스크가 켜집니다. 전에는 C-BIOS 화면에서 멈췄습니다.

### Changed

- MSX 화면에 그림을 채우고 옮기는 명령이 실제 기기처럼 시간이 걸립니다. 명령이 끝나기를 기다리는 게임이 제 속도로 움직입니다.
