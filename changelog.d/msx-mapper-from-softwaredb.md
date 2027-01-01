### Added

- MSX 카트리지의 매퍼를 openMSX의 소프트웨어 DB로 고릅니다. openMSX에 들어 있는 `softwaredb.xml`을 MSX 애드온 상태 폴더의 `.masc/msx/`에 두면 됩니다. 배터리 RAM이 달린 ASCII16, R-Type, Harry Fox, Cross Blaim, Wonder Kid, Super Lode Runner, 하이 노 마주츠시처럼 추정으로는 고르지 못하던 카트리지가 제 매퍼로 꽂힙니다. 추정이 ASCII8로 볼 때는 늘 Koei의 배터리 RAM이 달린 종류를 고르고, DB에 있으면 거기에 적힌 종류가 됩니다. 파일이 없으면 전처럼 추정합니다. 파일이 DB가 아니거나 복사하다 끊겼으면 카트리지를 꽂지 않고 파일 이름을 알려 줍니다. `masc_msx_load`의 `cartridge_mapper`에 고른 매퍼와 고른 방법이 나옵니다.
