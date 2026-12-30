### Upgrade notes

- `runtime.toml`의 `[exec.ssh.endpoints.<이름>]`에 `tenant_corporation`을 적었다면 그 줄을 지우세요. 이제 받지 않는 설정이라 남아 있으면 설정을 읽지 못합니다. 원격 기기의 Keeper 폴더는 `tenants/<tenant_id>/corps/<법인>/keepers/`에서 `tenants/<tenant_id>/keepers/`로 바뀝니다. 필요한 파일은 직접 옮기세요.
- 가상 법인 주식 거래소를 쓴 적이 있다면 `.masc/corporation-exchange-events.jsonl` 파일이 남아 있습니다. 이제 아무도 읽지 않고 저절로 지워지지도 않습니다. 필요 없으면 직접 지우세요.

### Removed

- 가상 법인 주식 거래소와 World Pack을 지웠습니다. `/api/v2/corporation-farm/snapshot`, `/api/v2/corporation-farm/rpc`, `/api/v2/world-pack/export`, `/api/v2/world-pack/import` 주소도 없어졌습니다. 대시보드와 터미널은 이 주소를 쓰지 않았습니다. Goal 보상으로 받는 Candle과 그 기록은 그대로입니다.
- 원격 SSH 기기의 테넌트 안에서 폴더를 법인별로 한 번 더 나누던 `tenant_corporation` 설정과 `masc-exec-ssh-bootstrap --corporation` 옵션을 지웠습니다. 테넌트별로 나누는 기능은 그대로입니다. Keeper 이름으로 `corps`를 다시 쓸 수 있습니다.
