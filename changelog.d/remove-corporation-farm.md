### Upgrade notes

- `runtime.toml`의 `[exec.ssh.endpoints.<이름>]`에 `tenant_corporation`을 적었다면 그 줄을 지우세요. 이제 받지 않는 설정이라 남아 있으면 설정을 읽지 못합니다. 원격 기기의 Keeper 폴더는 `tenants/<tenant_id>/corps/<법인>/keepers/`에서 `tenants/<tenant_id>/keepers/`로 바뀝니다. 서버를 켜거나 `masc-exec-ssh-bootstrap`을 다시 실행하기 전에 필요한 폴더를 직접 옮기세요. 먼저 실행하면 같은 이름의 빈 폴더가 생겨, 옮긴 폴더가 그 안에 들어갈 수 있습니다. 법인 둘에 이름이 같은 Keeper가 있었다면 옮길 자리가 하나로 겹치니 따로 확인하세요.
- Keeper 이름으로 `corps`를 쓰기 전에 원격 기기의 `<remote_root>/corps/`가 남아 있는지 보고, 필요한 파일이 없으면 지우세요. 0.92.0 전에 테넌트 없이 `masc-exec-ssh-bootstrap --corporation`을 실행했다면 다른 Keeper들의 폴더가 거기에 있고, GitHub 로그인도 들어 있을 수 있습니다. 테넌트가 없는 endpoint에서는 이름이 `corps`인 Keeper가 그 폴더를 자기 폴더로 씁니다.
- 가상 법인 주식 거래소를 쓴 적이 있다면 `.masc/corporation-exchange-events.jsonl` 파일이 남아 있습니다. 이제 아무도 읽지 않고 저절로 지워지지도 않습니다. 필요 없으면 직접 지우세요.

### Removed

- 가상 법인 주식 거래소와 World Pack을 지웠습니다. `/api/v2/corporation-farm/snapshot`, `/api/v2/corporation-farm/rpc`, `/api/v2/world-pack/export`, `/api/v2/world-pack/import` 주소도 없어졌습니다. 대시보드와 터미널은 이 주소를 쓰지 않았습니다. Goal 보상으로 받는 Candle과 그 기록은 그대로입니다.
- 원격 SSH 기기의 테넌트 안에서 폴더를 법인별로 한 번 더 나누던 `tenant_corporation` 설정과 `masc-exec-ssh-bootstrap --corporation` 옵션을 지웠습니다. 테넌트별로 나누는 기능은 그대로입니다. Keeper 이름으로 `corps`를 다시 쓸 수 있습니다.
